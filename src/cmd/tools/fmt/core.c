/*
 * Formatter core: AST-preserving pretty-printer with line-width tracking,
 * indentation, and comment reattachment for Nytrix source files.
 */
#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifdef _WIN32
#include "base/dirent.h"
#else
#include <dirent.h>
#endif
#include "base/json.h"
#include "base/util.h"
#include "cscan.c"
#include "cscan.h"
#include "clone.h"
#include "clone.c"

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

typedef enum {
  FMT_ROUTE_NORMAL = 0,
  FMT_ROUTE_SELFTEST,
  FMT_ROUTE_C2NY,
  FMT_ROUTE_PY2NY,
  FMT_ROUTE_ALIGN,
  FMT_ROUTE_CONV,
  FMT_ROUTE_CLOC,
  FMT_ROUTE_DUPES,
  FMT_ROUTE_MIGRATE_OPERATORS
} FmtRoute;

enum {
  FMT_PLAN_REWRITE = 1 << 0,
  FMT_PLAN_CHECK = 1 << 1,
  FMT_PLAN_ANALYZE = 1 << 2,
  FMT_PLAN_AUDIT = 1 << 3,
  FMT_PLAN_OPTIMIZE = 1 << 4,
  FMT_PLAN_READ_ONLY_NOTICE = 1 << 5
};

typedef struct {
  FmtRoute route;
  int plan;
  int analyze;
  int selftest;
  int check;
  int fix;
  int json;
  int tidy;
  int optimize;
  int audit;
  int cloc;
  int cloc_full;
  int cloc_top;
  int dupes;
  int dupes_emit;
  int dupes_min;
  int dupes_min_set;
  const char *dupes_lang;
  const char *dupes_match;
  int dupes_min_tokens;
  int dupes_min_tokens_set;
  int dupes_min_lines;
  double dupes_similarity;
  int dupes_explain;
  const char *dupes_baseline;
  int dupes_fail_on_new;
  int dupes_cross_lang;
  int apply;
  int diff;
  int verbose;
  int conv;
  int types_strict;
  int color;
  int limit;
  const char *audit_mode;
  char audit_mode_buf[256];
  const char *min_sev;
  const char *conv_input;
  const char *conv_name;
  const char *conv_format;
  const char *conv_section;
  const char *conv_output;
  int c2ny;
  const char *c2ny_output;
  int py2ny;
  const char *py2ny_output;
  int align_macros;
  int legacy_operators;
  int structure;
  int source_analysis;
  int c_check;
  int c_format;
  int c_tidy;
  int c_lint;
  const char *c_build_dir;
  StrVec paths;
} FmtOpts;

static int fmt_migrate_operator_files(const StrVec *files, int assume_legacy,
                                      size_t *changed_files);

static int run_migrate_operators_mode(const FmtOpts *opts) {
  StrVec files = {0};
  const char *roots[] = {"src", "core", "etc/labs/tests"};
  const char *const *collect_roots =
      opts->paths.len ? (const char *const *)opts->paths.items : roots;
  size_t root_count = opts->paths.len ? opts->paths.len : 3;
  if (!fmt_collect_via_library(collect_roots, root_count, "ny", &files) ||
      !fmt_collect_via_library(collect_roots, root_count, "nshape", &files)) {
    nyt_err("ny-fmt",
            "Ny source collection failed; operator migration aborted");
    sv_free(&files);
    return 1;
  }
  size_t changed_files = 0;
  int ok = fmt_migrate_operator_files(&files, opts->legacy_operators,
                                      &changed_files);
  if (ok)
    nyt_msg("FMT", changed_files ? NYT_GREEN : NYT_GRAY,
            "migrated legacy operators in %zu Ny file(s)", changed_files);
  sv_free(&files);
  return ok ? 0 : 1;
}

typedef struct {
  char file[PATH_MAX];
  size_t file_order;
  int line;
  int col;
  char code[24];
  char sev[12];
  char msg[512];
  char note[512];
} Issue;

typedef struct {
  Issue *items;
  size_t len;
  size_t cap;
} IssueVec;

typedef struct {
  int files;
  int ny_files;
  int c_files;
  int h_files;
  int py_files;
  int functions;
  int ny_functions;
  int c_functions;
  int public_functions;
  int missing_doc;
  int duplicate_names;
  int long_functions;
  int long_lines;
  int tabs;
  int trailing_ws;
  int todos;
  int unsafe_c;
  int hygiene_from_ny;
} AnalyzeStats;

typedef struct {
  int files;
  int loc_total;
  int loc_src;
  int loc_lib;
  int loc_projects;
  int loc_tests;
  int loc_other;
  int ny_files;
  int nyt_files;
  int c_files;
  int h_files;
  int ny_loc;
  int nyt_loc;
  int c_loc;
  int h_loc;
  int diff_files;
  int diff_add;
  int diff_del;
} ClocStats;

typedef struct {
  const char *path;
  int loc;
  int add;
  int del;
} ClocRow;

#define VEC_GROW_OR(v, initial_cap, on_fail)                   \
  do {                                                         \
    if ((v)->len == (v)->cap) {                                \
      size_t nc = (v)->cap ? (v)->cap * 2 : (initial_cap);     \
      void *p = realloc((v)->items, nc * sizeof(*(v)->items)); \
      if (!p) {                                                \
        on_fail;                                               \
      }                                                        \
      (v)->items = p;                                          \
      (v)->cap = nc;                                           \
    }                                                          \
  } while (0)

typedef struct {
  char file[PATH_MAX];
  int bytes;
  int lines;
  int nonblank;
  int functions;
  int largest_fn;
  int max_line;
  int dict_gets;
  int dict_sets;
  int appends;
  int env_reads;
  int mallocs;
  int legacy_calls;
  int untyped_params;
  int missing_returns;
  int eager_defaults;
  int eager_ternaries;
  int repeated_lines;
  int repeated_score;
  int score;
} FilePressure;

#define NY_PARAM_BUF_SZ 2048

typedef struct {
  char file[PATH_MAX];
  char name[128];
  int line;
  int end_line;
  int lines;
  int bytes;
  int dict_gets;
  int dict_sets;
  int appends;
  int loops;
  int mallocs;
  int legacy_calls;
  int untyped_params;
  int missing_returns;
  int eager_defaults;
  int eager_ternaries;
  int score;
} FunctionPressure;

typedef struct {
  FilePressure *items;
  size_t len;
  size_t cap;
} FilePressureVec;

typedef struct {
  char seq[192];
  char file[PATH_MAX];
  int line;
  int count;
} CallSeq;

typedef struct {
  CallSeq *items;
  size_t len;
  size_t cap;
  uint32_t *buckets;
  size_t bucket_cap;
} CallSeqVec;

typedef struct {
  FunctionPressure *items;
  size_t len;
  size_t cap;
} FunctionPressureVec;

typedef struct {
  int files;
  int findings;
  int hot_files;
  int hot_functions;
  int repeated_lines;
  int repeated_calls;
  int trim_targets;
  int bug_findings;
  int legacy_calls;
  int method_syntax;
  int receiver_rewrites;
  int untyped_params;
  int missing_returns;
  int type_suggestions;
  int append_builders;
  int literal_tables;
  int repeated_get_shapes;
  int trivial_main_wrappers;
  int accepted_findings;
} AuditStats;

static char *tidy_c_text(const char *in);
static char *c_align_macro_continuations(const char *in);
static int c_has_file_header_comment(const char *src);
static int c_tidy_separator_only(const char *s);
static int c_tidy_heading(const char *line, char **title_out);
static int audit_patterns_selftest(void);
static char *format_c_text(const char *in);
static void short_forms(char *s, size_t cap);

static int cscan_selftest(void) {
  static const char probe[] =
      "#define WRAP(x) \\\n"
      "  do { if (x) call(x); } while (0)\n\n"
      "static int single(void) { return 1; }\n\n"
      "int\nmulti(int x)\n{\n"
      "  if (strcmp(\"}\", \"{\") == 0) {\n"
      "    while (x && nested(x, \"{\")) { return nested(x, \"}\"); }\n"
      "  }\n  /* braces in a comment: { } */\n  return x;\n}\n\n"
      "int continuation(int x)\n{\n"
      "  if (strcmp(\"a\", \"b\") == 0) { return x; }\n  return 0;\n}\n";
  static const char malformed[] = "int broken(void) {\n/* unterminated\n";
  CScanFunctions functions = {0};
  int ok =
      cscan_functions(probe, sizeof(probe) - 1, &functions) &&
      functions.len == 3 && strcmp(functions.items[0].name, "single") == 0 &&
      functions.items[0].start_line == 4 && functions.items[0].end_line == 4 &&
      strcmp(functions.items[1].name, "multi") == 0 &&
      functions.items[1].start_line == 6 && functions.items[1].end_line == 14 &&
      strcmp(functions.items[2].name, "continuation") == 0 &&
      functions.items[2].start_line == 16 && functions.items[2].end_line == 20;
  if (!ok) {
    fprintf(stderr,
            "ny-fmt C scanner selftest: expected 3 definitions, got %zu\n",
            functions.len);
    for (size_t i = 0; i < functions.len; i++)
      fprintf(stderr, "  %s:%d-%d\n", functions.items[i].name,
              functions.items[i].start_line, functions.items[i].end_line);
  }
  cscan_functions_free(&functions);
  if (!ok || !cscan_functions(malformed, sizeof(malformed) - 1, &functions) ||
      !functions.malformed || functions.len != 0) {
    cscan_functions_free(&functions);
    fprintf(stderr, "ny-fmt C scanner selftest: failed\n");
    return 1;
  }
  cscan_functions_free(&functions);
  char *comment_once =
      format_c_text("/* first */\n// second\n/*\n * third\n */\n");
  const char *comment_expected = "/*\n * first\n * second\n *\n * third\n */\n";
  char *comment_twice = comment_once ? format_c_text(comment_once) : NULL;
  if (!comment_once || strcmp(comment_once, comment_expected) != 0 ||
      !comment_twice || strcmp(comment_twice, comment_once) != 0) {
    fprintf(stderr, "ny-fmt C comment selftest: canonicalization failed\n");
    free(comment_once);
    free(comment_twice);
    return 1;
  }
  free(comment_once);
  free(comment_twice);
  const char *tidy_in =
      "/*\n"
      " * ----------------------------\n"
      " * \xe2\x94\x80\xe2\x94\x80 Ideas \xe2\x94\x80\xe2\x94\x80\n"
      " * text\n"
      " * ----------------------------\n"
      " */\n"
      "int x;\n"
      "\n"
      "\n"
      "/*\n"
      " *\n"
      " */\n"
      "int y;\n";
  const char *tidy_expect = "/*\n"
                            " * Ideas\n"
                            " * text\n"
                            " */\n"
                            "int x;\n"
                            "\n"
                            "int y;\n";
  char *tidy_once = format_c_text(tidy_in);
  char *tidy_twice = tidy_once ? format_c_text(tidy_once) : NULL;
  if (!tidy_once || strcmp(tidy_once, tidy_expect) != 0 || !tidy_twice ||
      strcmp(tidy_twice, tidy_once) != 0) {
    fprintf(stderr, "ny-fmt C comment tidy selftest: failed\n");
    free(tidy_once);
    free(tidy_twice);
    return 1;
  }
  free(tidy_once);
  free(tidy_twice);
  const char *macro_in = "#define M(x) \\\n"
                         "  call(x); \\\n"
                         "    finish(x)\n";
  const char *macro_expect = "#define M(x)  \\\n"
                             "  call(x);    \\\n"
                             "    finish(x)\n";
  char *macro_once = c_align_macro_continuations(macro_in);
  char *macro_twice =
      macro_once ? c_align_macro_continuations(macro_once) : NULL;
  if (!macro_once || strcmp(macro_once, macro_expect) != 0 || !macro_twice ||
      strcmp(macro_twice, macro_once) != 0) {
    fprintf(stderr, "ny-fmt C macro selftest: continuation alignment failed\n");
    free(macro_once);
    free(macro_twice);
    return 1;
  }
  free(macro_once);
  free(macro_twice);
  if (!c_has_file_header_comment(" \n/* File purpose. */\n#include <x>\n") ||
      !c_has_file_header_comment("// File purpose.\n#include <x>\n") ||
      c_has_file_header_comment("\n#include <x>\n") ||
      c_has_file_header_comment("#pragma once\n")) {
    fprintf(stderr, "ny-fmt C header selftest: detection failed\n");
    return 1;
  }
  const char *hdr_in =
      "/* \xe2\x94\x80\xe2\x94\x80 Loads & Stores "
      "\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80"
      "\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80"
      "\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80"
      "\xe2\x94\x80\xe2\x94\x80*/\n"
      "static inline LLVMValueRef ny_load(codegen_t *cg, LLVMValueRef ptr,\n"
      "                                   const char *name) {\n"
      "  return LLVMBuildLoad2(cg->builder, cg->type_i64, ptr, name);\n"
      "}\n"
      "\n"
      "\n"
      "\n"
      "int y;\n";
  const char *hdr_expect =
      "/* Loads & Stores */\n"
      "static inline LLVMValueRef ny_load(codegen_t *cg, LLVMValueRef ptr,\n"
      "                                   const char *name) {\n"
      "  return LLVMBuildLoad2(cg->builder, cg->type_i64, ptr, name);\n"
      "}\n"
      "\n"
      "int y;\n";
  char *hdr_once = tidy_c_text(hdr_in);
  char *hdr_twice = hdr_once ? tidy_c_text(hdr_once) : NULL;
  if (!hdr_once || strcmp(hdr_once, hdr_expect) != 0 || !hdr_twice ||
      strcmp(hdr_twice, hdr_once) != 0) {
    fprintf(stderr, "ny-fmt C tidy-only header selftest: failed\n");
    free(hdr_once);
    free(hdr_twice);
    return 1;
  }
  free(hdr_once);
  free(hdr_twice);
  char literal_probe[] = "\"before (after) and if (x) { text }\"";
  short_forms(literal_probe, sizeof(literal_probe));
  char comptime_literal_probe[] = "\"keep comptime { as text\"";
  short_forms(comptime_literal_probe, sizeof(comptime_literal_probe));
  char comptime_code_probe[] = "comptime { run() }";
  short_forms(comptime_code_probe, sizeof(comptime_code_probe));
  char expression_probe[] = "if (ready) { call (x) }";
  short_forms(expression_probe, sizeof(expression_probe));
  if (strcmp(literal_probe, "\"before (after) and if (x) { text }\"") != 0 ||
      strcmp(comptime_literal_probe, "\"keep comptime { as text\"") != 0 ||
      strcmp(comptime_code_probe, "comptime{ run() }") != 0 ||
      strcmp(expression_probe, "if ready { call(x) }") != 0) {
    fprintf(stderr, "ny-fmt short-form string preservation selftest: failed\n");
    return 1;
  }
  if (audit_patterns_selftest() != 0)
    return 1;
  printf("ny-fmt selftest: C scanner, comments, and semantic pattern checks: "
         "ok\n");
  return 0;
}

static int cmp_cstr_ptr(const void *a, const void *b) {
  const char *const *sa = (const char *const *)a;
  const char *const *sb = (const char *const *)b;
  return strcmp(*sa ? *sa : "", *sb ? *sb : "");
}

static void sv_sort(StrVec *v) {
  if (!v || v->len < 2 || !v->items)
    return;
  qsort(v->items, v->len, sizeof(v->items[0]), cmp_cstr_ptr);
}

static void sv_dedup_sorted(StrVec *v) {
  if (!v || v->len < 2 || !v->items)
    return;
  size_t w = 1;
  for (size_t r = 1; r < v->len; r++) {
    if (strcmp(v->items[r], v->items[w - 1]) != 0) {
      v->items[w++] = v->items[r];
    } else {
      free(v->items[r]);
    }
  }
  v->len = w;
}

static void sv_push_n(StrVec *v, const char *s, size_t n) {
  if (v->len == v->cap) {
    size_t nc = v->cap ? v->cap * 2 : 32;
    char **p = (char **)realloc(v->items, nc * sizeof(char *));
    if (!p)
      return;
    v->items = p;
    v->cap = nc;
  }
  char *copy = (char *)malloc(n + 1);
  if (!copy)
    return;
  memmove(copy, s ? s : "", n);
  copy[n] = '\0';
  v->items[v->len++] = copy;
}

static void split_lines_keep_empty(const char *txt, StrVec *out) {
  const char *start = txt ? txt : "";
  for (const char *p = start; *p; p++) {
    if (*p == '\n') {
      size_t n = (size_t)(p - start);
      if (n > 0 && start[n - 1] == '\r')
        n--;
      sv_push_n(out, start, n);
      start = p + 1;
    }
  }
  if (*start)
    sv_push(out, start);
}

static int normalized_repo_path(const char *path, char *out, size_t out_sz);

static void issue_push(IssueVec *v, const char *file, int line, int col,
                       const char *code, const char *sev, const char *msg,
                       const char *note) {
  if (v->len == v->cap) {
    size_t nc = v->cap ? v->cap * 2 : 128;
    Issue *p = (Issue *)realloc(v->items, nc * sizeof(Issue));
    if (!p)
      return;
    v->items = p;
    v->cap = nc;
  }
  Issue *it = &v->items[v->len++];
  memset(it, 0, sizeof(*it));
  char rel[PATH_MAX];
  if (normalized_repo_path(file, rel, sizeof(rel)))
    snprintf(it->file, sizeof(it->file), "%s", rel);
  else
    snprintf(it->file, sizeof(it->file), "%s", file ? file : "");
  it->line = line > 0 ? line : 1;
  it->col = col > 0 ? col : 1;
  snprintf(it->code, sizeof(it->code), "%s", code ? code : "NYFMT0000");
  snprintf(it->sev, sizeof(it->sev), "%s", sev ? sev : "warning");
  snprintf(it->msg, sizeof(it->msg), "%s", msg ? msg : "");
  snprintf(it->note, sizeof(it->note), "%s", note ? note : "");
}

static void audit_push_trim(IssueVec *issues, AuditStats *stats,
                            const char *path, int line, const char *code,
                            const char *sev, const char *msg,
                            const char *note) {
  issue_push(issues, path, line, 1, code, sev, msg, note);
  stats->findings++;
  stats->trim_targets++;
}

static const char *sev_color(const char *sev) {
  if (!sev)
    return NYT_YELLOW;
  if (strcmp(sev, "error") == 0)
    return NYT_RED;
  if (strcmp(sev, "note") == 0)
    return NYT_CYAN;
  return NYT_YELLOW;
}

typedef struct {
  const char *name;
  int rank;
} SeverityRankAlias;

static int severity_rank_lookup(const SeverityRankAlias *aliases, size_t len,
                                const char *sev, int fallback) {
  if (!sev || !*sev)
    return fallback;
  for (size_t i = 0; i < len; i++) {
    if (strcmp(sev, aliases[i].name) == 0)
      return aliases[i].rank;
  }
  return fallback;
}

static const SeverityRankAlias k_min_sev_ranks[] = {
    {"LOW", 3},  {"low", 3},  {"MED", 2},  {"med", 2},  {"medium", 2},
    {"HIGH", 1}, {"high", 1}, {"CRIT", 0}, {"crit", 0}, {"critical", 0},
};

static const SeverityRankAlias k_issue_sev_ranks[] = {
    {"critical", 0}, {"crit", 0},    {"CRIT", 0}, {"error", 1}, {"high", 1},
    {"HIGH", 1},     {"warning", 2}, {"med", 2},  {"MED", 2},
};

static int min_sev_rank(const char *sev) {
  return severity_rank_lookup(
      k_min_sev_ranks, sizeof(k_min_sev_ranks) / sizeof(k_min_sev_ranks[0]),
      sev, 3);
}

static int issue_sev_rank(const char *sev) {
  return severity_rank_lookup(
      k_issue_sev_ranks,
      sizeof(k_issue_sev_ranks) / sizeof(k_issue_sev_ranks[0]), sev, 2);
}

static int issue_visible_for_min(const Issue *it, const char *min_sev) {
  return issue_sev_rank(it ? it->sev : "warning") <= min_sev_rank(min_sev);
}

static void json_str_file(FILE *out, const char *s) {
  fputc('"', out);
  for (const unsigned char *p = (const unsigned char *)(s ? s : ""); *p; p++) {
    char escaped[7];
    size_t n = ny_json_escape_byte(*p, escaped);
    (void)fwrite(escaped, 1, n, out);
  }
  fputc('"', out);
}

static void json_str(const char *s) { json_str_file(stdout, s); }

static int is_ny(const char *p) { return nyt_ends_with(p, ".ny"); }
static int is_c_source(const char *p) { return nyt_ends_with(p, ".c"); }
static int is_c_tidy_source(const char *p) {
  return nyt_ends_with(p, ".h") || nyt_ends_with(p, ".cc") ||
         nyt_ends_with(p, ".cpp") || nyt_ends_with(p, ".cxx") ||
         nyt_ends_with(p, ".hh") || nyt_ends_with(p, ".hpp") ||
         nyt_ends_with(p, ".hxx");
}

static int normalized_repo_path(const char *path, char *out, size_t out_sz) {
  if (!path || !*path || !out || out_sz == 0)
    return 0;
  const char *p = path;
  while (p[0] == '.' && (p[1] == '/' || p[1] == '\\'))
    p += 2;
  if ((p[0] == '/' || p[0] == '\\')) {
    char root[PATH_MAX];
    if (getcwd(root, sizeof(root))) {
      size_t rn = strlen(root);
      if (strncmp(p, root, rn) == 0 && (p[rn] == '/' || p[rn] == '\\'))
        p += rn + 1;
    }
  }
  size_t n = 0;
  for (; p[n] && n + 1 < out_sz; n++)
    out[n] = (p[n] == '\\') ? '/' : p[n];
  out[n] = '\0';
  return 1;
}

static int is_expected_error_fixture(const char *path) {
  char rel[PATH_MAX];
  if (!normalized_repo_path(path, rel, sizeof(rel)))
    return 0;
  static const char prefix[] = "etc/labs/tests/lang/errors/";
  return strncmp(rel, prefix, sizeof(prefix) - 1) == 0;
}

static int path_is_std_lib_source(const char *path) {
  if (!path || !*path)
    return 0;
  while (path[0] == '.' && path[1] == '/')
    path += 2;
  if (strncmp(path, "core/", 5) == 0)
    return 1;
  if (path[0] == '/') {
    char root[PATH_MAX];
    if (getcwd(root, sizeof(root))) {
      size_t rn = strlen(root);
      if (strncmp(path, root, rn) == 0 && path[rn] == '/') {
        const char *rel = path + rn + 1;
        return strncmp(rel, "core/", 5) == 0;
      }
    }
  }
  return 0;
}

static int is_cloc_ext(const char *p) {
  return nyt_ends_with(p, ".ny") || nyt_ends_with(p, ".nyt") ||
         nyt_ends_with(p, ".c") || nyt_ends_with(p, ".h");
}

static int is_dir(const char *path) {
  struct stat st;
  if (stat(path, &st) != 0)
    return 0;
  return S_ISDIR(st.st_mode);
}

static int is_file(const char *path) {
  struct stat st;
  if (stat(path, &st) != 0)
    return 0;
  return S_ISREG(st.st_mode);
}

static int ensure_repo_root(char *out, size_t out_sz) {
  const char *env = getenv("NYTRIX_ROOT");
  if (env && *env) {
    snprintf(out, out_sz, "%s", env);
    return 1;
  }
  char cwd[PATH_MAX];
  if (!getcwd(cwd, sizeof(cwd) - 1))
    return 0;
  char cur[PATH_MAX];
  snprintf(cur, sizeof(cur), "%s", cwd);
  for (;;) {
    char probe[PATH_MAX];
    if (strlen(cur) + 16 >= sizeof(probe))
      return 0;
    snprintf(probe, sizeof(probe), "%s/etc", cur);
    if (is_dir(probe)) {
      snprintf(out, out_sz, "%s", cur);
      ny_setenv("NYTRIX_ROOT", cur, 1);
      return 1;
    }
    snprintf(probe, sizeof(probe), "%s/ny.pkg.json", cur);
    if (is_file(probe)) {
      snprintf(out, out_sz, "%s", cur);
      return 1;
    }
    size_t n = strlen(cur);
    while (n > 0 && cur[n - 1] == '/')
      cur[--n] = '\0';
    while (n > 0 && cur[n - 1] != '/')
      cur[--n] = '\0';
    while (n > 0 && cur[n - 1] == '/')
      cur[--n] = '\0';
    if (!cur[0])
      break;
  }
  return 0;
}

static void buf_append_char(char **buf, size_t *len, size_t *cap, char c) {
  if (*len + 1 >= *cap) {
    size_t nc = (*cap == 0) ? 1024 : (*cap * 2);
    char *np = (char *)realloc(*buf, nc);
    if (!np)
      return;
    *buf = np;
    *cap = nc;
  }
  (*buf)[(*len)++] = c;
}

static void buf_append_str(char **buf, size_t *len, size_t *cap,
                           const char *s) {
  while (s && *s)
    buf_append_char(buf, len, cap, *s++);
}

static void trim_trailing_ws(char *line) {
  size_t n = strlen(line);
  while (n > 0 && (line[n - 1] == ' ' || line[n - 1] == '\t'))
    line[--n] = '\0';
}

static const char *lstrip_ws(const char *line) {
  while (line && (*line == ' ' || *line == '\t'))
    line++;
  return line ? line : "";
}

static void normalize_line_endings(const char *in, char **out) {
  size_t len = 0, cap = 0;
  char *buf = NULL;
  for (size_t i = 0; in[i]; i++) {
    if (in[i] == '\r')
      continue;
    if (in[i] == '\t') {
      buf_append_str(&buf, &len, &cap, "   ");
      continue;
    }
    buf_append_char(&buf, &len, &cap, in[i]);
  }
  buf_append_char(&buf, &len, &cap, '\0');
  *out = buf;
}

static int split_comment_index(const char *line) {
  int quote = 0, esc = 0;
  for (int i = 0; line[i]; i++) {
    char ch = line[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '\'' || ch == '"') {
      quote = ch;
      continue;
    }
    if (ch == ';')
      return i;
  }
  return -1;
}

static size_t fmt_find_matching_paren(const char *s, size_t open);
static int fmt_keyword_at(const char *s, size_t i, const char *kw);

static void fmt_set_one_space_after(char *s, size_t cap, size_t pos) {
  size_t n = strlen(s);
  if (pos >= n || cap <= n + 1)
    return;
  size_t p = pos;
  while (s[p] == ' ' || s[p] == '\t')
    p++;
  if (p == pos) {
    memmove(s + pos + 1, s + pos, n - pos + 1);
    s[pos] = ' ';
    return;
  }
  if (p > pos + 1)
    memmove(s + pos + 1, s + p, strlen(s + p) + 1);
  s[pos] = ' ';
}

static void drop_kw_condition_parens(char *s, size_t cap, const char *kw) {
  size_t k = strlen(kw);
  int quote = 0, esc = 0;
  for (size_t i = 0; s && s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (!fmt_keyword_at(s, i, kw))
      continue;
    size_t open = i + k;
    while (s[open] == ' ' || s[open] == '\t')
      open++;
    if (s[open] != '(')
      continue;
    size_t close = fmt_find_matching_paren(s, open);
    if (close == (size_t)-1)
      continue;
    size_t body = close + 1;
    while (s[body] == ' ' || s[body] == '\t')
      body++;
    if (s[body] != '{') {
      fmt_set_one_space_after(s, cap, i + k);
      i = i + k;
      continue;
    }
    memmove(s + close, s + close + 1, strlen(s + close + 1) + 1);
    memmove(s + open, s + open + 1, strlen(s + open + 1) + 1);
    fmt_set_one_space_after(s, cap, i + k);
    i = i + k;
  }
}

static void drop_control_condition_parens(char *s, size_t cap) {
  drop_kw_condition_parens(s, cap, "if");
  drop_kw_condition_parens(s, cap, "elif");
  drop_kw_condition_parens(s, cap, "while");
  drop_kw_condition_parens(s, cap, "for");
  drop_kw_condition_parens(s, cap, "match");
}

static int starts_with_use_line(const char *s);
static int fmt_keyword_at(const char *s, size_t i, const char *kw);
static size_t fmt_ensure_one_space_before(char *s, size_t cap, size_t idx);

static int fmt_word_ending_at_is_control(const char *s, size_t end) {
  if (!s || end == (size_t)-1 ||
      (!isalnum((unsigned char)s[end]) && s[end] != '_'))
    return 0;
  size_t start = end;
  while (start > 0 &&
         (isalnum((unsigned char)s[start - 1]) || s[start - 1] == '_'))
    start--;
  size_t n = end - start + 1;
  if ((n == 2 && strncmp(s + start, "if", 2) == 0) ||
      (n == 4 && strncmp(s + start, "elif", 4) == 0) ||
      (n == 5 && strncmp(s + start, "while", 5) == 0) ||
      (n == 3 && strncmp(s + start, "for", 3) == 0) ||
      (n == 5 && strncmp(s + start, "match", 5) == 0))
    return 1;
  return 0;
}

static int fmt_word_ending_at_keeps_paren_space(const char *s, size_t end) {
  if (fmt_word_ending_at_is_control(s, end))
    return 1;
  if (!s || end == (size_t)-1 ||
      (!isalnum((unsigned char)s[end]) && s[end] != '_'))
    return 0;
  size_t start = end;
  while (start > 0 &&
         (isalnum((unsigned char)s[start - 1]) || s[start - 1] == '_'))
    start--;
  size_t n = end - start + 1;
  return n == 6 && strncmp(s + start, "return", 6) == 0;
}

static void short_forms(char *s, size_t cap) {
  drop_control_condition_parens(s, cap);
  int quote = 0, esc = 0;
  for (size_t i = 0; s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (strncmp(s + i, "comptime {", 10) == 0) {
      memmove(s + i + 8, s + i + 9, strlen(s + i + 9) + 1);
      i += 7;
    }
  }
  if (starts_with_use_line(s))
    return;
  quote = 0;
  esc = 0;
  for (size_t i = 0; s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if ((isalnum((unsigned char)s[i]) || s[i] == '_') && s[i + 1] == ' ' &&
        s[i + 2] == '(') {
      if (fmt_word_ending_at_keeps_paren_space(s, i))
        continue;
      memmove(s + i + 1, s + i + 2, strlen(s + i + 2) + 1);
      i++;
    }
  }
  drop_control_condition_parens(s, cap);
}

static void normalize_return_paren_space(char *s, size_t cap) {
  if (!s || cap == 0)
    return;
  int quote = 0, esc = 0;
  for (size_t i = 0; s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (!fmt_keyword_at(s, i, "return"))
      continue;
    size_t p = i + 6;
    while (s[p] == ' ' || s[p] == '\t')
      p++;
    if (s[p] == '(' && p == i + 6)
      fmt_ensure_one_space_before(s, cap, p);
    i = p;
  }
}

static size_t fmt_find_matching_paren(const char *s, size_t open) {
  int quote = 0, esc = 0, depth = 0;
  for (size_t i = open; s && s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '(')
      depth++;
    else if (ch == ')' && --depth == 0)
      return i;
  }
  return (size_t)-1;
}

static size_t fmt_skip_angle(const char *s, size_t i) {
  if (!s || s[i] != '<')
    return i;
  int quote = 0, esc = 0, depth = 0;
  for (; s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '<')
      depth++;
    else if (ch == '>' && --depth == 0)
      return i + 1;
  }
  return i;
}

static size_t fmt_skip_template_hole(const char *s, size_t i) {
  if (!s || s[i] != '$' || s[i + 1] != '{')
    return i;
  int quote = 0, esc = 0, depth = 1;
  i += 2;
  for (; s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '{')
      depth++;
    else if (ch == '}' && --depth == 0)
      return i + 1;
  }
  return i;
}

static size_t fmt_fn_param_open(const char *s, size_t fn_pos) {
  size_t i = fn_pos + 2;
  while (s[i] == ' ' || s[i] == '\t')
    i++;
  if (s[i] == '(')
    return i;
  int saw_name = 0;
  for (;;) {
    if (isalpha((unsigned char)s[i]) || s[i] == '_') {
      saw_name = 1;
      while (ny_is_ident_char(s[i]))
        i++;
      continue;
    }
    if (s[i] == '$' && s[i + 1] == '{') {
      size_t next = fmt_skip_template_hole(s, i);
      if (next == i)
        return (size_t)-1;
      saw_name = 1;
      i = next;
      continue;
    }
    break;
  }
  if (!saw_name)
    return (size_t)-1;
  while (s[i] == ' ' || s[i] == '\t')
    i++;
  if (s[i] == '<') {
    i = fmt_skip_angle(s, i);
    while (s[i] == ' ' || s[i] == '\t')
      i++;
  }
  return s[i] == '(' ? i : (size_t)-1;
}

static size_t fmt_fn_body_brace(const char *s, size_t close) {
  size_t i = close + 1;
  while (s[i] == ' ' || s[i] == '\t')
    i++;
  if (s[i] == ':') {
    i++;
    while (s[i] == ' ' || s[i] == '\t')
      i++;
  }

  int quote = 0, esc = 0, paren = 0, bracket = 0, angle = 0;
  for (; s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '$' && s[i + 1] == '{') {
      i = fmt_skip_template_hole(s, i);
      if (s[i] == '\0')
        break;
      i--;
      continue;
    }
    if (ch == '(')
      paren++;
    else if (ch == ')' && paren > 0)
      paren--;
    else if (ch == '[')
      bracket++;
    else if (ch == ']' && bracket > 0)
      bracket--;
    else if (ch == '<')
      angle++;
    else if (ch == '>' && angle > 0)
      angle--;
    else if (ch == '{' && paren == 0 && bracket == 0 && angle == 0)
      return i;
  }
  return (size_t)-1;
}

static size_t fmt_ensure_one_space_before(char *s, size_t cap, size_t idx) {
  if (!s || idx == 0 || s[idx] == '\0')
    return idx;
  size_t start = idx;
  while (start > 0 && (s[start - 1] == ' ' || s[start - 1] == '\t'))
    start--;
  if (idx - start == 1 && s[start] == ' ')
    return idx;
  size_t len = strlen(s);
  if (start == idx) {
    if (len + 2 > cap)
      return idx;
    memmove(s + idx + 1, s + idx, len - idx + 1);
    s[idx] = ' ';
    return idx + 1;
  }
  s[start] = ' ';
  memmove(s + start + 1, s + idx, len - idx + 1);
  return start + 1;
}

static void normalize_fn_scope_space(char *s, size_t cap) {
  int quote = 0, esc = 0;
  for (size_t i = 0; s && s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch != 'f' || s[i + 1] != 'n')
      continue;
    char before = i == 0 ? '\0' : s[i - 1];
    char after = s[i + 2];
    if (ny_is_ident_char(before) ||
        !(after == '(' || after == ' ' || after == '\t'))
      continue;
    size_t open = fmt_fn_param_open(s, i);
    if (open == (size_t)-1)
      continue;
    size_t close = fmt_find_matching_paren(s, open);
    if (close == (size_t)-1)
      continue;
    size_t brace = fmt_fn_body_brace(s, close);
    if (brace == (size_t)-1)
      continue;
    brace = fmt_ensure_one_space_before(s, cap, brace);
    i = brace;
  }
}

static int fmt_keyword_at(const char *s, size_t i, const char *kw) {
  size_t n = strlen(kw);
  if (strncmp(s + i, kw, n) != 0)
    return 0;
  char before = i == 0 ? '\0' : s[i - 1];
  char after = s[i + n];
  return !ny_is_ident_char(before) && !ny_is_ident_char(after);
}

static size_t fmt_control_body_brace(const char *s, size_t start) {
  int quote = 0, esc = 0, paren = 0, bracket = 0;
  for (size_t i = start; s && s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '$' && s[i + 1] == '{') {
      size_t next = fmt_skip_template_hole(s, i);
      if (next == i || s[next] == '\0')
        break;
      i = next - 1;
      continue;
    }
    if (ch == '(')
      paren++;
    else if (ch == ')' && paren > 0)
      paren--;
    else if (ch == '[')
      bracket++;
    else if (ch == ']' && bracket > 0)
      bracket--;
    else if (ch == '{' && paren == 0 && bracket == 0)
      return i;
  }
  return (size_t)-1;
}

static void normalize_control_scope_space(char *s, size_t cap) {
  static const char *keys[] = {"if", "elif", "while", "for", "match", "else"};
  int quote = 0, esc = 0;
  for (size_t i = 0; s && s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '$' && s[i + 1] == '{') {
      size_t next = fmt_skip_template_hole(s, i);
      if (next == i || s[next] == '\0')
        break;
      i = next - 1;
      continue;
    }
    for (size_t k = 0; k < sizeof(keys) / sizeof(keys[0]); k++) {
      const char *kw = keys[k];
      size_t n = strlen(kw);
      if (!fmt_keyword_at(s, i, kw))
        continue;
      size_t brace = fmt_control_body_brace(s, i + n);
      if (brace == (size_t)-1)
        continue;
      brace = fmt_ensure_one_space_before(s, cap, brace);
      i = brace;
      break;
    }
  }
}

static int compact_control_scope_col(const char *s) {
  static const char *keys[] = {"if", "elif", "while", "for", "match", "else"};
  int quote = 0, esc = 0;
  for (size_t i = 0; s && s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '$' && s[i + 1] == '{') {
      size_t next = fmt_skip_template_hole(s, i);
      if (next == i || s[next] == '\0')
        break;
      i = next - 1;
      continue;
    }
    for (size_t k = 0; k < sizeof(keys) / sizeof(keys[0]); k++) {
      const char *kw = keys[k];
      size_t n = strlen(kw);
      if (!fmt_keyword_at(s, i, kw))
        continue;
      size_t brace = fmt_control_body_brace(s, i + n);
      if (brace == (size_t)-1 || brace == 0)
        continue;
      if (s[brace - 1] != ' ' && s[brace - 1] != '\t')
        return (int)brace + 1;
      i = brace;
      break;
    }
  }
  return -1;
}

static int compact_return_paren_col(const char *s) {
  int quote = 0, esc = 0;
  for (size_t i = 0; s && s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (fmt_keyword_at(s, i, "return") && s[i + 6] == '(')
      return (int)i + 7;
  }
  return -1;
}

static int repeated_append_chain_col(const char *s) {
  int quote = 0, esc = 0, hits = 0;
  char first_receiver[96] = {0};
  for (size_t i = 0; s && s[i]; i++) {
    char ch = s[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == ';')
      break;
    if (strncmp(s + i, ".append(", 8) == 0) {
      char receiver[96] = {0};
      size_t start = i;
      while (start > 0 &&
             (isalnum((unsigned char)s[start - 1]) || s[start - 1] == '_'))
        start--;
      if (start < i && i - start < sizeof(receiver)) {
        memmove(receiver, s + start, i - start);
        receiver[i - start] = '\0';
      }
      hits++;
      if (hits == 1) {
        snprintf(first_receiver, sizeof(first_receiver), "%s", receiver);
      } else if (s[i - 1] == ')' ||
                 (receiver[0] && strcmp(receiver, first_receiver) == 0)) {
        return (int)i + 1;
      }
      i += 7;
    }
  }
  return -1;
}

static void normalize_use_import_star(char *s) {
  char *p = (char *)lstrip_ws(s);
  if (strncmp(p, "use", 3) != 0 ||
      (isalnum((unsigned char)p[3]) || p[3] == '_'))
    return;
  p += 3;
  if (!isspace((unsigned char)*p))
    return;
  if (strchr(p, '(') || strstr(p, " as "))
    return;

  char *end = s + strlen(s);
  while (end > s && isspace((unsigned char)end[-1]))
    end--;
  if (end > s && end[-1] == ';') {
    end--;
    while (end > s && isspace((unsigned char)end[-1]))
      end--;
  }
  if (end <= s || end[-1] != '*')
    return;

  char *star = end - 1;
  char *cut = star;
  while (cut > s && isspace((unsigned char)cut[-1]))
    cut--;
  if (cut == star)
    return;
  *cut = '\0';
  trim_trailing_ws(s);
}

static void normalize_use_import_list_space(char *s, size_t cap) {
  if (!starts_with_use_line(s) || !s || cap == 0)
    return;
  char *open = strchr(s, '(');
  if (!open || open == s || isspace((unsigned char)open[-1]))
    return;
  size_t len = strlen(s);
  if (len + 2 > cap)
    return;
  memmove(open + 1, open, strlen(open) + 1);
  *open = ' ';
}

static int split_attr_fn_line(const char *line, StrVec *out) {
  if (!line || !out)
    return 0;
  const char *p = lstrip_ws(line);
  if (*p != '@')
    return 0;

  const char *attr_starts[16];
  size_t attr_lens[16];
  size_t attr_count = 0;
  const char *cur = p;
  while (*cur == '@' &&
         attr_count < (sizeof(attr_starts) / sizeof(attr_starts[0]))) {
    const char *start = cur;
    cur++;
    int depth = 0;
    int quote = 0;
    int esc = 0;
    while (*cur) {
      char ch = *cur;
      if (quote) {
        if (esc)
          esc = 0;
        else if (ch == '\\')
          esc = 1;
        else if (ch == quote)
          quote = 0;
        cur++;
        continue;
      }
      if (ch == '"' || ch == '\'') {
        quote = ch;
        cur++;
        continue;
      }
      if (ch == '(' || ch == '[' || ch == '{') {
        depth++;
        cur++;
        continue;
      }
      if ((ch == ')' || ch == ']' || ch == '}') && depth > 0) {
        depth--;
        cur++;
        continue;
      }
      if (depth == 0 && (isspace((unsigned char)ch) || ch == ';'))
        break;
      cur++;
    }
    if (cur == start + 1)
      return 0;
    attr_starts[attr_count] = start;
    attr_lens[attr_count] = (size_t)(cur - start);
    attr_count++;
    while (*cur == ' ' || *cur == '\t')
      cur++;
  }

  if (attr_count == 0 || *cur == ';')
    return 0;

  if (*cur == '\0' && attr_count < 2)
    return 0;

  for (size_t i = 0; i < attr_count; i++)
    sv_push_n(out, attr_starts[i], attr_lens[i]);

  if (*cur)
    sv_push(out, cur);
  return 1;
}

static int is_open_delim(char ch) {
  return ch == '{' || ch == '(' || ch == '[';
}

static int is_close_delim(char ch) {
  return ch == '}' || ch == ')' || ch == ']';
}

static int count_brace_delta(const char *line, int *starts_with_close) {
  int delta = 0, quote = 0, esc = 0;
  const char *p = line;
  while (*p == ' ' || *p == '\t')
    p++;
  *starts_with_close = is_close_delim(*p);
  for (int i = 0; line[i]; i++) {
    char ch = line[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == ';')
      break;
    if (is_open_delim(ch))
      delta++;
    else if (is_close_delim(ch))
      delta--;
  }
  return delta;
}

static int count_brace_delta_state(const char *line, int *starts_with_close,
                                   int *quote_state, int *esc_state) {
  int delta = 0;
  int quote = quote_state ? *quote_state : 0;
  int esc = esc_state ? *esc_state : 0;
  const char *p = line;
  while (*p == ' ' || *p == '\t')
    p++;
  *starts_with_close = quote ? 0 : is_close_delim(*p);
  for (int i = 0; line[i]; i++) {
    char ch = line[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == ';')
      break;
    if (is_open_delim(ch))
      delta++;
    else if (is_close_delim(ch))
      delta--;
  }
  if (quote_state)
    *quote_state = quote;
  if (esc_state)
    *esc_state = esc;
  return delta;
}

enum NyTopKind {
  NY_TOP_NONE = 0,
  NY_TOP_COMMENT,
  NY_TOP_MODULE,
  NY_TOP_USE,
  NY_TOP_DECORATOR,
  NY_TOP_FN,
  NY_TOP_DEF,
  NY_TOP_DECL,
  NY_TOP_MAIN,
  NY_TOP_CLOSE,
  NY_TOP_STMT,
  NY_TOP_OTHER,
};

static int starts_with_word(const char *s, const char *word) {
  size_t n = strlen(word);
  if (strncmp(s, word, n) != 0)
    return 0;
  unsigned char ch = (unsigned char)s[n];
  return ch == '\0' || isspace(ch) || ch == '(' || ch == '{';
}

static const char *find_outside_string(const char *line, const char *needle);

static void compact_main_guard_prefix(const char *s, char *out, size_t out_sz) {
  size_t n = 0;
  int quote = 0, esc = 0;
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  for (size_t i = 0; s && s[i] && n + 1 < out_sz; i++) {
    char ch = s[i];
    if (!quote && ch == ';')
      break;
    if (quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      out[n++] = ch;
      continue;
    }
    if (ch == '"' || ch == '\'') {
      quote = ch;
      out[n++] = ch;
      continue;
    }
    if (isspace((unsigned char)ch))
      continue;
    out[n++] = ch;
  }
  out[n] = '\0';
}

static int starts_with_hash_main_guard(const char *s) {
  if (!s)
    return 0;
  s = lstrip_ws(s);
  return strncmp(s, "#main", 5) == 0 &&
         (s[5] == '\0' || isspace((unsigned char)s[5]) || s[5] == '{');
}

static int starts_with_verbose_main_guard(const char *s) {
  char compact[160];
  compact_main_guard_prefix(lstrip_ws(s), compact, sizeof(compact));
  if (strncmp(compact, "if(", 3) != 0)
    return 0;
  const char *cond = compact + 3;
  if (strncmp(cond, "__main", 6) == 0 && strncmp(cond + 6, "())", 3) == 0)
    return 1;
  if (strncmp(cond, "comptime{", 9) != 0)
    return 0;
  cond += 9;
  if (strncmp(cond, "return", 6) == 0)
    cond += 6;
  return strncmp(cond, "__main", 6) == 0 && strncmp(cond + 6, "()})", 4) == 0;
}

static int starts_with_main_guard(const char *s) {
  return starts_with_hash_main_guard(s) || starts_with_verbose_main_guard(s);
}

static int starts_with_use_line(const char *s) {
  s = lstrip_ws(s);
  return starts_with_word(s, "use");
}

static int legacy_use_import_star_col(const char *s) {
  char buf[4096];
  if (!s)
    return -1;
  snprintf(buf, sizeof(buf), "%s", s);
  int comment = split_comment_index(buf);
  if (comment >= 0)
    buf[comment] = '\0';
  trim_trailing_ws(buf);
  const char *p = lstrip_ws(buf);
  if (strncmp(p, "use", 3) != 0 || isalnum((unsigned char)p[3]) || p[3] == '_')
    return -1;
  p += 3;
  if (!isspace((unsigned char)*p))
    return -1;
  if (strchr(p, '(') || strstr(p, " as "))
    return -1;
  const char *end = buf + strlen(buf);
  if (end <= buf || end[-1] != '*')
    return -1;
  const char *star = end - 1;
  const char *cut = star;
  while (cut > buf && isspace((unsigned char)cut[-1]))
    cut--;
  if (cut == star)
    return -1;
  return (int)(star - buf);
}

static int compact_use_import_list_col(const char *s) {
  char buf[4096];
  if (!s)
    return -1;
  snprintf(buf, sizeof(buf), "%s", s);
  int comment = split_comment_index(buf);
  if (comment >= 0)
    buf[comment] = '\0';
  trim_trailing_ws(buf);
  if (!starts_with_use_line(buf))
    return -1;
  const char *open = strchr(buf, '(');
  if (!open || open == buf || isspace((unsigned char)open[-1]))
    return -1;
  return (int)(open - buf);
}

static int repeated_mut_decl_col(const char *s) {
  char buf[4096];
  if (!s)
    return -1;
  snprintf(buf, sizeof(buf), "%s", s);
  int comment = split_comment_index(buf);
  if (comment >= 0)
    buf[comment] = '\0';
  trim_trailing_ws(buf);
  const char *p = lstrip_ws(buf);
  if (!starts_with_word(p, "mut"))
    return -1;
  if (find_outside_string(p, " while(") || find_outside_string(p, " if(") ||
      find_outside_string(p, " for(") || find_outside_string(p, "{"))
    return -1;
  int quote = 0, esc = 0, hits = 0;
  for (const char *q = p; *q; q++) {
    if (!quote && q[0] == '/' && q[1] == '/')
      break;
    if (quote) {
      if (esc)
        esc = 0;
      else if (*q == '\\')
        esc = 1;
      else if (*q == quote)
        quote = 0;
      continue;
    }
    if (*q == '"' || *q == '\'') {
      quote = *q;
      continue;
    }
    if (strncmp(q, "mut", 3) == 0 &&
        (q == p || isspace((unsigned char)q[-1])) &&
        (q[3] == '\0' || isspace((unsigned char)q[3]))) {
      hits++;
      if (hits >= 2)
        return (int)(q - buf) + 1;
      q += 2;
    }
  }
  return -1;
}

static int reversed_layout_field_col(const char *s) {
  char buf[4096];
  if (!s)
    return -1;
  snprintf(buf, sizeof(buf), "%s", s);
  int comment = split_comment_index(buf);
  if (comment >= 0)
    buf[comment] = '\0';
  trim_trailing_ws(buf);
  const char *p = lstrip_ws(buf);
  if (!*p || *p == '}' || starts_with_word(p, "struct") ||
      starts_with_word(p, "derive") || starts_with_word(p, "pack") ||
      starts_with_word(p, "align"))
    return -1;
  if (!isalpha((unsigned char)*p) && *p != '_')
    return -1;
  const char *name = p;
  while (isalnum((unsigned char)*p) || *p == '_')
    p++;
  while (*p == ' ' || *p == '\t')
    p++;
  if (*p != ':')
    return -1;
  p++;
  while (*p == ' ' || *p == '\t')
    p++;
  if (!isalpha((unsigned char)*p) && *p != '_')
    return -1;
  return (int)(name - buf) + 1;
}

typedef struct {
  char keyword[8];
  char name[96];
  char rhs[256];
  int indent;
} NySimpleDecl;

static int parse_ny_simple_decl_line(const char *line, NySimpleDecl *out) {
  char buf[4096];
  if (!line || !out)
    return 0;
  snprintf(buf, sizeof(buf), "%s", line);
  if (split_comment_index(buf) >= 0)
    return 0;
  trim_trailing_ws(buf);
  const char *p = buf;
  int indent = 0;
  while (*p == ' ') {
    indent++;
    p++;
  }
  const char *keyword = NULL;
  if (starts_with_word(p, "def"))
    keyword = "def";
  else if (starts_with_word(p, "mut"))
    keyword = "mut";
  else
    return 0;
  p += 3;
  if (!isspace((unsigned char)*p))
    return 0;
  while (isspace((unsigned char)*p))
    p++;
  if (!isalpha((unsigned char)*p) && *p != '_')
    return 0;
  const char *name_start = p;
  p++;
  while (isalnum((unsigned char)*p) || *p == '_')
    p++;
  size_t name_len = (size_t)(p - name_start);
  while (isspace((unsigned char)*p))
    p++;
  if (*p != '=')
    return 0;
  p++;
  while (isspace((unsigned char)*p))
    p++;
  if (!*p)
    return 0;
  if (find_outside_string(p, " def ") || find_outside_string(p, " mut ") ||
      find_outside_string(p, " = ") || find_outside_string(p, "] =") ||
      find_outside_string(p, " while(") || find_outside_string(p, " if(") ||
      find_outside_string(p, " for(") || find_outside_string(p, " += ") ||
      find_outside_string(p, " -= ") || find_outside_string(p, " *= ") ||
      find_outside_string(p, " /= ") || find_outside_string(p, " return "))
    return 0;
  snprintf(out->keyword, sizeof(out->keyword), "%s", keyword);
  snprintf(out->name, sizeof(out->name), "%.*s", (int)name_len, name_start);
  snprintf(out->rhs, sizeof(out->rhs), "%s", p);
  trim_trailing_ws(out->rhs);
  out->indent = indent;
  return out->rhs[0] != '\0';
}

static int ny_names_form_pair(const char *a, const char *b) {
  if (!a || !b)
    return 0;
  size_t na = strlen(a), nb = strlen(b);
  if (na == 0 || na != nb)
    return 0;
  int diffs = 0;
  for (size_t i = 0; i < na; i++)
    diffs += a[i] != b[i];
  return diffs == 1;
}

static int adjacent_simple_decl_group_col(const StrVec *lines, size_t idx,
                                          char *note, size_t note_cap) {
  if (!lines || idx + 1 >= lines->len || !note || note_cap < 512)
    return -1;
  NySimpleDecl cur, next, prev;
  if (!parse_ny_simple_decl_line(lines->items[idx], &cur) ||
      !parse_ny_simple_decl_line(lines->items[idx + 1], &next))
    return -1;
  if (idx > 0 && parse_ny_simple_decl_line(lines->items[idx - 1], &prev) &&
      prev.indent == cur.indent && strcmp(prev.keyword, cur.keyword) == 0)
    return -1;
  if (cur.indent != next.indent || strcmp(cur.keyword, next.keyword) != 0)
    return -1;
  if (cur.indent == 0 || !ny_names_form_pair(cur.name, next.name))
    return -1;
  int combined_width = cur.indent + (int)strlen(cur.keyword) + 1 +
                       (int)strlen(cur.name) + 2 + (int)strlen(next.name) + 3 +
                       (int)strlen(cur.rhs) + 2 + (int)strlen(next.rhs);
  if (combined_width > 120)
    return -1;
  snprintf(note, 512, "prefer '%.3s %.80s, %.80s = %.120s, %.120s'",
           cur.keyword, cur.name, next.name, cur.rhs, next.rhs);
  return cur.indent + 1;
}

typedef struct {
  char name[96];
  char rhs[256];
  int indent;
} NySimpleAssign;

static void copy_trim_span(char *dst, size_t cap, const char *start,
                           const char *end) {
  if (!dst || cap == 0)
    return;
  dst[0] = '\0';
  if (!start)
    return;
  if (!end)
    end = start + strlen(start);
  while (start < end && isspace((unsigned char)*start))
    start++;
  while (end > start && isspace((unsigned char)end[-1]))
    end--;
  size_t n = (size_t)(end - start);
  if (n >= cap)
    n = cap - 1;
  memmove(dst, start, n);
  dst[n] = '\0';
}

static const char *ny_next_assign_boundary(const char *rhs) {
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = rhs; p && *p; p++) {
    if (quote) {
      if (esc)
        esc = 0;
      else if (*p == '\\')
        esc = 1;
      else if (*p == quote)
        quote = 0;
      continue;
    }
    if (*p == '"' || *p == '\'') {
      quote = *p;
      continue;
    }
    if (is_open_delim(*p)) {
      depth++;
      continue;
    }
    if (is_close_delim(*p)) {
      if (depth > 0)
        depth--;
      continue;
    }
    if (depth != 0 || !isspace((unsigned char)*p))
      continue;
    const char *prev = p;
    while (prev > rhs && isspace((unsigned char)prev[-1]))
      prev--;
    if (prev > rhs && prev[-1] == ',')
      continue;
    const char *q = p;
    while (isspace((unsigned char)*q))
      q++;
    if (!isalpha((unsigned char)*q) && *q != '_')
      continue;
    const char *name = q;
    q++;
    while (isalnum((unsigned char)*q) || *q == '_')
      q++;
    while (isspace((unsigned char)*q))
      q++;
    if (*q == '=' && q[1] != '=' && q > name)
      return name;
  }
  return NULL;
}

static int parse_ny_simple_assign_at(const char *line_start, const char *p,
                                     NySimpleAssign *out,
                                     const char **next_out) {
  if (next_out)
    *next_out = NULL;
  if (!line_start || !p || !out)
    return 0;
  while (isspace((unsigned char)*p))
    p++;
  if (starts_with_word(p, "def") || starts_with_word(p, "mut") ||
      starts_with_word(p, "if") || starts_with_word(p, "elif") ||
      starts_with_word(p, "while") || starts_with_word(p, "for") ||
      starts_with_word(p, "return"))
    return 0;
  int indent = (int)(p - line_start);
  if (!isalpha((unsigned char)*p) && *p != '_')
    return 0;
  const char *name_start = p;
  p++;
  while (isalnum((unsigned char)*p) || *p == '_')
    p++;
  const char *name_end = p;
  while (isspace((unsigned char)*p))
    p++;
  if (*p != '=' || p[1] == '=' ||
      (p > line_start && strchr("+-*/%!<>|&", p[-1])))
    return 0;
  p++;
  while (isspace((unsigned char)*p))
    p++;
  const char *next = ny_next_assign_boundary(p);
  const char *rhs_end = next ? next : p + strlen(p);
  copy_trim_span(out->name, sizeof(out->name), name_start, name_end);
  copy_trim_span(out->rhs, sizeof(out->rhs), p, rhs_end);
  out->indent = indent;
  if (!out->name[0] || !out->rhs[0])
    return 0;
  if (find_outside_string(out->rhs, " return ") ||
      find_outside_string(out->rhs, " def ") ||
      find_outside_string(out->rhs, " mut "))
    return 0;
  if (next_out)
    *next_out = next;
  return 1;
}

static bool ny_assign_names_distinct(const NySimpleAssign *items, int n) {
  for (int i = 0; i < n; i++)
    for (int j = i + 1; j < n; j++)
      if (strcmp(items[i].name, items[j].name) == 0)
        return false;
  return true;
}

static bool ny_rhs_get_base(const char *rhs, char *base, size_t cap) {
  const char *p = rhs ? strstr(rhs, ".get(") : NULL;
  if (!p || p == rhs || !base || cap == 0)
    return false;
  const char *start = rhs;
  while (isspace((unsigned char)*start))
    start++;
  for (const char *q = start; q < p; q++) {
    if (!isalnum((unsigned char)*q) && *q != '_' && *q != '.')
      return false;
  }
  copy_trim_span(base, cap, start, p);
  return base[0] != '\0';
}

static bool ny_assigns_share_get_base(const NySimpleAssign *items, int n) {
  if (!items || n < 2)
    return false;
  char first[128], cur[128];
  if (!ny_rhs_get_base(items[0].rhs, first, sizeof(first)))
    return false;
  for (int i = 1; i < n; i++) {
    if (!ny_rhs_get_base(items[i].rhs, cur, sizeof(cur)) ||
        strcmp(first, cur) != 0)
      return false;
  }
  return true;
}

static void build_assignment_group_hint(const NySimpleAssign *items, int n,
                                        char *note, size_t note_cap) {
  char names[256] = {0};
  char rhs[512] = {0};
  size_t nl = 0, rl = 0;
  for (int i = 0; i < n; i++) {
    int nw = snprintf(names + nl, sizeof(names) - nl, "%s%.80s", i ? ", " : "",
                      items[i].name);
    if (nw > 0)
      nl +=
          (size_t)nw < sizeof(names) - nl ? (size_t)nw : sizeof(names) - nl - 1;
    int rw = snprintf(rhs + rl, sizeof(rhs) - rl, "%s%.140s", i ? ", " : "",
                      items[i].rhs);
    if (rw > 0)
      rl += (size_t)rw < sizeof(rhs) - rl ? (size_t)rw : sizeof(rhs) - rl - 1;
  }
  snprintf(note, note_cap, "prefer '%.240s = %.240s'", names, rhs);
}

static int same_line_assignment_group_col(const char *line, char *note,
                                          size_t note_cap) {
  char buf[4096];
  if (!line || !note || note_cap < 512)
    return -1;
  snprintf(buf, sizeof(buf), "%s", line);
  int comment = split_comment_index(buf);
  if (comment >= 0)
    buf[comment] = '\0';
  trim_trailing_ws(buf);
  const char *p = lstrip_ws(buf);
  NySimpleAssign items[8];
  int count = 0;
  const char *next = NULL;
  while (count < 8 && parse_ny_simple_assign_at(buf, p, &items[count], &next)) {
    count++;
    if (!next)
      break;
    p = next;
  }
  if (count < 2 || !ny_assign_names_distinct(items, count))
    return -1;
  build_assignment_group_hint(items, count, note, note_cap);
  return items[0].indent + 1;
}

static int adjacent_simple_assign_group_col(const StrVec *lines, size_t idx,
                                            char *note, size_t note_cap) {
  if (!lines || idx + 1 >= lines->len || !note || note_cap < 512)
    return -1;
  char cur_buf[4096], next_buf[4096], prev_buf[4096];
  snprintf(cur_buf, sizeof(cur_buf), "%s", lines->items[idx]);
  snprintf(next_buf, sizeof(next_buf), "%s", lines->items[idx + 1]);
  int cmt = split_comment_index(cur_buf);
  if (cmt >= 0)
    cur_buf[cmt] = '\0';
  cmt = split_comment_index(next_buf);
  if (cmt >= 0)
    next_buf[cmt] = '\0';
  trim_trailing_ws(cur_buf);
  trim_trailing_ws(next_buf);
  NySimpleAssign items[2], prev;
  const char *cur_next = NULL, *next_next = NULL;
  if (!parse_ny_simple_assign_at(cur_buf, cur_buf, &items[0], &cur_next) ||
      cur_next ||
      !parse_ny_simple_assign_at(next_buf, next_buf, &items[1], &next_next) ||
      next_next)
    return -1;
  if (idx > 0) {
    snprintf(prev_buf, sizeof(prev_buf), "%s", lines->items[idx - 1]);
    cmt = split_comment_index(prev_buf);
    if (cmt >= 0)
      prev_buf[cmt] = '\0';
    trim_trailing_ws(prev_buf);
    const char *prev_next = NULL;
    if (parse_ny_simple_assign_at(prev_buf, prev_buf, &prev, &prev_next) &&
        !prev_next && prev.indent == items[0].indent)
      return -1;
  }
  if (items[0].indent != items[1].indent || !ny_assign_names_distinct(items, 2))
    return -1;
  if (!ny_names_form_pair(items[0].name, items[1].name) &&
      !ny_assigns_share_get_base(items, 2))
    return -1;
  int width = items[0].indent + (int)strlen(items[0].name) + 2 +
              (int)strlen(items[1].name) + 3 + (int)strlen(items[0].rhs) + 2 +
              (int)strlen(items[1].rhs);
  if (width > 140)
    return -1;
  build_assignment_group_hint(items, 2, note, note_cap);
  return items[0].indent + 1;
}

static int ny_long_line_is_compact_ok(const char *line, int width) {
  if (!line || width <= 120)
    return 0;
  const char *s = lstrip_ws(line);
  if (*s == '"') {
    int esc = 0;
    for (const char *p = s + 1; *p; ++p) {
      if (esc) {
        esc = 0;
        continue;
      }
      if (*p == '\\') {
        esc = 1;
        continue;
      }
      if (*p == '"') {
        ++p;
        while (*p && isspace((unsigned char)*p))
          ++p;
        if (*p == ',' || *p == ']' || *p == '\0')
          return 1;
        break;
      }
    }
  }
  if ((starts_with_word(s, "def") || starts_with_word(s, "mut")) &&
      find_outside_string(s, " = \""))
    return 1;
  if (width > 240)
    return 0;
  if (starts_with_word(s, "def") && find_outside_string(s, " = ["))
    return 1;
  if (starts_with_word(s, "fn") && strchr(s, '(') && width <= 180)
    return 1;
  if (starts_with_word(s, "fn") && find_outside_string(s, "{") &&
      find_outside_string(s, "}"))
    return 1;
  if ((starts_with_word(s, "if") || starts_with_word(s, "elif")) &&
      find_outside_string(s, "{") && find_outside_string(s, "}"))
    return 1;
  if ((starts_with_word(s, "def") || starts_with_word(s, "mut")) &&
      (find_outside_string(s, " def ") || find_outside_string(s, " mut ")))
    return 1;
  if (strchr(s, '(') && strchr(s, ')') && !strchr(s, '{') && width <= 180)
    return 1;
  return 0;
}

static int starts_with_ny_template_line(const char *s) {
  s = lstrip_ws(s);
  return strncmp(s, "comptime template", 17) == 0 &&
         (s[17] == '\0' || isspace((unsigned char)s[17]));
}

static enum NyTopKind ny_top_kind(const char *line, int eff_indent) {
  if (eff_indent != 0)
    return NY_TOP_OTHER;
  if (!line || !line[0])
    return NY_TOP_NONE;
  if (line[0] == ';')
    return NY_TOP_COMMENT;
  if (line[0] == '@')
    return NY_TOP_DECORATOR;
  if (strcmp(line, "}") == 0 || strcmp(line, ")") == 0 ||
      strcmp(line, "]") == 0)
    return NY_TOP_CLOSE;
  if (starts_with_word(line, "module"))
    return NY_TOP_MODULE;
  if (starts_with_word(line, "use"))
    return NY_TOP_USE;
  if (starts_with_word(line, "@repr(c)") || starts_with_word(line, "struct") ||
      starts_with_word(line, "enum") || starts_with_word(line, "impl") ||
      starts_with_word(line, "operator"))
    return NY_TOP_DECL;
  if (starts_with_word(line, "comptime") &&
      (strstr(line, "diagnostic") || strstr(line, "table") ||
       strstr(line, "template") || strstr(line, "fields") ||
       strstr(line, "exports")))
    return NY_TOP_DECL;
  if (starts_with_word(line, "fn"))
    return NY_TOP_FN;
  if (starts_with_word(line, "def") || starts_with_word(line, "mut"))
    return NY_TOP_DEF;
  if (starts_with_word(line, "if"))
    return NY_TOP_MAIN;
  if (starts_with_main_guard(line))
    return NY_TOP_MAIN;
  return NY_TOP_STMT;
}

static int ny_wants_blank_before(enum NyTopKind prev, enum NyTopKind cur) {
  if (prev == NY_TOP_NONE || cur == NY_TOP_NONE || cur == NY_TOP_OTHER ||
      cur == NY_TOP_CLOSE)
    return 0;
  if (cur == NY_TOP_COMMENT)
    return prev != NY_TOP_COMMENT;
  if (cur == NY_TOP_USE)
    return prev == NY_TOP_CLOSE || prev == NY_TOP_STMT;
  if (cur == NY_TOP_MODULE)
    return prev == NY_TOP_CLOSE || prev == NY_TOP_STMT;
  if (cur == NY_TOP_DECORATOR || cur == NY_TOP_FN)
    return prev == NY_TOP_USE || prev == NY_TOP_CLOSE || prev == NY_TOP_DEF ||
           prev == NY_TOP_FN || prev == NY_TOP_STMT;
  if (cur == NY_TOP_DECL)
    return prev == NY_TOP_USE || prev == NY_TOP_CLOSE || prev == NY_TOP_FN ||
           prev == NY_TOP_DEF || prev == NY_TOP_DECL || prev == NY_TOP_STMT;
  if (cur == NY_TOP_DEF)
    return prev == NY_TOP_USE || prev == NY_TOP_CLOSE || prev == NY_TOP_DECL;
  if (cur == NY_TOP_MAIN)
    return prev == NY_TOP_USE || prev == NY_TOP_CLOSE || prev == NY_TOP_FN ||
           prev == NY_TOP_DEF || prev == NY_TOP_DECL || prev == NY_TOP_STMT;
  if (cur == NY_TOP_STMT)
    return prev == NY_TOP_USE || prev == NY_TOP_CLOSE || prev == NY_TOP_DECL;
  return 0;
}

/*
 * Track multiline strings (1) and block comments (2) across physical
 * lines. Only the prefix before an unmatched opener is code to format.
 */
static int ny_fmt_span_scan(const char *line, int span, size_t *open_at,
                            int *delta) {
  *open_at = SIZE_MAX;
  int quote = 0;
  for (size_t i = 0; line[i]; ++i) {
    if (span == 2) {
      if (line[i] == '}') {
        size_t tail = i + 1;
        while (line[tail] == ' ' || line[tail] == '\t' || line[tail] == '\r')
          ++tail;
        if (line[tail] == ';') {
          span = 0;
          *open_at = SIZE_MAX;
          i = tail;
        }
      }
      continue;
    }
    if (span) {
      if (line[i] == '\\' && line[i + 1]) {
        ++i;
        continue;
      }
      if (strncmp(line + i, "\"\"\"", 3) == 0) {
        span = 0;
        *open_at = SIZE_MAX;
        i += 2;
      }
      continue;
    }
    if (quote) {
      if (line[i] == '\\' && line[i + 1])
        ++i;
      else if (line[i] == quote)
        quote = 0;
      continue;
    }
    if (line[i] == ';') {
      if (line[i + 1] != '{')
        break;
      span = 2;
      *open_at = i++;
      continue;
    }
    if (strncmp(line + i, "\"\"\"", 3) == 0) {
      span = 1;
      *open_at = i;
      i += 2;
      continue;
    }
    if (line[i] == '"' || line[i] == '\'')
      quote = line[i];
    else if (is_open_delim(line[i]))
      ++*delta;
    else if (is_close_delim(line[i]))
      --*delta;
  }
  return span;
}

static char *format_ny_text(const char *in) {
  /*
   * Normalize indentation only after locating byte-sensitive spans.
   */
  char *work = strdup(in);
  if (!work)
    return NULL;

  size_t out_len = 0, out_cap = 0;
  char *out = NULL;
  int indent = 0;
  int pending_blank = 0;
  int wrote_any = 0;
  int quote_state = 0;
  int esc_state = 0;
  enum NyTopKind prev_top = NY_TOP_NONE;

  char *code = NULL, *comment = NULL, *code_stripped = NULL, *merged = NULL;
  size_t line_cap = 0;
  int span = 0;
  char *next_line = NULL;
  for (char *ln = work; ln; ln = next_line) {
    next_line = strchr(ln, '\n');
    if (next_line) {
      *next_line++ = '\0';
      if (!*next_line)
        next_line = NULL;
    }
    size_t open_at;
    int continued = span;
    int suffix_delta = 0;
    span = ny_fmt_span_scan(ln, span, &open_at, &suffix_delta);
    if (!span) {
      size_t n = strlen(ln);
      if (n && ln[n - 1] == '\r')
        ln[n - 1] = '\0';
    }
    if (continued) {
      /*
       * A closing delimiter after the literal can finish a call.
       */
      indent += suffix_delta;
      if (indent < 0)
        indent = 0;
      buf_append_str(&out, &out_len, &out_cap, ln);
      buf_append_char(&out, &out_len, &out_cap, '\n');
      wrote_any = 1;
      pending_blank = 0;
      continue;
    }
    char *span_tail = NULL;
    if (span && open_at != SIZE_MAX) {
      span_tail = strdup(ln + open_at);
      if (!span_tail)
        abort();
      ln[open_at] = '\0';
    }
    if (!*ln && !span_tail)
      continue; /* blank code lines: spacing comes from the layout rules */
    int cidx = split_comment_index(ln);
    {
      /*
       * Lines are unbounded (generated tables, long string literals), so the
       * scratch buffers grow with the longest line instead of truncating.
       */
      size_t need = strlen(ln) + 256;
      if (need > line_cap) {
        line_cap = need * 2;
        code = realloc(code, line_cap);
        comment = realloc(comment, line_cap);
        code_stripped = realloc(code_stripped, line_cap);
        merged = realloc(merged, line_cap * 2);
        if (!code || !comment || !code_stripped || !merged)
          abort();
      }
    }
    code[0] = '\0';
    comment[0] = '\0';
    if (cidx >= 0) {
      snprintf(code, line_cap, "%.*s", cidx, ln);
      snprintf(comment, line_cap, "%s", ln + cidx);
    } else {
      snprintf(code, line_cap, "%s", ln);
    }
    trim_trailing_ws(code);
    snprintf(code_stripped, line_cap, "%s", lstrip_ws(code));
    short_forms(code_stripped, line_cap);
    normalize_fn_scope_space(code_stripped, line_cap);
    normalize_control_scope_space(code_stripped, line_cap);
    normalize_return_paren_space(code_stripped, line_cap);
    normalize_use_import_star(code_stripped);
    normalize_use_import_list_space(code_stripped, line_cap);

    if (comment[0]) {
      const char *cptr = comment;
      while (*cptr == ' ' || *cptr == '\t')
        cptr++;
      if (code_stripped[0])
        snprintf(merged, line_cap * 2, "%s %s", code_stripped, cptr);
      else
        snprintf(merged, line_cap * 2, "%s", cptr);
    } else {
      snprintf(merged, line_cap * 2, "%s", code_stripped);
    }
    trim_trailing_ws(merged);

    int blank = (merged[0] == '\0');
    if (blank && span_tail) {
      /*
       * The line is only the opening quotes (a continued expression).
       */
      for (int j = 0; j < indent; j++)
        buf_append_str(&out, &out_len, &out_cap, "   ");
      buf_append_str(&out, &out_len, &out_cap, span_tail);
      buf_append_char(&out, &out_len, &out_cap, '\n');
      free(span_tail);
      wrote_any = 1;
      pending_blank = 0;
      continue;
    }
    if (blank) {
      if (wrote_any)
        pending_blank = 1;
      continue;
    }

    int starts_with_close = 0;
    int delta = count_brace_delta_state(merged, &starts_with_close,
                                        &quote_state, &esc_state);
    int eff = indent;
    if (starts_with_close)
      eff = indent - 1;
    if (eff < 0)
      eff = 0;
    StrVec logical = {0};
    if (!split_attr_fn_line(merged, &logical))
      sv_push(&logical, merged);
    for (size_t i = 0; i < logical.len; i++) {
      enum NyTopKind cur_top = ny_top_kind(logical.items[i], eff);
      int want_blank = ny_wants_blank_before(prev_top, cur_top);
      int keep_pending = pending_blank;
      if (cur_top != NY_TOP_OTHER && prev_top != NY_TOP_NONE)
        keep_pending = want_blank;
      if (wrote_any && (want_blank || keep_pending))
        buf_append_char(&out, &out_len, &out_cap, '\n');
      pending_blank = 0;
      for (int j = 0; j < eff; j++)
        buf_append_str(&out, &out_len, &out_cap, "   ");
      buf_append_str(&out, &out_len, &out_cap, logical.items[i]);
      if (span_tail && i + 1 == logical.len) {
        /*
         * Keep `= """` spelled as written before the string body.
         */
        if (out_len && out[out_len - 1] != ' ' &&
            ln[0] && ln[strlen(ln) - 1] == ' ')
          buf_append_char(&out, &out_len, &out_cap, ' ');
        buf_append_str(&out, &out_len, &out_cap, span_tail);
      }
      buf_append_char(&out, &out_len, &out_cap, '\n');
      if (cur_top != NY_TOP_OTHER)
        prev_top = cur_top;
      wrote_any = 1;
    }
    sv_free(&logical);
    free(span_tail);
    indent += delta;
    if (indent < 0)
      indent = 0;
  }

  free(code);
  free(comment);
  free(code_stripped);
  free(merged);
  free(work);
  if (!out) {
    out = strdup("\n");
    return out;
  }
  out[out_len] = '\0';
  return out;
}

static void c_comment_body_push(StrVec *body, const char *start, size_t len) {
  size_t begin = 0;
  while (begin < len && (start[begin] == ' ' || start[begin] == '\t'))
    begin++;
  if (begin < len && start[begin] == '*') {
    begin++;
    if (begin < len && start[begin] == ' ')
      begin++;
  }
  while (len > begin && (start[len - 1] == ' ' || start[len - 1] == '\t'))
    len--;
  sv_push_n(body, start + begin, len - begin);
}

static void c_comment_body_append(StrVec *body, const char *start,
                                  const char *end) {
  const char *line = start;
  while (line < end) {
    const char *nl = memchr(line, '\n', (size_t)(end - line));
    const char *line_end = nl ? nl : end;
    c_comment_body_push(body, line, (size_t)(line_end - line));
    line = nl ? nl + 1 : end;
  }
  if (start == end)
    sv_push_n(body, "", 0);
}

static int c_tidy_deco_len(const unsigned char *p) {
  if (!p)
    return 0;
  if (p[0] == '-' || p[0] == '_' || p[0] == '~')
    return 1;
  if (p[0] == 0xE2 && p[1] == 0x94 && (p[2] == 0x80 || p[2] == 0x81))
    return 3; /* U+2500 BOX DRAWINGS LIGHT HORIZONTAL, U+2501 HEAVY */
  if (p[0] == 0xE2 && p[1] == 0x95 && p[2] == 0x90)
    return 3; /* U+2550 DOUBLE HORIZONTAL */
  return 0;
}

/*
 * A comment-body line that is nothing but decorative punctuation.
 */
static int c_tidy_separator_only(const char *s) {
  size_t count = 0;
  while (s && *s) {
    if (*s == ' ' || *s == '\t') {
      s++;
      continue;
    }
    int l = c_tidy_deco_len((const unsigned char *)s);
    if (!l)
      return 0;
    s += l;
    count++;
  }
  return count >= 4;
}

/*
 * Normalize a decorative heading entry: "──── Title ────" -> "Title".
 */
static int c_tidy_heading(const char *line, char **title_out) {
  if (!line || !*line || !title_out)
    return 0;
  const unsigned char *p = (const unsigned char *)line;
  size_t lead = 0;
  while (*p) {
    int l = c_tidy_deco_len(p);
    if (!l)
      break;
    p += l;
    lead++;
  }
  if (lead < 2)
    return 0;
  while (*p == ' ' || *p == '\t')
    p++;
  const char *title_start = (const char *)p;
  const char *run = NULL;
  size_t run_len = 0;
  const char *scan = title_start;
  while (*scan) {
    size_t cnt = 0;
    const unsigned char *q = (const unsigned char *)scan;
    while (*q) {
      int l = c_tidy_deco_len(q);
      if (!l)
        break;
      q += l;
      cnt++;
    }
    if (cnt > 0) {
      const char *t = (const char *)q;
      while (*t == ' ' || *t == '\t')
        t++;
      if (!*t) {
        run = scan;
        run_len = cnt;
      }
      scan = (const char *)q;
    } else {
      scan++;
    }
  }
  if (run_len < 2 || !run)
    return 0;
  const char *end = run;
  while (end > title_start && (end[-1] == ' ' || end[-1] == '\t'))
    end--;
  size_t tlen = (size_t)(end - title_start);
  if (!tlen)
    return 0;
  char *title = (char *)malloc(tlen + 1);
  if (!title)
    return 0;
  memmove(title, title_start, tlen);
  title[tlen] = '\0';
  *title_out = title;
  return 1;
}

/*
 * Tidy a comment body: drop separator-only rows, strip decorative slashes
 * from headings, trim leading/trailing blank rows. An emptied body means the
 * whole comment block is deleted (len becomes 0).
 */
static void c_comment_tidy(StrVec *body) {
  if (!body)
    return;
  size_t keep = 0;
  for (size_t i = 0; i < body->len; i++) {
    const char *item = body->items[i];
    if (c_tidy_separator_only(item)) {
      free(body->items[i]);
      continue;
    }
    char *title = NULL;
    if (c_tidy_heading(item, &title)) {
      free(body->items[i]);
      body->items[keep] = title;
    } else {
      body->items[keep] = body->items[i];
    }
    keep++;
  }
  body->len = keep;
  while (body->len > 0 && body->items[0][0] == '\0') {
    free(body->items[0]);
    memmove(body->items, body->items + 1,
            (body->len - 1) * sizeof(body->items[0]));
    body->len--;
  }
  while (body->len > 0 && body->items[body->len - 1][0] == '\0') {
    free(body->items[body->len - 1]);
    body->len--;
  }
}

static void c_comment_body_trim_edges(StrVec *body, int trim_first,
                                      int trim_last) {
  if (!body)
    return;
  if (trim_first && body->len > 0 && body->items[0][0] == '\0') {
    free(body->items[0]);
    memmove(body->items, body->items + 1,
            (body->len - 1) * sizeof(body->items[0]));
    body->len--;
  }
  if (trim_last && body->len > 0 && body->items[body->len - 1][0] == '\0') {
    free(body->items[--body->len]);
  }
}

static int c_comment_block(const char *src, size_t n, size_t start,
                           size_t *next, StrVec *body) {
  const char *open = src + start;
  const char *close = strstr(open + 2, "*/");
  if (!close)
    return 0;
  const char *line_end = memchr(close + 2, '\n', n - (size_t)(close + 2 - src));
  const char *tail = line_end ? line_end : src + n;
  for (const char *p = close + 2; p < tail; p++)
    if (*p != ' ' && *p != '\t' && *p != '\r')
      return 0;
  const char *body_start = open + 2;
  while (*body_start == ' ' || *body_start == '\t')
    body_start++;
  const char *body_end = close;
  while (body_end > body_start && (body_end[-1] == ' ' || body_end[-1] == '\t'))
    body_end--;
  c_comment_body_append(body, open + 2, close);
  c_comment_body_trim_edges(body, *body_start == '\n',
                            body_end > body_start && body_end[-1] == '\n');
  *next = line_end ? (size_t)(line_end + 1 - src) : n;
  return 1;
}

static int c_comment_group(const char *src, size_t n, size_t start,
                           size_t *next, char **indent_out, StrVec *body) {
  size_t line_end = start;
  while (line_end < n && src[line_end] != '\n')
    line_end++;
  size_t indent_len = 0;
  while (start + indent_len < line_end &&
         (src[start + indent_len] == ' ' || src[start + indent_len] == '\t'))
    indent_len++;
  const char *trimmed = src + start + indent_len;
  if ((size_t)(line_end - (size_t)(trimmed - src)) < 2 ||
      (strncmp(trimmed, "//", 2) != 0 && strncmp(trimmed, "/*", 2) != 0))
    return 0;

  char *indent = (char *)malloc(indent_len + 1);
  if (!indent)
    return 0;
  memmove(indent, src + start, indent_len);
  indent[indent_len] = '\0';
  size_t cursor = start + indent_len;
  if (strncmp(trimmed, "//", 2) == 0) {
    c_comment_body_push(body, trimmed + 2,
                        line_end - (size_t)(trimmed + 2 - src));
    cursor = line_end < n ? line_end + 1 : n;
  } else if (!c_comment_block(src, n, cursor, &cursor, body)) {
    free(indent);
    return 0;
  }

  while (cursor < n) {
    size_t next_line_end = cursor;
    while (next_line_end < n && src[next_line_end] != '\n')
      next_line_end++;
    size_t next_indent_len = 0;
    while (cursor + next_indent_len < next_line_end &&
           (src[cursor + next_indent_len] == ' ' ||
            src[cursor + next_indent_len] == '\t'))
      next_indent_len++;
    const char *next_trimmed = src + cursor + next_indent_len;
    size_t next_len = next_line_end - (size_t)(next_trimmed - src);
    if (next_len < 2)
      break;
    if (strncmp(next_trimmed, "//", 2) == 0) {
      c_comment_body_push(body, next_trimmed + 2, next_len - 2);
      cursor = next_line_end < n ? next_line_end + 1 : n;
      continue;
    }
    if (strncmp(next_trimmed, "/*", 2) == 0) {
      size_t after = cursor + next_indent_len;
      if (!c_comment_block(src, n, after, &after, body))
        break;
      cursor = after;
      continue;
    }
    break;
  }

  *indent_out = indent;
  *next = cursor;
  return 1;
}

static int c_define_directive(const char *line, size_t len) {
  size_t pos = 0;
  while (pos < len && (line[pos] == ' ' || line[pos] == '\t'))
    pos++;
  if (pos == len || line[pos++] != '#')
    return 0;
  while (pos < len && (line[pos] == ' ' || line[pos] == '\t'))
    pos++;
  static const char define[] = "define";
  if (len - pos < sizeof(define) - 1 ||
      memcmp(line + pos, define, sizeof(define) - 1) != 0)
    return 0;
  pos += sizeof(define) - 1;
  return pos == len || !(isalnum((unsigned char)line[pos]) || line[pos] == '_');
}

static size_t c_macro_prefix_len(const char *line, size_t len,
                                 int continuation) {
  size_t prefix = continuation ? len - 1 : len;
  while (prefix && (line[prefix - 1] == ' ' || line[prefix - 1] == '\t'))
    prefix--;
  return prefix;
}

static void c_append_spaces(char **out, size_t *out_len, size_t *out_cap,
                            size_t count) {
  for (size_t i = 0; i < count; i++)
    buf_append_char(out, out_len, out_cap, ' ');
}

/*
 * Align the backslashes in physical lines of #define replacement lists.
 * Only trailing backslashes followed immediately by a newline are changed;
 * all other preprocessing directives and source bytes are preserved. Padding
 * is only ever added: a block that is already aligned at a wider column keeps
 * its layout, so tidy does not reflow unrelated multi-line macros.
 */
static char *c_align_macro_continuations(const char *in) {
  size_t n = strlen(in), out_len = 0, out_cap = 0, pos = 0;
  char *out = NULL;
  while (pos < n) {
    size_t line_end = pos;
    while (line_end < n && in[line_end] != '\n')
      line_end++;
    size_t content_end = line_end;
    if (content_end > pos && in[content_end - 1] == '\r')
      content_end--;
    if (!c_define_directive(in + pos, content_end - pos) ||
        content_end == pos || in[content_end - 1] != '\\' || line_end == n) {
      size_t copy_end = line_end < n ? line_end + 1 : line_end;
      for (size_t i = pos; i < copy_end; i++)
        buf_append_char(&out, &out_len, &out_cap, in[i]);
      pos = copy_end;
      continue;
    }

    size_t block_end = pos;
    size_t max_prefix = 0;
    size_t max_column = 0;
    int valid_block = 1;
    for (;;) {
      line_end = block_end;
      while (line_end < n && in[line_end] != '\n')
        line_end++;
      content_end = line_end;
      int has_cr = content_end > block_end && in[content_end - 1] == '\r';
      if (has_cr)
        content_end--;
      int continuation = content_end > block_end && in[content_end - 1] == '\\';
      if (continuation && line_end == n) {
        valid_block = 0;
        break;
      }
      size_t prefix = c_macro_prefix_len(in + block_end,
                                         content_end - block_end, continuation);
      if (prefix > max_prefix)
        max_prefix = prefix;
      if (continuation) {
        size_t column = (content_end - block_end) - 1;
        if (column > max_column)
          max_column = column;
      }
      block_end = line_end < n ? line_end + 1 : line_end;
      if (!continuation)
        break;
    }
    if (!valid_block) {
      size_t copy_end = line_end < n ? line_end + 1 : line_end;
      for (size_t i = pos; i < copy_end; i++)
        buf_append_char(&out, &out_len, &out_cap, in[i]);
      pos = copy_end;
      continue;
    }

    size_t align_column =
        max_prefix + 1 > max_column ? max_prefix + 1 : max_column;
    size_t macro_pos = pos;
    while (macro_pos < block_end) {
      line_end = macro_pos;
      while (line_end < block_end && in[line_end] != '\n')
        line_end++;
      content_end = line_end;
      if (content_end > macro_pos && in[content_end - 1] == '\r')
        content_end--;
      int continuation = content_end > macro_pos && in[content_end - 1] == '\\';
      if (continuation) {
        size_t prefix =
            c_macro_prefix_len(in + macro_pos, content_end - macro_pos, 1);
        for (size_t i = macro_pos; i < macro_pos + prefix; i++)
          buf_append_char(&out, &out_len, &out_cap, in[i]);
        c_append_spaces(&out, &out_len, &out_cap, align_column - prefix);
        buf_append_char(&out, &out_len, &out_cap, '\\');
        if (content_end < line_end)
          buf_append_char(&out, &out_len, &out_cap, '\r');
      } else {
        for (size_t i = macro_pos; i < line_end; i++)
          buf_append_char(&out, &out_len, &out_cap, in[i]);
      }
      if (line_end < block_end)
        buf_append_char(&out, &out_len, &out_cap, '\n');
      macro_pos = line_end < block_end ? line_end + 1 : line_end;
    }
    pos = block_end;
  }
  if (!out)
    return strdup("");
  out[out_len] = '\0';
  return out;
}

static int c_has_file_header_comment(const char *src) {
  if (!src)
    return 0;
  const unsigned char *p = (const unsigned char *)src;
  if (strncmp(src, "\xef\xbb\xbf", 3) == 0)
    p += 3;
  while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')
    p++;
  return p[0] == '/' && (p[1] == '*' || p[1] == '/');
}

static size_t c_first_difference_line(const char *a, const char *b) {
  size_t line = 1;
  while (*a && *b && *a == *b) {
    if (*a == '\n')
      line++;
    a++;
    b++;
  }
  return line;
}

static char *format_c_text(const char *in) {
  size_t n = strlen(in), out_len = 0, out_cap = 0;
  char *out = NULL;
  size_t pos = 0;
  size_t pending_blank = 0;
  while (pos < n) {
    char *indent = NULL;
    StrVec body = {0};
    size_t next = pos;
    if (c_comment_group(in, n, pos, &next, &indent, &body)) {
      c_comment_tidy(&body);
      if (body.len) {
        if (pending_blank) {
          buf_append_char(&out, &out_len, &out_cap, '\n');
          pending_blank = 0;
        }
        buf_append_str(&out, &out_len, &out_cap, indent);
        buf_append_str(&out, &out_len, &out_cap, "/*\n");
        for (size_t i = 0; i < body.len; i++) {
          buf_append_str(&out, &out_len, &out_cap, indent);
          buf_append_str(&out, &out_len, &out_cap, " *");
          if (body.items[i][0]) {
            buf_append_char(&out, &out_len, &out_cap, ' ');
            buf_append_str(&out, &out_len, &out_cap, body.items[i]);
          }
          buf_append_char(&out, &out_len, &out_cap, '\n');
        }
        buf_append_str(&out, &out_len, &out_cap, indent);
        buf_append_str(&out, &out_len, &out_cap, " */\n");
      }
      free(indent);
      sv_free(&body);
      pos = next;
      continue;
    }
    size_t line_end = pos;
    while (line_end < n && in[line_end] != '\n')
      line_end++;
    if (pos == line_end) {
      pending_blank++;
    } else {
      int only_ws = 1;
      for (size_t i = pos; i < line_end; i++)
        if (in[i] != ' ' && in[i] != '\t')
          only_ws = 0;
      if (only_ws) {
        pending_blank++;
      } else {
        if (pending_blank) {
          buf_append_char(&out, &out_len, &out_cap, '\n');
          pending_blank = 0;
        }
        for (size_t i = pos; i < line_end; i++)
          buf_append_char(&out, &out_len, &out_cap, in[i]);
        if (line_end < n)
          buf_append_char(&out, &out_len, &out_cap, '\n');
      }
    }
    pos = line_end < n ? line_end + 1 : n;
  }
  if (pending_blank && out_len) {
    buf_append_char(&out, &out_len, &out_cap, '\n');
  }
  if (!out)
    out = strdup("");
  if (!out)
    return NULL;
  out[out_len] = '\0';
  char *aligned = c_align_macro_continuations(out);
  free(out);
  return aligned;
}

static size_t fmt_diff_line_count(const char *text) {
  if (!text || !*text)
    return 0;
  size_t lines = 1;
  for (const char *p = text; *p; ++p)
    if (*p == '\n')
      lines++;
  if (text[strlen(text) - 1] == '\n')
    lines--;
  return lines;
}

static void fmt_emit_diff_lines(char prefix, const char *text) {
  if (!text || !*text)
    return;
  const char *p = text;
  while (*p) {
    const char *end = strchr(p, '\n');
    size_t len = end ? (size_t)(end - p) : strlen(p);
    putchar(prefix);
    if (len)
      fwrite(p, 1, len, stdout);
    putchar('\n');
    if (!end)
      break;
    p = end + 1;
  }
}

static void fmt_emit_unified_diff(const char *path, const char *before,
                                  const char *after) {
  size_t old_lines = fmt_diff_line_count(before);
  size_t new_lines = fmt_diff_line_count(after);
  printf("--- %s\n+++ %s\n@@ -1,%zu +1,%zu @@\n", path, path, old_lines,
         new_lines);
  fmt_emit_diff_lines('-', before);
  fmt_emit_diff_lines('+', after);
}

static void tidy_c_block(const char *in, size_t pos, const char *open,
                         const char *close, char **out, size_t *out_len,
                         size_t *out_cap);

/*
 * Tidy-only pass for C-family files (headers, .cc, .cpp, ...). Mirrors the
 * reference python cleaner: comments are cleaned in place, preserving layout.
 * Single-line decorative headings stay on one line (the slashes are dropped,
 * the drawn dashes are stripped); ordinary single-line comments are
 * untouched. Multi-line blocks that contain decorative rows (separators /
 * drawn headings) are canonicalized into opening-slash / ' * ' / closing-slash
 * form; ordinary multi-line blocks are otherwise copied byte-for-byte
 * (rstripped). Runs of 2+ blank lines collapse to a single blank line.
 */
static char *tidy_c_text(const char *in) {
  size_t n = strlen(in), out_len = 0, out_cap = 0;
  char *out = NULL;
  size_t pos = 0;
  while (pos < n) {
    const char *open = strstr(in + pos, "/*");
    if (!open)
      break;
    const char *close = strstr(open + 2, "*/");
    if (!close) {
      for (size_t i = pos; i < n; i++)
        buf_append_char(&out, &out_len, &out_cap, in[i]);
      pos = n;
      break;
    }
    /*
     * Is this a single-line comment (no newline between markers)?
     */
    const char *nl = memchr(open + 2, '\n', (size_t)(close - (open + 2)));
    if (nl) {
      tidy_c_block(in, pos, open, close, &out, &out_len, &out_cap);
      pos = (size_t)(close + 2 - in);
      continue;
    }
    const char *inner = open + 2;
    const char *inner_end = close;
    while (inner < inner_end && (*inner == ' ' || *inner == '\t'))
      inner++;
    while (inner_end > inner && (inner_end[-1] == ' ' || inner_end[-1] == '\t'))
      inner_end--;
    size_t content_len = (size_t)(inner_end - inner);
    char *content_tmp = (char *)malloc(content_len + 1);
    if (!content_tmp)
      return NULL;
    memmove(content_tmp, inner, content_len);
    content_tmp[content_len] = '\0';
    int drop_comment = !content_len || c_tidy_separator_only(content_tmp);
    char *title = NULL;
    int is_heading = drop_comment ? 0 : c_tidy_heading(content_tmp, &title);
    if (drop_comment) {
      /*
       * Empty or all-decoration comment: drop it, keep surrounding text.
       */
      free(content_tmp);
      for (size_t i = pos; i < (size_t)(open - in); i++)
        buf_append_char(&out, &out_len, &out_cap, in[i]);
      pos = (size_t)(close + 2 - in);
      continue;
    }
    if (is_heading) {
      /*
       * Decorative heading on a single line stays compact.
       */
      free(content_tmp);
      for (size_t i = pos; i < (size_t)(open - in); i++)
        buf_append_char(&out, &out_len, &out_cap, in[i]);
      buf_append_str(&out, &out_len, &out_cap, "/* ");
      buf_append_str(&out, &out_len, &out_cap, title);
      buf_append_str(&out, &out_len, &out_cap, " */");
      free(title);
    } else {
      /*
       * Ordinary single-line comment: keep byte-for-byte.
       */
      free(content_tmp);
      for (size_t i = pos; i < (size_t)(close + 2 - in); i++)
        buf_append_char(&out, &out_len, &out_cap, in[i]);
    }
    pos = (size_t)(close + 2 - in);
  }
  if (pos < n) {
    for (size_t i = pos; i < n; i++)
      buf_append_char(&out, &out_len, &out_cap, in[i]);
  }
  /*
   * Collapse runs of 2+ blank lines to a single blank line (python parity).
   */
  size_t c_len = 0, c_cap = 0;
  char *collapsed = NULL;
  size_t line = 0;
  size_t pending = 0;
  while (line < out_len) {
    size_t end = line;
    while (end < out_len && out[end] != '\n')
      end++;
    int blank = 1;
    for (size_t i = line; i < end; i++) {
      if (out[i] != ' ' && out[i] != '\t') {
        blank = 0;
        break;
      }
    }
    if (blank) {
      pending++;
    } else {
      if (pending && c_len) {
        buf_append_char(&collapsed, &c_len, &c_cap, '\n');
      }
      pending = 0;
      for (size_t i = line; i < end; i++)
        buf_append_char(&collapsed, &c_len, &c_cap, out[i]);
      if (end < out_len)
        buf_append_char(&collapsed, &c_len, &c_cap, '\n');
    }
    line = end < out_len ? end + 1 : out_len;
  }
  if (pending && c_len) {
    buf_append_char(&collapsed, &c_len, &c_cap, '\n');
  }
  free(out);
  if (!collapsed)
    collapsed = strdup("");
  if (!collapsed)
    return NULL;
  collapsed[c_len] = '\0';
  char *aligned = c_align_macro_continuations(collapsed);
  free(collapsed);
  return aligned;
}

/*
 * Clean a multi-line C comment block, emitting bytes starting at `pos`.
 * Block contains no decorative rows -> byte-for-byte copy (rstripped).
 * Contains separator rows or drawn headings -> canonical multiline form,
 * separator rows dropped, headings normalized, emptied blocks deleted.
 */
static void tidy_c_block(const char *in, size_t pos, const char *open,
                         const char *close, char **out, size_t *out_len,
                         size_t *out_cap) {
  const char *block_end = close + 2;

  /*
   * Find the start of the line containing the comment.
   */
  const char *b = open;
  while (b > in && b[-1] != '\n' && b[-1] != '\r')
    b--;
  const char *line_start = b;
  if (line_start < in + pos)
    line_start = in + pos;
  int begins_line = 1;
  for (const char *q = line_start; q < open; q++) {
    if (*q != ' ' && *q != '\t') {
      begins_line = 0;
      break;
    }
  }
  size_t indent_len = begins_line ? (size_t)(open - line_start) : 0;

  int decorative = 0;
  const char *p = open + 2;
  while (p < close) {
    const char *nl = memchr(p, '\n', (size_t)(close - p));
    const char *lend = nl ? nl : close;
    size_t begin = 0;
    while (begin < (size_t)(lend - p) && (p[begin] == ' ' || p[begin] == '\t'))
      begin++;
    const char *content = p + begin;
    size_t content_len = (size_t)(lend - content);
    if (begin < (size_t)(lend - p) && content[0] == '*') {
      size_t c = 1;
      if (c < content_len && content[c] == ' ')
        c++;
      content += c;
      content_len -= c;
    }
    size_t t = content_len;
    while (t > 0 && (content[t - 1] == ' ' || content[t - 1] == '\t'))
      t--;
    content_len = t;
    if (content_len) {
      char *tmp = (char *)malloc(content_len + 1);
      if (!tmp)
        return;
      memmove(tmp, content, content_len);
      tmp[content_len] = '\0';
      char *heading = NULL;
      if (c_tidy_separator_only(tmp) || c_tidy_heading(tmp, &heading))
        decorative = 1;
      free(tmp);
      free(heading);
    }
    p = nl ? nl + 1 : close;
  }
  if (!decorative) {
    /*
     * Non-decorative multi-line block: copy verbatim (rstrip lines).
     */
    for (const char *s = in + pos; s < line_start; s++)
      buf_append_char(out, out_len, out_cap, *s);
    p = line_start;
    while (p < block_end) {
      const char *nl = memchr(p, '\n', (size_t)(block_end - p));
      const char *lend = nl ? nl : block_end;
      size_t t = (size_t)(lend - p);
      while (t > 0 && (p[t - 1] == ' ' || p[t - 1] == '\t'))
        t--;
      for (size_t i = 0; i < t; i++)
        buf_append_char(out, out_len, out_cap, p[i]);
      if (nl)
        buf_append_char(out, out_len, out_cap, '\n');
      p = nl ? nl + 1 : block_end;
    }
    return;
  }
  {
    StrVec body = {0};
    c_comment_body_append(&body, open + 2, close);
    c_comment_tidy(&body);
    char *ind = (char *)malloc(indent_len + 1);
    if (!ind) {
      sv_free(&body);
      return;
    }
    memmove(ind, line_start, indent_len);
    ind[indent_len] = '\0';
    /*
     * Preserve code between `pos` and the comment's line start.
     */
    for (const char *s = in + pos; s < line_start; s++)
      buf_append_char(out, out_len, out_cap, *s);
    /*
     * Preserve any code that precedes the comment on the same line.
     */
    if (!begins_line)
      for (const char *s = line_start; s < open; s++)
        buf_append_char(out, out_len, out_cap, *s);
    if (body.len) {
      buf_append_str(out, out_len, out_cap, ind);
      buf_append_str(out, out_len, out_cap, "/*\n");
      for (size_t i = 0; i < body.len; i++) {
        buf_append_str(out, out_len, out_cap, ind);
        buf_append_str(out, out_len, out_cap, " *");
        if (body.items[i][0]) {
          buf_append_char(out, out_len, out_cap, ' ');
          buf_append_str(out, out_len, out_cap, body.items[i]);
        }
        buf_append_char(out, out_len, out_cap, '\n');
      }
      buf_append_str(out, out_len, out_cap, ind);
      buf_append_str(out, out_len, out_cap, " */\n");
    }
    free(ind);
    sv_free(&body);
  }
}

static int is_c_family(const char *p) {
  return nyt_ends_with(p, ".c") || nyt_ends_with(p, ".cc") ||
         nyt_ends_with(p, ".cpp") || nyt_ends_with(p, ".cxx") ||
         nyt_ends_with(p, ".h") || nyt_ends_with(p, ".hh") ||
         nyt_ends_with(p, ".hpp") || nyt_ends_with(p, ".hxx");
}

static int format_file_mode(const char *path, int *changed, int write_back,
                            int show_diff) {
  *changed = 0;
  size_t n = 0;
  char *before = ny_read_file_raw(path, &n);
  if (!before)
    return 0;
  char *norm = NULL;
  if (!is_ny(path))
    normalize_line_endings(before, &norm);
  if (!is_ny(path) && !norm) {
    free(before);
    return 0;
  }
  char *after = NULL;
  if (is_ny(path))
    after = format_ny_text(before);
  else if (is_c_family(path)) {
    if (nyt_ends_with(path, ".c"))
      after = format_c_text(norm);
    else
      after = tidy_c_text(norm);
  } else
    after = strdup(norm);
  free(norm);
  if (!after) {
    free(before);
    return 0;
  }
  if (strcmp(before, after) != 0) {
    if (show_diff)
      fmt_emit_unified_diff(path, before, after);
    if (write_back && ny_write_file(path, after, strlen(after)) != 0) {
      free(before);
      free(after);
      return 0;
    }
    *changed = 1;
  }
  free(before);
  free(after);
  return 1;
}

static int format_file(const char *path, int *changed) {
  return format_file_mode(path, changed, 1, 0);
}

static int format_file_diff(const char *path, int *changed, int apply) {
  return format_file_mode(path, changed, apply, 1);
}

typedef struct {
  int line;
  int col;
  int net;
  char ctx[160];
} Swallow;

static void fmt_brace_report(FILE *out, const char *path, const Swallow *sw,
                             int real_swallows, int stack_depth, int extra) {
  fprintf(out, "\n%sISSUE%s %s\n", nyt_clr(NYT_RED), nyt_clr(NYT_RESET), path);
  if (real_swallows > 0) {
    fprintf(out, "  %s%d%s semicolon-swallow bug(s):\n", nyt_clr(NYT_YELLOW),
           real_swallows, nyt_clr(NYT_RESET));
    for (int i = 0; i < real_swallows && i < 6; i++)
      fprintf(out, "    %sline %d:%d%s hides %d '}'  %s\n", nyt_clr(NYT_CYAN),
             sw[i].line, sw[i].col, nyt_clr(NYT_RESET), sw[i].net, sw[i].ctx);
  }
  if (stack_depth > 0)
    fprintf(out, "  %s%d%s unclosed '{'\n", nyt_clr(NYT_YELLOW), stack_depth,
           nyt_clr(NYT_RESET));
  if (extra > 0)
    fprintf(out, "  %s%d%s extra '}'\n", nyt_clr(NYT_YELLOW), extra,
           nyt_clr(NYT_RESET));
}

static int brace_check_file(const char *path, int fix, int verbose,
                            int *has_issue) {
  *has_issue = 0;
  size_t n = 0;
  char *txt = ny_read_file_raw(path, &n);
  if (!txt)
    return 0;
  int line = 1, col = 1;
  int quote = 0, esc = 0, in_comment = 0, in_block_comment = 0;
  int paren_depth = 0;
  int stack_depth = 0;
  int extra = 0;
  Swallow sw[64];
  int sw_n = 0;

  for (size_t i = 0; i < n; i++) {
    char ch = txt[i];
    if (ch == '\n') {
      in_comment = 0;
      line++;
      col = 1;
      continue;
    }
    if (in_block_comment) {
      if (ch == '}' && i + 1 < n && txt[i + 1] == ';') {
        in_block_comment = 0;
        i++;
        col += 2;
        continue;
      }
      col++;
      continue;
    }
    if (in_comment) {
      col++;
      continue;
    }
    if (quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      col++;
      continue;
    }
    if (ch == '"' || ch == '\'') {
      quote = ch;
      col++;
      continue;
    }
    if (ch == ';' && paren_depth == 0 && i + 1 < n && txt[i + 1] == '{') {
      in_block_comment = 1;
      i++;
      col += 2;
      continue;
    }
    if (ch == ';' && paren_depth == 0) {
      int opens = 0, closes = 0;
      size_t j = i + 1;
      for (; j < n && txt[j] != '\n'; j++) {
        if (txt[j] == '{')
          opens++;
        else if (txt[j] == '}')
          closes++;
      }
      int net = closes - opens;
      if (net > 0 && sw_n < (int)(sizeof(sw) / sizeof(sw[0]))) {
        sw[sw_n].line = line;
        sw[sw_n].col = col;
        sw[sw_n].net = net;
        int k = 0;
        for (size_t t = i + 1;
             t < n && txt[t] != '\n' && k < (int)sizeof(sw[sw_n].ctx) - 1; t++)
          sw[sw_n].ctx[k++] = txt[t];
        sw[sw_n].ctx[k] = '\0';
        sw_n++;
      }
      in_comment = 1;
      col++;
      continue;
    }
    if (ch == '(')
      paren_depth++;
    else if (ch == ')' && paren_depth > 0)
      paren_depth--;
    if (ch == '{')
      stack_depth++;
    else if (ch == '}') {
      if (stack_depth > 0)
        stack_depth--;
      else
        extra++;
    }
    col++;
  }

  int real_swallows = (stack_depth || extra) ? sw_n : 0;
  if (!(stack_depth || extra || real_swallows)) {
    if (verbose)
      printf("  %sOK%s %s\n", nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET), path);
    free(txt);
    return 1;
  }

  *has_issue = 1;
  FILE *batch = !fix && n == strlen(txt) ? ny_read_begin() : NULL;
  FILE *reference = batch ? tmpfile() : NULL;
  char *validated = NULL;
  if (reference) {
    fmt_brace_report(reference, path, sw, real_swallows, stack_depth, extra);
    if (ny_read_field(batch, txt) && ny_read_field(batch, path) &&
        ny_read_field(batch, nyt_clr(NYT_RED)) &&
        ny_read_field(batch, nyt_clr(NYT_YELLOW)) &&
        ny_read_field(batch, nyt_clr(NYT_CYAN)) &&
        ny_read_field(batch, nyt_clr(NYT_RESET)))
      validated = ny_read_verified(batch, "fmt-diagnostic", reference);
    fclose(reference);
  }
  if (batch)
    fclose(batch);
  if (validated) {
    puts(validated);
    free(validated);
  } else {
    fmt_brace_report(stdout, path, sw, real_swallows, stack_depth, extra);
  }

  if (fix && real_swallows > 0) {
    char *fixed = strdup(txt);
    if (fixed) {
      int l = 1;
      for (size_t i = 0; fixed[i]; i++) {
        int target = 0;
        for (int s = 0; s < real_swallows; s++) {
          if (sw[s].line == l) {
            target = 1;
            break;
          }
        }
        if (target) {
          int q = 0, e = 0;
          for (size_t j = i; fixed[j] && fixed[j] != '\n'; j++) {
            char ch = fixed[j];
            if (ny_scan_ctx_step(&q, &e, ch))
              continue;
            if (ch == '"' || ch == '\'') {
              q = ch;
              continue;
            }
            if (ch == ';') {
              memmove(fixed + j, fixed + j + 1, strlen(fixed + j + 1) + 1);
              break;
            }
          }
        }
        while (fixed[i] && fixed[i] != '\n')
          i++;
        if (!fixed[i])
          break;
        l++;
      }
      if (strcmp(fixed, txt) != 0) {
        ny_write_file(path, fixed, strlen(fixed));
        printf("  %sfixed%s semicolon removed\n", nyt_clr(NYT_GREEN),
               nyt_clr(NYT_RESET));
      }
      free(fixed);
    }
  }
  free(txt);
  return 1;
}

typedef struct {
  char name[128];
  char file[PATH_MAX];
  int line;
  int end_line;
  int is_private;
  int is_method;
  int has_doc;
  int is_c;
  int untyped_params;
  int missing_return;
  int type_inferred_intent;
  char params[NY_PARAM_BUF_SZ];
  char sig[NY_PARAM_BUF_SZ];
} Fn;

typedef struct {
  Fn *items;
  size_t len;
  size_t cap;
} FnVec;

#define DEFINE_VEC_PUSH(name, VecType, ItemType, initial_cap) \
  static void name(VecType *v, const ItemType *item) {        \
    VEC_GROW_OR(v, initial_cap, return);                      \
    v->items[v->len++] = *item;                               \
  }

DEFINE_VEC_PUSH(fv_push, FnVec, Fn, 128)

/*
 * Function vectors are built in sorted file order.  Use that ordering to
 * restrict per-file passes to their contiguous slice instead of comparing
 * every function against every scanned file.
 */
static void fn_file_range(const FnVec *fns, const char *path, size_t *first,
                          size_t *end) {
  size_t lo = 0, hi = fns ? fns->len : 0;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (strcmp(fns->items[mid].file, path) < 0)
      lo = mid + 1;
    else
      hi = mid;
  }
  *first = lo;
  hi = fns ? fns->len : 0;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (strcmp(fns->items[mid].file, path) <= 0)
      lo = mid + 1;
    else
      hi = mid;
  }
  *end = lo;
}

static int cmp_fn_file_name_line(const void *a, const void *b) {
  const Fn *fa = *(Fn *const *)a;
  const Fn *fb = *(Fn *const *)b;
  int c = strcmp(fa->file, fb->file);
  if (c)
    return c;
  c = strcmp(fa->name, fb->name);
  if (c)
    return c;
  c = strcmp(fa->sig, fb->sig);
  if (c)
    return c;
  return fa < fb ? -1 : fa > fb;
}

static int ny_fn_has_type_infer_audit_directive(StrVec *lines, size_t fn_idx) {
  if (!lines || fn_idx == 0)
    return 0;
  int checked = 0;
  for (size_t i = fn_idx; i > 0 && checked < 4; --i) {
    const char *line = lines->items[i - 1];
    while (line && isspace((unsigned char)*line))
      line++;
    if (!line || !*line)
      continue;
    if (strncmp(line, ";;", 2) != 0 && strncmp(line, "//", 2) != 0)
      break;
    checked++;
    if (strstr(line, "audit: infer") || strstr(line, "hm: infer") ||
        strstr(line, "type: infer") || strstr(line, "type-infer"))
      return 1;
  }
  return 0;
}

DEFINE_VEC_PUSH(fpv_push, FilePressureVec, FilePressure, 128)
#undef DEFINE_VEC_PUSH

static void fpress_push(FunctionPressureVec *v, const FunctionPressure *f) {
  VEC_GROW_OR(v, 256, return);
  v->items[v->len++] = *f;
}

static inline uint64_t callseq_fnv1a(const char *s) {
  uint64_t h = UINT64_C(14695981039346656037);
  if (!s)
    return h;
  while (*s) {
    h ^= (uint8_t)*s++;
    h *= UINT64_C(1099511628211);
  }
  return h;
}

static void callseq_rehash(CallSeqVec *v, size_t new_cap) {
  uint32_t *nb = (uint32_t *)calloc(new_cap, sizeof(uint32_t));
  if (!nb)
    return;
  free(v->buckets);
  v->buckets = nb;
  v->bucket_cap = new_cap;
  size_t mask = new_cap - 1;
  for (size_t i = 0; i < v->len; i++) {
    uint64_t h = callseq_fnv1a(v->items[i].seq);
    size_t slot = (size_t)(h & mask);
    while (v->buckets[slot] != 0) {
      slot = (slot + 1) & mask;
    }
    v->buckets[slot] = (uint32_t)(i + 1);
  }
}

static void callseq_push(CallSeqVec *v, const char *seq, const char *file,
                         int line) {
  if (!seq)
    seq = "";
  if (v->bucket_cap == 0) {
    callseq_rehash(v, 4096);
  }
  if (v->bucket_cap > 0) {
    size_t mask = v->bucket_cap - 1;
    uint64_t h = callseq_fnv1a(seq);
    size_t slot = (size_t)(h & mask);
    while (v->buckets[slot] != 0) {
      uint32_t idx = v->buckets[slot] - 1;
      if (strcmp(v->items[idx].seq, seq) == 0) {
        v->items[idx].count++;
        return;
      }
      slot = (slot + 1) & mask;
    }
    VEC_GROW_OR(v, 128, return);
    size_t new_idx = v->len++;
    CallSeq *it = &v->items[new_idx];
    memset(it, 0, sizeof(*it));
    snprintf(it->seq, sizeof(it->seq), "%s", seq);
    snprintf(it->file, sizeof(it->file), "%s", file ? file : "");
    it->line = line;
    it->count = 1;

    v->buckets[slot] = (uint32_t)(new_idx + 1);
    if (v->len * 2 > v->bucket_cap) {
      callseq_rehash(v, v->bucket_cap * 2);
    }
    return;
  }
  for (size_t i = 0; i < v->len; i++) {
    if (strcmp(v->items[i].seq, seq) == 0) {
      v->items[i].count++;
      return;
    }
  }
  VEC_GROW_OR(v, 128, return);
  CallSeq *it = &v->items[v->len++];
  memset(it, 0, sizeof(*it));
  snprintf(it->seq, sizeof(it->seq), "%s", seq);
  snprintf(it->file, sizeof(it->file), "%s", file ? file : "");
  it->line = line;
  it->count = 1;
}

static int visual_len(const char *s) {
  int n = 0;
  for (; s && *s; s++)
    n += (*s == '\t') ? 3 : 1;
  return n;
}

static int has_trailing_ws(const char *s) {
  size_t n = strlen(s);
  while (n > 0 && (s[n - 1] == '\n' || s[n - 1] == '\r'))
    n--;
  return n > 0 && (s[n - 1] == ' ' || s[n - 1] == '\t');
}

static const char *find_outside_string(const char *line, const char *needle) {
  if (!line || !needle || !*needle)
    return NULL;
  size_t n = strlen(needle);
  int quote = 0, esc = 0;
  for (const char *p = line; *p; p++) {
    if (!quote && p[0] == '/' && p[1] == '/')
      break;
    if (quote) {
      if (esc)
        esc = 0;
      else if (*p == '\\')
        esc = 1;
      else if (*p == quote)
        quote = 0;
      continue;
    }
    if (*p == '"' || *p == '\'') {
      quote = *p;
      continue;
    }
    if (strncmp(p, needle, n) == 0)
      return p;
  }
  return NULL;
}

/*
 * Match a complete C identifier followed by a call delimiter. In particular,
 * allocation helpers such as asprintf are not calls to sprintf.
 */
static const char *find_c_call_outside_string(const char *line,
                                               const char *name) {
  const char *cursor = line;
  size_t length = strlen(name);
  while (cursor && *cursor) {
    const char *found = find_outside_string(cursor, name);
    if (!found)
      return NULL;
    const char *after = found + length;
    if ((found == line ||
         (!isalnum((unsigned char)found[-1]) && found[-1] != '_')) &&
        !isalnum((unsigned char)*after) && *after != '_') {
      while (isspace((unsigned char)*after))
        ++after;
      if (*after == '(')
        return found;
    }
    cursor = after;
  }
  return NULL;
}

static int parse_ny_fn_line(const char *line, char *name, size_t name_sz,
                            char *params, size_t params_sz) {
  const char *p = lstrip_ws(line);
  while (*p == '@') {
    while (*p && !isspace((unsigned char)*p))
      p++;
    while (*p == ' ' || *p == '\t')
      p++;
  }
  if (strncmp(p, "fn", 2) != 0 || !(p[2] == ' ' || p[2] == '\t'))
    return 0;
  p += 2;
  while (*p == ' ' || *p == '\t')
    p++;
  /*
   * `fn lemma name(...)` declares `name`; lemma is a modifier.
   */
  if (strncmp(p, "lemma", 5) == 0 &&
      (p[5] == ' ' || p[5] == '\t')) {
    p += 5;
    while (*p == ' ' || *p == '\t')
      p++;
  }
  if (!(isalpha((unsigned char)*p) || *p == '_'))
    return 0;
  size_t n = 0;
  while ((isalnum((unsigned char)*p) || *p == '_') && n + 1 < name_sz)
    name[n++] = *p++;
  name[n] = '\0';
  while (*p == ' ' || *p == '\t')
    p++;
  if (*p != '(')
    return 1;
  p++;
  n = 0;
  while (*p && *p != ')' && n + 1 < params_sz)
    params[n++] = *p++;
  params[n] = '\0';
  return 1;
}

static int ny_param_piece_typed(const char *a, const char *b) {
  int quote = 0, esc = 0, depth = 0;
  const char *end = b;
  while (a < b && isspace((unsigned char)*a))
    a++;
  while (b > a && isspace((unsigned char)b[-1]))
    b--;
  while (a < b && *a == '.')
    a++;
  for (const char *p = a; p < b; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '(' || ch == '[' || ch == '{' || ch == '<') {
      depth++;
      continue;
    }
    if (ch == ')' || ch == ']' || ch == '}' || ch == '>') {
      if (depth > 0)
        depth--;
      continue;
    }
    if (ch == ':' && depth == 0)
      return 1;
    if (ch == '=' && depth == 0) {
      end = p;
      break;
    }
  }
  int words = 0;
  for (const char *p = a; p < end;) {
    while (p < end && isspace((unsigned char)*p))
      p++;
    if (p >= end)
      break;
    while (p < end && (*p == '?' || *p == '*'))
      p++;
    if (!(isalpha((unsigned char)*p) || *p == '_'))
      break;
    words++;
    while (p < end && (isalnum((unsigned char)*p) || *p == '_'))
      p++;
    if (*p == '<') {
      int angle = 1;
      p++;
      while (p < end && angle > 0) {
        if (*p == '<')
          angle++;
        else if (*p == '>')
          angle--;
        p++;
      }
    }
    if (words >= 2)
      return 1;
  }
  return 0;
}

static int ny_params_untyped_count(const char *params) {
  int count = 0;
  int quote = 0, esc = 0, depth = 0;
  const char *start = params ? params : "";
  for (const char *p = start;; p++) {
    char ch = *p;
    int at_end = ch == '\0';
    if (!at_end && quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (!at_end && (ch == '"' || ch == '\'')) {
      quote = ch;
      continue;
    }
    if (!at_end && (ch == '(' || ch == '[' || ch == '{')) {
      depth++;
      continue;
    }
    if (!at_end && (ch == ')' || ch == ']' || ch == '}')) {
      if (depth > 0)
        depth--;
      continue;
    }
    if (!at_end && !(ch == ',' && depth == 0))
      continue;

    const char *a = start;
    const char *b = p;
    while (a < b && isspace((unsigned char)*a))
      a++;
    while (b > a && isspace((unsigned char)b[-1]))
      b--;
    if (b > a) {
      if ((size_t)(b - a) >= 3 && a[0] == '.' && a[1] == '.' && a[2] == '.') {
        if (at_end)
          break;
        start = p + 1;
        continue;
      }
      while (b > a && *a == '.')
        a++;
      if (!ny_param_piece_typed(a, b))
        count++;
    }
    if (at_end)
      break;
    start = p + 1;
  }
  return count;
}

/*
 * Parameter names are not part of an overload's identity: `int x` and
 * `int y` are the same signature, while `int x` and `str x` are distinct.
 * Keep a normalized type sequence for duplicate detection.
 */
static void ny_param_sig_append(char *out, size_t out_sz, const char *text,
                                size_t text_len) {
  size_t used = strlen(out);
  if (used > 0 && used + 1 < out_sz)
    out[used++] = ',';
  int pending_space = 0;
  for (size_t i = 0; i < text_len && used + 1 < out_sz; ++i) {
    unsigned char ch = (unsigned char)text[i];
    if (isspace(ch)) {
      pending_space = 1;
      continue;
    }
    if (pending_space && used > 0 && out[used - 1] != ',')
      out[used++] = ' ';
    pending_space = 0;
    out[used++] = (char)ch;
  }
  out[used] = '\0';
}

static void ny_params_signature(const char *params, char *out, size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  if (!params || !*params)
    return;
  const char *start = params;
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = params;; ++p) {
    char ch = *p;
    int at_end = ch == '\0';
    if (!at_end && ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (!at_end && (ch == '"' || ch == '\'')) {
      quote = ch;
      continue;
    }
    if (!at_end && (ch == '(' || ch == '[' || ch == '{' || ch == '<')) {
      depth++;
      continue;
    }
    if (!at_end && (ch == ')' || ch == ']' || ch == '}' || ch == '>')) {
      if (depth > 0)
        depth--;
      continue;
    }
    if (!at_end && !(ch == ',' && depth == 0))
      continue;

    const char *a = start;
    const char *b = p;
    while (a < b && isspace((unsigned char)*a))
      a++;
    while (b > a && isspace((unsigned char)b[-1]))
      b--;
    if (b > a) {
      if ((size_t)(b - a) >= 3 && a[0] == '.' && a[1] == '.' &&
          a[2] == '.') {
        ny_param_sig_append(out, out_sz, "...", 3);
      } else {
        /*
         * Drop a default value so `int x = 0` compares as `int`.
         */
        int q2 = 0, e2 = 0, d2 = 0;
        for (const char *q = a; q < b; ++q) {
          char c = *q;
          if (ny_scan_ctx_step(&q2, &e2, c))
            continue;
          if (c == '"' || c == '\'') {
            q2 = c;
            continue;
          }
          if (c == '(' || c == '[' || c == '{' || c == '<') {
            d2++;
            continue;
          }
          if (c == ')' || c == ']' || c == '}' || c == '>') {
            if (d2 > 0)
              d2--;
            continue;
          }
          if (c == '=' && d2 == 0) {
            b = q;
            break;
          }
        }
        while (b > a && isspace((unsigned char)b[-1]))
          b--;
        if (!ny_param_piece_typed(a, b)) {
          ny_param_sig_append(out, out_sz, "?", 1);
        } else {
          const char *type_a = a;
          const char *type_b = b;
          int q3 = 0, e3 = 0, d3 = 0;
          const char *colon = NULL;
          const char *last_ws = NULL;
          for (const char *q = a; q < b; ++q) {
            char c = *q;
            if (ny_scan_ctx_step(&q3, &e3, c))
              continue;
            if (c == '"' || c == '\'') {
              q3 = c;
              continue;
            }
            if (c == '(' || c == '[' || c == '{' || c == '<') {
              d3++;
              continue;
            }
            if (c == ')' || c == ']' || c == '}' || c == '>') {
              if (d3 > 0)
                d3--;
              continue;
            }
            if (d3 == 0 && c == ':')
              colon = q;
            else if (d3 == 0 && isspace((unsigned char)c))
              last_ws = q;
          }
          if (colon) {
            type_a = colon + 1;
            while (type_a < b && isspace((unsigned char)*type_a))
              type_a++;
          } else if (last_ws) {
            type_b = last_ws;
            while (type_b > type_a && isspace((unsigned char)type_b[-1]))
              type_b--;
          } else {
            type_b = type_a; /* only a name: untyped */
          }
          if (type_b > type_a)
            ny_param_sig_append(out, out_sz, type_a,
                                (size_t)(type_b - type_a));
          else
            ny_param_sig_append(out, out_sz, "?", 1);
        }
      }
    }
    if (at_end)
      break;
    start = p + 1;
  }
}

static int ny_fn_missing_return_type(const char *line) {
  const char *p = lstrip_ws(line);
  while (*p == '@') {
    while (*p && !isspace((unsigned char)*p))
      p++;
    while (*p == ' ' || *p == '\t')
      p++;
  }
  if (strncmp(p, "fn", 2) != 0 || !(p[2] == ' ' || p[2] == '\t'))
    return 0;
  const char *close = strrchr(p, ')');
  if (!close)
    return 1;
  for (const char *q = close + 1; *q; q++) {
    if (isspace((unsigned char)*q))
      continue;
    if (*q == ':')
      return 0;
    if (*q == '{')
      return 1;
    return 0;
  }
  return 1;
}

static void ny_collect_fn_signature(StrVec *lines, size_t idx, char *out,
                                    size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  if (!lines || idx >= lines->len)
    return;
  size_t used = 0;
  for (size_t j = idx; j < lines->len && j < idx + 64; j++) {
    const char *line = lstrip_ws(lines->items[j]);
    if (j > idx && (strncmp(line, "fn ", 3) == 0 || line[0] == '}'))
      break;
    size_t n = strlen(line);
    if (used > 0 && used + 1 < out_sz)
      out[used++] = ' ';
    if (n > out_sz - used - 1)
      n = out_sz - used - 1;
    memmove(out + used, line, n);
    used += n;
    out[used] = '\0';
    if (strncmp(line, "fn ", 3) == 0 && strstr(line, " as \""))
      break;
    if (find_outside_string(line, "{"))
      break;
  }
}

static int previous_doc_comment(StrVec *lines, size_t idx) {
  int scanned = 0;
  while (idx > 0 && scanned < 4) {
    idx--;
    const char *s = lstrip_ws(lines->items[idx]);
    if (!*s)
      break;
    if (strncmp(s, ";;", 2) == 0 || strncmp(s, "///", 3) == 0 ||
        strstr(s, "*/") || strstr(s, "/**"))
      return 1;
    if (s[0] != '@')
      break;
    scanned++;
  }
  return 0;
}

static int ny_fn_has_doc(StrVec *lines, size_t idx) {
  if (previous_doc_comment(lines, idx))
    return 1;
  size_t body_line = idx;
  const char *open = find_outside_string(lines->items[idx], "{");
  if (open) {
    ++open;
    while (*open && isspace((unsigned char)*open))
      ++open;
    if (*open == '"' || (*open == 'r' && open[1] == '"'))
      return 1;
  } else {
    size_t limit = idx + 24;
    for (size_t j = idx + 1; j < lines->len && j < limit; j++) {
      const char *s = lstrip_ws(lines->items[j]);
      if (!*s || strncmp(s, ";;", 2) == 0)
        continue;
      open = find_outside_string(s, "{");
      if (open) {
        body_line = j;
        ++open;
        while (*open && isspace((unsigned char)*open))
          ++open;
        if (*open == '"' || (*open == 'r' && open[1] == '"'))
          return 1;
        break;
      }
    }
  }
  for (size_t j = body_line + 1; j < lines->len && j < body_line + 8; j++) {
    const char *s = lstrip_ws(lines->items[j]);
    if (!*s || strncmp(s, ";;", 2) == 0)
      continue;
    return s[0] == '"' || (s[0] == 'r' && s[1] == '"');
  }
  return 0;
}

static int ny_fn_is_forwarding_wrapper(const char *line) {
  const char *open = find_outside_string(line, "{");
  if (!open)
    return 0;
  const char *close = strrchr(open + 1, '}');
  if (!close || close <= open)
    return 0;
  char body[1024];
  size_t n = (size_t)(close - open - 1);
  if (n >= sizeof(body))
    return 0;
  memmove(body, open + 1, n);
  body[n] = '\0';
  trim_trailing_ws(body);
  const char *p = lstrip_ws(body);
  if (starts_with_word(p, "return")) {
    p += 6;
    while (*p && isspace((unsigned char)*p))
      ++p;
  }
  if (!isalpha((unsigned char)*p) && *p != '_')
    return 0;
  while (isalnum((unsigned char)*p) || *p == '_')
    ++p;
  int saw_dot = 0;
  while (*p == '.') {
    saw_dot = 1;
    ++p;
    if (!isalpha((unsigned char)*p) && *p != '_')
      return 0;
    while (isalnum((unsigned char)*p) || *p == '_')
      ++p;
  }
  if (saw_dot && *p == '\0')
    return 1;
  if (*p != '(')
    return 0;
  int depth = 0, quote = 0, esc = 0;
  for (; *p; ++p) {
    if (quote) {
      if (esc)
        esc = 0;
      else if (*p == '\\')
        esc = 1;
      else if (*p == quote)
        quote = 0;
      continue;
    }
    if (*p == '"' || *p == '\'') {
      quote = *p;
      continue;
    }
    if (*p == '(')
      ++depth;
    else if (*p == ')') {
      --depth;
      if (depth == 0) {
        ++p;
        while (*p && isspace((unsigned char)*p))
          ++p;
        return *p == '\0';
      }
    }
  }
  return 0;
}

static int find_end_line(StrVec *lines, size_t start) {
  int depth = 0;
  for (size_t i = start; i < lines->len; i++) {
    int starts_close = 0;
    int d = count_brace_delta(lines->items[i], &starts_close);
    depth += d;
    if (depth <= 0 && i > start)
      return (int)i + 1;
  }
  return (int)lines->len;
}

static uint64_t fnv1a64_mem(const char *s, size_t n) {
  uint64_t h = 1469598103934665603ULL;
  for (size_t i = 0; i < n; i++) {
    h ^= (unsigned char)s[i];
    h *= 1099511628211ULL;
  }
  return h;
}

static char *dupe_join_lines(StrVec *lines, size_t start,
                             size_t end_inclusive) {
  if (!lines || start >= lines->len || end_inclusive < start)
    return NULL;
  size_t cap = 0, len = 0;
  char *buf = NULL;
  for (size_t i = start; i <= end_inclusive && i < lines->len; i++) {
    buf_append_str(&buf, &len, &cap, lines->items[i] ? lines->items[i] : "");
    buf_append_char(&buf, &len, &cap, '\n');
  }
  buf_append_char(&buf, &len, &cap, '\0');
  return buf;
}

static void analyze_file(const char *path, FnVec *fns, IssueVec *issues,
                         AnalyzeStats *stats) {
  size_t n = 0;
  char *txt = ny_read_file_raw(path, &n);
  if (!txt)
    return;
  StrVec lines = {0};
  split_lines_keep_empty(txt, &lines);

  int is_ny_file = nyt_ends_with(path, ".ny");
  int is_c_file = nyt_ends_with(path, ".c");
  int is_h_file = nyt_ends_with(path, ".h");
  int is_py_file = nyt_ends_with(path, ".py");
  int wants_public_docs = is_ny_file && path_is_std_lib_source(path);
  CScanFunctions c_functions = {0};
  if ((is_c_file || is_h_file) && !cscan_functions(txt, n, &c_functions)) {
    sv_free(&lines);
    free(txt);
    return;
  }
  stats->files++;
  stats->ny_files += is_ny_file;
  stats->c_files += is_c_file;
  stats->h_files += is_h_file;
  stats->py_files += is_py_file;

  int ny_impl_depth = 0;
  int ny_template_depth = 0;
  int ny_main_guard_depth = 0;
  int ny_layout_depth = 0;
  for (size_t i = 0; i < lines.len; i++) {
    const char *line = lines.items[i];
    int ln = (int)i + 1;
    const char *stripped = lstrip_ws(line);
    int starts_impl = is_ny_file && starts_with_word(stripped, "impl");
    int starts_template = is_ny_file && starts_with_ny_template_line(stripped);
    int starts_main_guard = is_ny_file && starts_with_main_guard(stripped);
    int starts_layout = is_ny_file && (starts_with_word(stripped, "@repr(c)") ||
        (starts_with_word(stripped, "struct") && !starts_with_word(stripped, "struct guard")));
    int in_layout = starts_layout || ny_layout_depth > 0;
    int in_impl = starts_impl || ny_impl_depth > 0;
    int in_template = starts_template || ny_template_depth > 0;
    int in_main_guard = starts_main_guard || ny_main_guard_depth > 0;
    if (!stats->hygiene_from_ny) {
      if (has_trailing_ws(line)) {
        stats->trailing_ws++;
        issue_push(issues, path, ln, (int)strlen(line), "NYFMT1100", "warning",
                   "trailing whitespace", "run ny-fmt on this file");
      }
      const char *tab = strchr(line, '\t');
      if (tab) {
        stats->tabs++;
        issue_push(issues, path, ln, (int)(tab - line) + 1, "NYFMT1101",
                   "warning", "tab indentation; use three spaces",
                   "ny-fmt expands tabs during formatting");
      }
    }
    if (!stats->hygiene_from_ny) {
      int line_width = visual_len(line);
      if (line_width > 120 &&
          !(is_ny_file && ny_long_line_is_compact_ok(line, line_width))) {
        stats->long_lines++;
        issue_push(issues, path, ln, 121, "NYFMT1102", "note",
                   "line exceeds 120 columns",
                   "split dense expressions or generated-looking declarations");
      }
    }
    if (!stats->hygiene_from_ny) {
      if (find_outside_string(line, "TO"
                                    "DO") ||
          find_outside_string(line, "FIX"
                                    "ME")) {
        stats->todos++;
        issue_push(issues, path, ln, 1, "NYFMT1200", "note",
                   "open "
                   "TO"
                   "DO/"
                   "FIX"
                   "ME marker",
                   "keep if intentional; otherwise resolve or move to docs");
      }
    }
    if (is_ny_file) {
      if (!stats->hygiene_from_ny) {
        int legacy_star_col = legacy_use_import_star_col(line);
        if (legacy_star_col >= 0) {
          issue_push(issues, path, ln, legacy_star_col + 1, "NYFMT1300", "note",
                     "legacy import spelling: use module *",
                     "prefer bare 'use module'; it already imports exported "
                     "names and keeps the module leaf alias");
        }
        int compact_list_col = compact_use_import_list_col(line);
        if (compact_list_col >= 0) {
          issue_push(issues, path, ln, compact_list_col + 1, "NYFMT1301",
                     "note", "missing space before import list",
                     "prefer 'use module (name)' so formatter, docs, and LSP "
                     "stay aligned");
        }
      }
      if (!stats->hygiene_from_ny) {
        int compact_scope_col = compact_control_scope_col(line);
        if (compact_scope_col >= 0) {
          issue_push(
              issues, path, ln, compact_scope_col, "NYFMT1306", "note",
              "missing space before control block",
              "write control flow as 'if expr {'; ny-fmt rewrites compact "
              "braces automatically");
        }
      }
      if (!stats->hygiene_from_ny) {
        int return_paren_col = compact_return_paren_col(line);
        if (return_paren_col >= 0) {
          issue_push(issues, path, ln, return_paren_col, "NYFMT1308", "note",
                     "compact return expression is hard to scan",
                     "write 'return (expr)' or 'return expr'; ny-fmt keeps "
                     "return as keyword syntax");
        }
      }
      if (!stats->hygiene_from_ny) {
        int append_chain_col = repeated_append_chain_col(line);
        if (append_chain_col >= 0) {
          issue_push(issues, path, ln, append_chain_col, "NYFMT1307", "note",
                     "same-line append chain is hard to scan",
                     "prefer a list literal for fixed data, or a builder/loop "
                     "for generated data");
        }
      }
      if (!stats->hygiene_from_ny) {
        int repeated_mut_col = repeated_mut_decl_col(line);
        if (repeated_mut_col >= 0) {
          issue_push(
              issues, path, ln, repeated_mut_col, "NYFMT1302", "warning",
              "same-line mutable declarations repeat 'mut'",
              "write one declaration group, e.g. 'mut n, b, s = a, b, c'");
        }
      }
      if (!stats->hygiene_from_ny) {
        int layout_col = in_layout ? reversed_layout_field_col(line) : -1;
        if (layout_col >= 0) {
          issue_push(issues, path, ln, layout_col, "NYFMT1305", "warning",
                     "layout field uses name-first syntax",
                     "layout fields are type-first: write 'f32 center_x,' not "
                     "'center_x: f32'");
        }
      }
      if (!stats->hygiene_from_ny) {
        char group_note[512];
        int group_col = adjacent_simple_decl_group_col(&lines, i, group_note,
                                                       sizeof(group_note));
        if (group_col >= 0) {
          issue_push(issues, path, ln, group_col, "NYFMT1303", "note",
                     "adjacent simple declarations can be grouped", group_note);
        }
      }
      if (!stats->hygiene_from_ny) {
        char assign_note[512];
        int assign_col = same_line_assignment_group_col(line, assign_note,
                                                        sizeof(assign_note));
        if (assign_col < 0)
          assign_col = adjacent_simple_assign_group_col(&lines, i, assign_note,
                                                        sizeof(assign_note));
        if (assign_col >= 0) {
          issue_push(issues, path, ln, assign_col, "NYFMT1304", "note",
                     "simple assignments can be grouped", assign_note);
        }
      }
    }

    if (is_ny_file && !in_template && !stats->hygiene_from_ny) {
      char name[128] = {0};
      char params[NY_PARAM_BUF_SZ] = {0};
      if (parse_ny_fn_line(line, name, sizeof(name), params, sizeof(params))) {
        char fn_sig[2048];
        ny_collect_fn_signature(&lines, i, fn_sig, sizeof(fn_sig));
        parse_ny_fn_line(fn_sig, name, sizeof(name), params, sizeof(params));
        int fn_has_body = find_outside_string(fn_sig, "{") != NULL;
        Fn fn;
        memset(&fn, 0, sizeof(fn));
        snprintf(fn.name, sizeof(fn.name), "%s", name);
        snprintf(fn.params, sizeof(fn.params), "%s", params);
        ny_params_signature(params, fn.sig, sizeof(fn.sig));
        snprintf(fn.file, sizeof(fn.file), "%s", path);
        fn.line = ln;
        fn.end_line = find_end_line(&lines, i);
        fn.is_method = in_impl;
        fn.is_private = (fn.name[0] == '_') || fn.is_method || in_main_guard;
        fn.has_doc = !fn_has_body || ny_fn_has_doc(&lines, i) ||
                     ny_fn_is_forwarding_wrapper(line);
        fn.is_c = 0;
        fn.untyped_params = ny_params_untyped_count(params);
        fn.missing_return = ny_fn_missing_return_type(fn_sig);
        fn.type_inferred_intent =
            ny_fn_has_type_infer_audit_directive(&lines, i);
        fv_push(fns, &fn);
        stats->functions++;
        stats->ny_functions++;
        if (!fn.is_private)
          stats->public_functions++;
        if (wants_public_docs && fn_has_body && !fn.is_private && !fn.has_doc) {
          stats->missing_doc++;
          if (!stats->hygiene_from_ny)
            issue_push(
                issues, path, ln, 1, "NYFMT2000", "warning",
                "public std Ny function is missing a doc string",
                "stdlib APIs should start with a short string literal doc");
        }
        if (fn.end_line - fn.line + 1 > 120) {
          stats->long_functions++;
          if (!stats->hygiene_from_ny)
            issue_push(
                issues, path, ln, 1, "NYFMT2001", "warning",
                "large Ny function; split compact helpers out",
                "long functions make fmt, diagnostics, and perf work harder");
        }
      }
    } else if (is_c_file || is_h_file) {
      for (size_t c = 0; c < c_functions.len; c++) {
        const CScanFunction *found = &c_functions.items[c];
        if (found->start_line != ln)
          continue;
        Fn fn;
        memset(&fn, 0, sizeof(fn));
        snprintf(fn.name, sizeof(fn.name), "%s", found->name);
        snprintf(fn.file, sizeof(fn.file), "%s", path);
        fn.line = found->start_line;
        fn.end_line = found->end_line;
        fn.is_private = found->is_static;
        fn.has_doc = previous_doc_comment(&lines, i);
        fn.is_c = 1;
        fv_push(fns, &fn);
        stats->functions++;
        stats->c_functions++;
        if (fn.end_line - fn.line + 1 > 180) {
          stats->long_functions++;
          issue_push(issues, path, ln, 1, "NYFMT3100", "warning",
                     "large C function; split into focused helpers",
                     "large tooling functions are where formatter bugs hide");
        }
        break;
      }
      if (!stats->hygiene_from_ny && (find_c_call_outside_string(line, "strcpy") ||
                                      find_c_call_outside_string(line, "strcat") ||
                                      find_c_call_outside_string(line, "sprintf"))) {
        stats->unsafe_c++;
        issue_push(issues, path, ln, 1, "NYFMT3200", "warning",
                   "unbounded C string helper",
                   "prefer snprintf/memcpy with explicit sizes");
      }
    }
    if (is_ny_file && (starts_impl || ny_impl_depth > 0)) {
      int starts_close = 0;
      ny_impl_depth += count_brace_delta(line, &starts_close);
      if (ny_impl_depth < 0)
        ny_impl_depth = 0;
    }
    if (is_ny_file && (starts_template || ny_template_depth > 0)) {
      int starts_close = 0;
      ny_template_depth += count_brace_delta(line, &starts_close);
      if (ny_template_depth < 0)
        ny_template_depth = 0;
    }
    if (is_ny_file && (starts_main_guard || ny_main_guard_depth > 0)) {
      int starts_close = 0;
      ny_main_guard_depth += count_brace_delta(line, &starts_close);
      if (ny_main_guard_depth < 0)
        ny_main_guard_depth = 0;
    }
    if (is_ny_file && (starts_layout || ny_layout_depth > 0)) {
      int starts_close = 0;
      ny_layout_depth += count_brace_delta(line, &starts_close);
      if (ny_layout_depth < 0)
        ny_layout_depth = 0;
    }
  }

  cscan_functions_free(&c_functions);
  sv_free(&lines);
  free(txt);
}

static void analyze_duplicates(FnVec *fns, IssueVec *issues,
                               AnalyzeStats *stats) {
  Fn **ordered = fns->len ? (Fn **)malloc(fns->len * sizeof(*ordered)) : NULL;
  size_t *next_duplicate =
      fns->len ? (size_t *)malloc(fns->len * sizeof(*next_duplicate)) : NULL;
  if (ordered && next_duplicate) {
    size_t count = 0;
    for (size_t i = 0; i < fns->len; ++i)
      next_duplicate[i] = SIZE_MAX;
    for (size_t i = 0; i < fns->len; ++i)
      if (!fns->items[i].is_private)
        ordered[count++] = &fns->items[i];
    if (count > 1)
      qsort(ordered, count, sizeof(*ordered), cmp_fn_file_name_line);
    for (size_t i = 0; i < count;) {
      size_t j = i + 1;
      while (j < count && strcmp(ordered[i]->file, ordered[j]->file) == 0 &&
             strcmp(ordered[i]->name, ordered[j]->name) == 0 &&
             strcmp(ordered[i]->sig, ordered[j]->sig) == 0)
        ++j;
      for (size_t k = i; k + 1 < j; ++k) {
        size_t source_index = (size_t)(ordered[k] - fns->items);
        next_duplicate[source_index] = (size_t)(ordered[k + 1] - fns->items);
      }
      i = j;
    }
    /*
     * Walk declarations in original source order.  This preserves the
     * previous finding order while doing only O(functions + findings) work.
     */
    for (size_t i = 0; i < fns->len; ++i) {
      if (fns->items[i].is_private || next_duplicate[i] == SIZE_MAX)
        continue;
      stats->duplicate_names++;
      for (size_t k = next_duplicate[i]; k != SIZE_MAX; k = next_duplicate[k]) {
        if (stats->hygiene_from_ny && !fns->items[k].is_c)
          continue;
        issue_push(issues, fns->items[k].file, fns->items[k].line, 1,
                   "NYFMT2100", "warning",
                   "duplicate function name in one file", fns->items[k].name);
      }
    }
    free(next_duplicate);
    free(ordered);
    return;
  }
  free(next_duplicate);
  free(ordered);
  for (size_t i = 0; i < fns->len; i++) {
    if (fns->items[i].is_private)
      continue;
    int duplicate = 0;
    for (size_t j = i + 1; j < fns->len; j++) {
      if (fns->items[j].is_private)
        continue;
      if (strcmp(fns->items[i].file, fns->items[j].file) == 0 &&
          strcmp(fns->items[i].name, fns->items[j].name) == 0 &&
          strcmp(fns->items[i].sig, fns->items[j].sig) == 0) {
        duplicate = 1;
        if (!stats->hygiene_from_ny || fns->items[j].is_c)
          issue_push(issues, fns->items[j].file, fns->items[j].line, 1,
                     "NYFMT2100", "warning",
                     "duplicate function name in one file", fns->items[j].name);
      }
    }
    stats->duplicate_names += duplicate;
  }
}

typedef struct {
  const char *modes;
  const char *sections;
} AuditModeMap;

static int token_list_contains(const char *tokens, const char *token) {
  if (!tokens || !token || !*token)
    return 0;
  size_t token_len = strlen(token);
  const char *start = tokens;
  while (*start) {
    const char *end = strchr(start, '|');
    size_t len = end ? (size_t)(end - start) : strlen(start);
    if (len == token_len && strncmp(start, token, len) == 0)
      return 1;
    if (!end)
      break;
    start = end + 1;
  }
  return 0;
}

static const AuditModeMap k_audit_mode_maps[] = {
    {"smart|overhaul",
     "bugs|bloat|batteries|profiles|trim|loops|legacy|methods|contracts|"
     "specialize|meta|types|dead|constants|calls"},
    {"modules", "bloat|batteries|profiles"},
    {"trim", "bloat|profiles|legacy|methods|contracts|specialize|meta"},
    {"bugs|bug|correctness|lint", "bugs"},
    {"similarities", "calls"},
    {"layouts", "layout"},
    {"contracts|backend", "contracts"},
    {"meta|metaprog|roadmap|codebase|features", "meta"},
    {"specialize|specialization|constfold|partial", "specialize"},
    {"legacy", "methods"},
    {"methods|syntax", "methods|legacy|types"},
    {"constants|consts", "constants"},
    {"loops|continue|guards", "trim|loops"},
};

static int audit_wants_one(const char *mode, const char *section) {
  if (!mode || !*mode || strcmp(mode, "all") == 0)
    return 1;
  if (strcmp(mode, section) == 0)
    return 1;
  for (size_t i = 0;
       i < sizeof(k_audit_mode_maps) / sizeof(k_audit_mode_maps[0]); i++) {
    if (token_list_contains(k_audit_mode_maps[i].modes, mode) &&
        token_list_contains(k_audit_mode_maps[i].sections, section))
      return 1;
  }
  return 0;
}

static int audit_wants(const char *mode, const char *section) {
  if (!mode || !*mode || strcmp(mode, "all") == 0)
    return 1;
  const char *start = mode;
  while (*start) {
    const char *end = strchr(start, '|');
    size_t len = end ? (size_t)(end - start) : strlen(start);
    char token[64];
    if (len >= sizeof(token))
      len = sizeof(token) - 1;
    memmove(token, start, len);
    token[len] = '\0';
    if (audit_wants_one(token, section))
      return 1;
    if (!end)
      break;
    start = end + 1;
  }
  return 0;
}

static int count_substr(const char *s, const char *needle) {
  if (!s || !needle || !*needle)
    return 0;
  int count = 0;
  size_t n = strlen(needle);
  for (const char *p = strstr(s, needle); p; p = strstr(p + n, needle))
    count++;
  return count;
}

static int count_word_occurrences(const char *text, const char *word) {
  if (!text || !word || !*word)
    return 0;
  int count = 0;
  size_t n = strlen(word);
  for (const char *p = strstr(text, word); p; p = strstr(p + n, word)) {
    unsigned char a = (p == text) ? 0 : (unsigned char)p[-1];
    unsigned char b = (unsigned char)p[n];
    if (!(isalnum(a) || a == '_') && !(isalnum(b) || b == '_'))
      count++;
  }
  return count;
}

static void audit_str_append(char *dst, size_t dst_sz, const char *src) {
  if (!dst || dst_sz == 0 || !src || !*src)
    return;
  size_t used = strlen(dst);
  if (used >= dst_sz - 1)
    return;
  snprintf(dst + used, dst_sz - used, "%s", src);
}

static void audit_sample_append(char *dst, size_t dst_sz, const char *sep,
                                const char *item) {
  if (!dst || dst_sz == 0 || !item || !*item)
    return;
  if (dst[0])
    audit_str_append(dst, dst_sz, sep ? sep : ", ");
  audit_str_append(dst, dst_sz, item);
}

static int audit_line_has_truthy_env(const char *line) {
  if (!line || !find_outside_string(line, "env("))
    return 0;
  if (!find_outside_string(line, "==") && !find_outside_string(line, "!="))
    return 0;
  return strstr(line, "\"1\"") || strstr(line, "\"0\"") ||
         strstr(line, "\"true\"") || strstr(line, "\"false\"") ||
         strstr(line, "\"yes\"") || strstr(line, "\"no\"") ||
         strstr(line, "\"on\"") || strstr(line, "\"off\"");
}

static int audit_count_named_call(const char *line, const char *name,
                                  int allow_free, int allow_receiver) {
  if (!line || !name || !*name)
    return 0;
  int count = 0;
  int quote = 0, esc = 0;
  size_t name_n = strlen(name);
  for (size_t i = 0; line[i]; i++) {
    char ch = line[i];
    if (!quote && ch == ';')
      break;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (!(isalpha((unsigned char)ch) || ch == '_'))
      continue;
    size_t start = i;
    i++;
    while (isalnum((unsigned char)line[i]) || line[i] == '_')
      i++;
    size_t end = i;
    size_t look = end;
    while (line[look] == ' ' || line[look] == '\t')
      look++;
    if (line[look] != '(') {
      i = end ? end - 1 : start;
      continue;
    }
    if (end - start == name_n && strncmp(line + start, name, name_n) == 0) {
      unsigned char prev = start == 0 ? 0 : (unsigned char)line[start - 1];
      int receiver = prev == '.';
      int free_call = !receiver && !isalnum(prev) && prev != '_';
      const char *before = line + start;
      while (before > line && isspace((unsigned char)before[-1]))
        before--;
      if ((size_t)(before - line) >= 2 && before[-2] == 'f' &&
          before[-1] == 'n') {
        const char fn_prev = ((size_t)(before - line) >= 3) ? before[-3] : 0;
        if (!(isalnum((unsigned char)fn_prev) || fn_prev == '_')) {
          i = end ? end - 1 : start;
          continue;
        }
      }
      if ((receiver && allow_receiver) || (free_call && allow_free))
        count++;
    }
    i = end ? end - 1 : start;
  }
  return count;
}

static int audit_line_eager_default(const char *line) {
  if (!line)
    return 0;
  const char *p = find_outside_string(line, ".get(");
  if (!p)
    return 0;
  return strstr(p, "list(") || strstr(p, "dict(") || strstr(p, "malloc(") ||
         strstr(p, "[") || strstr(p, "{");
}

static int audit_line_legacy_calls(const char *line) {
  static const char *names[] = {
      "dict_get",     "dict_set",  "dict_has", "dict_del", "dict_len",
      "str_len",      "bytes_len", "type_len", "set_idx",  "store_item",
      "__store_item", "append",    "contains", "get",      NULL};
  int count = 0;
  int quote = 0, esc = 0;
  for (size_t i = 0; line && line[i]; i++) {
    char ch = line[i];
    if (!quote && ch == ';')
      break;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (!(isalpha((unsigned char)ch) || ch == '_'))
      continue;
    size_t start = i;
    i++;
    while (isalnum((unsigned char)line[i]) || line[i] == '_')
      i++;
    size_t end = i;
    size_t look = end;
    while (line[look] == ' ' || line[look] == '\t')
      look++;
    if (line[look] != '(') {
      i = end ? end - 1 : start;
      continue;
    }
    unsigned char prev = start == 0 ? 0 : (unsigned char)line[start - 1];
    if (prev == '.' || isalnum(prev) || prev == '_') {
      i = end ? end - 1 : start;
      continue;
    }
    const char *before = line + start;
    while (before > line && isspace((unsigned char)before[-1]))
      before--;
    if ((size_t)(before - line) >= 2 && before[-2] == 'f' &&
        before[-1] == 'n') {
      const char fn_prev = ((size_t)(before - line) >= 3) ? before[-3] : 0;
      if (!(isalnum((unsigned char)fn_prev) || fn_prev == '_')) {
        i = end ? end - 1 : start;
        continue;
      }
    }
    char name[32];
    size_t n = end - start;
    if (n >= sizeof(name))
      n = sizeof(name) - 1;
    memmove(name, line + start, n);
    name[n] = '\0';
    for (int k = 0; names[k]; k++) {
      if (strcmp(name, names[k]) == 0) {
        count++;
        break;
      }
    }
    i = end ? end - 1 : start;
  }
  return count;
}

static int audit_count_outside_string(const char *line, const char *needle) {
  int count = 0;
  size_t n = needle ? strlen(needle) : 0;
  const char *p = line;
  while (p && *p && n > 0) {
    const char *hit = find_outside_string(p, needle);
    if (!hit)
      break;
    count++;
    p = hit + n;
  }
  return count;
}

static int audit_line_receiver_rewrite_calls(const char *line) {
  static const char *free_names[] = {"bytes_to_hex",
                                     "hex_to_bytes",
                                     "bytes_to_base64",
                                     "base64_to_bytes",
                                     "bytes_to_long",
                                     "long_to_bytes",
                                     "bytes_to_str",
                                     "str_to_bytes",
                                     "bytes_concat",
                                     "bytes_xor",
                                     "bytes_repeat",
                                     "bytes_reverse",
                                     "bytes_trim_leading_zeros",
                                     NULL};
  static const char *qualified[] = {"bin.bytes_to_hex(",
                                    "bin.hex_to_bytes(",
                                    "bin.bytes_to_base64(",
                                    "bin.base64_to_bytes(",
                                    "bin.bytes_to_long(",
                                    "bin.long_to_bytes(",
                                    "bin.bytes_to_str(",
                                    "bin.str_to_bytes(",
                                    "bin.bytes_concat(",
                                    "bin.bytes_xor(",
                                    "bin.bytes_repeat(",
                                    "bin.bytes_reverse(",
                                    "bin.bytes_trim_leading_zeros(",
                                    NULL};
  int count = 0;
  for (int i = 0; free_names[i]; i++)
    count += audit_count_named_call(line, free_names[i], 1, 0);
  for (int i = 0; qualified[i]; i++)
    count += audit_count_outside_string(line, qualified[i]);
  return count;
}

static int audit_method_property_name(const char *name) {
  static const char *names[] = {
      "len",      "sqrt",      "bytes",         "hex",        "as_bytes",
      "as_hex",   "is_square", "is_prime",      "next_prime", "prev_prime",
      "bitlen",   "long",      "text",          "base64",     "to_list",
      "to_bytes", "unhex",     "base64_decode", "trim0",      "rev",
      NULL};
  for (int i = 0; names[i]; i++)
    if (strcmp(name, names[i]) == 0)
      return 1;
  return 0;
}

static int audit_line_zero_arg_method_properties(const char *line) {
  int count = 0;
  int quote = 0, esc = 0;
  for (size_t i = 0; line && line[i]; i++) {
    char ch = line[i];
    if (!quote && ch == ';')
      break;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch != '.')
      continue;
    size_t start = i + 1;
    if (!(isalpha((unsigned char)line[start]) || line[start] == '_'))
      continue;
    size_t end = start + 1;
    while (isalnum((unsigned char)line[end]) || line[end] == '_')
      end++;
    char name[48];
    size_t name_n = end - start;
    if (name_n >= sizeof(name))
      name_n = sizeof(name) - 1;
    memmove(name, line + start, name_n);
    name[name_n] = '\0';
    if (!audit_method_property_name(name)) {
      i = end ? end - 1 : start;
      continue;
    }
    size_t p = end;
    while (line[p] == ' ' || line[p] == '\t')
      p++;
    if (line[p] != '(')
      continue;
    p++;
    while (line[p] == ' ' || line[p] == '\t')
      p++;
    if (line[p] == ')')
      count++;
  }
  return count;
}

/*
 * One worker batch evaluates the pure line predicates for a whole file. The
 * native fallback table doubles as the reference before any result is used.
 */
static int *audit_pattern_counts_batch(const StrVec *lines) {
  if (!lines || !lines->len || lines->len > 100000)
    return NULL;
  FILE *batch = ny_read_begin();
  FILE *reference = batch ? tmpfile() : NULL;
  int *counts = reference ? calloc(lines->len * 5, sizeof(int)) : NULL;
  if (!counts) {
    if (reference)
      fclose(reference);
    if (batch)
      fclose(batch);
    return NULL;
  }
  int ok = 1;
  for (size_t i = 0; ok && i < lines->len; ++i) {
    const char *line = lines->items[i];
    int *row = counts + i * 5;
    row[0] = audit_line_has_truthy_env(line);
    row[1] = audit_line_eager_default(line);
    row[2] = audit_line_legacy_calls(line);
    row[3] = audit_line_receiver_rewrite_calls(line);
    row[4] = audit_line_zero_arg_method_properties(line);
    ok = ny_read_field(batch, line);
    for (int k = 0; ok && k < 5; ++k)
      ok = fprintf(reference, "%d\n", row[k]) > 0;
  }
  char *validated =
      ok ? ny_read_verified(batch, "fmt-audit-pattern-lines", reference) : NULL;
  fclose(reference);
  fclose(batch);
  if (!validated) {
    free(counts);
    return NULL;
  }
  char *cursor = validated;
  for (size_t i = 0; i < lines->len * 5; ++i) {
    char *end = NULL;
    long value = strtol(cursor, &end, 10);
    if (end == cursor || value < 0 || value > INT_MAX ||
        *end != (i + 1 == lines->len * 5 ? '\0' : '\n')) {
      free(validated);
      free(counts);
      return NULL;
    }
    counts[i] = (int)value;
    cursor = end + 1;
  }
  free(validated);
  return counts;
}

static void audit_add_method_syntax_findings(const char *path, StrVec *lines,
                                             IssueVec *issues,
                                             AuditStats *stats,
                                             const int *pattern_counts) {
  int count = 0;
  int first_line = 0;
  for (size_t i = 0; i < lines->len; i++) {
    int hits = pattern_counts
                   ? pattern_counts[i * 5 + 4]
                   : audit_line_zero_arg_method_properties(lines->items[i]);
    if (hits > 0 && !first_line)
      first_line = (int)i + 1;
    count += hits;
  }
  if (count <= 0)
    return;
  char msg[256];
  snprintf(msg, sizeof(msg),
           "%d zero-argument method call(s) can be property syntax", count);
  issue_push(issues, path, first_line ? first_line : 1, 1, "NYAUD8101",
             count >= 12 ? "warning" : "note", msg,
             "prefer x.len, Z(n).sqrt, b.hex, b.long, and similar attached "
             "properties when no arguments are passed");
  stats->findings++;
  stats->trim_targets++;
  stats->method_syntax += count;
}

static int audit_extract_branch_condition(const char *line, char *out,
                                          size_t out_sz);

static int audit_case_selector_simple(const char *selector) {
  if (!selector || !*selector)
    return 0;
  if (strcmp(selector, "i") == 0 || strcmp(selector, "j") == 0 ||
      strcmp(selector, "k") == 0 || strcmp(selector, "idx") == 0 ||
      strcmp(selector, "pos") == 0 || strcmp(selector, "off") == 0)
    return 0;
  int saw_name = 0;
  for (const char *p = selector; *p; p++) {
    unsigned char ch = (unsigned char)*p;
    if (isalnum(ch) || ch == '_' || ch == '.') {
      saw_name = 1;
      continue;
    }
    if (isspace(ch))
      continue;
    return 0;
  }
  return saw_name;
}

static int audit_case_segment_selector(const char *start, const char *end,
                                       char *out, size_t out_sz) {
  char seg[512];
  copy_trim_span(seg, sizeof(seg), start, end);
  if (!seg[0])
    return 0;
  const char *ops[] = {"==", "!=", "<=", ">=", "<", ">", NULL};
  const char *best = NULL;
  for (int i = 0; ops[i]; i++) {
    const char *p = find_outside_string(seg, ops[i]);
    if (p && (!best || p < best))
      best = p;
  }
  if (!best)
    return 0;
  char lhs[128];
  copy_trim_span(lhs, sizeof(lhs), seg, best);
  if (!audit_case_selector_simple(lhs))
    return 0;
  snprintf(out, out_sz, "%s", lhs);
  return 1;
}

static int audit_condition_case_selector(const char *cond, char *selector,
                                         size_t selector_sz) {
  if (!cond || !selector || selector_sz == 0)
    return 0;
  selector[0] = '\0';
  const char *start = cond;
  int quote = 0, esc = 0, depth = 0;
  int comparisons = 0;
  for (const char *p = cond;; p++) {
    char ch = *p;
    int at_end = ch == '\0';
    if (!at_end && quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (!at_end && (ch == '"' || ch == '\'')) {
      quote = ch;
      continue;
    }
    if (!at_end && is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (!at_end && is_close_delim(ch)) {
      if (depth > 0)
        depth--;
      continue;
    }
    int split = at_end || (depth == 0 && ((ch == '&' && p[1] == '&') ||
                                          (ch == '|' && p[1] == '|')));
    if (!split)
      continue;
    char piece_selector[128];
    if (audit_case_segment_selector(start, p, piece_selector,
                                    sizeof(piece_selector))) {
      if (selector[0] && strcmp(selector, piece_selector) != 0)
        return 0;
      snprintf(selector, selector_sz, "%s", piece_selector);
      comparisons++;
    }
    if (at_end)
      break;
    p++;
    start = p + 1;
  }
  return comparisons;
}

static int audit_line_case_dispatch_score(const char *line, char *selector,
                                          size_t selector_sz) {
  if (selector && selector_sz > 0)
    selector[0] = '\0';
  const char *s = lstrip_ws(line);
  if (!s || !*s)
    return 0;
  int branch_chain = starts_with_word(s, "elif") ||
                     find_outside_string(s, "} elif") ||
                     find_outside_string(s, "} else if");
  int branch = starts_with_word(s, "if") || branch_chain;
  if (!branch || find_outside_string(s, "case "))
    return 0;
  char cond[512];
  if (!audit_extract_branch_condition(s, cond, sizeof(cond)))
    return 0;
  char local_selector[128];
  int comparisons = audit_condition_case_selector(cond, local_selector,
                                                  sizeof(local_selector));
  if (comparisons <= 0)
    return 0;
  if (selector && selector_sz > 0)
    snprintf(selector, selector_sz, "%s", local_selector);
  if (comparisons >= 2)
    return comparisons;
  return branch_chain ? 1 : 0;
}

static int audit_line_has_marker(const char *line, const char *needle) {
  return line && needle && find_outside_string(line, needle) != NULL;
}

static int audit_line_has_plain_call(const char *line, const char *name) {
  if (!line || !name || !*name)
    return 0;
  size_t name_len = strlen(name);
  int quote = 0, esc = 0;
  for (size_t i = 0; line[i]; i++) {
    char ch = line[i];
    if (!quote && ch == ';')
      break;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (!(isalpha((unsigned char)ch) || ch == '_'))
      continue;
    size_t start = i;
    while (isalnum((unsigned char)line[i]) || line[i] == '_')
      i++;
    size_t end = i;
    if (end - start != name_len || memcmp(line + start, name, name_len) != 0) {
      i = end ? end - 1 : start;
      continue;
    }
    unsigned char prev = start == 0 ? 0 : (unsigned char)line[start - 1];
    if (prev == '.' || isalnum(prev) || prev == '_') {
      i = end ? end - 1 : start;
      continue;
    }
    while (line[i] == ' ' || line[i] == '\t')
      i++;
    if (line[i] == '(')
      return 1;
    i = end ? end - 1 : start;
  }
  return 0;
}

static int audit_line_has_comptime_marker(const char *line) {
  return audit_line_has_marker(line, "comptime{") ||
         audit_line_has_marker(line, "comptime {");
}

static int audit_line_has_compile_time_probe(const char *line) {
  return audit_line_has_plain_call(line, "__os_name") ||
         audit_line_has_plain_call(line, "__arch_name") ||
         audit_line_has_plain_call(line, "__main") ||
         audit_line_has_plain_call(line, "os") ||
         audit_line_has_plain_call(line, "arch") ||
         audit_line_has_plain_call(line, "sizeof") ||
         audit_line_has_plain_call(line, "__layout_size") ||
         audit_line_has_plain_call(line, "__layout_align") ||
         audit_line_has_plain_call(line, "__layout_offset");
}

static int audit_line_brace_delta(const char *line) {
  int quote = 0, esc = 0, delta = 0;
  for (size_t i = 0; line && line[i]; i++) {
    char ch = line[i];
    if (!quote && ch == ';')
      break;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '{')
      delta++;
    else if (ch == '}')
      delta--;
  }
  return delta;
}

static int audit_case_line_has_guard(const char *line) {
  const char *arrow = find_outside_string(line, "->");
  const char *guard = find_outside_string(line, " if ");
  return arrow && guard && guard < arrow;
}

static int audit_parse_decl_name(const char *line, const char *kw, char *name,
                                 size_t name_sz) {
  const char *p = lstrip_ws(line);
  if (!starts_with_word(p, kw))
    return 0;
  p += strlen(kw);
  while (*p == ' ' || *p == '\t')
    p++;
  if (strcmp(kw, "@repr(c) struct") == 0 &&
      (starts_with_word(p, "record") || starts_with_word(p, "shape"))) {
    p += starts_with_word(p, "record") ? 6 : 5;
    while (*p == ' ' || *p == '\t')
      p++;
  }
  if (!(isalpha((unsigned char)*p) || *p == '_'))
    return 0;
  size_t n = 0;
  while ((isalnum((unsigned char)*p) || *p == '_' || *p == '.') &&
         n + 1 < name_sz)
    name[n++] = *p++;
  name[n] = '\0';
  return n > 0;
}

static int audit_parse_top_def_name(const char *line, char *name,
                                    size_t name_sz) {
  const char *p = lstrip_ws(line);
  if (!starts_with_word(p, "def"))
    return 0;
  p += 3;
  while (*p == ' ' || *p == '\t')
    p++;
  if (!(isalpha((unsigned char)*p) || *p == '_'))
    return 0;
  size_t n = 0;
  while ((isalnum((unsigned char)*p) || *p == '_') && n + 1 < name_sz)
    name[n++] = *p++;
  name[n] = '\0';
  if (n == 0)
    return 0;
  while (*p == ' ' || *p == '\t')
    p++;
  return *p == '=';
}

static int audit_is_const_like_name(const char *name) {
  if (!name || !*name)
    return 0;
  int has_upper = 0;
  for (const unsigned char *p = (const unsigned char *)name; *p; p++) {
    if (!(isalnum(*p) || *p == '_'))
      return 0;
    if (islower(*p))
      return 0;
    if (isupper(*p))
      has_upper = 1;
  }
  return has_upper;
}

static int audit_is_key_const_name(const char *name) {
  return name &&
         (strncmp(name, "KEY_", 4) == 0 || strncmp(name, "VK_", 3) == 0 ||
          strncmp(name, "WM_", 3) == 0 || strncmp(name, "XK_", 3) == 0 ||
          strncmp(name, "BUTTON", 6) == 0);
}

static int audit_is_api_const_name(const char *name) {
  if (!name || !*name)
    return 0;
  static const char *prefixes[] = {
      "KEY_", "VK_",    "WM_",  "XK_",     "WL_",  "XDG_", "XI_",
      "RR_",  "SM_",    "SW_",  "WS_",     "CS_",  "PM_",  "KF_",
      "RID_", "RIDEV_", "RIM_", "XBUTTON", "IDC_", "IDI_", "ICON_",
      "GWL_", "GCLP_",  "DWM_", "MAPVK_",  "DM_",  "CDS_", "DISP_",
      "MDT_", "CF_",    "CP_",  "HWND_",   NULL};
  for (int i = 0; prefixes[i]; i++) {
    size_t n = strlen(prefixes[i]);
    if (strncmp(name, prefixes[i], n) == 0)
      return 1;
  }
  if (strncmp(name, "Xkb", 3) == 0 || strncmp(name, "Button", 6) == 0 ||
      strncmp(name, "Mod", 3) == 0 || strstr(name, "Mask") != NULL)
    return 1;
  return 0;
}

static const char *audit_leaf_name(const char *name) {
  const char *dot = name ? strrchr(name, '.') : NULL;
  return dot ? dot + 1 : name;
}

static int audit_fn_family_key(const char *name, char *key, size_t key_sz) {
  static const char *suffixes[] = {
      "_x",        "_y",       "_z",      "_2d",   "_3d",   "_f32",
      "_f64",      "_i32",     "_i64",    "_u32",  "_u64",  "_encrypt",
      "_decrypt",  "_encode",  "_decode", "_show", "_hide", "_iconify",
      "_maximize", "_restore", NULL};
  if (!name || !*name)
    return 0;
  for (int i = 0; suffixes[i]; i++) {
    size_t nn = strlen(name);
    size_t sn = strlen(suffixes[i]);
    if (nn <= sn || strcmp(name + nn - sn, suffixes[i]) != 0)
      continue;
    size_t n = nn - sn;
    if (n < 3)
      continue;
    if (n + 3 >= key_sz)
      n = key_sz - 4;
    memmove(key, name, n);
    key[n++] = '_';
    key[n++] = '*';
    key[n] = '\0';
    return 1;
  }
  return 0;
}

static int audit_line_has_key_constant(const char *line) {
  static const char *marks[] = {"KEY_",       "VK_",  "XK_",
                                "VK_FORMAT_", "0xff", NULL};
  for (int i = 0; marks[i]; i++) {
    if (audit_line_has_marker(line, marks[i]))
      return 1;
  }
  return 0;
}

static void audit_add_metaprog_findings(const char *path, const char *txt,
                                        FnVec *fns, StrVec *lines,
                                        IssueVec *issues, AuditStats *stats) {
  const int is_ny_file = nyt_ends_with(path, ".ny");
  const int is_c_file = nyt_ends_with(path, ".c") || nyt_ends_with(path, ".h");
  int dict_key_gets = 0, dict_key_first = 0, dict_type_guards = 0;
  int mallocs = 0, frees = 0, malloc_first = 0;
  int resource_blocks = 0, defer_free_lines = 0, defer_free_first = 0;
  int builder_cleanup_lines = 0, builder_cleanup_first = 0;
  int set_chain = 0, set_chain_first = 0;
  int key_table_lines = 0, key_table_first = 0;
  int layout_allocs = 0, layout_alloc_first = 0, store_layouts = 0,
      load_layouts = 0;
  int layout_guard_lines = 0, layout_shape_lines = 0, layout_record_lines = 0;
  int externs = 0, extern_first = 0;
  int parser_errors = 0, parser_error_first = 0;
  int issue_pushes = 0, issue_push_first = 0;
  int ny_diag_errors = 0, ny_diag_error_first = 0, ny_diag_fixes = 0;
  int verbose_main_guards = 0, verbose_main_guard_first = 0;

  for (size_t i = 0; i < lines->len; i++) {
    const char *raw = lines->items[i];
    const char *line = lstrip_ws(raw);
    int ln = (int)i + 1;
    if (!*line)
      continue;

    if (is_ny_file) {
      if (find_outside_string(line, ".get(\"") ||
          find_outside_string(line, ".get('")) {
        if (!dict_key_first)
          dict_key_first = ln;
        dict_key_gets++;
      }
      if (audit_line_has_plain_call(line, "is_dict") ||
          audit_line_has_plain_call(line, "is_list") ||
          audit_line_has_plain_call(line, "is_str"))
        dict_type_guards++;
      if (find_outside_string(line, ".set(\"") ||
          find_outside_string(line, ".set('")) {
        if (!set_chain_first)
          set_chain_first = ln;
        set_chain++;
      }
      if (audit_line_has_plain_call(line, "malloc")) {
        if (!malloc_first)
          malloc_first = ln;
        mallocs++;
      }
      if (starts_with_word(line, "with"))
        resource_blocks++;
      if (audit_line_has_plain_call(line, "free") ||
          starts_with_word(line, "defer"))
        frees++;
      if (starts_with_word(line, "defer") &&
          audit_line_has_plain_call(line, "free")) {
        if (!defer_free_first)
          defer_free_first = ln;
        defer_free_lines++;
      }
      if (audit_line_has_plain_call(line, "builder_free") ||
          audit_line_has_plain_call(line, "close")) {
        if (!builder_cleanup_first)
          builder_cleanup_first = ln;
        builder_cleanup_lines++;
      }
      if (audit_line_has_key_constant(line) &&
          (find_outside_string(line, "->") || find_outside_string(line, "=>") ||
           find_outside_string(line, "==") ||
           find_outside_string(line, ".set("))) {
        if (!key_table_first)
          key_table_first = ln;
        key_table_lines++;
      }
      if (audit_line_has_plain_call(line, "store_layout"))
        store_layouts++;
      if (audit_line_has_plain_call(line, "load_layout"))
        load_layouts++;
      if (audit_line_has_plain_call(line, "malloc") &&
          find_outside_string(line, "__layout_size(")) {
        if (!layout_alloc_first)
          layout_alloc_first = ln;
        layout_allocs++;
      }
      if (starts_with_word(line, "struct guard"))
        layout_guard_lines++;
      if (starts_with_word(line, "@repr(c) struct shape"))
        layout_shape_lines++;
      if (starts_with_word(line, "@repr(c) struct record"))
        layout_record_lines++;
      if (starts_with_word(line, "extern fn")) {
        if (!extern_first)
          extern_first = ln;
        externs++;
      }
      if (starts_with_verbose_main_guard(line)) {
        if (!verbose_main_guard_first)
          verbose_main_guard_first = ln;
        verbose_main_guards++;
      }
    } else if (is_c_file) {
      if (audit_line_has_plain_call(line, "parser_error")) {
        if (!parser_error_first)
          parser_error_first = ln;
        parser_errors++;
      }
      if (audit_line_has_plain_call(line, "ny_diag_error") ||
          audit_line_has_plain_call(line, "ny_diag_warning") ||
          audit_line_has_plain_call(line, "ny_diag_error_code") ||
          audit_line_has_plain_call(line, "ny_diag_warning_code")) {
        if (!ny_diag_error_first)
          ny_diag_error_first = ln;
        ny_diag_errors++;
      }
      if (audit_line_has_plain_call(line, "ny_diag_fix"))
        ny_diag_fixes++;
      if (audit_line_has_plain_call(line, "issue_push") ||
          audit_line_has_plain_call(line, "audit_push_trim") ||
          audit_line_has_plain_call(line, "audit_push_bug")) {
        if (!issue_push_first)
          issue_push_first = ln;
        issue_pushes++;
      }
    }
  }

  if (is_ny_file && dict_key_gets >= 8) {
    audit_push_trim(
        issues, stats, path, dict_key_first, "NYAUD4101",
        dict_key_gets >= 24 ? "warning" : "note",
        "shape/record boundary candidate",
        "many string-key reads; declare a layout shape with defaults and use "
        "struct guard Shape value = input else { ... } at the boundary");
  }
  if (is_ny_file && dict_key_gets >= 5 && dict_type_guards >= 3) {
    audit_push_trim(issues, stats, path, dict_key_first, "NYAUD4102", "note",
                    "typed boundary guard candidate",
                    "clustered type checks and dict reads should become struct "
                    "guard Shape value = input else { ... } once the boundary "
                    "shape is declared");
  }
  if (is_ny_file && layout_allocs >= 2 && store_layouts >= 2) {
    audit_push_trim(
        issues, stats, path, layout_alloc_first, "NYAUD4103", "note",
        "layout record constructor candidate",
        "repeated malloc(__layout_size) plus store_layout can usually become "
        "@repr(c) struct record Type derive(default, store) with typed defaults");
  }
  if (is_ny_file && load_layouts >= 10 && layout_shape_lines == 0 &&
      layout_record_lines == 0) {
    audit_push_trim(
        issues, stats, path, 1, "NYAUD4104", "note",
        "direct layout helper candidate",
        "many load_layout calls can be replaced with layout record/shape "
        "derive(load) helpers so hot code has typed field accessors");
  }
  if (is_ny_file && dict_key_gets >= 5 && layout_shape_lines > 0 &&
      layout_guard_lines == 0) {
    audit_push_trim(issues, stats, path, dict_key_first, "NYAUD4105", "note",
                    "missing struct guard boundary",
                    "this file declares layout shapes but still does manual "
                    "dict reads; use struct guard Shape value = input else { "
                    "... } near the input edge");
  }
  if (is_ny_file && mallocs >= 2 && frees >= 1 && resource_blocks == 0) {
    audit_push_trim(issues, stats, path, malloc_first, "NYAUD4201", "note",
                    "resource block candidate",
                    "malloc/free or defer ownership is repeated here; use with "
                    "ptr name = alloc { ... } for scoped pointer ownership");
  }
  if (is_ny_file && defer_free_lines >= 2) {
    audit_push_trim(issues, stats, path, defer_free_first, "NYAUD4202", "note",
                    "manual defer-free cleanup can collapse",
                    "replace repeated def ptr + defer { free(ptr) } pairs with "
                    "with ptr name = alloc { ... }");
  }
  if (is_ny_file && builder_cleanup_lines >= 3 && resource_blocks == 0) {
    audit_push_trim(issues, stats, path, builder_cleanup_first, "NYAUD4203",
                    "note", "closeable/builder resource candidate",
                    "builder_free/close patterns can become with Type name = "
                    "create { ... } plus a typed close(resource) helper");
  }
  if (is_ny_file && set_chain >= 6) {
    audit_push_trim(issues, stats, path, set_chain_first, "NYAUD4301",
                    set_chain >= 16 ? "warning" : "note",
                    "startup table construction candidate",
                    "repeated literal .set/dict_set chains should become "
                    "comptime table/static data instead of runtime map setup");
  }
  if (is_ny_file && key_table_lines >= 8) {
    audit_push_trim(issues, stats, path, key_table_first, "NYAUD4302", "note",
                    "key/enum map can be table-driven",
                    "use case ranges for local dispatch, or comptime table "
                    "plus comptime match for reusable key/format maps");
  }
  if (is_ny_file && externs >= 5) {
    audit_push_trim(issues, stats, path, extern_first, "NYAUD4401", "note",
                    "extern surface can be block/code-generated",
                    "group adjacent FFI declarations and consider data-driven "
                    "module generation for repeated native wrappers");
  }
  if (is_ny_file && verbose_main_guards > 0) {
    audit_push_trim(
        issues, stats, path, verbose_main_guard_first, "NYAUD4901", "note",
        "verbose direct-main guard",
        "prefer #main { ... } for module self-tests and direct-run code");
  }
  if (is_c_file && parser_errors >= 12) {
    audit_push_trim(
        issues, stats, path, parser_error_first, "NYAUD4501", "note",
        "diagnostic rule candidate",
        "many parser_error sites in one file; repeated syntax guidance should "
        "move toward compile-time diagnostic rules");
  }
  if (is_c_file && issue_pushes >= 12) {
    audit_push_trim(issues, stats, path, issue_push_first, "NYAUD4502", "note",
                    "audit diagnostic table candidate",
                    "many issue_push sites can become data-driven diagnostic "
                    "definitions with shared severity/fix text");
  }
  if (is_c_file && ny_diag_errors >= 10) {
    audit_push_trim(
        issues, stats, path, ny_diag_error_first, "NYAUD4503", "note",
        "compile-time diagnostic rule candidate",
        ny_diag_fixes >= 3
            ? "many compiler diagnostics with fixes live here; move repeated "
              "call-shape checks toward comptime diagnostic rule declarations"
            : "many compiler diagnostics live here; repeated call/type "
              "predicates can become comptime diagnostic rule declarations");
  }
  if (is_ny_file &&
      (strstr(path, "/platform/") || strstr(path, "/render/vk/") ||
       strstr(path, "/window/")) &&
      (externs >= 3 || key_table_lines >= 6)) {
    audit_push_trim(
        issues, stats, path,
        extern_first ? extern_first : (key_table_first ? key_table_first : 1),
        "NYAUD4601", "note", "data-driven backend module candidate",
        "platform/Vulkan files with repeated wrappers or maps can use module "
        "... generated from Spec { props, emit template(...) }");
  }

  size_t fn_first = 0, fn_end = 0;
  fn_file_range(fns, path, &fn_first, &fn_end);
  for (size_t i = fn_first; i < fn_end; i++) {
    Fn *fn = &fns->items[i];
    char key[128];
    if (!audit_fn_family_key(fn->name, key, sizeof(key)))
      continue;
    int count = 1;
    int first_line = fn->line;
    char sample[192] = {0};
    snprintf(sample, sizeof(sample), "%s", fn->name);
    for (size_t j = i + 1; j < fn_end; j++) {
      Fn *other = &fns->items[j];
      char other_key[128];
      if (!audit_fn_family_key(other->name, other_key, sizeof(other_key)) ||
          strcmp(key, other_key) != 0)
        continue;
      count++;
      audit_sample_append(sample, sizeof(sample), ", ", other->name);
    }
    if (count >= 3) {
      char msg[256];
      snprintf(msg, sizeof(msg),
               "%d sibling functions look like one family: %s", count, sample);
        audit_push_trim(
            issues, stats, path, first_line, "NYAUD4701", "note", msg,
            "use comptime template plus comptime emit or for name in comptime "
            "[...] { emit make(name) } to generate axis/type/backend variants");
      break;
    }
  }

  if (is_ny_file) {
    for (size_t i = 0; i < lines->len; i++) {
      char decl[128];
      const char *line = lines->items[i];
      if (!audit_parse_decl_name(line, "@repr(c) struct", decl, sizeof(decl)) &&
          !audit_parse_decl_name(line, "struct", decl, sizeof(decl)))
        continue;
      const char *leaf = audit_leaf_name(decl);
      if (!leaf || !*leaf)
        continue;
      char needle[128];
      int helpers = 0;
      static const char *suffixes[] = {"_to_str", "_eq",      "_hash", "_zero",
                                       "_copy",   "_default", NULL};
      size_t leaf_len = strlen(leaf);
      for (int k = 0; suffixes[k]; k++) {
        if (leaf_len + strlen(suffixes[k]) >= sizeof(needle))
          continue;
        snprintf(needle, sizeof(needle), "%s%s", leaf, suffixes[k]);
        helpers += count_word_occurrences(txt, needle) > 0;
      }
      if (leaf_len + 8 < sizeof(needle)) {
        snprintf(needle, sizeof(needle), "default_%s", leaf);
        helpers += count_word_occurrences(txt, needle) > 0;
      }
      if (helpers >= 2) {
          audit_push_trim(
              issues, stats, path, (int)i + 1, "NYAUD4801", "note",
              "derive block candidate",
              "struct has repeated helper functions; use "
              "@repr(c) struct record Type derive(default, eq, hash, "
              "debug_str) or @repr(c) struct Type derive(load, store, zero)");
        break;
      }
    }
  }
}

static void audit_add_specialize_findings(const char *path, StrVec *lines,
                                          IssueVec *issues, AuditStats *stats) {
  if (!nyt_ends_with(path, ".ny"))
    return;
  int in_case = 0, start = 0, depth = 0, arms = 0, ranges = 0, guards = 0;
  int case_has_probe = 0, case_has_comptime = 0, emitted_direct = 0;
  int layout_probe_count = 0, layout_probe_first = 0;
  for (size_t i = 0; i < lines->len; i++) {
    const char *raw = lines->items[i];
    const char *line = lstrip_ws(raw);
    int ln = (int)i + 1;
    if (!*line)
      continue;

    int legacy_comptime_match =
        find_outside_string(line, "comptime_match") != NULL;
    if (legacy_comptime_match) {
      issue_push(issues, path, ln, 1, "NYAUD3105", "warning",
                 "legacy comptime table call syntax",
                 "use the keyword form: comptime match Table(value, fallback)");
      stats->findings++;
      stats->trim_targets++;
    }

    if (audit_line_has_plain_call(line, "__layout_offset") ||
        audit_line_has_plain_call(line, "__layout_size") ||
        audit_line_has_plain_call(line, "__layout_align")) {
      if (layout_probe_count == 0)
        layout_probe_first = ln;
      layout_probe_count++;
    }

    int branch = starts_with_word(line, "if") ||
                 starts_with_word(line, "elif") ||
                 find_outside_string(line, "} elif") ||
                 find_outside_string(line, "} else if");
    if (branch && !audit_line_has_comptime_marker(line) &&
        audit_line_has_compile_time_probe(line)) {
        issue_push(
            issues, path, ln, 1, "NYAUD3102", "note",
            "branch can be compile-time-pruned",
            "wrap the condition in comptime{ return ... } or use platform "
            "guards so AOT emits only the selected path");
        stats->findings++;
        stats->trim_targets++;
    }

    if (!in_case && starts_with_word(line, "case")) {
      in_case = 1;
      start = ln;
      depth = audit_line_brace_delta(raw);
      arms = count_substr(line, "->");
      ranges = audit_line_has_marker(line, "..") ? 1 : 0;
      guards = audit_case_line_has_guard(line) ? 1 : 0;
      case_has_probe = audit_line_has_compile_time_probe(line);
      case_has_comptime = audit_line_has_comptime_marker(line);
      emitted_direct = 0;
      if (!case_has_comptime && case_has_probe) {
          issue_push(
              issues, path, ln, 1, "NYAUD3101", "note",
              "case selector can be compile-time-specialized",
              "use case comptime{ return selector } so literal/range arms "
              "lower to the selected guardless arm only");
          stats->findings++;
          stats->trim_targets++;
        emitted_direct = 1;
      }
      if (depth <= 0)
        in_case = 0;
      continue;
    }

    if (in_case) {
      arms += count_substr(line, "->");
      if (audit_line_has_marker(line, ".."))
        ranges++;
      if (audit_case_line_has_guard(line))
        guards++;
      depth += audit_line_brace_delta(raw);
      if (depth > 0)
        continue;
      if (!case_has_comptime && !case_has_probe && !emitted_direct &&
          guards == 0 && (arms >= 12 || (arms >= 10 && ranges > 0))) {
          issue_push(
              issues, path, start, 1, "NYAUD3103", "note",
              "large literal/range case can specialize when selector is "
              "build-time data",
              "if it is a keymap/format/tag table, move the arms to "
              "comptime table and call it with comptime match; otherwise "
              "compute the selector with comptime{ return ... }");
          stats->findings++;
          stats->trim_targets++;
      }
      in_case = 0;
    }
  }
  if (layout_probe_count >= 3) {
      issue_push(issues, path, layout_probe_first, 1, "NYAUD3104", "note",
                 "repeated layout metadata probes can be generated",
                 "use comptime fields(Type) as f { emit ... } to generate "
                 "offset/type assertions or accessors once per field");
      stats->findings++;
      stats->trim_targets++;
  }
}

static int audit_repeated_line(StrVec *seen, const char *raw) {
  const char *s = lstrip_ws(raw);
  if (!*s || strncmp(s, ";;", 2) == 0 || strncmp(s, "//", 2) == 0 || *s == '#')
    return 0;
  if (isalpha((unsigned char)s[0]) || s[0] == '_') {
    const char *p = s + 1;
    while (isalnum((unsigned char)*p) || *p == '_')
      p++;
    if (*p == ':')
      return 0;
  }
  char tmp[256];
  size_t n = strlen(s);
  while (n > 0 && isspace((unsigned char)s[n - 1]))
    n--;
  if (n < 32)
    return 0;
  if (n >= sizeof(tmp))
    n = sizeof(tmp) - 1;
  memmove(tmp, s, n);
  tmp[n] = '\0';
  for (size_t i = 0; i < seen->len; i++) {
    if (strcmp(seen->items[i], tmp) == 0)
      return 1;
  }
  sv_push(seen, tmp);
  return 0;
}

static int audit_keyword_boundary(char ch) {
  return ch == '\0' || isspace((unsigned char)ch) || ch == '(' || ch == '{' ||
         ch == ';';
}

static int audit_starts_keyword(const char *s, const char *kw) {
  if (!s || !kw)
    return 0;
  s = lstrip_ws(s);
  size_t n = strlen(kw);
  return strncmp(s, kw, n) == 0 && audit_keyword_boundary(s[n]);
}

static int audit_line_indent(const char *line) {
  int n = 0;
  for (const char *p = line ? line : ""; *p == ' ' || *p == '\t'; p++)
    n += (*p == '\t') ? 3 : 1;
  return n;
}

static void audit_code_line(const char *line, int is_ny_file, char *out,
                            size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  if (!line)
    return;
  int quote = 0, esc = 0;
  size_t w = 0;
  for (size_t i = 0; line[i] && w + 1 < out_sz; i++) {
    char ch = line[i];
    if (quote) {
      out[w++] = ch;
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (ch == '"' || ch == '\'') {
      quote = ch;
      out[w++] = ch;
      continue;
    }
    if (is_ny_file && ch == ';')
      break;
    if (!is_ny_file && ch == '/' && line[i + 1] == '/')
      break;
    out[w++] = ch;
  }
  out[w] = '\0';
  trim_trailing_ws(out);
}

static void audit_c_code_line(const char *line, int *in_block_comment,
                              char *out, size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  if (!line)
    return;
  int block = in_block_comment ? *in_block_comment : 0;
  int quote = 0, escaped = 0;
  size_t w = 0;
  for (size_t i = 0; line[i] && w + 1 < out_sz;) {
    char ch = line[i];
    if (block) {
      if (ch == '*' && line[i + 1] == '/') {
        block = 0;
        out[w++] = ' ';
        i += 2;
      } else {
        out[w++] = ' ';
        i++;
      }
      continue;
    }
    if (quote) {
      out[w++] = ch;
      if (escaped)
        escaped = 0;
      else if (ch == '\\')
        escaped = 1;
      else if (ch == quote)
        quote = 0;
      i++;
      continue;
    }
    if (ch == '"' || ch == '\'') {
      quote = ch;
      out[w++] = ch;
      i++;
      continue;
    }
    if (ch == '/' && line[i + 1] == '/')
      break;
    if (ch == '/' && line[i + 1] == '*') {
      block = 1;
      out[w++] = ' ';
      i += 2;
      continue;
    }
    out[w++] = ch;
    i++;
  }
  out[w] = '\0';
  if (in_block_comment)
    *in_block_comment = block;
  trim_trailing_ws(out);
}

static const char *audit_find_matching_paren(const char *open) {
  if (!open || *open != '(')
    return NULL;
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = open; *p; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '(') {
      depth++;
      continue;
    }
    if (ch == ')') {
      depth--;
      if (depth == 0)
        return p;
    }
  }
  return NULL;
}

static int audit_span_has_top_level_comma(const char *start, const char *end) {
  if (!start || !end || end < start)
    return 0;
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = start; p < end; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (is_close_delim(ch)) {
      if (depth > 0)
        depth--;
      continue;
    }
    if (ch == ',' && depth == 0)
      return 1;
  }
  return 0;
}

static int audit_simple_free_arg(const char *raw, char *arg, size_t arg_sz,
                                 int *col_out) {
  if (!raw || !arg || arg_sz == 0)
    return 0;
  char code[8192];
  audit_code_line(raw, 1, code, sizeof(code));
  const char *s = lstrip_ws(code);
  if (strncmp(s, "free", 4) != 0 ||
      (isalnum((unsigned char)s[4]) || s[4] == '_'))
    return 0;
  const char *p = s + 4;
  while (*p == ' ' || *p == '\t')
    p++;
  if (*p != '(')
    return 0;
  const char *close = audit_find_matching_paren(p);
  if (!close)
    return 0;
  const char *tail = close + 1;
  while (*tail == ' ' || *tail == '\t')
    tail++;
  if (*tail != '\0')
    return 0;
  const char *a = p + 1;
  const char *b = close;
  while (a < b && isspace((unsigned char)*a))
    a++;
  while (b > a && isspace((unsigned char)b[-1]))
    b--;
  if (a >= b || audit_span_has_top_level_comma(a, b))
    return 0;
  size_t n = (size_t)(b - a);
  if (n >= arg_sz)
    n = arg_sz - 1;
  memmove(arg, a, n);
  arg[n] = '\0';
  if (col_out) {
    const char *raw_s = lstrip_ws(raw);
    *col_out = (int)(raw_s - raw) + 1;
  }
  return 1;
}

static void audit_add_variadic_free_findings(const char *path, StrVec *lines,
                                             IssueVec *issues,
                                             AuditStats *stats) {
  if (!nyt_ends_with(path, ".ny") || !lines)
    return;
  size_t i = 0;
  while (i < lines->len) {
    char first_arg[128];
    int first_col = 1;
    if (!audit_simple_free_arg(lines->items[i], first_arg, sizeof(first_arg),
                               &first_col)) {
      i++;
      continue;
    }
    char sample[384] = {0};
    audit_str_append(sample, sizeof(sample), first_arg);
    size_t start = i;
    size_t count = 1;
    i++;
    while (i < lines->len) {
      char arg[128];
      int col = 1;
      if (!audit_simple_free_arg(lines->items[i], arg, sizeof(arg), &col))
        break;
      if (count < 5)
        audit_sample_append(sample, sizeof(sample), ", ", arg);
      count++;
      i++;
    }
    if (count >= 2) {
      char msg[256];
      char note[512];
      snprintf(msg, sizeof(msg),
               "%zu adjacent free() calls can use variadic free", count);
      snprintf(note, sizeof(note), "collapse cleanup to free(%s%s)", sample,
               count > 5 ? ", ..." : "");
      issue_push(issues, path, (int)start + 1, first_col, "NYAUD4204", "note",
                 msg, note);
      stats->findings++;
      stats->trim_targets++;
    }
  }
}

static const char *audit_branch_condition_bounds(const char *line,
                                                 const char **close_out) {
  if (close_out)
    *close_out = NULL;
  const char *s = lstrip_ws(line);
  const char *p = NULL;
  if (audit_starts_keyword(s, "if"))
    p = s + 2;
  else if (audit_starts_keyword(s, "elif"))
    p = s + 4;
  else if (audit_starts_keyword(s, "while"))
    p = s + 5;
  else if (audit_starts_keyword(s, "for"))
    p = s + 3;
  else {
    p = find_outside_string(s, "else if");
    if (p)
      p += 7;
  }
  if (!p)
    return NULL;
  while (*p == ' ' || *p == '\t')
    p++;
  if (*p != '(') {
    size_t brace_idx = fmt_control_body_brace(s, (size_t)(p - s));
    if (brace_idx == (size_t)-1 || s + brace_idx <= p)
      return NULL;
    if (close_out)
      *close_out = s + brace_idx;
    return p;
  }
  while (*p && *p != '(')
    p++;
  if (*p != '(')
    return NULL;
  const char *close = audit_find_matching_paren(p);
  if (!close)
    return NULL;
  if (close_out)
    *close_out = close;
  return p + 1;
}

static int audit_extract_branch_condition(const char *line, char *out,
                                          size_t out_sz) {
  const char *close = NULL;
  const char *open = audit_branch_condition_bounds(line, &close);
  if (!open || !close || close <= open || !out || out_sz == 0)
    return 0;
  copy_trim_span(out, out_sz, open, close);
  return out[0] != '\0';
}

static int audit_condition_has_assignment(const char *cond) {
  int quote = 0, esc = 0;
  for (const char *p = cond ? cond : ""; *p; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch != '=')
      continue;
    char prev = p > cond ? p[-1] : 0;
    char next = p[1];
    if (next == '=' || next == '>' || prev == '=' || prev == '!' ||
        prev == '<' || prev == '>' || prev == ':' || prev == '+' ||
        prev == '-' || prev == '*' || prev == '/' || prev == '%')
      continue;
    return 1;
  }
  return 0;
}

static int audit_condition_is_constant_branch(const char *cond) {
  char buf[128];
  copy_trim_span(buf, sizeof(buf), cond, NULL);
  return strcmp(buf, "true") == 0 || strcmp(buf, "false") == 0 ||
         strcmp(buf, "nil") == 0 || strcmp(buf, "0") == 0 ||
         strcmp(buf, "1") == 0;
}

static void audit_compact_expr(const char *src, char *out, size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  if (!src)
    return;
  int quote = 0, esc = 0;
  size_t w = 0;
  for (const char *p = src; *p && w + 1 < out_sz; p++) {
    char ch = *p;
    if (quote) {
      out[w++] = ch;
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (ch == '"' || ch == '\'') {
      quote = ch;
      out[w++] = ch;
      continue;
    }
    if (isspace((unsigned char)ch))
      continue;
    out[w++] = ch;
  }
  out[w] = '\0';
}

static int audit_same_expr(const char *a, const char *b) {
  char ca[512], cb[512];
  audit_compact_expr(a, ca, sizeof(ca));
  audit_compact_expr(b, cb, sizeof(cb));
  return ca[0] && strcmp(ca, cb) == 0;
}

static int audit_previous_branch_same_condition(StrVec *lines, size_t idx,
                                                int is_ny_file, int indent,
                                                const char *cond) {
  if (!lines || !cond || !*cond || idx == 0)
    return 0;
  int scanned = 0;
  for (size_t j = idx; j-- > 0 && scanned < 200;) {
    scanned++;
    char code[4096];
    audit_code_line(lines->items[j], is_ny_file, code, sizeof(code));
    const char *s = lstrip_ws(code);
    if (!*s)
      continue;
    int jindent = audit_line_indent(code);
    if (jindent < indent)
      break;
    if (jindent > indent)
      continue;
    char prev_cond[512];
    if (audit_extract_branch_condition(code, prev_cond, sizeof(prev_cond))) {
      if (audit_same_expr(cond, prev_cond))
        return (int)j + 1;
      if (!audit_starts_keyword(s, "elif") &&
          !find_outside_string(s, "else if"))
        return 0;
      continue;
    }
    if (*s == '}')
      continue;
    break;
  }
  return 0;
}

static int audit_condition_duplicate_symbol_operand(const char *cond,
                                                    const char *op, char *dup,
                                                    size_t dup_sz) {
  if (!cond || !op || strlen(op) != 2)
    return 0;
  char seen[16][160];
  int seen_count = 0;
  const char *start = cond;
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = cond;; p++) {
    char ch = *p;
    int at_end = ch == '\0';
    if (!at_end && quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (!at_end && (ch == '"' || ch == '\'')) {
      quote = ch;
      continue;
    }
    if (!at_end && is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (!at_end && is_close_delim(ch)) {
      if (depth > 0)
        depth--;
      continue;
    }
    int split = at_end || (depth == 0 && ch == op[0] && p[1] == op[1]);
    if (!split)
      continue;
    char item[160];
    copy_trim_span(item, sizeof(item), start, p);
    char compact[160];
    audit_compact_expr(item, compact, sizeof(compact));
    if (compact[0]) {
      for (int i = 0; i < seen_count; i++) {
        if (strcmp(seen[i], compact) == 0) {
          if (dup && dup_sz > 0)
            snprintf(dup, dup_sz, "%s", item);
          return 1;
        }
      }
      if (seen_count < 16) {
        snprintf(seen[seen_count], sizeof(seen[seen_count]), "%s", compact);
        seen_count++;
      }
    }
    if (at_end)
      break;
    p++;
    start = p + 1;
  }
  return 0;
}

static int audit_condition_duplicate_logical_operand(const char *cond,
                                                     char *dup, size_t dup_sz,
                                                     char *op_out,
                                                     size_t op_out_sz) {
  if (audit_condition_duplicate_symbol_operand(cond, "&&", dup, dup_sz)) {
    if (op_out && op_out_sz > 0)
      snprintf(op_out, op_out_sz, "&&");
    return 1;
  }
  if (audit_condition_duplicate_symbol_operand(cond, "||", dup, dup_sz)) {
    if (op_out && op_out_sz > 0)
      snprintf(op_out, op_out_sz, "||");
    return 1;
  }
  return 0;
}

static int audit_trim_unwrapped_expr(const char *src, char *out,
                                     size_t out_sz) {
  if (!out || out_sz == 0)
    return 0;
  copy_trim_span(out, out_sz, src, NULL);
  while (out[0] == '(') {
    const char *close = audit_find_matching_paren(out);
    if (!close)
      break;
    const char *tail = close + 1;
    while (*tail == ' ' || *tail == '\t')
      tail++;
    if (*tail != '\0')
      break;
    char inner[512];
    copy_trim_span(inner, sizeof(inner), out + 1, close);
    snprintf(out, out_sz, "%s", inner);
  }
  return out[0] != '\0';
}

static int audit_extract_simple_comparison(const char *expr, char *lhs,
                                           size_t lhs_sz, char *op,
                                           size_t op_sz, char *rhs,
                                           size_t rhs_sz) {
  if (!expr || !lhs || !op || !rhs || lhs_sz == 0 || op_sz == 0 || rhs_sz == 0)
    return 0;
  lhs[0] = '\0';
  op[0] = '\0';
  rhs[0] = '\0';
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = expr; *p; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (is_close_delim(ch)) {
      if (depth > 0)
        depth--;
      continue;
    }
    if (depth != 0)
      continue;

    const char *found = NULL;
    size_t op_len = 0;
    if ((ch == '=' && p[1] == '=') || (ch == '!' && p[1] == '=') ||
        (ch == '<' && p[1] == '=') || (ch == '>' && p[1] == '=')) {
      found = p;
      op_len = 2;
    } else if ((ch == '<' && p[1] != '<') || (ch == '>' && p[1] != '>')) {
      found = p;
      op_len = 1;
    }
    if (!found)
      continue;
    copy_trim_span(lhs, lhs_sz, expr, found);
    copy_trim_span(op, op_sz, found, found + op_len);
    copy_trim_span(rhs, rhs_sz, found + op_len, NULL);
    return lhs[0] != '\0' && rhs[0] != '\0';
  }
  return 0;
}

static int audit_expr_is_literalish(const char *expr) {
  char buf[160];
  copy_trim_span(buf, sizeof(buf), expr, NULL);
  if (!buf[0])
    return 0;
  if (buf[0] == '"' || buf[0] == '\'')
    return 1;
  if (isdigit((unsigned char)buf[0]) ||
      ((buf[0] == '-' || buf[0] == '+') && isdigit((unsigned char)buf[1])))
    return 1;
  return strcmp(buf, "true") == 0 || strcmp(buf, "false") == 0 ||
         strcmp(buf, "nil") == 0;
}

static int audit_expr_has_call(const char *expr) {
  int quote = 0, esc = 0;
  for (const char *p = expr ? expr : ""; *p; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '(')
      return 1;
  }
  return 0;
}

static void audit_copy_cstr(char *dst, size_t dst_sz, const char *src) {
  if (!dst || dst_sz == 0)
    return;
  if (!src)
    src = "";
  size_t n = strlen(src);
  if (n >= dst_sz)
    n = dst_sz - 1;
  memmove(dst, src, n);
  dst[n] = '\0';
}

static int audit_condition_self_comparison(const char *cond, char *lhs_out,
                                           size_t lhs_sz, char *op_out,
                                           size_t op_sz) {
  const char *start = cond ? cond : "";
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = start;; p++) {
    char ch = *p;
    int at_end = ch == '\0';
    if (!at_end && quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (!at_end && (ch == '"' || ch == '\'')) {
      quote = ch;
      continue;
    }
    if (!at_end && is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (!at_end && is_close_delim(ch)) {
      if (depth > 0)
        depth--;
      continue;
    }
    int split = at_end || (depth == 0 && ((ch == '&' && p[1] == '&') ||
                                          (ch == '|' && p[1] == '|')));
    if (!split)
      continue;

    char raw[512], seg[512], lhs[256], op[8], rhs[256], ca[256], cb[256];
    copy_trim_span(raw, sizeof(raw), start, p);
    audit_trim_unwrapped_expr(raw, seg, sizeof(seg));
    if (audit_extract_simple_comparison(seg, lhs, sizeof(lhs), op, sizeof(op),
                                        rhs, sizeof(rhs)) &&
        !audit_expr_has_call(lhs) && !audit_expr_has_call(rhs)) {
      audit_compact_expr(lhs, ca, sizeof(ca));
      audit_compact_expr(rhs, cb, sizeof(cb));
      if (ca[0] && strcmp(ca, cb) == 0) {
        if (lhs_out && lhs_sz > 0)
          audit_copy_cstr(lhs_out, lhs_sz, lhs);
        if (op_out && op_sz > 0)
          audit_copy_cstr(op_out, op_sz, op);
        return 1;
      }
    }
    if (at_end)
      break;
    p++;
    start = p + 1;
  }
  return 0;
}

static int audit_condition_literal_pair_conflict(
    const char *cond, const char *split_op, const char *cmp_op, char *lhs_out,
    size_t lhs_sz, char *first_out, size_t first_sz, char *second_out,
    size_t second_sz) {
  char seen_lhs[16][160];
  char seen_rhs[16][160];
  char seen_rhs_raw[16][160];
  int seen_count = 0;
  const char *start = cond ? cond : "";
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = start;; p++) {
    char ch = *p;
    int at_end = ch == '\0';
    if (!at_end && quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (!at_end && (ch == '"' || ch == '\'')) {
      quote = ch;
      continue;
    }
    if (!at_end && is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (!at_end && is_close_delim(ch)) {
      if (depth > 0)
        depth--;
      continue;
    }
    int split =
        at_end || (depth == 0 && ch == split_op[0] && p[1] == split_op[1]);
    if (!split)
      continue;

    char raw[512], seg[512], lhs[256], op[8], rhs[256], lhs_key[160],
        rhs_key[160];
    copy_trim_span(raw, sizeof(raw), start, p);
    audit_trim_unwrapped_expr(raw, seg, sizeof(seg));
    if (audit_extract_simple_comparison(seg, lhs, sizeof(lhs), op, sizeof(op),
                                        rhs, sizeof(rhs)) &&
        strcmp(op, cmp_op) == 0 && audit_expr_is_literalish(rhs) &&
        !audit_expr_has_call(lhs)) {
      audit_compact_expr(lhs, lhs_key, sizeof(lhs_key));
      audit_compact_expr(rhs, rhs_key, sizeof(rhs_key));
      for (int i = 0; i < seen_count; i++) {
        if (strcmp(seen_lhs[i], lhs_key) == 0 &&
            strcmp(seen_rhs[i], rhs_key) != 0) {
          if (lhs_out && lhs_sz > 0)
            audit_copy_cstr(lhs_out, lhs_sz, lhs);
          if (first_out && first_sz > 0)
            audit_copy_cstr(first_out, first_sz, seen_rhs_raw[i]);
          if (second_out && second_sz > 0)
            audit_copy_cstr(second_out, second_sz, rhs);
          return 1;
        }
      }
      if (seen_count < 16 && lhs_key[0] && rhs_key[0]) {
        audit_copy_cstr(seen_lhs[seen_count], sizeof(seen_lhs[seen_count]),
                        lhs_key);
        audit_copy_cstr(seen_rhs[seen_count], sizeof(seen_rhs[seen_count]),
                        rhs_key);
        audit_copy_cstr(seen_rhs_raw[seen_count],
                        sizeof(seen_rhs_raw[seen_count]), rhs);
        seen_count++;
      }
    }
    if (at_end)
      break;
    p++;
    start = p + 1;
  }
  return 0;
}

static int audit_c_empty_control_body(const char *line) {
  const char *s = lstrip_ws(line);
  if (!audit_starts_keyword(s, "if") && !audit_starts_keyword(s, "while") &&
      !audit_starts_keyword(s, "for"))
    return 0;
  const char *close = NULL;
  if (!audit_branch_condition_bounds(s, &close) || !close)
    return 0;
  close++;
  while (*close == ' ' || *close == '\t')
    close++;
  return *close == ';';
}

static const char *audit_unsafe_c_call(const char *line) {
  static const char *calls[] = {"strcpy",   "strcat", "sprintf",
                                "vsprintf", "gets",   NULL};
  char code[4096];
  size_t written = 0;
  int quote = 0, escaped = 0;
  for (size_t i = 0; line && line[i] && written + 1 < sizeof(code);) {
    char ch = line[i];
    if (quote) {
      if (escaped)
        escaped = 0;
      else if (ch == '\\')
        escaped = 1;
      else if (ch == quote)
        quote = 0;
      i++;
      continue;
    }
    if (ch == '"' || ch == '\'') {
      quote = ch;
      i++;
      continue;
    }
    if (ch == '/' && line[i + 1] == '/')
      break;
    if (ch == '/' && line[i + 1] == '*') {
      i += 2;
      while (line[i] && !(line[i] == '*' && line[i + 1] == '/'))
        i++;
      if (line[i])
        i += 2;
      continue;
    }
    code[written++] = ch;
    i++;
  }
  code[written] = '\0';
  for (int i = 0; calls[i]; i++) {
    if (audit_line_has_plain_call(code, calls[i]))
      return calls[i];
  }
  return NULL;
}

static int audit_ny_fn_return_type(const char *sig, char *out, size_t out_sz) {
  if (!out || out_sz == 0)
    return 0;
  out[0] = '\0';
  const char *p = lstrip_ws(sig);
  if (!starts_with_word(p, "fn"))
    return 0;
  const char *open = find_outside_string(p, "(");
  const char *close = audit_find_matching_paren(open);
  if (!close)
    return 0;
  p = close + 1;
  while (*p == ' ' || *p == '\t')
    p++;
  if (*p != ':')
    return 0;
  p++;
  while (*p == ' ' || *p == '\t')
    p++;
  const char *start = p;
  while (*p && !isspace((unsigned char)*p) && *p != '{' && *p != ',')
    p++;
  copy_trim_span(out, out_sz, start, p);
  return out[0] != '\0';
}

static int audit_return_type_allows_nil(const char *ret) {
  if (!ret || !*ret)
    return 1;
  return strcmp(ret, "any") == 0 || strcmp(ret, "nil") == 0 || ret[0] == '*' ||
         ret[0] == '?' || strstr(ret, "nil") != NULL ||
         strstr(ret, "optional") != NULL;
}

static int audit_condition_counter_name(const char *cond, char *out,
                                        size_t out_sz) {
  if (!out || out_sz == 0)
    return 0;
  out[0] = '\0';
  const char *p = lstrip_ws(cond);
  if (!(isalpha((unsigned char)*p) || *p == '_'))
    return 0;
  const char *start = p;
  while (isalnum((unsigned char)*p) || *p == '_')
    p++;
  const char *end = p;
  while (*p == ' ' || *p == '\t')
    p++;
  if (!(*p == '<' || *p == '>' || (*p == '!' && p[1] == '=')))
    return 0;
  copy_trim_span(out, out_sz, start, end);
  return out[0] != '\0';
}

static int audit_line_modifies_name(const char *line, const char *name) {
  if (!line || !name || !*name)
    return 0;
  const char *ops[] = {"=",  "+=",  "-=",  "*=",  "**=", "/=", "%=",
                       "^=", "^^=", "<<=", ">>=", "&=",  "|=", NULL};
  size_t name_len = strlen(name);
  for (int i = 0; ops[i]; i++) {
    size_t op_len = strlen(ops[i]);
    const char *scan = line;
    while ((scan = find_outside_string(scan, name)) != NULL) {
      /*
       * Match an identifier, then allow compact `x+=1` as well as `x += 1`.
       * The boundary checks avoid treating `value` as an update to `val` and
       * avoid classifying `x==y` as an assignment.
       */
      if ((scan == line ||
           !(isalnum((unsigned char)scan[-1]) || scan[-1] == '_'))) {
        const char *op = scan + name_len;
        while (*op == ' ' || *op == '\t')
          op++;
        if (strncmp(op, ops[i], op_len) == 0 &&
            (strcmp(ops[i], "=") != 0 || op[1] != '='))
          return 1;
      }
      scan += name_len ? name_len : 1;
    }
  }
  char needle[160];
  snprintf(needle, sizeof(needle), "%s,", name);
  const char *tuple = find_outside_string(line, needle);
  if (tuple && find_outside_string(tuple + strlen(needle), "="))
    return 1;
  snprintf(needle, sizeof(needle), "%s++", name);
  if (find_outside_string(line, needle))
    return 1;
  snprintf(needle, sizeof(needle), "%s--", name);
  if (find_outside_string(line, needle))
    return 1;
  snprintf(needle, sizeof(needle), "++%s", name);
  if (find_outside_string(line, needle))
    return 1;
  snprintf(needle, sizeof(needle), "--%s", name);
  return find_outside_string(line, needle) != NULL;
}

static int audit_ny_line_ends_expr_continuation(const char *line) {
  if (!line)
    return 0;
  const char *p = line + strlen(line);
  while (p > line && isspace((unsigned char)p[-1]))
    p--;
  if (p <= line)
    return 0;
  char ch = p[-1];
  return ch == '+' || ch == '-' || ch == '*' || ch == '/' || ch == '%' ||
         ch == '&' || ch == '|' || ch == '^' || ch == ',' || ch == '.' ||
         ch == '?' || ch == ':';
}

static int audit_ny_line_starts_expr_continuation(const char *line) {
  const char *s = lstrip_ws(line);
  if (!*s)
    return 0;
  return *s == '.' || *s == '+' || *s == '-' || *s == '*' || *s == '/' ||
         *s == '%' || *s == '&' || *s == '|' || *s == '^' || *s == '?' ||
         *s == ':';
}

static int audit_ny_next_line_continues_expr(StrVec *lines, size_t idx,
                                             int indent) {
  if (!lines)
    return 0;
  for (size_t j = idx + 1; j < lines->len; j++) {
    char code[4096];
    audit_code_line(lines->items[j], 1, code, sizeof(code));
    const char *s = lstrip_ws(code);
    if (!*s)
      continue;
    if (audit_line_indent(code) <= indent)
      return 0;
    return audit_ny_line_starts_expr_continuation(s);
  }
  return 0;
}

static int audit_ny_while_counter_advances(StrVec *lines, size_t idx,
                                           const char *counter) {
  int depth = 0;
  int saw_body = 0;
  for (size_t j = idx; j < lines->len; j++) {
    char code[4096];
    audit_code_line(lines->items[j], 1, code, sizeof(code));
    if (j > idx && audit_line_modifies_name(code, counter))
      return 1;
    depth += audit_line_brace_delta(code);
    if (j == idx && depth <= 0)
      return 1;
    if (j > idx)
      saw_body = 1;
    if (saw_body && depth <= 0)
      break;
  }
  return 0;
}

typedef struct {
  int depth;
  int key_count;
  char keys[64][128];
  int lines[64];
} AuditDictKeyFrame;

static int audit_line_string_dict_key(const char *line, char *key,
                                      size_t key_sz) {
  if (!key || key_sz == 0)
    return 0;
  key[0] = '\0';
  const char *s = lstrip_ws(line);
  if (*s != '"' && *s != '\'')
    return 0;
  char quote = *s++;
  const char *start = s;
  int esc = 0;
  while (*s) {
    if (esc) {
      esc = 0;
    } else if (*s == '\\') {
      esc = 1;
    } else if (*s == quote) {
      const char *end = s++;
      while (*s == ' ' || *s == '\t')
        s++;
      if (*s != ':')
        return 0;
      copy_trim_span(key, key_sz, start, end);
      return key[0] != '\0';
    }
    s++;
  }
  return 0;
}

static void audit_line_curly_counts(const char *line, int *opens, int *closes) {
  if (opens)
    *opens = 0;
  if (closes)
    *closes = 0;
  int quote = 0, esc = 0;
  for (const char *p = line ? line : ""; *p; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch == '{' && opens)
      (*opens)++;
    else if (ch == '}' && closes)
      (*closes)++;
  }
}

static void audit_push_bug(IssueVec *issues, AuditStats *stats,
                           const char *path, int line, const char *code,
                           const char *sev, const char *msg, const char *note) {
  issue_push(issues, path, line, 1, code, sev ? sev : "warning", msg, note);
  stats->findings++;
  stats->bug_findings++;
}

static void audit_add_duplicate_dict_key_findings(const char *path,
                                                  StrVec *lines,
                                                  IssueVec *issues,
                                                  AuditStats *stats) {
  AuditDictKeyFrame frames[32];
  int frame_count = 0;
  int curly_depth = 0;
  int quote_state = 0, esc_state = 0;
  memset(frames, 0, sizeof(frames));

  for (size_t i = 0; i < lines->len; i++) {
    int quote_before = quote_state;
    int starts_close = 0;
    count_brace_delta_state(lines->items[i], &starts_close, &quote_state,
                            &esc_state);

    char code[4096];
    audit_code_line(lines->items[i], 1, code, sizeof(code));
    if (!quote_before && !quote_state) {
      char key[128];
      if (frame_count > 0 &&
          audit_line_string_dict_key(code, key, sizeof(key))) {
        AuditDictKeyFrame *frame = &frames[frame_count - 1];
        for (int k = 0; k < frame->key_count; k++) {
          if (strcmp(frame->keys[k], key) == 0) {
            char msg[320];
            snprintf(msg, sizeof(msg),
                     "duplicate dictionary key \"%s\" also appears on line %d",
                     key, frame->lines[k]);
            audit_push_bug(issues, stats, path, (int)i + 1, "NYAUD1113",
                           "warning", msg,
                           "delete the earlier key or merge the values before "
                           "constructing the dict");
            break;
          }
        }
        if (frame->key_count < 64) {
          snprintf(frame->keys[frame->key_count],
                   sizeof(frame->keys[frame->key_count]), "%s", key);
          frame->lines[frame->key_count] = (int)i + 1;
          frame->key_count++;
        }
      }
    }

    int opens = 0, closes = 0;
    audit_line_curly_counts(code, &opens, &closes);
    for (int k = 0; k < opens && frame_count < 32; k++) {
      AuditDictKeyFrame *frame = &frames[frame_count++];
      memset(frame, 0, sizeof(*frame));
      frame->depth = curly_depth + k + 1;
    }
    curly_depth += opens - closes;
    if (curly_depth < 0)
      curly_depth = 0;
    while (frame_count > 0 && frames[frame_count - 1].depth > curly_depth)
      frame_count--;
  }
}

typedef struct {
  char token[128];
  int line;
} AuditCaseArm;

static void audit_normalize_case_token(char *token) {
  if (!token)
    return;
  char *s = (char *)lstrip_ws(token);
  if (s != token)
    memmove(token, s, strlen(s) + 1);
  trim_trailing_ws(token);
  while (token[0] == '{' || token[0] == '}') {
    memmove(token, token + 1, strlen(token));
    s = (char *)lstrip_ws(token);
    if (s != token)
      memmove(token, s, strlen(s) + 1);
    trim_trailing_ws(token);
  }
}

static int audit_case_token_is_value(const char *token) {
  if (!token || !*token)
    return 0;
  if (strcmp(token, "_") == 0)
    return 0;
  if (starts_with_word(token, "case") || starts_with_word(token, "if") ||
      starts_with_word(token, "elif") || starts_with_word(token, "else"))
    return 0;
  return 1;
}

static void audit_add_case_token(const char *path, int ln, const char *raw,
                                 AuditCaseArm *seen, int *seen_count,
                                 IssueVec *issues, AuditStats *stats) {
  char token[128];
  copy_trim_span(token, sizeof(token), raw, NULL);
  char *guard = strstr(token, " if ");
  if (guard) {
    *guard = '\0';
    trim_trailing_ws(token);
  }
  audit_normalize_case_token(token);
  if (!audit_case_token_is_value(token))
    return;
  for (int i = 0; i < *seen_count; i++) {
    if (strcmp(seen[i].token, token) == 0) {
      char msg[320];
      snprintf(msg, sizeof(msg), "case arm '%s' already appears on line %d",
               token, seen[i].line);
      audit_push_bug(issues, stats, path, ln, "NYAUD1114", "warning", msg,
                     "case arms are first-match; remove the duplicate arm or "
                     "merge the bodies");
      return;
    }
  }
  if (*seen_count < 128) {
    snprintf(seen[*seen_count].token, sizeof(seen[*seen_count].token), "%s",
             token);
    seen[*seen_count].line = ln;
    (*seen_count)++;
  }
}

static void
audit_add_case_arm_tokens_from_line(const char *path, int ln, const char *line,
                                    AuditCaseArm *seen, int *seen_count,
                                    IssueVec *issues, AuditStats *stats) {
  const char *arrow = find_outside_string(line, "->");
  if (!arrow)
    return;
  const char *start = line;
  for (const char *p = line; p < arrow; p++) {
    if (*p == '{')
      start = p + 1;
  }
  char head[512];
  copy_trim_span(head, sizeof(head), start, arrow);
  char *guard = strstr(head, " if ");
  if (guard)
    *guard = '\0';
  const char *piece = head;
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = head;; p++) {
    char ch = *p;
    int at_end = ch == '\0';
    if (!at_end && quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (!at_end && (ch == '"' || ch == '\'')) {
      quote = ch;
      continue;
    }
    if (!at_end && is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (!at_end && is_close_delim(ch)) {
      if (depth > 0)
        depth--;
      continue;
    }
    if (!at_end && !(depth == 0 && ch == ','))
      continue;
    char token[160];
    copy_trim_span(token, sizeof(token), piece, p);
    audit_add_case_token(path, ln, token, seen, seen_count, issues, stats);
    if (at_end)
      break;
    piece = p + 1;
  }
}

static void audit_add_duplicate_case_arm_findings(const char *path,
                                                  StrVec *lines,
                                                  IssueVec *issues,
                                                  AuditStats *stats) {
  AuditCaseArm seen[128];
  int seen_count = 0;
  int in_case = 0;
  int depth = 0;

  for (size_t i = 0; i < lines->len; i++) {
    char code[4096];
    audit_code_line(lines->items[i], 1, code, sizeof(code));
    const char *s = lstrip_ws(code);
    if (!*s)
      continue;
    if (starts_with_word(s, "case")) {
      in_case = 1;
      depth = 0;
      seen_count = 0;
    }
    if (in_case)
      audit_add_case_arm_tokens_from_line(path, (int)i + 1, s, seen,
                                          &seen_count, issues, stats);
    if (in_case) {
      depth += audit_line_brace_delta(code);
      if (depth <= 0) {
        in_case = 0;
        seen_count = 0;
      }
    }
  }
}

static int audit_literal_zero_at(const char *p) {
  while (*p == ' ' || *p == '\t')
    p++;
  int paren = 0;
  if (*p == '(') {
    paren = 1;
    p++;
    while (*p == ' ' || *p == '\t')
      p++;
  }
  if (*p == '+')
    p++;
  if (*p != '0')
    return 0;
  int saw_digit = 0;
  int nonzero = 0;
  while (isdigit((unsigned char)*p) || *p == '_' || *p == '.') {
    if (isdigit((unsigned char)*p)) {
      saw_digit = 1;
      if (*p != '0')
        nonzero = 1;
    }
    p++;
  }
  if (!saw_digit || nonzero)
    return 0;
  while (*p == ' ' || *p == '\t')
    p++;
  if (paren) {
    if (*p != ')')
      return 0;
    p++;
    while (*p == ' ' || *p == '\t')
      p++;
  }
  return !(isalnum((unsigned char)*p) || *p == '_' || *p == '.');
}

static int audit_line_literal_zero_divisor(const char *line, char *op_out,
                                           size_t op_out_sz) {
  int quote = 0, esc = 0;
  for (const char *p = line ? line : ""; *p; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch != '/' && ch != '%')
      continue;
    if ((ch == '/' && (p[1] == '/' || p[1] == '*' || p[1] == '=')) ||
        (ch == '%' && p[1] == '='))
      continue;
    if (!audit_literal_zero_at(p + 1))
      continue;
    if (op_out && op_out_sz > 0)
      snprintf(op_out, op_out_sz, "%c", ch);
    return 1;
  }
  return 0;
}

static int audit_line_negative_index(const char *line, char *idx_out,
                                     size_t idx_sz) {
  int quote = 0, esc = 0;
  for (const char *p = line ? line : ""; *p; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (ch != '[')
      continue;
    const char *prev = p;
    while (prev > line && isspace((unsigned char)prev[-1]))
      prev--;
    if (prev <= line)
      continue;
    unsigned char before = (unsigned char)prev[-1];
    if (isalnum(before) || before == '_') {
      const char *word = prev - 1;
      while (word > line &&
             (isalnum((unsigned char)word[-1]) || word[-1] == '_'))
        word--;
      size_t word_len = (size_t)(prev - word);
      if (word_len == 6 && strncmp(word, "return", 6) == 0)
        continue;
    }
    if (!(isalnum(before) || before == '_' || before == ')' || before == ']'))
      continue;
    const char *q = p + 1;
    while (*q == ' ' || *q == '\t')
      q++;
    if (*q != '-' || !isdigit((unsigned char)q[1]))
      continue;
    const char *end = q + 2;
    while (isdigit((unsigned char)*end) || *end == '_')
      end++;
    if (idx_out && idx_sz > 0)
      copy_trim_span(idx_out, idx_sz, q, end);
    return 1;
  }
  return 0;
}

static const char *audit_find_plain_call_open(const char *line,
                                              const char *name) {
  if (!line || !name || !*name)
    return NULL;
  size_t name_len = strlen(name);
  int quote = 0, esc = 0;
  for (size_t i = 0; line[i]; i++) {
    char ch = line[i];
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (!(isalpha((unsigned char)ch) || ch == '_'))
      continue;
    size_t start = i;
    while (isalnum((unsigned char)line[i]) || line[i] == '_')
      i++;
    size_t end = i;
    if (end - start != name_len || memcmp(line + start, name, name_len) != 0) {
      i = end ? end - 1 : start;
      continue;
    }
    unsigned char prev = start == 0 ? 0 : (unsigned char)line[start - 1];
    if (prev == '.' || isalnum(prev) || prev == '_') {
      i = end ? end - 1 : start;
      continue;
    }
    while (line[i] == ' ' || line[i] == '\t')
      i++;
    if (line[i] == '(')
      return line + i;
    i = end ? end - 1 : start;
  }
  return NULL;
}

static int audit_call_first_arg(const char *open, char *out, size_t out_sz) {
  if (!open || *open != '(' || !out || out_sz == 0)
    return 0;
  const char *close = audit_find_matching_paren(open);
  if (!close)
    return 0;
  const char *start = open + 1;
  const char *end = close;
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = start; p < close; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (is_close_delim(ch)) {
      if (depth > 0)
        depth--;
      continue;
    }
    if (ch == ',' && depth == 0) {
      end = p;
      break;
    }
  }
  copy_trim_span(out, out_sz, start, end);
  return out[0] != '\0';
}

static int audit_expr_is_negative_literal(const char *expr) {
  char buf[160];
  copy_trim_span(buf, sizeof(buf), expr, NULL);
  const char *p = buf;
  if (*p == '(') {
    p++;
    while (*p == ' ' || *p == '\t')
      p++;
  }
  return *p == '-' && isdigit((unsigned char)p[1]);
}

static int audit_line_invalid_alloc_size(const char *line, char *call_out,
                                         size_t call_sz, char *arg_out,
                                         size_t arg_sz) {
  static const char *calls[] = {"malloc", "realloc", "calloc",
                                "list",   "Builder", NULL};
  for (int i = 0; calls[i]; i++) {
    const char *open = audit_find_plain_call_open(line, calls[i]);
    if (!open)
      continue;
    char arg[160];
    if (!audit_call_first_arg(open, arg, sizeof(arg)))
      continue;
    if (!audit_expr_is_negative_literal(arg))
      continue;
    if (call_out && call_sz > 0)
      snprintf(call_out, call_sz, "%s", calls[i]);
    if (arg_out && arg_sz > 0)
      snprintf(arg_out, arg_sz, "%s", arg);
    return 1;
  }
  return 0;
}

static int audit_expr_has_unclosed_delim(const char *expr) {
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = expr ? expr : ""; *p; p++) {
    char ch = *p;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (is_open_delim(ch)) {
      depth++;
      continue;
    }
    if (is_close_delim(ch)) {
      if (depth > 0)
        depth--;
    }
  }
  return depth > 0;
}

static int audit_simple_write_from_line(const char *code, NySimpleAssign *out,
                                        int *is_decl_out) {
  if (is_decl_out)
    *is_decl_out = 0;
  const char *next = NULL;
  if (parse_ny_simple_assign_at(code, code, out, &next) && !next)
    return 1;
  NySimpleDecl decl;
  if (!parse_ny_simple_decl_line(code, &decl))
    return 0;
  if (is_decl_out)
    *is_decl_out = 1;
  snprintf(out->name, sizeof(out->name), "%s", decl.name);
  snprintf(out->rhs, sizeof(out->rhs), "%s", decl.rhs);
  out->indent = decl.indent;
  return 1;
}

static int audit_expr_mentions_name(const char *expr, const char *name) {
  return count_word_occurrences(expr, name) > 0;
}

static int audit_is_overwritten_assignment(const NySimpleAssign *previous,
                                           int previous_is_decl,
                                           int previous_line,
                                           const NySimpleAssign *current,
                                           int current_is_decl,
                                           int current_line,
                                           int ny_source) {
  if (!previous || !current)
    return 0;
  if (ny_source && strcmp(current->name, "_") == 0)
    return 0;
  size_t rhs_len = strlen(current->rhs);
  while (rhs_len > 0 &&
         (current->rhs[rhs_len - 1] == ' ' ||
          current->rhs[rhs_len - 1] == '\t'))
    rhs_len--;
  if (rhs_len > 0 && current->rhs[rhs_len - 1] == '?')
    return 0;
  return previous_line == current_line - 1 && !previous_is_decl &&
         !current_is_decl && previous->indent == current->indent &&
         strcmp(previous->name, current->name) == 0 &&
         !audit_expr_has_unclosed_delim(current->rhs) &&
         !audit_expr_mentions_name(current->rhs, current->name);
}

static int audit_ident_start(unsigned char ch) {
  return isalpha(ch) || ch == '_';
}

static int audit_ident_char(unsigned char ch) {
  return isalnum(ch) || ch == '_';
}

/*
 * Lists are persistent values in Nytrix: append/extend return a replacement
 * list. Restrict this to a standalone receiver call so passing an appended
 * value onward (or assigning it) remains silent.
 */
static int audit_ny_discarded_list_update(const char *line, char *receiver,
                                          size_t receiver_sz, char *method,
                                          size_t method_sz) {
  if (!line)
    return 0;
  const char *s = lstrip_ws(line);
  static const char *blocked[] = {"return", "def",   "mut", "if",
                                  "elif",   "while", "for", "case",
                                  "match",  "defer", NULL};
  for (int i = 0; blocked[i]; i++)
    if (audit_starts_keyword(s, blocked[i]))
      return 0;
  const char *dot = strstr(s, ".append(");
  const char *name = "append";
  if (!dot) {
    dot = strstr(s, ".extend(");
    name = "extend";
  }
  const char *equals = strchr(s, '=');
  if (!dot || (equals && equals < dot))
    return 0;
  const char *open = dot + 1 + strlen(name);
  const char *close = audit_find_matching_paren(open);
  if (!close)
    return 0;
  const char *tail = lstrip_ws(close + 1);
  if (*tail)
    return 0;
  const char *start = s;
  while (start < dot && isspace((unsigned char)*start))
    start++;
  if (start == dot || !audit_ident_start((unsigned char)*start))
    return 0;
  for (const char *p = start; p < dot; p++)
    if (!(audit_ident_char((unsigned char)*p) || *p == '.'))
      return 0;
  copy_trim_span(receiver, receiver_sz, start, dot);
  snprintf(method, method_sz, "%s", name);
  return receiver[0] != '\0';
}

static int audit_ny_empty_dict_binding(const char *line, char *name,
                                       size_t name_sz) {
  if (!line)
    return 0;
  const char *s = lstrip_ws(line);
  if (!audit_starts_keyword(s, "mut") && !audit_starts_keyword(s, "def"))
    return 0;
  s += 3;
  s = lstrip_ws(s);
  const char *start = s;
  if (!audit_ident_start((unsigned char)*s))
    return 0;
  while (audit_ident_char((unsigned char)*s))
    s++;
  copy_trim_span(name, name_sz, start, s);
  s = lstrip_ws(s);
  if (*s++ != '=')
    return 0;
  s = lstrip_ws(s);
  if (s[0] != '{' || s[1] != '}')
    return 0;
  s = lstrip_ws(s + 2);
  return name[0] && *s == '\0';
}

static int audit_ny_receiver_set_call(const char *line, const char *name) {
  if (!line || !name || !*name)
    return 0;
  const char *s = lstrip_ws(line);
  size_t n = strlen(name);
  return strncmp(s, name, n) == 0 && s[n] == '.' &&
         strncmp(s + n, ".set(", 5) == 0;
}

typedef struct {
  char empty[64];
  unsigned char discarded;
  char receiver[128];
  char method[16];
  char *frozen;
} AuditBugHelper;

static void audit_bug_helpers_free(AuditBugHelper *helpers, size_t count) {
  if (!helpers)
    return;
  for (size_t i = 0; i < count; ++i)
    free(helpers[i].frozen);
  free(helpers);
}

static int audit_bug_helpers_parse(char *validated, const int *active,
                                   size_t active_count,
                                   AuditBugHelper *helpers) {
  char *p = validated;
  for (size_t k = 0; k < active_count; ++k) {
    char *limit = strchr(p, '\n');
    if (!limit && k + 1 < active_count)
      return 0;
    int has_nl = limit != NULL;
    if (has_nl)
      *limit = '\0';
    else
      limit = p + strlen(p);
    char *fields[5] = {p, NULL, NULL, NULL, NULL};
    int fi = 0;
    for (char *q = p; q < limit; ++q) {
      if (*q == '\t') {
        if (fi + 1 >= 5)
          return 0;
        *q = '\0';
        fields[++fi] = q + 1;
      }
    }
    if (fi != 4)
      return 0;
    AuditBugHelper *h = &helpers[active[k]];
    snprintf(h->empty, sizeof(h->empty), "%s",
             strcmp(fields[0], "-") == 0 ? "" : fields[0]);
    h->discarded = strcmp(fields[1], "1") == 0;
    snprintf(h->receiver, sizeof(h->receiver), "%s",
             strcmp(fields[2], "-") == 0 ? "" : fields[2]);
    snprintf(h->method, sizeof(h->method), "%s",
             strcmp(fields[3], "-") == 0 ? "" : fields[3]);
    free(h->frozen);
    h->frozen = strcmp(fields[4], "-") == 0 ? NULL : strdup(fields[4]);
    if (strcmp(fields[4], "-") != 0 && !h->frozen)
      return 0;
    p = has_nl ? limit + 1 : limit;
  }
  return *p == '\0';
}

/*
 * Batch the pure Ny bug-helper predicates for one Ny source file. The
 * native helpers below build the reference and remain the fallback.
 */
static AuditBugHelper *audit_bug_helper_batch(const StrVec *lines) {
  if (!lines || !lines->len || lines->len > 100000)
    return NULL;
  FILE *batch = ny_read_begin();
  FILE *reference = batch ? tmpfile() : NULL;
  AuditBugHelper *helpers = calloc(lines->len, sizeof(*helpers));
  int *active = malloc(lines->len * sizeof(*active));
  if (!batch || !reference || !helpers || !active) {
    if (reference)
      fclose(reference);
    if (batch)
      fclose(batch);
    audit_bug_helpers_free(helpers, lines->len);
    free(active);
    return NULL;
  }
  int quote_state = 0, esc_state = 0;
  int frozen_count = 0;
  struct {
    char name[64];
    int line;
    int reported;
  } frozen[32];
  memset(frozen, 0, sizeof(frozen));
  size_t active_count = 0;
  int ok = 1;
  for (size_t i = 0; ok && i < lines->len; ++i) {
    int quote_before = quote_state;
    int starts_close = 0;
    count_brace_delta_state(lines->items[i], &starts_close, &quote_state,
                            &esc_state);
    char code[4096];
    audit_code_line(lines->items[i], 1, code, sizeof(code));
    const char *s = lstrip_ws(code);
    if (!*s || quote_before || quote_state)
      continue;
    int ln = (int)i + 1;
    char empty[64] = {0};
    if (audit_ny_empty_dict_binding(code, empty, sizeof(empty)) &&
        frozen_count < (int)(sizeof(frozen) / sizeof(frozen[0]))) {
      snprintf(frozen[frozen_count].name, sizeof(frozen[frozen_count].name),
               "%s", empty);
      frozen[frozen_count].line = ln;
      frozen_count++;
    }
    char hits[4096] = {0};
    size_t hits_len = 0;
    for (int k = 0; k < frozen_count; ++k) {
      if (!frozen[k].reported &&
          audit_ny_receiver_set_call(code, frozen[k].name)) {
        if (hits_len < sizeof(hits)) {
          int wrote = snprintf(hits + hits_len, sizeof(hits) - hits_len,
                               "%s%s:%d", hits_len ? "," : "",
                               frozen[k].name, frozen[k].line);
          if (wrote > 0)
            hits_len += (size_t)wrote;
          if (hits_len >= sizeof(hits))
            hits_len = sizeof(hits) - 1;
        }
        frozen[k].reported = 1;
      }
    }
    const char *following = i + 1 < lines->len ? lines->items[i + 1] : "";
    while (*following == ' ' || *following == '\t')
      ++following;
    char receiver[128] = {0}, method[16] = {0};
    int discarded = following[0] != '}' &&
                    audit_ny_discarded_list_update(
                        code, receiver, sizeof(receiver), method, sizeof(method));
    AuditBugHelper *h = &helpers[i];
    snprintf(h->empty, sizeof(h->empty), "%s", empty);
    h->discarded = discarded ? 1 : 0;
    snprintf(h->receiver, sizeof(h->receiver), "%s", receiver);
    snprintf(h->method, sizeof(h->method), "%s", method);
    h->frozen = hits[0] ? strdup(hits) : NULL;
    if (hits[0] && !h->frozen) {
      ok = 0;
      break;
    }
    active[active_count++] = (int)i;
    char ln_b[32];
    snprintf(ln_b, sizeof(ln_b), "%d", ln);
    ok = ny_read_field(batch, ln_b) && ny_read_field(batch, code) &&
         ny_read_field(batch, following[0] == '}' ? "1" : "0") &&
         fprintf(reference, "%s\t%s\t%s\t%s\t%s\n",
                 h->empty[0] ? h->empty : "-",
                 h->discarded ? "1" : "0",
                 h->receiver[0] ? h->receiver : "-",
                 h->method[0] ? h->method : "-",
                 h->frozen ? h->frozen : "-") > 0;
  }
  char *validated =
      ok && active_count ? ny_read_verified(batch, "fmt-audit-bug-lines", reference)
                         : NULL;
  fclose(reference);
  fclose(batch);
  if (!validated) {
    free(active);
    goto fail;
  }
  int parsed =
      audit_bug_helpers_parse(validated, active, active_count, helpers);
  free(validated);
  free(active);
  if (!parsed)
    goto fail;
  return helpers;
fail:
  audit_bug_helpers_free(helpers, lines->len);
  return NULL;
}

static int audit_patterns_selftest(void) {
  char receiver[64] = {0};
  char method[16] = {0};
  char dict_name[64] = {0};
  NySimpleAssign discard_before = {0}, discard_after = {0};
  NySimpleAssign value_before = {0}, value_after = {0};
  snprintf(discard_before.name, sizeof(discard_before.name), "_");
  snprintf(discard_after.name, sizeof(discard_after.name), "_");
  snprintf(value_before.name, sizeof(value_before.name), "value");
  snprintf(value_after.name, sizeof(value_after.name), "value");
  snprintf(value_after.rhs, sizeof(value_after.rhs), "next_value()");
  NySimpleAssign continued_value = value_after;
  snprintf(continued_value.rhs, sizeof(continued_value.rhs), "condition ?");
  int ok =
      audit_ny_discarded_list_update("xs.append(2)", receiver, sizeof(receiver),
                                     method, sizeof(method)) &&
      strcmp(receiver, "xs") == 0 && strcmp(method, "append") == 0 &&
      !audit_ny_discarded_list_update("xs = xs.append(2)", receiver,
                                      sizeof(receiver), method,
                                      sizeof(method)) &&
      audit_ny_empty_dict_binding("mut out = {}", dict_name,
                                  sizeof(dict_name)) &&
      strcmp(dict_name, "out") == 0 &&
      audit_ny_receiver_set_call("out.set(\"ok\", true)", dict_name) &&
      !audit_ny_empty_dict_binding("mut out = dict()", dict_name,
                                   sizeof(dict_name)) &&
      !audit_is_overwritten_assignment(&discard_before, 0, 1,
                                       &discard_after, 0, 2, 1) &&
      audit_is_overwritten_assignment(&value_before, 0, 1, &value_after, 0, 2,
                                      1) &&
      !audit_is_overwritten_assignment(&value_before, 0, 1, &continued_value,
                                       0, 2, 1);
  if (!ok)
    fprintf(stderr, "ny-fmt semantic pattern selftest: failed\n");
  return ok ? 0 : 1;
}

static void audit_add_bug_findings(const char *path, StrVec *lines,
                                   IssueVec *issues, AuditStats *stats) {
  const int is_ny_file = nyt_ends_with(path, ".ny");
  const int is_c_file = nyt_ends_with(path, ".c") || nyt_ends_with(path, ".h");
  if (!is_ny_file && !is_c_file)
    return;

  int depth = 0;
  int fn_base_depth = -1;
  char fn_return[64] = {0};
  int nil_return_reported = 0;
  int dead_indent = -1;
  int dead_line = 0;
  int ny_quote_state = 0;
  int ny_esc_state = 0;
  int c_block_comment_state = 0;
  NySimpleAssign last_write;
  int last_write_live = 0;
  int last_write_line = 0;
  int last_write_decl = 0;
  int previous_code_line = 0;
  struct {
    char name[64];
    int line;
    int reported;
  } frozen_dicts[32];
  int frozen_dict_count = 0;
  memset(&last_write, 0, sizeof(last_write));
  memset(frozen_dicts, 0, sizeof(frozen_dicts));
  AuditBugHelper *bug_helpers =
      is_ny_file ? audit_bug_helper_batch(lines) : NULL;

  for (size_t i = 0; i < lines->len; i++) {
    int quote_before = ny_quote_state;
    if (is_ny_file) {
      int starts_close = 0;
      count_brace_delta_state(lines->items[i], &starts_close, &ny_quote_state,
                              &ny_esc_state);
    }
    char code[4096];
    if (is_c_file)
      audit_c_code_line(lines->items[i], &c_block_comment_state, code,
                        sizeof(code));
    else
      audit_code_line(lines->items[i], is_ny_file, code, sizeof(code));
    const char *s = lstrip_ws(code);
    int ln = (int)i + 1;
    int indent = audit_line_indent(code);

    if (!*s) {
      continue;
    }
    if (is_ny_file && (quote_before || ny_quote_state))
      continue;

    if (is_ny_file) {
      if (bug_helpers) {
        AuditBugHelper *h = &bug_helpers[i];
        if (h->frozen && *h->frozen) {
          char *copy = strdup(h->frozen);
          if (copy) {
            char *item = copy;
            while (*item) {
              char *comma = strchr(item, ',');
              if (comma)
                *comma = '\0';
              char *colon = strchr(item, ':');
              int at = 1;
              if (colon) {
                *colon = '\0';
                at = atoi(colon + 1);
              }
              char msg[320];
              snprintf(msg, sizeof(msg),
                       "'%s' was initialized as frozen {} on line %d", item,
                       at);
              audit_push_bug(
                  issues, stats, path, ln, "NYAUD1119", "warning", msg,
                  "use dict() for a mutable accumulator, or seed/clone a "
                  "mutable dictionary before set()");
              if (!comma)
                break;
              item = comma + 1;
            }
            free(copy);
          }
        }
        if (h->discarded) {
          char msg[320];
          snprintf(msg, sizeof(msg), "discarded list.%s result for '%s'",
                   h->method, h->receiver);
          audit_push_bug(issues, stats, path, ln, "NYAUD1120", "warning", msg,
                         "lists are value-typed; reassign the returned list (for "
                         "example, xs = xs.append(value))");
        }
      } else {
        char empty_dict_name[64];
        if (audit_ny_empty_dict_binding(code, empty_dict_name,
                                        sizeof(empty_dict_name)) &&
            frozen_dict_count <
                (int)(sizeof(frozen_dicts) / sizeof(frozen_dicts[0]))) {
          snprintf(frozen_dicts[frozen_dict_count].name,
                   sizeof(frozen_dicts[frozen_dict_count].name), "%s",
                   empty_dict_name);
          frozen_dicts[frozen_dict_count].line = ln;
          frozen_dict_count++;
        }
        for (int k = 0; k < frozen_dict_count; k++) {
          if (!frozen_dicts[k].reported &&
              audit_ny_receiver_set_call(code, frozen_dicts[k].name)) {
            char msg[320];
            snprintf(msg, sizeof(msg),
                     "'%s' was initialized as frozen {} on line %d",
                     frozen_dicts[k].name, frozen_dicts[k].line);
            audit_push_bug(issues, stats, path, ln, "NYAUD1119", "warning", msg,
                           "use dict() for a mutable accumulator, or seed/clone "
                           "a mutable dictionary before set()");
            frozen_dicts[k].reported = 1;
          }
        }
        char receiver[128], method[16];
        /*
         * A closing brace next means this expression is the block's value.
         */
        const char *following = i + 1 < lines->len ? lines->items[i + 1] : "";
        while (*following == ' ' || *following == '\t')
          ++following;
        if (following[0] != '}' &&
            audit_ny_discarded_list_update(code, receiver, sizeof(receiver),
                                           method, sizeof(method))) {
          char msg[320];
          snprintf(msg, sizeof(msg), "discarded list.%s result for '%s'", method,
                   receiver);
          audit_push_bug(
              issues, stats, path, ln, "NYAUD1120", "warning", msg,
              "lists are value-typed; reassign the returned list (for "
              "example, xs = xs.append(value))");
        }
      }
      NySimpleAssign write;
      int write_is_decl = 0;
      int simple_write =
          audit_simple_write_from_line(code, &write, &write_is_decl);
      if (simple_write) {
        if (last_write_live && last_write_line == previous_code_line &&
            audit_is_overwritten_assignment(&last_write, last_write_decl,
                                            last_write_line, &write,
                                            write_is_decl, ln, is_ny_file)) {
          char msg[320];
          snprintf(msg, sizeof(msg),
                   "'%s' is assigned again before any intervening read",
                   write.name);
          audit_push_bug(issues, stats, path, ln, "NYAUD1117", "warning", msg,
                         "delete the overwritten assignment or fold the "
                         "intended value into one expression");
        }
        last_write = write;
        last_write_live = 1;
        last_write_line = ln;
        last_write_decl = write_is_decl;
      } else {
        last_write_live = 0;
        last_write_decl = 0;
      }
    }

    if (dead_line > 0) {
      if (*s == '}' || indent < dead_indent) {
        dead_line = 0;
        dead_indent = -1;
      } else if (indent >= dead_indent && !audit_starts_keyword(s, "else") &&
                 !audit_starts_keyword(s, "elif")) {
        char msg[256];
        snprintf(msg, sizeof(msg), "statement after line %d is unreachable",
                 dead_line);
        audit_push_bug(issues, stats, path, ln, "NYAUD1106", "warning", msg,
                       "delete the dead statement or move it before "
                       "return/break/continue");
        dead_line = 0;
        dead_indent = -1;
      }
    }

    char cond[512];
    if (audit_extract_branch_condition(code, cond, sizeof(cond))) {
      if (is_ny_file && audit_condition_has_assignment(cond)) {
        audit_push_bug(issues, stats, path, ln, "NYAUD1101", "warning",
                       "assignment-like '=' inside branch condition",
                       "use '==' for comparison, or lift intentional "
                       "assignment before the branch");
      }
      if ((audit_starts_keyword(s, "if") || audit_starts_keyword(s, "elif")) &&
          audit_condition_is_constant_branch(cond) &&
          !strstr(path, "/parse/c/tests/")) {
        audit_push_bug(issues, stats, path, ln, "NYAUD1102", "note",
                       "constant branch condition",
                       "delete the dead branch or mark the condition as "
                       "comptime when it is intentional");
      }
      if ((is_ny_file || is_c_file) && (audit_starts_keyword(s, "elif") ||
                                        find_outside_string(s, "else if"))) {
        int prev = audit_previous_branch_same_condition(lines, i, is_ny_file,
                                                        indent, cond);
        if (prev > 0) {
          char msg[256];
          snprintf(msg, sizeof(msg), "branch condition repeats line %d", prev);
          audit_push_bug(
              issues, stats, path, ln, "NYAUD1108", "warning", msg,
              "change the duplicate condition or merge the branch bodies");
        }
      }
      if (is_ny_file || is_c_file) {
        char dup[160], op[4];
        if (audit_condition_duplicate_logical_operand(cond, dup, sizeof(dup),
                                                      op, sizeof(op))) {
          char msg[320];
          snprintf(msg, sizeof(msg), "condition repeats operand '%s' around %s",
                   dup, op);
          /*
           * Repeated calls are emit sequences, not redundant tests.
           */
          if (!strchr(dup, '('))
            audit_push_bug(issues, stats, path, ln, "NYAUD1109", "warning", msg,
                           "delete the duplicate operand or replace it with "
                           "the intended alternate check");
        }
        char lhs[160], rhs_a[160], rhs_b[160];
        if (audit_condition_self_comparison(cond, lhs, sizeof(lhs), op,
                                            sizeof(op))) {
          char msg[320];
          snprintf(msg, sizeof(msg),
                   "condition compares '%s' with itself using %s", lhs, op);
          /*
           * `x != x` is the portable NaN test.
           */
          if (strcmp(op, "!=") != 0)
            audit_push_bug(issues, stats, path, ln, "NYAUD1110", "warning", msg,
                           "replace one side with the intended value or "
                           "delete the tautology");
        } else if (audit_condition_literal_pair_conflict(
                       cond, "&&", "==", lhs, sizeof(lhs), rhs_a, sizeof(rhs_a),
                       rhs_b, sizeof(rhs_b))) {
          char msg[640];
          snprintf(msg, sizeof(msg),
                   "condition requires '%s' to equal both %s and %s", lhs,
                   rhs_a, rhs_b);
          audit_push_bug(issues, stats, path, ln, "NYAUD1111", "warning", msg,
                         "use || for alternatives, or collapse the condition "
                         "to the reachable value");
        } else if (audit_condition_literal_pair_conflict(
                       cond, "||", "!=", lhs, sizeof(lhs), rhs_a, sizeof(rhs_a),
                       rhs_b, sizeof(rhs_b))) {
          char msg[640];
          snprintf(msg, sizeof(msg),
                   "condition is always true: '%s' cannot be both %s and %s",
                   lhs, rhs_a, rhs_b);
          audit_push_bug(issues, stats, path, ln, "NYAUD1112", "warning", msg,
                         "use && when rejecting multiple values, or remove the "
                         "redundant branch");
        }
      }
      if (is_ny_file && audit_starts_keyword(s, "while")) {
        char counter[64];
        if (audit_condition_counter_name(cond, counter, sizeof(counter)) &&
            !audit_ny_while_counter_advances(lines, i, counter)) {
          char msg[256];
          snprintf(msg, sizeof(msg),
                   "loop counter '%s' is not advanced in this while block",
                   counter);
          audit_push_bug(
              issues, stats, path, ln, "NYAUD1107", "warning", msg,
              "advance the counter in every live path, or rewrite as for/each");
        }
      }
    }

    if (is_ny_file || is_c_file) {
      char op[4];
      if (!strstr(path, "/parse/c/tests/") &&
          audit_line_literal_zero_divisor(code, op, sizeof(op))) {
        char msg[256];
        snprintf(msg, sizeof(msg), "literal zero divisor after '%s'", op);
        audit_push_bug(
            issues, stats, path, ln, "NYAUD1115", "warning", msg,
            "guard the denominator or remove the impossible arithmetic path");
      }
    }
    if (is_ny_file) {
      char idx[64];
      if (audit_line_negative_index(code, idx, sizeof(idx))) {
        char msg[256];
        snprintf(msg, sizeof(msg), "negative literal index %s", idx);
        audit_push_bug(issues, stats, path, ln, "NYAUD1116", "warning", msg,
                       "normalize the index before indexing, or spell the "
                       "intended tail access explicitly");
      }
    }
    if (is_ny_file || is_c_file) {
      char call[64], arg[160];
      if (audit_line_invalid_alloc_size(code, call, sizeof(call), arg,
                                        sizeof(arg))) {
        char msg[320];
        snprintf(msg, sizeof(msg), "%s called with negative literal size %s",
                 call, arg);
        audit_push_bug(
            issues, stats, path, ln, "NYAUD1118", "warning", msg,
            "validate or clamp sizes before allocation/construction");
      }
    }
    if (is_c_file && audit_c_empty_control_body(code)) {
      audit_push_bug(
          issues, stats, path, ln, "NYAUD1103", "warning",
          "empty control body after condition",
          "remove the stray ';' or wrap the intended body in braces");
    }
    if (is_c_file) {
      const char *unsafe = audit_unsafe_c_call(code);
      if (unsafe) {
        char msg[256];
        snprintf(msg, sizeof(msg), "unsafe C string helper '%s'", unsafe);
        audit_push_bug(issues, stats, path, ln, "NYAUD1104", "warning", msg,
                       "use snprintf/memcpy/strl-style helpers with explicit "
                       "destination size");
      }
    }

    if (is_ny_file) {
      if (fn_base_depth < 0 && starts_with_word(s, "fn")) {
        char sig[NY_PARAM_BUF_SZ];
        ny_collect_fn_signature(lines, i, sig, sizeof(sig));
        if (audit_ny_fn_return_type(sig, fn_return, sizeof(fn_return)) &&
            !audit_return_type_allows_nil(fn_return)) {
          fn_base_depth = depth;
          nil_return_reported = 0;
        }
      }
      if (fn_base_depth >= 0 && !nil_return_reported &&
          find_outside_string(s, "return nil")) {
        char msg[256];
        snprintf(msg, sizeof(msg), "return nil in function declared as %s",
                 fn_return);
        audit_push_bug(issues, stats, path, ln, "NYAUD1105", "warning", msg,
                       "use ': any' for nil-able APIs or return a typed "
                       "fallback/error value");
        nil_return_reported = 1;
      }
    }

    int stmt_delta_starts_close = 0;
    int stmt_delta = count_brace_delta(s, &stmt_delta_starts_close);
    if (is_ny_file &&
        (audit_starts_keyword(s, "return") ||
         audit_starts_keyword(s, "break") ||
         audit_starts_keyword(s, "continue")) &&
        !find_outside_string(s, "{") && !find_outside_string(s, "}") &&
        stmt_delta <= 0 && !audit_ny_line_ends_expr_continuation(s) &&
        !audit_ny_next_line_continues_expr(lines, i, indent)) {
      dead_line = ln;
      dead_indent = indent;
    }

    depth += audit_line_brace_delta(code);
    if (fn_base_depth >= 0 && depth <= fn_base_depth) {
      fn_base_depth = -1;
      fn_return[0] = '\0';
      nil_return_reported = 0;
    }
    if (depth < 0)
      depth = 0;
    previous_code_line = ln;
  }

  audit_bug_helpers_free(bug_helpers, lines->len);
  if (is_ny_file) {
    audit_add_duplicate_dict_key_findings(path, lines, issues, stats);
    audit_add_duplicate_case_arm_findings(path, lines, issues, stats);
  }
}

static void audit_add_battery_findings(const char *path, StrVec *lines,
                                       IssueVec *issues, AuditStats *stats,
                                       const int *pattern_counts) {
  for (size_t i = 0; i < lines->len; i++) {
    const char *line = lstrip_ws(lines->items[i]);
    int ln = (int)i + 1;
    if (!*line)
      continue;
    if (pattern_counts ? pattern_counts[i * 5] : audit_line_has_truthy_env(line)) {
      issue_push(issues, path, ln, 1, "NYAUD2001", "warning",
                 "manual env truthy/falsey comparison",
                 "use a shared cached env bool helper so hot code avoids "
                 "repeated string normalization");
      stats->findings++;
    }
    if (find_outside_string(line, "str.lower(str.strip(env(") ||
        find_outside_string(line, "str.strip(to_str(env(")) {
      issue_push(issues, path, ln, 1, "NYAUD2002", "warning",
                 "manual env normalization",
                 "centralize env parsing in one config/helper function");
      stats->findings++;
    }
    if (find_outside_string(line, "{ return true }")) {
      int has_false_tail = 0;
      for (size_t j = i + 1; j < lines->len && j < i + 5; j++)
        has_false_tail |= strstr(lines->items[j], "return false") != NULL;
      if (has_false_tail) {
        issue_push(issues, path, ln, 1, "NYAUD2003", "note",
                   "boolean branch can collapse",
                   "return the boolean expression directly");
        stats->findings++;
      }
    }
    if (find_outside_string(line, "while(") &&
        find_outside_string(line, "< len(")) {
      issue_push(issues, path, ln, 1, "NYAUD2004", "note",
                 "len() recomputed in while condition",
                 "cache len() before stable hot loops");
      stats->findings++;
    }
    if (find_outside_string(line, "malloc(")) {
      int guarded = 0;
      for (size_t j = i + 1; j < lines->len && j < i + 10; j++) {
        const char *near_line = lines->items[j];
        if (strstr(near_line, "defer") || strstr(near_line, "free(") ||
            strstr(near_line, "with ") || strstr(near_line, "if(!") ||
            strstr(near_line, "if (!") || strstr(near_line, "if !") ||
            strstr(near_line, "== 0") || strstr(near_line, "== nil"))
          guarded = 1;
      }
      if (!guarded) {
        issue_push(issues, path, ln, 1, "NYAUD2005", "warning",
                   "malloc without nearby guard/free/defer",
                   "check allocation and make ownership visible near the "
                   "allocation site,"
                   " preferably with ptr name = malloc(...) { ... }");
        stats->findings++;
      }
    }
    if (starts_with_word(line, "fn") && strstr(line, "__") &&
        strstr(line, "(")) {
      const char *magic[] = {"__add", "__sub", "__mul", "__div", "__eq",
                             "__lt",  "__gt",  "__len", NULL};
      for (int k = 0; magic[k]; k++) {
        if (strstr(line, magic[k])) {
          issue_push(issues, path, ln, 1, "NYAUD2006", "warning",
                     "magic operator hook",
                     "prefer scoped typed operator declarations over exported "
                     "magic hook names");
          stats->findings++;
          break;
        }
      }
    }
  }
}

static void audit_add_ffi_findings(const char *path, StrVec *lines,
                                   IssueVec *issues, AuditStats *stats) {
  int start = -1;
  int count = 0;
  char names[180] = {0};
  for (size_t i = 0; i <= lines->len; i++) {
    const char *line = (i < lines->len) ? lstrip_ws(lines->items[i]) : "";
    int is_extern = strncmp(line, "extern fn ", 10) == 0;
    if (is_extern) {
      if (start < 0) {
        start = (int)i + 1;
        names[0] = '\0';
      }
      count++;
      const char *p = line + 10;
      char name[48];
      size_t n = 0;
      while ((isalnum((unsigned char)*p) || *p == '_') && n + 1 < sizeof(name))
        name[n++] = *p++;
      name[n] = '\0';
      audit_sample_append(names, sizeof(names), ", ", name);
      continue;
    }
    if (start >= 0 && (!*line || strncmp(line, "#include", 8) == 0 ||
                       strncmp(line, "link ", 5) == 0))
      continue;
    if (start >= 0 && count >= 2) {
      char msg[256];
      snprintf(msg, sizeof(msg), "%d adjacent extern fn declarations: %s",
               count, names);
      issue_push(
          issues, path, start, 1, "NYAUD5001", count >= 5 ? "warning" : "note",
          msg,
          "use an extern block so library/symbol metadata is written once");
      stats->findings++;
    }
    start = -1;
    count = 0;
    names[0] = '\0';
  }
}

static void audit_add_dead_findings(const char *path, const char *txt,
                                    FnVec *fns, IssueVec *issues,
                                    AuditStats *stats) {
  if (!nyt_ends_with(path, ".ny"))
    return;
  size_t fn_first = 0, fn_end = 0;
  fn_file_range(fns, path, &fn_first, &fn_end);
  for (size_t i = fn_first; i < fn_end; i++) {
    Fn *fn = &fns->items[i];
    if (!fn->is_private || fn->is_method)
      continue;
    if (fn->name[0] != '_')
      continue;
    if (count_word_occurrences(txt, fn->name) <= 1) {
      issue_push(issues, path, fn->line, 1, "NYAUD7001", "note",
                 "private helper appears unused",
                 "delete it or wire it into the module; generated helpers "
                 "should be marked/exported explicitly");
      stats->findings++;
    }
  }
}

static void audit_add_profile_findings(const char *path, const char *txt,
                                       StrVec *lines, IssueVec *issues,
                                       AuditStats *stats) {
  if (!nyt_ends_with(path, ".ny"))
    return;
  for (size_t i = 0; i < lines->len; i++) {
    const char *line = lines->items[i];
    const char *site = find_outside_string(line, "internal(");
    if (!site)
      continue;
    if (site > line && (isalnum((unsigned char)site[-1]) || site[-1] == '_'))
      continue;
    const char *p = site + 9;
    while (*p && *p != ')') {
      while (*p == ' ' || *p == '\t' || *p == ',')
        p++;
      if (!(isalpha((unsigned char)*p) || *p == '_')) {
        if (*p)
          p++;
        continue;
      }
      char name[128];
      size_t n = 0;
      while ((isalnum((unsigned char)*p) || *p == '_') && n + 1 < sizeof(name))
        name[n++] = *p++;
      name[n] = '\0';
      if (!name[0])
        continue;
      int refs = count_word_occurrences(txt, name);
      if (refs <= 2) {
        char msg[256];
        snprintf(msg, sizeof(msg), "internal helper '%s' appears unused", name);
        issue_push(issues, path, (int)i + 1, 1, "NYAUD7201", "note", msg,
                   "delete it, wire it into the module, or keep it in a debug "
                   "export profile if tests/tools need it");
        stats->findings++;
        stats->trim_targets++;
      }
    }
  }
}

typedef struct {
  char **marks;
  char *data;
  uint64_t *hashes;
} ConstantAudit;

/*
 * Start one process before the parallel file scan. A source edited between
 * the two reads must be reclassified from the new contents.
 */
static ConstantAudit audit_constant_batch(const StrVec *scan, const char *mode) {
  ConstantAudit result = {0};
  if (!scan->len || scan->len > 100000 ||
      !(audit_wants(mode, "constants") || audit_wants(mode, "trim") ||
        audit_wants(mode, "dead") || audit_wants(mode, "meta"))) return result;
  FILE *batch = ny_read_begin();
  if (!batch) return result;
  result.hashes = calloc(scan->len, sizeof(*result.hashes));
  result.marks = calloc(scan->len, sizeof(*result.marks));
  int ok = result.hashes && result.marks;
  for (size_t i = 0; ok && i < scan->len; ++i) {
    if (!is_ny(scan->items[i])) {
      ok = ny_read_field(batch, "");
      continue;
    }
    size_t n = 0;
    char *source = ny_read_file_raw(scan->items[i], &n);
    ok = source && strlen(source) == n && ny_read_field(batch, source);
    if (ok) result.hashes[i] = ny_hash64(source, n);
    free(source);
  }
  if (ok)
    result.data = ny_read_blocks(batch, "constants", result.marks, scan->len,
                                 NY_READ_LIMIT + scan->len * 16);
  fclose(batch);
  return result;
}

static void audit_add_constant_findings(const char *path, const char *txt,
                                        StrVec *lines, IssueVec *issues,
                                        AuditStats *stats, const char *mode,
                                        const char *marks) {
  if (!nyt_ends_with(path, ".ny"))
    return;
  if (strstr(path, "/window/platform/") ||
      strstr(path, "core/os/render/window/platform/"))
    return;
  if (!(audit_wants(mode, "constants") || audit_wants(mode, "trim") ||
        audit_wants(mode, "dead") || audit_wants(mode, "meta")))
    return;

  if (marks && (strlen(marks) != lines->len ||
                strspn(marks, "-UKB") != lines->len)) marks = NULL;
  int depth = 0;
  int first_unused = 0;
  int first_key_unused = 0;
  int unused_total = 0;
  int key_total = 0;
  int key_unused = 0;
  char unused_sample[256] = {0};
  char key_sample[256] = {0};

  for (size_t i = 0; i < lines->len; i++) {
    const char *raw = lines->items[i];
    if (marks && marks[i] == '-') continue;
    if (marks || depth == 0) {
      char name[128];
      if (audit_parse_top_def_name(raw, name, sizeof(name)) &&
          (marks || audit_is_const_like_name(name))) {
        if (!marks && audit_is_api_const_name(name))
          continue;
        int unused = marks ? marks[i] != 'B' : count_word_occurrences(txt, name) <= 1;
        int is_key = marks ? marks[i] != 'U' : audit_is_key_const_name(name);
        if (is_key)
          key_total++;
        if (unused) {
          unused_total++;
          if (!first_unused)
            first_unused = (int)i + 1;
          audit_sample_append(unused_sample, sizeof(unused_sample), ",", name);
          if (is_key) {
            key_unused++;
            if (!first_key_unused)
              first_key_unused = (int)i + 1;
            audit_sample_append(key_sample, sizeof(key_sample), ",", name);
          }
        }
      }
    }
    if (!marks) depth += audit_line_brace_delta(raw);
    if (depth < 0)
      depth = 0;
  }

  if (unused_total > 0) {
    char msg[256];
    snprintf(msg, sizeof(msg), "%d unused top-level constant def(s): %s",
             unused_total,
             unused_sample[0] ? unused_sample : "(sample unavailable)");
    issue_push(issues, path, first_unused ? first_unused : 1, 1, "NYAUD7301",
               unused_total >= 8 ? "warning" : "note", msg,
               "remove dead constants or collapse literal ranges/tables; this "
               "is behavior-preserving cleanup");
    stats->findings++;
    stats->trim_targets++;
  }
  if (key_total >= 12 && key_unused >= 1) {
    char msg[256];
    snprintf(msg, sizeof(msg), "%d/%d key constants are dead: %s", key_unused,
             key_total, key_sample[0] ? key_sample : "(sample unavailable)");
    issue_push(issues, path, first_key_unused ? first_key_unused : 1, 1,
               "NYAUD7302", "warning", msg,
               "trim only unused key constants; keep active key translation "
               "paths untouched");
    stats->findings++;
    stats->trim_targets++;
  }
}

static int audit_backend_path(const char *path) {
  return path &&
         (strstr(path, "/window/platform/") ||
          strstr(path, "core/os/render/window/platform/") ||
          strstr(path, "/render/backend/vk/mod.ny") || strstr(path, "/render/backend/tty/mod.ny"));
}

static int audit_backend_contract_fn(const char *name) {
  static const char *required[] = {
      "create_basic_window",  "destroy_basic_window",
      "poll_window_events",   "set_title",
      "get_framebuffer_size", "get_window_size",
      "swap_buffers",         "create_surface",
      "show_window",          "hide_window",
      "create_cursor",        "create_standard_cursor",
      "destroy_cursor",       "poll_joysticks",
      "get_joystick_axes",    "get_joystick_buttons",
      "get_gamepad_state",    NULL};
  for (int i = 0; required[i]; i++) {
    if (strcmp(name, required[i]) == 0)
      return 1;
  }
  return 0;
}

static int audit_param_piece_typed(const char *a, const char *b) {
  return ny_param_piece_typed(a, b);
}

static int audit_param_piece_name(const char *a, const char *b, char *out,
                                  size_t out_sz) {
  while (a < b && isspace((unsigned char)*a))
    a++;
  while (b > a && isspace((unsigned char)b[-1]))
    b--;
  while (a < b && *a == '.')
    a++;
  const char *eq = a;
  int quote = 0, esc = 0, depth = 0;
  while (eq < b) {
    char ch = *eq;
    if (quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      eq++;
      continue;
    }
    if (ch == '"' || ch == '\'') {
      quote = ch;
      eq++;
      continue;
    }
    if (ch == '(' || ch == '[' || ch == '{') {
      depth++;
      eq++;
      continue;
    }
    if (ch == ')' || ch == ']' || ch == '}') {
      if (depth > 0)
        depth--;
      eq++;
      continue;
    }
    if (ch == '=' && depth == 0)
      break;
    eq++;
  }
  b = eq;
  while (b > a && isspace((unsigned char)b[-1]))
    b--;
  if (a >= b || !(isalpha((unsigned char)*a) || *a == '_'))
    return 0;
  size_t n = 0;
  while (a < b && (isalnum((unsigned char)*a) || *a == '_') && n + 1 < out_sz)
    out[n++] = *a++;
  out[n] = '\0';
  return n > 0;
}

static int audit_name_is_any(const char *name, const char *const *items) {
  if (!name)
    return 0;
  for (int i = 0; items[i]; i++)
    if (strcmp(name, items[i]) == 0)
      return 1;
  return 0;
}

static int audit_name_has_suffix(const char *name, const char *suffix) {
  if (!name || !suffix)
    return 0;
  size_t nn = strlen(name), sn = strlen(suffix);
  return nn >= sn && strcmp(name + nn - sn, suffix) == 0;
}

static int audit_std_math_real_fn(const char *fn_name) {
  static const char *names[] = {"sqrt", "clamp01", "sin",   "cos",   "tan",
                                "asin", "acos",    "atan",  "atan2", "exp",
                                "log",  "log2",    "log10", "fmod",  "floor",
                                "ceil", "round",   "pow",   "lerp",  NULL};
  return audit_name_is_any(fn_name, names);
}

static int audit_std_math_ordered_fn(const char *fn_name) {
  static const char *names[] = {"abs",  "min", "max", "clamp",
                                "sign", "mod", NULL};
  return audit_name_is_any(fn_name, names);
}

static int audit_std_math_integer_contract_fn(const char *fn_name) {
  static const char *names[] = {"gcd", "lcm", "factorial", NULL};
  return audit_name_is_any(fn_name, names);
}

static const char *audit_suggest_param_type_fallback(const char *fn_name,
                                                     const char *name,
                                                     const char *fn_src,
                                                     const char **reason) {
  static const char *bool_names[] = {"ok",   "valid", "enabled", "done",
                                     "flag", "found", NULL};
  static const char *str_names[] = {
      "s",       "str",  "text", "source", "path",   "name",   "msg",
      "message", "line", "sep",  "key",    "prefix", "suffix", NULL};
  static const char *dict_names[] = {"d",     "dict",    "map", "cache",
                                     "table", "headers", NULL};
  static const char *list_names[] = {"xs",     "ys",    "items", "list",
                                     "arr",    "array", "rows",  "lines",
                                     "tokens", "parts", NULL};
  static const char *int_names[] = {"i",     "j",   "k",     "n",      "len",
                                    "count", "idx", "index", "size",   "start",
                                    "end",   "pos", "off",   "offset", NULL};
  static const char *num_names[] = {"x",   "y",   "z",   "a",     "b",   "lo",
                                    "hi",  "min", "max", "value", "val", "num",
                                    "den", "mod", "p",   "q",     NULL};
  if (!name || !*name)
    return NULL;
  if (audit_std_math_real_fn(fn_name)) {
    if (reason)
      *reason = "core.math real-number contract; bigint should not flow here";
    return "f64";
  }
  if (audit_std_math_integer_contract_fn(fn_name)) {
    if (reason)
      *reason = "core.math integer contract is int|bigint; keep compiler "
                "contract until public union syntax exists";
    return NULL;
  }
  if (audit_std_math_ordered_fn(fn_name)) {
    if (reason)
      *reason = "core.math ordered numeric contract";
    return "number";
  }
  char probe[96];
  if (snprintf(probe, sizeof(probe), "is_str(%s", name) > 0 && fn_src &&
      strstr(fn_src, probe)) {
    if (reason)
      *reason = "body calls is_str on this parameter";
    return "str";
  }
  if (snprintf(probe, sizeof(probe), "is_int(%s", name) > 0 && fn_src &&
      strstr(fn_src, probe)) {
    if (reason)
      *reason = "body calls is_int on this parameter";
    return "int";
  }
  if (snprintf(probe, sizeof(probe), "is_bigint(%s", name) > 0 && fn_src &&
      strstr(fn_src, probe)) {
    if (reason)
      *reason = "body calls is_bigint on this parameter";
    return "bigint";
  }
  if (snprintf(probe, sizeof(probe), "is_number(%s", name) > 0 && fn_src &&
      strstr(fn_src, probe)) {
    if (reason)
      *reason = "body calls is_number on this parameter";
    return "number";
  }
  if (audit_name_is_any(name, bool_names) || strncmp(name, "is_", 3) == 0 ||
      strncmp(name, "has_", 4) == 0) {
    if (reason)
      *reason = "boolean-style parameter name";
    return "bool";
  }
  if (audit_name_is_any(name, str_names) ||
      audit_name_has_suffix(name, "_str") ||
      audit_name_has_suffix(name, "_path") ||
      audit_name_has_suffix(name, "_name")) {
    if (reason)
      *reason = "string-style parameter name";
    return "str";
  }
  if (audit_name_is_any(name, dict_names) ||
      audit_name_has_suffix(name, "_dict") ||
      audit_name_has_suffix(name, "_map")) {
    if (reason)
      *reason = "dictionary-style parameter name";
    return "dict";
  }
  if (audit_name_is_any(name, list_names) ||
      audit_name_has_suffix(name, "_list") ||
      audit_name_has_suffix(name, "_items")) {
    if (reason)
      *reason = "list-style parameter name";
    return "list";
  }
  if (audit_name_is_any(name, int_names) ||
      audit_name_has_suffix(name, "_len") ||
      audit_name_has_suffix(name, "_count") ||
      audit_name_has_suffix(name, "_idx")) {
    if (reason)
      *reason = "integer index/count-style parameter name";
    return "int";
  }
  if (audit_name_is_any(name, num_names)) {
    if (reason)
      *reason = "numeric math-style parameter name";
    return "number";
  }
  return NULL;
}

static const char *audit_suggest_return_type_fallback(const char *fn_name,
                                                       const char **reason) {
  if (!fn_name || !*fn_name)
    return NULL;
  if (strncmp(fn_name, "is_", 3) == 0 || strncmp(fn_name, "has_", 4) == 0 ||
      strncmp(fn_name, "can_", 4) == 0) {
    if (reason)
      *reason = "predicate-style function name";
    return "bool";
  }
  if (audit_name_has_suffix(fn_name, "_len") ||
      audit_name_has_suffix(fn_name, "_count") ||
      audit_name_has_suffix(fn_name, "_idx") ||
      audit_name_has_suffix(fn_name, "_index") || strcmp(fn_name, "len") == 0) {
    if (reason)
      *reason = "count/index-style function name";
    return "int";
  }
  if (audit_name_has_suffix(fn_name, "_str") ||
      audit_name_has_suffix(fn_name, "_text") ||
      strcmp(fn_name, "to_str") == 0) {
    if (reason)
      *reason = "string-producing function name";
    return "str";
  }
  return NULL;
}

static const char *audit_worker_type_suggestion(
    const char *mode, const char *fn_name, const char *name, const char *fn_src,
    const char *fallback, const char *fallback_reason, const char **reason) {
  if (reason)
    *reason = fallback_reason;
  FILE *batch = ny_read_begin();
  FILE *reference = batch ? tmpfile() : NULL;
  if (!reference) {
    if (batch)
      fclose(batch);
    return fallback;
  }
  bool ok = ny_read_field(batch, fn_name);
  if (ok && mode && strcmp(mode, "fmt-audit-param-type") == 0)
    ok = ny_read_field(batch, name) && ny_read_field(batch, fn_src);
  if (ok)
    ok = fprintf(reference, "%s\n%s\n", fallback ? fallback : "-",
                 fallback_reason ? fallback_reason : "") > 0;
  char *validated = ok ? ny_read_verified(batch, mode, reference) : NULL;
  fclose(reference);
  fclose(batch);
  if (!validated)
    return fallback;
  char *nl = strchr(validated, '\n');
  if (!nl) {
    free(validated);
    return fallback;
  }
  *nl = '\0';
  static _Thread_local char type_buf[32];
  static _Thread_local char reason_buf[256];
  snprintf(type_buf, sizeof(type_buf), "%s", validated);
  snprintf(reason_buf, sizeof(reason_buf), "%s", nl + 1);
  free(validated);
  if (reason)
    *reason = reason_buf;
  return type_buf[0] == '-' && type_buf[1] == '\0' ? NULL : type_buf;
}

static const char *audit_suggest_param_type(const char *fn_name,
                                            const char *name,
                                            const char *fn_src,
                                            const char **reason) {
  const char *fallback_reason = NULL;
  const char *fallback = audit_suggest_param_type_fallback(
      fn_name, name, fn_src, &fallback_reason);
  return audit_worker_type_suggestion("fmt-audit-param-type", fn_name, name,
                                      fn_src, fallback, fallback_reason,
                                      reason);
}

static const char *audit_suggest_return_type(const char *fn_name,
                                             const char **reason) {
  const char *fallback_reason = NULL;
  const char *fallback = audit_suggest_return_type_fallback(
      fn_name, &fallback_reason);
  return audit_worker_type_suggestion("fmt-audit-return-type", fn_name, NULL,
                                      NULL, fallback, fallback_reason, reason);
}

static void audit_add_type_findings_for_fn(const char *path, const Fn *fn,
                                           const char *fn_src, IssueVec *issues,
                                           AuditStats *stats) {
  if (!fn || fn->is_c || fn->type_inferred_intent)
    return;
  const char *base_sev = fn->is_private ? "note" : "warning";
  const char *start = fn->params;
  int quote = 0, esc = 0, depth = 0;
  for (const char *p = start;; p++) {
    char ch = *p;
    int at_end = ch == '\0';
    if (!at_end && quote) {
      if (esc)
        esc = 0;
      else if (ch == '\\')
        esc = 1;
      else if (ch == quote)
        quote = 0;
      continue;
    }
    if (!at_end && (ch == '"' || ch == '\'')) {
      quote = ch;
      continue;
    }
    if (!at_end && (ch == '(' || ch == '[' || ch == '{')) {
      depth++;
      continue;
    }
    if (!at_end && (ch == ')' || ch == ']' || ch == '}')) {
      if (depth > 0)
        depth--;
      continue;
    }
    int split = at_end || (ch == ',' && depth == 0);
    if (!split)
      continue;
    const char *a = start;
    const char *b = p;
    while (a < b && isspace((unsigned char)*a))
      a++;
    while (b > a && isspace((unsigned char)b[-1]))
      b--;
    if ((size_t)(b - a) >= 3 && a[0] == '.' && a[1] == '.' && a[2] == '.') {
      if (at_end)
        break;
      start = p + 1;
      continue;
    }
    if (b > a && !audit_param_piece_typed(a, b)) {
      char pname[96];
      if (audit_param_piece_name(a, b, pname, sizeof(pname))) {
        const char *reason = NULL;
        const char *suggest =
            audit_suggest_param_type(fn->name, pname, fn_src, &reason);
        char msg[512];
        char note[512];
        if (suggest) {
          snprintf(msg, sizeof(msg), "%s(%s) lacks a type; suggest %s",
                   fn->name, pname, suggest);
          snprintf(note, sizeof(note),
                   "symbol=%s param=%s type=%s confidence=high reason=%s",
                   fn->name, pname, suggest, reason ? reason : "heuristic");
          stats->type_suggestions++;
        } else {
          snprintf(msg, sizeof(msg), "%s(%s) lacks a type", fn->name, pname);
          snprintf(note, sizeof(note),
                   "symbol=%s param=%s type=unknown confidence=low", fn->name,
                   pname);
        }
        issue_push(issues, path, fn->line, 1, "NYAUD9002",
                   suggest ? base_sev : "note", msg, note);
        stats->findings++;
      }
    }
    if (at_end)
      break;
    start = p + 1;
  }
  if (fn->missing_return) {
    const char *reason = NULL;
    const char *suggest = audit_suggest_return_type(fn->name, &reason);
    char msg[512];
    char note[512];
    if (suggest) {
      snprintf(msg, sizeof(msg), "%s.%s lacks a return type; suggest %s", path,
               fn->name, suggest);
      snprintf(note, sizeof(note),
               "symbol=%s return suggested_type=%s confidence=high reason=%s",
               fn->name, suggest, reason ? reason : "heuristic");
      stats->type_suggestions++;
    } else {
      snprintf(msg, sizeof(msg), "%s.%s lacks a return type", path, fn->name);
      snprintf(note, sizeof(note),
               "symbol=%s return suggested_type=unknown confidence=low "
               "reason=no stable local heuristic",
               fn->name);
    }
    issue_push(issues, path, fn->line, 1, "NYAUD9003",
               suggest ? base_sev : "note", msg, note);
    stats->findings++;
  }
}

static void audit_add_contract_findings(const char *path, StrVec *lines,
                                        IssueVec *issues, AuditStats *stats) {
  if (!nyt_ends_with(path, ".ny") || !audit_backend_path(path))
    return;
  int first = 0;
  int hits = 0;
  char sample[160] = {0};
  char seen[512] = {0};
  for (size_t i = 0; i < lines->len; i++) {
    char name[128], params[NY_PARAM_BUF_SZ];
    if (!parse_ny_fn_line(lines->items[i], name, sizeof(name), params,
                          sizeof(params)))
      continue;
    if (!audit_backend_contract_fn(name))
      continue;
    char key[144];
    snprintf(key, sizeof(key), "|%s|", name);
    if (strstr(seen, key))
      continue;
    audit_str_append(seen, sizeof(seen), key);
    if (!first)
      first = (int)i + 1;
    hits++;
    audit_sample_append(sample, sizeof(sample), ", ", name);
  }
  if (hits < 4)
    return;
  char msg[256];
  snprintf(msg, sizeof(msg), "%d backend surface function(s): %s", hits,
           sample);
  issue_push(issues, path, first, 1, "NYAUD6101",
             hits >= 8 ? "warning" : "note", msg,
             "use core.os.render.window.platform.contract masks so shared "
             "event/state code "
             "owns the contract and backend files keep native calls/tables");
  stats->findings++;
  stats->trim_targets++;
}

static int audit_fn_score(FunctionPressure *f) {
  return f->lines + f->dict_gets * 8 + f->dict_sets * 7 + f->appends * 4 +
         f->loops * 8 + f->mallocs * 12 + f->legacy_calls * 6 +
         f->untyped_params * 10 + f->missing_returns * 8 +
         f->eager_defaults * 14 + f->eager_ternaries * 10;
}

static int audit_file_score(FilePressure *f) {
  return f->lines / 8 + f->dict_gets * 5 + f->dict_sets * 4 + f->appends * 2 +
         f->env_reads * 8 + f->mallocs * 8 + f->legacy_calls * 5 +
         f->untyped_params * 8 + f->missing_returns * 5 +
         f->eager_defaults * 12 + f->eager_ternaries * 8 +
         f->repeated_score / 40;
}

static int audit_count_char(const char *s, char needle) {
  int n = 0;
  for (const char *p = s ? s : ""; *p; p++) {
    if (*p == needle)
      n++;
  }
  return n;
}

static int audit_decl_name(const char *line, char *out, size_t out_sz) {
  if (!line || !out || out_sz == 0)
    return 0;
  out[0] = '\0';
  const char *p = lstrip_ws(line);
  if (starts_with_word(p, "def"))
    p += 3;
  else if (starts_with_word(p, "mut"))
    p += 3;
  else
    return 0;
  while (*p && isspace((unsigned char)*p))
    p++;
  size_t w = 0;
  while (*p && (isalnum((unsigned char)*p) || *p == '_') && w + 1 < out_sz)
    out[w++] = *p++;
  out[w] = '\0';
  return out[0] != '\0';
}

static int audit_large_literal_decl_score(const char *line, char *name,
                                          size_t name_sz) {
  char code[2048];
  audit_code_line(line, 1, code, sizeof(code));
  const char *s = lstrip_ws(code);
  if (!audit_decl_name(s, name, name_sz))
    return 0;
  if (!find_outside_string(s, "="))
    return 0;
  int width = visual_len(line);
  int opens = audit_count_char(s, '[') + audit_count_char(s, '{');
  int commas = audit_count_char(s, ',');
  int quotes = audit_count_char(s, '"') + audit_count_char(s, '\'');
  if (width < 180 && opens < 6)
    return 0;
  if (commas < 12 && quotes < 8)
    return 0;
  return width / 60 + opens * 2 + commas / 8 + quotes / 8;
}

static int audit_get_literal_key(const char *line, char *key, size_t key_sz) {
  if (!line || !key || key_sz == 0)
    return 0;
  key[0] = '\0';
  char code[2048];
  audit_code_line(line, 1, code, sizeof(code));
  const char *p = find_outside_string(code, ".get(");
  if (!p)
    p = find_outside_string(code, "get(");
  if (!p)
    return 0;
  p = strchr(p, '(');
  if (!p)
    return 0;
  p++;
  while (*p && isspace((unsigned char)*p))
    p++;
  if (*p != '"' && *p != '\'')
    return 0;
  char quote = *p++;
  size_t w = 0;
  while (*p && *p != quote && w + 1 < key_sz) {
    if (*p == '\\' && p[1])
      p++;
    key[w++] = *p++;
  }
  key[w] = '\0';
  return key[0] != '\0' && *p == quote;
}

static int audit_trivial_main_wrapper(const StrVec *lines, size_t start) {
  if (!lines || start >= lines->len)
    return 0;
  char compact[128];
  size_t w = 0;
  int depth = 0;
  int seen_open = 0;
  for (size_t j = start; j < lines->len && j < start + 12; j++) {
    char code[1024];
    audit_code_line(lines->items[j], 1, code, sizeof(code));
    const char *p = code;
    if (j == start) {
      const char *m = strstr(p, "#main");
      if (m)
        p = m + 5;
    }
    for (; *p && w + 1 < sizeof(compact); p++) {
      char ch = *p;
      if (ch == '{') {
        depth++;
        seen_open = 1;
        continue;
      }
      if (ch == '}') {
        depth--;
        continue;
      }
      if (!seen_open || isspace((unsigned char)ch))
        continue;
      compact[w++] = ch;
    }
    if (seen_open && depth <= 0)
      break;
  }
  compact[w] = '\0';
  return strcmp(compact, "main()") == 0 || strcmp(compact, "returnmain()") == 0;
}

static int audit_code_number(const char *code);
static int issue_is_audit(const Issue *it);

static int audit_accept_token(const char *s, const char *token) {
  if (!s || !token || !*token)
    return 0;
  size_t n = strlen(token);
  for (const char *p = strstr(s, token); p; p = strstr(p + n, token)) {
    unsigned char before = p == s ? 0 : (unsigned char)p[-1];
    unsigned char after = (unsigned char)p[n];
    int left_ok =
        p == s || !(isalnum(before) || before == '_' || before == '-');
    int right_ok =
        after == 0 || !(isalnum(after) || after == '_' || after == '-');
    if (left_ok && right_ok)
      return 1;
  }
  return 0;
}

static int audit_accept_line_matches(const char *line, const char *code,
                                     int file_only) {
  const char *p = strstr(line ? line : "", "ny-fmt:");
  if (!p)
    p = strstr(line ? line : "", "nyfmt:");
  if (!p)
    return 0;
  int accepts =
      audit_accept_token(p, "accept") || audit_accept_token(p, "accept-file") ||
      audit_accept_token(p, "allow") || audit_accept_token(p, "ignore");
  if (!accepts)
    return 0;
  if (file_only && !audit_accept_token(p, "accept-file"))
    return 0;
  if (audit_accept_token(p, "all") || (code && audit_accept_token(p, code)))
    return 1;
  int n = audit_code_number(code);
  if (n > 0) {
    char short_code[16];
    snprintf(short_code, sizeof(short_code), "%d", n);
    if (audit_accept_token(p, short_code))
      return 1;
  }
  return 0;
}

static int audit_issue_is_accepted(const StrVec *lines, const Issue *it) {
  if (!lines || !it)
    return 0;
  int idx = it->line - 1;
  int first = idx - 2;
  int last = idx;
  if (first < 0)
    first = 0;
  if (last >= (int)lines->len)
    last = (int)lines->len - 1;
  for (int i = first; i <= last; i++) {
    if (audit_accept_line_matches(lines->items[i], it->code, 0))
      return 1;
  }
  for (size_t i = 0; i < lines->len; i++) {
    if (audit_accept_line_matches(lines->items[i], it->code, 1))
      return 1;
  }
  return 0;
}

static void audit_stats_accept(AuditStats *stats, const Issue *it) {
  if (!stats || !it)
    return;
  stats->accepted_findings++;
  if (stats->findings > 0)
    stats->findings--;
  int n = audit_code_number(it->code);
  if (n >= 1100 && n < 1200 && stats->bug_findings > 0)
    stats->bug_findings--;
  if (((n >= 3000 && n < 5000) || n == 8102) && stats->trim_targets > 0)
    stats->trim_targets--;
  if (n == 1001 && stats->hot_files > 0)
    stats->hot_files--;
  if (n == 1002 && stats->hot_functions > 0)
    stats->hot_functions--;
  if ((n == 9002 || n == 9003) && stats->type_suggestions > 0)
    stats->type_suggestions--;
  if (n == 3004 && stats->append_builders > 0)
    stats->append_builders--;
  if (n == 3005 && stats->repeated_get_shapes > 0)
    stats->repeated_get_shapes--;
  if (n == 3006 && stats->literal_tables > 0)
    stats->literal_tables--;
  if (n == 4902 && stats->trivial_main_wrappers > 0)
    stats->trivial_main_wrappers--;
}

static void audit_apply_accepts(IssueVec *issues, AuditStats *stats,
                                const StrVec *lines, size_t start) {
  if (!issues || !lines || start >= issues->len)
    return;
  size_t w = start;
  for (size_t r = start; r < issues->len; r++) {
    if (issue_is_audit(&issues->items[r]) &&
        audit_issue_is_accepted(lines, &issues->items[r])) {
      audit_stats_accept(stats, &issues->items[r]);
      continue;
    }
    if (w != r)
      issues->items[w] = issues->items[r];
    w++;
  }
  issues->len = w;
}

static int audit_find_or_add_slot(char *items, size_t width, int *count,
                                  int cap, const char *value, int *firsts,
                                  int line) {
  for (int i = 0; i < *count; i++) {
    if (strcmp(items + (size_t)i * width, value) == 0)
      return i;
  }
  if (*count >= cap)
    return -1;
  int slot = (*count)++;
  snprintf(items + (size_t)slot * width, width, "%s", value);
  if (firsts)
    firsts[slot] = line;
  return slot;
}

static int audit_indent_cols(const char *line) {
  int n = 0;
  for (const char *p = line; p && *p; p++) {
    if (*p == ' ')
      n++;
    else if (*p == '\t')
      n += 3;
    else
      break;
  }
  return n;
}

static size_t audit_next_nonblank_line(StrVec *lines, size_t from) {
  for (size_t i = from; i < lines->len; i++) {
    const char *s = lstrip_ws(lines->items[i]);
    if (*s)
      return i;
  }
  return lines->len;
}

static void audit_add_continue_findings(const char *path, StrVec *lines,
                                        IssueVec *issues, AuditStats *stats) {
  if (!nyt_ends_with(path, ".ny") && !nyt_ends_with(path, ".c") &&
      !nyt_ends_with(path, ".h"))
    return;
  for (size_t i = 0; i < lines->len; i++) {
    const char *line = lines->items[i];
    const char *s = lstrip_ws(line);
    if (!starts_with_word(s, "for") && !starts_with_word(s, "while"))
      continue;
    int loop_indent = audit_indent_cols(line);
    size_t j = audit_next_nonblank_line(lines, i + 1);
    if (j >= lines->len)
      continue;
    const char *jline = lines->items[j];
    const char *js = lstrip_ws(jline);
    if (!starts_with_word(js, "if"))
      continue;
    int if_indent = audit_indent_cols(jline);
    if (if_indent <= loop_indent)
      continue;
    int scope = 0;
    int if_lines = 0;
    size_t close = j;
    for (size_t k = j; k < lines->len; k++) {
      const char *ks = lstrip_ws(lines->items[k]);
      if (!*ks)
        continue;
      scope += audit_count_char(ks, '{') - audit_count_char(ks, '}');
      if_lines++;
      close = k;
      if (k > j && scope <= 0)
        break;
    }
    if (if_lines < 4)
      continue;
    size_t after = audit_next_nonblank_line(lines, close + 1);
    int has_else = 0;
    int if_body_is_loop_body = 0;
    int followed_by_same_level_work = 0;
    if (after < lines->len) {
      const char *as = lstrip_ws(lines->items[after]);
      int after_indent = audit_indent_cols(lines->items[after]);
      has_else = starts_with_word(as, "else") || starts_with_word(as, "elif");
      if_body_is_loop_body = !has_else && after_indent <= loop_indent;
      followed_by_same_level_work = !has_else && after_indent == if_indent;
    } else {
      if_body_is_loop_body = 1;
    }
    if (has_else)
      continue;
    if (if_body_is_loop_body) {
      issue_push(issues, path, (int)j + 1, 1, "NYAUD3007", "note",
                 "nested if block takes up the loop body",
                 "invert the condition and use early 'continue' so the loop "
                 "body stays flat and easier to scan");
      stats->findings++;
      stats->trim_targets++;
    } else if (followed_by_same_level_work && if_lines >= 6) {
      issue_push(issues, path, (int)j + 1, 1, "NYAUD3008", "note",
                 "large leading if inside loop",
                 "consider a guard 'if !condition { continue }' before the "
                 "heavy body to reduce indentation and branch work");
      stats->findings++;
      stats->trim_targets++;
    }
  }
}

static int audit_parse_prealloc_list_var(const char *line, char *out,
                                         size_t out_sz) {
  const char *p = lstrip_ws(line);
  if (!starts_with_word(p, "mut") && !starts_with_word(p, "def"))
    return 0;
  p += 3;
  while (*p == ' ' || *p == '\t')
    p++;
  if (starts_with_word(p, "list")) {
    p += 4;
    while (*p == ' ' || *p == '\t')
      p++;
  }
  if (!(isalpha((unsigned char)*p) || *p == '_'))
    return 0;
  size_t n = 0;
  while ((isalnum((unsigned char)*p) || *p == '_') && n + 1 < out_sz)
    out[n++] = *p++;
  out[n] = '\0';
  while (*p == ' ' || *p == '\t')
    p++;
  if (*p != '=')
    return 0;
  p++;
  while (*p == ' ' || *p == '\t')
    p++;
  return strncmp(p, "list(", 5) == 0;
}

static int audit_line_appends_to_var(const char *line, const char *name) {
  if (!line || !name || !*name)
    return 0;
  const char *s = lstrip_ws(line);
  size_t n = strlen(name);
  if (strncmp(s, name, n) != 0 || (isalnum((unsigned char)s[n]) || s[n] == '_'))
    return 0;
  s += n;
  while (*s == ' ' || *s == '\t')
    s++;
  if (*s != '=')
    return 0;
  s++;
  while (*s == ' ' || *s == '\t')
    s++;
  return strncmp(s, name, n) == 0 &&
         !(isalnum((unsigned char)s[n]) || s[n] == '_') &&
         strstr(s + n, ".append(") != NULL;
}

static void audit_add_prealloc_append_findings(const char *path, StrVec *lines,
                                               IssueVec *issues,
                                               AuditStats *stats) {
  if (!nyt_ends_with(path, ".ny"))
    return;
  for (size_t i = 0; i < lines->len; i++) {
    char name[96];
    if (!audit_parse_prealloc_list_var(lines->items[i], name, sizeof(name)))
      continue;
    size_t stop = i + 12;
    if (stop > lines->len)
      stop = lines->len;
    for (size_t j = i + 1; j < stop; j++) {
      if (audit_line_appends_to_var(lines->items[j], name)) {
        char msg[256];
        snprintf(msg, sizeof(msg),
                 "preallocated list '%s' is filled with append", name);
        issue_push(issues, path, (int)i + 1, 1, "NYAUD3009", "note", msg,
                   "when length is known, call __list_set_len(out, n) and fill "
                   "out[i] to avoid growth churn");
        stats->findings++;
        stats->trim_targets++;
        stats->append_builders++;
        break;
      }
    }
  }
}

static void audit_scan_calls_lines(const char *path, FnVec *fns,
                                   const StrVec *lines, CallSeqVec *calls);

static void audit_scan_file(const char *path, FnVec *fns,
                            FilePressureVec *files,
                            FunctionPressureVec *functions, IssueVec *issues,
                            AuditStats *stats, const char *mode,
                            CallSeqVec *calls, const ConstantAudit *constants,
                            size_t index) {
  size_t n = 0;
  char *txt = ny_read_file_raw(path, &n);
  if (!txt)
    return;
  StrVec lines = {0};
  split_lines_keep_empty(txt, &lines);
  int *pattern_counts = audit_pattern_counts_batch(&lines);
  if (calls && audit_wants(mode, "calls"))
    audit_scan_calls_lines(path, fns, &lines, calls);
  size_t issue_start = issues->len;

  FilePressure fp;
  memset(&fp, 0, sizeof(fp));
  snprintf(fp.file, sizeof(fp.file), "%s", path);
  fp.bytes = (int)n;
  fp.lines = (int)lines.len;

  StrVec seen = {0};
  const int debug_legacy = getenv("NYFMT_DEBUG_LEGACY") != NULL;
  char case_selectors[32][64] = {{0}};
  int case_scores[32] = {0};
  int case_firsts[32] = {0};
  int case_selector_count = 0;
  int indexed_set_helpers = 0;
  int indexed_set_first = 0;
  int receiver_rewrites = 0;
  int receiver_rewrite_first = 0;
  int literal_table_score = 0;
  int literal_table_first = 0;
  char literal_table_name[128] = {0};
  char get_keys[64][80] = {{0}};
  int get_counts[64] = {0};
  int get_firsts[64] = {0};
  int get_key_count = 0;
  int get_literal_total = 0;
  for (size_t i = 0; i < lines.len; i++) {
    const char *line = lines.items[i];
    const char *s = lstrip_ws(line);
    if (*s)
      fp.nonblank++;
    int vl = visual_len(line);
    if (vl > fp.max_line)
      fp.max_line = vl;
    fp.dict_gets += audit_count_named_call(line, "dict_get", 1, 0) +
                    audit_count_named_call(line, "get", 1, 0);
    fp.dict_sets += audit_count_named_call(line, "dict_set", 1, 0) +
                    audit_count_named_call(line, "set", 1, 0);
    fp.appends += audit_count_named_call(line, "append", 1, 0);
    fp.env_reads += count_substr(line, "env(");
    fp.mallocs += count_substr(line, "malloc(");
    int receiver_hits = pattern_counts
                            ? pattern_counts[i * 5 + 3]
                            : audit_line_receiver_rewrite_calls(line);
    if (receiver_hits > 0 && !receiver_rewrite_first)
      receiver_rewrite_first = (int)i + 1;
    receiver_rewrites += receiver_hits;
    int legacy_hits =
        (pattern_counts ? pattern_counts[i * 5 + 2]
                        : audit_line_legacy_calls(line)) +
        receiver_hits;
    if (debug_legacy && legacy_hits > 0)
      fprintf(stderr, "[legacy] %s:%zu: %s\n", path, i + 1, line);
    fp.legacy_calls += legacy_hits;
    fp.eager_defaults += pattern_counts
                             ? pattern_counts[i * 5 + 1]
                             : audit_line_eager_default(line);
    fp.eager_ternaries += (strstr(line, " ? ") && strstr(line, " : ")) ? 1 : 0;
    if (nyt_ends_with(path, ".ny")) {
      if (starts_with_word(s, "#main") &&
          audit_trivial_main_wrapper(&lines, i)) {
        issue_push(issues, path, (int)i + 1, 1, "NYAUD4902", "note",
                   "trivial #main wrapper",
                   "write the body directly in #main or keep main() only when "
                   "external callers also use it");
        stats->findings++;
        stats->trim_targets++;
        stats->trivial_main_wrappers++;
      }
      char literal_name[128];
      int literal_score = audit_large_literal_decl_score(line, literal_name,
                                                         sizeof(literal_name));
      if (literal_score > 0) {
        literal_table_score += literal_score;
        if (!literal_table_first) {
          literal_table_first = (int)i + 1;
          snprintf(literal_table_name, sizeof(literal_table_name), "%s",
                   literal_name);
        }
      }
      char get_key[80];
      if (audit_get_literal_key(line, get_key, sizeof(get_key))) {
        get_literal_total++;
        int slot = audit_find_or_add_slot((char *)get_keys, sizeof(get_keys[0]),
                                          &get_key_count, 64, get_key,
                                          get_firsts, (int)i + 1);
        if (slot >= 0)
          get_counts[slot]++;
      }
      char selector[64];
      int case_score =
          audit_line_case_dispatch_score(line, selector, sizeof(selector));
      if (case_score > 0 && selector[0]) {
        int found = audit_find_or_add_slot(
            (char *)case_selectors, sizeof(case_selectors[0]),
            &case_selector_count, 32, selector, case_firsts, (int)i + 1);
        if (found >= 0)
          case_scores[found] += case_score;
      }
      int indexed_writes = audit_count_named_call(line, "set_idx", 1, 0) +
                           audit_count_named_call(line, "store_item", 1, 0) +
                           audit_count_named_call(line, "__store_item", 1, 0);
      if (indexed_writes > 0) {
        if (!indexed_set_first)
          indexed_set_first = (int)i + 1;
        indexed_set_helpers += indexed_writes;
      }
    }
    if (audit_repeated_line(&seen, line))
      fp.repeated_lines++;
  }
  fp.repeated_score = fp.repeated_lines * 80;

  size_t fn_first = 0, fn_end = 0;
  fn_file_range(fns, path, &fn_first, &fn_end);
  for (size_t i = fn_first; i < fn_end; i++) {
    Fn *fn = &fns->items[i];
    int effective_untyped_params =
        fn->type_inferred_intent ? 0 : fn->untyped_params;
    int effective_missing_return =
        fn->type_inferred_intent ? 0 : fn->missing_return;
    fp.functions++;
    fp.untyped_params += effective_untyped_params;
    fp.missing_returns += effective_missing_return;
    int start = fn->line < 1 ? 1 : fn->line;
    int end = fn->end_line < start ? start : fn->end_line;
    if (end > (int)lines.len)
      end = (int)lines.len;
    FunctionPressure f;
    memset(&f, 0, sizeof(f));
    snprintf(f.file, sizeof(f.file), "%s", path);
    snprintf(f.name, sizeof(f.name), "%s", fn->name);
    f.line = start;
    f.end_line = end;
    f.lines = end - start + 1;
    f.untyped_params = effective_untyped_params;
    f.missing_returns = effective_missing_return;
    if (f.lines > fp.largest_fn)
      fp.largest_fn = f.lines;
    for (int ln = start; ln <= end; ln++) {
      const char *line = lines.items[(size_t)ln - 1];
      f.bytes += (int)strlen(line) + 1;
      f.dict_gets += audit_count_named_call(line, "dict_get", 1, 0) +
                     audit_count_named_call(line, "get", 1, 0);
      f.dict_sets += audit_count_named_call(line, "dict_set", 1, 0) +
                     audit_count_named_call(line, "set", 1, 0);
      f.appends += audit_count_named_call(line, "append", 1, 0);
      f.loops += count_substr(line, "while(") + count_substr(line, "for(");
      f.mallocs += count_substr(line, "malloc(");
      f.legacy_calls +=
          pattern_counts
              ? pattern_counts[(size_t)(ln - 1) * 5 + 2] +
                    pattern_counts[(size_t)(ln - 1) * 5 + 3]
              : audit_line_legacy_calls(line) +
                    audit_line_receiver_rewrite_calls(line);
      f.eager_defaults +=
          pattern_counts ? pattern_counts[(size_t)(ln - 1) * 5 + 1]
                         : audit_line_eager_default(line);
      f.eager_ternaries += (strstr(line, " ? ") && strstr(line, " : ")) ? 1 : 0;
    }
    f.score = audit_fn_score(&f);
    if (f.lines >= 50 || f.score >= 110)
      fpress_push(functions, &f);
    if (audit_wants(mode, "types") && !fn->type_inferred_intent &&
        (fn->untyped_params > 0 || fn->missing_return)) {
      char *fn_src =
          dupe_join_lines(&lines, (size_t)start - 1, (size_t)end - 1);
      audit_add_type_findings_for_fn(path, fn, fn_src, issues, stats);
      free(fn_src);
    }
    if (audit_wants(mode, "bloat") && (f.lines >= 160 || f.score >= 260)) {
      issue_push(issues, path, start, 1, "NYAUD1002", "warning",
                 "hot bloated function",
                 "split parsing/state extraction away from the per-frame or "
                 "inner-loop path");
      stats->findings++;
      stats->hot_functions++;
    }
    if (audit_wants(mode, "trim") && f.appends >= 12 && f.loops > 0) {
      char msg[256];
      snprintf(msg, sizeof(msg),
               "%s appends %d time(s) across %d loop marker(s)", f.name,
               f.appends, f.loops);
      issue_push(issues, path, start, 1, "NYAUD3004",
                 f.appends >= 32 ? "warning" : "note", msg,
                 "when result length is known, allocate list(n) and fill x[i]; "
                 "otherwise isolate the builder helper");
      stats->findings++;
      stats->trim_targets++;
      stats->append_builders++;
    }
  }

  fp.score = audit_file_score(&fp);
  fpv_push(files, &fp);
  stats->files++;
  stats->repeated_lines += fp.repeated_lines;
    stats->legacy_calls += fp.legacy_calls;
    stats->receiver_rewrites += receiver_rewrites;
  stats->untyped_params += fp.untyped_params;
  stats->missing_returns += fp.missing_returns;
  if (audit_wants(mode, "bloat") && (fp.score >= 280 || fp.lines >= 2000)) {
    issue_push(issues, path, 1, 1, "NYAUD1001", "warning",
               "high refactor pressure file",
               "ranked by size, repeated code, dict lookups, env reads, "
               "mallocs, and long functions");
    stats->findings++;
    stats->hot_files++;
  }
  if (audit_wants(mode, "bugs"))
    audit_add_bug_findings(path, &lines, issues, stats);
  if (audit_wants(mode, "batteries"))
    audit_add_battery_findings(path, &lines, issues, stats, pattern_counts);
  if (audit_wants(mode, "ffi"))
    audit_add_ffi_findings(path, &lines, issues, stats);
  if (audit_wants(mode, "dead"))
    audit_add_dead_findings(path, txt, fns, issues, stats);
  if (audit_wants(mode, "profiles"))
    audit_add_profile_findings(path, txt, &lines, issues, stats);
  const char *marks = constants->data && constants->hashes[index] == ny_hash64(txt, n)
                          ? constants->marks[index] : NULL;
  audit_add_constant_findings(path, txt, &lines, issues, stats, mode, marks);
  if (audit_wants(mode, "contracts"))
    audit_add_contract_findings(path, &lines, issues, stats);
  if (audit_wants(mode, "specialize"))
    audit_add_specialize_findings(path, &lines, issues, stats);
  if (audit_wants(mode, "meta"))
    audit_add_metaprog_findings(path, txt, fns, &lines, issues, stats);
  if (audit_wants(mode, "methods"))
    audit_add_method_syntax_findings(path, &lines, issues, stats, pattern_counts);
  if (audit_wants(mode, "trim"))
    audit_add_prealloc_append_findings(path, &lines, issues, stats);
  if (audit_wants(mode, "trim") || audit_wants(mode, "legacy") ||
      audit_wants(mode, "methods"))
    audit_add_variadic_free_findings(path, &lines, issues, stats);
  if (audit_wants(mode, "layout") &&
      (fp.dict_gets >= 40 || fp.dict_sets >= 20)) {
    issue_push(issues, path, 1, 1, "NYAUD6001",
               (fp.dict_gets >= 160 || fp.dict_sets >= 80) ? "warning" : "note",
               "layout/codegen candidate",
               "many repeated dict accesses; consider typed records, slab "
               "accessors, or generated field unpacking");
    stats->findings++;
  }
  if (audit_wants(mode, "trim") &&
      (fp.score >= 180 || fp.repeated_lines >= 20)) {
    issue_push(issues, path, 1, 1, "NYAUD3001", "note", "trim target",
               "candidate for generated layout accessors, typed records, "
               "table-driven dispatch, or helper extraction");
    stats->findings++;
    stats->trim_targets++;
  }
  int case_dispatch_score = 0;
  int case_dispatch_first = 0;
  for (int si = 0; si < case_selector_count; si++) {
    if (case_scores[si] > case_dispatch_score) {
      case_dispatch_score = case_scores[si];
      case_dispatch_first = case_firsts[si];
    }
  }
  if (audit_wants(mode, "trim") && case_dispatch_score >= 5) {
    issue_push(issues, path, case_dispatch_first, 1, "NYAUD3002", "note",
               "if/elif dispatch can become case ranges",
               "use case with comma/range arms, then promote stable "
               "keymaps/token/enum maps"
               " to comptime table plus comptime match to avoid runtime setup");
    stats->findings++;
    stats->trim_targets++;
  }
  if (audit_wants(mode, "trim") || audit_wants(mode, "loops")) {
    audit_add_continue_findings(path, &lines, issues, stats);
  }
  if (audit_wants(mode, "trim") && indexed_set_helpers > 0) {
    char msg[256];
    snprintf(msg, sizeof(msg), "%d helper indexed write(s)",
             indexed_set_helpers);
    issue_push(issues, path, indexed_set_first, 1, "NYAUD3003", "note", msg,
               "prefer compact indexed assignment: x[i] = value");
    stats->findings++;
    stats->trim_targets++;
  }
  if (audit_wants(mode, "trim") && literal_table_score >= 8) {
    char msg[256];
    snprintf(msg, sizeof(msg), "dense literal table%s%s%s",
             literal_table_name[0] ? " '" : "",
             literal_table_name[0] ? literal_table_name : "",
             literal_table_name[0] ? "'" : "");
    issue_push(issues, path, literal_table_first ? literal_table_first : 1, 1,
               "NYAUD3006", literal_table_score >= 24 ? "warning" : "note", msg,
               "move large static data to a small data module/asset"
               " or generate rows from compact specs; runtime modules should "
               "keep behavior readable");
    stats->findings++;
    stats->trim_targets++;
    stats->literal_tables++;
  }
  if (audit_wants(mode, "trim") && get_literal_total >= 12
  ) {
    int best = -1;
    for (int gi = 0; gi < get_key_count; gi++) {
      if (best < 0 || get_counts[gi] > get_counts[best])
        best = gi;
    }
    if (best >= 0 && get_counts[best] >= 4) {
      char msg[256];
      snprintf(msg, sizeof(msg),
               "%d literal-key get() call(s); most repeated key '%s' appears "
               "%d time(s)",
               get_literal_total, get_keys[best], get_counts[best]);
      issue_push(issues, path, get_firsts[best] ? get_firsts[best] : 1, 1,
                 "NYAUD3005", get_literal_total >= 32 ? "warning" : "note", msg,
                 "promote repeated dict shapes to struct guards/records or "
                 "unpack once at the boundary");
      stats->findings++;
      stats->trim_targets++;
      stats->repeated_get_shapes++;
    }
  }
  if ((audit_wants(mode, "legacy") || audit_wants(mode, "methods")) &&
      receiver_rewrites > 0) {
    char msg[256];
    snprintf(msg, sizeof(msg), "%d receiver-method rewrite candidate(s)",
             receiver_rewrites);
    issue_push(issues, path,
               receiver_rewrite_first ? receiver_rewrite_first : 1, 1,
               "NYAUD8102", receiver_rewrites >= 12 ? "warning" : "note", msg,
               "prefer s.to_bytes, h.unhex, b.hex, b.text, b.long,"
               " a.concat(b), and n.bytes over legacy byte helper calls");
    stats->findings++;
    stats->trim_targets++;
  }
  if (audit_wants(mode, "legacy") && fp.legacy_calls > 0) {
    char msg[256];
    snprintf(msg, sizeof(msg), "%d legacy free helper call(s)",
             fp.legacy_calls);
    issue_push(
        issues, path, 1, 1, "NYAUD8001",
        fp.legacy_calls >= 20 ? "warning" : "note", msg,
        "prefer receiver methods/properties such as d.get(k), b.hex, x.len,"
        " and indexed assignment x[i] = value");
    stats->findings++;
  }
  if (audit_wants(mode, "types") &&
      (fp.untyped_params > 0 || fp.missing_returns > 0)) {
    char msg[256];
    snprintf(msg, sizeof(msg),
             "%d untyped param(s), %d missing return annotation(s)",
             fp.untyped_params, fp.missing_returns);
    issue_push(issues, path, 1, 1, "NYAUD9001",
               (fp.untyped_params + fp.missing_returns) >= 40 ? "warning"
                                                              : "note",
               msg,
               "add type-first params/returns so attached method lookup,"
               " property syntax, and codegen specialization stay precise");
    stats->findings++;
  }

  audit_apply_accepts(issues, stats, &lines, issue_start);
  free(pattern_counts);
  sv_free(&seen);
  sv_free(&lines);
  free(txt);
}

static int audit_skip_call_name(const char *name) {
  static const char *skip[] = {
      "if", "elif", "while", "for",      "match", "return", "sizeof", "defined",
      "fn", "def",  "mut",   "comptime", "use",   "module", "extern", NULL};
  for (int i = 0; skip[i]; i++)
    if (strcmp(name, skip[i]) == 0)
      return 1;
  return 0;
}

static void audit_collect_calls_line(StrVec *out, const char *line) {
  int quote = 0, esc = 0;
  for (size_t i = 0; line && line[i]; i++) {
    char ch = line[i];
    if (!quote && ch == '/' && line[i + 1] == '/')
      break;
    if (!quote && ch == ';')
      break;
    if (ny_scan_ctx_step(&quote, &esc, ch))
      continue;
    if (ch == '"' || ch == '\'') {
      quote = ch;
      continue;
    }
    if (!(isalpha((unsigned char)ch) || ch == '_'))
      continue;
    size_t start = i;
    i++;
    while (isalnum((unsigned char)line[i]) || line[i] == '_' || line[i] == '.')
      i++;
    size_t end = i;
    while (line[i] == ' ' || line[i] == '\t')
      i++;
    if (line[i] != '(' || end <= start) {
      /*
       * The identifier ran to the NUL terminator: stop instead of stepping
       * the for-loop index past it (1-byte OOB read, ASAN-confirmed).
       */
      if (!line[i])
        break;
      continue;
    }
    char name[80];
    size_t n = end - start;
    if (n >= sizeof(name))
      n = sizeof(name) - 1;
    memmove(name, line + start, n);
    name[n] = '\0';
    const char *dot = strrchr(name, '.');
    const char *base = dot ? dot + 1 : name;
    if (!audit_skip_call_name(base))
      sv_push(out, base);
  }
}

static void audit_scan_calls_lines(const char *path, FnVec *fns,
                                   const StrVec *lines, CallSeqVec *calls) {
  size_t fn_first = 0, fn_end = 0;
  fn_file_range(fns, path, &fn_first, &fn_end);
  for (size_t i = fn_first; i < fn_end; i++) {
    Fn *fn = &fns->items[i];
    int start = fn->line < 1 ? 1 : fn->line;
    int end = fn->end_line < start ? start : fn->end_line;
    if (end > (int)lines->len)
      end = (int)lines->len;
    StrVec names = {0};
    for (int ln = start; ln <= end; ln++)
      audit_collect_calls_line(&names, lines->items[(size_t)ln - 1]);
    for (size_t j = 0; j + 2 < names.len; j++) {
      char seq[192];
      snprintf(seq, sizeof(seq), "%s > %s > %s", names.items[j],
               names.items[j + 1], names.items[j + 2]);
      callseq_push(calls, seq, path, start);
    }
    sv_free(&names);
  }
}

static int cmp_file_score(const void *a, const void *b) {
  const FilePressure *aa = (const FilePressure *)a;
  const FilePressure *bb = (const FilePressure *)b;
  if (bb->score != aa->score)
    return bb->score - aa->score;
  return bb->lines - aa->lines;
}

static int cmp_file_size(const void *a, const void *b) {
  const FilePressure *aa = (const FilePressure *)a;
  const FilePressure *bb = (const FilePressure *)b;
  return bb->bytes - aa->bytes;
}

static int cmp_file_types(const void *a, const void *b) {
  const FilePressure *aa = (const FilePressure *)a;
  const FilePressure *bb = (const FilePressure *)b;
  int as = aa->untyped_params * 2 + aa->missing_returns;
  int bs = bb->untyped_params * 2 + bb->missing_returns;
  if (bs != as)
    return bs - as;
  return bb->lines - aa->lines;
}

static int cmp_fn_score(const void *a, const void *b) {
  const FunctionPressure *aa = (const FunctionPressure *)a;
  const FunctionPressure *bb = (const FunctionPressure *)b;
  if (bb->score != aa->score)
    return bb->score - aa->score;
  return bb->lines - aa->lines;
}

static int cmp_fn_lines(const void *a, const void *b) {
  const FunctionPressure *aa = (const FunctionPressure *)a;
  const FunctionPressure *bb = (const FunctionPressure *)b;
  return bb->lines - aa->lines;
}

static int cmp_fn_types(const void *a, const void *b) {
  const FunctionPressure *aa = (const FunctionPressure *)a;
  const FunctionPressure *bb = (const FunctionPressure *)b;
  int as = aa->untyped_params * 2 + aa->missing_returns;
  int bs = bb->untyped_params * 2 + bb->missing_returns;
  if (bs != as)
    return bs - as;
  return bb->lines - aa->lines;
}

static int cmp_callseq_count(const void *a, const void *b) {
  const CallSeq *aa = (const CallSeq *)a;
  const CallSeq *bb = (const CallSeq *)b;
  if (bb->count != aa->count)
    return bb->count - aa->count;
  return strcmp(aa->seq, bb->seq);
}

static void print_audit_summary(AuditStats stats, int bugs) {
  const char *labels[9];
  char values[9][256];
  size_t rows = 0;
#define AUDIT_ROW(label, ...) do {                             \
    labels[rows] = (label);                                    \
    snprintf(values[rows], sizeof(values[rows]), __VA_ARGS__); \
    ++rows;                                                    \
  } while (0)
  AUDIT_ROW("files", "%d", stats.files);
  AUDIT_ROW("pressure",
         "%d hot file(s), %d hot function(s), %d repeated source line(s)",
         stats.hot_files, stats.hot_functions, stats.repeated_lines);
  AUDIT_ROW("similarity", "%d repeated call sequence(s)",
         stats.repeated_calls);
  AUDIT_ROW("findings", "%d audit finding(s), %d trim target(s)",
         stats.findings, stats.trim_targets);
  if (bugs)
    AUDIT_ROW("bugs", "%d likely bug/check finding(s)", stats.bug_findings);
  AUDIT_ROW(
      "syntax",
      "%d legacy/free helper call(s), %d receiver rewrite(s), %d property "
      "opportunity(s)",
      stats.legacy_calls, stats.receiver_rewrites, stats.method_syntax);
  AUDIT_ROW("types",
         "%d untyped param(s), %d missing return annotation(s), %d "
         "suggestion(s)",
         stats.untyped_params, stats.missing_returns,
         stats.type_suggestions);
  AUDIT_ROW("smells",
         "%d append builder(s), %d dense table(s), %d repeated dict "
         "shape(s), %d trivial main wrapper(s)",
         stats.append_builders, stats.literal_tables,
         stats.repeated_get_shapes, stats.trivial_main_wrappers);
  if (stats.accepted_findings > 0)
    AUDIT_ROW("accepted",
           "%d justified audit finding(s) hidden by ny-fmt accept comments",
           stats.accepted_findings);
#undef AUDIT_ROW
  FILE *batch = ny_read_begin();
  char *result = NULL;
  if (batch) {
    FILE *reference = tmpfile();
    const int counters[] = {
      stats.files, stats.hot_files, stats.hot_functions,
      stats.repeated_lines, stats.repeated_calls, stats.findings,
      stats.trim_targets, stats.bug_findings, stats.legacy_calls,
      stats.receiver_rewrites, stats.method_syntax, stats.untyped_params,
      stats.missing_returns, stats.type_suggestions, stats.append_builders,
      stats.literal_tables, stats.repeated_get_shapes, stats.trivial_main_wrappers,
      stats.accepted_findings, !!bugs
    };
    int ok = reference != NULL;
    for (size_t i = 0; ok && i < sizeof(counters)/sizeof(counters[0]); ++i)
      ok = ny_read_decimal(batch, counters[i]);
    for (size_t i = 0; ok && i < rows; ++i)
      ok = fprintf(reference, "%s\n", values[i]) > 0;
    if (ok) result = ny_read_verified(batch, "fmt-audit-summary", reference);
    if (reference) fclose(reference);
    fclose(batch);
  }
  char *cursor = result;
  for (size_t i = 0; i < rows; ++i) {
    char *end = cursor ? strchr(cursor, '\n') : NULL;
    if (end) *end++ = 0;
    nyt_kv(labels[i], "%s", cursor ? cursor : values[i]);
    cursor = end;
  }
  free(result);
}

/*
 * Share the bounded batch transport for the two eleven-column tables.
 * Each table is verified before publication, including whitespace and paths.
 */
static void print_pressure_rows(const FilePressure *files,
                                const FunctionPressure *functions, size_t count,
                                int by_size) {
  FILE *batch = count && count <= 10000 ? ny_read_begin() : NULL;
  FILE *reference = batch ? tmpfile() : NULL;
  if (batch && !reference) {
    fclose(batch);
    batch = NULL;
  }
  for (;;) {
    int ok = batch != NULL;
    FILE *out = reference ? reference : stdout;
    for (size_t i = 0; i < count; ++i) {
      const FilePressure *a = files ? &files[i] : NULL;
      const FunctionPressure *b = functions ? &functions[i] : NULL;
      char name[PATH_MAX + 130];
      if (b) snprintf(name, sizeof(name), "%s:%s", b->file, b->name);
      const char *label = a ? a->file : name;
      const int row[] = {
        a ? (by_size ? a->bytes : a->score) : b->score,
        a ? a->lines : b->lines, a ? a->bytes / 1024 : b->dict_gets,
        a ? a->dict_gets : b->dict_sets, a ? a->dict_sets : b->appends,
        a ? a->appends : b->loops, a ? a->env_reads : b->mallocs,
        a ? a->legacy_calls : b->legacy_calls,
        a ? a->untyped_params : b->untyped_params,
        a ? a->missing_returns : b->missing_returns,
        a ? a->repeated_lines : b->line
      };
      if (ok) ok = ny_read_field(batch, a ? "file" : "function");
      for (size_t j = 0; j < 11; ++j) {
        int width = j < 2 || (a && (j == 2 || j == 10)) ? 6 : 5;
        fprintf(out, "%-*d ", width, row[j]);
        if (ok) ok = ny_read_decimal(batch, row[j]);
      }
      fprintf(out, "%s\n", label);
      if (ok) ok = ny_read_field(batch, label) && ftell(batch) <= NY_READ_LIMIT;
      if (batch && !ok) break;
    }
    if (!batch) return;
    char *text = ok ? ny_read_verified(batch, "fmt-audit-pressure", reference) : NULL;
    fclose(batch);
    fclose(reference);
    if (text) {
      puts(text);
      free(text);
      return;
    }
    batch = reference = NULL;
  }
}

static void print_file_pressure(const FilePressureVec *v, int limit,
                                int by_size) {
  size_t n = v->len;
  if (limit > 0 && n > (size_t)limit)
    n = (size_t)limit;
  printf("%s%-6s %-6s %-6s %-5s %-5s %-5s %-5s %-5s %-5s %-5s %-6s %s%s\n",
         nyt_clr(NYT_GRAY), by_size ? "bytes" : "score", "lines", "kb", "get",
         "set", "app", "env", "old", "typ", "ret", "repeat", "file",
         nyt_clr(NYT_RESET));
  print_pressure_rows(v->items, NULL, n, by_size);
}

static void print_debloat_priorities(const AuditStats *s) {
  const char *gray = nyt_clr(NYT_GRAY);
  const char *rs = nyt_clr(NYT_RESET);
  nyt_subheading("Debloat Priorities");
  if (s->receiver_rewrites > 0)
    printf("  1. Replace %d bytes/bigint helper call(s) with receiver methods: "
           "s.to_bytes, b.hex, h.unhex, b.text, n.bytes.\n",
           s->receiver_rewrites);
  if (s->legacy_calls > 0)
    printf("  2. Replace %d generic helper call(s) with methods/indexing: "
           "d.get(k), d.set(k,v), x[i] = v, xs.append(v).\n",
           s->legacy_calls);
  if (s->untyped_params || s->missing_returns)
    printf("  3. Add %d param type(s) and %d return annotation(s) so "
           "method/property lookup "
           "and specialization stay cheap.\n",
           s->untyped_params, s->missing_returns);
  if (s->repeated_lines > 0)
    printf("  4. Remove repeated source by lifting tables/templates; repeated "
           "line hits: %d.\n",
           s->repeated_lines);
  if (s->literal_tables > 0)
    printf("  5. Review %d dense literal table(s): move static data out"
           " or generate it when that keeps behavior clearer.\n",
           s->literal_tables);
  if (s->append_builders > 0)
    printf("  6. Review %d append-built loop result(s): preallocate only when "
           "size is known and clarity improves.\n",
           s->append_builders);
  if (s->repeated_get_shapes > 0)
    printf("  7. Review %d repeated literal-key dict shape(s): use typed "
           "layouts or one boundary unpack when the shape is stable.\n",
           s->repeated_get_shapes);
  if (s->trivial_main_wrappers > 0)
    printf("  8. Review %d trivial #main wrapper(s): keep them only when "
           "main() is intentionally public API.\n",
           s->trivial_main_wrappers);
  if (s->receiver_rewrites == 0 && s->legacy_calls == 0 &&
      s->untyped_params == 0 && s->missing_returns == 0 &&
      s->repeated_lines == 0 && s->literal_tables == 0 &&
      s->append_builders == 0 && s->repeated_get_shapes == 0 &&
      s->trivial_main_wrappers == 0)
    printf("  %sNo obvious debloat priority in this scan.%s\n", gray, rs);
}

static void print_callseqs(const CallSeqVec *v, int limit) {
  size_t shown = 0;
  printf("%s%-6s %-5s %s%s\n", nyt_clr(NYT_GRAY), "count", "line", "sequence",
         nyt_clr(NYT_RESET));
  for (size_t i = 0; i < v->len; i++) {
    const CallSeq *c = &v->items[i];
    if (c->count <= 1)
      continue;
    if (limit > 0 && shown >= (size_t)limit)
      break;
    printf("%-6d %-5d %s  %s%s%s\n", c->count, c->line, c->seq,
           nyt_clr(NYT_GRAY), c->file, nyt_clr(NYT_RESET));
    shown++;
  }
}

static int issue_is_audit(const Issue *it) {
  return it && strncmp(it->code, "NYAUD", 5) == 0;
}

typedef struct {
  int code;
  const char *rewrite;
  const char *syntax;
} AuditHint;

static const AuditHint k_audit_hints[] = {
    {1001, "split-file",
     "split module Foo(...), keep public exports in mod.ny"},
    {1002, "split-function",
     "fn small_part(T x) R { ... }, then call it from the wrapper"},
    {1101, "condition-assignment-check",
     "if x == y { ... }, with assignment lifted before the branch"},
    {1102, "constant-branch-check",
     "if comptime{ return cond } { ... } or delete dead branch"},
    {1103, "empty-control-body-check", "if cond { ... }"},
    {1104, "bounded-c-string-check", "snprintf(dst, dst_len, \"%s\", src)"},
    {1105, "nil-return-contract-check",
     "fn f(...) any { return nil } or return a typed fallback"},
    {1106, "unreachable-code-check",
     "return value, then delete or move later statements before it"},
    {1107, "loop-progress-check", "while i < n { ... i += 1 }"},
    {1108, "duplicate-branch-check",
     "elif other_cond { ... } or merge identical branches"},
    {1109, "duplicate-boolean-operand",
     "if a && b { ... }, with repeated a && a / a || a removed"},
    {1110, "self-comparison-check",
     "if x == y { ... }, avoiding x == x / x != x"},
    {1111, "impossible-equality-chain",
     "if x == a || x == b { ... } for alternatives"},
    {1112, "tautological-inequality-chain",
     "if x != a && x != b { ... } to reject both"},
    {1113, "duplicate-dict-key-check",
     "{\"key\": value}, keeping each key once"},
    {1114, "duplicate-case-arm-check",
     "case x { a -> one, b -> two, _ -> fallback }"},
    {1115, "literal-zero-divisor-check", "if den != 0 { value / den }"},
    {1116, "negative-index-check", "idx = xs.len - 1, then xs[idx]"},
    {1117, "overwritten-assignment-check", "def x = one_expression"},
    {1118, "allocation-size-check", "if n >= 0 { malloc(n) }"},
    {2001, "cached-env-bool", "def enabled = env(\"NAME\", \"\") == \"1\""},
    {2002, "centralized-env-parser",
     "fn env_bool(str name, bool fallback=false) bool { ... }"},
    {2003, "boolean-expression-return", "return cond"},
    {2004, "cached-loop-length", "def n = xs.len, then while i < n { ... }"},
    {2005, "guarded-allocation",
     "def p = malloc(n), then if !p { return nil }"},
    {2006, "typed-operator", "impl T { operator + T: T = add }"},
    {3001, "trim-refactor", "lift helper/table; keep leaf fn short and typed"},
    {3002, "case-range-dispatch", "case x { 0, 1 -> a, 2..9 -> b, _ -> c }"},
    {3003, "indexed-assignment", "x[i] = value"},
    {3004, "preallocated-builder", "def out = list(n), then out[i] = value"},
    {3005, "layout-boundary-unpack",
     "struct guard Shape row = input else { ... }, then row.field"},
    {3006, "data-module-or-generated-table",
     "def rows = load_table(\"asset\") or comptime{ emit_rows(spec) }"},
    {3009, "preallocated-list-fill",
     "__list_set_len(out, n), then out[i] = value"},
    {3101, "comptime-case-selector",
     "case comptime{ return selector } { key -> value, _ -> fallback }"},
    {3102, "comptime-branch", "if comptime{ return cond } { ... }"},
    {3103, "comptime-table-dispatch",
     "comptime table Name = {...}, then comptime match Name(key, fallback)"},
    {3104, "generated-layout-metadata",
     "comptime fields(Type) as f { emit accessor(f) }"},
    {3105, "comptime-match-keyword", "comptime match Table(value, fallback)"},
    {4101, "layout-shape-boundary",
     "@repr(c) struct shape Shape derive(load) { T: field = default }"},
    {4102, "layout-guard-boundary",
     "struct guard Shape v = input else { return nil }, then v.field"},
    {4103, "layout-record-constructor",
     "@repr(c) struct record Type derive(default, store) { T: field = default }"},
    {4104, "layout-record-accessors",
     "@repr(c) struct record Type derive(load, store), then value.field"},
    {4105, "layout-guard-boundary",
     "struct guard Shape v = input else { fallback }"},
    {4201, "with-ptr-resource", "with ptr p = alloc { ... }"},
    {4202, "with-ptr-defer-free", "with ptr p = alloc { ... }"},
    {4203, "with-closeable-resource", "with Type r = create { ... close(r) }"},
    {4204, "variadic-free", "free(a, b, c)"},
    {4301, "comptime-table", "def TABLE = comptime{ return {\"k\": v} }"},
    {4302, "case-or-comptime-table",
     "case key { \"a\" -> A, \"b\" -> B, _ -> fallback }"},
    {4401, "generated-ffi-surface", "extern \"lib\" { fn a(...) fn b(...) }"},
    {4501, "diagnostic-rule", "diag rule Name { when pattern, fix \"...\" }"},
    {4502, "audit-diagnostic-table",
     "static const table[] = {{code, severity, message, fix}}"},
    {4503, "diagnostic-rule", "diag rule Name { when check, fix \"...\" }"},
    {4601, "generated-backend-module",
     "module backend from Spec { emit fn wrapper(...) }"},
    {4701, "comptime-template-family",
     "for name in comptime [...] { emit make(name) }"},
    {4801, "derive-block",
     "@repr(c) struct record Type derive(default, eq, hash, debug_str) { ... }"},
    {4901, "main-guard", "#main { ... }"},
    {4902, "inline-trivial-main",
     "#main { body() } only when body is also a public entry"},
    {5001, "extern-block", "extern \"lib\" { fn a(...) fn b(...) }"},
    {6001, "typed-layout-accessors",
     "@repr(c) struct shape Row derive(load, store) { T: field = default }"},
    {6101, "backend-contract", "layout BackendContract pack(4) { i32: caps }"},
    {7001, "delete-or-wire-private-helper",
     "delete unused helper or wire it into the call path"},
    {7201, "delete-or-export-internal-helper",
     "export helper or keep it private and used"},
    {7301, "remove-dead-constant", "delete unused constant"},
    {7302, "remove-dead-key-constant", "delete unused key/table constant"},
    {8001, "receiver-methods", "d.get(k), b.hex, b.text, x.len, x[i] = v"},
    {8101, "property-method",
     "impl T { fn prop(T self) R { ... } }, then value.prop"},
    {8102, "receiver-methods",
     "s.to_bytes, h.unhex, b.hex, b.text, b.long, a.concat(b)"},
    {9001, "typed-signature", "fn f(str s, int n=0) bool { ... }"},
    {9002, "typed-parameter", "fn f(Type arg) R { ... }"},
    {9003, "typed-return", "fn f(...) ReturnType { ... }"},
};

static int audit_code_number(const char *code) {
  if (!code || strncmp(code, "NYAUD", 5) != 0)
    return 0;
  return atoi(code + 5);
}

static const AuditHint *audit_hint_for_number(int n) {
  for (size_t i = 0; i < sizeof(k_audit_hints) / sizeof(k_audit_hints[0]);
       i++) {
    if (k_audit_hints[i].code == n)
      return &k_audit_hints[i];
  }
  return NULL;
}

static const char *audit_rewrite_shape_for_code(const char *code) {
  int n = audit_code_number(code);
  if (n == 0)
    return "none";
  const AuditHint *hint = audit_hint_for_number(n);
  if (hint && hint->rewrite)
    return hint->rewrite;
  if (n >= 1100 && n < 1200)
    return "bug-check";
  if (n >= 3000 && n < 4000)
    return "specialize-or-trim";
  if (n >= 4000 && n < 5000)
    return "metaprogramming";
  if (n >= 8000 && n < 9000)
    return "method-rewrite";
  if (n >= 9000 && n < 10000)
    return "type-annotation";
  return "audit-review";
}

static const char *audit_syntax_hint_for_code(const char *code) {
  int n = audit_code_number(code);
  if (n == 0)
    return "";
  const AuditHint *hint = audit_hint_for_number(n);
  if (hint && hint->syntax)
    return hint->syntax;
  if (n >= 1100 && n < 1200)
    return "prefer explicit comparison, typed nil-able return, and visible "
           "loop progress";
  if (n >= 3000 && n < 4000)
    return "case/comptime/table syntax where the selector is stable";
  if (n >= 4000 && n < 5000)
    return "layout shape/record + guard at dynamic boundaries";
  if (n >= 8000 && n < 9000)
    return "receiver syntax: value.method(args) or value.property";
  if (n >= 9000 && n < 10000)
    return "typed signature: fn f(Type arg) Return { ... }";
  return "";
}

static uint64_t audit_hash_update_cstr(uint64_t h, const char *s) {
  const char *v = s ? s : "";
  h ^= fnv1a64_mem(v, strlen(v));
  h *= 1099511628211ULL;
  return h;
}

static uint64_t audit_issue_hash(const Issue *it, const char *shape) {
  char loc[48];
  snprintf(loc, sizeof(loc), "%d:%d", it ? it->line : 1, it ? it->col : 1);
  uint64_t h = 1469598103934665603ULL;
  h = audit_hash_update_cstr(h, it ? it->code : "");
  h = audit_hash_update_cstr(h, it ? it->sev : "");
  h = audit_hash_update_cstr(h, it ? it->file : "");
  h = audit_hash_update_cstr(h, loc);
  h = audit_hash_update_cstr(h, it ? it->msg : "");
  h = audit_hash_update_cstr(h, shape ? shape : "");
  return h;
}

static void audit_issue_id(const Issue *it, char *out, size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  const char *shape = audit_rewrite_shape_for_code(it ? it->code : NULL);
  uint64_t h = audit_issue_hash(it, shape);
  snprintf(out, out_sz, "%s:%s:%d:%s:%016llx",
           (it && it->code[0]) ? it->code : "NYAUD0000",
           (it && it->sev[0]) ? it->sev : "note", it ? it->line : 1, shape,
           (unsigned long long)h);
}

static int cmp_issue_stable(const void *a, const void *b) {
  const Issue *ia = (const Issue *)a;
  const Issue *ib = (const Issue *)b;
  int c = strcmp(ia->file, ib->file);
  if (c != 0)
    return c;
  if (ia->line != ib->line)
    return ia->line - ib->line;
  if (ia->col != ib->col)
    return ia->col - ib->col;
  c = strcmp(ia->code, ib->code);
  if (c != 0)
    return c;
  c = strcmp(ia->sev, ib->sev);
  if (c != 0)
    return c;
  return strcmp(ia->msg, ib->msg);
}

static int cmp_analyze_issue_order(const void *a, const void *b) {
  const Issue *ia = (const Issue *)a;
  const Issue *ib = (const Issue *)b;
  if (ia->file_order != ib->file_order)
    return ia->file_order < ib->file_order ? -1 : 1;
  if (ia->line != ib->line)
    return ia->line - ib->line;
  if (ia->col != ib->col)
    return ia->col - ib->col;
  int c = strcmp(ia->code, ib->code);
  if (c != 0)
    return c;
  c = strcmp(ia->sev, ib->sev);
  return c != 0 ? c : strcmp(ia->msg, ib->msg);
}

static void print_fn_pressure(const FunctionPressureVec *v, int limit) {
  size_t n = v->len;
  if (limit > 0 && n > (size_t)limit)
    n = (size_t)limit;
  printf("%s%-6s %-6s %-5s %-5s %-5s %-5s %-5s %-5s %-5s %-5s %-5s %s%s\n",
         nyt_clr(NYT_GRAY), "score", "lines", "get", "set", "app", "loop",
         "malloc", "old", "typ", "ret", "line", "function", nyt_clr(NYT_RESET));
  print_pressure_rows(NULL, v->items, n, 0);
}

static char *audit_issue_batch(IssueVec *issues, const char *min_sev) {
  FILE *batch = issues->len ? ny_read_begin() : NULL;
  if (!batch) return NULL;
  int ok = 1;
  size_t count = 0;
  for (size_t i = 0; ok && i < issues->len; ++i) {
    Issue *it = &issues->items[i];
    if (!issue_visible_for_min(it, min_sev)) continue;
    char id[512];
    audit_issue_id(it, id, sizeof(id));
    ok = ++count <= 100000 && ny_read_field(batch, id) &&
         ny_read_field(batch, it->code) && ny_read_field(batch, it->sev) &&
         ny_read_field(batch, it->file) && ny_read_decimal(batch, it->line) &&
         ny_read_decimal(batch, it->col) && ny_read_field(batch, it->msg) &&
         ny_read_field(batch, audit_rewrite_shape_for_code(it->code)) &&
         ny_read_field(batch, audit_syntax_hint_for_code(it->code)) &&
         ny_read_field(batch, it->note);
  }
  char *out = ok ? ny_read_records(batch, "audit-issue", count, "{\"id\": ") : NULL;
  fclose(batch);
  return out;
}

static void print_audit_json(const AuditStats *s, IssueVec *issues,
                             FilePressureVec *files,
                             FunctionPressureVec *functions, int limit,
                             const char *min_sev) {
  printf("{\n");
  printf("  \"schema\": \"ny-fmt.audit.v1\",\n");
  printf("  \"audit_schema\": 1,\n");
  printf("  \"files\": %d,\n", s->files);
  printf("  \"findings\": %d,\n", s->findings);
  printf("  \"hot_files\": %d,\n", s->hot_files);
  printf("  \"hot_functions\": %d,\n", s->hot_functions);
  printf("  \"repeated_lines\": %d,\n", s->repeated_lines);
  printf("  \"repeated_calls\": %d,\n", s->repeated_calls);
  printf("  \"trim_targets\": %d,\n", s->trim_targets);
  printf("  \"bug_findings\": %d,\n", s->bug_findings);
  printf("  \"legacy_calls\": %d,\n", s->legacy_calls);
  printf("  \"method_syntax\": %d,\n", s->method_syntax);
  printf("  \"receiver_rewrites\": %d,\n", s->receiver_rewrites);
  printf("  \"untyped_params\": %d,\n", s->untyped_params);
  printf("  \"missing_returns\": %d,\n", s->missing_returns);
  printf("  \"type_suggestions\": %d,\n", s->type_suggestions);
  printf("  \"append_builders\": %d,\n", s->append_builders);
  printf("  \"literal_tables\": %d,\n", s->literal_tables);
  printf("  \"repeated_get_shapes\": %d,\n", s->repeated_get_shapes);
  printf("  \"trivial_main_wrappers\": %d,\n", s->trivial_main_wrappers);
  printf("  \"accepted_findings\": %d,\n", s->accepted_findings);
  printf("  \"top_files\": [\n");
  size_t nf = files->len;
  if (limit > 0 && nf > (size_t)limit)
    nf = (size_t)limit;
  for (size_t i = 0; i < nf; i++) {
    FilePressure *f = &files->items[i];
    printf("    {\"file\": ");
    json_str(f->file);
    printf(", \"score\": %d, \"lines\": %d, \"bytes\": %d,"
           " \"dict_gets\": %d, \"legacy_calls\": %d,"
           " \"untyped_params\": %d, \"missing_returns\": %d,"
           " \"repeated_lines\": %d}%s\n",
           f->score, f->lines, f->bytes, f->dict_gets, f->legacy_calls,
           f->untyped_params, f->missing_returns, f->repeated_lines,
           (i + 1 == nf) ? "" : ",");
  }
  printf("  ],\n");
  printf("  \"top_functions\": [\n");
  size_t nfn = functions->len;
  if (limit > 0 && nfn > (size_t)limit)
    nfn = (size_t)limit;
  for (size_t i = 0; i < nfn; i++) {
    FunctionPressure *f = &functions->items[i];
    printf("    {\"file\": ");
    json_str(f->file);
    printf(", \"name\": ");
    json_str(f->name);
    printf(", \"line\": %d, \"score\": %d, \"lines\": %d,"
           " \"dict_gets\": %d, \"legacy_calls\": %d,"
           " \"untyped_params\": %d, \"missing_return\": %d}%s\n",
           f->line, f->score, f->lines, f->dict_gets, f->legacy_calls,
           f->untyped_params, f->missing_returns, (i + 1 == nfn) ? "" : ",");
  }
  printf("  ],\n");
  printf("  \"issues\": [\n");
  char *records = audit_issue_batch(issues, min_sev);
  const char *row = records;
  size_t printed = 0;
  for (size_t i = 0; i < issues->len; i++) {
    Issue *it = &issues->items[i];
    if (!issue_visible_for_min(it, min_sev))
      continue;
    if (printed > 0)
      printf(",\n");
    if (row) {
      printf("    %s", row);
      row += strlen(row) + 1;
      ++printed;
      continue;
    }
    char id[512];
    audit_issue_id(it, id, sizeof(id));
    const char *shape = audit_rewrite_shape_for_code(it->code);
    printf("    {\"id\": ");
    json_str(id);
    printf(", \"code\": ");
    json_str(it->code);
    printf(", \"severity\": ");
    json_str(it->sev);
    printf(", \"path\": ");
    json_str(it->file);
    printf(", \"line\": %d, \"col\": %d, \"reason\": ", it->line, it->col);
    json_str(it->msg);
    printf(", \"rewrite_shape\": ");
    json_str(shape);
    printf(", \"syntax_hint\": ");
    json_str(audit_syntax_hint_for_code(it->code));
    printf(", \"file\": ");
    json_str(it->file);
    printf(", \"message\": ");
    json_str(it->msg);
    printf(", \"note\": ");
    json_str(it->note);
    printf("}");
    printed++;
  }
  free(records);
  if (printed > 0)
    putchar('\n');
  printf("  ]\n");
  printf("}\n");
}

typedef struct {
  const StrVec *scan;
  const ConstantAudit *constants;
  const char *mode;
  size_t start_idx;
  size_t end_idx;
  FnVec *fns;
  FilePressureVec files;
  FunctionPressureVec functions;
  IssueVec issues;
  CallSeqVec calls;
  AuditStats stats;
} AuditWorkerCtx;

static void *audit_worker_run(void *arg) {
  AuditWorkerCtx *w = (AuditWorkerCtx *)arg;
  for (size_t i = w->start_idx; i < w->end_idx; i++) {
    audit_scan_file(w->scan->items[i], w->fns, &w->files, &w->functions,
                    &w->issues, &w->stats, w->mode, &w->calls, w->constants, i);
  }
  return NULL;
}

static void print_issues(IssueVec *issues, int limit, const char *min_sev);

static int run_audit_simple(StrVec *paths, const char *mode, int json_mode,
                            int limit, const char *min_sev, int types_strict) {
  FnVec fns = {0};
  IssueVec throwaway = {0};
  IssueVec issues = {0};
  AnalyzeStats astats = {0};
  AuditStats stats = {0};
  FilePressureVec files = {0};
  FunctionPressureVec functions = {0};
  CallSeqVec calls = {0};
  StrVec scan = {0};

  if (paths->len == 0) {
    const char *roots[] = {"core", "src", "etc/labs", "etc/labs/tests"};
    if (!fmt_collect_via_library(roots, sizeof(roots) / sizeof(roots[0]),
                                 "code", &scan)) {
      nyt_err("ny-fmt", "Ny source collection failed; audit aborted");
      sv_free(&scan);
      return 1;
    }
  } else if (!fmt_collect_via_library((const char *const *)paths->items,
                                      paths->len, "code", &scan)) {
    nyt_err("ny-fmt", "Ny source collection failed; audit aborted");
    sv_free(&scan);
    return 1;
  }
  sv_sort(&scan);
  sv_dedup_sorted(&scan);

  /*
   * Collect function metadata with the native scanner once.  The previous
   * embedded route launched a Ny compilation for each metadata pass, wrote
   * hex encoded copies of every source to temporary files, and then scanned
   * the same files again for the C report.
   */
  for (size_t i = 0; i < scan.len; ++i)
    analyze_file(scan.items[i], &fns, &throwaway, &astats);

  long nprocs = ny_cpu_count();
  if (nprocs < 1)
    nprocs = 1;
  if (nprocs > 32)
    nprocs = 32;
  size_t num_threads = (size_t)nprocs;
  if (scan.len < num_threads * 2)
    num_threads = scan.len > 0 ? (scan.len + 1) / 2 : 1;
  if (num_threads < 1)
    num_threads = 1;

  ConstantAudit constants = audit_constant_batch(&scan, mode);
  AuditWorkerCtx *workers = NULL;
  pthread_t *tids = NULL;
  if (num_threads > 1) {
    workers = calloc(num_threads, sizeof(*workers));
    tids = malloc(num_threads * sizeof(*tids));
    if (!workers || !tids) {
      free(workers);
      free(tids);
      workers = NULL;
      tids = NULL;
      num_threads = 1;
    }
  }
  if (num_threads == 1) {
    for (size_t i = 0; i < scan.len; i++) {
      audit_scan_file(scan.items[i], &fns, &files, &functions, &issues, &stats,
                      mode, &calls, &constants, i);
    }
  } else {
    size_t chunk = (scan.len + num_threads - 1) / num_threads;

    for (size_t t = 0; t < num_threads; t++) {
      workers[t].scan = &scan;
      workers[t].constants = &constants;
      workers[t].mode = mode;
      /*
       * File-range lookups require the table to stay sorted and immutable.
       */
      workers[t].fns = &fns;
      workers[t].start_idx = t * chunk;
      workers[t].end_idx = (t + 1) * chunk;
      if (workers[t].start_idx > scan.len)
        workers[t].start_idx = scan.len;
      if (workers[t].end_idx > scan.len)
        workers[t].end_idx = scan.len;
    }
    size_t started = 0;
    for (; started < num_threads; ++started) {
      if (pthread_create(&tids[started], NULL, audit_worker_run,
                         &workers[started]) != 0)
        break;
    }
    /*
     * Every unstarted range still needs to be scanned. Never join an
     * uninitialized thread ID, or merge a range while it is running.
     */
    for (size_t t = started; t < num_threads; ++t)
      audit_worker_run(&workers[t]);
    for (size_t t = 0; t < started; ++t)
      pthread_join(tids[t], NULL);
    for (size_t t = 0; t < num_threads; t++) {

      stats.files += workers[t].stats.files;
      stats.hot_files += workers[t].stats.hot_files;
      stats.hot_functions += workers[t].stats.hot_functions;
      stats.repeated_lines += workers[t].stats.repeated_lines;
      stats.findings += workers[t].stats.findings;
      stats.trim_targets += workers[t].stats.trim_targets;
      stats.bug_findings += workers[t].stats.bug_findings;
      stats.legacy_calls += workers[t].stats.legacy_calls;
      stats.receiver_rewrites += workers[t].stats.receiver_rewrites;
      stats.method_syntax += workers[t].stats.method_syntax;
      stats.untyped_params += workers[t].stats.untyped_params;
      stats.missing_returns += workers[t].stats.missing_returns;
      stats.type_suggestions += workers[t].stats.type_suggestions;
      stats.append_builders += workers[t].stats.append_builders;
      stats.literal_tables += workers[t].stats.literal_tables;
      stats.repeated_get_shapes += workers[t].stats.repeated_get_shapes;
      stats.trivial_main_wrappers += workers[t].stats.trivial_main_wrappers;
      stats.accepted_findings += workers[t].stats.accepted_findings;

      for (size_t k = 0; k < workers[t].files.len; k++) {
        fpv_push(&files, &workers[t].files.items[k]);
      }
      for (size_t k = 0; k < workers[t].functions.len; k++) {
        fpress_push(&functions, &workers[t].functions.items[k]);
      }
      for (size_t k = 0; k < workers[t].issues.len; k++) {
        VEC_GROW_OR(&issues, 256, break);
        if (issues.len == issues.cap)
          break;
        issues.items[issues.len++] = workers[t].issues.items[k];
      }
      for (size_t k = 0; k < workers[t].calls.len; k++) {
        const CallSeq *cs = &workers[t].calls.items[k];
        callseq_push(&calls, cs->seq, cs->file, cs->line);
        if (cs->count > 1 && calls.buckets && calls.bucket_cap > 0) {
          uint64_t h = callseq_fnv1a(cs->seq);
          size_t mask = calls.bucket_cap - 1;
          size_t slot = (size_t)(h & mask);
          while (calls.buckets[slot] != 0) {
            uint32_t idx = calls.buckets[slot] - 1;
            if (strcmp(calls.items[idx].seq, cs->seq) == 0) {
              calls.items[idx].count += (cs->count - 1);
              break;
            }
            slot = (slot + 1) & mask;
          }
        }
      }

      free(workers[t].files.items);
      free(workers[t].functions.items);
      free(workers[t].issues.items);
      free(workers[t].calls.items);
      free(workers[t].calls.buckets);
    }
    free(workers);
    free(tids);
  }

  free(constants.hashes);
  free(constants.marks);
  free(constants.data);
  if (files.len > 1)
    qsort(files.items, files.len, sizeof(FilePressure), cmp_file_score);
  if (functions.len > 1)
    qsort(functions.items, functions.len, sizeof(FunctionPressure),
          cmp_fn_score);
  if (calls.len > 1)
    qsort(calls.items, calls.len, sizeof(CallSeq), cmp_callseq_count);
  if (issues.len > 1)
    qsort(issues.items, issues.len, sizeof(Issue), cmp_issue_stable);
  for (size_t i = 0; i < calls.len; i++)
    stats.repeated_calls += calls.items[i].count > 1;

  if (json_mode) {
    print_audit_json(&stats, &issues, &files, &functions, limit, min_sev);
  } else {
    nyt_msg("AUDIT", NYT_CYAN, "mode=%s scanning %zu file(s)",
            mode && *mode ? mode : "all", scan.len);
    nyt_heading("Nytrix Native Audit");
    print_audit_summary(stats, audit_wants(mode, "bugs"));
    fputc('\n', stdout);

    if (audit_wants(mode, "trim") || audit_wants(mode, "legacy") ||
        audit_wants(mode, "methods"))
      print_debloat_priorities(&stats);

    if (audit_wants(mode, "bloat")) {
      nyt_subheading("Top Files By Refactor Pressure");
      print_file_pressure(&files, limit, 0);
      FilePressureVec size_rank = files;
      FilePressure *copy = NULL;
      if (files.len) {
        copy = (FilePressure *)malloc(files.len * sizeof(FilePressure));
        if (copy) {
          memmove(copy, files.items, files.len * sizeof(FilePressure));
          size_rank.items = copy;
          qsort(size_rank.items, size_rank.len, sizeof(FilePressure),
                cmp_file_size);
          nyt_subheading("Top Files By Size");
          print_file_pressure(&size_rank, limit, 1);
        }
      }
      free(copy);
      nyt_subheading("Top Functions By Pressure");
      print_fn_pressure(&functions, limit);
      if (functions.len) {
        FunctionPressure *copy_fn = (FunctionPressure *)malloc(
            functions.len * sizeof(FunctionPressure));
        if (copy_fn) {
          memmove(copy_fn, functions.items,
                  functions.len * sizeof(FunctionPressure));
          FunctionPressureVec line_rank = {copy_fn, functions.len,
                                           functions.len};
          qsort(line_rank.items, line_rank.len, sizeof(FunctionPressure),
                cmp_fn_lines);
          nyt_subheading("Longest Functions");
          print_fn_pressure(&line_rank, limit);
          free(copy_fn);
        }
      }
    }
    if (audit_wants(mode, "types")) {
      FilePressure *copy_files = NULL;
      if (files.len) {
        copy_files = (FilePressure *)malloc(files.len * sizeof(FilePressure));
        if (copy_files) {
          memmove(copy_files, files.items, files.len * sizeof(FilePressure));
          FilePressureVec type_files = {copy_files, files.len, files.len};
          qsort(type_files.items, type_files.len, sizeof(FilePressure),
                cmp_file_types);
          nyt_subheading("Top Files By Type Pressure");
          print_file_pressure(&type_files, limit, 0);
          free(copy_files);
        }
      }
      if (functions.len) {
        FunctionPressure *copy_fn = (FunctionPressure *)malloc(
            functions.len * sizeof(FunctionPressure));
        if (copy_fn) {
          memmove(copy_fn, functions.items,
                  functions.len * sizeof(FunctionPressure));
          FunctionPressureVec type_fns = {copy_fn, functions.len,
                                          functions.len};
          qsort(type_fns.items, type_fns.len, sizeof(FunctionPressure),
                cmp_fn_types);
          nyt_subheading("Top Functions By Type Pressure");
          print_fn_pressure(&type_fns, limit);
          free(copy_fn);
        }
      }
    }
    if (issues.len) {
      nyt_subheading("Audit Findings");
      print_issues(&issues, limit, min_sev);
    }
    if (audit_wants(mode, "calls") && calls.len) {
      nyt_subheading("Repeated Call Sequences");
      print_callseqs(&calls, limit);
    }
    fputc('\n', stdout);
  }

  free(fns.items);
  free(throwaway.items);
  free(issues.items);
  free(files.items);
  free(functions.items);
  free(calls.items);
  free(calls.buckets);
  sv_free(&scan);
  if (types_strict && audit_wants(mode, "types") &&
      (stats.untyped_params > 0 || stats.missing_returns > 0 ||
       stats.type_suggestions > 0))
    return 1;
  return 0;
}

static void print_issue(FILE *out, const Issue *it) {
  const char *sc = nyt_clr(sev_color(it->sev));
  const char *code_c = nyt_clr(NYT_MAGENTA);
  const char *path_c = nyt_clr(NYT_CYAN);
  const char *gray = nyt_clr(NYT_GRAY);
  const char *rs = nyt_clr(NYT_RESET);
  fprintf(out, "%s%s%s:%d:%d: %s[%s]%s %s%s:%s %s\n", path_c, it->file, rs,
          it->line, it->col, code_c, it->code, rs, sc, it->sev, rs, it->msg);
  if (issue_is_audit(it)) {
    char id[512];
    audit_issue_id(it, id, sizeof(id));
    fprintf(out, "    %saudit-id:%s %s\n", gray, rs, id);
    fprintf(out, "    %srewrite:%s %s\n", gray, rs,
            audit_rewrite_shape_for_code(it->code));
    const char *syntax = audit_syntax_hint_for_code(it->code);
    if (syntax && *syntax)
      fprintf(out, "    %ssyntax:%s %s\n", gray, rs, syntax);
  }
  if (it->note[0])
    fprintf(out, "    %snote:%s %s\n", gray, rs, it->note);
}

static void print_issues(IssueVec *issues, int limit, const char *min_sev) {
  size_t visible = 0;
  for (size_t i = 0; i < issues->len; i++)
    if (issue_visible_for_min(&issues->items[i], min_sev))
      visible++;
  size_t shown = 0;
  FILE *batch = visible ? ny_read_begin() : NULL;
  FILE *reference = batch ? tmpfile() : NULL;
  int worker_ok = batch && reference;
  for (size_t i = 0; worker_ok && i < issues->len; i++) {
    Issue *it = &issues->items[i];
    if (!issue_visible_for_min(it, min_sev))
      continue;
    if (limit > 0 && shown >= (size_t)limit)
      break;
    char id[512];
    audit_issue_id(it, id, sizeof(id));
    worker_ok = ny_read_field(batch, id) && ny_read_field(batch, it->code) &&
                ny_read_field(batch, it->sev) && ny_read_field(batch, it->file) &&
                ny_read_decimal(batch, it->line) &&
                ny_read_decimal(batch, it->col) &&
                ny_read_field(batch, it->msg) &&
                ny_read_field(batch, audit_rewrite_shape_for_code(it->code)) &&
                ny_read_field(batch, audit_syntax_hint_for_code(it->code)) &&
                ny_read_field(batch, it->note) &&
                ny_read_field(batch, nyt_clr(NYT_CYAN)) &&
                ny_read_field(batch, nyt_clr(NYT_MAGENTA)) &&
                ny_read_field(batch, nyt_clr(sev_color(it->sev))) &&
                ny_read_field(batch, nyt_clr(NYT_GRAY)) &&
                ny_read_field(batch, nyt_clr(NYT_RESET));
    if (worker_ok)
      print_issue(reference, it);
    shown++;
  }
  char *rendered =
      worker_ok && shown ? ny_read_verified(batch, "fmt-audit-issue-text", reference)
                         : NULL;
  if (reference)
    fclose(reference);
  if (batch)
    fclose(batch);
  if (rendered) {
    printf("%s\n", rendered);
    free(rendered);
  } else {
    shown = 0;
    for (size_t i = 0; i < issues->len; i++) {
      if (!issue_visible_for_min(&issues->items[i], min_sev))
        continue;
      if (limit > 0 && shown >= (size_t)limit)
        break;
      print_issue(stdout, &issues->items[i]);
      shown++;
    }
  }
  if (limit > 0 && visible > shown) {
    char *footer = NULL;
    FILE *more_batch = ny_read_begin();
    FILE *more_reference = more_batch ? tmpfile() : NULL;
    char visible_b[32], shown_b[32];
    snprintf(visible_b, sizeof(visible_b), "%zu", visible);
    snprintf(shown_b, sizeof(shown_b), "%zu", shown);
    if (more_reference &&
        ny_read_field(more_batch, visible_b) && ny_read_field(more_batch, shown_b) &&
        ny_read_field(more_batch, nyt_clr(NYT_GRAY)) &&
        ny_read_field(more_batch, nyt_clr(NYT_RESET)) &&
        fprintf(more_reference,
                "%s... %zu more issue(s); rerun with --limit 0 to show all%s\n",
                nyt_clr(NYT_GRAY), visible - shown, nyt_clr(NYT_RESET)) > 0)
      footer = ny_read_verified(more_batch, "fmt-audit-more-text", more_reference);
    if (more_reference)
      fclose(more_reference);
    if (more_batch)
      fclose(more_batch);
    if (footer) {
      printf("%s\n", footer);
      free(footer);
    } else {
      printf("%s... %zu more issue(s); rerun with --limit 0 to show all%s\n",
             nyt_clr(NYT_GRAY), visible - shown, nyt_clr(NYT_RESET));
    }
  }
}

static void print_analyze_json(const AnalyzeStats *s, IssueVec *issues) {
  printf("{\n");
  printf("  \"files\": %d,\n", s->files);
  printf("  \"ny_files\": %d,\n", s->ny_files);
  printf("  \"c_files\": %d,\n", s->c_files);
  printf("  \"h_files\": %d,\n", s->h_files);
  printf("  \"functions\": %d,\n", s->functions);
  printf("  \"ny_functions\": %d,\n", s->ny_functions);
  printf("  \"c_functions\": %d,\n", s->c_functions);
  printf("  \"missing_doc\": %d,\n", s->missing_doc);
  printf("  \"duplicate_names\": %d,\n", s->duplicate_names);
  printf("  \"long_functions\": %d,\n", s->long_functions);
  printf("  \"long_lines\": %d,\n", s->long_lines);
  printf("  \"tabs\": %d,\n", s->tabs);
  printf("  \"trailing_ws\": %d,\n", s->trailing_ws);
  printf("  \"todos\": %d,\n", s->todos);
  printf("  \"unsafe_c\": %d,\n", s->unsafe_c);
  printf("  \"issues\": [\n");
  for (size_t i = 0; i < issues->len; i++) {
    Issue *it = &issues->items[i];
    printf("    {\"file\": ");
    json_str(it->file);
    printf(", \"line\": %d, \"col\": %d, \"code\": ", it->line, it->col);
    json_str(it->code);
    printf(", \"severity\": ");
    json_str(it->sev);
    printf(", \"message\": ");
    json_str(it->msg);
    printf(", \"note\": ");
    json_str(it->note);
    printf("}%s\n", (i + 1 == issues->len) ? "" : ",");
  }
  printf("  ]\n");
  printf("}\n");
}

static int run_analyze_simple(StrVec *paths, int json_mode, int limit) {
  FnVec fns = {0};
  IssueVec issues = {0};
  AnalyzeStats stats = {0};
  StrVec files = {0};
  if (paths->len == 0) {
    const char *roots[] = {"src", "core", "etc/labs/tests"};
    if (!fmt_collect_via_library(roots, sizeof(roots) / sizeof(roots[0]),
                                 "code", &files)) {
      nyt_err("ny-fmt", "Ny source collection failed; analysis aborted");
      sv_free(&files);
      return 1;
    }
  } else if (!fmt_collect_via_library((const char *const *)paths->items,
                                      paths->len, "code", &files)) {
    nyt_err("ny-fmt", "Ny source collection failed; analysis aborted");
    sv_free(&files);
    return 1;
  }
  for (size_t i = 0; i < files.len; i++) {
    size_t issue_start = issues.len;
    analyze_file(files.items[i], &fns, &issues, &stats);
    for (size_t j = issue_start; j < issues.len; ++j)
      issues.items[j].file_order = i;
  }
  size_t duplicates_start = issues.len;
  analyze_duplicates(&fns, &issues, &stats);
  for (size_t i = duplicates_start; i < issues.len; ++i) {
    for (size_t j = 0; j < files.len; ++j) {
      char rel[PATH_MAX];
      const char *expected =
          normalized_repo_path(files.items[j], rel, sizeof(rel))
              ? rel
              : files.items[j];
      if (strcmp(issues.items[i].file, expected) == 0) {
        issues.items[i].file_order = j;
        break;
      }
    }
  }
  if ((stats.hygiene_from_ny ||
       (stats.ny_files == 0 && (stats.c_files != 0 || stats.h_files != 0))) &&
      issues.len > 1)
    qsort(issues.items, issues.len, sizeof(Issue), cmp_analyze_issue_order);

  if (json_mode) {
    print_analyze_json(&stats, &issues);
  } else {
    int warnings = 0, notes = 0, errors = 0;
    for (size_t i = 0; i < issues.len; i++) {
      if (strcmp(issues.items[i].sev, "error") == 0)
        errors++;
      else if (strcmp(issues.items[i].sev, "note") == 0)
        notes++;
      else
        warnings++;
    }

    nyt_msg("ANALYZE", NYT_CYAN, "scanning %zu file(s)", files.len);
    nyt_heading("Nytrix Source Analysis");
    char files_value[128], functions_value[128], docs_value[128];
    char shape_value[192], hygiene_value[192], issues_value[192];
    snprintf(files_value, sizeof(files_value), "%d  (ny=%d c=%d h=%d py=%d)",
             stats.files, stats.ny_files, stats.c_files, stats.h_files,
             stats.py_files);
    snprintf(functions_value, sizeof(functions_value),
             "%d  (ny=%d c=%d public=%d)", stats.functions, stats.ny_functions,
             stats.c_functions, stats.public_functions);
    snprintf(docs_value, sizeof(docs_value),
             "%d missing public std doc string(s)", stats.missing_doc);
    snprintf(shape_value, sizeof(shape_value),
             "%d long function(s), %d long line(s), %d duplicate name group(s)",
             stats.long_functions, stats.long_lines, stats.duplicate_names);
    snprintf(hygiene_value, sizeof(hygiene_value),
             "%d trailing whitespace, %d tab(s), %d TODO/FIXME marker(s), %d C "
             "string risk(s)",
             stats.trailing_ws, stats.tabs, stats.todos, stats.unsafe_c);
    snprintf(issues_value, sizeof(issues_value),
             "%s%d warning(s)%s, %s%d note(s)%s, %s%d error(s)%s",
             nyt_clr(NYT_YELLOW), warnings, nyt_clr(NYT_RESET),
             nyt_clr(NYT_CYAN), notes, nyt_clr(NYT_RESET), nyt_clr(NYT_RED),
             errors, nyt_clr(NYT_RESET));
    const char *summary_keys[] = {"files", "functions", "std docs",
                                  "shape", "hygiene",   "issues"};
    const char *summary_values[] = {files_value, functions_value, docs_value,
                                    shape_value, hygiene_value,   issues_value};
    for (size_t i = 0; i < sizeof(summary_keys) / sizeof(summary_keys[0]); ++i)
      nyt_kv(summary_keys[i], "%s", summary_values[i]);
    fputc('\n', stdout);
    if (issues.len)
      print_issues(&issues, limit, NULL);
    fputc('\n', stdout);
  }

  free(fns.items);
  free(issues.items);
  sv_free(&files);
  return 0;
}

static int run_dupes_mode(const FmtOpts *o) {
  CloneOptions c;
  memset(&c, 0, sizeof(c));
  c.paths = (const char *const *)o->paths.items;
  c.path_count = o->paths.len;
  c.lang = o->dupes_lang;
  c.match = o->dupes_match;
  c.min_tokens = o->dupes_min_tokens > 0 ? (size_t)o->dupes_min_tokens : 0;
  c.min_lines = o->dupes_min_lines;
  c.similarity = o->dupes_similarity;
  c.explain = o->dupes_explain;
  c.emit = o->dupes_emit;
  c.json = o->json;
  c.limit = o->limit;
  c.baseline = o->dupes_baseline;
  c.fail_on_new = o->dupes_fail_on_new;
  c.cross_lang = o->dupes_cross_lang;
  c.verbose = o->verbose;
  c.legacy_min_bytes = o->dupes_min;
  c.legacy_min_set = o->dupes_min_set;
  return clone_run(&c);
}

enum {
  CLOC_BUCKET_SRC = 0,
  CLOC_BUCKET_LIB = 1,
  CLOC_BUCKET_PROJECTS = 2,
  CLOC_BUCKET_TESTS = 3,
  CLOC_BUCKET_OTHER = 4
};

static int cloc_bucket_from_path(const char *path) {
  const char *p = path ? path : "";
  while (p[0] == '.' && p[1] == '/')
    p += 2;

  if (strncmp(p, "etc/labs/", 13) == 0 || strstr(p, "/etc/labs/"))
    return CLOC_BUCKET_PROJECTS;
  if (strncmp(p, "src/", 4) == 0 || strstr(p, "/src/"))
    return CLOC_BUCKET_SRC;
  if (strncmp(p, "core/", 5) == 0 || strstr(p, "/core/"))
    return CLOC_BUCKET_LIB;
  if (strncmp(p, "etc/labs/tests/", 15) == 0 || strstr(p, "/etc/labs/tests/"))
    return CLOC_BUCKET_TESTS;
  return CLOC_BUCKET_OTHER;
}

static int cloc_line_has_code(const char *source, size_t start, size_t stop,
                              int *in_block) {
  size_t i = start;
  int block = in_block && *in_block;
  while (i < stop) {
    unsigned char byte = (unsigned char)source[i];
    if (byte == ' ' || byte == '\t' || byte == '\r') {
      i++;
      continue;
    }
    if (block) {
      int closed = 0;
      while (i + 1 < stop) {
        if (source[i] == '*' && source[i + 1] == '/') {
          block = 0;
          i += 2;
          closed = 1;
          break;
        }
        i++;
      }
      if (!closed) {
        if (in_block)
          *in_block = block;
        return 0;
      }
      continue;
    }
    if (byte == ';' ||
        (i + 1 < stop && source[i] == '/' && source[i + 1] == '/')) {
      if (in_block)
        *in_block = block;
      return 0;
    }
    if (i + 1 < stop && source[i] == '/' && source[i + 1] == '*') {
      block = 1;
      i += 2;
      continue;
    }
    if (in_block)
      *in_block = block;
    return 1;
  }
  if (in_block)
    *in_block = block;
  return 0;
}

static int cloc_count_source(const char *source, size_t length) {
  if (!source)
    return 0;
  int loc = 0;
  int in_block = 0;
  size_t start = 0;
  for (size_t i = 0; i <= length; ++i) {
    if (i == length || source[i] == '\n') {
      if (cloc_line_has_code(source, start, i, &in_block))
        loc++;
      start = i + 1;
    }
  }
  return loc;
}

static int *cloc_batch(const StrVec *files) {
  FILE *batch = ny_read_begin();
  if (!batch)
    return NULL;
  int ok = 1;
  for (size_t i = 0; ok && i < files->len; ++i) {
    size_t n = 0;
    char *source = ny_read_file_raw(files->items[i], &n);
    ok = source && n == strlen(source) && ny_read_field(batch, source);
    free(source);
  }
  int *counts = ok ? ny_read_numbers(batch, "cloc", files->len) : NULL;
  fclose(batch);
  return counts;
}

static int cloc_count_file(const char *path) {
  size_t length = 0;
  char *source = ny_read_file_raw(path, &length);
  if (!source)
    return 0;
  int loc = cloc_count_source(source, length);
  free(source);
  return loc;
}

static int cmp_cloc_row_desc(const void *a, const void *b) {
  const ClocRow *ra = (const ClocRow *)a;
  const ClocRow *rb = (const ClocRow *)b;
  if (ra->loc != rb->loc)
    return (rb->loc - ra->loc);
  return strcmp(ra->path ? ra->path : "", rb->path ? rb->path : "");
}

static int cloc_row_churn(const ClocRow *r) {
  if (!r)
    return 0;
  return r->add + r->del;
}

static int cloc_row_abs_net(const ClocRow *r) {
  if (!r)
    return 0;
  int net = r->add - r->del;
  return net < 0 ? -net : net;
}

static int cmp_cloc_row_churn_desc(const void *a, const void *b) {
  const ClocRow *ra = (const ClocRow *)a;
  const ClocRow *rb = (const ClocRow *)b;
  int ca = cloc_row_churn(ra);
  int cb = cloc_row_churn(rb);
  if ((ca > 0) != (cb > 0))
    return cb - ca;
  if (ca != cb)
    return cb - ca;
  int na = cloc_row_abs_net(ra);
  int nb = cloc_row_abs_net(rb);
  if (na != nb)
    return nb - na;
  if (ra->loc != rb->loc)
    return rb->loc - ra->loc;
  return strcmp(ra->path ? ra->path : "", rb->path ? rb->path : "");
}

static void cloc_fmt_int(int value, char *out, size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  long long x = (long long)value;
  int neg = 0;
  if (x < 0) {
    neg = 1;
    x = -x;
  }

  char rev[64];
  int r = 0;
  int group = 0;
  do {
    if (group == 3) {
      rev[r++] = ',';
      group = 0;
    }
    rev[r++] = (char)('0' + (x % 10));
    x /= 10;
    group++;
  } while (x > 0 && r < (int)sizeof(rev) - 2);

  if (neg && r < (int)sizeof(rev) - 1)
    rev[r++] = '-';

  int w = 0;
  while (r > 0 && w + 1 < (int)out_sz)
    out[w++] = rev[--r];
  out[w] = '\0';
}

static void cloc_fmt_prefix_char(char prefix, int value, char *out,
                                 size_t out_sz) {
  char n[32];
  cloc_fmt_int(value < 0 ? -value : value, n, sizeof(n));
  if (!out || out_sz == 0)
    return;
  out[0] = prefix;
  if (out_sz == 1)
    return;
  size_t nn = strlen(n);
  size_t copy_n = nn;
  if (copy_n > out_sz - 2)
    copy_n = out_sz - 2;
  memmove(out + 1, n, copy_n);
  out[1 + copy_n] = '\0';
}

static void cloc_fmt_delta(int value, char *out, size_t out_sz) {
  cloc_fmt_prefix_char(value >= 0 ? '+' : '-', value, out, out_sz);
}

static void cloc_fmt_prefixed_abs(char prefix, int value, char *out,
                                  size_t out_sz) {
  cloc_fmt_prefix_char(prefix, value, out, out_sz);
}

static void cloc_compact_path(const char *path, char *out, size_t out_sz,
                              size_t visual_max) {
  if (!out || out_sz == 0)
    return;
  const char *p = path ? path : "";
  size_t n = strlen(p);
  if (visual_max < 12 || n <= visual_max) {
    snprintf(out, out_sz, "%s", p);
    return;
  }
  size_t tail = visual_max / 2;
  size_t head = visual_max - tail - 3;
  if (head < 4)
    head = 4;
  if (head + tail + 3 > n) {
    snprintf(out, out_sz, "%s", p);
    return;
  }
  snprintf(out, out_sz, "%.*s...%s", (int)head, p, p + (n - tail));
}

static const char *cloc_delta_color(int value) {
  if (value > 0)
    return NYT_GREEN;
  if (value < 0)
    return NYT_RED;
  return NYT_GRAY;
}

static void cloc_norm_path(char *out, size_t out_sz, const char *path,
                           const char *root) {
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  const char *p = path ? path : "";
  while (p[0] == '.' && p[1] == '/')
    p += 2;
  if ((p[0] == 'a' || p[0] == 'b') && p[1] == '/')
    p += 2;
  if (root && *root) {
    size_t rn = strlen(root);
    if (strncmp(p, root, rn) == 0 && (p[rn] == '/' || p[rn] == '\0')) {
      p += rn;
      while (*p == '/')
        p++;
    }
  }
  snprintf(out, out_sz, "%s", p);
}

static int cloc_path_eq(const char *a, const char *b, const char *root) {
  char na[PATH_MAX];
  char nb[PATH_MAX];
  cloc_norm_path(na, sizeof(na), a, root);
  cloc_norm_path(nb, sizeof(nb), b, root);
  return strcmp(na, nb) == 0;
}

static int cloc_find_row_index(const ClocRow *rows, size_t row_count,
                               const char *path, const char *root) {
  if (!rows || row_count == 0 || !path || !*path)
    return -1;
  for (size_t i = 0; i < row_count; i++) {
    if (cloc_path_eq(rows[i].path, path, root))
      return (int)i;
  }
  return -1;
}

static void cloc_attach_git_diff(const char *repo_root, ClocStats *stats,
                                 ClocRow *rows, size_t row_count) {
  if (!repo_root || !*repo_root || !stats)
    return;
  const char *argv[] = {
      "git",          "-C",        repo_root, "diff", "--numstat",
      "--no-renames", "HEAD",      "--",      "src",  "core",
      "etc/labs", "etc/labs/tests", NULL};
  char *out = NULL;
  if (ny_process_capture(argv, &out, false) != 0 || !out) {
    free(out);
    return;
  }

  char *line = out;
  while (line && *line) {
    char *next = strchr(line, '\n');
    if (next)
      *next++ = '\0';
    char *tab1 = strchr(line, '\t');
    char *tab2 = tab1 ? strchr(tab1 + 1, '\t') : NULL;
    if (tab1 && tab2) {
      *tab1 = '\0';
      *tab2 = '\0';
      const char *path = tab2 + 1;
      if (line[0] != '-' && tab1[1] != '-' && is_cloc_ext(path)) {
        int add = atoi(line);
        int del = atoi(tab1 + 1);
        int row = cloc_find_row_index(rows, row_count, path, repo_root);
        stats->diff_files++;
        stats->diff_add += add;
        stats->diff_del += del;
        if (row >= 0) {
          rows[row].add += add;
          rows[row].del += del;
        }
      }
    }
    line = next;
  }
  free(out);
}

static void print_cloc_json_file(FILE *out, const ClocStats *s,
                                 const ClocRow *rows, size_t row_count,
                                 int top_n, int full_rows) {
  int lim = top_n;
  if (lim < 1)
    lim = 1;
  if ((size_t)lim > row_count)
    lim = (int)row_count;

  fprintf(out, "{\n");
  fprintf(out, "  \"files\": %d,\n", s->files);
  fprintf(out, "  \"loc_total\": %d,\n", s->loc_total);
  fprintf(out,
          "  \"loc\": {\"src\": %d, \"core\": %d, \"projects\": %d, "
          "\"tests\": %d, \"other\": %d},\n",
          s->loc_src, s->loc_lib, s->loc_projects, s->loc_tests, s->loc_other);
  fprintf(out,
          "  \"diff\": {\"files\": %d, \"add\": %d, \"del\": %d, \"net\": %d},\n",
          s->diff_files, s->diff_add, s->diff_del,
          s->diff_add - s->diff_del);
  fprintf(out, "  \"ext\": {\n");
  fprintf(out, "    \"ny\": {\"files\": %d, \"loc\": %d},\n", s->ny_files,
          s->ny_loc);
  fprintf(out, "    \"nyt\": {\"files\": %d, \"loc\": %d},\n", s->nyt_files,
          s->nyt_loc);
  fprintf(out, "    \"c\": {\"files\": %d, \"loc\": %d},\n", s->c_files,
          s->c_loc);
  fprintf(out, "    \"h\": {\"files\": %d, \"loc\": %d}\n", s->h_files,
          s->h_loc);
  fprintf(out, "  },\n");
  fprintf(out, "  \"top\": [\n");
  for (int i = 0; i < lim; i++) {
    fprintf(out, "    {\"path\": ");
    json_str_file(out, rows[i].path ? rows[i].path : "");
    fprintf(out, ", \"loc\": %d, \"add\": %d, \"del\": %d, \"net\": %d}%s\n",
            rows[i].loc, rows[i].add, rows[i].del,
            rows[i].add - rows[i].del, (i + 1 == lim) ? "" : ",");
  }
  fprintf(out, "  ]");

  if (full_rows) {
    fprintf(out, ",\n  \"rows\": [\n");
    for (size_t i = 0; i < row_count; i++) {
      fprintf(out, "    {\"path\": ");
      json_str_file(out, rows[i].path ? rows[i].path : "");
      fprintf(out,
              ", \"loc\": %d, \"add\": %d, \"del\": %d, \"net\": %d}%s\n",
              rows[i].loc, rows[i].add, rows[i].del,
              rows[i].add - rows[i].del,
              (i + 1 == row_count) ? "" : ",");
    }
    fprintf(out, "  ]\n");
  } else {
    fprintf(out, "\n");
  }
  fprintf(out, "}\n");
}

static void print_cloc_json(const ClocStats *s, const ClocRow *rows,
                            size_t row_count, int top_n, int full_rows) {
  print_cloc_json_file(stdout, s, rows, row_count, top_n, full_rows);
}
static int run_cloc_mode(const FmtOpts *o) {
  static const char *default_roots[] = {"src", "core", "etc/labs",
                                        "etc/labs/tests", NULL};
  StrVec files = {0};
  ClocStats stats = {0};

  if (o->paths.len == 0) {
    size_t root_count = 0;
    while (default_roots[root_count])
      root_count++;
    if (!fmt_collect_via_library(default_roots, root_count, "cloc", &files)) {
      nyt_err("ny-fmt", "source collection failed; cloc aborted");
      sv_free(&files);
      return 1;
    }
  } else {
    if (!fmt_collect_via_library((const char *const *)o->paths.items,
                                 o->paths.len, "cloc", &files)) {
      nyt_err("ny-fmt", "source collection failed; cloc aborted");
      sv_free(&files);
      return 1;
    }
  }

  sv_sort(&files);
  sv_dedup_sorted(&files);
  stats.files = (int)files.len;

  if (files.len == 0) {
    if (o->json) {
      printf("{\"files\": 0, \"loc_total\": 0, \"loc\": {\"src\": 0, \"lib\": "
             "0, \"projects\": 0, \"tests\": 0, "
             "\"other\": 0}, \"diff\": {\"files\": 0, \"add\": 0, \"del\": 0, "
             "\"net\": 0}, \"ext\": {\"ny\": "
             "{\"files\": 0, \"loc\": 0}, \"nyt\": {\"files\": 0, \"loc\": 0}, "
             "\"c\": {\"files\": 0, \"loc\": 0}, "
             "\"h\": {\"files\": 0, \"loc\": 0}}, \"top\": []}\n");
    } else {
      nyt_msg("CLOC", NYT_YELLOW, "no matching files");
    }
    sv_free(&files);
    return 0;
  }

  ClocRow *rows = (ClocRow *)calloc(files.len, sizeof(ClocRow));
  ClocRow *top = (ClocRow *)calloc(files.len, sizeof(ClocRow));
  if (!rows || !top) {
    free(rows);
    free(top);
    sv_free(&files);
    nyt_err("ny-fmt", "cloc: allocation failed");
    return 1;
  }

  int *counts = cloc_batch(&files);
  for (size_t i = 0; i < files.len; i++) {
    const char *path = files.items[i];
    int loc = counts ? counts[i] : cloc_count_file(path);
    rows[i].path = path;
    rows[i].loc = loc;
    top[i] = rows[i];
    stats.loc_total += loc;

    switch (cloc_bucket_from_path(path)) {
    case CLOC_BUCKET_SRC:
      stats.loc_src += loc;
      break;
    case CLOC_BUCKET_LIB:
      stats.loc_lib += loc;
      break;
    case CLOC_BUCKET_PROJECTS:
      stats.loc_projects += loc;
      break;
    case CLOC_BUCKET_TESTS:
      stats.loc_tests += loc;
      break;
    default:
      stats.loc_other += loc;
      break;
    }

    if (nyt_ends_with(path, ".ny")) {
      stats.ny_files++;
      stats.ny_loc += loc;
    } else if (nyt_ends_with(path, ".nyt")) {
      stats.nyt_files++;
      stats.nyt_loc += loc;
    } else if (nyt_ends_with(path, ".c")) {
      stats.c_files++;
      stats.c_loc += loc;
    } else if (nyt_ends_with(path, ".h")) {
      stats.h_files++;
      stats.h_loc += loc;
    }
  }
  free(counts);

  char repo_root[PATH_MAX];
  repo_root[0] = '\0';
  if (getcwd(repo_root, sizeof(repo_root)))
    cloc_attach_git_diff(repo_root, &stats, rows, files.len);
  for (size_t i = 0; i < files.len; i++)
    top[i] = rows[i];

  int (*compare)(const void *, const void *) =
      stats.diff_files > 0 ? cmp_cloc_row_churn_desc : cmp_cloc_row_desc;
  FILE *batch = files.len > 1 ? ny_read_begin() : NULL;
  int ordered = 0;
  if (batch) {
    int ok = 1;
    for (size_t i = 0; ok && i < files.len; ++i) {
      char churn[32], net[32], loc[32];
      snprintf(churn, sizeof(churn), "%d", cloc_row_churn(&top[i]));
      snprintf(net, sizeof(net), "%d", cloc_row_abs_net(&top[i]));
      snprintf(loc, sizeof(loc), "%d", top[i].loc);
      ok = ny_read_field(batch, churn) && ny_read_field(batch, net) &&
           ny_read_field(batch, loc) && ny_read_field(batch, top[i].path);
    }
    ordered = ok && ny_read_order(batch, "cloc-order", top, files.len,
                                  sizeof(*top), compare);
    fclose(batch);
  }
  if (!ordered) qsort(top, files.len, sizeof(*top), compare);
  int top_n = o->cloc_top > 0 ? o->cloc_top : 20;
  if ((size_t)top_n > files.len)
    top_n = (int)files.len;
  if (stats.diff_files > 0 && top_n > stats.diff_files)
    top_n = stats.diff_files;

  if (o->json) {
    FILE *reference = tmpfile();
    if (!reference) {
      print_cloc_json(&stats, top, files.len, top_n, o->cloc_full);
    } else {
      print_cloc_json_file(reference, &stats, top, files.len, top_n, o->cloc_full);
      char *out = NULL;
      FILE *batch = ny_read_begin();
      if (batch) {
        const int values[18] = {
            stats.files,       stats.loc_total,   stats.loc_src,
            stats.loc_lib,     stats.loc_projects, stats.loc_tests,
            stats.loc_other,   stats.ny_files,    stats.nyt_files,
            stats.c_files,     stats.h_files,     stats.ny_loc,
            stats.nyt_loc,     stats.c_loc,       stats.h_loc,
            stats.diff_files,  stats.diff_add,    stats.diff_del};
        int ok = 1;
        for (size_t i = 0; ok && i < sizeof(values) / sizeof(values[0]); ++i) {
          char dec[32];
          snprintf(dec, sizeof(dec), "%d", values[i]);
          ok = ny_read_field(batch, dec);
        }
        char count[32], limit_s[32], full_s[2];
        snprintf(count, sizeof(count), "%zu", files.len);
        snprintf(limit_s, sizeof(limit_s), "%d", top_n);
        snprintf(full_s, sizeof(full_s), "%d", o->cloc_full ? 1 : 0);
        ok = ok && ny_read_field(batch, count) && ny_read_field(batch, limit_s) &&
             ny_read_field(batch, full_s);
        for (size_t i = 0; ok && i < files.len; ++i) {
          char loc_s[32], add_s[32], del_s[32];
          snprintf(loc_s, sizeof(loc_s), "%d", top[i].loc);
          snprintf(add_s, sizeof(add_s), "%d", top[i].add);
          snprintf(del_s, sizeof(del_s), "%d", top[i].del);
          ok = ny_read_field(batch, top[i].path) && ny_read_field(batch, loc_s) &&
               ny_read_field(batch, add_s) && ny_read_field(batch, del_s);
        }
        if (ok)
          out = ny_read_verified(batch, "cloc-json", reference);
        fclose(batch);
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
    }
  } else {
    nyt_msg("CLOC", NYT_CYAN, "scanning %zu file(s)", files.len);
    nyt_heading("Nytrix CLOC");
    const char *rs = nyt_clr(NYT_RESET);
    const char *bold = nyt_clr(NYT_BOLD);
    const char *gray = nyt_clr(NYT_GRAY);
    const char *cyan = nyt_clr(NYT_CYAN);
    const char *mag = nyt_clr(NYT_MAGENTA);
    const char *green = nyt_clr(NYT_GREEN);
    const char *red = nyt_clr(NYT_RED);
    char files_s[32], loc_total_s[32], loc_src_s[32], loc_lib_s[32],
        loc_proj_s[32], loc_tests_s[32], loc_other_s[32];
    char diff_files_s[32], diff_add_s[32], diff_del_s[32], diff_net_s[32];
    char ny_files_s[32], ny_loc_s[32], nyt_files_s[32], nyt_loc_s[32],
        c_files_s[32], c_loc_s[32], h_files_s[32], h_loc_s[32];
    cloc_fmt_int(stats.files, files_s, sizeof(files_s));
    cloc_fmt_int(stats.loc_total, loc_total_s, sizeof(loc_total_s));
    cloc_fmt_int(stats.loc_src, loc_src_s, sizeof(loc_src_s));
    cloc_fmt_int(stats.loc_lib, loc_lib_s, sizeof(loc_lib_s));
    cloc_fmt_int(stats.loc_projects, loc_proj_s, sizeof(loc_proj_s));
    cloc_fmt_int(stats.loc_tests, loc_tests_s, sizeof(loc_tests_s));
    cloc_fmt_int(stats.loc_other, loc_other_s, sizeof(loc_other_s));
    cloc_fmt_int(stats.diff_files, diff_files_s, sizeof(diff_files_s));
    cloc_fmt_prefixed_abs('+', stats.diff_add, diff_add_s, sizeof(diff_add_s));
    cloc_fmt_prefixed_abs('-', stats.diff_del, diff_del_s, sizeof(diff_del_s));
    cloc_fmt_delta(stats.diff_add - stats.diff_del, diff_net_s,
                   sizeof(diff_net_s));
    cloc_fmt_int(stats.ny_files, ny_files_s, sizeof(ny_files_s));
    cloc_fmt_int(stats.ny_loc, ny_loc_s, sizeof(ny_loc_s));
    cloc_fmt_int(stats.nyt_files, nyt_files_s, sizeof(nyt_files_s));
    cloc_fmt_int(stats.nyt_loc, nyt_loc_s, sizeof(nyt_loc_s));
    cloc_fmt_int(stats.c_files, c_files_s, sizeof(c_files_s));
    cloc_fmt_int(stats.c_loc, c_loc_s, sizeof(c_loc_s));
    cloc_fmt_int(stats.h_files, h_files_s, sizeof(h_files_s));
    cloc_fmt_int(stats.h_loc, h_loc_s, sizeof(h_loc_s));
    printf("%sfiles%s  %s%s%s\n", gray, rs, bold, files_s, rs);
    printf("%sloc%s    %s%s%s  %s(src%s %s | core %s | proj %s | tests %s | "
           "other %s)%s\n",
           gray, rs, bold, loc_total_s, rs, gray, rs, loc_src_s, loc_lib_s,
           loc_proj_s, loc_tests_s, loc_other_s, rs);
    printf("%sdiff%s   %s%s%s %sfiles%s  %s%s%s  %s%s%s  net %s%s%s\n", gray,
           rs, bold, diff_files_s, rs, gray, rs, green, diff_add_s, rs, red,
           diff_del_s, rs,
           nyt_clr(cloc_delta_color(stats.diff_add - stats.diff_del)),
           diff_net_s, rs);
    printf("%sext%s    %sny%s %s/%s  %snyt%s %s/%s  %sc%s %s/%s  %sh%s %s/%s\n",
           gray, rs, cyan, rs, ny_files_s, ny_loc_s, cyan, rs, nyt_files_s,
           nyt_loc_s, cyan, rs, c_files_s, c_loc_s, cyan, rs, h_files_s,
           h_loc_s);
    fputc('\n', stdout);
    printf("%sTop %d %s%s\n", bold, top_n,
           stats.diff_files > 0 ? "changed files" : "by LOC", rs);
    printf(" %s#%s  %s%9s%s %s%9s%s %s%9s%s %s%9s%s  %sPATH%s\n", gray, rs,
           cyan, "LOC", rs, green, "+ADD", rs, red, "-DEL", rs, mag, "NET", rs,
           gray, rs);
    for (int i = 0; i < top_n; i++) {
      char loc_s[32], add_s[32], del_s[32], net_s[32], path_s[PATH_MAX];
      cloc_fmt_int(top[i].loc, loc_s, sizeof(loc_s));
      cloc_fmt_prefixed_abs('+', top[i].add, add_s, sizeof(add_s));
      cloc_fmt_prefixed_abs('-', top[i].del, del_s, sizeof(del_s));
      cloc_fmt_delta(top[i].add - top[i].del, net_s, sizeof(net_s));
      cloc_compact_path(top[i].path, path_s, sizeof(path_s), 72);
      printf("%s%2d%s  %s%9s%s %s%9s%s %s%9s%s %s%9s%s  %s%s%s\n", gray, i + 1,
             rs, cyan, loc_s, rs, green, add_s, rs, red, del_s, rs,
             nyt_clr(cloc_delta_color(top[i].add - top[i].del)), net_s, rs,
             bold, path_s, rs);
    }
    if (o->cloc_full) {
      fputc('\n', stdout);
      printf("%sAll files%s:\n", bold, rs);
      printf("%s%9s%s %s%9s%s %s%9s%s %s%9s%s  %sPATH%s\n", cyan, "LOC", rs,
             green, "+ADD", rs, red, "-DEL", rs, mag, "NET", rs, gray, rs);
      for (size_t i = 0; i < files.len; i++) {
        char loc_s[32], add_s[32], del_s[32], net_s[32], path_s[PATH_MAX];
        cloc_fmt_int(rows[i].loc, loc_s, sizeof(loc_s));
        cloc_fmt_prefixed_abs('+', rows[i].add, add_s, sizeof(add_s));
        cloc_fmt_prefixed_abs('-', rows[i].del, del_s, sizeof(del_s));
        cloc_fmt_delta(rows[i].add - rows[i].del, net_s, sizeof(net_s));
        cloc_compact_path(rows[i].path, path_s, sizeof(path_s), 96);
        printf("%s%9s%s %s%9s%s %s%9s%s %s%9s%s  %s\n", cyan, loc_s, rs, green,
               add_s, rs, red, del_s, rs,
               nyt_clr(cloc_delta_color(rows[i].add - rows[i].del)), net_s, rs,
               path_s);
      }
    }
    fputc('\n', stdout);
  }

  free(rows);
  free(top);
  sv_free(&files);
  return 0;
}
