/*
 * ny-test: parallel test runner with suite partitioning (benchmark,
 * runtime, native, interop, error, std, repl, probe), caching, timing
 * reports, bench comparison, and failure capture/replay.
 */
#ifndef _XOPEN_SOURCE
#define _XOPEN_SOURCE 700
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#ifdef __APPLE__
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif
#endif

#include "base/repo.h"
#include "cmd/tools/read.h"
#include "../../execute.h"
#include "base/args.h"
#include "base/json.h"
#include "base/strbuf.h"
#include "base/util.h"
#include "base/ui.h"
#include "cmd/tools/dev/bench/compare.h"
#include "cmd/tools/dev/bench/compiler.h"
#include "cmd/tools/dev/test/ui/replay.h"
#include "code/backend/passes/verify/depend.h"
#include "runner.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <float.h>
#include <inttypes.h>
#include <limits.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#if defined(__APPLE__) || defined(__linux__)
#include <sys/resource.h>
#endif
#if defined(__APPLE__) || defined(__linux__)
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/un.h>
#endif
#ifdef __APPLE__
#include <sys/sysctl.h>
#endif
#ifdef __linux__
#include <sys/prctl.h>
#include <sys/sysinfo.h>
#endif
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN 1
#endif
#ifndef NOMINMAX
#define NOMINMAX 1
#endif
#include <io.h>
#include <windows.h>
#else
#include <stdatomic.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>
#ifndef MAP_ANONYMOUS
#define MAP_ANONYMOUS MAP_ANON
#endif
#endif

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

#define NY_TEST_DEFAULT_TIMEOUT_SEC 60
#define NY_TEST_DEFAULT_BENCH_TIMEOUT_SEC 30
#define NY_TEST_MAX_TIMEOUT_SEC 300
#define NY_TEST_MAX_FIXTURE_TIMEOUT_SEC 420
#define NY_TEST_PARALLEL_TIMEOUT_GRACE_MS 1000.0
#define NY_TEST_WAIT_HEARTBEAT_MS 45000.0
/*
 * Fixture memory varies widely. Use the heavy-fixture peak for the overall
 * worker budget so a large pool of ordinary fixtures cannot crowd out the
 * desktop when several unexpectedly large cases overlap.
 */
#define NY_TEST_WORKER_MEMORY_GIB 0.75
#define NY_TEST_HEAVY_WORKER_MEMORY_GIB 2.5
#define NY_TEST_DEFAULT_FIXTURE_RSS_GIB 12.0
#define NY_TEST_MAX_AUTO_JOBS 48
#define NY_TEST_LOAD_SCALE 2
#define NY_TEST_FAILURE_TAIL_LINES 24
#define NY_TEST_MAX_FAILURE_REPLAYS 8
#define NY_BENCH_WORKER_MEMORY_GIB 0.75
/*
 * Memory kept free for the host while fixtures run.  A fixed 10 GiB reserve
 * serialized every fixture on 8-16 GiB machines; scale it with total RAM
 * (15%, between 1.5 and 10 GiB).  NYTRIX_TEST_MEM_RESERVE_GIB overrides it.
 */
static double test_host_memory_reserve_gib(void);
#define NY_TEST_HOST_MEMORY_RESERVE_GIB test_host_memory_reserve_gib()
#define NY_TEST_TIMEOUT_RC 124

#define NY_BENCH_MAX_RUNS 5
#define NY_BENCH_TIMEOUT_SEC NY_TEST_DEFAULT_BENCH_TIMEOUT_SEC
#define NY_BENCH_MAX_OUTPUT 8192

/*
 * Shared across the benchmark worker processes created with fork().
 */
static const char *bench_core_bc_path;
/*
 * Non-empty only for a single-fixture hardware-counter/assembly audit.
 */
static char bench_isolate_dir[PATH_MAX];
static int bench_isolate_perf_runs = 7;

#ifndef _WIN32
/*
 * Each parallel fixture gets a private group so process-control tests cannot
 * signal the ny-test scheduler or unrelated fixtures.
 */
static void ny_test_isolate_child_group(void) {
  (void)setpgid(0, 0);
#ifdef __linux__
  /*
   * Do not leave a fixture compiler running if ny-test itself is killed.
   */
  (void)prctl(PR_SET_PDEATHSIG, SIGKILL);
#endif
}

static void ny_test_kill_group(pid_t pid) {
  if (pid <= 0)
    return;
  if (getpgid(pid) == pid)
    (void)kill(-pid, SIGKILL);
  (void)kill(pid, SIGKILL);
}

/*
 * Process groups of running fixtures.  PR_SET_PDEATHSIG only reaches the
 * direct child, so when ny-test itself is interrupted or terminated the
 * fixture's own helpers (ui-replay, nested compilers, servers) used to keep
 * running as orphans.  The handler kills every registered group, then
 * re-raises the signal with its default action.
 */
#define NY_TEST_MAX_LIVE_GROUPS 1024
static volatile sig_atomic_t ny_test_live_groups[NY_TEST_MAX_LIVE_GROUPS];

static void ny_test_track_group(pid_t pid, bool live) {
  if (pid <= 0)
    return;
  for (int i = 0; i < NY_TEST_MAX_LIVE_GROUPS; ++i) {
    if (live ? ny_test_live_groups[i] == 0 : ny_test_live_groups[i] == pid) {
      ny_test_live_groups[i] = live ? pid : 0;
      return;
    }
  }
}

static void ny_test_terminate_groups(int sig) {
  for (int i = 0; i < NY_TEST_MAX_LIVE_GROUPS; ++i) {
    pid_t pid = (pid_t)ny_test_live_groups[i];
    if (pid > 0)
      (void)kill(-pid, SIGKILL);
  }
  signal(sig, SIG_DFL);
  raise(sig);
}

static void ny_test_install_group_cleanup(void) {
  static bool installed = false;
  if (installed)
    return;
  installed = true;
  signal(SIGTERM, ny_test_terminate_groups);
  signal(SIGINT, ny_test_terminate_groups);
  signal(SIGHUP, ny_test_terminate_groups);
}
#endif

typedef struct {
  double c_time_ms;
  double ny_time_ms;
  double ratio;
  double speedup;
  int c_exit;
  int ny_exit;
  int c_runs;
  int ny_runs;
  double c_min;
  double c_max;
  double ny_min;
  double ny_max;
  double c_stddev;
  double ny_stddev;
} BenchResult;

typedef struct {
  const char *name;
  const char *nshape_path;
  const char *c_source;
  const char *ny_source;
  BenchResult result;
} BenchmarkSpec;

static const char *disp_path(const char *p);
static double now_ms(void);
static int bench_compact_report;
/*
 * `--bench-focus` filters only the displayed rows: the suite still executes
 * every fixture, and hidden rows keep feeding status counts, budgets and
 * geomeans.  See bench_focus_row_visible for the visibility rule.
 */
static int bench_focus = 0;
static double bench_focus_pct = 10.0;
/*
 * An explicitly targeted single fixture is always reported in focus mode.
 */
static int bench_focus_single = 0;
/*
 * The ny-test argv, recorded once for benchmark report provenance.
 */
static char bench_command_line[1024];
static void print_section(const char *name);
static uint64_t fnv1a_update(uint64_t h, const void *ptr, size_t n);
static uint64_t test_sig(const char *path, const char *bin,
                         const char *std_path, const char *std_bc);
static int path_lex_cmp(const void *a, const void *b);
static int
run_benchmarks(const char *bin, const char *std_path, const char *std_bc,
               const char *pattern, const char *opt_level, const char *tier,
               const char *engine, const char *target, int runs, int warmup,
               int timeout_sec, int verbose, int show_ir, int show_asm,
               int show_passes, int profile, int compare_llvm, int compare_gcc,
               int correctness_only, const char *out_csv, const char *out_json,
               const char *out_md, const char *compile_profile, int budget_fail,
               int fixture_workers, StrVec *files, StrVec *patterns);
static void apply_test_child_env(int fixture_mode);
static void test_setenv_default(const char *name, const char *value);
static int test_is_memory_heavy(const char *p);
static int g_test_active_jobs = 1;
static char *read_small_file(const char *path);
static char *read_whole_file(const char *path);
static const char *test_warn_arg(void);
static void push_test_warn_arg(char **argv, int *argc, int max);
static bool shape_path_is_nshape(const char *p);
static const char *shape_path_split(const char *p, char *file_out,
                                    size_t file_cap, const char **shape_out);
static int shape_block_span(const char *data, size_t data_len, const char *name,
                            size_t *out_start, size_t *out_end);
static char *shape_source_block(const char *shape_path, const char *name);
static char *materialize_shape_ny_source(const char *shape_path);
static void shape_remove_materialized(const char *path);
static int shape_materialize_sibling_dir(const char *root, const char *dir_path,
                                         const char *rel_prefix,
                                         const char *skip_file, int depth);
static int shape_materialize_tree_file(const char *root, const char *shape_file,
                                       const char *source, int depth,
                                       int include_siblings);
static char *shape_meta_string(const char *shape_path, const char *key);
static int shape_expected_exit_code(const char *shape_path);
static int shape_requests_jit(const char *shape_path);
static int split_flag_matrix_rows(char *s, char **out, int max);
static int native_backend_explicit(const char *flags);
static int native_only_explicit(const char *flags);
static int native_backend_is_llvm(const char *flags);
static int flags_contain_native_backend_word(const char *flags,
                                             const char *word);
static int flags_explicit_executor(const char *flags);
static int path_is_probe_test(const char *p);
static int path_is_native_test(const char *p);
static int path_is_repl_test(const char *p);
static int path_is_stdlib_source(const char *p);
static int run_progress_selftest(const char *bin, int timeout_sec);
static int run_bench_report_selftest(void);
static bool bench_isolate_selftest(void);
static int run_bench_report_from_json(const char *json_path, const char *out,
                                      const char *bin, int timeout_sec);
static int run_bench_c_wrapper_selftest(void);
static int run_shape_generator_selftest(void);
static int make_test_capture_tmp(char *tmp, size_t tmp_len, const char *prefix);
static int bench_run_capture(char *const argv[], int timeout_sec,
                             const char *output_path);
static int test_command_available(const char *cmd);
static int ny_test_capture_path_ok(const char *path, char *resolved,
                                   size_t resolved_len);

/*
 * Fixture child memory policy: a single runaway compile must not take the
 * host down, so each fixture child runs under an optional RLIMIT_AS cap and
 * the scheduler evicts groups whose resident set exceeds its limit.
 * Apply an address-space cap only when explicitly requested; sanitizers
 * can map large virtual address ranges without using that much RAM.
 */
static double test_mem_limit_gib(void) {
  const char *raw = getenv("NYTRIX_TEST_MEM_LIMIT_GIB");
  if (!raw || !*raw)
    return 0.0;
  double value = atof(raw);
  return value > 0.0 ? value : 0.0;
}

static void apply_test_child_mem_limit(void) {
#if defined(__linux__)
  /*
   * Fixture compilers allocate gigabytes; keep freed heap mapped and ask for
   * transparent huge pages instead of re-faulting pages (measured ~15% faster
   * UI compiles, a third fewer page faults). The user's own setting wins.
   */
  if (!getenv("GLIBC_TUNABLES"))
    setenv("GLIBC_TUNABLES",
           "glibc.malloc.hugetlb=1:glibc.malloc.trim_threshold=1073741824:"
           "glibc.malloc.mmap_threshold=33554432:glibc.malloc.top_pad=268435456",
           1);
#endif
#ifndef _WIN32
  double gib = test_mem_limit_gib();
  if (gib > 0.0) {
    struct rlimit rl;
    rl.rlim_cur = rl.rlim_max = (rlim_t)(gib * 1024.0 * 1024.0 * 1024.0);
    setrlimit(RLIMIT_AS, &rl);
  }
#else
  (void)0;
#endif
}

#ifdef __linux__
/*
 * Linux resident memory of a fixture and its descendants, in KiB.
 * PSS divides shared pages among the processes that map them.
 */
static long test_process_memory_kib(int pid, const char *file,
                                    const char *field) {
  char path[64];
  snprintf(path, sizeof(path), "/proc/%d/%s", pid, file);
  FILE *f = fopen(path, "r");
  if (!f)
    return -1;
  long kib = -1;
  size_t field_len = strlen(field);
  char line[256];
  while (fgets(line, sizeof(line), f)) {
    if (strncmp(line, field, field_len) == 0) {
      kib = strtol(line + field_len, NULL, 10);
      break;
    }
  }
  fclose(f);
  return kib;
}

static long test_tree_memory_kib(int pid, unsigned depth, bool proportional) {
  long total = proportional
                   ? test_process_memory_kib(pid, "smaps_rollup", "Pss:")
                   : -1;
  if (total < 0)
    total = test_process_memory_kib(pid, "status", "VmRSS:");
  if (total < 0)
    return -1;
  if (depth == 0)
    return total;
  char path[64];
  snprintf(path, sizeof(path), "/proc/%d/task/%d/children", pid, pid);
  FILE *kids = fopen(path, "r");
  if (kids) {
    int child = -1;
    while (fscanf(kids, "%d", &child) == 1) {
      long kib = test_tree_memory_kib(child, depth - 1, proportional);
      if (kib > 0)
        total += kib;
    }
    fclose(kids);
  }
  return total > 0 ? total : -1;
}

static double test_fixture_memory_over_cap_gib(int pid, double cap_gib) {
  const double kib_per_gib = 1024.0 * 1024.0;
  if (test_tree_memory_kib(pid, 16, false) <= cap_gib * kib_per_gib)
    return 0.0;
  /*
   * Confirm the cheap RSS estimate before killing a fixture. Forked compiler
   * workers share the parent's pages until they write to them.
   */
  double used_gib = test_tree_memory_kib(pid, 16, true) / kib_per_gib;
  return used_gib > cap_gib ? used_gib : 0.0;
}
#endif

/*
 * Available host memory in GiB (MemAvailable on Linux); -1 when unknown.
 */
static double test_mem_available_gib(void) {
#ifndef _WIN32
  FILE *f = fopen("/proc/meminfo", "r");
  if (!f)
    return -1.0;
  char line[256];
  while (fgets(line, sizeof(line), f)) {
    if (strncmp(line, "MemAvailable:", 13) == 0) {
      fclose(f);
      return (double)strtol(line + 13, NULL, 10) / (1024.0 * 1024.0);
    }
  }
  fclose(f);
  return -1.0;
#else
  return -1.0;
#endif
}

#ifdef __linux__
static double test_fixture_rss_cap_gib(void) {
  double explicit_cap = test_mem_limit_gib();
  if (explicit_cap > 0.0 || getenv("NYTRIX_TEST_NO_RAM_GUARD"))
    return explicit_cap;
  double available = test_mem_available_gib();
  return available > 0.0
             ? fmin(NY_TEST_DEFAULT_FIXTURE_RSS_GIB,
                    fmax(2.0, available - NY_TEST_HOST_MEMORY_RESERVE_GIB))
             : 0.0;
}
#endif

/*
 * Number of flags_matrix variants a shape fixture executes; rows are
 * ';'-separated inside the quoted value, and a fixture without a matrix
 * runs exactly one variant.
 */
static int test_flag_matrix_count(const char *path) {
  char *matrix = shape_meta_string(path, "flags_matrix");
  if (!matrix)
    return 1;
  char *rows[64];
  int count = split_flag_matrix_rows(matrix, rows, 64);
  free(matrix);
  return count > 0 ? count : 1;
}

static int run_debug_argv_capture(char *const argv[], int timeout_sec,
                                  int use_path_lookup, const char *output_path);

typedef struct {
  FILE *stream;
  char path[PATH_MAX];
  int saved_stdout;
  int saved_stderr;
} FailureOutputCapture;

static int test_fd_dup(int fd) {
#ifdef _WIN32
  return _dup(fd);
#else
  return dup(fd);
#endif
}

static int test_fd_dup2(int from, int to) {
#ifdef _WIN32
  return _dup2(from, to);
#else
  return dup2(from, to);
#endif
}

static void test_fd_close(int fd) {
#ifdef _WIN32
  _close(fd);
#else
  close(fd);
#endif
}

static int failure_output_capture_begin(FailureOutputCapture *capture) {
  if (!capture)
    return 0;
  memset(capture, 0, sizeof(*capture));
  capture->saved_stdout = -1;
  capture->saved_stderr = -1;
  int fd =
      make_test_capture_tmp(capture->path, sizeof(capture->path), "failures");
#ifndef _WIN32
  if (fd >= 0)
    close(fd);
#else
  (void)fd;
#endif
  capture->stream = fopen(capture->path, "w+b");
  if (!capture->stream)
    return 0;
  fflush(stdout);
  fflush(stderr);
  capture->saved_stdout = test_fd_dup(fileno(stdout));
  capture->saved_stderr = test_fd_dup(fileno(stderr));
  int stdout_redirected = 0;
  int stderr_redirected = 0;
  if (capture->saved_stdout >= 0 && capture->saved_stderr >= 0) {
    stdout_redirected =
        test_fd_dup2(fileno(capture->stream), fileno(stdout)) >= 0;
    if (stdout_redirected)
      stderr_redirected =
          test_fd_dup2(fileno(capture->stream), fileno(stderr)) >= 0;
  }
  if (!stdout_redirected || !stderr_redirected) {
    if (stdout_redirected && capture->saved_stdout >= 0)
      test_fd_dup2(capture->saved_stdout, fileno(stdout));
    if (stderr_redirected && capture->saved_stderr >= 0)
      test_fd_dup2(capture->saved_stderr, fileno(stderr));
    if (capture->saved_stdout >= 0)
      test_fd_close(capture->saved_stdout);
    if (capture->saved_stderr >= 0)
      test_fd_close(capture->saved_stderr);
    fclose(capture->stream);
    remove(capture->path);
    memset(capture, 0, sizeof(*capture));
    capture->saved_stdout = capture->saved_stderr = -1;
    return 0;
  }
  return 1;
}

static int failure_marker_line(const char *line) {
  return line && (strstr(line, "[✗/✗/✗]") || strstr(line, "[x/x/x]"));
}

static int failure_summary_line(const char *line) {
  if (!line)
    return 0;
  return strncmp(line, "Total:", 6) == 0 ||
         strncmp(line, "Peak fixture RSS:", 18) == 0 ||
         strstr(line, "Failure Replay") != NULL ||
         strstr(line, "failure(s)") != NULL ||
         strstr(line, "replaying ") != NULL ||
         strstr(line, "[debug] replaying") != NULL ||
         strstr(line, "[debug] diagnostic artifacts:") != NULL ||
         strstr(line, "[debug] core_pattern=") != NULL ||
         strstr(line, "no debugger found") != NULL ||
         strncmp(line, "  [trace]", 9) == 0 ||
         strncmp(line, "  [debugger]", 12) == 0 ||
         strncmp(line, "    trace:", 10) == 0 ||
         strncmp(line, "    artifacts:", 14) == 0 ||
         strncmp(line, "    emit:", 9) == 0 ||
         strstr(line, "[test] killed") != NULL ||
         strstr(line, "[wait] ") != NULL;
}

static void failure_output_capture_end(FailureOutputCapture *capture) {
  if (!capture->stream)
    return;
  fflush(stdout);
  fflush(stderr);
  test_fd_dup2(capture->saved_stdout, fileno(stdout));
  test_fd_dup2(capture->saved_stderr, fileno(stderr));
  test_fd_close(capture->saved_stdout);
  test_fd_close(capture->saved_stderr);
  rewind(capture->stream);

  char line[8192];
  int capturing = 0;
  while (fgets(line, sizeof(line), capture->stream)) {
    if (strncmp(line, "[replay output]", 15) == 0) {
      capturing = 1;
      continue;
    }
    if (capturing && !failure_marker_line(line))
      continue;
    if (failure_marker_line(line)) {
      fputs(line, stdout);
      capturing = 0;
      continue;
    }
    if (failure_summary_line(line))
      fputs(line, stdout);
  }
  fclose(capture->stream);
  remove(capture->path);
  capture->stream = NULL;
}
typedef struct {
  int tests;
  int passed;
  int sum_ms;
  int max_ms;
} SuiteStats;

typedef struct {
  char *path;
  int ms;
  const char *suite;
  const char *status;
} TimingRow;

typedef struct {
  TimingRow *items;
  size_t len;
  size_t cap;
} TimingVec;

static int timing_row_cmp_desc(const void *a, const void *b) {
  const TimingRow *ta = (const TimingRow *)a;
  const TimingRow *tb = (const TimingRow *)b;
  if (tb->ms == ta->ms)
    return 0;
  return (tb->ms > ta->ms) ? 1 : -1;
}

typedef struct {
  char *path;
  uint64_t sig;
  char *inputs;
  int ok;
  int dur_ms;
  int pending;
} CacheRow;

typedef struct {
  CacheRow *items;
  size_t len;
  size_t cap;
  size_t *ht_slot;
  size_t ht_cap;
  size_t ht_len;
} CacheDb;

static void cache_save(CacheDb *db, const char *path);

static uint32_t cache_hash_path(const char *s) { return ny_hash32_cstr(s); }

static void cache_ht_rehash(CacheDb *db) {
  size_t nc = db->ht_cap ? db->ht_cap * 2 : 512;
  while (nc <= db->len * 2 && nc <= SIZE_MAX / 2)
    nc *= 2;
  size_t *slots = malloc(nc * sizeof(*slots));
  if (!slots)
    return;
  for (size_t i = 0; i < nc; ++i)
    slots[i] = SIZE_MAX;
  size_t mask = nc - 1;
  for (size_t item = 0; item < db->len; ++item) {
    size_t pos = cache_hash_path(db->items[item].path) & mask;
    for (size_t probe = 0; probe < nc; ++probe) {
      if (slots[pos] == SIZE_MAX) {
        slots[pos] = item;
        break;
      }
      pos = (pos + 1) & mask;
    }
  }
  free(db->ht_slot);
  db->ht_slot = slots;
  db->ht_cap = nc;
  db->ht_len = db->len;
}

static void cache_ht_ensure(CacheDb *db) {
  if (!db->ht_slot || (db->ht_len + 1) * 2 >= db->ht_cap)
    cache_ht_rehash(db);
}

static size_t cache_ht_find(const CacheDb *db, const char *path) {
  if (!db->ht_slot || !db->ht_cap)
    return SIZE_MAX;
  size_t mask = db->ht_cap - 1;
  size_t pos = cache_hash_path(path) & mask;
  for (size_t probe = 0; probe < db->ht_cap; ++probe) {
    size_t item = db->ht_slot[pos];
    if (item == SIZE_MAX)
      return SIZE_MAX;
    if (item < db->len && strcmp(db->items[item].path, path) == 0)
      return item;
    pos = (pos + 1) & mask;
  }
  return SIZE_MAX;
}

static void cache_ht_insert(CacheDb *db, size_t item) {
  if (!db->ht_slot || item >= db->len)
    return;
  size_t mask = db->ht_cap - 1;
  size_t pos = cache_hash_path(db->items[item].path) & mask;
  for (size_t probe = 0; probe < db->ht_cap; ++probe) {
    if (db->ht_slot[pos] == SIZE_MAX) {
      db->ht_slot[pos] = item;
      db->ht_len++;
      return;
    }
    pos = (pos + 1) & mask;
  }
}

static void timings_push(TimingVec *v, const char *path, int ms,
                         const char *suite, const char *status) {
  if (v->len == v->cap) {
    size_t nc = v->cap ? v->cap * 2 : 64;
    TimingRow *p = (TimingRow *)realloc(v->items, nc * sizeof(TimingRow));
    if (!p)
      return;
    v->items = p;
    v->cap = nc;
  }
  v->items[v->len].path = strdup(path ? path : "");
  v->items[v->len].ms = ms;
  v->items[v->len].suite = suite;
  v->items[v->len].status = status ? status : "pass";
  if (v->items[v->len].path)
    v->len++;
}

static void timing_profile_write(FILE *f, const SuiteStats *suites,
                                 const TimingVec *timings) {
  static const char *names[] = {"Benchmark", "Runtime", "Native", "Interop",
                                "Repl", "Probe", "Error", "Std"};
  size_t pass = 0, fail = 0, timeout = 0, skip = 0;
  for (size_t i = 0; i < timings->len; ++i) {
    const char *status = timings->items[i].status;
    if (status && !strcmp(status, "skip")) ++skip;
    else if (status && !strcmp(status, "timeout")) ++timeout;
    else if (status && !strcmp(status, "fail")) ++fail;
    else ++pass;
  }
  fprintf(f, "{\n  \"version\": 1,\n"
             "  \"counts\": {\"pass\": %zu, \"fail\": %zu, \"timeout\": %zu, "
             "\"skip\": %zu},\n  \"suites\": {\n", pass, fail, timeout, skip);
  for (size_t i = 0; i < 8; ++i) {
    const SuiteStats *s = &suites[i];
    fprintf(f, "    \"%s\": {\"tests\": %d, \"passed\": %d, \"sum_ms\": %d, "
               "\"max_ms\": %d}%s\n", names[i], s->tests, s->passed, s->sum_ms,
            s->max_ms, i < 7 ? "," : "");
  }
  fprintf(f, "  },\n  \"timings\": [\n");
  for (size_t i = 0; i < timings->len; ++i) {
    const TimingRow *t = &timings->items[i];
    fprintf(f, "    {\"path\": \"%s\", \"ms\": %d, \"suite\": \"%s\", "
               "\"status\": \"%s\"}%s\n",
            t->path ? t->path : "", t->ms, t->suite ? t->suite : "",
            t->status ? t->status : "pass", i + 1 < timings->len ? "," : "");
  }
  fprintf(f, "  ]\n}\n");
}

static char *timing_profile_worker(const SuiteStats *suites,
                                   const TimingVec *timings) {
  if (timings->len > 100000) return NULL;
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  int ok = 1;
  for (size_t i = 0; ok && i < 8; ++i) {
    const SuiteStats *s = &suites[i];
    ok = ny_read_decimal(batch, s->tests) && ny_read_decimal(batch, s->passed) &&
         ny_read_decimal(batch, s->sum_ms) && ny_read_decimal(batch, s->max_ms);
  }
  for (size_t i = 0; ok && i < timings->len; ++i) {
    const TimingRow *t = &timings->items[i];
    ok = ny_read_field(batch, t->path) && ny_read_decimal(batch, t->ms) &&
         ny_read_field(batch, t->suite) && ny_read_field(batch, t->status);
  }
  FILE *reference = ok ? tmpfile() : NULL;
  char *out = NULL;
  if (reference) {
    timing_profile_write(reference, suites, timings);
    out = ny_read_verified(batch, "timing-profile", reference);
    fclose(reference);
  }
  fclose(batch);
  return out;
}

static int timing_worker_order(TimingVec *v) {
  if (v->len < 2 || v->len > 100000) return 0;
  FILE *batch = ny_read_begin();
  if (!batch) return 0;
  int ok = 1;
  for (size_t i = 0; ok && i < v->len; ++i) {
    char ms[32];
    snprintf(ms, sizeof(ms), "%d", v->items[i].ms);
    ok = ny_read_field(batch, ms);
  }
  ok = ok && ny_read_order(batch, "timing-order", v->items, v->len,
                           sizeof(*v->items), timing_row_cmp_desc);
  fclose(batch);
  return ok;
}

static void timings_free(TimingVec *v) {
  for (size_t i = 0; i < v->len; i++)
    free(v->items[i].path);
  free(v->items);
}

static void sv_push_unique(StrVec *v, const char *s) {
  if (!v || !s)
    return;
  for (size_t i = 0; i < v->len; i++) {
    if (strcmp(v->items[i], s) == 0)
      return;
  }
  sv_push(v, s);
}

static void cache_set(CacheDb *db, const char *path, uint64_t sig, int ok,
                      int dur_ms, const char *inputs) {
  cache_ht_ensure(db);
  size_t existing = cache_ht_find(db, path);
  if (existing != SIZE_MAX) {
    free(db->items[existing].inputs);
    db->items[existing].inputs = strdup(inputs ? inputs : "");
    db->items[existing].sig = sig;
    db->items[existing].ok = ok;
    db->items[existing].dur_ms = dur_ms;
    db->items[existing].pending = 0;
    return;
  }
  if (db->len == db->cap) {
    size_t nc = db->cap ? db->cap * 2 : 256;
    CacheRow *p = (CacheRow *)realloc(db->items, nc * sizeof(CacheRow));
    if (!p)
      return;
    db->items = p;
    db->cap = nc;
  }
  db->items[db->len].path = strdup(path ? path : "");
  if (!db->items[db->len].path)
    return;
  db->items[db->len].inputs = strdup(inputs ? inputs : "");
  db->items[db->len].sig = sig;
  db->items[db->len].ok = ok;
  db->items[db->len].dur_ms = dur_ms;
  db->items[db->len].pending = 0;
  db->len++;
  cache_ht_insert(db, db->len - 1);
}

static CacheRow *cache_find(CacheDb *db, const char *path) {
  cache_ht_ensure(db);
  size_t item = cache_ht_find(db, path);
  return item == SIZE_MAX ? NULL : &db->items[item];
}

static void cache_free(CacheDb *db) {
  for (size_t i = 0; i < db->len; i++) {
    free(db->items[i].path);
    free(db->items[i].inputs);
  }
  free(db->items);
  free(db->ht_slot);
}

static int is_dir(const char *path) {
  struct stat st;
  return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

/*
 * Test paths are allowed to be materialized under a temporary root.  Keep
 * suite selection independent of that root so reorganizing etc/labs/tests does not
 * silently turn explicit fixtures into an unselected stdlib bucket.
 * Fixture paths come back from the Windows directory walk with a mix of '/'
 * and '\\'; every fixed-path comparison below must not care which one it is.
 */
static int test_path_char_eq(char a, char b) {
  if (a == '\\')
    a = '/';
  if (b == '\\')
    b = '/';
  return a == b;
}

static int test_path_prefix(const char *path, const char *prefix) {
  while (*prefix) {
    if (!*path || !test_path_char_eq(*path, *prefix))
      return 0;
    path++;
    prefix++;
  }
  return 1;
}

static int test_path_eq(const char *path, const char *lit) {
  return path && lit && test_path_prefix(path, lit) &&
         strlen(path) == strlen(lit);
}

static int test_path_in(const char *path, const char *root) {
  if (!path || !root)
    return 0;
  static const char marker[] = "etc/labs/tests/";
  for (const char *p = path; *p; p++) {
    if (test_path_prefix(p, marker))
      return test_path_prefix(p + sizeof(marker) - 1, root);
  }
  return 0;
}

typedef enum {
  TEST_DOMAIN_AUTO,
  TEST_DOMAIN_BENCHMARK,
  TEST_DOMAIN_RUNTIME,
  TEST_DOMAIN_NATIVE,
  TEST_DOMAIN_INTEROP,
  TEST_DOMAIN_ERROR,
  TEST_DOMAIN_PROBE,
  TEST_DOMAIN_REPL,
  TEST_DOMAIN_STDLIB
} TestDomain;

/*
 * Fixture metadata is the routing contract; paths are only a fallback for
 * legacy fixtures. `suite` is explicit, while `family` preserves existing
 * category metadata without forcing duplicate suite declarations everywhere.
 */
static char *test_domain_label(const char *path) {
  if (!shape_path_is_nshape(path)) return NULL;
  char *suite = shape_meta_string(path, "suite");
  return suite ? suite : shape_meta_string(path, "family");
}

static TestDomain test_label_domain(const char *value) {
  TestDomain domain = TEST_DOMAIN_AUTO;
  if (value) {
    if (strcmp(value, "benchmark") == 0 ||
        strncmp(value, "benchmark/", 10) == 0)
      domain = TEST_DOMAIN_BENCHMARK;
    else if (strcmp(value, "runtime") == 0 ||
             strncmp(value, "runtime/", 8) == 0)
      domain = TEST_DOMAIN_RUNTIME;
    else if (strcmp(value, "interop") == 0 ||
             strncmp(value, "interop/", 8) == 0 ||
             strncmp(value, "compiler/interop/", 17) == 0)
      domain = TEST_DOMAIN_INTEROP;
    else if (strcmp(value, "error") == 0 ||
             strncmp(value, "compiler-errors/", 16) == 0 ||
             strncmp(value, "verification/errors/", 20) == 0)
      domain = TEST_DOMAIN_ERROR;
    else if (strcmp(value, "probe") == 0 || strcmp(value, "probe-suite") == 0 ||
             strncmp(value, "probe/", 6) == 0 ||
             strncmp(value, "probe-", 6) == 0 ||
             strncmp(value, "verification/probes/", 20) == 0)
      domain = TEST_DOMAIN_PROBE;
    else if (strcmp(value, "repl") == 0 || strncmp(value, "repl/", 5) == 0 ||
             strstr(value, "/repl") != NULL)
      domain = TEST_DOMAIN_REPL;
    else if (strcmp(value, "stdlib") == 0)
      domain = TEST_DOMAIN_STDLIB;
    else if (strcmp(value, "native") == 0 ||
             strncmp(value, "native-", 7) == 0 ||
             strcmp(value, "runtime-native") == 0 ||
             strcmp(value, "runtime-sanitize") == 0 ||
             strncmp(value, "compiler/", 9) == 0 ||
             strncmp(value, "verification/oracle/", 20) == 0)
      domain = TEST_DOMAIN_NATIVE;
  }
  return domain;
}

static TestDomain test_metadata_domain(const char *path) {
  char *label = test_domain_label(path);
  TestDomain domain = test_label_domain(label);
  free(label);
  return domain;
}

static int *test_route_batch(const StrVec *files, size_t count) {
  if (!count || count > 100000) return NULL;
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  int ok = 1;
  for (size_t i = 0; ok && i < count; ++i) {
    const char *path = files->items[i];
    int shape = shape_path_is_nshape(path);
    char *label = test_domain_label(path);
    int fallback = shape && test_label_domain(label) == TEST_DOMAIN_AUTO;
    char *family = fallback ? shape_meta_string(path, "family") : NULL;
    char *generator = fallback ? shape_meta_string(path, "generator") : NULL;
    char *backend = fallback ? shape_meta_string(path, "backend") : NULL;
    ok = ny_read_field(batch, path) && ny_read_field(batch, shape ? "1" : "0") &&
         ny_read_field(batch, label) && ny_read_field(batch, family) &&
         ny_read_field(batch, generator) && ny_read_field(batch, backend);
    free(label);
    free(family);
    free(generator);
    free(backend);
  }
  int *routes = ok ? ny_read_numbers(batch, "test-route", count) : NULL;
  fclose(batch);
  return routes;
}

static int test_path_is_language_domain(const char *path) {
  TestDomain domain = test_metadata_domain(path);
  if (domain == TEST_DOMAIN_ERROR || domain == TEST_DOMAIN_RUNTIME)
    return 1;
  return test_path_in(path, "lang/errors/") ||
         (test_path_in(path, "lang/") && !test_path_in(path, "lang/interop/"));
}

static int test_path_is_runtime_domain(const char *path) {
  TestDomain domain = test_metadata_domain(path);
  return domain == TEST_DOMAIN_RUNTIME || (path && strstr(path, ".test.ny:")) ||
         test_path_in(path, "lang/concurrency/") ||
         test_path_in(path, "lang/execution/") ||
         test_path_in(path, "lang/memory/") ||
         test_path_in(path, "lang/values/");
}

static int test_path_is_benchmark(const char *path) {
  return test_metadata_domain(path) == TEST_DOMAIN_BENCHMARK ||
         test_path_in(path, "bench/");
}

/*
 * Collect every top-level `shape X {` block name in an .nshape file.
 * Returns the names in the order they appear, or 0 when the file has no
 * named shapes (single implicit shape / plain nshape).
 */
static size_t shape_names_in_file(const char *path, StrVec *names) {
  if (!path || !names)
    return 0;
  /*
   * Shape names, metadata and embedded sources can occur beyond the
   * diagnostic excerpt limit in read_small_file.
   */
  char *data = read_whole_file(path);
  if (!data)
    return 0;
  size_t data_len = strlen(data);
  size_t count = 0;
  const char *end = data + data_len;
  const char *line = data;
  bool in_heredoc = false;
  char heredoc_marker[64] = {0};
  size_t heredoc_len = 0;
  while (line < end) {
    const char *line_end = memchr(line, '\n', (size_t)(end - line));
    if (!line_end)
      line_end = end;
    const char *s = line;
    while (s < line_end && (*s == ' ' || *s == '\t' || *s == '\r'))
      s++;

    if (in_heredoc) {
      const char *trim_end = line_end;
      while (trim_end > s && (trim_end[-1] == ' ' || trim_end[-1] == '\t' ||
                              trim_end[-1] == '\r'))
        trim_end--;
      if ((size_t)(trim_end - s) == heredoc_len &&
          memcmp(s, heredoc_marker, heredoc_len) == 0) {
        in_heredoc = false;
        heredoc_marker[0] = '\0';
        heredoc_len = 0;
      }
      line = line_end < end ? line_end + 1 : end;
      continue;
    }

    /*
     * Skip embedded source, where ordinary Ny declarations may also use
     * the word `shape` (for example, a struct declaration).
     */
    if ((size_t)(line_end - s) >= 6 && memcmp(s, "source", 6) == 0 &&
        (s + 6 == line_end || isspace((unsigned char)s[6]))) {
      const char *lt = ny_memmem(s, (size_t)(line_end - s), "<<", 2);
      if (lt) {
        const char *m = lt + 2;
        while (m < line_end && (*m == ' ' || *m == '\t'))
          m++;
        char quote = 0;
        if (m < line_end && (*m == '\'' || *m == '"'))
          quote = *m++;
        const char *ms = m;
        while (
            m < line_end &&
            (quote ? *m != quote : (*m != ' ' && *m != '\t' && *m != '\r'))) {
          m++;
        }
        if (m > ms && (size_t)(m - ms) < sizeof(heredoc_marker)) {
          heredoc_len = (size_t)(m - ms);
          memmove(heredoc_marker, ms, heredoc_len);
          heredoc_marker[heredoc_len] = '\0';
          in_heredoc = true;
        }
      }
      line = line_end < end ? line_end + 1 : end;
      continue;
    }

    if ((size_t)(line_end - s) >= 6 && memcmp(s, "shape ", 6) == 0) {
      const char *q = s + 6;
      const char *ns = q;
      while (q < line_end &&
             (isalnum((unsigned char)*q) || *q == '_' || *q == '-'))
        q++;
      if (q > ns) {
        size_t name_len = (size_t)(q - ns);
        while (q < line_end && (*q == ' ' || *q == '\t'))
          q++;
        if (q < line_end && *q == '{') {
          char *name = (char *)malloc(name_len + 1);
          if (name) {
            memmove(name, ns, name_len);
            name[name_len] = '\0';
            size_t before = names->len;
            sv_push_owned(names, name);
            if (names->len != before)
              count++;
          }
        }
      }
    }
    line = line_end < end ? line_end + 1 : end;
  }
  free(data);
  return count;
}

/*
 * Expand discovered .nshape files into per-shape test entries.  A file with
 * more than one `shape X {` block becomes one entry per shape, addressed as
 * `path:shape`; single-shape and .ny files stay untouched.
 */
static void expand_multi_shape_files(StrVec *files) {
  StrVec out = {0};
  for (size_t i = 0; i < files->len; i++) {
    const char *p = files->items[i];
    if (!nyt_ends_with(p, ".nshape")) {
      sv_push(&out, p);
      continue;
    }
    StrVec names = {0};
    size_t n = shape_names_in_file(p, &names);
    if (n <= 1) {
      sv_free(&names);
      sv_push(&out, p);
      continue;
    }
    for (size_t k = 0; k < names.len; k++) {
      size_t entry_len = strlen(p) + strlen(names.items[k]) + 2;
      char *entry = (char *)malloc(entry_len);
      if (entry) {
        snprintf(entry, entry_len, "%s:%s", p, names.items[k]);
        sv_push_owned(&out, entry);
      }
    }
    sv_free(&names);
  }
  sv_free(files);
  *files = out;
}

#ifdef _WIN32
typedef HANDLE ny_test_proc_t;
#define NY_TEST_PROC_INVALID NULL

static int ny_test_proc_valid(ny_test_proc_t p) { return p != NULL; }
static int ny_test_proc_eq(ny_test_proc_t a, ny_test_proc_t b) {
  return a == b;
}
static void ny_test_proc_close(ny_test_proc_t p) {
  if (p)
    CloseHandle(p);
}

static int ny_cmd_append(char **buf, size_t *len, size_t *cap, const char *s,
                         size_t n) {
  if (*len + n + 1 > *cap) {
    size_t nc = *cap ? *cap * 2 : 256;
    while (*len + n + 1 > nc)
      nc *= 2;
    char *p = (char *)realloc(*buf, nc);
    if (!p)
      return 0;
    *buf = p;
    *cap = nc;
  }
  memmove(*buf + *len, s, n);
  *len += n;
  (*buf)[*len] = '\0';
  return 1;
}

static int ny_cmd_append_char(char **buf, size_t *len, size_t *cap, char c) {
  return ny_cmd_append(buf, len, cap, &c, 1);
}

static int ny_cmd_append_arg(char **buf, size_t *len, size_t *cap,
                             const char *arg) {
  const char *s = arg ? arg : "";
  int quote = *s == '\0';
  for (const char *p = s; *p; p++) {
    if (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r' || *p == '"') {
      quote = 1;
      break;
    }
  }
  if (*len > 0 && !ny_cmd_append_char(buf, len, cap, ' '))
    return 0;
  if (!quote)
    return ny_cmd_append(buf, len, cap, s, strlen(s));
  if (!ny_cmd_append_char(buf, len, cap, '"'))
    return 0;
  size_t slashes = 0;
  for (const char *p = s; *p; p++) {
    if (*p == '\\') {
      slashes++;
      continue;
    }
    if (*p == '"') {
      for (size_t i = 0; i < slashes * 2 + 1; i++)
        if (!ny_cmd_append_char(buf, len, cap, '\\'))
          return 0;
      slashes = 0;
      if (!ny_cmd_append_char(buf, len, cap, '"'))
        return 0;
      continue;
    }
    while (slashes > 0) {
      if (!ny_cmd_append_char(buf, len, cap, '\\'))
        return 0;
      slashes--;
    }
    if (!ny_cmd_append_char(buf, len, cap, *p))
      return 0;
  }
  for (size_t i = 0; i < slashes * 2; i++)
    if (!ny_cmd_append_char(buf, len, cap, '\\'))
      return 0;
  return ny_cmd_append_char(buf, len, cap, '"');
}

static char *ny_test_build_cmdline(char *const argv[]) {
  char *cmd = NULL;
  size_t len = 0, cap = 0;
  for (int i = 0; argv && argv[i]; i++) {
    if (!ny_cmd_append_arg(&cmd, &len, &cap, argv[i])) {
      free(cmd);
      return NULL;
    }
  }
  return cmd ? cmd : strdup("");
}

#ifdef _WIN32
static int ny_test_path_has_sep(const char *path) {
  return path && (strchr(path, '/') || strchr(path, '\\'));
}

static int ny_test_file_exists(const char *path) {
  DWORD attr = GetFileAttributesA(path);
  return attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY);
}

static const char *ny_test_resolve_app(char *arg0, char *buf, size_t buf_sz) {
  if (!arg0 || !*arg0 || !ny_test_path_has_sep(arg0))
    return NULL;
  snprintf(buf, buf_sz, "%s", arg0);
  if (ny_test_file_exists(buf))
    return buf;
  const char *slash = strrchr(arg0, '/');
  const char *backslash = strrchr(arg0, '\\');
  const char *base = slash;
  if (!base || (backslash && backslash > base))
    base = backslash;
  base = base ? base + 1 : arg0;
  if (!strchr(base, '.')) {
    snprintf(buf, buf_sz, "%s.exe", arg0);
    if (ny_test_file_exists(buf))
      return buf;
  }
  return NULL;
}
#endif

static ny_test_proc_t ny_test_spawn_argv(char *const argv[],
                                         const char *output_path, int quiet,
                                         int fixture_mode) {
  char app_buf[PATH_MAX];
  const char *app =
      ny_test_resolve_app(argv ? argv[0] : NULL, app_buf, sizeof(app_buf));
  char *cmd = ny_test_build_cmdline(argv);
  if (!cmd)
    return NY_TEST_PROC_INVALID;
  STARTUPINFOA si;
  PROCESS_INFORMATION pi;
  memset(&si, 0, sizeof(si));
  memset(&pi, 0, sizeof(pi));
  si.cb = sizeof(si);
  SECURITY_ATTRIBUTES sa;
  memset(&sa, 0, sizeof(sa));
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = TRUE;
  HANDLE out = NULL;
  BOOL inherit = FALSE;
  if (output_path || quiet) {
    const char *path = output_path ? output_path : "NUL";
    DWORD disposition = output_path ? CREATE_ALWAYS : OPEN_EXISTING;
    out = CreateFileA(path, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                      &sa, disposition, FILE_ATTRIBUTE_NORMAL, NULL);
    if (out == INVALID_HANDLE_VALUE) {
      if (output_path) {
        free(cmd);
        return NY_TEST_PROC_INVALID;
      }
      out = NULL;
    } else {
      si.dwFlags |= STARTF_USESTDHANDLES;
      si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
      si.hStdOutput = out;
      si.hStdError = out;
      inherit = TRUE;
    }
  }
  const char *old_test_mode = getenv("NYTRIX_TEST_MODE");
  char *saved_test_mode = old_test_mode ? strdup(old_test_mode) : NULL;
  int had_test_mode = old_test_mode != NULL;
  if (fixture_mode)
    ny_setenv("NYTRIX_TEST_MODE", "1", 1);
  apply_test_child_env(0);
  BOOL ok =
      CreateProcessA(app, cmd, NULL, NULL, inherit, 0, NULL, NULL, &si, &pi);
  if (fixture_mode) {
    if (had_test_mode)
      ny_setenv("NYTRIX_TEST_MODE", saved_test_mode ? saved_test_mode : "", 1);
    else
      ny_unsetenv("NYTRIX_TEST_MODE");
  }
  free(saved_test_mode);
  free(cmd);
  if (out)
    CloseHandle(out);
  if (!ok)
    return NY_TEST_PROC_INVALID;
  CloseHandle(pi.hThread);
  return pi.hProcess;
}

static int ny_test_wait_rc(ny_test_proc_t proc, int timeout_sec,
                           int *timed_out) {
  if (timed_out)
    *timed_out = 0;
  DWORD wait_ms = timeout_sec > 0 ? (DWORD)timeout_sec * 1000u : INFINITE;
  DWORD wr = WaitForSingleObject(proc, wait_ms);
  if (wr == WAIT_TIMEOUT) {
    if (timed_out)
      *timed_out = 1;
    TerminateProcess(proc, NY_TEST_TIMEOUT_RC);
    WaitForSingleObject(proc, INFINITE);
    return NY_TEST_TIMEOUT_RC;
  }
  if (wr != WAIT_OBJECT_0)
    return 127;
  DWORD code = 127;
  if (!GetExitCodeProcess(proc, &code))
    return 127;
  return (int)code;
}

static int ny_test_poll_done(ny_test_proc_t proc, int *status) {
  DWORD code = STILL_ACTIVE;
  if (!GetExitCodeProcess(proc, &code))
    return -1;
  if (code == STILL_ACTIVE)
    return 0;
  if (status)
    *status = (int)code;
  return 1;
}

#else
typedef pid_t ny_test_proc_t;
#define NY_TEST_PROC_INVALID ((pid_t) - 1)

static int ny_test_proc_valid(ny_test_proc_t p) { return p > 0; }
static int ny_test_proc_eq(ny_test_proc_t a, ny_test_proc_t b) {
  return a == b;
}
static void ny_test_proc_close(ny_test_proc_t p) { (void)p; }
#endif
static void trim_inplace(char *s);
static void error_meta_free(char *flags, char *expect);
static void read_error_meta(const char *path, char **flags_out,
                            char **expect_out);
static int split_words(char *s, char **out, int max);
static char *read_small_file(const char *path);
static int run_debug_argv(char *const argv[], int timeout_sec,
                          int use_path_lookup);
static int run_debug_argv_with_host_ldflags(char *const argv[],
                                            int timeout_sec,
                                            int use_path_lookup);
static int test_env_truthy(const char *name);

static bool test_collect_native(const char *root, StrVec *out,
                                bool benchmarks_only);
static bool bench_line_contains(const char *line, size_t len, const char *text);

#include "cmd/tools/dev/test/elf.c"

static int test_env_truthy(const char *name) {
  return ny_env_flag(name, false) ? 1 : 0;
}

static int test_env_falsey(const char *name) {
  const char *v = getenv(name);
  if (!v || !*v)
    return 0;
  return strcmp(v, "0") == 0 || strcmp(v, "false") == 0 ||
         strcmp(v, "off") == 0 || strcmp(v, "no") == 0;
}

static void test_setenv_default(const char *name, const char *value) {
  if (!getenv(name))
    ny_setenv(name, value, 0);
}

static int test_ascii_symbols(void) { return ny_ui_ascii(); }

static const char *test_symbol(const char *sym) {
  if (!test_ascii_symbols() || !sym)
    return sym ? sym : "-";
  if (strcmp(sym, "✓") == 0)
    return "+";
  if (strcmp(sym, "✗") == 0)
    return "x";
  return sym;
}

static int make_test_capture_tmp(char *tmp, size_t tmp_len,
                                 const char *prefix) {
  if (!tmp || tmp_len == 0)
    return -1;
#ifdef _WIN32
  char tmp_dir[PATH_MAX];
  DWORD tmp_dir_len = GetTempPathA((DWORD)sizeof(tmp_dir), tmp_dir);
  if (tmp_dir_len == 0 || tmp_dir_len >= sizeof(tmp_dir))
    snprintf(tmp_dir, sizeof(tmp_dir), ".\\");
  static volatile LONG tmp_seq = 0;
  LONG seq = InterlockedIncrement((volatile LONG *)&tmp_seq);
  snprintf(tmp, tmp_len, "%sny-%s-%lu-%lu-%ld.log", tmp_dir,
           prefix ? prefix : "test", (unsigned long)GetCurrentProcessId(),
           (unsigned long)GetTickCount(), (long)seq);
  return 0;
#else
  snprintf(tmp, tmp_len, "%s/ny-%s-%ld-XXXXXX", nyt_temp_dir(),
           prefix ? prefix : "test", (long)getpid());
  return mkstemp(tmp);
#endif
}

/*
 * Create a pathname for a child process to open, without keeping the
 * mkstemp descriptor in the long-lived test/benchmark runner.
 */
static int make_test_capture_path(char *tmp, size_t tmp_len,
                                  const char *prefix) {
  int fd = make_test_capture_tmp(tmp, tmp_len, prefix);
  if (fd < 0)
    return -1;
#ifndef _WIN32
  close(fd);
#endif
  return 0;
}

static void print_captured_test_output(const char *label, const char *path,
                                       const char *tmp) {
  if (!tmp || !*tmp)
    return;
  char *out = read_small_file(tmp);
  if (!out || !*out) {
    free(out);
    return;
  }
  printf("%s[%s]%s %s\n", nyt_clr(NYT_GRAY), label ? label : "test output",
         nyt_clr(NYT_RESET), disp_path(path));
  /*
   * Replay content: style the plain-fprintf failure lines (✗ results,
   * verify repros) the compiler emits without color support.
   */
  if (label && strncmp(label, "replay output", 13) == 0 && color_enabled()) {
    char *rp = out;
    while (rp && *rp) {
      char *nl = strchr(rp, '\n');
      size_t ll = nl ? (size_t)(nl - rp) : strlen(rp);
      const char *lc = "";
      if (ll >= 3 && strncmp(rp, "\xe2\x9c\x97", 3) == 0)
        lc = "\033[1;31m";
      else if (ll >= 12 && strncmp(rp, "native NYIR:", 12) == 0)
        lc = "\033[33m";
      else if (ll >= 13 && strncmp(rp, "nyir <failed>", 13) == 0)
        lc = "\033[33m";
      fprintf(stdout, "%.*s%s\n", (int)ll, rp, lc[0] ? "\033[0m" : "");
      if (!nl)
        break;
      rp = nl + 1;
    }
    free(out);
    return;
  }
  /*
   * A failing fixture can dump pages of compiler traces.  The tail holds the
   * assertion; the complete log stays in the diagnostics directory.
   */
  size_t n = strlen(out);
  const char *verbose = getenv("NYTRIX_TEST_VERBOSE");
  const char *start = out;
  if (!(verbose && *verbose && *verbose != '0')) {
    size_t lines = 0;
    for (size_t i = n; i > 0; --i) {
      if (out[i - 1] == '\n' && ++lines > NY_TEST_FAILURE_TAIL_LINES) {
        start = out + i;
        printf("  ... %zu bytes omitted; NYTRIX_TEST_VERBOSE=1 shows all\n",
               (size_t)(start - out));
        break;
      }
    }
  }
  fputs(start, stdout);
  if (n == 0 || out[n - 1] != '\n')
    putchar('\n');
  free(out);
}

typedef struct {
  char headline[1024];
  int headline_score;
  char first_frame[256];
  char last_frame[256];
  int frame_count;
} CompactDebugSummary;

static void compact_debug_plain(char *line) {
  if (!line)
    return;
  char *r = line;
  char *w = line;
  while (*r) {
    if ((unsigned char)r[0] == 0x1b && r[1] == '[') {
      r += 2;
      while (*r && !isalpha((unsigned char)*r) && *r != '@')
        r++;
      if (*r)
        r++;
      continue;
    }
    *w++ = *r++;
  }
  *w = '\0';
  trim_inplace(line);
}

static int compact_debug_headline_score(const char *line) {
  if (!line || !*line)
    return 0;
  if (strstr(line, "SegmentationFault") || strstr(line, "Segmentation fault"))
    return 100;
  if (strstr(line, "AbortError"))
    return 95;
  if (strstr(line, "PanicError"))
    return 90;
  if (strstr(line, "Nytrix assertion failed") ||
      strstr(line, "Assertion failed"))
    return 88;
  if (strstr(line, "timeout") || strstr(line, "timed out"))
    return 82;
  if (strstr(line, "Error:"))
    return 75;
  return 0;
}

static void compact_debug_frame_name(const char *line, char *out, size_t cap) {
  if (!out || cap == 0)
    return;
  out[0] = '\0';
  if (!line)
    return;
  const char *name = strstr(line, " in ");
  name = name ? name + 4 : line;
  snprintf(out, cap, "%s", name);
  if (strlen(out) > 220) {
    out[217] = '.';
    out[218] = '.';
    out[219] = '.';
    out[220] = '\0';
  }
}

static void compact_debug_note_line(CompactDebugSummary *summary,
                                    const char *input) {
  if (!summary || !input)
    return;
  char line[8192];
  snprintf(line, sizeof(line), "%s", input);
  compact_debug_plain(line);
  if (!*line)
    return;

  int repeated = 0;
  if (sscanf(line, "... previous frame repeated %d", &repeated) == 1) {
    if (repeated > 0)
      summary->frame_count += repeated;
    return;
  }
  if (strncmp(line, "at ", 3) == 0) {
    char frame[256];
    compact_debug_frame_name(line, frame, sizeof(frame));
    if (!summary->first_frame[0])
      snprintf(summary->first_frame, sizeof(summary->first_frame), "%s", frame);
    snprintf(summary->last_frame, sizeof(summary->last_frame), "%s", frame);
    summary->frame_count++;
    return;
  }

  int score = compact_debug_headline_score(line);
  if (score > summary->headline_score) {
    summary->headline_score = score;
    snprintf(summary->headline, sizeof(summary->headline), "%s", line);
  }
}

static void compact_debug_print_summary(const char *label, const char *path,
                                        const char *tmp, int rc) {
  CompactDebugSummary summary;
  memset(&summary, 0, sizeof(summary));
  if (tmp && *tmp) {
    char *out = read_small_file(tmp);
    if (out) {
      char *save = NULL;
      for (char *line = strtok_r(out, "\n", &save); line;
           line = strtok_r(NULL, "\n", &save))
        compact_debug_note_line(&summary, line);
      free(out);
    }
  }
  printf("  %s[%s]%s %s · %s=%d", nyt_clr(NYT_GRAY), label ? label : "replay",
         nyt_clr(NYT_RESET), disp_path(path),
         label && strcmp(label, "debugger") == 0 ? "exit" : "rc", rc);
  if (summary.headline[0])
    printf(" · %s", summary.headline);
  fputc('\n', stdout);
  if (summary.frame_count > 0) {
    printf("    trace: %s", summary.first_frame);
    if (summary.frame_count > 2) {
      printf(" → … → %s", summary.last_frame);
    } else if (summary.frame_count > 1 &&
               strcmp(summary.first_frame, summary.last_frame) != 0) {
      printf(" → %s", summary.last_frame);
    }
    if (summary.frame_count > 1)
      printf(" (%d frames)", summary.frame_count);
    fputc('\n', stdout);
  }
}

/*
 * Human duration: 640ms, 12.3s, 7m53s (never a raw millisecond count past 1s).
 */
static void format_duration_ms(char *buf, size_t cap, long ms) {
  if (!buf || cap == 0)
    return;
  if (ms < 0)
    ms = 0;
  if (ms < 1000)
    snprintf(buf, cap, "%ldms", ms);
  else if (ms < 60000)
    snprintf(buf, cap, "%.1fs", (double)ms / 1000.0);
  else if (ms < 3600000L)
    snprintf(buf, cap, "%ldm%02lds", ms / 60000, (ms / 1000) % 60);
  else
    snprintf(buf, cap, "%ldh%02ldm%02lds", ms / 3600000L, (ms / 60000) % 60,
             (ms / 1000) % 60);
}

static void format_test_time(char *buf, size_t cap, int dur_ms) {
  if (!buf || cap == 0)
    return;
  if (dur_ms < 0)
    snprintf(buf, cap, "cache");
  else
    format_duration_ms(buf, cap, dur_ms);
}

static void print_test_progress_line(int pct, const char *a,
                                     const char *a_color, const char *b,
                                     const char *b_color, const char *c,
                                     const char *c_color,
                                     const char *time_label, const char *path,
                                     const char *suffix) {
  const char *aa = test_symbol(a);
  const char *bb = test_symbol(b);
  const char *cc = test_symbol(c);
  /*
   * On a terminal a passing fixture only updates one status line; the rows
   * worth reading are the failures.  Logs and NYTRIX_TEST_VERBOSE=1 keep the
   * full listing.
   */
  static int live_status = -1;
  if (live_status < 0) {
    const char *verbose = getenv("NYTRIX_TEST_VERBOSE");
    live_status =
        isatty(fileno(stdout)) && !(verbose && *verbose && *verbose != '0');
  }
  if (live_status && !strstr(aa, "✗") && !strstr(bb, "✗") && !strstr(cc, "✗") &&
      !(suffix && *suffix && strstr(suffix, "rc="))) {
    printf("\r\033[K%3d%% %s\r", pct, disp_path(path));
    fflush(stdout);
    return;
  }
  if (live_status)
    fputs("\r\033[K", stdout);
  /*
   * One compact row per fixture in a scrolling log: percent, the three
   * route marks, a short duration (or "cached" for result-cache hits),
   * then the fixture path.  No per-line bar — progress is already the
   * percent; a bar per log line is noise, not information.
   */
  printf("%s%3d%%%s [%s%s%s/%s%s%s/%s%s%s] ", nyt_clr(NYT_GRAY), pct,
         nyt_clr(NYT_RESET), nyt_clr(a_color ? a_color : NYT_GRAY), aa,
         nyt_clr(NYT_RESET), nyt_clr(b_color ? b_color : NYT_GRAY), bb,
         nyt_clr(NYT_RESET), nyt_clr(c_color ? c_color : NYT_GRAY), cc,
         nyt_clr(NYT_RESET));
  if (time_label && *time_label)
    printf("%s%7s%s ", nyt_clr(NYT_GRAY), time_label, nyt_clr(NYT_RESET));
  else
    printf("%scached%s ", nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf("%s%s%s", nyt_clr(NYT_GRAY), disp_path(path), nyt_clr(NYT_RESET));
  if (suffix && *suffix)
    printf(" %s", suffix);
  fputc('\n', stdout);
  fflush(stdout);
}

/*
 * Compute the ny-full binary that sits beside the resolved --bin launcher
 * and export it as NYTRIX_NY_FULL_BIN so the "ny" launcher execs that exact
 * path directly for every fixture, instead of re-deriving it per-process
 * from argv[0]/proc-self-exe (which can fail for a materialized/relocated
 * fixture path) or falling through to a PATH search that may resolve to an
 * unrelated ny-full on the host. This is set once, from the same --bin the
 * runner was actually configured with, and inherited by every forked
 * fixture child. A test-run snapshot overrides the sibling path so a
 * concurrent build cannot replace the executable while fixtures are using it.
 */
static void export_ny_full_bin_for(const char *bin) {
  const char *snapshot = getenv("NYTRIX_TEST_NY_FULL_BIN");
  if (snapshot && *snapshot && ny_access(snapshot, 0) == 0) {
    ny_setenv("NYTRIX_NY_FULL_BIN", snapshot, 1);
    return;
  }
  if (!bin || !*bin)
    return;
  char resolved[PATH_MAX];
  const char *abs_bin = ny_realpath(bin, resolved) ? resolved : bin;
  char dir[PATH_MAX];
  snprintf(dir, sizeof(dir), "%s", abs_bin);
  char *slash = strrchr(dir, '/');
#ifdef _WIN32
  char *bslash = strrchr(dir, '\\');
  if (bslash && (!slash || bslash > slash))
    slash = bslash;
#endif
  const char *base = slash ? slash + 1 : dir;
  int debug = strstr(base, "_debug") != NULL;
  if (slash)
    *slash = '\0';
  else
    snprintf(dir, sizeof(dir), ".");
  char full[PATH_MAX];
#ifdef _WIN32
  snprintf(full, sizeof(full), "%s\\ny-full%s.exe", dir, debug ? "_debug" : "");
#else
  snprintf(full, sizeof(full), "%s/ny-full%s", dir, debug ? "_debug" : "");
#endif
  if (ny_access(full, 0) == 0)
    ny_setenv("NYTRIX_NY_FULL_BIN", full, 1);
}

static void export_shape_fixture_tools_for(const char *bin) {
  if (!getenv("NYTRIX_TEST_RUNNER_BIN")) {
    const char *self = ny_get_executable_path();
    if (self && *self)
      ny_setenv("NYTRIX_TEST_RUNNER_BIN", self, 0);
  }
  if (!getenv("NYTRIX_CMAKE_COMMAND"))
    ny_setenv("NYTRIX_CMAKE_COMMAND", "cmake", 0);
  if (!bin || !*bin)
    return;

  char resolved[PATH_MAX];
  const char *abs_bin = ny_realpath(bin, resolved) ? resolved : bin;
  char dir[PATH_MAX];
  snprintf(dir, sizeof(dir), "%s", abs_bin);
  char *slash = strrchr(dir, '/');
#ifdef _WIN32
  char *bslash = strrchr(dir, '\\');
  if (bslash && (!slash || bslash > slash))
    slash = bslash;
#endif
  if (slash)
    *slash = '\0';
  else
    snprintf(dir, sizeof(dir), ".");

  /*
   * Repository fixtures need the source tree independently of the caller's
   * working directory. Test binaries built under build/<config> live two
   * directory levels below the checkout root.
   */
  char root[PATH_MAX];
  snprintf(root, sizeof(root), "%s", dir);
  char *root_slash = strrchr(root, '/');
#ifdef _WIN32
  char *root_bslash = strrchr(root, '\\');
  if (root_bslash && (!root_slash || root_bslash > root_slash))
    root_slash = root_bslash;
#endif
  if (root_slash) {
    *root_slash = '\0';
    root_slash = strrchr(root, '/');
#ifdef _WIN32
    root_bslash = strrchr(root, '\\');
    if (root_bslash && (!root_slash || root_bslash > root_slash))
      root_slash = root_bslash;
#endif
    if (root_slash) {
      *root_slash = '\0';
      char tests_dir[PATH_MAX];
      snprintf(tests_dir, sizeof(tests_dir), "%s/etc/labs/tests", root);
      if (!getenv("NYTRIX_ROOT") && is_dir(tests_dir))
        ny_setenv("NYTRIX_ROOT", root, 0);
    }
  }

  /*
   * The test executable lives in the active CMake binary directory.
   */
  if (!getenv("NYTRIX_TEST_BUILD_ROOT") || !*getenv("NYTRIX_TEST_BUILD_ROOT"))
    ny_setenv("NYTRIX_TEST_BUILD_ROOT", dir, 0);

  char tool[PATH_MAX];
#ifdef _WIN32
  snprintf(tool, sizeof(tool), "%s\\ny-fmt.exe", dir);
#else
  snprintf(tool, sizeof(tool), "%s/ny-fmt", dir);
#endif
  if (!getenv("NYTRIX_TEST_FMT_BIN") && ny_access(tool, 0) == 0)
    ny_setenv("NYTRIX_TEST_FMT_BIN", tool, 0);
#ifdef _WIN32
  snprintf(tool, sizeof(tool), "%s\\ny-fmt-structure.exe", dir);
#else
  snprintf(tool, sizeof(tool), "%s/ny-fmt-structure", dir);
#endif
  if (!getenv("NYTRIX_TEST_FMT_WORKER_BIN") && ny_access(tool, 0) == 0)
    ny_setenv("NYTRIX_TEST_FMT_WORKER_BIN", tool, 0);
#ifdef _WIN32
  snprintf(tool, sizeof(tool), "%s\\ny-doc.exe", dir);
#else
  snprintf(tool, sizeof(tool), "%s/ny-doc", dir);
#endif
  if (!getenv("NYTRIX_TEST_DOC_BIN") && ny_access(tool, 0) == 0)
    ny_setenv("NYTRIX_TEST_DOC_BIN", tool, 0);
}

static void apply_test_child_env(int fixture_mode) {
  /*
   * Fixture programs run as direct entries under the test contract. This
   * enables their compile-time and runtime __main() predicates without
   * changing the environment of the ny-test scheduler itself.
   */
  if (fixture_mode)
    test_setenv_default("NYTRIX_TEST_MODE", "1");
  if (g_test_active_jobs > 4) {
    test_setenv_default("NYTRIX_PARALLEL_THREADS", "1");
    test_setenv_default("NYTRIX_FORK_LOWER", "0");
  }
  /*
   * Children write diagnostics into capture files (isatty false there);
   * keep their native ANSI colors when the runner itself is on a
   * terminal, so failure replay shows real compiler styling.
   */
  if (isatty(STDERR_FILENO) && !getenv("NO_COLOR"))
    ny_setenv("FORCE_COLOR", "1", 1);
  if (test_env_falsey("NYTRIX_TEST_CACHE") ||
      test_env_truthy("NYTRIX_TEST_NO_NATIVE_CACHE")) {
    ny_setenv("NYTRIX_JIT_CACHE", "0", 1);
    ny_setenv("NYTRIX_AOT_CACHE", "0", 1);
  }
  if (test_env_falsey("NYTRIX_STD_CACHE"))
    ny_setenv("NYTRIX_STD_CACHE", "0", 1);
#ifndef _WIN32
  /*
   * Keep automated test runs headless unless display access is explicitly
   * requested, so desktop UI/window probes never pop windows on a live seat.
   */
  if (!test_env_truthy("NYTRIX_TEST_ALLOW_DISPLAY")) {
    ny_unsetenv("DISPLAY");
    ny_unsetenv("WAYLAND_DISPLAY");
    ny_unsetenv("WAYLAND_SOCKET");
  }
#endif
}

static const char *test_warn_arg(void) {
  const char *level = getenv("NYTRIX_TEST_WARN");
  if (!level)
    level = "none";
  if (!*level || strcmp(level, "default") == 0)
    return NULL;
  static char arg[32];
  snprintf(arg, sizeof(arg), "--warn=%s", level);
  return arg;
}

static void push_test_warn_arg(char **argv, int *argc, int max) {
  const char *arg = test_warn_arg();
  if (arg && *argc < max - 1)
    argv[(*argc)++] = (char *)arg;
}

static void configure_test_cache_defaults(void) {
  /*
   * Normal runs reuse source- and configuration-keyed executable artifacts.
   * Cold runs (or an explicit =0) still exercise code generation every time.
   */
  if (!getenv("NYTRIX_TEST_EXEC_CACHE") && !test_env_truthy("NYTRIX_TEST_COLD"))
    ny_setenv("NYTRIX_TEST_EXEC_CACHE", "1", 1);
  if (test_env_truthy("NYTRIX_TEST_EXEC_CACHE") &&
      !test_env_truthy("NYTRIX_TEST_COLD")) {
    test_setenv_default("NYTRIX_TEST_NO_NATIVE_CACHE", "0");
    test_setenv_default("NYTRIX_JIT_CACHE", "1");
    test_setenv_default("NYTRIX_AOT_CACHE", "1");
    return;
  }

  if (getenv("NYTRIX_TEST_EXEC_CACHE") || test_env_truthy("NYTRIX_TEST_COLD")) {
    ny_setenv("NYTRIX_TEST_NO_NATIVE_CACHE", "1", 1);
    ny_setenv("NYTRIX_JIT_CACHE", "0", 1);
    ny_setenv("NYTRIX_AOT_CACHE", "0", 1);
    return;
  }
  test_setenv_default("NYTRIX_TEST_NO_NATIVE_CACHE", "1");
  test_setenv_default("NYTRIX_JIT_CACHE", "0");
  test_setenv_default("NYTRIX_AOT_CACHE", "0");
}

/*
 * Fixtures that crash on purpose, or under qemu (which writes its own
 * qemu_*.core into the working directory), must not litter the tree, so core
 * dumps stay off unless NYTRIX_TEST_CORE_DUMPS=1 asks for them.
 */
static void apply_core_dump_policy(void) {
#if defined(__APPLE__) || defined(__linux__)
  struct rlimit lim;
  if (getrlimit(RLIMIT_CORE, &lim) != 0)
    return;
  lim.rlim_cur = test_env_truthy("NYTRIX_TEST_CORE_DUMPS") ? lim.rlim_max : 0;
  (void)setrlimit(RLIMIT_CORE, &lim);
#endif
}

static void poll_sleep(void) {
  /*
   * 1ms poll cadence (matches perf.c): keeps fast fixtures snappy without
   * measurable CPU cost — waits are short-lived and wakeups are cheap vs
   * the 10ms granularity that added up to ~5ms mean latency per wait.
   */
#ifdef _WIN32
  Sleep(1);
#else
  struct timespec ts = {0, 1000000L};
  nanosleep(&ts, NULL);
#endif
}

static int test_archive_source_needs_m32(const char *src_path) {
  if (!src_path)
    return 0;
  const char *base = strrchr(src_path, '/');
#ifdef _WIN32
  const char *bslash = strrchr(src_path, '\\');
  if (!base || (bslash && bslash > base))
    base = bslash;
#endif
  base = base ? base + 1 : src_path;
  size_t n = strlen(base);
  return (n >= 4 && strcmp(base + n - 4, "32.c") == 0) ||
         strstr(base, "32_") != NULL || strstr(base, "_32") != NULL ||
         strstr(base, "32-") != NULL || strstr(base, "-32") != NULL;
}

static int test_compile_archive_source(const char *cc, const char *src_path,
                                       const char *obj_path, int force_m32) {
  int use_m32 = force_m32 || test_archive_source_needs_m32(src_path);
  char *cc_argv[12];
  int cc_argc = 0;
  cc_argv[cc_argc++] = (char *)cc;
  if (use_m32)
    cc_argv[cc_argc++] = (char *)"-m32";
  cc_argv[cc_argc++] = (char *)"-c";
  cc_argv[cc_argc++] = (char *)"-fno-pic";
  cc_argv[cc_argc++] = (char *)"-fno-builtin";
  cc_argv[cc_argc++] = (char *)"-fno-inline";
  cc_argv[cc_argc++] = (char *)src_path;
  cc_argv[cc_argc++] = (char *)"-o";
  cc_argv[cc_argc++] = (char *)obj_path;
  cc_argv[cc_argc] = NULL;
  int cc_rc = run_debug_argv(cc_argv, 30, 1);
  return cc_rc == 0;
}

static void test_collect_archive_sibling_sources(const char *archive_path,
                                                 StrVec *out) {
  if (!archive_path || !out)
    return;
  size_t len = strlen(archive_path);
  if (len <= 2 || archive_path[len - 2] != '.' || archive_path[len - 1] != 'a')
    return;

  char dir[PATH_MAX];
  char stem[PATH_MAX];
  const char *base = strrchr(archive_path, '/');
#ifdef _WIN32
  const char *bslash = strrchr(archive_path, '\\');
  if (!base || (bslash && bslash > base))
    base = bslash;
#endif
  if (base) {
    size_t dlen = (size_t)(base - archive_path);
    if (dlen >= sizeof(dir))
      return;
    memmove(dir, archive_path, dlen);
    dir[dlen] = '\0';
    base++;
  } else {
    snprintf(dir, sizeof(dir), ".");
    base = archive_path;
  }
  size_t blen = strlen(base);
  if (blen <= 2 || blen - 2 >= sizeof(stem))
    return;
  memmove(stem, base, blen - 2);
  stem[blen - 2] = '\0';
  for (char *p = stem; *p; ++p) {
    if (*p == '_')
      *p = '-';
  }

  char prefix[PATH_MAX];
  snprintf(prefix, sizeof(prefix), "%s-", stem);
  size_t plen = strlen(prefix);
  DIR *d = opendir(dir);
  if (!d)
    return;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    const char *name = ent->d_name;
    if (strncmp(name, prefix, plen) != 0 || !nyt_ends_with(name, ".c"))
      continue;
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    if (nyt_is_file(path))
      sv_push(out, path);
  }
  closedir(d);
  if (out->len > 1)
    ny_read_sort_paths(out->items, out->len, path_lex_cmp);
}

/*
 * The checked-in archive fixtures keep source inputs beside their .nshape
 * files, while generated archives live below build/test-artifacts. Recreate
 * missing fixture archives from those canonical inputs when running from a
 * clean tree or a nonstandard CMake build directory.
 */
static void test_collect_fixture_archive_sources(const char *archive_path,
                                                 StrVec *out) {
  if (!archive_path || !out)
    return;
  const char *objects = strstr(archive_path, "objects/");
  if (!objects)
    return;
  const char *arch = objects + strlen("objects/");
  const char *arch_end = strchr(arch, '/');
  if (!arch_end || arch_end == arch || (size_t)(arch_end - arch) >= 32)
    return;
  char arch_name[32];
  memcpy(arch_name, arch, (size_t)(arch_end - arch));
  arch_name[arch_end - arch] = '\0';

  const char *base = strrchr(archive_path, '/');
#ifdef _WIN32
  const char *bslash = strrchr(archive_path, '\\');
  if (!base || (bslash && bslash > base))
    base = bslash;
#endif
  base = base ? base + 1 : archive_path;
  size_t len = strlen(base);
  if (len <= 2 || strcmp(base + len - 2, ".a") != 0)
    return;
  char stem[PATH_MAX];
  if (len - 2 >= sizeof(stem))
    return;
  memcpy(stem, base, len - 2);
  stem[len - 2] = '\0';
  for (char *p = stem; *p; ++p)
    if (*p == '_')
      *p = '-';

  char source_dir[PATH_MAX];
  snprintf(source_dir, sizeof(source_dir), "etc/labs/tests/code/formats/%s",
           arch_name);
  char exact[PATH_MAX];
  snprintf(exact, sizeof(exact), "%s/%s.c", source_dir, stem);
  if (nyt_is_file(exact)) {
    sv_push(out, exact);
    return;
  }

  char prefix[PATH_MAX];
  snprintf(prefix, sizeof(prefix), "%s-", stem);
  size_t prefix_len = strlen(prefix);
  DIR *dir = opendir(source_dir);
  if (!dir)
    return;
  struct dirent *ent;
  while ((ent = readdir(dir)) != NULL) {
    if (strncmp(ent->d_name, prefix, prefix_len) != 0 ||
        !nyt_ends_with(ent->d_name, ".c"))
      continue;
    char source[PATH_MAX];
    snprintf(source, sizeof(source), "%s/%s", source_dir, ent->d_name);
    if (nyt_is_file(source))
      sv_push(out, source);
  }
  closedir(dir);
  if (out->len > 1)
    ny_read_sort_paths(out->items, out->len, path_lex_cmp);
}

static int test_archive_sources_newer_than_archive(const char *archive_path,
                                                   const StrVec *srcs) {
  struct stat ast;
  if (!archive_path || !*archive_path || stat(archive_path, &ast) != 0)
    return 1;
  if (!srcs)
    return 0;
  for (size_t i = 0; i < srcs->len; ++i) {
    struct stat sst;
    if (srcs->items[i] && stat(srcs->items[i], &sst) == 0) {
      if (sst.st_mtime > ast.st_mtime)
        return 1;
    }
  }
  return 0;
}

static int test_build_missing_archive(const char *archive_path, int force_m32) {
  if (!archive_path || !*archive_path)
    return 0;
  size_t alen = strlen(archive_path);
  if (alen <= 2 || archive_path[alen - 2] != '.' ||
      archive_path[alen - 1] != 'a')
    return nyt_is_file(archive_path);

  StrVec srcs = {0};
  char single_src[PATH_MAX];
  snprintf(single_src, sizeof(single_src), "%s", archive_path);
  snprintf(single_src + alen - 2, sizeof(single_src) - alen + 2, ".c");
  if (nyt_is_file(single_src)) {
    sv_push(&srcs, single_src);
  } else {
    char alternate_src[PATH_MAX];
    snprintf(alternate_src, sizeof(alternate_src), "%s", single_src);
    char *base = strrchr(alternate_src, '/');
#ifdef _WIN32
    char *backslash = strrchr(alternate_src, '\\');
    if (!base || (backslash && backslash > base))
      base = backslash;
#endif
    for (char *p = base ? base + 1 : alternate_src; *p; ++p)
      if (*p == '_')
        *p = '-';
    if (nyt_is_file(alternate_src))
      sv_push(&srcs, alternate_src);
    else {
      test_collect_archive_sibling_sources(archive_path, &srcs);
      if (srcs.len == 0)
        test_collect_fixture_archive_sources(archive_path, &srcs);
    }
  }

  if (srcs.len == 0) {
    int exists = nyt_is_file(archive_path);
    sv_free(&srcs);
    return exists;
  }

  if (!test_archive_sources_newer_than_archive(archive_path, &srcs)) {
    sv_free(&srcs);
    return 1;
  }

  char archive_dir[PATH_MAX];
  snprintf(archive_dir, sizeof(archive_dir), "%s", archive_path);
  char *archive_base = strrchr(archive_dir, '/');
#ifdef _WIN32
  char *archive_backslash = strrchr(archive_dir, '\\');
  if (!archive_base || (archive_backslash && archive_backslash > archive_base))
    archive_base = archive_backslash;
#endif
  if (archive_base) {
    *archive_base = '\0';
    ny_ensure_dir_recursive(archive_dir);
  }

  const char *cc = getenv("CC");
  if (!cc || !*cc)
    cc = "cc";
  StrVec objs = {0};
  int ok = 1;
  for (size_t i = 0; i < srcs.len; ++i) {
    char obj_path[PATH_MAX];
    snprintf(obj_path, sizeof(obj_path), "%s/ny-ar-obj-%ld-%zu-XXXXXX",
             nyt_temp_dir(), (long)getpid(), i);
    int fd = mkstemp(obj_path);
    if (fd < 0) {
      ok = 0;
      break;
    }
    close(fd);
    if (!test_compile_archive_source(cc, srcs.items[i], obj_path, force_m32)) {
      remove(obj_path);
      ok = 0;
      break;
    }
    sv_push(&objs, obj_path);
  }

  if (ok && objs.len > 0) {
    char archive_tmp[PATH_MAX];
    snprintf(archive_tmp, sizeof(archive_tmp), "%s.tmp-XXXXXX", archive_path);
    int archive_fd = mkstemp(archive_tmp);
    if (archive_fd >= 0) {
      close(archive_fd);
      remove(archive_tmp);
    } else {
      ok = 0;
    }
    char **ar_argv = (char **)calloc(objs.len + 4, sizeof(char *));
    if (!ar_argv) {
      ok = 0;
    } else if (ok) {
      size_t argc = 0;
      ar_argv[argc++] = (char *)"ar";
      ar_argv[argc++] = (char *)"rcs";
      ar_argv[argc++] = archive_tmp;
      for (size_t i = 0; i < objs.len; ++i)
        ar_argv[argc++] = objs.items[i];
      ar_argv[argc] = NULL;
      ok = run_debug_argv(ar_argv, 30, 1) == 0 && nyt_is_file(archive_tmp);
      if (ok) {
#ifdef _WIN32
        ok = MoveFileExA(archive_tmp, archive_path,
                         MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) !=
             0;
#else
        ok = rename(archive_tmp, archive_path) == 0;
#endif
      }
      if (!ok)
        remove(archive_tmp);
      free(ar_argv);
    }
  }

  for (size_t i = 0; i < objs.len; ++i)
    remove(objs.items[i]);
  sv_free(&objs);
  sv_free(&srcs);
  return ok;
}

static char *decode_shape_quoted_string(const char *start, size_t len);

static int test_run_io(char *const argv[], int timeout_sec, int use_path_lookup,
                       const char *output_path, int input_fd, const char *cwd);

static void test_remove_merged(const char *archive) {
#ifndef _WIN32
  if (!archive || !*archive)
    return;
  remove(archive);
  char dir[PATH_MAX];
  snprintf(dir, sizeof(dir), "%s", archive);
  char *slash = strrchr(dir, '/');
  if (slash) {
    *slash = 0;
    rmdir(dir);
  }
#else
  (void)archive;
#endif
}

#ifndef _WIN32
static int test_merge_link_archives(const StrVec *links, char *out,
                                    size_t out_len) {
  if (!links || links->len < 2 || !out || !out_len)
    return 0;
  char dir[PATH_MAX], path[PATH_MAX];
  int len = snprintf(dir, sizeof(dir), "%s/ny-link-XXXXXX", nyt_temp_dir());
  if (len < 0 || (size_t)len + 32 >= sizeof(dir) || !mkdtemp(dir))
    return 0;
  /*
   * MRI has its own command syntax. Only feed it generated relative names,
   * even when a source path has spaces, quotes or a line break.
   */
  FILE *script = tmpfile();
  int ok = script && snprintf(out, out_len, "%s/merged.a", dir) < (int)out_len;
  size_t linked = 0;
  if (ok)
    ok = fputs("CREATE merged.a\n", script) >= 0;
  while (ok && linked < links->len) {
    const char *src = links->items[links->len - 1 - linked];
    char absolute[PATH_MAX];
    snprintf(path, sizeof(path), "%s/%zu.a", dir, linked);
    if (!src || !realpath(src, absolute) || symlink(absolute, path)) {
      ok = 0;
      break;
    }
    ok = fprintf(script, "ADDLIB %zu.a\n", linked++) > 0;
  }
  char *args[] = {"ar", "-M", NULL};
  ok = ok && fputs("SAVE\nEND\n", script) >= 0 && !fseek(script, 0, SEEK_SET) &&
       !test_run_io(args, 30, 1, NULL, fileno(script), dir) && nyt_is_file(out);
  if (script)
    fclose(script);
  while (linked) {
    snprintf(path, sizeof(path), "%s/%zu.a", dir, --linked);
    unlink(path);
  }
  if (!ok) {
    snprintf(path, sizeof(path), "%s/merged.a", dir);
    test_remove_merged(path);
    out[0] = 0;
  }
  return ok;
}
#endif

/*
 * Shared teardown of a link check: drop the merged archive when one was
 * produced, free the link set and expected value, and hand back rc.
 */
static int test_link_check_teardown(const char merged[], StrVec *links,
                                    char *expect_val, int rc) {
  test_remove_merged(merged);
  sv_free(links);
  free(expect_val);
  return rc;
}

static int object_link_run_check(const char *shape_path) {
  if (!shape_path || !shape_path_is_nshape(shape_path))
    return 0;
  char *expect_val = shape_meta_string(shape_path, "expect");
  bool host_aot_route =
      expect_val && strncmp(expect_val, "object_host_link_run_", 21) == 0;
  size_t prefix_len = host_aot_route ? 21 : 16;
  if (!expect_val ||
      (!host_aot_route && strncmp(expect_val, "object_link_run_", 16) != 0)) {
    free(expect_val);
    return 0;
  }
  const char *suffix = expect_val + prefix_len;
  ny_test_link_ret_kind_t ret_kind = NY_TEST_LINK_RET_I64;
  if (strncmp(suffix, "i64_", 4) == 0) {
    ret_kind = NY_TEST_LINK_RET_I64;
    suffix += 4;
  } else if (strncmp(suffix, "f64_", 4) == 0) {
    ret_kind = NY_TEST_LINK_RET_F64;
    suffix += 4;
  } else if (strncmp(suffix, "f32_", 4) == 0) {
    ret_kind = NY_TEST_LINK_RET_F32;
    suffix += 4;
  } else if (strncmp(suffix, "i32_", 4) == 0) {
    ret_kind = NY_TEST_LINK_RET_I32;
    suffix += 4;
  } else if (strncmp(suffix, "u32_", 4) == 0) {
    ret_kind = NY_TEST_LINK_RET_U32;
    suffix += 4;
  } else if (strncmp(suffix, "i16_", 4) == 0) {
    ret_kind = NY_TEST_LINK_RET_I16;
    suffix += 4;
  } else if (strncmp(suffix, "u16_", 4) == 0) {
    ret_kind = NY_TEST_LINK_RET_U16;
    suffix += 4;
  } else if (strncmp(suffix, "i8_", 3) == 0) {
    ret_kind = NY_TEST_LINK_RET_I8;
    suffix += 3;
  } else if (strncmp(suffix, "u8_", 3) == 0) {
    ret_kind = NY_TEST_LINK_RET_U8;
    suffix += 3;
  } else if (strncmp(suffix, "bool_", 5) == 0) {
    ret_kind = NY_TEST_LINK_RET_BOOL;
    suffix += 5;
  } else {
    free(expect_val);
    return 0;
  }
  if (!*suffix || strlen(suffix) > 31) {
    free(expect_val);
    return 0;
  }
  char expected_val[32];
  snprintf(expected_val, sizeof(expected_val), "%s", suffix);

  char *flags = shape_meta_string(shape_path, "flags");
  if (!flags) {
    free(expect_val);
    return 1;
  }
  char obj_path[PATH_MAX];
  obj_path[0] = '\0';
  char flags_buf[1024];
  snprintf(flags_buf, sizeof(flags_buf), "%s", flags);
  trim_inplace(flags_buf);
  char *flagv[64];
  int flagc = split_words(flags_buf, flagv, 64);
  for (int i = 0; i < flagc; ++i) {
    if (strcmp(flagv[i], "-o") == 0) {
      if (i + 1 < flagc)
        snprintf(obj_path, sizeof(obj_path), "%s", flagv[i + 1]);
      break;
    }
  }
  free(flags);
  if (!obj_path[0]) {
    fprintf(stderr,
            "object link/run: missing emitted object from token '-o <path>' in "
            "%s\n",
            disp_path(shape_path));
    free(expect_val);
    return 1;
  }
  if (!nyt_is_file(obj_path)) {
    free(expect_val);
    return 1;
  }

  /*
   * Collect all "link" entries (support multi-link for split archive tests
   * etc.)
   */
  StrVec links = {0};
  {
    char file[PATH_MAX];
    const char *shape = NULL;
    shape_path_split(shape_path, file, sizeof(file), &shape);
    char *data = read_whole_file(file);
    if (data) {
      size_t data_len = strlen(data);
      size_t start = 0, end = data_len;
      if (shape && *shape &&
          !shape_block_span(data, data_len, shape, &start, &end)) {
        free(data);
      } else {
        char *line = data + start;
        char *region_end = data + end;
        while (line && line < region_end) {
          char *nxt = memchr(line, '\n', (size_t)(region_end - line));
          if (nxt)
            *nxt = '\0';
          char *p = line;
          trim_inplace(p);
          if (strncmp(p, "link ", 5) == 0) {
            p += 5;
            trim_inplace(p);
            if (*p == '"') {
              char *st = ++p;
              char *en = st;
              while (*en && (*en != '"' || (en > st && en[-1] == '\\')))
                en++;
              char *val = decode_shape_quoted_string(st, (size_t)(en - st));
              if (val && *val) {
                sv_push_owned(&links, val);
              }
            } else if (*p) {
              sv_push(&links, p);
            }
          }
          line = nxt ? nxt + 1 : NULL;
        }
        free(data);
      }
    }
  }
  int force_m32 = 0;
  int force_aarch64 = 0;
  int force_x86_64 = 0;
  FILE *obj_file = fopen(obj_path, "rb");
  if (obj_file) {
    unsigned char elf_header_prefix[20] = {0};
    if (fread(elf_header_prefix, 1, sizeof(elf_header_prefix), obj_file) ==
            sizeof(elf_header_prefix) &&
        memcmp(elf_header_prefix, "\177ELF", 4) == 0 &&
        elf_header_prefix[5] == 1) {
      uint16_t machine = (uint16_t)elf_header_prefix[18] |
                         ((uint16_t)elf_header_prefix[19] << 8);
      if (elf_header_prefix[4] == 1)
        force_m32 = 1;
      else if (elf_header_prefix[4] == 2 && machine == 183)
        force_aarch64 = 1;
      else if (elf_header_prefix[4] == 2 && machine == 62)
        force_x86_64 = 1;
    }
    fclose(obj_file);
  }
  for (size_t i = 0; i < links.len; i++) {
    (void)test_build_missing_archive(links.items[i], force_m32);
  }

#ifdef _WIN32
  sv_free(&links);
  (void)ret_kind;
  (void)expected_val;
  free(expect_val);
  return 0;
#else
  char merged_archive[PATH_MAX] = {0};
  const char *first_archive = links.len ? links.items[0] : NULL;
  if (links.len > 1) {
    if (!test_merge_link_archives(&links, merged_archive,
                                  sizeof(merged_archive))) {
      sv_free(&links);
      free(expect_val);
      return 1;
    }
    first_archive = merged_archive;
  }
  /*
   * ELF32 objects must never fall through to the host linker.  On a 64-bit
   * Linux host that produces misleading architecture errors (and, for these
   * freestanding objects, an unrelated missing rt_main error).  The internal
   * ELF32 runner is the only valid execution path; return its unsupported
   * status as a test skip rather than attempting an incompatible fallback.
   */
  if (force_m32) {
    int internal_rc = test_internal_elf32_link_run(
        obj_path, ret_kind, expected_val, shape_path, first_archive);
    if (internal_rc == 0) {
      return test_link_check_teardown(merged_archive, &links, expect_val, 0);
    }
    if (internal_rc == 1) {
      return test_link_check_teardown(merged_archive, &links, expect_val, 1);
    }
    return test_link_check_teardown(merged_archive, &links, expect_val, 0);
  }

  if (force_aarch64) {
    int internal_rc = test_internal_aarch64_elf64_link_run(
        obj_path, ret_kind, expected_val, shape_path);
    if (internal_rc == 0) {
      return test_link_check_teardown(merged_archive, &links, expect_val, 0);
    }
    if (internal_rc == 1) {
      return test_link_check_teardown(merged_archive, &links, expect_val, 1);
    }
    return test_link_check_teardown(merged_archive, &links, expect_val, 0);
  }
  if (force_x86_64) {
    if (host_aot_route) {
      int internal_rc = test_internal_elf64_aot_host_link_run(
          obj_path, ret_kind, expected_val, shape_path, first_archive);
      (void)test_link_check_teardown(merged_archive, &links, expect_val, 0);
      if (internal_rc == 0 || internal_rc == 1)
        return internal_rc;
      fprintf(stderr, "object link/run: no host AOT oracle for %s\n",
              disp_path(shape_path));
      return 1;
    }
    sv_free(&links);
    free(expect_val);
    fprintf(stderr,
            "object link/run: x86-64 AOT route has no execution oracle: %s\n",
            disp_path(shape_path));
    return 1;
  }
  int internal_rc = test_internal_elf64_link_run(
      obj_path, ret_kind, expected_val, shape_path, first_archive);
  if (internal_rc == 0) {
    return test_link_check_teardown(merged_archive, &links, expect_val, 0);
  }
  if (internal_rc == 1) {
    return test_link_check_teardown(merged_archive, &links, expect_val, 1);
  }
  /*
   * A native x86-64 object that the internal linker cannot handle should not
   * be sent to the C fallback when it contains runtime imports.
   */
  if (test_has_unsupported_external_runtime_symbol(obj_path)) {
    return test_link_check_teardown(merged_archive, &links, expect_val, 0);
  }
  internal_rc = test_internal_elf32_link_run(obj_path, ret_kind, expected_val,
                                             shape_path, first_archive);
  if (internal_rc == 0) {
    return test_link_check_teardown(merged_archive, &links, expect_val, 0);
  }
  if (internal_rc == 1) {
    return test_link_check_teardown(merged_archive, &links, expect_val, 1);
  }
  /*
   * The internal linker is authoritative for native NYIR objects that use
   * runtime helpers.  Do not fall through to the host C linker: it cannot
   * resolve rt_* symbols and may also target a different ISA.
   */
  if (test_has_unsupported_external_runtime_symbol(obj_path)) {
    return test_link_check_teardown(merged_archive, &links, expect_val, 0);
  }
  test_remove_merged(merged_archive);

#if !defined(__linux__)
  /*
   * ELF execution/link validation belongs to the Linux internal linker.
   * A Mach-O host linker cannot consume these cross-format objects.
   */
  sv_free(&links);
  free(expect_val);
  return 0;
#endif

  char harness_path[PATH_MAX];
  snprintf(harness_path, sizeof(harness_path), "%s/ny-link-run-%ld-XXXXXX.c",
           nyt_temp_dir(), (long)getpid());
  int hfd = mkstemps(harness_path, 2);
  if (hfd < 0) {
    free(expect_val);
    return 1;
  }
  FILE *hf = fdopen(hfd, "w");
  if (!hf) {
    close(hfd);
    remove(harness_path);
    free(expect_val);
    return 1;
  }
  if (ret_kind == NY_TEST_LINK_RET_F64)
    fprintf(
        hf,
        "#include <math.h>\nextern double rt_main(void);\n"
        "int main(void){double v=rt_main();return fabs(v-(%s))<1e-7?0:1;}\n",
        expected_val);
  else if (ret_kind == NY_TEST_LINK_RET_F32)
    fprintf(
        hf,
        "#include <math.h>\nextern float rt_main(void);\n"
        "int main(void){float v=rt_main();return fabsf(v-(%sf))<1e-6f?0:1;}\n",
        expected_val);
  else if (ret_kind == NY_TEST_LINK_RET_I32)
    fprintf(hf,
            "extern int rt_main(void);\n"
            "int main(void){return rt_main()==(%s)?0:1;}\n",
            expected_val);
  else if (ret_kind == NY_TEST_LINK_RET_U32)
    fprintf(hf,
            "extern unsigned int rt_main(void);\n"
            "int main(void){return rt_main()==(%sU)?0:1;}\n",
            expected_val);
  else if (ret_kind == NY_TEST_LINK_RET_I16)
    fprintf(hf,
            "extern short rt_main(void);\n"
            "int main(void){return rt_main()==(short)(%s)?0:1;}\n",
            expected_val);
  else if (ret_kind == NY_TEST_LINK_RET_U16)
    fprintf(hf,
            "extern unsigned short rt_main(void);\n"
            "int main(void){return rt_main()==(unsigned short)(%sU)?0:1;}\n",
            expected_val);
  else if (ret_kind == NY_TEST_LINK_RET_I8)
    fprintf(hf,
            "extern signed char rt_main(void);\n"
            "int main(void){return rt_main()==(signed char)(%s)?0:1;}\n",
            expected_val);
  else if (ret_kind == NY_TEST_LINK_RET_U8 || ret_kind == NY_TEST_LINK_RET_BOOL)
    fprintf(hf,
            "extern unsigned char rt_main(void);\n"
            "int main(void){return rt_main()==(unsigned char)(%sU)?0:1;}\n",
            expected_val);
  else
    fprintf(hf,
            "extern long rt_main(void);\n"
            "int main(void){return rt_main()==(%s)?0:1;}\n",
            expected_val);
  fclose(hf);

  const char *cc = getenv("CC");
  if (!cc || !*cc)
    cc = "cc";

  char exe_path[PATH_MAX];
  snprintf(exe_path, sizeof(exe_path), "%s/ny-link-run-exe-%ld-%ld",
           nyt_temp_dir(), (long)getpid(), (long)now_ms());

  char *link_argv[12];
  int link_argc = 0;
  link_argv[link_argc++] = (char *)cc;
#if defined(__linux__)
  /*
   * Native test objects are linked as fixed-address ELF images by the
   * test harness.  Most modern Linux compilers default to PIE, which can
   * make archive members with .text relocations print DT_TEXTREL warnings
   * even when the test passes.  Link the throwaway harness as non-PIE so
   * the native-object tests stay deterministic and quiet.
   */
  link_argv[link_argc++] = "-no-pie";
#endif
  link_argv[link_argc++] = obj_path;
  link_argv[link_argc++] = harness_path;
  for (size_t i = 0; i < links.len && link_argc < 10; i++) {
    link_argv[link_argc++] = links.items[i];
  }
  link_argv[link_argc++] = "-o";
  link_argv[link_argc++] = exe_path;
  if (ret_kind == NY_TEST_LINK_RET_F64 || ret_kind == NY_TEST_LINK_RET_F32)
    link_argv[link_argc++] = "-lm";
  link_argv[link_argc] = NULL;
  int link_rc = run_debug_argv_with_host_ldflags(link_argv, 30, 1);
  if (link_rc != 0) {
    fprintf(stderr, "object link/run: cc link failed rc=%d for %s\n", link_rc,
            disp_path(shape_path));
    remove(harness_path);
    remove(exe_path);
    sv_free(&links);
    free(expect_val);
    return 1;
  }

  char *run_argv[] = {exe_path, NULL};
  int run_rc = run_debug_argv(run_argv, 30, 0);
  int run_ok = run_rc == 0;
  if (!run_ok)
    fprintf(stderr, "object link/run: executable failed rc=%d for %s\n", run_rc,
            disp_path(shape_path));

  remove(harness_path);
  remove(exe_path);
  sv_free(&links);
  free(expect_val);
  return run_ok ? 0 : 1;
#endif
}

static int split_flag_matrix_rows(char *s, char **out, int max) {
  int n = 0;
  char *p = s;
  while (p && *p && n < max) {
    while (*p == ';' || *p == '\n' || *p == '\r' || isspace((unsigned char)*p))
      p++;
    if (!*p)
      break;
    out[n++] = p;
    while (*p && *p != ';' && *p != '\n' && *p != '\r')
      p++;
    if (*p)
      *p++ = '\0';
    trim_inplace(out[n - 1]);
    if (!out[n - 1][0])
      n--;
  }
  return n;
}

static void trim_inplace(char *s) {
  if (!s)
    return;
  char *p = s;
  while (*p && isspace((unsigned char)*p))
    p++;
  if (p != s)
    memmove(s, p, strlen(p) + 1);
  size_t n = strlen(s);
  while (n > 0 && isspace((unsigned char)s[n - 1]))
    s[--n] = '\0';
}

static void error_meta_free(char *flags, char *expect) {
  free(flags);
  free(expect);
}

/*
 * Multi-shape discovery: a single .nshape file may contain several
 * `shape X { ... }` blocks.  The runner addresses one shape inside a file as
 * `path:shape`, so every consumer splits the string back into the file path
 * and the optional shape name (NULL when the path is a plain file).
 */
static const char *shape_path_split(const char *p, char *file_out,
                                    size_t file_cap, const char **shape_out) {
  *shape_out = NULL;
  if (!p) {
    file_out[0] = '\0';
    return file_out;
  }
  const char *colon = strrchr(p, ':');
  if (colon && colon > p && strchr(colon + 1, '/') == NULL &&
      strchr(colon + 1, ':') == NULL) {
    /*
     * Only treat the suffix as a shape selector when the file part is an
     * nshape/ny path (plain files never carry a ':' in this repo).
     */
    size_t flen = (size_t)(colon - p);
    bool file_is_shape =
        (flen >= 7 && memcmp(p + flen - 7, ".nshape", 7) == 0) ||
        (flen >= 3 && memcmp(p + flen - 3, ".ny", 3) == 0);
    if (file_is_shape && flen + 1 < file_cap) {
      memmove(file_out, p, flen);
      file_out[flen] = '\0';
      *shape_out = colon + 1;
      return file_out;
    }
  }
  snprintf(file_out, file_cap, "%s", p);
  return file_out;
}

/*
 * True when the file part of a (possibly `path:shape`) test path is .nshape.
 */
static bool shape_path_is_nshape(const char *p) {
  if (!p)
    return false;
  char file[PATH_MAX];
  const char *shape = NULL;
  shape_path_split(p, file, sizeof(file), &shape);
  return nyt_ends_with(file, ".nshape");
}

/*
 * Byte span of a named `shape X { ... }` block inside a .nshape file.  The
 * block is delimited by brace counting so nested braces inside a source
 * heredoc do not confuse the span.  Returns 1 and fills *out_start and
 * *out_end (offsets of '{' and matching '}') on success.
 */
static int shape_block_span(const char *data, size_t data_len, const char *name,
                            size_t *out_start, size_t *out_end) {
  if (!data || !name || !*name)
    return 0;
  char needle[160];
  snprintf(needle, sizeof(needle), "shape %s", name);
  size_t needle_len = strlen(needle);
  const char *p = data;
  const char *end = data + data_len;
  while (p < end) {
    const char *hit = ny_memmem(p, (size_t)(end - p), needle, needle_len);
    if (!hit)
      return 0;
    /*
     * must be a word-boundary match: preceding char is not ident-ish
     */
    if (hit == data || !(isalnum((unsigned char)hit[-1]) || hit[-1] == '_')) {
      const char *q = hit + needle_len;
      while (q < end && (*q == ' ' || *q == '\t'))
        q++;
      if (q < end && *q == '{') {
        *out_start = (size_t)(q - data);
        int depth = 1;
        const char *c = q + 1;
        for (; c < end; c++) {
          if (c == data || c[-1] == '\n') {
            const char *line_end = memchr(c, '\n', (size_t)(end - c));
            if (!line_end)
              line_end = end;
            const char *line = c;
            while (line < line_end && (*line == ' ' || *line == '\t'))
              line++;
            if ((size_t)(line_end - line) >= 7 &&
                memcmp(line, "source ", 7) == 0) {
              const char *open =
                  ny_memmem(line, (size_t)(line_end - line), "<<'", 3);
              const char *marker = open ? open + 3 : NULL;
              const char *quote =
                  marker ? memchr(marker, '\'', (size_t)(line_end - marker))
                         : NULL;
              if (marker && quote && quote != marker) {
                size_t marker_len = (size_t)(quote - marker);
                const char *body = line_end < end ? line_end + 1 : end;
                for (const char *body_line = body; body_line < end;) {
                  const char *body_end =
                      memchr(body_line, '\n', (size_t)(end - body_line));
                  if (!body_end)
                    body_end = end;
                  size_t body_len = (size_t)(body_end - body_line);
                  if (body_len && body_line[body_len - 1] == '\r')
                    body_len--;
                  if (body_len == marker_len &&
                      memcmp(body_line, marker, marker_len) == 0) {
                    c = body_end < end ? body_end : end - 1;
                    break;
                  }
                  body_line = body_end < end ? body_end + 1 : end;
                }
                if (c >= end)
                  break;
                if (c != line_end && c[-1] != '\n')
                  continue;
              }
            }
          }
          if (*c == '"' || *c == '\'') {
            char quote = *c;
            for (c++; c < end; c++) {
              if (*c == '\\' && c + 1 < end) {
                c++;
                continue;
              }
              if (*c == quote)
                break;
              if (*c == '\n')
                break;
            }
            continue;
          }
          if (*c == ';' && c + 1 < end && c[1] == ';') {
            while (c < end && *c != '\n')
              c++;
            continue;
          }
          if (*c == '{')
            depth++;
          else if (*c == '}') {
            depth--;
            if (depth == 0) {
              *out_end = (size_t)(c - data);
              return 1;
            }
          }
        }
        return 0;
      }
    }
    p = hit + needle_len;
  }
  return 0;
}

/*
 * Search a line-oriented region [start, end) of an nshape file for a
 * `key ...` field.  Stops at the first `source ` line (heredocs begin there).
 * Returns a freshly allocated value, or NULL when absent.
 */
static char *shape_meta_in_region(const char *data, size_t start, size_t end,
                                  const char *key) {
  size_t key_len = strlen(key);
  size_t i = start;
  while (i < end) {
    size_t line_end = i;
    while (line_end < end && data[line_end] != '\n')
      line_end++;
    size_t line_len = line_end - i;
    const char *line = data + i;
    if (line_len && line[line_len - 1] == '\r')
      line_len--;
    /*
     * trim leading space
     */
    size_t ls = 0;
    while (ls < line_len && (line[ls] == ' ' || line[ls] == '\t'))
      ls++;
    const char *tp = line + ls;
    size_t tlen = line_len - ls;
    if (tlen >= 7 && strncmp(tp, "source ", 7) == 0)
      break;
    /*
     * Recurse into named sub-blocks (budget { }, static_island { },
     * rep_hints { }) so keys inside them resolve like top-level keys.
     */
    if (tlen >= 2 && tp[tlen - 1] == '{') {
      size_t depth = 1;
      size_t j = line_end + 1;
      size_t close_at = end;
      while (j < end && depth > 0) {
        size_t je = j;
        while (je < end && data[je] != '\n')
          je++;
        for (size_t k = j; k < je; ++k) {
          if (data[k] == '{')
            depth++;
          else if (data[k] == '}' && --depth == 0) {
            close_at = k;
            break;
          }
        }
        if (depth == 0)
          break;
        j = je + 1;
      }
      if (depth == 0 && close_at > line_end + 1) {
        char *inner = shape_meta_in_region(data, line_end + 1, close_at, key);
        if (inner)
          return inner;
      }
      i = line_end + 1;
      continue;
    }
    if (tlen > key_len && strncmp(tp, key, key_len) == 0 &&
        isspace((unsigned char)tp[key_len])) {
      const char *vp = tp + key_len;
      while (vp < line + line_len && (*vp == ' ' || *vp == '\t'))
        vp++;
      if (vp < line + line_len && *vp == '"') {
        const char *vs = vp + 1;
        const char *ve = vs;
        while (ve < line + line_len &&
               (*ve != '"' || (ve > vs && ve[-1] == '\\')))
          ve++;
        return decode_shape_quoted_string(vs, (size_t)(ve - vs));
      }
      char *out = (char *)malloc((size_t)(line + line_len - vp) + 1);
      if (out) {
        memmove(out, vp, (size_t)(line + line_len - vp));
        out[(size_t)(line + line_len - vp)] = '\0';
        trim_inplace(out);
      }
      return out;
    }
    i = line_end + 1;
  }
  return NULL;
}

/*
 * Byte range covered by the file-level `defaults { ... }` block, when one
 * exists.  Used as a fallback source of metadata for every shape in the file.
 */
static int shape_defaults_span(const char *data, size_t data_len,
                               size_t *out_start, size_t *out_end) {
  const char *needle = "defaults {";
  const char *hit = ny_memmem(data, data_len, needle, strlen(needle));
  if (!hit)
    return 0;
  /*
   * word boundary: only match at line start (after whitespace)
   */
  const char *line = hit;
  while (line > data && line[-1] != '\n')
    line--;
  const char *lp = line;
  while (lp < hit && (*lp == ' ' || *lp == '\t'))
    lp++;
  if (lp != hit)
    return 0;
  size_t start = (size_t)(hit - data);
  int depth = 1;
  const char *c = hit + strlen(needle);
  const char *end = data + data_len;
  for (; c < end; c++) {
    if (*c == '{')
      depth++;
    else if (*c == '}') {
      depth--;
      if (depth == 0) {
        *out_start = start;
        *out_end = (size_t)(c - data);
        return 1;
      }
    }
  }
  return 0;
}

static char *shape_source_block(const char *shape_path, const char *name) {
  if (!shape_path || !name || !*name)
    return NULL;
  char file[PATH_MAX];
  const char *shape = NULL;
  shape_path_split(shape_path, file, sizeof(file), &shape);
  char *data = read_whole_file(file);
  if (!data)
    return NULL;
  size_t data_len = strlen(data);
  size_t start = 0, end = data_len;
  if (shape && *shape) {
    if (!shape_block_span(data, data_len, shape, &start, &end)) {
      free(data);
      return NULL;
    }
  }
  char needle[128];
  if (strcmp(name, "python") == 0)
    snprintf(needle, sizeof(needle), "source ny generate python <<'");
  else
    snprintf(needle, sizeof(needle), "source %s <<'", name);
  size_t needle_len = strlen(needle);
  const char *p = data + start;
  const char *region_end = data + end;
  char file_needle[128];
  snprintf(file_needle, sizeof(file_needle), "source %s file \"", name);
  const char *file_hit =
      ny_memmem(p, (size_t)(region_end - p), file_needle, strlen(file_needle));
  if (file_hit) {
    const char *path_start = file_hit + strlen(file_needle);
    const char *path_end =
        memchr(path_start, '"', (size_t)(region_end - path_start));
    if (!path_end || path_end == path_start) {
      free(data);
      return NULL;
    }
    char *source_path = malloc((size_t)(path_end - path_start) + 1);
    if (!source_path) {
      free(data);
      return NULL;
    }
    memcpy(source_path, path_start, (size_t)(path_end - path_start));
    source_path[path_end - path_start] = '\0';
    char *source = read_whole_file(source_path);
    free(source_path);
    free(data);
    return source;
  }
  const char *hit = ny_memmem(p, (size_t)(region_end - p), needle, needle_len);
  if (!hit) {
    free(data);
    return NULL;
  }
  const char *marker = hit + needle_len;
  const char *marker_end = strchr(marker, '\'');
  const char *body = marker_end ? strchr(marker_end, '\n') : NULL;
  if (!marker_end || !body || marker_end == marker) {
    free(data);
    return NULL;
  }
  body++;
  size_t marker_len = (size_t)(marker_end - marker);
  for (const char *line = body; line && line < region_end;) {
    const char *next = strchr(line, '\n');
    size_t line_len =
        next ? (size_t)(next - line) : (size_t)(region_end - line);
    if (line_len && line[line_len - 1] == '\r')
      line_len--;
    if (line_len == marker_len && memcmp(line, marker, marker_len) == 0) {
      size_t n = (size_t)(line - body);
      char *out = (char *)malloc(n + 1);
      if (out) {
        memmove(out, body, n);
        out[n] = '\0';
      }
      free(data);
      return out;
    }
    line = next ? next + 1 : NULL;
  }
  free(data);
  return NULL;
}

static char *decode_shape_quoted_string(const char *start, size_t len) {
  char *out = (char *)malloc(len + 1);
  if (!out)
    return NULL;
  size_t o = 0;
  for (size_t i = 0; i < len; i++) {
    char c = start[i];
    if (c == '\\' && i + 1 < len) {
      char esc = start[++i];
      if (esc == 'n')
        out[o++] = '\n';
      else if (esc == 'r')
        out[o++] = '\r';
      else if (esc == 't')
        out[o++] = '\t';
      else
        out[o++] = esc;
    } else {
      out[o++] = c;
    }
  }
  out[o] = '\0';
  return out;
}

typedef struct {
  char *path;
  char *data;
} ShapeMetaFileCacheEntry;

/*
 * Test selection asks for several metadata keys on every fixture and repeats
 * those lookups during scheduling and reporting. Keep the small shape files
 * in memory for the lifetime of ny-test instead of reopening and rereading
 * the corpus for every key. The cap keeps unusual external test trees bounded.
 */
static char *shape_meta_file_cached(const char *path, int *cached) {
  enum { SHAPE_META_FILE_CACHE_CAP = 4096 };
  static ShapeMetaFileCacheEntry entries[SHAPE_META_FILE_CACHE_CAP];
  static size_t count;
  *cached = 0;
  for (size_t i = 0; i < count; ++i) {
    if (strcmp(entries[i].path, path) == 0) {
      *cached = 1;
      return entries[i].data;
    }
  }
  char *data = read_whole_file(path);
  if (count == SHAPE_META_FILE_CACHE_CAP)
    return data;
  char *key = strdup(path);
  if (!key)
    return data;
  entries[count++] = (ShapeMetaFileCacheEntry){.path = key, .data = data};
  *cached = 1;
  return data;
}

static char *shape_meta_string_c(const char *shape_path, const char *key) {
  if (!shape_path || !key || !*key)
    return NULL;
  char file[PATH_MAX];
  const char *shape = NULL;
  shape_path_split(shape_path, file, sizeof(file), &shape);
  int cached = 0;
  char *data = shape_meta_file_cached(file, &cached);
  if (!data)
    return NULL;
  size_t data_len = strlen(data);
  char *found = NULL;
  if (shape && *shape) {
    size_t start = 0, end = data_len;
    if (shape_block_span(data, data_len, shape, &start, &end))
      found = shape_meta_in_region(data, start, end, key);
    if (!found) {
      /*
       * fall back to the file-level defaults block
       */
      size_t dstart = 0, dend = 0;
      if (shape_defaults_span(data, data_len, &dstart, &dend))
        found = shape_meta_in_region(data, dstart, dend, key);
    }
  } else {
    found = shape_meta_in_region(data, 0, data_len, key);
  }
  if (!cached)
    free(data);
  return found;
}

#ifdef NY_TOOL_READ_WORKER
/*
 * Selection and execution look up the same metadata keys repeatedly. Keep a
 * bounded copy of values already validated against the C reference so each
 * unique fixture/key pair pays for at most one worker invocation.
 */
typedef struct {
  char *path;
  char *key;
  char *value;
} ShapeMetaValueCacheEntry;

static ShapeMetaValueCacheEntry
    shape_meta_value_cache[1 << 13];
static size_t shape_meta_value_cache_count;

static int shape_meta_value_cache_lookup(const char *path, const char *key,
                                         char **out) {
  for (size_t i = 0; i < shape_meta_value_cache_count; ++i) {
    ShapeMetaValueCacheEntry *entry = &shape_meta_value_cache[i];
    if (strcmp(entry->path, path) == 0 && strcmp(entry->key, key) == 0) {
      *out = entry->value ? strdup(entry->value) : NULL;
      return 1;
    }
  }
  return 0;
}

static void shape_meta_value_cache_store(const char *path, const char *key,
                                         const char *value) {
  if (shape_meta_value_cache_count ==
      sizeof(shape_meta_value_cache) / sizeof(shape_meta_value_cache[0]))
    return;
  char *path_copy = strdup(path);
  char *key_copy = strdup(key);
  char *value_copy = value ? strdup(value) : NULL;
  if (!path_copy || !key_copy || (value && !value_copy)) {
    free(path_copy);
    free(key_copy);
    free(value_copy);
    return;
  }
  shape_meta_value_cache[shape_meta_value_cache_count++] =
      (ShapeMetaValueCacheEntry){.path = path_copy,
                                 .key = key_copy,
                                 .value = value_copy};
}
#endif

static char *shape_meta_string(const char *shape_path, const char *key) {
  if (!shape_path || !key || !*key)
    return NULL;
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    char *cached_value = NULL;
    if (shape_meta_value_cache_lookup(shape_path, key, &cached_value))
      return cached_value;
  }
#endif
  char *found = shape_meta_string_c(shape_path, key);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    char file[PATH_MAX];
    const char *shape = NULL;
    shape_path_split(shape_path, file, sizeof(file), &shape);
    int cached = 0;
    char *data = shape_meta_file_cached(file, &cached);
    if (!data) {
      free(found);
      return NULL;
    }
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = found ? fprintf(reference, "1\n%s\n", found) > 0
                          : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, data) &&
          ny_read_field(batch, shape ? shape : "") && ny_read_field(batch, key))
        validated = ny_read_verified(batch, "shape-meta", reference);
      fclose(reference);
      fclose(batch);
      if (!cached)
        free(data);
      if (validated) {
        int valid = 0;
        char *result = found;
        if (validated[0] == '1' && validated[1] == '\n') {
          char *copy = strdup(validated + 2);
          if (copy) {
            free(result);
            result = copy;
            valid = 1;
          }
        } else if (validated[0] == '0' && validated[1] == '\0') {
          free(result);
          result = NULL;
          valid = 1;
        }
        free(validated);
        if (!valid)
          return found;
        shape_meta_value_cache_store(shape_path, key, result);
        return result;
      }
      return found;
    }
    if (reference)
      fclose(reference);
    if (batch)
      fclose(batch);
    if (!cached)
      free(data);
  }
#endif
  return found;
}

static int shape_expected_exit_code(const char *shape_path) {
  char *value = shape_meta_string(shape_path, "expect_exit");
  if (!value)
    return 0;
  char *end = NULL;
  long code = strtol(value, &end, 10);
  int result = end && end != value && *end == '\0' && code >= 0 && code <= 255
                   ? (int)code
                   : 0;
  free(value);
  return result;
}

static int shape_requests_jit(const char *shape_path) {
  char *flags = shape_meta_string(shape_path, "flags");
  char *matrix = shape_meta_string(shape_path, "flags_matrix");
  int requested =
      (flags && strstr(flags, "--jit")) || (matrix && strstr(matrix, "--jit"));
  free(flags);
  free(matrix);
  return requested;
}

static void shape_remove_tree(const char *path) {
  if (!path || !*path)
    return;
#ifdef _WIN32
  char pattern[PATH_MAX];
  snprintf(pattern, sizeof(pattern), "%s\\*", path);
  WIN32_FIND_DATAA data;
  HANDLE find = FindFirstFileA(pattern, &data);
  if (find != INVALID_HANDLE_VALUE) {
    do {
      if (strcmp(data.cFileName, ".") == 0 || strcmp(data.cFileName, "..") == 0)
        continue;
      char child[PATH_MAX];
      snprintf(child, sizeof(child), "%s\\%s", path, data.cFileName);
      if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
        shape_remove_tree(child);
      else
        DeleteFileA(child);
    } while (FindNextFileA(find, &data));
    FindClose(find);
  }
  RemoveDirectoryA(path);
#else
  DIR *dir = opendir(path);
  if (!dir) {
    remove(path);
    return;
  }
  struct dirent *entry;
  while ((entry = readdir(dir)) != NULL) {
    if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0)
      continue;
    char child[PATH_MAX];
    int n = snprintf(child, sizeof(child), "%s/%s", path, entry->d_name);
    if (n < 0 || (size_t)n >= sizeof(child))
      continue;
    struct stat st;
    if (lstat(child, &st) == 0 && S_ISDIR(st.st_mode))
      shape_remove_tree(child);
    else
      remove(child);
  }
  closedir(dir);
  rmdir(path);
#endif
}

static void shape_remove_materialized(const char *path) {
  if (path && *path) {
    char parent[PATH_MAX];
    snprintf(parent, sizeof(parent), "%s", path);
    char *slash = strrchr(parent, '/');
#ifdef _WIN32
    char *backslash = strrchr(parent, '\\');
    if (!slash || (backslash && backslash > slash))
      slash = backslash;
#endif
    if (slash) {
      *slash = '\0';
      const char *leaf = strrchr(parent, '/');
#ifdef _WIN32
      const char *back_leaf = strrchr(parent, '\\');
      if (!leaf || (back_leaf && back_leaf > leaf))
        leaf = back_leaf;
#endif
      leaf = leaf ? leaf + 1 : parent;
      if (strncmp(leaf, "ny-shape-tree-", 14) == 0) {
        shape_remove_tree(parent);
        return;
      }
    }
  }
  shape_remove_tree(path);
}

static int shape_write_tree_file(const char *path, const char *source) {
  if (!path || !source)
    return 0;
  char dirs[PATH_MAX];
  snprintf(dirs, sizeof(dirs), "%s", path);
  char *slash = strrchr(dirs, '/');
#ifdef _WIN32
  char *backslash = strrchr(dirs, '\\');
  if (!slash || (backslash && backslash > slash))
    slash = backslash;
#endif
  if (slash) {
    *slash = '\0';
    for (char *p = dirs + 1; *p; ++p) {
      if (*p != '/' && *p != '\\')
        continue;
      char saved = *p;
      *p = '\0';
#ifdef _WIN32
      CreateDirectoryA(dirs, NULL);
#else
      mkdir(dirs, 0777);
#endif
      *p = saved;
    }
#ifdef _WIN32
    CreateDirectoryA(dirs, NULL);
#else
    mkdir(dirs, 0777);
#endif
  }
  FILE *f = fopen(path, "wb");
  if (!f)
    return 0;
  size_t len = strlen(source);
  int ok = fwrite(source, 1, len, f) == len && fclose(f) == 0;
  if (!ok)
    remove(path);
  return ok;
}

static int shape_materialize_tree_file(const char *root, const char *shape_file,
                                       const char *source, int depth,
                                       int include_siblings) {
  if (!root || !shape_file || depth > 16)
    return 0;
  char output_path[PATH_MAX];
  char output_name[PATH_MAX];
  /*
   * `shape_file` may carry a `path.nshape:shape` selector; file naming and
   * sibling walks must use the file part only.
   */
  char file_only[PATH_MAX];
  const char *unused_shape = NULL;
  shape_path_split(shape_file, file_only, sizeof(file_only), &unused_shape);
  const char *base = strrchr(file_only, '/');
#ifdef _WIN32
  const char *back_base = strrchr(file_only, '\\');
  if (!base || (back_base && back_base > base))
    base = back_base;
#endif
  base = base ? base + 1 : file_only;
  size_t base_len = strlen(base);
  if (base_len < 7 || strcmp(base + base_len - 7, ".nshape") != 0)
    return 0;
  base_len -= 7;
  if (base_len + 4 >= sizeof(output_name))
    return 0;
  memcpy(output_name, base, base_len);
  memcpy(output_name + base_len, ".ny", 4);
  if (snprintf(output_path, sizeof(output_path), "%s/%s", root, output_name) >=
      (int)sizeof(output_path))
    return 0;
  char *owned_source = NULL;
  if (!source) {
    owned_source = shape_source_block(shape_file, "ny");
    source = owned_source;
  }
  int ok = source && shape_write_tree_file(output_path, source);
  free(owned_source);
  if (!ok || !include_siblings)
    return ok;

  char dir_path[PATH_MAX];
  snprintf(dir_path, sizeof(dir_path), "%s", file_only);
  char *dir_end = strrchr(dir_path, '/');
#ifdef _WIN32
  char *back_dir_end = strrchr(dir_path, '\\');
  if (!dir_end || (back_dir_end && back_dir_end > dir_end))
    dir_end = back_dir_end;
#endif
  if (!dir_end)
    return ok;
  *dir_end = '\0';
  DIR *dir = opendir(dir_path);
  if (!dir)
    return ok;
  closedir(dir);
  if (!shape_materialize_sibling_dir(root, dir_path, "", file_only, depth + 1))
    ok = 0;
  return ok;
}

/*
 * Materialize every .nshape under dir_path into root, preserving the
 * relative subdirectory layout (use/local.nshape -> <root>/use/local.ny) so
 * embedded fixtures can `use "./sub/peer.ny"` exactly as they would next to
 * the source fixture. skip_file is the triggering fixture's own path and is
 * never materialized twice.
 */
static int shape_materialize_sibling_dir(const char *root, const char *dir_path,
                                         const char *rel_prefix,
                                         const char *skip_file, int depth) {
  if (!root || !dir_path || depth > 16)
    return 1;
  DIR *dir = opendir(dir_path);
  if (!dir)
    return 1;
  int ok = 1;
  struct dirent *entry;
  while ((entry = readdir(dir)) != NULL) {
    if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, ".."))
      continue;
    if (entry->d_name[0] == '.')
      continue;
    char child[PATH_MAX];
    if (snprintf(child, sizeof(child), "%s/%s", dir_path, entry->d_name) >=
        (int)sizeof(child))
      continue;
    char rel[PATH_MAX];
    if (snprintf(rel, sizeof(rel), "%s%s", rel_prefix, entry->d_name) >=
        (int)sizeof(rel))
      continue;
    if (is_dir(child)) {
      char nested_prefix[PATH_MAX];
      if (snprintf(nested_prefix, sizeof(nested_prefix), "%s/", rel) >=
          (int)sizeof(nested_prefix))
        continue;
      if (!shape_materialize_sibling_dir(root, child, nested_prefix, skip_file,
                                         depth + 1))
        ok = 0;
      continue;
    }
    size_t len = strlen(entry->d_name);
    if (len < 7 || strcmp(entry->d_name + len - 7, ".nshape") != 0)
      continue;
    if (strcmp(child, skip_file) == 0)
      continue;
    char out_path[PATH_MAX];
    if (snprintf(out_path, sizeof(out_path), "%s/%.*s.ny", root,
                 (int)(strlen(rel) - 7), rel) >= (int)sizeof(out_path))
      continue;
    char *source = shape_source_block(child, "ny");
    /*
     * Sibling directories also contain fixtures that intentionally have no
     * embedded Ny program (for example C-only probes). They are not module
     * sources and must not prevent materializing the Ny fixtures in the same
     * directory.
     */
    if (source && !shape_write_tree_file(out_path, source))
      ok = 0;
    free(source);
  }
  closedir(dir);
  return ok;
}

static int shape_skips_ci(const char *path) {
  if (!path || !shape_path_is_nshape(path))
    return 0;
  char *ci = shape_meta_string(path, "ci");
  int skip = ci && (strcmp(ci, "skip") == 0 || strcmp(ci, "optional") == 0);
#ifdef _WIN32
  skip |= ci && strcmp(ci, "windows-skip") == 0;
#endif
  free(ci);
  return skip;
}

static int test_headless_mode(void) {
#ifdef _WIN32
  return 0;
#else
  /*
   * CI probe fixtures marked `ci skip` require a hosted display/device.  A
   * local runner without DISPLAY should get the same deterministic skip as CI
   * instead of spending the fixture timeout probing Vulkan/X11.
   */
  const char *force = getenv("NYTRIX_HEADLESS");
  if (force && *force)
    return ny_env_is_truthy(force);
  return !getenv("DISPLAY") && !getenv("WAYLAND_DISPLAY");
#endif
}

static int shape_skips_headless(const char *path) {
  if (!path || !shape_path_is_nshape(path) || !test_headless_mode())
    return 0;
  char *family = shape_meta_string(path, "family");
  int skip = family && strcmp(family, "probe-suite") == 0;
  free(family);
  return skip;
}

static int test_host_loopback_bind_available(void) {
#if defined(__APPLE__) || defined(__linux__)
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd < 0)
    return 0;
  struct sockaddr_in addr = {0};
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  addr.sin_port = 0;
  int ok = bind(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0;
  close(fd);
  return ok;
#else
  return 1;
#endif
}

static int test_unix_socket_connects(const char *path) {
#if defined(__APPLE__) || defined(__linux__)
  if (!path || !*path ||
      strlen(path) >= sizeof(((struct sockaddr_un *)0)->sun_path))
    return 0;
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0)
    return 0;
  struct sockaddr_un addr = {0};
  addr.sun_family = AF_UNIX;
  snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", path);
  int ok = connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0;
  close(fd);
  return ok;
#else
  (void)path;
  return 0;
#endif
}

static int test_host_audio_service_available(void) {
#ifdef _WIN32
  return 1;
#elif defined(__APPLE__)
  return access("/dev/audio", R_OK | W_OK) == 0;
#elif defined(__linux__)
  if (access("/dev/snd", R_OK | W_OK) == 0)
    return 1;
  const char *pulse_server = getenv("PULSE_SERVER");
  if (pulse_server && *pulse_server)
    return 1;
  const char *runtime = getenv("XDG_RUNTIME_DIR");
  char path[PATH_MAX];
  if (runtime && *runtime) {
    snprintf(path, sizeof(path), "%s/pulse/native", runtime);
    if (test_unix_socket_connects(path))
      return 1;
    snprintf(path, sizeof(path), "%s/pipewire-0", runtime);
    if (test_unix_socket_connects(path))
      return 1;
  }
  return 0;
#else
  return 1;
#endif
}

static int test_host_services(void) {
#if defined(__linux__) && defined(NY_TOOL_READ_WORKER)
  FILE *batch = ny_read_begin();
  if (batch) {
    const char *pulse = getenv("PULSE_SERVER");
    int *mask = NULL;
    if (ny_read_field(batch, getenv("XDG_RUNTIME_DIR")) &&
        ny_read_decimal(batch, pulse && *pulse))
      mask = ny_read_numbers(batch, "test-host", 1);
    fclose(batch);
    if (mask) {
      int result = *mask;
      free(mask);
      if (result >= 0 && result <= 3) return result;
    }
  }
#endif
  return test_host_loopback_bind_available() | (test_host_audio_service_available() << 1);
}

#include "named.h"

static char *materialize_shape_ny_source(const char *shape_path) {
  NamedCase *named = named_find(shape_path);
  char *source = named ? strdup(named->source) : shape_source_block(shape_path, "ny");
  if (source) {
    char root[PATH_MAX];
#ifdef _WIN32
    if (!GetTempFileNameA("build", "nyt", 0, root)) {
      free(source);
      return NULL;
    }
    DeleteFileA(root);
    if (!CreateDirectoryA(root, NULL)) {
      free(source);
      return NULL;
    }
#else
    snprintf(root, sizeof(root), "%s/ny-shape-tree-%ld-XXXXXX", nyt_temp_dir(),
             (long)getpid());
    if (!mkdtemp(root)) {
      free(source);
      return NULL;
    }
#endif
    if (named) {
      char file[PATH_MAX];
      int len = snprintf(file, sizeof(file), "%s/case.ny", root);
      bool ok = len > 0 && len < (int)sizeof(file) && shape_write_tree_file(file, source);
      free(source);
      if (!ok) { shape_remove_tree(root); return NULL; }
      return strdup(file);
    }
    bool has_relative_import = strstr(source, "use \"./") != NULL ||
                               strstr(source, "use '../") != NULL ||
                               strstr(source, "use \"../") != NULL ||
                               strstr(source, "use './") != NULL;
    /*
     * Multi-part `module` declarations can resolve peer modules from sibling
     * embedded fixtures without spelling a relative `use` path. Materialize
     * that fixture tree as well so the loader sees the same module graph as
     * it does for ordinary .ny files.
     */
    bool has_module_declaration = false;
    for (const char *line = source; line && *line;) {
      const char *next = strchr(line, '\n');
      const char *end = next ? next : line + strlen(line);
      const char *p = line;
      while (p < end && isspace((unsigned char)*p))
        ++p;
      if (p + 6 <= end && memcmp(p, "module", 6) == 0 &&
          (p + 6 == end || isspace((unsigned char)p[6]))) {
        has_module_declaration = true;
        break;
      }
      line = next ? next + 1 : NULL;
    }
    int materialized = shape_materialize_tree_file(root, shape_path, source, 0,
                                                   has_relative_import ||
                                                       has_module_declaration);
    free(source);
    if (!materialized) {
      shape_remove_tree(root);
      return NULL;
    }
    char output[PATH_MAX];
    /*
     * The shape selector (`path.nshape:shape`) must not leak into the
     * materialized file name; derive it from the file part alone.
     */
    char file_only[PATH_MAX];
    const char *unused_shape = NULL;
    shape_path_split(shape_path, file_only, sizeof(file_only), &unused_shape);
    const char *base = strrchr(file_only, '/');
#ifdef _WIN32
    const char *back_base = strrchr(file_only, '\\');
    if (!base || (back_base && back_base > base))
      base = back_base;
#endif
    base = base ? base + 1 : file_only;
    size_t base_len = strlen(base);
    if (base_len < 7 || strcmp(base + base_len - 7, ".nshape") != 0) {
      shape_remove_tree(root);
      return NULL;
    }
    base_len -= 7;
    char output_name[PATH_MAX];
    if (base_len + 4 >= sizeof(output_name)) {
      shape_remove_tree(root);
      return NULL;
    }
    memcpy(output_name, base, base_len);
    memcpy(output_name + base_len, ".ny", 4);
    if (snprintf(output, sizeof(output), "%s/%s", root, output_name) >=
        (int)sizeof(output)) {
      shape_remove_tree(root);
      return NULL;
    }
    return strdup(output);
  }

  char *generator = shape_source_block(shape_path, "python");
  if (!generator) {
    fprintf(stderr,
            "ny-test: %s: missing 'source ny' or 'source python' block\n",
            disp_path(shape_path));
    return NULL;
  }
  const char *python = test_command_available("python3")  ? "python3"
                       : test_command_available("python") ? "python"
                                                          : NULL;
  if (!python) {
    fprintf(
        stderr,
        "ny-test: %s: Python generator requires python3 or python in PATH\n",
        disp_path(shape_path));
    return NULL;
  }

  char output_path[PATH_MAX];
  int output_fd =
      make_test_capture_tmp(output_path, sizeof(output_path), "shape-ny");
  if (output_fd < 0) {
    fprintf(stderr, "ny-test: %s: cannot create Python generator output\n",
            disp_path(shape_path));
    free(generator);
    return NULL;
  }
  close(output_fd);
  char script_path[PATH_MAX];
  int script_fd =
      make_test_capture_tmp(script_path, sizeof(script_path), "shape-py");
  if (script_fd < 0) {
    free(generator);
    remove(output_path);
    return NULL;
  }
#ifdef _WIN32
  FILE *script_file = fopen(script_path, "wb");
#else
  FILE *script_file = fdopen(script_fd, "wb");
#endif
  if (!script_file ||
      fwrite(generator, 1, strlen(generator), script_file) !=
          strlen(generator) ||
      fclose(script_file) != 0) {
#ifndef _WIN32
    if (!script_file)
      close(script_fd);
#endif
    free(generator);
    remove(script_path);
    remove(output_path);
    return NULL;
  }
  free(generator);
  char *argv[] = {(char *)python, script_path, NULL};
  int rc = bench_run_capture(argv, 30, output_path);
  remove(script_path);
  if (rc != 0) {
    char *detail = read_small_file(output_path);
    fprintf(stderr, "ny-test: %s: Python generator failed (rc=%d)%s%s\n",
            disp_path(shape_path), rc, detail && *detail ? ": " : "",
            detail && *detail ? detail : "");
    free(detail);
    remove(output_path);
    return NULL;
  }
  struct stat st;
  if (stat(output_path, &st) != 0 || st.st_size == 0) {
    fprintf(stderr, "ny-test: %s: Python generator produced no Ny source\n",
            disp_path(shape_path));
    remove(output_path);
    return NULL;
  }
  return strdup(output_path);
}

static void read_error_meta(const char *path, char **flags_out,
                            char **expect_out) {
  *flags_out = NULL;
  *expect_out = NULL;
  if (path && shape_path_is_nshape(path)) {
    *flags_out = shape_meta_string(path, "flags");
    *expect_out = shape_meta_string(path, "expect_message");
    return;
  }
  FILE *f = fopen(path, "r");
  if (!f)
    return;
  char line[2048];
  int scanned = 0;
  while (scanned++ < 48 && fgets(line, sizeof(line), f)) {
    char *p = line;
    trim_inplace(p);
    if (strncmp(p, ";;", 2) != 0)
      continue;
    p += 2;
    trim_inplace(p);
    if (strncmp(p, "flags:", 6) == 0) {
      p += 6;
      trim_inplace(p);
      free(*flags_out);
      *flags_out = strdup(p);
    } else if (strncmp(p, "expect:", 7) == 0) {
      p += 7;
      trim_inplace(p);
      free(*expect_out);
      *expect_out = strdup(p);
    }
  }
  fclose(f);
}

static int split_words(char *s, char **out, int max) {
  int n = 0;
  char *p = s;
  while (p && *p && n < max) {
    while (*p && isspace((unsigned char)*p))
      p++;
    if (!*p)
      break;
    out[n++] = p;
    while (*p && !isspace((unsigned char)*p))
      p++;
    if (*p)
      *p++ = '\0';
  }
  return n;
}

static int append_arg(char **argv, int *argc, int max, char *arg) {
  if (!argv || !argc || *argc >= max - 1)
    return 0;
  argv[(*argc)++] = arg;
  argv[*argc] = NULL;
  return 1;
}

static void debug_replay_env(void) {
  ny_setenv("NYTRIX_PROGRESS", "0", 1);
  ny_setenv("NYTRIX_JIT_CACHE", "0", 1);
  ny_setenv("NYTRIX_AOT_CACHE", "0", 1);
  ny_setenv("NYTRIX_STD_CACHE", "0", 1);
  ny_setenv("NYTRIX_TEST_NO_NATIVE_CACHE", "1", 1);
#ifndef _WIN32
  if (!test_env_truthy("NYTRIX_TEST_ALLOW_DISPLAY")) {
    ny_unsetenv("DISPLAY");
    ny_unsetenv("WAYLAND_DISPLAY");
    ny_unsetenv("WAYLAND_SOCKET");
  }
#endif
}

static int run_debug_argv_capture(char *const argv[], int timeout_sec,
                                  int use_path_lookup,
                                  const char *output_path) {
  return test_run_io(argv, timeout_sec, use_path_lookup, output_path, -1, NULL);
}

static int test_run_io(char *const argv[], int timeout_sec, int use_path_lookup,
                       const char *output_path, int input_fd, const char *cwd) {
#ifdef _WIN32
  if (input_fd >= 0 || cwd)
    return 127;
  debug_replay_env();
  /*
   * Replay output feeds failure reports: keep the compiler's own
   * diagnostics colored when the runner is on a terminal (the capture
   * file flips isatty off, which would strip the styling).
   */
  if (isatty(STDERR_FILENO))
    ny_setenv("FORCE_COLOR", "1", 1);
  apply_core_dump_policy();
  (void)use_path_lookup;
  ny_test_proc_t proc = ny_test_spawn_argv(argv, output_path, 0, 0);
  if (!ny_test_proc_valid(proc))
    return 127;
  int timed_out = 0;
  int rc = ny_test_wait_rc(proc, timeout_sec, &timed_out);
  ny_test_proc_close(proc);
  return timed_out ? NY_TEST_TIMEOUT_RC : rc;
#else
  ny_test_proc_t pid = fork();
  if (pid == 0) {
    ny_test_isolate_child_group();
    debug_replay_env();
    /*
     * Replay output feeds failure reports: keep the compiler's own
     * diagnostics colored when the runner is on a terminal (the capture
     * file flips isatty off, which would strip the styling).
     */
    if (isatty(STDERR_FILENO))
      ny_setenv("FORCE_COLOR", "1", 1);
    apply_core_dump_policy();
    if ((cwd && chdir(cwd)) ||
        (input_fd >= 0 && dup2(input_fd, STDIN_FILENO) < 0))
      _exit(127);
    if (input_fd > STDERR_FILENO)
      close(input_fd);
    int out_fd = output_path
                     ? open(output_path, O_WRONLY | O_CREAT | O_TRUNC, 0600)
                     : STDERR_FILENO;
    if (out_fd < 0 || dup2(out_fd, STDOUT_FILENO) < 0 ||
        dup2(out_fd, STDERR_FILENO) < 0)
      _exit(127);
    if (out_fd > STDERR_FILENO)
      close(out_fd);
    apply_test_child_mem_limit();
    if (use_path_lookup)
      ny_tool_exec(argv[0], argv, NY_PATH);
    else
      ny_tool_exec(argv[0], argv, NY_EXACT);
    _exit(127);
  }
  if (pid <= 0)
    return 127;
  int status = 0;
  double start_ms = now_ms();
  double timeout_ms = (double)timeout_sec * 1000.0;
#ifdef __linux__
  const double cap_gib = test_fixture_rss_cap_gib();
  double last_mem_check_ms = start_ms;
#endif
  for (;;) {
    pid_t r = waitpid(pid, &status, WNOHANG);
    if (r == pid)
      return child_status_rc(status);
    if (r < 0) {
      if (errno == EINTR)
        continue;
      return 127;
    }
    double now = now_ms();
#ifdef __linux__
    if (cap_gib > 0.0 && now - last_mem_check_ms >= 500.0) {
      last_mem_check_ms = now;
      double used_gib = test_fixture_memory_over_cap_gib(pid, cap_gib);
      if (used_gib > 0.0) {
        fprintf(stderr, "[test] stopped replay: resident memory %.1f GiB "
                        "exceeded the %.1f GiB fixture cap\n", used_gib, cap_gib);
        ny_test_kill_group(pid);
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
        }
        return 128 + SIGKILL;
      }
    }
#endif
    if (now - start_ms >= timeout_ms) {
      ny_test_kill_group(pid);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
      }
      return NY_TEST_TIMEOUT_RC;
    }
    poll_sleep();
  }
#endif
}

static int run_debug_argv(char *const argv[], int timeout_sec,
                          int use_path_lookup) {
  return run_debug_argv_capture(argv, timeout_sec, use_path_lookup, NULL);
}

static int run_debug_argv_with_host_ldflags(char *const argv[],
                                             int timeout_sec,
                                             int use_path_lookup) {
  const char *flags_env = getenv("NYTRIX_HOST_LDFLAGS");
  if (!argv || !argv[0] || !flags_env || !*flags_env)
    return run_debug_argv(argv, timeout_sec, use_path_lookup);
  char *flags_copy = strdup(flags_env);
  if (!flags_copy)
    return 127;
  char *flag_words[64];
  int flag_count = split_words(flags_copy, flag_words,
                               (int)(sizeof(flag_words) / sizeof(flag_words[0])));
  if (flag_count <= 0) {
    free(flags_copy);
    return run_debug_argv(argv, timeout_sec, use_path_lookup);
  }
  size_t arg_count = 0;
  while (argv[arg_count])
    arg_count++;
  if (arg_count > SIZE_MAX - (size_t)flag_count - 1 ||
      arg_count + (size_t)flag_count + 1 > SIZE_MAX / sizeof(char *)) {
    free(flags_copy);
    return 127;
  }
  char **flagged_argv = malloc((arg_count + (size_t)flag_count + 1) *
                               sizeof(*flagged_argv));
  if (!flagged_argv) {
    free(flags_copy);
    return 127;
  }
  size_t out = 0;
  flagged_argv[out++] = argv[0];
  for (int i = 0; i < flag_count; i++)
    flagged_argv[out++] = flag_words[i];
  for (size_t i = 1; i < arg_count; i++)
    flagged_argv[out++] = argv[i];
  flagged_argv[out] = NULL;
  int rc = run_debug_argv(flagged_argv, timeout_sec, use_path_lookup);
  free(flagged_argv);
  free(flags_copy);
  return rc;
}

static int test_command_available(const char *cmd) {
  if (!cmd || !*cmd)
    return 0;
#ifdef _WIN32
  char buf[PATH_MAX];
  DWORD n = SearchPathA(NULL, cmd, NULL, (DWORD)sizeof(buf), buf, NULL);
  if (n > 0 && n < sizeof(buf))
    return 1;
  char exe[PATH_MAX];
  snprintf(exe, sizeof(exe), "%s.exe", cmd);
  n = SearchPathA(NULL, exe, NULL, (DWORD)sizeof(buf), buf, NULL);
  return n > 0 && n < sizeof(buf);
#else
  if (strchr(cmd, '/'))
    return access(cmd, X_OK) == 0;
  const char *path = getenv("PATH");
  if (!path || !*path)
    return 0;
  char *copy = strdup(path);
  if (!copy)
    return 0;
  int ok = 0;
  for (char *p = copy; p && *p;) {
    char *colon = strchr(p, ':');
    if (colon)
      *colon = '\0';
    char full[PATH_MAX];
    snprintf(full, sizeof(full), "%s/%s", *p ? p : ".", cmd);
    if (access(full, X_OK) == 0) {
      ok = 1;
      break;
    }
    if (!colon)
      break;
    p = colon + 1;
  }
  free(copy);
  return ok;
#endif
}

/*
 * `requires_tools "qemu-arm clang"` (space- or comma-separated commands)
 * marks a fixture that drives optional host tools. Without one of them the
 * fixture is skipped and counted instead of failing on hosts (CI images,
 * minimal desktops) that do not install every emulator and cross toolchain.
 * Returns the first missing tool (caller frees) or NULL.
 */
static char *test_missing_required_tool(const char *path) {
  if (!path || !shape_path_is_nshape(path))
    return NULL;
  char *tools = shape_meta_string(path, "requires_tools");
  if (!tools)
    return NULL;
  char *missing = NULL;
  char *cursor = tools;
  while (*cursor && !missing) {
    while (*cursor == ' ' || *cursor == ',' || *cursor == '\t')
      ++cursor;
    char *tok = cursor;
    while (*cursor && *cursor != ' ' && *cursor != ',' && *cursor != '\t')
      ++cursor;
    if (*cursor)
      *cursor++ = '\0';
    if (*tok && !test_command_available(tok))
      missing = ny_strdup(tok);
  }
  free(tools);
  return missing;
}

static const char *test_debugger_name(void) {
#ifdef __APPLE__
  if (test_command_available("lldb"))
    return "lldb";
  if (test_command_available("gdb"))
    return "gdb";
#elif defined(_WIN32)
  if (test_command_available("gdb"))
    return "gdb";
  if (test_command_available("lldb"))
    return "lldb";
#else
  if (test_command_available("gdb"))
    return "gdb";
  if (test_command_available("lldb"))
    return "lldb";
#endif
  return NULL;
}

static int test_debug_failures_enabled(void) {
  if (test_env_falsey("NYTRIX_TEST_DEBUG_FAILURES"))
    return 0;
  if (test_env_truthy("NYTRIX_TEST_DEBUG_FAILURES"))
    return 1;
  /*
   * Trace replay can rerun every compile-timeout fixture serially.  Keep it
   * explicit so a normal failure-only sweep reports its authoritative result
   * promptly; CI/debug sessions can opt in with NYTRIX_TEST_DEBUG_FAILURES=1.
   */
  return 0;
}

static int test_debug_verbose(void) {
  return test_env_truthy("NYTRIX_TEST_DEBUG_VERBOSE");
}

static int test_debugger_for_rc(int rc) {
  if (test_env_truthy("NYTRIX_TEST_DEBUGGER_ALL"))
    return rc != 0;
  if (rc == NY_TEST_TIMEOUT_RC)
    return 0;
  if (rc >= 128) {
    int signal = rc - 128;
    /*
     * GDB is useful for native faults; abort-based assertion/panic failures
     * already have a precise Nytrix trace and do not need a second replay.
     */
    if (signal == SIGSEGV || signal == SIGILL || signal == SIGFPE)
      return 1;
#ifdef SIGBUS
    if (signal == SIGBUS)
      return 1;
#endif
#ifdef SIGTRAP
    if (signal == SIGTRAP)
      return 1;
#endif
    return 0;
  }
  if (rc < 0)
    return 1;
  return 0;
}

static int test_is_ownership_error_path(const char *path) {
  return path && strstr(path, "etc/labs/tests/lang/errors/ownership/") != NULL;
}

static int test_is_optional_system_stdlib(const char *path) {
  return path && (strncmp(path, "core/os/render/", 15) == 0 ||
                  strncmp(path, "core/os/sound/", 14) == 0 ||
                  strcmp(path, "core/os/render/viewer/ui.ny") == 0 ||
                  strcmp(path, "core/os/sound/mod.ny") == 0 ||
                  strcmp(path, "core/os/clipboard.ny") == 0);
}

static int test_is_unsupported_native_host(const char *path) {
#if defined(__x86_64__) || defined(_M_X64) || defined(_M_AMD64)
  /*
   * The raw AArch64 object emitter is not available in the Windows build.
   * The native result oracle emits ELF/GNU assembly and links with Unix flags,
   * so it cannot be used by the Win64 test runner either. Keep those checks on
   * the Linux/macOS jobs instead of reporting toolchain incompatibilities as
   * compiler failures.
   */
  if (path && shape_path_is_nshape(path)) {
    char *flags = shape_meta_string(path, "flags");
    char *matrix = shape_meta_string(path, "flags_matrix");
    int aarch64 =
        (flags && (strstr(flags, "--native-backend aarch64") ||
                   strstr(flags, "--native-backend=aarch64"))) ||
        (matrix && (strstr(matrix, "--native-backend aarch64") ||
                    strstr(matrix, "--native-backend=aarch64")));
    int oracle =
        (flags && (strstr(flags, "--native-result-oracle") ||
                   strstr(flags, "--native-oracle-per-pass"))) ||
        (matrix && (strstr(matrix, "--native-result-oracle") ||
                    strstr(matrix, "--native-oracle-per-pass")));
    free(flags);
    free(matrix);
#ifdef _WIN32
    if (aarch64)
      return 1;
#endif
#ifdef _WIN32
    if (oracle)
      return 1;
#else
    if (aarch64 && oracle)
      return 1;
#endif
  }
  (void)path;
  return 0;
#elif defined(__aarch64__) || defined(_M_ARM64)
  if (!path || !test_path_in(path, "code/") ||
      test_path_in(path, "code/probes/"))
    return 0;
  return !test_path_in(path, "code/targets/aarch64/");
#else
  return path && test_path_in(path, "code/") &&
         !test_path_in(path, "code/probes/") &&
         !test_path_in(path, "code/targets/");
#endif
}

static int test_is_unsupported_native_platform(const char *path) {
  /*
   * Platform eligibility is fixture metadata, not a filename allow/deny
   * list.  The current corpus uses `ci` for hosted-device policy and flags
   * for cross-target compile-only coverage; neither needs another path rule.
   */
  (void)path;
  return 0;
}

static void gh_group_begin(const char *kind, const char *path) {
  if (test_env_truthy("GITHUB_ACTIONS"))
    printf("::group::%s: %s\n", kind ? kind : "debug", disp_path(path));
}

static void gh_group_end(void) {
  if (test_env_truthy("GITHUB_ACTIONS"))
    printf("::endgroup::\n");
}

static int build_trace_argv(char **argv, int max, const char *bin,
                            const char *path, const char *exec_path,
                            const char *std_path, const char *std_bc,
                            const char *matrix_flags, char *core_path_arg,
                            char *flags_buf, char **flags_out,
                            char **expect_out) {
  int argc = 0;
  char *flagv[32];
  int flagc = 0;
  int has_native_backend = 0;
  int explicit_executor = 0;
  char *expected_exit = NULL;
  if (flags_out)
    *flags_out = NULL;
  if (expect_out)
    *expect_out = NULL;
  flags_buf[0] = '\0';
  char policy_flags[1024] = {0};
  read_error_meta(path, flags_out, expect_out);
  expected_exit = shape_meta_string(path, "expect_exit");
  const char *base_flags = flags_out && *flags_out ? *flags_out : NULL;
  if ((base_flags && *base_flags) || (matrix_flags && *matrix_flags)) {
    snprintf(flags_buf, 1024, "%s%s%s", base_flags ? base_flags : "",
             base_flags && *base_flags && matrix_flags && *matrix_flags ? " "
                                                                        : "",
             matrix_flags ? matrix_flags : "");
    trim_inplace(flags_buf);
    snprintf(policy_flags, sizeof(policy_flags), "%s", flags_buf);
    has_native_backend = native_backend_explicit(flags_buf);
    explicit_executor = flags_explicit_executor(flags_buf);
    flagc = split_words(flags_buf, flagv, 32);
  }
  if (!append_arg(argv, &argc, max, (char *)bin) ||
      !append_arg(argv, &argc, max, "-trace"))
    return 0;
  const char *warn_arg = test_warn_arg();
  if (warn_arg && !append_arg(argv, &argc, max, (char *)warn_arg))
    return 0;
  if (std_path) {
    snprintf(core_path_arg, PATH_MAX + 16, "--core-path=%s", std_path);
    if (!append_arg(argv, &argc, max, core_path_arg))
      return 0;
  }
  if (std_bc) {
    if (!append_arg(argv, &argc, max, "--core-bc") ||
        !append_arg(argv, &argc, max, (char *)std_bc))
      return 0;
  }
  if (path_is_probe_test(path) && !explicit_executor) {
    if (!append_arg(argv, &argc, max, "--native-only"))
      return 0;
  } else if (path_is_native_test(path) && !has_native_backend) {
    if (!append_arg(argv, &argc, max, "--native-backend") ||
        !append_arg(argv, &argc, max, "x86_64"))
      return 0;
  }
  for (int i = 0; i < flagc; i++) {
    if (!append_arg(argv, &argc, max, flagv[i]))
      return 0;
  }
  /*
   * Fixtures with expect_exit assert the program's process status. Ensure
   * these fixtures actually execute; the default native test route below is
   * compile-only (--native-only), which silently turns their runtime check
   * into a successful compile returning zero.
   */
  if (expected_exit && !explicit_executor &&
      !append_arg(argv, &argc, max, "--native"))
    return 0;
  if (expected_exit && !explicit_executor &&
      !append_arg(argv, &argc, max, "--run"))
    return 0;
  if (expected_exit)
    explicit_executor = 1;
  free(expected_exit);
  int requested_native = 0;
  if (test_path_is_benchmark(path))
    requested_native = test_env_truthy("NYTRIX_TEST_BENCHMARK_NATIVE");
  else if (test_path_is_runtime_domain(path))
    requested_native = test_env_truthy("NYTRIX_TEST_RUNTIME_NATIVE") &&
                       !shape_requests_jit(path);
  else if (path_is_stdlib_source(path))
    requested_native = test_env_truthy("NYTRIX_TEST_STD_NATIVE");
  if (requested_native && !explicit_executor &&
      !shape_expects_compile_failure(path) &&
      !native_only_explicit(policy_flags) &&
      !native_backend_is_llvm(policy_flags) &&
      !flags_contain_native_backend_word(policy_flags, "--emit-asm") &&
      !append_arg(argv, &argc, max, "--native-only"))
    return 0;
  if (shape_expects_compile_failure(path) &&
      !native_only_explicit(policy_flags) &&
      !append_arg(argv, &argc, max, "--stop-after=opt"))
    return 0;
  if (path_is_native_test(path) && !explicit_executor &&
      !shape_expects_compile_failure(path) &&
      !native_only_explicit(policy_flags) &&
      !native_backend_is_llvm(policy_flags) &&
      !flags_contain_native_backend_word(policy_flags, "--emit-asm") &&
      !append_arg(argv, &argc, max, "--native-only"))
    return 0;
  if (test_is_ownership_error_path(path)) {
    if (!append_arg(argv, &argc, max, "--ownership-strict"))
      return 0;
  }
  if (!append_arg(argv, &argc, max, "--no-progress"))
    return 0;
  return append_arg(argv, &argc, max,
                    (char *)(exec_path && *exec_path ? exec_path : path));
}

static const char *test_diag_root(void) {
  const char *root = getenv("NYTRIX_TEST_DIAG_DIR");
  return root && *root ? root : "build/diagnostics/tests";
}

static void test_diag_safe_name(const char *path, char *out, size_t out_len) {
  if (!out || out_len == 0)
    return;
  size_t n = 0;
  const unsigned char *p =
      (const unsigned char *)(path && *path ? path : "fixture");
  while (*p && n + 1 < out_len) {
    unsigned char c = *p++;
    if (isalnum(c) || c == '.' || c == '-' || c == '_')
      out[n++] = (char)c;
    else
      out[n++] = '_';
  }
  if (n == 0)
    out[n++] = 'f';
  out[n] = '\0';
  if (n > 160) {
    out[157] = '.';
    out[158] = '.';
    out[159] = '.';
    out[160] = '\0';
  }
}

static void test_diag_write_argv(FILE *f, const char *label,
                                 char *const argv[]) {
  if (!f || !argv)
    return;
  fprintf(f, "%s:\n", label ? label : "argv");
  for (int i = 0; argv[i]; ++i)
    fprintf(f, "  [%d] %s\n", i, argv[i]);
}

static void test_diag_write_environment(FILE *f) {
  static const char *keys[] = {"PATH",
                               "HOME",
                               "TMPDIR",
                               "NYTRIX_ROOT",
                               "NYTRIX_NY_FULL_BIN",
                               "NYTRIX_CORE_PATH",
                               "NYTRIX_STD_PATH",
                               "NYTRIX_BUILD_STD_PATH",
                               "NYTRIX_TEST_CORE_BC",
                               "NYTRIX_TEST_BUILD_ROOT",
                               "NYTRIX_TEST_WIN64_CC",
                               "NYTRIX_TEST_WIN64_RUNNER",
                               "NYTRIX_TEST_CORE_BC_CHECKER",
                               "NYTRIX_TEST_NY_FULL_BIN",
                               "NYTRIX_STD_CACHE",
                               "NYTRIX_JIT_CACHE",
                               "NYTRIX_AOT_CACHE",
                               "NYTRIX_TEST_CACHE",
                               "NYTRIX_TEST_NO_NATIVE_CACHE",
                               "NYTRIX_TEST_TIMEOUT",
                               "NYTRIX_TEST_WARN",
                               "NYTRIX_TRACE",
                               "NYTRIX_TRACE_CALLS",
                               "NYTRIX_TRACE_VALUES",
                               "NYTRIX_TRACE_VERBOSE",
                               "NYTRIX_TRACE_FILTER",
                               "NYTRIX_TEST_DEBUG_VERBOSE",
                               "NYTRIX_NATIVE_BACKEND",
                               "NYTRIX_HOST_TRIPLE",
                               "NYTRIX_HOST_CFLAGS",
                               "NYTRIX_HOST_LDFLAGS",
                               "CC",
                               "CFLAGS",
                               "LDFLAGS",
                               "ASAN_OPTIONS",
                               "UBSAN_OPTIONS",
                               "LD_LIBRARY_PATH",
                               "DYLD_LIBRARY_PATH",
                               "DISPLAY",
                               "WAYLAND_DISPLAY",
                               NULL};
  if (!f)
    return;
  for (size_t i = 0; keys[i]; ++i) {
    const char *value = getenv(keys[i]);
    fprintf(f, "%s=%s\n", keys[i], value ? value : "");
  }
}

static int test_diag_make_run_dir(char *out, size_t out_len) {
  const char *root = test_diag_root();
  if (!root || !*root || !out || out_len == 0)
    return 0;
  ny_ensure_dir_recursive(root);
  snprintf(out, out_len, "%s/run-%ld-%ld", root, (long)getpid(),
           (long)now_ms());
  ny_ensure_dir_recursive(out);
  return access(out, F_OK) == 0;
}

static int build_emit_argv(char **argv, int max, char *const base[],
                           const char *asm_path, const char *ir_path,
                           char *asm_flag, size_t asm_flag_len, char *ir_flag,
                           size_t ir_flag_len) {
  if (!argv || !base || !asm_path || !ir_path || max < 8)
    return 0;
  int base_count = 0;
  while (base[base_count])
    base_count++;
  if (base_count < 2)
    return 0;
  int argc = 0;
  for (int i = 0; i < base_count - 1; ++i) {
    if (!append_arg(argv, &argc, max, base[i]))
      return 0;
  }
  if (!append_arg(argv, &argc, max, "-emit-only"))
    return 0;
  snprintf(asm_flag, asm_flag_len, "--emit-asm=%s", asm_path);
  snprintf(ir_flag, ir_flag_len, "--emit-ir=%s", ir_path);
  if (!append_arg(argv, &argc, max, asm_flag) ||
      !append_arg(argv, &argc, max, ir_flag) ||
      !append_arg(argv, &argc, max, base[base_count - 1]))
    return 0;
  return 1;
}

static int run_debugger_replay(const char *debugger, char *const trace_argv[],
                               int timeout_sec, const char *output_path) {
  char *argv[192];
  int argc = 0;
  bool is_lldb = strstr(debugger, "lldb") != NULL;
  if (!append_arg(argv, &argc, 192, (char *)debugger))
    return 127;
  if (is_lldb) {
    append_arg(argv, &argc, 192, "--batch");
    append_arg(argv, &argc, 192, "-o");
    append_arg(argv, &argc, 192, "run");
    append_arg(argv, &argc, 192, "-k");
    append_arg(argv, &argc, 192,
               test_debug_verbose() ? "thread list"
                                    : "thread backtrace all -c 12");
    if (test_debug_verbose()) {
      append_arg(argv, &argc, 192, "-k");
      append_arg(argv, &argc, 192, "register read");
      append_arg(argv, &argc, 192, "-k");
      append_arg(argv, &argc, 192, "frame info");
      append_arg(argv, &argc, 192, "-k");
      append_arg(argv, &argc, 192, "frame variable -T -L");
      append_arg(argv, &argc, 192, "-k");
      append_arg(argv, &argc, 192, "disassemble --frame");
      append_arg(argv, &argc, 192, "-k");
      append_arg(argv, &argc, 192, "image list");
      append_arg(argv, &argc, 192, "-k");
      append_arg(argv, &argc, 192, "memory region $pc");
    }
    append_arg(argv, &argc, 192, "--");
  } else {
    append_arg(argv, &argc, 192, "-q");
    append_arg(argv, &argc, 192, "--batch");
    append_arg(argv, &argc, 192, "-ex");
    append_arg(argv, &argc, 192, "run");
    append_arg(argv, &argc, 192, "-ex");
    append_arg(argv, &argc, 192,
               test_debug_verbose() ? "thread apply all bt full"
                                    : "thread apply all bt 12");
    append_arg(argv, &argc, 192, "-ex");
    append_arg(argv, &argc, 192, "info registers");
    append_arg(argv, &argc, 192, "-ex");
    append_arg(argv, &argc, 192, "x/i $pc");
    if (test_debug_verbose()) {
      append_arg(argv, &argc, 192, "-ex");
      append_arg(argv, &argc, 192, "x/32i $pc-32");
      append_arg(argv, &argc, 192, "-ex");
      append_arg(argv, &argc, 192, "disassemble /r $pc-64,$pc+128");
      append_arg(argv, &argc, 192, "-ex");
      append_arg(argv, &argc, 192, "info files");
      append_arg(argv, &argc, 192, "-ex");
      append_arg(argv, &argc, 192, "info sharedlibrary");
      append_arg(argv, &argc, 192, "-ex");
      append_arg(argv, &argc, 192, "info proc mappings");
    }
    append_arg(argv, &argc, 192, "--args");
  }
  int prefix_end = argc;
#ifdef _WIN32
  /*
   * _spawnv leaves the launcher waiting outside the compiler process.
   */
  const char *full_bin = getenv("NYTRIX_NY_FULL_BIN");
#endif
  for (int i = 0; trace_argv[i]; i++) {
    const char *arg = trace_argv[i];
#ifdef _WIN32
    if (i == 0 && full_bin && *full_bin)
      arg = full_bin;
#endif
    if (!append_arg(argv, &argc, 192, (char *)arg))
      return 127;
  }
  int debug_timeout = timeout_sec;
  if (test_debug_verbose()) {
    debug_timeout = timeout_sec > 40 ? 120 : timeout_sec < 10 ? 30 : timeout_sec * 3;

  } else {
    /*
     * Compact crash replay is a bounded hint, not a second full test run.
     */
    if (debug_timeout < 8)
      debug_timeout = 8;
    if (debug_timeout > 15)
      debug_timeout = 15;
  }
  FILE *batch = ny_read_begin();
  FILE *reference = batch ? tmpfile() : NULL;
  char *plan = NULL;
  if (reference) {
    fprintf(reference, "%d\n", debug_timeout);
    for (int i = 1; i < prefix_end; ++i) fprintf(reference, "%s\n", argv[i]);
    if (ny_read_field(batch, is_lldb ? "lldb" : "gdb") &&
        ny_read_decimal(batch, !!test_debug_verbose()) &&
        ny_read_decimal(batch, timeout_sec))
      plan = ny_read_verified(batch, "test-debugger", reference);
    fclose(reference);
  }
  if (batch) fclose(batch);
  if (plan) {
    debug_timeout = atoi(plan);
    char *start = strchr(plan, '\n') + 1;
    for (int i = 1; i < prefix_end; ++i) {
      argv[i] = start;
      if (i + 1 < prefix_end) {
        char *end = strchr(start, '\n');
        *end = 0;
        start = end + 1;
      }
    }
  }
  int rc = run_debug_argv_capture(argv, debug_timeout, 1, output_path);
  free(plan);
  return rc;
}

/*
 * Keep failure replay on the same per-fixture timeout as the scheduler.  The
 * declaration lives here because replay helpers precede the path-policy
 * implementation below.
 */
static int test_timeout_for_path(const char *path, int default_timeout_sec);

static void print_core_dump_config(void) {
  if (!test_debug_verbose())
    return;
#if defined(__linux__)
  FILE *f = fopen("/proc/sys/kernel/core_pattern", "r");
  if (f) {
    char line[512];
    if (fgets(line, sizeof(line), f)) {
      trim_inplace(line);
      printf("%s[debug]%s core_pattern=%s\n", nyt_clr(NYT_GRAY),
             nyt_clr(NYT_RESET), line);
    }
    fclose(f);
  }
#elif defined(__APPLE__)
  char path[PATH_MAX];
  size_t n = sizeof(path);
  if (sysctlbyname("kern.corefile", path, &n, NULL, 0) == 0 && path[0])
    printf("%s[debug]%s corefile=%s\n", nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET),
           path);
#elif defined(_WIN32)
  printf("%s[debug]%s Windows crash dumps depend on WER/local dump policy; "
         "debugger replay is used when available\n",
         nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET));
#endif
}

static void debug_replay_failed_tests(StrVec *failed_paths, const char *bin,
                                      const char *std_path, const char *std_bc,
                                      int timeout_sec) {
  if (!failed_paths || failed_paths->len == 0 || !test_debug_failures_enabled())
    return;
  char diag_run_dir[PATH_MAX] = {0};
  int have_diag_dir =
      test_diag_make_run_dir(diag_run_dir, sizeof(diag_run_dir));
  print_section("Failure Replay");
  printf("  %zu failure(s) · raw diagnostics: %s\n", failed_paths->len,
         have_diag_dir ? diag_run_dir : "unavailable");
  print_core_dump_config();
  const char *debugger = test_debugger_name();
  if (!debugger)
    printf(
        "  debugger: unavailable; trace/IR/assembly artifacts still saved\n");
  /*
   * Replays exist to explain a failure; past a handful, the cause is shared.
   */
  size_t replay_limit = failed_paths->len;
  if (replay_limit > NY_TEST_MAX_FAILURE_REPLAYS) {
    replay_limit = NY_TEST_MAX_FAILURE_REPLAYS;
    printf("  replaying the first %zu of %zu failures\n", replay_limit,
           failed_paths->len);
  }
  for (size_t i = 0; i < replay_limit; i++) {
    const char *path = failed_paths->items[i];
    int fixture_timeout = test_timeout_for_path(path, timeout_sec);
    char *materialized_path = NULL;
    const char *exec_path = path;
    if (path && shape_path_is_nshape(path)) {
      materialized_path = materialize_shape_ny_source(path);
      if (!materialized_path) {
        printf("%s[debug]%s cannot materialize shape source for %s\n",
               nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), disp_path(path));
        continue;
      }
      exec_path = materialized_path;
    }

    char *matrix = path && shape_path_is_nshape(path)
                       ? shape_meta_string(path, "flags_matrix")
                       : NULL;
    char matrix_buf[4096] = {0};
    char *rows[64];
    int rowc = 0;
    if (matrix && *matrix) {
      snprintf(matrix_buf, sizeof(matrix_buf), "%s", matrix);
      rowc = split_flag_matrix_rows(matrix_buf, rows, 64);
    }
    int variants = rowc > 0 ? rowc : 1;
    for (int variant = 0; variant < variants; variant++) {
      const char *matrix_flags = rowc > 0 ? rows[variant] : NULL;
      char core_path_arg[PATH_MAX + 16];
      char flags_buf[1024];
      char *flags = NULL;
      char *expect = NULL;
      char *trace_argv[96];
      if (!build_trace_argv(trace_argv, 96, bin, path, exec_path, std_path,
                            std_bc, matrix_flags, core_path_arg, flags_buf,
                            &flags, &expect)) {
        printf("%s[debug]%s cannot build replay argv for %s\n",
               nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), disp_path(path));
        error_meta_free(flags, expect);
        continue;
      }
      char case_name[PATH_MAX];
      char case_dir[PATH_MAX] = {0};
      char source_path[PATH_MAX] = {0};
      char meta_path[PATH_MAX] = {0};
      char env_path[PATH_MAX] = {0};
      char trace_path[PATH_MAX] = {0};
      char compile_path[PATH_MAX] = {0};
      char asm_path[PATH_MAX] = {0};
      char ir_path[PATH_MAX] = {0};
      char gdb_path[PATH_MAX] = {0};
      int have_case_dir = 0;
      if (have_diag_dir) {
        test_diag_safe_name(path, case_name, sizeof(case_name));
        snprintf(case_dir, sizeof(case_dir), "%s/%03zu-%s-v%d", diag_run_dir,
                 i + 1, case_name, variant + 1);
        ny_ensure_dir_recursive(case_dir);
        have_case_dir = access(case_dir, F_OK) == 0;
        if (have_case_dir) {
          snprintf(source_path, sizeof(source_path), "%s/source.ny", case_dir);
          snprintf(meta_path, sizeof(meta_path), "%s/metadata.txt", case_dir);
          snprintf(env_path, sizeof(env_path), "%s/environment.txt", case_dir);
          snprintf(trace_path, sizeof(trace_path), "%s/trace.txt", case_dir);
          snprintf(compile_path, sizeof(compile_path), "%s/emit.log", case_dir);
          snprintf(asm_path, sizeof(asm_path), "%s/program.s", case_dir);
          snprintf(ir_path, sizeof(ir_path), "%s/program.ll", case_dir);
          snprintf(gdb_path, sizeof(gdb_path), "%s/gdb.txt", case_dir);
          if (exec_path && ny_copy_file(exec_path, source_path) != 0)
            source_path[0] = '\0';
          FILE *ef = fopen(env_path, "w");
          if (ef) {
            test_diag_write_environment(ef);
            fclose(ef);
          }
          FILE *mf = fopen(meta_path, "w");
          if (mf) {
            fprintf(mf, "fixture=%s\n", path ? path : "");
            fprintf(mf, "display=%s\n", disp_path(path));
            fprintf(mf, "source=%s\n", exec_path ? exec_path : "");
            fprintf(mf, "variant=%d\n", variant + 1);
            fprintf(mf, "matrix_flags=%s\n", matrix_flags ? matrix_flags : "");
            fprintf(mf, "fixture_flags=%s\n", flags ? flags : "");
            fprintf(mf, "expect=%s\n", expect ? expect : "");
            fprintf(mf, "binary=%s\n", bin ? bin : "");
            fprintf(mf, "timeout_sec=%d\n", fixture_timeout);
            test_diag_write_argv(mf, "trace_argv", trace_argv);
            fclose(mf);
          }
        }
      }
      if (matrix_flags && *matrix_flags)
        printf("%s[debug]%s replay flags: %s\n", nyt_clr(NYT_GRAY),
               nyt_clr(NYT_RESET), matrix_flags);
      gh_group_begin("trace replay", path);
      int trace_rc = run_debug_argv_capture(trace_argv, fixture_timeout, 0,
                                            have_case_dir ? trace_path : NULL);
      compact_debug_print_summary("trace", path,
                                  have_case_dir ? trace_path : NULL, trace_rc);
      gh_group_end();
      /*
       * A passing replay variant needs no second compiler invocation merely
       * to save assembly. Reserve emit artifacts for the variant that
       * actually reproduces the failure.
       */
      if (have_case_dir && trace_rc != 0) {
        char *emit_argv[112];
        char asm_flag[PATH_MAX + 32];
        char ir_flag[PATH_MAX + 32];
        if (build_emit_argv(emit_argv, 112, trace_argv, asm_path, ir_path,
                            asm_flag, sizeof(asm_flag), ir_flag,
                            sizeof(ir_flag))) {
          int emit_rc = run_debug_argv_capture(emit_argv, fixture_timeout, 0,
                                               compile_path);
          if (emit_rc != 0)
            printf("    emit: rc=%d (see emit.log)\n", emit_rc);
          FILE *mf = fopen(meta_path, "a");
          if (mf) {
            fprintf(mf, "emit_rc=%d\n", emit_rc);
            test_diag_write_argv(mf, "emit_argv", emit_argv);
            fclose(mf);
          }
        }
      }
      if (trace_rc != 0 && debugger && test_debugger_for_rc(trace_rc)) {
        gh_group_begin("debugger replay", path);
        int gdb_rc = run_debugger_replay(debugger, trace_argv, fixture_timeout,
                                         have_case_dir ? gdb_path : NULL);
        compact_debug_print_summary("debugger", path,
                                    have_case_dir ? gdb_path : NULL, gdb_rc);
        if (have_case_dir) {
          FILE *mf = fopen(meta_path, "a");
          if (mf) {
            fprintf(mf, "debugger=%s\n", debugger);
            fprintf(mf, "debugger_rc=%d\n", gdb_rc);
            fclose(mf);
          }
        }
        gh_group_end();
      }
      if (have_case_dir)
        printf("    artifacts: %s\n", case_dir);
      error_meta_free(flags, expect);
    }
    free(matrix);
    if (materialized_path) {
      shape_remove_materialized(materialized_path);
      free(materialized_path);
    }
  }
}

static char *read_small_file(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return strdup("");
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return strdup("");
  }
  long size = ftell(f);
  if (size < 0)
    size = 0;
  if (size > 262144)
    size = 262144;
  rewind(f);
  char *buf = (char *)calloc((size_t)size + 1, 1);
  if (!buf) {
    fclose(f);
    return strdup("");
  }
  bool ok = size == 0 || fread(buf, 1, (size_t)size, f) == (size_t)size;
  if (fclose(f) != 0) ok = false;
  if (!ok) { free(buf); return NULL; }
  return buf;
}

/*
 * Read a whole file (any size) into a heap string.  Used for diagnostic dumps
 * (NYIR text, assembly) that can exceed the small_file cap.
 */
static char *read_whole_file(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return NULL;
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return NULL;
  }
  long size = ftell(f);
  if (size < 0 || (uintmax_t)size >= SIZE_MAX || fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return NULL;
  }
  char *buf = (char *)malloc((size_t)size + 1);
  if (!buf) {
    fclose(f);
    return NULL;
  }
  bool ok = fread(buf, 1, (size_t)size, f) == (size_t)size && !ferror(f);
  if (fclose(f) != 0) ok = false;
  if (!ok) { free(buf); return NULL; }
  buf[size] = 0;
  return buf;
}

static int repl_output_has_failure(const char *out) {
  if (!out || !*out)
    return 0;
  return strstr(out, "[E") || strstr(out, " error:") ||
         strstr(out, "PanicError") || strstr(out, "SegmentationFault") ||
         strstr(out, "Nytrix trace");
}

static char *repl_fixture_paste_body(const char *src) {
  if (!src)
    return strdup("");
  size_t n = strlen(src);
  char *out = (char *)malloc(n + 1);
  if (!out)
    return NULL;
  size_t used = 0;
  const char *p = src;
  while (*p) {
    const char *next = strchr(p, '\n');
    const char *line_end = next ? next : p + strlen(p);
    size_t line_len = (size_t)(line_end - p);
    memmove(out + used, p, line_len);
    used += line_len;
    if (next)
      out[used++] = '\n';
    if (!next)
      break;
    p = next + 1;
  }
  out[used] = '\0';
  return out;
}

static char *repl_clean_output_text(const char *out) {
  if (!out) {
    char *empty = malloc(1);
    if (empty)
      empty[0] = '\0';
    return empty;
  }
  size_t cap = strlen(out) + 1;
  char *clean = malloc(cap ? cap : 1);
  if (!clean)
    return NULL;
  size_t n = 0;
  for (const char *s = out; *s && n + 1 < cap;) {
    unsigned char ch = (unsigned char)*s++;
    if (ch == 0x1b) {
      if (*s == '[') {
        s++;
        while (*s) {
          unsigned char c = (unsigned char)*s++;
          if (c >= 0x40 && c <= 0x7e)
            break;
        }
      }
      continue;
    }
    if (ch == '\r' || ch == '\n' || ch == '\t') {
      clean[n++] = ' ';
      continue;
    }
    if (ch < 0x20 || ch == 0x7f)
      continue;
    clean[n++] = (char)ch;
  }
  clean[n] = '\0';
  return clean;
}

static int repl_output_has_expect_line(const char *out, const char *expect) {
  if (!out || !*out || !expect || !*expect)
    return 0;
  char *clean = repl_clean_output_text(out);
  if (!clean)
    return 0;
  int ok = 1;
  size_t clean_len = strlen(clean);
  const char *p = expect;
  while (*p && ok) {
    const char *end = strchr(p, '\n');
    size_t len = end ? (size_t)(end - p) : strlen(p);
    if (len) {
      size_t count = 0;
      const char *hit = clean;
      while ((hit = ny_memmem(hit, clean_len - (size_t)(hit - clean), p,
                              len)) != NULL) {
        count++;
        hit += len;
      }
      size_t required = 1;
      for (const char *prior = expect; prior < p;) {
        const char *prior_end = strchr(prior, '\n');
        size_t prior_len =
            prior_end ? (size_t)(prior_end - prior) : strlen(prior);
        if (prior_len == len && memcmp(prior, p, len) == 0)
          required++;
        if (!prior_end)
          break;
        prior = prior_end + 1;
      }
      ok = count >= required;
    }
    if (!end)
      break;
    p = end + 1;
  }
  free(clean);
  return ok;
}

#ifndef _WIN32
static pid_t repl_spawn_pty(char *const argv[], int *master_fd) {
  *master_fd = -1;
  int master = posix_openpt(O_RDWR | O_NOCTTY);
  if (master < 0)
    return -1;
  if (grantpt(master) != 0 || unlockpt(master) != 0) {
    close(master);
    return -1;
  }
  char *slave_name = ptsname(master);
  if (!slave_name) {
    close(master);
    return -1;
  }
  pid_t pid = fork();
  if (pid == 0) {
    apply_test_child_env(1);
    ny_setenv("NYTRIX_REPL_TEST_PASTE_SUBMIT", "1", 1);
    setsid();
    int slave = open(slave_name, O_RDWR | O_NOCTTY);
    if (slave < 0)
      _exit(127);
    (void)ioctl(slave, TIOCSCTTY, 0);
    dup2(slave, STDIN_FILENO);
    dup2(slave, STDOUT_FILENO);
    dup2(slave, STDERR_FILENO);
    if (slave > STDERR_FILENO)
      close(slave);
    close(master);
    ny_tool_exec(argv[0], argv, NY_EXACT);
    _exit(127);
  }
  if (pid < 0) {
    close(master);
    return -1;
  }
  *master_fd = master;
  return pid;
}

static void repl_append_output(char **out, size_t *len, size_t *cap,
                               const char *buf, size_t n) {
  if (!out || !len || !cap || !buf || n == 0)
    return;
  if (*len + n + 1 > *cap) {
    size_t next = *cap ? *cap : 4096;
    while (*len + n + 1 > next)
      next *= 2;
    if (next > 262144)
      next = 262144;
    if (*len + n + 1 > next)
      n = next > *len + 1 ? next - *len - 1 : 0;
    char *p = (char *)realloc(*out, next);
    if (!p)
      return;
    *out = p;
    *cap = next;
  }
  if (n == 0)
    return;
  memmove(*out + *len, buf, n);
  *len += n;
  (*out)[*len] = '\0';
}

#endif

static int run_progress_selftest(const char *bin, int timeout_sec) {
  double start_ms = now_ms();
#ifdef _WIN32
  (void)bin;
  (void)timeout_sec;
  printf("progress selftest: skipped (pty unavailable on Windows)\n");
  return 0;
#else
  char src_path[PATH_MAX];
  snprintf(src_path, sizeof(src_path), "%s/ny-progress-selftest-%ld-XXXXXX.ny",
           nyt_temp_dir(), (long)getpid());
  int src_fd = mkstemps(src_path, 3);
  if (src_fd < 0) {
    printf("progress selftest: mkstemps failed\n");
    return 1;
  }
  const char src[] = "1 + 2 * 3\n";
  if (write(src_fd, src, sizeof(src) - 1) != (ssize_t)(sizeof(src) - 1)) {
    close(src_fd);
    remove(src_path);
    printf("progress selftest: source write failed\n");
    return 1;
  }
  close(src_fd);

  char *argv[12];
  int argc = 0;
  argv[argc++] = (char *)bin;
  argv[argc++] = "--progress";
  argv[argc++] = "-emit-only";
  argv[argc++] = src_path;
  argv[argc] = NULL;

  int master = -1;
  pid_t pid = repl_spawn_pty(argv, &master);
  if (pid <= 0 || master < 0) {
    remove(src_path);
    printf("progress selftest: pty spawn failed\n");
    return 1;
  }
  int flags = fcntl(master, F_GETFL, 0);
  if (flags >= 0)
    fcntl(master, F_SETFL, flags | O_NONBLOCK);

  char *out = NULL;
  size_t out_len = 0, out_cap = 0;
  int status = 0, timed_out = 0, exited = 0;
  double timeout_ms = (double)timeout_sec * 1000.0;
  while (!exited) {
    char buf[4096];
    ssize_t r = read(master, buf, sizeof(buf));
    if (r > 0)
      repl_append_output(&out, &out_len, &out_cap, buf, (size_t)r);
    else if (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK)
      break;

    pid_t wr = waitpid(pid, &status, WNOHANG);
    if (wr == pid) {
      exited = 1;
      break;
    }
    if (wr < 0 && errno != EINTR)
      break;
    if (now_ms() - start_ms >= timeout_ms) {
      ny_test_kill_group(pid);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
      }
      timed_out = 1;
      break;
    }
    poll_sleep();
  }
  for (;;) {
    char buf[4096];
    ssize_t r = read(master, buf, sizeof(buf));
    if (r > 0)
      repl_append_output(&out, &out_len, &out_cap, buf, (size_t)r);
    else
      break;
  }
  close(master);
  remove(src_path);

  int rc = timed_out ? NY_TEST_TIMEOUT_RC : child_status_rc(status);
  int ok = rc == 0 && out && strstr(out, "nytrix compile") &&
           strstr(out, "completed") && !strstr(out, "Segmentation fault") &&
           !strstr(out, "Assertion failed") && !strstr(out, "JIT failed:");
  if (ok) {
    printf("progress selftest: passed in %dms\n", (int)(now_ms() - start_ms));
    free(out);
    return 0;
  }
  printf("progress selftest: failed rc=%d timed_out=%d\n", rc, timed_out);
  if (out && *out)
    fputs(out, stdout);
  free(out);
  remove(src_path);
  return 1;
#endif
}

static int run_repl_paste_case(const char *bin, const char *path,
                               const char *std_path, const char *std_bc,
                               int timeout_sec, int *dur_ms, char *why,
                               size_t why_len) {
  double start_ms = now_ms();
#ifdef _WIN32
  (void)bin;
  (void)path;
  (void)std_path;
  (void)std_bc;
  (void)timeout_sec;
  if (dur_ms)
    *dur_ms = (int)(now_ms() - start_ms);
  snprintf(why, why_len, "repl pty unavailable on Windows");
  return 2;
#else
  /*
   * REPL cases live in .nshape files: `repl.nshape:test_repl_dict` names a
   * shape, so the paste is its embedded `ny` source, not the file itself.
   */
  char *src = shape_path_is_nshape(path) ? shape_source_block(path, "ny")
                                         : read_small_file(path);
  char *expect = shape_meta_string(path, "repl_expect");
  char *commands = shape_meta_string(path, "repl_commands");
  /*
   * A case may be driven by `repl_commands` alone (empty source block).
   */
  if (!src && commands && *commands)
    src = strdup("");
  if (!src || (!*src && !(commands && *commands))) {
    free(src);
    free(expect);
    free(commands);
    snprintf(why, why_len, "empty repl paste fixture");
    return 0;
  }
  if (commands && *commands && commands[strlen(commands) - 1] != '\n') {
    size_t n = strlen(commands);
    char *with_newline = (char *)realloc(commands, n + 2);
    if (!with_newline) {
      free(src);
      free(expect);
      free(commands);
      snprintf(why, why_len, "out of memory");
      return 0;
    }
    commands = with_newline;
    commands[n] = '\n';
    commands[n + 1] = '\0';
  }
  char *paste_src = repl_fixture_paste_body(src);
  if (!paste_src) {
    free(src);
    free(expect);
    free(commands);
    snprintf(why, why_len, "out of memory");
    return 0;
  }
  const char *prefix = "\033[200~";
  const char *suffix = "\033[201~\n";
  const char *quit_input = ":quit\n";
  const size_t quit_len = strlen(quit_input);
  size_t paste_len = strlen(prefix) + strlen(paste_src) + strlen(suffix);
  char *paste_input = (char *)malloc(paste_len + 1);
  if (!paste_input) {
    free(src);
    free(paste_src);
    free(expect);
    free(commands);
    snprintf(why, why_len, "out of memory");
    return 0;
  }
  if (*paste_src)
    snprintf(paste_input, paste_len + 1, "%s%s%s", prefix, paste_src, suffix);
  else
    paste_input[0] = '\0';
  free(src);
  free(paste_src);

  char *argv[12];
  char core_path_arg[PATH_MAX + 16];
  int argc = 0;
  argv[argc++] = (char *)bin;
  argv[argc++] = "-i";
  push_test_warn_arg(argv, &argc, 12);
  if (std_path) {
    snprintf(core_path_arg, sizeof(core_path_arg), "--core-path=%s", std_path);
    argv[argc++] = core_path_arg;
  }
  if (std_bc) {
    argv[argc++] = "--core-bc";
    argv[argc++] = (char *)std_bc;
  }
  argv[argc] = NULL;

  int master = -1;
  pid_t pid = repl_spawn_pty(argv, &master);
  if (pid <= 0 || master < 0) {
    free(paste_input);
    free(commands);
    free(expect);
    snprintf(why, why_len, "pty spawn failed");
    return 0;
  }
  int flags = fcntl(master, F_GETFL, 0);
  if (flags >= 0)
    fcntl(master, F_SETFL, flags | O_NONBLOCK);

  char *out = NULL;
  size_t out_len = 0, out_cap = 0, sent_paste = 0, sent_quit = 0;
  size_t sent_commands = 0;
  size_t commands_len = commands ? strlen(commands) : 0;
  int status = 0, timed_out = 0, exited = 0;
  int quit_requested = 0;
  double paste_sent_ms = 0.0;
  double timeout_ms = (double)timeout_sec * 1000.0;
  double quit_grace_ms = timeout_ms * 0.25;
  if (quit_grace_ms < 3000.0)
    quit_grace_ms = 3000.0;
  if (quit_grace_ms > 10000.0)
    quit_grace_ms = 10000.0;
  while (!exited) {
    while (sent_paste < paste_len) {
      ssize_t w =
          write(master, paste_input + sent_paste, paste_len - sent_paste);
      if (w > 0) {
        sent_paste += (size_t)w;
        if (sent_paste == paste_len)
          paste_sent_ms = now_ms();
        continue;
      }
      if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR))
        break;
      break;
    }
    /*
     * Let the pasted source finish before sending REPL meta commands.  The
     * terminal can otherwise deliver both buffers in one read, causing the
     * command text to be consumed as part of the bracketed paste.
     */
    if (commands_len && sent_paste == paste_len &&
        now_ms() - paste_sent_ms >= 100.0) {
      while (sent_commands < commands_len) {
        ssize_t w = write(master, commands + sent_commands,
                          commands_len - sent_commands);
        if (w > 0) {
          sent_commands += (size_t)w;
          continue;
        }
        if (w < 0 &&
            (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR))
          break;
        break;
      }
    }
    while (quit_requested && sent_quit < quit_len) {
      ssize_t w = write(master, quit_input + sent_quit, quit_len - sent_quit);
      if (w > 0) {
        sent_quit += (size_t)w;
        continue;
      }
      if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR))
        break;
      break;
    }

    char buf[4096];
    for (;;) {
      ssize_t r = read(master, buf, sizeof(buf));
      if (r > 0) {
        repl_append_output(&out, &out_len, &out_cap, buf, (size_t)r);
        continue;
      }
      if (r < 0 && errno == EINTR)
        continue;
      break;
    }

    if (!quit_requested && sent_paste == paste_len &&
        sent_commands == commands_len) {
      const char *cur = out ? out : "";
      /*
       * The fixture marker is printed by its final source statement.  Waiting
       * for a prompt as well is brittle across prompt/color modes and used to
       * burn the full 10s quit grace on every successful cold REPL fixture.
       */
      int saw_expect_now = repl_output_has_expect_line(cur, expect);
      if (saw_expect_now ||
          (paste_sent_ms > 0.0 && now_ms() - paste_sent_ms >= quit_grace_ms))
        quit_requested = 1;
    }

    pid_t wr = waitpid(pid, &status, WNOHANG);
    if (wr == pid) {
      exited = 1;
      break;
    }
    if (wr < 0 && errno != EINTR) {
      status = 127;
      exited = 1;
      break;
    }
    if (now_ms() - start_ms >= timeout_ms) {
      timed_out = 1;
      ny_test_kill_group(pid);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
      }
      exited = 1;
      break;
    }
    poll_sleep();
  }
  char buf[4096];
  for (;;) {
    ssize_t r = read(master, buf, sizeof(buf));
    if (r > 0) {
      repl_append_output(&out, &out_len, &out_cap, buf, (size_t)r);
      continue;
    }
    if (r < 0 && errno == EINTR)
      continue;
    break;
  }
  close(master);
  free(paste_input);
  free(commands);
  if (dur_ms)
    *dur_ms = (int)(now_ms() - start_ms);
  int rc = timed_out ? NY_TEST_TIMEOUT_RC : child_status_rc(status);
  int saw_expect = repl_output_has_expect_line(out ? out : "", expect);
  int failed =
      timed_out || (!saw_expect && (repl_output_has_failure(out) || rc != 0));
  if (!failed && expect && !saw_expect) {
    snprintf(why, why_len, "missing repl output: %s", expect);
    failed = 1;
  }
  if (failed) {
    if (timed_out)
      snprintf(why, why_len, "timeout=%ds", timeout_sec);
    else if (!why[0])
      snprintf(why, why_len, "rc=%d", rc);
    free(expect);
    free(out);
    return 0;
  }
  free(expect);
  free(out);
  return 1;
#endif
}

static int run_error_case(const char *bin, const char *path,
                          const char *std_path, const char *std_bc,
                          int timeout_sec, const char *flags,
                          const char *expect, int *dur_ms, char *why,
                          size_t why_len) {
  char *materialized_path = NULL;
  const char *exec_path = path;
  if (path && shape_path_is_nshape(path)) {
    materialized_path = materialize_shape_ny_source(path);
    if (!materialized_path) {
      snprintf(why, why_len, "shape source ny block missing");
      return 0;
    }
    exec_path = materialized_path;
  }
  char flags_buf[1024];
  flags_buf[0] = '\0';
  if (flags && *flags) {
    snprintf(flags_buf, sizeof(flags_buf), "%s", flags);
    trim_inplace(flags_buf);
  }
  bool ownership_case =
      path && (strstr(path, "etc/labs/tests/lang/errors/ownership/") != NULL ||
               strstr(path, "etc/labs/tests/lang/memory/") != NULL);
  char *flagv[32];
  int flagc = split_words(flags_buf, flagv, 32);

  char *argv[80];
  char core_path_arg[PATH_MAX + 16];
  int argc = 0;
  argv[argc++] = (char *)bin;
  if (std_path) {
    snprintf(core_path_arg, sizeof(core_path_arg), "--core-path=%s", std_path);
    argv[argc++] = core_path_arg;
  }
  if (std_bc) {
    argv[argc++] = "--core-bc";
    argv[argc++] = (char *)std_bc;
  }
  for (int i = 0; i < flagc && argc < 76; i++)
    argv[argc++] = flagv[i];
  if (ownership_case && argc < 76)
    argv[argc++] = "--ownership-strict";
  argv[argc++] = (char *)exec_path;
  argv[argc] = NULL;

  char tmp[PATH_MAX];
#ifdef _WIN32
  char tmp_dir[PATH_MAX];
  DWORD tmp_len = GetTempPathA((DWORD)sizeof(tmp_dir), tmp_dir);
  if (tmp_len == 0 || tmp_len >= sizeof(tmp_dir))
    snprintf(tmp_dir, sizeof(tmp_dir), ".\\");
  static volatile LONG err_seq = 0;
  LONG seq = InterlockedIncrement((volatile LONG *)&err_seq);
  snprintf(tmp, sizeof(tmp), "%sny-error-%lu-%lu-%ld.log", tmp_dir,
           (unsigned long)GetCurrentProcessId(), (unsigned long)GetTickCount(),
           (long)seq);
#else
  snprintf(tmp, sizeof(tmp), "%s/ny-error-%ld-XXXXXX", nyt_temp_dir(),
           (long)getpid());
  int fd = mkstemp(tmp);
  if (fd < 0) {
    snprintf(why, why_len, "mkstemp failed");
    if (materialized_path) {
      shape_remove_materialized(materialized_path);
      free(materialized_path);
    }
    return 0;
  }
#endif

  double start_ms = now_ms();
#ifdef _WIN32
  char *old_ownership = NULL;
  char *old_ownership_strict = NULL;
  int had_ownership = 0;
  int had_ownership_strict = 0;
  if (ownership_case) {
    const char *v = getenv("NYTRIX_OWNERSHIP");
    if (v) {
      old_ownership = strdup(v);
      had_ownership = 1;
    }
    v = getenv("NYTRIX_OWNERSHIP_STRICT");
    if (v) {
      old_ownership_strict = strdup(v);
      had_ownership_strict = 1;
    }
    ny_setenv("NYTRIX_OWNERSHIP", "1", 1);
    ny_setenv("NYTRIX_OWNERSHIP_STRICT", "1", 1);
  }
  ny_test_proc_t pid = ny_test_spawn_argv(argv, tmp, 0, 1);
  if (ownership_case) {
    if (had_ownership)
      ny_setenv("NYTRIX_OWNERSHIP", old_ownership ? old_ownership : "", 1);
    else
      ny_unsetenv("NYTRIX_OWNERSHIP");
    if (had_ownership_strict)
      ny_setenv("NYTRIX_OWNERSHIP_STRICT",
                old_ownership_strict ? old_ownership_strict : "", 1);
    else
      ny_unsetenv("NYTRIX_OWNERSHIP_STRICT");
    free(old_ownership);
    free(old_ownership_strict);
  }
  if (!ny_test_proc_valid(pid)) {
    remove(tmp);
    if (materialized_path) {
      shape_remove_materialized(materialized_path);
      free(materialized_path);
    }
    snprintf(why, why_len, "spawn failed");
    return 0;
  }
  int timed_out = 0;
  int rc = ny_test_wait_rc(pid, timeout_sec, &timed_out);
  ny_test_proc_close(pid);
#else
  ny_test_proc_t pid = fork();
  if (pid == 0) {
    ny_test_isolate_child_group();
    apply_test_child_env(1);
    dup2(fd, STDOUT_FILENO);
    dup2(fd, STDERR_FILENO);
    close(fd);
    if (ownership_case) {
      ny_setenv("NYTRIX_OWNERSHIP", "1", 1);
      ny_setenv("NYTRIX_OWNERSHIP_STRICT", "1", 1);
    }
    apply_test_child_mem_limit();
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }

  if (pid <= 0) {
    close(fd);
    unlink(tmp);
    if (materialized_path) {
      shape_remove_materialized(materialized_path);
      free(materialized_path);
    }
    snprintf(why, why_len, "fork failed");
    return 0;
  }

  int status = 0;
  double timeout_ms = (double)timeout_sec * 1000.0;
  int timed_out = 0;
  for (;;) {
    pid_t r = waitpid(pid, &status, WNOHANG);
    if (r == pid)
      break;
    if (r < 0) {
      if (errno == EINTR)
        continue;
      close(fd);
      unlink(tmp);
      if (materialized_path) {
        shape_remove_materialized(materialized_path);
        free(materialized_path);
      }
      snprintf(why, why_len, "wait failed");
      return 0;
    }
    if (now_ms() - start_ms >= timeout_ms) {
      timed_out = 1;
      ny_test_kill_group(pid);
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
      }
      break;
    }
    poll_sleep();
  }
  int rc = child_status_rc(status);
#endif
  if (dur_ms)
    *dur_ms = (int)(now_ms() - start_ms);
#ifndef _WIN32
  close(fd);
#endif
  char *out = read_small_file(tmp);
  remove(tmp);
  if (materialized_path) {
    shape_remove_materialized(materialized_path);
    free(materialized_path);
  }

  if (timed_out) {
    snprintf(why, why_len, "timeout=%ds", timeout_sec);
    free(out);
    return 0;
  }

  if (rc == 0) {
    const char *last_output = out && *out ? out : "<empty>";
    for (const char *line = last_output; *line; ++line) {
      if (*line == '\n' && line[1])
        last_output = line + 1;
    }
    size_t last_output_len = strlen(last_output);
    while (last_output_len > 0 && (last_output[last_output_len - 1] == '\n' ||
                                   last_output[last_output_len - 1] == '\r'))
      last_output_len--;
    if (last_output_len > 180)
      last_output_len = 180;
    snprintf(why, why_len,
             "expected compile failure, got rc=0 (last output: %.*s)",
             (int)last_output_len, last_output);
    free(out);
    return 0;
  }

  /*
   * A diagnostic followed by a crash is not a clean rejection: the parser's
   * nesting limit once printed its error and then overflowed the C stack,
   * and the expected message alone let that pass.
   */
  if (rc > 128 && rc < 128 + 64) {
    snprintf(why, why_len, "compiler crashed (signal %d) instead of failing",
             rc - 128);
    free(out);
    return 0;
  }

  if (expect && *expect && !strstr(out, expect)) {
    char *nl = strchr(out, '\n');
    if (nl)
      *nl = '\0';
    snprintf(why, why_len,
             "missing expected diagnostic: %s (rc=%d, first output: %.180s)",
             expect, rc, out && *out ? out : "<empty>");
    free(out);
    return 0;
  }

  free(out);
  return 1;
}

static int run_suite(const char *suite_name, StrVec *files, const char *bin,
                     const char *std_path, const char *std_bc, StrVec *patterns,
                     int jobs, int timeout_sec, int *passed, int *failed,
                     int fail_fast, int force_compile_fail, SuiteStats *stats,
                     SuiteStats *benchmark_stats, SuiteStats *runtime_stats,
                     SuiteStats *native_stats, SuiteStats *interop_stats,
                     SuiteStats *probe_stats, SuiteStats *std_stats,
                     CacheDb *cache, int use_cache, TimingVec *timings,
                     StrVec *failed_paths, const char *cache_path);

static const char *test_path_basename(const char *path) {
  const char *slash = strrchr(path, '/');
#ifdef _WIN32
  const char *backslash = strrchr(path, '\\');
  if (backslash && (!slash || backslash > slash))
    slash = backslash;
#endif
  return slash ? slash + 1 : path;
}

static bool test_path_contains(const char *path, const char *pattern) {
  for (const char *start = path;; ++start) {
    const char *at = start;
    const char *needle = pattern;
    while (*at && *needle) {
      char path_char = *at == '\\' ? '/' : *at;
      char pattern_char = *needle == '\\' ? '/' : *needle;
      if (path_char != pattern_char)
        break;
      ++at;
      ++needle;
    }
    if (!*needle)
      return true;
    if (!*start)
      return false;
  }
}

static uint64_t file_content_hash(const char *p);
#include "inputs.h"

static bool test_filter_one(const char *path, const StrVec *patterns) {
  if (!patterns || !patterns->len) return true;
  for (size_t i = 0; i < patterns->len; ++i)
    if (test_path_contains(path, patterns->items[i])) return true;
  return false;
}

static int *test_filter_batch(const StrVec *files, const StrVec *patterns) {
  if (!patterns || !patterns->len || patterns->len > 256) return NULL;
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  int ok = 1;
  for (size_t i = 0; ok && i < patterns->len; ++i)
    ok = *patterns->items[i] && ny_read_field(batch, patterns->items[i]);
  ok = ok && ny_read_field(batch, "");
  for (size_t i = 0; ok && i < files->len; ++i)
    ok = ny_read_field(batch, files->items[i]);
  int *mask = ok ? ny_read_numbers(batch, "pattern", files->len) : NULL;
  fclose(batch);
  for (size_t i = 0; mask && i < files->len; ++i) {
    /*
     * Never allow a worker error to silently drop a matching fixture.
     */
    if (mask[i] > 1 || mask[i] != (int)test_filter_one(files->items[i], patterns)) {
      free(mask);
      return NULL;
    }
  }
  return mask;
}

static int run_error_suite(StrVec *files, const char *bin, const char *std_path,
                           const char *std_bc, StrVec *patterns, int jobs,
                           int timeout_sec, int *passed, int *failed,
                           SuiteStats *stats, CacheDb *cache, int use_cache,
                           TimingVec *timings, StrVec *failed_paths,
                           int fail_fast, const char *cache_path) {
  if (!files || files->len == 0)
    return 0;
  int *matches = test_filter_batch(files, patterns);
  StrVec selected = {0};
  for (size_t i = 0; i < files->len; i++) {
    const char *p = files->items[i];
    if (matches ? matches[i] : test_filter_one(p, patterns))
      sv_push(&selected, p);
  }
  free(matches);
  if (selected.len == 0) {
    sv_free(&selected);
    return 0;
  }
  ny_read_sort_paths(selected.items, selected.len, path_lex_cmp);

  StrVec parallel = {0};
  StrVec legacy = {0};
  for (size_t i = 0; i < selected.len; i++) {
    const char *p = selected.items[i];
    if (shape_path_is_nshape(p))
      sv_push(&parallel, p);
    else
      sv_push(&legacy, p);
  }
  sv_free(&selected);

  int rc = 0;
  if (parallel.len > 0) {
    rc = run_suite("Error", &parallel, bin, std_path, std_bc, patterns, jobs,
                   timeout_sec, passed, failed, fail_fast, 1, stats, NULL, NULL,
                   NULL, NULL, NULL, NULL, cache, use_cache, timings,
                   failed_paths, cache_path);
  }
  sv_free(&parallel);
  if (legacy.len == 0) {
    sv_free(&legacy);
    return rc;
  }

  selected = legacy;
  print_section("Error");
  for (size_t i = 0; i < selected.len; i++) {
    const char *p = selected.items[i];
    char *flags = NULL, *expect = NULL;
    read_error_meta(p, &flags, &expect);
    char *matrix =
        shape_path_is_nshape(p) ? shape_meta_string(p, "flags_matrix") : NULL;
    if (!expect)
      expect = strdup("error");
    uint64_t sig = test_sig(p, bin, std_path, std_bc);
    bool complete = sig != 0;
    const char *mode = "error-v2";
    sig = fnv1a_update(sig, mode, strlen(mode));
    if (flags)
      sig = fnv1a_update(sig, flags, strlen(flags));
    if (matrix && *matrix)
      sig = fnv1a_update(sig, matrix, strlen(matrix));
    if (expect)
      sig = fnv1a_update(sig, expect, strlen(expect));
    if (!complete) sig = 0;
    free(matrix);
    int pct = (int)(((i + 1) * 100) / (selected.len ? selected.len : 1));
    if (use_cache) {
      CacheRow *row = cache_find(cache, p);
      if (sig && row && row->ok == 1 && row->sig == sig && !test_forced(p)) {
        ++test_hits;
        int dur = row->dur_ms;
        (*passed)++;
        if (stats) {
          stats->tests++;
          stats->passed++;
          stats->sum_ms += dur;
          if (dur > stats->max_ms)
            stats->max_ms = dur;
        }
        timings_push(timings, p, dur, "Error", "pass");
        char time_label[32];
        format_test_time(time_label, sizeof(time_label), -1);
        char matrix_suffix[48];
        const char *matrix_detail = NULL;
        int matrix_count = test_flag_matrix_count(p);
        if (matrix_count > 1) {
          snprintf(matrix_suffix, sizeof(matrix_suffix), "(%d variants)",
                   matrix_count);
          matrix_detail = matrix_suffix;
        }
        print_test_progress_line(pct, "✓", NYT_GREEN, "✓", NYT_GREEN, "✓",
                                 NYT_GREEN, time_label, p, matrix_detail);
        error_meta_free(flags, expect);
        continue;
      }
    }
    ++test_affected;
    char why[512];
    why[0] = '\0';
    int dur = 0;
    int matrix_count = test_flag_matrix_count(p);
    if (matrix_count < 1)
      matrix_count = 1;
    char *matrix_value =
        shape_path_is_nshape(p) ? shape_meta_string(p, "flags_matrix") : NULL;
    char matrix_buf[4096] = {0};
    char *matrix_rows[64];
    int row_count = 0;
    if (matrix_value && *matrix_value) {
      snprintf(matrix_buf, sizeof(matrix_buf), "%s", matrix_value);
      row_count = split_flag_matrix_rows(matrix_buf, matrix_rows, 64);
    }
    free(matrix_value);
    int variants = row_count > 0 ? row_count : 1;
    int ok = 1;
    for (int variant = 0; variant < variants; variant++) {
      char variant_flags[1024];
      const char *row = row_count > 0 ? matrix_rows[variant] : NULL;
      snprintf(variant_flags, sizeof(variant_flags), "%s%s%s",
               flags ? flags : "", flags && *flags && row && *row ? " " : "",
               row ? row : "");
      int variant_dur = 0;
      char variant_why[512] = {0};
      if (!run_error_case(bin, p, std_path, std_bc, timeout_sec, variant_flags,
                          expect, &variant_dur, variant_why,
                          sizeof(variant_why))) {
        snprintf(why, sizeof(why), "variant %d/%d (%s): %s", variant + 1,
                 variants, row && *row ? row : "base flags",
                 variant_why[0] ? variant_why : "error mismatch");
        ok = 0;
        dur += variant_dur;
        break;
      }
      dur += variant_dur;
    }
    matrix_count = variants;
    if (ok) {
      (*passed)++;
      if (stats)
        stats->passed++;
      char time_label[32];
      format_test_time(time_label, sizeof(time_label), dur);
      char matrix_suffix[48];
      const char *matrix_detail = NULL;
      if (matrix_count > 1) {
        snprintf(matrix_suffix, sizeof(matrix_suffix), "(%d variants)",
                 matrix_count);
        matrix_detail = matrix_suffix;
      }
      print_test_progress_line(pct, "✓", NYT_GREEN, "✓", NYT_GREEN, "✓",
                               NYT_GREEN, time_label, p, matrix_detail);
    } else {
      (*failed)++;
      sv_push_unique(failed_paths, p);
      char time_label[32];
      char suffix[640];
      format_test_time(time_label, sizeof(time_label), dur);
      snprintf(suffix, sizeof(suffix), "(%s)", why[0] ? why : "error mismatch");
      print_test_progress_line(pct, "✗", NYT_RED, "✗", NYT_RED, "✗", NYT_RED,
                               time_label, p, suffix);
    }
    if (cache)
      cache_set(cache, p, sig, ok ? 1 : 0, dur, current_graph.data);
    if (use_cache && cache)
      cache_save(cache, cache_path);
    if (stats) {
      stats->tests++;
      stats->sum_ms += dur;
      if (dur > stats->max_ms)
        stats->max_ms = dur;
    }
    timings_push(timings, p, dur, "Error",
                 ok ? "pass"
                    : (strncmp(why, "timeout=", 8) == 0 ? "timeout" : "fail"));
    error_meta_free(flags, expect);
    if (fail_fast && !ok) {
      printf("[fail-fast] stopped after %s; remaining fixtures were not run\n",
             disp_path(p));
      break;
    }
  }
  sv_free(&selected);
  return 0;
}

static double now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

static double host_ram_gib(void);
static double host_ram_available_gib(void);

static int auto_test_jobs(void) {
  long logical = ny_cpu_count();
  if (logical <= 0)
    logical = 1;
  /*
   * Scale automatic workers across available cores while leaving headroom for
   * desktop responsiveness and host memory reserve.
   */
  int jobs = (int)(logical * 0.6);
  if (jobs < 1)
    jobs = 1;
  /*
   * Budget automatic workers against memory available right now. The latest
   * full suite peaked at 2.2 GiB per fixture; budget 2.5 GiB per worker and
   * reserve 8 GiB for the host. Explicit --jobs still passes through the
   * independent memory guard below.
   */
  double avail_gib = host_ram_available_gib();
  if (avail_gib > 0.0) {
    int ram_jobs = (int)((avail_gib - NY_TEST_HOST_MEMORY_RESERVE_GIB) /
                         NY_TEST_WORKER_MEMORY_GIB);
    if (ram_jobs < 1)
      ram_jobs = 1;
    if (jobs > ram_jobs)
      jobs = ram_jobs;
  }
  if (jobs > NY_TEST_MAX_AUTO_JOBS)
    jobs = NY_TEST_MAX_AUTO_JOBS;
  return jobs;
}

static int normalize_test_timeout(int timeout_sec) {
  if (timeout_sec <= 0)
    return NY_TEST_DEFAULT_TIMEOUT_SEC;
  if (timeout_sec > NY_TEST_MAX_TIMEOUT_SEC)
    return NY_TEST_MAX_TIMEOUT_SEC;
  return timeout_sec;
}

static uint64_t fnv1a_update(uint64_t h, const void *ptr, size_t n) {
  const unsigned char *p = (const unsigned char *)ptr;
  for (size_t i = 0; i < n; i++) {
    h ^= (uint64_t)p[i];
    h *= 1099511628211ULL;
  }
  return h;
}

/*
 * Content hash of the compiler binary.  mtime/size alone can survive a
 * rebuild (coarse timestamps, same-size relinks), which would let the
 * result cache serve a stale row computed against an older compiler.
 */
static uint64_t file_content_hash(const char *p) {
  uint64_t h = 1469598103934665603ULL;
  if (!p || !nyt_is_file(p))
    return 0;
  FILE *f = fopen(p, "rb");
  if (!f)
    return 0;
  unsigned char buf[8192];
  size_t n;
  while ((n = fread(buf, 1, sizeof(buf), f)) > 0)
    h = fnv1a_update(h, buf, n);
  if (ferror(f)) h = 0;
  fclose(f);
  return h;
}

static bool test_sig_inputs(const char *path, const char *bin,
                            const char *std_path, const char *std_bc,
                            uint64_t hashes[4], const char **mode) {
  static uint64_t bin_hash = 0;
  static bool bin_hash_ready = false;
  static const char *std_path_key = NULL;
  static const char *std_bc_key = NULL;
  static uint64_t std_path_hash = 0;
  static uint64_t std_bc_hash = 0;
  if (!bin_hash_ready) {
    uint64_t bin_content = file_content_hash(bin);
    bin_hash = bin_content;
    /*
     * `bin` is usually the launcher, which stays byte-identical across a
     * compiler-only rebuild.  The fixture result depends on ny-full, so fold
     * it in or a stale pass survives every compiler change.
     */
    const char *full = getenv("NYTRIX_NY_FULL_BIN");
    char sibling[PATH_MAX];
    if ((!full || !*full) && bin) {
      const char *slash = strrchr(bin, '/');
      int dir_len = slash ? (int)(slash - bin) + 1 : 0;
      int n = snprintf(sibling, sizeof(sibling), "%.*sny-full", dir_len, bin);
      full = n > 0 && (size_t)n < sizeof(sibling) ? sibling : NULL;
    }
    uint64_t full_hash = file_content_hash(full);
    bin_hash = fnv1a_update(bin_hash, &full_hash, sizeof(full_hash));
    /*
     * Formatter fixtures execute both the C launcher and its Ny artifact.
     * The compiler can remain byte-identical after a worker-only edit.
     */
    const char *fmt = getenv("NYTRIX_TEST_FMT_BIN");
    uint64_t fmt_hash = file_content_hash(fmt);
    bin_hash = fnv1a_update(bin_hash, &fmt_hash, sizeof(fmt_hash));
    const char *worker = getenv("NYTRIX_TEST_FMT_WORKER_BIN");
    char fmt_worker[PATH_MAX];
    if ((!worker || !*worker) && fmt) {
      const char *slash = strrchr(fmt, '/');
#ifdef _WIN32
      const char *backslash = strrchr(fmt, '\\');
      if (!slash || (backslash && backslash > slash))
        slash = backslash;
      const char *worker_name = "ny-fmt-structure.exe";
#else
      const char *worker_name = "ny-fmt-structure";
#endif
      int dir_len = slash ? (int)(slash - fmt) + 1 : 0;
      int n = snprintf(fmt_worker, sizeof(fmt_worker), "%.*s%s", dir_len,
                        fmt, worker_name);
      worker = n > 0 && (size_t)n < sizeof(fmt_worker) ? fmt_worker : NULL;
    }
    uint64_t worker_hash = file_content_hash(worker);
    bin_hash = fnv1a_update(bin_hash, &worker_hash, sizeof(worker_hash));
    bin_hash = test_signature_bin_fold(bin_content, full_hash, fmt_hash,
                                       worker_hash, bin_hash);
    bin_hash_ready = true;
  }
  if (std_path_key != std_path) {
    std_path_key = std_path;
    std_path_hash = file_content_hash(std_path);
  }
  if (std_bc_key != std_bc) {
    std_bc_key = std_bc;
    std_bc_hash = file_content_hash(std_bc);
  }
  /*
   * mtime/size are useful for cheap diagnostics, but are not a correctness
   * key: filesystems with coarse timestamps can preserve both across an
   * in-place edit.  Include content fingerprints for every input that can
   * affect the generated fixture, including the standard-library artifacts.
   * Those artifacts are immutable for one ny-test invocation, so hash each
   * once rather than rereading multi-megabyte bundles for every fixture.
   */
  hashes[0] = ny_hash64_cstr(path);
  hashes[1] = bin_hash;
  hashes[2] = std_path_hash;
  hashes[3] = std_bc_hash;
  *mode = path_is_native_test(path) ? "native:x86_64" : "default";
  return bin_hash && (!std_path || std_path_hash) && (!std_bc || std_bc_hash);
}

static uint64_t test_sig_prefix(const uint64_t hashes[4], const char *mode) {
  uint64_t h = fnv1a_update(1469598103934665603ULL, hashes, 4 * sizeof(*hashes));
  return fnv1a_update(h, mode, strlen(mode));
}

static uint64_t test_sig(const char *path, const char *bin,
                         const char *std_path, const char *std_bc) {
  uint64_t hashes[4];
  const char *mode;
  if (!test_sig_inputs(path, bin, std_path, std_bc, hashes, &mode)) return 0;
  uint64_t prefix = test_sig_prefix(hashes, mode);
  return test_input_signature(
      path, test_signature_prefix_worker(path, hashes, mode, prefix));
}

/*
 * Validate all prefixes before trusting a cache hit. The live dependency
 * graph is still walked at lookup and again when each fixture starts.
 */
static uint64_t *test_sig_batch(const StrVec *files, const char *bin,
                                const char *std_path, const char *std_bc) {
  if (!files->len || files->len > 25000) return NULL;
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  FILE *reference = tmpfile();
  if (!reference) {
    fclose(batch);
    return NULL;
  }
  uint64_t *prefix = calloc(files->len, sizeof(*prefix));
  int ok = prefix != NULL;
  for (size_t i = 0; ok && i < files->len; ++i) {
    uint64_t hashes[4];
    const char *mode;
    if (!test_sig_inputs(files->items[i], bin, std_path, std_bc, hashes, &mode)) {
      ok = 0;
      break;
    }
    prefix[i] = test_sig_prefix(hashes, mode);
    if (fprintf(reference, "%016" PRIx64 "\n", prefix[i]) <= 0) {
      ok = 0;
      break;
    }
    char bin_hex[17], std_path_hex[17], std_bc_hex[17];
    test_format_hex16(hashes[1], bin_hex, sizeof(bin_hex));
    test_format_hex16(hashes[2], std_path_hex, sizeof(std_path_hex));
    test_format_hex16(hashes[3], std_bc_hex, sizeof(std_bc_hex));
    ok = ny_read_field(batch, files->items[i]) &&
         ny_read_field(batch, bin_hex) &&
         ny_read_field(batch, std_path_hex) &&
         ny_read_field(batch, std_bc_hex) &&
         ny_read_field(batch, mode);
  }
  char *validated =
      ok ? ny_read_verified(batch, "test-sig-batch", reference) : NULL;
  fclose(reference);
  fclose(batch);
  if (validated) {
    const char *p = validated;
    for (size_t i = 0; ok && i < files->len; ++i) {
      const char *end = strchr(p, '\n');
      if (!end) end = p + strlen(p);
      if ((size_t)(end - p) != 16) {
        ok = 0;
        break;
      }
      char line[17];
      memcpy(line, p, 16);
      line[16] = 0;
      uint64_t key = 0;
      if (!test_parse_hex16(line, &key) || key != prefix[i]) ok = 0;
      p = *end ? end + 1 : end;
    }
    if (p && *p) ok = 0;
    free(validated);
  } else {
    ok = 0;
  }
  if (!ok) {
    free(prefix);
    return NULL;
  }
  return prefix;
}

static void cache_load(CacheDb *db, const char *path) {
  FILE *f = fopen(path, "r");
  if (!f)
    return;
  char line[32768];
  while (fgets(line, sizeof(line), f)) {
    uint64_t sum, sig;
    int ok, ms, off = 0;
    size_t n = strlen(line);
    if (!n || line[n-1] != '\n') continue;
    line[n-1] = 0;
    if (sscanf(line, "%16" SCNx64 "%n", &sum, &off) != 1 || off != 16 ||
        line[16] != '\t' || ny_hash64_cstr(line+17) != sum) continue;
    if (sscanf(line+17, "%16" SCNx64 "\t%1d\t%9d%n", &sig, &ok, &ms, &off) != 3 ||
        (ok != 0 && ok != 1) || ms < 0 || line[17+off] != '\t') continue;
    char *file = line + 18 + off, *inputs = strchr(file, '\t');
    if (!inputs || inputs == file) continue;
    *inputs++ = 0;
    cache_set(db, file, sig, ok, ms, inputs);
  }
  fclose(f);
}

static void cache_save(CacheDb *db, const char *path) {
  char tmp_path[PATH_MAX];
  if (!db || !path || !*path) return;
#ifdef _WIN32
  if (snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%ld", path,
               (long)getpid()) >= (int)sizeof(tmp_path)) return;
  FILE *f = fopen(tmp_path, "wx");
#else
  if (snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.XXXXXX", path) >=
      (int)sizeof(tmp_path)) return;
  int fd = mkstemp(tmp_path);
  if (fd < 0) return;
  FILE *f = fdopen(fd, "w");
  if (!f) { close(fd); remove(tmp_path); return; }
#endif
  if (!f) return;
  FILE *batch = db->len <= 100000 ? ny_read_begin() : NULL;
  FILE *reference = batch ? tmpfile() : NULL;
  bool use_worker = reference != NULL;
  for (size_t i = 0; i < db->len; i++) {
    CacheRow *r = &db->items[i];
    char row[32748];
    if (r->pending || !r->inputs || !*r->path || strpbrk(r->path, "\t\r\n") ||
        strpbrk(r->inputs, "\r\n") || r->dur_ms < 0 || r->dur_ms > 999999999)
      continue;
    int n = snprintf(row, sizeof(row), "%016" PRIx64 "\t%d\t%d\t%s\t%s",
                     r->sig, r->ok, r->dur_ms, r->path, r->inputs);
    if (n <= 0 || (size_t)n >= sizeof(row)) continue;
    char sum[17], sig[17];
    snprintf(sum, sizeof(sum), "%016" PRIx64, ny_hash64_cstr(row));
    fprintf(reference ? reference : f, "%s\t%s\n", sum, row);
    if (use_worker) {
      snprintf(sig, sizeof(sig), "%016" PRIx64, r->sig);
      use_worker = ny_read_field(batch, sum) && ny_read_field(batch, sig) &&
                   ny_read_decimal(batch, r->ok) && ny_read_decimal(batch, r->dur_ms) &&
                   ny_read_field(batch, r->path) && ny_read_field(batch, r->inputs);
    }
  }
  bool failed = false;
  if (reference) {
    char *verified = use_worker ? ny_read_verified(batch, "test-cache-row", reference) : NULL;
    if (verified) {
      fprintf(f, "%s\n", verified);
      free(verified);
    } else {
      failed = ferror(reference) || fseek(reference, 0, SEEK_SET) != 0;
      char buf[8192];
      size_t n;
      while (!failed && (n = fread(buf, 1, sizeof(buf), reference)) > 0)
        failed = fwrite(buf, 1, n, f) != n;
      failed = failed || ferror(reference);
    }
    fclose(reference);
  }
  if (batch) fclose(batch);
  bool io_error = failed || ferror(f);
  if (fclose(f) != 0 || io_error) {
    remove(tmp_path);
    return;
  }
#ifdef _WIN32
  remove(path);
#endif
  if (rename(tmp_path, path) != 0)
    remove(tmp_path);
}

static const char *disp_path(const char *p) {
  if (!p)
    return "";
  if (strncmp(p, "etc/labs/tests/", 15) == 0)
    return p + 15;
  return p;
}

static const char *host_os_name(void) {
#ifdef _WIN32
  return "windows";
#elif defined(__APPLE__)
  return "macos";
#elif defined(__linux__)
  return "linux";
#else
  return "unknown";
#endif
}

static const char *host_arch_name(void) {
#if defined(__aarch64__) || defined(_M_ARM64)
  return "arm64";
#elif defined(__x86_64__) || defined(_M_X64) || defined(_M_AMD64)
  return "amd64";
#elif defined(__i386__) || defined(_M_IX86)
  return "x86";
#else
  return "unknown";
#endif
}

static void host_cpu_name(char *buf, size_t cap) {
  if (!buf || cap == 0)
    return;
  snprintf(buf, cap, "unknown");
#ifdef _WIN32
  const char *id = getenv("PROCESSOR_IDENTIFIER");
  if (id && *id)
    snprintf(buf, cap, "%s", id);
#elif defined(__APPLE__)
  size_t n = cap;
  if (sysctlbyname("machdep.cpu.brand_string", buf, &n, NULL, 0) != 0 || !*buf)
    snprintf(buf, cap, "unknown");
#elif defined(__linux__)
  FILE *f = fopen("/proc/cpuinfo", "r");
  if (!f)
    return;
  char line[512];
  while (fgets(line, sizeof(line), f)) {
    if (strncmp(line, "model name", 10) != 0 &&
        strncmp(line, "Hardware", 8) != 0)
      continue;
    char *colon = strchr(line, ':');
    if (!colon)
      continue;
    colon++;
    trim_inplace(colon);
    snprintf(buf, cap, "%s", colon);
    break;
  }
  fclose(f);
#endif
  char *core_suffix = strstr(buf, "-Core Processor");
  if (core_suffix) {
    char *start = core_suffix;
    while (start > buf && start[-1] >= '0' && start[-1] <= '9')
      start--;
    if (start > buf && start[-1] == ' ') {
      start[-1] = '\0';
      trim_inplace(buf);
      return;
    }
  }
  const char *suffixes[] = {" Processor", " CPU"};
  for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); ++i) {
    size_t len = strlen(buf);
    size_t suffix_len = strlen(suffixes[i]);
    if (len > suffix_len && strcmp(buf + len - suffix_len, suffixes[i]) == 0) {
      buf[len - suffix_len] = '\0';
      trim_inplace(buf);
      break;
    }
  }
}

static void host_core_counts(int *physical, int *logical) {
  int l = (int)ny_cpu_count();
  int p = l > 1 ? l / 2 : l;
#ifdef _WIN32
  DWORD len = 0;
  GetLogicalProcessorInformation(NULL, &len);
  if (len > 0) {
    SYSTEM_LOGICAL_PROCESSOR_INFORMATION *info =
        (SYSTEM_LOGICAL_PROCESSOR_INFORMATION *)malloc(len);
    if (info && GetLogicalProcessorInformation(info, &len)) {
      int cores = 0;
      int threads = 0;
      size_t count = len / sizeof(*info);
      for (size_t i = 0; i < count; i++) {
        if (info[i].Relationship != RelationProcessorCore)
          continue;
        cores++;
        ULONG_PTR mask = info[i].ProcessorMask;
        while (mask) {
          threads += (int)(mask & 1u);
          mask >>= 1;
        }
      }
      if (cores > 0)
        p = cores;
      if (threads > 0)
        l = threads;
    }
    free(info);
  }
#elif defined(__APPLE__)
  int val = 0;
  size_t n = sizeof(val);
  if (sysctlbyname("hw.physicalcpu", &val, &n, NULL, 0) == 0 && val > 0)
    p = val;
  val = 0;
  n = sizeof(val);
  if (sysctlbyname("hw.logicalcpu", &val, &n, NULL, 0) == 0 && val > 0)
    l = val;
#elif defined(__linux__)
  FILE *f = fopen("/proc/cpuinfo", "r");
  if (f) {
    int cpu_cores = 0;
    int siblings = 0;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
      if (strncmp(line, "cpu cores", 9) == 0) {
        char *colon = strchr(line, ':');
        int v = 0;
        if (colon && ny_parse_int(colon + 1, &v) && v > 0)
          cpu_cores = v;
      } else if (strncmp(line, "siblings", 8) == 0) {
        char *colon = strchr(line, ':');
        int v = 0;
        if (colon && ny_parse_int(colon + 1, &v) && v > 0)
          siblings = v;
      }
      if (cpu_cores > 0 && siblings > 0)
        break;
    }
    fclose(f);
    if (cpu_cores > 0 && siblings > 0 && l > 0) {
      int sockets = siblings > 0 ? l / siblings : 1;
      if (sockets < 1)
        sockets = 1;
      p = cpu_cores * sockets;
    }
  }
#endif
  if (p <= 0)
    p = l > 0 ? l : 1;
  if (l <= 0)
    l = p;
  if (physical)
    *physical = p;
  if (logical)
    *logical = l;
}

static double host_ram_gib(void);

/*
 * Memory currently available to new workloads (not total RAM).  Automatic
 * worker budgets must be sized against this value: a desktop already holds
 * several GiB, the host may run with no swap at all, and overshooting
 * available memory hangs the machine instead of paging.
 */
static double host_ram_available_gib(void) {
#ifdef _WIN32
  MEMORYSTATUSEX st;
  memset(&st, 0, sizeof(st));
  st.dwLength = sizeof(st);
  if (GlobalMemoryStatusEx(&st))
    return (double)st.ullAvailPhys / (1024.0 * 1024.0 * 1024.0);
#elif defined(__APPLE__)
  return host_ram_gib();
#elif defined(__linux__)
  FILE *f = fopen("/proc/meminfo", "r");
  if (f) {
    char ln[256];
    double avail_kib = 0.0;
    while (fgets(ln, sizeof(ln), f)) {
      if (strncmp(ln, "MemAvailable:", 13) == 0) {
        avail_kib = strtod(ln + 13, NULL);
        break;
      }
    }
    fclose(f);
    if (avail_kib > 0.0)
      return avail_kib / (1024.0 * 1024.0);
  }
#endif
  return 0.0;
}

static double host_ram_gib(void) {
#ifdef _WIN32
  MEMORYSTATUSEX st;
  memset(&st, 0, sizeof(st));
  st.dwLength = sizeof(st);
  if (GlobalMemoryStatusEx(&st))
    return (double)st.ullTotalPhys / (1024.0 * 1024.0 * 1024.0);
#elif defined(__APPLE__)
  uint64_t mem = 0;
  size_t n = sizeof(mem);
  if (sysctlbyname("hw.memsize", &mem, &n, NULL, 0) == 0)
    return (double)mem / (1024.0 * 1024.0 * 1024.0);
#elif defined(__linux__)
  struct sysinfo si;
  if (sysinfo(&si) == 0)
    return ((double)si.totalram * (double)si.mem_unit) /
           (1024.0 * 1024.0 * 1024.0);
#endif
  return 0.0;
}

static double test_host_memory_reserve_gib(void) {
  static double cached = -1.0;
  if (cached >= 0.0)
    return cached;
  const char *raw = getenv("NYTRIX_TEST_MEM_RESERVE_GIB");
  double value = raw && *raw ? atof(raw) : -1.0;
  if (value < 0.0) {
    double total = host_ram_gib();
    value = total > 0.0 ? total * 0.15 : 10.0;
    if (value < 1.5)
      value = 1.5;
    if (value > 10.0)
      value = 10.0;
  }
  cached = value;
  return cached;
}

static void print_host_line(int jobs) {
  char cpu[256];
  host_cpu_name(cpu, sizeof(cpu));
  int physical = 0;
  int logical = 0;
  host_core_counts(&physical, &logical);
  double ram = host_ram_gib();
  printf(
      "%s[host]%s os=%s arch=%s cpu=%s cores=%d/%d ram=%.1f GiB jobs=%d/%d\n",
      nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), host_os_name(), host_arch_name(),
      cpu, physical, logical, ram, jobs > 0 ? jobs : 1,
      logical > 0 ? logical : 1);
}

static int flags_contain_native_backend_word(const char *flags,
                                             const char *word) {
  if (!flags || !word || !*word)
    return 0;
  size_t n = strlen(word);
  const char *p = flags;
  while ((p = strstr(p, word)) != NULL) {
    int left_ok = (p == flags) || isspace((unsigned char)p[-1]);
    char right = p[n];
    int right_ok =
        right == '\0' || isspace((unsigned char)right) || right == '=';
    if (left_ok && right_ok)
      return 1;
    p += n;
  }
  return 0;
}

static int flags_explicit_executor(const char *flags) {
  return flags_contain_native_backend_word(flags, "--nyr-run") ||
         flags_contain_native_backend_word(flags, "--nyr-run-bin") ||
         flags_contain_native_backend_word(flags, "--jit") ||
         flags_contain_native_backend_word(flags, "--native") ||
         flags_contain_native_backend_word(flags, "--run") ||
         flags_contain_native_backend_word(flags, "-run");
}

/*
 * Cross-target diagnostic fixtures (tier reports, emit-only matrices) are
 * compile contracts: the compiler must lower the same program for every
 * listed target even though it cannot link or execute a non-host object.
 * When the native-only executor asks for object emission that the target
 * cannot provide, succeed after the requested diagnostic artifact exists.
 */
static __attribute__((unused)) int
cross_target_diagnostic_emit_ok(const char *flags) {
  if (!flags || !*flags)
    return 0;
  int report =
      flags_contain_native_backend_word(flags, "--native-tier-report") ||
      flags_contain_native_backend_word(flags, "--nyr-dump") ||
      flags_contain_native_backend_word(flags, "--nyr-metadata") ||
      flags_contain_native_backend_word(flags, "--callgraph") ||
      flags_contain_native_backend_word(flags, "--emit-asm");
  if (!report)
    return 0;
  const char *dash = flags;
  while ((dash = strstr(dash, "--")) != NULL) {
    const char *eq = strchr(dash, '=');
    const char *space = strpbrk(dash, " \t");
    const char *end = space ? space : dash + strlen(dash);
    if (eq && eq < end && (size_t)(end - eq - 1) < 4000) {
      char path[4096];
      size_t len = (size_t)(end - eq - 1);
      memcpy(path, eq + 1, len);
      path[len] = '\0';
      FILE *f = fopen(path, "rb");
      if (f) {
        long size = -1;
        if (fseek(f, 0, SEEK_END) == 0)
          size = ftell(f);
        fclose(f);
        if (size > 0)
          return 1;
      }
    }
    dash += 2;
  }
  return 0;
}

static int native_backend_explicit(const char *flags) {
  return flags_contain_native_backend_word(flags, "--native-backend");
}

static int native_only_explicit(const char *flags) {
  return flags_contain_native_backend_word(flags, "--native-only");
}

static int native_backend_is_llvm(const char *flags) {
  char copy[1024];
  char *words[32];
  snprintf(copy, sizeof(copy), "%s", flags ? flags : "");
  int count = split_words(copy, words, 32);
  for (int i = 0; i < count; i++) {
    if (strncmp(words[i], "--native-backend=", 17) == 0 &&
        strcmp(words[i] + 17, "llvm") == 0)
      return 1;
    if (strcmp(words[i], "--native-backend") == 0 && i + 1 < count &&
        strcmp(words[i + 1], "llvm") == 0)
      return 1;
  }
  return 0;
}

static int path_is_probe_test(const char *p) {
  if (!p)
    return 0;
  TestDomain domain = test_metadata_domain(p);
  if (domain != TEST_DOMAIN_AUTO)
    return domain == TEST_DOMAIN_PROBE;
  if (shape_path_is_nshape(p)) {
    char *family = shape_meta_string(p, "family");
    int probe = family && (strcmp(family, "probe-suite") == 0 ||
                           strncmp(family, "probe/", 6) == 0 ||
                           strncmp(family, "probe-", 6) == 0);
    free(family);
    if (probe)
      return 1;
  }
  /*
   * Discovery may hand us a repository-relative display path, an absolute
   * path, or a materialized `.../etc/labs/tests/...` path. Keep all probe spellings
   * on the native probe route instead of letting the initial execution fall
   * back to the legacy JIT while replay uses a different backend.
   */
  return strncmp(p, "probe/", 6) == 0 || strncmp(p, "probes/", 7) == 0 ||
         test_path_in(p, "code/probes/") || strstr(p, "/probe/") != NULL ||
         strstr(p, "/probes/") != NULL;
}

static int path_is_native_test(const char *p) {
  if (!p)
    return 0;
  TestDomain domain = test_metadata_domain(p);
  if (domain != TEST_DOMAIN_AUTO)
    return domain == TEST_DOMAIN_NATIVE;
  if (shape_path_is_nshape(p)) {
    char *family = shape_meta_string(p, "family");
    char *generator = shape_meta_string(p, "generator");
    char *backend = shape_meta_string(p, "backend");
    int native = (generator && strcmp(generator, "native") == 0) ||
                 (backend && (strcmp(backend, "native") == 0 ||
                              strcmp(backend, "aot") == 0)) ||
                 (family && (strncmp(family, "native", 6) == 0 ||
                             strncmp(family, "runtime-native", 14) == 0 ||
                             strcmp(family, "runtime-sanitize") == 0));
    free(family);
    free(generator);
    free(backend);
    return native;
  }
  return test_path_in(p, "lang/") || test_path_in(p, "code/");
}

static int path_is_repl_test(const char *p) {
  if (!p)
    return 0;
  TestDomain domain = test_metadata_domain(p);
  if (domain != TEST_DOMAIN_AUTO)
    return domain == TEST_DOMAIN_REPL;
  if (shape_path_is_nshape(p)) {
    char *family = shape_meta_string(p, "family");
    int repl = family && (strcmp(family, "repl") == 0 ||
                          strncmp(family, "repl/", 5) == 0 ||
                          strstr(family, "/repl") != NULL);
    free(family);
    if (repl)
      return 1;
  }
  return 0;
}

static TestDomain test_fixture_route(const char *p) {
  TestDomain domain = test_metadata_domain(p);
  if (domain == TEST_DOMAIN_REPL || path_is_repl_test(p))
    return TEST_DOMAIN_REPL;
  if (domain == TEST_DOMAIN_BENCHMARK || test_path_is_benchmark(p))
    return TEST_DOMAIN_BENCHMARK;
  if (domain == TEST_DOMAIN_ERROR || test_path_in(p, "lang/errors/"))
    return TEST_DOMAIN_ERROR;
  if (domain == TEST_DOMAIN_RUNTIME || test_path_is_runtime_domain(p) ||
      test_path_is_language_domain(p))
    return TEST_DOMAIN_RUNTIME;
  if (domain == TEST_DOMAIN_INTEROP || test_path_in(p, "lang/interop/"))
    return TEST_DOMAIN_INTEROP;
  if (path_is_probe_test(p))
    return TEST_DOMAIN_PROBE;
  if (domain == TEST_DOMAIN_NATIVE || test_path_in(p, "code/") ||
      test_path_in(p, "lang/"))
    return path_is_native_test(p) ? TEST_DOMAIN_NATIVE : TEST_DOMAIN_RUNTIME;
  return TEST_DOMAIN_STDLIB;
}

static int path_is_stdlib_source(const char *p) {
  if (!p)
    return 0;
  return strncmp(p, "core/", 5) == 0 || strstr(p, "/core/") != NULL;
}

static int test_timeout_for_path(const char *path, int default_timeout_sec) {
  NamedCase *c = named_find(path);
  if (c && c->timeout) return c->timeout;
  int timeout = default_timeout_sec;
  char *declared =
      shape_path_is_nshape(path) ? shape_meta_string(path, "timeout") : NULL;
  if (declared && *declared) {
    int parsed = 0;
    if (ny_parse_int(declared, &parsed))
      timeout = parsed;
  }
  free(declared);
  const char *env =
      test_path_is_benchmark(path) ? getenv("NYTRIX_TEST_BENCH_TIMEOUT") : NULL;
  if (env && *env) {
    int parsed = 0;
    if (ny_parse_int(env, &parsed))
      timeout = parsed;
  }
  /*
   * Limits catch hangs, not slowness. A fixture's declared limit is measured
   * alone, so leave room for a machine running the whole suite beside it.
   */
  if (!test_path_is_benchmark(path) && timeout <= INT_MAX / NY_TEST_LOAD_SCALE)
    timeout *= NY_TEST_LOAD_SCALE;
  if (timeout < 1)
    timeout = 1;
  if (timeout > NY_TEST_MAX_FIXTURE_TIMEOUT_SEC)
    timeout = NY_TEST_MAX_FIXTURE_TIMEOUT_SEC;
  return timeout;
}

/*
 * UI and audio fixtures touch process-wide host resources (Vulkan/OpenGL,
 * windows, audio devices, and their driver caches).  Running those modules
 * beside another host-resource fixture can turn a healthy 2–5 second test
 * into a false per-fixture timeout.  Keep this policy in the scheduler rather
 * than relying on directory ordering or a larger global timeout.
 */
static int test_is_memory_heavy(const char *p) {
  if (!p)
    return 0;
  return strstr(p, "/ui/") || strstr(p, "/ui-") || strstr(p, "render-") ||
         strstr(p, "window-") || strstr(p, "gltf") || strstr(p, "fonts") ||
         strstr(p, "vterm") || strstr(p, "sound-");
}

static int test_heavy_weight(const char *p) {
  if (!p || !test_is_memory_heavy(p))
    return 0;
  /*
   * ui-smoke fixtures invoke ui-replay which spawns three full UI compiler
   * routes in parallel (native, jit, vm); count them as 3 heavy slots so
   * concurrent replay fixtures never exhaust host RAM on swapless machines.
   */
  if (strstr(p, "ui-smoke"))
    return 2;
  return 1;
}

static int test_max_heavy_jobs(int jobs) {
  double avail = test_mem_available_gib();
  if (avail <= 0.0 || getenv("NYTRIX_TEST_NO_RAM_GUARD"))
    return jobs;
  int heavy = (int)((avail - NY_TEST_HOST_MEMORY_RESERVE_GIB) /
                    NY_TEST_HEAVY_WORKER_MEMORY_GIB);
  if (heavy < 1)
    heavy = 1;
  /*
   * A heavy fixture compiles the UI stack with ~4 compiler threads and peaks
   * at 2-3 GiB; allow one per six logical CPUs, at most 16, on top of the
   * memory budget above (2.5 GiB each beyond the host reserve). The UI
   * fixtures are a third of the suite, so this cap sets its wall time.
   */
  long logical = ny_cpu_count();
  int cpu_heavy = logical > 0 ? (int)(logical / 6) : 1;
  if (cpu_heavy < 1)
    cpu_heavy = 1;
  if (cpu_heavy > 16)
    cpu_heavy = 16;
  if (heavy > cpu_heavy)
    heavy = cpu_heavy;
  return heavy < jobs ? heavy : jobs;
}

static int test_requires_host_exclusive(const char *p) {
  if (!p)
    return 0;
  /*
   * Compositor probes drive the shared seat and input method of the session
   * they run in; two at once steal each other's pointer and IME.
   */
  return strstr(p, "core/os/render/") != NULL ||
         strstr(p, "core/os/sound/") != NULL ||
         strstr(p, "probes/ui/wayland-") != NULL;
}

static const char *suite_for_path(const char *p, const char *fallback) {
  TestDomain domain = test_metadata_domain(p);
  if (domain == TEST_DOMAIN_BENCHMARK || test_path_is_benchmark(p))
    return "Benchmark";
  if (domain == TEST_DOMAIN_ERROR)
    return "Runtime";
  if (domain == TEST_DOMAIN_RUNTIME || (p && (test_path_is_runtime_domain(p) ||
                                              test_path_is_language_domain(p))))
    return "Runtime";
  if (domain == TEST_DOMAIN_INTEROP || (p && test_path_in(p, "lang/interop/")))
    return "Interop";
  if (domain == TEST_DOMAIN_NATIVE ||
      (p && !test_path_is_runtime_domain(p) &&
       !test_path_is_language_domain(p) && !path_is_probe_test(p)))
    return "Native";
  if (path_is_probe_test(p))
    return "Probe";
  return fallback ? fallback : "Std";
}

static SuiteStats *stats_for_path(const char *p, SuiteStats *fallback,
                                  SuiteStats *benchmark, SuiteStats *runtime,
                                  SuiteStats *native, SuiteStats *interop,
                                  SuiteStats *probe, SuiteStats *std) {
  TestDomain domain = test_metadata_domain(p);
  if (domain == TEST_DOMAIN_BENCHMARK || test_path_is_benchmark(p))
    return benchmark ? benchmark : fallback;
  if (domain == TEST_DOMAIN_ERROR || domain == TEST_DOMAIN_RUNTIME ||
      (p &&
       (test_path_is_runtime_domain(p) || test_path_is_language_domain(p))))
    return runtime ? runtime : fallback;
  if (domain == TEST_DOMAIN_INTEROP || (p && test_path_in(p, "lang/interop/")))
    return interop ? interop : fallback;
  if (domain == TEST_DOMAIN_NATIVE ||
      (p && !test_path_is_runtime_domain(p) &&
       !test_path_is_language_domain(p) && !path_is_probe_test(p)))
    return native ? native : fallback;
  if (path_is_probe_test(p))
    return probe ? probe : fallback;
  return std ? std : fallback;
}

static int path_duration_hint(CacheDb *cache, const char *p) {
  CacheRow *row = cache ? cache_find(cache, p) : NULL;
  if (row && row->dur_ms > 0)
    return row->dur_ms;
  if (!p)
    return 0;
  /*
   * Let nshape fixtures provide a cold-cache scheduling estimate.  The
   * result cache remains authoritative once a fixture has run; this field
   * only helps the first run (and new fixtures) enter the longest-first
   * queue in a useful order.
   */
  if (shape_path_is_nshape(p)) {
    char *estimate = shape_meta_string(p, "estimate_ms");
    int parsed = 0;
    if (estimate && ny_parse_int(estimate, &parsed) && parsed > 0) {
      free(estimate);
      return parsed;
    }
    free(estimate);
  }
  if (test_requires_host_exclusive(p))
    return 200000;
  if (test_is_memory_heavy(p))
    return 60000;
  if (strstr(p, "differential") || strstr(p, "sanitizer") ||
      strstr(p, "ui-smoke"))
    return 40000;
  if (test_path_is_benchmark(p))
    return 5000;
  if (strstr(p, "etc/labs/tests/lang/values/bigint.nshape") ||
      strstr(p, "etc/labs/tests/lang/types/inference/attr.nshape") ||
      strstr(p, "etc/labs/tests/lang/interop/ny/sizeof.nshape") ||
      strstr(p, "etc/labs/tests/lang/interop/ny/asm.nshape"))
    return 5000;
  if (strstr(p, "etc/labs/tests/lang/comptime/comptime.nshape"))
    return 3500;
  if (shape_path_is_nshape(p)) {
    int variants = test_flag_matrix_count(p);
    if (variants > 1)
      return variants * 3000;
  }
  return 200;
}

static CacheDb *g_sort_cache = NULL;

static int path_lex_cmp(const void *a, const void *b) {
  const char *pa = *(char *const *)a;
  const char *pb = *(char *const *)b;
  if (!pa)
    return pb ? 1 : 0;
  if (!pb)
    return -1;
  return strcmp(pa, pb);
}

static int path_fail_fast_cmp(const void *a, const void *b) {
  const char *pa = *(char *const *)a;
  const char *pb = *(char *const *)b;
  int pa_bench = test_path_is_benchmark(pa);
  int pb_bench = test_path_is_benchmark(pb);
  if (pa_bench != pb_bench)
    return pa_bench - pb_bench;
  return path_lex_cmp(a, b);
}

static int path_duration_cmp_desc(const void *a, const void *b) {
  const char *pa = *(char *const *)a;
  const char *pb = *(char *const *)b;
  int da = path_duration_hint(g_sort_cache, pa);
  int db = path_duration_hint(g_sort_cache, pb);
  if (da != db)
    return (db > da) ? 1 : -1;
  if (!pa)
    return pb ? 1 : 0;
  if (!pb)
    return -1;
  return strcmp(pa, pb);
}

static void print_section(const char *name) {
  nyt_subheading(name ? name : "Suite");
}

static void print_timing_suite_row(const char *name, const SuiteStats *stats,
                                   int compact) {
  if (!name || !stats || stats->tests <= 0)
    return;
  int average = stats->sum_ms / stats->tests;
  char t_total[32], t_avg[32], t_max[32];
  format_duration_ms(t_total, sizeof(t_total), stats->sum_ms);
  format_duration_ms(t_avg, sizeof(t_avg), average);
  format_duration_ms(t_max, sizeof(t_max), stats->max_ms);
  if (compact) {
    nyt_kv(name, "%d test%s · %d passed · %s total · %s avg · %s max",
           stats->tests, stats->tests == 1 ? "" : "s", stats->passed, t_total,
           t_avg, t_max);
    return;
  }
  printf("%-9s %5d %5d %9s %8s %8s\n", name, stats->tests, stats->passed,
         t_total, t_avg, t_max);
}

static void record_repl_result(size_t completed, size_t total, const char *path,
                               int ok, int dur, const char *why, int *passed,
                               int *failed, SuiteStats *stats,
                               TimingVec *timings, StrVec *failed_paths) {
  int pct = (int)((completed * 100) / (total ? total : 1));
  if (ok == 2) {
    char time_label[32];
    char suffix[256];
    format_test_time(time_label, sizeof(time_label), dur);
    snprintf(suffix, sizeof(suffix), "(%s)",
             why && why[0] ? why : "skipped");
    print_test_progress_line(pct, "-", NYT_GRAY, "-", NYT_GRAY, "-", NYT_GRAY,
                             time_label, path, suffix);
    timings_push(timings, path, dur, "Repl", "skip");
    return;
  }
  if (stats) {
    stats->tests++;
    stats->sum_ms += dur;
    if (dur > stats->max_ms)
      stats->max_ms = dur;
  }
  timings_push(timings, path, dur, "Repl", ok ? "pass" : "fail");
  if (ok) {
    (*passed)++;
    if (stats)
      stats->passed++;
    char time_label[32];
    format_test_time(time_label, sizeof(time_label), dur);
    print_test_progress_line(pct, "✓", NYT_GREEN, "✓", NYT_GREEN, "✓",
                             NYT_GREEN, time_label, path, NULL);
  } else {
    (*failed)++;
    sv_push_unique(failed_paths, path);
    char time_label[32];
    char suffix[256];
    format_test_time(time_label, sizeof(time_label), dur);
    snprintf(suffix, sizeof(suffix), "(%s)",
             why && why[0] ? why : "repl paste failed");
    print_test_progress_line(pct, "✗", NYT_RED, "✗", NYT_RED, "✗", NYT_RED,
                             time_label, path, suffix);
  }
}

static int run_repl_suite(StrVec *files, const char *bin, const char *std_path,
                          const char *std_bc, StrVec *patterns, int jobs,
                          int timeout_sec, int *passed, int *failed,
                          SuiteStats *stats, TimingVec *timings,
                          StrVec *failed_paths, int fail_fast) {
  if (!files || files->len == 0)
    return 0;
  int *matches = test_filter_batch(files, patterns);
  StrVec selected = {0};
  for (size_t i = 0; i < files->len; i++) {
    const char *p = files->items[i];
    if (matches ? matches[i] : test_filter_one(p, patterns))
      sv_push(&selected, p);
  }
  free(matches);
  if (selected.len == 0) {
    sv_free(&selected);
    return 0;
  }

  print_section("Repl");
#ifndef _WIN32
  int max_workers = jobs > 16 ? 16 : jobs;
  if (max_workers > (int)selected.len)
    max_workers = (int)selected.len;
  if (max_workers > 1 && !fail_fast) {
    typedef struct {
      int ok;
      int dur;
      char why[128];
    } ReplWorkerResult;
    typedef struct {
      pid_t pid;
      int fd;
      const char *path;
      int active;
    } ReplSlot;
    ReplSlot *slots = (ReplSlot *)calloc((size_t)max_workers, sizeof(ReplSlot));
    if (slots) {
      size_t next_idx = 0;
      size_t completed = 0;
      int active = 0;
      while (completed < selected.len) {
        for (int s = 0; s < max_workers && next_idx < selected.len; s++) {
          if (slots[s].active)
            continue;
          int fds[2];
          if (pipe(fds) != 0)
            break;
          const char *p = selected.items[next_idx++];
          int fixture_timeout = test_timeout_for_path(p, timeout_sec);
          pid_t pid = fork();
          if (pid == 0) {
            close(fds[0]);
            test_setenv_default("NYTRIX_PARALLEL_THREADS", "1");
            test_setenv_default("NYTRIX_FORK_LOWER", "0");
            ReplWorkerResult res;
            memset(&res, 0, sizeof(res));
            res.ok = run_repl_paste_case(bin, p, std_path, std_bc,
                                         fixture_timeout, &res.dur, res.why,
                                         sizeof(res.why));
            size_t off = 0;
            while (off < sizeof(res)) {
              ssize_t w = write(fds[1], ((const char *)&res) + off,
                                sizeof(res) - off);
              if (w <= 0)
                break;
              off += (size_t)w;
            }
            close(fds[1]);
            _exit(0);
          }
          close(fds[1]);
          if (pid < 0) {
            close(fds[0]);
            ReplWorkerResult res;
            memset(&res, 0, sizeof(res));
            res.ok = run_repl_paste_case(bin, p, std_path, std_bc,
                                         fixture_timeout, &res.dur, res.why,
                                         sizeof(res.why));
            completed++;
            record_repl_result(completed, selected.len, p, res.ok, res.dur,
                               res.why, passed, failed, stats, timings,
                               failed_paths);
            continue;
          }
          slots[s].pid = pid;
          slots[s].fd = fds[0];
          slots[s].path = p;
          slots[s].active = 1;
          active++;
        }
        if (active <= 0)
          break;
        int st = 0;
        pid_t done = waitpid(-1, &st, 0);
        if (done < 0) {
          if (errno == EINTR)
            continue;
          break;
        }
        for (int s = 0; s < max_workers; s++) {
          if (!slots[s].active || slots[s].pid != done)
            continue;
          ReplWorkerResult res;
          memset(&res, 0, sizeof(res));
          size_t off = 0;
          while (off < sizeof(res)) {
            ssize_t r = read(slots[s].fd, ((char *)&res) + off,
                             sizeof(res) - off);
            if (r < 0 && errno == EINTR)
              continue;
            if (r <= 0)
              break;
            off += (size_t)r;
          }
          close(slots[s].fd);
          if (off != sizeof(res)) {
            res.ok = 0;
            snprintf(res.why, sizeof(res.why), "repl worker exited early");
          }
          completed++;
          record_repl_result(completed, selected.len, slots[s].path, res.ok,
                             res.dur, res.why, passed, failed, stats, timings,
                             failed_paths);
          slots[s].active = 0;
          active--;
          break;
        }
      }
      free(slots);
      sv_free(&selected);
      return 0;
    }
  }
#else
  (void)jobs;
#endif
  for (size_t i = 0; i < selected.len; i++) {
    int dur = 0;
    char why[128] = {0};
    int fixture_timeout = test_timeout_for_path(selected.items[i], timeout_sec);
    int ok = run_repl_paste_case(bin, selected.items[i], std_path, std_bc,
                                 fixture_timeout, &dur, why, sizeof(why));
    record_repl_result(i + 1, selected.len, selected.items[i], ok, dur, why,
                       passed, failed, stats, timings, failed_paths);
    if (!ok && fail_fast) {
      printf(
          "[fail-fast] stopped after %s; remaining fixtures were not run\n",
          disp_path(selected.items[i]));
      break;
    }
  }
  sv_free(&selected);
  return 0;
}

static void print_bench_summary(const char *path) {
  if (!path || !*path)
    return;
  FILE *f = fopen(path, "r");
  if (!f)
    return;
  char line[1024];
  while (fgets(line, sizeof(line), f)) {
    if (strstr(line, "[BENCH]")) {
      printf("      %s%s%s", nyt_clr(NYT_CYAN), line + 8, nyt_clr(NYT_RESET));
    }
  }
  fclose(f);
}

static int run_suite(const char *suite_name, StrVec *files, const char *bin,
                     const char *std_path, const char *std_bc, StrVec *patterns,
                     int jobs, int timeout_sec, int *passed, int *failed,
                     int fail_fast, int force_compile_fail, SuiteStats *stats,
                     SuiteStats *benchmark_stats, SuiteStats *runtime_stats,
                     SuiteStats *native_stats, SuiteStats *interop_stats,
                     SuiteStats *probe_stats, SuiteStats *std_stats,
                     CacheDb *cache, int use_cache, TimingVec *timings,
                     StrVec *failed_paths, const char *cache_path) {
  if (std_bc && *std_bc)
    ny_setenv("NYTRIX_TEST_CORE_BC", std_bc, 1);
  if (!files || files->len == 0)
    return 0;

  int *matches = test_filter_batch(files, patterns);
  StrVec selected = {0};
  for (size_t i = 0; i < files->len; i++) {
    const char *p = files->items[i];
    /*
     * Generator-only fuzz shapes remain outside ny-test.
     */
    if (p && shape_path_is_nshape(p)) {
      char *source = shape_source_block(p, "ny");
      if (!source) {
        char *generator = shape_source_block(p, "python");
        int declared = generator != NULL;
        free(generator);
        if (!declared)
          continue;
      }
      free(source);
    }
    if (matches ? matches[i] : test_filter_one(p, patterns))
      sv_push(&selected, p);
  }
  free(matches);

  if (selected.len == 0) {
    sv_free(&selected);
    return 0;
  }
  /*
   * Start historically expensive fixtures first so parallel workers stay
   * balanced and the suite has less serial tail. Equal estimates use path
   * order for deterministic dispatch. Set NYTRIX_TEST_ORDER=stable to retain
   * lexical order for debugging; fail-fast keeps its failure-oriented order.
   */
  const char *test_order = getenv("NYTRIX_TEST_ORDER");
  if (!fail_fast && ((test_order && strcmp(test_order, "slowest") == 0) ||
                     (!test_order && jobs > 1))) {
    g_sort_cache = cache;
    qsort(selected.items, selected.len, sizeof(char *), path_duration_cmp_desc);
    g_sort_cache = NULL;
  } else {
    qsort(selected.items, selected.len, sizeof(char *),
          fail_fast ? path_fail_fast_cmp : path_lex_cmp);
  }

  /*
   * A slow fixture with several flag-matrix rows used to run its rows one
   * after another in one slot; the heaviest UI fixtures (3-4 rows, 60-90 s)
   * then set the suite's tail. Split each such fixture into one queue entry
   * per row so the rows run in parallel. variant_of[k] is the row an entry
   * runs, or -1 to run every row in order. NYTRIX_TEST_SPLIT_VARIANTS=0
   * keeps the old behavior.
   */
  int *variant_of = NULL;
  int *variant_total = NULL;
  {
    const char *split_env = getenv("NYTRIX_TEST_SPLIT_VARIANTS");
    bool split = jobs > 1 && !fail_fast &&
                 !(split_env && (*split_env == '0' || *split_env == 'n'));
    size_t extra = 0;
    int *rows = calloc(selected.len ? selected.len : 1, sizeof(int));
    FILE *variants = split && rows && selected.len <= 100000 ? ny_read_begin() : NULL;
    bool valid = variants != NULL;
    for (size_t k = 0; rows && split && k < selected.len; ++k) {
      const char *p = selected.items[k];
      CacheRow *row = cache ? cache_find(cache, p) : NULL;
      int count = p ? test_flag_matrix_count(p) : 1;
      valid = valid && ny_read_decimal(variants, count) &&
              ny_read_decimal(variants, row ? row->dur_ms : 0);
      if (count > 1 && row && row->dur_ms >= 20000) {
        rows[k] = count;
        extra += (size_t)count - 1;
      }
    }
    if (variants) {
      int *plan = valid ? ny_read_numbers(variants, "test-variants", selected.len) : NULL;
      fclose(variants);
      if (plan && !memcmp(plan, rows, selected.len * sizeof(int))) {
        free(rows);
        rows = plan;
      } else free(plan);
    }
    size_t n = selected.len + extra;
    variant_of = malloc((n ? n : 1) * sizeof(int));
    variant_total = malloc((n ? n : 1) * sizeof(int));
    char **items = extra ? malloc(n * sizeof(char *)) : NULL;
    if (!rows || !variant_of || !variant_total || (extra && !items)) {
      free(items);
      extra = 0;
    }
    if (extra) {
      size_t at = 0;
      for (size_t k = 0; k < selected.len; ++k) {
        if (rows[k] > 1) {
          for (int v = 0; v < rows[k]; ++v) {
            items[at] = v == 0 ? selected.items[k] : ny_strdup(selected.items[k]);
            variant_of[at] = v;
            variant_total[at] = rows[k];
            ++at;
          }
        } else {
          items[at] = selected.items[k];
          variant_of[at] = -1;
          variant_total[at] = 1;
          ++at;
        }
      }
      free(selected.items);
      selected.items = items;
      selected.len = selected.cap = n;
    } else if (variant_of && variant_total) {
      for (size_t k = 0; k < selected.len; ++k) {
        variant_of[k] = -1;
        variant_total[k] = 1;
      }
    }
    free(rows);
  }
  /*
   * Split rows share one cache row: it passes only if every row passed.
   */
  StrVec split_seen = {0};

  print_section(suite_name);
  size_t total = selected.len;
  size_t completed = 0;
  double last_heartbeat_ms = now_ms();
  double heartbeat_interval_ms = NY_TEST_WAIT_HEARTBEAT_MS;
  uint64_t *prefixes = use_cache ? test_sig_batch(&selected, bin, std_path, std_bc) : NULL;
  FILE *hits = use_cache && selected.len <= 100000 ? ny_read_begin() : NULL;
  int *expected = hits ? calloc(selected.len, sizeof(int)) : NULL;
  bool valid_hits = expected != NULL;
  if (valid_hits) {
    for (size_t i = 0; i < selected.len; ++i) {
      const char *p = selected.items[i];
      CacheRow *row = cache_find(cache, p);
      uint64_t sig = prefixes ? test_input_signature(p, prefixes[i])
                              : test_sig(p, bin, std_path, std_bc);
      char current[24], saved[24];
      snprintf(current, sizeof(current), "%llx", (unsigned long long)sig);
      snprintf(saved, sizeof(saved), "%llx", (unsigned long long)(row ? row->sig : 0));
      bool forced = sig && row && row->ok == 1 && row->sig == sig && test_forced(p);
      expected[i] = sig && row && row->ok == 1 && row->sig == sig && !forced;
      valid_hits = valid_hits && ny_read_field(hits, current) && ny_read_field(hits, saved) &&
                   ny_read_decimal(hits, row ? row->ok : 0) && ny_read_decimal(hits, forced);
    }
    int *plan = valid_hits ? ny_read_numbers(hits, "test-cache-hit", selected.len) : NULL;
    if (plan && !memcmp(plan, expected, selected.len * sizeof(int))) {
      free(expected);
      expected = plan;
    } else free(plan);
  }
  if (hits) fclose(hits);
  for (size_t i = 0; i < selected.len; i++) {
    const char *p = selected.items[i];
    if (use_cache) {
      CacheRow *row = cache_find(cache, p);
      uint64_t sig = expected ? 0 : (prefixes ? test_input_signature(p, prefixes[i])
                                              : test_sig(p, bin, std_path, std_bc));
      if (expected ? expected[i] : (sig && row && row->ok == 1 && row->sig == sig && !test_forced(p))) {
        ++test_hits;
        SuiteStats *row_stats =
            stats_for_path(p, stats, benchmark_stats, runtime_stats,
                           native_stats, interop_stats, probe_stats, std_stats);
        const char *row_suite = suite_for_path(p, suite_name);
        completed++;
        int pct = (int)((completed * 100) / (total ? total : 1));
        int dur = row->dur_ms;
        (*passed)++;
        if (row_stats) {
          row_stats->tests++;
          row_stats->passed++;
          row_stats->sum_ms += dur;
          if (dur > row_stats->max_ms)
            row_stats->max_ms = dur;
        }
        timings_push(timings, p, dur, row_suite, "pass");
        char time_label[32];
        format_test_time(time_label, sizeof(time_label), -1);
        print_test_progress_line(pct, "✓", NYT_GREEN, "✓", NYT_GREEN, "✓",
                                 NYT_GREEN, time_label, p, NULL);
        free(selected.items[i]);
        selected.items[i] = NULL;
      }
    }
  }
  free(expected);
  free(prefixes);
  if (jobs < 1)
    jobs = 1;
  g_test_active_jobs = jobs;
  int failures_at_start = *failed;

  typedef struct {
    ny_test_proc_t pid;
    uint64_t input_sig;
    const char *path;
    char tmp_out[PATH_MAX];
    char materialized_path[PATH_MAX];
    double start_ms;
    int accumulated_ms;
    int matrix_variant;
    int matrix_count;
    int split_total;
    int active;
    int timed_out;
    bool memory_limited;
    int timeout_sec;
    int expected_compile_fail;
    int native_oracle;
    char failure_detail[512];
  } Running;

  Running *run = (Running *)calloc((size_t)jobs, sizeof(Running));
  unsigned char *started =
      (unsigned char *)calloc(total ? total : 1, sizeof(unsigned char));
  if (!run || !started) {
    free(run);
    free(started);
    free(variant_of);
    free(variant_total);
    sv_free(&split_seen);
    sv_free(&selected);
    return 1;
  }

  /*
   * Resolve static slot costs once. Live memory pressure is sampled below.
   */
  int *resources = NULL;
  FILE *resource_batch = total <= 100000 ? ny_read_begin() : NULL;
  if (resource_batch) {
    int ok = 1;
    for (size_t k = 0; ok && k < total; ++k)
      ok = ny_read_field(resource_batch, selected.items[k]);
    if (ok)
      resources = ny_read_numbers(resource_batch, "test-resources", total);
    fclose(resource_batch);
    for (size_t k = 0; resources && k < total; ++k) {
      const char *path = selected.items[k];
      if (resources[k] != test_heavy_weight(path) + 4 * test_requires_host_exclusive(path)) {
        free(resources);
        resources = NULL;
      }
    }
  }
  int max_heavy = test_max_heavy_jobs(jobs);
  const bool ram_guard = !getenv("NYTRIX_TEST_NO_RAM_GUARD");
#ifdef __linux__
  const double mem_cap = test_fixture_rss_cap_gib();
  double last_mem_check_ms = 0.0;
#endif
  while (completed < total) {
    int active_count = 0;
    int exclusive_active = 0;
    int heavy_active = 0;
    for (int i = 0; i < jobs; i++) {
      if (!run[i].active)
        continue;
      active_count++;
      if (test_requires_host_exclusive(run[i].path))
        exclusive_active = 1;
      heavy_active += test_heavy_weight(run[i].path);
    }
    double available = ram_guard && active_count < jobs
                           ? test_mem_available_gib()
                           : -1.0;
    const bool memory_known = available >= 0.0;
    for (int i = 0; i < jobs; i++) {
      if (fail_fast && *failed != failures_at_start)
        break;
      if (run[i].active)
        continue;
      size_t candidate = total;
      double candidate_gib = 0.0;
      for (size_t k = 0; k < total; k++) {
        const char *queued = selected.items[k];
        if (!queued || started[k])
          continue;
        int exclusive = resources ? resources[k] & 4 : test_requires_host_exclusive(queued);
        if (exclusive_active || (exclusive && active_count > 0))
          continue;
        const int hw = resources ? resources[k] & 3 : test_heavy_weight(queued);
        if (hw > 0 && heavy_active > 0 && heavy_active + hw > max_heavy)
          continue;
        candidate_gib = hw > 0 ? NY_TEST_HEAVY_WORKER_MEMORY_GIB * (double)hw
                               : NY_TEST_WORKER_MEMORY_GIB;
        if (active_count > 0 && memory_known &&
            available < NY_TEST_HOST_MEMORY_RESERVE_GIB + candidate_gib)
          continue;
        candidate = k;
        break;
      }
      if (candidate == total)
        break;
      const char *p = selected.items[candidate];
      started[candidate] = 1;
      ++test_affected;
      run[i].input_sig = test_sig(p, bin, std_path, std_bc);
      run[i].tmp_out[0] = '\0';
      run[i].materialized_path[0] = '\0';
      run[i].failure_detail[0] = '\0';
      const char *exec_path = p;
      int is_bench = test_path_is_benchmark(p);
      if (p && (shape_path_is_nshape(p) || named_find(p))) {
        char *mat = materialize_shape_ny_source(p);
        if (!mat) {
          (*failed)++;
          sv_push_unique(failed_paths, p);
          completed++;
          continue;
        }
        snprintf(run[i].materialized_path, sizeof(run[i].materialized_path),
                 "%s", mat);
        free(mat);
        exec_path = run[i].materialized_path;
      }
      int capture_fd =
          make_test_capture_tmp(run[i].tmp_out, sizeof(run[i].tmp_out),
                                is_bench ? "bench" : "fixture");
#ifndef _WIN32
      if (capture_fd >= 0)
        close(capture_fd);
#endif
      if (capture_fd < 0) {
        if (run[i].materialized_path[0])
          shape_remove_materialized(run[i].materialized_path);
        (*failed)++;
        sv_push_unique(failed_paths, p);
        completed++;
        continue;
      }
      int expected_compile_fail =
          force_compile_fail || shape_expects_compile_failure(p);
      char *shape_flags =
          shape_path_is_nshape(p) ? shape_meta_string(p, "flags") : NULL;
      char *shape_matrix =
          shape_path_is_nshape(p) ? shape_meta_string(p, "flags_matrix") : NULL;
      int native_oracle =
          shape_flags && (strstr(shape_flags, "--native-result-oracle") ||
                          strstr(shape_flags, "--native-oracle-per-pass"));
      if (!native_oracle && shape_matrix)
        native_oracle = strstr(shape_matrix, "--native-result-oracle") ||
                        strstr(shape_matrix, "--native-oracle-per-pass");
      run[i].matrix_count = test_flag_matrix_count(p);
      run[i].matrix_variant = 0;
      run[i].split_total = 0;
      if (variant_of && variant_of[candidate] >= 0) {
        run[i].matrix_variant = variant_of[candidate];
        run[i].matrix_count = variant_of[candidate] + 1;
        run[i].split_total = variant_total[candidate];
      }
      run[i].accumulated_ms = 0;
      free(shape_flags);
      free(shape_matrix);
      ny_test_proc_t pid = run_one_start(bin, p, exec_path, std_path, std_bc,
                                         run[i].tmp_out, run[i].matrix_variant);
      run[i].expected_compile_fail = expected_compile_fail;
      run[i].native_oracle = native_oracle;
      if (!ny_test_proc_valid(pid)) {
        remove(run[i].tmp_out);
        if (run[i].materialized_path[0])
          shape_remove_materialized(run[i].materialized_path);
        (*failed)++;
        sv_push_unique(failed_paths, p);
        completed++;
        continue;
      }
      run[i].pid = pid;
#ifndef _WIN32
      ny_test_install_group_cleanup();
      ny_test_track_group(pid, true);
#endif
      run[i].path = p;
      run[i].start_ms = now_ms();
      run[i].timed_out = 0;
      run[i].memory_limited = false;
      run[i].timeout_sec = test_timeout_for_path(p, timeout_sec);
      run[i].active = 1;
      active_count++;
      available -= candidate_gib;
      if (test_requires_host_exclusive(p))
        exclusive_active = 1;
      heavy_active += test_heavy_weight(p);
    }
    /*
     * After the first failure, let already-started fixtures finish but do
     * not launch more. Exit once that in-flight batch has drained.
     */
    if (fail_fast && *failed != failures_at_start && active_count == 0)
      break;

    int st = 0;
    int timed_out = 0;
    ny_test_proc_t done = NY_TEST_PROC_INVALID;
#ifdef _WIN32
    for (int i = 0; i < jobs; i++) {
      if (!run[i].active)
        continue;
      int pr = ny_test_poll_done(run[i].pid, &st);
      if (pr > 0) {
        done = run[i].pid;
        break;
      }
      if (pr < 0) {
        st = 127;
        done = run[i].pid;
        break;
      }
    }
#else
    done = waitpid(-1, &st, WNOHANG);
    if (done < 0 && errno == EINTR)
      continue;
#endif
    if (!ny_test_proc_valid(done)) {
      double t = now_ms();
      if (t - last_heartbeat_ms >= heartbeat_interval_ms) {
        int active = 0;
        int oldest = -1;
        double oldest_ms = 0.0;
        for (int i = 0; i < jobs; i++) {
          if (!run[i].active)
            continue;
          active++;
          double elapsed_ms = t - run[i].start_ms;
          if (oldest < 0 || elapsed_ms > oldest_ms) {
            oldest = i;
            oldest_ms = elapsed_ms;
          }
        }
        if (active > 0 && oldest >= 0) {
          fprintf(stdout, "[wait] active=%d · oldest=%s %lds/%ds\n", active,
                  disp_path(run[oldest].path), (long)(oldest_ms / 1000.0),
                  run[oldest].timeout_sec);
          fflush(stdout);
        }
        last_heartbeat_ms = t;
        if (heartbeat_interval_ms < 180000.0)
          heartbeat_interval_ms *= 2.0;
        if (heartbeat_interval_ms > 180000.0)
          heartbeat_interval_ms = 180000.0;
      }
#ifdef __linux__
      /*
       * Memory watchdog: poll each active worker's process-group RSS and
       * kill the group as soon as it crosses the configured cap.  A fixture
       * whose compile or program runs away (infinite recursion with boxed
       * allocations, a JIT-tier blowup) otherwise grows until the global
       * OOM killer takes the whole machine down with it.  Runs on the same
       * cadence as poll_sleep, far faster than memory can spike safely.
       */
      {
        if (mem_cap > 0.0 && t - last_mem_check_ms >= 500.0) {
          last_mem_check_ms = t;
          for (int i = 0; i < jobs; i++) {
            if (!run[i].active || run[i].timed_out)
              continue;
            double used_gib = test_fixture_memory_over_cap_gib(run[i].pid,
                                                             mem_cap);
            if (used_gib > 0.0) {
              fprintf(stderr,
                      "[test] killed fixture=%s: resident memory %.1f GiB exceeded the "
                      "%.1f GiB fixture cap; set "
                      "NYTRIX_TEST_MEM_LIMIT_GIB to override\n",
                      disp_path(run[i].path), used_gib, mem_cap);
              fflush(stderr);
              run[i].timed_out = 1;
              run[i].memory_limited = true;
              ny_test_kill_group(run[i].pid);
              if (!ny_test_proc_valid(done))
                done = run[i].pid;
            }
          }
        }
      }
#endif
      /*
       * Terminate every expired worker in one deadline pass.  Killing and
       * reaping only the first one serialized simultaneous timeouts: a batch
       * of 30-second fixtures was reported at 40, 70, 100, ... seconds.
       */
      for (int i = 0; i < jobs; i++) {
        if (!run[i].active)
          continue;
        double fixture_timeout_ms = (double)run[i].timeout_sec * 1000.0;
        if (!named_find(run[i].path)) fixture_timeout_ms += NY_TEST_PARALLEL_TIMEOUT_GRACE_MS;
        if (run[i].timed_out || t - run[i].start_ms < fixture_timeout_ms)
          continue;
        run[i].timed_out = 1;
#ifdef _WIN32
        TerminateProcess(run[i].pid, NY_TEST_TIMEOUT_RC);
#else
        ny_test_kill_group(run[i].pid);
#endif
        if (!ny_test_proc_valid(done))
          done = run[i].pid;
      }
      if (ny_test_proc_valid(done)) {
#ifdef _WIN32
        WaitForSingleObject(done, INFINITE);
        st = NY_TEST_TIMEOUT_RC;
#else
        while (waitpid(done, &st, 0) < 0 && errno == EINTR) {
        }
#endif
      }
      if (!ny_test_proc_valid(done)) {
        poll_sleep();
        continue;
      }
    }
    for (int i = 0; i < jobs; i++) {
      if (!run[i].active || !ny_test_proc_eq(run[i].pid, done))
        continue;
#ifndef _WIN32
      /*
       * The fixture is reaped; anything still in its process group is a
       * leaked helper (server, nested compiler).  A group id cannot be reused
       * while it has members, so this only reaches this fixture's leftovers.
       */
      (void)kill(-done, SIGKILL);
      ny_test_track_group(done, false);
#endif
      timed_out = run[i].timed_out;
      int rc = timed_out ? NY_TEST_TIMEOUT_RC : child_status_rc(st);
      int dur = (int)(now_ms() - run[i].start_ms);
      SuiteStats *row_stats =
          stats_for_path(run[i].path, stats, benchmark_stats, runtime_stats,
                         native_stats, interop_stats, probe_stats, std_stats);
      const char *row_suite = suite_for_path(run[i].path, suite_name);
      if (run[i].expected_compile_fail) {
        char *output = read_small_file(run[i].tmp_out);
        char *message = shape_meta_string(run[i].path, "expect_message");
        int compiler_rc = rc;
        const char *expected_message =
            message && *message ? message
                                : (force_compile_fail ? "error" : NULL);
        int matched = !timed_out && rc != 0 && output &&
                      (!expected_message || strstr(output, expected_message));
        if (matched) {
          rc = 0;
        } else {
          rc = 1;
          if (timed_out) {
            snprintf(run[i].failure_detail, sizeof(run[i].failure_detail),
                     "expected compile failure timed out");
          } else if (output && *output && expected_message &&
                     !strstr(output, expected_message)) {
            snprintf(run[i].failure_detail, sizeof(run[i].failure_detail),
                     "missing diagnostic '%.*s'; output: %.300s", 100,
                     expected_message, output);
          } else if (!output || !*output) {
            snprintf(run[i].failure_detail, sizeof(run[i].failure_detail),
                     "expected compiler diagnostic, got empty output");
          } else {
            const char *last_line = output;
            for (const char *line = output; *line; ++line) {
              if (*line == '\n' && line[1])
                last_line = line + 1;
            }
            snprintf(run[i].failure_detail, sizeof(run[i].failure_detail),
                     "expected compile failure, got rc=%d; last output: "
                     "%.300s",
                     compiler_rc, last_line);
          }
        }
        free(message);
        free(output);
      } else {
        /*
         * Native result-oracle fixtures deliberately return their raw i64
         * result as the process status, which is truncated by POSIX to an
         * 8-bit exit code.  The captured `ok=yes` oracle record is the
         * authoritative success signal; a nonzero signal-derived status is
         * never accepted.
         */
        if (rc != 0 && !timed_out && run[i].native_oracle &&
            run[i].tmp_out[0]) {
          char *output = read_whole_file(run[i].tmp_out);
          if (output && strstr(output, "native oracle function=rt_main") &&
              strstr(output, "ok=yes"))
            rc = 0;
          free(output);
        }
        int expected_exit = shape_expected_exit_code(run[i].path);
        if (expected_exit == -2)
          rc = 1;
        else if (expected_exit >= 0 && !timed_out) {
#ifndef _WIN32
          rc = WIFEXITED(st) && rc == expected_exit ? 0 : 1;
#else
          rc = rc == expected_exit ? 0 : 1;
#endif
          if (rc == 0) {
            char *message = shape_meta_string(run[i].path, "expect_message");
            /*
             * `expect_stdout` is the other spelling fixtures use; it was
             * read nowhere, so 61 fixtures checked only their exit code.
             */
            if (!message || !*message) {
              free(message);
              message = shape_meta_string(run[i].path, "expect_stdout");
            }
            if (message && *message) {
              char *output = read_small_file(run[i].tmp_out);
              rc = output && strstr(output, message) ? 0 : 1;
              free(output);
            }
            free(message);
          }
        }
        if (rc == 0)
          rc = object_link_run_check(run[i].path);
      }
      /*
       * Native-only entry functions may return their final expression as the
       * process status. Assertions establish success; preserve that sentinel
       * interpretation for every matrix row, not only on blocking retries.
       */
      if (rc == 3 && path_is_native_test(run[i].path))
        rc = 0;
      NamedCase *named = named_find(run[i].path);
      if (rc && named) named_replay(named, run[i].tmp_out);
      if (rc == 0 && named && named->budget) {
        char *output = read_whole_file(run[i].tmp_out);
        if (!output || !strstr(output, "ny-budget-complete")) {
          rc = 1;
          snprintf(run[i].failure_detail, sizeof(run[i].failure_detail),
                   "allocation measurement did not finish");
        }
        free(output);
      }
      if (rc == 0 && run[i].matrix_variant + 1 < run[i].matrix_count) {
        run[i].accumulated_ms += dur;
        run[i].matrix_variant++;
        const char *next_exec_path = run[i].materialized_path[0]
                                         ? run[i].materialized_path
                                         : run[i].path;
        const char *next_capture_path =
            run[i].tmp_out[0] ? run[i].tmp_out : NULL;
        ny_test_proc_t next =
            run_one_start(bin, run[i].path, next_exec_path, std_path, std_bc,
                          next_capture_path, run[i].matrix_variant);
        if (ny_test_proc_valid(next)) {
#ifndef _WIN32
          ny_test_track_group(next, true);
#endif
          run[i].pid = next;
          run[i].start_ms = now_ms();
          run[i].timed_out = 0;
          continue;
        }
        rc = 127;
      }
      dur += run[i].accumulated_ms;
      if ((rc != 0 || test_env_truthy("NYTRIX_TEST_SHOW_PASS_OUTPUT")) &&
          run[i].tmp_out[0])
        print_captured_test_output("fixture output", run[i].path,
                                   run[i].tmp_out);
      completed++;
      last_heartbeat_ms = now_ms();
      heartbeat_interval_ms = NY_TEST_WAIT_HEARTBEAT_MS;
      int pct = (int)((completed * 100) / (total ? total : 1));
      if (rc == 0) {
        (*passed)++;
        if (row_stats)
          row_stats->passed++;
        char time_label[32];
        char matrix_suffix[48];
        const char *matrix_detail = NULL;
        if (run[i].split_total > 1) {
          snprintf(matrix_suffix, sizeof(matrix_suffix), "(variant %d/%d)",
                   run[i].matrix_variant + 1, run[i].split_total);
          matrix_detail = matrix_suffix;
        } else if (run[i].matrix_count > 1) {
          snprintf(matrix_suffix, sizeof(matrix_suffix), "(%d variants)",
                   run[i].matrix_count);
          matrix_detail = matrix_suffix;
        }
        format_test_time(time_label, sizeof(time_label), dur);
        print_test_progress_line(pct, "✓", NYT_GREEN, "✓", NYT_GREEN, "✓",
                                 NYT_GREEN, time_label, run[i].path,
                                 matrix_detail);
        if (run[i].tmp_out[0]) {
          print_bench_summary(run[i].tmp_out);
          remove(run[i].tmp_out);
        }
        if (run[i].materialized_path[0])
          shape_remove_materialized(run[i].materialized_path);
      } else {
        (*failed)++;
        sv_push_unique(failed_paths, run[i].path);
        if (run[i].tmp_out[0])
          remove(run[i].tmp_out);
        if (run[i].materialized_path[0])
          shape_remove_materialized(run[i].materialized_path);
        if (run[i].memory_limited) {
          char time_label[32];
          format_test_time(time_label, sizeof(time_label), dur);
          print_test_progress_line(pct, "✗", NYT_RED, "✗", NYT_RED, "✗",
                                   NYT_RED, time_label, run[i].path,
                                   "(memory limit exceeded)");
        } else if (timed_out || rc == NY_TEST_TIMEOUT_RC) {
          char time_label[32];
          char suffix[64];
          format_test_time(time_label, sizeof(time_label), dur);
          snprintf(suffix, sizeof(suffix), "(timeout=%ds)", run[i].timeout_sec);
          print_test_progress_line(pct, "✗", NYT_RED, "✗", NYT_RED, "✗",
                                   NYT_RED, time_label, run[i].path, suffix);
        } else {
          char time_label[32];
          char suffix[640];
          format_test_time(time_label, sizeof(time_label), dur);
          if (run[i].failure_detail[0])
            snprintf(suffix, sizeof(suffix), "(%s)", run[i].failure_detail);
          else
            snprintf(suffix, sizeof(suffix), "(rc=%d)", rc);
          print_test_progress_line(pct, "✗", NYT_RED, "✗", NYT_RED, "✗",
                                   NYT_RED, time_label, run[i].path, suffix);
        }
      }
      if (row_stats) {
        row_stats->tests++;
        row_stats->sum_ms += dur;
        if (dur > row_stats->max_ms)
          row_stats->max_ms = dur;
      }
      if (cache) {
        uint64_t sig = test_sig(run[i].path, bin, std_path, std_bc);
        if (sig != run[i].input_sig) sig = 0;
        if (run[i].split_total > 1) {
          int est = dur * run[i].split_total;
          bool first = true;
          for (size_t q = 0; q < split_seen.len; ++q)
            if (strcmp(split_seen.items[q], run[i].path) == 0)
              first = false;
          CacheRow *prev = first ? NULL : cache_find(cache, run[i].path);
          int ok = rc == 0 && (!prev || prev->ok == 1);
          if (prev && prev->dur_ms > est)
            est = prev->dur_ms;
          if (prev && prev->sig != sig) sig = 0;
          int pending = prev ? prev->pending : run[i].split_total;
          cache_set(cache, run[i].path, sig, ok, est, current_graph.data);
          CacheRow *updated = cache_find(cache, run[i].path);
          if (updated) updated->pending = pending - 1;
          if (first)
            sv_push(&split_seen, run[i].path);
        } else {
          cache_set(cache, run[i].path, sig, rc == 0 ? 1 : 0, dur, current_graph.data);
        }
        if (use_cache && run[i].split_total <= 1 && !(completed % 128))
          cache_save(cache, cache_path);
      }
      timings_push(timings, run[i].path, dur, row_suite,
                   run[i].memory_limited ? "fail" : rc == 0 ? "pass"
                           : (timed_out || rc == NY_TEST_TIMEOUT_RC ? "timeout"
                                                                    : "fail"));
      if (fail_fast && rc != 0) {
        printf(
            "[fail-fast] stopped after %s; remaining fixtures were not run\n",
            disp_path(run[i].path));
        fflush(stdout);
      }
      ny_test_proc_close(run[i].pid);
      run[i].active = 0;
      break;
    }
  }
  free(run);
  free(resources);
  free(started);
  free(variant_of);
  free(variant_total);
  sv_free(&split_seen);
  sv_free(&selected);
  return 0;
}

static int shape_generator_write_fixture(char *path, size_t path_len,
                                         const char *text) {
  int fd = make_test_capture_tmp(path, path_len, "shape-generator-test");
#ifdef _WIN32
  FILE *f = fopen(path, "wb");
#else
  FILE *f = fd >= 0 ? fdopen(fd, "wb") : NULL;
#endif
  if (!f) {
#ifndef _WIN32
    if (fd >= 0)
      close(fd);
#endif
    return 0;
  }
  size_t n = strlen(text);
  return fwrite(text, 1, n, f) == n && fclose(f) == 0;
}

static int run_shape_generator_selftest(void) {
  static const char malformed[] = "shape malformed {\n  source ny generate "
                                  "python <<'PY'\nprint('broken')\n}\n";
  static const char missing[] =
      "shape missing {\n  expect compile_and_run\n}\n";
  static const char success[] =
      "shape python_generator {\n  source ny generate python <<'PY'\n"
      "print('use core')\nprint('print(\\\"quoted\\\\nline\\\")')\n"
      "PY\n}\n";
  char paths[3][PATH_MAX];
  if (!shape_generator_write_fixture(paths[0], sizeof(paths[0]), success) ||
      !shape_generator_write_fixture(paths[1], sizeof(paths[1]), malformed) ||
      !shape_generator_write_fixture(paths[2], sizeof(paths[2]), missing)) {
    fprintf(stderr, "shape generator selftest: fixture setup failed\n");
    return 1;
  }

  int ok = 1;
  char *generated = materialize_shape_ny_source(paths[0]);
  char *text = generated ? read_small_file(generated) : NULL;
  if (!text || strcmp(text, "use core\nprint(\"quoted\\nline\")\n") != 0) {
    fprintf(stderr, "shape generator selftest: generated source mismatch: %s\n",
            text ? text : "<missing>");
    ok = 0;
  }
  free(text);
  if (generated) {
    shape_remove_materialized(generated);
    free(generated);
  }

  char *program = shape_source_block(paths[1], "python");
  if (program) {
    fprintf(stderr,
            "shape generator selftest: malformed block was not rejected\n");
    ok = 0;
  }
  free(program);
  program = shape_source_block(paths[2], "python");
  if (program) {
    fprintf(stderr,
            "shape generator selftest: missing generator was not detected\n");
    ok = 0;
  }
  free(program);
  for (size_t i = 0; i < 3; i++)
    remove(paths[i]);
  printf("shape generator selftest: %s\n", ok ? "passed" : "failed");
  return ok ? 0 : 1;
}

static char *atoms_block_field(const char *block, const char *block_end,
                               const char *key) {
  size_t key_len = strlen(key);
  for (const char *line = block; line && line < block_end;) {
    const char *next = memchr(line, '\n', (size_t)(block_end - line));
    const char *lend = next ? next : block_end;
    while (line < lend && (*line == ' ' || *line == '\t'))
      line++;
    if ((size_t)(lend - line) > key_len && strncmp(line, key, key_len) == 0 &&
        (line[key_len] == ' ' || line[key_len] == '\t')) {
      const char *p = line + key_len;
      while (p < lend && (*p == ' ' || *p == '\t'))
        p++;
      if (p < lend && *p == '"') {
        p++;
        const char *end = p;
        while (end < lend && (*end != '"' || end[-1] == '\\'))
          end++;
        if (end <= lend)
          return decode_shape_quoted_string(p, (size_t)(end - p));
      }
      return NULL;
    }
    line = next ? next + 1 : NULL;
  }
  return NULL;
}

static int run_reader_atoms_nshape(const char *bin, const char *path) {
  if (!path || !*path)
    path = "etc/labs/tests/lang/parsing/atoms.nshape";
  char *data = read_small_file(path);
  if (!data) {
    fprintf(stderr, "reader-atoms: cannot open %s\n", path);
    return 1;
  }
  char *atoms_start = NULL;
  for (char *line = data; line && *line;) {
    const char *p = line;
    while (*p == ' ' || *p == '\t')
      p++;
    if (strncmp(p, "atoms", 5) == 0) {
      char *brace = strchr(line, '{');
      if (brace) {
        atoms_start = brace + 1;
        break;
      }
    }
    line = strchr(line, '\n');
    if (line)
      ++line;
  }
  if (!atoms_start) {
    fprintf(stderr, "reader-atoms: %s: missing 'atoms {' block\n", path);
    free(data);
    return 1;
  }
  int depth = 1;
  char *atoms_end = atoms_start;
  while (*atoms_end && depth > 0) {
    if (*atoms_end == '{')
      depth++;
    else if (*atoms_end == '}')
      depth--;
    atoms_end++;
  }

  int total = 0, passed = 0, failed = 0, xfailed = 0;
  char *cursor = atoms_start;
  while (cursor && cursor < atoms_end) {
    char *atom_line = strstr(cursor, "\n    atom ");
    if (!atom_line || atom_line >= atoms_end)
      break;
    atom_line += 10;
    char *name_end = strpbrk(atom_line, " {");
    if (!name_end)
      break;
    char name[128];
    size_t nlen = (size_t)(name_end - atom_line);
    if (nlen >= sizeof(name))
      nlen = sizeof(name) - 1;
    memmove(name, atom_line, nlen);
    name[nlen] = '\0';
    char *body = strchr(name_end, '{');
    if (!body || body >= atoms_end)
      break;
    body++;
    int adepth = 1;
    char *abody = body;
    while (abody < atoms_end && adepth > 0) {
      if (*abody == '{')
        adepth++;
      else if (*abody == '}')
        adepth--;
      abody++;
    }
    char *block_end = abody - 1;

    total++;
    char *source = atoms_block_field(body, block_end, "source");
    char *expect = atoms_block_field(body, block_end, "expect");
    char *diagnostic = atoms_block_field(body, block_end, "diagnostic");
    char *purpose = atoms_block_field(body, block_end, "purpose");

    if (!source || !*source) {
      fprintf(stderr, "FAIL: %s (%s) - missing source\n", name,
              purpose && *purpose ? purpose : "");
      failed++;
      free(source);
      free(expect);
      free(diagnostic);
      free(purpose);
      cursor = abody;
      continue;
    }

    int ok = 0;
    int xfail = 0;
    char *status = atoms_block_field(body, block_end, "status");
    xfail = status && strcmp(status, "known-bug") == 0;
    free(status);
    char out_path[PATH_MAX];
    char *args[] = {(char *)bin, "-e", source, NULL};
    int ready = make_test_capture_path(out_path, sizeof(out_path), "reader-atom") == 0;
    int rc = ready ? bench_run_capture(args, 30, out_path) : 127;
    if (expect && *expect) {
      char *out = rc == 0 ? read_small_file(out_path) : NULL;
      if (out) {
        trim_inplace(out);
        ok = strcmp(out, expect) == 0;
      }
      if (!ok && !xfail)
        fprintf(stderr, "FAIL: %s (%s): rc=%d want=\"%s\" got=\"%s\"\n", name,
                purpose && *purpose ? purpose : "", rc, expect,
                out ? out : "<no output>");
      free(out);
    } else {
      if (diagnostic && *diagnostic) {
        char *out = ready ? read_small_file(out_path) : NULL;
        ok = rc > 0 && rc < 126 && rc != NY_TEST_TIMEOUT_RC && out &&
             strstr(out, diagnostic);
        free(out);
      } else {
        ok = rc == 0;
      }
      if (!ok && !xfail)
        fprintf(stderr, "FAIL: %s (%s): rc=%d%s%s\n", name,
                purpose && *purpose ? purpose : "", rc,
                diagnostic && *diagnostic ? " expected diagnostic: " : "",
                diagnostic && *diagnostic ? diagnostic : "");
    }
    if (ready)
      remove(out_path);
    if (ok) {
      passed++;
    } else if (xfail) {
      xfailed++;
      printf("XFAIL: %s (%s)\n", name, purpose && *purpose ? purpose : "");
    } else {
      failed++;
    }
    free(source);
    free(expect);
    free(diagnostic);
    free(purpose);
    cursor = abody;
  }
  free(data);
  printf("Reader atoms: %d total | %d passed | %d failed | %d xfail (%s)\n",
         total, passed, failed, xfailed, path);
  return failed || !total || depth ? 1 : 0;
}

static const char *bench_dir_root(void);

/*
 * Benchmark discovery runs before any benchmark fixture is compiled. Keep
 * it in the runner so collection does not depend on starting another Ny
 * process (which itself needs the stdlib being benchmarked).
 */
static bool test_collect_add_file(const char *path, bool explicit_file,
                                  bool benchmarks_only, StrVec *out) {
  if (nyt_ends_with(path, ".nshape")) {
    sv_push(out, path);
    return true;
  }
  if (benchmarks_only || !nyt_ends_with(path, ".ny"))
    return true;
  if (!explicit_file) {
    char shape[PATH_MAX];
    size_t len = strlen(path);
    if (len < 3 || len - 3 + sizeof(".nshape") > sizeof(shape))
      return false;
    memcpy(shape, path, len - 3);
    memcpy(shape + len - 3, ".nshape", sizeof(".nshape"));
    if (nyt_is_file(shape))
      return true;
  }
  sv_push(out, path);
  return true;
}

static bool test_collect_tree(const char *dir, StrVec *out, int depth,
                              size_t *entries, bool benchmarks_only) {
  if (!dir || !out || !entries || depth > 256)
    return false;
#ifdef _WIN32
  char pattern[PATH_MAX];
  int pn = snprintf(pattern, sizeof(pattern), "%s\\*", dir);
  if (pn < 0 || (size_t)pn >= sizeof(pattern))
    return false;
  WIN32_FIND_DATAA data;
  HANDLE find = FindFirstFileA(pattern, &data);
  if (find == INVALID_HANDLE_VALUE)
    return false;
  bool ok = true;
  do {
    const char *name = data.cFileName;
    if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0 || name[0] == '.')
      continue;
    if (++*entries > 100000) {
      ok = false;
      break;
    }
    char path[PATH_MAX];
    int n = snprintf(path, sizeof(path), "%s\\%s", dir, name);
    if (n < 0 || (size_t)n >= sizeof(path)) {
      ok = false;
      break;
    }
    if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
      if (!(data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) &&
          !test_collect_tree(path, out, depth + 1, entries, benchmarks_only)) {
        ok = false;
        break;
      }
    } else if (!(data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
      if (!test_collect_add_file(path, false, benchmarks_only, out)) {
        ok = false;
        break;
      }
    }
  } while (FindNextFileA(find, &data));
  if (GetLastError() != ERROR_NO_MORE_FILES)
    ok = false;
  FindClose(find);
  return ok;
#else
  DIR *handle = opendir(dir);
  if (!handle)
    return false;
  bool ok = true;
  errno = 0;
  struct dirent *entry;
  while ((entry = readdir(handle)) != NULL) {
    const char *name = entry->d_name;
    if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0 || name[0] == '.')
      continue;
    if (++*entries > 100000) {
      ok = false;
      break;
    }
    char path[PATH_MAX];
    int n = snprintf(path, sizeof(path), "%s/%s", dir, name);
    if (n < 0 || (size_t)n >= sizeof(path)) {
      ok = false;
      break;
    }
    struct stat st;
    if (lstat(path, &st) != 0) {
      ok = false;
      break;
    }
    if (S_ISDIR(st.st_mode)) {
      if (!test_collect_tree(path, out, depth + 1, entries, benchmarks_only)) {
        ok = false;
        break;
      }
    } else if (S_ISREG(st.st_mode)) {
      if (!test_collect_add_file(path, false, benchmarks_only, out)) {
        ok = false;
        break;
      }
    }
    errno = 0;
  }
  if (errno != 0)
    ok = false;
  closedir(handle);
  return ok;
#endif
}

static bool test_collect_native(const char *dir, StrVec *out,
                                bool benchmarks_only) {
  if (!dir || !*dir || !out)
    return false;
  if (nyt_is_file(dir))
    return test_collect_add_file(dir, true, benchmarks_only, out);
  if (!is_dir(dir))
    return false;
  size_t entries = 0;
  if (!test_collect_tree(dir, out, 0, &entries, benchmarks_only))
    return false;
  if (out->len > 1)
    ny_read_sort_paths(out->items, out->len, path_lex_cmp);
  return true;
}

static int run_list_bench(const char *root_dir) {
  const char *root = bench_dir_root();
  if (!root)
    root = ".";
  StrVec shapes = {0};
  char bench_dir[PATH_MAX];
  snprintf(bench_dir, sizeof(bench_dir), "%s/etc/labs/tests/bench",
           root_dir && *root_dir ? root_dir : root);
  if (!test_collect_native(bench_dir, &shapes, true)) {
    nyt_err("ny-test",
            "native fixture discovery failed for benchmark directory: %s",
            bench_dir);
    sv_free(&shapes);
    return 1;
  }
  ny_read_sort_paths(shapes.items, shapes.len, path_lex_cmp);
  for (size_t i = 0; i < shapes.len; ++i) {
    const char *base = test_path_basename(shapes.items[i]);
    char stem[128];
    snprintf(stem, sizeof(stem), "%s", base);
    char *dot = strrchr(stem, '.');
    if (dot)
      *dot = '\0';
    printf("%s\n", stem);
  }
  printf("%zu fixtures\n", shapes.len);
  sv_free(&shapes);
  return 0;
}

static int run_list_meta(const char *root_dir) {
  StrVec shapes = {0};
  const char *root = root_dir && *root_dir ? root_dir : "etc/labs/tests/";
  if (!test_collect_native(root, &shapes, false)) {
    nyt_err("ny-test",
            "native fixture discovery failed for metadata directory: %s", root);
    sv_free(&shapes);
    return 1;
  }
  FILE *reference = tmpfile();
  if (!reference) {
    for (size_t i = 0; i < shapes.len; ++i) {
      char *m = shape_meta_string_c(shapes.items[i], "meta");
      if (m && *m)
        printf("%s: %s\n", shapes.items[i], m);
      free(m);
    }
    sv_free(&shapes);
    return 0;
  }
  FILE *batch = ny_read_begin();
  int batch_ok = batch != NULL;
  for (size_t i = 0; i < shapes.len; ++i) {
    char *m = shape_meta_string_c(shapes.items[i], "meta");
    if (m && *m)
      fprintf(reference, "%s: %s\n", shapes.items[i], m);
    free(m);
    if (batch_ok) {
      char file[PATH_MAX];
      const char *shape = NULL;
      shape_path_split(shapes.items[i], file, sizeof(file), &shape);
      const char *shape_s = shape ? shape : "";
      char *data = read_whole_file(file);
      long used = ftell(batch);
      size_t need = strlen(shapes.items[i]) + strlen(shape_s) + 3;
      if (data)
        need += strlen(data) + 1;
      if (!data || used < 0 || need > NY_READ_LIMIT ||
          (size_t)used > NY_READ_LIMIT - need) {
        batch_ok = 0;
      } else if (!ny_read_field(batch, shapes.items[i]) ||
                 !ny_read_field(batch, shape_s) || !ny_read_field(batch, data)) {
        batch_ok = 0;
      }
      free(data);
    }
  }
  long ref_size = ftell(reference);
  char *out = NULL;
  if (batch) {
    if (batch_ok && ref_size > 0)
      out = ny_read_verified(batch, "shape-list-meta", reference);
    fclose(batch);
  }
  if (ref_size <= 0) {
    fclose(reference);
    sv_free(&shapes);
    return 0;
  }
  if (out) {
    puts(out);
    free(out);
  } else {
    rewind(reference);
    char buf[8192];
    size_t got;
    while ((got = fread(buf, 1, sizeof(buf), reference)))
      fwrite(buf, 1, got, stdout);
  }
  fclose(reference);
  sv_free(&shapes);
  return 0;
}

static void print_test_help(void) {
  nyt_heading("Nytrix Test Runner");
  nyt_subheading("Usage");
  printf("%susage:%s %sny test%s %s[options] [files ...]%s\n",
         nyt_clr(NYT_BOLD), nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %sfuzzing:%s ny-test fuzz <command> [args]\n", nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  nyt_subheading("Runner");
  printf("  %s--bin BIN --jobs N --timeout SEC --pattern PAT%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  Default parallelism: three eighths of the logical CPUs (at most 36 from ny make), further limited by available memory.\n");
#ifdef __linux__
  printf("  Default Linux fixture memory cap: up to %.0f GiB, based on available RAM.\n",
         NY_TEST_DEFAULT_FIXTURE_RSS_GIB);
#endif
  printf("  %s--fail-fast%s  Stop queueing fixtures after the first failure\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Fixture selection");
  printf("  %s--smoke --no-smoke --with-stdlib --no-stdlib%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Caching and targets");
  puts("  --list -k TEXT --tag TAG  Select named cases in *.test.ny");
  puts("  --seed N --seeds N --trials N --replay TOKEN  Configure core.verify.runner");
  puts("  --changed  Skip unchanged passing tests. Explicit files always run.");
  printf("  %s--cold --no-cold (re-execute fixtures; keep reusable stdlib "
         "source cache)%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_kv("NYTRIX_TEST_EXEC_CACHE=0",
         "Disable reusable test execution artifacts");
  printf("  %s--std PATH --core-bc PATH --triple T --emulator CMD%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Benchmarks");
  printf("  %sbench-compare BASELINE.json CANDIDATE.json "
         "[--metric FIELD --max-regression-pct PCT] [--ignore-unavailable]%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %sbench-gate BASELINE.json CANDIDATE.json%s  Gate spills/reloads/code bytes "
         "at 2%%, vectorized loops at 0%% (rc 0 pass, 1 regression, 2 unjudgeable)\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %sbench-spill-split REPORT [--json]%s  Program vs linked-core spills, "
         "top offenders\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %scheck-pass-switches [--base REV] [--files ...] [--no-allowlist]%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %scapture-matrix [--dry-run] [--out DIR] [--theme NAME]%s  Studio capture "
         "sweep\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--bench [--bench-run N --bench-warmup N --bench-opt LVL "
         "--bench-tier TIER%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--bench-isolate --pattern [GROUP/]FIXTURE%s  One fixture, 7 runs + 2 warm-ups, "
         "AOT perf and linked assembly (qualify duplicate names, e.g. numeric/sha256)\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--report-inline%s  Embed per-fixture IR/ASM in --report instead of linking "
         "build/bench-reports/artifacts/\n", nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        --bench-engine aot|mcjit|orc|native|all (default "
         "native) --bench-target TARGET%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        --bench-cache cold|warm --bench-correctness%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        --bench-compiler NAME --bench-gcc NAME "
         "--bench-compile-profile PROFILE%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        --bench-timeout SEC --bench-verbose --bench-show-ir "
         "--bench-show-asm --bench-ny-verbose%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        --bench-show-passes --bench-profile "
         "--bench-hw-counters --bench-runtime-counters%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        --bench-focus --bench-focus-pct PERCENT "
         "(print only fixtures >PERCENT%% slower than the fastest "
         "reference; implies IR and counters, drops asm)%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        --bench-no-code-metrics (skip optional report recompiles; "
         "keep required budget checks)%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        NYTRIX_BENCH_DEBUG_FILTER=--dbg-filter=func:NAME "
         "selects pass-dump function (default rt_main)%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s        --bench-compare-llvm --bench-no-compare-llvm "
         "--bench-compare-gcc --with-gcc --bench-no-compare-gcc%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Benchmark reports");
  printf("  %s--bench-out-csv PATH --bench-out-json PATH --bench-out-md "
         "PATH%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--bench-report-md PATH (alias for --report)%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--report PATH (self-contained Markdown, all diagnostics)%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Failure debugging");
  printf("  %s--debug-failures --with-replay --debugger-all%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Notes");
  nyt_kv("timeout", "all fixtures default to 60s; override with --timeout");
  nyt_kv("errors", "fixtures live under etc/labs/tests/errors");
}

static void ny_test_resolve_sibling_bin(const char *self_argv0, const char *name,
                                        char *out, size_t out_len) {
  if (!out || out_len == 0)
    return;
#ifdef _WIN32
  const char *ext = ".exe";
#else
  const char *ext = "";
#endif
  if (self_argv0 && *self_argv0) {
    char self_abs[PATH_MAX];
    const char *src = self_argv0;
#ifndef _WIN32
    if (realpath(self_argv0, self_abs))
      src = self_abs;
#else
    if (_fullpath(self_abs, self_argv0, sizeof(self_abs)))
      src = self_abs;
#endif
    const char *slash = strrchr(src, '/');
#ifdef _WIN32
    const char *bslash = strrchr(src, '\\');
    if (bslash && (!slash || bslash > slash))
      slash = bslash;
#endif
    if (slash) {
      size_t dir_len = (size_t)(slash - src);
      int n = snprintf(out, out_len, "%.*s/%s%s", (int)dir_len, src, name, ext);
      if (n > 0 && (size_t)n < out_len && ny_access(out, 0) == 0)
        return;
    }
  }
  int n = snprintf(out, out_len, "build/release/%s%s", name, ext);
  if (n > 0 && (size_t)n < out_len && ny_access(out, 0) == 0)
    return;
  snprintf(out, out_len, "%s%s", name, ext);
}

static int ny_test_exec_live(char *const argv[]) {
  fflush(NULL);
#ifdef _WIN32
  ny_test_proc_t proc = ny_test_spawn_argv(argv, NULL, 0, 0);
  if (!ny_test_proc_valid(proc))
    return 127;
  int timed_out = 0;
  int rc = ny_test_wait_rc(proc, 0, &timed_out);
  ny_test_proc_close(proc);
  return timed_out ? NY_TEST_TIMEOUT_RC : rc;
#else
  pid_t pid = fork();
  if (pid == 0) {
    ny_tool_exec(argv[0], argv, NY_PATH);
    _exit(127);
  }
  if (pid < 0)
    return 127;
  int status = 0;
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
  }
  if (WIFEXITED(status))
    return WEXITSTATUS(status);
  if (WIFSIGNALED(status))
    return 128 + WTERMSIG(status);
  return 1;
#endif
}

static int ny_test_dispatch_subcmd(int argc, char **argv) {
  if (argc <= 1 || !argv || !argv[1])
    return -1;
  const char *sub = argv[1];
  if (strcmp(sub, "fuzz") == 0) {
    char fuzz_bin[PATH_MAX];
    ny_test_resolve_sibling_bin(argv[0], "ny-fuzz", fuzz_bin, sizeof(fuzz_bin));
    char **child_argv = (char **)calloc((size_t)argc, sizeof(char *));
    if (!child_argv)
      return 1;
    child_argv[0] = fuzz_bin;
    for (int i = 2; i < argc; ++i)
      child_argv[i - 1] = argv[i];
    child_argv[argc - 1] = NULL;
    int rc = ny_test_exec_live(child_argv);
    free(child_argv);
    return rc;
  }

  char ny_bin[PATH_MAX];
  ny_test_resolve_sibling_bin(argv[0], "ny", ny_bin, sizeof(ny_bin));

  if (strcmp(sub, "h3-server") == 0) {
    for (int i = 2; i < argc; ++i) {
      if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) {
        ny_setenv("NYTRIX_H3_PORT", argv[i + 1], 1);
        ++i;
      } else if (strncmp(argv[i], "--port=", 7) == 0) {
        ny_setenv("NYTRIX_H3_PORT", argv[i] + 7, 1);
      } else if (strcmp(argv[i], "--once") == 0) {
        ny_setenv("NYTRIX_H3_ONCE", "1", 1);
      }
    }
    const char *expr =
        "\nuse core.os.net.h3_interop (h3_test_server_start)\n"
        "def r = h3_test_server_start()\n"
        "if is_dict(r) { assert(r.get(\"ok\", false), \"h3-server failed\") } "
        "else { assert(r, \"h3-server failed\") }\n"
        "print(r)\n";
    char *child_argv[] = {ny_bin, (char *)"-e", (char *)expr, NULL};
    return ny_test_exec_live(child_argv);
  }
  if (strcmp(sub, "h3-interop") == 0) {
    const char *expr =
        "\nuse core.os.net.h3_interop (h3_interop_run_suite)\n"
        "def r = h3_interop_run_suite()\n"
        "if is_dict(r) { assert(r.get(\"ok\", false), \"h3-interop failed\") } "
        "else { assert(r, \"h3-interop failed\") }\n"
        "print(r)\n";
    char *child_argv[] = {ny_bin, (char *)"-e", (char *)expr, NULL};
    return ny_test_exec_live(child_argv);
  }
  if (strcmp(sub, "evidence") == 0) {
    for (int i = 2; i < argc; ++i) {
      if (strcmp(argv[i], "--all") == 0)
        ny_setenv("NYTRIX_EVIDENCE_MODE", "all", 1);
      else if (strcmp(argv[i], "--fast") == 0)
        ny_setenv("NYTRIX_EVIDENCE_MODE", "fast", 1);
    }
    const char *expr =
        "\nuse core.comp.fuzz.evidence (evidence_run_all)\n"
        "def r = evidence_run_all()\n"
        "if is_dict(r) { assert(r.get(\"ok\", false), \"evidence suite failed\") } "
        "else { assert(r, \"evidence suite failed\") }\n"
        "print(r)\n";
    char *child_argv[] = {ny_bin, (char *)"-e", (char *)expr, NULL};
    return ny_test_exec_live(child_argv);
  }
  if (strncmp(sub, "core.", 5) == 0 && argc == 2) {
    if (strcmp(sub, "core.math.crypto") == 0) {
      static const char *const modules[] = {
          "core/math/cipher/symmetric/aes.ny",
          "core/math/cipher/block/mode/gcm.ny",
          "core/math/cipher/symmetric/poly1305.ny",
          "core/math/public_key/ecc/montgomery.ny",
          "core/math/public_key/ecc/ecdsa.ny",
          "core/math/public_key/ecc/edwards.ny",
          "core/math/public_key/rsa/pss.ny",
          "core/math/hash/hkdf.ny",
      };
      for (size_t i = 0; i < sizeof(modules) / sizeof(modules[0]); ++i) {
        char *child_argv[] = {ny_bin, (char *)modules[i], NULL};
        int rc = ny_test_exec_live(child_argv);
        if (rc != 0)
          return rc;
      }
      return 0;
    }
    static const struct {
      const char *mod;
      const char *fn;
    } suites[] = {
        {"core.os.net.pkix", "pkix_run_conformance_suite"},
        {"core.comp.fuzz.kernel", "fuzz_kernel_selftest"},
        {"core.comp.fuzz.grammar", "fuzz_grammar_selftest"},
        {"core.os.net.fuzz.harness", "net_fuzz_run_suite"},
        {"core.os.net.h3_interop", "h3_interop_run_suite"},
        {"core.comp.fuzz.evidence", "evidence_run_all"},
    };
    char expr_buf[512];
    const char *suite_fn = NULL;
    for (size_t i = 0; i < sizeof(suites) / sizeof(suites[0]); ++i) {
      if (strcmp(sub, suites[i].mod) == 0) {
        suite_fn = suites[i].fn;
        break;
      }
    }
    if (suite_fn) {
      snprintf(expr_buf, sizeof(expr_buf),
               "\nuse %s (%s)\n"
               "def r = %s()\n"
               "if is_dict(r) { assert(r.get(\"ok\", false), \"%s failed\") } "
               "else { assert(r, \"%s failed\") }\n"
               "print(r)\n",
               sub, suite_fn, suite_fn, sub, sub);
      char *child_argv[] = {ny_bin, (char *)"-e", expr_buf, NULL};
      return ny_test_exec_live(child_argv);
    }
    char path_mod[PATH_MAX];
    size_t len = strlen(sub);
    int mod_ok = (len > 5 && len + 16 < sizeof(path_mod) &&
                  strstr(sub, "..") == NULL);
    for (size_t i = 0; mod_ok && i < len; ++i) {
      unsigned char ch = (unsigned char)sub[i];
      if (!isalnum(ch) && ch != '_' && ch != '.')
        mod_ok = 0;
    }
    if (mod_ok) {
      for (size_t i = 0; i <= len; ++i)
        path_mod[i] = (sub[i] == '.') ? '/' : sub[i];
      char file_cand[PATH_MAX];
      snprintf(file_cand, sizeof(file_cand), "%s.ny", path_mod);
      if (ny_access(file_cand, 0) == 0) {
        char *child_argv[] = {ny_bin, file_cand, NULL};
        return ny_test_exec_live(child_argv);
      }
      snprintf(file_cand, sizeof(file_cand), "%s/mod.ny", path_mod);
      if (ny_access(file_cand, 0) == 0) {
        char *child_argv[] = {ny_bin, file_cand, NULL};
        return ny_test_exec_live(child_argv);
      }
    }
  }
  return -1;
}

/*
 * In-suite dev checks. These used to live as scripts under etc/tools; the
 * suite owns them now so one binary covers bench, gate and layout checks.
 */

static unsigned long long bench_field_between(const char *start,
                                              const char *end,
                                              const char *key) {
  size_t klen = strlen(key);
  const char *p = start;
  while ((p = strstr(p, key)) != NULL && p < end) {
    const char *v = p + klen;
    unsigned long long n = 0;
    int any = 0;
    while (v < end && *v >= '0' && *v <= '9') {
      n = n * 10ull + (unsigned long long)(*v - '0');
      ++v;
      any = 1;
    }
    if (any)
      return n;
    p = v > p ? v : p + klen;
  }
  return 0;
}

typedef struct {
  char name[160];
  unsigned long long spills;
  unsigned long long reloads;
} bench_spill_row_t;

static void bench_spill_keep_top(bench_spill_row_t *top, size_t *count,
                                 size_t cap, const char *name,
                                 unsigned long long spills,
                                 unsigned long long reloads) {
  if (*count == cap && spills <= top[cap - 1].spills)
    return;
  size_t slot = *count < cap ? (*count)++ : cap - 1;
  while (slot > 0 && top[slot - 1].spills < spills) {
    top[slot] = top[slot - 1];
    --slot;
  }
  snprintf(top[slot].name, sizeof(top[slot].name), "%s", name);
  top[slot].spills = spills;
  top[slot].reloads = reloads;
}

static void bench_spill_split_text_c(const char *text, size_t len,
                                     unsigned long long *prog_spills,
                                     unsigned long long *core_spills,
                                     unsigned long long *prog_reloads,
                                     unsigned long long *core_reloads) {
  *prog_spills = *core_spills = *prog_reloads = *core_reloads = 0;
  static const char marker[] = "function_regalloc name=";
  const char *end_of_buf = text + len;
  const char *p = text;
  while ((p = strstr(p, marker)) != NULL) {
    const char *name = p + sizeof(marker) - 1;
    const char *nl = strchr(name, '\n');
    const char *line_end = nl && nl < end_of_buf ? nl : end_of_buf;
    if (name >= line_end) {
      p = line_end;
      continue;
    }
    unsigned long long sp = bench_field_between(name, line_end, "gpr_spilled=") +
                            bench_field_between(name, line_end, "fpr_spilled=") +
                            bench_field_between(name, line_end, "vector_spilled=");
    unsigned long long rl = bench_field_between(name, line_end, "gpr_reloads=") +
                            bench_field_between(name, line_end, "fpr_reloads=") +
                            bench_field_between(name, line_end, "vector_reloads=");
    if (!strncmp(name, "core.", 5) || !strncmp(name, "rt_", 3)) {
      *core_spills += sp;
      *core_reloads += rl;
    } else {
      *prog_spills += sp;
      *prog_reloads += rl;
    }
    p = line_end;
  }
}

static void bench_spill_split_text(const char *text, size_t len,
                                   unsigned long long *prog_spills,
                                   unsigned long long *core_spills,
                                   unsigned long long *prog_reloads,
                                   unsigned long long *core_reloads) {
  unsigned long long ps = 0, cs = 0, pr = 0, cr = 0;
  bench_spill_split_text_c(text, len, &ps, &cs, &pr, &cr);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker && text) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written =
          fprintf(reference, "%llu %llu %llu %llu\n", ps, cs, pr, cr) > 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, text))
        validated = ny_read_verified(batch, "bench-spill-split", reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        unsigned long long a = 0, b = 0, c = 0, d = 0;
        if (sscanf(validated, "%llu %llu %llu %llu", &a, &b, &c, &d) == 4) {
          ps = a;
          cs = b;
          pr = c;
          cr = d;
        }
        free(validated);
        *prog_spills = ps;
        *core_spills = cs;
        *prog_reloads = pr;
        *core_reloads = cr;
        return;
      }
    } else {
      if (reference)
        fclose(reference);
      if (batch)
        fclose(batch);
    }
  }
#endif
  *prog_spills = ps;
  *core_spills = cs;
  *prog_reloads = pr;
  *core_reloads = cr;
}

static int bench_spill_split_main(int argc, char **argv) {
  const char *path = NULL;
  int json = 0;
  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "--json") == 0)
      json = 1;
    else if (argv[i][0] != '-')
      path = argv[i];
  }
  if (!path) {
    fprintf(stderr, "usage: ny-test bench-spill-split REPORT [--json]\n");
    return 2;
  }
  FILE *f = fopen(path, "rb");
  if (!f) {
    fprintf(stderr, "bench-spill-split: cannot open %s\n", path);
    return 2;
  }
  fseek(f, 0, SEEK_END);
  long size = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (size <= 0) {
    fclose(f);
    fprintf(stderr, "bench-spill-split: empty report %s\n", path);
    return 2;
  }
  char *buf = (char *)malloc((size_t)size + 1);
  if (!buf) {
    fclose(f);
    return 2;
  }
  size_t got = fread(buf, 1, (size_t)size, f);
  buf[got] = '\0';
  fclose(f);

  static const char marker[] = "function_regalloc name=";
  const char *end_of_buf = buf + got;
  const char *p = buf;
  unsigned long long prog_spills = 0, core_spills = 0;
  unsigned long long prog_reloads = 0, core_reloads = 0;
  size_t functions = 0, prog_functions = 0, core_functions = 0;
  bench_spill_row_t top[8];
  size_t top_count = 0;
  memset(top, 0, sizeof(top));

  while ((p = strstr(p, marker)) != NULL) {
    const char *name = p + sizeof(marker) - 1;
    const char *nl = strchr(name, '\n');
    const char *line_end = nl && nl < end_of_buf ? nl : end_of_buf;
    char nm[160];
    size_t n = 0;
    while (name + n < line_end && name[n] != ' ' && n + 1 < sizeof(nm)) {
      nm[n] = name[n];
      ++n;
    }
    nm[n] = '\0';
    p = line_end;
    if (n == 0)
      continue;
    unsigned long long spills =
        bench_field_between(name, line_end, "gpr_spilled=") +
        bench_field_between(name, line_end, "fpr_spilled=") +
        bench_field_between(name, line_end, "vector_spilled=");
    unsigned long long reloads =
        bench_field_between(name, line_end, "gpr_reloads=") +
        bench_field_between(name, line_end, "fpr_reloads=") +
        bench_field_between(name, line_end, "vector_reloads=");
    int is_core = strncmp(nm, "core.", 5) == 0 || strncmp(nm, "rt_", 3) == 0;
    ++functions;
    if (is_core) {
      ++core_functions;
      core_spills += spills;
      core_reloads += reloads;
    } else {
      ++prog_functions;
      prog_spills += spills;
      prog_reloads += reloads;
    }
    bench_spill_keep_top(top, &top_count, sizeof(top) / sizeof(top[0]), nm,
                         spills, reloads);
  }
  free(buf);

  if (functions == 0) {
    fprintf(stderr, "bench-spill-split: no function_regalloc rows in %s\n",
            path);
    return 2;
  }
  unsigned long long total = prog_spills + core_spills;
  if (json) {
    printf("{\"functions\":%zu,\"program_functions\":%zu,"
           "\"core_functions\":%zu,\"program_spills\":%llu,"
           "\"core_spills\":%llu,\"program_reloads\":%llu,"
           "\"core_reloads\":%llu,\"total_function_spills\":%llu,"
           "\"top\":[",
           functions, prog_functions, core_functions, prog_spills, core_spills,
           prog_reloads, core_reloads, total);
    for (size_t i = 0; i < top_count; ++i)
      printf("%s{\"name\":\"%s\",\"spills\":%llu,\"reloads\":%llu}",
             i ? "," : "", top[i].name, top[i].spills, top[i].reloads);
    printf("]}\n");
    return 0;
  }
  printf("report           %s\n", path);
  printf("functions        %zu (%zu program, %zu core)\n", functions,
         prog_functions, core_functions);
  printf("program spills   %8llu  reloads %llu\n", prog_spills, prog_reloads);
  printf("core spills      %8llu  reloads %llu\n", core_spills, core_reloads);
  printf("function total   %8llu  (the aggregate mach_regalloc line is not \
this sum)\n",
         total);
  printf("top spillers:\n");
  for (size_t i = 0; i < top_count; ++i)
    printf("  %8llu  %s\n", top[i].spills, top[i].name);
  return 0;
}

static int bench_gate_main(int argc, char **argv) {
  if (argc != 3) {
    fprintf(stderr, "usage: ny-test bench-gate BASELINE.json CANDIDATE.json\n");
    return 2;
  }
  /*
   * only fields bench-compare knows; the old shell gate named ny_vectorized,
   * which compare rejects, so it failed on every run regardless of the code
   */
  static const char *metrics[] = {"ny_spills", "ny_reloads", "ny_code_bytes",
                                 "ny_vectorized"};
  static const char *pcts[] = {"2", "2", "2", "0"};
  int rc = 0;
  for (size_t i = 0; i < sizeof(metrics) / sizeof(metrics[0]); ++i) {
    char *sub[8];
    sub[0] = (char *)"bench-compare";
    sub[1] = argv[1];
    sub[2] = argv[2];
    sub[3] = (char *)"--metric";
    sub[4] = (char *)metrics[i];
    sub[5] = (char *)"--max-regression-pct";
    sub[6] = (char *)pcts[i];
    sub[7] = (char *)"--ignore-unavailable";
    int r = ny_bench_compare_main(8, sub);
    if (r != 0) {
      if (r != 1)
        fprintf(stderr,
                "bench-gate: %s could not be judged (compare exit %d); reports "
                "with duplicate benchmark keys cannot be gated\n",
                metrics[i], r);
      else
        fprintf(stderr, "bench-gate: %s regressed by more than %s%%\n",
                metrics[i], pcts[i]);
      if (rc == 0 || r != 1)
        rc = r == 1 ? 1 : 2;
    }
  }
  return rc;
}

static const char *const bench_pass_switch_allow[] = {
    "src/code/backend/passes/flow/compact.c",
    "src/code/backend/passes/flow/adce.c",
    "src/code/backend/passes/flow/dead_arg_elim.c",
    "src/code/backend/passes/flow/devirtualize.c",
    "src/code/backend/passes/flow/phi_elim.c",
    "src/code/backend/passes/flow/ssa.c",
    "src/code/backend/passes/flow/tail_call.c",
    "src/code/backend/passes/loops/irce.c",
    "src/code/backend/passes/loops/loop_pipeline.c",
    "src/code/backend/passes/loops/polyhedral/model.c",
    "src/code/backend/passes/loops/polyhedral/pass.c",
    "src/code/backend/passes/loops/polyhedral/profile.c",
    "src/code/backend/passes/loops/polyhedral/regenerate.c",
    "src/code/backend/passes/loops/polyhedral/relation.c",
    "src/code/backend/passes/loops/polyhedral/schedule.c",
    "src/code/backend/passes/loops/prefetch_insert.c",
    "src/code/backend/passes/mem/dse.c",
    "src/code/backend/passes/mem/escape_sroa.c",
    "src/code/backend/passes/mem/null_check_elim.c",
    "src/code/backend/passes/value/const_fold.c",
    "src/code/backend/passes/value/cvp.c",
    "src/code/backend/passes/value/egraph.c",
    "src/code/backend/passes/value/loop_packetize.c",
    "src/code/backend/passes/value/outer_vectorize.c",
    "src/code/backend/passes/verify/alias.c",
    "src/code/backend/passes/verify/differential.c",
    "src/code/backend/passes/verify/overflow_check_elim.c",
    "src/code/backend/passes/verify/passes.c",
    "src/code/backend/passes/verify/rules.c",
    "src/code/backend/passes/verify/validate.c",
};

static int bench_check_pass_switches_main(int argc, char **argv) {
  const char *base = "origin/dev";
  int use_allow = 1;
  const char *files[64];
  int file_count = 0;
  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "--no-allowlist") == 0)
      use_allow = 0;
    else if (strcmp(argv[i], "--base") == 0 && i + 1 < argc)
      base = argv[++i];
    else if (strcmp(argv[i], "--files") == 0)
      while (i + 1 < argc && strncmp(argv[i + 1], "--", 2) != 0 &&
             file_count < (int)(sizeof(files) / sizeof(files[0])))
        files[file_count++] = argv[++i];
  }
  if (file_count == 0) {
    static char names[64][512];
    char range[1024], tmp[PATH_MAX];
    if (!*base || *base == '-' ||
        snprintf(range, sizeof(range), "%s...HEAD", base) >= (int)sizeof(range) ||
        make_test_capture_path(tmp, sizeof(tmp), "pass-diff") != 0)
      return 2;
    char *args[] = {"git", "diff", "--name-only", "-z", range, "--",
                    "src/code/backend/passes/", NULL};
    int rc = bench_run_capture(args, 30, tmp);
    FILE *changes = rc == 0 ? fopen(tmp, "rb") : NULL;
    int n = 0, ch;
    size_t used = 0;
    while (changes && (ch = fgetc(changes)) != EOF) {
      if (n == 64 || used == sizeof(names[0])) {
        rc = 2;
        break;
      }
      names[n][used++] = (char)ch;
      if (!ch) {
        if (nyt_ends_with(names[n], ".c")) {
          files[n] = names[n];
          ++n;
        }
        used = 0;
      }
    }
    int failed = !changes || rc || used || ferror(changes);
    if (changes)
      fclose(changes);
    remove(tmp);
    if (failed) {
      fprintf(stderr, "check-pass-switches: git diff failed or exceeded limits\n");
      return 2;
    }
    file_count = n;
  }
  int bad = 0;
  for (int i = 0; i < file_count; ++i) {
    if (use_allow) {
      int exempt = 0;
      for (size_t k = 0;
           k < sizeof(bench_pass_switch_allow) /
                   sizeof(bench_pass_switch_allow[0]);
           ++k) {
        if (strcmp(files[i], bench_pass_switch_allow[k]) == 0) {
          exempt = 1;
          break;
        }
      }
      if (exempt)
        continue;
    }
    FILE *f = fopen(files[i], "rb");
    if (!f)
      continue;
    int covered = 0;
    char chunk[8192];
    size_t got;
    while (!covered && (got = fread(chunk, 1, sizeof(chunk) - 1, f)) > 0) {
      chunk[got] = '\0';
      if (strstr(chunk, "NYTRIX_NO_"))
        covered = 1;
    }
    fclose(f);
    if (!covered) {
      fprintf(stderr, "check-pass-switches: %s has no NYTRIX_NO_* switch\n",
              files[i]);
      ++bad;
    }
  }
  if (bad) {
    fprintf(stderr,
            "check-pass-switches: %d file(s) failed; add a getenv switch or "
            "exempt it in bench_pass_switch_allow\n",
            bad);
    return 1;
  }
  printf("check-pass-switches: %d changed pass file(s) covered\n", file_count);
  return 0;
}

static int bench_capture_matrix_main(int argc, char **argv) {
  const char *out = "tmp/promts/studio/violet";
  const char *themes[8];
  int theme_count = 0;
  int dry = 0;
  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "--dry-run") == 0)
      dry = 1;
    else if (strcmp(argv[i], "--out") == 0 && i + 1 < argc)
      out = argv[++i];
    else if (strcmp(argv[i], "--theme") == 0 && i + 1 < argc &&
             theme_count < (int)(sizeof(themes) / sizeof(themes[0])))
      themes[theme_count++] = argv[++i];
  }
  if (theme_count == 0) {
    themes[theme_count++] = "Midnight Violet";
    themes[theme_count++] = "Daylight Studio";
  }
  static const struct {
    int w, h;
    const char *scale;
  } sizes[] = {{640, 480, "1"},   {1024, 640, "1.25"},
               {1280, 720, "1.5"}, {1920, 1080, "2"},
               {1280, 800, "1"}};
  const char *ny_bin = getenv("NY_BIN");
  if (!ny_bin || !*ny_bin)
    ny_bin = "build/release/ny-full";
  const char *settle = getenv("NY_SETTLE");
  if (!settle || !*settle)
    settle = "4";
  /*
   * the child inherits these, so no shell quoting is needed for theme names
   */
  ny_setenv("NY_UI_RENDER_BACKEND", "vk", 1);
  ny_setenv("NYTRIX_VK_ALLOW_HEADLESS", "1", 1);
  ny_setenv("NY_UI_BACKEND", "none", 1);
  ny_setenv("NY_UI_HEADLESS_GUI", "1", 1);
  ny_setenv("NY_UI_GUI_PROBE", "1", 1);
  int captures = 0;
  if (!dry && !ny_mkdir_p(out)) {
    fprintf(stderr, "capture-matrix: cannot create %s\n", out);
    return 1;
  }
  for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); ++s) {
    for (int t = 0; t < theme_count; ++t) {
      if (strpbrk(themes[t], "/\\") || strlen(themes[t]) >= 128)
        return 2;
      char slug[128];
      size_t k = 0;
      for (const char *c = themes[t]; *c && k + 1 < sizeof(slug); ++c)
        slug[k++] = *c == ' ' ? '-' : *c;
      slug[k] = '\0';
      char width[16], height[16], fw[16], fh[16];
      char layout[PATH_MAX], png[PATH_MAX];
      snprintf(width, sizeof(width), "%d", sizes[s].w);
      snprintf(height, sizeof(height), "%d", sizes[s].h);
      snprintf(fw, sizeof(fw), "%d", sizes[s].w);
      snprintf(fh, sizeof(fh), "%d", sizes[s].h);
      if (snprintf(layout, sizeof(layout), "%s/%s-%dx%d-%sx.layout.txt", out,
                   slug, sizes[s].w, sizes[s].h, sizes[s].scale) >= (int)sizeof(layout) ||
          snprintf(png, sizeof(png), "%s/%s-%dx%d-%sx.png", out, slug,
                   sizes[s].w, sizes[s].h, sizes[s].scale) >= (int)sizeof(png))
        return 2;
      if (dry) {
        printf("NY_UI_THEME=%s NY_UI_WIDTH=%s NY_UI_HEIGHT=%s NY_UI_SCALE=%s "
               "NY_UI_LAYOUT_FILE=%s %s",
               themes[t], width, height, sizes[s].scale, layout, ny_bin);
      } else {
        ny_setenv("NY_UI_THEME", themes[t], 1);
        ny_setenv("NY_UI_WIDTH", width, 1);
        ny_setenv("NY_UI_HEIGHT", height, 1);
        ny_setenv("NY_UI_SCALE", sizes[s].scale, 1);
        ny_setenv("NYTRIX_FIXTURE_WIDTH", fw, 1);
        ny_setenv("NYTRIX_FIXTURE_HEIGHT", fh, 1);
        ny_setenv("NY_UI_LAYOUT_FILE", layout, 1);
        printf("NY_UI_THEME=%s %dx%d@%s", themes[t], sizes[s].w, sizes[s].h,
               sizes[s].scale);
      }
      char *args[] = {"xvfb-run", "-a", (char *)ny_bin, "--run=jit",
                      "--warn=none", "--no-progress", "etc/labs/editor.ny",
                      "--", "--engine", "-vk", "--headless", "--studio",
                      "--museum-motion", "--camera", "2", "--gui-shot",
                      "full_editor", "--dump-path", png, "--dump-png-level",
                      "2", "--dump-settle-frames", (char *)settle, NULL};
      if (dry) {
        printf(" #");
        for (size_t i = 0; args[i]; ++i)
          printf(" %s", args[i]);
        printf("\n");
      } else if (run_debug_argv(args, 180, 1) != 0) {
        fprintf(stderr, "\ncapture-matrix: capture failed: %s %dx%d@%s\n",
                themes[t], sizes[s].w, sizes[s].h, sizes[s].scale);
        return 1;
      } else {
        printf(" ok\n");
      }
      ++captures;
    }
  }
  if (dry)
    printf("dry run: %d captures\n", captures);
  else
    printf("wrote %d captures to %s\n", captures, out);
  return 0;
}

int ny_test_main(int argc, char **argv) {
  apply_core_dump_policy();
  for (int i = 0, used = 0; i < argc && argv && argv[i]; ++i) {
    int n = snprintf(bench_command_line + used, sizeof(bench_command_line) - (size_t)used,
                     "%s%s", i ? " " : "", argv[i]);
    if (n < 0 || used + n >= (int)sizeof(bench_command_line)) break;
    used += n;
  }
  if (argc > 0 && argv && argv[0]) {
    char test_executable[PATH_MAX];
#ifdef _WIN32
    if (_fullpath(test_executable, argv[0], sizeof(test_executable)))
      ny_setenv("NYTRIX_NY_TEST_BIN", test_executable, 1);
#else
    if (realpath(argv[0], test_executable))
      ny_setenv("NYTRIX_NY_TEST_BIN", test_executable, 1);
#endif
  }
  if (argc > 1 && strcmp(argv[1], "bench-compare") == 0)
    return ny_bench_compare_main(argc - 1, argv + 1);
  if (argc > 1 && strcmp(argv[1], "depend-selftest") == 0) {
    char err[256] = {0};
    size_t cases = 0;
    size_t failures = nyr_depend_selftest(err, sizeof(err), &cases);
    if (failures) {
      fprintf(stderr, "depend-selftest: %zu of %zu cases failed: %s\n",
              failures, cases, err);
      return 1;
    }
    printf("depend-selftest: %zu cases passed\n", cases);
    return 0;
  }
  if (argc > 1 && strcmp(argv[1], "bench-spill-split") == 0)
    return bench_spill_split_main(argc - 1, argv + 1);
  if (argc > 1 && strcmp(argv[1], "bench-gate") == 0)
    return bench_gate_main(argc - 1, argv + 1);
  if (argc > 1 && strcmp(argv[1], "check-pass-switches") == 0)
    return bench_check_pass_switches_main(argc - 1, argv + 1);
  if (argc > 1 && strcmp(argv[1], "capture-matrix") == 0)
    return bench_capture_matrix_main(argc - 1, argv + 1);
  if (argc > 1 && strcmp(argv[1], "ui-replay") == 0)
    return ny_test_ui_replay_main(argc - 1, argv + 1);
  {
    int sub_rc = ny_test_dispatch_subcmd(argc, argv);
    if (sub_rc >= 0)
      return sub_rc;
  }
  double suite_started_ms = now_ms();
  const char *bin = "build/release/ny";
  const char *std_path = NULL;
  const char *std_bc = NULL;
  const char *triple = NULL;
  const char *emulator = NULL;
  int smoke = 0;
  int no_smoke = 0;
  int with_stdlib = 0;
  int jobs = 0;
  int jobs_explicit = 0;
  int timeout_sec = NY_TEST_DEFAULT_TIMEOUT_SEC;
  int phase_times = 0;
  int trace_ir = 0;
  int failures_only = 0;
  int fail_fast = 0;
  StrVec files = {0};
  StrVec patterns = {0};
  StrVec failed_paths = {0};
  TimingVec timings = {0};
  CacheDb cache = {0};
  char err[256];

  /*
   * Benchmark mode options
   */
  int bench_mode = 0;
  int bench_isolate = 0;
  const char *bench_opt_level = "O3";
  const char *bench_tier = "opt";
  /*
   * The default report compares the native backend with its LLVM baseline.
   */
  const char *bench_engine = "native";
  const char *bench_target = "x86_64";
  const char *bench_compile_profile = "peak";
  const char *bench_cache = NULL;
  int bench_runs = 3;
  int bench_warmup = 1;
  int bench_runs_explicit = 0;
  int bench_warmup_explicit = 0;
  /*
   * Keep benchmark and regular fixtures on the same short fail-fast budget;
   * callers can raise it explicitly with --bench-timeout when a long-running
   * correctness benchmark is intentional.
   */
  int bench_timeout = NY_TEST_DEFAULT_BENCH_TIMEOUT_SEC;
  int bench_verbose = 0;
  int bench_show_ir = 0;
  int bench_show_asm = 0;
  int bench_show_passes = 0;
  int bench_profile = 0;
  int bench_compare_llvm = 1;
  int bench_compare_gcc = 0;
  int bench_correctness = 0;
  int bench_skip_optional_code_metrics = 0;
  const char *bench_output_csv = NULL;
  const char *bench_output_json = NULL;
  const char *bench_output_md = NULL;
  int bench_budget_fail = 0;

  const char *env_timeout = getenv("NYTRIX_TEST_TIMEOUT");
  if (env_timeout && *env_timeout) {
    int v = 0;
    if (ny_parse_int(env_timeout, &v))
      timeout_sec = normalize_test_timeout(v);
  }

  for (int i = 1; i < argc; i++) {
    const char *a = argv[i];
    if (ny_arg_match(a, "--help", "-h")) {
      print_test_help();
      return 0;
    }
    int color_mode = -2;
    int color_idx = i;
    int color_rc = ny_arg_consume_color(&color_idx, argc, argv, &color_mode,
                                        err, sizeof(err));
    if (color_rc < 0) {
      nyt_err("ny-test", "%s", err);
      sv_free(&patterns);
      return 2;
    }
    if (color_rc > 0) {
      ny_arg_apply_color_mode(color_mode);
      i = color_idx;
      continue;
    }
    if (ny_arg_match_with_value(a, "--bin")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        return 2;
      }
      bin = v;
    } else if (ny_arg_match_with_value(a, "--pattern")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        sv_free(&patterns);
        return 2;
      }
      sv_push(&patterns, v);
    } else if (ny_arg_match_with_value(a, "--files-from")) {
      /*
       * One fixture path per line; avoids command-line length limits when
       * `./make check` passes a budgeted selection.
       */
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        sv_free(&patterns);
        return 2;
      }
      FILE *lf = fopen(v, "r");
      if (!lf) {
        nyt_err("ny-test", "cannot read --files-from list: %s", v);
        sv_free(&patterns);
        return 2;
      }
      char line[PATH_MAX];
      while (fgets(line, sizeof(line), lf)) {
        size_t n = strlen(line);
        while (n && (line[n - 1] == '\n' || line[n - 1] == '\r'))
          line[--n] = '\0';
        if (n)
          sv_push(&files, line);
      }
      fclose(lf);
    } else if (ny_arg_match_with_value(a, "--std")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        sv_free(&patterns);
        return 2;
      }
      std_path = v;
    } else if (ny_arg_match_with_value(a, "--core-bc") ||
               ny_arg_match_with_value(a, "--std-bc")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        sv_free(&patterns);
        return 2;
      }
      /*
       * Reject a missing/empty/non-bitcode file up front: every fixture
       * would otherwise load it and fail (or crash) one by one.
       */
      {
        FILE *bc = fopen(v, "rb");
        unsigned char magic[4] = {0, 0, 0, 0};
        size_t got = bc ? fread(magic, 1, sizeof(magic), bc) : 0;
        if (bc)
          fclose(bc);
        if (got != sizeof(magic) ||
            !((magic[0] == 'B' && magic[1] == 'C' && magic[2] == 0xC0 &&
               magic[3] == 0xDE) ||
              (magic[0] == 0xDE && magic[1] == 0xC0 && magic[2] == 0x17 &&
               magic[3] == 0x0B))) {
          nyt_err("ny-test", "--core-bc %s is missing or not LLVM bitcode", v);
          sv_free(&patterns);
          return 2;
        }
      }
      std_bc = v;
    } else if (ny_arg_match_with_value(a, "--triple")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        sv_free(&patterns);
        return 2;
      }
      triple = v;
    } else if (ny_arg_match_with_value(a, "--emulator")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        sv_free(&patterns);
        return 2;
      }
      emulator = v;
    } else if (ny_arg_match_with_value(a, "--jobs")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 0, 1024, &jobs, "jobs", err,
                           sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        sv_free(&patterns);
        return 2;
      }
      jobs_explicit = jobs > 0;
    } else if (ny_arg_match_with_value(a, "--timeout")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 1, NY_TEST_MAX_TIMEOUT_SEC,
                           &timeout_sec, "timeout", err, sizeof(err))) {
        nyt_err("ny-test", "%s", err);
        sv_free(&patterns);
        return 2;
      }
    } else if (!strcmp(a, "--list")) {
      list_cases = true;
    } else if (ny_arg_match_with_value(a, "-k") || ny_arg_match_with_value(a, "--tag") ||
               ny_arg_match_with_value(a, "--replay")) {
      const char *value = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &value, err, sizeof(err)) || !*value) {
        nyt_err("ny-test", "expected a value for %s", a);
        return 2;
      }
      if (a[1] == 'k') name_filter = value;
      else if (ny_arg_match_with_value(a, "--tag")) tag_filter = value;
      else {
        if (!named_token(value)) {
          nyt_err("ny-test", "invalid replay token");
          return 2;
        }
        ny_setenv("NY_VERIFY_REPLAY", value, 1);
      }
    } else if (ny_arg_match_with_value(a, "--seed") ||
               ny_arg_match_with_value(a, "--seeds") ||
               ny_arg_match_with_value(a, "--trials")) {
      bool seed = ny_arg_match_with_value(a,"--seed");
      bool trials = ny_arg_match_with_value(a,"--trials");
      int value = 0;
      if (!ny_arg_take_int(a,&i,argc,argv,seed ? 0 : 1,
                           seed ? 1073741823 : trials ? 1000000 : 10000,
                           &value,"verification option",err,sizeof(err))) {
        nyt_err("ny-test", "%s",err);
        return 2;
      }
      char text[32];
      snprintf(text,sizeof(text),"%d",value);
      ny_setenv(seed ? "NY_VERIFY_SEED" : trials ? "NY_VERIFY_TRIALS" : "NY_VERIFY_SEEDS",text,1);
    } else if (!strcmp(a, "--changed")) {
      changed_only = true;
    } else if (!strcmp(a, "--cold")) {
      ny_setenv("NYTRIX_TEST_COLD", "1", 1);
      ny_setenv("NYTRIX_TEST_CACHE", "0", 1);
      ny_setenv("NYTRIX_TEST_NO_NATIVE_CACHE", "1", 1);
      ny_setenv("NYTRIX_JIT_CACHE", "0", 1);
      ny_setenv("NYTRIX_AOT_CACHE", "0", 1);
    } else if (!strcmp(a, "--no-cold"))
      ny_setenv("NYTRIX_TEST_COLD", "0", 1);
    else if (!strcmp(a, "--smoke"))
      smoke = 1;
    else if (!strcmp(a, "--no-smoke"))
      no_smoke = 1;
    else if (!strcmp(a, "--with-stdlib"))
      with_stdlib = 1;
    else if (!strcmp(a, "--no-stdlib"))
      with_stdlib = 0;
    else if (!strcmp(a, "--phase-times"))
      phase_times = 1;
    else if (!strcmp(a, "--trace-ir"))
      trace_ir = 1;
    else if (!strcmp(a, "--failures-only"))
      failures_only = 1;
    else if (!strcmp(a, "--fail-fast"))
      fail_fast = 1;
    else if (!strcmp(a, "--progress-selftest"))
      return run_progress_selftest(bin, timeout_sec);
    else if (!strcmp(a, "--report-inline"))
      ny_setenv("NYTRIX_BENCH_REPORT_INLINE", "1", 1);
    else if (!strcmp(a, "--bench-isolate-selftest"))
      return bench_isolate_selftest() ? 0 : 1;
    else if (!strcmp(a, "--bench-report-selftest"))
      return run_bench_report_selftest();
    else if (!strcmp(a, "--report-from-json")) {
      if (i + 2 >= argc) {
        nyt_err("ny-test", "usage: --report-from-json BENCH.json OUT.md");
        return 2;
      }
      return run_bench_report_from_json(argv[i + 1], argv[i + 2], bin,
                                        timeout_sec);
    }
    else if (!strcmp(a, "--bench-c-wrapper-selftest"))
      return run_bench_c_wrapper_selftest();
    else if (!strcmp(a, "--bench-compiler-selftest"))
      return nyt_compiler_snapshot_selftest();
    else if (!strcmp(a, "--shape-generator-selftest"))
      return run_shape_generator_selftest();
    else if (!strcmp(a, "--reader-atoms"))
      return run_reader_atoms_nshape(bin, i + 1 < argc ? argv[++i] : NULL);
    else if (!strcmp(a, "--list-bench"))
      return run_list_bench(i + 1 < argc ? argv[++i] : NULL);
    else if (!strcmp(a, "--list-meta"))
      return run_list_meta(i + 1 < argc ? argv[++i] : "etc/labs/tests/");
    else if (!strcmp(a, "--debug-failures") || !strcmp(a, "--with-replay"))
      ny_setenv("NYTRIX_TEST_DEBUG_FAILURES", "1", 1);
    else if (!strcmp(a, "--no-debug-failures"))
      ny_setenv("NYTRIX_TEST_DEBUG_FAILURES", "0", 1);
    else if (!strcmp(a, "--debugger-all"))
      ny_setenv("NYTRIX_TEST_DEBUGGER_ALL", "1", 1);
    else if (!strcmp(a, "--bench-isolate")) {
      bench_mode = 1;
      bench_isolate = 1;
    } else if (!strcmp(a, "--bench") || !strcmp(a, "--bench-is")) {
      bench_mode = 1;
    } else if (ny_arg_match_with_value(a, "--bench-run")) {
      int v = 0;
      if (!ny_arg_take_int(a, &i, argc, argv, 1, 64, &v, "bench-run", err,
                           sizeof(err)))
        return 2;
      bench_runs = v;
      bench_runs_explicit = 1;
    } else if (ny_arg_match_with_value(a, "--bench-warmup")) {
      int v = 0;
      if (!ny_arg_take_int(a, &i, argc, argv, 0, 16, &v, "bench-warmup", err,
                           sizeof(err)))
        return 2;
      bench_warmup = v;
      bench_warmup_explicit = 1;
    } else if (ny_arg_match_with_value(a, "--bench-opt")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)))
        return 2;
      bench_opt_level = v;
    } else if (ny_arg_match_with_value(a, "--bench-tier")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)))
        return 2;
      bench_tier = v;
    } else if (ny_arg_match_with_value(a, "--bench-engine")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)))
        return 2;
      if (strcmp(v, "aot") != 0 && strcmp(v, "mcjit") != 0 &&
          strcmp(v, "orc") != 0 && strcmp(v, "native") != 0 &&
          strcmp(v, "all") != 0) {
        nyt_err("ny-test",
                "--bench-engine: expected aot|mcjit|orc|native|all, got '%s'",
                v);
        return 2;
      }
      bench_engine = v;
    } else if (ny_arg_match_with_value(a, "--bench-cache")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)))
        return 2;
      if (strcmp(v, "cold") != 0 && strcmp(v, "warm") != 0) {
        nyt_err("ny-test", "--bench-cache: expected cold|warm, got '%s'", v);
        return 2;
      }
      bench_cache = v;
      if (strcmp(v, "cold") == 0) {
        ny_setenv("NYTRIX_TEST_CACHE", "0", 1);
        ny_setenv("NYTRIX_TEST_NO_NATIVE_CACHE", "1", 1);
        ny_setenv("NYTRIX_JIT_CACHE", "0", 1);
        ny_setenv("NYTRIX_AOT_CACHE", "0", 1);
      } else {
        ny_setenv("NYTRIX_TEST_CACHE", "1", 1);
        ny_setenv("NYTRIX_TEST_NO_NATIVE_CACHE", "0", 1);
        ny_setenv("NYTRIX_JIT_CACHE", "1", 1);
        ny_setenv("NYTRIX_AOT_CACHE", "1", 1);
      }
    } else if (!strcmp(a, "--bench-correctness")) {
      bench_correctness = 1;
    } else if (!strcmp(a, "--bench-code-metrics")) {
      bench_skip_optional_code_metrics = 0;
      ny_setenv("NYTRIX_BENCH_CODE_METRICS", "1", 1);
    } else if (!strcmp(a, "--bench-no-code-metrics")) {
      bench_skip_optional_code_metrics = 1;
      ny_setenv("NYTRIX_BENCH_CODE_METRICS", "0", 1);
    } else if (ny_arg_match_with_value(a, "--bench-compiler")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)))
        return 2;
      ny_setenv("NYTRIX_BENCH_CC", v, 1);
    } else if (ny_arg_match_with_value(a, "--bench-gcc")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)))
        return 2;
      ny_setenv("NYTRIX_BENCH_GCC", v, 1);
    } else if (ny_arg_match_with_value(a, "--bench-target")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)))
        return 2;
      bench_target = v;
    } else if (ny_arg_match_with_value(a, "--bench-compile-profile")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)))
        return 2;
      bench_compile_profile = v;
    } else if (ny_arg_match_with_value(a, "--bench-timeout")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 1, 3600, &bench_timeout,
                           "bench-timeout", err, sizeof(err)))
        return 2;
    } else if (!strcmp(a, "--bench-verbose"))
      bench_verbose = 1;
    else if (!strcmp(a, "--bench-show-ir"))
      bench_show_ir = 1;
    else if (!strcmp(a, "--bench-show-asm"))
      bench_show_asm = 1;
    else if (!strcmp(a, "--no-bench-show-asm") ||
             !strcmp(a, "--bench-no-show-asm") || !strcmp(a, "--no-asm")) {
      bench_show_asm = 0;
      ny_setenv("NYTRIX_BENCH_NO_ASM", "1", 1);
    } else if (!strcmp(a, "--bench-ny-verbose")) {
      bench_mode = 1;
      ny_setenv("NYTRIX_BENCH_NY_VERBOSE", "6", 1);
    } else if (!strcmp(a, "--bench-show-passes"))
      bench_show_passes = 1;
    else if (!strcmp(a, "--bench-profile"))
      bench_profile = 1;
    else if (!strcmp(a, "--bench-hw-counters")) {
      bench_mode = 1;
      ny_setenv("NYTRIX_BENCH_HW_COUNTERS", "1", 1);
    } else if (!strcmp(a, "--bench-runtime-counters")) {
      bench_mode = 1;
      ny_setenv("NYTRIX_BENCH_RUNTIME_COUNTERS", "1", 1);
    } else if (!strcmp(a, "--bench-focus") || !strcmp(a, "--focus")) {
      /*
       * A focused report is meant to be handed to a reviewer in one screen:
       * NYIR instead of the far larger disassembly, plus the hardware and
       * runtime counters that explain the remaining gap.
       */
      bench_focus = 1;
      bench_mode = 1;
      bench_show_ir = 1;
      ny_setenv("NYTRIX_BENCH_NO_ASM", "1", 1);
      ny_setenv("NYTRIX_BENCH_HW_COUNTERS", "1", 1);
      ny_setenv("NYTRIX_BENCH_RUNTIME_COUNTERS", "1", 1);
    } else if (ny_arg_match_with_value(a, "--bench-focus-pct")) {
      int focus_pct = 0;
      if (!ny_arg_take_int(a, &i, argc, argv, 0, 1000, &focus_pct,
                           "bench-focus-pct", err, sizeof(err)))
        return 2;
      bench_focus_pct = (double)focus_pct;
      bench_focus = 1;
      bench_mode = 1;
      bench_show_ir = 1;
      ny_setenv("NYTRIX_BENCH_NO_ASM", "1", 1);
      ny_setenv("NYTRIX_BENCH_HW_COUNTERS", "1", 1);
      ny_setenv("NYTRIX_BENCH_RUNTIME_COUNTERS", "1", 1);
    } else if (!strcmp(a, "--bench-compare-llvm"))
      bench_compare_llvm = 1;
    else if (!strcmp(a, "--bench-no-compare-llvm"))
      bench_compare_llvm = 0;
    else if (!strcmp(a, "--bench-compare-gcc") || !strcmp(a, "--with-gcc"))
      bench_compare_gcc = 1;
    else if (!strcmp(a, "--bench-no-compare-gcc"))
      bench_compare_gcc = 0;
    else if (ny_arg_match_with_value(a, "--bench-out-csv")) {
      bench_mode = 1;
      if (!ny_arg_take_value(a, &i, argc, argv, &bench_output_csv, err,
                             sizeof(err)))
        return 2;
    } else if (!strcmp(a, "--budget-fail"))
      bench_budget_fail = 1;
    else if (!strcmp(a, "--bench-evidence")) {
      bench_mode = 1;
      ny_setenv("NYTRIX_BENCH_EVIDENCE", "1", 1);
    } else if (ny_arg_match_with_value(a, "--bench-out-json")) {
      bench_mode = 1;
      if (!ny_arg_take_value(a, &i, argc, argv, &bench_output_json, err,
                             sizeof(err)))
        return 2;
    } else if (ny_arg_match_with_value(a, "--bench-out-md")) {
      bench_mode = 1;
      if (!ny_arg_take_value(a, &i, argc, argv, &bench_output_md, err,
                             sizeof(err)))
        return 2;
    } else if (ny_arg_match_with_value(a, "--report")) {
      bench_mode = 1;
      bench_compact_report = 1;
      if (!ny_arg_take_value(a, &i, argc, argv, &bench_output_md, err, sizeof(err)))
        return 2;
    } else if (ny_arg_match_with_value(a, "--bench-report-md")) {
      bench_mode = 1;
      bench_compact_report = 1;
      if (!ny_arg_take_value(a, &i, argc, argv, &bench_output_md, err,
                             sizeof(err)))
        return 2;
    } else if (!strcmp(a, "--show-materialized")) {
      ny_setenv("NYTRIX_TEST_SHOW_MATERIALIZED", "1", 1);
    } else if (!strcmp(a, "--trace-shape-cmd")) {
      ny_setenv("NYTRIX_TEST_TRACE_SHAPE_CMD", "1", 1);
    } else if (!strcmp(a, "--diff-failure")) {
      ny_setenv("NYTRIX_TEST_DIFF_FAILURE", "1", 1);
    } else if (ny_arg_match_with_value(a, "--keep-artifacts")) {
      const char *dir = NULL;
      if (ny_arg_take_value(a, &i, argc, argv, &dir, err, sizeof(err))) {
        ny_setenv("NYTRIX_TEST_KEEP", dir, 1);
      }
    } else if (a[0] == '-') {
      nyt_err("ny-test", "unknown option: %s", a);
      sv_free(&patterns);
      return 2;
    } else {
      if (is_dir(a)) {
        if (!test_collect_native(a, &files, false)) {
          nyt_err("ny-test",
                  "native fixture discovery failed for directory: %s", a);
          sv_free(&patterns);
          sv_free(&files);
          return 1;
        }
      } else {
        sv_push(&files, a);
        sv_push_unique(&force_files, a);
      }
    }
  }

  if (bench_isolate) {
#ifndef __linux__
    nyt_err("ny-test", "--bench-isolate needs Linux perf counters");
    sv_free(&patterns);
    sv_free(&files);
    return 2;
#endif
    if (!test_command_available("perf") ||
        !test_command_available("objdump")) {
      nyt_err("ny-test", "--bench-isolate requires perf and objdump");
      sv_free(&patterns);
      sv_free(&files);
      return 2;
    }
    if (!test_command_available("clang")) {
      nyt_err("ny-test", "--bench-isolate requires Clang for its C reference");
      sv_free(&patterns);
      sv_free(&files);
      return 2;
    }
    ny_setenv("NYTRIX_BENCH_CC", "clang", 1);
    if (!bench_runs_explicit)
      bench_runs = 7;
    if (!bench_warmup_explicit)
      bench_warmup = 2;
    if (bench_engine && strcmp(bench_engine, "native") != 0) {
      nyt_err("ny-test", "--bench-isolate requires the native benchmark engine");
      sv_free(&patterns);
      sv_free(&files);
      return 2;
    }
    if (bench_target && strcmp(bench_target, "x86_64") != 0) {
      nyt_err("ny-test", "--bench-isolate requires the x86_64 NYR backend");
      sv_free(&patterns);
      sv_free(&files);
      return 2;
    }
    jobs = 1;
    jobs_explicit = 1;
    bench_compare_llvm = 1;
    bench_isolate_perf_runs = bench_runs;
    ny_setenv("NYTRIX_BENCH_HW_COUNTERS", "1", 1);
    ny_setenv("NYTRIX_BENCH_ISOLATE", "1", 1);
    ny_setenv("NYTRIX_BENCH_NO_ASM", "1", 1);
  }
  if (triple && *triple)
    ny_setenv("NYTRIX_HOST_TRIPLE", triple, 1);
  if (emulator && *emulator)
    ny_setenv("NYTRIX_TEST_EMULATOR", emulator, 1);
  if (phase_times)
    ny_setenv("NYTRIX_TEST_PHASE_TIMES", "1", 1);
  if (trace_ir)
    ny_setenv("NYTRIX_TEST_TRACE_IR", "1", 1);
  if (jobs > 0) {
    char jb[32];
    snprintf(jb, sizeof(jb), "%d", jobs);
    ny_setenv("NYTRIX_TEST_JOBS", jb, 1);
  }
  export_ny_full_bin_for(bin);
  export_shape_fixture_tools_for(bin);
  if (bench_mode && !bench_cache && !test_env_truthy("NYTRIX_TEST_COLD")) {
    test_setenv_default("NYTRIX_TEST_EXEC_CACHE", "1");
    test_setenv_default("NYTRIX_TEST_CACHE", "1");
  }
  if (bench_mode && !bench_skip_optional_code_metrics &&
      (bench_output_csv || bench_output_json || bench_output_md))
    ny_setenv("NYTRIX_BENCH_CODE_METRICS", "1", 1);
  configure_test_cache_defaults();

  (void)bench_cache;
  if (bench_mode) {
    if (bench_engine && strcmp(bench_engine, "all") == 0) {
      /*
       * Sweep every execution engine in one run so all timings (aot, mcjit,
       * orc, native) are visible side by side.  Each engine gets its own table
       * with the same fixtures and C baseline; wall-time columns let you spot
       * engine-specific regressions directly.
       */
      if (bench_output_csv || bench_output_json || bench_output_md) {
        /*
         * Multi-engine runs produce per-engine tables; file outputs would
         * overwrite each other, so require a single engine for those.
         */
        nyt_err("ny-test", "bench: --bench-engine all cannot write "
                           "--bench-out-* files; use one engine");
        sv_free(&patterns);
        sv_free(&files);
        return 2;
      }
      const char *engines[] = {"aot", "mcjit", "orc", "native"};
      int all_rc = 0;
      for (size_t e = 0; e < sizeof(engines) / sizeof(engines[0]); e++) {
        printf("\n");
        int engine_rc = run_benchmarks(
            bin, std_path, std_bc, NULL, bench_opt_level, bench_tier,
            engines[e], bench_target, bench_runs, bench_warmup, bench_timeout,
            bench_verbose, bench_show_ir, bench_show_asm, bench_show_passes,
            bench_profile, bench_compare_llvm, bench_compare_gcc,
            bench_correctness, NULL, NULL, NULL, bench_compile_profile,
            bench_budget_fail, jobs_explicit ? jobs : 0, &files, &patterns);
        if (engine_rc != 0)
          all_rc = engine_rc;
      }
      sv_free(&patterns);
      sv_free(&files);
      return all_rc;
    }
    int bench_rc = run_benchmarks(
        bin, std_path, std_bc, NULL, bench_opt_level, bench_tier, bench_engine,
        bench_target, bench_runs, bench_warmup, bench_timeout, bench_verbose,
        bench_show_ir, bench_show_asm, bench_show_passes, bench_profile,
        bench_compare_llvm, bench_compare_gcc, bench_correctness,
        bench_output_csv, bench_output_json, bench_output_md,
        bench_compile_profile, bench_budget_fail, jobs_explicit ? jobs : 0,
        &files, &patterns);
    sv_free(&patterns);
    sv_free(&files);
    return bench_rc;
  }

  FailureOutputCapture failure_capture = {0};
  if (failures_only && !failure_output_capture_begin(&failure_capture)) {
    nyt_err("ny-test", "could not initialize --failures-only output capture");
    sv_free(&patterns);
    sv_free(&files);
    return 2;
  }

  const char *ws = getenv("NYTRIX_TEST_WITH_STDLIB");
  if (ws && *ws && (*ws != '0') && strcmp(ws, "false") != 0)
    with_stdlib = 1;

  if (files.len == 0) {
    /*
     * The corpus is organized by concern now; collect the single root so new
     * categories are automatically covered without another path allow-list.
     */
    if (!test_collect_native("etc/labs/tests", &files, false) ||
        (with_stdlib && !test_collect_native("core", &files, false))) {
      nyt_err("ny-test",
              "native fixture discovery failed while discovering tests");
      sv_free(&patterns);
      sv_free(&files);
      return 1;
    }
    expand_multi_shape_files(&files);
  } else {
    /*
     * Explicitly selected files may also be multi-shape files.
     */
    expand_multi_shape_files(&files);
  }
  atexit(named_free);
  int discovery = named_expand(&files);
  if (discovery || list_cases || (!files.len && named_matches)) {
    sv_free(&files);
    sv_free(&patterns);
    return discovery;
  }
  if (files.len > 1)
    ny_read_sort_paths(files.items, files.len, path_lex_cmp);

  if (jobs <= 0) {
    const char *ej = getenv("NYTRIX_TEST_JOBS");
    if (ej && *ej) {
      int v = 0;
      if (ny_parse_int(ej, &v))
        jobs = v;
    }
    if (jobs <= 0)
      jobs = auto_test_jobs();
  }
  /*
   * Even explicitly requested parallelism gets clamped to what memory can
   * hold. Native codegen reached ~3.2 GiB RSS; reserve 8 GiB for the host and
   * 0.2 GiB headroom per worker. Override with NYTRIX_TEST_NO_RAM_GUARD=1.
   */
  {
    double avail = test_mem_available_gib();
    if (avail > 0.0 && !getenv("NYTRIX_TEST_NO_RAM_GUARD")) {
      int mem_jobs = (int)((avail - NY_TEST_HOST_MEMORY_RESERVE_GIB) /
                           NY_TEST_WORKER_MEMORY_GIB);
      if (mem_jobs < 1)
        mem_jobs = 1;
      if (jobs > mem_jobs) {
        printf("[test] clamping parallel jobs %d -> %d: only %.1f GiB memory "
               "available at %.1f GiB/worker (override: "
               "NYTRIX_TEST_NO_RAM_GUARD=1)\n",
               jobs, mem_jobs, avail, NY_TEST_WORKER_MEMORY_GIB);
        jobs = mem_jobs;
      }
    }
  }

  int use_cache = 1;
  const char *cache_off = getenv("NYTRIX_TEST_CACHE");
  if (cache_off && (*cache_off == '0' || strcmp(cache_off, "false") == 0))
    use_cache = 0;

  int passed = 0, failed = 0;
  size_t limit = files.len;
  if (smoke && !no_smoke && limit > 64)
    limit = 64;
  const char *native_cache = getenv("NYTRIX_TEST_NO_NATIVE_CACHE");
  const char *jit_cache = getenv("NYTRIX_JIT_CACHE");
  const char *aot_cache = getenv("NYTRIX_AOT_CACHE");
  const char *std_cache = getenv("NYTRIX_STD_CACHE");
  bool native_cache_on = !(native_cache && (*native_cache == '1' ||
                                            strcmp(native_cache, "true") == 0));
  bool jit_cache_on =
      !(jit_cache && (*jit_cache == '0' || strcmp(jit_cache, "false") == 0));
  bool aot_cache_on =
      !(aot_cache && (*aot_cache == '0' || strcmp(aot_cache, "false") == 0));
  bool std_cache_on =
      !(std_cache && (*std_cache == '0' || strcmp(std_cache, "false") == 0));
  printf("%s[mode]%s real timeout=%ds result_cache=%s native_cache=%s "
         "jit_cache=%s aot_cache=%s "
         "std_cache=%s\n",
         nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), timeout_sec,
         use_cache ? "on" : "off", native_cache_on ? "on" : "off",
         jit_cache_on ? "on" : "off", aot_cache_on ? "on" : "off",
         std_cache_on ? "on" : "off");
  print_host_line(jobs);
  {
    const char *self_check_bin = bin && *bin ? bin : "(unset)";
    const char *self_check_full = getenv("NYTRIX_NY_FULL_BIN");
    printf("%s[bin]%s launcher=%s ny-full=%s\n", nyt_clr(NYT_GRAY),
           nyt_clr(NYT_RESET), self_check_bin,
           self_check_full && *self_check_full
               ? self_check_full
               : "(no sibling ny-full; PATH fallback)");
  }
  const char *pj = getenv("NYTRIX_TEST_PROFILE_JSON");
  const char *td = getenv("NYTRIX_TEST_TRACE_DIR");
  if (pj && *pj)
    printf("%s[trace]%s profile_json=%s\n", nyt_clr(NYT_GRAY),
           nyt_clr(NYT_RESET), pj);
  if (td && *td)
    printf("%s[trace]%s trace_dir=%s\n", nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET),
           td);

  StrVec benchmark = {0}, runtime = {0}, native = {0}, interop = {0},
         repl = {0}, probe = {0}, error_tests = {0}, std = {0};
  size_t skipped_system_stdlib = 0;
  size_t skipped_native_host = 0;
  size_t skipped_native_platform = 0;
  size_t skipped_ci = 0;
  size_t skipped_web_browser = 0;
  size_t skipped_helper_sources = 0;
  size_t skipped_optional_win64 = 0;
  size_t skipped_missing_tools = 0;
  char first_missing_tool[64] = {0};
  char *missing_tool = NULL;
  size_t skipped_optional_core_bc_checker = 0;
  size_t skipped_loopback = 0;
  size_t skipped_audio = 0;
  /*
   * `ci skip` marks hosted-device/GUI probes, not CPU coverage.  Keep them
   * out of the default suite even when a local DISPLAY is present; callers
   * that intentionally provide the required device can opt in explicitly.
   */
  const int include_ci_probes = test_env_truthy("NYTRIX_TEST_INCLUDE_CI");
  const int skip_system_stdlib =
      test_env_truthy("NYTRIX_TEST_SKIP_SYSTEM_STDLIB");
  const int services = test_host_services();
  const int loopback_bind_available = services & 1;
  const int audio_service_available = services & 2;
  SuiteStats sb = {0}, sr = {0}, sn = {0}, si = {0}, srepl = {0}, sp = {0},
             se = {0}, ss = {0};
  char cache_path[PATH_MAX];
  nyt_path_join(cache_path, sizeof(cache_path), nyt_default_cache_root_dir(),
                "test-results.tsv");
  /*
   * Result-cache bypasses (notably --cold) must still use prior durations as
   * scheduling hints. Cache hits remain gated by use_cache; loading estimates
   * does not skip or weaken any fixture execution.
   */
  test_config = test_configuration(timeout_sec, triple, emulator);
  cache_load(&cache, cache_path);
  int *routes = test_route_batch(&files, limit);
  StrVec *const destinations[] = {
      [TEST_DOMAIN_REPL] = &repl, [TEST_DOMAIN_BENCHMARK] = &benchmark,
      [TEST_DOMAIN_ERROR] = &error_tests, [TEST_DOMAIN_RUNTIME] = &runtime,
      [TEST_DOMAIN_INTEROP] = &interop, [TEST_DOMAIN_PROBE] = &probe,
      [TEST_DOMAIN_NATIVE] = &native, [TEST_DOMAIN_STDLIB] = &std};
  for (size_t i = 0; i < limit; i++) {
    const char *p = files.items[i];
    /*
     * Browser fixtures belong to the dedicated web-test runner. Honour other
     * ci skip/optional probes only when explicitly requested; these require a
     * hosted display or device. Unmarked CPU-only probes remain in this suite.
     * These are inputs to dedicated checks or require generated benchmark
     * data; they are not standalone probes for the default suite.
     */
    if (!loopback_bind_available &&
        (test_path_eq(p, "etc/labs/tests/lang/modules/http-server-request-reading.nshape") ||
         test_path_eq(p, "etc/labs/tests/code/probes/os/lan-game.ny") ||
         test_path_eq(p, "etc/labs/tests/code/probes/os/remote-socket.nshape"))) {
      skipped_loopback++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if (!audio_service_available &&
               (test_path_eq(p, "etc/labs/tests/code/probes/os/platform-audio-unavailable.ny") ||
                test_path_eq(p, "etc/labs/tests/code/probes/os/platform-audio-playback.ny"))) {
      skipped_audio++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if (test_path_eq(p, "etc/labs/tests/lang/comptime/reflection/"
                         "semantic-effect-artifact.ny") ||
               test_path_eq(p, "etc/labs/tests/code/formats/coff64/"
                         "aggregate-call-probe.ny") ||
               /*
                * Launched with file/ready paths by wayland-file-drop.nshape.
                */
               test_path_eq(p, "etc/labs/tests/code/probes/ui/"
                         "wayland-file-drop-source.ny") ||
               /*
                * Invoked with compiler/crash paths by editor probe fixtures.
                */
               test_path_eq(p, "etc/labs/tests/code/probes/ui/support/"
                         "crash-symbolize.ny") ||
               test_path_eq(p, "etc/labs/tests/code/probes/ui/support/"
                         "editor-probe-run.ny") ||
               /*
                * Manual benchmarks and fixture generators require explicit
                * inputs or overwrite checked-in/generated artifacts.
                */
               test_path_eq(p, "etc/labs/tests/code/probes/compiler/"
                         "native-z3off-performance.ny") ||
               test_path_eq(p, "etc/labs/tests/code/probes/numeric/"
                         "qfbv-z3-differential.ny") ||
               test_path_eq(p, "etc/labs/tests/code/probes/runtime/"
                         "webp-bench-pillow.ny") ||
               test_path_eq(p, "etc/labs/tests/code/probes/runtime/"
                         "webp-vp8-pillow-fixtures.ny") ||
               test_path_eq(p, "etc/labs/tests/code/probes/runtime/"
                         "webp-vp8-pillow.ny") ||
               /*
                * Manual glTF gallery tools; they need a model manifest.
                */
               test_path_in(p, "code/probes/ui/visual/")) {
      skipped_helper_sources++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if ((missing_tool = test_missing_required_tool(p)) != NULL) {
      if (skipped_missing_tools++ == 0)
        snprintf(first_missing_tool, sizeof(first_missing_tool), "%s",
                 missing_tool);
      free(missing_tool);
      missing_tool = NULL;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if (test_path_eq(p, "etc/labs/tests/code/formats/coff64/"
                         "win64-aggregate-runtime.nshape") &&
               (!getenv("NYTRIX_TEST_WIN64_CC") ||
                !*getenv("NYTRIX_TEST_WIN64_CC") ||
                !getenv("NYTRIX_TEST_WIN64_RUNNER") ||
                !*getenv("NYTRIX_TEST_WIN64_RUNNER"))) {
      /*
       * CMake registers this fixture only when both tools are available.
       */
      skipped_optional_win64++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if (test_path_eq(p, "etc/labs/tests/code/probes/cache/"
                         "core-bc-cache-selector.nshape") &&
               (!getenv("NYTRIX_TEST_CORE_BC_CHECKER") ||
                !*getenv("NYTRIX_TEST_CORE_BC_CHECKER"))) {
      /*
       * CMake registers this fixture only when it builds the checker tool.
       */
      skipped_optional_core_bc_checker++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if (test_path_eq(p, "etc/labs/tests/code/probes/cache/"
                         "native-image-cache.nshape") &&
               (!getenv("NYTRIX_TEST_HOST_CC") ||
                !*getenv("NYTRIX_TEST_HOST_CC"))) {
      /*
       * CMake registers this fixture with its cache environment and host C
       * compiler; the plain fixture runner has neither.
       */
      skipped_optional_core_bc_checker++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if (test_path_in(p, "lang/interop/ny/web/")) {
      skipped_web_browser++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if ((shape_skips_ci(p) && !include_ci_probes) ||
               shape_skips_headless(p)) {
      skipped_ci++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if (test_is_unsupported_native_platform(p)) {
      skipped_native_platform++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else if (test_is_unsupported_native_host(p)) {
      skipped_native_host++;
      timings_push(&timings, p, 0, "Skipped", "skip");
    } else {
      /*
       * A wrong but in-range result could send a test to a different runner.
       */
      TestDomain expected = test_fixture_route(p);
      TestDomain route = routes && routes[i] == (int)expected
                             ? (TestDomain)routes[i] : expected;
      if (route == TEST_DOMAIN_STDLIB && skip_system_stdlib &&
          test_is_optional_system_stdlib(p)) {
        skipped_system_stdlib++;
        timings_push(&timings, p, 0, "Skipped", "skip");
      } else {
        sv_push(destinations[route], p);
      }
    }
  }

  free(routes);
  if (skipped_system_stdlib > 0)
    printf("%s[note]%s skipped %zu optional system stdlib modules "
           "(UI/audio/clipboard)\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_system_stdlib);
  if (skipped_native_host > 0)
    printf("%s[note]%s skipped %zu native execution fixtures for a different "
           "host architecture\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_native_host);
  if (skipped_native_platform > 0)
    printf("%s[note]%s skipped %zu native fixtures requiring another host "
           "object/runtime format\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_native_platform);
  if (skipped_ci > 0)
    printf("%s[note]%s skipped %zu nshape fixtures marked ci skip/optional "
           "(set NYTRIX_TEST_INCLUDE_CI=1 to run them)\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_ci);
  if (skipped_web_browser > 0)
    printf("%s[note]%s skipped %zu browser-only fixtures under "
           "etc/labs/tests/lang/interop/ny/web (run via ./make web-test)\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_web_browser);
  if (skipped_helper_sources > 0)
    printf("%s[note]%s skipped %zu standalone probe/helper sources\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_helper_sources);
  if (skipped_missing_tools > 0)
    printf("%s[note]%s skipped %zu fixtures whose required host tools are "
           "not installed (first missing: %s)\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_missing_tools,
           first_missing_tool);
  if (skipped_optional_win64 > 0)
    printf("%s[note]%s skipped %zu Win64 runtime fixtures without the optional "
           "cross compiler and runner\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_optional_win64);
  if (skipped_optional_core_bc_checker > 0)
    printf("%s[note]%s skipped %zu cache fixtures that CMake registers with "
           "their own tools and environment\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET),
           skipped_optional_core_bc_checker);
  if (skipped_loopback > 0)
    printf("%s[note]%s skipped %zu loopback fixtures because this host denies "
           "binding a local socket\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_loopback);
  if (skipped_audio > 0)
    printf("%s[note]%s skipped %zu host audio fixtures because no usable audio "
           "device or PulseAudio/PipeWire socket is available\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET), skipped_audio);

  StrVec selected_all = {0};
  for (size_t i = 0; i < benchmark.len; i++)
    sv_push(&selected_all, benchmark.items[i]);
  for (size_t i = 0; i < runtime.len; i++)
    sv_push(&selected_all, runtime.items[i]);
  for (size_t i = 0; i < native.len; i++)
    sv_push(&selected_all, native.items[i]);
  for (size_t i = 0; i < interop.len; i++)
    sv_push(&selected_all, interop.items[i]);
  for (size_t i = 0; i < probe.len; i++)
    sv_push(&selected_all, probe.items[i]);
  if (with_stdlib) {
    for (size_t i = 0; i < std.len; i++)
      sv_push(&selected_all, std.items[i]);
  }
  if (selected_all.len > 1)
    ny_read_sort_paths(selected_all.items, selected_all.len, path_lex_cmp);

  if (jobs > 1 && !fail_fast) {
    if (selected_all.len > 0)
      run_suite("Tests", &selected_all, bin, std_path, std_bc, &patterns, jobs,
                timeout_sec, &passed, &failed, fail_fast, 0, NULL, &sb, &sr,
                &sn, &si, &sp, &ss, &cache, use_cache, &timings, &failed_paths,
                cache_path);
  } else {
    StrVec grouped_tests[5] = {{0}};
    const char *group_names[] = {"Tests · core", "Tests · lang", "Tests · code",
                                 "Tests · bench", "Tests · other"};
    for (size_t i = 0; i < selected_all.len; i++) {
      const char *path = selected_all.items[i];
      size_t group = 4;
      if (test_path_is_benchmark(path))
        group = 3;
      else if (strncmp(path, "core/", 5) == 0 || test_path_in(path, "core/"))
        group = 0;
      else if (test_path_in(path, "lang/"))
        group = 1;
      else if (test_path_in(path, "code/"))
        group = 2;
      sv_push(&grouped_tests[group], path);
    }
    for (size_t i = 0; i < sizeof(grouped_tests) / sizeof(grouped_tests[0]);
         i++) {
      if (grouped_tests[i].len > 0 && (!fail_fast || !failed))
        run_suite(group_names[i], &grouped_tests[i], bin, std_path, std_bc,
                  &patterns, jobs, timeout_sec, &passed, &failed, fail_fast, 0,
                  NULL, &sb, &sr, &sn, &si, &sp, &ss, &cache, use_cache,
                  &timings, &failed_paths, cache_path);
      sv_free(&grouped_tests[i]);
    }
  }
  sv_free(&selected_all);
  if (!fail_fast || !failed)
    run_repl_suite(&repl, bin, std_path, std_bc, &patterns, jobs, timeout_sec,
                   &passed, &failed, &srepl, &timings, &failed_paths,
                   fail_fast);
  if (!fail_fast || !failed)
    run_error_suite(&error_tests, bin, std_path, std_bc, &patterns, jobs,
                    timeout_sec, &passed, &failed, &se, &cache, use_cache,
                    &timings, &failed_paths, fail_fast, cache_path);

  if (!with_stdlib && (files.len == 0 || std.len == 0))
    printf("%s[note]%s stdlib sweep disabled (use --with-stdlib or "
           "NYTRIX_TEST_WITH_STDLIB=1)\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET));

  /*
   * Always persist at the end: a cold run does not *read* cached verdicts,
   * but the rows it records are real executions, and their durations drive
   * scheduling and the budgeted `./make check` selection.
   */
  cache_save(&cache, cache_path);

  if (pj && *pj) {
    const SuiteStats suites[] = {sb, sr, sn, si, srepl, sp, se, ss};
    char *profile = timing_profile_worker(suites, &timings);
    FILE *f = fopen(pj, "wb");
    if (f) {
      if (profile)
        fprintf(f, "%s\n", profile);
      else
        timing_profile_write(f, suites, &timings);
      fclose(f);
    }
    free(profile);
  }

  printf("[inputs] affected=%zu cached=%zu skipped=%zu\n", test_affected,
         changed_only ? 0 : test_hits, changed_only ? test_hits : 0);
  sv_free(&force_files);
  ny_strbuf_free(&current_graph);
  print_section("Timing Summary");
  int compact_timing = ny_ui_width() < 88;
  if (!compact_timing)
    printf("%sSuite      Tests  Pass    Total     Avg      Max%s\n",
           nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET));
  print_timing_suite_row("Benchmark", &sb, compact_timing);
  print_timing_suite_row("Runtime", &sr, compact_timing);
  print_timing_suite_row("Native", &sn, compact_timing);
  print_timing_suite_row("Interop", &si, compact_timing);
  print_timing_suite_row("Repl", &srepl, compact_timing);
  print_timing_suite_row("Probe", &sp, compact_timing);
  print_timing_suite_row("Error", &se, compact_timing);
  print_timing_suite_row("Std", &ss, compact_timing);

  const int empty_filtered_run = patterns.len > 0 && passed + failed == 0;
  if (empty_filtered_run)
    fprintf(stderr, "No test fixtures matched the supplied filter.\n");

  if (timings.len > 0) {
    if (!timing_worker_order(&timings))
      qsort(timings.items, timings.len, sizeof(TimingRow), timing_row_cmp_desc);
    size_t slow_count = 0;
    for (size_t i = 0; i < timings.len; i++) {
      const TimingRow *row = &timings.items[i];
      if (!row->status || strcmp(row->status, "skip") != 0) {
        slow_count++;
        if (slow_count == 1)
          printf("%s%s Slowest fixtures:%s\n", nyt_clr(NYT_GRAY),
                 ny_ui_icon("clock"), nyt_clr(NYT_RESET));
      }
    }
    if (slow_count > 8)
      slow_count = 8;
    size_t shown = 0;
    for (size_t i = 0; i < timings.len && shown < slow_count; i++) {
      const TimingRow *row = &timings.items[i];
      if (row->status && strcmp(row->status, "skip") == 0)
        continue;
      char t_row[32];
      format_duration_ms(t_row, sizeof(t_row), row->ms);
      printf("  %zu. %8s  %s [%s, %s]\n", ++shown, t_row,
             disp_path(row->path), row->suite ? row->suite : "Suite",
             row->status ? row->status : "pass");
    }
  }

  nyt_rule(stdout);
#if defined(__APPLE__) || defined(__linux__)
  {
    /*
     * Surface the memory the suite actually used: ru_maxrss of reaped
     * children is the peak resident set any single fixture (and its
     * compile children) reached.
     */
    struct rusage ru;
    if (getrusage(RUSAGE_CHILDREN, &ru) == 0 && ru.ru_maxrss > 0) {
#ifdef __APPLE__
      const double bytes_per_unit = 1.0;
#else
      const double bytes_per_unit = 1024.0;
#endif
      printf("Peak fixture RSS: %.1f MiB\n",
             (double)ru.ru_maxrss * bytes_per_unit / (1024.0 * 1024.0));
    }
  }
#endif
  {
    char t_suite[32];
    format_duration_ms(t_suite, sizeof(t_suite),
                       (long)(now_ms() - suite_started_ms));
    printf("%s%d total%s %s· %d passed%s · %s%d failed%s · %s\n",
           nyt_clr(NYT_BOLD), passed + failed, nyt_clr(NYT_RESET),
           nyt_clr(NYT_GRAY), passed, nyt_clr(NYT_RESET),
           failed ? nyt_clr(NYT_RED) : nyt_clr(NYT_GRAY), failed,
           nyt_clr(NYT_RESET), t_suite);
  }
  if (failed)
    debug_replay_failed_tests(&failed_paths, bin, std_path, std_bc,
                              timeout_sec);
  sv_free(&benchmark);
  sv_free(&runtime);
  sv_free(&native);
  sv_free(&interop);
  sv_free(&repl);
  sv_free(&probe);
  sv_free(&error_tests);
  sv_free(&std);
  timings_free(&timings);
  cache_free(&cache);
  sv_free(&patterns);
  sv_free(&failed_paths);
  sv_free(&files);
  if (failures_only)
    failure_output_capture_end(&failure_capture);

  return (failed || empty_filtered_run) ? 1 : 0;
}

/*
 * Benchmark Comparison infrastructure
 *
 * `ny-test --bench [PATTERN ...]` times Ny's `-time` execution phase and the
 * generated wrapper around each host-C `main`, after checking route checksums.
 * Shapes without a C block report Ny timing only.
 *
 * Paths resolve dynamically: the bench directory comes from
 * `NYTRIX_SHARE_ROOT`/`NYTRIX_ROOT` when set and that subtree contains benches,
 * otherwise it is taken relative to the process CWD (the repository root).  No
 * absolute install prefix is assumed, so the tool also works when installed
 * system-wide (e.g. under /opt/nytrix).
 */

/*
 * Per-benchmark result row.
 */
typedef struct {
  char name[128];
  char path[PATH_MAX];
  char ny_argv[4096];
  char ny_stats_argv[4096];
  double wall_ms;
  double ny_ms;
  double ny_compile_ms;
  double ny_link_ms;
  double ny_jit_compile_ms;
  double ny_jit_run_ms;
  double ny_opt_ms;
  double ny_total_ms;
  size_t ny_code_bytes;
  int ny_code_bytes_seen;
  size_t ny_specialization_code_bytes;
  size_t ny_specialization_code_functions;
  size_t ny_specialization_max_function_bytes;
  int ny_specialization_metrics_seen;
  size_t ny_peak_compiler_rss_kb;
  int ny_peak_compiler_rss_seen;
  size_t ny_runtime_calls;
  size_t ny_dynamic_ops;
  size_t ny_tag_checks;
  size_t ny_box_unbox;
  size_t ny_heap_allocations;
  size_t ny_bounds_checks;
  size_t ny_direct_calls;
  size_t ny_indirect_calls;
  size_t ny_unknown_effects;
  size_t ny_alias_unresolved;
  size_t ny_vector_attempted;
  size_t ny_vector_rejected;
  size_t ny_vectorized;
  size_t ny_spills;
  size_t ny_program_spills;
  size_t ny_core_spills;
  size_t ny_program_reloads;
  size_t ny_core_reloads;
  size_t ny_reloads;
  int ny_static_metrics_seen;
  uint64_t ny_hw_cycles;
  uint64_t ny_hw_instructions;
  uint64_t ny_hw_branches;
  uint64_t ny_hw_branch_misses;
  uint64_t ny_hw_cache_misses;
  uint64_t ny_hw_l1_dcache_load_misses;
  int ny_hw_counters_seen;
  uint64_t llvm_hw_cycles;
  uint64_t llvm_hw_instructions;
  uint64_t llvm_hw_branches;
  uint64_t llvm_hw_branch_misses;
  uint64_t llvm_hw_cache_misses;
  uint64_t llvm_hw_l1_dcache_load_misses;
  int llvm_hw_counters_seen;
  uint64_t c_hw_cycles;
  uint64_t c_hw_instructions;
  uint64_t c_hw_branches;
  uint64_t c_hw_branch_misses;
  uint64_t c_hw_l1_dcache_load_misses;
  int c_hw_counters_seen;
  size_t ny_runtime_alloc_count;
  size_t ny_runtime_realloc_count;
  int ny_runtime_counters_seen;
  double c_ms;
  double c_compile_ms;
  double gcc_ms;
  double gcc_compile_ms;
  int gcc_available;
  char gcc_note[192];
  int gcc_runs, gcc_rc, gcc_failures;
  int gcc_fixture_timer, gcc_timer_fallback, gcc_unstable;
  double gcc_total_ms, gcc_min, gcc_max, gcc_p95;
  double gcc_dispersion_pct, gcc_noise_pct;
  char gcc_checksum[128];
  double nyc_ms;
  double nyc_compile_ms;
  int nyc_available;
  char nyc_note[192];
  int nyc_runs, nyc_rc, nyc_failures;
  int nyc_fixture_timer, nyc_timer_fallback, nyc_unstable;
  double nyc_total_ms, nyc_min, nyc_max, nyc_p95;
  double nyc_dispersion_pct, nyc_noise_pct;
  char nyc_checksum[128];
  double c_total_ms;
  double llvm_ms;
  double llvm_compile_ms;
  double llvm_opt_ms;
  double llvm_jit_compile_ms;
  double llvm_total_ms;
  int ny_runs;
  int c_runs;
  int llvm_runs;
  int ny_timer_fallback;
  int llvm_timer_fallback;
  int ny_fixture_timer;
  int llvm_fixture_timer;
  int ny_wrapper_timer;
  int llvm_wrapper_timer;
  int c_fixture_timer;
  int ny_rc;
  int c_rc;
  int llvm_rc;
  int ny_failures;
  int c_failures;
  int llvm_failures;
  int checksum_ok;
  char checksum[128];
  char ny_checksum[128];
  char llvm_checksum[128];
  char c_checksum[128];
  char backend[32];
  char engine[32];
  char cache[24];
  double ny_min, ny_max, c_min, c_max, llvm_min, llvm_max;
  double ny_p95, c_p95, llvm_p95;
  double ny_dispersion_pct, c_dispersion_pct, llvm_dispersion_pct;
  double ny_noise_pct, c_noise_pct, llvm_noise_pct;
  int ny_unstable, c_unstable, llvm_unstable;
  double native_c_budget, native_llvm_budget;
  int native_llvm_confirmation_seen;
  double native_llvm_confirmation_ratio;
  int native_llvm_confirmation_passed;
  int native_c_confirmation_seen;
  double native_c_confirmation_ratio;
  int native_c_confirmation_passed;
  int serial_rerun; /* timings come from the serial re-run pass */
  double compile_ms_budget;
  size_t code_bytes_budget;
  size_t specialization_code_bytes_budget;
  size_t specialization_function_bytes_budget;
  size_t compiler_rss_budget_kb;
  size_t heap_allocations_budget;
  size_t runtime_calls_budget;
  size_t bounds_checks_budget;
  size_t indirect_calls_budget;
  size_t unknown_effects_budget;
  size_t alias_unresolved_budget;
  size_t spills_budget;
  size_t reloads_budget;
  unsigned static_budget_mask;
  int budget_failed;
} BenchRow;

typedef struct {
  BenchRow *items;
  size_t len;
  size_t cap;
} BenchTable;

/*
 * Keep verbose benchmark artifacts useful in Markdown without allowing one
 * generated function or pass dump to dominate the entire report.
 * Paths under the repository root print as `./...`; the absolute prefix
 * repeated on every row is noise. NYTRIX_ROOT, else the working directory.
 */
static const char *bench_report_root(size_t *len) {
  static char root[PATH_MAX];
  static size_t root_len = SIZE_MAX;
  if (root_len == SIZE_MAX) {
    const char *env = getenv("NYTRIX_ROOT");
    root_len = 0;
    if (env && *env && strlen(env) < sizeof(root)) snprintf(root, sizeof(root), "%s", env);
    else if (!getcwd(root, sizeof(root))) root[0] = 0;
    root_len = strlen(root);
    while (root_len > 1 && root[root_len - 1] == '/') root[--root_len] = 0;
  }
  *len = root_len;
  return root;
}

static void bench_report_block_n(FILE *report, const char *heading,
                                 const char *fence, const char *text, size_t len);

static void bench_report_block_n_cap(FILE *report, const char *heading,
                                     const char *fence, const char *text,
                                     size_t len, size_t cap) {
  if (!report || !heading || !fence)
    return;
  if (!text) {
    fprintf(report, "\n**%s:** unavailable.\n", heading);
    return;
  }
  if (cap < len) {
    char trimmed[160];
    snprintf(trimmed, sizeof(trimmed), "%s (%zu of %zu B, truncated)", heading,
             cap, len);
    bench_report_block_n(report, trimmed, fence, text, cap);
    fprintf(report, "\n**%s:** truncated at %zu of %zu bytes.\n", heading, cap,
            len);
    return;
  }
  size_t ticks = 3, run = 0;
  for (size_t i = 0; i < len; ++i) {
    if (text[i] == '`') {
      if (++run >= ticks) ticks = run + 1;
    } else run = 0;
  }
  fputs("\n<details><summary>", report);
  for (const char *h = heading; *h; ++h) {
    if (*h == '&') fputs("&amp;", report);
    else if (*h == '<') fputs("&lt;", report);
    else if (*h == '>') fputs("&gt;", report);
    else if (*h == '\n' || *h == '\r') fputc(' ', report);
    else fputc(*h, report);
  }
  fprintf(report, " (%zu B)</summary>\n\n", len);
  for (size_t i = 0; i < ticks; ++i) fputc('`', report);
  fprintf(report, "%s\n", fence);
  /*
   * Preserve all printable text without allowing terminal control sequences
   * or embedded Markdown fences to alter the report structure.
   */
  size_t start = 0, root_len = 0;
  const char *root = bench_report_root(&root_len);
  for (size_t i = 0; i < len; ++i) {
    unsigned char ch = (unsigned char)text[i];
    if (root_len > 1 && i + root_len < len && text[i + root_len] == '/' &&
        !memcmp(text + i, root, root_len)) {
      if (i > start) fwrite(text + start, 1, i - start, report);
      fputc('.', report);
      i += root_len - 1;
      start = i + 1;
      continue;
    }
    if ((ch < 0x20 && ch != '\n' && ch != '\r' && ch != '\t') || ch == 0x7f) {
      if (i > start) fwrite(text + start, 1, i - start, report);
      fprintf(report, "\\x%02x", (unsigned)ch);
      start = i + 1;
    }
  }
  if (len > start) fwrite(text + start, 1, len - start, report);
  if (!len || text[len - 1] != '\n') fputc('\n', report);
  for (size_t i = 0; i < ticks; ++i) fputc('`', report);
  fputs("\n\n</details>\n", report);
}

static void bench_report_block_n(FILE *report, const char *heading,
                                 const char *fence, const char *text, size_t len) {
  bench_report_block_n_cap(report, heading, fence, text, len, len);
}

static void bench_report_block(FILE *report, const char *heading,
                               const char *fence, const char *text) {
  bench_report_block_n(report, heading, fence, text, text ? strlen(text) : 0);
}

static void bench_rows_push(BenchTable *t, const BenchRow *r) {
  if (!t)
    return;
  if (t->len == t->cap) {
    size_t nc = t->cap ? t->cap * 2 : 32;
    BenchRow *p = (BenchRow *)realloc(t->items, nc * sizeof(*p));
    if (!p)
      return;
    t->items = p;
    t->cap = nc;
  }
  t->items[t->len++] = *r;
}

static void bench_rows_free(BenchTable *t) {
  free(t->items);
  t->items = NULL;
  t->len = 0;
  t->cap = 0;
}

/*
 * Locate the bench fixture directory without baking in an install prefix.
 */
static const char *bench_dir_root(void) {
  static char root[PATH_MAX];
  const char *envs[] = {getenv("NYTRIX_SHARE_ROOT"), getenv("NYTRIX_ROOT")};
  for (size_t i = 0; i < sizeof(envs) / sizeof(envs[0]); i++) {
    const char *e = envs[i];
    if (!e || !*e)
      continue;
    char probe[PATH_MAX];
    snprintf(probe, sizeof(probe), "%s/etc/labs/tests/bench", e);
    if (is_dir(probe)) {
      nyt_path_copy(root, sizeof(root), e);
      return root;
    }
  }
  if (is_dir("etc/labs/tests/bench")) {
    if (getcwd(root, sizeof(root)))
      return root;
    return ".";
  }
  return NULL;
}

/*
 * A self-reported sample larger than this is usually a tagged/raw clock
 * mismatch (elapsed ≈ machine uptime), not a plausible micro-kernel time.
 */
#define BENCH_SAMPLE_MAX_MS (60.0 * 1000.0)

static const char *bench_elapsed_marker(const char *out, const char *label) {
  size_t len = strlen(label);
  const char *p = out;
  while ((p = strstr(p, label)) != NULL) {
    if (p == out || p[-1] == '\n' || p[-1] == '\r')
      return p;
    p += len;
  }
  return NULL;
}

static double bench_elapsed_token_value(const char *token, size_t len,
                                        int is_ns) {
  double v = 0.0;
  for (size_t i = 0; i < len; ++i)
    v = v * 10.0 + (double)(token[i] - '0');
  v = is_ns ? v / 1e6 : v;
  if (v > BENCH_SAMPLE_MAX_MS)
    return -1.0;
  return v;
}

static int bench_elapsed_parts(const char *out, const char **token,
                               size_t *token_len, int *is_ns) {
  if (!out)
    return 0;
  const char *ns = bench_elapsed_marker(out, "bench_elapsed_ns=");
  if (!ns)
    ns = bench_elapsed_marker(out, "elapsed_ns=");
  const char *ms = bench_elapsed_marker(out, "elapsed_ms=");
  /*
   * The wrapper includes printing and teardown; use it only when the
   * fixture does not provide a measurement of its own timed interval.
   */
  if (!ns && !ms)
    ns = bench_elapsed_marker(out, "bench_process_elapsed_ns=");
  const char *k = ns ? ns : (ms ? ms : NULL);
  if (!k)
    return 0;
  k = strchr(k, '=');
  if (!k)
    return 0;
  k++;
  while (*k && isspace((unsigned char)*k))
    k++;
  if (!*k || !isdigit((unsigned char)*k))
    return 0;
  const char *start = k;
  while (*k && isdigit((unsigned char)*k))
    k++;
  *token = start;
  *token_len = (size_t)(k - start);
  *is_ns = ns != NULL;
  return 1;
}

static double bench_parse_elapsed_c(const char *out) {
  const char *token = NULL;
  size_t token_len = 0;
  int is_ns = 0;
  if (!bench_elapsed_parts(out, &token, &token_len, &is_ns))
    return -1.0;
  return bench_elapsed_token_value(token, token_len, is_ns);
}

static double bench_parse_elapsed(const char *out) {
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker && out) {
    const char *token = NULL;
    size_t token_len = 0;
    int is_ns = 0;
    int parts = bench_elapsed_parts(out, &token, &token_len, &is_ns);
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written =
          parts
              ? fprintf(reference, "1\n%s\n%.*s\n", is_ns ? "ns" : "ms",
                        (int)token_len, token) > 0
              : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, out))
        validated = ny_read_verified(batch, "bench-elapsed", reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        if (validated[0] == '0' && validated[1] == '\0') {
          free(validated);
          return -1.0;
        }
        const char *mode = validated + 2;
        const char *nl = strchr(mode, '\n');
        if (validated[0] == '1' && validated[1] == '\n' && nl) {
          int parsed_ns = (nl - mode == 2 && mode[0] == 'n');
          double v =
              bench_elapsed_token_value(nl + 1, strlen(nl + 1), parsed_ns);
          free(validated);
          return v;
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
  return bench_parse_elapsed_c(out);
}
/*
 * Copy a line-oriented result marker such as `checksum=...` without
 * interpreting its payload.  Checksums are intentionally compared as text:
 * fixtures choose their own scalar/string representation.
 */
static int bench_parse_marker_c(const char *out, const char *label, char *dst,
                                size_t cap) {
  if (!out || !label || !dst || cap == 0)
    return 0;
  const char *p = out;
  size_t label_len = strlen(label);
  while ((p = strstr(p, label)) != NULL) {
    /*
     * Compiler diagnostics echo source lines, so a fixture line such as
     * print("checksum=", x) reaches this buffer as excerpt text.  A marker
     * inside a string literal (the preceding character is a quote) is source
     * text, never program output; skip it and keep scanning.
     */
    if (p > out && p[-1] == '"') {
      p += label_len;
      continue;
    }
    break;
  }
  if (!p)
    return 0;
  p += label_len;
  /*
   * Multi-argument prints join fields with a separator (`checksum= 12`), so
   * allow one separator's worth of whitespace between the label and the
   * payload.  The payload itself keeps interior spacing intact, and the
   * trailing trim preserves the existing end-of-line contract.
   */
  while (*p && isspace((unsigned char)*p) && *p != '\n' && *p != '\r')
    p++;
  const char *end = p;
  while (*end && *end != '\n' && *end != '\r')
    end++;
  while (end > p && isspace((unsigned char)end[-1]))
    end--;
  size_t len = (size_t)(end - p);
  if (len == 0 || len >= cap)
    return 0;
  memmove(dst, p, len);
  dst[len] = '\0';
  return 1;
}

static int bench_parse_marker(const char *out, const char *label, char *dst,
                              size_t cap) {
  if (!out || !label || !dst || cap == 0)
    return 0;
  char *tmp = (char *)malloc(cap);
  if (!tmp)
    return 0;
  int ok = bench_parse_marker_c(out, label, tmp, cap);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      char cap_s[32];
      snprintf(cap_s, sizeof(cap_s), "%zu", cap);
      int written = ok ? fprintf(reference, "1\n%s\n", tmp) > 0
                       : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, out) &&
          ny_read_field(batch, label) && ny_read_field(batch, cap_s))
        validated = ny_read_verified(batch, "bench-marker", reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        if (validated[0] == '1' && validated[1] == '\n') {
          size_t n = strlen(validated + 2);
          if (n < cap) {
            memcpy(tmp, validated + 2, n + 1);
            ok = 1;
          } else {
            ok = 0;
          }
        } else if (validated[0] == '0' && validated[1] == '\0') {
          ok = 0;
        }
        free(validated);
        if (ok)
          memcpy(dst, tmp, strlen(tmp) + 1);
        free(tmp);
        return ok;
      }
    } else {
      if (reference)
        fclose(reference);
      if (batch)
        fclose(batch);
    }
  }
#endif
  if (ok)
    memcpy(dst, tmp, strlen(tmp) + 1);
  free(tmp);
  return ok;
}

static const char *bench_cache_state(void) {
  const char *result = getenv("NYTRIX_TEST_CACHE");
  const char *native = getenv("NYTRIX_TEST_NO_NATIVE_CACHE");
  const char *jit = getenv("NYTRIX_JIT_CACHE");
  const char *aot = getenv("NYTRIX_AOT_CACHE");
  if (result && (*result == '0' || strcmp(result, "false") == 0))
    return "cold";
  if ((native && (*native == '1' || strcmp(native, "true") == 0)) ||
      (jit && (*jit == '0' || strcmp(jit, "false") == 0)) ||
      (aot && (*aot == '0' || strcmp(aot, "false") == 0)))
    return "warm-no-exec";
  return "warm";
}

/*
 * Parse a compiler timing line such as `Optimization: 0.0123s`.
 */
static int bench_phase_parts(const char *out, const char *label,
                             const char **token, size_t *token_len,
                             double *value) {
  if (!out || !label)
    return 0;
  const char *p = strstr(out, label);
  if (!p)
    return 0;
  p += strlen(label);
  while (*p && isspace((unsigned char)*p))
    p++;
  char *end = NULL;
  double seconds = strtod(p, &end);
  if (end == p || seconds < 0.0)
    return 0;
  const char *num_end = end;
  while (*end && isspace((unsigned char)*end))
    end++;
  if (*end != 's')
    return 0;
  *token = p;
  *token_len = (size_t)(num_end - p);
  *value = seconds * 1000.0;
  return 1;
}

static double bench_parse_phase_ms_c(const char *out, const char *label) {
  const char *token = NULL;
  size_t token_len = 0;
  double value = 0.0;
  return bench_phase_parts(out, label, &token, &token_len, &value) ? value
                                                                   : -1.0;
}

static double bench_parse_phase_ms(const char *out, const char *label) {
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker && out && label) {
    const char *token = NULL;
    size_t token_len = 0;
    double value = 0.0;
    int parts = bench_phase_parts(out, label, &token, &token_len, &value);
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written =
          parts ? fprintf(reference, "1\n%.*s\n", (int)token_len, token) > 0
                : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, out) && ny_read_field(batch, label))
        validated = ny_read_verified(batch, "bench-phase-ms", reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        if (validated[0] == '0' && validated[1] == '\0') {
          free(validated);
          return -1.0;
        }
        if (validated[0] == '1' && validated[1] == '\n') {
          char *end = NULL;
          double seconds = strtod(validated + 2, &end);
          if (end != validated + 2) {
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
  return bench_parse_phase_ms_c(out, label);
}

static double bench_median(double *xs, int n) {
  if (n <= 0)
    return -1.0;
  for (int i = 0; i < n - 1; i++)
    for (int j = i + 1; j < n; j++)
      if (xs[j] < xs[i]) {
        double t = xs[i];
        xs[i] = xs[j];
        xs[j] = t;
      }
  if (n % 2)
    return xs[n / 2];
  return (xs[n / 2 - 1] + xs[n / 2]) / 2.0;
}

static double bench_noise_limit_pct(void) {
  const char *raw = getenv("NYTRIX_BENCH_MAX_NOISE_PCT");
  if (!raw || !*raw)
    return 30.0;
  char *end = NULL;
  double value = strtod(raw, &end);
  if (end == raw || value < 0.0 || value > 500.0)
    return 30.0;
  return value;
}

/*
 * Decide whether the collected samples contradict each other badly enough
 * that the median must not be published as the row value, nor drive ratio
 * comparables. Judge typical spread with scaled MAD. A range/median cutoff
 * incorrectly rejected a robust median whenever one sample was descheduled:
 * for example, 0.069ms / 26.9ms / 28.2ms has a 7.2% MAD and two agreeing
 * observations. Preserve the spread in min/max/p95 for diagnosis, but do not
 * let one extreme observation invalidate an otherwise stable median.
 * Samples below the 1µs bench_signal floor stay exempt: timer-floor spread
 * is a weak signal, and those rows are already excluded from comparables.
 * bench_median sorts in place; the >=5-sample judgment uses the plain limit,
 * small counts the widened one (µs-floor kernels legitimately jitter 30-45%).
 */
static bool bench_samples_conflicting(double *values, size_t count,
                                      double *out_noise_pct, bool plain_limit) {
  if (count < 2 || count > 64)
    return false;
  double median = bench_median(values, (int)count);
  if (median < 0.001)
    return false;
  double deviations[64];
  size_t n = count < 64 ? count : 64;
  for (size_t i = 0; i < n; ++i) {
    double delta = values[i] - median;
    deviations[i] = delta < 0.0 ? 0.0 - delta : delta;
  }
  double mad = bench_median(deviations, (int)n);
  double noise_pct = (1.4826 * mad / median) * 100.0;
  if (out_noise_pct)
    *out_noise_pct = noise_pct;
  double limit = bench_noise_limit_pct();
  return noise_pct > (plain_limit ? limit : 3.0 * limit);
}

/*
 * Run argv, capturing stdout+stderr to output_path, waiting up to timeout_sec.
 * Returns child status rc (NY_TEST_TIMEOUT_RC on timeout).  Works on POSIX via
 * fork and on Windows via the spawn helper.
 *
 * Capture-path validation for child CREATE sites.  Normalize the path
 * lexically (the file usually does not exist yet, so realpath() is not
 * usable) and reject any form that escapes toward a parent directory:
 * absolute paths must stay absolute without ".." components, relative
 * paths must not climb above their base.  This is the single traversal
 * gate for bench/failure/replay capture files (static-analysis HIGH).
 */
static int ny_test_capture_path_ok(const char *path, char *resolved,
                                   size_t resolved_len) {
  if (!path || !*path)
    return 0;
  char base[PATH_MAX];
  const char *src = path;
  size_t used = 0;
  /*
   * Floor for the lexical cursor: the root slash for absolute inputs, or
   * the cwd prefix for relative ones — a ".." may never climb past it.
   */
  size_t floor_len = 1;
  if (path[0] != '/') {
    if (!getcwd(base, sizeof(base)))
      return 0;
    int n = snprintf(resolved, resolved_len, "%s", base);
    if (n < 0 || (size_t)n >= resolved_len)
      return 0;
    used = (size_t)n;
    floor_len = used;
  } else {
    resolved[0] = '/';
    resolved[1] = '\0';
    used = 1;
  }
  /*
   * Component-wise copy, resolving "." and ".." lexically.
   */
  const char *p = src;
  while (*p) {
    while (*p == '/')
      ++p;
    if (!*p)
      break;
    const char *seg = p;
    while (*p && *p != '/')
      ++p;
    size_t seg_len = (size_t)(p - seg);
    if (seg_len == 1 && seg[0] == '.')
      continue;
    if (seg_len == 2 && seg[0] == '.' && seg[1] == '.') {
      /*
       * Pop one component; a climb past the floor (cwd prefix or the
       * absolute root) is the traversal rejection.
       */
      while (used > 0 && resolved[used - 1] != '/')
        --used;
      if (used == 0)
        return 0;
      --used; /* remove the slash */
      if (used < floor_len) {
        if (path[0] == '/' && used == 0) {
          used = 1;
          continue;
        }
        return 0;
      }
      if (used == 0 && resolved[0] == '/')
        used = 1;
      continue;
    }
    if (used + seg_len + 2 >= resolved_len)
      return 0;
    if (used > 0 && resolved[used - 1] != '/')
      resolved[used++] = '/';
    memmove(resolved + used, seg, seg_len);
    used += seg_len;
    resolved[used] = '\0';
  }
  if (used == 0)
    return 0;
  return 1;
}

static int bench_run_capture_usage(char *const argv[], int timeout_sec,
                                   const char *output_path,
                                   size_t *peak_rss_kb) {
  if (peak_rss_kb)
    *peak_rss_kb = 0;
  fflush(NULL);
#ifdef _WIN32
  ny_test_proc_t proc = ny_test_spawn_argv(argv, output_path, 0, 0);
  if (!ny_test_proc_valid(proc))
    return 127;
  int timed_out = 0;
  int rc = ny_test_wait_rc(proc, timeout_sec, &timed_out);
  ny_test_proc_close(proc);
  return timed_out ? NY_TEST_TIMEOUT_RC : rc;
#else
  /*
   * perf starts the measured binary as a grandchild, which no parent-death
   * signal reaches: register the group so an interrupted run takes it down.
   */
  ny_test_install_group_cleanup();
  ny_test_proc_t pid = fork();
  if (pid == 0) {
    ny_test_isolate_child_group();
    apply_test_child_env(0);
    /*
     * Bench captures feed failure replay: keep the child's diagnostics
     * colored when the runner itself is on a terminal (the capture file
     * otherwise flips the compiler to no-color via the isatty check).
     */
    if (isatty(STDERR_FILENO))
      ny_setenv("FORCE_COLOR", "1", 1);
    if (output_path) {
      char resolved_path[PATH_MAX];
      if (!ny_test_capture_path_ok(output_path, resolved_path,
                                   sizeof(resolved_path)))
        _exit(126);
      int fd = open(resolved_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
      if (fd < 0 || dup2(fd, STDOUT_FILENO) < 0 || dup2(fd, STDERR_FILENO) < 0)
        _exit(126);
      if (fd > STDERR_FILENO) close(fd);
    } else {
      int devnull = open("/dev/null", O_WRONLY);
      if (devnull >= 0) {
        dup2(devnull, STDOUT_FILENO);
        dup2(devnull, STDERR_FILENO);
        close(devnull);
      }
    }
    apply_test_child_mem_limit();
    ny_tool_exec(argv[0], argv, NY_PATH);
    _exit(127);
  }
  if (pid <= 0)
    return 127;
  ny_test_track_group(pid, true);
  int status = 0;
  double start_ms = now_ms();
  double timeout_ms = (double)timeout_sec * 1000.0;
  for (;;) {
#if defined(__APPLE__) || defined(__linux__)
    struct rusage usage;
    memset(&usage, 0, sizeof(usage));
    pid_t r = wait4(pid, &status, WNOHANG, &usage);
#else
    pid_t r = waitpid(pid, &status, WNOHANG);
#endif
    if (r == pid) {
#if defined(__APPLE__) || defined(__linux__)
      if (peak_rss_kb) {
        unsigned long long rss =
            usage.ru_maxrss > 0 ? (unsigned long long)usage.ru_maxrss : 0;
#ifdef __APPLE__
        rss /= 1024u; /* macOS reports bytes; Linux reports KiB. */
#endif
        *peak_rss_kb =
            rss > (unsigned long long)SIZE_MAX ? SIZE_MAX : (size_t)rss;
      }
#endif
      if (WIFEXITED(status))
        {
          ny_test_track_group(pid, false);
          return WEXITSTATUS(status);
        }
      if (WIFSIGNALED(status))
        {
          ny_test_track_group(pid, false);
          return 128 + WTERMSIG(status);
        }
      {
        ny_test_track_group(pid, false);
        return 128;
      }
    }
    if (r < 0) {
      if (errno == EINTR)
        continue;
      {
        ny_test_track_group(pid, false);
        return 127;
      }
    }
    if (now_ms() - start_ms >= timeout_ms) {
      ny_test_kill_group(pid);
#if defined(__APPLE__) || defined(__linux__)
      struct rusage usage;
      memset(&usage, 0, sizeof(usage));
      while (wait4(pid, &status, 0, &usage) < 0 && errno == EINTR) {
      }
      if (peak_rss_kb) {
        unsigned long long rss =
            usage.ru_maxrss > 0 ? (unsigned long long)usage.ru_maxrss : 0;
#ifdef __APPLE__
        rss /= 1024u;
#endif
        *peak_rss_kb =
            rss > (unsigned long long)SIZE_MAX ? SIZE_MAX : (size_t)rss;
      }
#else
      while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
      }
#endif
      {
        ny_test_track_group(pid, false);
        return NY_TEST_TIMEOUT_RC;
      }
    }
    poll_sleep();
  }
#endif
}

static int bench_run_capture(char *const argv[], int timeout_sec,
                             const char *output_path) {
  return bench_run_capture_usage(argv, timeout_sec, output_path, NULL);
}

/*
 * The report phase is separate from timed runs. Show the exact child stage
 * before launching it, and count incomplete diagnostics without inventing
 * measurements or silently treating a timeout as a complete dump.
 */
typedef struct {
  size_t attempted, failed, timed_out;
  int timeout_sec;
} BenchReportCapture;

static int bench_report_run_capture(BenchReportCapture *state,
                                    const char *label, char *const argv[],
                                    const char *path) {
  ++state->attempted;
  fprintf(stderr, "[report]   %s (timeout %ds)\n", label, state->timeout_sec);
  fflush(stderr);
  double start = now_ms();
  int rc = bench_run_capture(argv, state->timeout_sec, path);
  state->failed += rc != 0;
  state->timed_out += rc == NY_TEST_TIMEOUT_RC;
  if (rc != 0) {
    fprintf(stderr, "[report]   %s: %s (exit %d, %.2fs)\n", label,
            rc == NY_TEST_TIMEOUT_RC ? "timed out" : "failed", rc,
            (now_ms() - start) / 1000.0);
    fflush(stderr);
  }
  return rc;
}

typedef struct {
  double values[64];
  size_t count;
  double median;
  double min;
  double max;
  double p95;
  double dispersion_pct;
  double noise_pct;
  int unstable;
  double wall_ms;
  int last_rc;
  int failure_count;
  int timeout_count;
  int timer_fallback_count;
  int fixture_timer_count;
  int wrapper_timer_count;
  int checksum_seen;
  int checksum_consistent;
  char checksum[128];
  /*
   * Copy-pasteable compiler command lines recorded by the bench: the timed
   * route argv (compile_argv) and the counter/tier-report compile argv
   * (stats_argv) whose "facts" rows feed vector_attempted and friends.
   * Empty until the corresponding measure step ran.
   */
  char compile_argv[4096];
  char stats_argv[4096];
  double compile_values[64];
  size_t compile_count;
  double compile_ms;
  double link_values[64];
  size_t link_count;
  double link_ms;
  double jit_compile_values[64];
  size_t jit_compile_count;
  double jit_compile_ms;
  double jit_run_values[64];
  size_t jit_run_count;
  double jit_run_ms;
  double opt_values[64];
  size_t opt_count;
  double opt_ms;
  size_t code_bytes;
  int code_bytes_seen;
  size_t specialization_code_bytes;
  size_t specialization_code_functions;
  size_t specialization_max_function_bytes;
  int specialization_metrics_seen;
  size_t peak_compiler_rss_kb;
  int peak_compiler_rss_seen;
  size_t runtime_calls;
  size_t dynamic_ops;
  size_t tag_checks;
  size_t box_unbox;
  size_t heap_allocations;
  size_t bounds_checks;
  size_t direct_calls;
  size_t indirect_calls;
  size_t unknown_effects;
  size_t alias_unresolved;
  size_t vector_attempted;
  size_t vector_rejected;
  size_t vectorized;
  size_t spills;
  size_t reloads;
  size_t program_spills;
  size_t core_spills;
  size_t program_reloads;
  size_t core_reloads;
  int static_metrics_seen;
  uint64_t hw_cycles;
  uint64_t hw_instructions;
  uint64_t hw_branches;
  uint64_t hw_branch_misses;
  uint64_t hw_cache_misses;
  uint64_t hw_l1_dcache_load_misses;
  int hw_counters_seen;
  size_t runtime_alloc_count;
  size_t runtime_realloc_count;
  int runtime_counters_seen;
} bench_stats_t;

static void bench_finalize_samples(bench_stats_t *s) {
  if (!s || s->count == 0)
    return;
  s->median = bench_median(s->values, (int)s->count);
  s->min = s->values[0];
  s->max = s->values[s->count - 1];
  if (s->median > 0.0)
    s->dispersion_pct = ((s->max - s->min) / s->median) * 100.0;
  /*
   * Instability must describe the typical sample spread, not a single
   * scheduler interruption.  Publish MAD as the noise metric (retaining
   * p95/max for reporting and diagnostics), but let the verdict come from
   * the shared conflict predicate: the default 3-run banner can never
   * reach 5 samples, so gating on count >= 5 silently marked every default
   * row stable — a poisoned 3-sample row (e.g. 1.0ms / 230.6ms / 2645.3ms
   * reported as a 230.6ms REGRESS) sailed through the budget gates as
   * valid, and two conflicting samples that agree with each other fooled
   * MAD entirely (0.069ms / 26.9ms / 28.2ms reads as a 7.2% MAD).
   */
  s->unstable = bench_samples_conflicting(s->values, s->count, &s->noise_pct,
                                          s->count >= 5);
  if (s->count >= 5) {
    size_t rank = (95 * s->count + 99) / 100;
    if (rank == 0)
      rank = 1;
    if (rank > s->count)
      rank = s->count;
    s->p95 = s->values[rank - 1];
  } else {
    s->p95 = -1.0;
  }
}

/*
 * Run `argv`, discard warm-ups, and collect the selected runtime timer plus
 * compiler timing over the requested samples. Ny prefers its `-time` phase;
 * C uses the generated wrapper marker.
 */
static bench_stats_t bench_measure_self_timed(char *const argv[],
                                              int timeout_sec, int warmup,
                                              int runs, int prefer_jit_timer) {
  bench_stats_t s = {.checksum_consistent = 1, .last_rc = 127};
  double wall_start = now_ms();
  /*
   * A successful process can occasionally omit both timing markers (for
   * example, when a concurrent compiler job interrupts phase reporting).
   * Retry those samples instead of publishing a misleading NO-TIME row. The
   * retry budget is bounded and does not hide nonzero exit statuses.
   */
  int total = warmup + (runs > 0 ? runs * 3 : 0);
  /*
   * The spawn budget (warmup + 3x runs) usually leaves retry slots idle once
   * the requested sample count is met. Reserve them for a conflict trap: a
   * small-sample row whose values contradict each other (e.g. 1.0ms /
   * 230.6ms / 2645.3ms from one fixture) would publish a poisoned median,
   * and MAD over exactly three wild samples is unforgiving. Extending the
   * target by two samples at a time lets good observations outvote a transient
   * interruption. Keep extending only while the collected set remains
   * conflicting, bounded by the existing three-times retry budget.
   */
  size_t target = (size_t)(runs > 0 ? runs : 0);
  for (int i = 0; i < total && s.count < target && s.count < 64; i++) {
    char tmp[PATH_MAX];
    if (make_test_capture_path(tmp, sizeof(tmp), "bench") < 0) {
      if (i >= warmup)
        s.failure_count++;
      continue;
    }
    int rc = bench_run_capture(argv, timeout_sec, tmp);
    char *out = read_small_file(tmp);
    remove(tmp);
    if (i < warmup) {
      free(out);
      continue;
    }
    /*
     * A Ny benchmark's final expression can intentionally be its checksum,
     * which the CLI exposes as a small process status. Treat that as a
     * completed run only when captured program output contains both a
     * checksum and a positive runtime marker. Signal exits, launch failures,
     * and incomplete output remain failures.
     */
    if (prefer_jit_timer && rc > 0 && rc < 128 && out) {
      char completed_checksum[sizeof(s.checksum)];
      bool completed_result =
          bench_parse_marker(out, "checksum=", completed_checksum,
                             sizeof(completed_checksum)) &&
          (bench_parse_elapsed(out) > 0.0 ||
           bench_parse_phase_ms(out, "JIT Run:") > 0.0);
      if (completed_result)
        rc = 0;
    }
    s.last_rc = rc;
    if (rc != 0) {
      s.failure_count++;
      if (rc == NY_TEST_TIMEOUT_RC)
        s.timeout_count++;
      if (getenv("NYTRIX_BENCH_SHOW_FAILURES")) {
        fprintf(stderr, "[bench-failure] rc=%d\n%s%s", rc, out ? out : "",
                out && *out && out[strlen(out) - 1] == '\n' ? "" : "\n");
      }
      free(out);
      continue;
    }
    if (out) {
      char checksum[sizeof(s.checksum)];
      if (bench_parse_marker(out, "checksum=", checksum, sizeof(checksum))) {
        if (!s.checksum_seen) {
          snprintf(s.checksum, sizeof(s.checksum), "%s", checksum);
          s.checksum_seen = 1;
        } else if (strcmp(s.checksum, checksum) != 0) {
          s.checksum_consistent = 0;
        }
      }
      bool fixture_timer =
          out && (bench_elapsed_marker(out, "bench_elapsed_ns=") != NULL ||
                  bench_elapsed_marker(out, "elapsed_ns=") != NULL ||
                  bench_elapsed_marker(out, "elapsed_ms=") != NULL);
      bool wrapper_timer =
          out && !fixture_timer &&
          bench_elapsed_marker(out, "bench_process_elapsed_ns=") != NULL;
      double self_timed_ms = bench_parse_elapsed(out);
      double jit_run_ms = bench_parse_phase_ms(out, "JIT Run:");
      double v = prefer_jit_timer && !fixture_timer && !wrapper_timer &&
                         jit_run_ms > 0.0
                     ? jit_run_ms
                     : self_timed_ms;
      if (fixture_timer)
        s.fixture_timer_count++;
      else if (wrapper_timer)
        s.wrapper_timer_count++;
      if (test_env_truthy("NYTRIX_BENCH_TRACE_TIMING")) {
        const char *input = argv && argv[0] ? argv[0] : "<unknown>";
        for (int ai = 1; argv && argv[ai]; ++ai)
          if (strstr(argv[ai], ".ny"))
            input = argv[ai];
        fprintf(stderr,
                "[bench-timing] input=%s sample=%d rc=%d self_timed_ms=%.6g "
                "jit_run_ms=%.6g selected=%s\n",
                input, (int)s.count + 1, rc, self_timed_ms, jit_run_ms,
                fixture_timer
                    ? "fixture-marker"
                    : (wrapper_timer
                           ? (prefer_jit_timer ? "generated-ny-wrapper"
                                               : "generated-main-wrapper")
                           : (prefer_jit_timer && jit_run_ms > 0.0
                                  ? "ny--time"
                                  : (self_timed_ms > 0.0 ? "self-timed"
                                                         : "none"))));
      }
      if (v <= 0.0 && jit_run_ms > 0.0) {
        v = jit_run_ms;
        s.timer_fallback_count++;
      }
      if (prefer_jit_timer && !fixture_timer && !wrapper_timer &&
          jit_run_ms <= 0.0 && self_timed_ms > 0.0)
        s.timer_fallback_count++;
      if (v > 0.0 && s.count < 64)
        s.values[s.count++] = v;
      double compile_ms = bench_parse_phase_ms(out, "Total time:");
      /*
       * Total time includes JIT execution and teardown. Do not publish a
       * long-running kernel as a compiler-time regression.
       */
      if (compile_ms >= 0.0 && jit_run_ms >= 0.0)
        compile_ms -= jit_run_ms;
      if (compile_ms >= 0.0 && s.compile_count < 64)
        s.compile_values[s.compile_count++] = compile_ms;
      double link_ms = bench_parse_phase_ms(out, "Link:");
      if (link_ms >= 0.0 && s.link_count < 64)
        s.link_values[s.link_count++] = link_ms;
      double jit_compile_ms = bench_parse_phase_ms(out, "JIT Compile:");
      if (jit_compile_ms >= 0.0 && s.jit_compile_count < 64)
        s.jit_compile_values[s.jit_compile_count++] = jit_compile_ms;
      if (jit_run_ms >= 0.0 && s.jit_run_count < 64)
        s.jit_run_values[s.jit_run_count++] = jit_run_ms;
      double opt_ms = bench_parse_phase_ms(out, "Optimization:");
      if (opt_ms >= 0.0 && s.opt_count < 64)
        s.opt_values[s.opt_count++] = opt_ms;
      size_t max_samples = runs > 0 ? (size_t)runs * 3 : 0;
      if (s.count >= target && s.count < max_samples && target < 64) {
        /*
         * Conflict trap: the requested sample count is met, but the values
         * contradict each other. Spend two retry slots, re-evaluate at the
         * final-count threshold, and keep extending only while instability
         * persists. The total remains bounded by the existing retry budget.
         */
        double probe[64];
        size_t probe_n = s.count;
        memcpy(probe, s.values, probe_n * sizeof(double));
        if (bench_samples_conflicting(probe, probe_n, NULL, probe_n >= 5)) {
          target = probe_n + 2;
          if (target > max_samples)
            target = max_samples;
        }
      }
    }
    free(out);
  }
  s.wall_ms = now_ms() - wall_start;
  bench_finalize_samples(&s);
  if (s.compile_count > 0)
    s.compile_ms = bench_median(s.compile_values, (int)s.compile_count);
  if (s.link_count > 0)
    s.link_ms = bench_median(s.link_values, (int)s.link_count);
  if (s.jit_compile_count > 0)
    s.jit_compile_ms =
        bench_median(s.jit_compile_values, (int)s.jit_compile_count);
  if (s.jit_run_count > 0)
    s.jit_run_ms = bench_median(s.jit_run_values, (int)s.jit_run_count);
  if (s.opt_count > 0)
    s.opt_ms = bench_median(s.opt_values, (int)s.opt_count);
  return s;
}

/*
 * Per-side measurement
 */

/*
 * Detect the host C compiler behind `NYTRIX_BENCH_CC` (or `CC`), defaulting to
 * a coherent `cc -O{N}` invocation.
 */
static const char *bench_cc(void) {
  const char *cc = getenv("NYTRIX_BENCH_CC");
  if (!cc || !*cc)
    cc = getenv("CC");
  if (!cc || !*cc)
    cc = "cc";
  return cc;
}

static const char *bench_opt_for(const char *opt_level) {
  static char buf[16];
  if (opt_level && *opt_level) {
    if (opt_level[0] == '-')
      return opt_level;
    if (opt_level[0] >= '0' && opt_level[0] <= '3' && opt_level[1] == '\0') {
      snprintf(buf, sizeof(buf), "-O%c", opt_level[0]);
      return buf;
    }
    if (opt_level[0] == '0' && opt_level[1] >= '0' && opt_level[1] <= '3' &&
        opt_level[2] == '\0') {
      snprintf(buf, sizeof(buf), "-O%c", opt_level[1]);
      return buf;
    }
    if ((opt_level[0] == 'O' || opt_level[0] == 'o') && opt_level[1] >= '0' &&
        opt_level[1] <= '3' && opt_level[2] == '\0') {
      snprintf(buf, sizeof(buf), "-O%c", opt_level[1]);
      return buf;
    }
    snprintf(buf, sizeof(buf), "-%s", opt_level);
    return buf;
  }
  return "-O3";
}

/*
 * Extract a `source c` block from an .nshape fixture.  Returns a heap-owning
 * NUL-terminated copy, or NULL when the block is absent.
 */
static char *bench_c_block(const char *shape_path) {
  return shape_source_block(shape_path, "c");
}

static bool bench_ny_wrap_disabled(void);
static char *bench_wrap_ny_source(const char *ny_source);

/*
 * Extract the `source ny` block and materialize it via the shared helper.
 */
static char *bench_materialize_ny(const char *shape_path) {
#ifndef _WIN32
  char *source = shape_source_block(shape_path, "ny");
  if (source && !bench_ny_wrap_disabled()) {
    char *wrapped = bench_wrap_ny_source(source);
    if (wrapped) {
      free(source);
      source = wrapped;
    }
  }
  if (source && !strstr(source, "use \"./") && !strstr(source, "use './") &&
      !strstr(source, "use \"../") && !strstr(source, "use '../") &&
      !strstr(source, "module ")) {
    uint64_t key =
        fnv1a_update(UINT64_C(14695981039346656037), source, strlen(source));
    key = fnv1a_update(key, shape_path, strlen(shape_path));
    char dir[PATH_MAX], path[PATH_MAX], temporary[PATH_MAX];
    int n = snprintf(dir, sizeof(dir), "%s/bench-src",
                     nyt_default_cache_root_dir());
    if (n > 0 && (size_t)n < sizeof(dir)) {
      ny_ensure_dir_recursive(dir);
      n = snprintf(path, sizeof(path), "%s/%016" PRIx64 ".ny", dir, key);
      if (n > 0 && (size_t)n < sizeof(path)) {
        char *existing = read_whole_file(path);
        bool same = existing && strcmp(existing, source) == 0;
        free(existing);
        if (same) {
          free(source);
          return strdup(path);
        }
        n = snprintf(temporary, sizeof(temporary), "%s.XXXXXX", path);
        if (n > 0 && (size_t)n < sizeof(temporary)) {
          int fd = mkstemp(temporary);
          if (fd >= 0) {
            FILE *out = fdopen(fd, "wb");
            bool ok =
                out && fwrite(source, 1, strlen(source), out) == strlen(source);
            if (out) {
              if (fclose(out) != 0)
                ok = false;
            } else {
              close(fd);
            }
            if (ok && rename(temporary, path) == 0) {
              free(source);
              return strdup(path);
            }
            remove(temporary);
          }
        }
      }
    }
  }
  free(source);
#endif
  return materialize_shape_ny_source(shape_path);
}

static void bench_remove_materialized(const char *path) {
  /*
   * Shared immutable source paths keep #line identity and executable cache
   * keys stable across runs. Temporary multi-module trees remain disposable.
   */
  if (path && !strstr(path, "/bench-src/"))
    shape_remove_materialized(path);
}

static int bench_find_cc(char *out, size_t cap) {
  const char *cc = bench_cc();
  if (test_command_available(cc)) {
    nyt_path_copy(out, cap, cc);
    return 1;
  }
  if (ny_access(cc, X_OK) == 0) {
    nyt_path_copy(out, cap, cc);
    return 1;
  }
  return 0;
}

static char bench_nyc_snapshot[PATH_MAX];
static long bench_nyc_snapshot_owner;

static void bench_remove_compiler_snapshot(void) {
  if (bench_nyc_snapshot[0] && bench_nyc_snapshot_owner == (long)getpid())
    remove(bench_nyc_snapshot);
}

static int bench_find_named_compiler(char *out, size_t cap,
                                     const char *env_name,
                                     const char *default_name) {
  if (env_name && strcmp(env_name, "NYTRIX_NYC") == 0 &&
      bench_nyc_snapshot[0]) {
    nyt_path_copy(out, cap, bench_nyc_snapshot);
    return 1;
  }
  const char *compiler = env_name ? getenv(env_name) : NULL;
  if (!compiler || !*compiler)
    compiler = default_name;
  if (!compiler || !*compiler)
    return 0;
#ifdef _WIN32
  char resolved[PATH_MAX];
  DWORD n = SearchPathA(NULL, compiler, NULL, (DWORD)sizeof(resolved), resolved,
                        NULL);
  if (n == 0 || n >= sizeof(resolved))
    return 0;
  nyt_path_copy(out, cap, resolved);
#else
  if (strchr(compiler, '/')) {
    if (access(compiler, X_OK) != 0)
      return 0;
    char resolved[PATH_MAX];
    nyt_path_copy(out, cap,
                  ny_realpath(compiler, resolved) ? resolved : compiler);
  } else {
    const char *path = getenv("PATH");
    if (!path || !*path)
      return 0;
    char *path_copy = strdup(path);
    if (!path_copy)
      return 0;
    int found = 0;
    for (char *part = path_copy; part && *part;) {
      char *colon = strchr(part, ':');
      if (colon)
        *colon = '\0';
      char candidate[PATH_MAX], resolved[PATH_MAX];
      int n = snprintf(candidate, sizeof(candidate), "%s/%s",
                       *part ? part : ".", compiler);
      if (n > 0 && (size_t)n < sizeof(candidate) &&
          access(candidate, X_OK) == 0) {
        nyt_path_copy(out, cap,
                      ny_realpath(candidate, resolved) ? resolved : candidate);
        found = 1;
        break;
      }
      if (!colon)
        break;
      part = colon + 1;
    }
    free(path_copy);
    if (!found)
      return 0;
  }
#endif
  return 1;
}

typedef struct {
  char os[32];
  char arch[32];
  char cpu_model[256];
  char target[64];
  char target_features[1024];
  char compiler_binary[PATH_MAX];
  char compiler_binary_fnv64[32];
  char c_compiler[PATH_MAX];
  char c_compiler_version[256];
  char gcc_compiler[PATH_MAX];
  char gcc_compiler_version[256];
  char nyc_compiler[PATH_MAX];
  char nyc_compiler_version[256];
  char c_flags[512];
  char gcc_flags[512];
  char nyc_flags[512];
  char compiler_revision[128];
  char opt_level[16];
  char profile[32];
  char tier[32];
  char engine[32];
  char cache[24];
  int samples;
  int warmups;
  int fixture_workers;
  int route_workers;
  int runtime_counters_enabled;
  /*
   * Provenance: the revision alone does not identify the measured compiler
   * when the tree carries uncommitted work, or when NYTRIX_* feature flags
   * change code generation for the whole run.
   */
  char compiler_version[128];
  char tree_state[16];
  int tree_modified, tree_untracked;
  char tree_diff_fnv64[32];
  char command_line[1024];
  char env_flags[1024];
  char llvm_runtime[96];
  char virtualization[64];
  int host_cpus;
} BenchEnvironment;

static void bench_compiler_binary_fingerprint(const char *path, char *dst,
                                              size_t cap) {
  if (!dst || cap == 0)
    return;
  snprintf(dst, cap, "unavailable");
  if (!path || !*path)
    return;
  FILE *f = fopen(path, "rb");
  if (!f)
    return;
  uint64_t hash = UINT64_C(14695981039346656037);
  unsigned char buf[8192];
  size_t n;
  while ((n = fread(buf, 1, sizeof(buf), f)) != 0) {
    for (size_t i = 0; i < n; ++i) {
      hash ^= buf[i];
      hash *= UINT64_C(1099511628211);
    }
  }
  bool read_ok = !ferror(f);
  fclose(f);
  if (read_ok)
    snprintf(dst, cap, "fnv1a64:%016" PRIx64, hash);
}

static void bench_csv_string(FILE *f, const char *s) {
  fputc('"', f);
  for (const char *p = s ? s : ""; *p; ++p) {
    if (*p == '"')
      fputc('"', f);
    fputc(*p, f);
  }
  fputc('"', f);
}

static void bench_capture_first_line(char *const argv[], char *dst,
                                     size_t cap) {
  if (!dst || cap == 0)
    return;
  snprintf(dst, cap, "unknown");
  char tmp[PATH_MAX];
  if (make_test_capture_path(tmp, sizeof(tmp), "bench-meta") < 0)
    return;
  int rc = bench_run_capture(argv, 10, tmp);
  char *out = read_small_file(tmp);
  remove(tmp);
  if (rc != 0 || !out) {
    free(out);
    return;
  }
  char *end = strpbrk(out, "\r\n");
  if (end)
    *end = '\0';
  trim_inplace(out);
  if (*out)
    snprintf(dst, cap, "%s", out);
  free(out);
}

static int bench_str_contains_ci(const char *haystack, const char *needle) {
  if (!haystack || !needle || !*needle)
    return 0;
  size_t nlen = strlen(needle);
  for (const char *p = haystack; *p; ++p) {
    size_t i = 0;
    while (i < nlen && p[i] &&
           tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i]))
      ++i;
    if (i == nlen)
      return 1;
  }
  return 0;
}

static char bench_gcc_cached_path[PATH_MAX];
static int bench_gcc_cache_state; /* 0 = unchecked, 1 = found, -1 = absent */

static int bench_find_gcc(char *out, size_t cap) {
  const char *env_gcc = getenv("NYTRIX_BENCH_GCC");
  if (env_gcc && *env_gcc) {
    if (strcmp(env_gcc, "0") == 0 || strcmp(env_gcc, "none") == 0 ||
        strcmp(env_gcc, "off") == 0)
      return 0;
    if (test_command_available(env_gcc) || ny_access(env_gcc, X_OK) == 0) {
      nyt_path_copy(out, cap, env_gcc);
      return 1;
    }
    return 0;
  }
  if (bench_gcc_cache_state != 0) {
    if (bench_gcc_cache_state > 0 && bench_gcc_cached_path[0]) {
      nyt_path_copy(out, cap, bench_gcc_cached_path);
      return 1;
    }
    return 0;
  }
  static const char *const candidates[] = {"gcc",    "gcc-16", "gcc-15",
                                           "gcc-14", "gcc-13", "gcc-12"};
  for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); ++i) {
    char candidate[PATH_MAX];
    if (!bench_find_named_compiler(candidate, sizeof(candidate), NULL,
                                   candidates[i]))
      continue;
    char version[256];
    char *ver_argv[] = {candidate, "--version", NULL};
    bench_capture_first_line(ver_argv, version, sizeof(version));
    /*
     * On macOS, /usr/bin/gcc is an Apple Clang shim; require GNU GCC.
     */
    if (bench_str_contains_ci(version, "clang"))
      continue;
    nyt_path_copy(bench_gcc_cached_path, sizeof(bench_gcc_cached_path),
                  candidate);
    bench_gcc_cache_state = 1;
    nyt_path_copy(out, cap, candidate);
    return 1;
  }
  bench_gcc_cache_state = -1;
  return 0;
}

static void bench_target_features(char *dst, size_t cap) {
  if (!dst || cap == 0)
    return;
  snprintf(dst, cap, "unknown");
  const char *forced = getenv("NYTRIX_TARGET_FEATURES");
  if (forced && *forced) {
    snprintf(dst, cap, "%s", forced);
    return;
  }
#ifdef __APPLE__
  size_t n = cap;
  if (sysctlbyname("machdep.cpu.features", dst, &n, NULL, 0) == 0 && *dst)
    return;
#elif defined(__linux__)
  FILE *f = fopen("/proc/cpuinfo", "r");
  if (!f)
    return;
  char line[4096];
  while (fgets(line, sizeof(line), f)) {
    if (strncmp(line, "flags", 5) != 0 && strncmp(line, "Features", 8) != 0)
      continue;
    char *colon = strchr(line, ':');
    if (!colon)
      continue;
    colon++;
    trim_inplace(colon);
    if (*colon)
      snprintf(dst, cap, "%s", colon);
    break;
  }
  fclose(f);
#elif defined(_WIN32)
  const char *id = getenv("PROCESSOR_IDENTIFIER");
  if (id && *id)
    snprintf(dst, cap, "%s", id);
#endif
}

/*
 * Report-only provenance. Every probe degrades to "unknown"; none can fail
 * or slow a benchmark run beyond a few short git invocations. Environment
 * values whose names look like credentials are never recorded.
 */
static bool bench_env_name_secret(const char *name, size_t len) {
  static const char *const marks[] = {"TOKEN", "SECRET", "PASS", "KEY",
                                      "AUTH", "CRED", "COOKIE"};
  for (size_t m = 0; m < sizeof(marks) / sizeof(marks[0]); ++m) {
    size_t ml = strlen(marks[m]);
    for (size_t i = 0; i + ml <= len; ++i)
      if (!strncmp(name + i, marks[m], ml))
        return true;
  }
  return false;
}

#ifndef _WIN32
extern char **environ;
#endif

static void bench_collect_provenance(const char *root, const char *bin,
                                     BenchEnvironment *env) {
  snprintf(env->tree_state, sizeof(env->tree_state), "unknown");
  snprintf(env->tree_diff_fnv64, sizeof(env->tree_diff_fnv64), "unavailable");
  env->tree_modified = env->tree_untracked = -1;
  snprintf(env->command_line, sizeof(env->command_line), "%s",
           bench_command_line[0] ? bench_command_line : "unknown");
  if (bin && *bin) {
    char *version_argv[] = {(char *)bin, "--version", NULL};
    bench_capture_first_line(version_argv, env->compiler_version,
                             sizeof(env->compiler_version));
  } else {
    snprintf(env->compiler_version, sizeof(env->compiler_version), "unknown");
  }
  char tmp[PATH_MAX];
  if (root && *root && make_test_capture_path(tmp, sizeof(tmp), "bench-meta") >= 0) {
    char *status_argv[] = {"git", "-C", (char *)root, "status", "--porcelain=v1",
                           NULL};
    char *out = bench_run_capture(status_argv, 30, tmp) == 0
                    ? read_whole_file(tmp) : NULL;
    if (out) {
      env->tree_modified = env->tree_untracked = 0;
      for (const char *line = out; *line;) {
        const char *end = strchr(line, '\n');
        if (end != line) {
          if (!strncmp(line, "?? ", 3)) env->tree_untracked++;
          else env->tree_modified++;
        }
        if (!end) break;
        line = end + 1;
      }
      snprintf(env->tree_state, sizeof(env->tree_state), "%s",
               env->tree_modified || env->tree_untracked ? "dirty" : "clean");
      free(out);
    }
    remove(tmp);
    char *diff_argv[] = {"git", "-C", (char *)root, "diff", "HEAD", "--no-color",
                         "--no-ext-diff", "--binary", NULL};
    if (bench_run_capture(diff_argv, 60, tmp) == 0)
      bench_compiler_binary_fingerprint(tmp, env->tree_diff_fnv64,
                                        sizeof(env->tree_diff_fnv64));
    remove(tmp);
  }
  size_t used = 0, paths = 0;
  env->env_flags[0] = 0;
#ifndef _WIN32
  for (char **e = environ; e && *e; ++e) {
    const char *eq = strchr(*e, '=');
    if (!eq || (strncmp(*e, "NYTRIX_", 7) && strncmp(*e, "NY_", 3)))
      continue;
    size_t name_len = (size_t)(eq - *e);
    /*
     * Paths the runner exports for its own children are not run settings.
     */
    if (!strncmp(*e, "NYTRIX_NY_TEST_BIN=", 19))
      continue;
    /*
     * Tool and directory paths the wrappers export are plumbing; counting
     * them keeps real feature flags within the field.
     */
    if (eq[1] == '/') {
      ++paths;
      continue;
    }
    char item[256];
    if (bench_env_name_secret(*e, name_len))
      snprintf(item, sizeof(item), "%.*s=<redacted>", (int)name_len, *e);
    else
      snprintf(item, sizeof(item), "%s", *e);
    size_t len = strlen(item);
    if (used + len + 2 >= sizeof(env->env_flags) - 4) {
      snprintf(env->env_flags + used, sizeof(env->env_flags) - used, "%s...",
               used ? " " : "");
      break;
    }
    used += (size_t)snprintf(env->env_flags + used, sizeof(env->env_flags) - used,
                             "%s%s", used ? " " : "", item);
  }
#endif
  if (paths && used + 40 < sizeof(env->env_flags))
    snprintf(env->env_flags + used, sizeof(env->env_flags) - used,
             "%s(+%zu path settings omitted)", used ? " " : "", paths);
  else if (!used && !env->env_flags[0])
    snprintf(env->env_flags, sizeof(env->env_flags), "none");
  snprintf(env->llvm_runtime, sizeof(env->llvm_runtime), "unknown");
#ifndef _WIN32
  if (bin && *bin) {
    char dir[PATH_MAX];
    snprintf(dir, sizeof(dir), "%s", bin);
    char *slash = strrchr(dir, '/');
    if (slash) {
      snprintf(slash, sizeof(dir) - (size_t)(slash - dir), "/llvm-local");
      DIR *d = opendir(dir);
      if (d) {
        struct dirent *de;
        while ((de = readdir(d)) != NULL)
          if (!strncmp(de->d_name, "libLLVM", 7) && strstr(de->d_name, ".so.")) {
            snprintf(env->llvm_runtime, sizeof(env->llvm_runtime), "%s",
                     de->d_name);
            break;
          }
        closedir(d);
      }
    }
  }
#endif
  env->host_cpus = (int)ny_cpu_count();
  snprintf(env->virtualization, sizeof(env->virtualization), "%s",
           !strcmp(env->os, "linux")
               ? (bench_str_contains_ci(env->target_features, " hypervisor")
                      ? "hypervisor flag set" : "no hypervisor flag")
               : "unknown");
}

static void bench_collect_environment(const char *root, const char *bin,
                                      const char *target, const char *opt_level,
                                      const char *tier, const char *engine,
                                      int samples, int warmups,
                                      const char *compile_profile,
                                      BenchEnvironment *env) {
  if (!env)
    return;
  memset(env, 0, sizeof(*env));
  snprintf(env->os, sizeof(env->os), "%s", host_os_name());
  snprintf(env->arch, sizeof(env->arch), "%s", host_arch_name());
  host_cpu_name(env->cpu_model, sizeof(env->cpu_model));
  snprintf(env->target, sizeof(env->target), "%s",
           target && *target ? target : "default");
  bench_target_features(env->target_features, sizeof(env->target_features));
  snprintf(env->compiler_binary, sizeof(env->compiler_binary), "%s",
           bin && *bin ? bin : "unknown");
  bench_compiler_binary_fingerprint(bin, env->compiler_binary_fnv64,
                                    sizeof(env->compiler_binary_fnv64));
  snprintf(env->opt_level, sizeof(env->opt_level), "%s",
           opt_level && *opt_level ? opt_level : "default");
  snprintf(env->profile, sizeof(env->profile), "%s",
           compile_profile && *compile_profile ? compile_profile : "default");
  snprintf(env->tier, sizeof(env->tier), "%s",
           tier && *tier ? tier : "default");
  snprintf(env->engine, sizeof(env->engine), "%s",
           engine && *engine ? engine : "aot");
  snprintf(env->cache, sizeof(env->cache), "%s", bench_cache_state());
  env->samples = samples;
  env->warmups = warmups;

  char cc[PATH_MAX];
  if (bench_find_cc(cc, sizeof(cc))) {
    snprintf(env->c_compiler, sizeof(env->c_compiler), "%s", cc);
    char *cc_argv[] = {cc, "--version", NULL};
    bench_capture_first_line(cc_argv, env->c_compiler_version,
                             sizeof(env->c_compiler_version));
  } else {
    snprintf(env->c_compiler, sizeof(env->c_compiler), "unknown");
    snprintf(env->c_compiler_version, sizeof(env->c_compiler_version),
             "unknown");
  }
  char gcc_bin[PATH_MAX];
  if (bench_find_gcc(gcc_bin, sizeof(gcc_bin))) {
    snprintf(env->gcc_compiler, sizeof(env->gcc_compiler), "%s", gcc_bin);
    char *gcc_argv[] = {gcc_bin, "--version", NULL};
    bench_capture_first_line(gcc_argv, env->gcc_compiler_version,
                             sizeof(env->gcc_compiler_version));
  } else {
    snprintf(env->gcc_compiler, sizeof(env->gcc_compiler), "unavailable");
    snprintf(env->gcc_compiler_version, sizeof(env->gcc_compiler_version),
             "unavailable");
  }
  char frontend_compiler[PATH_MAX];
  if (bench_find_named_compiler(frontend_compiler, sizeof(frontend_compiler),
                                "NYTRIX_NYC", "build/release/nyc")) {
    snprintf(env->nyc_compiler, sizeof(env->nyc_compiler), "%s",
             frontend_compiler);
    char *frontend_argv[] = {frontend_compiler, "--version", NULL};
    bench_capture_first_line(frontend_argv, env->nyc_compiler_version,
                             sizeof(env->nyc_compiler_version));
  } else {
    snprintf(env->nyc_compiler, sizeof(env->nyc_compiler), "unavailable");
    snprintf(env->nyc_compiler_version, sizeof(env->nyc_compiler_version),
             "unavailable");
  }
  const char *extra = getenv("CFLAGS");
  snprintf(env->c_flags, sizeof(env->c_flags), "%s -march=native%s%s",
           bench_opt_for(opt_level), extra && *extra ? " " : "",
           extra && *extra ? extra : "");
  snprintf(env->gcc_flags, sizeof(env->gcc_flags), "%s -march=native%s%s",
           bench_opt_for(opt_level), extra && *extra ? " " : "",
           extra && *extra ? extra : "");
  snprintf(env->nyc_flags, sizeof(env->nyc_flags), "%s -c",
           bench_opt_for(opt_level));

  const char *rev = getenv("NYTRIX_REVISION");
  if (!rev || !*rev)
    rev = getenv("GIT_COMMIT");
  if (rev && *rev) {
    snprintf(env->compiler_revision, sizeof(env->compiler_revision), "%s", rev);
  } else if (root && *root) {
    char *git_argv[] = {"git", "-C", (char *)root, "rev-parse", "HEAD", NULL};
    bench_capture_first_line(git_argv, env->compiler_revision,
                             sizeof(env->compiler_revision));
  } else {
    snprintf(env->compiler_revision, sizeof(env->compiler_revision), "unknown");
  }
  bench_collect_provenance(root, bin, env);
}

/*
 * Compile `c_source` into `exe_path` with the host cc at `opt_level`, plus any
 * per-fixture `cflags` and `ldflags` tokens read from shape metadata so C
 * references can supply include/compiler options and ordered link libraries.
 */
static unsigned long bench_next_temp_id(void) {
#ifdef _WIN32
  static volatile LONG sequence = 0;
  return (unsigned long)InterlockedIncrement(&sequence);
#else
  static volatile unsigned long sequence = 0;
  return __sync_add_and_fetch(&sequence, 1);
#endif
}

static const char *bench_c_body_end(const char *p) {
  size_t depth = 0;
  while (*p) {
    if (*p == '"' || *p == '\'') {
      char quote = *p++;
      while (*p && *p != quote) {
        if (*p == '\\' && p[1])
          ++p;
        ++p;
      }
      if (!*p)
        return NULL;
      ++p;
      continue;
    }
    if (p[0] == '/' && p[1] == '/') {
      while (*p && *p != '\n')
        ++p;
      continue;
    }
    if (p[0] == '/' && p[1] == '*') {
      p += 2;
      while (*p && !(p[0] == '*' && p[1] == '/'))
        ++p;
      if (!*p)
        return NULL;
      p += 2;
      continue;
    }
    if (*p == '{')
      ++depth;
    else if (*p == '}' && depth && --depth == 0)
      return p;
    ++p;
  }
  return NULL;
}

static bool bench_ny_wrap_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_BENCH_NY_WRAP");
    disabled = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static char *bench_wrap_ny_source(const char *ny_source) {
  if (!ny_source)
    return NULL;
  if (strstr(ny_source, "bench_elapsed_ns=") != NULL ||
      strstr(ny_source, "elapsed_ns=") != NULL ||
      strstr(ny_source, "elapsed_ms=") != NULL ||
      strstr(ny_source, "bench_process_elapsed_ns=") != NULL ||
      strstr(ny_source, "fn main(") != NULL ||
      strstr(ny_source, "module ") != NULL)
    return NULL;
  const char *p = ny_source;
  while (*p) {
    const char *line = p;
    while (*p == ' ' || *p == '\t' || *p == '\r')
      ++p;
    if (*p == '\n') {
      ++p;
      continue;
    }
    if (*p == ';') {
      while (*p && *p != '\n')
        ++p;
      if (*p == '\n')
        ++p;
      continue;
    }
    if ((strncmp(p, "use", 3) == 0 && (p[3] == ' ' || p[3] == '\t')) ||
        (strncmp(p, "import", 6) == 0 && (p[6] == ' ' || p[6] == '\t'))) {
      int depth = 0;
      while (*p) {
        if (*p == ';') {
          while (*p && *p != '\n')
            ++p;
          if (*p == '\n')
            ++p;
          if (depth <= 0)
            break;
          continue;
        }
        if (*p == '(')
          ++depth;
        else if (*p == ')' && depth > 0)
          --depth;
        if (*p == '\n') {
          ++p;
          if (depth <= 0)
            break;
          continue;
        }
        ++p;
      }
      continue;
    }
    p = line;
    break;
  }
  static const char start_stmt[] =
      "def int __ny_bench_t0 = __monotonic_ns_raw()\n";
  static const char end_stmt[] =
      "def int __ny_bench_t1 = __monotonic_ns_raw()\n"
      "def int __ny_bench_dt = __ny_bench_t1 - __ny_bench_t0\n"
      "if __ny_bench_dt <= 0 { print(\"bench_process_elapsed_ns=\", 1) } else { print(\"bench_process_elapsed_ns=\", __ny_bench_dt) }\n";
  size_t prefix_len = (size_t)(p - ny_source);
  size_t body_len = strlen(p);
  bool need_nl = body_len > 0 && p[body_len - 1] != '\n';
  size_t total = prefix_len + (sizeof(start_stmt) - 1) + body_len +
                 (need_nl ? 1u : 0u) + sizeof(end_stmt);
  char *wrapped = (char *)malloc(total);
  if (!wrapped)
    return NULL;
  size_t off = 0;
  if (prefix_len) {
    memcpy(wrapped + off, ny_source, prefix_len);
    off += prefix_len;
  }
  memcpy(wrapped + off, start_stmt, sizeof(start_stmt) - 1);
  off += sizeof(start_stmt) - 1;
  if (body_len) {
    memcpy(wrapped + off, p, body_len);
    off += body_len;
  }
  if (need_nl)
    wrapped[off++] = '\n';
  memcpy(wrapped + off, end_stmt, sizeof(end_stmt));
  return wrapped;
}

static char *bench_wrap_c_source(const char *c_source) {
  if (!c_source)
    return NULL;
  const char *main_def = strstr(c_source, "int main");
  const char *open = main_def ? strchr(main_def, '(') : NULL;
  const char *close = open ? strchr(open + 1, ')') : NULL;
  if (!close)
    return NULL;
  const char *body_end = bench_c_body_end(close + 1);
  if (!body_end)
    return NULL;
  bool main_takes_args = false;
  for (const char *p = open + 1; p < close; ++p)
    if (!isspace((unsigned char)*p))
      main_takes_args = true;
  if (main_takes_args) {
    size_t arg_len = (size_t)(close - open - 1);
    if (arg_len >= 128)
      return NULL;
    char args[128];
    memcpy(args, open + 1, arg_len);
    args[arg_len] = '\0';
    trim_inplace(args);
    if (strcmp(args, "void") == 0)
      main_takes_args = false;
    else if (!strstr(args, "argc") || !strstr(args, "argv"))
      return NULL;
  }

  static const char prefix[] = "#define main ny_bench_program_main\n";
  /*
   * Renaming main removes C's implicit successful return. Preserve it in
   * the renamed function, while retaining every explicit failure return.
   */
  static const char main_return[] = "\nreturn 0;\n";
  static const char suffix_before_call[] =
      "\n#undef main\n#include <stdint.h>\n#include <stdio.h>\n"
      "#ifdef _WIN32\n"
      "#include <windows.h>\n"
      "static int64_t ny_bench_clock_ns(void) { LARGE_INTEGER c, f; "
      "QueryPerformanceCounter(&c); QueryPerformanceFrequency(&f); "
      "return (int64_t)((1000000000.0 * (double)c.QuadPart) / "
      "(double)f.QuadPart); }\n"
      "#else\n"
      "#include <time.h>\n"
      "static int64_t ny_bench_clock_ns(void) { struct timespec t; "
      "clock_gettime(CLOCK_MONOTONIC, &t); "
      "return (int64_t)t.tv_sec * 1000000000LL + t.tv_nsec; }\n"
      "#endif\n"
      "int main(int argc, char **argv) {\n"
      "  int64_t start = ny_bench_clock_ns();\n"
      "  int result = ny_bench_program_main";
  static const char call_args[] = "(argc, argv);\n";
  static const char call_no_args[] = "();\n";
  static const char suffix_after_call[] =
      "  int64_t elapsed = ny_bench_clock_ns() - start;\n"
      "  printf(\"bench_process_elapsed_ns=%lld\\n\", (long long)elapsed);\n"
      "  return result;\n"
      "}\n";
  const char *call = main_takes_args ? call_args : call_no_args;
  size_t source_len = strlen(c_source);
  size_t total = sizeof(prefix) - 1 + source_len + sizeof(main_return) - 1 +
                 sizeof(suffix_before_call) -
                 1 + strlen(call) + sizeof(suffix_after_call);
  if (total < source_len)
    return NULL;
  char *wrapped = (char *)malloc(total);
  if (!wrapped)
    return NULL;
  size_t offset = 0;
  memcpy(wrapped + offset, prefix, sizeof(prefix) - 1);
  offset += sizeof(prefix) - 1;
  size_t body_len = (size_t)(body_end - c_source);
  memcpy(wrapped + offset, c_source, body_len);
  offset += body_len;
  memcpy(wrapped + offset, main_return, sizeof(main_return) - 1);
  offset += sizeof(main_return) - 1;
  memcpy(wrapped + offset, body_end, source_len - body_len);
  offset += source_len - body_len;
  memcpy(wrapped + offset, suffix_before_call, sizeof(suffix_before_call) - 1);
  offset += sizeof(suffix_before_call) - 1;
  memcpy(wrapped + offset, call, strlen(call));
  offset += strlen(call);
  memcpy(wrapped + offset, suffix_after_call, sizeof(suffix_after_call));
  return wrapped;
}

typedef enum {
  BENCH_C_COMPILER_HOST = 0,
  BENCH_C_COMPILER_GCC = 1,
  BENCH_C_COMPILER_NYC = 2,
} BenchCCompilerKind;

static const char *bench_c_kind_label(BenchCCompilerKind kind) {
  if (kind == BENCH_C_COMPILER_GCC)
    return "GCC";
  if (kind == BENCH_C_COMPILER_NYC)
    return "NYC";
  return "C";
}

static int bench_compile_c(const char *c_source, const char *exe_path,
                           const char *opt_level, const char *cflags,
                           const char *ldflags, BenchCCompilerKind kind,
                           double *compile_ms_out, char *note,
                           size_t note_cap) {
  if (compile_ms_out)
    *compile_ms_out = 0.0;
  char *wrapped_source = bench_wrap_c_source(c_source);
  if (!wrapped_source)
    return 0;
  char src_tmp[PATH_MAX];
  snprintf(src_tmp, sizeof(src_tmp), "%s/ny-benchc-%ld-%ld-%lu.c",
           nyt_temp_dir(), (long)getpid(), (long)now_ms(),
           bench_next_temp_id());
  FILE *f = fopen(src_tmp, "wb");
  if (!f) {
    free(wrapped_source);
    return 0;
  }
  size_t wrapped_len = strlen(wrapped_source);
  int write_ok = fwrite(wrapped_source, 1, wrapped_len, f) == wrapped_len;
  int close_ok = fclose(f) == 0;
  free(wrapped_source);
  if (!write_ok || !close_ok) {
    remove(src_tmp);
    return 0;
  }
  char cc[PATH_MAX];
  if (kind == BENCH_C_COMPILER_GCC) {
    if (!bench_find_gcc(cc, sizeof(cc))) {
      if (note && note_cap)
        snprintf(note, note_cap, "GCC executable not found");
      remove(src_tmp);
      return 0;
    }
  } else if (!bench_find_cc(cc, sizeof(cc))) {
    remove(src_tmp);
    return 0;
  }

  char cflags_buf[512], ldflags_buf[512];
  char *flagv[12];
  int flagc = 0;
  if (cflags && *cflags) {
    if (strlen(cflags) >= sizeof(cflags_buf)) {
      remove(src_tmp);
      return 0;
    }
    snprintf(cflags_buf, sizeof(cflags_buf), "%s", cflags);
    flagc = split_words(cflags_buf, flagv, 12);
  }
  char assembly[PATH_MAX] = {0};
  char capture[PATH_MAX] = {0};
  int rc = 1;
  double build_start_ms = 0.0;
  if (make_test_capture_path(capture, sizeof(capture), "bench-c-build") < 0)
    goto done;
  build_start_ms = now_ms();
  if (kind == BENCH_C_COMPILER_NYC) {
    char nyc[PATH_MAX];
    if (!bench_find_named_compiler(nyc, sizeof(nyc), "NYTRIX_NYC",
                                   "build/release/nyc")) {
      if (note && note_cap)
        snprintf(note, note_cap, "NYC executable not found");
      goto done;
    }
    snprintf(assembly, sizeof(assembly), "%s/nyc-bench-%ld-%lu.o",
             nyt_temp_dir(), (long)getpid(), bench_next_temp_id());
    char *argv[24];
    int count = 0;
    argv[count++] = nyc;
    argv[count++] = (char *)bench_opt_for(opt_level);
    for (int i = 0; i < flagc; ++i)
      argv[count++] = flagv[i];
    argv[count++] = "-c";
    argv[count++] = src_tmp;
    argv[count++] = "-o";
    argv[count++] = assembly;
    argv[count] = NULL;
    rc = bench_run_capture(argv, NY_BENCH_TIMEOUT_SEC, capture);
    if (rc != 0)
      goto done;
    struct stat output;
    if (stat(assembly, &output) != 0 || output.st_size <= 0) {
      if (note && note_cap)
        snprintf(note, note_cap, "NYC emitted no object");
      rc = 1;
      goto done;
    }
  }

  char *cc_argv[40];
  int k = 0;
  cc_argv[k++] = (char *)cc;
  cc_argv[k++] = (char *)bench_opt_for(opt_level);
  cc_argv[k++] = "-march=native";
  for (int i = 0; i < flagc; i++)
    cc_argv[k++] = flagv[i];
  /*
   * The host driver only assembles and links NYC output; it never compiles
   * the workload's C source on that route.
   */
  cc_argv[k++] = kind == BENCH_C_COMPILER_NYC ? assembly : src_tmp;
  if (ldflags && *ldflags) {
    if (strlen(ldflags) >= sizeof(ldflags_buf)) {
      rc = 1;
      goto done;
    }
    snprintf(ldflags_buf, sizeof(ldflags_buf), "%s", ldflags);
    trim_inplace(ldflags_buf);
    char *flagv[12];
    int flagc = split_words(ldflags_buf, flagv, 12);
    for (int i = 0; i < flagc; i++)
      cc_argv[k++] = flagv[i];
  }
  cc_argv[k++] = "-o";
  cc_argv[k++] = (char *)exe_path;
  cc_argv[k++] = "-lm";
  cc_argv[k] = NULL;
  rc = bench_run_capture(cc_argv, NY_BENCH_TIMEOUT_SEC, capture);
done:
  if (rc == 0 && compile_ms_out && build_start_ms > 0.0)
    *compile_ms_out = now_ms() - build_start_ms;
  if (rc != 0 && note && note_cap && !note[0]) {
    char *diagnostic = capture[0] ? read_small_file(capture) : NULL;
    if (diagnostic && *diagnostic) {
      size_t len = strcspn(diagnostic, "\r\n");
      if (len >= note_cap)
        len = note_cap - 1;
      memcpy(note, diagnostic, len);
      note[len] = '\0';
    } else {
      snprintf(note, note_cap, "%s build exited with status %d",
               kind == BENCH_C_COMPILER_NYC
                   ? "NYC/assembler/linker"
                   : (kind == BENCH_C_COMPILER_GCC ? "GCC" : "C compiler"),
               rc);
    }
    free(diagnostic);
  }
  remove(src_tmp);
  if (assembly[0])
    remove(assembly);
  if (capture[0])
    remove(capture);
  return rc == 0;
}

static int run_bench_c_wrapper_selftest(void) {
  static const struct {
    const char *source;
    int expected;
  } cases[] = {
      {"#include <stdio.h>\nint main(void) { puts(\"checksum=178\"); }\n", 0},
      {"int main(void) { const char *s = \"}\\\"{\"; /* } */ "
       "char c = '}'; // {\nif (s[0] != c) { return 9; } }\n", 0},
      {"int main(void) { return 7; }\n", 7},
      {"int main(int argc, char **argv) { if (argc == 1 && argv[0]) "
       "{ return 3; } }\n", 3},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    char exe[PATH_MAX], capture[PATH_MAX], note[192] = {0};
    snprintf(exe, sizeof(exe), "%s/ny-bench-wrapper-%ld-%lu",
             nyt_temp_dir(), (long)getpid(), bench_next_temp_id());
    if (make_test_capture_path(capture, sizeof(capture), "bench-wrapper") < 0)
      return 1;
    bool built = bench_compile_c(cases[i].source, exe, "O3", NULL, NULL,
                                 BENCH_C_COMPILER_HOST, NULL, note,
                                 sizeof(note));
    char *argv[] = {exe, NULL};
    int rc = built ? bench_run_capture(argv, NY_BENCH_TIMEOUT_SEC, capture)
                   : -1;
    remove(exe);
    remove(capture);
    if (rc != cases[i].expected) {
      fprintf(stderr, "benchmark C wrapper case %zu: rc=%d expected=%d %s\n",
              i, rc, cases[i].expected, note);
      return 1;
    }
  }
  fprintf(stderr, "benchmark C wrapper selftest: passed\n");
  return 0;
}

static int bench_size_result(const char *validated, size_t *out) {
  if (validated[0] == '0' && validated[1] == '\0')
    return 0;
  if (validated[0] == '1' && validated[1] == '\n') {
    char *end = NULL;
    errno = 0;
    unsigned long long value = strtoull(validated + 2, &end, 10);
    if (errno == 0 && end != validated + 2 && *end == '\0' &&
        value <= (unsigned long long)SIZE_MAX) {
      *out = (size_t)value;
      return 1;
    }
  }
  return -1;
}

static int bench_parse_size_value_c(const char *text, const char *key,
                                    size_t *out) {
  if (!text || !key || !*key || !out)
    return 0;
  const char *p = strstr(text, key);
  if (!p)
    return 0;
  p += strlen(key);
  if (!isdigit((unsigned char)*p))
    return 0;
  errno = 0;
  char *end = NULL;
  unsigned long long value = strtoull(p, &end, 10);
  if (errno != 0 || end == p || value > (unsigned long long)SIZE_MAX)
    return 0;
  *out = (size_t)value;
  return 1;
}

static int bench_parse_size_value(const char *text, const char *key,
                                  size_t *out) {
  if (!text || !key || !*key || !out)
    return 0;
  size_t value = 0;
  int ok = bench_parse_size_value_c(text, key, &value);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    char max_s[32];
    snprintf(max_s, sizeof(max_s), "%zu", (size_t)SIZE_MAX);
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = ok ? fprintf(reference, "1\n%zu\n", value) > 0
                       : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, text) && ny_read_field(batch, key) &&
          ny_read_field(batch, max_s))
        validated = ny_read_verified(batch, "bench-size-value", reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        int result = bench_size_result(validated, out);
        free(validated);
        if (result >= 0)
          return result;
      }
    } else {
      if (reference)
        fclose(reference);
      if (batch)
        fclose(batch);
    }
  }
#endif
  if (ok)
    *out = value;
  return ok;
}

/*
 * Parse key=value from one named report line so repeated field names such as
 * spilled=/reloads= can be attributed to the intended metric family.
 */
static int bench_parse_report_size_c(const char *text,
                                     const char *line_prefix, const char *key,
                                     size_t *out) {
  if (!text || !line_prefix || !*line_prefix || !key || !*key || !out)
    return 0;
  const char *line = text;
  size_t prefix_len = strlen(line_prefix);
  while (line && *line) {
    const char *next = strchr(line, '\n');
    size_t line_len = next ? (size_t)(next - line) : strlen(line);
    if (line_len >= prefix_len && strncmp(line, line_prefix, prefix_len) == 0) {
      const char *p = line + prefix_len;
      const char *end_line = line + line_len;
      size_t key_len = strlen(key);
      while (p < end_line) {
        const char *hit = strstr(p, key);
        if (!hit || hit >= end_line || hit + key_len > end_line)
          break;
        if ((hit == line || isspace((unsigned char)hit[-1])) &&
            hit + key_len < end_line && isdigit((unsigned char)hit[key_len])) {
          errno = 0;
          char *end = NULL;
          unsigned long long value = strtoull(hit + key_len, &end, 10);
          if (errno == 0 && end != hit + key_len && end <= end_line &&
              value <= (unsigned long long)SIZE_MAX) {
            *out = (size_t)value;
            return 1;
          }
        }
        p = hit + key_len;
      }
      return 0;
    }
    line = next ? next + 1 : NULL;
  }
  return 0;
}

static int bench_parse_report_size(const char *text, const char *line_prefix,
                                   const char *key, size_t *out) {
  if (!text || !line_prefix || !*line_prefix || !key || !*key || !out)
    return 0;
  size_t value = 0;
  int ok = bench_parse_report_size_c(text, line_prefix, key, &value);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    char max_s[32];
    snprintf(max_s, sizeof(max_s), "%zu", (size_t)SIZE_MAX);
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = ok ? fprintf(reference, "1\n%zu\n", value) > 0
                       : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, text) &&
          ny_read_field(batch, line_prefix) && ny_read_field(batch, key) &&
          ny_read_field(batch, max_s))
        validated = ny_read_verified(batch, "bench-report-size", reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        int result = bench_size_result(validated, out);
        free(validated);
        if (result >= 0)
          return result;
      }
    } else {
      if (reference)
        fclose(reference);
      if (batch)
        fclose(batch);
    }
  }
#endif
  if (ok)
    *out = value;
  return ok;
}

static int bench_runtime_counters_requested(void) {
  const char *v = getenv("NYTRIX_BENCH_RUNTIME_COUNTERS");
  if (!v || !*v)
    return 0;
  return strcmp(v, "0") != 0 && strcmp(v, "false") != 0 &&
         strcmp(v, "off") != 0;
}

/*
 * Counter-only executions must agree with the measured kernel before their
 * telemetry is attributed to it. Missing checksums are invalid when timing
 * samples established one.
 */
static bool bench_counter_checksum_matches(const char *out,
                                           bench_stats_t *stats) {
  if (!stats->checksum_seen)
    return true;
  char checksum[sizeof(stats->checksum)];
  if (!bench_parse_marker(out, "checksum=", checksum, sizeof(checksum)) ||
      strcmp(checksum, stats->checksum) != 0) {
    stats->checksum_consistent = 0;
    return false;
  }
  return true;
}

/*
 * `perf stat -r` runs a binary repeatedly. Validate each execution, rather
 * than accepting only the first checksum as the regular one-run path does.
 */
static bool bench_isolate_checksums_match_c(const char *out,
                                           const bench_stats_t *stats) {
  if (!out || !stats || !stats->checksum_seen)
    return false;
  size_t checks = 0;
  const char *cursor = out;
  while ((cursor = strstr(cursor, "checksum=")) != NULL) {
    cursor += strlen("checksum=");
    while (*cursor == ' ' || *cursor == '\t')
      ++cursor;
    const char *end = cursor;
    while (*end && !isspace((unsigned char)*end))
      ++end;
    size_t len = (size_t)(end - cursor);
    if (len == 0 || len != strlen(stats->checksum) ||
        memcmp(cursor, stats->checksum, len) != 0)
      return false;
    ++checks;
    cursor = end;
  }
  return checks == (size_t)bench_isolate_perf_runs;
}

static bool bench_isolate_checksums_match(const char *out,
                                         const bench_stats_t *stats) {
  if (!out || !stats || !stats->checksum_seen)
    return false;
  bool ok = bench_isolate_checksums_match_c(out, stats);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    char runs_s[32];
    snprintf(runs_s, sizeof(runs_s), "%d", bench_isolate_perf_runs);
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written =
          ok ? fputs("1\n", reference) >= 0 : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, out) &&
          ny_read_field(batch, stats->checksum) &&
          ny_read_field(batch, runs_s))
        validated = ny_read_verified(batch, "bench-isolate-checksums",
                                     reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        if (validated[0] == '1' && validated[1] == '\0')
          ok = true;
        else if (validated[0] == '0' && validated[1] == '\0')
          ok = false;
        free(validated);
        return ok;
      }
    } else {
      if (reference)
        fclose(reference);
      if (batch)
        fclose(batch);
    }
  }
#endif
  return ok;
}

static void bench_measure_runtime_counters(const char *exe_path,
                                           int timeout_sec,
                                           bench_stats_t *stats) {
  if (!exe_path || !stats || !bench_runtime_counters_requested())
    return;
  char capture_path[PATH_MAX];
  if (make_test_capture_path(capture_path, sizeof(capture_path),
                             "bench-runtime-counters") < 0)
    return;
  const char *old_env = getenv("NYTRIX_REPORT_RUNTIME_COUNTERS");
  char *saved_env = old_env ? strdup(old_env) : NULL;
  ny_setenv("NYTRIX_REPORT_RUNTIME_COUNTERS", "1", 1);
  char *argv[] = {(char *)exe_path, NULL};
  int rc = bench_run_capture(argv, timeout_sec, capture_path);
  if (saved_env) {
    ny_setenv("NYTRIX_REPORT_RUNTIME_COUNTERS", saved_env, 1);
    free(saved_env);
  } else {
    ny_unsetenv("NYTRIX_REPORT_RUNTIME_COUNTERS");
  }
  char *out = read_small_file(capture_path);
  remove(capture_path);
  if (rc != 0 || !out || !bench_counter_checksum_matches(out, stats)) {
    free(out);
    return;
  }
  size_t allocs = 0, reallocs = 0;
  int seen =
      bench_parse_report_size(out, "ny_runtime_counters ", "alloc=", &allocs) |
      bench_parse_report_size(out, "ny_runtime_counters ",
                              "realloc=", &reallocs);
  if (seen) {
    stats->runtime_alloc_count = allocs;
    stats->runtime_realloc_count = reallocs;
    stats->runtime_counters_seen = 1;
  }
  free(out);
}

static int bench_hw_counters_requested(void) {
  const char *v = getenv("NYTRIX_BENCH_HW_COUNTERS");
  if (!v || !*v)
    return 0;
  return strcmp(v, "0") != 0 && strcmp(v, "false") != 0 &&
         strcmp(v, "off") != 0;
}

/*
 * Preserve the disassembly of the exact linked executable measured by perf.
 * The ordinary benchmark path does not generate these potentially large files.
 */
static void bench_isolate_linked_asm(const char *exe_path,
                                    const char *route, int timeout_sec) {
  if (!bench_isolate_dir[0] || !exe_path || !route ||
      !test_command_available("objdump"))
    return;
  char path[PATH_MAX];
  if (snprintf(path, sizeof(path), "%s/%s-linked.asm",
               bench_isolate_dir, route) >= (int)sizeof(path))
    return;
  char *argv[] = {"objdump", "-d", "-M", "intel", "--no-show-raw-insn",
                  (char *)exe_path, NULL};
  if (bench_run_capture(argv, timeout_sec, path) != 0)
    remove(path);
}

static void bench_isolate_source(const char *name, const char *source) {
  if (!bench_isolate_dir[0] || !name || !source)
    return;
  char path[PATH_MAX];
  if (snprintf(path, sizeof(path), "%s/%s", bench_isolate_dir, name) <
      (int)sizeof(path))
    (void)shape_write_tree_file(path, source);
}

static int bench_parse_perf_counter_c(const char *text, const char *event,
                                      uint64_t *out) {
  if (!text || !event || !*event || !out)
    return 0;
  const char *line = text;
  while (line && *line) {
    const char *next = strchr(line, '\n');
    size_t line_len = next ? (size_t)(next - line) : strlen(line);
    /*
     * perf may qualify an event (cycles:u, instructions:k). Match its
     * name and accept the modifier separator as well as the CSV comma.
     */
    char event_name[128];
    size_t event_len = strlen(event);
    if (event_len < 2 || event_len >= sizeof(event_name))
      return 0;
    memcpy(event_name, event, event_len - 1);
    event_name[event_len - 1] = '\0';
    const char *hit = strstr(line, event_name);
    if (hit && hit + event_len - 1 < line + line_len &&
        (hit[event_len - 1] == ',' || hit[event_len - 1] == ':')) {
      const char *p = line;
      while (p < line + line_len && isspace((unsigned char)*p))
        ++p;
      if (p < line + line_len && isdigit((unsigned char)*p)) {
        errno = 0;
        char *end = NULL;
        unsigned long long value = strtoull(p, &end, 10);
        if (errno == 0 && end != p) {
          *out = (uint64_t)value;
          return 1;
        }
      }
    }
    line = next ? next + 1 : NULL;
  }
  return 0;
}

static int bench_parse_perf_counter(const char *text, const char *event,
                                    uint64_t *out) {
  if (!text || !event || !*event || !out)
    return 0;
  uint64_t value = 0;
  int ok = bench_parse_perf_counter_c(text, event, &value);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = ok ? fprintf(reference, "1\n%" PRIu64 "\n", value) > 0
                       : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, text) && ny_read_field(batch, event))
        validated = ny_read_verified(batch, "bench-perf-counter", reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        if (validated[0] == '0' && validated[1] == '\0') {
          free(validated);
          return 0;
        }
        if (validated[0] == '1' && validated[1] == '\n') {
          char *end = NULL;
          errno = 0;
          unsigned long long v = strtoull(validated + 2, &end, 10);
          if (errno == 0 && end != validated + 2 && *end == '\0') {
            *out = (uint64_t)v;
            free(validated);
            return 1;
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
  if (ok)
    *out = value;
  return ok;
}

static void bench_measure_hw_counters(const char *exe_path, int timeout_sec,
                                      bench_stats_t *stats,
                                      const char *route) {
#if defined(__linux__)
  if (!exe_path || !stats || !bench_hw_counters_requested() ||
      !test_command_available("perf"))
    return;
  char capture_path[PATH_MAX];
  const bool isolate = bench_isolate_dir[0] && route && *route;
  if (isolate) {
    if (snprintf(capture_path, sizeof(capture_path), "%s/%s-perf.log",
                 bench_isolate_dir, route) >= (int)sizeof(capture_path))
      return;
  } else if (make_test_capture_path(capture_path, sizeof(capture_path),
                                    "bench-perf-stat") < 0) {
    return;
  }
  char repeat_arg[16];
  snprintf(repeat_arg, sizeof(repeat_arg), "%d",
           isolate ? bench_isolate_perf_runs : 1);
  char *argv[] = {"perf", "stat", "--no-big-num", "-x,", "-r",
                  repeat_arg, "-e",
                  isolate ? "cycles:u,instructions:u,branches:u,branch-misses:u,L1-dcache-load-misses:u"
                          : "cycles,instructions,branches,branch-misses,cache-misses",
                  "--", (char *)exe_path, NULL};
  int perf_timeout = isolate
                         ? (timeout_sec > 3600 / bench_isolate_perf_runs
                                ? 3600
                                : timeout_sec * bench_isolate_perf_runs)
                         : timeout_sec;
  int rc = bench_run_capture(argv, perf_timeout, capture_path);
  char *out = read_small_file(capture_path);
  if (!isolate)
    remove(capture_path);
  if (rc != 0 || !out || !bench_counter_checksum_matches(out, stats) ||
      (isolate && !bench_isolate_checksums_match(out, stats))) {
    free(out);
    return;
  }
  int seen = 0;
  seen |= bench_parse_perf_counter(out, isolate ? ",cycles:u," : ",cycles,",
                                   &stats->hw_cycles);
  seen |=
      bench_parse_perf_counter(out, isolate ? ",instructions:u," : ",instructions,",
                               &stats->hw_instructions);
  seen |= bench_parse_perf_counter(out, isolate ? ",branches:u," : ",branches,",
                                   &stats->hw_branches);
  seen |= bench_parse_perf_counter(out, isolate ? ",branch-misses:u," : ",branch-misses,",
                                   &stats->hw_branch_misses);
  if (isolate)
    seen |= bench_parse_perf_counter(out, ",L1-dcache-load-misses:u,",
                                     &stats->hw_l1_dcache_load_misses);
  else
    seen |= bench_parse_perf_counter(out, ",cache-misses,",
                                     &stats->hw_cache_misses);
  stats->hw_counters_seen = seen;
  free(out);
#else
  (void)exe_path;
  (void)timeout_sec;
  (void)stats;
  (void)route;
#endif
}

/*
 * One report-only compile after timing samples records native static-island
 * facts and, when applicable, actual machine-code bytes. It does not
 * contaminate the measured compile/runtime samples.
 *
 * Join a compiler argv into one copy-pasteable command line for bench
 * reports.  Informational: space-joined without quoting, which is lossless
 * for the bench's own temp-path and flag vocabulary.
 */
static void bench_join_argv(char *dst, size_t cap, char *const *argv) {
  if (!dst || cap == 0)
    return;
  dst[0] = '\0';
  size_t used = 0;
  for (size_t i = 0; argv && argv[i]; ++i) {
    const char *sep = i ? " " : "";
    int n = snprintf(dst + used, cap - used, "%s%s", sep, argv[i]);
    if (n < 0 || (size_t)n >= cap - used)
      break;
    used += (size_t)n;
  }
}

static void bench_measure_ny_code_size(const char *bin, const char *ny_path,
                                       const char *opt_level, const char *tier,
                                       const char *engine, const char *target,
                                       bool force_native_report,
                                       int timeout_sec, bench_stats_t *stats) {
  if (!bin || !ny_path || !stats)
    return;
  bool native_report =
      engine && (strcmp(engine, "aot") == 0 || strcmp(engine, "native") == 0);
  /*
   * Counter collectors execute the output. Native-only -o emits a relocatable
   * object, so use the existing linked native-backend AOT route for this
   * optional report compile. Timed samples remain unchanged.
   */
  bool executable_report =
      bench_hw_counters_requested() || bench_runtime_counters_requested();
  bool llvm_counter_report =
      target && strcmp(target, "llvm") == 0 && bench_hw_counters_requested();
  if (!native_report && !force_native_report && !llvm_counter_report)
    return;

  char report_path[PATH_MAX];
  char output_path[PATH_MAX];
  char capture_path[PATH_MAX];
  if (make_test_capture_path(report_path, sizeof(report_path),
                             "bench-size-report") < 0 ||
      make_test_capture_path(output_path, sizeof(output_path),
                             "bench-size-bin") < 0 ||
      make_test_capture_path(capture_path, sizeof(capture_path),
                             "bench-size-log") < 0)
    return;
  remove(report_path);
  remove(output_path);

  char report_arg[PATH_MAX + 32];
  snprintf(report_arg, sizeof(report_arg), "--native-tier-report=%s",
           report_path);
  bool tier_report_supported = !target || strcmp(target, "llvm") != 0;
  char *argv[28];
  int k = 0;
  argv[k++] = (char *)bin;
  if (tier && *tier && strcmp(tier, "opt") != 0)
    argv[k++] = (char *)tier;
  if (opt_level && *opt_level)
    argv[k++] = (char *)bench_opt_for(opt_level);
  if (engine && strcmp(engine, "native") == 0) {
    if (!executable_report)
      argv[k++] = "--native-only";
    if (target && *target) {
      argv[k++] = "--native-backend";
      argv[k++] = (char *)target;
    }
  } else if (target && *target) {
    argv[k++] = "--native-backend";
    argv[k++] = (char *)target;
  }
  if (bench_core_bc_path && *bench_core_bc_path) {
    argv[k++] = "--core-bc";
    argv[k++] = (char *)bench_core_bc_path;
  }
  if (tier_report_supported)
    argv[k++] = report_arg;
  argv[k++] = "-o";
  argv[k++] = output_path;
  argv[k++] = (char *)ny_path;
  argv[k] = NULL;
  bench_join_argv(stats->stats_argv, sizeof(stats->stats_argv), argv);

  size_t peak_rss_kb = 0;
  int rc =
      bench_run_capture_usage(argv, timeout_sec, capture_path, &peak_rss_kb);
  if (bench_isolate_dir[0]) {
    char *build_output = read_whole_file(capture_path);
    const char *route = target && strcmp(target, "llvm") == 0 ? "llvm" : "nyr";
    char filename[64];
    snprintf(filename, sizeof(filename), "%s-compile.log", route);
    bench_isolate_source(filename, build_output);
    free(build_output);
    if (rc != 0)
      nyt_warn("ny-test", "%s isolated AOT counter build failed (exit %d)",
               route, rc);
  }
  if (peak_rss_kb > 0) {
    stats->peak_compiler_rss_kb = peak_rss_kb;
    stats->peak_compiler_rss_seen = 1;
  }
  if (rc == 0) {
    char *report = read_small_file(report_path);
    size_t bytes = 0;
    if (report && bench_parse_size_value(report, "code_bytes=", &bytes)) {
      stats->code_bytes = bytes;
      stats->code_bytes_seen = 1;
    }
    if (report) {
      size_t spec_bytes = 0, spec_functions = 0, spec_max_bytes = 0;
      int spec_seen =
          bench_parse_report_size(report, "machine_lowering ",
                                  "specialization_code_bytes=", &spec_bytes) |
          bench_parse_report_size(
              report, "machine_lowering ",
              "specialization_code_functions=", &spec_functions) |
          bench_parse_report_size(
              report, "machine_lowering ",
              "specialization_max_function_bytes=", &spec_max_bytes);
      if (spec_seen) {
        stats->specialization_code_bytes = spec_bytes;
        stats->specialization_code_functions = spec_functions;
        stats->specialization_max_function_bytes = spec_max_bytes;
        stats->specialization_metrics_seen = 1;
      }
      size_t gpr_spills = 0, fpr_spills = 0, vec_spills = 0;
      size_t gpr_reloads = 0, fpr_reloads = 0, vec_reloads = 0;
      int facts_seen = 0;
#define BENCH_PARSE_FACT(field, key)                              \
  do {                                                            \
    size_t value = 0;                                             \
    if (bench_parse_report_size(report, "facts ", key, &value)) { \
      stats->field = value;                                       \
      facts_seen = 1;                                             \
    }                                                             \
  } while (0)
      BENCH_PARSE_FACT(runtime_calls, "runtime_calls=");
      BENCH_PARSE_FACT(dynamic_ops, "dynamic_ops=");
      BENCH_PARSE_FACT(tag_checks, "tag_checks=");
      BENCH_PARSE_FACT(box_unbox, "box_unbox=");
      BENCH_PARSE_FACT(heap_allocations, "heap_allocations=");
      BENCH_PARSE_FACT(bounds_checks, "bounds_checks=");
      BENCH_PARSE_FACT(direct_calls, "direct_calls=");
      BENCH_PARSE_FACT(indirect_calls, "indirect_calls=");
      BENCH_PARSE_FACT(unknown_effects, "unknown_effects=");
      BENCH_PARSE_FACT(alias_unresolved, "alias_unresolved=");
      BENCH_PARSE_FACT(vector_attempted, "vector_attempted=");
      BENCH_PARSE_FACT(vector_rejected, "vector_rejected=");
      BENCH_PARSE_FACT(vectorized, "vectorized=");
#undef BENCH_PARSE_FACT
      int spill_seen = bench_parse_report_size(report, "mach_regalloc ",
                                               "spilled=", &gpr_spills) |
                       bench_parse_report_size(report, "mach_fpr_regalloc ",
                                               "spilled=", &fpr_spills) |
                       bench_parse_report_size(report, "mach_vector_regalloc ",
                                               "spilled=", &vec_spills);
      int reload_seen = bench_parse_report_size(report, "mach_regalloc ",
                                                "reloads=", &gpr_reloads) |
                        bench_parse_report_size(report, "mach_fpr_regalloc ",
                                                "reloads=", &fpr_reloads) |
                        bench_parse_report_size(report, "mach_vector_regalloc ",
                                                "reloads=", &vec_reloads);
      if (spill_seen)
        stats->spills = gpr_spills + fpr_spills + vec_spills;
      if (reload_seen)
        stats->reloads = gpr_reloads + fpr_reloads + vec_reloads;
      {
        unsigned long long psp = 0, csp = 0, prl = 0, crl = 0;
        bench_spill_split_text(report, strlen(report), &psp, &csp, &prl, &crl);
        stats->program_spills = (size_t)psp;
        stats->core_spills = (size_t)csp;
        stats->program_reloads = (size_t)prl;
        stats->core_reloads = (size_t)crl;
      }
      stats->static_metrics_seen = facts_seen || spill_seen || reload_seen;
    }
    free(report);
  }
  if (rc == 0) {
    bench_measure_runtime_counters(output_path, timeout_sec, stats);
    bench_measure_hw_counters(output_path, timeout_sec, stats,
                              target && strcmp(target, "llvm") == 0 ? "llvm" : "nyr");
    bench_isolate_linked_asm(output_path,
                             target && strcmp(target, "llvm") == 0 ? "llvm" : "nyr",
                             timeout_sec);
  }
  remove(report_path);
  remove(output_path);
  remove(capture_path);
}

static bool bench_shape_has_static_budget(const char *shape_path) {
  static const char *const keys[] = {
      "max_ny_heap_allocations",
      "max_ny_runtime_calls",
      "max_ny_bounds_checks",
      "max_ny_indirect_calls",
      "max_ny_unknown_effects",
      "max_ny_alias_unresolved",
      "max_ny_spills",
      "max_ny_reloads",
      "max_ny_code_bytes",
      "max_ny_specialization_code_bytes",
      "max_ny_specialization_function_bytes",
      "max_ny_peak_compiler_rss_kb",
  };
  for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); ++i) {
    char *value = shape_meta_string(shape_path, keys[i]);
    if (value) {
      free(value);
      return true;
    }
  }
  return false;
}

/*
 * Run the Nytrix side of one bench fixture using the compiler's runtime phase
 * timer, then capture checksum and compile/optimization timings.
 */
static bench_stats_t bench_measure_ny(const char *bin, const char *shape_path,
                                      const char *opt_level, const char *tier,
                                      const char *engine, const char *target,
                                      int warmup, int runs, int timeout_sec) {
  char *ny_path = bench_materialize_ny(shape_path);
  if (!ny_path)
    return (bench_stats_t){.checksum_consistent = 1, .last_rc = 127};
  if (bench_isolate_dir[0]) {
    char *source_text = read_whole_file(ny_path);
    bench_isolate_source("fixture.ny", source_text);
    free(source_text);
  }
  char *argv[24];
  char jit_arg[32];
  int k = 0;
  argv[k++] = (char *)bin;
  if (tier && *tier && strcmp(tier, "opt") != 0)
    argv[k++] = (char *)tier;
  if (opt_level && *opt_level)
    argv[k++] = (char *)bench_opt_for(opt_level);
  bool native_jit = engine && strcmp(engine, "native") == 0;
  bool use_jit = engine && strcmp(engine, "aot") != 0 && !native_jit;
  if (native_jit) {
    argv[k++] = "--native-only";
    if (target && *target) {
      argv[k++] = "--native-backend";
      argv[k++] = (char *)target;
    }
  } else if (use_jit) {
    argv[k++] = "--jit";
    snprintf(jit_arg, sizeof(jit_arg), "--jit-engine=%s", engine);
    argv[k++] = jit_arg;
  } else if (target && *target) {
    argv[k++] = "--native-backend";
    argv[k++] = (char *)target;
  }
  if (bench_core_bc_path && *bench_core_bc_path) {
    argv[k++] = "--core-bc";
    argv[k++] = (char *)bench_core_bc_path;
  }
  argv[k++] = "-time";
  if (!use_jit)
    argv[k++] = "-run";
  argv[k++] = (char *)ny_path;
  argv[k] = NULL;
  bench_stats_t s =
      bench_measure_self_timed(argv, timeout_sec, warmup, runs, 1);
  bench_join_argv(s.compile_argv, sizeof(s.compile_argv), argv);
  bool static_budget = bench_shape_has_static_budget(shape_path);
  if (static_budget || test_env_truthy("NYTRIX_BENCH_CODE_METRICS") ||
      bench_hw_counters_requested() || bench_runtime_counters_requested())
    bench_measure_ny_code_size(bin, ny_path, opt_level, tier, engine, target,
                               static_budget, timeout_sec, &s);
  if (getenv("NYTRIX_TEST_SHOW_MATERIALIZED") &&
      strcmp(getenv("NYTRIX_TEST_SHOW_MATERIALIZED"), "0") != 0) {
    fprintf(stderr, "[materialized] %s\n", ny_path);
  } else {
    bench_remove_materialized(ny_path);
  }
  free(ny_path);
  return s;
}

/*
 * Build the leading Nytrix compiler argv given bench settings
 * (opt/tier/backend). Appends the file path and trailing flags separately by
 * callers.
 */
static int bench_ny_argv(char *argv[], const char *bin, const char *opt_level,
                         const char *tier, const char *engine,
                         const char *target) {
  static char jit_arg[32];
  int k = 0;
  argv[k++] = (char *)bin;
  if (tier && *tier && strcmp(tier, "opt") != 0)
    argv[k++] = (char *)tier;
  if (opt_level && *opt_level)
    argv[k++] = (char *)bench_opt_for(opt_level);
  bool native_jit = engine && strcmp(engine, "native") == 0;
  if (native_jit) {
    argv[k++] = "--native-only";
    if (target && *target) {
      argv[k++] = "--native-backend";
      argv[k++] = (char *)target;
    }
  } else if (engine && strcmp(engine, "aot") != 0) {
    argv[k++] = "--jit";
    snprintf(jit_arg, sizeof(jit_arg), "--jit-engine=%s", engine);
    argv[k++] = jit_arg;
  } else if (target && *target) {
    argv[k++] = "--native-backend";
    argv[k++] = (char *)target;
  }
  if (bench_core_bc_path && *bench_core_bc_path) {
    argv[k++] = "--core-bc";
    argv[k++] = (char *)bench_core_bc_path;
  }
  return k;
}

/*
 * Run one diagnostic compile.  The bench (opt/tier/backend) and `extra` flags
 * precede the input file, since they are compiler options rather than program
 * arguments.  Captures stdout+stderr to one temp file.  Returns the joined
 * output as a heap string or NULL.
 */
static void bench_print_mixed_disassembly(const char *mixed) {
  if (!mixed)
    return;
  while (*mixed) {
    const char *eol = strchr(mixed, '\n');
    size_t len = eol ? (size_t)(eol - mixed + 1) : strlen(mixed);
    if (len > 1 || mixed[0] != '\n')
      fwrite(mixed, 1, len, stdout);
    if (!eol)
      break;
    mixed = eol + 1;
  }
}

static char *bench_diag_capture(const char *bin, const char *opt_level,
                                const char *tier, const char *engine,
                                const char *target, char *const extra[],
                                const char *ny_path, int *status) {
  if (status)
    *status = -1;
  char *argv[40];
  int k = bench_ny_argv(argv, bin, opt_level, tier, engine, target);
  /*
   * Opt-in source-focused tracing is limited to these extra diagnostic
   * compiles.
   */
  const char *bench_ny_verbose = getenv("NYTRIX_BENCH_NY_VERBOSE");
  if (bench_ny_verbose && !strcmp(bench_ny_verbose, "6"))
    argv[k++] = "-vvvvvv";
  for (int i = 0; extra && extra[i]; i++) {
    if (k < 38)
      argv[k++] = extra[i];
  }
  argv[k++] = (char *)ny_path;
  argv[k] = NULL;
  char tmp[PATH_MAX];
  if (make_test_capture_path(tmp, sizeof(tmp), "benchdiag") < 0)
    return NULL;
  int rc = bench_run_capture(argv, NY_BENCH_TIMEOUT_SEC, tmp);
  char *out = read_whole_file(tmp);
  remove(tmp);
  if (status)
    *status = rc;
  return out;
}

static bool bench_test_asm_function(const char *line, size_t line_len,
                                    char *name, size_t name_cap) {
  static const char global_prefix[] = ".globl";
  if (!line || !name)
    return false;
  const char *end_line = line + line_len;
  while (line < end_line && (*line == ' ' || *line == '\t'))
    ++line;
  if ((size_t)(end_line - line) <= sizeof(global_prefix) - 1 ||
      memcmp(line, global_prefix, sizeof(global_prefix) - 1) != 0)
    return false;
  const char *start = line + sizeof(global_prefix) - 1;
  while (start < end_line && (*start == ' ' || *start == '\t'))
    ++start;
  const char *end = start;
  while (end < end_line && *end != ' ' && *end != '\t' && *end != '\r' &&
         *end != '\n' && *end != ',')
    ++end;
  size_t len = (size_t)(end - start);
  static const char symbol_prefix[] = "ny_fn_";
  static const char core_prefix[] = "ny_fn_core.";
  if (len <= sizeof(symbol_prefix) - 1 || len >= name_cap ||
      memcmp(start, symbol_prefix, sizeof(symbol_prefix) - 1) != 0 ||
      (len >= sizeof(core_prefix) - 1 &&
       memcmp(start, core_prefix, sizeof(core_prefix) - 1) == 0))
    return false;
  memcpy(name, start, len);
  name[len] = '\0';
  return true;
}

static bool bench_test_asm_size(const char *line, size_t line_len,
                                const char *name) {
  static const char size_prefix[] = ".size";
  const char *end_line = line + line_len;
  while (line < end_line && (*line == ' ' || *line == '\t'))
    ++line;
  if ((size_t)(end_line - line) <= sizeof(size_prefix) - 1 ||
      memcmp(line, size_prefix, sizeof(size_prefix) - 1) != 0)
    return false;
  const char *start = line + sizeof(size_prefix) - 1;
  while (start < end_line && (*start == ' ' || *start == '\t'))
    ++start;
  size_t name_len = name ? strlen(name) : 0;
  return name_len && (size_t)(end_line - start) > name_len &&
         memcmp(start, name, name_len) == 0 &&
         (start[name_len] == ',' || start[name_len] == ' ' ||
          start[name_len] == '\t');
}

#if defined(__linux__) || defined(__ELF__)
#include <elf.h>
#endif

extern const char *nyr_internal_x64_disasm(const unsigned char *b, int64_t n,
                                           int64_t base);

static bool bench_is_reg_word(const char *w, size_t len) {
  if (len < 2 || len > 5)
    return false;
  if (*w == '%') {
    w++;
    len--;
  }
  if (len == 3 && memcmp(w, "rip", 3) == 0)
    return true;
  if (len == 3 && (w[0] == 'r' || w[0] == 'e') &&
      (memcmp(w + 1, "ax", 2) == 0 || memcmp(w + 1, "bx", 2) == 0 ||
       memcmp(w + 1, "cx", 2) == 0 || memcmp(w + 1, "dx", 2) == 0 ||
       memcmp(w + 1, "si", 2) == 0 || memcmp(w + 1, "di", 2) == 0 ||
       memcmp(w + 1, "bp", 2) == 0 || memcmp(w + 1, "sp", 2) == 0))
    return true;
  if (len == 2 && (memcmp(w, "ax", 2) == 0 || memcmp(w, "bx", 2) == 0 ||
                   memcmp(w, "cx", 2) == 0 || memcmp(w, "dx", 2) == 0 ||
                   memcmp(w, "si", 2) == 0 || memcmp(w, "di", 2) == 0 ||
                   memcmp(w, "bp", 2) == 0 || memcmp(w, "sp", 2) == 0 ||
                   memcmp(w, "al", 2) == 0 || memcmp(w, "bl", 2) == 0 ||
                   memcmp(w, "cl", 2) == 0 || memcmp(w, "dl", 2) == 0 ||
                   memcmp(w, "ah", 2) == 0 || memcmp(w, "bh", 2) == 0 ||
                   memcmp(w, "ch", 2) == 0 || memcmp(w, "dh", 2) == 0))
    return true;
  if (w[0] == 'r' && len >= 2 && len <= 4 && isdigit((unsigned char)w[1]))
    return true;
  if ((w[0] == 'x' || w[0] == 'y' || w[0] == 'z') && len >= 4 && w[1] == 'm' &&
      w[2] == 'm')
    return true;
  return false;
}

static const char *bench_mnemonic_color(const char *m, size_t len) {
  if (len == 0)
    return "\033[1;37m";
  if (m[0] == 'j')
    return "\033[1;33m";
  if (len >= 4 && memcmp(m, "call", 4) == 0)
    return "\033[1;35m";
  if ((len >= 3 && memcmp(m, "ret", 3) == 0) ||
      (len == 5 && memcmp(m, "leave", 5) == 0) ||
      (len == 7 && memcmp(m, "syscall", 7) == 0))
    return "\033[1;31m";
  return "\033[1;37m";
}

static void bench_print_native_disassembly_full(const char *disasm) {
  if (!disasm || !*disasm)
    return;
  int color = nyt_color_enabled();
  const char *p = disasm;

  while (*p) {
    const char *eol = strchr(p, '\n');
    size_t len = eol ? (size_t)(eol - p) : strlen(p);
    while (len > 0 && p[len - 1] == '\r')
      len--;

    if (len == 0) {
      fputc('\n', stdout);
      p = eol ? eol + 1 : p + len;
      continue;
    }

    if (p[0] == '<' ||
        (len > 1 && p[0] != ' ' && p[0] != '\t' && p[len - 1] == ':')) {
      if (color)
        printf("%s%.*s%s\n", "\033[1;32m", (int)len, p, "\033[0m");
      else
        printf("%.*s\n", (int)len, p);
      p = eol ? eol + 1 : p + len;
      continue;
    }

    const char *sym_start = (const char *)memchr(p, '<', len);
    if (sym_start && sym_start > p && p[len - 1] == ':') {
      if (color)
        printf("%s%.*s%s\n", "\033[1;32m", (int)len, p, "\033[0m");
      else
        printf("%.*s\n", (int)len, p);
      p = eol ? eol + 1 : p + len;
      continue;
    }

    const char *cur = p;
    const char *end = p + len;
    while (cur < end && (*cur == ' ' || *cur == '\t'))
      cur++;

    const char *colon = (const char *)memchr(cur, ':', (size_t)(end - cur));
    if (!colon || colon >= end) {
      printf("%.*s\n", (int)len, p);
      p = eol ? eol + 1 : p + len;
      continue;
    }

    size_t addr_len = (size_t)(colon - cur);
    const char *after_colon = colon + 1;
    while (after_colon < end && (*after_colon == ' ' || *after_colon == '\t'))
      after_colon++;

    if (!color) {
      printf("%.*s\n", (int)len, p);
      p = eol ? eol + 1 : p + len;
      continue;
    }

    fwrite(p, 1, (size_t)(cur - p), stdout);
    printf("\033[36m%.*s:\033[0m", (int)addr_len, cur);

    const char *mnem_start = after_colon;
    printf("  ");

    const char *mnem_end = mnem_start;
    while (mnem_end < end && *mnem_end != ' ' && *mnem_end != '\t')
      mnem_end++;
    size_t mlen = (size_t)(mnem_end - mnem_start);
    const char *mclr = bench_mnemonic_color(mnem_start, mlen);
    printf("%s%.*s\033[0m", mclr, (int)mlen, mnem_start);

    const char *op_cur = mnem_end;
    while (op_cur < end && (*op_cur == ' ' || *op_cur == '\t')) {
      fputc(*op_cur, stdout);
      op_cur++;
    }

    while (op_cur < end) {
      if (*op_cur == '#' || *op_cur == ';') {
        printf("\033[90;3m%.*s\033[0m", (int)(end - op_cur), op_cur);
        break;
      }
      if (*op_cur == '<') {
        const char *cl =
            (const char *)memchr(op_cur, '>', (size_t)(end - op_cur));
        size_t slen = cl ? (size_t)(cl + 1 - op_cur) : (size_t)(end - op_cur);
        printf("\033[32m%.*s\033[0m", (int)slen, op_cur);
        op_cur += slen;
        continue;
      }
      if (isalpha((unsigned char)*op_cur) || *op_cur == '%' || *op_cur == '_') {
        const char *w_start = op_cur;
        while (op_cur < end && (isalnum((unsigned char)*op_cur) ||
                                *op_cur == '_' || *op_cur == '%'))
          op_cur++;
        size_t w_len = (size_t)(op_cur - w_start);
        if (bench_is_reg_word(w_start, w_len)) {
          printf("\033[36m%.*s\033[0m", (int)w_len, w_start);
        } else if (w_len >= 3 && (memcmp(w_start, "ptr", 3) == 0 ||
                                  memcmp(w_start, "qword", 5) == 0 ||
                                  memcmp(w_start, "dword", 5) == 0 ||
                                  memcmp(w_start, "word", 4) == 0 ||
                                  memcmp(w_start, "byte", 4) == 0)) {
          printf("\033[90m%.*s\033[0m", (int)w_len, w_start);
        } else {
          fwrite(w_start, 1, w_len, stdout);
        }
        continue;
      }
      if (isdigit((unsigned char)*op_cur) ||
          (*op_cur == '$' && op_cur + 1 < end &&
           (isdigit((unsigned char)op_cur[1]) || op_cur[1] == '-')) ||
          ((*op_cur == '-' || *op_cur == '+') && op_cur + 1 < end &&
           isdigit((unsigned char)op_cur[1]))) {
        const char *n_start = op_cur;
        if (*op_cur == '$')
          op_cur++;
        if (op_cur < end && (*op_cur == '-' || *op_cur == '+'))
          op_cur++;
        if (op_cur + 1 < end && op_cur[0] == '0' &&
            (op_cur[1] == 'x' || op_cur[1] == 'X')) {
          op_cur += 2;
          while (op_cur < end && isxdigit((unsigned char)*op_cur))
            op_cur++;
        } else {
          while (op_cur < end && isdigit((unsigned char)*op_cur))
            op_cur++;
        }
        printf("\033[33m%.*s\033[0m", (int)(op_cur - n_start), n_start);
        continue;
      }
      fputc(*op_cur, stdout);
      op_cur++;
    }
    fputc('\n', stdout);
    p = eol ? eol + 1 : p + len;
  }
}

/*
 * Keep the full listing as the default. A terminal-only budget is useful
 * for copying many benchmarks into a bounded log; the report and oracle
 * always consume the original, uncapped listing.
 */
static size_t bench_asm_line_count(const char *s) {
  size_t n = 0;
  while (s && *s) {
    ++n;
    const char *eol = strchr(s, '\n');
    if (!eol)
      break;
    s = eol + 1;
  }
  return n;
}

static const char *bench_asm_skip_lines(const char *s, size_t n) {
  while (*s && n--) {
    const char *eol = strchr(s, '\n');
    s = eol ? eol + 1 : s + strlen(s);
  }
  return s;
}

static void bench_print_native_disassembly(const char *disasm) {
  if (!disasm || !*disasm)
    return;
  const char *env = getenv("NYTRIX_BENCH_ASM_MAX_LINES");
  char *end = NULL;
  unsigned long long limit = env && isdigit((unsigned char)*env)
                                 ? strtoull(env, &end, 10) : 0;
  if (!limit || !end || *end || limit > SIZE_MAX) {
    bench_print_native_disassembly_full(disasm);
    return;
  }
  size_t budget = (size_t)limit;
  size_t total = bench_asm_line_count(disasm);
  if (total <= budget) {
    bench_print_native_disassembly_full(disasm);
    return;
  }
  size_t head = budget / 2, tail = budget - head - 1;
  const char *head_end = bench_asm_skip_lines(disasm, head);
  const char *tail_start = bench_asm_skip_lines(disasm, total - tail);
  size_t prefix_len = (size_t)(head_end - disasm);
  char *prefix = malloc(prefix_len + 1);
  if (!prefix) {
    bench_print_native_disassembly_full(disasm);
    return;
  }
  memcpy(prefix, disasm, prefix_len);
  prefix[prefix_len] = 0;
  bench_print_native_disassembly_full(prefix);
  free(prefix);
  printf("    ... [%zu of %zu assembly lines omitted; "
         "terminal budget only, oracle uses full listing]\n",
         total - head - tail, total);
  bench_print_native_disassembly_full(tail_start);
}

#if defined(__linux__) || defined(__ELF__)
static bool bench_elf_range(uint64_t off, uint64_t len, size_t size) {
  return off <= size && len <= size - off;
}

static void bench_elf_reloc_note(char *note, size_t cap,
                                 const unsigned char *bytes, size_t size,
                                 const Elf64_Ehdr *eh, const Elf64_Shdr *sections,
                                 const bool *sorted,
                                 const Elf64_Sym *fn, uint64_t addr,
                                 uint64_t length) {
  size_t used = 0;
  for (size_t i = 0; i < eh->e_shnum; ++i) {
    const Elf64_Shdr *rs = &sections[i];
    if (rs->sh_type != SHT_RELA || rs->sh_info != fn->st_shndx ||
        rs->sh_link >= eh->e_shnum || rs->sh_entsize != sizeof(Elf64_Rela) ||
        !bench_elf_range(rs->sh_offset, rs->sh_size, size))
      continue;
    const Elf64_Shdr *ss = &sections[rs->sh_link];
    if (ss->sh_link >= eh->e_shnum || ss->sh_entsize != sizeof(Elf64_Sym) ||
        !bench_elf_range(ss->sh_offset, ss->sh_size, size))
      continue;
    const Elf64_Shdr *st = &sections[ss->sh_link];
    if (!bench_elf_range(st->sh_offset, st->sh_size, size))
      continue;
    const Elf64_Rela *rels = (const Elf64_Rela *)(bytes + rs->sh_offset);
    const Elf64_Sym *syms = (const Elf64_Sym *)(bytes + ss->sh_offset);
    const char *names = (const char *)(bytes + st->sh_offset);
    size_t nr = rs->sh_size / sizeof(*rels), first = 0;
    if (sorted && sorted[i]) {
      /*
       * Relocations are usually ordered by offset. Find the first one in
       * this instruction instead of scanning the entire relocation table.
       */
      size_t hi = nr;
      while (first < hi) {
        size_t mid = first + (hi - first) / 2;
        if (rels[mid].r_offset < addr)
          first = mid + 1;
        else
          hi = mid;
      }
    }
    for (size_t j = first; j < nr; ++j) {
      const Elf64_Rela *r = &rels[j];
      if (r->r_offset < addr || r->r_offset - addr >= length) {
        if (sorted && sorted[i])
          break;
        continue;
      }
      size_t si = ELF64_R_SYM(r->r_info);
      if (si >= ss->sh_size / sizeof(*syms))
        continue;
      uint32_t no = syms[si].st_name;
      if (no >= st->sh_size || !memchr(names + no, 0, st->sh_size - no))
        continue;
      unsigned type = ELF64_R_TYPE(r->r_info);
      const char *kind = type == R_X86_64_PLT32 ? "PLT32"
                         : type == R_X86_64_PC32 ? "PC32"
                         : type == R_X86_64_GOTPCREL ? "GOTPCREL"
                         : type == R_X86_64_64 ? "64"
                         : type == R_X86_64_32S ? "32S" : NULL;
      int n = kind ? snprintf(note + used, cap - used,
                              "%s%s %s%+" PRId64, used ? ", " : " ; reloc ",
                              kind, names + no, (int64_t)r->r_addend)
                   : snprintf(note + used, cap - used,
                              "%stype=%u %s%+" PRId64, used ? ", " : " ; reloc ",
                              type, names + no, (int64_t)r->r_addend);
      if (n < 0 || (size_t)n >= cap - used)
        return;
      used += (size_t)n;
    }
  }
}

static char *bench_disasm_elf_internal(const char *obj_path,
                                       const char *shape) {
  (void)shape;
  FILE *f = fopen(obj_path, "rb");
  if (!f)
    return NULL;
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return NULL;
  }
  long fsize = ftell(f);
  if (fsize < (long)sizeof(Elf64_Ehdr)) {
    fclose(f);
    return NULL;
  }
  if (fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return NULL;
  }
  unsigned char *bytes = (unsigned char *)malloc((size_t)fsize);
  if (!bytes || fread(bytes, 1, (size_t)fsize, f) != (size_t)fsize) {
    fclose(f);
    free(bytes);
    return NULL;
  }
  fclose(f);

  const Elf64_Ehdr *eh = (const Elf64_Ehdr *)bytes;
  if (memcmp(eh->e_ident, ELFMAG, SELFMAG) != 0 ||
      eh->e_ident[EI_CLASS] != ELFCLASS64 || eh->e_machine != EM_X86_64 ||
      eh->e_shentsize != sizeof(Elf64_Shdr) ||
      !bench_elf_range(eh->e_shoff, (uint64_t)eh->e_shnum * sizeof(Elf64_Shdr),
                       (size_t)fsize)) {
    free(bytes);
    return NULL;
  }

  const Elf64_Shdr *sections = (const Elf64_Shdr *)(bytes + eh->e_shoff);
  size_t symtab_idx = (size_t)-1;
  for (size_t i = 0; i < eh->e_shnum; i++) {
    if (sections[i].sh_type == SHT_SYMTAB) {
      symtab_idx = i;
      break;
    }
  }
  if (symtab_idx == (size_t)-1 || sections[symtab_idx].sh_link >= eh->e_shnum) {
    free(bytes);
    return NULL;
  }
  const Elf64_Shdr *strtab_sec = &sections[sections[symtab_idx].sh_link];
  if (!bench_elf_range(strtab_sec->sh_offset, strtab_sec->sh_size, (size_t)fsize) ||
      !bench_elf_range(sections[symtab_idx].sh_offset,
                       sections[symtab_idx].sh_size, (size_t)fsize)) {
    free(bytes);
    return NULL;
  }
  const char *strtab = (const char *)(bytes + strtab_sec->sh_offset);
  const Elf64_Sym *symbols =
      (const Elf64_Sym *)(bytes + sections[symtab_idx].sh_offset);
  size_t sym_count = sections[symtab_idx].sh_size / sizeof(Elf64_Sym);

  size_t out_cap = 65536;
  size_t out_len = 0;
  char *out = (char *)malloc(out_cap);
  if (!out) {
    free(bytes);
    return NULL;
  }
  out[0] = '\0';
  size_t funcs_disassembled = 0;
  bool *sorted = calloc(eh->e_shnum, sizeof(*sorted));
  if (sorted)
    for (size_t i = 0; i < eh->e_shnum; ++i) {
      const Elf64_Shdr *rs = &sections[i];
      if (rs->sh_type != SHT_RELA || rs->sh_entsize != sizeof(Elf64_Rela) ||
          !bench_elf_range(rs->sh_offset, rs->sh_size, (size_t)fsize))
        continue;
      const Elf64_Rela *rels = (const Elf64_Rela *)(bytes + rs->sh_offset);
      sorted[i] = true;
      for (size_t j = 1; j < rs->sh_size / sizeof(*rels); ++j)
        if (rels[j - 1].r_offset > rels[j].r_offset) {
          sorted[i] = false;
          break;
        }
    }

  for (size_t i = 0; i < sym_count; i++) {
    const Elf64_Sym *sym = &symbols[i];
    if (sym->st_shndx >= eh->e_shnum || sym->st_size == 0)
      continue;
    unsigned char stype = ELF64_ST_TYPE(sym->st_info);
    if (stype != STT_FUNC && stype != STT_NOTYPE)
      continue;
    const char *name =
        (sym->st_name < strtab_sec->sh_size) ? (strtab + sym->st_name) : "";
    if (!*name || !memchr(name, 0, strtab_sec->sh_size - sym->st_name))
      continue;
    const Elf64_Shdr *sec = &sections[sym->st_shndx];
    if (!(sec->sh_flags & SHF_EXECINSTR))
      continue;
    if (strncmp(name, "ny_fn_", 6) != 0 && strcmp(name, "main") != 0 &&
        strstr(name, "ny_") == NULL) {
      continue;
    }
    if (!bench_elf_range(sec->sh_offset, sec->sh_size, (size_t)fsize) ||
        !bench_elf_range(sym->st_value, sym->st_size, sec->sh_size))
      continue;

    const unsigned char *fn_bytes = bytes + sec->sh_offset + sym->st_value;
    const char *listing = nyr_internal_x64_disasm(
        fn_bytes, (int64_t)sym->st_size, (int64_t)sym->st_value);
    if (!listing || !*listing || strstr(listing, "\tunsupported\t") != NULL) {
      free(out);
      free(sorted);
      free(bytes);
      return NULL;
    }

    char hdr[512];
    int hn = snprintf(hdr, sizeof(hdr), "<%s>:\n", name);
    if (hn < 0 || (size_t)hn >= sizeof(hdr)) {
      free(out);
      free(sorted);
      free(bytes);
      return NULL;
    }
    if (out_len + (size_t)hn + 2 >= out_cap) {
      out_cap = (out_cap + (size_t)hn + 4096) * 2;
      char *grown = (char *)realloc(out, out_cap);
      if (!grown) {
        free(out);
        free(sorted);
        free(bytes);
        return NULL;
      }
      out = grown;
    }
    memcpy(out + out_len, hdr, (size_t)hn);
    out_len += (size_t)hn;

    const char *lp = listing;
    while (*lp) {
      const char *eol = strchr(lp, '\n');
      size_t line_len = eol ? (size_t)(eol - lp) : strlen(lp);
      char line_buf[512];
      if (line_len >= sizeof(line_buf)) {
        free(out);
        free(sorted);
        free(bytes);
        return NULL;
      }
      memcpy(line_buf, lp, line_len);
      line_buf[line_len] = '\0';

      char *tab1 = strchr(line_buf, '\t');
      if (tab1) {
        *tab1 = '\0';
        char *addr_str = line_buf;
        char *mnem = tab1 + 1;
        char *tab2 = strchr(mnem, '\t');
        char *ops = "";
        uint64_t insn_len = 0;
        if (tab2) {
          *tab2 = '\0';
          ops = tab2 + 1;
          char *tab3 = strchr(ops, '\t');
          if (tab3) {
            *tab3 = '\0';
            insn_len = strtoull(tab3 + 1, NULL, 10);
          }
        }
        uint64_t addr = strtoull(addr_str, NULL, 10);
        char note[512] = "";
        bench_elf_reloc_note(note, sizeof(note), bytes, (size_t)fsize, eh,
                             sections, sorted, sym, addr, insn_len);
        char fmt_line[2048];
        int flen = snprintf(fmt_line, sizeof(fmt_line),
                            "   %4" PRIx64 ":\t%-12s %s%s\n",
                            addr, mnem, ops, note);
        if (flen < 0 || (size_t)flen >= sizeof(fmt_line)) {
          free(out);
          free(sorted);
          free(bytes);
          return NULL;
        }
        if (out_len + (size_t)flen + 2 >= out_cap) {
          out_cap = (out_cap + (size_t)flen + 4096) * 2;
          char *grown = (char *)realloc(out, out_cap);
          if (!grown) {
            free(out);
            free(sorted);
            free(bytes);
            return NULL;
          }
          out = grown;
        }
        memcpy(out + out_len, fmt_line, (size_t)flen);
        out_len += (size_t)flen;
      }
      if (!eol)
        break;
      lp = eol + 1;
    }
    out[out_len] = '\0';
    funcs_disassembled++;
  }

  free(sorted);
  free(bytes);
  if (funcs_disassembled == 0) {
    free(out);
    return NULL;
  }
  return out;
}
#else
static char *bench_disasm_elf_internal(const char *obj_path,
                                       const char *shape) {
  (void)obj_path;
  (void)shape;
  return NULL;
}
#endif

/*
 * Address ranges covered by the symbols `bench_disasm_elf_internal` decodes.
 * The oracle disassembles the whole executable section, which can include
 * trailing literal/padding bytes after the last function symbol.  Restrict
 * the oracle to the same ranges so padding is not counted as instructions.
 */
typedef struct {
  uint64_t start;
  uint64_t end;
} bench_code_span;

#if defined(__linux__) || defined(__ELF__)
static size_t bench_elf_code_spans(const char *obj_path,
                                   bench_code_span **out_spans) {
  *out_spans = NULL;
  FILE *f = fopen(obj_path, "rb");
  if (!f)
    return 0;
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return 0;
  }
  long fsize = ftell(f);
  if (fsize < (long)sizeof(Elf64_Ehdr) || fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return 0;
  }
  unsigned char *bytes = (unsigned char *)malloc((size_t)fsize);
  if (!bytes || fread(bytes, 1, (size_t)fsize, f) != (size_t)fsize) {
    fclose(f);
    free(bytes);
    return 0;
  }
  fclose(f);

  const Elf64_Ehdr *eh = (const Elf64_Ehdr *)bytes;
  if (memcmp(eh->e_ident, ELFMAG, SELFMAG) != 0 ||
      eh->e_ident[EI_CLASS] != ELFCLASS64 || eh->e_machine != EM_X86_64 ||
      eh->e_shentsize != sizeof(Elf64_Shdr) ||
      !bench_elf_range(eh->e_shoff, (uint64_t)eh->e_shnum * sizeof(Elf64_Shdr),
                       (size_t)fsize)) {
    free(bytes);
    return 0;
  }

  const Elf64_Shdr *sections = (const Elf64_Shdr *)(bytes + eh->e_shoff);
  size_t symtab_idx = (size_t)-1;
  for (size_t i = 0; i < eh->e_shnum; i++) {
    if (sections[i].sh_type == SHT_SYMTAB) {
      symtab_idx = i;
      break;
    }
  }
  if (symtab_idx == (size_t)-1 || sections[symtab_idx].sh_link >= eh->e_shnum) {
    free(bytes);
    return 0;
  }
  const Elf64_Shdr *strtab_sec = &sections[sections[symtab_idx].sh_link];
  if (!bench_elf_range(strtab_sec->sh_offset, strtab_sec->sh_size, (size_t)fsize) ||
      !bench_elf_range(sections[symtab_idx].sh_offset,
                       sections[symtab_idx].sh_size, (size_t)fsize)) {
    free(bytes);
    return 0;
  }
  const char *strtab = (const char *)(bytes + strtab_sec->sh_offset);
  const Elf64_Sym *symbols =
      (const Elf64_Sym *)(bytes + sections[symtab_idx].sh_offset);
  size_t sym_count = sections[symtab_idx].sh_size / sizeof(Elf64_Sym);

  bench_code_span *spans = NULL;
  size_t count = 0, cap = 0;
  for (size_t i = 0; i < sym_count; i++) {
    const Elf64_Sym *sym = &symbols[i];
    if (sym->st_shndx >= eh->e_shnum || sym->st_size == 0)
      continue;
    unsigned char stype = ELF64_ST_TYPE(sym->st_info);
    if (stype != STT_FUNC && stype != STT_NOTYPE)
      continue;
    const char *name =
        (sym->st_name < strtab_sec->sh_size) ? (strtab + sym->st_name) : "";
    if (!*name || !memchr(name, 0, strtab_sec->sh_size - sym->st_name))
      continue;
    const Elf64_Shdr *sec = &sections[sym->st_shndx];
    if (!(sec->sh_flags & SHF_EXECINSTR))
      continue;
    if (strncmp(name, "ny_fn_", 6) != 0 && strcmp(name, "main") != 0 &&
        strstr(name, "ny_") == NULL) {
      continue;
    }
    if (count == cap) {
      size_t next = cap ? cap * 2 : 8;
      bench_code_span *ns =
          (bench_code_span *)realloc(spans, next * sizeof(*ns));
      if (!ns)
        break;
      spans = ns;
      cap = next;
    }
    spans[count].start = (uint64_t)sym->st_value;
    spans[count].end = (uint64_t)sym->st_value + (uint64_t)sym->st_size;
    count++;
  }

  free(bytes);
  *out_spans = spans;
  return count;
}
#else
static size_t bench_elf_code_spans(const char *obj_path,
                                   bench_code_span **out_spans) {
  (void)obj_path;
  *out_spans = NULL;
  return 0;
}
#endif

/*
 * ------------------------------------------------------------------ *
 * Small helper: flat list of "mnemonic\topernands" strings used to
 * compare two disassembly listings instruction-by-instruction.
 */
typedef struct {
  char *text;
  uint64_t addr;
} bench_asm_row;

typedef struct {
  bench_asm_row *items;
  size_t count;
  size_t cap;
  bool failed;
} bench_strlist;

static void bench_sl_push(bench_strlist *sl, uint64_t addr, const char *s) {
  if (sl->failed)
    return;
  if (sl->count == sl->cap) {
    size_t cap = sl->cap ? sl->cap * 2 : 64;
    bench_asm_row *ni = realloc(sl->items, cap * sizeof(*ni));
    if (!ni) {
      sl->failed = true;
      return;
    }
    sl->items = ni;
    sl->cap = cap;
  }
  char *copy = strdup(s);
  if (!copy) {
    sl->failed = true;
    return;
  }
  sl->items[sl->count++] = (bench_asm_row){copy, addr};
}

static void bench_sl_free(bench_strlist *sl) {
  for (size_t i = 0; i < sl->count; i++)
    free(sl->items[i].text);
  free(sl->items);
  *sl = (bench_strlist){0};
}

/*
 * Parse a disassembly listing into a flat mnemonic/operands list.
 * Handles both `addr:\tmnem\topts` (objdump) and `addr\tmnem\topts`
 * (internal decoder) instruction lines.  When `spans` is non-NULL, rows
 * outside those address ranges are skipped (used to keep the oracle limited
 * to the same function symbols the internal decoder walks).
 */
static bench_strlist bench_sl_parse_listing(const char *text,
                                            const bench_code_span *spans,
                                            size_t span_count) {
  bench_strlist sl = {0};
  if (!text)
    return sl;
  const char *p = text;
  while (*p) {
    const char *eol = strchr(p, '\n');
    size_t llen = eol ? (size_t)(eol - p) : strlen(p);
    char line[1024];
    if (llen >= sizeof(line)) {
      sl.failed = true;
      goto next_line;
    }
    memcpy(line, p, llen);
    line[llen] = '\0';
    /*
     * Trim leading whitespace; instruction lines start with a hex address.
     */
    char *s = line;
    while (*s == ' ' || *s == '\t')
      s++;
    char *hexend = s;
    while ((*hexend >= '0' && *hexend <= '9') ||
           (*hexend >= 'a' && *hexend <= 'f') ||
           (*hexend >= 'A' && *hexend <= 'F'))
      hexend++;
    if (hexend == s)
      goto next_line; /* not an instruction line */
    /*
     * Require ':' (objdump) or whitespace/tab (internal) right after hex.
     */
    if (*hexend != ':' && *hexend != ' ' && *hexend != '\t' && *hexend != '\0')
      goto next_line;
    uint64_t addr = strtoull(s, NULL, 16);
    if (spans && span_count) {
      bool in_code = false;
      for (size_t k = 0; k < span_count; k++) {
        if (addr >= spans[k].start && addr < spans[k].end) {
          in_code = true;
          break;
        }
      }
      if (!in_code)
        goto next_line;
    }
    /*
     * Optional colon after the address (objdump), then whitespace/tab.
     */
    char *ops_start = hexend;
    if (*ops_start == ':')
      ops_start++;
    while (*ops_start == ' ' || *ops_start == '\t')
      ops_start++;
    if (!*ops_start)
      goto next_line;
    char *mnem = ops_start;
    /*
     * Skip function label lines like `0000000000000000 <ny_fn_foo>:`
     */
    if (*mnem == '<' || strncmp(mnem, "R_X86_64_", 9) == 0)
      goto next_line;
    char *tab = ops_start;
    while (*tab && *tab != ' ' && *tab != '\t')
      tab++;
    char *ops = "";
    if (*tab) {
      *tab = '\0';
      ops = tab + 1;
      while (*ops == ' ' || *ops == '\t')
        ops++;
    }
    char entry[1024];
    /*
     * GNU objdump uses a bare hex address for direct branches. A symbol
     * annotation identifies it unambiguously; do not touch register jumps.
     */
    const char *end = ops;
    while (isxdigit((unsigned char)*end))
      ++end;
    if ((mnem[0] == 'j' || strcmp(mnem, "call") == 0) && end != ops &&
        isspace((unsigned char)*end) && strchr(end, '<'))
      snprintf(entry, sizeof(entry), "%s\t0x%.*s%s", mnem,
               (int)(end - ops), ops, end);
    else
      snprintf(entry, sizeof(entry), "%s\t%s", mnem, ops);
    bench_sl_push(&sl, addr, entry);
  next_line:
    if (!eol)
      break;
    p = eol + 1;
  }
  return sl;
}

/*
 * Normalize spelling, not operand count, register names or operand widths.
 */
static void bench_norm_ops(char *dst, size_t cap, const char *src) {
  size_t w = 0;
  for (const char *p = src; *p && w + 1 < cap; ++p) {
    unsigned char c = (unsigned char)*p;
    if (c == '#' || c == ';')
      break;
    if (isspace(c))
      continue;
    if (c == '<') {
      while (*p && *p != '>')
        ++p;
      if (!*p)
        break;
      continue;
    }
    if (c == '0' && (p[1] == 'x' || p[1] == 'X') &&
        isxdigit((unsigned char)p[2])) {
      char *end;
      uint64_t v = strtoull(p + 2, &end, 16);
      int n = snprintf(dst + w, cap - w, "%" PRIu64, v);
      if (n > 0 && (size_t)n < cap - w) {
        w += (size_t)n;
        p = end - 1;
        continue;
      }
    }
    dst[w++] = (char)tolower(c);
  }
  dst[w] = '\0';
  /*
   * LLVM prints [base+8*index], NYR [base+index*8].
   */
  bool in_mem = false;
  for (size_t i = 0; dst[i]; ++i) {
    if (dst[i] == '[')
      in_mem = true;
    else if (dst[i] == ']')
      in_mem = false;
    else if (in_mem && i > 0 && (dst[i-1] == '[' || dst[i-1] == '+') &&
             strchr("1248", dst[i]) && dst[i+1] == '*' &&
             isalpha((unsigned char)dst[i+2])) {
      size_t end = i + 2;
      while (isalnum((unsigned char)dst[end]))
        ++end;
      char scale = dst[i];
      memmove(dst + i, dst + i + 2, end - i - 2);
      dst[end - 2] = '*';
      dst[end - 1] = scale;
      i = end - 1;
    }
  }
  size_t r = 0, o = 0;
  while (dst[r]) {
    if (dst[r] == '+' && dst[r+1] == '0' &&
        (dst[r+2] == ']' || dst[r+2] == '+' || dst[r+2] == '-')) {
      r += 2;
      continue;
    }
    dst[o++] = dst[r++];
  }
  dst[o] = '\0';
}

/*
 * Alignment padding is emitted as multi-byte NOPs, which disassemblers may
 * render with or without operands and may split differently.  Padding is not
 * part of the generated code's semantics, so compare only real instructions;
 * a missing or extra non-NOP row still fails the oracle.
 */
static int bench_listing_line_is_nop(const char *line) {
  while (*line == ' ' || *line == '\t')
    ++line;
  for (;;) {
    if (strncmp(line, "data16 ", 7) == 0)
      line += 7;
    else if (strncmp(line, "cs ", 3) == 0)
      line += 3;
    else
      break;
  }
  if (strncasecmp(line, "nop", 3) == 0)
    return line[3] == '\0' || line[3] == '\t' || line[3] == ' ';
  /*
   * GNU may spell redundant REX prefixes before a NOP. Keep those rows
   * visible rather than guessing that an arbitrary prefix is padding.
   */
  return 0;
}

static char *bench_objdump_capture(const char *obj_path, bool relocations) {
  const char *tool = test_command_available("llvm-objdump") ? "llvm-objdump"
                     : test_command_available("objdump") ? "objdump" : NULL;
  if (!tool)
    return NULL;
  char path[PATH_MAX];
  if (make_test_capture_path(path, sizeof(path), "bench-objdump") < 0)
    return NULL;
  char *argv[] = {(char *)tool, relocations ? "-dr" : "-d", "-M", "intel",
                  "--no-show-raw-insn", (char *)obj_path, NULL};
  int rc = bench_run_capture(argv, 30, path);
  char *out = rc == 0 ? read_whole_file(path) : NULL;
  remove(path);
  return out;
}

static void bench_decoder_oracle_check(const char *obj_path, const char *shape,
                                       const char *internal) {
  if (!obj_path)
    return;
  char *out = bench_objdump_capture(obj_path, false);
  if (!out) {
    printf("[decoder oracle] unavailable (objdump missing or failed)\n");
    return;
  }

  bench_code_span *code_spans = NULL;
  size_t code_span_count = bench_elf_code_spans(obj_path, &code_spans);
  if (!code_span_count) {
    printf("[decoder oracle] unavailable (no supported ELF function spans)\n");
    free(code_spans);
    free(out);
    return;
  }
  bench_strlist oracle_sl =
      bench_sl_parse_listing(out, code_spans, code_span_count);
  bench_strlist internal_sl =
      internal ? bench_sl_parse_listing(internal, NULL, 0)
               : (bench_strlist){0};

  size_t n_oracle = oracle_sl.count;
  size_t n_internal = internal_sl.count;
  size_t nonnop_oracle = 0, nonnop_internal = 0;
  for (size_t i = 0; i < n_oracle; ++i)
    if (!bench_listing_line_is_nop(oracle_sl.items[i].text))
      ++nonnop_oracle;
  for (size_t i = 0; i < n_internal; ++i)
    if (!bench_listing_line_is_nop(internal_sl.items[i].text))
      ++nonnop_internal;
  size_t agree = 0, compared = 0;
  size_t first_div = (size_t)-1;
  uint64_t first_oracle_addr = 0, first_internal_addr = 0;
  char first_oracle[1024] = "", first_internal[1024] = "";
  char onorm[1024], inorm[1024];
  size_t oi = 0, ii = 0;
  while (oi < n_oracle && ii < n_internal) {
    while (oi < n_oracle && bench_listing_line_is_nop(oracle_sl.items[oi].text))
      ++oi;
    while (ii < n_internal && bench_listing_line_is_nop(internal_sl.items[ii].text))
      ++ii;
    if (oi >= n_oracle || ii >= n_internal)
      break;
    /*
     * Split mnemonic\topernands on each side.
     */
    char *o_line = oracle_sl.items[oi].text;
    char *i_line = internal_sl.items[ii].text;
    char *o_tab = strchr(o_line, '\t');
    char *i_tab = strchr(i_line, '\t');
    const char *o_mnem = o_line;
    const char *o_ops = "";
    const char *i_mnem = i_line;
    const char *i_ops = "";
    if (o_tab) {
      *o_tab = '\0';
      o_ops = o_tab + 1;
    }
    if (i_tab) {
      *i_tab = '\0';
      i_ops = i_tab + 1;
    }
    char *objdump_comment = strchr((char *)o_ops, '#');
    if (objdump_comment)
      *objdump_comment = '\0';
    bench_norm_ops(onorm, sizeof(onorm), o_ops);
    bench_norm_ops(inorm, sizeof(inorm), i_ops);
    /*
     * Normalize movabs -> mov (same instruction, different naming).
     */
    char o_mnem_norm[64], i_mnem_norm[64];
    snprintf(o_mnem_norm, sizeof(o_mnem_norm), "%s", o_mnem);
    snprintf(i_mnem_norm, sizeof(i_mnem_norm), "%s", i_mnem);
    if (strcasecmp(o_mnem_norm, "movabs") == 0)
      snprintf(o_mnem_norm, sizeof(o_mnem_norm), "mov");
    if (strcasecmp(i_mnem_norm, "movabs") == 0)
      snprintf(i_mnem_norm, sizeof(i_mnem_norm), "mov");
    int mnem_eq = strcasecmp(o_mnem_norm, i_mnem_norm) == 0;
    int ops_eq = strcmp(onorm, inorm) == 0;
    if (mnem_eq && ops_eq && oracle_sl.items[oi].addr == internal_sl.items[ii].addr)
      ++agree;
    else if (first_div == (size_t)-1)
      first_div = compared;
    if (o_tab)
      *o_tab = '\t';
    if (i_tab)
      *i_tab = '\t';
    if (first_div == compared) {
      first_oracle_addr = oracle_sl.items[oi].addr;
      first_internal_addr = internal_sl.items[ii].addr;
      snprintf(first_oracle, sizeof(first_oracle), "%s", o_line);
      snprintf(first_internal, sizeof(first_internal), "%s", i_line);
    }
    ++compared;
    ++oi;
    ++ii;
  }
  size_t leftover_oracle = 0, leftover_internal = 0;
  for (; oi < n_oracle; ++oi)
    if (!bench_listing_line_is_nop(oracle_sl.items[oi].text))
      ++leftover_oracle;
  for (; ii < n_internal; ++ii)
    if (!bench_listing_line_is_nop(internal_sl.items[ii].text))
      ++leftover_internal;

  const char *base = strrchr(shape, '/');
  base = base ? base + 1 : shape;
  printf("[decoder oracle · %s] internal=%zu oracle=%zu agree=%zu", base,
         nonnop_internal, nonnop_oracle, agree);
  if (oracle_sl.failed || internal_sl.failed) {
    printf("  INCOMPLETE (listing allocation failed)\n");
  } else if (n_internal == 0 || nonnop_oracle == 0) {
    printf("  UNVERIFIED (empty or unsupported decoder listing)\n");
  } else if (nonnop_internal == nonnop_oracle && agree == nonnop_oracle &&
             leftover_oracle == 0 && leftover_internal == 0) {
    printf("  OK (NOPs excluded; oracle matches function spans)\n");
  } else {
    printf("  DIVERGENCE");
    if (first_div != (size_t)-1)
      printf(" first at inst %zu: oracle@0x%" PRIx64 "=%s; NYR@0x%" PRIx64 "=%s",
             first_div, first_oracle_addr, first_oracle, first_internal_addr,
             first_internal);
    if (nonnop_internal != nonnop_oracle)
      printf("  (instruction count differs)");
    printf("\n");
  }

  bench_sl_free(&oracle_sl);
  bench_sl_free(&internal_sl);
  free(code_spans);
  free(out);
}

static void bench_print_test_assembly(const char *assembly) {
  if (!assembly)
    return;
  size_t total_bytes = strlen(assembly);
  size_t test_bytes = 0;
  size_t function_count = 0;
  char active_name[256] = {0};
  bool in_test_function = false;
  for (const char *line = assembly; *line;) {
    const char *newline = strchr(line, '\n');
    size_t line_len = newline ? (size_t)(newline + 1 - line) : strlen(line);
    char name[sizeof(active_name)];
    if (!in_test_function &&
        bench_test_asm_function(line, line_len, name, sizeof(name))) {
      memcpy(active_name, name, strlen(name) + 1);
      in_test_function = true;
    }
    if (in_test_function) {
      test_bytes += line_len;
      if (bench_test_asm_size(line, line_len, active_name)) {
        ++function_count;
        in_test_function = false;
      }
    }
    line += line_len;
  }
  printf("[test assembly: %zu user function%s, %zu/%zu bytes]\n",
         function_count, function_count == 1 ? "" : "s", test_bytes,
         total_bytes);
  in_test_function = false;
  active_name[0] = '\0';
  for (const char *line = assembly; *line;) {
    const char *newline = strchr(line, '\n');
    size_t line_len = newline ? (size_t)(newline + 1 - line) : strlen(line);
    char name[sizeof(active_name)];
    if (!in_test_function &&
        bench_test_asm_function(line, line_len, name, sizeof(name))) {
      memcpy(active_name, name, strlen(name) + 1);
      in_test_function = true;
    }
    if (in_test_function) {
      fwrite(line, 1, line_len, stdout);
      if (bench_test_asm_size(line, line_len, active_name))
        in_test_function = false;
    }
    line += line_len;
  }
}

static bool bench_line_starts(const char *line, size_t len,
                              const char *prefix) {
  while (len && (*line == ' ' || *line == '\t')) {
    ++line;
    --len;
  }
  size_t prefix_len = strlen(prefix);
  return len >= prefix_len && memcmp(line, prefix, prefix_len) == 0;
}

static bool bench_line_contains(const char *line, size_t len,
                                const char *text) {
  size_t text_len = strlen(text);
  if (text_len > len)
    return false;
  for (size_t i = 0; i <= len - text_len; ++i)
    if (memcmp(line + i, text, text_len) == 0)
      return true;
  return false;
}

static size_t bench_line_hash(const char *line, size_t len) {
  size_t hash = (size_t)1469598103934665603ULL;
  for (size_t i = 0; i < len; ++i)
    hash = (hash ^ (unsigned char)line[i]) * (size_t)1099511628211ULL;
  return hash;
}

static bool bench_line_core_function(const char *line, size_t len) {
  return bench_line_contains(line, len, "▶") &&
         bench_line_contains(line, len, "core.");
}

static void bench_print_compact_diagnostics(const char *output) {
  if (!output)
    return;
  struct bench_seen_line {
    const char *text;
    size_t len;
    size_t hash;
  };
  struct bench_seen_line seen[4096] = {{0}};
  bool in_core_function = false;
  bool skip_module_list = false;
  size_t scope_hash = 0;
  for (const char *line = output; *line;) {
    const char *newline = strchr(line, '\n');
    size_t len = newline ? (size_t)(newline + 1 - line) : strlen(line);
    bool starts_function = bench_line_starts(line, len, "▶ ");
    bool starts_core = bench_line_core_function(line, len);
    bool ends_function = bench_line_contains(line, len, "◀ ");
    bool hide = in_core_function;
    if (starts_core) {
      in_core_function = true;
      hide = true;
    } else if (starts_function) {
      scope_hash = bench_line_hash(line, len);
    }
    if (bench_line_starts(line, len, "› Modules (") ||
        bench_line_starts(line, len, "› Standard library:") ||
        bench_line_starts(line, len, "› Standard library ready:") ||
        bench_line_starts(line, len, "Core load:") ||
        bench_line_starts(line, len, "Read file:") ||
        bench_line_starts(line, len, "Scan imports:")) {
      skip_module_list = bench_line_starts(line, len, "› Modules (");
      hide = true;
    } else if (skip_module_list && len >= 2 && line[0] == ' ' &&
               line[1] == ' ') {
      hide = true;
    } else {
      skip_module_list = false;
    }
    if (bench_line_contains(line, len, "pure-call:") ||
        bench_line_contains(line, len, "sig=core."))
      hide = true;
    if (!hide) {
      size_t hash = bench_line_hash(line, len) ^ scope_hash;
      size_t slot = hash % (sizeof(seen) / sizeof(seen[0]));
      bool duplicate = false;
      for (size_t probe = 0; probe < sizeof(seen) / sizeof(seen[0]); ++probe) {
        struct bench_seen_line *entry =
            &seen[(slot + probe) % (sizeof(seen) / sizeof(seen[0]))];
        if (!entry->text) {
          entry->text = line;
          entry->len = len;
          entry->hash = hash;
          break;
        }
        if (entry->hash == hash && entry->len == len &&
            memcmp(entry->text, line, len) == 0) {
          duplicate = true;
          break;
        }
      }
      if (!duplicate)
        fwrite(line, 1, len, stdout);
    }
    if (ends_function) {
      in_core_function = false;
      scope_hash = 0;
    }
    line += len;
  }
}

/*
 * Run and print a labeled diagnostic block for one fixture in bench mode.
 */
static void bench_diag(const char *shape, int show_ir, int show_asm,
                       int show_passes, int profile, int compare_llvm,
                       const char *bin, const char *opt_level, const char *tier,
                       const char *engine, const char *target, FILE *report) {
  char *ny_path = bench_materialize_ny(shape);
  if (!ny_path) {
    if (report)
      fprintf(report, "\n### Compiler artifacts unavailable\n\n"
                      "Could not materialize the fixture's Nytrix source.\n");
    return;
  }
  if (report) {
    char *ny_source = read_whole_file(ny_path);
    if (ny_source) {
      bench_report_block(report, "Extracted Ny source", "ny", ny_source);
      free(ny_source);
    }
  }
  if (profile) {
    char *extra[] = {"-prof", NULL};
    char *out = bench_diag_capture(bin, opt_level, tier, engine, target, extra,
                                   ny_path, NULL);
    if (out) {
      printf("\n[phase profile: %s]\n", shape);
      bench_print_compact_diagnostics(out);
      if (report)
        bench_report_block(report, "Compiler profile", "text", out);
      free(out);
    } else if (report) {
      fprintf(report, "\n### Profile output unavailable\n\n"
                      "Diagnostic compiler output could not be captured.\n");
    }
  }
  if (show_passes || show_ir) {
    /*
     * Pass statistics and IR dumps live on the native NYIR pipeline;
     * without --native-only the JIT/LLVM path skips them entirely and
     * only warns, so force the native backend for diagnostic compiles.
     */
    char *extra[6];
    int n = 0;
    const char *debug_filter = getenv("NYTRIX_BENCH_DEBUG_FILTER");
    char default_filter[] = "--dbg-filter=func:rt_main";
    char debug_filter_arg[1024];
    extra[n++] = "--native-only";
    extra[n++] = "--nyr-dump=stats";
    /*
     * Bench diagnostics should explain the timed entry function by default;
     * opt into a different function with NYTRIX_BENCH_DEBUG_FILTER.
     */
    if (debug_filter && debug_filter[0]) {
      if (strncmp(debug_filter, "--dbg-filter=", 13) == 0) {
        extra[n++] = (char *)debug_filter;
      } else {
        snprintf(debug_filter_arg, sizeof(debug_filter_arg), "--dbg-filter=%s",
                 debug_filter);
        extra[n++] = debug_filter_arg;
      }
    } else {
      extra[n++] = default_filter;
    }
    if (show_ir)
      extra[n++] = "--nyr-dump";
    if (show_passes)
      extra[n++] = "--nyr-dump=passes";
    extra[n] = NULL;
    char *out = bench_diag_capture(bin, opt_level, tier, engine, target, extra,
                                   ny_path, NULL);
    if (out) {
      printf("\n[NYIR/pass diagnostics: %s]\n", shape);
      bench_print_compact_diagnostics(out);
      if (report)
        bench_report_block(report, "NYIR passes and optimization diagnostics",
                           "text", out);
      free(out);
    } else if (report) {
      fprintf(report,
              "\n### NYIR passes and optimization diagnostics unavailable\n\n"
              "Diagnostic compiler output could not be captured.\n");
    }
  }
  if (show_asm) {
    char obj_tmp[PATH_MAX];
    snprintf(obj_tmp, sizeof(obj_tmp), "%s/ny-bench-native-%ld-%ld-%lu.o",
             nyt_temp_dir(), (long)getpid(), (long)now_ms(),
             bench_next_temp_id());
    const char *mix = getenv("NYTRIX_BENCH_MIXED_ASM");
    bool want_mixed = mix && *mix && strcmp(mix, "0") != 0;
    char *obj_extra[] = {"-emit-only", "-o", obj_tmp,
                         want_mixed ? "--mixed-disasm" : NULL, NULL};
    int object_rc = -1;
    char *out = bench_diag_capture(bin, opt_level, tier, "native", target,
                                   obj_extra, ny_path, &object_rc);
    const char *mixed = out ? strstr(out, "=[mixed] ") : NULL;
    const char *base = strrchr(shape, '/');
    base = base ? base + 1 : shape;
    if (mixed && want_mixed) {
      printf("\n[mixed disasm · NYIR/MIR/native: %s]\n", base);
      bench_print_mixed_disassembly(mixed);
      if (report)
        bench_report_block(report, "NYR mixed disassembly (NYIR/MIR/native)",
                           "asm", mixed);
    }
    if (object_rc == 0 && access(obj_tmp, R_OK) == 0) {
      char *internal = bench_disasm_elf_internal(obj_tmp, shape);
      char *fallback = NULL;
      const char *listing = internal;
      if (!internal || strstr(internal, "vex-unknown")) {
        fallback = bench_objdump_capture(obj_tmp, true);
        if (fallback)
          listing = fallback;
      }
      bench_code_span *spans = NULL;
      size_t count = bench_elf_code_spans(obj_tmp, &spans);
      uint64_t code_bytes = 0;
      for (size_t i = 0; i < count; ++i)
        code_bytes += spans[i].end - spans[i].start;
      free(spans);
      if (listing) {
        printf("\n[NYR AOT machine code · %s · %s", base,
               fallback ? "external decoder (same object)" : "internal x86-64");
        if (count)
          printf(" · %zu symbols · %" PRIu64 " function bytes", count, code_bytes);
        printf("]\n");
        bench_print_native_disassembly(listing);
        if (report)
          bench_report_block(report, "NYR AOT machine code", "asm", listing);
      } else {
        printf("\n[NYR AOT machine code unavailable · %s: no usable decoder]\n", base);
      }
      bench_decoder_oracle_check(obj_tmp, shape, internal);
      free(fallback);
      free(internal);
    } else {
      printf("\n[NYR AOT machine code unavailable · %s: object emission failed]\n", base);
      if (out && *out)
        bench_print_compact_diagnostics(out);
    }
    remove(obj_tmp);
    free(out);
  }
  /*
   * Matched LLVM compiler reference output. Emitted to report artifacts,
   * or to stdout when NYTRIX_BENCH_SHOW_LLVM_ASM is explicitly set.
   */
  if (compare_llvm &&
      (show_ir ||
       (show_asm && (report || getenv("NYTRIX_BENCH_SHOW_LLVM_ASM"))))) {
    char llvm_ir_tmp[PATH_MAX];
    char llvm_asm_tmp[PATH_MAX];
    char ir_flag[PATH_MAX + 32];
    char asm_flag[PATH_MAX + 32];
    long pid = (long)getpid();
    long stamp = (long)now_ms();
    snprintf(llvm_ir_tmp, sizeof(llvm_ir_tmp),
             "%s/ny-bench-llvm-ir-%ld-%ld-%lu.ll", nyt_temp_dir(), pid, stamp,
             bench_next_temp_id());
    snprintf(llvm_asm_tmp, sizeof(llvm_asm_tmp),
             "%s/ny-bench-llvm-asm-%ld-%ld-%lu.s", nyt_temp_dir(), pid, stamp,
             bench_next_temp_id());
    snprintf(ir_flag, sizeof(ir_flag), "--emit-ir=%s", llvm_ir_tmp);
    snprintf(asm_flag, sizeof(asm_flag), "--emit-asm=%s", llvm_asm_tmp);
    char *extra[] = {"-emit-only", ir_flag, show_asm ? asm_flag : NULL, NULL};
    char *out = bench_diag_capture(bin, opt_level, tier, "mcjit", "llvm", extra,
                                   ny_path, NULL);
    char *llvm_ir = show_ir ? read_whole_file(llvm_ir_tmp) : NULL;
    char *llvm_asm = show_asm ? read_whole_file(llvm_asm_tmp) : NULL;
    if (llvm_ir || llvm_asm) {
      if (llvm_asm && getenv("NYTRIX_BENCH_SHOW_LLVM_ASM")) {
        printf("\n[LLVM reference assembly: %s · %zu bytes]\n", shape,
               strlen(llvm_asm));
        bench_print_test_assembly(llvm_asm);
      }
      if (llvm_ir)
        printf("\n[optimized LLVM IR: %s · %zu bytes]\n", shape,
               strlen(llvm_ir));
      if (report && llvm_ir)
        bench_report_block(report, "Optimized LLVM IR", "llvm", llvm_ir);
      if (report && llvm_asm)
        bench_report_block(report, "LLVM assembly", "asm", llvm_asm);
    }
    free(llvm_ir);
    free(llvm_asm);
    free(out);
  }
  bench_remove_materialized(ny_path);
  free(ny_path);
}

/*
 * Compile the same wrapped C workload with the selected compiler, then
 * measure execution only. NYC output is assembled/linked by the host driver.
 */
static bench_stats_t bench_measure_c(const char *shape_path,
                                     const char *opt_level, int warmup,
                                     int runs, int timeout_sec,
                                     BenchCCompilerKind kind, char *note,
                                     size_t note_cap) {
  if (kind == BENCH_C_COMPILER_GCC) {
    char gcc_bin[PATH_MAX];
    if (!bench_find_gcc(gcc_bin, sizeof(gcc_bin)))
      return (bench_stats_t){.checksum_consistent = 1, .last_rc = 0};
  }
  char *c_src = bench_c_block(shape_path);
  if (!c_src) {
    /*
     * Audit A3: a non-oracle fixture without a C side has no C result to
     * compare against. Fail loudly instead of silently passing; oracle
     * fixtures (which validate against a reference implementation rather
     * than a C port) are exempt.
     */
    bool is_oracle = shape_path && strstr(shape_path, "oracle") != NULL;
    if (!is_oracle && kind != BENCH_C_COMPILER_GCC)
      return (bench_stats_t){
          .checksum_consistent = 1, .last_rc = 127, .failure_count = 1};
    return (bench_stats_t){.checksum_consistent = 1, .last_rc = 0};
  }
  char *cflags = shape_meta_string(shape_path, "cflags");
  char *ldflags = shape_meta_string(shape_path, "ldflags");
  char *optional_ldflags = shape_meta_string(shape_path, "optional_ldflags");
  if ((!ldflags || !*ldflags) && optional_ldflags && *optional_ldflags &&
      kind != BENCH_C_COMPILER_NYC) {
    char *probe_source = shape_source_block(shape_path, "c_probe");
    if (!probe_source)
      probe_source = ny_strdup("int main(void) { return 0; }");
    char probe[PATH_MAX];
    snprintf(probe, sizeof(probe), "%s/ny-bench-link-probe-%ld-%lu",
             nyt_temp_dir(), (long)getpid(), bench_next_temp_id());
    bool available =
        probe_source &&
        bench_compile_c(probe_source, probe, opt_level, NULL, optional_ldflags,
                        kind, NULL, NULL, 0);
    free(probe_source);
    remove(probe);
    if (!available) {
      free(cflags);
      free(ldflags);
      free(optional_ldflags);
      free(c_src);
      /*
       * Audit A3: same missing-C-result rule as above. When the optional
       * libraries are unavailable the C side cannot build; non-oracle
       * fixtures fail instead of silently passing without comparison.
       */
      bool is_oracle = shape_path && strstr(shape_path, "oracle") != NULL;
      if (!is_oracle && kind != BENCH_C_COMPILER_GCC)
        return (bench_stats_t){
            .checksum_consistent = 1, .last_rc = 127, .failure_count = 1};
      return (bench_stats_t){.checksum_consistent = 1, .last_rc = 0};
    }
    ldflags = optional_ldflags;
    optional_ldflags = NULL;
  }
  if ((!ldflags || !*ldflags) && optional_ldflags && *optional_ldflags) {
    free(ldflags);
    ldflags = optional_ldflags;
    optional_ldflags = NULL;
  }
  char exe[PATH_MAX];
  snprintf(exe, sizeof(exe), "%s/ny-bench-c-exe-%ld-%ld-%lu", nyt_temp_dir(),
           (long)getpid(), (long)now_ms(), bench_next_temp_id());
  double compile_ms = 0.0;
  if (!bench_compile_c(c_src, exe, opt_level, cflags, ldflags, kind,
                       &compile_ms, note, note_cap)) {
    if (note && note_cap && !note[0])
      snprintf(note, note_cap, "%s workload build failed",
               bench_c_kind_label(kind));
    free(cflags);
    free(ldflags);
    free(optional_ldflags);
    free(c_src);
    remove(exe);
    return (bench_stats_t){
        .checksum_consistent = 1, .last_rc = 127, .failure_count = 1};
  }
  if (kind == BENCH_C_COMPILER_HOST && bench_isolate_dir[0]) {
    bench_isolate_source("fixture.c", c_src);
    char *wrapped = bench_wrap_c_source(c_src);
    bench_isolate_source("clang-compiled.c", wrapped);
    free(wrapped);
  }
  free(cflags);
  free(ldflags);
  free(optional_ldflags);
  free(c_src);
  char *argv[2];
  argv[0] = exe;
  argv[1] = NULL;
  bench_stats_t s =
      bench_measure_self_timed(argv, timeout_sec, warmup, runs, 0);
  if (compile_ms > 0.0) {
    s.compile_ms = compile_ms;
    s.compile_values[0] = compile_ms;
    s.compile_count = 1;
  }
  if (note && note_cap && s.failure_count && !note[0])
    snprintf(note, note_cap, "%s execution failed (exit %d, failures %d)",
             bench_c_kind_label(kind), s.last_rc, s.failure_count);
  if (kind == BENCH_C_COMPILER_HOST && bench_isolate_dir[0] &&
      s.last_rc == 0 && s.failure_count == 0) {
    bench_measure_hw_counters(exe, timeout_sec, &s, "clang");
    bench_isolate_linked_asm(exe, "clang", timeout_sec);
  }
  remove(exe);
  return s;
}

typedef struct {
  double wall_ms;
  bench_stats_t ny;
  bench_stats_t llvm;
  bench_stats_t c;
  bench_stats_t gcc;
  bench_stats_t nyc;
  char gcc_note[192];
  char nyc_note[192];
} bench_worker_result_t;

typedef struct {
  const char *shape;
  char name[128];
  bench_worker_result_t result;
  int native_llvm_confirmation_seen;
  double native_llvm_confirmation_ratio;
  int native_llvm_confirmation_passed;
  int native_c_confirmation_seen;
  double native_c_confirmation_ratio;
  int native_c_confirmation_passed;
  int serial_rerun;
} BenchJob;

static int bench_ratio_signal(double value);

/*
 * An isolated retry is the authoritative sample when every measured route
 * completed cleanly and the NYR/LLVM pair carries usable timing data.
 */
static int bench_retry_result_valid(const bench_worker_result_t *r) {
  if (!r)
    return 0;
  const bench_stats_t *routes[] = {&r->ny, &r->llvm, &r->c, &r->gcc, &r->nyc};
  for (size_t i = 0; i < sizeof(routes) / sizeof(routes[0]); ++i)
    if (routes[i]->failure_count ||
        (routes[i]->checksum_seen && !routes[i]->checksum_consistent))
      return 0;
  if (r->ny.count == 0 || r->llvm.count == 0 ||
      !bench_ratio_signal(r->ny.median) ||
      !bench_ratio_signal(r->llvm.median))
    return 0;
  if (r->ny.checksum_seen)
    for (size_t i = 1; i < sizeof(routes) / sizeof(routes[0]); ++i)
      if (routes[i]->checksum_seen &&
          strcmp(r->ny.checksum, routes[i]->checksum) != 0)
        return 0;
  return 1;
}

static bench_worker_result_t
bench_measure_shape(const char *bin, const char *shape, const char *opt_level,
                    const char *tier, const char *engine, const char *target,
                    int compare_llvm, int compare_gcc, int warmup, int runs,
                    int timeout_sec);

static int bench_table_width(void) {
  const char *columns = getenv("COLUMNS");
  if (columns && *columns) {
    char *end = NULL;
    long parsed = strtol(columns, &end, 10);
    if (end && *end == '\0' && parsed > 0 && parsed < 10000)
      return (int)parsed;
  }
#ifndef _WIN32
  if (isatty(STDOUT_FILENO)) {
    struct winsize ws;
    if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 80)
      return (int)ws.ws_col;
  }
#endif
  /*
   * Non-TTY or default 80x24 PTY keeps the full wide table unless COLUMNS is set.
   */
  return 160;
}

typedef struct {
  int tier; /* 0 = tiny, 1 = compact, 2 = medium, 3 = wide */
  int name;
  int status;
  int compile_ny;
  int compile_llvm;
  int compile_gcc;
  int native;
  int llvm;
  int c_host;
  int gcc;
  int nyc;
  int ratio;
  int ratio_gcc;
  int ratio_wide;
} BenchUiLayout;

/*
 * GCC is an optional reference. When the comparison is off or no GNU GCC is
 * installed (common on Windows and macOS), its columns are left out of every
 * table instead of printing a column of dashes.
 */
static int bench_gcc_shown = 1;

static BenchUiLayout bench_ui_layout(void) {
  int width = bench_table_width();
  if (width < 96) {
    return (BenchUiLayout){.tier = 0,
                           .name = 12,
                           .status = 6,
                           .native = 7,
                           .llvm = 7,
                           .c_host = 7,
                           .gcc = 7,
                           .nyc = 7,
                           .ratio = 7,
                           .ratio_gcc = 7,
                           .ratio_wide = 8};
  }
  if (width < 110) {
    return (BenchUiLayout){.tier = 2,
                           .name = 13,
                           .status = 6,
                           .compile_ny = 6,
                           .compile_llvm = 6,
                           .compile_gcc = 6,
                           .native = 6,
                           .llvm = 6,
                           .c_host = 6,
                           .gcc = 6,
                           .nyc = 6,
                           .ratio = 6,
                           .ratio_gcc = 7,
                           .ratio_wide = 8};
  }
  if (width < 134) {
    return (BenchUiLayout){.tier = 3,
                           .name = 16,
                           .status = 6,
                           .compile_ny = 6,
                           .compile_llvm = 6,
                           .compile_gcc = 6,
                           .native = 6,
                           .llvm = 6,
                           .c_host = 6,
                           .gcc = 6,
                           .nyc = 6,
                           .ratio = 6,
                           .ratio_gcc = 7,
                           .ratio_wide = 8};
  }
  return (BenchUiLayout){.tier = 3,
                         .name = 20,
                         .status = 8,
                         .compile_ny = 7,
                         .compile_llvm = 7,
                         .compile_gcc = 7,
                         .native = 7,
                         .llvm = 7,
                         .c_host = 7,
                         .gcc = 7,
                         .nyc = 7,
                         .ratio = 7,
                         .ratio_gcc = 7,
                         .ratio_wide = 8};
}

static size_t bench_disp_width(const char *s) {
  size_t w = 0;
  for (; s && *s; s++)
    if (((unsigned char)*s & 0xC0) != 0x80)
      w++;
  return w;
}

static void bench_clip(const char *s, int width, char *out, size_t cap) {
  if (!out || cap == 0)
    return;
  if (!s)
    s = "";
  if (width < 1)
    width = 1;
  if ((int)bench_disp_width(s) <= width) {
    snprintf(out, cap, "%s", s);
    return;
  }
  if (width == 1) {
    snprintf(out, cap, "~");
    return;
  }
  size_t used = 0;
  int cells = 0;
  while (s[used] && cells < width - 1 && used + 1 < cap) {
    unsigned char ch = (unsigned char)s[used];
    size_t bytes = (ch & 0x80) == 0 ? 1
                                    : ((ch & 0xE0) == 0xC0   ? 2
                                       : (ch & 0xF0) == 0xE0 ? 3
                                                             : 4);
    if (used + bytes >= cap)
      break;
    memcpy(out + used, s + used, bytes);
    used += bytes;
    cells++;
  }
  if (used + 1 >= cap)
    used = cap - 2;
  out[used++] = '~';
  out[used] = '\0';
}

static void bench_ms_text(double value, int valid, char *out, size_t cap);

static int bench_signal(double value);
static int bench_ratio_signal(double value);
static int bench_ratio_signal(double value);

static int bench_live_pair_comparable(const bench_stats_t *a,
                                      const bench_stats_t *b) {
  return a && b && a->count > 0 && b->count > 0 && !a->failure_count &&
         !b->failure_count && !a->timer_fallback_count &&
         !b->timer_fallback_count && !a->unstable && !b->unstable &&
         a->checksum_seen && b->checksum_seen && a->checksum_consistent &&
         b->checksum_consistent && a->checksum[0] && b->checksum[0] &&
         strcmp(a->checksum, b->checksum) == 0 && bench_signal(a->median) &&
         bench_signal(b->median);
}

/*
 * The startup row is the empty clock interval. Its samples sit under the
 * 100ns signal gate, but every backend measures the same interval, so the
 * ratios are real (~1x) and the row stays comparable.
 */
static int bench_live_floor_pair(const bench_stats_t *a,
                                 const bench_stats_t *b) {
  return a && b && a->count > 0 && b->count > 0 && !a->failure_count &&
         !b->failure_count && !a->unstable && !b->unstable &&
         a->checksum_seen && b->checksum_seen && a->checksum_consistent &&
         b->checksum_consistent && a->checksum[0] && b->checksum[0] &&
         strcmp(a->checksum, b->checksum) == 0 && a->median > 0.0 &&
         b->median > 0.0;
}

static void bench_ratio_text_c(char *out, size_t cap, double ratio) {
  if (ratio > 0.0 && ratio < 0.01)
    snprintf(out, cap, "<0.01x");
  else
    snprintf(out, cap, "%.2fx", ratio);
}

static void bench_ratio_text(char *out, size_t cap, double ratio) {
  bench_ratio_text_c(out, cap, ratio);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    char value[64];
    snprintf(value, sizeof(value), "%.17g", ratio);
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = fprintf(reference, "%s\n", out) > 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, value))
        validated = ny_read_verified(batch, "bench-ratio", reference);
      if (validated && strlen(validated) < cap)
        snprintf(out, cap, "%s", validated);
      free(validated);
      fclose(reference);
      fclose(batch);
    } else {
      if (reference) fclose(reference);
      if (batch) fclose(batch);
    }
  }
#endif
}

static void bench_geomean_text_c(char *out, size_t cap, double log_sum,
                                 size_t count) {
  if (!count) {
    snprintf(out, cap, "—");
    return;
  }
  char ratio[32];
  bench_ratio_text_c(ratio, sizeof(ratio), exp(log_sum / (double)count));
  snprintf(out, cap, "%s (n=%zu)", ratio, count);
}

static void bench_geomean_text(char *out, size_t cap, double log_sum,
                               size_t count) {
  bench_geomean_text_c(out, cap, log_sum, count);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    char sum[64], n[32];
    snprintf(sum, sizeof(sum), "%.17g", log_sum);
    snprintf(n, sizeof(n), "%zu", count);
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = fprintf(reference, "%s\n", out) > 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, sum) && ny_read_field(batch, n))
        validated = ny_read_verified(batch, "bench-geomean", reference);
      if (validated && strlen(validated) < cap)
        snprintf(out, cap, "%s", validated);
      free(validated);
      fclose(reference);
      fclose(batch);
    } else {
      if (reference) fclose(reference);
      if (batch) fclose(batch);
    }
  }
#endif
}

static const char *bench_engine_label(const char *engine) {
  if (!engine || !*engine)
    return "aot";
  return strcmp(engine, "native") == 0 ? "NYR" : engine;
}

static void bench_live_ratio(char *out, size_t cap, double numerator,
                             double denominator, int valid) {
  if (!valid || denominator <= 0.0) {
    snprintf(out, cap, "—");
    return;
  }
  double ratio = numerator / denominator;
  bench_ratio_text(out, cap, ratio);
}

/*
 * A route under the 100ns timer floor beside a reference that does measurable
 * work with the same checksum is at least floor/reference as fast: show
 * "<0.01x" instead of "—" when that bound is below 0.01. Display only.
 */
static void bench_live_ratio_bound(char *out, size_t cap,
                                   const bench_stats_t *a,
                                   const bench_stats_t *b, int ok) {
  if (ok || !a || !b || a->count <= 0 || b->count <= 0 || a->failure_count ||
      b->failure_count || a->unstable || b->unstable || !a->checksum_seen ||
      !b->checksum_seen || !a->checksum_consistent ||
      !b->checksum_consistent || !a->checksum[0] ||
      strcmp(a->checksum, b->checksum) != 0 || a->median <= 0.0 ||
      bench_signal(a->median) || !bench_ratio_signal(b->median) ||
      0.0001 / b->median >= 0.01)
    return;
  snprintf(out, cap, "<0.01x");
}

static void bench_live_mark_fallback(char *text, size_t cap, int fallback) {
  if (!fallback || !text || !*text || strcmp(text, "—") == 0)
    return;
  char marked[32];
  snprintf(marked, sizeof(marked), "~%s", text);
  snprintf(text, cap, "%s", marked);
}

static void bench_live_cell(char *out, size_t cap, const char *text, int width,
                            const char *color) {
  if (!out || cap == 0)
    return;
  if (!text)
    text = "—";
  int pad = width - (int)bench_disp_width(text);
  if (pad < 0)
    pad = 0;
  snprintf(out, cap, "%*s%s%s%s", pad, "", nyt_clr(color), text,
           nyt_clr(NYT_RESET));
}

static const char *bench_live_ratio_color(const char *ratio) {
  if (!ratio || !*ratio || strcmp(ratio, "—") == 0)
    return NYT_GRAY;
  const char *number = ratio[0] == '<' ? ratio + 1 : ratio;
  char *end = NULL;
  double value = strtod(number, &end);
  if (end == number)
    return NYT_GRAY;
  return value <= 1.0 ? NYT_GREEN : (value <= 2.0 ? NYT_YELLOW : NYT_RED);
}

static bool bench_timer_floor_name(const char *name) {
  return name && strcmp(name, "startup") == 0;
}

/*
 * Live rows are printed while fixtures finish, before a BenchRow exists, so
 * the focus rule is applied to the worker result directly.  Diagnostics and
 * the recorded table use bench_focus_row_visible; both must agree.
 */
static int bench_live_focus_visible(const char *name,
                                    const bench_worker_result_t *result) {
  if (!bench_focus || bench_focus_single || !result)
    return 1;
  if (result->ny.failure_count || result->llvm.failure_count ||
      result->c.failure_count || result->gcc.failure_count ||
      result->nyc.failure_count)
    return 1;
  if (result->ny.count <= 0 || result->ny.unstable || result->llvm.unstable ||
      result->c.unstable || result->gcc.unstable || result->nyc.unstable)
    return 1;
  if (!result->ny.checksum_seen)
    return 1;
  const bench_stats_t *refs[] = {&result->c, &result->llvm, &result->gcc,
                                 &result->nyc};
  double best = 0.0;
  for (size_t i = 0; i < sizeof(refs) / sizeof(refs[0]); i++) {
    const bench_stats_t *s = refs[i];
    if (s->count <= 0 || !s->checksum_seen || !s->checksum_consistent ||
        !bench_ratio_signal(s->median))
      continue;
    if (strcmp(s->checksum, result->ny.checksum) != 0)
      continue;
    if (best <= 0.0 || s->median < best)
      best = s->median;
  }
  if (best <= 0.0 || result->ny.median <= 0.0 ||
      !bench_ratio_signal(result->ny.median))
    return 1;
  (void)name;
  return result->ny.median / best >= 1.0 + bench_focus_pct / 100.0;
}

/*
 * While fixtures run in parallel, a conflicting-samples (NOISY) row is usually
 * contention, and the serial confirmation pass re-measures it and prints the
 * verdict. Showing the provisional row only taught readers to ignore NOISY.
 */
static int bench_defer_unstable_rows;
static void bench_live_fixture_result(const char *name,
                                      const bench_worker_result_t *result) {
  if (!bench_live_focus_visible(name, result))
    return;
  if (bench_defer_unstable_rows &&
      !(result->ny.failure_count || result->llvm.failure_count ||
        result->c.failure_count || result->gcc.failure_count ||
        result->nyc.failure_count) &&
      (result->ny.unstable || result->llvm.unstable || result->c.unstable ||
       result->gcc.unstable || result->nyc.unstable))
    return;
  char compile_ny[32], compile_llvm[32], compile_gcc[32];
  char native[32], llvm[32], c_host[32], gcc[32], nyc[32];
  char native_c[32], native_gcc[32], llvm_c[32], native_llvm[32], nyc_c[32];
  bench_ms_text(result->ny.compile_ms, result->ny.compile_count > 0, compile_ny,
                sizeof(compile_ny));
  bench_ms_text(result->llvm.compile_ms, result->llvm.compile_count > 0,
                compile_llvm, sizeof(compile_llvm));
  bench_ms_text(result->gcc.compile_ms, result->gcc.compile_count > 0,
                compile_gcc, sizeof(compile_gcc));
  bench_ms_text(result->ny.median, result->ny.count > 0, native,
                sizeof(native));
  bench_ms_text(result->llvm.median, result->llvm.count > 0, llvm,
                sizeof(llvm));
  bench_ms_text(result->c.median, result->c.count > 0, c_host, sizeof(c_host));
  bench_ms_text(result->gcc.median, result->gcc.count > 0, gcc, sizeof(gcc));
  bench_ms_text(result->nyc.median, result->nyc.count > 0, nyc, sizeof(nyc));
  bench_live_mark_fallback(native, sizeof(native),
                           result->ny.timer_fallback_count > 0);
  bench_live_mark_fallback(llvm, sizeof(llvm),
                           result->llvm.timer_fallback_count > 0);
  bool timer_control = bench_timer_floor_name(name);
  int (*pair_ok)(const bench_stats_t *, const bench_stats_t *) =
      timer_control ? bench_live_floor_pair : bench_live_pair_comparable;
  int nc_ok = pair_ok(&result->ny, &result->c);
  int ng_ok = pair_ok(&result->ny, &result->gcc);
  int lc_ok = pair_ok(&result->llvm, &result->c);
  /*
   * The live row has to agree with the report it becomes: a NYR/LLVM ratio
   * needs both routes clear of the clock-quantised 500ns floor, except on the
   * startup control whose mutual ratios are the measurement.
   */
  int nl_ok = pair_ok(&result->ny, &result->llvm) &&
              (timer_control || (bench_ratio_signal(result->ny.median) &&
                                 bench_ratio_signal(result->llvm.median)));
  int cn_ok = pair_ok(&result->c, &result->nyc);
  bench_live_ratio(native_c, sizeof(native_c), result->ny.median,
                   result->c.median, nc_ok);
  bench_live_ratio(native_gcc, sizeof(native_gcc), result->ny.median,
                   result->gcc.median, ng_ok);
  bench_live_ratio(llvm_c, sizeof(llvm_c), result->llvm.median,
                   result->c.median, lc_ok);
  bench_live_ratio(native_llvm, sizeof(native_llvm), result->ny.median,
                   result->llvm.median, nl_ok);
  bench_live_ratio(nyc_c, sizeof(nyc_c), result->nyc.median, result->c.median,
                   cn_ok);
  if (!timer_control) {
    /*
     * Same below-floor bound as the summary rows (bench_print_ratio_or_bound).
     */
    bench_live_ratio_bound(native_c, sizeof(native_c), &result->ny, &result->c,
                           nc_ok);
    bench_live_ratio_bound(native_gcc, sizeof(native_gcc), &result->ny,
                           &result->gcc, ng_ok);
    bench_live_ratio_bound(llvm_c, sizeof(llvm_c), &result->llvm, &result->c,
                           lc_ok);
    bench_live_ratio_bound(native_llvm, sizeof(native_llvm), &result->ny,
                           &result->llvm, nl_ok);
    bench_live_ratio_bound(nyc_c, sizeof(nyc_c), &result->nyc, &result->c,
                           cn_ok);
  }
  const char *status = "ok";
  if (result->ny.failure_count || result->llvm.failure_count ||
      result->c.failure_count || result->gcc.failure_count ||
      result->nyc.failure_count)
    status = "FAIL";
  else if ((result->ny.checksum_seen && !result->ny.checksum_consistent) ||
           (result->llvm.checksum_seen && !result->llvm.checksum_consistent) ||
           (result->c.checksum_seen && !result->c.checksum_consistent) ||
           (result->gcc.checksum_seen && !result->gcc.checksum_consistent) ||
           (result->nyc.checksum_seen && !result->nyc.checksum_consistent) ||
           (result->ny.checksum_seen && result->c.checksum_seen &&
            strcmp(result->ny.checksum, result->c.checksum) != 0) ||
           (result->ny.checksum_seen && result->llvm.checksum_seen &&
            strcmp(result->ny.checksum, result->llvm.checksum) != 0) ||
           (result->c.checksum_seen && result->gcc.checksum_seen &&
            strcmp(result->c.checksum, result->gcc.checksum) != 0) ||
           (result->c.checksum_seen && result->nyc.checksum_seen &&
            strcmp(result->c.checksum, result->nyc.checksum) != 0))
    status = "MISMATCH";
  else if (result->ny.unstable || result->llvm.unstable || result->c.unstable ||
           result->gcc.unstable || result->nyc.unstable)
    status = "NOISY";
  else if (!result->ny.count)
    status = "NO-TIME";
  else if (!result->c.count)
    status = "NY/LLVM";
  else if (!result->ny.checksum_seen || !result->c.checksum_seen ||
           (result->llvm.count > 0 && !result->llvm.checksum_seen) ||
           (result->gcc.count > 0 && !result->gcc.checksum_seen) ||
           (result->nyc.count > 0 && !result->nyc.checksum_seen))
    status = "NO-CHECK";
  else if (result->ny.timer_fallback_count || result->llvm.timer_fallback_count)
    status = "TIMER-FB";
  else if (!timer_control &&
           ((result->ny.count > 0 && !bench_signal(result->ny.median)) ||
            (result->llvm.count > 0 && !bench_signal(result->llvm.median)) ||
            (result->c.count > 0 && !bench_signal(result->c.median)) ||
            (result->gcc.count > 0 && !bench_signal(result->gcc.median)) ||
            (result->nyc.count > 0 && !bench_signal(result->nyc.median))))
    status = "LOW";
  const char *status_color =
      (strcmp(status, "ok") == 0) ? NYT_GREEN
      : (strcmp(status, "FAIL") == 0 || strcmp(status, "MISMATCH") == 0)
          ? NYT_RED
          : NYT_YELLOW;
  BenchUiLayout l = bench_ui_layout();
  char label[128], status_label[32];
  bench_clip(name, l.name, label, sizeof(label));
  bench_clip(status, l.status, status_label, sizeof(status_label));
  char nc_cell[64], ng_cell[64], lc_cell[64], nl_cell[64], cn_cell[64];
  char c_ny_cell[64], c_llvm_cell[64], c_gcc_cell[64];
  char native_cell[64], llvm_cell[64], c_cell[64], gcc_cell[64], nyc_cell[64];
  bench_live_cell(nc_cell, sizeof(nc_cell), native_c, l.ratio,
                  bench_live_ratio_color(native_c));
  bench_live_cell(ng_cell, sizeof(ng_cell), native_gcc, l.ratio_gcc,
                  bench_live_ratio_color(native_gcc));
  bench_live_cell(lc_cell, sizeof(lc_cell), llvm_c, l.ratio,
                  bench_live_ratio_color(llvm_c));
  bench_live_cell(nl_cell, sizeof(nl_cell), native_llvm, l.ratio_wide,
                  bench_live_ratio_color(native_llvm));
  bench_live_cell(cn_cell, sizeof(cn_cell), nyc_c, l.ratio,
                  bench_live_ratio_color(nyc_c));
  bench_live_cell(c_ny_cell, sizeof(c_ny_cell), compile_ny, l.compile_ny,
                  NYT_GRAY);
  bench_live_cell(c_llvm_cell, sizeof(c_llvm_cell), compile_llvm,
                  l.compile_llvm, NYT_GRAY);
  bench_live_cell(c_gcc_cell, sizeof(c_gcc_cell), compile_gcc, l.compile_gcc,
                  NYT_GRAY);
  bench_live_cell(native_cell, sizeof(native_cell), native, l.native,
                  NYT_RESET);
  bench_live_cell(llvm_cell, sizeof(llvm_cell), llvm, l.llvm, NYT_RESET);
  bench_live_cell(c_cell, sizeof(c_cell), c_host, l.c_host, NYT_RESET);
  bench_live_cell(gcc_cell, sizeof(gcc_cell), gcc, l.gcc, NYT_RESET);
  bench_live_cell(nyc_cell, sizeof(nyc_cell), nyc, l.nyc, NYT_GRAY);
  /*
   * The GCC cells carry their own separator so a run without GCC drops the
   * columns entirely instead of leaving a gap.
   */
  char c_gcc_sp[72] = "", gcc_sp[72] = "", ng_sp[72] = "";
  if (bench_gcc_shown) {
    snprintf(c_gcc_sp, sizeof(c_gcc_sp), " %s", c_gcc_cell);
    snprintf(gcc_sp, sizeof(gcc_sp), " %s", gcc_cell);
    snprintf(ng_sp, sizeof(ng_sp), " %s", ng_cell);
  }
  char line[1536];
  int n = snprintf(line, sizeof(line), "%s%s%s%s%*s %s%s%s%*s",
                   nyt_clr(NYT_BOLD), nyt_clr(NYT_CYAN), label,
                   nyt_clr(NYT_RESET), l.name - (int)bench_disp_width(label),
                   "", nyt_clr(status_color), status_label, nyt_clr(NYT_RESET),
                   l.status - (int)bench_disp_width(status_label), "");
  if (n > 0 && (size_t)n < sizeof(line)) {
    int added;
    if (l.tier == 0)
      added = snprintf(line + n, sizeof(line) - (size_t)n,
                       " %s %s %s%s %s %s%s\n", native_cell, llvm_cell,
                       c_cell, gcc_sp, nyc_cell, nc_cell, ng_sp);
    else if (l.tier == 1)
      added = snprintf(line + n, sizeof(line) - (size_t)n,
                       " %s %s%s %s %s %s%s %s %s%s\n", c_ny_cell,
                       c_llvm_cell, c_gcc_sp, native_cell, llvm_cell, c_cell,
                       gcc_sp, nyc_cell, nc_cell, ng_sp);
    else if (l.tier == 2)
      added = snprintf(line + n, sizeof(line) - (size_t)n,
                       " %s %s%s %s %s %s%s %s %s%s %s\n", c_ny_cell,
                       c_llvm_cell, c_gcc_sp, native_cell, llvm_cell, c_cell,
                       gcc_sp, nyc_cell, nc_cell, ng_sp, nl_cell);
    else
      added = snprintf(line + n, sizeof(line) - (size_t)n,
                       " %s %s%s %s %s %s%s %s %s%s %s %s %s\n", c_ny_cell,
                       c_llvm_cell, c_gcc_sp, native_cell, llvm_cell, c_cell,
                       gcc_sp, nyc_cell, nc_cell, ng_sp, lc_cell, nl_cell,
                       cn_cell);
    if (added > 0)
      n += added;
  }
  if (n <= 0)
    return;
  size_t len = (size_t)n < sizeof(line) ? (size_t)n : sizeof(line) - 1;
#ifdef _WIN32
  fwrite(line, 1, len, stdout);
  fflush(stdout);
#else
  (void)write(STDOUT_FILENO, line, len);
#endif
}

static bench_worker_result_t
bench_measure_shape(const char *bin, const char *shape, const char *opt_level,
                    const char *tier, const char *engine, const char *target,
                    int compare_llvm, int compare_gcc, int warmup, int runs,
                    int timeout_sec) {
  bench_worker_result_t result = {0};
  double wall_start = now_ms();
  result.ny = bench_measure_ny(bin, shape, opt_level, tier, engine, target,
                               warmup, runs, timeout_sec);
  if (compare_llvm) {
    const char *llvm_engine =
        (!engine || strcmp(engine, "aot") == 0 || strcmp(engine, "native") == 0)
            ? "mcjit"
            : engine;
    result.llvm = bench_measure_ny(bin, shape, opt_level, tier, llvm_engine,
                                   "llvm", warmup, runs, timeout_sec);
  }
  result.c = bench_measure_c(shape, opt_level, warmup, runs, timeout_sec,
                             BENCH_C_COMPILER_HOST, NULL, 0);
  if (compare_gcc) {
    result.gcc = bench_measure_c(shape, opt_level, warmup, runs, timeout_sec,
                                 BENCH_C_COMPILER_GCC, result.gcc_note,
                                 sizeof(result.gcc_note));
    if (result.gcc.count && !result.gcc.checksum_seen) {
      result.gcc.failure_count++;
      snprintf(result.gcc_note, sizeof(result.gcc_note),
               "GCC execution omitted its checksum");
    }
    if (result.gcc.checksum_seen && result.c.checksum_seen &&
        strcmp(result.gcc.checksum, result.c.checksum) != 0)
      snprintf(result.gcc_note, sizeof(result.gcc_note),
               "GCC checksum %.64s differs from C %.64s", result.gcc.checksum,
               result.c.checksum);
  }
  result.nyc = bench_measure_c(shape, opt_level, warmup, runs, timeout_sec,
                               BENCH_C_COMPILER_NYC, result.nyc_note,
                               sizeof(result.nyc_note));
  if (result.nyc.count && !result.nyc.checksum_seen) {
    result.nyc.failure_count++;
    snprintf(result.nyc_note, sizeof(result.nyc_note),
             "NYC execution omitted its checksum");
  }
  if (result.nyc.checksum_seen && result.c.checksum_seen &&
      strcmp(result.nyc.checksum, result.c.checksum) != 0)
    snprintf(result.nyc_note, sizeof(result.nyc_note),
             "NYC checksum %.64s differs from C %.64s", result.nyc.checksum,
             result.c.checksum);
  result.wall_ms = now_ms() - wall_start;
  return result;
}

#ifndef _WIN32
static int bench_run_worker_jobs_steal(BenchJob *jobs, size_t job_count,
                                       _Atomic size_t *next_job,
                                       const char *bin, const char *opt_level,
                                       const char *tier, const char *engine,
                                       const char *target, int compare_llvm,
                                       int compare_gcc, int warmup, int runs,
                                       int timeout_sec, FILE *result_file,
                                       unsigned char *done_flags) {
  for (;;) {
    size_t i = atomic_fetch_add(next_job, 1);
    if (i >= job_count)
      break;
    bench_worker_result_t result = bench_measure_shape(
        bin, jobs[i].shape, opt_level, tier, engine, target, compare_llvm,
        compare_gcc, warmup, runs, timeout_sec);
    if (result_file) {
      if (fwrite(&i, sizeof(i), 1, result_file) != 1 ||
          fwrite(&result, sizeof(result), 1, result_file) != 1)
        return 0;
    } else {
      jobs[i].result = result;
      if (done_flags)
        done_flags[i] = 1;
    }
    bench_live_fixture_result(jobs[i].name, &result);
  }
  return 1;
}
#endif

static int bench_run_worker_jobs(BenchJob *jobs, size_t job_count,
                                 size_t worker_id, size_t worker_count,
                                 const char *bin, const char *opt_level,
                                 const char *tier, const char *engine,
                                 const char *target, int compare_llvm,
                                 int compare_gcc, int warmup, int runs,
                                 int timeout_sec, FILE *result_file) {
  for (size_t i = worker_id; i < job_count; i += worker_count) {
    bench_worker_result_t result = bench_measure_shape(
        bin, jobs[i].shape, opt_level, tier, engine, target, compare_llvm,
        compare_gcc, warmup, runs, timeout_sec);
    if (result_file) {
      if (fwrite(&i, sizeof(i), 1, result_file) != 1 ||
          fwrite(&result, sizeof(result), 1, result_file) != 1)
        return 0;
    } else {
      jobs[i].result = result;
    }
    bench_live_fixture_result(jobs[i].name, &result);
  }
  return 1;
}

static void bench_print_row(const BenchRow *r, int show_c, int show_llvm);
static int bench_focus_row_visible(const BenchRow *r);
static int bench_native_c_comparable(const BenchRow *r);
static double bench_native_c_gate_ratio(double measured, int confirmed,
                                        double confirmation_ratio,
                                        int confirmation_passed);
static int bench_native_gcc_comparable(const BenchRow *r);
static int bench_gcc_c_comparable(const BenchRow *r);
static int bench_llvm_c_comparable(const BenchRow *r);
static int bench_native_llvm_comparable(const BenchRow *r);
static const char *bench_row_status(const BenchRow *r);

/*
 * Memory-bandwidth-heavy fixtures (`features [... "serial"]`) are re-measured
 * alone after the parallel pass: with 24 workers their timings swing with
 * whatever else runs, which churned the ranked gap list between reports.
 */
static bool bench_shape_serial(const char *shape) {
  char *raw = shape_meta_string(shape, "features");
  bool serial = false;
  for (const char *p = raw ? strstr(raw, "serial") : NULL; p; p = strstr(p + 1, "serial")) {
    char before = p == raw ? ' ' : p[-1], after = p[6];
    if (!isalnum((unsigned char)before) && before != '-' && before != '_' &&
        !isalnum((unsigned char)after) && after != '-' && after != '_') {
      serial = true;
      break;
    }
  }
  free(raw);
  return serial;
}

static double bench_shape_budget(const char *shape, const char *key) {
  char *raw = shape_meta_string(shape, key);
  if (!raw || !*raw) {
    free(raw);
    return 0.0;
  }
  char *end = NULL;
  double value = strtod(raw, &end);
  while (end && *end && isspace((unsigned char)*end))
    ++end;
  bool ok = end && end != raw && *end == '\0' && value > 0.0;
  free(raw);
  return ok ? value : 0.0;
}

static size_t bench_shape_size_budget(const char *shape, const char *key) {
  char *raw = shape_meta_string(shape, key);
  if (!raw || !*raw) {
    free(raw);
    return 0;
  }
  errno = 0;
  char *end = NULL;
  unsigned long long value = strtoull(raw, &end, 10);
  while (end && *end && isspace((unsigned char)*end))
    ++end;
  bool ok = errno == 0 && end && end != raw && *end == '\0' && value > 0 &&
            value <= (unsigned long long)SIZE_MAX;
  free(raw);
  return ok ? (size_t)value : 0;
}

/*
 * Unlike time/code-size budgets, static-island quality limits deliberately
 * accept zero so fixtures can require allocation/helper/check-free optimized
 * paths. The boolean return distinguishes an explicit zero from no metadata.
 */
static int bench_shape_size_limit(const char *shape, const char *key,
                                  size_t *out) {
  if (out)
    *out = 0;
  if (!out)
    return 0;
  char *raw = shape_meta_string(shape, key);
  if (!raw || !*raw) {
    free(raw);
    return 0;
  }
  errno = 0;
  char *end = NULL;
  unsigned long long value = strtoull(raw, &end, 10);
  while (end && *end && isspace((unsigned char)*end))
    ++end;
  bool ok = errno == 0 && end && end != raw && *end == '\0' &&
            value <= (unsigned long long)SIZE_MAX;
  free(raw);
  if (!ok)
    return 0;
  *out = (size_t)value;
  return 1;
}

static void bench_record_result(
    BenchTable *table, int *measured, int verbose, int compare_llvm,
    const char *engine,
    const char *target, const char *compile_profile, int warmup, int runs,
    int timeout_sec, const char *shape, const char *name,
    const bench_worker_result_t *result, int suppress_success_row,
    int llvm_confirmation_seen, double llvm_confirmation_ratio,
    int llvm_confirmation_passed, int c_confirmation_seen,
    double c_confirmation_ratio, int c_confirmation_passed) {
  BenchRow row = {0};
  snprintf(row.name, sizeof(row.name), "%s", name);
  snprintf(row.path, sizeof(row.path), "%s", shape);
  snprintf(row.backend, sizeof(row.backend), "%s",
           engine && strcmp(engine, "aot") != 0 && strcmp(engine, "native") != 0
               ? "llvm"
               : (target && *target ? target : "host"));
  snprintf(row.engine, sizeof(row.engine), "%s",
           engine && *engine ? engine : "aot");
  snprintf(row.cache, sizeof(row.cache), "%s", bench_cache_state());
  snprintf(row.ny_argv, sizeof(row.ny_argv), "%s", result->ny.compile_argv);
  snprintf(row.ny_stats_argv, sizeof(row.ny_stats_argv), "%s",
           result->ny.stats_argv);
  row.wall_ms = result->wall_ms;
  row.ny_ms = result->ny.median;
  row.ny_compile_ms = result->ny.compile_ms;
  row.ny_link_ms = result->ny.link_ms;
  row.ny_jit_compile_ms = result->ny.jit_compile_ms;
  row.ny_jit_run_ms = result->ny.jit_run_ms;
  row.ny_opt_ms = result->ny.opt_ms;
  row.ny_total_ms = result->ny.wall_ms;
  row.ny_code_bytes = result->ny.code_bytes;
  row.ny_code_bytes_seen = result->ny.code_bytes_seen;
  row.ny_specialization_code_bytes = result->ny.specialization_code_bytes;
  row.ny_specialization_code_functions =
      result->ny.specialization_code_functions;
  row.ny_specialization_max_function_bytes =
      result->ny.specialization_max_function_bytes;
  row.ny_specialization_metrics_seen = result->ny.specialization_metrics_seen;
  row.ny_peak_compiler_rss_kb = result->ny.peak_compiler_rss_kb;
  row.ny_peak_compiler_rss_seen = result->ny.peak_compiler_rss_seen;
  row.ny_runtime_calls = result->ny.runtime_calls;
  row.ny_dynamic_ops = result->ny.dynamic_ops;
  row.ny_tag_checks = result->ny.tag_checks;
  row.ny_box_unbox = result->ny.box_unbox;
  row.ny_heap_allocations = result->ny.heap_allocations;
  row.ny_bounds_checks = result->ny.bounds_checks;
  row.ny_direct_calls = result->ny.direct_calls;
  row.ny_indirect_calls = result->ny.indirect_calls;
  row.ny_unknown_effects = result->ny.unknown_effects;
  row.ny_alias_unresolved = result->ny.alias_unresolved;
  row.ny_vector_attempted = result->ny.vector_attempted;
  row.ny_vector_rejected = result->ny.vector_rejected;
  row.ny_vectorized = result->ny.vectorized;
  row.ny_spills = result->ny.spills;
  row.ny_reloads = result->ny.reloads;
  row.ny_program_spills = result->ny.program_spills;
  row.ny_core_spills = result->ny.core_spills;
  row.ny_program_reloads = result->ny.program_reloads;
  row.ny_core_reloads = result->ny.core_reloads;
  row.ny_static_metrics_seen = result->ny.static_metrics_seen;
  row.ny_hw_cycles = result->ny.hw_cycles;
  row.ny_hw_instructions = result->ny.hw_instructions;
  row.ny_hw_branches = result->ny.hw_branches;
  row.ny_hw_branch_misses = result->ny.hw_branch_misses;
  row.ny_hw_cache_misses = result->ny.hw_cache_misses;
  row.ny_hw_l1_dcache_load_misses = result->ny.hw_l1_dcache_load_misses;
  row.ny_hw_counters_seen = result->ny.hw_counters_seen;
  row.llvm_hw_cycles = result->llvm.hw_cycles;
  row.llvm_hw_instructions = result->llvm.hw_instructions;
  row.llvm_hw_branches = result->llvm.hw_branches;
  row.llvm_hw_branch_misses = result->llvm.hw_branch_misses;
  row.llvm_hw_cache_misses = result->llvm.hw_cache_misses;
  row.llvm_hw_l1_dcache_load_misses = result->llvm.hw_l1_dcache_load_misses;
  row.llvm_hw_counters_seen = result->llvm.hw_counters_seen;
  row.c_hw_cycles = result->c.hw_cycles;
  row.c_hw_instructions = result->c.hw_instructions;
  row.c_hw_branches = result->c.hw_branches;
  row.c_hw_branch_misses = result->c.hw_branch_misses;
  row.c_hw_l1_dcache_load_misses = result->c.hw_l1_dcache_load_misses;
  row.c_hw_counters_seen = result->c.hw_counters_seen;
  row.ny_runtime_alloc_count = result->ny.runtime_alloc_count;
  row.ny_runtime_realloc_count = result->ny.runtime_realloc_count;
  row.ny_runtime_counters_seen = result->ny.runtime_counters_seen;
  row.ny_runs = (int)result->ny.count;
  row.ny_timer_fallback = result->ny.timer_fallback_count > 0;
  row.ny_fixture_timer = result->ny.fixture_timer_count > 0;
  row.ny_wrapper_timer = result->ny.wrapper_timer_count > 0;
  row.ny_rc = result->ny.last_rc;
  row.ny_failures = result->ny.failure_count;
  row.ny_min = result->ny.min;
  row.ny_max = result->ny.max;
  row.ny_p95 = result->ny.p95;
  row.ny_dispersion_pct = result->ny.dispersion_pct;
  row.ny_noise_pct = result->ny.noise_pct;
  row.ny_unstable = result->ny.unstable;
  row.llvm_ms = result->llvm.median;
  row.llvm_compile_ms = result->llvm.compile_ms;
  row.llvm_opt_ms = result->llvm.opt_ms;
  row.llvm_jit_compile_ms = result->llvm.jit_compile_ms;
  row.llvm_total_ms = result->llvm.wall_ms;
  row.llvm_runs = (int)result->llvm.count;
  row.llvm_timer_fallback = result->llvm.timer_fallback_count > 0;
  row.llvm_fixture_timer = result->llvm.fixture_timer_count > 0;
  row.llvm_wrapper_timer = result->llvm.wrapper_timer_count > 0;
  row.llvm_rc = result->llvm.last_rc;
  row.llvm_failures = result->llvm.failure_count;
  row.llvm_min = result->llvm.min;
  row.llvm_max = result->llvm.max;
  row.llvm_p95 = result->llvm.p95;
  row.llvm_dispersion_pct = result->llvm.dispersion_pct;
  row.llvm_noise_pct = result->llvm.noise_pct;
  row.llvm_unstable = result->llvm.unstable;
  row.c_ms = result->c.median;
  row.c_compile_ms = result->c.compile_ms;
  row.gcc_ms = result->gcc.median;
  row.gcc_compile_ms = result->gcc.compile_ms;
  row.gcc_available = result->gcc.count > 0;
  snprintf(row.gcc_note, sizeof(row.gcc_note), "%s", result->gcc_note);
  row.gcc_runs = (int)result->gcc.count;
  row.gcc_rc = result->gcc.last_rc;
  row.gcc_failures = result->gcc.failure_count;
  row.gcc_fixture_timer = result->gcc.fixture_timer_count > 0;
  row.gcc_timer_fallback = result->gcc.timer_fallback_count > 0;
  row.gcc_total_ms = result->gcc.wall_ms;
  row.gcc_min = result->gcc.min;
  row.gcc_max = result->gcc.max;
  row.gcc_p95 = result->gcc.p95;
  row.gcc_dispersion_pct = result->gcc.dispersion_pct;
  row.gcc_noise_pct = result->gcc.noise_pct;
  row.gcc_unstable = result->gcc.unstable;
  snprintf(row.gcc_checksum, sizeof(row.gcc_checksum), "%s",
           result->gcc.checksum_seen ? result->gcc.checksum : "");
  row.nyc_ms = result->nyc.median;
  row.nyc_compile_ms = result->nyc.compile_ms;
  row.nyc_available = result->nyc.count > 0;
  snprintf(row.nyc_note, sizeof(row.nyc_note), "%s", result->nyc_note);
  row.nyc_runs = (int)result->nyc.count;
  row.nyc_rc = result->nyc.last_rc;
  row.nyc_failures = result->nyc.failure_count;
  row.nyc_fixture_timer = result->nyc.fixture_timer_count > 0;
  row.nyc_timer_fallback = result->nyc.timer_fallback_count > 0;
  row.nyc_total_ms = result->nyc.wall_ms;
  row.nyc_min = result->nyc.min;
  row.nyc_max = result->nyc.max;
  row.nyc_p95 = result->nyc.p95;
  row.nyc_dispersion_pct = result->nyc.dispersion_pct;
  row.nyc_noise_pct = result->nyc.noise_pct;
  row.nyc_unstable = result->nyc.unstable;
  snprintf(row.nyc_checksum, sizeof(row.nyc_checksum), "%s",
           result->nyc.checksum_seen ? result->nyc.checksum : "");
  row.c_total_ms = result->c.wall_ms;
  row.c_runs = (int)result->c.count;
  row.c_fixture_timer = result->c.fixture_timer_count > 0;
  row.c_rc = result->c.last_rc;
  row.c_failures = result->c.failure_count;
  row.c_min = result->c.min;
  row.c_max = result->c.max;
  row.c_p95 = result->c.p95;
  row.c_dispersion_pct = result->c.dispersion_pct;
  row.c_noise_pct = result->c.noise_pct;
  row.c_unstable = result->c.unstable;
  row.native_c_budget = bench_shape_budget(shape, "max_native_c_ratio");
  row.native_llvm_budget = bench_shape_budget(shape, "max_native_llvm_ratio");
  row.native_llvm_confirmation_seen = llvm_confirmation_seen;
  row.native_llvm_confirmation_ratio = llvm_confirmation_ratio;
  row.native_llvm_confirmation_passed = llvm_confirmation_passed;
  row.native_c_confirmation_seen = c_confirmation_seen;
  row.native_c_confirmation_ratio = c_confirmation_ratio;
  row.native_c_confirmation_passed = c_confirmation_passed;
  row.compile_ms_budget = bench_shape_budget(shape, "max_ny_compile_ms");
  row.code_bytes_budget = bench_shape_size_budget(shape, "max_ny_code_bytes");
  row.specialization_code_bytes_budget =
      bench_shape_size_budget(shape, "max_ny_specialization_code_bytes");
  row.specialization_function_bytes_budget =
      bench_shape_size_budget(shape, "max_ny_specialization_function_bytes");
  row.compiler_rss_budget_kb =
      bench_shape_size_budget(shape, "max_ny_peak_compiler_rss_kb");
  if (bench_shape_size_limit(shape, "max_ny_heap_allocations",
                             &row.heap_allocations_budget))
    row.static_budget_mask |= 1u << 0;
  if (bench_shape_size_limit(shape, "max_ny_runtime_calls",
                             &row.runtime_calls_budget))
    row.static_budget_mask |= 1u << 1;
  if (bench_shape_size_limit(shape, "max_ny_bounds_checks",
                             &row.bounds_checks_budget))
    row.static_budget_mask |= 1u << 2;
  if (bench_shape_size_limit(shape, "max_ny_indirect_calls",
                             &row.indirect_calls_budget))
    row.static_budget_mask |= 1u << 3;
  if (bench_shape_size_limit(shape, "max_ny_unknown_effects",
                             &row.unknown_effects_budget))
    row.static_budget_mask |= 1u << 4;
  if (bench_shape_size_limit(shape, "max_ny_alias_unresolved",
                             &row.alias_unresolved_budget))
    row.static_budget_mask |= 1u << 5;
  if (bench_shape_size_limit(shape, "max_ny_spills", &row.spills_budget))
    row.static_budget_mask |= 1u << 6;
  if (bench_shape_size_limit(shape, "max_ny_reloads", &row.reloads_budget))
    row.static_budget_mask |= 1u << 7;
  if (row.compile_ms_budget > 0.0 && row.ny_compile_ms > row.compile_ms_budget)
    row.budget_failed = 1;
  if (row.code_bytes_budget > 0 && row.ny_code_bytes_seen &&
      row.ny_code_bytes > row.code_bytes_budget)
    row.budget_failed = 1;
  if ((row.specialization_code_bytes_budget > 0 ||
       row.specialization_function_bytes_budget > 0) &&
      !row.ny_specialization_metrics_seen)
    row.budget_failed = 1;
  if (row.specialization_code_bytes_budget > 0 &&
      row.ny_specialization_code_bytes > row.specialization_code_bytes_budget)
    row.budget_failed = 1;
  if (row.specialization_function_bytes_budget > 0 &&
      row.ny_specialization_max_function_bytes >
          row.specialization_function_bytes_budget)
    row.budget_failed = 1;
#if defined(__linux__) || defined(__APPLE__)
  if (row.compiler_rss_budget_kb > 0 && !row.ny_peak_compiler_rss_seen)
    row.budget_failed = 1;
#endif
  if (row.compiler_rss_budget_kb > 0 && row.ny_peak_compiler_rss_seen &&
      row.ny_peak_compiler_rss_kb > row.compiler_rss_budget_kb)
    row.budget_failed = 1;
  if (row.static_budget_mask && !row.ny_static_metrics_seen)
    row.budget_failed = 1;
  if ((row.static_budget_mask & (1u << 0)) &&
      row.ny_heap_allocations > row.heap_allocations_budget)
    row.budget_failed = 1;
  if ((row.static_budget_mask & (1u << 1)) &&
      row.ny_runtime_calls > row.runtime_calls_budget)
    row.budget_failed = 1;
  if ((row.static_budget_mask & (1u << 2)) &&
      row.ny_bounds_checks > row.bounds_checks_budget)
    row.budget_failed = 1;
  if ((row.static_budget_mask & (1u << 3)) &&
      row.ny_indirect_calls > row.indirect_calls_budget)
    row.budget_failed = 1;
  if ((row.static_budget_mask & (1u << 4)) &&
      row.ny_unknown_effects > row.unknown_effects_budget)
    row.budget_failed = 1;
  if ((row.static_budget_mask & (1u << 5)) &&
      row.ny_alias_unresolved > row.alias_unresolved_budget)
    row.budget_failed = 1;
  if ((row.static_budget_mask & (1u << 6)) && row.ny_spills > row.spills_budget)
    row.budget_failed = 1;
  if ((row.static_budget_mask & (1u << 7)) &&
      row.ny_reloads > row.reloads_budget)
    row.budget_failed = 1;
  row.checksum_ok = 1;
  if (result->ny.checksum_seen)
    snprintf(row.ny_checksum, sizeof(row.ny_checksum), "%s",
             result->ny.checksum);
  if (result->llvm.checksum_seen)
    snprintf(row.llvm_checksum, sizeof(row.llvm_checksum), "%s",
             result->llvm.checksum);
  if (result->c.checksum_seen)
    snprintf(row.c_checksum, sizeof(row.c_checksum), "%s", result->c.checksum);
  const bench_stats_t *stats[] = {&result->ny, &result->llvm, &result->c,
                                  &result->gcc, &result->nyc};
  const char *reference = NULL;
  for (size_t i = 0; i < sizeof(stats) / sizeof(stats[0]); i++) {
    const bench_stats_t *s = stats[i];
    if (!s->checksum_seen)
      continue;
    if (!reference)
      reference = s->checksum;
    else if (strcmp(reference, s->checksum) != 0)
      row.checksum_ok = 0;
    if (!s->checksum_consistent)
      row.checksum_ok = 0;
  }
  if (reference)
    snprintf(row.checksum, sizeof(row.checksum), "%s", reference);
  if (row.native_c_budget > 0.0 && bench_native_c_comparable(&row) &&
      bench_native_c_gate_ratio(row.ny_ms / row.c_ms,
                                row.native_c_confirmation_seen,
                                row.native_c_confirmation_ratio,
                                row.native_c_confirmation_passed) >
          row.native_c_budget)
    row.budget_failed = 1;
  if (row.native_llvm_budget > 0.0 && bench_native_llvm_comparable(&row) &&
      row.ny_ms / row.llvm_ms > row.native_llvm_budget &&
      !row.native_llvm_confirmation_passed)
    row.budget_failed = 1;
  if (row.ny_runs > 0 || row.llvm_runs > 0 || row.c_runs > 0 ||
      row.ny_rc == 0 || row.llvm_rc == 0 || row.c_rc == 0) {
    (*measured)++;
  }
  /*
   * The focused table trims the display only; measurements are retained.
   */
  const int focus_visible = bench_focus_row_visible(&row);
  bench_rows_push(table, &row);
  if (focus_visible && !suppress_success_row)
    bench_print_row(&row, 1, compare_llvm);
  (void)verbose;
  (void)compile_profile;
  (void)warmup;
  (void)runs;
  (void)timeout_sec;
}

static const char *bench_ratio_color(double ratio) {
  if (ratio <= 0.0)
    return NYT_GRAY;
  if (ratio <= 1.0)
    return NYT_BOLD;
  if (ratio <= 2.0)
    return NYT_GREEN;
  if (ratio <= 3.0)
    return NYT_YELLOW;
  return NYT_RED;
}

static int bench_signal(double value) {
  /*
   * The fixtures time their kernels with a monotonic nanosecond clock.
   * Keep ratios for samples of at least 100ns; below that the row is
   * reported as low-signal and remains non-comparable.  Most real kernels
   * exceed this easily; only trivially-dead or empty loops fall below.
   */
  return value >= 0.0001;
}

/*
 * Margin for a *ratio*, as opposed to a sample that merely has signal.
 * The clock quantises at ~10ns, so a 100-200ns sample reports 20-30%
 * dispersion and a ratio built on it is noise: currying's LLVM route runs at
 * ~140ns because LLVM folds all three loops into closed form, and dividing
 * 4.4us of real work by it produced a headline "31.85x NYR/LLVM gap" that
 * measured the elision, not the code generator.  Requiring both sides of a
 * ratio to clear 500ns (5x the display gate) keeps genuine gaps and drops the
 * sub-microsecond rows; the startup control fixture has its own predicate and
 * is unaffected.
 */
static int bench_ratio_signal(double value) {
  return value >= 0.0005;
}

static int bench_row_low_signal(const BenchRow *r) {
  return r && ((r->ny_runs > 0 && !bench_signal(r->ny_ms)) ||
               (r->llvm_runs > 0 && !bench_signal(r->llvm_ms)) ||
               (r->c_runs > 0 && !bench_signal(r->c_ms)) ||
               (r->gcc_runs > 0 && !bench_signal(r->gcc_ms)) ||
               (r->nyc_runs > 0 && !bench_signal(r->nyc_ms)));
}

static int bench_row_unstable(const BenchRow *r) {
  return r && (r->ny_unstable || r->llvm_unstable || r->c_unstable ||
               r->gcc_unstable || r->nyc_unstable);
}

/*
 * Keep the startup C>=1ms cohort fixed when an optimization makes NYR or LLVM
 * faster than the generic 1us signal cutoff. Repeated, stable sub-us medians
 * remain useful against that substantial C workload; the status still marks
 * them LOW, and NYR/LLVM comparisons retain the stricter signal requirement.
 */
static int bench_candidate_signal_for_startup(const BenchRow *r,
                                              double candidate_ms) {
  if (bench_signal(candidate_ms))
    return 1;
  if (!r || candidate_ms <= 0.0 || r->c_ms < 1.0 || !r->path[0])
    return 0;
  const char *slash = strrchr(r->path, '/');
  if (!slash)
    return 0;
  size_t dir_len = (size_t)(slash - r->path);
  const char *dir = r->path;
  const char *parent = dir;
  for (size_t i = 0; i < dir_len; ++i)
    if (dir[i] == '/')
      parent = dir + i + 1;
  return (size_t)(r->path + dir_len - parent) == sizeof("startup") - 1 &&
         memcmp(parent, "startup", sizeof("startup") - 1) == 0;
}

static int bench_native_c_comparable(const BenchRow *r) {
  return r && !bench_timer_floor_name(r->name) && r->checksum_ok &&
         r->ny_runs > 0 && r->c_runs > 0 && !r->ny_failures && !r->c_failures &&
         !r->ny_timer_fallback && !r->ny_unstable && !r->c_unstable &&
         r->ny_checksum[0] && r->c_checksum[0] &&
         strcmp(r->ny_checksum, r->c_checksum) == 0 &&
         bench_candidate_signal_for_startup(r, r->ny_ms) &&
         bench_ratio_signal(r->c_ms);
}

static int bench_native_gcc_comparable(const BenchRow *r) {
  return r && !bench_timer_floor_name(r->name) && r->checksum_ok &&
         r->ny_runs > 0 && r->gcc_runs > 0 && !r->ny_failures &&
         !r->gcc_failures && !r->ny_timer_fallback && !r->ny_unstable &&
         !r->gcc_unstable && r->ny_checksum[0] && r->gcc_checksum[0] &&
         strcmp(r->ny_checksum, r->gcc_checksum) == 0 &&
         bench_candidate_signal_for_startup(r, r->ny_ms) &&
         bench_ratio_signal(r->gcc_ms);
}

static int bench_gcc_c_comparable(const BenchRow *r) {
  return r && !bench_timer_floor_name(r->name) && r->checksum_ok &&
         r->c_runs > 0 && r->gcc_runs > 0 && !r->c_failures &&
         !r->gcc_failures && !r->gcc_timer_fallback && !r->c_unstable &&
         !r->gcc_unstable && r->c_checksum[0] && r->gcc_checksum[0] &&
         strcmp(r->c_checksum, r->gcc_checksum) == 0 && bench_signal(r->c_ms) &&
         bench_signal(r->gcc_ms);
}

static int bench_llvm_c_comparable(const BenchRow *r) {
  return r && !bench_timer_floor_name(r->name) && r->checksum_ok &&
         r->llvm_runs > 0 && r->c_runs > 0 && !r->llvm_failures &&
         !r->c_failures && !r->llvm_timer_fallback && !r->llvm_unstable &&
         !r->c_unstable && r->llvm_checksum[0] && r->c_checksum[0] &&
         strcmp(r->llvm_checksum, r->c_checksum) == 0 &&
         bench_candidate_signal_for_startup(r, r->llvm_ms) &&
         bench_ratio_signal(r->c_ms);
}

static int bench_native_llvm_comparable(const BenchRow *r) {
  return r && !bench_timer_floor_name(r->name) && r->checksum_ok &&
         r->ny_runs > 0 && r->llvm_runs > 0 && !r->ny_failures &&
         !r->llvm_failures && !r->ny_timer_fallback &&
         !r->llvm_timer_fallback && !r->ny_unstable && !r->llvm_unstable &&
         r->ny_checksum[0] && r->llvm_checksum[0] &&
         strcmp(r->ny_checksum, r->llvm_checksum) == 0 &&
         bench_ratio_signal(r->ny_ms) && bench_ratio_signal(r->llvm_ms);
}

/*
 * A validated isolated remeasurement adjudicates a parallel timing spike.
 * Keep the original route samples in the report, but use the confirmed ratio
 * consistently for individual and class-level NYR/LLVM gates.
 */
static double bench_native_llvm_gate_ratio(double measured, int confirmed,
                                           double confirmation_ratio,
                                           int confirmation_passed) {
  return confirmed && confirmation_passed && confirmation_ratio > 0.0
             ? confirmation_ratio
             : measured;
}

/*
 * Mirror of bench_native_llvm_gate_ratio for the explicit per-fixture
 * max_native_c_ratio budget: a validated isolated re-run adjudicates a
 * parallel timing spike instead of failing the budget.
 */
static double bench_native_c_gate_ratio(double measured, int confirmed,
                                        double confirmation_ratio,
                                        int confirmation_passed) {
  return confirmed && confirmation_passed && confirmation_ratio > 0.0
             ? confirmation_ratio
             : measured;
}

static int bench_nyc_c_comparable(const BenchRow *r) {
  return r && !bench_timer_floor_name(r->name) && r->checksum_ok &&
         r->c_runs > 0 && r->nyc_runs > 0 && !r->c_failures &&
         !r->nyc_failures && !r->nyc_timer_fallback && !r->c_unstable &&
         !r->nyc_unstable && r->c_checksum[0] && r->nyc_checksum[0] &&
         strcmp(r->c_checksum, r->nyc_checksum) == 0 && bench_signal(r->c_ms) &&
         bench_signal(r->nyc_ms);
}

static bool bench_row_correctness_failed(const BenchRow *r) {
  return !r || r->ny_failures || r->llvm_failures || r->c_failures ||
         r->gcc_failures || r->nyc_failures || !r->checksum_ok ||
         r->ny_runs <= 0 || !r->ny_checksum[0] ||
         (r->c_runs > 0 && !r->c_checksum[0]) ||
         (r->llvm_runs > 0 && !r->llvm_checksum[0]) ||
         (r->gcc_runs > 0 && !r->gcc_checksum[0]) ||
         (r->nyc_runs > 0 && !r->nyc_checksum[0]);
}

static const char *bench_row_status(const BenchRow *r) {
  if (!r)
    return "unavailable";
  if (r->ny_failures || r->llvm_failures || r->c_failures || r->gcc_failures ||
      r->nyc_failures)
    return "fail";
  if (!r->checksum_ok)
    return "mismatch";
  if (r->ny_timer_fallback || r->llvm_timer_fallback)
    return "timer-fallback";
  if (r->ny_runs <= 0)
    return "partial";
  if (!r->ny_checksum[0] || (r->c_runs > 0 && !r->c_checksum[0]) ||
      (r->llvm_runs > 0 && !r->llvm_checksum[0]) ||
      (r->gcc_runs > 0 && !r->gcc_checksum[0]) ||
      (r->nyc_runs > 0 && !r->nyc_checksum[0]))
    return "no-checksum";
  if (r->c_runs <= 0)
    return "ny-llvm-only";
  if (r->budget_failed)
    return "regression";
  if (bench_row_unstable(r))
    return "unstable";
  if (bench_timer_floor_name(r->name))
    return "ok";
  if (bench_row_low_signal(r))
    return "low-time";
  return "ok";
}

/*
 * NYC compiles the same C workload, so it is a reference for the focus filter
 * even though the printed NYR ratio columns do not include it.
 */
static int bench_focus_nyc_comparable(const BenchRow *r) {
  return r && r->checksum_ok && r->ny_runs > 0 && r->nyc_runs > 0 &&
         !r->ny_failures && !r->nyc_failures && !r->ny_timer_fallback &&
         !r->nyc_timer_fallback && !r->ny_unstable && !r->nyc_unstable &&
         r->ny_checksum[0] && r->nyc_checksum[0] &&
         strcmp(r->ny_checksum, r->nyc_checksum) == 0 &&
         bench_ratio_signal(r->ny_ms) && bench_ratio_signal(r->nyc_ms);
}

static double bench_focus_best_reference(const BenchRow *r) {
  double best = 0.0;
  if (bench_native_c_comparable(r) && r->c_ms > 0.0)
    best = r->c_ms;
  if (bench_native_llvm_comparable(r) && r->llvm_ms > 0.0 &&
      (best <= 0.0 || r->llvm_ms < best))
    best = r->llvm_ms;
  if (bench_native_gcc_comparable(r) && r->gcc_ms > 0.0 &&
      (best <= 0.0 || r->gcc_ms < best))
    best = r->gcc_ms;
  if (bench_focus_nyc_comparable(r) && r->nyc_ms > 0.0 &&
      (best <= 0.0 || r->nyc_ms < best))
    best = r->nyc_ms;
  return best;
}

/*
 * Keep only the fixtures a developer should act on: kernels that are at least
 * bench_focus_pct slower than the fastest available reference.  Correctness
 * failures, budget regressions, unstable and low-signal rows are always
 * visible, as is a row with no comparable reference, so the filter can never
 * hide broken work or an unjudgeable measurement.
 */
static int bench_focus_row_visible(const BenchRow *r) {
  if (!bench_focus || bench_focus_single || !r)
    return 1;
  if (bench_row_correctness_failed(r) || r->budget_failed ||
      bench_row_unstable(r) || bench_row_low_signal(r))
    return 1;
  const double best = bench_focus_best_reference(r);
  if (best <= 0.0 || r->ny_ms <= 0.0)
    return 1;
  return r->ny_ms / best >= 1.0 + bench_focus_pct / 100.0;
}

static void bench_left(const char *s, int width) {
  char clipped[128];
  bench_clip(s, width, clipped, sizeof(clipped));
  int pad = width - (int)bench_disp_width(clipped);
  printf("%s%*s", clipped, pad > 0 ? pad : 0, "");
}

static void bench_right(const char *s, int width) {
  int pad = width - (int)bench_disp_width(s);
  printf("%*s%s", pad > 0 ? pad : 0, "", s ? s : "");
}

static void bench_ms_text(double value, int valid, char *out, size_t cap) {
  if (!valid || value <= 0.0)
    snprintf(out, cap, "—");
  else if (value < 0.001)
    snprintf(out, cap, "%.0fns", value * 1000000.0);
  else if (value < 0.01)
    snprintf(out, cap, "%.1fµs", value * 1000.0);
  else if (value < 1.0)
    snprintf(out, cap, "%.0fµs", value * 1000.0);
  else if (value < 10.0)
    snprintf(out, cap, "%.2fms", value);
  else if (value < 100.0)
    snprintf(out, cap, "%.1fms", value);
  else if (value < 1000.0)
    snprintf(out, cap, "%.0fms", value);
  else
    snprintf(out, cap, "%.2fs", value / 1000.0);
}

static void bench_print_ratio(double ratio, int valid, int width,
                              bool timer_control) {
  if (!valid) {
    printf("%s", nyt_clr(NYT_GRAY));
    bench_right(timer_control ? "n/a" : "—", width);
    printf("%s", nyt_clr(NYT_RESET));
    return;
  }
  char value[32];
  bench_ratio_text(value, sizeof(value), ratio);
  printf("%s", nyt_clr(bench_ratio_color(ratio)));
  bench_right(value, width);
  printf("%s", nyt_clr(NYT_RESET));
}

/*
 * Ratio cell with the below-floor bound described at the call site. `num` is
 * the route under test, `den` the reference; both must have run, agree on the
 * checksum and be stable, the numerator must sit under the 100ns floor and the
 * reference must clear the ratio floor.
 */
static void bench_print_ratio_or_bound(double ratio, int valid, double num_ms,
                                       int num_runs, const char *num_ck,
                                       double den_ms, int den_runs,
                                       const char *den_ck, const BenchRow *r,
                                       int width, bool timer_control,
                                       bool shown) {
  if (valid || timer_control || !shown || !r || !r->checksum_ok ||
      bench_row_unstable(r) || num_runs <= 0 || den_runs <= 0 ||
      num_ms <= 0.0 || !num_ck || !den_ck || !num_ck[0] || !den_ck[0] ||
      strcmp(num_ck, den_ck) != 0 || bench_signal(num_ms) ||
      !bench_ratio_signal(den_ms) || 0.0001 / den_ms >= 0.01) {
    bench_print_ratio(ratio, valid, width, timer_control);
    return;
  }
  printf("%s", nyt_clr(bench_ratio_color(0.0001 / den_ms)));
  bench_right("<0.01x", width);
  printf("%s", nyt_clr(NYT_RESET));
}

static void bench_header_cell(const char *text, int width) {
  printf("%s", nyt_clr(NYT_BOLD));
  bench_left(text, width);
  printf("%s", nyt_clr(NYT_RESET));
}

static void bench_header_right(const char *text, int width) {
  printf("%s", nyt_clr(NYT_BOLD));
  bench_right(text, width);
  printf("%s", nyt_clr(NYT_RESET));
}

static void bench_print_header(void) {
  BenchUiLayout l = bench_ui_layout();
  bench_header_cell("benchmark", l.name);
  putchar(' ');
  bench_header_cell("status", l.status);
  if (l.tier >= 1) {
    putchar(' ');
    bench_header_right("c:NYR", l.compile_ny);
    putchar(' ');
    bench_header_right("c:LLVM", l.compile_llvm);
    if (bench_gcc_shown) {
      putchar(' ');
      bench_header_right("c:GCC", l.compile_gcc);
    }
  }
  putchar(' ');
  bench_header_right("NYR", l.native);
  putchar(' ');
  bench_header_right("LLVM", l.llvm);
  putchar(' ');
  bench_header_right("C", l.c_host);
  if (bench_gcc_shown) {
    putchar(' ');
    bench_header_right("GCC", l.gcc);
  }
  putchar(' ');
  bench_header_right("NYC", l.nyc);
  putchar(' ');
  bench_header_right("NYR/C", l.ratio);
  if (bench_gcc_shown) {
    putchar(' ');
    bench_header_right("NYR/GCC", l.ratio_gcc);
  }
  if (l.tier >= 3) {
    putchar(' ');
    bench_header_right("LLVM/C", l.ratio);
  }
  if (l.tier >= 2) {
    putchar(' ');
    bench_header_right("NYR/LLVM", l.ratio_wide);
  }
  if (l.tier >= 3) {
    putchar(' ');
    bench_header_right("NYC/C", l.ratio);
  }
  putchar('\n');
}

static void bench_print_row(const BenchRow *r, int show_c, int show_llvm) {
  BenchUiLayout l = bench_ui_layout();
  char compile_ny[32], compile_llvm[32], compile_gcc[32];
  char native[32], llvm[32], c_host[32], gcc[32], nyc[32];
  bench_ms_text(r->ny_compile_ms, r->ny_compile_ms > 0.0, compile_ny,
                sizeof(compile_ny));
  bench_ms_text(r->llvm_compile_ms, r->llvm_compile_ms > 0.0, compile_llvm,
                sizeof(compile_llvm));
  bench_ms_text(r->gcc_compile_ms, r->gcc_compile_ms > 0.0, compile_gcc,
                sizeof(compile_gcc));
  bench_ms_text(r->ny_ms, r->ny_runs > 0, native, sizeof(native));
  bench_ms_text(r->llvm_ms, r->llvm_runs > 0, llvm, sizeof(llvm));
  bench_ms_text(r->c_ms, r->c_runs > 0, c_host, sizeof(c_host));
  bench_ms_text(r->gcc_ms, r->gcc_available, gcc, sizeof(gcc));
  bench_ms_text(r->nyc_ms, r->nyc_available, nyc, sizeof(nyc));
  if (test_env_truthy("NYTRIX_BENCH_TRACE_TIMING"))
    fprintf(stderr,
            "[bench-row] %s native=%.6g runs=%d timer_fallback=%d display=%s "
            "llvm=%.6g runs=%d timer_fallback=%d display=%s\n",
            r->name, r->ny_ms, r->ny_runs, r->ny_timer_fallback, native,
            r->llvm_ms, r->llvm_runs, r->llvm_timer_fallback, llvm);
  if (r->ny_timer_fallback) {
    char marked[sizeof(native)];
    snprintf(marked, sizeof(marked), "~%s", native);
    snprintf(native, sizeof(native), "%s", marked);
  }
  if (r->llvm_timer_fallback) {
    char marked[sizeof(llvm)];
    snprintf(marked, sizeof(marked), "~%s", llvm);
    snprintf(llvm, sizeof(llvm), "%s", marked);
  }
  /*
   * The timer-floor fixture (startup) runs every backend at the sub-microsecond
   * noise floor, so its mutual ratios are the meaningful control (~1x) rather
   * than timer noise.  Detect it so the display shows FLOOR with real ratios
   * instead of hiding every ratio behind the 1us signal gate.  A backend that
   * sits at the floor while another does real work (e.g. currying's C at 80ns)
   * is not a floor row; those cross ratios stay unavailable to avoid
   * misleading huge multiples of a noise measurement.
   */
  bool floor_row = r->ny_runs > 0 && r->llvm_runs > 0 && r->c_runs > 0 &&
                   !r->ny_failures && !r->llvm_failures && !r->c_failures &&
                   !r->gcc_failures && r->checksum_ok && r->ny_checksum[0] &&
                   r->c_checksum[0] && r->llvm_checksum[0] &&
                   strcmp(r->ny_checksum, r->c_checksum) == 0 &&
                   strcmp(r->ny_checksum, r->llvm_checksum) == 0 &&
                   !bench_signal(r->ny_ms) && !bench_signal(r->llvm_ms) &&
                   !bench_signal(r->c_ms);
  int native_ratio_valid =
      show_c && (bench_native_c_comparable(r) || (floor_row && r->c_ms > 0));
  int native_gcc_ratio_valid =
      show_c &&
      (bench_native_gcc_comparable(r) || (floor_row && r->gcc_ms > 0));
  int llvm_ratio_valid =
      show_llvm && (bench_llvm_c_comparable(r) || (floor_row && r->c_ms > 0));
  int native_llvm_ratio_valid =
      show_llvm && (bench_native_llvm_comparable(r) ||
                    (floor_row && bench_ratio_signal(r->llvm_ms) &&
                     bench_ratio_signal(r->ny_ms)));
  int nyc_c_ratio_valid = show_c && bench_nyc_c_comparable(r);
  double nyc_c_ratio = nyc_c_ratio_valid ? r->nyc_ms / r->c_ms : 0.0;
  double native_ratio = native_ratio_valid ? r->ny_ms / r->c_ms : 0.0;
  double native_gcc_ratio =
      native_gcc_ratio_valid ? r->ny_ms / r->gcc_ms : 0.0;
  double llvm_ratio = llvm_ratio_valid ? r->llvm_ms / r->c_ms : 0.0;
  double native_llvm_ratio =
      native_llvm_ratio_valid ? r->ny_ms / r->llvm_ms : 0.0;
  bool is_fail = r->ny_failures || r->llvm_failures || r->c_failures ||
                 r->gcc_failures || r->nyc_failures || !r->checksum_ok;
  bool missing_native_time = r->ny_runs == 0 && r->ny_failures == 0;
  bool missing_llvm_time =
      show_llvm && r->llvm_runs == 0 && r->llvm_failures == 0;
  bool missing_checksum =
      !r->ny_checksum[0] || (r->c_runs > 0 && !r->c_checksum[0]) ||
      (r->gcc_runs > 0 && !r->gcc_checksum[0]) ||
      (r->nyc_runs > 0 && !r->nyc_checksum[0]) ||
      (show_llvm && r->llvm_runs > 0 && !r->llvm_checksum[0]);
  bool missing_c_time = r->c_runs == 0 && r->c_failures == 0;
  bool timer_fallback = r->ny_timer_fallback || r->llvm_timer_fallback;

  const char *status_str;
  if (is_fail)
    status_str = r->ny_failures || r->llvm_failures || r->c_failures ||
                         r->gcc_failures || r->nyc_failures
                     ? "FAIL"
                     : "MISMATCH";
  else if (r->budget_failed)
    status_str = "REGRESS";
  else if (bench_row_unstable(r))
    status_str = "NOISY";
  else if (missing_native_time)
    status_str = "NO-TIME";
  else if (missing_llvm_time)
    status_str = "PARTIAL";
  else if (missing_c_time)
    status_str = "NY/LLVM";
  else if (missing_checksum)
    status_str = "NO-CHECK";
  else if (timer_fallback)
    status_str = "TIMER-FB";
  else if (bench_row_low_signal(r) && !floor_row)
    status_str = "LOW";
  else
    status_str = "ok";
  char status_label[16];
  snprintf(status_label, sizeof(status_label), "%s", status_str);
  const char *status_clr =
      is_fail ? NYT_RED
              : (r->budget_failed || missing_native_time || missing_checksum ||
                         missing_c_time || timer_fallback ||
                         bench_row_unstable(r) ||
                         (bench_row_low_signal(r) && !floor_row)
                     ? NYT_YELLOW
                     : NYT_GREEN);

  bench_left(r->name, l.name);
  putchar(' ');
  printf("%s", nyt_clr(status_clr));
  bench_left(status_label, l.status);
  printf("%s", nyt_clr(NYT_RESET));
  if (l.tier >= 1) {
    putchar(' ');
    printf("%s", nyt_clr(NYT_GRAY));
    bench_right(compile_ny, l.compile_ny);
    putchar(' ');
    bench_right(compile_llvm, l.compile_llvm);
    if (bench_gcc_shown) {
      putchar(' ');
      bench_right(compile_gcc, l.compile_gcc);
    }
    printf("%s", nyt_clr(NYT_RESET));
  }
  putchar(' ');
  bench_right(native, l.native);
  putchar(' ');
  bench_right(llvm, l.llvm);
  putchar(' ');
  bench_right(c_host, l.c_host);
  if (bench_gcc_shown) {
    putchar(' ');
    bench_right(gcc, l.gcc);
  }
  putchar(' ');
  printf("%s", nyt_clr(NYT_GRAY));
  bench_right(nyc, l.nyc);
  printf("%s", nyt_clr(NYT_RESET));
  putchar(' ');
  /*
   * Display only: a route that finishes under the timer floor while the
   * reference does measurable work (same checksum) is known to be at least
   * floor/reference as fast. Show that bound ("<0.01x") instead of "—" when it
   * is below 0.01; gates and geomeans keep the strict predicates above.
   */
  const bool timer_ctl = bench_timer_floor_name(r->name);
  bench_print_ratio_or_bound(native_ratio, native_ratio_valid, r->ny_ms,
                             r->ny_runs, r->ny_checksum, r->c_ms, r->c_runs,
                             r->c_checksum, r, l.ratio, timer_ctl, show_c);
  if (bench_gcc_shown) {
    putchar(' ');
    bench_print_ratio_or_bound(native_gcc_ratio, native_gcc_ratio_valid,
                               r->ny_ms, r->ny_runs, r->ny_checksum, r->gcc_ms,
                               r->gcc_runs, r->gcc_checksum, r, l.ratio_gcc,
                               timer_ctl, show_c);
  }
  if (l.tier >= 3) {
    putchar(' ');
    bench_print_ratio_or_bound(llvm_ratio, llvm_ratio_valid, r->llvm_ms,
                               r->llvm_runs, r->llvm_checksum, r->c_ms,
                               r->c_runs, r->c_checksum, r, l.ratio, timer_ctl,
                               show_llvm);
  }
  if (l.tier >= 2) {
    putchar(' ');
    bench_print_ratio_or_bound(native_llvm_ratio, native_llvm_ratio_valid,
                               r->ny_ms, r->ny_runs, r->ny_checksum, r->llvm_ms,
                               r->llvm_runs, r->llvm_checksum, r, l.ratio_wide,
                               timer_ctl, show_llvm);
  }
  if (l.tier >= 3) {
    putchar(' ');
    bench_print_ratio_or_bound(nyc_c_ratio, nyc_c_ratio_valid, r->nyc_ms,
                               r->nyc_runs, r->nyc_checksum, r->c_ms, r->c_runs,
                               r->c_checksum, r, l.ratio, timer_ctl, show_c);
  }
  printf("\n");
  if (!r->checksum_ok) {
    char detail[704];
    snprintf(detail, sizeof(detail),
             "checksum mismatch: NYR %s | LLVM %s | C %s | GCC %s | NYC %s",
             r->ny_checksum[0] ? r->ny_checksum : "—",
             r->llvm_checksum[0] ? r->llvm_checksum : "—",
             r->c_checksum[0] ? r->c_checksum : "—",
             r->gcc_checksum[0] ? r->gcc_checksum : "—",
             r->nyc_checksum[0] ? r->nyc_checksum : "—");
    char clipped[704];
    bench_clip(detail, bench_table_width() - 6, clipped, sizeof(clipped));
    printf("  %s%s%s %s\n", nyt_clr(NYT_RED), ny_ui_mark("error"),
           nyt_clr(NYT_RESET), clipped);
  }
}

static void bench_print_hotspots(const BenchTable *t) {
  if (!t || t->len == 0)
    return;
  const BenchRow *compile_ny = NULL;
  const BenchRow *compile_llvm = NULL;
  const BenchRow *compile_gcc = NULL;
  const BenchRow *runtime = NULL;
  const BenchRow *ratio = NULL;
  const BenchRow *gcc_gap = NULL;
  const BenchRow *llvm_gap = NULL;
  const BenchRow *nyc_gap = NULL;
  for (size_t i = 0; i < t->len; i++) {
    const BenchRow *r = &t->items[i];
    if (r->ny_compile_ms > 0.0 &&
        (!compile_ny || r->ny_compile_ms > compile_ny->ny_compile_ms))
      compile_ny = r;
    if (r->llvm_compile_ms > 0.0 &&
        (!compile_llvm || r->llvm_compile_ms > compile_llvm->llvm_compile_ms))
      compile_llvm = r;
    if (r->gcc_compile_ms > 0.0 &&
        (!compile_gcc || r->gcc_compile_ms > compile_gcc->gcc_compile_ms))
      compile_gcc = r;
    if (bench_signal(r->ny_ms) && (!runtime || r->ny_ms > runtime->ny_ms))
      runtime = r;
    if (bench_native_c_comparable(r) &&
        (!ratio || r->ny_ms / r->c_ms > ratio->ny_ms / ratio->c_ms))
      ratio = r;
    if (bench_native_gcc_comparable(r) &&
        (!gcc_gap || r->ny_ms / r->gcc_ms > gcc_gap->ny_ms / gcc_gap->gcc_ms))
      gcc_gap = r;
    if (bench_native_llvm_comparable(r) &&
        (!llvm_gap ||
         r->ny_ms / r->llvm_ms > llvm_gap->ny_ms / llvm_gap->llvm_ms))
      llvm_gap = r;
    if (bench_nyc_c_comparable(r) &&
        (!nyc_gap || r->nyc_ms / r->c_ms > nyc_gap->nyc_ms / nyc_gap->c_ms))
      nyc_gap = r;
  }
  nyt_subheading("Hotspots");
  char ny_ct[32], llvm_ct[32], gcc_ct[32], rt[32];
  bench_ms_text(compile_ny ? compile_ny->ny_compile_ms : 0.0,
                compile_ny != NULL, ny_ct, sizeof(ny_ct));
  bench_ms_text(compile_llvm ? compile_llvm->llvm_compile_ms : 0.0,
                compile_llvm != NULL, llvm_ct, sizeof(llvm_ct));
  bench_ms_text(compile_gcc ? compile_gcc->gcc_compile_ms : 0.0,
                compile_gcc != NULL, gcc_ct, sizeof(gcc_ct));
  bench_ms_text(runtime ? runtime->ny_ms : 0.0, runtime != NULL, rt,
                sizeof(rt));
  if (bench_gcc_shown)
    nyt_kv("slowest compile", "NYR %s (%s) · LLVM %s (%s) · GCC %s (%s)",
           compile_ny ? compile_ny->name : "—", ny_ct,
           compile_llvm ? compile_llvm->name : "—", llvm_ct,
           compile_gcc ? compile_gcc->name : "—", gcc_ct);
  else
    nyt_kv("slowest compile", "NYR %s (%s) · LLVM %s (%s)",
           compile_ny ? compile_ny->name : "—", ny_ct,
           compile_llvm ? compile_llvm->name : "—", llvm_ct);
  nyt_kv("slowest runtime", "%s (%s)", runtime ? runtime->name : "—", rt);
  if (ratio) {
    double gap = ratio->ny_ms / ratio->c_ms;
    char text[32];
    bench_ratio_text(text, sizeof(text), gap);
    nyt_kv("NYR/C gap", "%s (%s)", ratio->name, text);
  } else
    nyt_kv("NYR/C gap", "— (no comparable samples)");
  if (gcc_gap) {
    double gap = gcc_gap->ny_ms / gcc_gap->gcc_ms;
    char text[32];
    bench_ratio_text(text, sizeof(text), gap);
    nyt_kv("NYR/GCC gap", "%s (%s)", gcc_gap->name, text);
  } else if (bench_gcc_shown)
    nyt_kv("NYR/GCC gap", "— (no comparable samples)");
  if (llvm_gap) {
    double gap = llvm_gap->ny_ms / llvm_gap->llvm_ms;
    char text[32];
    bench_ratio_text(text, sizeof(text), gap);
    nyt_kv("NYR/LLVM gap", "%s (%s)", llvm_gap->name, text);
  } else
    nyt_kv("NYR/LLVM gap", "— (no comparable samples)");
  if (nyc_gap) {
    double gap = nyc_gap->nyc_ms / nyc_gap->c_ms;
    char text[32];
    bench_ratio_text(text, sizeof(text), gap);
    nyt_kv("NYC/C gap", "%s (%s)", nyc_gap->name, text);
  } else
    nyt_kv("NYC/C gap", "— (no comparable samples)");
}

static void bench_print_singular_stats(const BenchRow *r,
                                       const BenchEnvironment *env) {
  if (!r)
    return;
  char title[256];
  snprintf(title, sizeof(title), "Optimization & Profile Metrics · %s",
           r->name);
  nyt_subheading(title);

  char native[32], llvm[32], c_host[32], gcc[32], nyc[32];
  char compile_ny[32], compile_llvm[32], compile_c[32], compile_gcc[32],
      compile_nyc[32];
  bench_ms_text(r->ny_ms, r->ny_runs > 0, native, sizeof(native));
  bench_ms_text(r->llvm_ms, r->llvm_runs > 0, llvm, sizeof(llvm));
  bench_ms_text(r->c_ms, r->c_runs > 0, c_host, sizeof(c_host));
  bench_ms_text(r->gcc_ms, r->gcc_available, gcc, sizeof(gcc));
  bench_ms_text(r->nyc_ms, r->nyc_available, nyc, sizeof(nyc));
  bench_ms_text(r->ny_compile_ms, r->ny_compile_ms > 0.0, compile_ny,
                sizeof(compile_ny));
  bench_ms_text(r->llvm_compile_ms, r->llvm_compile_ms > 0.0, compile_llvm,
                sizeof(compile_llvm));
  bench_ms_text(r->c_compile_ms, r->c_compile_ms > 0.0, compile_c,
                sizeof(compile_c));
  bench_ms_text(r->gcc_compile_ms, r->gcc_compile_ms > 0.0, compile_gcc,
                sizeof(compile_gcc));
  bench_ms_text(r->nyc_compile_ms, r->nyc_compile_ms > 0.0, compile_nyc,
                sizeof(compile_nyc));

  char ny_min[32], ny_max[32];
  bench_ms_text(r->ny_min, r->ny_min > 0, ny_min, sizeof(ny_min));
  bench_ms_text(r->ny_max, r->ny_max > 0, ny_max, sizeof(ny_max));

  char ratios[192] = {0};
  int r_used = 0;
  if (r->c_ms > 0.0 && r->ny_ms > 0.0) {
    r_used += snprintf(ratios + r_used, sizeof(ratios) - (size_t)r_used,
                       "%.2fx vs C", r->ny_ms / r->c_ms);
  }
  if (r->gcc_ms > 0.0 && r->ny_ms > 0.0) {
    r_used +=
        snprintf(ratios + r_used, sizeof(ratios) - (size_t)r_used,
                 "%s%.2fx vs GCC", r_used ? " · " : "", r->ny_ms / r->gcc_ms);
  }
  if (r->llvm_ms > 0.0 && r->ny_ms > 0.0) {
    r_used +=
        snprintf(ratios + r_used, sizeof(ratios) - (size_t)r_used,
                 "%s%.2fx vs LLVM", r_used ? " · " : "", r->ny_ms / r->llvm_ms);
  }
  if (!r_used)
    snprintf(ratios, sizeof(ratios), "no reference comparison");

  if (bench_gcc_shown)
    nyt_kv("timings", "NYR %s (%s) · LLVM %s · C %s · GCC %s · NYC %s",
           native, ratios, llvm, c_host, gcc, nyc);
  else
    nyt_kv("timings", "NYR %s (%s) · LLVM %s · C %s · NYC %s", native, ratios,
           llvm, c_host, nyc);
  if (r->ny_runs > 1) {
    nyt_kv("stability", "%d runs · min %s · max %s · noise %.1f%% (%s)",
           r->ny_runs, ny_min, ny_max, r->ny_noise_pct,
           r->ny_unstable ? "noisy" : "stable");
  }
  if (r->ny_compile_ms > 0.0 || r->llvm_compile_ms > 0.0 ||
      r->c_compile_ms > 0.0 || r->gcc_compile_ms > 0.0 ||
      r->nyc_compile_ms > 0.0) {
    if (bench_gcc_shown)
      nyt_kv("compile times",
             "NYR %s · LLVM %s · C %s · GCC %s · NYC %s (cache %s)",
             compile_ny, compile_llvm, compile_c, compile_gcc, compile_nyc,
             env && env->cache[0] ? env->cache : bench_cache_state());
    else
      nyt_kv("compile times", "NYR %s · LLVM %s · C %s · NYC %s (cache %s)",
             compile_ny, compile_llvm, compile_c, compile_nyc,
             env && env->cache[0] ? env->cache : bench_cache_state());
    if (r->ny_opt_ms > 0.0 || r->ny_jit_compile_ms > 0.0 ||
        r->ny_link_ms > 0.0 || r->llvm_opt_ms > 0.0 ||
        r->llvm_jit_compile_ms > 0.0) {
      char ny_cg[32], ny_link[32], llvm_opt[32], llvm_jit[32];
      double ny_cg_ms =
          r->ny_jit_compile_ms > 0.0 ? r->ny_jit_compile_ms : r->ny_opt_ms;
      bench_ms_text(ny_cg_ms, ny_cg_ms > 0.0, ny_cg, sizeof(ny_cg));
      bench_ms_text(r->ny_link_ms, r->ny_link_ms > 0.0, ny_link,
                    sizeof(ny_link));
      bench_ms_text(r->llvm_opt_ms, r->llvm_opt_ms > 0.0, llvm_opt,
                    sizeof(llvm_opt));
      bench_ms_text(r->llvm_jit_compile_ms, r->llvm_jit_compile_ms > 0.0,
                    llvm_jit, sizeof(llvm_jit));
      nyt_kv("compile phases",
             "NYR codegen %s / link %s · LLVM opt %s / jit %s", ny_cg, ny_link,
             llvm_opt, llvm_jit);
    }
  }

  /*
   * Code size & Assembly bytes
   */
  if (r->ny_code_bytes_seen) {
    if (r->ny_specialization_metrics_seen &&
        r->ny_specialization_code_bytes > 0) {
      nyt_kv("code size",
             "%zu machine code bytes (%zu user specialization bytes in %zu "
             "func%s, max %zu B)",
             r->ny_code_bytes, r->ny_specialization_code_bytes,
             r->ny_specialization_code_functions,
             r->ny_specialization_code_functions == 1 ? "" : "s",
             r->ny_specialization_max_function_bytes);
    } else {
      nyt_kv("code size", "%zu machine code bytes (AOT object)",
             r->ny_code_bytes);
    }
  }

  /*
   * Register allocation / Spills & Reloads
   */
  nyt_kv("registers", "%zu spill%s · %zu reload%s", r->ny_spills,
         r->ny_spills == 1 ? "" : "s", r->ny_reloads,
         r->ny_reloads == 1 ? "" : "s");

  /*
   * Memory & Allocations
   */
  if (r->ny_static_metrics_seen || r->ny_runtime_counters_seen) {
    nyt_kv("allocations",
           "%zu heap allocation%s · %zu runtime alloc%s · %zu realloc%s · %zu "
           "KiB peak RSS",
           r->ny_heap_allocations, r->ny_heap_allocations == 1 ? "" : "s",
           r->ny_runtime_alloc_count, r->ny_runtime_alloc_count == 1 ? "" : "s",
           r->ny_runtime_realloc_count,
           r->ny_runtime_realloc_count == 1 ? "" : "s",
           r->ny_peak_compiler_rss_kb);
  }

  /*
   * Pipeline optimizations
   */
  if (r->ny_static_metrics_seen) {
    nyt_kv("optimizations",
           "%zu loop%s vectorized (%zu attempted, %zu rejected) · %zu bounds "
           "check%s",
           r->ny_vectorized, r->ny_vectorized == 1 ? "" : "s",
           r->ny_vector_attempted, r->ny_vector_rejected, r->ny_bounds_checks,
           r->ny_bounds_checks == 1 ? "" : "s");
    nyt_kv("calls",
           "%zu direct call%s · %zu indirect · %zu dynamic op%s · %zu runtime "
           "call%s",
           r->ny_direct_calls, r->ny_direct_calls == 1 ? "" : "s",
           r->ny_indirect_calls, r->ny_dynamic_ops,
           r->ny_dynamic_ops == 1 ? "" : "s", r->ny_runtime_calls,
           r->ny_runtime_calls == 1 ? "" : "s");
  }

  /*
   * Hardware counters if available
   */
  if (r->ny_hw_counters_seen && r->ny_hw_cycles > 0) {
    double ipc = (double)r->ny_hw_instructions / (double)r->ny_hw_cycles;
    nyt_kv("hw counters",
           "%" PRIu64 " cycles · %" PRIu64 " insns · %.2f IPC · %" PRIu64
           " branch misses",
           r->ny_hw_cycles, r->ny_hw_instructions, ipc, r->ny_hw_branch_misses);
  }
}

/*
 * A4 bench methodology: report the geomean of each ratio over comparable
 * fixtures twice — once over all comparable fixtures and once over the
 * subset with C >= 1 ms (where ~350 us fixed overhead no longer dominates).
 * Per-class (bench directory) lines give the data that per-class thresholds
 * are set from; classes without comparable fixtures print "—".
 */
#define BENCH_GEOMEAN_CLASSES 32
/*
 * Default per-fixture outlier ceiling for Native versus LLVM. A fixture with
 * an explicit max_native_llvm_ratio budget owns its workload-specific cap.
 */
#define BENCH_MAX_NATIVE_LLVM_RATIO 5.0

typedef struct {
  const char *name;
  double native_c_max;
  double llvm_c_max;
  double native_llvm_max;
} BenchGeomeanBudget;

typedef struct {
  const char *name;
  char native_c[80];
  char llvm_c[80];
  char native_llvm[80];
  char max_native_llvm[160];
  bool failed;
} BenchGeomeanGateRow;

/*
 * Class geomean ceilings are data-derived from recent full runs (C>=1ms
 * geomeans). Caps use max(1.5*p90, 1.15*max) with minimum floors
 * (NYR/C, LLVM/C >= 1.25x; NYR/LLVM >= 2.0x) to avoid noise-only failures
 * while still catching regressions. Recalibrate when methodology or hardware
 * changes materially.
 *
 * The `startup` cohort is the fixed set of startup-directory workloads whose
 * host-C median is at least 1ms. Keep that membership criterion fixed.
 */
static const BenchGeomeanBudget bench_geomean_budgets[] = {
    {"algorithms", 1.25, 1.25, 2.00},
    {"concurrency", 4.25, 3.25, 3.25},
    {"crypto", 1.45, 1.30, 2.00},
    {"datastructures", 1.60, 1.60, 2.00},
    {"graphics", 1.25, 1.25, 2.00},
    {"memory", 1.65, 1.65, 2.00},
    {"numeric", 1.25, 1.25, 2.00},
    {"simulation", 1.75, 1.95, 2.00},
    {"startup", 1.25, 1.25, 2.00},
    {"string", 1.80, 1.35, 2.10},
    {"overall", 1.25, 1.25, 2.00},
};

typedef struct {
  char name[32];
  double native_c_log_all;
  double native_gcc_log_all;
  double llvm_c_log_all;
  double native_llvm_log_all;
  size_t native_c_n_all;
  size_t native_gcc_n_all;
  size_t llvm_c_n_all;
  size_t native_llvm_n_all;
  double native_c_log_big;
  double native_gcc_log_big;
  double llvm_c_log_big;
  double native_llvm_log_big;
  size_t native_c_n_big;
  size_t native_gcc_n_big;
  size_t llvm_c_n_big;
  size_t native_llvm_n_big;
} BenchGeomeanClass;

static const char *bench_row_class(const BenchRow *r, char *out, size_t cap) {
  if (!out || cap == 0)
    return "?";
  out[0] = '\0';
  if (!r || !r->path[0])
    return "?";
  /*
   * Class is the bench directory holding the fixture, e.g. `startup` in
   * `etc/labs/tests/bench/startup/escape-loop.nshape`.
   */
  const char *slash = strrchr(r->path, '/');
#ifdef _WIN32
  const char *bslash = strrchr(r->path, '\\');
  if (bslash && (!slash || bslash > slash))
    slash = bslash;
#endif
  if (!slash)
    return "?";
  size_t dir_end = (size_t)(slash - r->path);
  size_t dir_start = dir_end;
  while (dir_start > 0 && r->path[dir_start - 1] != '/' &&
#ifdef _WIN32
         r->path[dir_start - 1] != '\\' &&
#endif
         1)
    dir_start--;
  size_t len = dir_end - dir_start;
  if (len == 0 || len >= cap)
    return "?";
  memcpy(out, r->path + dir_start, len);
  out[len] = '\0';
  return out;
}

/*
 * Column the grid helpers leave out (the GCC column when GCC is absent).
 */
static size_t bench_grid_skip = SIZE_MAX;

static void bench_grid_rule_c(FILE *f, const size_t *widths, size_t count) {
  fputs("  +", f);
  for (size_t col = 0; col < count; ++col) {
    if (col == bench_grid_skip)
      continue;
    for (size_t i = 0; i < widths[col] + 2; ++i)
      fputc('-', f);
    fputc('+', f);
  }
  fputc('\n', f);
}

static void bench_grid_row_c(FILE *f, const char *const *cells,
                             const size_t *widths, size_t count) {
  fputs("  |", f);
  for (size_t col = 0; col < count; ++col) {
    if (col == bench_grid_skip)
      continue;
    fputc(' ', f);
    int pad = (int)widths[col] - (int)bench_disp_width(cells[col] ? cells[col] : "");
    if (pad < 0) pad = 0;
    fputs(cells[col] ? cells[col] : "", f);
    while (pad-- > 0) fputc(' ', f);
    fputs(" |", f);
  }
  fputc('\n', f);
}

static void bench_grid_emit(const char *mode, FILE *reference, FILE *batch) {
  char *validated = NULL;
  if (reference && batch)
    validated = ny_read_verified(batch, mode, reference);
  if (validated) {
    fputs(validated, stdout);
    fputc('\n', stdout);
    free(validated);
  } else if (reference) {
    if (fseek(reference, 0, SEEK_SET) == 0) {
      char buf[4096];
      size_t got = 0;
      while ((got = fread(buf, 1, sizeof(buf), reference)) > 0)
        (void)fwrite(buf, 1, got, stdout);
    }
  }
  if (reference) fclose(reference);
  if (batch) fclose(batch);
}

static void bench_grid_rule(const size_t *widths, size_t count) {
  if (!ny_use_read_worker) {
    bench_grid_rule_c(stdout, widths, count);
    return;
  }
  FILE *reference = tmpfile();
  if (!reference) return;
  bench_grid_rule_c(reference, widths, count);
  FILE *batch = ny_read_begin();
  if (batch) {
    char skip[32];
    if (bench_grid_skip == SIZE_MAX)
      snprintf(skip, sizeof(skip), "-1");
    else
      snprintf(skip, sizeof(skip), "%zu", bench_grid_skip);
    int ok = ny_read_field(batch, skip);
    for (size_t i = 0; ok && i < count; ++i) {
      char width[32];
      snprintf(width, sizeof(width), "%zu", widths[i]);
      ok = ny_read_field(batch, width);
    }
    if (!ok) {
      fclose(batch);
      batch = NULL;
    }
  }
  bench_grid_emit("bench-grid-rule", reference, batch);
}

static void bench_grid_row(const char *const *cells, const size_t *widths,
                           size_t count) {
  if (!ny_use_read_worker) {
    bench_grid_row_c(stdout, cells, widths, count);
    return;
  }
  FILE *reference = tmpfile();
  if (!reference) return;
  bench_grid_row_c(reference, cells, widths, count);
  FILE *batch = ny_read_begin();
  if (batch) {
    char skip[32], n[32];
    if (bench_grid_skip == SIZE_MAX)
      snprintf(skip, sizeof(skip), "-1");
    else
      snprintf(skip, sizeof(skip), "%zu", bench_grid_skip);
    snprintf(n, sizeof(n), "%zu", count);
    int ok = ny_read_field(batch, skip) && ny_read_field(batch, n);
    for (size_t i = 0; ok && i < count; ++i) {
      char width[32];
      snprintf(width, sizeof(width), "%zu", widths[i]);
      ok = ny_read_field(batch, width);
    }
    for (size_t i = 0; ok && i < count; ++i)
      ok = ny_read_field(batch, cells[i] ? cells[i] : "");
    if (!ok) {
      fclose(batch);
      batch = NULL;
    }
  }
  bench_grid_emit("bench-grid-row", reference, batch);
}

static void bench_print_compile_summary(const BenchTable *t,
                                        const BenchEnvironment *env) {
  if (!t || t->len == 0)
    return;
  typedef struct {
    const char *label;
    double *vals;
    size_t count;
    double sum;
    double log_sum;
    double max_ms;
    const char *max_name;
  } CompileStat;
  CompileStat stats[5] = {
      {.label = "NYR"}, {.label = "LLVM"}, {.label = "C"},
      {.label = "GCC"}, {.label = "NYC"},
  };
  for (size_t k = 0; k < 5; ++k)
    stats[k].vals = (double *)calloc(t->len, sizeof(double));
  for (size_t i = 0; i < t->len; ++i) {
    const BenchRow *r = &t->items[i];
    const double samples[5] = {r->ny_compile_ms, r->llvm_compile_ms,
                               r->c_compile_ms, r->gcc_compile_ms,
                               r->nyc_compile_ms};
    for (size_t k = 0; k < 5; ++k) {
      double v = samples[k];
      if (v <= 0.0 || !stats[k].vals)
        continue;
      stats[k].vals[stats[k].count++] = v;
      stats[k].sum += v;
      stats[k].log_sum += log(v);
      if (v > stats[k].max_ms) {
        stats[k].max_ms = v;
        stats[k].max_name = r->name;
      }
    }
  }
  bool any = false;
  for (size_t k = 0; k < 5; ++k)
    any |= stats[k].count > 0;
  if (!any) {
    for (size_t k = 0; k < 5; ++k)
      free(stats[k].vals);
    return;
  }
  char heading[160];
  const char *cache = env && env->cache[0] ? env->cache : bench_cache_state();
  snprintf(heading, sizeof(heading),
           "Compile times · NYR/LLVM cache %s · %s fresh build", cache,
           bench_gcc_shown ? "C/GCC/NYC" : "C/NYC");
  nyt_subheading(heading);
  const char *headers[] = {"compiler", "n", "total", "median", "geomean",
                           "slowest (fixture)"};
  size_t widths[6];
  for (size_t c = 0; c < 6; ++c)
    widths[c] = bench_disp_width(headers[c]);
  char cell_n[5][16], cell_total[5][32], cell_med[5][32], cell_geo[5][32],
      cell_max[5][160];
  for (size_t k = 0; k < 5; ++k) {
    snprintf(cell_n[k], sizeof(cell_n[k]), "%zu", stats[k].count);
    bench_ms_text(stats[k].sum, stats[k].count > 0, cell_total[k],
                  sizeof(cell_total[k]));
    double med =
        stats[k].count > 0 ? bench_median(stats[k].vals, (int)stats[k].count)
                           : 0.0;
    double geo =
        stats[k].count > 0 ? exp(stats[k].log_sum / (double)stats[k].count)
                           : 0.0;
    bench_ms_text(med, stats[k].count > 0, cell_med[k], sizeof(cell_med[k]));
    bench_ms_text(geo, stats[k].count > 0, cell_geo[k], sizeof(cell_geo[k]));
    if (stats[k].count > 0 && stats[k].max_name) {
      char max_t[32];
      bench_ms_text(stats[k].max_ms, 1, max_t, sizeof(max_t));
      snprintf(cell_max[k], sizeof(cell_max[k]), "%s (%s)", max_t,
               stats[k].max_name);
    } else {
      snprintf(cell_max[k], sizeof(cell_max[k]), "—");
    }
    const char *row_cells[6] = {stats[k].label, cell_n[k],   cell_total[k],
                                cell_med[k],    cell_geo[k], cell_max[k]};
    for (size_t c = 0; c < 6; ++c) {
      size_t w = bench_disp_width(row_cells[c]);
      if (w > widths[c])
        widths[c] = w;
    }
  }
  bench_grid_rule(widths, 6);
  bench_grid_row(headers, widths, 6);
  bench_grid_rule(widths, 6);
  for (size_t k = 0; k < 5; ++k) {
    if (k == 3 && !bench_gcc_shown) /* stats[3] is GCC */
      continue;
    const char *row_cells[6] = {stats[k].label, cell_n[k],   cell_total[k],
                                cell_med[k],    cell_geo[k], cell_max[k]};
    bench_grid_row(row_cells, widths, 6);
  }
  bench_grid_rule(widths, 6);
  for (size_t k = 0; k < 5; ++k)
    free(stats[k].vals);
}

static int bench_print_geomean(const BenchTable *t, bool enforce_budgets) {
  if (!t || t->len == 0)
    return 0;
  BenchGeomeanClass classes[BENCH_GEOMEAN_CLASSES];
  size_t nclasses = 0;
  memset(classes, 0, sizeof(classes));
  double all_gc = 0.0, big_gc = 0.0, all_nyc = 0.0, big_nyc = 0.0;
  size_t all_gc_n = 0, big_gc_n = 0, all_nyc_n = 0, big_nyc_n = 0;
  for (size_t i = 0; i < t->len; i++) {
    const BenchRow *r = &t->items[i];
    char cls[32];
    const char *cname = bench_row_class(r, cls, sizeof(cls));
    BenchGeomeanClass *c = NULL;
    for (size_t k = 0; k < nclasses; k++) {
      if (strcmp(classes[k].name, cname) == 0) {
        c = &classes[k];
        break;
      }
    }
    if (!c) {
      if (nclasses >= BENCH_GEOMEAN_CLASSES)
        continue;
      c = &classes[nclasses++];
      snprintf(c->name, sizeof(c->name), "%s", cname);
    }
    int big = r->c_ms >= 1.0;
    if (bench_native_c_comparable(r)) {
      double ratio = bench_native_c_gate_ratio(
          r->ny_ms / r->c_ms, r->native_c_confirmation_seen,
          r->native_c_confirmation_ratio, r->native_c_confirmation_passed);
      if (ratio > 0.0) {
        c->native_c_log_all += log(ratio);
        c->native_c_n_all++;
        if (big) {
          c->native_c_log_big += log(ratio);
          c->native_c_n_big++;
        }
      }
    }
    if (bench_native_gcc_comparable(r)) {
      double ratio = r->ny_ms / r->gcc_ms;
      if (ratio > 0.0) {
        c->native_gcc_log_all += log(ratio);
        c->native_gcc_n_all++;
        if (big) {
          c->native_gcc_log_big += log(ratio);
          c->native_gcc_n_big++;
        }
      }
    }
    if (bench_llvm_c_comparable(r)) {
      double ratio = r->llvm_ms / r->c_ms;
      if (ratio > 0.0) {
        c->llvm_c_log_all += log(ratio);
        c->llvm_c_n_all++;
        if (big) {
          c->llvm_c_log_big += log(ratio);
          c->llvm_c_n_big++;
        }
      }
    }
    if (bench_native_llvm_comparable(r)) {
      double ratio = bench_native_llvm_gate_ratio(
          r->ny_ms / r->llvm_ms, r->native_llvm_confirmation_seen,
          r->native_llvm_confirmation_ratio,
          r->native_llvm_confirmation_passed);
      if (ratio > 0.0) {
        c->native_llvm_log_all += log(ratio);
        c->native_llvm_n_all++;
        if (big) {
          c->native_llvm_log_big += log(ratio);
          c->native_llvm_n_big++;
        }
      }
    }
    if (bench_gcc_c_comparable(r)) {
      double ratio = r->gcc_ms / r->c_ms;
      if (ratio > 0.0) {
        all_gc += log(ratio);
        all_gc_n++;
        if (big) {
          big_gc += log(ratio);
          big_gc_n++;
        }
      }
    }
    if (bench_nyc_c_comparable(r)) {
      double ratio = r->nyc_ms / r->c_ms;
      if (ratio > 0.0) {
        all_nyc += log(ratio);
        all_nyc_n++;
        if (big) {
          big_nyc += log(ratio);
          big_nyc_n++;
        }
      }
    }
  }
  double all_nc = 0.0, all_ng = 0.0, all_lc = 0.0, all_nl = 0.0;
  double big_nc = 0.0, big_ng = 0.0, big_lc = 0.0, big_nl = 0.0;
  size_t all_nc_n = 0, all_ng_n = 0, all_lc_n = 0, all_nl_n = 0;
  size_t big_nc_n = 0, big_ng_n = 0, big_lc_n = 0, big_nl_n = 0;
  for (size_t k = 0; k < nclasses; k++) {
    all_nc += classes[k].native_c_log_all;
    all_ng += classes[k].native_gcc_log_all;
    all_lc += classes[k].llvm_c_log_all;
    all_nl += classes[k].native_llvm_log_all;
    all_nc_n += classes[k].native_c_n_all;
    all_ng_n += classes[k].native_gcc_n_all;
    all_lc_n += classes[k].llvm_c_n_all;
    all_nl_n += classes[k].native_llvm_n_all;
    big_nc += classes[k].native_c_log_big;
    big_ng += classes[k].native_gcc_log_big;
    big_lc += classes[k].llvm_c_log_big;
    big_nl += classes[k].native_llvm_log_big;
    big_nc_n += classes[k].native_c_n_big;
    big_ng_n += classes[k].native_gcc_n_big;
    big_lc_n += classes[k].llvm_c_n_big;
    big_nl_n += classes[k].native_llvm_n_big;
  }
  nyt_subheading("Geomean ratios · all comparable | C >= 1ms");
  const char *gm_headers[] = {"class", "NYR/C: all | >=1ms",
                              "NYR/GCC: all | >=1ms", "LLVM/C: all | >=1ms",
                              "NYR/LLVM: all | >=1ms"};
  char row_nc[BENCH_GEOMEAN_CLASSES][64], row_ng[BENCH_GEOMEAN_CLASSES][64],
      row_lc[BENCH_GEOMEAN_CLASSES][64], row_nl[BENCH_GEOMEAN_CLASSES][64];
  size_t gm_widths[5];
  for (size_t col = 0; col < 5; ++col)
    gm_widths[col] = bench_disp_width(gm_headers[col]);
  for (size_t k = 0; k < nclasses; k++) {
    char nc_all[32], nc_big[32], ng_all[32], ng_big[32], lc_all[32], lc_big[32],
        nl_all[32], nl_big[32];
    bench_geomean_text(nc_all, sizeof(nc_all), classes[k].native_c_log_all,
                       classes[k].native_c_n_all);
    bench_geomean_text(nc_big, sizeof(nc_big), classes[k].native_c_log_big,
                       classes[k].native_c_n_big);
    bench_geomean_text(ng_all, sizeof(ng_all), classes[k].native_gcc_log_all,
                       classes[k].native_gcc_n_all);
    bench_geomean_text(ng_big, sizeof(ng_big), classes[k].native_gcc_log_big,
                       classes[k].native_gcc_n_big);
    bench_geomean_text(lc_all, sizeof(lc_all), classes[k].llvm_c_log_all,
                       classes[k].llvm_c_n_all);
    bench_geomean_text(lc_big, sizeof(lc_big), classes[k].llvm_c_log_big,
                       classes[k].llvm_c_n_big);
    bench_geomean_text(nl_all, sizeof(nl_all), classes[k].native_llvm_log_all,
                       classes[k].native_llvm_n_all);
    bench_geomean_text(nl_big, sizeof(nl_big), classes[k].native_llvm_log_big,
                       classes[k].native_llvm_n_big);
    snprintf(row_nc[k], sizeof(row_nc[k]), "%s | %s", nc_all, nc_big);
    snprintf(row_ng[k], sizeof(row_ng[k]), "%s | %s", ng_all, ng_big);
    snprintf(row_lc[k], sizeof(row_lc[k]), "%s | %s", lc_all, lc_big);
    snprintf(row_nl[k], sizeof(row_nl[k]), "%s | %s", nl_all, nl_big);
    const char *cells[] = {classes[k].name, row_nc[k], row_ng[k], row_lc[k],
                           row_nl[k]};
    for (size_t col = 0; col < 5; ++col) {
      size_t w = bench_disp_width(cells[col]);
      if (w > gm_widths[col])
        gm_widths[col] = w;
    }
  }
  char all_nc_s[64], all_ng_s[64], all_lc_s[64], all_nl_s[64];
  char all_nc_all[32], all_nc_big[32], all_ng_all[32], all_ng_big[32],
      all_lc_all[32], all_lc_big[32], all_nl_all[32], all_nl_big[32];
  bench_geomean_text(all_nc_all, sizeof(all_nc_all), all_nc, all_nc_n);
  bench_geomean_text(all_nc_big, sizeof(all_nc_big), big_nc, big_nc_n);
  bench_geomean_text(all_ng_all, sizeof(all_ng_all), all_ng, all_ng_n);
  bench_geomean_text(all_ng_big, sizeof(all_ng_big), big_ng, big_ng_n);
  bench_geomean_text(all_lc_all, sizeof(all_lc_all), all_lc, all_lc_n);
  bench_geomean_text(all_lc_big, sizeof(all_lc_big), big_lc, big_lc_n);
  bench_geomean_text(all_nl_all, sizeof(all_nl_all), all_nl, all_nl_n);
  bench_geomean_text(all_nl_big, sizeof(all_nl_big), big_nl, big_nl_n);
  snprintf(all_nc_s, sizeof(all_nc_s), "%s | %s", all_nc_all, all_nc_big);
  snprintf(all_ng_s, sizeof(all_ng_s), "%s | %s", all_ng_all, all_ng_big);
  snprintf(all_lc_s, sizeof(all_lc_s), "%s | %s", all_lc_all, all_lc_big);
  snprintf(all_nl_s, sizeof(all_nl_s), "%s | %s", all_nl_all, all_nl_big);
  const char *all_cells[] = {"overall", all_nc_s, all_ng_s, all_lc_s, all_nl_s};
  for (size_t col = 0; col < 5; ++col) {
    size_t w = bench_disp_width(all_cells[col]);
    if (w > gm_widths[col])
      gm_widths[col] = w;
  }
  bench_grid_skip = bench_gcc_shown ? SIZE_MAX : 2;
  bench_grid_rule(gm_widths, 5);
  bench_grid_row(gm_headers, gm_widths, 5);
  bench_grid_rule(gm_widths, 5);
  for (size_t k = 0; k < nclasses; k++) {
    const char *cells[] = {classes[k].name, row_nc[k], row_ng[k], row_lc[k],
                           row_nl[k]};
    bench_grid_row(cells, gm_widths, 5);
  }
  bench_grid_rule(gm_widths, 5);
  bench_grid_row(all_cells, gm_widths, 5);
  bench_grid_rule(gm_widths, 5);
  bench_grid_skip = SIZE_MAX;
  if (!bench_gcc_shown && all_nyc_n > 0) {
    char nyc_all_s[32], nyc_big_s[32];
    bench_geomean_text(nyc_all_s, sizeof(nyc_all_s), all_nyc, all_nyc_n);
    bench_geomean_text(nyc_big_s, sizeof(nyc_big_s), big_nyc, big_nyc_n);
    printf("  reference overall: NYC/C %s | >=1ms %s\n", nyc_all_s, nyc_big_s);
  } else if (all_gc_n > 0 || all_nyc_n > 0) {
    char gc_all_s[32], gc_big_s[32], nyc_all_s[32], nyc_big_s[32];
    bench_geomean_text(gc_all_s, sizeof(gc_all_s), all_gc, all_gc_n);
    bench_geomean_text(gc_big_s, sizeof(gc_big_s), big_gc, big_gc_n);
    bench_geomean_text(nyc_all_s, sizeof(nyc_all_s), all_nyc, all_nyc_n);
    bench_geomean_text(nyc_big_s, sizeof(nyc_big_s), big_nyc, big_nyc_n);
    printf("  reference overall: GCC/C %s | >=1ms %s · NYC/C %s | >=1ms %s\n",
           gc_all_s, gc_big_s, nyc_all_s, nyc_big_s);
  }
  nyt_subheading(enforce_budgets ? "Per-class geomean gates · C >= 1ms"
                                 : "Per-class geomean thresholds · advisory on "
                                   "partial or single-run sets");
  const char *headers[] = {"class",
                           "NYR/C (limit)",
                           "LLVM/C (limit)",
                           "NYR/LLVM (limit)",
                           "max NYR/LLVM (fixture)",
                           "result"};
  size_t widths[] = {
      bench_disp_width(headers[0]), bench_disp_width(headers[1]),
      bench_disp_width(headers[2]), bench_disp_width(headers[3]),
      bench_disp_width(headers[4]), bench_disp_width(headers[5])};
  const size_t budget_count =
      sizeof(bench_geomean_budgets) / sizeof(bench_geomean_budgets[0]);
  BenchGeomeanGateRow gate_rows[sizeof(bench_geomean_budgets) /
                                sizeof(bench_geomean_budgets[0])];
  int failed = 0;
  for (size_t b = 0; b < budget_count; ++b) {
    const BenchGeomeanBudget *budget = &bench_geomean_budgets[b];
    BenchGeomeanGateRow *row = &gate_rows[b];
    row->name = budget->name;
    size_t nc_n = 0, lc_n = 0, nl_n = 0;
    double nc_log = 0.0, lc_log = 0.0, nl_log = 0.0;
    double max_nl_ratio = 0.0;
    const char *max_nl_name = NULL;
    double max_nl_limit = BENCH_MAX_NATIVE_LLVM_RATIO;
    bool max_nl_failed = false;
    if (strcmp(budget->name, "overall") == 0) {
      nc_log = big_nc;
      lc_log = big_lc;
      nl_log = big_nl;
      nc_n = big_nc_n;
      lc_n = big_lc_n;
      nl_n = big_nl_n;
    } else {
      for (size_t k = 0; k < nclasses; ++k)
        if (strcmp(classes[k].name, budget->name) == 0) {
          nc_log = classes[k].native_c_log_big;
          lc_log = classes[k].llvm_c_log_big;
          nl_log = classes[k].native_llvm_log_big;
          nc_n = classes[k].native_c_n_big;
          lc_n = classes[k].llvm_c_n_big;
          nl_n = classes[k].native_llvm_n_big;
          break;
        }
    }
    /*
     * Fixture sample validity determines comparability. Ratios across
     * different workloads are heterogeneous and must not be trimmed merely
     * because a particular workload is much slower than its peers.
     */
    if (nc_n)
      nc_log /= (double)nc_n;
    if (lc_n)
      lc_log /= (double)lc_n;
    if (nl_n)
      nl_log /= (double)nl_n;
    for (size_t i = 0; i < t->len; ++i) {
      const BenchRow *r = &t->items[i];
      if (r->c_ms < 1.0 || !bench_native_llvm_comparable(r))
        continue;
      char cls[32];
      if (strcmp(budget->name, "overall") != 0 &&
          strcmp(bench_row_class(r, cls, sizeof(cls)), budget->name) != 0)
        continue;
      double ratio = bench_native_llvm_gate_ratio(
          r->ny_ms / r->llvm_ms, r->native_llvm_confirmation_seen,
          r->native_llvm_confirmation_ratio,
          r->native_llvm_confirmation_passed);
      double ratio_limit = r->native_llvm_budget > 0.0
                               ? r->native_llvm_budget
                               : BENCH_MAX_NATIVE_LLVM_RATIO;
      /*
       * An isolated re-run that came back within budget adjudicates the
       * initial ratio as timing noise; gate (and report) the confirmed ratio,
       * matching the per-row budget check in bench_record_result.
       */
      if (ratio > ratio_limit)
        max_nl_failed = true;
      /*
       * Show the fixture closest to its own limit: the largest ratio can
       * pass while a fixture with a tighter budget is the one that fails.
       */
      bool cur_fail = ratio > ratio_limit;
      bool best_fail = max_nl_name != NULL && max_nl_ratio > max_nl_limit;
      bool take = !max_nl_name ||
                  (cur_fail && !best_fail) ||
                  (cur_fail && best_fail &&
                   ratio / ratio_limit > max_nl_ratio / max_nl_limit) ||
                  (!cur_fail && !best_fail && ratio > max_nl_ratio);
      if (take) {
        max_nl_ratio = ratio;
        max_nl_name = r->name;
        max_nl_limit = ratio_limit;
      }
    }
    bool row_failed = false;
    if (nc_n && exp(nc_log) > budget->native_c_max)
      row_failed = true;
    if (lc_n && exp(lc_log) > budget->llvm_c_max)
      row_failed = true;
    if (nl_n && exp(nl_log) > budget->native_llvm_max)
      row_failed = true;
    row_failed |= max_nl_failed;
    failed |= enforce_budgets && row_failed;
    row->failed = row_failed;
    char nc_ratio[32], lc_ratio[32], nl_ratio[32];
    if (nc_n)
      bench_ratio_text(nc_ratio, sizeof(nc_ratio), exp(nc_log));
    else
      snprintf(nc_ratio, sizeof(nc_ratio), "—");
    if (lc_n)
      bench_ratio_text(lc_ratio, sizeof(lc_ratio), exp(lc_log));
    else
      snprintf(lc_ratio, sizeof(lc_ratio), "—");
    if (nl_n)
      bench_ratio_text(nl_ratio, sizeof(nl_ratio), exp(nl_log));
    else
      snprintf(nl_ratio, sizeof(nl_ratio), "—");
    snprintf(row->native_c, sizeof(row->native_c), "%s (<= %.2fx)", nc_ratio,
             budget->native_c_max);
    snprintf(row->llvm_c, sizeof(row->llvm_c), "%s (<= %.2fx)", lc_ratio,
             budget->llvm_c_max);
    snprintf(row->native_llvm, sizeof(row->native_llvm), "%s (<= %.2fx)",
             nl_ratio, budget->native_llvm_max);
    if (max_nl_name) {
      char ratio[32];
      bench_ratio_text(ratio, sizeof(ratio), max_nl_ratio);
      snprintf(row->max_native_llvm, sizeof(row->max_native_llvm),
               "%s (%s; <= %.2fx)", ratio, max_nl_name, max_nl_limit);
    } else {
      snprintf(row->max_native_llvm, sizeof(row->max_native_llvm),
               "— (<= %.2fx)", BENCH_MAX_NATIVE_LLVM_RATIO);
    }
    size_t row_widths[] = {
        bench_disp_width(row->name),
        bench_disp_width(row->native_c),
        bench_disp_width(row->llvm_c),
        bench_disp_width(row->native_llvm),
        bench_disp_width(row->max_native_llvm),
        bench_disp_width(enforce_budgets ? (row->failed ? "FAIL" : "pass")
                                         : "advisory")};
    for (size_t col = 0; col < sizeof(widths) / sizeof(widths[0]); ++col)
      if (row_widths[col] > widths[col])
        widths[col] = row_widths[col];
  }
  bench_grid_rule(widths, sizeof(widths) / sizeof(widths[0]));
  bench_grid_row(headers, widths, sizeof(widths) / sizeof(widths[0]));
  bench_grid_rule(widths, sizeof(widths) / sizeof(widths[0]));
  for (size_t b = 0; b < budget_count; ++b) {
    const BenchGeomeanGateRow *row = &gate_rows[b];
    const char *result =
        enforce_budgets ? (row->failed ? "FAIL" : "pass") : "advisory";
    const char *cells[] = {row->name,        row->native_c,        row->llvm_c,
                           row->native_llvm, row->max_native_llvm, result};
    bench_grid_row(cells, widths, sizeof(widths) / sizeof(widths[0]));
  }
  bench_grid_rule(widths, sizeof(widths) / sizeof(widths[0]));
  return failed;
}

/*
 * Tiny timed intervals can be dominated by the clock and surrounding code.
 * The `startup` fixture estimates that interval overhead independently for
 * each backend; it does not measure process startup. Keep the raw ratios
 * above and also report ratios after subtracting these estimates.
 */
typedef struct {
  char name[32];
  double native_c_log;
  double native_gcc_log;
  double llvm_c_log;
  double native_llvm_log;
  size_t native_c_n;
  size_t native_gcc_n;
  size_t llvm_c_n;
  size_t native_llvm_n;
} BenchFloorClass;

static void bench_print_floor_adjusted_geomean(const BenchTable *t) {
  if (!t || t->len == 0)
    return;
  const BenchRow *floor = NULL;
  for (size_t i = 0; i < t->len; ++i)
    if (strcmp(t->items[i].name, "startup") == 0) {
      floor = &t->items[i];
      break;
    }
  if (!floor || floor->ny_ms <= 0.0 || floor->llvm_ms <= 0.0 ||
      floor->c_ms <= 0.0) {
    nyt_subheading("Floor-adjusted ratios");
    puts("  unavailable: the benchmark set needs a successful `startup` "
         "floor fixture");
    return;
  }

  BenchFloorClass classes[BENCH_GEOMEAN_CLASSES];
  size_t nclasses = 0;
  memset(classes, 0, sizeof(classes));
  for (size_t i = 0; i < t->len; ++i) {
    const BenchRow *r = &t->items[i];
    if (r == floor)
      continue;
    char cls[32];
    const char *cname = bench_row_class(r, cls, sizeof(cls));
    BenchFloorClass *c = NULL;
    for (size_t k = 0; k < nclasses; ++k)
      if (strcmp(classes[k].name, cname) == 0) {
        c = &classes[k];
        break;
      }
    if (!c) {
      if (nclasses >= BENCH_GEOMEAN_CLASSES)
        continue;
      c = &classes[nclasses++];
      snprintf(c->name, sizeof(c->name), "%s", cname);
    }
    double ny = r->ny_ms - floor->ny_ms;
    double llvm = r->llvm_ms - floor->llvm_ms;
    double host = r->c_ms - floor->c_ms;
    double gcc = floor->gcc_ms > 0.0 ? r->gcc_ms - floor->gcc_ms : 0.0;
    if (ny > 0.0 && host > 0.0 && bench_native_c_comparable(r)) {
      c->native_c_log += log(ny / host);
      c->native_c_n++;
    }
    if (ny > 0.0 && gcc > 0.0 && bench_native_gcc_comparable(r)) {
      c->native_gcc_log += log(ny / gcc);
      c->native_gcc_n++;
    }
    if (llvm > 0.0 && host > 0.0 && bench_llvm_c_comparable(r)) {
      c->llvm_c_log += log(llvm / host);
      c->llvm_c_n++;
    }
    if (ny > 0.0 && llvm > 0.0 && bench_native_llvm_comparable(r)) {
      c->native_llvm_log += log(ny / llvm);
      c->native_llvm_n++;
    }
  }
  nyt_subheading("Geomean ratios · measured startup floor subtracted");
  char ny_floor[32], llvm_floor[32], c_floor[32], gcc_floor[32];
  bench_ms_text(floor->ny_ms, 1, ny_floor, sizeof(ny_floor));
  bench_ms_text(floor->llvm_ms, 1, llvm_floor, sizeof(llvm_floor));
  bench_ms_text(floor->c_ms, 1, c_floor, sizeof(c_floor));
  bench_ms_text(floor->gcc_ms, floor->gcc_ms > 0.0, gcc_floor,
                sizeof(gcc_floor));
  printf("  floor: NYR %s · LLVM %s · C %s · GCC %s\n", ny_floor, llvm_floor,
         c_floor, gcc_floor);
  const size_t floor_widths[] = {15, 18, 18, 18, 18};
  const char *floor_headers[] = {"class", "NYR/C", "NYR/GCC", "LLVM/C",
                                 "NYR/LLVM"};
  bench_grid_skip = bench_gcc_shown ? SIZE_MAX : 2;
  bench_grid_rule(floor_widths, 5);
  bench_grid_row(floor_headers, floor_widths, 5);
  bench_grid_rule(floor_widths, 5);
  double nc_log = 0.0, ng_log = 0.0, lc_log = 0.0, nl_log = 0.0;
  size_t nc_n = 0, ng_n = 0, lc_n = 0, nl_n = 0;
  for (size_t k = 0; k < nclasses; ++k) {
    char nc[48], ng[48], lc[48], nl[48];
    BenchFloorClass *c = &classes[k];
    bench_geomean_text(nc, sizeof(nc), c->native_c_log, c->native_c_n);
    bench_geomean_text(ng, sizeof(ng), c->native_gcc_log, c->native_gcc_n);
    bench_geomean_text(lc, sizeof(lc), c->llvm_c_log, c->llvm_c_n);
    bench_geomean_text(nl, sizeof(nl), c->native_llvm_log, c->native_llvm_n);
    const char *cells[] = {c->name, nc, ng, lc, nl};
    bench_grid_row(cells, floor_widths, 5);
    nc_log += c->native_c_log;
    ng_log += c->native_gcc_log;
    lc_log += c->llvm_c_log;
    nl_log += c->native_llvm_log;
    nc_n += c->native_c_n;
    ng_n += c->native_gcc_n;
    lc_n += c->llvm_c_n;
    nl_n += c->native_llvm_n;
  }
  char nc[48], ng[48], lc[48], nl[48];
  bench_geomean_text(nc, sizeof(nc), nc_log, nc_n);
  bench_geomean_text(ng, sizeof(ng), ng_log, ng_n);
  bench_geomean_text(lc, sizeof(lc), lc_log, lc_n);
  bench_geomean_text(nl, sizeof(nl), nl_log, nl_n);
  const char *all_cells[] = {"overall", nc, ng, lc, nl};
  bench_grid_rule(floor_widths, 5);
  bench_grid_row(all_cells, floor_widths, 5);
  bench_grid_rule(floor_widths, 5);
  bench_grid_skip = SIZE_MAX;
}

static void bench_print_hw_counters(const BenchTable *t) {
  if (!t || !bench_hw_counters_requested())
    return;
  if (bench_isolate_dir[0]) {
    char heading[96];
    snprintf(heading, sizeof(heading),
             "Isolated AOT hardware counters · perf stat -r %d",
             bench_isolate_perf_runs);
    nyt_subheading(heading);
    printf("  %-7s %13s %13s %13s %13s %9s %13s\n", "route",
           "instructions", "branches", "branch-misses", "cycles", "IPC",
           "L1D-misses");
    for (size_t i = 0; i < t->len; ++i) {
      const BenchRow *r = &t->items[i];
      if (!bench_focus_row_visible(r))
        continue;
      const char *names[] = {"NYR", "LLVM", "Clang"};
      const int seen[] = {r->ny_hw_counters_seen, r->llvm_hw_counters_seen,
                          r->c_hw_counters_seen};
      const uint64_t cycles[] = {r->ny_hw_cycles, r->llvm_hw_cycles,
                                  r->c_hw_cycles};
      const uint64_t insns[] = {r->ny_hw_instructions,
                                 r->llvm_hw_instructions, r->c_hw_instructions};
      const uint64_t branches[] = {r->ny_hw_branches, r->llvm_hw_branches,
                                    r->c_hw_branches};
      const uint64_t misses[] = {r->ny_hw_branch_misses,
                                  r->llvm_hw_branch_misses,
                                  r->c_hw_branch_misses};
      const uint64_t l1[] = {r->ny_hw_l1_dcache_load_misses,
                              r->llvm_hw_l1_dcache_load_misses,
                              r->c_hw_l1_dcache_load_misses};
      for (size_t k = 0; k < 3; ++k) {
        if (!seen[k]) {
          printf("  %-7s unavailable (see the linked perf log)\n", names[k]);
          continue;
        }
        printf("  %-7s %13" PRIu64 " %13" PRIu64 " %13" PRIu64
               " %13" PRIu64 " %9.2f %13" PRIu64 "\n",
               names[k], insns[k], branches[k], misses[k], cycles[k],
               cycles[k] ? (double)insns[k] / (double)cycles[k] : 0.0,
               l1[k]);
      }
    }
    printf("  Counters include process startup; elapsed benchmark timings "
           "cover the fixture kernel.\n");
    return;
  }
  bool any = false;
  for (size_t i = 0; i < t->len; ++i)
    any |= t->items[i].ny_hw_counters_seen || t->items[i].llvm_hw_counters_seen;
  if (!any)
    return;
  nyt_subheading("Hardware counters · checksum-validated AOT runs");
  printf("  %-20s  %-38s  %-38s  %s\n", "fixture",
         "NYR: cycles / insns / br-miss / cache-miss",
         "LLVM: cycles / insns / br-miss / cache-miss", "cycles");
  for (size_t i = 0; i < t->len; ++i) {
    const BenchRow *r = &t->items[i];
    if (!bench_focus_row_visible(r))
      continue;
    if (!r->ny_hw_counters_seen && !r->llvm_hw_counters_seen)
      continue;
    char native[96], llvm[96], ratio[16];
    if (r->ny_hw_counters_seen)
      snprintf(native, sizeof(native),
               "%" PRIu64 " / %" PRIu64 " / %" PRIu64 " / %" PRIu64,
               r->ny_hw_cycles, r->ny_hw_instructions, r->ny_hw_branch_misses,
               r->ny_hw_cache_misses);
    else
      snprintf(native, sizeof(native), "n/a");
    if (r->llvm_hw_counters_seen)
      snprintf(llvm, sizeof(llvm),
               "%" PRIu64 " / %" PRIu64 " / %" PRIu64 " / %" PRIu64,
               r->llvm_hw_cycles, r->llvm_hw_instructions,
               r->llvm_hw_branch_misses, r->llvm_hw_cache_misses);
    else
      snprintf(llvm, sizeof(llvm), "n/a");
    if (r->ny_hw_counters_seen && r->llvm_hw_counters_seen &&
        r->llvm_hw_cycles > 0 && r->llvm_hw_cycles < r->ny_hw_cycles)
      snprintf(ratio, sizeof(ratio), "%.2fx",
               (double)r->ny_hw_cycles / (double)r->llvm_hw_cycles);
    else
      snprintf(ratio, sizeof(ratio), "—");
    printf("  %-20s  %-38s  %-38s  %s\n", r->name, native, llvm, ratio);
  }
}

typedef struct {
  FILE *f;
  FILE *batch;
  int ok;
  int comma;
} BenchCsvSink;

static void bench_csv_emit(BenchCsvSink *s, int quoted, const char *text) {
  text = text ? text : "";
  if (s->f) {
    if (s->comma)
      fputc(',', s->f);
    if (quoted)
      bench_csv_string(s->f, text);
    else
      fputs(text, s->f);
  }
  if (s->batch && s->ok) {
    size_t n = strlen(text) + 1;
    char *field = (char *)malloc(n + 1);
    if (!field) {
      s->ok = 0;
    } else {
      field[0] = quoted ? 'Q' : 'R';
      memcpy(field + 1, text, n);
      if (!ny_read_field(s->batch, field))
        s->ok = 0;
      free(field);
    }
  }
  s->comma = 1;
}

static void bench_csv_emit_raw(BenchCsvSink *s, const char *text) {
  bench_csv_emit(s, 0, text);
}

static void bench_csv_emit_quoted(BenchCsvSink *s, const char *text) {
  bench_csv_emit(s, 1, text);
}

static void bench_csv_emit_int(BenchCsvSink *s, int value) {
  char buf[32];
  snprintf(buf, sizeof(buf), "%d", value);
  bench_csv_emit_raw(s, buf);
}

static void bench_csv_emit_uint(BenchCsvSink *s, unsigned value) {
  char buf[32];
  snprintf(buf, sizeof(buf), "%u", value);
  bench_csv_emit_raw(s, buf);
}

static void bench_csv_emit_zu(BenchCsvSink *s, size_t value) {
  char buf[32];
  snprintf(buf, sizeof(buf), "%zu", value);
  bench_csv_emit_raw(s, buf);
}

static void bench_csv_emit_u64(BenchCsvSink *s, uint64_t value) {
  char buf[32];
  snprintf(buf, sizeof(buf), "%" PRIu64, value);
  bench_csv_emit_raw(s, buf);
}

static void bench_csv_emit_double(BenchCsvSink *s, const char *fmt,
                                  double value) {
  char buf[256];
  snprintf(buf, sizeof(buf), fmt, value);
  bench_csv_emit_raw(s, buf);
}

#ifdef NY_TOOL_READ_WORKER
static char *bench_validate_multiline(FILE *batch, const char *mode,
                                      FILE *reference) {
  long n = ftell(reference);
  if (n <= 0)
    return NULL;
  FILE *framed = tmpfile();
  if (!framed)
    return NULL;
  char *validated = NULL;
  int ok = fseek(reference, 0, SEEK_SET) == 0 && fprintf(framed, "%ld\n", n) > 0;
  char buf[8192];
  size_t got = 0;
  while (ok && (got = fread(buf, 1, sizeof(buf), reference)) > 0)
    if (fwrite(buf, 1, got, framed) != got)
      ok = 0;
  if (ok && fputc('\n', framed) != EOF)
    validated = ny_read_verified(batch, mode, framed);
  fclose(framed);
  return validated;
}
#endif

static void bench_write_csv_emit(BenchCsvSink *s, const BenchTable *t,
                                 const BenchEnvironment *env) {
  FILE *f = s->f;
  if (f) {
fprintf(
      f,
      "benchmark,backend,engine,cache,status,checksum,ny_checksum,llvm_"
      "checksum,c_checksum,checksum_ok,ny_native_ms,ny_compile_ms,ny_link_ms,"
      "ny_opt_ms,ny_total_ms,ny_jit_compile_ms,ny_jit_run_ms,ny_code_bytes,ny_"
      "code_bytes_"
      "seen,"
      "ny_specialization_code_bytes,"
      "ny_specialization_code_functions,ny_specialization_max_function_bytes,"
      "ny_specialization_metrics_seen,ny_peak_compiler_rss_kb,ny_peak_compiler_"
      "rss_seen,ny_llvm_ms,llvm_total_ms,c_ms,c_total_ms,driver_wall_ms,native_"
      "ratio,llvm_ratio,native_llvm_ratio,native_ratio_valid,llvm_ratio_valid,"
      "native_llvm_ratio_valid,ny_rc,llvm_rc,c_rc,"
      "ny_failures,llvm_failures,c_"
      "failures,ny_runs,llvm_runs,c_runs,ny_min,ny_max,ny_p95,ny_dispersion_"
      "pct,ny_noise_pct,ny_unstable,llvm_min,llvm_max,llvm_p95,llvm_dispersion_"
      "pct,llvm_noise_pct,llvm_unstable,c_min,c_max,c_p95,c_dispersion_pct,c_"
      "noise_pct,c_unstable,native_c_budget,native_llvm_budget,compile_ms_"
      "budget,code_bytes_budget,specialization_code_bytes_budget,"
      "specialization_function_bytes_budget,compiler_rss_budget_kb,ny_static_"
      "metrics_seen,ny_runtime_calls,ny_dynamic_ops,ny_tag_checks,ny_box_unbox,"
      "ny_heap_allocations,ny_bounds_checks,ny_direct_calls,ny_indirect_calls,"
      "ny_unknown_effects,ny_alias_unresolved,ny_vector_attempted,ny_vector_"
      "rejected,ny_vectorized,ny_spills,ny_reloads,ny_hw_counters_seen,ny_hw_"
      "cycles,ny_hw_instructions,ny_hw_branches,ny_hw_branch_misses,ny_hw_"
      "cache_misses,llvm_hw_counters_seen,llvm_hw_cycles,llvm_hw_instructions,"
      "llvm_hw_branches,llvm_hw_branch_misses,llvm_hw_cache_misses,ny_runtime_"
      "counters_seen,ny_runtime_alloc_count,ny_runtime_realloc_count,static_"
      "budget_mask,heap_allocations_budget,runtime_calls_budget,bounds_checks_"
      "budget,indirect_calls_budget,unknown_effects_budget,alias_unresolved_"
      "budget,spills_budget,reloads_budget,budget_failed,ny_timing_source,llvm_"
      "timing_source,c_timing_source,os,arch,cpu_model,target,target_features,"
      "compiler_binary,"
      "compiler_binary_fnv64,compiler_revision,c_compiler,c_compiler_version,c_"
      "flags,opt_level,profile,tier,engine,cache_setting,samples,warmups,"
      "fixture_workers,route_workers,runtime_counters_enabled,"
      "nyc_ms,nyc_available,nyc_note,nyc_runs,nyc_rc,nyc_failures,"
      "nyc_checksum,nyc_timing_source,nyc_total_ms,nyc_min,nyc_max,nyc_p95,"
      "nyc_noise_pct,nyc_dispersion_pct,nyc_unstable,"
      "nyc_compiler,nyc_compiler_version,nyc_flags,nyc_c_ratio,nyc_c_"
      "comparable,llvm_compile_ms,c_compile_ms,nyc_compile_ms,"
      "gcc_ms,gcc_compile_ms,gcc_available,gcc_note,gcc_runs,gcc_rc,"
      "gcc_failures,gcc_checksum,gcc_timing_source,gcc_total_ms,gcc_min,"
      "gcc_max,gcc_p95,gcc_noise_pct,gcc_dispersion_pct,gcc_unstable,"
      "gcc_compiler,gcc_compiler_version,gcc_flags,ny_gcc_ratio,"
      "ny_gcc_comparable,gcc_c_ratio,gcc_c_comparable,"
      "native_llvm_confirmation_seen,native_llvm_confirmation_ratio,"
      "native_llvm_confirmation_passed,native_c_confirmation_seen,"
      "native_c_confirmation_ratio,native_c_confirmation_passed\n");
  }
  s->comma = 0;
  for (size_t i = 0; i < t->len; i++) {
    const BenchRow *r = &t->items[i];
    int native_ratio_valid = bench_native_c_comparable(r);
    int llvm_ratio_valid = bench_llvm_c_comparable(r);
    int native_llvm_ratio_valid = bench_native_llvm_comparable(r);
    double native_ratio = native_ratio_valid ? r->ny_ms / r->c_ms : 0.0;
    double llvm_ratio = llvm_ratio_valid ? r->llvm_ms / r->c_ms : 0.0;
    double native_llvm_ratio =
        native_llvm_ratio_valid ? r->ny_ms / r->llvm_ms : 0.0;
    const char *status = bench_row_status(r);
    const char *ny_timing =
        r->ny_runs <= 0
            ? "unavailable"
            : (r->ny_fixture_timer
                   ? "fixture-kernel"
                   : (r->ny_wrapper_timer
                          ? "generated-ny-wrapper"
                          : (r->ny_timer_fallback ? "fixture_timer_fallback"
                                                  : "ny--time")));
    const char *llvm_timing =
        r->llvm_runs <= 0
            ? "unavailable"
            : (r->llvm_fixture_timer
                   ? "fixture-kernel"
                   : (r->llvm_wrapper_timer
                          ? "generated-ny-wrapper"
                          : (r->llvm_timer_fallback ? "fixture_timer_fallback"
                                                    : "ny--time")));
    const char *c_timing =
        r->c_runs <= 0 ? "unavailable"
                       : (r->c_fixture_timer ? "fixture-kernel"
                                             : "generated-main-wrapper");
    const char *nyc_timing =
        r->nyc_runs == 0       ? "unavailable"
        : r->nyc_fixture_timer ? "fixture-kernel"
                               : "c-main-wrapper";
    const char *gcc_timing =
        r->gcc_runs == 0       ? "unavailable"
        : r->gcc_fixture_timer ? "fixture-kernel"
                               : "generated-main-wrapper";
    int nyc_c_valid = bench_nyc_c_comparable(r);
    int ny_gcc_valid = bench_native_gcc_comparable(r);
    int gcc_c_valid = bench_gcc_c_comparable(r);
    bench_csv_emit_raw(s, r->name);
    bench_csv_emit_raw(s, r->backend);
    bench_csv_emit_raw(s, r->engine);
    bench_csv_emit_raw(s, r->cache);
    bench_csv_emit_raw(s, status);
    bench_csv_emit_raw(s, r->checksum);
    bench_csv_emit_raw(s, r->ny_checksum);
    bench_csv_emit_raw(s, r->llvm_checksum);
    bench_csv_emit_raw(s, r->c_checksum);
    bench_csv_emit_int(s, r->checksum_ok);
    bench_csv_emit_double(s, "%.6f", r->ny_ms);
    bench_csv_emit_double(s, "%.4f", r->ny_compile_ms);
    bench_csv_emit_double(s, "%.4f", r->ny_link_ms);
    bench_csv_emit_double(s, "%.4f", r->ny_opt_ms);
    bench_csv_emit_double(s, "%.4f", r->ny_total_ms);
    bench_csv_emit_double(s, "%.4f", r->ny_jit_compile_ms);
    bench_csv_emit_double(s, "%.4f", r->ny_jit_run_ms);
    bench_csv_emit_zu(s, r->ny_code_bytes);
    bench_csv_emit_int(s, r->ny_code_bytes_seen);
    bench_csv_emit_zu(s, r->ny_specialization_code_bytes);
    bench_csv_emit_zu(s, r->ny_specialization_code_functions);
    bench_csv_emit_zu(s, r->ny_specialization_max_function_bytes);
    bench_csv_emit_int(s, r->ny_specialization_metrics_seen);
    bench_csv_emit_zu(s, r->ny_peak_compiler_rss_kb);
    bench_csv_emit_int(s, r->ny_peak_compiler_rss_seen);
    bench_csv_emit_double(s, "%.6f", r->llvm_ms);
    bench_csv_emit_double(s, "%.4f", r->llvm_total_ms);
    bench_csv_emit_double(s, "%.6f", r->c_ms);
    bench_csv_emit_double(s, "%.4f", r->c_total_ms);
    bench_csv_emit_double(s, "%.4f", r->wall_ms);
    bench_csv_emit_double(s, "%.4f", native_ratio);
    bench_csv_emit_double(s, "%.4f", llvm_ratio);
    bench_csv_emit_double(s, "%.4f", native_llvm_ratio);
    bench_csv_emit_int(s, native_ratio_valid);
    bench_csv_emit_int(s, llvm_ratio_valid);
    bench_csv_emit_int(s, native_llvm_ratio_valid);
    bench_csv_emit_int(s, r->ny_rc);
    bench_csv_emit_int(s, r->llvm_rc);
    bench_csv_emit_int(s, r->c_rc);
    bench_csv_emit_int(s, r->ny_failures);
    bench_csv_emit_int(s, r->llvm_failures);
    bench_csv_emit_int(s, r->c_failures);
    bench_csv_emit_int(s, r->ny_runs);
    bench_csv_emit_int(s, r->llvm_runs);
    bench_csv_emit_int(s, r->c_runs);
    bench_csv_emit_double(s, "%.6f", r->ny_min);
    bench_csv_emit_double(s, "%.6f", r->ny_max);
    bench_csv_emit_double(s, "%.6f", r->ny_p95);
    bench_csv_emit_double(s, "%.4f", r->ny_dispersion_pct);
    bench_csv_emit_double(s, "%.4f", r->ny_noise_pct);
    bench_csv_emit_int(s, r->ny_unstable);
    bench_csv_emit_double(s, "%.6f", r->llvm_min);
    bench_csv_emit_double(s, "%.6f", r->llvm_max);
    bench_csv_emit_double(s, "%.6f", r->llvm_p95);
    bench_csv_emit_double(s, "%.4f", r->llvm_dispersion_pct);
    bench_csv_emit_double(s, "%.4f", r->llvm_noise_pct);
    bench_csv_emit_int(s, r->llvm_unstable);
    bench_csv_emit_double(s, "%.6f", r->c_min);
    bench_csv_emit_double(s, "%.6f", r->c_max);
    bench_csv_emit_double(s, "%.6f", r->c_p95);
    bench_csv_emit_double(s, "%.4f", r->c_dispersion_pct);
    bench_csv_emit_double(s, "%.4f", r->c_noise_pct);
    bench_csv_emit_int(s, r->c_unstable);
    bench_csv_emit_double(s, "%.4f", r->native_c_budget);
    bench_csv_emit_double(s, "%.4f", r->native_llvm_budget);
    bench_csv_emit_double(s, "%.4f", r->compile_ms_budget);
    bench_csv_emit_zu(s, r->code_bytes_budget);
    bench_csv_emit_zu(s, r->specialization_code_bytes_budget);
    bench_csv_emit_zu(s, r->specialization_function_bytes_budget);
    bench_csv_emit_zu(s, r->compiler_rss_budget_kb);
    bench_csv_emit_int(s, r->ny_static_metrics_seen);
    bench_csv_emit_zu(s, r->ny_runtime_calls);
    bench_csv_emit_zu(s, r->ny_dynamic_ops);
    bench_csv_emit_zu(s, r->ny_tag_checks);
    bench_csv_emit_zu(s, r->ny_box_unbox);
    bench_csv_emit_zu(s, r->ny_heap_allocations);
    bench_csv_emit_zu(s, r->ny_bounds_checks);
    bench_csv_emit_zu(s, r->ny_direct_calls);
    bench_csv_emit_zu(s, r->ny_indirect_calls);
    bench_csv_emit_zu(s, r->ny_unknown_effects);
    bench_csv_emit_zu(s, r->ny_alias_unresolved);
    bench_csv_emit_zu(s, r->ny_vector_attempted);
    bench_csv_emit_zu(s, r->ny_vector_rejected);
    bench_csv_emit_zu(s, r->ny_vectorized);
    bench_csv_emit_zu(s, r->ny_spills);
    bench_csv_emit_zu(s, r->ny_reloads);
    bench_csv_emit_int(s, r->ny_hw_counters_seen);
    bench_csv_emit_u64(s, r->ny_hw_cycles);
    bench_csv_emit_u64(s, r->ny_hw_instructions);
    bench_csv_emit_u64(s, r->ny_hw_branches);
    bench_csv_emit_u64(s, r->ny_hw_branch_misses);
    bench_csv_emit_u64(s, r->ny_hw_cache_misses);
    bench_csv_emit_int(s, r->llvm_hw_counters_seen);
    bench_csv_emit_u64(s, r->llvm_hw_cycles);
    bench_csv_emit_u64(s, r->llvm_hw_instructions);
    bench_csv_emit_u64(s, r->llvm_hw_branches);
    bench_csv_emit_u64(s, r->llvm_hw_branch_misses);
    bench_csv_emit_u64(s, r->llvm_hw_cache_misses);
    bench_csv_emit_int(s, r->ny_runtime_counters_seen);
    bench_csv_emit_zu(s, r->ny_runtime_alloc_count);
    bench_csv_emit_zu(s, r->ny_runtime_realloc_count);
    bench_csv_emit_uint(s, r->static_budget_mask);
    bench_csv_emit_zu(s, r->heap_allocations_budget);
    bench_csv_emit_zu(s, r->runtime_calls_budget);
    bench_csv_emit_zu(s, r->bounds_checks_budget);
    bench_csv_emit_zu(s, r->indirect_calls_budget);
    bench_csv_emit_zu(s, r->unknown_effects_budget);
    bench_csv_emit_zu(s, r->alias_unresolved_budget);
    bench_csv_emit_zu(s, r->spills_budget);
    bench_csv_emit_zu(s, r->reloads_budget);
    bench_csv_emit_int(s, r->budget_failed);
    bench_csv_emit_raw(s, ny_timing);
    bench_csv_emit_raw(s, llvm_timing);
    bench_csv_emit_raw(s, c_timing);
    bench_csv_emit_quoted(s, env ? env->os : "unknown");
    bench_csv_emit_quoted(s, env ? env->arch : "unknown");
    bench_csv_emit_quoted(s, env ? env->cpu_model : "unknown");
    bench_csv_emit_quoted(s, env ? env->target : "unknown");
    bench_csv_emit_quoted(s, env ? env->target_features : "unknown");
    bench_csv_emit_quoted(s, env ? env->compiler_binary : "unknown");
    bench_csv_emit_quoted(s, env ? env->compiler_binary_fnv64 : "unknown");
    bench_csv_emit_quoted(s, env ? env->compiler_revision : "unknown");
    bench_csv_emit_quoted(s, env ? env->c_compiler : "unknown");
    bench_csv_emit_quoted(s, env ? env->c_compiler_version : "unknown");
    bench_csv_emit_quoted(s, env ? env->c_flags : "unknown");
    bench_csv_emit_quoted(s, env ? env->opt_level : "default");
    bench_csv_emit_quoted(s, env ? env->profile : "default");
    bench_csv_emit_quoted(s, env ? env->tier : "default");
    bench_csv_emit_quoted(s, env ? env->engine : "default");
    bench_csv_emit_quoted(s, env ? env->cache : "default");
    bench_csv_emit_int(s, env ? env->samples : 0);
    bench_csv_emit_int(s, env ? env->warmups : 0);
    bench_csv_emit_int(s, env ? env->fixture_workers : 0);
    bench_csv_emit_int(s, env ? env->route_workers : 0);
    bench_csv_emit_int(s, env ? env->runtime_counters_enabled : 0);
    bench_csv_emit_double(s, "%.6f", r->nyc_ms);
    bench_csv_emit_int(s, r->nyc_available);
    bench_csv_emit_quoted(s, r->nyc_note);
    bench_csv_emit_int(s, r->nyc_runs);
    bench_csv_emit_int(s, r->nyc_rc);
    bench_csv_emit_int(s, r->nyc_failures);
    bench_csv_emit_quoted(s, r->nyc_checksum);
    bench_csv_emit_raw(s, nyc_timing);
    bench_csv_emit_double(s, "%.6f", r->nyc_total_ms);
    bench_csv_emit_double(s, "%.6f", r->nyc_min);
    bench_csv_emit_double(s, "%.6f", r->nyc_max);
    bench_csv_emit_double(s, "%.6f", r->nyc_p95);
    bench_csv_emit_double(s, "%.4f", r->nyc_noise_pct);
    bench_csv_emit_double(s, "%.4f", r->nyc_dispersion_pct);
    bench_csv_emit_int(s, r->nyc_unstable);
    bench_csv_emit_quoted(s, env ? env->nyc_compiler : "unknown");
    bench_csv_emit_quoted(s, env ? env->nyc_compiler_version : "unknown");
    bench_csv_emit_quoted(s, env ? env->nyc_flags : "unknown");
    bench_csv_emit_double(s, "%.6f", nyc_c_valid ? r->nyc_ms / r->c_ms : 0.0);
    bench_csv_emit_int(s, nyc_c_valid);
    bench_csv_emit_double(s, "%.4f", r->llvm_compile_ms);
    bench_csv_emit_double(s, "%.4f", r->c_compile_ms);
    bench_csv_emit_double(s, "%.4f", r->nyc_compile_ms);
    bench_csv_emit_double(s, "%.6f", r->gcc_ms);
    bench_csv_emit_double(s, "%.4f", r->gcc_compile_ms);
    bench_csv_emit_int(s, r->gcc_available);
    bench_csv_emit_quoted(s, r->gcc_note);
    bench_csv_emit_int(s, r->gcc_runs);
    bench_csv_emit_int(s, r->gcc_rc);
    bench_csv_emit_int(s, r->gcc_failures);
    bench_csv_emit_quoted(s, r->gcc_checksum);
    bench_csv_emit_raw(s, gcc_timing);
    bench_csv_emit_double(s, "%.6f", r->gcc_total_ms);
    bench_csv_emit_double(s, "%.6f", r->gcc_min);
    bench_csv_emit_double(s, "%.6f", r->gcc_max);
    bench_csv_emit_double(s, "%.6f", r->gcc_p95);
    bench_csv_emit_double(s, "%.4f", r->gcc_noise_pct);
    bench_csv_emit_double(s, "%.4f", r->gcc_dispersion_pct);
    bench_csv_emit_int(s, r->gcc_unstable);
    bench_csv_emit_quoted(s, env ? env->gcc_compiler : "unknown");
    bench_csv_emit_quoted(s, env ? env->gcc_compiler_version : "unknown");
    bench_csv_emit_quoted(s, env ? env->gcc_flags : "unknown");
    bench_csv_emit_double(s, "%.6f", ny_gcc_valid ? r->ny_ms / r->gcc_ms : 0.0);
    bench_csv_emit_int(s, ny_gcc_valid);
    bench_csv_emit_double(s, "%.6f", gcc_c_valid ? r->gcc_ms / r->c_ms : 0.0);
    bench_csv_emit_int(s, gcc_c_valid);
    bench_csv_emit_int(s, r->native_llvm_confirmation_seen);
    bench_csv_emit_double(s, "%.6f", r->native_llvm_confirmation_ratio);
    bench_csv_emit_int(s, r->native_llvm_confirmation_passed);
    bench_csv_emit_int(s, r->native_c_confirmation_seen);
    bench_csv_emit_double(s, "%.6f", r->native_c_confirmation_ratio);
    bench_csv_emit_int(s, r->native_c_confirmation_passed);
    if (f)
      fputc('\n', f);
    s->comma = 0;
  }
}

static void bench_write_csv(FILE *f, const BenchTable *t,
                            const BenchEnvironment *env) {
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker && t->len > 0) {
    FILE *reference = tmpfile();
    FILE *batch = ny_read_begin();
    if (reference && batch) {
      BenchCsvSink s = {reference, batch, 1, 0};
      bench_write_csv_emit(&s, t, env);
      long content_len = ftell(reference);
      char *validated = NULL;
      if (s.ok && content_len > 0)
        validated = bench_validate_multiline(batch, "bench-csv", reference);
      fclose(batch);
      if (validated) {
        const char *body = strchr(validated, '\n');
        if (body && content_len > 0 &&
            strlen(body + 1) == (size_t)content_len) {
          (void)fwrite(body + 1, 1, (size_t)content_len, f);
          free(validated);
          fclose(reference);
          return;
        }
        free(validated);
      }
      if (content_len > 0 && fseek(reference, 0, SEEK_SET) == 0) {
        char buf[8192];
        size_t got = 0;
        while ((got = fread(buf, 1, sizeof(buf), reference)) > 0)
          (void)fwrite(buf, 1, got, f);
      }
      fclose(reference);
      return;
    }
    if (reference)
      fclose(reference);
    if (batch)
      fclose(batch);
  }
#endif
  BenchCsvSink s = {f, NULL, 1, 0};
  bench_write_csv_emit(&s, t, env);
}

static void bench_json_string_field(FILE *f, const char *name,
                                    const char *value) {
  fprintf(f, "\"%s\":\"", name);
  for (const unsigned char *p = (const unsigned char *)(value ? value : ""); *p;
       ++p) {
    char escaped[7];
    size_t n = ny_json_escape_byte(*p, escaped);
    (void)fwrite(escaped, 1, n, f);
  }
  fputs("\",", f);
}

static void bench_write_json(FILE *f, const BenchTable *t,
                             const BenchEnvironment *env) {
  fprintf(f, "{\n");
  if (env) {
    fputs("  \"environment\": {", f);
    bench_json_string_field(f, "os", env->os);
    bench_json_string_field(f, "arch", env->arch);
    bench_json_string_field(f, "cpu_model", env->cpu_model);
    bench_json_string_field(f, "target", env->target);
    bench_json_string_field(f, "target_features", env->target_features);
    bench_json_string_field(f, "compiler_binary", env->compiler_binary);
    bench_json_string_field(f, "compiler_binary_fnv64",
                            env->compiler_binary_fnv64);
    bench_json_string_field(f, "c_compiler", env->c_compiler);
    bench_json_string_field(f, "c_compiler_version", env->c_compiler_version);
    bench_json_string_field(f, "c_flags", env->c_flags);
    bench_json_string_field(f, "gcc_compiler", env->gcc_compiler);
    bench_json_string_field(f, "gcc_compiler_version",
                            env->gcc_compiler_version);
    bench_json_string_field(f, "gcc_flags", env->gcc_flags);
    bench_json_string_field(f, "nyc_compiler", env->nyc_compiler);
    bench_json_string_field(f, "nyc_compiler_version",
                            env->nyc_compiler_version);
    bench_json_string_field(f, "nyc_flags", env->nyc_flags);
    bench_json_string_field(f, "compiler_revision", env->compiler_revision);
    bench_json_string_field(f, "opt_level", env->opt_level);
    bench_json_string_field(f, "profile", env->profile);
    bench_json_string_field(f, "tier", env->tier);
    bench_json_string_field(f, "engine", env->engine);
    bench_json_string_field(f, "cache", env->cache);
    fprintf(f,
            "\"fixture_workers\":%d,\"route_workers\":%d,"
            "\"measurement_mode\":\"%s\","
            "\"timing_source_scope\":\"per-row\","
            "\"runtime_counters_enabled\":%s,"
            "\"samples\":%d,\"warmups\":%d,",
            env->fixture_workers, env->route_workers,
            env->fixture_workers > 1 ? "parallel-fixtures-sequential-routes"
                                     : "isolated-serial",
            env->runtime_counters_enabled ? "true" : "false", env->samples,
            env->warmups);
    bench_json_string_field(f, "compiler_version", env->compiler_version);
    bench_json_string_field(f, "tree_state", env->tree_state);
    bench_json_string_field(f, "tree_diff_fnv64", env->tree_diff_fnv64);
    bench_json_string_field(f, "command_line", env->command_line);
    bench_json_string_field(f, "env_flags", env->env_flags);
    bench_json_string_field(f, "llvm_runtime", env->llvm_runtime);
    bench_json_string_field(f, "virtualization", env->virtualization);
    fprintf(f, "\"tree_modified\":%d,\"tree_untracked\":%d,\"host_cpus\":%d},\n",
            env->tree_modified, env->tree_untracked, env->host_cpus);
  }
  fprintf(f, "  \"noise_threshold_pct\": %.3f,\n", bench_noise_limit_pct());
  fprintf(f, "  \"benchmarks\": [\n");
  for (size_t i = 0; i < t->len; i++) {
    const BenchRow *r = &t->items[i];
    int native_ratio_valid = bench_native_c_comparable(r);
    int llvm_ratio_valid = bench_llvm_c_comparable(r);
    int native_llvm_ratio_valid = bench_native_llvm_comparable(r);
    double native_ratio = native_ratio_valid ? r->ny_ms / r->c_ms : 0.0;
    double llvm_ratio = llvm_ratio_valid ? r->llvm_ms / r->c_ms : 0.0;
    double native_llvm_ratio =
        native_llvm_ratio_valid ? r->ny_ms / r->llvm_ms : 0.0;
    const char *status = bench_row_status(r);
    fputs("    {", f);
    bench_json_string_field(f, "name", r->name);
    bench_json_string_field(f, "path", r->path);
    bench_json_string_field(f, "backend", r->backend);
    bench_json_string_field(f, "engine", r->engine);
    bench_json_string_field(f, "cache", r->cache);
    bench_json_string_field(f, "status", status);
    bench_json_string_field(f, "checksum", r->checksum);
    bench_json_string_field(f, "ny_checksum", r->ny_checksum);
    bench_json_string_field(f, "llvm_checksum", r->llvm_checksum);
    bench_json_string_field(f, "c_checksum", r->c_checksum);
    fprintf(f, "\"checksum_ok\":%s,", r->checksum_ok ? "true" : "false");
    bench_json_string_field(f, "ny_argv", r->ny_argv);
    bench_json_string_field(f, "ny_stats_argv", r->ny_stats_argv);
    fprintf(
        f,
        "\"ny_native_ms\":%.6f,\"ny_compile_ms\":%.4f,\"ny_link_ms\":%.4f,"
        "\"ny_opt_ms\":%.4f,"
        "\"ny_total_ms\":%.4f,\"ny_jit_compile_ms\":%.4f,"
        "\"ny_jit_run_ms\":%.4f,\"ny_code_bytes\":%zu,\"ny_code_bytes_seen\":%"
        "s,"
        "\"ny_specialization_code_bytes\":%zu,\"ny_specialization_code_"
        "functions\":%zu,"
        "\"ny_specialization_max_function_bytes\":%zu,\"ny_specialization_"
        "metrics_seen\":%s,"
        "\"ny_peak_compiler_rss_kb\":%zu,\"ny_peak_compiler_rss_seen\":%s,"
        "\"ny_static_metrics_seen\":%s,\"ny_runtime_calls\":%zu,"
        "\"ny_dynamic_ops\":%zu,\"ny_tag_checks\":%zu,"
        "\"ny_box_unbox\":%zu,\"ny_heap_allocations\":%zu,"
        "\"ny_bounds_checks\":%zu,\"ny_direct_calls\":%zu,"
        "\"ny_indirect_calls\":%zu,\"ny_unknown_effects\":%zu,"
        "\"ny_alias_unresolved\":%zu,\"ny_vector_attempted\":%zu,"
        "\"ny_vector_rejected\":%zu,\"ny_vectorized\":%zu,"
        "\"ny_spills\":%zu,\"ny_reloads\":%zu,"
        "\"ny_program_spills\":%zu,\"ny_core_spills\":%zu,"
        "\"ny_program_reloads\":%zu,\"ny_core_reloads\":%zu,"
        "\"ny_hw_counters_seen\":%s,\"ny_hw_cycles\":%" PRIu64 ","
        "\"ny_hw_instructions\":%" PRIu64 ",\"ny_hw_branches\":%" PRIu64 ","
        "\"ny_hw_branch_misses\":%" PRIu64 ",\"ny_hw_cache_misses\":%" PRIu64
        ","
        "\"llvm_hw_counters_seen\":%s,\"llvm_hw_cycles\":%" PRIu64 ","
        "\"llvm_hw_instructions\":%" PRIu64 ",\"llvm_hw_branches\":%" PRIu64 ","
        "\"llvm_hw_branch_misses\":%" PRIu64
        ",\"llvm_hw_cache_misses\":%" PRIu64 ","
        "\"ny_runtime_counters_seen\":%s,\"ny_runtime_alloc_count\":%zu,"
        "\"ny_runtime_realloc_count\":%zu,"
        "\"ny_llvm_ms\":%.6f,\"llvm_total_ms\":%.4f,"
        "\"c_ms\":%.6f,\"c_total_ms\":%.4f,\"driver_wall_ms\":%.4f,"
        "\"native_ratio\":%.4f,\"llvm_ratio\":%.4f,"
        "\"native_llvm_ratio\":%.4f,\"native_ratio_valid\":%s,"
        "\"llvm_ratio_valid\":%s,\"native_llvm_ratio_valid\":%s,",
        r->ny_ms, r->ny_compile_ms, r->ny_link_ms, r->ny_opt_ms, r->ny_total_ms,
        r->ny_jit_compile_ms, r->ny_jit_run_ms, r->ny_code_bytes,
        r->ny_code_bytes_seen ? "true" : "false",
        r->ny_specialization_code_bytes, r->ny_specialization_code_functions,
        r->ny_specialization_max_function_bytes,
        r->ny_specialization_metrics_seen ? "true" : "false",
        r->ny_peak_compiler_rss_kb,
        r->ny_peak_compiler_rss_seen ? "true" : "false",
        r->ny_static_metrics_seen ? "true" : "false", r->ny_runtime_calls,
        r->ny_dynamic_ops, r->ny_tag_checks, r->ny_box_unbox,
        r->ny_heap_allocations, r->ny_bounds_checks, r->ny_direct_calls,
        r->ny_indirect_calls, r->ny_unknown_effects, r->ny_alias_unresolved,
        r->ny_vector_attempted, r->ny_vector_rejected, r->ny_vectorized,
        r->ny_spills, r->ny_reloads, r->ny_program_spills, r->ny_core_spills,
        r->ny_program_reloads, r->ny_core_reloads,
        r->ny_hw_counters_seen ? "true" : "false",
        r->ny_hw_cycles, r->ny_hw_instructions, r->ny_hw_branches,
        r->ny_hw_branch_misses, r->ny_hw_cache_misses,
        r->llvm_hw_counters_seen ? "true" : "false", r->llvm_hw_cycles,
        r->llvm_hw_instructions, r->llvm_hw_branches, r->llvm_hw_branch_misses,
        r->llvm_hw_cache_misses, r->ny_runtime_counters_seen ? "true" : "false",
        r->ny_runtime_alloc_count, r->ny_runtime_realloc_count, r->llvm_ms,
        r->llvm_total_ms, r->c_ms, r->c_total_ms, r->wall_ms, native_ratio,
        llvm_ratio, native_llvm_ratio, native_ratio_valid ? "true" : "false",
        llvm_ratio_valid ? "true" : "false",
        native_llvm_ratio_valid ? "true" : "false");
    /*
     * AOT counters from the optional isolated audit. L1D misses are distinct
     * from the legacy aggregate cache-miss event; do not conflate them.
     */
    fprintf(f,
            "\"ny_hw_l1_dcache_load_misses\":%" PRIu64 ","
            "\"llvm_hw_l1_dcache_load_misses\":%" PRIu64 ","
            "\"c_hw_counters_seen\":%s,\"c_hw_cycles\":%" PRIu64 ","
            "\"c_hw_instructions\":%" PRIu64 ","
            "\"c_hw_branches\":%" PRIu64 ","
            "\"c_hw_branch_misses\":%" PRIu64 ","
            "\"c_hw_l1_dcache_load_misses\":%" PRIu64 ",",
            r->ny_hw_l1_dcache_load_misses,
            r->llvm_hw_l1_dcache_load_misses,
            r->c_hw_counters_seen ? "true" : "false", r->c_hw_cycles,
            r->c_hw_instructions, r->c_hw_branches,
            r->c_hw_branch_misses, r->c_hw_l1_dcache_load_misses);
    fprintf(f, "\"nyc_ms\":%.6f,\"nyc_available\":%s,", r->nyc_ms,
            r->nyc_available ? "true" : "false");
    bench_json_string_field(f, "nyc_note", r->nyc_note);
    bench_json_string_field(f, "nyc_checksum", r->nyc_checksum);
    bench_json_string_field(f, "nyc_timing_source",
                            r->nyc_runs == 0       ? "unavailable"
                            : r->nyc_fixture_timer ? "fixture-kernel"
                                                   : "c-main-wrapper");
    fprintf(f,
            "\"nyc_runs\":%d,\"nyc_rc\":%d,\"nyc_failures\":%d,"
            "\"nyc_total_ms\":%.6f,\"nyc_min\":%.6f,\"nyc_max\":%.6f,"
            "\"nyc_p95\":%.6f,\"nyc_noise_pct\":%.4f,"
            "\"nyc_dispersion_pct\":%.4f,\"nyc_unstable\":%s,",
            r->nyc_runs, r->nyc_rc, r->nyc_failures, r->nyc_total_ms,
            r->nyc_min, r->nyc_max, r->nyc_p95, r->nyc_noise_pct,
            r->nyc_dispersion_pct, r->nyc_unstable ? "true" : "false");
    int nyc_c_valid = bench_nyc_c_comparable(r);
    fprintf(f, "\"nyc_c_ratio\":%.6f,\"nyc_c_comparable\":%s,",
            nyc_c_valid ? r->nyc_ms / r->c_ms : 0.0,
            nyc_c_valid ? "true" : "false");
    fprintf(f,
            "\"llvm_compile_ms\":%.4f,\"c_compile_ms\":%.4f,"
            "\"nyc_compile_ms\":%.4f,\"gcc_ms\":%.6f,"
            "\"gcc_compile_ms\":%.4f,\"gcc_available\":%s,",
            r->llvm_compile_ms, r->c_compile_ms, r->nyc_compile_ms, r->gcc_ms,
            r->gcc_compile_ms, r->gcc_available ? "true" : "false");
    bench_json_string_field(f, "gcc_note", r->gcc_note);
    bench_json_string_field(f, "gcc_checksum", r->gcc_checksum);
    bench_json_string_field(f, "gcc_timing_source",
                            r->gcc_runs == 0       ? "unavailable"
                            : r->gcc_fixture_timer ? "fixture-kernel"
                                                   : "generated-main-wrapper");
    int ny_gcc_valid = bench_native_gcc_comparable(r);
    int gcc_c_valid = bench_gcc_c_comparable(r);
    fprintf(f,
            "\"gcc_runs\":%d,\"gcc_rc\":%d,\"gcc_failures\":%d,"
            "\"gcc_total_ms\":%.6f,\"gcc_min\":%.6f,\"gcc_max\":%.6f,"
            "\"gcc_p95\":%.6f,\"gcc_noise_pct\":%.4f,"
            "\"gcc_dispersion_pct\":%.4f,\"gcc_unstable\":%s,"
            "\"gcc_timer_fallback\":%s,\"nyc_timer_fallback\":%s,"
            "\"ny_gcc_ratio\":%.6f,\"ny_gcc_comparable\":%s,"
            "\"gcc_c_ratio\":%.6f,\"gcc_c_comparable\":%s,",
            r->gcc_runs, r->gcc_rc, r->gcc_failures, r->gcc_total_ms,
            r->gcc_min, r->gcc_max, r->gcc_p95, r->gcc_noise_pct,
            r->gcc_dispersion_pct, r->gcc_unstable ? "true" : "false",
            r->gcc_timer_fallback ? "true" : "false",
            r->nyc_timer_fallback ? "true" : "false",
            ny_gcc_valid ? r->ny_ms / r->gcc_ms : 0.0,
            ny_gcc_valid ? "true" : "false",
            gcc_c_valid ? r->gcc_ms / r->c_ms : 0.0,
            gcc_c_valid ? "true" : "false");
    fprintf(f,
            "\"ny_rc\":%d,\"llvm_rc\":%d,\"c_rc\":%d,\"ny_failures\":%d,"
            "\"llvm_failures\":%d,\"c_failures\":%d,\"ny_runs\":%d,"
            "\"llvm_runs\":%d,\"c_runs\":%d,",
            r->ny_rc, r->llvm_rc, r->c_rc, r->ny_failures, r->llvm_failures,
            r->c_failures, r->ny_runs, r->llvm_runs, r->c_runs);
    fprintf(
        f,
        "\"ny_min\":%.6f,\"ny_max\":%.6f,\"ny_p95\":%.6f,"
        "\"ny_dispersion_pct\":%.4f,\"ny_noise_pct\":%.4f,\"ny_unstable\":%s,"
        "\"llvm_min\":%.6f,\"llvm_max\":%.6f,\"llvm_p95\":%.6f,"
        "\"llvm_dispersion_pct\":%.4f,\"llvm_noise_pct\":%.4f,\"llvm_"
        "unstable\":%s,"
        "\"c_min\":%.6f,\"c_max\":%.6f,\"c_p95\":%.6f,"
        "\"c_dispersion_pct\":%.4f,\"c_noise_pct\":%.4f,\"c_unstable\":%s,"
        "\"native_c_budget\":%.4f,\"native_llvm_budget\":%.4f,"
        "\"compile_ms_budget\":%.4f,\"code_bytes_budget\":%zu,"
        "\"specialization_code_bytes_budget\":%zu,"
        "\"specialization_function_bytes_budget\":%zu,"
        "\"compiler_rss_budget_kb\":%zu,\"static_budget_mask\":%u,"
        "\"heap_allocations_budget\":%zu,\"runtime_calls_budget\":%zu,"
        "\"bounds_checks_budget\":%zu,\"indirect_calls_budget\":%zu,"
        "\"unknown_effects_budget\":%zu,\"alias_unresolved_budget\":%zu,"
        "\"spills_budget\":%zu,\"reloads_budget\":%zu,"
        "\"native_llvm_confirmation_seen\":%s,"
        "\"native_llvm_confirmation_ratio\":%.6f,"
        "\"native_llvm_confirmation_passed\":%s,"
        "\"native_c_confirmation_seen\":%s,"
        "\"native_c_confirmation_ratio\":%.6f,"
        "\"native_c_confirmation_passed\":%s,"
        "\"serial_rerun\":%s,"
        "\"budget_failed\":%s,\"ny_timing_source\":\"%s\","
        "\"llvm_timing_source\":\"%s\",\"c_timing_source\":\"%s\","
        "\"ny_timer_fallback\":%s,"
        "\"llvm_timer_fallback\":%s}%s\n",
        r->ny_min, r->ny_max, r->ny_p95, r->ny_dispersion_pct, r->ny_noise_pct,
        r->ny_unstable ? "true" : "false", r->llvm_min, r->llvm_max,
        r->llvm_p95, r->llvm_dispersion_pct, r->llvm_noise_pct,
        r->llvm_unstable ? "true" : "false", r->c_min, r->c_max, r->c_p95,
        r->c_dispersion_pct, r->c_noise_pct, r->c_unstable ? "true" : "false",
        r->native_c_budget, r->native_llvm_budget, r->compile_ms_budget,
        r->code_bytes_budget, r->specialization_code_bytes_budget,
        r->specialization_function_bytes_budget, r->compiler_rss_budget_kb,
        r->static_budget_mask, r->heap_allocations_budget,
        r->runtime_calls_budget, r->bounds_checks_budget,
        r->indirect_calls_budget, r->unknown_effects_budget,
        r->alias_unresolved_budget, r->spills_budget, r->reloads_budget,
        r->native_llvm_confirmation_seen ? "true" : "false",
        r->native_llvm_confirmation_ratio,
        r->native_llvm_confirmation_passed ? "true" : "false",
        r->native_c_confirmation_seen ? "true" : "false",
        r->native_c_confirmation_ratio,
        r->native_c_confirmation_passed ? "true" : "false",
        r->serial_rerun ? "true" : "false",
        r->budget_failed ? "true" : "false",
        r->ny_runs <= 0
            ? "unavailable"
            : (r->ny_fixture_timer
                   ? "fixture-kernel"
                   : (r->ny_wrapper_timer
                          ? "generated-ny-wrapper"
                          : (r->ny_timer_fallback ? "fixture_timer_fallback"
                                                  : "ny--time"))),
        r->llvm_runs <= 0
            ? "unavailable"
            : (r->llvm_fixture_timer
                   ? "fixture-kernel"
                   : (r->llvm_wrapper_timer
                          ? "generated-ny-wrapper"
                          : (r->llvm_timer_fallback ? "fixture_timer_fallback"
                                                    : "ny--time"))),
        r->c_runs <= 0 ? "unavailable"
                       : (r->c_fixture_timer ? "fixture-kernel"
                                             : "generated-main-wrapper"),
        r->ny_timer_fallback ? "true" : "false",
        r->llvm_timer_fallback ? "true" : "false", (i + 1 < t->len) ? "," : "");
  }
  fprintf(f, "  ]\n}\n");
}

typedef struct {
  FILE *f;
  FILE *batch;
  int ok;
} BenchMdSink;

static void bench_md_send(BenchMdSink *s, const char *text) {
  if (s->batch && s->ok && !ny_read_field(s->batch, text ? text : ""))
    s->ok = 0;
}

typedef struct {
  BenchMdSink *sink;
  int col;
} BenchMdRow;

static void bench_md_row_start(BenchMdRow *r) {
  if (r->sink->f)
    fputs("| ", r->sink->f);
  r->col = 0;
}

static void bench_md_cell(BenchMdRow *r, const char *text) {
  text = text ? text : "";
  if (r->sink->f) {
    if (r->col)
      fputs(" | ", r->sink->f);
    fputs(text, r->sink->f);
  }
  if (r->sink->batch && r->sink->ok &&
      !ny_read_field(r->sink->batch, text))
    r->sink->ok = 0;
  r->col += 1;
}

static void bench_md_row_end(BenchMdRow *r) {
  if (r->sink->f)
    fputs(" |\n", r->sink->f);
  r->col = 0;
}

static void bench_write_md_emit(BenchMdSink *s, const BenchTable *t,
                                const BenchEnvironment *env) {
  FILE *f = s->f;
  if (f)
    fputs("# Nytrix bench\n\n", f);
  if (env) {
    char samples_s[32], warmups_s[32], fworkers_s[32], noise_s[32];
    snprintf(samples_s, sizeof(samples_s), "%d", env->samples);
    snprintf(warmups_s, sizeof(warmups_s), "%d", env->warmups);
    snprintf(fworkers_s, sizeof(fworkers_s), "%d", env->fixture_workers);
    snprintf(noise_s, sizeof(noise_s), "%.2f", bench_noise_limit_pct());
    if (f) {
      fprintf(f, "```yaml\nformat: ny-bench-v2\n");
      fprintf(f, "os: %s\narch: %s\ncpu: %s\ntarget: %s\n", env->os,
              env->arch, env->cpu_model, env->target);
      fprintf(f, "target_features: %s\ncompiler: %s\ncompiler_fingerprint: %s\ncompiler_revision: %s\n",
              env->target_features, env->compiler_binary,
              env->compiler_binary_fnv64, env->compiler_revision);
      fprintf(f, "c_compiler: %s\nc_compiler_version: %s\nc_flags: %s\n",
              env->c_compiler, env->c_compiler_version, env->c_flags);
      fprintf(f, "gcc_compiler: %s\ngcc_compiler_version: %s\ngcc_flags: %s\n",
              env->gcc_compiler, env->gcc_compiler_version, env->gcc_flags);
      fprintf(f, "nyc_compiler: %s\nnyc_compiler_version: %s\nnyc_flags: %s\n",
              env->nyc_compiler, env->nyc_compiler_version, env->nyc_flags);
      fprintf(f, "opt: %s\nprofile: %s\ntier: %s\nengine: %s\ncache: %s\n",
              env->opt_level, env->profile, env->tier,
              bench_engine_label(env->engine), env->cache);
      fprintf(f, "samples: %s\nwarmups: %s\nfixture_workers: %s\nruntime_counters: %s\nnoise_limit_pct: %s\n```\n\n",
              samples_s, warmups_s, fworkers_s,
              env->runtime_counters_enabled ? "true" : "false", noise_s);
    }
    bench_md_send(s, "1");
    bench_md_send(s, env->os);
    bench_md_send(s, env->arch);
    bench_md_send(s, env->cpu_model);
    bench_md_send(s, env->target);
    bench_md_send(s, env->target_features);
    bench_md_send(s, env->compiler_binary);
    bench_md_send(s, env->compiler_binary_fnv64);
    bench_md_send(s, env->compiler_revision);
    bench_md_send(s, env->c_compiler);
    bench_md_send(s, env->c_compiler_version);
    bench_md_send(s, env->c_flags);
    bench_md_send(s, env->gcc_compiler);
    bench_md_send(s, env->gcc_compiler_version);
    bench_md_send(s, env->gcc_flags);
    bench_md_send(s, env->nyc_compiler);
    bench_md_send(s, env->nyc_compiler_version);
    bench_md_send(s, env->nyc_flags);
    bench_md_send(s, env->opt_level);
    bench_md_send(s, env->profile);
    bench_md_send(s, env->tier);
    bench_md_send(s, bench_engine_label(env->engine));
    bench_md_send(s, env->cache);
    bench_md_send(s, samples_s);
    bench_md_send(s, warmups_s);
    bench_md_send(s, fworkers_s);
    bench_md_send(s, env->runtime_counters_enabled ? "true" : "false");
    bench_md_send(s, noise_s);
  } else {
    bench_md_send(s, "0");
  }
  char count_s[32];
  snprintf(count_s, sizeof(count_s), "%zu", t->len);
  bench_md_send(s, count_s);
  if (f) {
fprintf(f, "| benchmark | backend | engine | status | NYR compile | LLVM "
             "compile | GCC compile | NYR time | NYR p95 "
             "| Ny noise | Ny code bytes | mono bytes | mono max fn bytes | "
             "compiler peak RSS KiB | LLVM time | LLVM p95 | LLVM noise | C "
             "time | C p95 | C noise | GCC time | GCC p95 | GCC noise | NYC "
             "time | NYC p95 | NYC noise | "
             "NYR/C | NYR/GCC | NYR/LLVM | NYC/C |\n");
fprintf(f, "| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | "
             "---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | "
             "---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | "
             "---: | ---: | ---: |\n");
  }
  for (size_t i = 0; i < t->len; i++) {
    const BenchRow *r = &t->items[i];
    int native_ratio_valid = bench_native_c_comparable(r);
    int native_gcc_valid = bench_native_gcc_comparable(r);
    int native_llvm_valid = bench_native_llvm_comparable(r);
    char c_ny[32], c_llvm[32], c_gcc[32];
    char native[32], llvm[32], c[32], native_p95[32], llvm_p95[32], c_p95[32];
    char gcc[32], gcc_p95[32], nyc[32], nyc_p95[32];
    char native_ratio[32], native_gcc[32], native_llvm[32], nyc_c[32];
    char noise_txt[32], num_txt[32];
    bench_ms_text(r->ny_compile_ms, r->ny_compile_ms > 0.0, c_ny,
                  sizeof(c_ny));
    bench_ms_text(r->llvm_compile_ms, r->llvm_compile_ms > 0.0, c_llvm,
                  sizeof(c_llvm));
    bench_ms_text(r->gcc_compile_ms, r->gcc_compile_ms > 0.0, c_gcc,
                  sizeof(c_gcc));
    bench_ms_text(r->ny_ms, r->ny_runs > 0, native, sizeof(native));
    bench_ms_text(r->llvm_ms, r->llvm_runs > 0, llvm, sizeof(llvm));
    bench_ms_text(r->c_ms, r->c_runs > 0, c, sizeof(c));
    bench_ms_text(r->ny_p95, r->ny_p95 >= 0, native_p95, sizeof(native_p95));
    bench_ms_text(r->llvm_p95, r->llvm_p95 >= 0, llvm_p95, sizeof(llvm_p95));
    bench_ms_text(r->c_p95, r->c_p95 >= 0, c_p95, sizeof(c_p95));
    bench_ms_text(r->gcc_ms, r->gcc_runs > 0, gcc, sizeof(gcc));
    bench_ms_text(r->gcc_p95, r->gcc_runs > 0 && r->gcc_p95 >= 0, gcc_p95,
                  sizeof(gcc_p95));
    bench_ms_text(r->nyc_ms, r->nyc_runs > 0, nyc, sizeof(nyc));
    bench_ms_text(r->nyc_p95, r->nyc_runs > 0 && r->nyc_p95 >= 0, nyc_p95,
                  sizeof(nyc_p95));
    if (native_ratio_valid)
      bench_ratio_text(native_ratio, sizeof(native_ratio), r->ny_ms / r->c_ms);
    else
      snprintf(native_ratio, sizeof(native_ratio), "%s",
               bench_timer_floor_name(r->name) ? "n/a" : "—");
    if (native_gcc_valid)
      bench_ratio_text(native_gcc, sizeof(native_gcc), r->ny_ms / r->gcc_ms);
    else
      snprintf(native_gcc, sizeof(native_gcc), "%s",
               bench_timer_floor_name(r->name) ? "n/a" : "—");
    if (native_llvm_valid)
      bench_ratio_text(native_llvm, sizeof(native_llvm), r->ny_ms / r->llvm_ms);
    else
      snprintf(native_llvm, sizeof(native_llvm), "%s",
               bench_timer_floor_name(r->name) ? "n/a" : "—");
    if (bench_nyc_c_comparable(r))
      bench_ratio_text(nyc_c, sizeof(nyc_c), r->nyc_ms / r->c_ms);
    else
      snprintf(nyc_c, sizeof(nyc_c), "%s",
               bench_timer_floor_name(r->name) ? "n/a" : "—");
    const char *status = bench_row_status(r);
    BenchMdRow row = {s, 0};
    bench_md_row_start(&row);
    bench_md_cell(&row, r->name);
    bench_md_cell(&row, r->backend);
    bench_md_cell(&row, bench_engine_label(r->engine));
    bench_md_cell(&row, status);
    bench_md_cell(&row, c_ny);
    bench_md_cell(&row, c_llvm);
    bench_md_cell(&row, c_gcc);
    bench_md_cell(&row, native);
    bench_md_cell(&row, native_p95);
    snprintf(noise_txt, sizeof(noise_txt), "%.2f%%", r->ny_noise_pct);
    bench_md_cell(&row, noise_txt);
    snprintf(num_txt, sizeof(num_txt), "%zu",
             r->ny_code_bytes_seen ? r->ny_code_bytes : 0);
    bench_md_cell(&row, num_txt);
    snprintf(num_txt, sizeof(num_txt), "%zu",
             r->ny_specialization_metrics_seen
                 ? r->ny_specialization_code_bytes
                 : 0);
    bench_md_cell(&row, num_txt);
    snprintf(num_txt, sizeof(num_txt), "%zu",
             r->ny_specialization_metrics_seen
                 ? r->ny_specialization_max_function_bytes
                 : 0);
    bench_md_cell(&row, num_txt);
    snprintf(num_txt, sizeof(num_txt), "%zu",
             r->ny_peak_compiler_rss_seen ? r->ny_peak_compiler_rss_kb : 0);
    bench_md_cell(&row, num_txt);
    bench_md_cell(&row, llvm);
    bench_md_cell(&row, llvm_p95);
    snprintf(noise_txt, sizeof(noise_txt), "%.2f%%", r->llvm_noise_pct);
    bench_md_cell(&row, noise_txt);
    bench_md_cell(&row, c);
    bench_md_cell(&row, c_p95);
    snprintf(noise_txt, sizeof(noise_txt), "%.2f%%", r->c_noise_pct);
    bench_md_cell(&row, noise_txt);
    bench_md_cell(&row, gcc);
    bench_md_cell(&row, gcc_p95);
    snprintf(noise_txt, sizeof(noise_txt), "%.2f%%", r->gcc_noise_pct);
    bench_md_cell(&row, noise_txt);
    bench_md_cell(&row, nyc);
    bench_md_cell(&row, nyc_p95);
    snprintf(noise_txt, sizeof(noise_txt), "%.2f%%", r->nyc_noise_pct);
    bench_md_cell(&row, noise_txt);
    bench_md_cell(&row, native_ratio);
    bench_md_cell(&row, native_gcc);
    bench_md_cell(&row, native_llvm);
    bench_md_cell(&row, nyc_c);
    bench_md_row_end(&row);
  }
  if (f) {
fprintf(f, "\n| benchmark | alloc sites | runtime allocs | runtime reallocs "
             "| runtime helpers | bounds checks | dynamic ops | indirect calls "
             "| unknown effects | alias unresolved | spills | reloads | "
             "vectorized/attempted | NYR cycles | LLVM cycles | NYR "
             "instructions | LLVM instructions | NYR branch misses | LLVM "
             "branch misses | NYR cache misses | LLVM cache misses |\n");
fprintf(f, "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | "
             "---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | "
             "---: | ---: | ---: |\n");
  }
  for (size_t i = 0; i < t->len; i++) {
    const BenchRow *r = &t->items[i];
    char runtime_allocs[32], runtime_reallocs[32];
    char hw_cycles[32], hw_instructions[32], hw_branch_misses[32],
        hw_cache_misses[32];
    char llvm_hw_cycles[32], llvm_hw_instructions[32];
    char llvm_hw_branch_misses[32], llvm_hw_cache_misses[32];
    if (r->ny_runtime_counters_seen) {
      snprintf(runtime_allocs, sizeof(runtime_allocs), "%zu",
               r->ny_runtime_alloc_count);
      snprintf(runtime_reallocs, sizeof(runtime_reallocs), "%zu",
               r->ny_runtime_realloc_count);
    } else {
      snprintf(runtime_allocs, sizeof(runtime_allocs), "n/a");
      snprintf(runtime_reallocs, sizeof(runtime_reallocs), "n/a");
    }
    if (r->ny_hw_counters_seen) {
      snprintf(hw_cycles, sizeof(hw_cycles), "%" PRIu64, r->ny_hw_cycles);
      snprintf(hw_instructions, sizeof(hw_instructions), "%" PRIu64,
               r->ny_hw_instructions);
      snprintf(hw_branch_misses, sizeof(hw_branch_misses), "%" PRIu64,
               r->ny_hw_branch_misses);
      snprintf(hw_cache_misses, sizeof(hw_cache_misses), "%" PRIu64,
               r->ny_hw_cache_misses);
    } else {
      snprintf(hw_cycles, sizeof(hw_cycles), "n/a");
      snprintf(hw_instructions, sizeof(hw_instructions), "n/a");
      snprintf(hw_branch_misses, sizeof(hw_branch_misses), "n/a");
      snprintf(hw_cache_misses, sizeof(hw_cache_misses), "n/a");
    }
    if (r->llvm_hw_counters_seen) {
      snprintf(llvm_hw_cycles, sizeof(llvm_hw_cycles), "%" PRIu64,
               r->llvm_hw_cycles);
      snprintf(llvm_hw_instructions, sizeof(llvm_hw_instructions), "%" PRIu64,
               r->llvm_hw_instructions);
      snprintf(llvm_hw_branch_misses, sizeof(llvm_hw_branch_misses), "%" PRIu64,
               r->llvm_hw_branch_misses);
      snprintf(llvm_hw_cache_misses, sizeof(llvm_hw_cache_misses), "%" PRIu64,
               r->llvm_hw_cache_misses);
    } else {
      snprintf(llvm_hw_cycles, sizeof(llvm_hw_cycles), "n/a");
      snprintf(llvm_hw_instructions, sizeof(llvm_hw_instructions), "n/a");
      snprintf(llvm_hw_branch_misses, sizeof(llvm_hw_branch_misses), "n/a");
      snprintf(llvm_hw_cache_misses, sizeof(llvm_hw_cache_misses), "n/a");
    }
    BenchMdRow row = {s, 0};
    bench_md_row_start(&row);
    bench_md_cell(&row, r->name);
    if (!r->ny_static_metrics_seen) {
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, runtime_allocs);
      bench_md_cell(&row, runtime_reallocs);
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, "n/a");
      bench_md_cell(&row, hw_cycles);
      bench_md_cell(&row, llvm_hw_cycles);
      bench_md_cell(&row, hw_instructions);
      bench_md_cell(&row, llvm_hw_instructions);
      bench_md_cell(&row, hw_branch_misses);
      bench_md_cell(&row, llvm_hw_branch_misses);
      bench_md_cell(&row, hw_cache_misses);
      bench_md_cell(&row, llvm_hw_cache_misses);
    } else {
      char tmp[64];
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_heap_allocations);
      bench_md_cell(&row, tmp);
      bench_md_cell(&row, runtime_allocs);
      bench_md_cell(&row, runtime_reallocs);
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_runtime_calls);
      bench_md_cell(&row, tmp);
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_bounds_checks);
      bench_md_cell(&row, tmp);
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_dynamic_ops);
      bench_md_cell(&row, tmp);
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_indirect_calls);
      bench_md_cell(&row, tmp);
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_unknown_effects);
      bench_md_cell(&row, tmp);
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_alias_unresolved);
      bench_md_cell(&row, tmp);
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_spills);
      bench_md_cell(&row, tmp);
      snprintf(tmp, sizeof(tmp), "%zu", r->ny_reloads);
      bench_md_cell(&row, tmp);
      snprintf(tmp, sizeof(tmp), "%zu/%zu", r->ny_vectorized,
               r->ny_vector_attempted);
      bench_md_cell(&row, tmp);
      bench_md_cell(&row, hw_cycles);
      bench_md_cell(&row, llvm_hw_cycles);
      bench_md_cell(&row, hw_instructions);
      bench_md_cell(&row, llvm_hw_instructions);
      bench_md_cell(&row, hw_branch_misses);
      bench_md_cell(&row, llvm_hw_branch_misses);
      bench_md_cell(&row, hw_cache_misses);
      bench_md_cell(&row, llvm_hw_cache_misses);
    }
    bench_md_row_end(&row);
  }
}

static void bench_write_md(FILE *f, const BenchTable *t,
                           const BenchEnvironment *env) {
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *reference = tmpfile();
    FILE *batch = ny_read_begin();
    if (reference && batch) {
      BenchMdSink s = {reference, batch, 1};
      bench_write_md_emit(&s, t, env);
      long content_len = ftell(reference);
      char *validated = NULL;
      if (s.ok && content_len > 0)
        validated = bench_validate_multiline(batch, "bench-md", reference);
      fclose(batch);
      if (validated) {
        const char *body = strchr(validated, '\n');
        if (body && content_len > 0 &&
            strlen(body + 1) == (size_t)content_len) {
          (void)fwrite(body + 1, 1, (size_t)content_len, f);
          free(validated);
          fclose(reference);
          return;
        }
        free(validated);
      }
      if (content_len > 0 && fseek(reference, 0, SEEK_SET) == 0) {
        char buf[8192];
        size_t got = 0;
        while ((got = fread(buf, 1, sizeof(buf), reference)) > 0)
          (void)fwrite(buf, 1, got, f);
      }
      fclose(reference);
      return;
    }
    if (reference)
      fclose(reference);
    if (batch)
      fclose(batch);
  }
#endif
  BenchMdSink s = {f, NULL, 1};
  bench_write_md_emit(&s, t, env);
}

/*
 * Reports are committed, so never record the local checkout location.
 */
static const char *bench_repo_relative_path(const char *path) {
  const char *marker = strstr(path, "/build/bench-reports/");
  return marker ? marker + 1 : path;
}

static int bench_ratio_bucket(double ratio) {
  if (ratio < 0.5)
    return 0;
  if (ratio < 0.8)
    return 1;
  if (ratio < 1.25)
    return 2;
  if (ratio < 2.0)
    return 3;
  return 4;
}

static bool bench_append_performance_graph(ny_strbuf_t *output,
                                           const BenchTable *table) {
  static const char *const labels[] = {"<0.5×", "0.5–0.8×", "0.8–1.25×",
                                       "1.25–2×", "≥2×"};
  unsigned counts[2][5] = {{0}};
  unsigned totals[2] = {0, 0};
  unsigned max_count = 0;
  for (size_t i = 0; i < table->len; ++i) {
    const BenchRow *row = &table->items[i];
    if (bench_row_correctness_failed(row) ||
        bench_timer_floor_name(row->name) || bench_row_low_signal(row) ||
        bench_row_unstable(row))
      continue;
    if (bench_native_c_comparable(row)) {
      unsigned bucket = (unsigned)bench_ratio_bucket(row->ny_ms / row->c_ms);
      max_count =
          ++counts[0][bucket] > max_count ? counts[0][bucket] : max_count;
      totals[0]++;
    }
    if (bench_llvm_c_comparable(row)) {
      unsigned bucket = (unsigned)bench_ratio_bucket(row->llvm_ms / row->c_ms);
      max_count =
          ++counts[1][bucket] > max_count ? counts[1][bucket] : max_count;
      totals[1]++;
    }
  }
  if (totals[0] == 0 && totals[1] == 0)
    return ny_strbuf_append(output,
                            "No stable, correctness-passing C comparisons "
                            "were available for this run.\n\n");

  if (max_count == 0)
    max_count = 1;
  unsigned tick = (max_count + 3) / 4;
  if (tick == 0)
    tick = 1;
  unsigned plot_height = 184;
  unsigned plot_top = 48;
  unsigned plot_bottom = plot_top + plot_height;
  unsigned plot_left = 82;
  unsigned group_width = 142;
  unsigned bar_width = 34;
  unsigned gap = 8;
  unsigned scale_max = ((max_count + tick - 1) / tick) * tick;
  if (!ny_strbuf_appendf(
          output,
          "### Runtime relative to Host C\n\n"
          "Fixture medians are grouped by **Nytrix / C time**: lower is "
          "faster. Only correctness-passing, stable, above-timer-floor "
          "comparisons are counted; the `1×` boundary means parity. This "
          "distribution is an overview, not a replacement for per-fixture "
          "samples in the linked raw report.\n\n"
          "<svg width=\"880\" height=\"330\" viewBox=\"0 0 880 330\" "
          "role=\"img\" "
          "aria-label=\"Distribution of NYR and LLVM benchmark ratios "
          "relative to Host C\">\n"
          "<text x=\"440\" y=\"22\" text-anchor=\"middle\" "
          "font-size=\"16\" fill=\"currentColor\">Workloads by relative "
          "runtime</text>\n"))
    return false;

  for (unsigned value = 0; value <= scale_max; value += tick) {
    unsigned y = plot_bottom - (value * plot_height) / scale_max;
    if (!ny_strbuf_appendf(output,
                           "<line x1=\"%u\" y1=\"%u\" x2=\"%u\" y2=\"%u\" "
                           "stroke=\"var(--border)\" stroke-width=\"1\"/>"
                           "<text x=\"%u\" y=\"%u\" text-anchor=\"end\" "
                           "font-size=\"11\" fill=\"var(--muted)\">%u</text>\n",
                           plot_left, y, plot_left + 5 * group_width - 12, y,
                           plot_left - 12, y + 4, value))
      return false;
    if (value == scale_max)
      break;
  }

  for (unsigned bucket = 0; bucket < 5; ++bucket) {
    unsigned x = plot_left + bucket * group_width + 28;
    for (unsigned engine = 0; engine < 2; ++engine) {
      unsigned height = (counts[engine][bucket] * plot_height) / scale_max;
      unsigned bx = x + engine * (bar_width + gap);
      unsigned by = plot_bottom - height;
      const char *color = engine == 0 ? "var(--c1)" : "var(--c2)";
      if (!ny_strbuf_appendf(
              output,
              "<rect x=\"%u\" y=\"%u\" width=\"%u\" height=\"%u\" "
              "rx=\"3\" fill=\"%s\"/>"
              "<text x=\"%u\" y=\"%u\" text-anchor=\"middle\" "
              "font-size=\"11\" fill=\"currentColor\">%u</text>\n",
              bx, by, bar_width, height, color, bx + bar_width / 2,
              by > plot_top + 12 ? by - 4 : plot_top + 13,
              counts[engine][bucket]))
        return false;
    }
    if (!ny_strbuf_appendf(output,
                           "<text x=\"%u\" y=\"%u\" text-anchor=\"middle\" "
                           "font-size=\"11\" fill=\"var(--muted)\">%s</text>\n",
                           x + bar_width + gap / 2, plot_bottom + 18,
                           labels[bucket]))
      return false;
  }

  return ny_strbuf_appendf(
      output,
      "<text x=\"%u\" y=\"%u\" text-anchor=\"middle\" "
      "font-size=\"11\" fill=\"var(--muted)\">fixture count</text>\n"
      "<rect x=\"590\" y=\"295\" width=\"12\" height=\"12\" "
      "rx=\"2\" fill=\"var(--c1)\"/>"
      "<text x=\"608\" y=\"306\" font-size=\"12\" "
      "fill=\"currentColor\">NYR (%u)</text>"
      "<rect x=\"708\" y=\"295\" width=\"12\" height=\"12\" "
      "rx=\"2\" fill=\"var(--c2)\"/>"
      "<text x=\"726\" y=\"306\" font-size=\"12\" "
      "fill=\"currentColor\">LLVM (%u)</text>\n"
      "</svg>\n\n",
      plot_left - 56, plot_top + plot_height / 2, totals[0], totals[1]);
}

/*
 * The latest full run is generated output, not documentation source: it goes
 * to an untracked file under build/ and ny-doc splices it between the
 * AUTO_BENCHMARK_RESULTS markers of etc/docs/spec/stats.md when it renders
 * the site. Committed docs never churn with benchmark numbers.
 * NYTRIX_BENCH_RESULTS_MD overrides the destination.
 */
static bool bench_results_md_path(const char *root, char *out, size_t cap) {
  const char *env_path = getenv("NYTRIX_BENCH_RESULTS_MD");
  if (env_path && *env_path)
    return snprintf(out, cap, "%s", env_path) < (int)cap;
  return snprintf(out, cap, "%s/build/bench-reports/latest-results.md",
                  root) < (int)cap;
}

static bool bench_update_measurements(const char *root, const BenchTable *table,
                                      const BenchEnvironment *env,
                                      const char *report_path) {
  if (!root || !table || !env || table->len == 0)
    return false;

  char doc_path[PATH_MAX], temporary[PATH_MAX];
  if (!bench_results_md_path(root, doc_path, sizeof(doc_path)) ||
      snprintf(temporary, sizeof(temporary), "%s.tmp", doc_path) >=
          (int)sizeof(temporary))
    return false;
  /*
   * Creates build/bench-reports/ portably; the content is written below.
   */
  if (!shape_write_tree_file(temporary, ""))
    return false;

  ny_strbuf_t output;
  ny_strbuf_init(&output);
  bool ok = ny_strbuf_append(&output, "## Latest full benchmark run\n\n");
  char gcc_note[512] = "";
  if (bench_gcc_shown)
    snprintf(gcc_note, sizeof(gcc_note), " GCC: %s; flags `%s`.",
             env->gcc_compiler_version,
             env->gcc_flags[0] ? env->gcc_flags : env->c_flags);
  if (ok)
    ok = ny_strbuf_appendf(
        &output,
        "Generated automatically by the full `ny-test --bench` run.\n"
        "Host: %s; target `%s`; compiler `%s`.\n"
        "NYR: `-%s`, profile `%s`, tier `%s`, engine `%s`, cache `%s`.\n"
        "C: %s; flags `%s`.%s NYC flags `%s`.\n"
        "Samples: %d plus %d warm-up; fixture workers %d, route workers %d.\n",
        env->cpu_model, env->target, env->compiler_binary_fnv64,
        env->opt_level, env->profile, env->tier,
        bench_engine_label(env->engine), env->cache, env->c_compiler_version,
        env->c_flags, gcc_note, env->nyc_flags, env->samples, env->warmups,
        env->fixture_workers, env->route_workers);

  size_t passed = 0, failed = 0, controls = 0, low = 0, noisy = 0, budgets = 0;
  for (size_t i = 0; i < table->len; ++i) {
    const BenchRow *row = &table->items[i];
    if (bench_row_correctness_failed(row))
      failed++;
    else if (bench_timer_floor_name(row->name))
      controls++;
    else
      passed++;
    if (!bench_timer_floor_name(row->name)) {
      low += bench_row_low_signal(row) != 0;
      noisy += bench_row_unstable(row) != 0;
      budgets += row->budget_failed != 0;
    }
  }
  if (ok)
    ok = ny_strbuf_appendf(
        &output,
        "Results: %zu fixtures; %zu passed, %zu failed or mismatched, "
        "%zu timer controls.\n"
        "Measurement qualifiers: %zu low-time, %zu noisy; "
        "%zu fixture budget misses.\n\n",
        table->len, passed, failed, controls, low, noisy, budgets);
  if (ok)
    ok = bench_append_performance_graph(&output, table);
  if (ok && failed > 0)
    ok = ny_strbuf_append(
        &output,
        "\nChecksum and execution failures:\n\n"
        "| Fixture | Status | NYR checksum | LLVM checksum | C checksum | NYC "
        "checksum | Return codes (NYR/LLVM/C/NYC) | NYC diagnostic |\n"
        "| --- | --- | --- | --- | --- | --- | --- | --- |\n");
  for (size_t i = 0; ok && failed > 0 && i < table->len; ++i) {
    const BenchRow *row = &table->items[i];
    if (!bench_row_correctness_failed(row))
      continue;
    char note[sizeof(row->nyc_note)];
    snprintf(note, sizeof(note), "%s", row->nyc_note);
    for (char *p = note; *p; ++p)
      if (*p == '|' || *p == '\n' || *p == '\r' || *p == '`')
        *p = ' ';
    ok = ny_strbuf_appendf(
        &output,
        "| `%s` | %s | `%s` | `%s` | `%s` | `%s` | %d/%d/%d/%d | %s |\n",
        row->name, bench_row_status(row),
        row->ny_checksum[0] ? row->ny_checksum : "—",
        row->llvm_checksum[0] ? row->llvm_checksum : "—",
        row->c_checksum[0] ? row->c_checksum : "—",
        row->nyc_checksum[0] ? row->nyc_checksum : "—", row->ny_rc,
        row->llvm_rc, row->c_rc, row->nyc_rc, note[0] ? note : "—");
  }
  if (ok) {
    ok = ny_strbuf_append(
        &output,
        "\nThe empty timer control is shown for completeness and is excluded "
        "from workload ratios.\n");
    if (ok && report_path && *report_path)
      ok = ny_strbuf_appendf(&output, "Raw report: `%s`.\n",
                             bench_repo_relative_path(report_path));
  }
  if (!ok) {
    ny_strbuf_free(&output);
    return false;
  }

  FILE *out = fopen(temporary, "wb");
  if (!out) {
    ny_strbuf_free(&output);
    return false;
  }
  size_t written = fwrite(output.data, 1, output.len, out);
  bool write_ok = written == output.len;
  if (fflush(out) != 0)
    write_ok = false;
  if (fclose(out) != 0)
    write_ok = false;
  if (!write_ok) {
    remove(temporary);
    ny_strbuf_free(&output);
    return false;
  }
#ifdef _WIN32
  write_ok =
      MoveFileExA(temporary, doc_path,
                  MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
#else
  write_ok = rename(temporary, doc_path) == 0;
#endif
  if (!write_ok)
    remove(temporary);
  ny_strbuf_free(&output);
  if (!write_ok)
    fprintf(stderr, "measurements: could not replace %s\n", doc_path);
  else
    printf("Wrote latest full benchmark results to %s (rendered into "
           "spec/stats.md by ny-doc)\n",
           bench_repo_relative_path(doc_path));
  return write_ok;
}

#include "report.h"

/*
 * --bench-isolate needs exactly one fixture. A pattern is a substring, so
 * `sha256` selects both algorithms/sha256 and numeric/sha256; a qualified
 * pattern (`numeric/sha256`, with or without `.nshape`) that equals a whole
 * trailing path of one candidate picks it. Returns the number of exact
 * candidates and stores the first one's index.
 */
static bool bench_pattern_exact(const char *shape, const char *pattern) {
  if (!shape || !pattern || !*pattern) return false;
  size_t pl = strlen(pattern), sl = strlen(shape);
  static const char ext[] = ".nshape";
  const size_t el = sizeof(ext) - 1;
  if (pl > el && !strcmp(pattern + pl - el, ext)) pl -= el;
  if (sl > el && !strcmp(shape + sl - el, ext)) sl -= el;
  if (pl > sl) return false;
  const char *tail = shape + sl - pl;
  for (size_t i = 0; i < pl; ++i) {
    char a = tail[i] == '\\' ? '/' : tail[i];
    char b = pattern[i] == '\\' ? '/' : pattern[i];
    if (a != b) return false;
  }
  return tail == shape || tail[-1] == '/' || tail[-1] == '\\';
}

static size_t bench_isolate_pick(const char *const *shapes, size_t n,
                                 const char *pattern, size_t *pick) {
  size_t exact = 0;
  for (size_t i = 0; i < n; ++i)
    if (bench_pattern_exact(shapes[i], pattern) && exact++ == 0 && pick)
      *pick = i;
  return exact;
}

/*
 * "<group>/<fixture>" for display.
 */
static void bench_qualified_name(const char *shape, char *out, size_t cap) {
  char slug[256];
  bench_report_fixture_slug(shape, slug, sizeof(slug));
  const char *base = strrchr(shape, '/');
  base = base ? base + 1 : shape;
  size_t base_len = strlen(base);
  const char *dot = strrchr(base, '.');
  if (dot) base_len = (size_t)(dot - base);
  size_t slug_len = strlen(slug);
  if (slug_len > base_len + 1 && slug[slug_len - base_len - 1] == '-')
    snprintf(out, cap, "%.*s/%.*s", (int)(slug_len - base_len - 1), slug, (int)base_len, base);
  else
    snprintf(out, cap, "%.*s", (int)base_len, base);
}

static bool bench_isolate_selftest(void) {
  const char *shapes[] = {
      "/r/etc/labs/tests/bench/algorithms/sha256.nshape",
      "/r/etc/labs/tests/bench/numeric/sha256.nshape",
      "/r/etc/labs/tests/bench/numeric/sha256-wide.nshape",
  };
  size_t pick = 99;
  char q[128];
  bench_qualified_name(shapes[1], q, sizeof(q));
  bool ok = bench_isolate_pick(shapes, 3, "sha256", &pick) == 2 &&
            bench_isolate_pick(shapes, 3, "numeric/sha256", &pick) == 1 && pick == 1 &&
            bench_isolate_pick(shapes, 3, "algorithms/sha256", &pick) == 1 && pick == 0 &&
            bench_isolate_pick(shapes, 3, "bench/numeric/sha256.nshape", &pick) == 1 &&
            pick == 1 && bench_isolate_pick(shapes, 3, "meric/sha256", &pick) == 0 &&
            bench_isolate_pick(shapes, 3, "sha256-wide", &pick) == 1 && pick == 2 &&
            !strcmp(q, "numeric/sha256");
  fprintf(stderr, "bench-isolate selection selftest: %s\n", ok ? "passed" : "failed");
  return ok;
}

/*
 * Rebuild the Markdown report from a saved bench JSON without re-running
 * any benchmark: the writer emits one flat object per line, so a key table
 * maps every value back onto its BenchRow / BenchEnvironment field. Timer
 * kinds are recovered from the *_timing_source strings the writer derives
 * from the same flags. Unknown keys are ignored; missing keys stay zero.
 */
typedef enum { BJ_STR, BJ_DBL, BJ_INT, BJ_BOOL, BJ_SIZE, BJ_U64, BJ_UNS } BenchJsonType;
typedef struct {
  const char *key;
  size_t off, size;
  BenchJsonType type;
} BenchJsonField;

#define BJ(field, key, type) {key, offsetof(BenchRow, field), sizeof(((BenchRow *)0)->field), type}
static const BenchJsonField bench_json_row_fields[] = {
    BJ(name, "name", BJ_STR), BJ(path, "path", BJ_STR), BJ(backend, "backend", BJ_STR),
    BJ(engine, "engine", BJ_STR), BJ(cache, "cache", BJ_STR), BJ(checksum, "checksum", BJ_STR),
    BJ(ny_checksum, "ny_checksum", BJ_STR), BJ(llvm_checksum, "llvm_checksum", BJ_STR),
    BJ(c_checksum, "c_checksum", BJ_STR), BJ(checksum_ok, "checksum_ok", BJ_BOOL),
    BJ(ny_argv, "ny_argv", BJ_STR), BJ(ny_stats_argv, "ny_stats_argv", BJ_STR),
    BJ(ny_ms, "ny_native_ms", BJ_DBL), BJ(ny_compile_ms, "ny_compile_ms", BJ_DBL),
    BJ(ny_link_ms, "ny_link_ms", BJ_DBL), BJ(ny_opt_ms, "ny_opt_ms", BJ_DBL),
    BJ(ny_total_ms, "ny_total_ms", BJ_DBL), BJ(ny_jit_compile_ms, "ny_jit_compile_ms", BJ_DBL),
    BJ(ny_jit_run_ms, "ny_jit_run_ms", BJ_DBL), BJ(ny_code_bytes, "ny_code_bytes", BJ_SIZE),
    BJ(ny_code_bytes_seen, "ny_code_bytes_seen", BJ_BOOL),
    BJ(ny_specialization_code_bytes, "ny_specialization_code_bytes", BJ_SIZE),
    BJ(ny_specialization_code_functions, "ny_specialization_code_functions", BJ_SIZE),
    BJ(ny_specialization_max_function_bytes, "ny_specialization_max_function_bytes", BJ_SIZE),
    BJ(ny_specialization_metrics_seen, "ny_specialization_metrics_seen", BJ_BOOL),
    BJ(ny_peak_compiler_rss_kb, "ny_peak_compiler_rss_kb", BJ_SIZE),
    BJ(ny_peak_compiler_rss_seen, "ny_peak_compiler_rss_seen", BJ_BOOL),
    BJ(ny_static_metrics_seen, "ny_static_metrics_seen", BJ_BOOL),
    BJ(ny_runtime_calls, "ny_runtime_calls", BJ_SIZE), BJ(ny_dynamic_ops, "ny_dynamic_ops", BJ_SIZE),
    BJ(ny_tag_checks, "ny_tag_checks", BJ_SIZE), BJ(ny_box_unbox, "ny_box_unbox", BJ_SIZE),
    BJ(ny_heap_allocations, "ny_heap_allocations", BJ_SIZE),
    BJ(ny_bounds_checks, "ny_bounds_checks", BJ_SIZE), BJ(ny_direct_calls, "ny_direct_calls", BJ_SIZE),
    BJ(ny_indirect_calls, "ny_indirect_calls", BJ_SIZE),
    BJ(ny_unknown_effects, "ny_unknown_effects", BJ_SIZE),
    BJ(ny_alias_unresolved, "ny_alias_unresolved", BJ_SIZE),
    BJ(ny_vector_attempted, "ny_vector_attempted", BJ_SIZE),
    BJ(ny_vector_rejected, "ny_vector_rejected", BJ_SIZE), BJ(ny_vectorized, "ny_vectorized", BJ_SIZE),
    BJ(ny_spills, "ny_spills", BJ_SIZE), BJ(ny_reloads, "ny_reloads", BJ_SIZE),
    BJ(ny_hw_counters_seen, "ny_hw_counters_seen", BJ_BOOL), BJ(ny_hw_cycles, "ny_hw_cycles", BJ_U64),
    BJ(ny_hw_instructions, "ny_hw_instructions", BJ_U64), BJ(ny_hw_branches, "ny_hw_branches", BJ_U64),
    BJ(ny_hw_branch_misses, "ny_hw_branch_misses", BJ_U64),
    BJ(ny_hw_cache_misses, "ny_hw_cache_misses", BJ_U64),
    BJ(llvm_hw_counters_seen, "llvm_hw_counters_seen", BJ_BOOL),
    BJ(llvm_hw_cycles, "llvm_hw_cycles", BJ_U64), BJ(llvm_hw_instructions, "llvm_hw_instructions", BJ_U64),
    BJ(llvm_hw_branches, "llvm_hw_branches", BJ_U64),
    BJ(llvm_hw_branch_misses, "llvm_hw_branch_misses", BJ_U64),
    BJ(llvm_hw_cache_misses, "llvm_hw_cache_misses", BJ_U64),
    BJ(ny_runtime_counters_seen, "ny_runtime_counters_seen", BJ_BOOL),
    BJ(ny_runtime_alloc_count, "ny_runtime_alloc_count", BJ_SIZE),
    BJ(ny_runtime_realloc_count, "ny_runtime_realloc_count", BJ_SIZE),
    BJ(llvm_ms, "ny_llvm_ms", BJ_DBL), BJ(llvm_total_ms, "llvm_total_ms", BJ_DBL),
    BJ(c_ms, "c_ms", BJ_DBL), BJ(c_total_ms, "c_total_ms", BJ_DBL), BJ(wall_ms, "driver_wall_ms", BJ_DBL),
    BJ(ny_hw_l1_dcache_load_misses, "ny_hw_l1_dcache_load_misses", BJ_U64),
    BJ(llvm_hw_l1_dcache_load_misses, "llvm_hw_l1_dcache_load_misses", BJ_U64),
    BJ(c_hw_counters_seen, "c_hw_counters_seen", BJ_BOOL), BJ(c_hw_cycles, "c_hw_cycles", BJ_U64),
    BJ(c_hw_instructions, "c_hw_instructions", BJ_U64), BJ(c_hw_branches, "c_hw_branches", BJ_U64),
    BJ(c_hw_branch_misses, "c_hw_branch_misses", BJ_U64),
    BJ(c_hw_l1_dcache_load_misses, "c_hw_l1_dcache_load_misses", BJ_U64),
    BJ(nyc_ms, "nyc_ms", BJ_DBL), BJ(nyc_available, "nyc_available", BJ_BOOL),
    BJ(nyc_note, "nyc_note", BJ_STR), BJ(nyc_checksum, "nyc_checksum", BJ_STR),
    BJ(nyc_runs, "nyc_runs", BJ_INT), BJ(nyc_rc, "nyc_rc", BJ_INT), BJ(nyc_failures, "nyc_failures", BJ_INT),
    BJ(nyc_total_ms, "nyc_total_ms", BJ_DBL), BJ(nyc_min, "nyc_min", BJ_DBL), BJ(nyc_max, "nyc_max", BJ_DBL),
    BJ(nyc_p95, "nyc_p95", BJ_DBL), BJ(nyc_noise_pct, "nyc_noise_pct", BJ_DBL),
    BJ(nyc_dispersion_pct, "nyc_dispersion_pct", BJ_DBL), BJ(nyc_unstable, "nyc_unstable", BJ_BOOL),
    BJ(nyc_timer_fallback, "nyc_timer_fallback", BJ_BOOL),
    BJ(llvm_compile_ms, "llvm_compile_ms", BJ_DBL), BJ(c_compile_ms, "c_compile_ms", BJ_DBL),
    BJ(nyc_compile_ms, "nyc_compile_ms", BJ_DBL), BJ(gcc_ms, "gcc_ms", BJ_DBL),
    BJ(gcc_compile_ms, "gcc_compile_ms", BJ_DBL), BJ(gcc_available, "gcc_available", BJ_BOOL),
    BJ(gcc_note, "gcc_note", BJ_STR), BJ(gcc_checksum, "gcc_checksum", BJ_STR),
    BJ(gcc_runs, "gcc_runs", BJ_INT), BJ(gcc_rc, "gcc_rc", BJ_INT), BJ(gcc_failures, "gcc_failures", BJ_INT),
    BJ(gcc_total_ms, "gcc_total_ms", BJ_DBL), BJ(gcc_min, "gcc_min", BJ_DBL), BJ(gcc_max, "gcc_max", BJ_DBL),
    BJ(gcc_p95, "gcc_p95", BJ_DBL), BJ(gcc_noise_pct, "gcc_noise_pct", BJ_DBL),
    BJ(gcc_dispersion_pct, "gcc_dispersion_pct", BJ_DBL), BJ(gcc_unstable, "gcc_unstable", BJ_BOOL),
    BJ(gcc_timer_fallback, "gcc_timer_fallback", BJ_BOOL),
    BJ(ny_rc, "ny_rc", BJ_INT), BJ(llvm_rc, "llvm_rc", BJ_INT), BJ(c_rc, "c_rc", BJ_INT),
    BJ(ny_failures, "ny_failures", BJ_INT), BJ(llvm_failures, "llvm_failures", BJ_INT),
    BJ(c_failures, "c_failures", BJ_INT), BJ(ny_runs, "ny_runs", BJ_INT),
    BJ(llvm_runs, "llvm_runs", BJ_INT), BJ(c_runs, "c_runs", BJ_INT),
    BJ(ny_min, "ny_min", BJ_DBL), BJ(ny_max, "ny_max", BJ_DBL), BJ(ny_p95, "ny_p95", BJ_DBL),
    BJ(ny_dispersion_pct, "ny_dispersion_pct", BJ_DBL), BJ(ny_noise_pct, "ny_noise_pct", BJ_DBL),
    BJ(ny_unstable, "ny_unstable", BJ_BOOL), BJ(llvm_min, "llvm_min", BJ_DBL),
    BJ(llvm_max, "llvm_max", BJ_DBL), BJ(llvm_p95, "llvm_p95", BJ_DBL),
    BJ(llvm_dispersion_pct, "llvm_dispersion_pct", BJ_DBL), BJ(llvm_noise_pct, "llvm_noise_pct", BJ_DBL),
    BJ(llvm_unstable, "llvm_unstable", BJ_BOOL), BJ(c_min, "c_min", BJ_DBL), BJ(c_max, "c_max", BJ_DBL),
    BJ(c_p95, "c_p95", BJ_DBL), BJ(c_dispersion_pct, "c_dispersion_pct", BJ_DBL),
    BJ(c_noise_pct, "c_noise_pct", BJ_DBL), BJ(c_unstable, "c_unstable", BJ_BOOL),
    BJ(native_c_budget, "native_c_budget", BJ_DBL), BJ(native_llvm_budget, "native_llvm_budget", BJ_DBL),
    BJ(compile_ms_budget, "compile_ms_budget", BJ_DBL), BJ(code_bytes_budget, "code_bytes_budget", BJ_SIZE),
    BJ(static_budget_mask, "static_budget_mask", BJ_UNS),
    BJ(native_llvm_confirmation_seen, "native_llvm_confirmation_seen", BJ_BOOL),
    BJ(native_llvm_confirmation_ratio, "native_llvm_confirmation_ratio", BJ_DBL),
    BJ(native_llvm_confirmation_passed, "native_llvm_confirmation_passed", BJ_BOOL),
    BJ(native_c_confirmation_seen, "native_c_confirmation_seen", BJ_BOOL),
    BJ(native_c_confirmation_ratio, "native_c_confirmation_ratio", BJ_DBL),
    BJ(native_c_confirmation_passed, "native_c_confirmation_passed", BJ_BOOL),
    BJ(serial_rerun, "serial_rerun", BJ_BOOL),
    BJ(budget_failed, "budget_failed", BJ_BOOL), BJ(ny_timer_fallback, "ny_timer_fallback", BJ_BOOL),
    BJ(llvm_timer_fallback, "llvm_timer_fallback", BJ_BOOL),
};
#undef BJ
#define BJE(field, key, type) {key, offsetof(BenchEnvironment, field), sizeof(((BenchEnvironment *)0)->field), type}
static const BenchJsonField bench_json_env_fields[] = {
    BJE(os, "os", BJ_STR), BJE(arch, "arch", BJ_STR), BJE(cpu_model, "cpu_model", BJ_STR),
    BJE(target, "target", BJ_STR), BJE(target_features, "target_features", BJ_STR),
    BJE(compiler_binary, "compiler_binary", BJ_STR),
    BJE(compiler_binary_fnv64, "compiler_binary_fnv64", BJ_STR),
    BJE(c_compiler, "c_compiler", BJ_STR), BJE(c_compiler_version, "c_compiler_version", BJ_STR),
    BJE(c_flags, "c_flags", BJ_STR), BJE(gcc_compiler, "gcc_compiler", BJ_STR),
    BJE(gcc_compiler_version, "gcc_compiler_version", BJ_STR), BJE(gcc_flags, "gcc_flags", BJ_STR),
    BJE(nyc_compiler, "nyc_compiler", BJ_STR), BJE(nyc_compiler_version, "nyc_compiler_version", BJ_STR),
    BJE(nyc_flags, "nyc_flags", BJ_STR), BJE(compiler_revision, "compiler_revision", BJ_STR),
    BJE(opt_level, "opt_level", BJ_STR), BJE(profile, "profile", BJ_STR), BJE(tier, "tier", BJ_STR),
    BJE(engine, "engine", BJ_STR), BJE(cache, "cache", BJ_STR),
    BJE(fixture_workers, "fixture_workers", BJ_INT), BJE(route_workers, "route_workers", BJ_INT),
    BJE(runtime_counters_enabled, "runtime_counters_enabled", BJ_BOOL),
    BJE(samples, "samples", BJ_INT), BJE(warmups, "warmups", BJ_INT),
    BJE(compiler_version, "compiler_version", BJ_STR), BJE(tree_state, "tree_state", BJ_STR),
    BJE(tree_diff_fnv64, "tree_diff_fnv64", BJ_STR), BJE(command_line, "command_line", BJ_STR),
    BJE(env_flags, "env_flags", BJ_STR), BJE(llvm_runtime, "llvm_runtime", BJ_STR),
    BJE(virtualization, "virtualization", BJ_STR), BJE(tree_modified, "tree_modified", BJ_INT),
    BJE(tree_untracked, "tree_untracked", BJ_INT), BJE(host_cpus, "host_cpus", BJ_INT),
};
#undef BJE

/*
 * Parse one JSON string at *pp (after the opening quote) into dst.
 */
static const char *bench_json_read_string(const char *p, char *dst, size_t cap) {
  size_t n = 0;
  while (*p && *p != '"') {
    char ch = *p++;
    if (ch == '\\' && *p) {
      char esc = *p++;
      ch = esc == 'n' ? '\n' : esc == 't' ? '\t' : esc == 'r' ? '\r' :
           esc == 'b' ? '\b' : esc == 'f' ? '\f' : esc;
      if (esc == 'u') {
        unsigned code = 0;
        for (int k = 0; k < 4 && isxdigit((unsigned char)*p); ++k, ++p)
          code = code * 16 + (unsigned)(isdigit((unsigned char)*p) ? *p - '0'
                                                                   : (tolower((unsigned char)*p) - 'a' + 10));
        ch = code < 128 ? (char)code : '?';
      }
    }
    if (dst && n + 1 < cap) dst[n++] = ch;
  }
  if (dst && cap) dst[n] = 0;
  return *p == '"' ? p + 1 : p;
}

static void bench_json_assign(void *base, const BenchJsonField *fields, size_t count,
                              const char *key, const char *str, const char *lit) {
  for (size_t i = 0; i < count; ++i) {
    if (strcmp(fields[i].key, key)) continue;
    char *at = (char *)base + fields[i].off;
    switch (fields[i].type) {
    case BJ_STR: if (str) snprintf(at, fields[i].size, "%s", str); break;
    case BJ_DBL: if (lit) *(double *)at = strtod(lit, NULL); break;
    case BJ_INT: if (lit) *(int *)at = (int)strtol(lit, NULL, 10); break;
    case BJ_UNS: if (lit) *(unsigned *)at = (unsigned)strtoul(lit, NULL, 10); break;
    case BJ_BOOL: if (lit) *(int *)at = !strncmp(lit, "true", 4); break;
    case BJ_SIZE: if (lit) *(size_t *)at = (size_t)strtoull(lit, NULL, 10); break;
    case BJ_U64: if (lit) *(uint64_t *)at = (uint64_t)strtoull(lit, NULL, 10); break;
    }
    return;
  }
}

/*
 * Walk `"key":value` pairs of one flat object; returns false on a parse error.
 */
static bool bench_json_parse_object(const char *p, void *base, const BenchJsonField *fields,
                                    size_t count, BenchRow *row) {
  static char value[PATH_MAX + 4096];
  while (*p && *p != '{') ++p;
  if (*p++ != '{') return false;
  while (*p) {
    while (*p == ' ' || *p == ',') ++p;
    if (*p == '}') return true;
    if (*p++ != '"') return false;
    char key[96];
    p = bench_json_read_string(p, key, sizeof(key));
    if (*p++ != ':') return false;
    if (*p == '"') {
      p = bench_json_read_string(p + 1, value, sizeof(value));
      bench_json_assign(base, fields, count, key, value, NULL);
      if (row) {
        /*
         * Timer kinds: the inverse of the writer's timing-source labels.
         */
        bool fixture = !strcmp(value, "fixture-kernel");
        if (!strcmp(key, "ny_timing_source")) {
          row->ny_fixture_timer = fixture;
          row->ny_wrapper_timer = !strcmp(value, "generated-ny-wrapper");
        } else if (!strcmp(key, "llvm_timing_source")) {
          row->llvm_fixture_timer = fixture;
          row->llvm_wrapper_timer = !strcmp(value, "generated-ny-wrapper");
        } else if (!strcmp(key, "c_timing_source")) {
          row->c_fixture_timer = fixture;
        } else if (!strcmp(key, "gcc_timing_source")) {
          row->gcc_fixture_timer = fixture;
        } else if (!strcmp(key, "nyc_timing_source")) {
          row->nyc_fixture_timer = fixture;
        }
      }
    } else {
      const char *start = p;
      while (*p && *p != ',' && *p != '}') ++p;
      size_t n = (size_t)(p - start);
      if (n >= sizeof(value)) return false;
      memcpy(value, start, n);
      value[n] = 0;
      bench_json_assign(base, fields, count, key, NULL, value);
    }
  }
  return false;
}

static bool bench_load_json(const char *path, BenchTable *table, BenchEnvironment *env) {
  char *text = read_whole_file(path);
  if (!text) return false;
  bool ok = true, in_rows = false;
  for (char *line = text; *line && ok;) {
    char *end = strchr(line, '\n');
    if (end) *end = 0;
    const char *t = line;
    while (*t == ' ') ++t;
    if (!strncmp(t, "\"environment\":", 14)) {
      ok = bench_json_parse_object(t + 14, env, bench_json_env_fields,
                                   sizeof(bench_json_env_fields) / sizeof(bench_json_env_fields[0]), NULL);
    } else if (!strncmp(t, "\"benchmarks\":", 13)) {
      in_rows = true;
    } else if (in_rows && *t == '{') {
      if (table->len == table->cap) {
        size_t cap = table->cap ? table->cap * 2 : 128;
        BenchRow *grown = realloc(table->items, cap * sizeof(*grown));
        if (!grown) { ok = false; break; }
        table->items = grown;
        table->cap = cap;
      }
      BenchRow *row = &table->items[table->len];
      memset(row, 0, sizeof(*row));
      ok = bench_json_parse_object(t, row, bench_json_row_fields,
                                   sizeof(bench_json_row_fields) / sizeof(bench_json_row_fields[0]), row);
      if (ok) table->len++;
    }
    if (!end) break;
    line = end + 1;
  }
  free(text);
  return ok && table->len > 0;
}

static int run_bench_report_from_json(const char *json_path, const char *out,
                                      const char *bin, int timeout_sec) {
  BenchTable table = {0};
  BenchEnvironment env = {0};
  if (!bench_load_json(json_path, &table, &env)) {
    nyt_err("ny-test", "could not read bench JSON: %s", json_path);
    bench_rows_free(&table);
    return 2;
  }
  bool failed = false;
  for (size_t i = 0; i < table.len; ++i)
    failed = failed || bench_row_correctness_failed(&table.items[i]);
  /*
   * Gate verdicts are not stored in the JSON; report them as not enforced.
   */
  bool ok = bench_write_report(out, &table, &env, bin && *bin ? bin : "build/release/ny",
                               json_path, failed, -2, timeout_sec);
  bench_rows_free(&table);
  return ok ? (failed ? 1 : 0) : 2;
}

static int run_bench_report_selftest(void) {
  const char *listing = "one\ntwo\nthree";
  if (bench_asm_line_count(listing) != 3 ||
      bench_asm_line_count("one\n") != 1 ||
      bench_asm_line_count("") != 0 ||
      strcmp(bench_asm_skip_lines(listing, 2), "three") != 0 ||
      *bench_asm_skip_lines(listing, 4))
    return 1;
  char a[128], b[128];
  bench_norm_ops(a, sizeof(a), "r13, [8*r12]");
  bench_norm_ops(b, sizeof(b), "r13, [r12*8+0]");
  if (strcmp(a, b) != 0)
    return 1;
  bench_norm_ops(a, sizeof(a), "r12, QWORD PTR [rsp + 8*rbx + 0x508]");
  bench_norm_ops(b, sizeof(b), "r12, qword ptr [rsp+rbx*8+1288] ; reloc PC32 foo-4");
  if (strcmp(a, b) != 0)
    return 1;
  bench_norm_ops(b, sizeof(b), "r12, dword ptr [rsp+rbx*8+1288]");
  if (strcmp(a, b) == 0)
    return 1; /* operand width is not formatting noise */
  bench_norm_ops(a, sizeof(a), "ymm8, ymm9, 0x20");
  bench_norm_ops(b, sizeof(b), "ymm9, 32");
  if (strcmp(a, b) == 0 || bench_listing_line_is_nop("int3\t"))
    return 1;
  bench_strlist parsed = bench_sl_parse_listing(
      "0000000000000000 <main>:\n  0: call 2a <main+0x2a>\n  1: R_X86_64_PLT32 foo-4\n  5: int3\n", NULL, 0);
  bool parsed_ok = !parsed.failed && parsed.count == 2 &&
      parsed.items[0].addr == 0 && parsed.items[1].addr == 5 &&
      strcmp(parsed.items[0].text, "call\t0x2a <main+0x2a>") == 0;
  bench_sl_free(&parsed);
  if (!parsed_ok)
    return 1;
#ifdef _WIN32
  return 0;
#else
  char root[] = "/tmp/ny-bench-report-XXXXXX";
  if (!mkdtemp(root))
    return 1;
  char path[PATH_MAX];
  snprintf(path, sizeof(path), "%s/build/bench-reports/latest-results.md",
           root);
  BenchRow *rows = calloc(4, sizeof(*rows));
  bool ok = rows != NULL;
  for (size_t i = 0; rows && i < 4; ++i) {
    rows[i].checksum_ok = 1;
    rows[i].ny_runs = rows[i].llvm_runs = rows[i].c_runs = rows[i].nyc_runs = 3;
    rows[i].ny_ms = rows[i].llvm_ms = rows[i].c_ms = rows[i].nyc_ms = 1;
    snprintf(rows[i].ny_checksum, sizeof(rows[i].ny_checksum), "42");
    snprintf(rows[i].llvm_checksum, sizeof(rows[i].llvm_checksum), "42");
    snprintf(rows[i].c_checksum, sizeof(rows[i].c_checksum), "42");
    snprintf(rows[i].nyc_checksum, sizeof(rows[i].nyc_checksum), "42");
  }
  if (rows) {
    snprintf(rows[0].name, sizeof(rows[0].name), "fast-workload");
    rows[0].ny_ms = rows[0].llvm_ms = .00005;
    snprintf(rows[1].name, sizeof(rows[1].name), "startup");
    snprintf(rows[2].name, sizeof(rows[2].name), "budget-workload");
    rows[2].budget_failed = 1;
    snprintf(rows[3].name, sizeof(rows[3].name), "broken-nyc");
    rows[3].nyc_failures = 1;
    rows[3].nyc_rc = 127;
    rows[3].nyc_checksum[0] = 0;
    snprintf(rows[3].nyc_note, sizeof(rows[3].nyc_note),
             "missing | executable\n");
  }
  BenchTable table = {.items = rows, .len = 4, .cap = 4};
  BenchEnvironment env = {0};
  ok = ok && bench_update_measurements(root, &table, &env, "synthetic.json");
  char *report = ok ? read_whole_file(path) : NULL;
  const char *failures =
      report ? strstr(report, "Checksum and execution failures:") : NULL;
  ok = ok && report && failures &&
       strstr(report, "2 passed, 1 failed or mismatched, 1 timer controls") &&
       strstr(report, "1 low-time, 0 noisy; 1 fixture budget misses") &&
       strstr(report, "Runtime relative to Host C") &&
       strstr(report,
              "<svg width=\"880\" height=\"330\" viewBox=\"0 0 880 330\"") &&
       !strstr(report, "```svg") && strstr(report, "NYR (1)") &&
       strstr(report, "LLVM (1)") &&
       !strstr(report, "| Fixture | Status | NYR | LLVM |") &&
       strstr(report, "NYC checksum") && strstr(failures, "broken-nyc") &&
       strstr(failures, "0/0/0/127") &&
       strstr(failures, "missing   executable") &&
       !strstr(failures, "fast-workload") &&
       !strstr(failures, "budget-workload") &&
       !strstr(report, "AUTO_BENCHMARK_RESULTS");
  free(report);
  free(rows);
  unlink(path);
  snprintf(path, sizeof(path), "%s/build/bench-reports", root);
  rmdir(path);
  snprintf(path, sizeof(path), "%s/build", root);
  rmdir(path);
  rmdir(root);
  fprintf(stderr, "benchmark report selftest: %s\n", ok ? "passed" : "failed");
  return bench_compact_report_selftest() && ok ? 0 : 1;
#endif
}

/*
 * Entrypoint
 */

/*
 * `--bench` driver.  Collects bench shapes (from the positional files when the
 * caller supplied some, otherwise from the default bench dir), filters by the
 * `--pattern` values, measures each, and reports.
 */
static int bench_collect_shapes(const char *root, StrVec *files,
                                StrVec *shapes) {
  char bench_dir[PATH_MAX];
  snprintf(bench_dir, sizeof(bench_dir), "%s/etc/labs/tests/bench", root);
  StrVec all = {0};
  if (!test_collect_native(bench_dir, &all, true)) {
    nyt_err("ny-test",
            "native fixture discovery failed for benchmark directory: %s",
            bench_dir);
    sv_free(&all);
    return 0;
  }
  ny_read_sort_paths(all.items, all.len, path_lex_cmp);
  if (files && files->len > 0) {
    for (size_t i = 0; i < files->len; i++) {
      const char *want = files->items[i];
      if (nyt_ends_with(want, ".nshape")) {
        sv_push(shapes, want);
        continue;
      }
      /*
       * Prefer a fixture whose stem is exactly the requested name. This
       * keeps `bench binary` from also selecting `binary-trees`, while still
       * allowing category/path substrings when no exact stem exists.
       */
      bool exact_stem = false;
      for (size_t j = 0; j < all.len; j++) {
        const char *base = test_path_basename(all.items[j]);
        char stem[128];
        snprintf(stem, sizeof(stem), "%s", base);
        char *dot = strrchr(stem, '.');
        if (dot)
          *dot = '\0';
        if (strcmp(stem, want) == 0) {
          exact_stem = true;
          break;
        }
      }
      size_t matches = 0;
      for (size_t j = 0; j < all.len; j++) {
        const char *base = test_path_basename(all.items[j]);
        char stem[128];
        snprintf(stem, sizeof(stem), "%s", base);
        char *dot = strrchr(stem, '.');
        if (dot)
          *dot = '\0';
        if ((exact_stem && strcmp(stem, want) == 0) ||
            (!exact_stem && strstr(all.items[j], want))) {
          sv_push(shapes, all.items[j]);
          matches++;
        }
      }
      if (!matches)
        nyt_err("ny-test", want, ": no matching bench fixture");
    }
    ny_read_sort_paths(shapes->items, shapes->len, path_lex_cmp);
    for (size_t i = 1; i < shapes->len; i++) {
      if (strcmp(shapes->items[i], shapes->items[i - 1]) == 0) {
        memmove(&shapes->items[i - 1], &shapes->items[i],
                (shapes->len - i) * sizeof(char *));
        shapes->len--;
        i--;
      }
    }
  } else {
    int ci_mode = test_env_truthy("CI") || test_env_truthy("GITHUB_ACTIONS") ||
                  test_headless_mode();
    for (size_t j = 0; j < all.len; j++) {
      if (ci_mode &&
          (shape_skips_ci(all.items[j]) || shape_skips_headless(all.items[j])))
        continue;
      sv_push(shapes, all.items[j]);
    }
  }
  sv_free(&all);
  if (shapes->len == 0) {
    nyt_err("ny-test", "bench: no .nshape benches found");
    sv_free(shapes);
    return 0;
  }
  return 1;
}

typedef struct {
  const char * bin;
  const char *opt_level;
  const char *tier;
  const char *engine;
  const char *target;
  const char *compile_profile;
  int compare_llvm;
  int compare_gcc;
  int warmup;
  int runs;
  int timeout_sec;
  int fixture_workers;
} BenchExecutionConfig;

static int auto_bench_jobs(void) {
  int physical = 1, logical = 1;
  host_core_counts(&physical, &logical);
  int jobs = physical > 1 ? physical / 2 : 1;
  if (jobs < 1)
    jobs = 1;
  if (jobs > 32)
    jobs = 32;
  return jobs;
}

static void bench_execute_jobs(BenchJob *jobs, size_t job_count,
                               const BenchExecutionConfig *config,
                               BenchEnvironment *environment) {
  /*
   * Default to half of physical cores (up to 32) so full 110-fixture sweeps
   * complete well under a minute while leaving half the machine idle for low
   * measurement variance. Explicit --jobs 1 or NYTRIX_BENCH_JOBS=1 gives
   * strictly isolated single-worker measurements.
   */
  int worker_limit = job_count > 1 ? auto_bench_jobs() : 1;
  if (config->fixture_workers > 0) {
    worker_limit = config->fixture_workers > 96 ? 96 : config->fixture_workers;
  } else {
    const char *jobs_env = getenv("NYTRIX_BENCH_JOBS");
    if (jobs_env && *jobs_env) {
      char *end = NULL;
      long requested = strtol(jobs_env, &end, 10);
      if (end != jobs_env && *end == '\0' && requested > 0)
        worker_limit = requested > 96 ? 96 : (int)requested;
    }
  }
#if defined(_WIN32)
  worker_limit = 1;
#endif
  if (worker_limit > (int)job_count)
    worker_limit = (int)job_count;
  if (worker_limit < 1)
    worker_limit = 1;
  if (!getenv("NYTRIX_TEST_NO_RAM_GUARD")) {
    double available_gib = host_ram_available_gib();
    if (available_gib > 0.0) {
      int ram_workers =
          (int)((available_gib - NY_TEST_HOST_MEMORY_RESERVE_GIB) /
                NY_BENCH_WORKER_MEMORY_GIB);
      if (ram_workers < 1)
        ram_workers = 1;
      if (worker_limit > ram_workers) {
        printf("[bench] limiting fixture workers %d -> %d: %.1f GiB memory "
               "available at %.1f GiB/worker\n",
               worker_limit, ram_workers, available_gib,
               NY_BENCH_WORKER_MEMORY_GIB);
        worker_limit = ram_workers;
      }
    }
  }
  environment->route_workers = 1;
  environment->runtime_counters_enabled = bench_runtime_counters_requested();
  if (config->compile_profile && *config->compile_profile)
    ny_setenv("NYTRIX_OPT_PROFILE", config->compile_profile, 1);
  int actual_workers = 1;
  bench_defer_unstable_rows = 0;
  fflush(stdout);
#ifndef _WIN32
  typedef struct {
    pid_t pid;
    int worker_id;
    char output_path[PATH_MAX];
  } BenchChild;
  BenchChild *children = NULL;
  if (worker_limit > 1) {
    children =
        (BenchChild *)calloc((size_t)worker_limit - 1, sizeof(*children));
    if (!children)
      worker_limit = 1;
  }
  _Atomic size_t *next_job = NULL;
  if (worker_limit > 1) {
    void *mapped = mmap(NULL, sizeof(*next_job), PROT_READ | PROT_WRITE,
                        MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    if (mapped != MAP_FAILED) {
      next_job = (_Atomic size_t *)mapped;
      atomic_store(next_job, 0);
    }
  }
  /*
   * Prevent compiler thread oversubscription when running many fixture workers
   * concurrently: each benchmark fixture is small and benefits far more from
   * fixture-level parallelism than per-compiler thread pools.
   */
  bool throttle_compiler_threads = worker_limit >= 4;
  bool had_par_threads = getenv("NYTRIX_PARALLEL_THREADS") != NULL;
  bool had_fork_lower = getenv("NYTRIX_FORK_LOWER") != NULL;
  if (throttle_compiler_threads) {
    if (!had_par_threads)
      ny_setenv("NYTRIX_PARALLEL_THREADS", "1", 1);
    if (!had_fork_lower)
      ny_setenv("NYTRIX_FORK_LOWER", "0", 1);
  }
  unsigned char *done =
      (unsigned char *)calloc(job_count ? job_count : 1, sizeof(*done));
  int child_count = 0;
  bench_defer_unstable_rows =
      worker_limit > 1 && !test_env_truthy("NYTRIX_BENCH_SHOW_NOISY");
  for (int worker = 1; worker < worker_limit; worker++) {
    int fd = make_test_capture_tmp(children[child_count].output_path,
                                   sizeof(children[child_count].output_path),
                                   "bench-worker-results");
    if (fd < 0)
      continue;
    close(fd);
    pid_t child = fork();
    if (child == 0) {
      FILE *out = fopen(children[child_count].output_path, "wb");
      if (!out)
        _exit(1);
      int ok = next_job
                   ? bench_run_worker_jobs_steal(
                         jobs, job_count, next_job, config->bin,
                         config->opt_level, config->tier, config->engine,
                         config->target, config->compare_llvm,
                         config->compare_gcc, config->warmup, config->runs,
                         config->timeout_sec, out, NULL)
                   : bench_run_worker_jobs(
                         jobs, job_count, (size_t)worker, (size_t)worker_limit,
                         config->bin, config->opt_level, config->tier,
                         config->engine, config->target, config->compare_llvm,
                         config->compare_gcc, config->warmup, config->runs,
                         config->timeout_sec, out);
      if (fclose(out) != 0)
        ok = 0;
      _exit(ok ? 0 : 1);
    }
    if (child < 0) {
      remove(children[child_count].output_path);
      continue;
    }
    children[child_count].pid = child;
    children[child_count].worker_id = worker;
    child_count++;
  }
  actual_workers += child_count;
  if (next_job) {
    bench_run_worker_jobs_steal(
        jobs, job_count, next_job, config->bin, config->opt_level, config->tier,
        config->engine, config->target, config->compare_llvm,
        config->compare_gcc, config->warmup, config->runs, config->timeout_sec,
        NULL, done);
  } else {
    bench_run_worker_jobs(jobs, job_count, 0, (size_t)worker_limit, config->bin,
                          config->opt_level, config->tier, config->engine,
                          config->target, config->compare_llvm,
                          config->compare_gcc, config->warmup, config->runs,
                          config->timeout_sec, NULL);
    if (done) {
      for (size_t i = 0; i < job_count; i += (size_t)worker_limit)
        done[i] = 1;
    }
  }
  for (int c = 0; c < child_count; c++) {
    int status = 0;
    pid_t waited;
    do {
      waited = waitpid(children[c].pid, &status, 0);
    } while (waited < 0 && errno == EINTR);
    int loaded = 0;
    FILE *in = waited == children[c].pid && WIFEXITED(status) &&
                       WEXITSTATUS(status) == 0
                   ? fopen(children[c].output_path, "rb")
                   : NULL;
    if (in) {
      size_t index = 0;
      size_t seen = 0;
      loaded = 1;
      while (fread(&index, sizeof(index), 1, in) == 1) {
        bench_worker_result_t result;
        if (index >= job_count ||
            (!next_job && index % (size_t)worker_limit !=
                              (size_t)children[c].worker_id) ||
            fread(&result, sizeof(result), 1, in) != 1) {
          loaded = 0;
          break;
        }
        jobs[index].result = result;
        if (done)
          done[index] = 1;
        seen++;
      }
      if (!next_job) {
        size_t expected = 0;
        for (size_t i = (size_t)children[c].worker_id; i < job_count;
             i += (size_t)worker_limit)
          expected++;
        if (ferror(in) || seen != expected)
          loaded = 0;
      } else if (ferror(in)) {
        loaded = 0;
      }
      fclose(in);
    }
    remove(children[c].output_path);
    if (!loaded && !next_job)
      bench_run_worker_jobs(
          jobs, job_count, (size_t)children[c].worker_id, (size_t)worker_limit,
          config->bin, config->opt_level, config->tier, config->engine,
          config->target, config->compare_llvm, config->compare_gcc,
          config->warmup, config->runs, config->timeout_sec, NULL);
  }
  if (next_job) {
    if (done) {
      for (size_t i = 0; i < job_count; i++) {
        if (!done[i]) {
          jobs[i].result = bench_measure_shape(
              config->bin, jobs[i].shape, config->opt_level, config->tier,
              config->engine, config->target, config->compare_llvm,
              config->compare_gcc, config->warmup, config->runs,
              config->timeout_sec);
          done[i] = 1;
          bench_live_fixture_result(jobs[i].name, &jobs[i].result);
        }
      }
    }
    munmap((void *)next_job, sizeof(*next_job));
  } else {
    for (int worker = 1; worker < worker_limit; worker++) {
      int started = 0;
      for (int c = 0; c < child_count; c++)
        started |= children[c].worker_id == worker;
      if (!started)
        bench_run_worker_jobs(
            jobs, job_count, (size_t)worker, (size_t)worker_limit, config->bin,
            config->opt_level, config->tier, config->engine, config->target,
            config->compare_llvm, config->compare_gcc, config->warmup,
            config->runs, config->timeout_sec, NULL);
    }
  }
  if (throttle_compiler_threads) {
    if (!had_par_threads)
      ny_unsetenv("NYTRIX_PARALLEL_THREADS");
    if (!had_fork_lower)
      ny_unsetenv("NYTRIX_FORK_LOWER");
  }
  free(done);
  free(children);
#else
  bench_run_worker_jobs(jobs, job_count, 0, 1, config->bin, config->opt_level,
                        config->tier, config->engine, config->target,
                        config->compare_llvm, config->compare_gcc,
                        config->warmup, config->runs, config->timeout_sec,
                        NULL);
#endif
  bench_defer_unstable_rows = 0;
  environment->fixture_workers = actual_workers;
}

static int
run_benchmarks(const char *bin, const char *std_path, const char *std_bc,
               const char *pattern, const char *opt_level, const char *tier,
               const char *engine, const char *target, int runs, int warmup,
               int timeout_sec, int verbose, int show_ir, int show_asm,
               int show_passes, int profile, int compare_llvm, int compare_gcc,
               int correctness_only, const char *out_csv, const char *out_json,
               const char *out_md, const char *compile_profile, int budget_fail,
               int fixture_workers, StrVec *files, StrVec *patterns) {
  (void)budget_fail;
  (void)std_path;
  bench_core_bc_path = std_bc;
  if (correctness_only) {
    runs = 1;
    warmup = 0;
  }
  (void)pattern;

  const char *root = bench_dir_root();
  if (!root) {
    nyt_err("ny-test", "bench: no bench fixtures found (set NYTRIX_ROOT or run "
                       "from the repo)");
    return 2;
  }

  /*
   * Resolve and retain NYC before version probing or forking workers.
   * Every route uses this same executable even if a build replaces nyc.
   */
  if (!bench_nyc_snapshot[0]) {
    char source[PATH_MAX], default_nyc[PATH_MAX], error[256];
    if (snprintf(default_nyc, sizeof(default_nyc), "%s/build/release/nyc",
                 root) >= (int)sizeof(default_nyc))
      return 2;
    if (bench_find_named_compiler(source, sizeof(source), "NYTRIX_NYC",
                                  default_nyc)) {
      if (!nyt_compiler_snapshot(source, bench_nyc_snapshot,
                                 sizeof(bench_nyc_snapshot), error,
                                 sizeof(error))) {
        nyt_err("ny-test", "bench: %s", error);
        return 2;
      }
      bench_nyc_snapshot_owner = (long)getpid();
      if (atexit(bench_remove_compiler_snapshot) != 0) {
        bench_remove_compiler_snapshot();
        bench_nyc_snapshot[0] = 0;
        return 2;
      }
    }
  }
  BenchEnvironment bench_env;
  bench_collect_environment(root, bin, target, opt_level, tier, engine, runs,
                            warmup, compile_profile, &bench_env);
  bench_gcc_shown =
      compare_gcc && strcmp(bench_env.gcc_compiler, "unavailable") != 0;

  StrVec shapes = {0};
  if (!bench_collect_shapes(root, files, &shapes))
    return 2;
  StrVec all_shapes = {0};
  char full_bench_dir[PATH_MAX];
  if (snprintf(full_bench_dir, sizeof(full_bench_dir), "%s/etc/labs/tests/bench",
               root) >= (int)sizeof(full_bench_dir) ||
      !test_collect_native(full_bench_dir, &all_shapes, true)) {
    sv_free(&shapes);
    return 2;
  }
  const size_t full_bench_count = all_shapes.len;
  sv_free(&all_shapes);
  /*
   * Sort for deterministic output.
   */
  ny_read_sort_paths(shapes.items, shapes.len, path_lex_cmp);

  BenchJob *bench_jobs =
      (BenchJob *)calloc(shapes.len ? shapes.len : 1, sizeof(*bench_jobs));
  size_t bench_count = 0;
  for (size_t i = 0; i < shapes.len; i++) {
    const char *shape = shapes.items[i];
    const char *base = test_path_basename(shape);
    if (patterns && patterns->len > 0) {
      int matched = 0;
      for (size_t p = 0; p < patterns->len; p++)
        if (test_path_contains(shape, patterns->items[p]))
          matched = 1;
      if (!matched)
        continue;
    }
    BenchJob *job = &bench_jobs[bench_count++];
    job->shape = shape;
    snprintf(job->name, sizeof(job->name), "%s", base);
    size_t dot = strlen(job->name);
    while (dot > 0 && job->name[dot - 1] != '.')
      dot--;
    if (dot > 0)
      job->name[dot - 1] = '\0';
  }

  bench_isolate_dir[0] = '\0';
  if (test_env_truthy("NYTRIX_BENCH_ISOLATE") && bench_count > 1 && patterns &&
      patterns->len == 1) {
    /*
     * Prefer the candidate whose trailing path equals the pattern.
     */
    const char **cands = calloc(bench_count, sizeof(*cands));
    size_t pick = 0, exact = 0;
    if (cands) {
      for (size_t i = 0; i < bench_count; ++i) cands[i] = bench_jobs[i].shape;
      exact = bench_isolate_pick(cands, bench_count, patterns->items[0], &pick);
      free(cands);
    }
    if (exact == 1) {
      bench_jobs[0] = bench_jobs[pick];
      bench_count = 1;
    } else {
      nyt_err("ny-test", "--bench-isolate: pattern '%s' matches %zu fixtures; "
                         "qualify it with its group:", patterns->items[0], bench_count);
      for (size_t i = 0; i < bench_count; ++i) {
        char q[512];
        bench_qualified_name(bench_jobs[i].shape, q, sizeof(q));
        fprintf(stderr, "  --pattern %s\n", q);
      }
      free(bench_jobs);
      sv_free(&shapes);
      return 2;
    }
  }
  bench_focus_single = bench_focus && bench_count == 1;
  if (test_env_truthy("NYTRIX_BENCH_ISOLATE")) {
    if (bench_count != 1) {
      nyt_err("ny-test", "--bench-isolate requires exactly one fixture; use "
                         "--pattern GROUP/FIXTURE (selected %zu)", bench_count);
      free(bench_jobs);
      sv_free(&shapes);
      return 2;
    }
    const unsigned long long stamp = (unsigned long long)now_ms();
    char isolate_slug[256];
    bench_report_fixture_slug(bench_jobs[0].shape, isolate_slug, sizeof(isolate_slug));
    int n = snprintf(bench_isolate_dir, sizeof(bench_isolate_dir),
                     "%s/build/bench-reports/isolate/%s/%llu-%ld",
                     root, isolate_slug, stamp, (long)getpid());
    char manifest_path[PATH_MAX];
    if (n < 0 || n >= (int)sizeof(bench_isolate_dir) ||
        snprintf(manifest_path, sizeof(manifest_path), "%s/README.txt",
                 bench_isolate_dir) >= (int)sizeof(manifest_path) ||
        !shape_write_tree_file(manifest_path,
            "Native, LLVM and Clang linked disassembly and perf stat evidence.\n"
            "Perf counts cover the complete executable, including startup; "
            "benchmark table timings cover the fixture kernel.\n")) {
      nyt_err("ny-test", "cannot create isolated benchmark evidence directory");
      free(bench_jobs);
      sv_free(&shapes);
      return 2;
    }
    nyt_msg("EVIDENCE", NYT_CYAN, "%s", bench_isolate_dir);
  }

  BenchTable table = {0};
  int measured = 0;

  /*
   * Automatically audit only a single selected fixture. Suite runs are
   * timing-only unless --bench-show-asm is explicitly requested.
   */
  if (bench_count == 1 && !show_asm && !getenv("NYTRIX_BENCH_NO_ASM") &&
      !correctness_only)
    show_asm = 1;
  if (bench_count == 1) {
    char heading[512], qualified[256];
    bench_qualified_name(bench_jobs[0].shape, qualified, sizeof(qualified));
    snprintf(heading, sizeof(heading), "Nytrix Benchmark · %s", qualified);
    nyt_heading(heading);
    bench_print_header();
    fflush(stdout);
  } else {
    nyt_heading("Nytrix Benchmark Suite");
    {
      StrVec pats = {0};
      if (files)
        for (size_t i = 0; i < files->len; i++)
          if (!nyt_ends_with(files->items[i], ".nshape"))
            sv_push(&pats, files->items[i]);
      nyt_msg("DISCOVERY", NYT_CYAN, "%zu fixture%s available", shapes.len,
              shapes.len == 1 ? "" : "s");
      if (pats.len) {
        nyt_msg("FILTER", NYT_CYAN, "matching %zu pattern%s", pats.len,
                pats.len == 1 ? "" : "s");
        for (size_t i = 0; i < pats.len; i++)
          printf("    %s%s%s\n", nyt_clr(NYT_GRAY), pats.items[i],
                 nyt_clr(NYT_RESET));
      }
      sv_free(&pats);
    }
    nyt_kv("compiler", "%s", disp_path(bin));
    nyt_kv("execution", "opt %s · profile %s · tier %s",
           opt_level ? opt_level : "default",
           compile_profile ? compile_profile : "default",
           tier ? tier : "default");
    nyt_kv("backend", "%s · engine %s · cache %s", target ? target : "default",
           bench_engine_label(engine), bench_cache_state());
    nyt_kv("samples", "%d run%s + %d warm-up%s", runs, runs == 1 ? "" : "s",
           warmup, warmup == 1 ? "" : "s");
    nyt_kv("NYC", "C workload runtime · %s · build and warm-up excluded",
           bench_env.nyc_flags);
    if (bench_gcc_shown)
      nyt_kv("C compilers", "C: %s · GCC: %s · NYC: %s",
             bench_env.c_compiler_version, bench_env.gcc_compiler_version,
             bench_env.nyc_compiler_version);
    else
      nyt_kv("C compilers", "C: %s · NYC: %s (GCC %s, columns hidden)",
             bench_env.c_compiler_version, bench_env.nyc_compiler_version,
             compare_gcc ? "not found" : "comparison off");
    nyt_kv("legend",
           "%s = compile time (--bench-cache cold for uncached NYR/LLVM) · "
           "LOW = <100ns · ~ = timer fallback · — = unavailable",
           bench_gcc_shown ? "c:NYR/c:LLVM/c:GCC" : "c:NYR/c:LLVM");
    putchar('\n');
    bench_print_header();
    fflush(stdout);
  }
  const BenchExecutionConfig execution = {
      .bin = bin,
      .opt_level = opt_level,
      .tier = tier,
      .engine = engine,
      .target = target,
      .compile_profile = compile_profile,
      .compare_llvm = compare_llvm,
      .compare_gcc = compare_gcc,
      .warmup = warmup,
      .runs = runs,
      .timeout_sec = timeout_sec,
      .fixture_workers = fixture_workers,
  };
  bench_execute_jobs(bench_jobs, bench_count, &execution, &bench_env);
  if (bench_env.fixture_workers > 1 && !test_env_truthy("NYTRIX_BENCH_NO_SERIAL")) {
    for (size_t i = 0; i < bench_count; i++) {
      BenchJob *job = &bench_jobs[i];
      if (!bench_shape_serial(job->shape))
        continue;
      printf("[bench] serial re-run %s (high-bandwidth fixture)\n", job->name);
      fflush(stdout);
      BenchJob retry = *job;
      bench_run_worker_jobs(&retry, 1, 0, 1, bin, opt_level, tier, engine, target,
                            compare_llvm, compare_gcc, warmup, runs, timeout_sec,
                            NULL);
      bool same = retry.result.ny.checksum_seen == job->result.ny.checksum_seen &&
                  (!job->result.ny.checksum_seen ||
                   !strcmp(retry.result.ny.checksum, job->result.ny.checksum));
      if (bench_retry_result_valid(&retry.result) && same) {
        job->result = retry.result;
        job->serial_rerun = 1;
      } else {
        printf("[bench] serial re-run %s inconclusive; keeping the parallel samples\n",
               job->name);
      }
    }
  }
  if (bench_isolate_dir[0] && bench_count == 1) {
    const bench_worker_result_t *r = &bench_jobs[0].result;
    if (!r->ny.hw_counters_seen || !r->llvm.hw_counters_seen ||
        !r->c.hw_counters_seen) {
      nyt_err("ny-test", "isolated perf counters missing on one or more "
                         "routes; inspect %s/*-perf.log", bench_isolate_dir);
      bench_jobs[0].result.ny.failure_count++;
    }
  }
  /*
   * Workloads dominated by page faults can land far from their usual time in
   * one process. Confirm a ratio failure before reporting it: the same
   * isolated re-run adjudicates both the LLVM and the explicit C budget.
   */
  for (size_t i = 0; i < bench_count; i++) {
    BenchJob *job = &bench_jobs[i];
    double llvm_budget = bench_shape_budget(job->shape, "max_native_llvm_ratio");
    double llvm_limit =
        llvm_budget > 0.0 ? llvm_budget : BENCH_MAX_NATIVE_LLVM_RATIO;
    double c_budget = bench_shape_budget(job->shape, "max_native_c_ratio");
    double ny = job->result.ny.median;
    double llvm = job->result.llvm.median;
    double c = job->result.c.median;
    double llvm_ratio = llvm > 0.0 ? ny / llvm : 0.0;
    double c_ratio = c > 0.0 ? ny / c : 0.0;
    int llvm_over = llvm > 0.0 && ny > 0.0 && llvm_ratio > llvm_limit &&
                    bench_ratio_signal(ny) && bench_ratio_signal(llvm);
    int c_over = c_budget > 0.0 && c > 0.0 && ny > 0.0 && c_ratio > c_budget &&
                 bench_ratio_signal(ny) && bench_ratio_signal(c) &&
                 bench_live_pair_comparable(&job->result.ny, &job->result.c);
    if (!llvm_over && !c_over)
      continue;
    /*
     * Only ratios the report can actually carry are worth a second run: a
     * sub-500ns route is clock-quantised, so its multiple says nothing and the
     * row shows the ratio as unavailable instead.
     */
    if (llvm_over)
      printf("[bench] confirming %s: NYR/LLVM %.2fx exceeds %.2fx\n", job->name,
             llvm_ratio, llvm_limit);
    if (c_over)
      printf("[bench] confirming %s: NYR/C %.2fx exceeds budget %.2fx\n",
             job->name, c_ratio, c_budget);
    fflush(stdout);
    BenchJob retry = *job;
    bench_run_worker_jobs(&retry, 1, 0, 1, bin, opt_level, tier, engine, target,
                          compare_llvm, compare_gcc, warmup, runs, timeout_sec,
                          NULL);
    double retry_ny = retry.result.ny.median;
    double retry_llvm = retry.result.llvm.median;
    double retry_c = retry.result.c.median;
    int confirmation_valid = bench_retry_result_valid(&retry.result) &&
        bench_live_pair_comparable(&job->result.ny, &job->result.llvm) &&
        bench_live_pair_comparable(&retry.result.ny, &retry.result.llvm) &&
        strcmp(job->result.ny.checksum, retry.result.ny.checksum) == 0 &&
        strcmp(job->result.llvm.checksum, retry.result.llvm.checksum) == 0;
    if (llvm_over && retry_ny > 0.0 && retry_llvm > 0.0) {
      double retry_ratio = retry_ny / retry_llvm;
      printf("[bench] isolated confirmation %s: NYR/LLVM %.2fx (initial %.2fx)%s\n",
             job->name, retry_ratio, llvm_ratio,
             confirmation_valid && retry_ratio <= llvm_limit
                 ? "; stable, within budget"
                 : confirmation_valid ? "; stable, still over budget"
                                      : "; inconclusive");
      if (confirmation_valid) {
        job->native_llvm_confirmation_seen = 1;
        job->native_llvm_confirmation_ratio = retry_ratio;
        job->native_llvm_confirmation_passed = retry_ratio <= llvm_limit;
      }
    }
    int c_valid = 0;
    if (c_over && retry_ny > 0.0 && retry_c > 0.0) {
      double retry_ratio = retry_ny / retry_c;
      c_valid = confirmation_valid &&
                strcmp(job->result.c.checksum, retry.result.c.checksum) == 0;
      printf("[bench] isolated confirmation %s: NYR/C %.2fx (initial %.2fx)%s\n",
             job->name, retry_ratio, c_ratio,
             c_valid && retry_ratio <= c_budget
                 ? "; stable, within budget"
                 : c_valid ? "; stable, still over budget" : "; inconclusive");
      if (c_valid) {
        job->native_c_confirmation_seen = 1;
        job->native_c_confirmation_ratio = retry_ratio;
        job->native_c_confirmation_passed = retry_ratio <= c_budget;
      }
    }
    /*
     * Overwrite stale parallel medians with the isolated serial result when
     * confirmation passes so Hotspots, Geomeans, Per-class gates, and
     * Startup-floor tables reflect the confirmed serial timings.
     */
    int replace_llvm = llvm_over && confirmation_valid &&
                       job->native_llvm_confirmation_passed &&
                       (!c_over || c_valid);
    int replace_c = c_over && c_valid && job->native_c_confirmation_passed;
    if ((replace_llvm || replace_c) && !retry.result.ny.unstable &&
        !retry.result.llvm.unstable) {
      job->result = retry.result;
      job->serial_rerun = 1;
    }
  }
  /*
   * Under multi-worker execution, a transient OS preemption can leave one
   * route's samples conflicting (NOISY). Confirm any unstable fixture once in
   * isolation before publishing it as NOISY.
   */
  if (bench_env.fixture_workers > 1) {
    for (size_t i = 0; i < bench_count; i++) {
      BenchJob *job = &bench_jobs[i];
      int unstable_before =
          (job->result.ny.unstable != 0) + (job->result.llvm.unstable != 0) +
          (job->result.c.unstable != 0) + (job->result.gcc.unstable != 0) +
          (job->result.nyc.unstable != 0);
      if (!unstable_before)
        continue;
      printf("[bench] confirming %s: noisy under %d parallel workers\n",
             job->name, bench_env.fixture_workers);
      fflush(stdout);
      BenchJob retry = *job;
      bench_run_worker_jobs(&retry, 1, 0, 1, bin, opt_level, tier, engine,
                            target, compare_llvm, compare_gcc, warmup, runs,
                            timeout_sec, NULL);
      int unstable_after =
          (retry.result.ny.unstable != 0) + (retry.result.llvm.unstable != 0) +
          (retry.result.c.unstable != 0) + (retry.result.gcc.unstable != 0) +
          (retry.result.nyc.unstable != 0);
      int failures_after = retry.result.ny.failure_count +
                           retry.result.llvm.failure_count +
                           retry.result.c.failure_count +
                           retry.result.gcc.failure_count +
                           retry.result.nyc.failure_count;
      if (!failures_after && unstable_after < unstable_before)
        job->result = retry.result;
      /*
       * Still conflicting alone: one more isolated attempt before NOISY.
       */
      if (!failures_after && unstable_after > 0) {
        BenchJob again = *job;
        bench_run_worker_jobs(&again, 1, 0, 1, bin, opt_level, tier, engine,
                              target, compare_llvm, compare_gcc, warmup, runs,
                              timeout_sec, NULL);
        int unstable_again =
            (again.result.ny.unstable != 0) + (again.result.llvm.unstable != 0) +
            (again.result.c.unstable != 0) + (again.result.gcc.unstable != 0) +
            (again.result.nyc.unstable != 0);
        int failures_again = again.result.ny.failure_count +
                             again.result.llvm.failure_count +
                             again.result.c.failure_count +
                             again.result.gcc.failure_count +
                             again.result.nyc.failure_count;
        int best_unstable =
            unstable_after < unstable_before ? unstable_after : unstable_before;
        if (!failures_again && unstable_again < best_unstable)
          job->result = again.result;
      }
    }
  }
  /*
   * Parallel fixture workers contend for shared memory bandwidth, and the
   * biggest working sets inflate together but not equally. A ranked gap
   * whose medians carry double-digit noise is re-measured once with one
   * worker; if the isolated pair lands under the focus threshold, the
   * confirmation marks the original gap as measurement noise. Real gaps
   * keep their original medians and stay ranked.
   */
  if (bench_env.fixture_workers > 1) {
    double gap_factor = 1.0 + bench_focus_pct / 100.0;
    for (size_t i = 0; i < bench_count; i++) {
      BenchJob *job = &bench_jobs[i];
      bench_worker_result_t *res = &job->result;
      double ny = res->ny.median;
      if (job->native_llvm_confirmation_seen ||
          job->native_c_confirmation_seen || ny <= 0.0 ||
          res->ny.unstable || !bench_ratio_signal(ny))
        continue;
      /*
       * Only LLVM and C reference pairs have confirmation channels; other
       * routes keep the parallel medians unadjudicated.
       */
      double best = 0.0;
      int best_is_llvm = 0;
      if (res->llvm.median > 0.0 && !res->llvm.unstable &&
          bench_live_pair_comparable(&res->ny, &res->llvm)) {
        best = res->llvm.median;
        best_is_llvm = 1;
      }
      if (res->c.median > 0.0 && !res->c.unstable &&
          bench_live_pair_comparable(&res->ny, &res->c) &&
          (best == 0.0 || res->c.median < best)) {
        best = res->c.median;
        best_is_llvm = 0;
      }
      if (best <= 0.0 || !bench_ratio_signal(best))
        continue;
      const bench_stats_t *bstats = best_is_llvm ? &res->llvm : &res->c;
      double lost = ny - best;
      double noise_ms =
          2.0 * (ny * res->ny.noise_pct + best * bstats->noise_pct) / 100.0;
      bool noise_clear = isfinite(noise_ms) && lost > noise_ms;
      if (!noise_clear || ny / best < gap_factor ||
          (res->ny.noise_pct <= 5.0 && bstats->noise_pct <= 5.0))
        continue;
      printf("[bench] re-measuring %s serially: noisy %.2fx gap (noise %.1f%%/%.1f%%)\n",
             job->name, ny / best, res->ny.noise_pct, bstats->noise_pct);
      fflush(stdout);
      BenchJob retry = *job;
      bench_run_worker_jobs(&retry, 1, 0, 1, bin, opt_level, tier, engine,
                            target, compare_llvm, compare_gcc, warmup, runs,
                            timeout_sec, NULL);
      double retry_ny = retry.result.ny.median;
      double retry_best =
          best_is_llvm ? retry.result.llvm.median : retry.result.c.median;
      if (retry_ny <= 0.0 || retry_best <= 0.0 ||
          !bench_retry_result_valid(&retry.result))
        continue;
      double retry_ratio = retry_ny / retry_best;
      int valid = bench_live_pair_comparable(&retry.result.ny,
                                             best_is_llvm ? &retry.result.llvm
                                                          : &retry.result.c) &&
          strcmp(job->result.ny.checksum, retry.result.ny.checksum) == 0;
      printf("[bench] isolated gap check %s: %.2fx (initial %.2fx)%s\n",
             job->name, retry_ratio, ny / best,
             valid && retry_ratio < gap_factor
                 ? "; gap was parallel noise"
                 : valid ? "; gap confirmed" : "; inconclusive");
      if (valid && retry_ratio < gap_factor) {
        if (best_is_llvm) {
          job->native_llvm_confirmation_seen = 1;
          job->native_llvm_confirmation_ratio = retry_ratio;
          job->native_llvm_confirmation_passed = 1;
        } else {
          job->native_c_confirmation_seen = 1;
          job->native_c_confirmation_ratio = retry_ratio;
          job->native_c_confirmation_passed = 1;
        }
        if (!retry.result.ny.unstable &&
            !(best_is_llvm ? retry.result.llvm.unstable
                           : retry.result.c.unstable)) {
          job->result = retry.result;
          job->serial_rerun = 1;
        }
      } else if (valid) {
        /*
         * The isolated re-run still shows a real gap, so the parallel
         * medians were skewed. Publish the isolated medians: they are the
         * trustworthy measurement, and the ranked loss should say what a
         * serial machine actually loses.
         */
        job->result = retry.result;
        job->serial_rerun = 1;
      }
    }
  }
  /*
   * Under multi-worker execution, a small C>=1ms class (such as `concurrency`,
   * which has a single fixture) can miss its geomean gate from one host
   * preemption. Re-measure its worst C>=1ms fixture in isolation once before
   * failing the gate.
   */
  if (compare_llvm && bench_env.fixture_workers > 1) {
    const size_t budget_count =
        sizeof(bench_geomean_budgets) / sizeof(bench_geomean_budgets[0]);
    for (size_t b = 0; b < budget_count; ++b) {
      const BenchGeomeanBudget *budget = &bench_geomean_budgets[b];
      if (strcmp(budget->name, "overall") == 0)
        continue;
      double log_sum = 0.0;
      size_t count = 0;
      size_t worst_idx = SIZE_MAX;
      double worst_ratio = 0.0;
      for (size_t i = 0; i < bench_count; ++i) {
        BenchJob *job = &bench_jobs[i];
        if (!job->shape)
          continue;
        BenchRow tmp = {0};
        snprintf(tmp.path, sizeof(tmp.path), "%s", job->shape);
        char cls[32];
        if (strcmp(bench_row_class(&tmp, cls, sizeof(cls)), budget->name) != 0)
          continue;
        double ny = job->result.ny.median, llvm = job->result.llvm.median,
               c_ms = job->result.c.median;
        if (c_ms < 1.0 || ny <= 0.0 || llvm <= 0.0 ||
            !bench_ratio_signal(ny) || !bench_ratio_signal(llvm))
          continue;
        double ratio = bench_native_llvm_gate_ratio(
            ny / llvm, job->native_llvm_confirmation_seen,
            job->native_llvm_confirmation_ratio,
            job->native_llvm_confirmation_passed);
        log_sum += log(ratio);
        ++count;
        if (ratio > worst_ratio) {
          worst_ratio = ratio;
          worst_idx = i;
        }
      }
      if (count > 0 && exp(log_sum / (double)count) > budget->native_llvm_max &&
          worst_idx < bench_count) {
        BenchJob *job = &bench_jobs[worst_idx];
        printf("[bench] confirming %s (%s gate %.2fx > %.2fx)\n", job->name,
               budget->name, exp(log_sum / (double)count),
               budget->native_llvm_max);
        fflush(stdout);
        BenchJob retry = *job;
        bench_run_worker_jobs(&retry, 1, 0, 1, bin, opt_level, tier, engine,
                              target, compare_llvm, compare_gcc, warmup, runs,
                              timeout_sec, NULL);
        double retry_ny = retry.result.ny.median;
        double retry_llvm = retry.result.llvm.median;
        if (retry_ny > 0.0 && retry_llvm > 0.0) {
          double retry_ratio = retry_ny / retry_llvm;
          int confirmation_valid = bench_retry_result_valid(&retry.result) &&
              bench_live_pair_comparable(&job->result.ny, &job->result.llvm) &&
              bench_live_pair_comparable(&retry.result.ny, &retry.result.llvm) &&
              strcmp(job->result.ny.checksum, retry.result.ny.checksum) == 0 &&
              strcmp(job->result.llvm.checksum, retry.result.llvm.checksum) == 0;
          printf("[bench] isolated confirmation %s: %.2fx (initial %.2fx)%s\n",
                 job->name, retry_ratio, worst_ratio,
                 confirmation_valid ? "; valid for class gate" : "; inconclusive");
          if (confirmation_valid) {
            double fixture_budget = bench_shape_budget(
                job->shape, "max_native_llvm_ratio");
            double fixture_limit = fixture_budget > 0.0
                                       ? fixture_budget
                                       : BENCH_MAX_NATIVE_LLVM_RATIO;
            job->native_llvm_confirmation_seen = 1;
            job->native_llvm_confirmation_ratio = retry_ratio;
            job->native_llvm_confirmation_passed = retry_ratio <= fixture_limit;
            if (job->native_llvm_confirmation_passed &&
                !retry.result.ny.unstable && !retry.result.llvm.unstable) {
              job->result = retry.result;
              job->serial_rerun = 1;
            }
          }
        }
      }
    }
  }
  for (size_t i = 0; i < bench_count; i++) {
    BenchJob *job = &bench_jobs[i];
    bench_record_result(&table, &measured, verbose, compare_llvm,
                        engine, target, compile_profile, warmup, runs,
                        timeout_sec, job->shape, job->name, &job->result, 1,
                        job->native_llvm_confirmation_seen,
                        job->native_llvm_confirmation_ratio,
                        job->native_llvm_confirmation_passed,
                        job->native_c_confirmation_seen,
                        job->native_c_confirmation_ratio,
                        job->native_c_confirmation_passed);
    if (job->serial_rerun && table.len > 0)
      table.items[table.len - 1].serial_rerun = 1;
  }
  {
    int gcc_heading_printed = 0;
    for (size_t i = 0; i < table.len; i++) {
      const BenchRow *row = &table.items[i];
      if (row->gcc_note[0]) {
        if (!gcc_heading_printed) {
          printf("\nGCC diagnostics:\n");
          gcc_heading_printed = 1;
        }
        printf("  %s · %s\n", row->name, row->gcc_note);
      }
    }
    int nyc_heading_printed = 0;
    for (size_t i = 0; i < table.len; i++) {
      const BenchRow *row = &table.items[i];
      if (row->nyc_note[0]) {
        if (!nyc_heading_printed) {
          printf("\nNYC diagnostics:\n");
          nyc_heading_printed = 1;
        }
        printf("  %s · %s\n", row->name, row->nyc_note);
      }
    }
  }
  int failed = measured == 0;
  int unstable = 0;
  int budget_gate_failed = 0;
  for (size_t i = 0; i < table.len; i++) {
    const BenchRow *r = &table.items[i];
    if (!r->checksum_ok || r->ny_failures || r->llvm_failures ||
        r->c_failures || r->gcc_failures || r->nyc_failures)
      failed = 1;
    if (r->budget_failed) {
      if (budget_fail) {
        failed = 1;
        budget_gate_failed = 1;
      }
      printf("%sbudget miss%s: %s%s\n", nyt_clr(NYT_YELLOW),
             budget_fail ? "" : " (not fatal without --budget-fail)", r->name,
             nyt_clr(NYT_RESET));
    }
    if (!correctness_only && runs >= 5 && bench_row_unstable(r)) {
      unstable = 1;
      failed = 1;
    }
  }
  if (bench_focus) {
    size_t focus_shown = 0;
    for (size_t i = 0; i < table.len; i++)
      if (bench_focus_row_visible(&table.items[i]))
        focus_shown++;
    if (bench_focus_single)
      nyt_msg("FOCUS", NYT_CYAN,
              "explicitly targeted fixture shown · focus threshold not "
              "applied to a single selection");
    else
      nyt_msg("FOCUS", NYT_CYAN,
              "%zu of %zu shown · NYR at least %.0f%% slower than the fastest "
              "reference; %zu hidden but still measured, counted and gated",
              focus_shown, table.len, bench_focus_pct,
              table.len - focus_shown);
  }
  int geomean_failed = 0;
  int geomean_enforced = 0;
  int bench_evidence = 0;
  {
    const char *v = getenv("NYTRIX_BENCH_EVIDENCE");
    bench_evidence = v && *v && strcmp(v, "0") != 0 && strcmp(v, "false") != 0;
  }
  if (table.len > 1) {
    bench_print_hw_counters(&table);
    bench_print_compile_summary(&table, &bench_env);
    bench_print_hotspots(&table);
    bool enforce_geomean_budgets = runs >= 3 && table.len >= 60;
    geomean_enforced = enforce_geomean_budgets;
    geomean_failed = bench_print_geomean(&table, enforce_geomean_budgets);
    if (geomean_failed && !bench_evidence)
      failed = 1;
    bench_print_floor_adjusted_geomean(&table);
  } else if (table.len == 1) {
    const int focus_visible = bench_focus_row_visible(&table.items[0]);
    bench_print_hw_counters(&table);
    if (focus_visible) {
      bench_print_singular_stats(&table.items[0], &bench_env);
    }
  }
  /*
   * Diagnostics are deliberately outside the measured benchmark loop.
   */
  if (show_ir || show_asm || show_passes || profile) {
    for (size_t i = 0; i < table.len; ++i) {
      const BenchRow *r = &table.items[i];
      int visible = bench_focus_row_visible(r);
      if (visible || show_asm)
        bench_diag(r->path, visible && show_ir, show_asm,
                   visible && show_passes, visible && profile,
                   compare_llvm, bin, opt_level, tier, engine, target, NULL);
    }
  }
  if (out_csv) {
    FILE *f = fopen(out_csv, "w");
    if (f) {
      bench_write_csv(f, &table, &bench_env);
      fclose(f);
    }
  }
  if (out_json) {
    FILE *f = fopen(out_json, "w");
    if (f) {
      bench_write_json(f, &table, &bench_env);
      fclose(f);
    }
  }
  if (bench_isolate_dir[0]) {
    char summary_path[PATH_MAX];
    if (snprintf(summary_path, sizeof(summary_path), "%s/summary.json",
                 bench_isolate_dir) < (int)sizeof(summary_path)) {
      FILE *f = fopen(summary_path, "w");
      if (f) {
        bench_write_json(f, &table, &bench_env);
        fclose(f);
      } else {
        nyt_warn("ny-test", "could not save isolated benchmark summary: %s",
                 summary_path);
      }
    }
  }
  if (out_md && bench_compact_report) {
    if (!bench_write_report(out_md, &table, &bench_env, bin,
                                          out_json, failed != 0,
                                          geomean_failed ? 1 : geomean_enforced ? 0 : -1,
                                          timeout_sec)) {
      nyt_err("ny-test", "could not write benchmark report: %s", out_md);
      failed = 1;
    }
  } else if (out_md) {
    FILE *f = fopen(out_md, "w");
    if (f) {
      bench_write_md(f, &table, &bench_env);
      fclose(f);
    }
  }
  if (!correctness_only && bench_count == full_bench_count &&
      table.len == full_bench_count &&
      !bench_update_measurements(root, &table, &bench_env, out_json))
    fprintf(stderr,
            "measurements: full-suite result block was not updated; see the "
            "diagnostic above\n");
  bench_rows_free(&table);
  sv_free(&shapes);
  /*
   * The table is stdout while the final verdict is stderr.  Flush the table
   * before reporting a failure so redirected and CI logs keep their natural
   * order instead of splicing the verdict into a benchmark row.
   */
  fflush(stdout);
  if (unstable)
    nyt_err("ny-test", "bench: unstable repeated measurement exceeded the "
                       "configured noise threshold");
  else if (geomean_failed)
    nyt_err("ny-test",
            bench_evidence
                ? "bench: performance gates failed (evidence collected; "
                  "results saved)"
                : "bench: one or more performance gates failed; "
                  "see the per-class results and any component errors");
  else if (budget_gate_failed)
    nyt_err("ny-test", "bench: one or more fixture budgets failed; "
                       "see the reported budget misses and component errors");
  else if (failed)
    nyt_err("ny-test",
            "bench: one or more components failed or checksums disagreed");
  return failed ? 1 : 0;
}
