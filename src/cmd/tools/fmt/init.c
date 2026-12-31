/*
 * ny-fmt entry point: CLI dispatch for the formatter, source converter
 * (c2ny/py2ny), and code extraction tools bundled under `ny fmt`.
 */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#if defined(__linux__) && !defined(_DEFAULT_SOURCE)
#define _DEFAULT_SOURCE 1
#endif

#include "base/args.h"
#include "base/compat.h"
#include "base/repo.h"
#include "base/subprocess.h"
#include "base/ui.h"
#include "base/util.h"
#include "fmt.h"
#include "cmd/tools/read.h"
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <sys/stat.h>
#ifdef _WIN32
#include "base/dirent.h"
#else
#include <dirent.h>
#endif
#ifdef _WIN32
#include <process.h>
#include <windows.h>
#endif

static int fmt_collect_via_library(const char *const *roots, size_t root_count,
                                   const char *mode, StrVec *out);
#include "core.c"
#include "converters/c/tools.c"

/*
 * Deterministic Nytrix formatter property smoke tests.  The formatter is used
 * on partially typed editor buffers as well as complete source files, so its
 * strongest always-on contract is: formatting must not crash, a second format
 * must be a no-op, and comments / multiline string contents must survive.
 *
 * This is intentionally generated from a fixed PRNG seed rather than depending
 * on a fuzzing framework: `ny fmt --selftest` remains reproducible on every
 * platform while still exercising hundreds of whitespace/layout variants.
 */
static uint32_t ny_fmt_selftest_rand(uint32_t *state) {
  uint32_t x = *state ? *state : UINT32_C(0x9e3779b9);
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  *state = x;
  return x;
}

static void ny_fmt_selftest_ws(char *out, size_t cap, uint32_t *state) {
  if (!out || cap == 0)
    return;
  size_t n = (size_t)(ny_fmt_selftest_rand(state) % 5u);
  if (n + 1 > cap)
    n = cap - 1;
  for (size_t i = 0; i < n; ++i)
    out[i] = (ny_fmt_selftest_rand(state) & 1u) ? ' ' : '\t';
  out[n] = '\0';
}

static int ny_fmt_ny_selftest(void) {
  const char *protected_text =
      "fn f() {\r\n\tprint(\"a\tb\")\r\n\t; ignored \"\"\"\r\n"
      "\tprint(\"\"\"a\t\r\n\n  } ;{\n\tb\"\"\")\r\n"
      "\t;{a\t\r\n\n  } \"\"\"\n\tb};\r\n}\r\n";
  char *first = format_ny_text(protected_text);
  char *second = first ? format_ny_text(first) : NULL;
  int preserved = first && second && !strcmp(first, second) &&
                  strstr(first, "\"a\tb\"") &&
                  strstr(first, "\"\"\"a\t\r\n\n  } ;{\n\tb\"\"\"") &&
                  strstr(first, "\n   ;{a\t\r\n\n  } \"\"\"\n\tb};");
  free(first);
  free(second);
  if (!preserved) {
    fprintf(stderr, "ny-fmt protected text changed\n");
    return 1;
  }

  static const char *const comptime_aliases =
      "use core\n"
      "def legacy = comptime { 2^5 }\n"
      "def scoped = #comptime { return legacy + 1 }\n"
      "def concise = #run 2^5\n"
      "#template make_axis(axis) {\n"
      "  fn generated_axis_${axis}() { return axis }\n"
      "}\n"
      "for axis in #run [\"x\", \"y\"] {\n"
      "  #insert make_axis(axis)\n"
      "}\n";
  static const char *const malformed[] = {
      "def broken = {\n",
      "if true {\n  print(1)\n",
      "def x = \"unterminated\n",
      "def x = \"\"\"unterminated multiline\n",
      ";; comment-only editor buffer\n}\n}\n",
      "[1, 2, 3\n",
      "def f(x) = {\n  if x { return (x + 1\n}\n",
  };
  char *alias_once = format_ny_text(comptime_aliases);
  char *alias_twice = alias_once ? format_ny_text(alias_once) : NULL;
  if (!alias_once || !alias_twice || strcmp(alias_once, alias_twice) != 0 ||
      !strstr(alias_once, "comptime") || !strstr(alias_once, "#comptime") ||
      !strstr(alias_once, "#run") || !strstr(alias_once, "#insert")) {
    fprintf(stderr, "ny-fmt Nytrix selftest: comptime alias "
                    "formatting/idempotence failed\n");
    free(alias_once);
    free(alias_twice);
    return 1;
  }
  free(alias_once);
  free(alias_twice);
  uint32_t state = UINT32_C(0x4e595452); /* 'NYTR' */
  for (size_t i = 0; i < 256; ++i) {
    char a[16], b[16], c[16], d[16], e[16], f[16];
    ny_fmt_selftest_ws(a, sizeof(a), &state);
    ny_fmt_selftest_ws(b, sizeof(b), &state);
    ny_fmt_selftest_ws(c, sizeof(c), &state);
    ny_fmt_selftest_ws(d, sizeof(d), &state);
    ny_fmt_selftest_ws(e, sizeof(e), &state);
    ny_fmt_selftest_ws(f, sizeof(f), &state);
    char src[4096];
    int n =
        snprintf(src, sizeof(src),
                 ";; ny-fmt-selftest comment %zu\n"
                 "def%svalue%s=%s1\n"
                 "def%smessage%s=%s\"\"\"doc-%zu\\nkept\"\"\"\n"
                 "if%svalue%s>%s0%s{%s\n"
                 "%sdef%snext%s=%svalue%s+%s1\n"
                 "%s}\n",
                 i, a, b, c, d, e, f, i, a, b, c, d, e, (i & 1u) ? "\t" : "  ",
                 a, b, c, d, e, (i & 2u) ? "\t" : "  ");
    if (n < 0 || (size_t)n >= sizeof(src)) {
      fprintf(stderr, "ny-fmt Nytrix selftest: generated probe overflow\n");
      return 1;
    }
    char *once = format_ny_text(src);
    char *twice = once ? format_ny_text(once) : NULL;
    char comment[96], doc[96];
    snprintf(comment, sizeof(comment), ";; ny-fmt-selftest comment %zu", i);
    snprintf(doc, sizeof(doc), "doc-%zu\\nkept", i);
    if (!once || !twice || strcmp(once, twice) != 0 || !strstr(once, comment) ||
        !strstr(once, doc)) {
      fprintf(stderr,
              "ny-fmt Nytrix selftest: idempotence/comment preservation failed "
              "at seed-case %zu\n",
              i);
      free(once);
      free(twice);
      return 1;
    }
    free(once);
    free(twice);
  }
  for (size_t i = 0; i < sizeof(malformed) / sizeof(malformed[0]); ++i) {
    char *once = format_ny_text(malformed[i]);
    char *twice = once ? format_ny_text(once) : NULL;
    if (!once || !twice || strcmp(once, twice) != 0) {
      fprintf(stderr,
              "ny-fmt Nytrix selftest: malformed-buffer recovery failed at "
              "case %zu\n",
              i);
      free(once);
      free(twice);
      return 1;
    }
    free(once);
    free(twice);
  }
  printf("ny-fmt selftest: Nytrix idempotence/recovery generated corpus: ok "
         "(264 cases)\n");
  return 0;
}
static void usage(void) {
  nyt_heading("Nytrix Format And Audit");
  nyt_subheading("Usage");
  printf("%susage:%s %sny fmt%s %s[mode] [options] [paths ...]%s\n",
         nyt_clr(NYT_BOLD), nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("       %sny fmt --cloc%s %s[--full] [--top N] [paths ...]%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  printf("       %sny fmt --dupes%s %s[--dupes-lang all|c|ny] "
         "[--dupes-match exact|renamed|literal|near|structural|all]%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  printf("       %s              %s%s[--dupes-min-tokens N] "
         "[--dupes-min-lines N] [--dupes-similarity R]%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  printf("       %s              %s%s[--dupes-explain] [--dupes-emit] "
         "[--dupes-baseline FILE] [--dupes-fail-on-new] [--json] "
         "[paths ...]%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  printf("       %sny fmt --conv%s %s--input file.texi --name NAME [--format "
         "man|md] [-o out]%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  printf("       %sny fmt --migrate-operators --assume-legacy-operators%s "
         "%s[paths ...]%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  nyt_subheading("Formatting");
  printf("  %s--check --fix --trim --syntax --types --dead --align-macros%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf(
      "  Formatting is read-only by default; pass --fix to rewrite files.\n");
  printf("  --check reports missing C/H purpose comments and misaligned macro "
         "continuations.\n");
  nyt_subheading("C Tooling");
  printf("  --c-lint [--c-build-dir DIR]  clang-tidy, cppcheck, GCC -fanalyzer\n");
  printf("  --c-check / --c-format  verify / apply the embedded C style\n");
  printf("  --c-tidy [--c-build-dir DIR]  analyze C with exact compilation flags\n");
  printf("  %s--c2ny input.c -o output.ny%s  C to Nytrix\n", nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  printf("  %s--py2ny input.py -o output.ny%s Python to Nytrix\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  Unsupported constructs leave diagnostic markers and return a "
         "nonzero status; compile and verify the generated program.\n");
  nyt_subheading("Audits");
  printf("  %s--analyze --audit --smart --overhaul --bugs --checks --bloat%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--modules --profiles --layouts --loops --contracts --ffi%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--constants --specialize --metaprog --constfold%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Options");
  printf("  --analyze-source [--json]  Ny-owned C/Ny source safety and structure\n");
  printf("  --structure [--json]  Ny-owned delimiter analysis and recovery\n");
  printf("  %s--json --tidy --optimize --apply --diff --color MODE%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--limit N --threshold N --root DIR --dirs DIR%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--min-sev CRIT|HIGH|MED|LOW --types-strict -v%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Guidance");
  printf("  audit modes compose; use %s--audit=loops,trim%s to find "
         "continue/guard-loop flattening wins\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  accept justified smells with %sny-fmt: accept NYAUDxxxx reason%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--selftest%s validates C range analysis and high-confidence "
         "language-pattern checks\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
}

static char *str_replace_all(const char *in, const char *pat, const char *rep) {
  if (!in || !pat || !*pat || !rep)
    return in ? strdup(in) : NULL;
  size_t in_n = strlen(in), p_n = strlen(pat), r_n = strlen(rep);
  size_t count = 0;
  for (const char *p = strstr(in, pat); p; p = strstr(p + p_n, pat))
    count++;
  size_t out_n = in_n + count * (r_n - p_n) + 1;
  char *out = (char *)malloc(out_n);
  if (!out)
    return NULL;
  char *dst = out;
  const char *cur = in;
  while (1) {
    const char *p = strstr(cur, pat);
    if (!p) {
      size_t tail = strlen(cur);
      memmove(dst, cur, tail);
      dst += tail;
      break;
    }
    size_t chunk = (size_t)(p - cur);
    memmove(dst, cur, chunk);
    dst += chunk;
    memmove(dst, rep, r_n);
    dst += r_n;
    cur = p + p_n;
  }
  *dst = '\0';
  return out;
}

typedef struct {
  const char *pat;
  const char *rep;
} ReplaceRule;

static void replace_rules_owned(char **s, const ReplaceRule *rules) {
  if (!s || !*s || !rules)
    return;
  for (int i = 0; rules[i].pat; i++) {
    char *tmp =
        str_replace_all(*s, rules[i].pat, rules[i].rep ? rules[i].rep : "");
    free(*s);
    *s = tmp ? tmp : strdup("");
  }
}

static char *convert_texi_basic(const char *input, const char *name,
                                const char *fmt, const char *section) {
  char *s = strdup(input ? input : "");
  if (!s)
    return NULL;
  const ReplaceRule drops[] = {
      {"@contents", ""},    {"@appendix", ""},  {"@printindex", ""},
      {"@node", ""},        {"@menu", ""},      {"@dircategory", ""},
      {"@direntry", ""},    {"@titlepage", ""}, {"\\input texinfo", ""},
      {"@setfilename", ""}, {"@settitle", ""},  {NULL, NULL}};
  replace_rules_owned(&s, drops);
  if (strcmp(fmt, "md") == 0) {
    const ReplaceRule md_rules[] = {
        {"@chapter ", "# "}, {"@section ", "## "}, {"@subsection ", "### "},
        {"@code{", "`"},     {"}", "`"},           {NULL, NULL}};
    replace_rules_owned(&s, md_rules);
    char head[256];
    snprintf(head, sizeof(head), "# %s\n\n", name ? name : "Nytrix");
    size_t n = strlen(head) + strlen(s) + 2;
    char *out = (char *)malloc(n);
    if (!out) {
      free(s);
      return NULL;
    }
    snprintf(out, n, "%s%s", head, s);
    free(s);
    return out;
  }

  char header[512];
  snprintf(header, sizeof(header), ".TH %s %s \"\" \"\" \"Nytrix\"\n",
           name ? name : "nytrix", section ? section : "1");
  const ReplaceRule man_rules[] = {
      {"@chapter ", ".SH "}, {"@section ", ".SH "}, {"@subsection ", ".SS "},
      {"@code{", "\\fB"},    {"}", "\\fP"},         {NULL, NULL}};
  replace_rules_owned(&s, man_rules);
  size_t n = strlen(header) + strlen(s) + 2;
  char *out = (char *)malloc(n);
  if (!out) {
    free(s);
    return NULL;
  }
  snprintf(out, n, "%s%s", header, s);
  free(s);
  return out;
}

#include "converters/converter.h"

static int run_py2ny(const char *input_path, const char *output_path) {
  NyConvertOptions options = {0};
  options.lang = NY_CONVERT_LANG_PYTHON;
  options.target = NY_CONVERT_TARGET_AUTO;
  options.source_path = input_path;
  NyConvertResult result;
  int rc = ny_convert_file(&options, input_path, output_path, &result);
  if (rc != 0) {
    if (result.diagnostic[0])
      nyt_err("ny-fmt", "py2ny: %s", result.diagnostic);
    else
      nyt_err("ny-fmt",
              "py2ny: unsupported constructs in %s, output skipped",
              input_path);
  }
  if (result.text.len > 0)
    printf("py2ny: %s -> %s (%zu bytes)\n", input_path, output_path,
           result.text.len);
  ny_convert_result_free(&result);
  return rc;
}

static int run_c2ny(const char *input_path, const char *output_path) {
  NyConvertOptions options = {0};
  options.lang = NY_CONVERT_LANG_C;
  options.target = NY_CONVERT_TARGET_AUTO;
  options.source_path = input_path;
  NyConvertResult result;
  int rc = ny_convert_file(&options, input_path, output_path, &result);
  if (rc != 0) {
    nyt_err("ny-fmt", "c2ny: %s: %s", input_path,
            result.diagnostic[0] ? result.diagnostic
                                 : "unsupported C construct");
  }
  if (result.text.len > 0)
    printf("c2ny: %s -> %s (%zu bytes)\n", input_path, output_path,
           result.text.len);
  ny_convert_result_free(&result);
  return rc;
}

/*
 * Only the native adapter publishes output. Keep link semantics and
 * unusual targets on the existing writer. For ordinary owned files use
 * an exclusive staging file in the same directory and a single rename.
 */
static int fmt_publish(const char *path, const char *text, const char *original) {
#ifdef NY_TOOL_READ_WORKER
  struct stat st;
  int exists = lstat(path, &st) == 0;
  if ((!original && !exists && errno == ENOENT) ||
      (exists && S_ISREG(st.st_mode) && st.st_nlink == 1 &&
       st.st_uid == geteuid() && st.st_gid == getegid() &&
       !(st.st_mode & 07000) && access(path, W_OK) == 0)) {
    char dir[PATH_MAX], tmp[PATH_MAX];
    int n = snprintf(dir, sizeof(dir), "%s.ny-conv-XXXXXX", path);
    if (n > 0 && (size_t)n + 8 < sizeof(tmp) && mkdtemp(dir)) {
      memcpy(tmp, dir, (size_t)n);
      memcpy(tmp + n, "/output", 8);
      int fd = open(tmp, O_CREAT | O_EXCL | O_WRONLY, 0666);
      FILE *file = fd >= 0 ? fdopen(fd, "wb") : NULL;
      int ok = file && fputs(text, file) >= 0 && !fflush(file) &&
               (!exists || !fchmod(fd, st.st_mode & 0777));
      if (file) {
        if (fclose(file))
          ok = 0;
      } else if (fd >= 0) {
        close(fd);
      }
      if (ok && original) {
        size_t nbytes = 0;
        struct stat current;
        char *fresh = ny_read_file_raw(path, &nbytes);
        ok = fresh && nbytes == strlen(original) && !memcmp(fresh, original, nbytes) &&
             !lstat(path, &current) && current.st_dev == st.st_dev &&
             current.st_ino == st.st_ino && current.st_mode == st.st_mode &&
             current.st_nlink == 1;
        free(fresh);
      }
      if (ok)
        ok = !rename(tmp, path);
      if (!ok)
        unlink(tmp);
      rmdir(dir);
      return ok ? 0 : -1;
    }
  }
#endif
  if (original) return -1;
  return ny_write_file(path, text, strlen(text));
}

static int run_conv(const FmtOpts *o) {
  if (!o->conv_input || !o->conv_name) {
    nyt_err("ny-fmt", "--conv requires --input and --name");
    return 2;
  }
  size_t n = 0;
  char *src = ny_read_file_raw(o->conv_input, &n);
  if (!src) {
    nyt_err("ny-fmt", "conv: failed to read %s", o->conv_input);
    return 1;
  }
  const char *fmt = o->conv_format ? o->conv_format : "man";
  const char *section = o->conv_section ? o->conv_section : "1";
  char *out = NULL;
  FILE *batch = ny_read_begin();
  if (batch) {
    if (n == strlen(src) && ny_read_field(batch, src) &&
        ny_read_field(batch, o->conv_name) && ny_read_field(batch, fmt) &&
        ny_read_field(batch, section))
      out = ny_read_run(batch, "conv", 3 * n + 513);
    fclose(batch);
  }
  /*
   * A complete frame alone cannot prove that the bytes are correct.
   * Check write-producing conversions against the C oracle before commit.
   */
  int publish = out && o->conv_output;
  if (!out || publish) {
    char *expected = convert_texi_basic(src, o->conv_name, fmt, section);
    if (out && expected && !strcmp(out, expected)) {
      free(expected);
    } else {
      free(out);
      out = expected;
      publish = 0;
    }
  }
  free(src);
  if (!out) {
    nyt_err("ny-fmt", "conv: conversion failed");
    return 1;
  }
  int rc = 0;
  if (o->conv_output) {
    if ((publish ? fmt_publish(o->conv_output, out, NULL)
                 : ny_write_file(o->conv_output, out, strlen(out))) != 0) {
      nyt_err("ny-fmt", "conv: failed to write %s", o->conv_output);
      rc = 1;
    }
  } else {
    fputs(out, stdout);
  }
  free(out);
  return rc;
}

typedef struct {
  const char *arg;
  const char *mode;
} FmtAuditAlias;

static const FmtAuditAlias k_fmt_audit_aliases[] = {
    {"audit", "all"},
    {"all", "all"},
    {"bloat", "bloat"},
    {"modules", "modules"},
    {"profiles", "profiles"},
    {"batteries", "batteries"},
    {"bugs", "bugs"},
    {"bug", "bugs"},
    {"correctness", "bugs"},
    {"lint", "bugs"},
    {"checks", "bugs"},
    {"bugchecks", "bugs"},
    {"sanity", "bugs"},
    {"trim", "trim"},
    {"layouts", "layouts"},
    {"layout", "layouts"},
    {"contracts", "contracts"},
    {"backend-contracts", "contracts"},
    {"specialize", "specialize"},
    {"specialization", "specialize"},
    {"constfold", "specialize"},
    {"partial", "specialize"},
    {"metaprog", "metaprog"},
    {"meta", "metaprog"},
    {"roadmap", "metaprog"},
    {"codebase", "metaprog"},
    {"features", "metaprog"},
    {"ffi", "ffi"},
    {"dead", "dead"},
    {"calls", "calls"},
    {"similarities", "calls"},
    {"types", "types"},
    {"legacy", "legacy"},
    {"methods", "methods"},
    {"method-syntax", "methods"},
    {"syntax", "methods"},
    {"smart", "smart"},
    {"overhaul", "smart"},
    {"constants", "constants"},
    {"consts", "constants"},
};

static const char *fmt_audit_mode_for_arg(const char *arg) {
  if (!arg || !*arg)
    return NULL;
  if (arg[0] == '-' && arg[1] == '-')
    arg += 2;
  for (size_t i = 0;
       i < sizeof(k_fmt_audit_aliases) / sizeof(k_fmt_audit_aliases[0]); i++) {
    if (strcmp(arg, k_fmt_audit_aliases[i].arg) == 0)
      return k_fmt_audit_aliases[i].mode;
  }
  return NULL;
}

static void fmt_audit_mode_set(FmtOpts *o, const char *mode) {
  if (!o)
    return;
  snprintf(o->audit_mode_buf, sizeof(o->audit_mode_buf), "%s",
           (mode && *mode) ? mode : "all");
  o->audit_mode = o->audit_mode_buf;
}

static void fmt_audit_mode_add(FmtOpts *o, const char *mode) {
  if (!o || !mode || !*mode)
    return;
  if (strcmp(mode, "all") == 0) {
    fmt_audit_mode_set(o, "all");
    return;
  }
  if (strcmp(o->audit_mode_buf, "all") == 0)
    o->audit_mode_buf[0] = '\0';
  if (token_list_contains(o->audit_mode_buf, mode)) {
    o->audit_mode = o->audit_mode_buf;
    return;
  }
  size_t used = strlen(o->audit_mode_buf);
  if (used > 0 && used + 1 < sizeof(o->audit_mode_buf)) {
    o->audit_mode_buf[used++] = '|';
    o->audit_mode_buf[used] = '\0';
  }
  if (used < sizeof(o->audit_mode_buf) - 1) {
    strncat(o->audit_mode_buf, mode, sizeof(o->audit_mode_buf) - used - 1);
  }
  o->audit_mode = o->audit_mode_buf[0] ? o->audit_mode_buf : "all";
}

static int fmt_parse_nonneg_int(const char *text, int *out) {
  if (!text || !*text || !out)
    return 0;
  errno = 0;
  char *end = NULL;
  long value = strtol(text, &end, 10);
  if (errno != 0 || !end || *end != '\0' || value < 0 || value > INT_MAX)
    return 0;
  *out = (int)value;
  return 1;
}

static int fmt_parse_ratio(const char *text, double *out) {
  if (!text || !*text || !out)
    return 0;
  errno = 0;
  char *end = NULL;
  double value = strtod(text, &end);
  if (errno != 0 || !end || *end != '\0' || value != value || value <= 0.0 ||
      value > 1.0)
    return 0;
  *out = value;
  return 1;
}

static int parse_args_c(int argc, char **argv, FmtOpts *o) {
  memset(o, 0, sizeof(*o));
  o->c2ny_output = "out.ny";
  o->min_sev = "LOW";
  o->conv_format = "man";
  o->conv_section = "1";
  o->color = -2;
  o->limit = 80;
  o->cloc_top = 20;
  o->dupes_min = 30;
  o->dupes_lang = "all";
  o->dupes_match = "exact";
  o->dupes_min_tokens = 40;
  o->dupes_min_lines = 0;
  o->dupes_similarity = 0.85;
  o->audit_mode = "all";
  char err[256];
  for (int i = 1; i < argc; i++) {
    const char *a = argv[i];
    if (strcmp(a, "-h") == 0 || strcmp(a, "--help") == 0) {
      usage();
      return 1;
    }
    int color_mode = -2;
    int color_idx = i;
    int color_rc = ny_arg_consume_color(&color_idx, argc, argv, &color_mode,
                                        err, sizeof(err));
    if (color_rc < 0) {
      nyt_err("ny-fmt", "%s", err);
      return 0;
    }
    if (color_rc > 0) {
      o->color = color_mode;
      i = color_idx;
      continue;
    }

    const char *audit_mode = fmt_audit_mode_for_arg(a);
    if (audit_mode) {
      o->audit = 1;
      fmt_audit_mode_add(o, audit_mode);
    } else if (strcmp(a, "--c-check") == 0) {
      o->c_check = 1;
    } else if (strcmp(a, "--analyze-source") == 0) {
      o->source_analysis = 1;
    } else if (strcmp(a, "--structure") == 0) {
      o->structure = 1;
    } else if (strcmp(a, "--c-format") == 0) {
      o->c_format = 1;
    } else if (strcmp(a, "--c-lint") == 0) {
      o->c_lint = 1;
    } else if (strcmp(a, "--c-tidy") == 0) {
      o->c_tidy = 1;
    } else if (strcmp(a, "--c-build-dir") == 0 && i + 1 < argc) {
      o->c_build_dir = argv[++i];
    } else if (strcmp(a, "--selftest") == 0) {
      o->selftest = 1;
    } else if (strcmp(a, "--analyze") == 0) {
      o->analyze = 1;
    } else if (strcmp(a, "--migrate-operators") == 0) {
      o->route = FMT_ROUTE_MIGRATE_OPERATORS;
    } else if (strcmp(a, "--assume-legacy-operators") == 0) {
      o->legacy_operators = 1;
    } else if (strcmp(a, "--cloc") == 0 || strcmp(a, "cloc") == 0) {
      o->cloc = 1;
    } else if (strcmp(a, "--dupes") == 0 || strcmp(a, "--duplicates") == 0 ||
               strcmp(a, "dupes") == 0 || strcmp(a, "duplicates") == 0) {
      o->dupes = 1;
    } else if (strcmp(a, "--dupes-emit") == 0 || strcmp(a, "dupes-emit") == 0) {
      o->dupes = 1;
      o->dupes_emit = 1;
    } else if (strcmp(a, "--dupes-lang") == 0 && i + 1 < argc) {
      o->dupes = 1;
      o->dupes_lang = argv[++i];
    } else if (strncmp(a, "--dupes-lang=", 13) == 0) {
      o->dupes = 1;
      o->dupes_lang = a + 13;
    } else if (strcmp(a, "--dupes-match") == 0 && i + 1 < argc) {
      o->dupes = 1;
      o->dupes_match = argv[++i];
    } else if (strncmp(a, "--dupes-match=", 14) == 0) {
      o->dupes = 1;
      o->dupes_match = a + 14;
    } else if (strcmp(a, "--dupes-min-tokens") == 0 && i + 1 < argc) {
      o->dupes = 1;
      o->dupes_min_tokens_set = 1;
      if (!fmt_parse_nonneg_int(argv[++i], &o->dupes_min_tokens)) {
        nyt_err("ny-fmt", "invalid --dupes-min-tokens value: %s", argv[i]);
        return 0;
      }
    } else if (strncmp(a, "--dupes-min-tokens=", 19) == 0) {
      o->dupes = 1;
      o->dupes_min_tokens_set = 1;
      if (!fmt_parse_nonneg_int(a + 19, &o->dupes_min_tokens)) {
        nyt_err("ny-fmt", "invalid --dupes-min-tokens value: %s", a + 19);
        return 0;
      }
    } else if (strcmp(a, "--dupes-min-lines") == 0 && i + 1 < argc) {
      o->dupes = 1;
      if (!fmt_parse_nonneg_int(argv[++i], &o->dupes_min_lines)) {
        nyt_err("ny-fmt", "invalid --dupes-min-lines value: %s", argv[i]);
        return 0;
      }
    } else if (strncmp(a, "--dupes-min-lines=", 18) == 0) {
      o->dupes = 1;
      if (!fmt_parse_nonneg_int(a + 18, &o->dupes_min_lines)) {
        nyt_err("ny-fmt", "invalid --dupes-min-lines value: %s", a + 18);
        return 0;
      }
    } else if (strcmp(a, "--dupes-similarity") == 0 && i + 1 < argc) {
      o->dupes = 1;
      if (!fmt_parse_ratio(argv[++i], &o->dupes_similarity)) {
        nyt_err("ny-fmt", "invalid --dupes-similarity value: %s", argv[i]);
        return 0;
      }
    } else if (strncmp(a, "--dupes-similarity=", 19) == 0) {
      o->dupes = 1;
      if (!fmt_parse_ratio(a + 19, &o->dupes_similarity)) {
        nyt_err("ny-fmt", "invalid --dupes-similarity value: %s", a + 19);
        return 0;
      }
    } else if (strcmp(a, "--dupes-explain") == 0) {
      o->dupes = 1;
      o->dupes_explain = 1;
    } else if (strcmp(a, "--dupes-baseline") == 0 && i + 1 < argc) {
      o->dupes = 1;
      o->dupes_baseline = argv[++i];
    } else if (strncmp(a, "--dupes-baseline=", 17) == 0) {
      o->dupes = 1;
      o->dupes_baseline = a + 17;
    } else if (strcmp(a, "--dupes-fail-on-new") == 0) {
      o->dupes = 1;
      o->dupes_fail_on_new = 1;
    } else if (strcmp(a, "--dupes-cross-lang") == 0) {
      o->dupes = 1;
      o->dupes_cross_lang = 1;
    } else if (strcmp(a, "--dupes-min") == 0 && i + 1 < argc) {
      o->dupes = 1;
      o->dupes_min_set = 1;
      if (!fmt_parse_nonneg_int(argv[++i], &o->dupes_min)) {
        nyt_err("ny-fmt", "invalid --dupes-min value: %s", argv[i]);
        return 0;
      }
    } else if (strncmp(a, "--dupes-min=", 12) == 0) {
      o->dupes = 1;
      o->dupes_min_set = 1;
      if (!fmt_parse_nonneg_int(a + 12, &o->dupes_min)) {
        nyt_err("ny-fmt", "invalid --dupes-min value: %s", a + 12);
        return 0;
      }
    } else if (strcmp(a, "--full") == 0 || strcmp(a, "-f") == 0) {
      o->cloc_full = 1;
    } else if (strcmp(a, "--top") == 0 && i + 1 < argc) {
      ny_parse_int(argv[++i], &o->cloc_top);
    } else if (strncmp(a, "--top=", 6) == 0) {
      ny_parse_int(a + 6, &o->cloc_top);
    } else if (strcmp(a, "--audit-mode") == 0 && i + 1 < argc) {
      o->audit = 1;
      fmt_audit_mode_set(o, argv[++i]);
    } else if (strncmp(a, "--audit-mode=", 13) == 0) {
      o->audit = 1;
      fmt_audit_mode_set(o, a + 13);
    } else if (strcmp(a, "--check") == 0) {
      o->check = 1;
    } else if (strcmp(a, "--fix") == 0) {
      o->fix = 1;
    } else if (strcmp(a, "--json") == 0) {
      o->json = 1;
    } else if (strcmp(a, "--types-strict") == 0) {
      o->audit = 1;
      fmt_audit_mode_add(o, "types");
      o->types_strict = 1;
    } else if (strcmp(a, "--limit") == 0 && i + 1 < argc) {
      ny_parse_int(argv[++i], &o->limit);
    } else if (strncmp(a, "--limit=", 8) == 0) {
      ny_parse_int(a + 8, &o->limit);
    } else if (strcmp(a, "--threshold") == 0 && i + 1 < argc) {
      i++;
    } else if (strncmp(a, "--threshold=", 12) == 0) {

    } else if (strcmp(a, "--root") == 0 && i + 1 < argc) {
      i++;
    } else if (strncmp(a, "--root=", 7) == 0) {

    } else if (strcmp(a, "--dirs") == 0 && i + 1 < argc) {
      sv_push(&o->paths, argv[++i]);
    } else if (strncmp(a, "--dirs=", 7) == 0) {
      sv_push(&o->paths, a + 7);
    } else if (strcmp(a, "--tidy") == 0) {
      o->tidy = 1;
    } else if (strcmp(a, "--optimize") == 0) {
      o->optimize = 1;
    } else if (strcmp(a, "--apply") == 0) {
      o->apply = 1;
    } else if (strcmp(a, "--diff") == 0) {
      o->diff = 1;
    } else if (strcmp(a, "-v") == 0 || strcmp(a, "--verbose") == 0) {
      o->verbose = 1;
    } else if (strcmp(a, "--align") == 0 || strcmp(a, "--align-macros") == 0) {
      o->align_macros = 1;
    } else if (strcmp(a, "--c2ny") == 0) {
      o->c2ny = 1;
    } else if (strcmp(a, "--py2ny") == 0) {
      o->py2ny = 1;
    } else if (strcmp(a, "--conv") == 0) {
      o->conv = 1;
    } else if (strcmp(a, "--input") == 0 && i + 1 < argc) {
      o->conv_input = argv[++i];
    } else if (strcmp(a, "--name") == 0 && i + 1 < argc) {
      o->conv_name = argv[++i];
    } else if (strcmp(a, "--format") == 0 && i + 1 < argc) {
      o->conv_format = argv[++i];
    } else if (strcmp(a, "--section") == 0 && i + 1 < argc) {
      o->conv_section = argv[++i];
    } else if ((strcmp(a, "-o") == 0 || strcmp(a, "--output") == 0) &&
               i + 1 < argc) {
      o->conv_output = argv[++i];
    } else if (strcmp(a, "--min-sev") == 0 && i + 1 < argc) {
      o->min_sev = argv[++i];
    } else if (strncmp(a, "--min-sev=", 10) == 0) {
      o->min_sev = a + 10;
    } else if (a[0] == '-') {
      nyt_err("ny-fmt", "unknown option: %s", a);
      return 0;
    } else {
      sv_push(&o->paths, a);
    }
  }
  if (o->legacy_operators && o->route != FMT_ROUTE_MIGRATE_OPERATORS) {
    nyt_err("ny-fmt", "--assume-legacy-operators requires --migrate-operators");
    return 0;
  }
  if ((o->c_check && o->c_format) ||
      ((o->c_check || o->c_format || o->c_tidy || o->c_lint) &&
       (o->check || o->fix || o->selftest || o->analyze || o->audit ||
        o->tidy || o->optimize || o->dupes || o->c2ny || o->py2ny ||
        o->cloc || o->conv || o->align_macros || o->json ||
        o->route != FMT_ROUTE_NORMAL)) ||
      (o->c_build_dir && !o->c_tidy && !o->c_lint)) {
    nyt_err("ny-fmt", "C tool modes require a separate invocation; "
                      "--c-check and --c-format are mutually exclusive, "
                      "and --c-build-dir requires --c-tidy or --c-lint");
    return 0;
  }
  if ((o->structure && o->source_analysis) ||
      ((o->structure || o->source_analysis) &&
      (o->c_check || o->c_format || o->c_tidy || o->c_lint ||
       o->check || o->fix || o->selftest || o->analyze || o->audit ||
       o->tidy || o->optimize || o->dupes || o->c2ny || o->py2ny ||
       o->cloc || o->conv || o->align_macros || o->route != FMT_ROUTE_NORMAL))) {
    nyt_err("ny-fmt", "--structure is read-only and accepts only paths, --json and color options");
    return 0;
  }
  if (o->dupes) {
    if (!o->dupes_lang ||
        (strcmp(o->dupes_lang, "all") != 0 && strcmp(o->dupes_lang, "c") != 0 &&
         strcmp(o->dupes_lang, "ny") != 0)) {
      nyt_err("ny-fmt", "--dupes-lang must be all, c, or ny");
      return 0;
    }
    if (!o->dupes_match || (strcmp(o->dupes_match, "exact") != 0 &&
                            strcmp(o->dupes_match, "renamed") != 0 &&
                            strcmp(o->dupes_match, "literal") != 0 &&
                            strcmp(o->dupes_match, "near") != 0 &&
                            strcmp(o->dupes_match, "structural") != 0 &&
                            strcmp(o->dupes_match, "all") != 0)) {
      nyt_err("ny-fmt", "--dupes-match must be exact, renamed, literal, "
                        "near, structural, or all");
      return 0;
    }
    if (o->dupes_min_tokens < 2) {
      nyt_err("ny-fmt", "--dupes-min-tokens must be at least 2");
      return 0;
    }
    if (o->dupes_min_lines < 0) {
      nyt_err("ny-fmt", "--dupes-min-lines must be non-negative");
      return 0;
    }
    if (o->dupes_similarity <= 0.0 || o->dupes_similarity > 1.0) {
      nyt_err("ny-fmt", "--dupes-similarity must be greater than 0 and at "
                        "most 1");
      return 0;
    }
    if (o->dupes_baseline && !*o->dupes_baseline) {
      nyt_err("ny-fmt", "--dupes-baseline requires a file path");
      return 0;
    }
    if (o->dupes_fail_on_new && (!o->dupes_baseline || !*o->dupes_baseline)) {
      nyt_err("ny-fmt", "--dupes-fail-on-new requires --dupes-baseline");
      return 0;
    }
    if (o->fix || o->apply) {
      nyt_err("ny-fmt", "clone scans are read-only; --fix/--apply are not "
                        "supported with --dupes");
      return 0;
    }
  }
  return 2;
}

static int parse_args(int argc, char **argv, FmtOpts *opts) {
  int state = parse_args_c(argc, argv, opts);
  if (state == 2) {
    if (opts->route == FMT_ROUTE_NORMAL) {
      if (opts->selftest)
        opts->route = FMT_ROUTE_SELFTEST;
      else if (opts->c2ny)
        opts->route = FMT_ROUTE_C2NY;
      else if (opts->py2ny)
        opts->route = FMT_ROUTE_PY2NY;
      else if (opts->align_macros)
        opts->route = FMT_ROUTE_ALIGN;
      else if (opts->conv)
        opts->route = FMT_ROUTE_CONV;
      else if (opts->cloc)
        opts->route = FMT_ROUTE_CLOC;
      else if (opts->dupes)
        opts->route = FMT_ROUTE_DUPES;
    }
    if (opts->fix || opts->tidy)
      opts->plan |= FMT_PLAN_REWRITE;
    if (opts->check || opts->tidy)
      opts->plan |= FMT_PLAN_CHECK;
    if (opts->analyze || opts->optimize || opts->tidy)
      opts->plan |= FMT_PLAN_ANALYZE;
    if (opts->audit)
      opts->plan |= FMT_PLAN_AUDIT;
    if (opts->optimize && (opts->apply || opts->diff))
      opts->plan |= FMT_PLAN_OPTIMIZE;
    if (opts->plan == 0 && opts->route == FMT_ROUTE_NORMAL && !opts->dupes)
      opts->plan |= FMT_PLAN_READ_ONLY_NOTICE;
  }
  return state;
}

static int fmt_collect_wanted(const char *path, const char *mode) {
  if (nyt_ends_with(path, ".ny"))
    return strcmp(mode, "ny") == 0 || strcmp(mode, "fmt") == 0 ||
           strcmp(mode, "code") == 0 || strcmp(mode, "cloc") == 0 ||
           strcmp(mode, "dupes") == 0;
  if (nyt_ends_with(path, ".nshape"))
    return strcmp(mode, "nshape") == 0;
  if (nyt_ends_with(path, ".nyt"))
    return strcmp(mode, "cloc") == 0;
  if (nyt_ends_with(path, ".c") || nyt_ends_with(path, ".h"))
    return strcmp(mode, "fmt") == 0 || strcmp(mode, "code") == 0 ||
           strcmp(mode, "c") == 0 || strcmp(mode, "cloc") == 0 ||
           strcmp(mode, "dupes") == 0;
  if (nyt_ends_with(path, ".cc") || nyt_ends_with(path, ".cpp") ||
      nyt_ends_with(path, ".cxx") || nyt_ends_with(path, ".hh") ||
      nyt_ends_with(path, ".hpp") || nyt_ends_with(path, ".hxx") ||
      nyt_ends_with(path, ".py") || nyt_ends_with(path, ".md"))
    return strcmp(mode, "fmt") == 0;
  if (nyt_ends_with(path, ".py"))
    return strcmp(mode, "code") == 0;
  return 0;
}

static int fmt_collect_skip_dir(const char *name, const char *mode) {
  if (!name || !*name || name[0] == '.')
    return 1;
  static const char *const cloc_skip[] = {
      "build", "node_modules", "__pycache__", ".venv", "dist", "out", ".cache"};
  static const char *const code_skip[] = {"tmp", "build", "node_modules"};
  if (strcmp(mode, "cloc") == 0) {
    for (size_t i = 0; i < sizeof(cloc_skip) / sizeof(cloc_skip[0]); ++i)
      if (strcmp(name, cloc_skip[i]) == 0)
        return 1;
  } else if (strcmp(mode, "code") == 0 || strcmp(mode, "c") == 0) {
    for (size_t i = 0; i < sizeof(code_skip) / sizeof(code_skip[0]); ++i)
      if (strcmp(name, code_skip[i]) == 0)
        return 1;
  } else if (strcmp(mode, "dupes") == 0) {
    static const char *const dupes_skip[] = {
        "tmp", "build", "node_modules", "__pycache__", "dist", "out"};
    for (size_t i = 0; i < sizeof(dupes_skip) / sizeof(dupes_skip[0]); ++i)
      if (strcmp(name, dupes_skip[i]) == 0)
        return 1;
  } else if (strcmp(name, "tmp") == 0) {
    return 1;
  }
  return 0;
}

static int fmt_collect_tree(const char *path, const char *mode, int depth,
                            size_t *visited, StrVec *out) {
  if (!path || !*path || !mode || !visited || !out || depth > 256)
    return 0;
  DIR *dir = opendir(path);
  if (!dir) {
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode))
      return 0;
    if (fmt_collect_wanted(path, mode)) {
      size_t old_len = out->len;
      sv_push(out, path);
      return out->len == old_len + 1;
    }
    return 1;
  }
  int ok = 1;
  size_t path_len = strlen(path);
  size_t separator_len =
      path_len && path[path_len - 1] != '/' && path[path_len - 1] != '\\' ? 1
                                                                          : 0;
  struct dirent *entry = NULL;
  while (ok) {
    /*
     * Keep readdir's error state separate from stat/open failures deeper in
     * the walk.  On filesystems that provide d_type, the common directory and
     * regular-file cases below also avoid one metadata syscall per entry.
     */
    errno = 0;
    entry = readdir(dir);
    if (!entry) {
      if (errno != 0)
        ok = 0;
      break;
    }
    if (++(*visited) > 100000) {
      ok = 0;
      break;
    }
    const char *name = entry->d_name;
    if (!name || strcmp(name, ".") == 0 || strcmp(name, "..") == 0 ||
        fmt_collect_skip_dir(name, mode))
      continue;
    char child[PATH_MAX];
    size_t name_len = strlen(name);
    if (path_len >= sizeof(child) ||
        separator_len > sizeof(child) - 1 - path_len ||
        name_len > sizeof(child) - 1 - path_len - separator_len) {
      ok = 0;
      break;
    }
    memcpy(child, path, path_len);
    if (separator_len)
      child[path_len] = '/';
    memcpy(child + path_len + separator_len, name, name_len + 1);

#if defined(__linux__) && defined(_DIRENT_HAVE_D_TYPE) && defined(DT_DIR) &&   \
    defined(DT_REG) && defined(DT_UNKNOWN) && defined(DT_LNK)
    /*
     * d_type is only a hint on some filesystems.  Preserve the old stat
     * behavior for symlinks and unknown entries; those can point at files or
     * directories that should still be followed.
     */
    if (entry->d_type == DT_DIR) {
      ok = fmt_collect_tree(child, mode, depth + 1, visited, out);
      continue;
    }
    if (entry->d_type == DT_REG) {
      if (fmt_collect_wanted(child, mode)) {
        size_t old_len = out->len;
        sv_push(out, child);
        ok = out->len == old_len + 1;
      }
      continue;
    }
    if (entry->d_type != DT_UNKNOWN && entry->d_type != DT_LNK)
      continue;
#endif
    struct stat st;
    if (stat(child, &st) != 0)
      continue;
    if (S_ISDIR(st.st_mode)) {
      ok = fmt_collect_tree(child, mode, depth + 1, visited, out);
    } else if (S_ISREG(st.st_mode) && fmt_collect_wanted(child, mode)) {
      size_t old_len = out->len;
      sv_push(out, child);
      ok = out->len == old_len + 1;
    }
  }
  closedir(dir);
  return ok;
}

static int fmt_collect_via_library(const char *const *roots, size_t root_count,
                                   const char *mode, StrVec *out) {
  if (!roots || root_count == 0 || !mode || !out ||
      (strcmp(mode, "ny") != 0 && strcmp(mode, "nshape") != 0 &&
       strcmp(mode, "fmt") != 0 && strcmp(mode, "code") != 0 &&
       strcmp(mode, "c") != 0 && strcmp(mode, "cloc") != 0 &&
       strcmp(mode, "dupes") != 0))
    return 0;
  size_t before = out->len;
  size_t visited = 0;
  for (size_t i = 0; i < root_count; ++i) {
    if (!roots[i] || !*roots[i] || ++visited > 100000 ||
        !fmt_collect_tree(roots[i], mode, 0, &visited, out)) {
      while (out->len > before)
        free(out->items[--out->len]);
      return 0;
    }
  }
  sv_sort(out);
  sv_dedup_sorted(out);
  return 1;
}

static int fmt_migrate_operator_files(const StrVec *files, int assume_legacy,
                                      size_t *changed_files) {
  if (!files || !changed_files)
    return 0;
  *changed_files = 0;
  if (!assume_legacy || files->len == 0)
    return 1;
  for (size_t i = 0; i < files->len; ++i) {
    const char *path = files->items[i];
    size_t input_len = 0;
    char *input = ny_read_file_raw(path, &input_len);
    if (!input) {
      nyt_err("ny-fmt", "could not read source for operator migration: %s",
              path);
      return 0;
    }
    if (memchr(input, 0, input_len)) {
      nyt_err("ny-fmt", "binary source for operator migration: %s", path);
      free(input);
      return 0;
    }
    if (input_len > (SIZE_MAX - 1) / 2) {
      free(input);
      nyt_err("ny-fmt", "source is too large for operator migration: %s", path);
      return 0;
    }
    char *output = (char *)malloc(input_len * 2 + 1);
    if (!output) {
      free(input);
      return 0;
    }
    size_t out_len = 0;
    int in_nshape = ny_has_suffix(path, ".nshape");
    int in_ny_block = !in_nshape;
    int skip_ny_block = !in_nshape && strstr(input, "**") != NULL;
    char marker[128] = {0};
    size_t pos = 0;
    int quote = 0, quote_triple = 0, escape = 0, block_comment = 0;
    while (pos < input_len) {
      size_t line_end = pos;
      while (line_end < input_len && input[line_end] != '\n')
        ++line_end;
      size_t line_len = line_end - pos;
      if (in_nshape && !in_ny_block) {
        const char *start = strstr(input + pos, "source ny <<'");
        if (start == input + pos ||
            (start && (size_t)(start - (input + pos)) < line_len)) {
          const char *q = start + strlen("source ny <<'");
          const char *endq = memchr(q, '\'', (size_t)((input + line_end) - q));
          size_t mlen = endq ? (size_t)(endq - q) : 0;
          if (mlen > 0 && mlen < sizeof(marker)) {
            memcpy(marker, q, mlen);
            marker[mlen] = '\0';
            in_ny_block = 1;
            size_t scan = line_end + (line_end < input_len);
            while (scan < input_len) {
              size_t scan_end = scan;
              while (scan_end < input_len && input[scan_end] != '\n')
                ++scan_end;
              size_t scan_len = scan_end - scan;
              if (scan_len == mlen && memcmp(input + scan, marker, mlen) == 0)
                break;
              for (size_t k = 0; k + 1 < scan_len; ++k)
                if (input[scan + k] == '*' && input[scan + k + 1] == '*') {
                  skip_ny_block = 1;
                  break;
                }
              scan = scan_end + (scan_end < input_len);
            }
          }
        }
        memcpy(output + out_len, input + pos,
               line_end - pos + (line_end < input_len));
        out_len += line_end - pos + (line_end < input_len);
        pos = line_end + (line_end < input_len);
        continue;
      }
      if (in_nshape && in_ny_block && line_len == strlen(marker) &&
          memcmp(input + pos, marker, line_len) == 0) {
        in_ny_block = 0;
        skip_ny_block = 0;
        memcpy(output + out_len, input + pos,
               line_end - pos + (line_end < input_len));
        out_len += line_end - pos + (line_end < input_len);
        pos = line_end + (line_end < input_len);
        continue;
      }
      if (in_ny_block && !skip_ny_block) {
        /*
         * Scan one source line at a time so nshape metadata is never treated as
         * Ny code. Strings and comments are copied byte-for-byte.
         */
        size_t j = pos;
        int line_comment = 0;
        while (j < line_end) {
          char c = input[j];
          if (line_comment) {
            output[out_len++] = c;
            ++j;
            continue;
          }
          if (block_comment) {
            output[out_len++] = c;
            if (c == '*' && j + 1 < line_end && input[j + 1] == '/') {
              output[out_len++] = input[j + 1];
              j += 2;
              block_comment = 0;
            } else
              ++j;
            continue;
          }
          if (quote) {
            if (!escape && quote_triple && c == quote && j + 2 < line_end &&
                input[j + 1] == quote && input[j + 2] == quote) {
              output[out_len++] = c;
              output[out_len++] = c;
              output[out_len++] = c;
              j += 3;
              quote = quote_triple = 0;
              continue;
            }
            output[out_len++] = c;
            ++j;
            if (escape)
              escape = 0;
            else if (c == '\\')
              escape = 1;
            else if (!quote_triple && c == quote)
              quote = 0;
            continue;
          }
          if (c == '/' && j + 1 < line_end && input[j + 1] == '*') {
            output[out_len++] = c;
            output[out_len++] = input[j + 1];
            j += 2;
            block_comment = 1;
            continue;
          }
          if ((c == '"' || c == '\'') && j + 2 < line_end &&
              input[j + 1] == c && input[j + 2] == c) {
            quote = c;
            quote_triple = 1;
            output[out_len++] = c;
            output[out_len++] = c;
            output[out_len++] = c;
            j += 3;
            continue;
          }
          if (c == '"' || c == '\'') {
            quote = c;
            output[out_len++] = c;
            ++j;
            continue;
          }
          if (c == ';' && j + 1 < line_end && input[j + 1] == ';')
            line_comment = 1;
          if (c == '^' && j + 1 < line_end && input[j + 1] == '^') {
            int assign = j + 2 < line_end && input[j + 2] == '=';
            output[out_len++] = '^';
            if (assign)
              output[out_len++] = '=';
            j += assign ? 3 : 2;
            continue;
          }
          if (c == '^') {
            int assign = j + 1 < line_end && input[j + 1] == '=';
            output[out_len++] = '*';
            output[out_len++] = '*';
            if (assign) {
              output[out_len++] = '=';
              ++j;
            }
            ++j;
            continue;
          }
          output[out_len++] = c;
          ++j;
        }
      } else {
        memcpy(output + out_len, input + pos, line_end - pos);
        out_len += line_end - pos;
      }
      if (line_end < input_len)
        output[out_len++] = '\n';
      pos = line_end + (line_end < input_len);
    }
    output[out_len] = '\0';
    int ok = out_len == input_len ? memcmp(input, output, input_len) == 0 : 0;
    char *validated = NULL;
    if (!ok && !in_nshape && input_len <= 262144) {
      FILE *batch = ny_read_begin();
      FILE *reference = batch ? tmpfile() : NULL;
      if (reference) {
        if (ny_read_field(batch, input) &&
            fwrite(output, 1, out_len, reference) == out_len &&
            fputc('\n', reference) != EOF)
          validated = ny_read_verified(batch, "fmt-migrate", reference);
        fclose(reference);
      }
      if (batch)
        fclose(batch);
    }
    int failed = !ok && (validated ? fmt_publish(path, validated, input)
                                   : ny_write_file(path, output, out_len));
    free(validated);
    if (failed) {
      nyt_err("ny-fmt", "could not write migrated source: %s", path);
      free(output);
      free(input);
      return 0;
    }
    if (!ok)
      ++*changed_files;
    free(output);
    free(input);
  }
  return 1;
}

typedef struct {
  const StrVec *files;
  const size_t *selected_files;
  char **original;
  char **formatted;
  size_t count;
  atomic_size_t next_file;
  atomic_size_t total_bytes;
  atomic_bool failed;
} FmtBatchWork;

static void *fmt_source_batch_worker(void *arg) {
  FmtBatchWork *batch = (FmtBatchWork *)arg;
  while (!atomic_load_explicit(&batch->failed, memory_order_relaxed)) {
    size_t index =
        atomic_fetch_add_explicit(&batch->next_file, 1, memory_order_relaxed);
    if (index >= batch->count)
      break;
    const char *path = batch->files->items[batch->selected_files[index]];
    size_t n = 0;
    char *source = ny_read_file_raw(path, &n);
    size_t prior =
        atomic_fetch_add_explicit(&batch->total_bytes, n, memory_order_relaxed);
    if (!source || memchr(source, '\0', n) || n > 32u * 1024u * 1024u ||
        prior > 128u * 1024u * 1024u - n) {
      free(source);
      atomic_store_explicit(&batch->failed, 1, memory_order_relaxed);
      break;
    }
    batch->original[index] = source;
    /*
     * Most repository files already use LF. Avoid a full-size duplicate
     * allocation and copy on that common path; normalize only CR-bearing
     * inputs such as CRLF files.
     */
    const char *normalized = source;
    char *normalized_owned = NULL;
    if (!is_ny(path) && memchr(source, '\r', n)) {
      normalize_line_endings(source, &normalized_owned);
      if (!normalized_owned) {
        atomic_store_explicit(&batch->failed, 1, memory_order_relaxed);
        break;
      }
      normalized = normalized_owned;
    }
    if (is_ny(path))
      batch->formatted[index] = format_ny_text(source);
    else if (is_c_source(path))
      batch->formatted[index] = format_c_text(normalized);
    else
      batch->formatted[index] = tidy_c_text(normalized);
    free(normalized_owned);
    if (!batch->formatted[index])
      atomic_store_explicit(&batch->failed, 1, memory_order_relaxed);
  }
  return NULL;
}

/*
 * Format the supported source batch in C. Keep input order aligned with the
 * caller's file list while avoiding an embedded compiler session and its
 * temporary-file serialization on every `ny fmt --fix` / `--optimize` run.
 */
static int fmt_source_batch_c(const StrVec *files, char ***formatted_out,
                              char ***original_out, size_t *count_out) {
  if (formatted_out)
    *formatted_out = NULL;
  if (original_out)
    *original_out = NULL;
  if (count_out)
    *count_out = 0;
  if (!files || !formatted_out || !original_out || !count_out)
    return 0;

  size_t count = 0;
  for (size_t i = 0; i < files->len; ++i) {
    if (is_ny(files->items[i]) || is_c_source(files->items[i]) ||
        is_c_tidy_source(files->items[i]))
      ++count;
  }
  char **formatted = (char **)calloc(count ? count : 1, sizeof(char *));
  char **original = (char **)calloc(count ? count : 1, sizeof(char *));
  size_t *selected_files =
      (size_t *)malloc((count ? count : 1) * sizeof(*selected_files));
  if (!formatted || !original || !selected_files) {
    free(formatted);
    free(original);
    free(selected_files);
    return 0;
  }

  size_t selected_count = 0;
  for (size_t i = 0; i < files->len; ++i) {
    const char *path = files->items[i];
    if (is_ny(path) || is_c_source(path) || is_c_tidy_source(path))
      selected_files[selected_count++] = i;
  }

  FmtBatchWork work = {.files = files,
                       .selected_files = selected_files,
                       .original = original,
                       .formatted = formatted,
                       .count = selected_count};
  atomic_init(&work.next_file, 0);
  atomic_init(&work.total_bytes, 0);
  atomic_init(&work.failed, 0);

  long online_cpus = ny_cpu_count();
  if (online_cpus < 1)
    online_cpus = 1;
  if (online_cpus > 8)
    online_cpus = 8;
  /*
   * Thread startup costs more than formatting a handful of files. Keep the
   * common small invocation on the caller thread and fan out larger batches.
   */
  size_t worker_count =
      selected_count < 4
          ? 1
          : (selected_count < 8 ? selected_count : (size_t)online_cpus);
  if (worker_count < 1)
    worker_count = 1;
  if (worker_count == 1) {
    fmt_source_batch_worker(&work);
  } else {
    pthread_t workers[8];
    size_t started = 0;
    for (; started < worker_count; ++started) {
      if (pthread_create(&workers[started], NULL, fmt_source_batch_worker,
                         &work) != 0)
        break;
    }
    if (started < worker_count)
      fmt_source_batch_worker(&work);
    for (size_t i = 0; i < started; ++i)
      pthread_join(workers[i], NULL);
  }
  free(selected_files);
  if (atomic_load_explicit(&work.failed, memory_order_relaxed))
    goto fail;
  *formatted_out = formatted;
  *original_out = original;
  *count_out = count;
  return 1;

fail:
  for (size_t i = 0; i < count; ++i)
    free(formatted[i]);
  for (size_t i = 0; i < count; ++i)
    free(original[i]);
  free(original);
  free(formatted);
  return 0;
}

static int fmt_collect_selftest(void) {
  const char *roots[] = {"core"};
  StrVec files = {0};
  if (!fmt_collect_via_library(roots, 1, "ny", &files) || files.len == 0) {
    fprintf(stderr, "ny-fmt selftest: Ny file collection failed\n");
    sv_free(&files);
    return 1;
  }
  int found_probe = 0;
  for (size_t i = 0; i < files.len; ++i) {
    if (!is_ny(files.items[i])) {
      fprintf(stderr, "ny-fmt selftest: collector returned non-Ny path: %s\n",
              files.items[i]);
      sv_free(&files);
      return 1;
    }
    if (strcmp(files.items[i], "core/comp/tools/doc/markdown.ny") == 0)
      found_probe = 1;
  }
  sv_free(&files);
  if (!found_probe) {
    fprintf(stderr, "ny-fmt selftest: collector omitted its library source\n");
    return 1;
  }
  const char *c_roots[] = {"src/cmd/tools/fmt/init.c"};
  if (!fmt_collect_via_library(c_roots, 1, "c", &files) || files.len != 1 ||
      strcmp(files.items[0], c_roots[0]) != 0) {
    fprintf(stderr, "ny-fmt selftest: C/H file collection failed\n");
    sv_free(&files);
    return 1;
  }
  sv_free(&files);
  const char *cloc_roots[] = {"core/comp/tools/doc/markdown.ny"};
  if (!fmt_collect_via_library(cloc_roots, 1, "cloc", &files) ||
      files.len != 1 || strcmp(files.items[0], cloc_roots[0]) != 0) {
    fprintf(stderr, "ny-fmt selftest: cloc file collection failed\n");
    sv_free(&files);
    return 1;
  }
  sv_free(&files);
  const char *code_roots[] = {"core/comp/tools/doc/markdown.ny"};
  if (!fmt_collect_via_library(code_roots, 1, "code", &files) ||
      files.len != 1 || strcmp(files.items[0], code_roots[0]) != 0) {
    fprintf(stderr, "ny-fmt selftest: code file collection failed\n");
    sv_free(&files);
    return 1;
  }
  sv_free(&files);
  const char *fmt_roots[] = {"etc/docs/CONTRIBUTE.md"};
  if (!fmt_collect_via_library(fmt_roots, 1, "fmt", &files) || files.len != 1 ||
      strcmp(files.items[0], fmt_roots[0]) != 0) {
    fprintf(stderr, "ny-fmt selftest: formatter file collection failed\n");
    sv_free(&files);
    return 1;
  }
  sv_free(&files);
  return 0;
}

/*
 * Batch clean-file checks. Native recovery owns source excerpts, color and
 * the legacy --fix behavior. A binary or unreadable file reverts its batch.
 */
static int *fmt_check_batch(const StrVec *files, size_t start, size_t *end) {
  *end = files->len;
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  size_t i = start;
  int ok = 1;
  for (; i < files->len && i - start < 4096; ++i) {
    size_t n = 0;
    char *src = is_expected_error_fixture(files->items[i])
                    ? strdup("") : ny_read_file_raw(files->items[i], &n);
    if (src && i > start && n + (size_t)ftell(batch) >= NY_READ_LIMIT) {
      free(src);
      break;
    }
    ok = src && strlen(src) == n && ny_read_field(batch, src);
    free(src);
    if (!ok) {
      ++i;
      break;
    }
  }
  *end = i;
  int *counts = ok ? ny_read_numbers(batch, "braces", i - start) : NULL;
  fclose(batch);
  return counts;
}

/*
 * Source layout is experimental. Keep C's exact bytes on any discrepancy,
 * including malformed editor buffers and multiline literal recovery.
 */
static void fmt_worker_batch(const StrVec *files, char **before, char **after,
                             size_t count, unsigned char *verified) {
  if (!count || count != files->len || count > 100000) return;
  FILE *batch = ny_read_begin();
  if (!batch) return;
  char **blocks = calloc(count, sizeof(*blocks));
  size_t *indices = calloc(count, sizeof(*indices));
  size_t limit = 0, used = 0;
  int ok = blocks && indices;
  for (size_t i = 0; ok && i < count; ++i) {
    if (!is_ny(files->items[i]) || strlen(before[i]) > 262144 ||
        !strcmp(before[i], after[i])) continue;
#ifdef NY_TOOL_READ_WORKER
    if (verified) {
      struct stat st;
      if (lstat(files->items[i], &st) || !S_ISREG(st.st_mode) ||
          st.st_nlink != 1 || st.st_uid != geteuid() || st.st_gid != getegid() ||
          (st.st_mode & 07000))
        continue;
    }
#endif
    ok = ny_read_field(batch, before[i]);
    indices[used++] = i;
    limit += strlen(after[i]) + 32;
  }
  const char *mode = verified ? "format-fix" : "format-source";
  char *data = ok && used ? ny_read_blocks(batch, mode, blocks, used, limit) : NULL;
  fclose(batch);
  if (data) {
    for (size_t j = 0; j < used; ++j) {
      size_t i = indices[j];
      if (!*blocks[j] || strcmp(blocks[j], after[i])) continue;
      char *copy = strdup(blocks[j]);
      if (copy) {
        free(after[i]);
        after[i] = copy;
        if (verified) verified[i] = 1;
      }
    }
  }
  free(indices);
  free(data);
  free(blocks);
}

static int run_check_mode(const FmtOpts *opts) {
  StrVec files = {0};
  const char **roots = NULL;
  size_t root_count = opts->paths.len ? opts->paths.len : 2;
  roots = (const char **)calloc(root_count, sizeof(*roots));
  if (roots) {
    if (opts->paths.len) {
      for (size_t i = 0; i < root_count; ++i)
        roots[i] = opts->paths.items[i];
    } else {
      roots[0] = "core";
      roots[1] = "etc/labs/tests";
    }
  }
  int collected =
      roots && fmt_collect_via_library(roots, root_count, "ny", &files);
  free(roots);
  if (!collected) {
    sv_free(&files);
    nyt_err("ny-fmt", "Ny source collection failed; check aborted");
    return 1;
  }

  size_t check_count = 0;
  for (size_t i = 0; i < files.len; i++) {
    if (!is_expected_error_fixture(files.items[i]))
      check_count++;
  }
  nyt_msg("CHECK", NYT_CYAN, "scanning %zu files for parse bugs", check_count);

  int failed = 0;
  for (size_t start = 0, end = 0; start < files.len; start = end) {
    end = files.len;
    int *counts = opts->fix ? NULL : fmt_check_batch(&files, start, &end);
    for (size_t i = start; i < end; ++i) {
      if (is_expected_error_fixture(files.items[i])) continue;
      if (counts && !counts[i - start]) {
        if (opts->verbose)
          printf("  %sOK%s %s\n", nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET), files.items[i]);
        continue;
      }
      int issue = 0;
      brace_check_file(files.items[i], opts->fix, opts->verbose, &issue);
      if (issue) ++failed;
    }
    free(counts);
  }
  StrVec c_files = {0};
  const char *c_roots[] = {"src"};
  const char *const *c_check_roots =
      opts->paths.len ? (const char *const *)opts->paths.items : c_roots;
  size_t c_check_root_count = opts->paths.len ? opts->paths.len : 1;
  if (!fmt_collect_via_library(c_check_roots, c_check_root_count, "c",
                               &c_files)) {
    nyt_err("ny-fmt", "C/H source collection failed; check aborted");
    sv_free(&files);
    sv_free(&c_files);
    return 1;
  }
  nyt_msg("CHECK", NYT_CYAN,
          "scanning %zu C/H files for headers and macro alignment",
          c_files.len);
  for (size_t i = 0; i < c_files.len; i++) {
    char *src = ny_read_file_raw(c_files.items[i], NULL);
    if (!src) {
      nyt_err("ny-fmt", "could not read C/H source: %s", c_files.items[i]);
      failed++;
      continue;
    }
    if (!c_has_file_header_comment(src)) {
      nyt_err("ny-fmt", "%s:1:1: missing file-purpose comment",
              c_files.items[i]);
      failed++;
    }
    char *aligned = c_align_macro_continuations(src);
    if (!aligned) {
      nyt_err("ny-fmt", "could not check macro alignment in %s",
              c_files.items[i]);
      failed++;
    } else if (strcmp(src, aligned) != 0) {
      nyt_err("ny-fmt", "%s:%zu: unaligned macro continuation backslashes",
              c_files.items[i], c_first_difference_line(src, aligned));
      failed++;
    }
    free(aligned);
    free(src);
  }
  size_t c_file_count = c_files.len;
  sv_free(&c_files);
  if (failed == 0)
    nyt_msg("OK", NYT_GREEN, "check complete: all %zu Ny and %zu C/H files OK",
            check_count, c_file_count);
  else
    nyt_msg("CHECK", NYT_RED, "%d file(s) with issues", failed);
  sv_free(&files);
  return failed != 0;
}

static int run_align_macros_mode(const FmtOpts *opts) {
  StrVec files = {0};
  if (opts->paths.len == 0) {
    const char *roots[] = {"src"};
    if (!fmt_collect_via_library(roots, 1, "c", &files)) {
      nyt_err("ny-fmt",
              "C/H source collection failed; macro alignment aborted");
      sv_free(&files);
      return 1;
    }
  } else {
    if (!fmt_collect_via_library((const char *const *)opts->paths.items,
                                 opts->paths.len, "c", &files)) {
      nyt_err("ny-fmt",
              "C/H source collection failed; macro alignment aborted");
      sv_free(&files);
      return 1;
    }
  }
  int changed = 0;
  int failed = 0;
  for (size_t i = 0; i < files.len; i++) {
    char *src = ny_read_file_raw(files.items[i], NULL);
    if (!src) {
      nyt_err("ny-fmt", "could not read C/H source: %s", files.items[i]);
      failed++;
      continue;
    }
    char *dst = c_align_macro_continuations(src);
    if (!dst) {
      nyt_err("ny-fmt", "could not align macro continuations in %s",
              files.items[i]);
      failed++;
      free(src);
      continue;
    }
    if (strcmp(src, dst) != 0) {
      if (ny_write_file(files.items[i], dst, strlen(dst)) == 0) {
        changed++;
      } else {
        nyt_err("ny-fmt", "could not write aligned file: %s", files.items[i]);
        failed++;
      }
    }
    free(dst);
    free(src);
  }
  nyt_msg("ALIGN", changed ? NYT_GREEN : NYT_GRAY,
          "aligned macros in %d file(s)", changed);
  sv_free(&files);
  return failed != 0;
}

/*
 * Process launch only: lexical analysis, recovery and rendering live in Ny.
 */
static int fmt_run_ny_structure(const FmtOpts *opts) {
  StrVec files = {0};
  const char *defaults[] = {"core", "etc/labs/tests"};
  const char *const *roots = opts->paths.len
                                ? (const char *const *)opts->paths.items
                                : defaults;
  size_t root_count = opts->paths.len ? opts->paths.len : 2;
  if (!fmt_collect_via_library(roots, root_count, "ny", &files) ||
      (opts->paths.len &&
       !fmt_collect_via_library(roots, root_count, "c", &files))) {
    nyt_err("ny-fmt", "source collection failed; structural analysis aborted");
    sv_free(&files);
    return 2;
  }
  const char *dir = ny_get_executable_dir();
  char worker[PATH_MAX];
  char compiler[PATH_MAX];
#ifdef _WIN32
  const char *name = "ny-full.exe";
  const char *worker_name = "ny-fmt-structure.exe";
#else
  const char *name = "ny-full";
  const char *worker_name = "ny-fmt-structure";
#endif
  struct stat st;
  int worker_len = dir ? snprintf(worker, sizeof(worker), "%s/%s", dir,
                                   worker_name) : -1;
  bool have_worker = worker_len >= 0 && (size_t)worker_len < sizeof(worker) &&
                     stat(worker, &st) == 0 && S_ISREG(st.st_mode);
  int len = dir ? snprintf(compiler, sizeof(compiler), "%s/%s", dir, name) : -1;
  if (len >= 0 && (size_t)len < sizeof(compiler) && stat(compiler, &st) != 0) {
#ifdef _WIN32
    name = "ny-full_debug.exe";
#else
    name = "ny-full_debug";
#endif
    len = snprintf(compiler, sizeof(compiler), "%s/%s", dir, name);
  }
  if (!have_worker &&
      (len < 0 || (size_t)len >= sizeof(compiler) || stat(compiler, &st) != 0)) {
    nyt_err("ny-fmt", "--structure requires the sibling ny-full compiler; "
                      "build it with ./make bin");
    sv_free(&files);
    return 2;
  }
  int rc = 0;
  size_t selected = 0;
  for (size_t start = 0; start < files.len; start += 32) {
    const char *args[42];
    size_t n = 0;
    args[n++] = have_worker ? worker : compiler;
    if (!have_worker) {
      args[n++] = "--run=native";
      args[n++] = "-O2";
#ifdef NYTRIX_FMT_USE_LLVM_BACKEND
      args[n++] = "--native-backend=llvm";
#endif
      args[n++] = "core/comp/tools/fmt/worker.ny";
      args[n++] = "--";
    }
    if (opts->source_analysis)
      args[n++] = "--analysis";
    if (opts->json)
      args[n++] = "--json";
    size_t before = n;
    for (size_t i = start; i < files.len && i < start + 32; ++i) {
      if (!opts->paths.len && is_expected_error_fixture(files.items[i]))
        continue;
      args[n++] = files.items[i];
      ++selected;
    }
    if (n == before)
      continue;
    args[n] = NULL;
    if (ny_exec_spawn(args) != 0)
      rc = 1;
  }
  if (!selected) {
    nyt_err("ny-fmt", "no source files matched the structural analysis selection");
    rc = 2;
  }
  sv_free(&files);
  return rc;
}

int ny_fmt_main(int argc, char **argv) {
  char root[PATH_MAX];
  if (!ensure_repo_root(root, sizeof(root))) {
    nyt_err("ny-fmt", "could not locate repository root");
    return 1;
  }
  if (chdir(root) != 0) {
    nyt_err("ny-fmt", "failed to chdir to root: %s", root);
    return 1;
  }

  FmtOpts opts;
  int ps = parse_args(argc, argv, &opts);
  if (ps == 0) {
    sv_free(&opts.paths);
    return 2;
  }
  if (ps == 1) {
    sv_free(&opts.paths);
    return 0;
  }
  if (opts.json)
    ny_setenv("NYTRIX_TOOL_COLOR", "never", 1);
  else if (opts.color == 1)
    ny_setenv("NYTRIX_TOOL_COLOR", "always", 1);
  else if (opts.color == 0)
    ny_setenv("NYTRIX_TOOL_COLOR", "never", 1);
  else if (opts.color == -1)
    ny_setenv("NYTRIX_TOOL_COLOR", "auto", 1);
  if (opts.limit < 0)
    opts.limit = 0;

  if (opts.structure || opts.source_analysis) {
    int rc = fmt_run_ny_structure(&opts);
    sv_free(&opts.paths);
    return rc;
  }
  if (opts.c_check || opts.c_format || opts.c_tidy || opts.c_lint) {
    int rc = fmt_run_c_tools(&opts);
    sv_free(&opts.paths);
    return rc;
  }

  if (opts.route == FMT_ROUTE_SELFTEST) {
    sv_free(&opts.paths);
    int rc = cscan_selftest();
    if (rc != 0)
      return rc;
    rc = clone_selftest();
    if (rc != 0)
      return rc;
    rc = ny_fmt_ny_selftest();
    if (rc != 0)
      return rc;
    rc = fmt_collect_selftest();
    if (rc != 0)
      return rc;
    return ny_convert_selftest();
  }

  if (opts.route == FMT_ROUTE_C2NY) {
    const char *in = opts.paths.len > 0 ? opts.paths.items[0] : NULL;
    const char *out = opts.conv_output ? opts.conv_output : "out.ny";
    if (!in) {
      nyt_err("ny-fmt", "--c2ny requires an input C file");
      sv_free(&opts.paths);
      return 2;
    }
    int rc = run_c2ny(in, out);
    sv_free(&opts.paths);
    return rc;
  }

  if (opts.route == FMT_ROUTE_PY2NY) {
    const char *in = opts.paths.len > 0 ? opts.paths.items[0] : NULL;
    const char *out = opts.conv_output ? opts.conv_output : "out.ny";
    if (!in) {
      nyt_err("ny-fmt", "--py2ny requires an input Python file");
      sv_free(&opts.paths);
      return 2;
    }
    int rc = run_py2ny(in, out);
    sv_free(&opts.paths);
    return rc;
  }

  if (opts.route == FMT_ROUTE_ALIGN) {
    int rc = run_align_macros_mode(&opts);
    sv_free(&opts.paths);
    return rc;
  }

  if (opts.route == FMT_ROUTE_CONV) {
    int rc = run_conv(&opts);
    sv_free(&opts.paths);
    return rc;
  }

  if (opts.route == FMT_ROUTE_CLOC) {
    int rc = run_cloc_mode(&opts);
    sv_free(&opts.paths);
    return rc;
  }

  if (opts.route == FMT_ROUTE_DUPES) {
    int rc = run_dupes_mode(&opts);
    sv_free(&opts.paths);
    return rc;
  }

  if (opts.route == FMT_ROUTE_MIGRATE_OPERATORS) {
    int rc = run_migrate_operators_mode(&opts);
    sv_free(&opts.paths);
    return rc;
  }

  if (opts.plan & FMT_PLAN_READ_ONLY_NOTICE) {
    nyt_msg("FMT", NYT_GRAY, "read-only; pass --fix to rewrite files");
  }

  if (opts.plan & FMT_PLAN_REWRITE) {
    StrVec files = {0};
    if (opts.paths.len == 0) {
      const char *roots[] = {"src", "core", "etc/labs/tests"};
      if (!fmt_collect_via_library(roots, 3, "fmt", &files)) {
        nyt_err("ny-fmt", "Ny source collection failed; formatting aborted");
        sv_free(&files);
        sv_free(&opts.paths);
        return 1;
      }
    } else {
      if (!fmt_collect_via_library((const char *const *)opts.paths.items,
                                   opts.paths.len, "fmt", &files)) {
        nyt_err("ny-fmt", "Ny source collection failed; formatting aborted");
        sv_free(&files);
        sv_free(&opts.paths);
        return 1;
      }
    }
    char **ny_formatted = NULL;
    char **ny_original = NULL;
    size_t ny_count = 0;
    if (!fmt_source_batch_c(&files, &ny_formatted, &ny_original, &ny_count)) {
      nyt_err("ny-fmt", "Ny formatter pass failed; formatting aborted");
      sv_free(&files);
      sv_free(&opts.paths);
      return 1;
    }
    unsigned char *verified = calloc(ny_count, 1);
    if (verified)
      fmt_worker_batch(&files, ny_original, ny_formatted, ny_count, verified);
    int changed = 0;
    size_t ny_index = 0;
    for (size_t i = 0; i < files.len; i++) {
      int chg = 0;
      if (is_ny(files.items[i]) || is_c_source(files.items[i]) ||
          is_c_tidy_source(files.items[i])) {
        char *before = ny_index < ny_count ? ny_original[ny_index] : NULL;
        if (!before) {
          for (size_t j = 0; j < ny_count; ++j)
            free(ny_formatted[j]);
          for (size_t j = 0; j < ny_count; ++j)
            free(ny_original[j]);
          free(verified);
          free(ny_formatted);
          free(ny_original);
          nyt_err("ny-fmt", "Ny formatter result mismatch; formatting aborted");
          sv_free(&files);
          sv_free(&opts.paths);
          return 1;
        }
        if (strcmp(before, ny_formatted[ny_index]) != 0) {
          int rc = verified && verified[ny_index]
                       ? fmt_publish(files.items[i], ny_formatted[ny_index], before)
                       : ny_write_file(files.items[i], ny_formatted[ny_index],
                                       strlen(ny_formatted[ny_index]));
          if (rc != 0) {
            for (size_t j = 0; j < ny_count; ++j)
              free(ny_formatted[j]);
            for (size_t j = 0; j < ny_count; ++j)
              free(ny_original[j]);
            free(verified);
            free(ny_formatted);
            free(ny_original);
            nyt_err("ny-fmt", "could not write formatted file: %s",
                    files.items[i]);
            sv_free(&files);
            sv_free(&opts.paths);
            return 1;
          }
          chg = 1;
        }
        ++ny_index;
        if (chg)
          changed++;
        continue;
      }
      if (format_file(files.items[i], &chg) && chg)
        changed++;
    }
    for (size_t i = 0; i < ny_count; ++i)
      free(ny_formatted[i]);
    for (size_t i = 0; i < ny_count; ++i)
      free(ny_original[i]);
    free(verified);
    free(ny_formatted);
    free(ny_original);
    nyt_msg("FMT", changed ? NYT_GREEN : NYT_GRAY,
            "complete (%d files updated)", changed);
    sv_free(&files);
  }

  int command_rc = 0;
  if (opts.plan & FMT_PLAN_CHECK)
    command_rc = run_check_mode(&opts);

  if (opts.plan & FMT_PLAN_ANALYZE)
    if (run_analyze_simple(&opts.paths, opts.json, opts.limit) != 0)
      command_rc = 1;

  int audit_rc = 0;
  if (opts.plan & FMT_PLAN_AUDIT)
    audit_rc = run_audit_simple(&opts.paths, opts.audit_mode, opts.json,
                                opts.limit, opts.min_sev, opts.types_strict);
  if (audit_rc != 0)
    command_rc = 1;

  if (opts.plan & FMT_PLAN_OPTIMIZE) {
    StrVec files = {0};
    if (opts.paths.len == 0) {
      const char *roots[] = {"src", "core", "etc/labs/tests"};
      if (!fmt_collect_via_library(roots, 3, "ny", &files)) {
        nyt_err("ny-fmt", "Ny source collection failed; optimization aborted");
        sv_free(&files);
        sv_free(&opts.paths);
        return 1;
      }
    } else {
      if (!fmt_collect_via_library((const char *const *)opts.paths.items,
                                   opts.paths.len, "ny", &files)) {
        nyt_err("ny-fmt", "Ny source collection failed; optimization aborted");
        sv_free(&files);
        sv_free(&opts.paths);
        return 1;
      }
    }
    char **ny_formatted = NULL;
    char **ny_original = NULL;
    size_t ny_count = 0;
    if (!fmt_source_batch_c(&files, &ny_formatted, &ny_original, &ny_count)) {
      nyt_err("ny-fmt", "Ny formatter pass failed; optimization aborted");
      sv_free(&files);
      sv_free(&opts.paths);
      return 1;
    }
    if (opts.diff && !opts.apply)
      fmt_worker_batch(&files, ny_original, ny_formatted, ny_count, NULL);
    size_t ny_index = 0;
    int changed = 0;
    int optimize_ok = 1;
    for (size_t i = 0; i < files.len; i++) {
      int chg = 0;
      int ok = 1;
      if (is_ny(files.items[i])) {
        char *before = ny_index < ny_count ? ny_original[ny_index] : NULL;
        if (!before) {
          optimize_ok = 0;
          break;
        }
        const char *after = ny_formatted[ny_index++];
        if (strcmp(before, after) != 0) {
          if (opts.diff)
            fmt_emit_unified_diff(files.items[i], before, after);
          if (opts.apply &&
              ny_write_file(files.items[i], after, strlen(after)) != 0) {
            optimize_ok = 0;
            break;
          }
          chg = 1;
        }
      } else {
        ok = opts.diff ? format_file_diff(files.items[i], &chg, opts.apply)
                       : format_file(files.items[i], &chg);
      }
      if (ok) {
        if (chg)
          changed++;
      } else {
        optimize_ok = 0;
        break;
      }
    }
    for (size_t i = 0; i < ny_count; ++i)
      free(ny_formatted[i]);
    for (size_t i = 0; i < ny_count; ++i)
      free(ny_original[i]);
    free(ny_formatted);
    free(ny_original);
    nyt_msg("OPT", NYT_GREEN, "%s %d file(s)",
            opts.diff && !opts.apply ? "previewed" : "applied updates to",
            changed);
    sv_free(&files);
    if (!optimize_ok) {
      nyt_err("ny-fmt",
              "optimization rewrite failed; stopped before completion");
      sv_free(&opts.paths);
      return 1;
    }
  }

  sv_free(&opts.paths);
  return command_rc;
}
