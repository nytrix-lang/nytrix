/*
 * C formatting and AST analysis profiles owned by the native formatter.
 */
#include "database.c"
static const char fmt_c_style[] =
    "--style={BasedOnStyle: LLVM, Language: Cpp, IndentWidth: 2, TabWidth: 2, UseTab: Never, "
    "ColumnLimit: 100, BreakBeforeBraces: Attach, DerivePointerAlignment: false, PointerAlignment: "
    "Right, AllowShortBlocksOnASingleLine: Empty, AllowShortFunctionsOnASingleLine: All, "
    "AllowShortIfStatementsOnASingleLine: Never, AllowShortLoopsOnASingleLine: false, "
    "AlignAfterOpenBracket: Align, AlignOperands: Align, AlignConsecutiveMacros: Consecutive, "
    "BinPackArguments: true, BinPackParameters: true, SortIncludes: Never, SortUsingDeclarations: "
    "false, SpaceAfterCStyleCast: false, SpacesInParentheses: false, IndentPPDirectives: None, "
    "IncludeBlocks: Preserve}";
static const char fmt_c_tidy_config[] =
    "--config={Checks: "
    "'-*,bugprone-*,clang-analyzer-*,cert-*,performance-*,misc-unused-*,-bugprone-easily-swappable-"
    "parameters,-bugprone-narrowing-conversions,-bugprone-reserved-identifier,-bugprone-suspicious-"
    "include,-cert-err58-cpp,-performance-no-int-to-ptr,-bugprone-signed-bitwise,-cert-err33-c,-"
    "bugprone-signal-handler,-cert-sig30-c,-cert-msc54-cpp,-clang-analyzer-security.insecureAPI."
    "DeprecatedOrUnsafeBufferHandling', WarningsAsErrors: '*', HeaderFilterRegex: "
    "'(^|/)(src|include)/', FormatStyle: none, SystemHeaders: false}";

#ifndef _WIN32
#include <sys/wait.h>
#include <unistd.h>
#endif

static bool fmt_c_analysis_serial(void) {
  const char *serial = getenv("NYTRIX_C_ANALYSIS_SERIAL");
  return serial && strcmp(serial, "1") == 0;
}

static int fmt_c_backend(int backend, const char *build, const char *database,
                         const StrVec *files) {
  if (backend == 0) {
    char project[PATH_MAX + 16];
    snprintf(project, sizeof(project), "--project=%s", database);
    const char *args[] = {"cppcheck",
                          project,
                          "--enable=warning,performance,portability",
                          "--error-exitcode=1",
                          "--inline-suppr",
                          "--suppress=missingIncludeSystem",
                          "--quiet",
                          fmt_c_analysis_serial() ? "-j1" : "-j4",
                          NULL};
    return ny_exec_spawn(args) != 0;
  }
  if (backend == 1)
    return fmt_gcc_database(database, files);
  int rc = 0;
  size_t units = 0;
  for (size_t i = 0; i < files->len; ++i) {
    size_t len = strlen(files->items[i]);
    if (len < 2 || strcmp(files->items[i] + len - 2, ".c") != 0)
      continue;
    ++units;
    const char *args[] = {"clang-tidy",
                          "-p",
                          build,
                          fmt_c_tidy_config,
                          "--extra-arg=-Wformat=2",
                          "--extra-arg=-Wshadow",
                          "--extra-arg=-Wnull-dereference",
                          "--extra-arg=-Wstrict-prototypes",
                          "--quiet",
                          files->items[i],
                          NULL};
    if (ny_exec_spawn(args) != 0)
      rc = 1;
  }
  if (!units) {
    nyt_err("ny-fmt", "C analysis requires at least one C translation unit");
    return 2;
  }
  return rc;
}

static int fmt_c_analyze(const FmtOpts *opts, const char *build, const char *database,
                         const StrVec *files) {
  if (!opts->c_lint)
    return fmt_c_backend(2, build, database, files);
  int rc = 0;
#ifndef _WIN32
  if (fmt_c_analysis_serial()) {
    for (int i = 0; i < 3; ++i)
      if (fmt_c_backend(i, build, database, files) != 0)
        rc = 1;
    return rc;
  }
  pid_t children[3] = {0};
  for (int i = 0; i < 3; ++i) {
    children[i] = fork();
    if (children[i] == 0)
      _exit(fmt_c_backend(i, build, database, files));
    if (children[i] < 0) {
      nyt_err("ny-fmt", "could not start C analyzer worker: %s", strerror(errno));
      rc = 1;
    }
  }
  for (int i = 0; i < 3; ++i) {
    if (children[i] <= 0)
      continue;
    int status;
    pid_t waited;
    do {
      waited = waitpid(children[i], &status, 0);
    } while (waited < 0 && errno == EINTR);
    if (waited < 0 || !WIFEXITED(status) || WEXITSTATUS(status) != 0)
      rc = 1;
  }
#else
  for (int i = 0; i < 3; ++i)
    if (fmt_c_backend(i, build, database, files) != 0)
      rc = 1;
#endif
  return rc;
}

static int fmt_run_c_tools(const FmtOpts *opts) {
  StrVec files = {0};
  const char *defaults[] = {"src"};
  const char *const *roots = opts->paths.len ? (const char *const *)opts->paths.items : defaults;
  size_t count = opts->paths.len ? opts->paths.len : 1;
  if (!fmt_collect_via_library(roots, count, "c", &files)) {
    nyt_err("ny-fmt", "C/H source collection failed");
    sv_free(&files);
    return 1;
  }
  if (!files.len) {
    nyt_err("ny-fmt", "no C/H files matched the selection");
    sv_free(&files);
    return 2;
  }
  int rc = 0;
  if (opts->c_check || opts->c_format) {
    /*
     * Bound argv length on hosts with small process argument limits.
     */
    for (size_t start = 0; start < files.len; start += 32) {
      const char *args[38];
      size_t n = 0;
      args[n++] = "clang-format";
      args[n++] = fmt_c_style;
      if (opts->c_check) {
        args[n++] = "--dry-run";
        args[n++] = "--Werror";
      } else {
        args[n++] = "-i";
      }
      args[n++] = "--";
      for (size_t i = start; i < files.len && i < start + 32; ++i)
        args[n++] = files.items[i];
      args[n] = NULL;
      int status = ny_exec_spawn(args);
      if (status != 0)
        rc = 1;
    }
  }
  if (opts->c_tidy || opts->c_lint) {
    const char *build = opts->c_build_dir ? opts->c_build_dir : "build/release";
    char database[PATH_MAX];
    int len = snprintf(database, sizeof(database), "%s/compile_commands.json", build);
    struct stat st;
    if (len < 0 || (size_t)len >= sizeof(database) || stat(database, &st) != 0) {
      nyt_err("ny-fmt",
              "compile_commands.json missing in %s; configure with "
              "CMAKE_EXPORT_COMPILE_COMMANDS=ON",
              build);
      sv_free(&files);
      return 2;
    }
    if (fmt_c_analyze(opts, build, database, &files) != 0)
      rc = 1;
  }
  sv_free(&files);
  return rc;
}
