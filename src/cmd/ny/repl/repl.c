/*
 * REPL main: read-eval-print loop orchestration, command dispatch
 * (:help, :quit, :load), and the interactive compiler bridge.
 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "base/common.h"
#include "base/elevate.h"
#include "base/loader.h"
#include "base/options.h"
#include "base/subprocess.h"
#include "base/util.h"
#include "cmd/ny/repl/priv.h"
#include "cmd/ny/repl/types.h"
#include "code/backend/core/cache/cache.h"
#include "code/backend/lower/native.h"
#include "code/backend/mach/emit/llvm/bridge.h"
#include "code/backend/runtime/runtime.h"
#include "code/backend/runtime/shared.h"
#include "code/lang/ny/gen/context.h"
#include "code/lang/ny/gen/internal.h"
#include "code/lang/ny/gen/llvm/jit.h"
#include "code/lang/ny/parser/json.h"
#include "code/lang/ny/pipeline/native.h"
#include "code/lang/ny/semantics/pipeline.h"
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <llvm-c/Analysis.h>
#include <llvm-c/Core.h>
#include <llvm-c/ExecutionEngine.h>
#include <llvm-c/Support.h>
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#ifndef _WIN32
#include <sys/wait.h>
#endif

#ifdef _WIN32
#include <windows.h>
#else
extern char **environ;
#endif

#include "cmd/ny/repl/read.h"

#ifndef _WIN32
#include <setjmp.h>
typedef struct {
  int64_t fn;
  int64_t env;
} _rpd;
typedef struct {
  _rpd *data;
  size_t len;
  size_t cap;
} _rpdv;
extern __thread _rpdv g_defer_stack;
#endif
typedef struct {
  jmp_buf *env;
  size_t defer_base;
} _rpe;
typedef struct {
  _rpe *data;
  size_t len;
  size_t cap;
} _rpev;
extern __thread _rpev g_panic_env_stack;

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

const doc_list_t *g_repl_docs = NULL;
static VEC(char *) g_repl_loading_modules = {0};
static VEC(char *) g_repl_persistent_sources = {0};
typedef struct {
  program_t *prog;
  arena_t *arena;
} repl_import_program_t;
static VEC(repl_import_program_t) g_repl_import_programs = {0};

static std_mode_t g_repl_std_override = STD_MODE_DEFAULT;
static int g_repl_has_std_override = 0;

static int g_repl_plain = 0;
static int g_repl_max_errors = -1;
static int g_repl_exit_hook_registered = 0;

static LLVMContextRef g_repl_ctx = NULL;
static LLVMExecutionEngineRef g_repl_ee = NULL;
static const ny_options *g_repl_options = NULL;

static bool repl_native_only(void) {
  return g_repl_options && g_repl_options->native_only;
}
static codegen_t g_repl_cg = {0};
static int g_eval_count = 0;
static LLVMBuilderRef g_repl_builder = NULL;
static char *g_std_src_cached_persistent = NULL;
static char *g_repl_last_expand_source = NULL;
static char *g_repl_last_expand_name = NULL;
/*
 * Last snippet the user actually ran, and the file it came from when
 * :load/:run.
 */
static char *g_repl_last_run_source = NULL;
static char *g_repl_last_run_path = NULL;
static int g_repl_timing = 0;
static int g_repl_phase_trace = 0;
static int g_repl_exec_trace_enabled = 0;
static int g_repl_exec_trace_values = 0;
static int g_repl_exec_trace_verbose = 0;
static int g_repl_exec_trace_calls = 0;
static int g_repl_exec_trace_compile = 0;
static int g_repl_exec_trace_json = 0;
static int g_repl_exec_trace_ir = 0;
static char *g_repl_exec_trace_filter = NULL;
static int g_repl_opt_level = 1;
static int g_repl_core_root_lazy = 0;
volatile sig_atomic_t g_repl_sigint = 0;
extern int g_trace_requested;
extern int g_trace_suspended;

static bool repl_fast_batch_exit_enabled(int batch_mode) {
  if (!batch_mode)
    return false;
  if (isatty(STDIN_FILENO))
    return false;
  return ny_env_enabled("NYTRIX_TEST_MODE") ||
         ny_env_enabled("NYTRIX_REPL_FAST_EXIT");
}

#ifndef _WIN32
static volatile sig_atomic_t g_repl_eval_active = 0;
#endif

static void repl_on_sigint(int sig) {
  (void)sig;
  g_repl_sigint = 1;
}

static void repl_ensure_module(const char *name, std_mode_t std_mode,
                               doc_list_t *docs);
static void repl_init_engine(std_mode_t mode, doc_list_t *docs);
static void repl_shutdown_engine(void);
static int repl_eval_snippet(const char *full_input, int is_stmt, char *an,
                             std_mode_t std_mode, int tty_in, doc_list_t *docs,
                             int from_init, int retain_import_program);
static int repl_print_namespace_help(doc_list_t *docs, const char *query);

static void repl_free_persistent_sources(void) {
  for (size_t i = 0; i < g_repl_persistent_sources.len; ++i)
    free(g_repl_persistent_sources.data[i]);
  vec_free(&g_repl_persistent_sources);
}

static void repl_free_import_programs(void) {
  for (size_t i = 0; i < g_repl_import_programs.len; ++i) {
    repl_import_program_t *entry = &g_repl_import_programs.data[i];
    if (!entry->prog)
      continue;
    program_free(entry->prog, entry->arena);
    free(entry->prog);
  }
  vec_free(&g_repl_import_programs);
}

static bool repl_program_has_module(const program_t *prog, const char *name) {
  if (!prog || !name)
    return false;
  for (size_t i = 0; i < prog->body.len; ++i) {
    const stmt_t *stmt = prog->body.data[i];
    if (stmt && stmt->kind == NY_S_MODULE && stmt->as.module.name &&
        strcmp(stmt->as.module.name, name) == 0)
      return true;
  }
  return false;
}

static bool repl_imported_program_has_module(const char *name) {
  if (!name)
    return false;
  for (size_t i = 0; i < g_repl_import_programs.len; ++i) {
    if (repl_program_has_module(g_repl_import_programs.data[i].prog, name))
      return true;
  }
  return false;
}

static program_t repl_program_with_import_modules(program_t *source) {
  program_t combined = *source;
  combined.body.data = NULL;
  combined.body.len = 0;
  combined.body.cap = 0;
  const program_t *base = g_repl_cg.prog;
  if (base) {
    for (size_t j = 0; j < base->body.len; ++j) {
      stmt_t *stmt = base->body.data[j];
      if (!stmt || stmt->kind != NY_S_MODULE ||
          repl_program_has_module(&combined, stmt->as.module.name))
        continue;
      vec_push(&combined.body, stmt);
    }
  }
  for (size_t i = 0; i < g_repl_import_programs.len; ++i) {
    const program_t *imported = g_repl_import_programs.data[i].prog;
    if (!imported)
      continue;
    for (size_t j = 0; j < imported->body.len; ++j) {
      stmt_t *stmt = imported->body.data[j];
      if (!stmt || stmt->kind != NY_S_MODULE ||
          repl_program_has_module(&combined, stmt->as.module.name))
        continue;
      vec_push(&combined.body, stmt);
    }
  }
  for (size_t i = 0; i < source->body.len; ++i)
    vec_push(&combined.body, source->body.data[i]);
  return combined;
}

static void repl_debug_stage(const char *stage) {
  if (!getenv("NYTRIX_REPL_DEBUG_STAGE"))
    return;
  fprintf(stderr, "[repl-stage] %s\n", stage ? stage : "?");
  fflush(stderr);
}

static void repl_debug_ir(LLVMModuleRef mod) {
  if (!mod || !getenv("NYTRIX_REPL_DEBUG_IR"))
    return;
  char *ir = LLVMPrintModuleToString(mod);
  if (!ir)
    return;
  fprintf(stderr, "%s\n", ir);
  fflush(stderr);
  LLVMDisposeMessage(ir);
}

typedef struct {
  const char *name;
  const char *module;
} repl_lazy_std_hint_t;

static const repl_lazy_std_hint_t k_repl_lazy_std_hints[] = {
    {"abs", "core.math"},
    {"sin", "core.math"},
    {"cos", "core.math"},
    {"tan", "core.math"},
    {"asin", "core.math"},
    {"acos", "core.math"},
    {"atan", "core.math"},
    {"atan2", "core.math"},
    {"sqrt", "core.math"},
    {"pow", "core.math"},
    {"exp", "core.math"},
    {"log", "core.math"},
    {"log2", "core.math"},
    {"log10", "core.math"},
    {"floor", "core.math"},
    {"ceil", "core.math"},
    {"round", "core.math"},
    {"fmod", "core.math"},
    {"min", "core.math"},
    {"max", "core.math"},
    {"clamp", "core.math"},
    {"clamp01", "core.math"},
    {"lerp", "core.math"},
    {"gcd", "core.math"},
    {"lcm", "core.math"},
    {"factorial", "core.math"},
    {"is_prime", "core.math.nt"},
    {"next_prime", "core.math.nt"},
    {"prev_prime", "core.math.nt"},
    {"range", "core"},
    {"assert", "core"},
    {"assert_eq", "core"},
    {"find", "core.str"},
    {"to_str", "core"},
    {NULL, NULL}};

static void repl_enable_lazy_core_root(std_mode_t std_mode, doc_list_t *docs) {
  (void)std_mode;
  (void)docs;
  g_repl_core_root_lazy = 1;
}

static void repl_normalize_doc_query(const char *raw, char *out,
                                     size_t out_cap) {
  if (!out || out_cap == 0)
    return;
  out[0] = '\0';
  if (!raw || !*raw)
    return;
  snprintf(out, out_cap, "%s", raw);
  size_t len = strlen(out);
  while (len > 0 && isspace((unsigned char)out[len - 1]))
    out[--len] = '\0';
  while (len > 0 && (out[len - 1] == ';' || out[len - 1] == ','))
    out[--len] = '\0';
  if (len >= 2 && out[len - 1] == ')' && out[len - 2] == '(') {
    out[len - 2] = '\0';
    len -= 2;
  }
  while (len > 0 && isspace((unsigned char)out[len - 1]))
    out[--len] = '\0';
}

static void repl_set_last_expand_source(const char *source, const char *name) {
  free(g_repl_last_expand_source);
  g_repl_last_expand_source = source ? ny_strdup(source) : NULL;
  free(g_repl_last_expand_name);
  g_repl_last_expand_name = name ? ny_strdup(name) : NULL;
}

static void repl_print_pretty_json(const char *json, const char *title) {
  if (title && *title)
    printf("%s%s%s\n", clr(NY_CLR_BOLD NY_CLR_CYAN), title, clr(NY_CLR_RESET));
  if (!json || !*json) {
    printf("  %s(empty)%s\n", clr(NY_CLR_GRAY), clr(NY_CLR_RESET));
    return;
  }
  int indent = 0;
  int in_str = 0;
  int escape = 0;
  int need_indent = 1;
  printf("  ");
  for (const unsigned char *p = (const unsigned char *)json; *p; ++p) {
    unsigned char ch = *p;
    if (in_str) {
      putchar((int)ch);
      if (escape)
        escape = 0;
      else if (ch == '\\')
        escape = 1;
      else if (ch == '"')
        in_str = 0;
      continue;
    }
    switch (ch) {
    case '"':
      if (need_indent) {
        for (int i = 0; i < indent; ++i)
          printf("  ");
        need_indent = 0;
      }
      in_str = 1;
      putchar('"');
      break;
    case '{':
    case '[':
      if (need_indent) {
        for (int i = 0; i < indent; ++i)
          printf("  ");
        need_indent = 0;
      }
      putchar((int)ch);
      putchar('\n');
      indent++;
      need_indent = 1;
      break;
    case '}':
    case ']':
      putchar('\n');
      indent--;
      if (indent < 0)
        indent = 0;
      for (int i = 0; i < indent; ++i)
        printf("  ");
      putchar((int)ch);
      need_indent = 0;
      break;
    case ',':
      putchar(',');
      putchar('\n');
      need_indent = 1;
      break;
    case ':':
      printf(": ");
      break;
    default:
      if (!isspace(ch)) {
        if (need_indent) {
          for (int i = 0; i < indent; ++i)
            printf("  ");
          need_indent = 0;
        }
        putchar((int)ch);
      }
      break;
    }
  }
  putchar('\n');
}

static void repl_print_llvm_ir(const char *module_ir, const char *fn_name) {
  if (!module_ir || !*module_ir || !fn_name || !*fn_name)
    return;
  char needle[128];
  snprintf(needle, sizeof(needle), "@%s(", fn_name);
  const char *section = NULL;
  const char *line = module_ir;
  while (*line) {
    const char *next = strchr(line, '\n');
    size_t len = next ? (size_t)(next - line) : strlen(line);
    if (len >= 7 && ny_memmem(line, len, "define ", 7) &&
        ny_memmem(line, len, needle, strlen(needle))) {
      section = line;
      break;
    }
    if (!next)
      break;
    line = next + 1;
  }
  printf("%sllvm-ir%s\n", clr(NY_CLR_BOLD NY_CLR_CYAN), clr(NY_CLR_RESET));
  if (!section) {
    printf("  %s(no eval function body found for %s)%s\n\n", clr(NY_CLR_GRAY),
           fn_name, clr(NY_CLR_RESET));
    return;
  }
  line = section;
  int line_count = 0;
  while (*line) {
    const char *next = strchr(line, '\n');
    size_t len = next ? (size_t)(next - line) : strlen(line);
    printf("  %.*s\n", (int)len, line);
    line_count++;
    if (len == 1 && line[0] == '}')
      break;
    if (!next)
      break;
    line = next + 1;
    if (line_count >= 160) {
      printf("  %s... truncated ...%s\n", clr(NY_CLR_GRAY), clr(NY_CLR_RESET));
      break;
    }
  }
  putchar('\n');
}

static int repl_expand_source(const char *source, const char *source_name,
                              const char *filter, int meta_trace,
                              int include_json, int include_ir) {
  if (!source || !*source) {
    printf("No source available to expand.\n");
    return 1;
  }
  parser_t parser;
  parser_init(&parser, source, source_name ? source_name : "<repl_expand>");
  program_t prog = parse_program(&parser);
  if (parser.had_error) {
    repl_print_error_snippet(source, parser.cur.line, parser.cur.col);
    program_free(&prog, parser.arena);
    return 1;
  }

  bool single_expr = prog.body.len == 1 && prog.body.data[0] &&
                     prog.body.data[0]->kind == NY_S_EXPR;
  printf("%sExpand%s %s\n", clr(NY_CLR_BOLD NY_CLR_CYAN), clr(NY_CLR_RESET),
         source_name ? source_name : "<repl>");
  printf(
      "%s----------------------------------------------------------------%s\n",
      clr(NY_CLR_GRAY), clr(NY_CLR_RESET));
  printf("%smode%s    %s\n", clr(NY_CLR_GRAY), clr(NY_CLR_RESET),
         include_json
             ? (meta_trace ? "graph + trace + ast-json" : "graph + ast-json")
             : (meta_trace ? "graph + trace" : "graph"));
  printf("%ssource%s  %s\n", clr(NY_CLR_GRAY), clr(NY_CLR_RESET),
         source_name ? source_name : "<repl>");
  if (filter && *filter)
    printf("%sfilter%s  %s\n", clr(NY_CLR_GRAY), clr(NY_CLR_RESET), filter);
  if (include_ir)
    printf("%sir%s      on\n", clr(NY_CLR_GRAY), clr(NY_CLR_RESET));
  printf("\n");

  if (single_expr) {
    char *expr_json = ny_expr_to_json(prog.body.data[0]->as.expr.expr);
    repl_print_pretty_json(expr_json, "expr-ast");
    printf("\n");
    if (expr_json)
      rt_free((int64_t)(uintptr_t)expr_json);
  } else {
    char *ast_json = ny_ast_to_json_filtered(
        &prog, source_name ? source_name : "<repl_expand>");
    repl_print_pretty_json(ast_json, "ast");
    printf("\n");
    if (ast_json)
      rt_free((int64_t)(uintptr_t)ast_json);
  }

  char *report = ny_ast_expand_report(
      &prog, source_name ? source_name : "<repl_expand>",
      filter && *filter ? filter : NULL, NULL, meta_trace, include_json);
  if (report && *report) {
    const char *body = report;
    const char *first_nl = strchr(report, '\n');
    if (first_nl) {
      body = first_nl + 1;
      const char *second_nl = strchr(body, '\n');
      if (second_nl &&
          strncmp(body, "--------------------------------", 32) == 0)
        body = second_nl + 1;
    }
    printf("%s", body);
    size_t report_len = strlen(body);
    if (report_len == 0 || body[report_len - 1] != '\n')
      printf("\n");
    rt_free((int64_t)(uintptr_t)report);
  }

  program_free(&prog, parser.arena);
  return 0;
}

static void repl_setenv_force(const char *key, const char *value) {
  if (!key || !*key)
    return;
#ifdef _WIN32
  _putenv_s(key, value ? value : "");
#else
  if (value)
    ny_setenv(key, value, 1);
  else
    ny_unsetenv(key);
#endif
}

static void repl_unsetenv_force(const char *key) {
  if (!key || !*key)
    return;
#ifdef _WIN32
  _putenv_s(key, "");
#else
  ny_unsetenv(key);
#endif
}

static char *repl_dup_env_value(const char *key) {
  const char *value = getenv(key);
  return value ? ny_strdup(value) : NULL;
}

static void repl_set_exec_trace_filter(const char *filter) {
  free(g_repl_exec_trace_filter);
  g_repl_exec_trace_filter = (filter && *filter) ? ny_strdup(filter) : NULL;
}

static void repl_apply_exec_trace_env(void) {
  if (g_repl_exec_trace_enabled) {
    repl_setenv_force("NYTRIX_TRACE", "1");
    repl_setenv_force("NYTRIX_TRACE_CALLS",
                      g_repl_exec_trace_calls ? "1" : "0");
    if (g_repl_exec_trace_values)
      repl_setenv_force("NYTRIX_TRACE_VALUES", "1");
    else
      repl_unsetenv_force("NYTRIX_TRACE_VALUES");
    if (g_repl_exec_trace_verbose)
      repl_setenv_force("NYTRIX_TRACE_VERBOSE", "1");
    else
      repl_unsetenv_force("NYTRIX_TRACE_VERBOSE");
    if (g_repl_exec_trace_filter && *g_repl_exec_trace_filter)
      repl_setenv_force("NYTRIX_TRACE_FILTER", g_repl_exec_trace_filter);
    else
      repl_unsetenv_force("NYTRIX_TRACE_FILTER");
    g_trace_requested = 1;
  } else {
    repl_unsetenv_force("NYTRIX_TRACE");
    repl_unsetenv_force("NYTRIX_TRACE_CALLS");
    repl_unsetenv_force("NYTRIX_TRACE_VALUES");
    repl_unsetenv_force("NYTRIX_TRACE_VERBOSE");
    repl_unsetenv_force("NYTRIX_TRACE_FILTER");
    g_trace_requested = 0;
  }
  rt_trace_refresh_env();
}

static void repl_print_trace_status(void) {
  if (!g_repl_exec_trace_enabled) {
    if (g_repl_exec_trace_compile)
      printf("Trace: compiler-only");
    else
      printf("Trace: off");
  } else {
    const char *mode = g_repl_exec_trace_compile
                           ? (g_repl_exec_trace_json ? "full" : "compiler")
                       : g_repl_exec_trace_verbose ? "verbose"
                       : g_repl_exec_trace_values  ? "values"
                                                   : "calls";
    printf("Trace: on");
    printf("  mode=%s", mode);
    if (g_repl_exec_trace_filter && *g_repl_exec_trace_filter)
      printf("  filter=%s", g_repl_exec_trace_filter);
  }
  if (g_repl_exec_trace_ir)
    printf("  ir=on");
  if (g_repl_exec_trace_compile && !g_repl_exec_trace_enabled &&
      g_repl_exec_trace_filter && *g_repl_exec_trace_filter)
    printf("  filter=%s", g_repl_exec_trace_filter);
  printf("  phase=%s\n", g_repl_phase_trace ? "on" : "off");
}

static int repl_rebuild_engine_from_persistent(std_mode_t std_mode,
                                               doc_list_t *docs) {
  char *saved = (g_repl_user_source && *g_repl_user_source)
                    ? ny_strdup(g_repl_user_source)
                    : NULL;
  g_repl_core_root_lazy = 0;
  repl_shutdown_engine();
  repl_init_engine(std_mode, docs);
  if (saved && *saved) {
    int status = repl_eval_snippet(saved, 1, NULL, std_mode, 0, docs, 1, 0);
    free(saved);
    return status;
  }
  free(saved);
  return 0;
}

static void repl_copy_str_list(ny_str_list *dst, const ny_str_list *src) {
  if (!dst || !src)
    return;
  memset(dst, 0, sizeof(*dst));
  for (size_t i = 0; i < src->len; i++)
    vec_push(dst, src->data[i] ? ny_strdup(src->data[i]) : NULL);
}

static fun_sig repl_owned_fun_sig_copy(const fun_sig *src) {
  fun_sig dst = *src;
  dst.name = src->name ? ny_strdup(src->name) : NULL;
  dst.module_name = src->module_name ? ny_strdup(src->module_name) : NULL;
  dst.source_file = src->source_file ? ny_strdup(src->source_file) : NULL;
  dst.link_name = src->link_name ? ny_strdup(src->link_name) : NULL;
  dst.llvm_name = src->llvm_name ? ny_strdup(src->llvm_name) : NULL;
  dst.return_type = src->return_type ? ny_strdup(src->return_type) : NULL;
  dst.abi_return_type =
      src->abi_return_type ? ny_strdup(src->abi_return_type) : NULL;
  dst.inferred_return_type =
      src->inferred_return_type ? ny_strdup(src->inferred_return_type) : NULL;
  repl_copy_str_list(&dst.param_types, &src->param_types);
  memset(&dst.native_byval_param_layouts, 0,
         sizeof(dst.native_byval_param_layouts));
  for (size_t i = 0; i < src->native_byval_param_layouts.len; ++i) {
    const char *layout = src->native_byval_param_layouts.data[i];
    vec_push(&dst.native_byval_param_layouts,
             layout ? ny_strdup(layout) : NULL);
  }
  dst.returns_borrow =
      src->returns_borrow ? ny_strdup(src->returns_borrow) : NULL;
  repl_copy_str_list(&dst.borrows, &src->borrows);
  repl_copy_str_list(&dst.consumes, &src->consumes);
  repl_copy_str_list(&dst.mutates, &src->mutates);
  repl_copy_str_list(&dst.releases, &src->releases);
  repl_copy_str_list(&dst.forgets, &src->forgets);
  memset(&dst.allowances, 0, sizeof(dst.allowances));
  for (size_t i = 0; i < src->allowances.len; ++i) {
    ny_allowance_t allowance = src->allowances.data[i];
    allowance.name = allowance.name ? ny_strdup(allowance.name) : NULL;
    vec_push(&dst.allowances, allowance);
  }
  dst.stmt_t = NULL;
  dst.owned = true;
  return dst;
}

static layout_def_t *repl_owned_layout_copy(const layout_def_t *src) {
  if (!src)
    return NULL;
  layout_def_t *dst = malloc(sizeof(*dst));
  if (!dst)
    return NULL;
  *dst = *src;
  dst->name = src->name ? ny_strdup(src->name) : NULL;
  memset(&dst->fields, 0, sizeof(dst->fields));
  for (size_t i = 0; i < src->fields.len; i++) {
    layout_field_info_t field = src->fields.data[i];
    field.name = field.name ? ny_strdup(field.name) : NULL;
    field.type_name = field.type_name ? ny_strdup(field.type_name) : NULL;
    vec_push(&dst->fields, field);
  }
  dst->stmt = NULL;
  dst->heap_allocated = true;
  return dst;
}

static void repl_rebind_persistent_symbols(codegen_t *cg) {
  if (!cg || !cg->module)
    return;
  for (size_t i = 0; i < cg->fun_sigs.len; i++) {
    fun_sig *sig = &cg->fun_sigs.data[i];
    if (!sig->type || !sig->name || !*sig->name)
      continue;
    const char *link_name =
        (sig->link_name && *sig->link_name) ? sig->link_name : sig->name;
    LLVMValueRef fn = LLVMGetNamedFunction(cg->module, link_name);
    if (!fn)
      fn = LLVMAddFunction(cg->module, link_name, sig->type);
    sig->value = fn;
  }
  for (size_t i = 0; i < cg->global_vars.len; i++) {
    binding *b = &cg->global_vars.data[i];
    if (!b->name || !*b->name)
      continue;
    LLVMTypeRef ty = cg->type_i64;
    if (b->is_f64_slot)
      ty = cg->type_f64;
    else if (b->is_f32_slot)
      ty = cg->type_f32;
    LLVMValueRef gv = LLVMGetNamedGlobal(cg->module, b->name);
    if (!gv) {
      gv = LLVMAddGlobal(cg->module, ty, b->name);
      LLVMSetLinkage(gv, LLVMExternalLinkage);
    }
    b->value = gv;
  }
}

typedef struct repl_pending_fn_mapping_t {
  LLVMValueRef fn;
  uint64_t addr;
  bool trampoline_defined;
} repl_pending_fn_mapping_t;

static repl_pending_fn_mapping_t *
repl_collect_existing_jit_function_mappings(LLVMExecutionEngineRef ee,
                                            LLVMModuleRef mod, codegen_t *cg,
                                            size_t *out_len) {
  if (out_len)
    *out_len = 0;
  if (!ee || !mod || !out_len)
    return NULL;
  repl_pending_fn_mapping_t *items = NULL;
  size_t len = 0;
  size_t cap = 0;
  for (LLVMValueRef f = LLVMGetFirstFunction(mod); f;
       f = LLVMGetNextFunction(f)) {
    if (!LLVMIsDeclaration(f))
      continue;
    const char *name = LLVMGetValueName(f);
    if (!name || !*name || strncmp(name, "llvm.", 5) == 0)
      continue;
    bool core_decl = strncmp(name, "core.", 5) == 0;
    if (!core_decl && !LLVMGetFirstUse(f))
      continue;
    const char *tail = strrchr(name, '.');
    if (ny_jit_resolve_symbol(name) ||
        (!core_decl && tail && tail[1] && ny_jit_resolve_symbol(tail + 1)) ||
        strncmp(name, "__", 2) == 0 || strncmp(name, "rt_", 3) == 0 ||
        strncmp(name, "ny_", 3) == 0 || strcmp(name, "_setjmp") == 0)
      continue;
    if (getenv("NYTRIX_REPL_DEBUG_STAGE")) {
      fprintf(stderr, "[repl-stage] collect-fn %s\n", name);
      fflush(stderr);
    }
    uint64_t addr = LLVMGetFunctionAddress(ee, name);
    if (!addr && cg) {
      const char *resolved = ny_resolve_used_module_export_alias(cg, name);
      if (!resolved || !*resolved || strcmp(resolved, name) == 0)
        resolved = resolve_import_alias(cg, name);
      if (resolved && *resolved && strcmp(resolved, name) != 0) {
        addr = LLVMGetFunctionAddress(ee, resolved);
        if (addr && getenv("NYTRIX_REPL_DEBUG_STAGE")) {
          fprintf(stderr, "[repl-stage] map-fn-alias %s -> %s\n", name,
                  resolved);
          fflush(stderr);
        }
      }
    }
    if (!addr)
      continue;
    LLVMAddSymbol(name, (void *)(uintptr_t)addr);
    if (getenv("NYTRIX_REPL_DEBUG_STAGE")) {
      fprintf(stderr, "[repl-stage] map-fn %s=0x%llx\n", name,
              (unsigned long long)addr);
      fflush(stderr);
    }
    if (len == cap) {
      size_t next_cap = cap ? cap * 2 : 16;
      repl_pending_fn_mapping_t *next =
          realloc(items, next_cap * sizeof(*items));
      if (!next) {
        free(items);
        *out_len = 0;
        return NULL;
      }
      items = next;
      cap = next_cap;
    }
    items[len++] = (repl_pending_fn_mapping_t){.fn = f, .addr = addr};
  }
  *out_len = len;
  return items;
}

#ifdef __APPLE__
static bool repl_define_jit_function_trampoline(LLVMValueRef fn,
                                                uint64_t addr) {
  if (!fn || !addr || !LLVMIsDeclaration(fn))
    return false;
  LLVMModuleRef mod = LLVMGetGlobalParent(fn);
  if (!mod)
    return false;
  LLVMTypeRef fty = LLVMGlobalGetValueType(fn);
  if (!fty || LLVMGetTypeKind(fty) != LLVMFunctionTypeKind)
    return false;
  unsigned argc = LLVMCountParams(fn);
  if (argc > 64)
    return false;
  LLVMContextRef ctx = LLVMGetModuleContext(mod);
  LLVMBuilderRef b = LLVMCreateBuilderInContext(ctx);
  LLVMBasicBlockRef bb =
      LLVMAppendBasicBlockInContext(ctx, fn, "repl_jit_trampoline");
  LLVMPositionBuilderAtEnd(b, bb);
  LLVMValueRef args[64];
  for (unsigned i = 0; i < argc; ++i)
    args[i] = LLVMGetParam(fn, i);
  LLVMValueRef raw = LLVMConstInt(LLVMInt64TypeInContext(ctx), addr, false);
  LLVMValueRef callee =
      LLVMBuildIntToPtr(b, raw, LLVMTypeOf(fn), "repl_jit_target");
  LLVMValueRef ret =
      LLVMBuildCall2(b, fty, callee, args, argc, "repl_jit_result");
  LLVMTypeRef ret_ty = LLVMGetReturnType(fty);
  if (LLVMGetTypeKind(ret_ty) == LLVMVoidTypeKind)
    LLVMBuildRetVoid(b);
  else
    LLVMBuildRet(b, ret);
  LLVMDisposeBuilder(b);
  return true;
}
#endif

static void
repl_define_existing_jit_function_trampolines(repl_pending_fn_mapping_t *items,
                                              size_t len) {
#ifdef __APPLE__
  if (!items)
    return;
  for (size_t i = 0; i < len; ++i) {
    if (items[i].fn && items[i].addr)
      items[i].trampoline_defined =
          repl_define_jit_function_trampoline(items[i].fn, items[i].addr);
  }
#else
  (void)items;
  (void)len;
#endif
}

static void repl_apply_existing_jit_function_mappings(
    LLVMExecutionEngineRef ee, repl_pending_fn_mapping_t *items, size_t len) {
  if (!ee || !items)
    return;
  for (size_t i = 0; i < len; i++) {
    if (items[i].trampoline_defined)
      continue;
    if (items[i].fn && items[i].addr)
      LLVMAddGlobalMapping(ee, items[i].fn, (void *)(uintptr_t)items[i].addr);
  }
}

static int repl_print_help_query(doc_list_t *docs, const char *query) {
  if (!docs || !query || !*query)
    return 0;
  repl_ensure_docs_for_query(docs, query);
  int printed = repl_print_namespace_help(docs, query);
  if (!printed)
    printed = doclist_print(docs, query);
  if (!printed && !strchr(query, '.')) {
    for (size_t i = 0; i < ny_std_module_count(); ++i)
      repl_load_module_docs(docs, ny_std_module_name(i));
    printed = repl_print_namespace_help(docs, query);
    if (!printed)
      printed = doclist_print(docs, query);
  }
  return printed;
}

/*
 * F1 hook from the line editor: print docs for `query` like :help does.
 */
void ny_repl_show_help(const char *query) {
  doc_list_t *docs = (doc_list_t *)g_repl_docs;
  if (!docs || !query || !*query)
    return;
  char norm[512];
  repl_normalize_doc_query(query, norm, sizeof(norm));
  const char *lookup = norm[0] ? norm : query;
  repl_ensure_docs_for_query(docs, lookup);
  int printed = repl_print_namespace_help(docs, lookup) ||
                doclist_print_best(docs, lookup);
  if (!printed && !strchr(lookup, '.')) {
    for (size_t i = 0; i < ny_std_module_count(); ++i)
      repl_load_module_docs(docs, ny_std_module_name(i));
    printed = repl_print_namespace_help(docs, lookup) ||
              doclist_print_best(docs, lookup);
  }
  if (!printed)
    doclist_print_missing(docs, lookup);
}

static void repl_print_panic_value(int64_t msg) {
  rt_print_flush();
  if (is_int(msg)) {
    fprintf(stderr, "Panic (int): %lld\n", (long long)rt_untag_v(msg));
  } else if (is_v_str(msg)) {
    const char *s = (const char *)(uintptr_t)msg;
    size_t len = rt_tagged_str_len(msg);
    fprintf(stderr, "Panic: %.*s\n", (int)len, s);
  } else if (is_v_err(msg)) {
    fprintf(stderr, "Panic (err): ");
    repl_print_panic_value(rt_unwrap(msg));
  } else {
    fprintf(stderr, "Panic (raw): 0x%llx\n", (unsigned long long)msg);
  }
}

static bool repl_name_suffix_matches(const char *full, const char *suffix) {
  if (!full || !suffix || !*full || !*suffix)
    return false;
  if (strcmp(full, suffix) == 0)
    return true;
  size_t full_len = strlen(full);
  size_t suffix_len = strlen(suffix);
  return full_len > suffix_len && full[full_len - suffix_len - 1] == '.' &&
         strcmp(full + full_len - suffix_len, suffix) == 0;
}

static char *repl_module_name_for_query(const char *query) {
  if (!query || !*query)
    return NULL;
  if (ny_std_find_module_by_name(query) >= 0)
    return ny_strdup(query);
  char *probe = ny_strdup(query);
  if (!probe)
    return NULL;
  while (1) {
    char *dot = strrchr(probe, '.');
    if (!dot)
      break;
    *dot = '\0';
    if (*probe && ny_std_find_module_by_name(probe) >= 0)
      return probe;
  }
  free(probe);
  return NULL;
}

void repl_ensure_docs_for_query(doc_list_t *docs, const char *query) {
  if (!docs || !query || !*query)
    return;
  char *module = repl_module_name_for_query(query);
  if (module) {
    repl_load_module_docs(docs, module);
    free(module);
    return;
  }
  const char *dot = strrchr(query, '.');
  if (!dot) {
    for (size_t i = 0; i < g_repl_cg.user_use_modules.len; ++i)
      repl_load_module_docs(docs, g_repl_cg.user_use_modules.data[i]);
    return;
  }
  size_t prefix_len = (size_t)(dot - query);
  if (prefix_len == 0 || prefix_len >= 512)
    return;
  char prefix[512];
  memmove(prefix, query, prefix_len);
  prefix[prefix_len] = '\0';
  for (size_t i = 0; i < g_repl_cg.user_use_modules.len; ++i) {
    const char *used = g_repl_cg.user_use_modules.data[i];
    if (repl_name_suffix_matches(used, prefix))
      repl_load_module_docs(docs, used);
  }
}

static int repl_program_has_bare_core_use(program_t *prog) {
  if (!prog)
    return 0;
  for (size_t i = 0; i < prog->body.len; ++i) {
    stmt_t *s = prog->body.data[i];
    if (ny_stmt_is_bare_core_use(s))
      return 1;
  }
  return 0;
}

static int repl_lazy_std_hint(const char *name, const char **out_module) {
  if (!name || !*name)
    return 0;
  for (int i = 0; k_repl_lazy_std_hints[i].name; ++i) {
    if (strcmp(k_repl_lazy_std_hints[i].name, name) == 0) {
      if (out_module)
        *out_module = k_repl_lazy_std_hints[i].module;
      return 1;
    }
  }
  return 0;
}

static int repl_lazy_ident_ignored(const char *name) {
  if (!name || !*name)
    return 1;
  static const char *const ignored[] = {
      "fn",       "def",    "mut",     "if",     "else",     "elif",
      "while",    "for",    "in",      "return", "break",    "continue",
      "use",      "module", "as",      "lambda", "defer",    "try",
      "catch",    "throw",  "finally", "case",   "match",    "enum",
      "struct",   "layout", "extern",  "embed",  "comptime", "impl",
      "operator", "self",   "true",    "false",  "nil",      "none",
      "del",      "export", "type",    "core",   "int",      "float",
      "number",   "str",    "list",    "dict",   "set",      "tuple",
      "bool",     "any",    "bytes",   "ptr",    "handle",   "fnptr",
      NULL};
  for (int i = 0; ignored[i]; ++i) {
    if (strcmp(ignored[i], name) == 0)
      return 1;
  }
  return 0;
}

static char *repl_lazy_std_module_for_leaf(doc_list_t *docs, const char *leaf) {
  if (!docs || !leaf || !*leaf || repl_lazy_ident_ignored(leaf))
    return NULL;
  for (size_t i = 0; i < docs->len; ++i) {
    const ny_doc_entry *e = &docs->data[i];
    if (!e->name || strncmp(e->name, "core.", 5) == 0)
      continue;
    if ((e->kind == 3 || e->kind == 4) && strcmp(e->name, leaf) == 0)
      return NULL;
  }
  const char *hint_module = NULL;
  if (repl_lazy_std_hint(leaf, &hint_module) && hint_module &&
      ny_std_find_module_by_name(hint_module) >= 0)
    return ny_strdup(hint_module);
  return NULL;
}

static char *repl_lazy_std_module_for_member_chain(doc_list_t *docs,
                                                   const char *chain) {
  (void)docs;
  if (!chain || !*chain || !strchr(chain, '.'))
    return NULL;
  if (strncmp(chain, "core.", 5) == 0)
    return NULL;
  const char *dot = strchr(chain, '.');
  if (!dot || dot == chain || !dot[1] || strchr(dot + 1, '.'))
    return NULL;
  size_t alias_len = (size_t)(dot - chain);
  struct alias_map_t {
    const char *alias;
    const char *module;
  };
  static const struct alias_map_t aliases[] = {
      {"math", "core.math"}, {"nt", "core.math.nt"}, {"bin", "core.math.bin"},
      {"str", "core.str"},   {"os", "core.os"},      {NULL, NULL},
  };
  for (int i = 0; aliases[i].alias; ++i) {
    if (strlen(aliases[i].alias) == alias_len &&
        strncmp(chain, aliases[i].alias, alias_len) == 0 &&
        ny_std_find_module_by_name(aliases[i].module) >= 0)
      return ny_strdup(aliases[i].module);
  }
  return NULL;
}

static int repl_lazy_std_rewrite_for_full_chain(doc_list_t *docs,
                                                const char *chain, char *out,
                                                size_t out_cap) {
  (void)docs;
  if (!chain || strncmp(chain, "core.", 5) != 0 || !out || out_cap == 0)
    return 0;
  struct rewrite_map_t {
    const char *prefix;
    const char *alias;
  };
  static const struct rewrite_map_t rewrites[] = {
      {"core.math.nt.", "nt."},
      {"core.math.bin.", "bin."},
      {"core.math.", "math."},
      {"core.str.", "str."},
      {"core.os.", "os."},
      {"core.", ""},
      {NULL, NULL},
  };
  for (int i = 0; rewrites[i].prefix; ++i) {
    size_t n = strlen(rewrites[i].prefix);
    if (strncmp(chain, rewrites[i].prefix, n) != 0 || !chain[n])
      continue;
    int wrote = snprintf(out, out_cap, "%s%s", rewrites[i].alias, chain + n);
    return wrote > 0 && (size_t)wrote < out_cap;
  }
  return 0;
}

static int repl_seen_name(const char *seen, size_t stride, int seen_len,
                          const char *name) {
  for (int i = 0; i < seen_len; ++i) {
    if (strcmp(seen + (size_t)i * stride, name) == 0)
      return 1;
  }
  return 0;
}

static int repl_reserve_char_capacity(char **out, size_t *cap, size_t need,
                                      size_t initial_cap) {
  if (!out || !cap)
    return 0;
  if (need <= *cap)
    return 1;
  size_t new_cap = *cap ? *cap : (initial_cap ? initial_cap : 256u);
  while (new_cap < need) {
    if (new_cap > (size_t)-1 / 2u)
      return 0;
    new_cap *= 2u;
  }
  char *grown = realloc(*out, new_cap);
  if (!grown)
    return 0;
  *out = grown;
  *cap = new_cap;
  return 1;
}

static int repl_lazy_append_bytes(char **out, size_t *len, size_t *cap,
                                  const char *src, size_t src_len) {
  if (!out || !len || !cap || (!src && src_len > 0))
    return 0;
  size_t need = *len + src_len + 1;
  if (!repl_reserve_char_capacity(out, cap, need, 256))
    return 0;
  if (src_len)
    memmove(*out + *len, src, src_len);
  *len += src_len;
  (*out)[*len] = '\0';
  return 1;
}

static int repl_lazy_append_use(char **out, size_t *len, size_t *cap,
                                const char *module) {
  if (!out || !len || !cap || !module || !*module)
    return 0;
  size_t module_len = strlen(module);
  size_t need = *len + 4 + module_len + 1 + 1;
  if (!repl_reserve_char_capacity(out, cap, need, 128))
    return 0;
  memmove(*out + *len, "use ", 4);
  *len += 4;
  memmove(*out + *len, module, module_len);
  *len += module_len;
  (*out)[(*len)++] = '\n';
  (*out)[*len] = '\0';
  return 1;
}

static int repl_lazy_skip_comment_or_string(const char **cursor) {
  if (!cursor || !*cursor)
    return 0;
  const char *p = *cursor;
  if (*p == ';' || *p == '#') {
    while (*p && *p != '\n')
      p++;
    *cursor = p;
    return 1;
  }
  if (*p == '"' || *p == '\'') {
    char q = *p++;
    while (*p) {
      if (*p == '\\' && p[1]) {
        p += 2;
        continue;
      }
      if (*p++ == q)
        break;
    }
    *cursor = p;
    return 1;
  }
  return 0;
}

static int repl_lazy_read_ident_chain(const char *start, char *out,
                                      size_t out_cap, const char **out_end,
                                      int *out_segments) {
  if (out_end)
    *out_end = start;
  if (out_segments)
    *out_segments = 0;
  if (!start || !out || out_cap == 0 ||
      !(isalpha((unsigned char)*start) || *start == '_'))
    return 0;

  const char *p = start;
  size_t out_len = 0;
  int segments = 0;
  while (1) {
    const char *seg = p;
    if (!(isalpha((unsigned char)*seg) || *seg == '_'))
      break;
    const char *seg_end = seg + 1;
    while (isalnum((unsigned char)*seg_end) || *seg_end == '_')
      seg_end++;
    size_t seg_len = (size_t)(seg_end - seg);
    size_t extra = (segments > 0 ? 1u : 0u) + seg_len;
    if (out_len + extra >= out_cap)
      return 0;
    if (segments > 0)
      out[out_len++] = '.';
    memmove(out + out_len, seg, seg_len);
    out_len += seg_len;
    out[out_len] = '\0';
    segments++;
    p = seg_end;
    if (*p != '.' || !(isalpha((unsigned char)p[1]) || p[1] == '_'))
      break;
    p++;
  }
  if (out_end)
    *out_end = p;
  if (out_segments)
    *out_segments = segments;
  return segments > 0;
}

static char *repl_rewrite_lazy_std_qualified_calls(const char *src,
                                                   doc_list_t *docs) {
  if (!src || !*src || !docs || !g_repl_core_root_lazy)
    return NULL;
  char *out = NULL;
  size_t out_len = 0;
  size_t out_cap = 0;
  int changed = 0;
  const char *chunk = src;
  const char *p = src;
  while (*p) {
    if (repl_lazy_skip_comment_or_string(&p))
      continue;
    /*
     * Never rewrite a module name inside a `use` declaration (for example,
     * `use core.os (file_read_lines)`). Rewriting `core.os` to `os` changes
     * the target module path into an undefined local/submodule name.
     */
    const char *line_start = p;
    while (line_start > src && line_start[-1] != '\n')
      line_start--;
    while (line_start < p && (*line_start == ' ' || *line_start == '\t'))
      line_start++;
    if (line_start + 3 < p && strncmp(line_start, "use", 3) == 0 &&
        isspace((unsigned char)line_start[3])) {
      p++;
      continue;
    }
    int before_boundary =
        p == src || !(isalnum((unsigned char)p[-1]) || p[-1] == '_');
    if (!before_boundary || strncmp(p, "core.", 5) != 0) {
      p++;
      continue;
    }
    char chain[256];
    const char *q = p;
    int segments = 0;
    if (!repl_lazy_read_ident_chain(p, chain, sizeof(chain), &q, &segments) ||
        segments < 2) {
      p++;
      continue;
    }
    const char *after_chain = q;
    while (*after_chain && isspace((unsigned char)*after_chain))
      after_chain++;
    if (*after_chain != '(') {
      p++;
      continue;
    }
    char replacement[160];
    if (!repl_lazy_std_rewrite_for_full_chain(docs, chain, replacement,
                                              sizeof(replacement))) {
      p++;
      continue;
    }
    if (!repl_lazy_append_bytes(&out, &out_len, &out_cap, chunk,
                                (size_t)(p - chunk)) ||
        !repl_lazy_append_bytes(&out, &out_len, &out_cap, replacement,
                                strlen(replacement))) {
      free(out);
      return NULL;
    }
    changed = 1;
    p = q;
    chunk = p;
  }
  if (!changed) {
    free(out);
    return NULL;
  }
  if (!repl_lazy_append_bytes(&out, &out_len, &out_cap, chunk, strlen(chunk))) {
    free(out);
    return NULL;
  }
  return out;
}

static int repl_line_is_bare_core_use(const char *line, const char *line_end) {
  if (!line || !line_end || line > line_end)
    return 0;
  const char *p = line;
  while (p < line_end && (*p == ' ' || *p == '\t' || *p == '\r'))
    p++;
  if (p >= line_end || *p == ';' || *p == '#')
    return 0;
  if ((size_t)(line_end - p) < 3 || strncmp(p, "use", 3) != 0)
    return 0;
  if (p + 3 < line_end && (isalnum((unsigned char)p[3]) || p[3] == '_'))
    return 0;
  const char *q = p + 3;
  if (q >= line_end || !isspace((unsigned char)*q))
    return 0;
  while (q < line_end && isspace((unsigned char)*q))
    q++;
  if ((size_t)(line_end - q) < 4 || strncmp(q, "core", 4) != 0)
    return 0;
  if (q + 4 < line_end) {
    unsigned char next = (unsigned char)q[4];
    if (isalnum(next) || next == '_' || next == '.')
      return 0;
  }
  q += 4;
  while (q < line_end && (*q == ' ' || *q == '\t' || *q == '\r'))
    q++;
  return q >= line_end || *q == ';' || *q == '#';
}

static char *repl_strip_bare_core_use_statements(const char *src) {
  if (!src || !*src)
    return NULL;
  char *out = NULL;
  size_t out_len = 0;
  size_t out_cap = 0;
  int changed = 0;
  const char *p = src;
  while (*p) {
    const char *line = p;
    const char *line_end = line;
    while (*line_end && *line_end != '\n')
      line_end++;
    int has_newline = *line_end == '\n';
    if (repl_line_is_bare_core_use(line, line_end)) {
      changed = 1;
      if (has_newline &&
          !repl_lazy_append_bytes(&out, &out_len, &out_cap, "\n", 1)) {
        free(out);
        return NULL;
      }
    } else {
      size_t len = (size_t)(line_end - line) + (has_newline ? 1u : 0u);
      if (!repl_lazy_append_bytes(&out, &out_len, &out_cap, line, len)) {
        free(out);
        return NULL;
      }
    }
    p = has_newline ? line_end + 1 : line_end;
  }
  if (!changed) {
    free(out);
    return NULL;
  }
  if (!out && !repl_lazy_append_bytes(&out, &out_len, &out_cap, "", 0))
    return NULL;
  return out;
}

static int repl_source_has_bare_core_use_text(const char *src) {
  if (!src)
    return 0;
  const char *p = src;
  while (*p) {
    const char *line = p;
    const char *line_end = line;
    while (*line_end && *line_end != '\n')
      line_end++;
    if (repl_line_is_bare_core_use(line, line_end))
      return 1;
    p = *line_end == '\n' ? line_end + 1 : line_end;
  }
  return 0;
}

static void repl_push_user_use_module_unique(const char *module) {
  if (!module || !*module)
    return;
  for (size_t i = 0; i < g_repl_cg.user_use_modules.len; ++i) {
    if (g_repl_cg.user_use_modules.data[i] &&
        strcmp(g_repl_cg.user_use_modules.data[i], module) == 0)
      return;
  }
  vec_push(&g_repl_cg.user_use_modules, ny_strdup(module));
}

static void repl_preload_lazy_imports(const char *imports, std_mode_t std_mode,
                                      doc_list_t *docs) {
  if (!imports || !*imports || std_mode == STD_MODE_NONE)
    return;
  const char *p = imports;
  while (*p) {
    while (*p && isspace((unsigned char)*p))
      p++;
    if (strncmp(p, "use", 3) != 0 || (p[3] && !isspace((unsigned char)p[3]))) {
      while (*p && *p != '\n')
        p++;
      continue;
    }
    p += 3;
    while (*p && isspace((unsigned char)*p))
      p++;
    const char *start = p;
    while (*p && !isspace((unsigned char)*p) && *p != ';')
      p++;
    if (p > start) {
      char *module = ny_strndup(start, (size_t)(p - start));
      if (module) {
        repl_ensure_module(module, std_mode, docs);
        repl_push_user_use_module_unique(module);
        free(module);
      }
    }
    while (*p && *p != '\n')
      p++;
  }
}

static int repl_lazy_import_std_for_source(const char *src, std_mode_t std_mode,
                                           doc_list_t *docs,
                                           char **out_imports) {
  if (out_imports)
    *out_imports = NULL;
  if (std_mode == STD_MODE_NONE || std_mode == STD_MODE_FULL || !docs || !src ||
      !*src || !g_repl_core_root_lazy)
    return 0;
  char seen[128][64];
  char seen_modules[64][128];
  int seen_len = 0;
  int seen_module_len = 0;
  int imported = 0;
  char *imports = NULL;
  size_t imports_len = 0;
  size_t imports_cap = 0;
  const char *p = src;
  while (*p) {
    if (repl_lazy_skip_comment_or_string(&p))
      continue;
    unsigned char ch = (unsigned char)*p;
    if (!(isalpha(ch) || ch == '_')) {
      p++;
      continue;
    }
    const char *start = p++;
    while (isalnum((unsigned char)*p) || *p == '_')
      p++;
    size_t len = (size_t)(p - start);
    if (len == 0 || len >= sizeof(seen[0]))
      continue;
    if (start > src && start[-1] == '.')
      continue;
    if (*p == '.') {
      char chain[160];
      const char *chain_end = p;
      int segments = 0;
      if (repl_lazy_read_ident_chain(start, chain, sizeof(chain), &chain_end,
                                     &segments) &&
          segments > 1) {
        const char *after_chain = chain_end;
        while (*after_chain && isspace((unsigned char)*after_chain))
          after_chain++;
        if (*after_chain == '(') {
          char *module = repl_lazy_std_module_for_member_chain(docs, chain);
          if (module) {
            int module_seen = repl_seen_name((const char *)seen_modules,
                                             sizeof(seen_modules[0]),
                                             seen_module_len, module);
            if (!module_seen &&
                seen_module_len <
                    (int)(sizeof(seen_modules) / sizeof(seen_modules[0])))
              snprintf(seen_modules[seen_module_len++], sizeof(seen_modules[0]),
                       "%s", module);
            repl_ensure_module(module, std_mode, docs);
            if (!module_seen) {
              if (out_imports)
                repl_lazy_append_use(&imports, &imports_len, &imports_cap,
                                     module);
              imported++;
            }
            free(module);
          }
        }
      }
      p = chain_end > p ? chain_end : p + 1;
      continue;
    }
    const char *after = p;
    while (*after && isspace((unsigned char)*after))
      after++;
    if (*after != '(')
      continue;
    char name[64];
    memmove(name, start, len);
    name[len] = '\0';
    if (repl_lazy_ident_ignored(name) ||
        repl_seen_name((const char *)seen, sizeof(seen[0]), seen_len, name))
      continue;
    if (seen_len < (int)(sizeof(seen) / sizeof(seen[0])))
      snprintf(seen[seen_len++], sizeof(seen[0]), "%s", name);
    char *module = repl_lazy_std_module_for_leaf(docs, name);
    if (!module)
      continue;
    int module_seen =
        repl_seen_name((const char *)seen_modules, sizeof(seen_modules[0]),
                       seen_module_len, module);
    if (!module_seen &&
        seen_module_len < (int)(sizeof(seen_modules) / sizeof(seen_modules[0])))
      snprintf(seen_modules[seen_module_len++], sizeof(seen_modules[0]), "%s",
               module);
    repl_ensure_module(module, std_mode, docs);
    if (!module_seen) {
      if (out_imports)
        repl_lazy_append_use(&imports, &imports_len, &imports_cap, module);
      imported++;
    }
    free(module);
  }
  if (out_imports)
    *out_imports = imports;
  else
    free(imports);
  return imported;
}

static bool repl_is_procedure_name(const char *name) {
  const char *base = ny_name_leaf(name);
  if (!base || !*base)
    return false;
  return strcmp(base, "print") == 0 || strcmp(base, "eprint") == 0 ||
         strcmp(base, "assert") == 0 || strcmp(base, "assert_eq") == 0 ||
         strcmp(base, "panic") == 0 || strcmp(base, "main") == 0;
}

static bool repl_should_echo_expr(expr_t *expr) {
  if (!expr)
    return false;
  if (expr->kind == NY_E_CALL) {
    expr_t *callee = expr->as.call.callee;
    if (callee && callee->kind == NY_E_IDENT &&
        repl_is_procedure_name(callee->as.ident.name))
      return false;
  } else if (expr->kind == NY_E_MEMCALL) {
    if (repl_is_procedure_name(expr->as.memcall.name))
      return false;
  }
  return true;
}

void ny_repl_set_std_mode(std_mode_t mode) {
  g_repl_std_override = mode;
  g_repl_has_std_override = 1;
}
void ny_repl_set_plain(int plain) { g_repl_plain = plain; }
void ny_repl_set_max_errors(int max_errors) { g_repl_max_errors = max_errors; }

static void repl_apply_parser_limits(parser_t *p) {
  if (p && g_repl_max_errors >= 0)
    p->error_limit = g_repl_max_errors;
}

static const char *repl_std_mode_name(std_mode_t mode) {
  switch (mode) {
  case STD_MODE_NONE:
    return "none";
  case STD_MODE_FULL:
    return "full";
  case STD_MODE_DEFAULT:
    return "default";
  case STD_MODE_MINIMAL:
    return "minimal";
  default:
    return "unknown";
  }
}

#define REPL_SNAPSHOT_MAGIC "#!nytrix-repl-snapshot v1"
#define REPL_SNAPSHOT_BEGIN "; nytrix-snapshot-begin"
#define REPL_SNAPSHOT_FORMAT_V2 "; nytrix-snapshot-format: source-v2"
#define REPL_SNAPSHOT_FINGERPRINT "; nytrix-snapshot-source-fingerprint: "
#define REPL_SNAPSHOT_BYTES "; nytrix-snapshot-source-bytes: "

static void repl_ensure_parent_dir_for_path(const char *path) {
  if (!path || !*path)
    return;
  char dir[PATH_MAX];
  snprintf(dir, sizeof(dir), "%s", path);
  char *slash = strrchr(dir, '/');
#ifdef _WIN32
  char *backslash = strrchr(dir, '\\');
  if (!slash || (backslash && backslash > slash))
    slash = backslash;
#endif
  if (!slash || slash == dir)
    return;
  *slash = '\0';
  ny_ensure_dir_recursive(dir);
}

static char *repl_next_command_arg(char **cursor) {
  if (!cursor || !*cursor)
    return NULL;
  char *p = *cursor;
  while (*p && isspace((unsigned char)*p))
    p++;
  if (!*p) {
    *cursor = p;
    return NULL;
  }
  char quote = '\0';
  if (*p == '"' || *p == '\'') {
    quote = *p;
    p++;
  }
  char *start = p;
  while (*p) {
    if (quote) {
      if (*p == quote)
        break;
    } else if (isspace((unsigned char)*p)) {
      break;
    }
    p++;
  }
  char *out = ny_strndup(start, (size_t)(p - start));
  if (quote && *p == quote)
    p++;
  while (*p && isspace((unsigned char)*p))
    p++;
  *cursor = p;
  return out;
}

static char *repl_snapshot_payload_copy(const char *src) {
  if (!src ||
      strncmp(src, REPL_SNAPSHOT_MAGIC, sizeof(REPL_SNAPSHOT_MAGIC) - 1) != 0)
    return NULL;
  const char *begin = strstr(src, REPL_SNAPSHOT_BEGIN);
  if (!begin)
    return ny_strdup("");
  const char *payload = strchr(begin, '\n');
  payload = payload ? payload + 1 : begin + strlen(begin);
  return ny_strdup(payload);
}

/*
 * New snapshots bind their header to the payload before it enters the
 * persistent REPL engine. Old v1 source-only snapshots intentionally remain
 * readable: the identity fields are an additive corruption/staleness guard.
 */
static bool repl_snapshot_identity_matches(const char *src,
                                           const char *payload) {
  if (!src || !payload)
    return false;
  const char *begin = strstr(src, REPL_SNAPSHOT_BEGIN);
  if (!begin)
    return false;
  const char *format_v2 = strstr(src, REPL_SNAPSHOT_FORMAT_V2);
  const char *fingerprint = strstr(src, REPL_SNAPSHOT_FINGERPRINT);
  const char *bytes = strstr(src, REPL_SNAPSHOT_BYTES);
  /*
   * Source-v1 snapshots had no integrity lines.  A declared source-v2 image
   * must not silently downgrade to that compatibility path when truncation or
   * editing removes one of its required header fields.
   */
  if (!fingerprint && !bytes)
    return format_v2 == NULL || format_v2 >= begin;
  if (format_v2 && format_v2 >= begin)
    format_v2 = NULL;
  if (format_v2 && (!fingerprint || !bytes))
    return false;
  if (!fingerprint || !bytes || fingerprint >= begin || bytes >= begin)
    return false;
  fingerprint += sizeof(REPL_SNAPSHOT_FINGERPRINT) - 1;
  bytes += sizeof(REPL_SNAPSHOT_BYTES) - 1;
  if (strlen(fingerprint) < 17 || fingerprint[16] != '\n')
    return false;
  char hex[17];
  memmove(hex, fingerprint, sizeof(hex) - 1);
  hex[sizeof(hex) - 1] = '\0';
  char *end = NULL;
  errno = 0;
  uint64_t expected_fingerprint = strtoull(hex, &end, 16);
  if (errno || !end || *end != '\0')
    return false;
  errno = 0;
  unsigned long long expected_bytes = strtoull(bytes, &end, 10);
  if (errno || end == bytes || (*end != '\n' && *end != '\0'))
    return false;
  return expected_fingerprint == ny_cache_semantic_fingerprint(payload) &&
         expected_bytes == (unsigned long long)strlen(payload);
}

static size_t repl_snapshot_source_len(void) {
  return (g_repl_user_source && *g_repl_user_source)
             ? strlen(g_repl_user_source)
             : 0;
}

static char *repl_build_snapshot_image(std_mode_t std_mode) {
  const char *payload =
      (g_repl_user_source && *g_repl_user_source) ? g_repl_user_source : "";
  size_t payload_len = strlen(payload);
  uint64_t payload_fingerprint = ny_cache_semantic_fingerprint(payload);
  char header[512];
  snprintf(header, sizeof(header),
           "%s\n" REPL_SNAPSHOT_FORMAT_V2 "\n"
           "; nytrix-snapshot-std: %s\n"
           "; nytrix-snapshot-created: %lld\n" REPL_SNAPSHOT_FINGERPRINT
           "%016llx\n" REPL_SNAPSHOT_BYTES "%zu\n"
           "%s\n",
           REPL_SNAPSHOT_MAGIC, repl_std_mode_name(std_mode),
           (long long)time(NULL), (unsigned long long)payload_fingerprint,
           payload_len, REPL_SNAPSHOT_BEGIN);
  size_t header_len = strlen(header);
  int add_newline = payload_len > 0 && payload[payload_len - 1] != '\n';
  char *out = malloc(header_len + payload_len + (add_newline ? 1 : 0) + 1);
  if (!out)
    return NULL;
  memmove(out, header, header_len);
  if (payload_len)
    memmove(out + header_len, payload, payload_len);
  if (add_newline)
    out[header_len + payload_len++] = '\n';
  out[header_len + payload_len] = '\0';
  return out;
}

static int repl_write_snapshot_image(const char *path, std_mode_t std_mode) {
  if (!path || !*path)
    return -1;
  char *image = repl_build_snapshot_image(std_mode);
  if (!image)
    return -1;
  repl_ensure_parent_dir_for_path(path);
  int rc = ny_write_file(path, image, strlen(image));
  free(image);
  return rc;
}

static int repl_compile_snapshot_image(const char *snapshot_path,
                                       const char *output_path) {
  if (!snapshot_path || !*snapshot_path || !output_path || !*output_path)
    return 1;
  repl_ensure_parent_dir_for_path(output_path);
  const char *exe = ny_get_executable_path();
  const char *argv[] = {exe && *exe ? exe : "ny", "-o", output_path,
                        snapshot_path, NULL};
  int rc = ny_exec_spawn(argv);
  return rc;
}

static void repl_add_docs_from_source(doc_list_t *docs, const char *src,
                                      const char *name) {
  if (!docs)
    return;
  if (!src || !*src)
    return;
  parser_t ps;
  parser_init(&ps, src, name ? name : "<repl:snapshot>");
  program_t pr = parse_program(&ps);
  if (!ps.had_error)
    doclist_add_from_prog(docs, &pr);
  program_free(&pr, ps.arena);
  repl_update_docs(docs, src);
}

static void repl_reset_docs_from_source(doc_list_t *docs, const char *src,
                                        const char *name) {
  if (!docs)
    return;
  doclist_free(docs);
  memset(docs, 0, sizeof(*docs));
  add_builtin_docs(docs);
  repl_add_language_docs(docs);
  repl_add_docs_from_source(docs, src, name);
}

static int repl_load_snapshot_image(const char *path, const char *src,
                                    std_mode_t std_mode, doc_list_t *docs) {
  char *payload = repl_snapshot_payload_copy(src);
  if (!payload)
    return -1;
  if (!repl_snapshot_identity_matches(src, payload)) {
    fprintf(stderr, "Snapshot source identity check failed: %s\n",
            path ? path : "<snapshot>");
    free(payload);
    return -1;
  }
  char *old_source = (g_repl_user_source && *g_repl_user_source)
                         ? ny_strdup(g_repl_user_source)
                         : NULL;
  repl_set_user_source(payload);
  repl_set_last_expand_source(payload, path);
  repl_reset_docs_from_source(docs, NULL, NULL);
  g_repl_core_root_lazy = 0;
  int status = repl_rebuild_engine_from_persistent(std_mode, docs);
  if (status != 0) {
    repl_set_user_source(old_source);
    repl_reset_docs_from_source(docs, NULL, NULL);
    (void)repl_rebuild_engine_from_persistent(std_mode, docs);
    repl_add_docs_from_source(docs, old_source, "<repl:restore>");
    free(old_source);
    free(payload);
    return status;
  }
  repl_add_docs_from_source(docs, payload, path);
  printf("Loaded snapshot %s (%zu bytes)\n", path, strlen(payload));
  free(old_source);
  free(payload);
  return 0;
}

static void repl_restore_terminal_state(void) {
  (void)rt_tty_raw(0);
  if (!isatty(STDOUT_FILENO) || !ny_readline_vt_output_ok())
    return;
  fputs("\033[?2004l\033[0m\033[?25h\033[?7h", stdout);
  fflush(stdout);
}

static void repl_set_last_run(const char *source, const char *path) {
  free(g_repl_last_run_source);
  g_repl_last_run_source = (source && *source) ? ny_strdup(source) : NULL;
  free(g_repl_last_run_path);
  g_repl_last_run_path = (path && *path) ? ny_strdup(path) : NULL;
}

/*
 * Always vim. $EDITOR is ignored so a stale nvim setting cannot take over.
 * The child gets the default interrupt handler so vim, not the REPL flag,
 * owns Ctrl-C.
 */
static int repl_launch_editor(const char *path) {
  if (!path || !*path || !isatty(STDIN_FILENO) || !isatty(STDOUT_FILENO))
    return -1;
  fflush(NULL);
  repl_restore_terminal_state();
#ifndef _WIN32
  pid_t pid = fork();
  if (pid < 0)
    return -1;
  if (pid == 0) {
    signal(SIGINT, SIG_DFL);
    signal(SIGQUIT, SIG_DFL);
    execlp("vim", "vim", path, (char *)NULL);
    _exit(127);
  }
  int status = 0;
  for (;;) {
    pid_t got = waitpid(pid, &status, 0);
    if (got < 0) {
      if (errno == EINTR)
        continue;
      return -1;
    }
    break;
  }
  repl_restore_terminal_state();
  if (WIFEXITED(status))
    return WEXITSTATUS(status);
  return -1;
#else
  char cmd[8192];
  snprintf(cmd, sizeof(cmd), "vim \"%s\"", path);
  int rc = system(cmd);
  repl_restore_terminal_state();
  return rc;
#endif
}

/*
 * Edit path in place, or a temporary buffer seeded with initial.
 * On success *out_text is the file contents (always, when readable) and
 * *changed is set when those contents differ from what the editor opened.
 */
static int repl_edit_buffer(const char *path, const char *initial,
                            char **out_text, int *changed) {
  char tmp_path[PATH_MAX];
  int temporary = 0;
  const char *edit_path = path;
  if (out_text)
    *out_text = NULL;
  if (changed)
    *changed = 0;
  if (!edit_path || !*edit_path) {
#ifdef _WIN32
    snprintf(tmp_path, sizeof(tmp_path), "%s\\ny-repl-%d.ny",
             getenv("TEMP") ? getenv("TEMP") : ".", (int)getpid());
#else
    snprintf(tmp_path, sizeof(tmp_path), "/tmp/ny-repl-edit-%d-XXXXXX",
             (int)getpid());
    int fd = mkstemp(tmp_path);
    if (fd < 0)
      return -1;
    if (initial && *initial) {
      size_t len = strlen(initial);
      if (write(fd, initial, len) != (ssize_t)len) {
        close(fd);
        unlink(tmp_path);
        return -1;
      }
    }
    close(fd);
    temporary = 1;
    edit_path = tmp_path;
#endif
  }
#ifdef _WIN32
  if (!path || !*path) {
    FILE *created = fopen(tmp_path, "w");
    if (!created)
      return -1;
    if (initial && *initial)
      fputs(initial, created);
    fclose(created);
    temporary = 1;
    edit_path = tmp_path;
  }
#endif
  char *before = repl_read_file(edit_path);
  if (!before)
    before = ny_strdup(initial ? initial : "");
  int rc = repl_launch_editor(edit_path);
  char *after = repl_read_file(edit_path);
  if (temporary)
    unlink(edit_path);
  if (rc != 0) {
    free(before);
    free(after);
    return rc;
  }
  if (!after)
    after = ny_strdup("");
  if (changed)
    *changed = !before || strcmp(before, after) != 0;
  free(before);
  if (out_text)
    *out_text = after;
  else
    free(after);
  return 0;
}

static bool repl_is_known_package(const char *name) {
  if (!name || !*name)
    return false;
  for (size_t i = 0; i < ny_std_package_count(); ++i) {
    if (strcmp(ny_std_package_name(i), name) == 0)
      return true;
  }
  return false;
}

static bool repl_namespace_has_children(const char *root) {
  if (!root || !*root)
    return false;
  size_t root_len = strlen(root);
  for (size_t i = 0; i < ny_std_module_count(); ++i) {
    const char *name = ny_std_module_name(i);
    if (strncmp(name, root, root_len) == 0 && name[root_len] == '.')
      return true;
  }
  return false;
}

static void repl_trim_help_root(const char *raw, char *out, size_t out_cap,
                                bool *wants_children) {
  if (out_cap == 0)
    return;
  out[0] = '\0';
  if (wants_children)
    *wants_children = false;
  if (!raw || !*raw)
    return;
  snprintf(out, out_cap, "%s", raw);
  size_t len = strlen(out);
  while (len > 0 && isspace((unsigned char)out[len - 1]))
    out[--len] = '\0';
  if (len >= 2 && out[len - 2] == '.' && out[len - 1] == '*') {
    out[len - 2] = '\0';
    if (wants_children)
      *wants_children = true;
  } else if (len > 0 && out[len - 1] == '.') {
    out[len - 1] = '\0';
    if (wants_children)
      *wants_children = true;
  }
}

static const char *repl_doc_kind_name(int kind) {
  switch (kind) {
  case 2:
    return "Module";
  case 3:
    return "Function";
  case 4:
    return "Symbol";
  case 5:
    return "Method";
  default:
    return "Entry";
  }
}

typedef struct {
  char *name;
  const char *kind;
} repl_help_item_t;

typedef struct {
  repl_help_item_t *data;
  size_t len;
  size_t cap;
} repl_help_items_t;

static void repl_help_items_free(repl_help_items_t *items) {
  if (!items)
    return;
  for (size_t i = 0; i < items->len; ++i)
    free(items->data[i].name);
  free(items->data);
  items->data = NULL;
  items->len = 0;
  items->cap = 0;
}

static void repl_help_items_add(repl_help_items_t *items, const char *name,
                                const char *kind) {
  if (!items || !name || !*name)
    return;
  for (size_t i = 0; i < items->len; ++i) {
    if (strcmp(items->data[i].name, name) == 0)
      return;
  }
  if (items->len == items->cap) {
    size_t new_cap = items->cap ? items->cap * 2 : 16;
    repl_help_item_t *data = realloc(items->data, new_cap * sizeof(*data));
    if (!data)
      return;
    items->data = data;
    items->cap = new_cap;
  }
  items->data[items->len].name = ny_strdup(name);
  items->data[items->len].kind = kind;
  items->len += 1;
}

static void repl_collect_namespace_modules(repl_help_items_t *items,
                                           const char *root) {
  if (!items || !root || !*root)
    return;
  size_t root_len = strlen(root);
  for (size_t i = 0; i < ny_std_module_count(); ++i) {
    const char *name = ny_std_module_name(i);
    if (strncmp(name, root, root_len) != 0 || name[root_len] != '.')
      continue;
    const char *next = name + root_len + 1;
    size_t seg_len = 0;
    while (next[seg_len] && next[seg_len] != '.')
      seg_len++;
    if (seg_len == 0 || root_len + 1 + seg_len >= 512)
      continue;
    char child[512];
    snprintf(child, sizeof(child), "%s.%.*s", root, (int)seg_len, next);
    repl_help_items_add(items, child,
                        next[seg_len] == '\0' ? "Module" : "Namespace");
  }
}

static void repl_collect_namespace_members(repl_help_items_t *items,
                                           const doc_list_t *docs,
                                           const char *root) {
  if (!items || !docs || !root || !*root)
    return;
  size_t root_len = strlen(root);
  for (size_t i = 0; i < docs->len; ++i) {
    const ny_doc_entry *entry = &docs->data[i];
    if (!entry->name || strncmp(entry->name, root, root_len) != 0 ||
        entry->name[root_len] != '.')
      continue;
    const char *sub = entry->name + root_len + 1;
    if (!*sub || strchr(sub, '.') || entry->kind == 2)
      continue;
    repl_help_items_add(items, entry->name, repl_doc_kind_name(entry->kind));
  }
}

static void repl_print_help_items(const char *title,
                                  const repl_help_items_t *items);

static int repl_print_help_index(const doc_list_t *docs, const char *query) {
  if (!docs || !query)
    return 0;
  bool keywords = strcmp(query, "keywords") == 0;
  bool internals = strcmp(query, "internals") == 0;
  if (!keywords && !internals)
    return 0;

  repl_help_items_t items = {0};
  for (size_t i = 0; i < docs->len; ++i) {
    const ny_doc_entry *entry = &docs->data[i];
    if (!entry->name)
      continue;
    bool is_internal = strncmp(entry->name, "__", 2) == 0 ||
                       strncmp(entry->name, "rt_", 3) == 0 ||
                       strncmp(entry->name, "ny_", 3) == 0;
    if ((keywords && (entry->kind == 6 || entry->kind == 7)) ||
        (internals && is_internal && (entry->kind == 3 || entry->kind == 4)))
      repl_help_items_add(&items, entry->name,
                          keywords
                              ? (entry->kind == 7 ? "Type" : "Language form")
                              : "Runtime builtin");
  }
  if (items.len == 0) {
    repl_help_items_free(&items);
    return 0;
  }
  repl_print_help_items(keywords ? "Language keywords and forms"
                                 : "Runtime and compiler internals",
                        &items);
  printf("  Tip: use `:help <name>` or put the cursor on a name and press F1 "
         "for details.\n\n");
  repl_help_items_free(&items);
  return 1;
}

static void repl_print_help_items(const char *title,
                                  const repl_help_items_t *items) {
  if (!items || items->len == 0)
    return;
  printf("\n%s%s:%s\n", clr(NY_CLR_BOLD NY_CLR_CYAN), title, clr(NY_CLR_RESET));
  for (size_t i = 0; i < items->len; ++i) {
    printf("  %-32s %s%s%s\n", items->data[i].name, clr(NY_CLR_GRAY),
           items->data[i].kind, clr(NY_CLR_RESET));
  }
}

static int repl_print_namespace_help(doc_list_t *docs, const char *query) {
  char root[256];
  bool wants_children = false;
  repl_trim_help_root(query, root, sizeof(root), &wants_children);
  if (!root[0])
    return 0;

  bool is_pkg = repl_is_known_package(root);
  int mod_idx = is_pkg ? -1 : ny_std_find_module_by_name(root);
  const char *canon =
      (mod_idx >= 0) ? ny_std_module_name((size_t)mod_idx) : root;
  bool has_children = repl_namespace_has_children(canon);
  if (!is_pkg && mod_idx < 0 && !has_children)
    return 0;

  if (mod_idx >= 0)
    repl_load_module_docs(docs, canon);

  int printed = 0;
  if (mod_idx >= 0 && !wants_children) {
    printed = doclist_print(docs, canon);
  } else if (is_pkg) {
    printf("\n%sPackage '%s'%s\n", clr(NY_CLR_BOLD), root, clr(NY_CLR_RESET));
    printed = 1;
  } else if (has_children) {
    printf("\n%sNamespace '%s'%s\n", clr(NY_CLR_BOLD), canon,
           clr(NY_CLR_RESET));
    printed = 1;
  }

  repl_help_items_t modules = {0};
  repl_help_items_t members = {0};
  repl_collect_namespace_modules(&modules, canon);
  if (!is_pkg)
    repl_collect_namespace_members(&members, docs, canon);
  repl_print_help_items(mod_idx >= 0 ? "Submodules" : "Namespaces", &modules);
  if (!is_pkg)
    repl_print_help_items("Members", &members);
  if (modules.len == 0 && members.len == 0 && printed &&
      (is_pkg || wants_children || has_children)) {
    printf("  %s(no direct members)%s\n", clr(NY_CLR_GRAY), clr(NY_CLR_RESET));
  }
  printed = printed || modules.len > 0 || members.len > 0;
  repl_help_items_free(&modules);
  repl_help_items_free(&members);
  if (printed)
    printf("\n");
  return printed;
}

static void map_rt_syms_persistent(LLVMModuleRef mod,
                                   LLVMExecutionEngineRef ee) {
#define RT_DEF(name, p, args, sig, doc) {name, __extension__ (void *)p}, {#p, __extension__ (void *)p},
#define RT_GV(name, p, t, doc) {name, (void *)&p},
#ifdef _WIN32
#ifdef rt_argc
#undef rt_argc
#endif
#ifdef rt_argv
#undef rt_argv
#endif
#endif
  struct {
    const char *n;
    void *p;
  } syms[] = {
#include "code/backend/runtime/defs.h"
      {NULL, NULL}};
#undef RT_DEF
#undef RT_GV
  LLVMContextRef _ctx2 = LLVMGetModuleContext(mod);
  LLVMTypeRef _i64_2 = LLVMInt64TypeInContext(_ctx2);
  for (int i = 0; syms[i].n; ++i) {
    LLVMValueRef _ex2 = LLVMGetNamedFunction(mod, syms[i].n);
    if (_ex2) {
      LLVMAddGlobalMapping(ee, _ex2, syms[i].p);
    } else {
      LLVMTypeRef _p2[3] = {_i64_2, _i64_2, _i64_2};
      LLVMAddGlobalMapping(
          ee,
          LLVMAddFunction(mod, syms[i].n, LLVMFunctionType(_i64_2, _p2, 3, 0)),
          syms[i].p);
    }
    for (LLVMValueRef f = LLVMGetFirstFunction(mod); f;
         f = LLVMGetNextFunction(f)) {
      if (!LLVMIsDeclaration(f))
        continue;
      const char *fn = LLVMGetValueName(f);
      const char *tail = fn ? strrchr(fn, '.') : NULL;
      if (tail && strcmp(tail + 1, syms[i].n) == 0)
        LLVMAddGlobalMapping(ee, f, syms[i].p);
    }
  }
  for (LLVMValueRef f = LLVMGetFirstFunction(mod); f;
       f = LLVMGetNextFunction(f)) {
    if (!LLVMIsDeclaration(f) || !LLVMGetFirstUse(f))
      continue;
    const char *name = LLVMGetValueName(f);
    if (!name || !*name || strncmp(name, "llvm.", 5) == 0)
      continue;
    void *ptr = ny_jit_resolve_symbol(name);
    const char *tail = strrchr(name, '.');
    if (!ptr && tail && tail[1])
      ptr = ny_jit_resolve_symbol(tail + 1);
    if (ptr)
      LLVMAddGlobalMapping(ee, f, ptr);
  }
}

static void repl_init_engine(std_mode_t mode, doc_list_t *docs) {
  if (g_repl_ctx)
    return;

  LLVMInitializeNativeTarget();
  LLVMInitializeNativeAsmPrinter();

  g_repl_ctx = LLVMContextCreate();
  LLVMModuleRef mod =
      LLVMModuleCreateWithNameInContext("repl_base", g_repl_ctx);

  ny_llvm_prepare_module(mod, 1);
  g_repl_builder = LLVMCreateBuilderInContext(g_repl_ctx);

  const char *std_init_fn_name = NULL;
  if (mode != STD_MODE_NONE) {

    const char *prebuilt = getenv("NYTRIX_STD_PREBUILT");
    if (!prebuilt || ny_access(prebuilt, R_OK) != 0) {
      prebuilt = getenv("NYTRIX_CORE_PATH");
      if (!prebuilt || ny_access(prebuilt, R_OK) != 0)
        prebuilt = getenv("NYTRIX_STD_PATH");
    }
    if ((!prebuilt || ny_access(prebuilt, R_OK) != 0)) {
      const char *build_std = getenv("NYTRIX_BUILD_STD_PATH");
      if (build_std && ny_access(build_std, R_OK) == 0)
        prebuilt = build_std;
    }
    if (!prebuilt || ny_access(prebuilt, R_OK) != 0) {
      char *exe_dir = ny_get_executable_dir();
      if (exe_dir) {
        static char path_buf[4096];
        snprintf(path_buf, sizeof(path_buf), "%s/core.ny", exe_dir);
        if (ny_access(path_buf, R_OK) == 0)
          prebuilt = path_buf;
        else {
#ifdef NYTRIX_INSTALL_DATADIR
          snprintf(path_buf, sizeof(path_buf), "%s/../%s/nytrix/core.ny",
                   exe_dir, NYTRIX_INSTALL_DATADIR);
#else
          snprintf(path_buf, sizeof(path_buf), "%s/../share/nytrix/core.ny",
                   exe_dir);
#endif
          if (ny_access(path_buf, R_OK) == 0)
            prebuilt = path_buf;
        }
      }
    }
    if (!prebuilt || ny_access(prebuilt, R_OK) != 0) {
#ifdef NYTRIX_CORE_PATH
      if (ny_access(NYTRIX_CORE_PATH, R_OK) == 0)
        prebuilt = NYTRIX_CORE_PATH;
#endif
    }

    if (mode == STD_MODE_FULL && prebuilt && ny_access(prebuilt, R_OK) == 0) {
      g_std_src_cached_persistent = repl_read_file(prebuilt);
    }
    if (!g_std_src_cached_persistent)
      g_std_src_cached_persistent = ny_build_std_source(NULL, 0, mode, 0, NULL);

    if (g_std_src_cached_persistent) {
      parser_t parser;
      parser_init(&parser, g_std_src_cached_persistent, "<repl_std>");
      parser_add_module_features(&parser, NY_MODULE_FEATURE_STDLIB);
      program_t *prog = malloc(sizeof(program_t));
      *prog = parse_program(&parser);
      if (!parser.had_error) {
        if (docs)
          doclist_add_from_prog(docs, prog);
        codegen_init_with_context(&g_repl_cg, prog, parser.arena, mod,
                                  g_repl_ctx, g_repl_builder);
        g_repl_cg.prog_owned = true;
        codegen_prepare(&g_repl_cg);
        if (!g_repl_cg.had_error &&
            ny_type_pipeline_validate_semantics(
                prog, &g_repl_cg, "<repl_std>", false,
                NY_TYPE_PIPELINE_STAGE_TRAIT, NULL, true, NULL) != 0)
          g_repl_cg.had_error = true;
        char nyr_err[512] = {0};
        if (!g_repl_cg.had_error &&
            ny_pipeline_emit_llvm_program(&g_repl_cg, prog, g_repl_options,
                                          nyr_err, sizeof(nyr_err))) {
          std_init_fn_name = "_ny_top_entry";
        } else if (nyr_err[0]) {
          fprintf(stderr, "REPL std initialization NYIR failed: %s\n", nyr_err);
          g_repl_cg.had_error = true;
        }
        ny_llvm_apply_host_attrs(mod);
      } else {
        program_free(prog, parser.arena);
        free(prog);
      }
    }
  } else {
    codegen_init_with_context(&g_repl_cg, NULL, NULL, mod, g_repl_ctx,
                              g_repl_builder);
  }
  struct LLVMMCJITCompilerOptions options;
  ny_jit_init_options(&options, mod);
  options.OptLevel = (unsigned)g_repl_opt_level;
  {
    const char *jit_opt = getenv("NYTRIX_REPL_JIT_OPT");
    if (jit_opt && *jit_opt) {
      int lvl = 0;
      if (ny_parse_int(jit_opt, &lvl)) {
        if (lvl < 0)
          lvl = 0;
        if (lvl > 3)
          lvl = 3;
        options.OptLevel = (unsigned)lvl;
      }
    }
  }
  {
    const char *fast_isel = getenv("NYTRIX_REPL_FAST_ISEL");
    if (fast_isel && *fast_isel)
      options.EnableFastISel = ny_env_is_truthy(fast_isel) ? 1 : 0;
    else if (!ny_module_target_is_apple_arm64(mod))
      options.EnableFastISel = 1;
  }
  char *err = NULL;
  if (LLVMCreateMCJITCompilerForModule(&g_repl_ee, mod, &options,
                                       sizeof(options), &err) != 0) {
    fprintf(stderr, "JIT Error: %s\n", err);
    LLVMDisposeMessage(err);
  } else {
    map_rt_syms_persistent(mod, g_repl_ee);
    register_jit_symbols(g_repl_ee, mod, &g_repl_cg);
    ny_jit_write_perf_map(g_repl_ee, mod);
    if (std_init_fn_name) {
      uint64_t init_addr = LLVMGetFunctionAddress(g_repl_ee, std_init_fn_name);
      if (init_addr && !ny_jit_prepare_execution(init_addr)) {
        fprintf(stderr, "JIT code memory is not executable\n");
        init_addr = 0;
      }
      if (init_addr) {
        char *saved_trace = repl_dup_env_value("NYTRIX_TRACE");
        char *saved_calls = repl_dup_env_value("NYTRIX_TRACE_CALLS");
        char *saved_values = repl_dup_env_value("NYTRIX_TRACE_VALUES");
        char *saved_verbose = repl_dup_env_value("NYTRIX_TRACE_VERBOSE");
        char *saved_filter = repl_dup_env_value("NYTRIX_TRACE_FILTER");
        int saved_trace_requested = g_trace_requested;
        int saved_trace_suspended = g_trace_suspended;
        repl_unsetenv_force("NYTRIX_TRACE");
        repl_unsetenv_force("NYTRIX_TRACE_CALLS");
        repl_unsetenv_force("NYTRIX_TRACE_VALUES");
        repl_unsetenv_force("NYTRIX_TRACE_VERBOSE");
        repl_unsetenv_force("NYTRIX_TRACE_FILTER");
        g_trace_requested = 0;
        g_trace_suspended = 1;
        rt_trace_refresh_env();
        ny_elevate_enter();
        ((int64_t (*)(void))init_addr)();
        ny_elevate_leave();
        if (saved_trace)
          repl_setenv_force("NYTRIX_TRACE", saved_trace);
        if (saved_calls)
          repl_setenv_force("NYTRIX_TRACE_CALLS", saved_calls);
        if (saved_values)
          repl_setenv_force("NYTRIX_TRACE_VALUES", saved_values);
        if (saved_verbose)
          repl_setenv_force("NYTRIX_TRACE_VERBOSE", saved_verbose);
        if (saved_filter)
          repl_setenv_force("NYTRIX_TRACE_FILTER", saved_filter);
        if (!saved_trace)
          repl_unsetenv_force("NYTRIX_TRACE");
        if (!saved_calls)
          repl_unsetenv_force("NYTRIX_TRACE_CALLS");
        if (!saved_values)
          repl_unsetenv_force("NYTRIX_TRACE_VALUES");
        if (!saved_verbose)
          repl_unsetenv_force("NYTRIX_TRACE_VERBOSE");
        if (!saved_filter)
          repl_unsetenv_force("NYTRIX_TRACE_FILTER");
        g_trace_requested = saved_trace_requested;
        g_trace_suspended = saved_trace_suspended;
        rt_trace_refresh_env();
        free(saved_trace);
        free(saved_calls);
        free(saved_values);
        free(saved_verbose);
        free(saved_filter);
      }
    }
  }
}

static void repl_shutdown_engine(void) {
  LLVMExecutionEngineRef ee = g_repl_ee;
  LLVMModuleRef module = g_repl_cg.module;
  LLVMContextRef ctx = g_repl_ctx;

  g_repl_ee = NULL;
  g_repl_builder = NULL;
  g_repl_ctx = NULL;
  g_repl_cg.ee = NULL;
  g_repl_cg.llvm_ctx_owned = false;
  if (g_repl_cg.alloca_builder) {
    LLVMDisposeBuilder(g_repl_cg.alloca_builder);
    g_repl_cg.alloca_builder = NULL;
  }
  if (g_repl_cg.builder) {
    LLVMDisposeBuilder(g_repl_cg.builder);
    g_repl_cg.builder = NULL;
  }
  if (ee) {
    LLVMDisposeExecutionEngine(ee);
    module = NULL;
    g_repl_cg.module = NULL;
  } else if (module) {
    LLVMDisposeModule(module);
    g_repl_cg.module = NULL;
  }
  codegen_dispose(&g_repl_cg);
  memset(&g_repl_cg, 0, sizeof(codegen_t));

  if (ctx) {
    LLVMContextDispose(ctx);
  }
  g_eval_count = 0;
  if (g_std_src_cached_persistent) {
    free(g_std_src_cached_persistent);
    g_std_src_cached_persistent = NULL;
  }
  vec_free(&g_repl_loading_modules);
  repl_free_import_programs();
  repl_free_persistent_sources();
}

static void repl_drop_engine_refs_on_exit(void) {
  g_repl_ee = NULL;
  g_repl_builder = NULL;
  g_repl_ctx = NULL;
  memset(&g_repl_cg, 0, sizeof(codegen_t));
  g_eval_count = 0;
  if (g_std_src_cached_persistent) {
    free(g_std_src_cached_persistent);
    g_std_src_cached_persistent = NULL;
  }
  vec_free(&g_repl_loading_modules);
  repl_free_import_programs();
  repl_free_persistent_sources();
}

static bool repl_stmt_defines_zero_arg_main(stmt_t *stmt) {
  return stmt && stmt->kind == NY_S_FUNC && stmt->as.fn.name &&
         strcmp(stmt->as.fn.name, "main") == 0 && stmt->as.fn.params.len == 0;
}

static bool repl_program_has_zero_arg_main(program_t *prog) {
  if (!prog)
    return false;
  for (size_t i = 0; i < prog->body.len; ++i) {
    if (repl_stmt_defines_zero_arg_main(prog->body.data[i]))
      return true;
  }
  return false;
}

static bool repl_source_mentions_main_guard(const char *src) {
  return src && strstr(src, "__main") != NULL;
}

static bool repl_program_wants_auto_main(program_t *prog, const char *src,
                                         int from_init) {
  return !from_init && !repl_source_mentions_main_guard(src) &&
         repl_program_has_zero_arg_main(prog) &&
         !ny_program_has_top_zero_arg_call_named(prog, "main");
}

static char *repl_body_with_auto_main(const char *body) {
  static const char call[] = "\nif(true){\n   main()\n}\n";
  size_t body_len = body ? strlen(body) : 0;
  size_t call_len = sizeof(call) - 1;
  char *out = malloc(body_len + call_len + 1);
  if (!out)
    return NULL;
  if (body_len)
    memmove(out, body, body_len);
  memmove(out + body_len, call, call_len + 1);
  return out;
}

static bool repl_source_wants_auto_main(const char *src, int from_init) {
  if (!src || !strstr(src, "fn main") || repl_source_mentions_main_guard(src))
    return false;
  parser_t ps;
  parser_init_quiet(&ps, src, "<repl_input>");
  ps.exit_on_limit = false;
  repl_apply_parser_limits(&ps);
  program_t prog = parse_program(&ps);
  bool wants =
      !ps.had_error && repl_program_wants_auto_main(&prog, src, from_init);
  program_free(&prog, ps.arena);
  return wants;
}

static int repl_eval_snippet(const char *full_input, int is_stmt, char *an,
                             std_mode_t std_mode, int tty_in, doc_list_t *docs,
                             int from_init, int retain_import_program) {
  const char *eval_input = full_input;
  char *eval_input_owned = NULL;
  char *trimmed = ltrim((char *)full_input);
  if (trimmed[0] == '#' && trimmed[1] == '!') {
    const char *nl = strchr(trimmed, '\n');
    if (nl && nl[1] != '\0') {
      eval_input_owned = ny_strdup(nl + 1);
      eval_input = eval_input_owned;
      trimmed = ltrim(eval_input_owned);
    } else {
      return 0;
    }
  }
  bool auto_main_after_rebuild =
      repl_source_wants_auto_main(eval_input, from_init);
  if (!from_init && g_repl_user_source && *g_repl_user_source) {
    char *persistent_src = NULL;
    if (is_persistent_def(full_input))
      persistent_src = repl_extract_persistent_source(full_input);
    size_t prior_len = strlen(g_repl_user_source);
    size_t input_len = strlen(full_input);
    size_t combined_len = prior_len + input_len + 2;
    char *combined = malloc(combined_len);
    if (!combined) {
      free(persistent_src);
      free(eval_input_owned);
      return 1;
    }
    memmove(combined, g_repl_user_source, prior_len);
    combined[prior_len] = '\n';
    memmove(combined + prior_len + 1, full_input, input_len + 1);
    if (!repl_native_only()) {
      repl_shutdown_engine();
      repl_init_engine(std_mode, docs);
    }
    int status =
        repl_eval_snippet(combined, is_stmt, an, std_mode, tty_in, docs, 1, 0);
    if (status == 0 && persistent_src && *persistent_src) {
      repl_append_user_source(persistent_src);
      repl_update_docs(docs, full_input);
    }
    if (status == 0 && auto_main_after_rebuild)
      status = repl_eval_snippet("if(true){\n   main()\n}", 1, NULL, std_mode,
                                 0, docs, 1, 0);
    free(combined);
    free(persistent_src);
    free(eval_input_owned);
    return status;
  }
  int show_an = (an && std_mode != STD_MODE_NONE && tty_in);
  if (repl_native_only())
    show_an = 0;
  if (show_an) {
    if (strchr(eval_input, '\n')) {
      show_an = 0;
    } else if (!strncmp(trimmed, "def ", 4) || !strncmp(trimmed, "mut ", 4) ||
               !strncmp(trimmed, "fn ", 3) || !strncmp(trimmed, "use ", 4) ||
               !strncmp(trimmed, "while", 5) || !strncmp(trimmed, "for", 3) ||
               !strncmp(trimmed, "if", 2)) {
      show_an = 0;
    } else {
      /*
       * The echo wrapper must only take pure value expressions.  An
       * assignment (`a = 1337`) wrapped as `__repl_show(a = 1337)` parses
       * the left side as a named argument.
       */
      const char *p = trimmed;
      while ((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z') ||
             (*p >= '0' && *p <= '9') || *p == '_')
        p++;
      while (*p == ' ' || *p == '\t')
        p++;
      if (*p == '=' && p[1] != '=')
        show_an = 0;
    }
  }
  /*
   * Any path that can wrap output in the show helper (TTY echo, file echo,
   * the TTY statement rewrite below) needs a resolver-proof definition: the
   * helper is emitted into the snippet itself and depends only on core's
   * print/repr, which the REPL always provides.  Calling core.inspect's
   * repl_show from here previously failed on routes where the snippet's
   * cross-module use was not loaded into the lowering's import set.
   */
  bool repl_show_possible =
      std_mode != STD_MODE_NONE &&
      (tty_in || !is_stmt || (an && std_mode != STD_MODE_NONE));
  const char *repl_show_helper =
      repl_show_possible
          ? "fn __repl_show(any x) any {\n   print(repr(x))\n   x\n}\n"
          : "";
  const char *use_inspect = "";
  const char *use_core = "";
  const char *use_os_prim = "";
  int has_bare_core_use = std_mode != STD_MODE_NONE &&
                          repl_source_has_bare_core_use_text(eval_input);
  if (has_bare_core_use)
    g_repl_core_root_lazy = 1;
  const char *compile_input = eval_input;
  char *compile_input_owned = NULL;
  if (std_mode != STD_MODE_NONE && g_repl_core_root_lazy) {
    compile_input_owned =
        repl_rewrite_lazy_std_qualified_calls(eval_input, docs);
    if (compile_input_owned)
      compile_input = compile_input_owned;

    char *stripped = repl_strip_bare_core_use_statements(compile_input);
    if (stripped) {
      free(compile_input_owned);
      compile_input_owned = stripped;
      compile_input = compile_input_owned;
    }
    if (has_bare_core_use && *ltrim((char *)compile_input) == '\0') {
      repl_enable_lazy_core_root(std_mode, docs);
      free(compile_input_owned);
      free(eval_input_owned);
      return 0;
    }
  }
  char *lazy_imports = NULL;
  repl_lazy_import_std_for_source(compile_input, std_mode, docs, &lazy_imports);
  repl_preload_lazy_imports(lazy_imports, std_mode, docs);
  const char *use_lazy = lazy_imports ? lazy_imports : "";
  if (!from_init && g_repl_exec_trace_compile)
    repl_expand_source(eval_input, "<repl:trace>", g_repl_exec_trace_filter, 1,
                       g_repl_exec_trace_json, g_repl_exec_trace_ir);
  size_t blen = strlen(compile_input) + (an ? strlen(an) : 0) +
                strlen(repl_show_helper) + strlen(use_inspect) +
                strlen(use_core) + strlen(use_os_prim) + strlen(use_lazy) + 128;
  char *body = malloc(blen);
  if (!body) {
    free(compile_input_owned);
    free(lazy_imports);
    free(eval_input_owned);
    return 1;
  }
  if (!is_stmt && !tty_in && std_mode != STD_MODE_NONE)
    snprintf(body, blen, "%s%s%s%s%sreturn __repl_show(%s\n)\n",
             repl_show_helper, use_core, use_os_prim, use_inspect, use_lazy,
             compile_input);
  else if (!is_stmt && !tty_in)
    snprintf(body, blen, "%s%s%s%s%sreturn %s\n", repl_show_helper, use_core,
             use_os_prim, use_inspect, use_lazy, compile_input);
  else if (show_an)
    snprintf(body, blen, "%s%s%s%s%s%s\n__repl_show(%s\n)\n", repl_show_helper,
             use_core, use_os_prim, use_inspect, use_lazy, compile_input, an);
  else
    snprintf(body, blen, "%s%s%s%s%s%s\n", repl_show_helper, use_core,
             use_os_prim, use_inspect, use_lazy, compile_input);
  if (getenv("NYTRIX_REPL_DUMP_BODY"))
    fprintf(stderr, "[repl body]\n%s\n[/repl body]\n", body);
  ny_tick_t t0 = ny_ticks_now();
  ny_tick_t t_parse0 = t0;
  parser_t ps;
  parser_init(&ps, body, "<repl_input>");
  if (retain_import_program)
    parser_add_module_features(&ps, NY_MODULE_FEATURE_STDLIB);
  ps.exit_on_limit = false;
  repl_apply_parser_limits(&ps);
  program_t *pr = malloc(sizeof(program_t));
  if (!pr) {
    program_free(&(program_t){0}, ps.arena);
    free(body);
    free(compile_input_owned);
    free(lazy_imports);
    free(eval_input_owned);
    return 1;
  }
  *pr = parse_program(&ps);
  if (!ps.had_error &&
      repl_program_wants_auto_main(pr, eval_input, from_init)) {
    char *body_with_main = repl_body_with_auto_main(body);
    if (body_with_main) {
      program_free(pr, ps.arena);
      free(body);
      body = body_with_main;
      parser_init(&ps, body, "<repl_input>");
      if (retain_import_program)
        parser_add_module_features(&ps, NY_MODULE_FEATURE_STDLIB);
      ps.exit_on_limit = false;
      repl_apply_parser_limits(&ps);
      *pr = parse_program(&ps);
    }
  }
  ny_tick_t t_parse1 = ny_ticks_now();
  int last_status = 0;
  bool persistent = false;
  bool rebuild_persistent = false;
  if (!ps.had_error) {
    repl_debug_stage("parsed");
    if (repl_program_has_bare_core_use(pr))
      g_repl_core_root_lazy = 1;
    if (std_mode != STD_MODE_NONE && tty_in && pr->body.len > 0) {
      for (size_t i = 0; i < pr->body.len; ++i) {
        stmt_t *stmt = pr->body.data[i];
        if (stmt->kind != NY_S_EXPR ||
            !repl_should_echo_expr(stmt->as.expr.expr))
          continue;
        /*
         * Never wrap assignments: `__repl_show(a = 1337)` parses the left
         * side as a named argument, which has no matching parameter.
         */
        if (stmt->as.expr.expr->kind == NY_E_BINARY &&
            stmt->as.expr.expr->as.binary.op &&
            strcmp(stmt->as.expr.expr->as.binary.op, "=") == 0)
          continue;
        expr_t *callee = expr_new(ps.arena, NY_E_IDENT, stmt->tok);
        callee->as.ident.name = "__repl_show";
        expr_t *call = expr_new(ps.arena, NY_E_CALL, stmt->tok);
        call->as.call.callee = callee;
        call_arg_t arg = {0};
        arg.val = stmt->as.expr.expr;
        vec_push(&call->as.call.args, arg);
        stmt->as.expr.expr = call;
      }
    }
    ny_tick_t t_preload0 = ny_ticks_now();
    for (size_t i = 0; i < pr->body.len; ++i) {
      stmt_t *s = pr->body.data[i];
      if (s->kind == NY_S_USE && s->as.use.module) {
        repl_debug_stage("preload-use");
        repl_ensure_module(s->as.use.module, std_mode, docs);
      }
    }
    repl_debug_stage("preload-done");
    ny_tick_t t_preload1 = ny_ticks_now();
    if (repl_native_only()) {
      char *native_trimmed = ltrim((char *)eval_input);
      bool function_definition = !strncmp(native_trimmed, "fn ", 3);
      if (function_definition && !from_init) {
        char *persistent_src = repl_extract_persistent_source(eval_input);
        if (persistent_src && *persistent_src) {
          repl_append_user_source(persistent_src);
          repl_update_docs(docs, eval_input);
        }
        free(persistent_src);
        program_free(pr, ps.arena);
        free(pr);
        free(body);
        free(compile_input_owned);
        free(lazy_imports);
        free(eval_input_owned);
        return 0;
      }
      nyr_jit_image_t image = {0};
      char native_err[512] = {0};
      ny_options native_opt = *g_repl_options;
      native_opt.native_only = true;
#if defined(__aarch64__) || defined(_M_ARM64)
      native_opt.native_backend = NY_NATIVE_BACKEND_AARCH64;
#else
      native_opt.native_backend = NY_NATIVE_BACKEND_X86_64;
#endif
      program_t combined_nir = {0};
      const program_t *compile_prog = pr;
      if (g_repl_cg.prog || g_repl_import_programs.len > 0) {
        combined_nir = repl_program_with_import_modules(pr);
        compile_prog = &combined_nir;
      }
      if (!ny_pipeline_jit_compile(compile_prog, &native_opt, &image,
                                   native_err, sizeof(native_err))) {
        fprintf(stderr, "Native REPL input is unsupported: %s\n",
                native_err[0] ? native_err : "unsupported native shape");
        last_status = 1;
      } else if (!ny_jit_prepare_execution((uint64_t)(uintptr_t)image.entry)) {
        fprintf(stderr, "JIT code memory is not executable\n");
        nyr_jit_image_free(&image);
        last_status = 1;
      } else {
        ny_elevate_enter();
        int64_t result = (__extension__ (int64_t (*)(void))image.entry)();
        ny_elevate_leave();
        rt_print_flush();
        if (!is_stmt && tty_in)
          printf("%lld\n", (long long)result);
        nyr_jit_image_free(&image);
        last_status = 0;
      }
      if (last_status == 0 && !from_init && is_persistent_def(eval_input)) {
        char *persistent_src = repl_extract_persistent_source(eval_input);
        if (persistent_src && *persistent_src) {
          repl_append_user_source(persistent_src);
          repl_update_docs(docs, eval_input);
        }
        free(persistent_src);
      }
      if (compile_prog != pr)
        vec_free(&combined_nir.body);
      program_free(pr, ps.arena);
      free(pr);
      free(body);
      free(compile_input_owned);
      free(lazy_imports);
      free(eval_input_owned);
      return last_status;
    }
    LLVMModuleRef eval_mod =
        LLVMModuleCreateWithNameInContext("repl_eval", g_repl_ctx);
    ny_llvm_prepare_module(eval_mod, g_repl_opt_level);
    LLVMBuilderRef eval_builder = LLVMCreateBuilderInContext(g_repl_ctx);
    codegen_t cg;
    codegen_init_with_context(&cg, pr, ps.arena, eval_mod, g_repl_ctx,
                              eval_builder);
    cg.is_repl = true;
    cg.auto_purity_infer = false;
    bool embed_repl_std = false;
#ifdef __APPLE__
    embed_repl_std = (std_mode != STD_MODE_NONE && g_repl_cg.prog != NULL);
#endif
    cg.skip_stdlib = (std_mode != STD_MODE_NONE && !embed_repl_std);
    if (embed_repl_std) {
      vec_push(&cg.extra_progs, g_repl_cg.prog);
      codegen_module_graph_changed(&cg);
    }
    for (size_t i = 0; i < g_repl_cg.fun_sigs.len; i++) {
      fun_sig s = g_repl_cg.fun_sigs.data[i];
      s.owned = false;
      vec_push(&cg.fun_sigs, s);
    }
    for (size_t i = 0; i < g_repl_cg.global_vars.len; i++) {
      binding b = g_repl_cg.global_vars.data[i];
      b.owned = false;
      vec_push(&cg.global_vars, b);
    }
    for (size_t i = 0; i < g_repl_cg.aliases.len; i++) {
      binding b = g_repl_cg.aliases.data[i];
      b.owned = false;
      vec_push(&cg.aliases, b);
    }
    for (size_t i = 0; i < g_repl_cg.import_aliases.len; i++) {
      binding b = g_repl_cg.import_aliases.data[i];
      b.owned = false;
      vec_push(&cg.import_aliases, b);
    }
    for (size_t i = 0; i < g_repl_cg.user_import_aliases.len; i++) {
      binding b = g_repl_cg.user_import_aliases.data[i];
      b.owned = false;
      vec_push(&cg.user_import_aliases, b);
    }
    for (size_t i = 0; i < g_repl_cg.enums.len; i++) {
      enum_def_t *e = g_repl_cg.enums.data[i];
      if (e)
        vec_push(&cg.enums, e);
    }
    for (size_t i = 0; i < g_repl_cg.layouts.len; i++) {
      layout_def_t *layout = g_repl_cg.layouts.data[i];
      if (layout)
        vec_push(&cg.layouts, layout);
    }
    if (std_mode == STD_MODE_NONE) {
      for (size_t i = 0; i < g_repl_cg.use_modules.len; i++)
        vec_push(&cg.use_modules, ny_strdup(g_repl_cg.use_modules.data[i]));
    }
    for (size_t i = 0; i < g_repl_cg.user_use_modules.len; i++) {
      vec_push(&cg.user_use_modules,
               ny_strdup(g_repl_cg.user_use_modules.data[i]));
    }
    for (size_t i = 0; i < g_repl_cg.links.len; i++) {
      vec_push(&cg.links, ny_strdup(g_repl_cg.links.data[i]));
    }
    repl_rebind_persistent_symbols(&cg);
    ny_tick_t t_codegen0 = ny_ticks_now();
    repl_debug_stage("codegen-prepare");
    codegen_prepare(&cg);
    if (!cg.had_error &&
        ny_type_pipeline_validate_semantics(pr, &cg, cg.source_main_file, false,
                                            NY_TYPE_PIPELINE_STAGE_TRAIT, NULL,
                                            true, NULL) != 0)
      cg.had_error = true;
    repl_debug_stage("codegen-emit");
    char fn_name[64];
    snprintf(fn_name, sizeof(fn_name), "__eval_%d", g_eval_count++);
    char nyr_err[512] = {0};
    program_t combined_nir = {0};
    const program_t *compile_prog = pr;
    if (g_repl_cg.prog || g_repl_import_programs.len > 0) {
      combined_nir = repl_program_with_import_modules(pr);
      compile_prog = &combined_nir;
    }
    if (!cg.had_error &&
        !ny_pipeline_emit_llvm_program(&cg, compile_prog, g_repl_options,
                                       nyr_err, sizeof(nyr_err))) {
      fprintf(stderr, "REPL snippet NYIR failed: %s\n",
              nyr_err[0] ? nyr_err : "unsupported snippet");
      cg.had_error = true;
    }
    if (compile_prog != pr)
      vec_free(&combined_nir.body);
    LLVMValueRef eval_fn = LLVMGetNamedFunction(eval_mod, "_ny_top_entry");
    if (eval_fn)
      LLVMSetValueName2(eval_fn, fn_name, strlen(fn_name));
    repl_debug_stage("codegen-script");
    ny_llvm_apply_host_attrs(eval_mod);
    repl_debug_stage("codegen-done");
    if (!from_init && g_repl_exec_trace_compile && !cg.had_error &&
        g_repl_exec_trace_ir) {
      char *module_ir = LLVMPrintModuleToString(eval_mod);
      repl_print_llvm_ir(module_ir, fn_name);
      LLVMDisposeMessage(module_ir);
    }
    ny_tick_t t_codegen1 = ny_ticks_now();
    if (cg.had_error) {
      if (!from_init)
        fprintf(stderr, "REPL input failed during compilation.\n");
      last_status = 1;
    } else if (g_repl_ee) {
      ny_tick_t t_jit0 = ny_ticks_now();
      size_t existing_map_len = 0;
      repl_pending_fn_mapping_t *existing_maps =
          repl_collect_existing_jit_function_mappings(g_repl_ee, eval_mod, &cg,
                                                      &existing_map_len);
      repl_define_existing_jit_function_trampolines(existing_maps,
                                                    existing_map_len);
      repl_debug_ir(eval_mod);
      repl_debug_stage("jit-apply-maps-pre");
      repl_apply_existing_jit_function_mappings(g_repl_ee, existing_maps,
                                                existing_map_len);
      /*
       * Bind every resolvable declaration to its address before MCJIT owns
       * the module: mappings added afterwards left `use core.math`'s
       * initializer calling rt_tag through a null pointer.
       */
      ny_jit_register_module_symbols(eval_mod, &cg);
      repl_debug_stage("jit-add-module");
      LLVMAddModule(g_repl_ee, eval_mod);
      repl_debug_stage("jit-apply-maps");
      repl_apply_existing_jit_function_mappings(g_repl_ee, existing_maps,
                                                existing_map_len);
      free(existing_maps);
      repl_debug_stage("jit-map-rt");
      map_rt_syms_persistent(eval_mod, g_repl_ee);
      repl_debug_stage("jit-register-symbols");
      register_jit_symbols(g_repl_ee, eval_mod, &cg);
      if (cg.had_error) {
        last_status = 1;
        LLVMRemoveModule(g_repl_ee, eval_mod, NULL, NULL);
        codegen_dispose(&cg);
        return 1;
      }
      for (size_t i = 0; i < cg.interns.len; i++) {
        if (cg.interns.data[i].gv)
          LLVMAddGlobalMapping(g_repl_ee, cg.interns.data[i].gv,
                               (void *)((char *)cg.interns.data[i].data - 64));
        if (cg.interns.data[i].val)
          LLVMAddGlobalMapping(g_repl_ee, cg.interns.data[i].val,
                               &cg.interns.data[i].data);
      }
      (void)cg.global_vars;
      repl_debug_stage("jit-get-address");
      uint64_t addr = LLVMGetFunctionAddress(g_repl_ee, fn_name);
      if (addr && !ny_jit_prepare_execution(addr)) {
        fprintf(stderr, "JIT code memory is not executable\n");
        last_status = 1;
        addr = 0;
      }
      if (addr)
        ny_jit_append_perf_map(g_repl_ee, eval_mod);
      if (addr) {
        repl_debug_stage("jit-call");
        int interrupted = 0;
#ifndef _WIN32
        int panicked = 0;
#endif
        int saved_trace_suspended = g_trace_suspended;
        if (from_init)
          g_trace_suspended = 1;
#ifndef _WIN32
        g_repl_eval_active = 1;
        if (!g_repl_sigint) {
          jmp_buf _pb2;
          _rpe _pe2;
          _pe2.env = &_pb2;
          _pe2.defer_base = 0;
          if (g_panic_env_stack.len >= g_panic_env_stack.cap) {
            size_t _nc2 = g_panic_env_stack.cap ? g_panic_env_stack.cap * 2 : 8;
            void *_tmp2 = realloc(g_panic_env_stack.data, _nc2 * sizeof(_rpe));
            if (!_tmp2) {
              last_status = 1;
              g_repl_eval_active = 0;
              g_trace_suspended = saved_trace_suspended;
              return 1;
            }
            g_panic_env_stack.data = _tmp2;
            g_panic_env_stack.cap = _nc2;
          }
          g_panic_env_stack.data[g_panic_env_stack.len++] = _pe2;
          ny_elevate_enter();
          if (_setjmp(_pb2) == 0) {
            rt_trace_func(0);
            ((void (*)(void))addr)();
            repl_debug_stage("jit-return");
          } else {
            panicked = 1;
          }
          ny_elevate_leave();
          g_panic_env_stack.len--;
        }
        g_repl_eval_active = 0;
        if (g_repl_sigint) {
          interrupted = 1;
          last_status = 1;
        } else if (panicked) {
          repl_print_panic_value(rt_get_panic_val());
          last_status = 1;
        } else {
          last_status = 0;
        }
#else
        ((void (*)(void))addr)();
        last_status = 0;
#endif
        rt_print_flush();
        g_trace_suspended = saved_trace_suspended;
        ny_tick_t t_jit1 = ny_ticks_now();
        char *del_name = NULL;
        if (!interrupted && !strncmp(trimmed, "del ", 4)) {
          char *up = trimmed + 4;
          while (*up == ' ' || *up == '\t')
            up++;
          char *uend = up;
          while (*uend && !isspace((unsigned char)*uend) && *uend != ';')
            uend++;
          if (uend > up)
            del_name = ny_strndup(up, (size_t)(uend - up));
        }
        if (del_name) {
          repl_remove_def(del_name);
          free(del_name);
        } else if (!interrupted && is_persistent_def(eval_input)) {
          persistent = true;
          if (!from_init) {
            char *persistent_src = repl_extract_persistent_source(eval_input);
            if (persistent_src && *persistent_src) {
              repl_append_user_source(persistent_src);
            }
            free(persistent_src);
          }
          if (!from_init)
            repl_update_docs(docs, eval_input);
          for (size_t i = 0; i < cg.fun_sigs.len; i++) {
            if (i >= g_repl_cg.fun_sigs.len) {
              fun_sig s = repl_owned_fun_sig_copy(&cg.fun_sigs.data[i]);
              vec_push(&g_repl_cg.fun_sigs, s);
            }
          }
          for (size_t i = 0; i < cg.global_vars.len; i++) {
            if (i >= g_repl_cg.global_vars.len) {
              binding b = cg.global_vars.data[i];
              if (b.value)
                LLVMSetLinkage(b.value, LLVMExternalLinkage);
              b.name = ny_strdup(b.name);
              b.owned = true;
              vec_push(&g_repl_cg.global_vars, b);
            }
          }
          for (size_t i = 0; i < cg.aliases.len; i++) {
            if (i >= g_repl_cg.aliases.len) {
              binding alias_b = cg.aliases.data[i];
              alias_b.name = ny_strdup(alias_b.name);
              alias_b.stmt_t = (void *)ny_strdup((char *)alias_b.stmt_t);
              alias_b.owned = true;
              vec_push(&g_repl_cg.aliases, alias_b);
            }
          }
          for (size_t i = 0; i < cg.import_aliases.len; i++) {
            if (i >= g_repl_cg.import_aliases.len) {
              binding import_b = cg.import_aliases.data[i];
              import_b.name = ny_strdup(import_b.name);
              import_b.stmt_t = (void *)ny_strdup((char *)import_b.stmt_t);
              import_b.owned = true;
              vec_push(&g_repl_cg.import_aliases, import_b);
            }
          }
          for (size_t i = 0; i < cg.user_import_aliases.len; i++) {
            if (i >= g_repl_cg.user_import_aliases.len) {
              binding user_import_b = cg.user_import_aliases.data[i];
              user_import_b.name = ny_strdup(user_import_b.name);
              user_import_b.stmt_t =
                  (void *)ny_strdup((char *)user_import_b.stmt_t);
              user_import_b.owned = true;
              vec_push(&g_repl_cg.user_import_aliases, user_import_b);
            }
          }
          for (size_t i = 0; i < cg.enums.len; i++) {
            enum_def_t *src = cg.enums.data[i];
            if (!src || !src->name)
              continue;
            int exists = 0;
            for (size_t j = 0; j < g_repl_cg.enums.len; j++) {
              enum_def_t *dst = g_repl_cg.enums.data[j];
              if (dst && dst->name && strcmp(dst->name, src->name) == 0) {
                exists = 1;
                break;
              }
            }
            if (exists)
              continue;
            enum_def_t *dst = malloc(sizeof(*dst));
            if (!dst)
              continue;
            memset(dst, 0, sizeof(*dst));
            dst->name = ny_strdup(src->name);
            dst->stmt = NULL;
            if (src->members.len > 0) {
              dst->members.cap = src->members.len;
              dst->members.len = src->members.len;
              dst->members.data =
                  malloc(sizeof(enum_member_def_t) * dst->members.cap);
              if (dst->members.data) {
                for (size_t k = 0; k < src->members.len; k++) {
                  enum_member_def_t *sm = &src->members.data[k];
                  dst->members.data[k].name =
                      sm->name ? ny_strdup(sm->name) : NULL;
                  dst->members.data[k].value = sm->value;
                }
              } else {
                dst->members.cap = 0;
                dst->members.len = 0;
              }
            }
            vec_push(&g_repl_cg.enums, dst);
          }
          for (size_t i = 0; i < cg.layouts.len; i++) {
            layout_def_t *src = cg.layouts.data[i];
            if (!src || !src->name)
              continue;
            int exists = 0;
            for (size_t j = 0; j < g_repl_cg.layouts.len; j++) {
              layout_def_t *dst = g_repl_cg.layouts.data[j];
              if (dst && dst->name && strcmp(dst->name, src->name) == 0) {
                exists = 1;
                break;
              }
            }
            if (!exists) {
              layout_def_t *copy = repl_owned_layout_copy(src);
              if (copy)
                vec_push(&g_repl_cg.layouts, copy);
            }
          }
          for (size_t i = 0; i < cg.use_modules.len; i++) {
            int exists = 0;
            for (size_t j = 0; j < g_repl_cg.use_modules.len; j++) {
              if (strcmp(g_repl_cg.use_modules.data[j],
                         cg.use_modules.data[i]) == 0) {
                exists = 1;
                break;
              }
            }
            if (!exists)
              vec_push(&g_repl_cg.use_modules,
                       ny_strdup(cg.use_modules.data[i]));
          }
          for (size_t i = 0; i < cg.user_use_modules.len; i++) {
            int exists = 0;
            for (size_t j = 0; j < g_repl_cg.user_use_modules.len; j++) {
              if (strcmp(g_repl_cg.user_use_modules.data[j],
                         cg.user_use_modules.data[i]) == 0) {
                exists = 1;
                break;
              }
            }
            if (!exists) {
              vec_push(&g_repl_cg.user_use_modules,
                       ny_strdup(cg.user_use_modules.data[i]));
            }
          }
          for (size_t i = 0; i < cg.links.len; i++) {
            int exists = 0;
            for (size_t j = 0; j < g_repl_cg.links.len; j++) {
              if (strcmp(g_repl_cg.links.data[j], cg.links.data[i]) == 0) {
                exists = 1;
                break;
              }
            }
            if (!exists)
              vec_push(&g_repl_cg.links, ny_strdup(cg.links.data[i]));
          }
        }
        if (g_repl_phase_trace) {
          fprintf(stderr,
                  "[repl-trace] parse=%.3fms preload=%.3fms codegen=%.3fms "
                  "jit=%.3fms total=%.3fms\n",
                  ny_ticks_delta_ms(t_parse0, t_parse1),
                  ny_ticks_delta_ms(t_preload0, t_preload1),
                  ny_ticks_delta_ms(t_codegen0, t_codegen1),
                  ny_ticks_delta_ms(t_jit0, t_jit1), ny_ticks_elapsed_ms(t0));
        }
      }
      for (size_t i = 0; i < cg.interns.len; i++) {
        vec_push(&g_repl_cg.interns, cg.interns.data[i]);
      }
      cg.interns.len = 0;
    }
    cg.fun_sigs.len = 0;
    cg.global_vars.len = 0;
    cg.aliases.len = 0;
    cg.import_aliases.len = 0;
    cg.user_import_aliases.len = 0;
    cg.enums.len = 0;
    cg.layouts.len = 0;
    cg.extra_progs.len = 0;
    cg.extra_arenas.len = 0;
    cg.use_modules.len = 0;
    cg.user_use_modules.len = 0;
    cg.links.len = 0;
    repl_debug_stage("cleanup-codegen");
    codegen_dispose(&cg);
    repl_debug_stage("cleanup-codegen-done");
  } else {
    repl_print_error_snippet(eval_input, ps.cur.line, ps.cur.col);
    if (!from_init)
      fprintf(stderr, "REPL input failed with %d parse error%s.\n",
              ps.error_count, ps.error_count == 1 ? "" : "s");
    last_status = 1;
  }
  if (g_repl_timing && !from_init)
    printf("[Eval: %.3f ms]\n", ny_ticks_elapsed_ms(t0));
  if (retain_import_program && last_status == 0) {
    vec_push(&g_repl_import_programs,
             ((repl_import_program_t){.prog = pr, .arena = ps.arena}));
    vec_push(&g_repl_persistent_sources, body);
    body = NULL;
  } else if (persistent) {
    vec_push(&g_repl_cg.extra_progs, pr);
    codegen_module_graph_changed(&g_repl_cg);
    vec_push(&g_repl_cg.extra_arenas, ps.arena);
    vec_push(&g_repl_persistent_sources, body);
    body = NULL;
  } else {
    repl_debug_stage("cleanup-program");
    program_free(pr, ps.arena);
    free(pr);
    repl_debug_stage("cleanup-program-done");
  }
  free(body);
  free(compile_input_owned);
  free(lazy_imports);
  if (eval_input_owned)
    free(eval_input_owned);
  (void)rebuild_persistent;
  return last_status;
}

static void repl_ensure_module(const char *name, std_mode_t std_mode,
                               doc_list_t *docs) {
  char *norm_name = normalize_module_name(name);

  if (std_mode != STD_MODE_NONE && strcmp(norm_name, "core") == 0) {
    vec_push(&g_repl_cg.use_modules, ny_strdup(norm_name));
    free(norm_name);
    return;
  }
  if (repl_imported_program_has_module(norm_name)) {
    vec_push(&g_repl_cg.use_modules, ny_strdup(norm_name));
    free(norm_name);
    return;
  }
  for (size_t i = 0; i < g_repl_loading_modules.len; i++) {
    if (strcmp(g_repl_loading_modules.data[i], norm_name) == 0) {
      free(norm_name);
      return;
    }
  }
  char *entry_name = ny_strdup(norm_name);
  vec_push(&g_repl_loading_modules, entry_name);
  if (name[0] == '.' || name[0] == '/' || name[0] == '\\' ||
      strchr(name, '/') != NULL || strchr(name, '\\') != NULL) {
    char *src = repl_read_file(name);
    if (src) {
      char *masked = repl_mask_main_guards(src);
      repl_eval_snippet(masked ? masked : src, 1, NULL, STD_MODE_NONE, 0, docs,
                        1, 0);
      free(masked);
      free(src);
      g_repl_loading_modules.len--;
      vec_push(&g_repl_cg.use_modules, entry_name);
      return;
    }
  }
  char *clean_name = ny_strdup(name);
  if (clean_name[0] == '"') {
    size_t len = strlen(clean_name);
    if (len > 2) {
      memmove(clean_name, clean_name + 1, len - 2);
      clean_name[len - 2] = '\0';
    }
  }
  const char *entry_path = NULL;
  if (clean_name[0] == '.' || clean_name[0] == '/' || clean_name[0] == '\\' ||
      strchr(clean_name, '/') != NULL || strchr(clean_name, '\\') != NULL) {
    static char cwd_buf[PATH_MAX];
    if (getcwd(cwd_buf, sizeof(cwd_buf)))
      entry_path = cwd_buf;
  }
  if (!entry_path)
    entry_path = ny_src_root();
  char *bundle = ny_build_std_source((const char **)&clean_name, 1,
                                     STD_MODE_DEFAULT, 0, entry_path);
  if (bundle) {
    char *masked = repl_mask_main_guards(bundle);
    bool retain_import_program = !strncmp(norm_name, "core.", 5);
    repl_eval_snippet(masked ? masked : bundle, 1, NULL, STD_MODE_NONE, 0, docs,
                      1, retain_import_program);
    free(masked);
    free(bundle);
    g_repl_loading_modules.len--;
    vec_push(&g_repl_cg.use_modules, entry_name);
  } else {
    g_repl_loading_modules.len--;
    free(entry_name);
    free(clean_name);
    free(norm_name);
    return;
  }
  free(clean_name);
  free(norm_name);
}

void ny_repl_run(int opt_level, const char *opt_pipeline, const char *init_code,
                 int batch_mode, const ny_options *options) {
  if (!g_repl_exit_hook_registered) {
    atexit(repl_restore_terminal_state);
    g_repl_exit_hook_registered = 1;
  }
  g_repl_core_root_lazy = 0;
  g_repl_options = options;
  bool fast_batch_exit = repl_fast_batch_exit_enabled(batch_mode);
  g_repl_opt_level = batch_mode ? 0 : opt_level;
  if (g_repl_opt_level < 0)
    g_repl_opt_level = 0;
  if (g_repl_opt_level > 3)
    g_repl_opt_level = 3;
  (void)opt_pipeline;
#ifdef _WIN32
  ny_readline_prepare_console();
#endif
  const char *plain = getenv("NYTRIX_REPL_PLAIN");
  if (g_repl_plain || (plain && plain[0] != '0') || !isatty(STDOUT_FILENO)) {
    color_mode = 0;
  }
  bool quiet_repl = ny_env_enabled("NYTRIX_REPL_QUIET");
  bool banner_off = quiet_repl || ny_env_enabled("NYTRIX_REPL_NO_BANNER");
#ifdef _WIN32
  if (!ny_readline_vt_output_ok())
    color_mode = 0;
#endif
  std_mode_t std_mode =
      g_repl_has_std_override ? g_repl_std_override : STD_MODE_DEFAULT;
  if (!g_repl_has_std_override) {
    const char *env_std = getenv("NYTRIX_REPL_STD");
    if (env_std) {
      if (strcmp(env_std, "none") == 0)
        std_mode = STD_MODE_NONE;
      else if (strcmp(env_std, "full") == 0)
        std_mode = STD_MODE_FULL;
    }
  }
  if (getenv("NYTRIX_REPL_NO_STD"))
    std_mode = STD_MODE_NONE;
  if (repl_native_only())
    std_mode = STD_MODE_NONE;
#ifdef __APPLE__
  if (!g_repl_has_std_override && std_mode == STD_MODE_DEFAULT)
    std_mode = STD_MODE_FULL;
#endif
  doc_list_t docs = {0};
  doc_list_t *p_docs = NULL;
  if (!batch_mode) {
    g_repl_docs = &docs;
    add_builtin_docs(&docs);
    repl_add_language_docs(&docs);
    p_docs = &docs;
  }
  if (!repl_native_only())
    repl_init_engine(std_mode, p_docs);
  if (options && options->args)
    rt_set_args_raw(options->argc, options->args, NULL);
  g_repl_timing = 0;
  g_repl_phase_trace = 0;
  g_repl_exec_trace_enabled = 0;
  g_repl_exec_trace_values = 0;
  g_repl_exec_trace_verbose = 0;
  g_repl_exec_trace_calls = 0;
  g_repl_exec_trace_compile = 0;
  g_repl_exec_trace_json = 0;
  g_repl_exec_trace_ir = 0;
  repl_set_exec_trace_filter(NULL);
  if (getenv("NYTRIX_REPL_TIME"))
    g_repl_timing = 1;
  if (getenv("NYTRIX_REPL_TRACE"))
    g_repl_phase_trace = 1;
  if (ny_env_enabled("NYTRIX_TRACE") ||
      ny_env_enabled("NYTRIX_REPL_EXEC_TRACE"))
    g_repl_exec_trace_enabled = 1;
  if (ny_env_enabled("NYTRIX_TRACE_VALUES"))
    g_repl_exec_trace_values = 1;
  if (ny_env_enabled("NYTRIX_TRACE_VERBOSE"))
    g_repl_exec_trace_verbose = 1;
  if (ny_env_enabled("NYTRIX_TRACE_CALLS") || g_repl_exec_trace_enabled)
    g_repl_exec_trace_calls = 1;
  if (ny_env_enabled("NYTRIX_REPL_TRACE_COMPILE"))
    g_repl_exec_trace_compile = 1;
  if (ny_env_enabled("NYTRIX_REPL_TRACE_JSON")) {
    g_repl_exec_trace_compile = 1;
    g_repl_exec_trace_json = 1;
  }
  if (ny_env_enabled("NYTRIX_REPL_TRACE_IR")) {
    g_repl_exec_trace_compile = 1;
    g_repl_exec_trace_ir = 1;
  }
  if (ny_env_str_nonempty("NYTRIX_TRACE_FILTER"))
    repl_set_exec_trace_filter(ny_env_str_nonempty("NYTRIX_TRACE_FILTER"));
  repl_apply_exec_trace_env();
  char **init_lines = NULL;
  size_t init_lines_len = 0, init_line_idx = 0;
  if (init_code && *init_code) {
    if (batch_mode || !isatty(STDIN_FILENO)) {
      init_lines = malloc(sizeof(char *));
      if (init_lines) {
        init_lines[0] = ny_strdup(init_code);
        if (init_lines[0])
          init_lines_len = 1;
        else {
          free(init_lines);
          init_lines = NULL;
        }
      }
    } else {
      init_lines = repl_split_lines(init_code, &init_lines_len);
    }
  }
  if (!banner_off && !init_code && isatty(STDOUT_FILENO)) {
    printf("%s%s%s Nytrix REPL %s%s%s %s(%s)%s  %s%s%s :help for commands\n",
           clr(NY_CLR_MAGENTA), ny_ui_mark("brand"), clr(NY_CLR_RESET),
           clr(NY_CLR_GRAY), ny_ui_glyph("·", "/"), clr(NY_CLR_RESET),
           clr(NY_CLR_GRAY), repl_std_mode_name(std_mode), clr(NY_CLR_RESET),
           clr(NY_CLR_GRAY), ny_ui_mark("hint"), clr(NY_CLR_RESET));
    fflush(stdout);
  }
  char history_path[PATH_MAX] = {0};
  const char *home = getenv("HOME");
#ifdef _WIN32
  if (!home)
    home = getenv("USERPROFILE");
#endif
  if (home) {
    ny_join_path(history_path, sizeof(history_path), home, ".nytrix_history");
    ny_readline_read_history(history_path);
    ny_readline_stifle_history(1000);
  }
  int tty_in = isatty(STDIN_FILENO);
  if (!tty_in && !init_code) {
    size_t cap = 1024, len = 0;
    char *buf = malloc(cap);
    if (!buf)
      exit(1);
    int ch;
    while ((ch = fgetc(stdin)) != EOF) {
      if (len + 1 >= cap &&
          !repl_reserve_char_capacity(&buf, &cap, len + 2, 1024)) {
        free(buf);
        exit(1);
      }
      buf[len++] = (char)ch;
    }
    buf[len] = '\0';
    if (batch_mode) {
      init_lines = malloc(sizeof(char *));
      if (!init_lines) {
        free(buf);
        exit(1);
      }
      init_lines[0] = buf;
      init_lines_len = 1;
    } else {
      init_lines = repl_split_lines(buf, &init_lines_len);
      free(buf);
      if (!init_lines)
        exit(1);
    }
    init_code = "<stdin>";
  }
  char *input_buffer = NULL;
  int last_status = 0;
#ifdef _WIN32
  void(__cdecl * prev_sigint)(int) = signal(SIGINT, repl_on_sigint);
#else
  struct sigaction sa_int;
  struct sigaction prev_sigint;
  memset(&sa_int, 0, sizeof(sa_int));
  sa_int.sa_handler = repl_on_sigint;
  sigemptyset(&sa_int.sa_mask);
  sa_int.sa_flags = 0;
  sigaction(SIGINT, &sa_int, &prev_sigint);
#endif
  int cont_empty_rows = 0;
  int cont_last_chunk = -1;
  static char *cont_prefill = NULL;
  while (1) {
    g_repl_sigint = 0;
    repl_reset_redisplay();
    if (!input_buffer) {
      cont_empty_rows = 0;
      cont_last_chunk = -1;
    }
    char prompt_buf[512];
    const char *prompt;
    if (quiet_repl) {
      prompt = "";
      if (input_buffer)
        repl_indent_next = repl_calc_indent(input_buffer);
    } else if (input_buffer) {
      snprintf(prompt_buf, sizeof(prompt_buf), "%s..|%s", clr(NY_CLR_YELLOW),
               clr(NY_CLR_RESET));
      prompt = prompt_buf;
      repl_indent_next = repl_calc_indent(input_buffer);
    } else {
      const char *mode_tag = "";
      char mode_buf[32];
      if (std_mode == STD_MODE_NONE) {
        snprintf(mode_buf, sizeof(mode_buf), "[none]");
        mode_tag = mode_buf;
      } else if (std_mode == STD_MODE_FULL) {
        snprintf(mode_buf, sizeof(mode_buf), "[full]");
        mode_tag = mode_buf;
      }
      const char *base;
      if (color_mode) {
        base = last_status ? "\033[31mny!\033[0m" : "\033[36mny\033[0m";
      } else {
        base = last_status ? "ny!" : "ny";
      }
      if (mode_tag[0]) {
        if (color_mode) {
          snprintf(prompt_buf, sizeof(prompt_buf), "%s\033[90m%s\033[0m>", base,
                   mode_tag);
        } else {
          snprintf(prompt_buf, sizeof(prompt_buf), "%s%s>", base, mode_tag);
        }
      } else {
        snprintf(prompt_buf, sizeof(prompt_buf), "%s>", base);
      }
      prompt = prompt_buf;
    }
    char *line = NULL;
    int from_init = 0;
    if (init_line_idx < init_lines_len) {
      line = ny_strdup(init_lines[init_line_idx++]);
      from_init = 1;
    } else if (batch_mode) {
      break;
    } else if (tty_in) {
      ny_readline_allow_pop = input_buffer != NULL;
      line = ny_readline(prompt);
      ny_readline_allow_pop = 0;
      if (ny_readline_pop_request) {
        /*
         * Backspace on an empty continuation line: drop that row, then
         * either another stray empty row or reopen the previous input line
         * for editing instead of leaving the user stuck below it.
         */
        ny_readline_pop_request = 0;
        free(line);
        line = NULL;
        int up = 1;
        if (cont_empty_rows > 0) {
          cont_empty_rows--;
        } else if (input_buffer) {
          char *nl = strrchr(input_buffer, '\n');
          size_t start = cont_last_chunk >= 0 ? (size_t)cont_last_chunk
                                              : (nl ? (size_t)(nl - input_buffer) + 1 : 0);
          if (start > strlen(input_buffer))
            start = nl ? (size_t)(nl - input_buffer) + 1 : 0;
          free(cont_prefill);
          cont_prefill = ny_strdup(input_buffer + start);
          up = 1;
          for (const char *c = cont_prefill; *c; ++c)
            if (*c == '\n')
              up++;
          if (start == 0) {
            free(input_buffer);
            input_buffer = NULL;
          } else {
            input_buffer[start - 1] = '\0';
          }
          cont_last_chunk = -1;
          ny_readline_prefill = cont_prefill;
        }
        printf("\r\x1b[J\x1b[%dA\r\x1b[J", up);
        fflush(stdout);
        continue;
      }
      if (line && g_repl_sigint) {
        free(line);
        line = NULL;
      }
      if (line && tty_in) {
      }
    } else {
      size_t cap = 256;
      size_t len = 0;
      char *buf = malloc(cap);
      if (!buf)
        break;
      int ch;
      while ((ch = fgetc(stdin)) != EOF) {
        if (ch == '\n')
          break;
        if (len + 1 >= cap &&
            !repl_reserve_char_capacity(&buf, &cap, len + 2, 256)) {
          free(buf);
          buf = NULL;
          break;
        }
        buf[len++] = (char)ch;
      }
      if (!buf)
        break;
      if (len == 0 && ch == EOF) {
        free(buf);
        buf = NULL;
        break;
      }
      buf[len] = '\0';
      line = buf;
    }
    if (!line) {
      if (input_buffer) {
        free(input_buffer);
        input_buffer = NULL;
        printf("\nCanceled multiline input\n");
        last_status = 0;
        continue;
      }
      if (g_repl_sigint) {
        if (!input_buffer) {
          repl_restore_terminal_state();
          break;
        }
        last_status = 0;
        if (input_buffer) {
          free(input_buffer);
          input_buffer = NULL;
          printf("Canceled multiline input\n");
        }
        repl_restore_terminal_state();
        continue;
      }
      break;
    }
    if (g_repl_sigint && !from_init) {
      free(line);
      if (input_buffer) {
        free(input_buffer);
        input_buffer = NULL;
        last_status = 0;
        printf("Canceled multiline input\n");
        repl_restore_terminal_state();
        continue;
      }
      repl_restore_terminal_state();
      break;
    }
    if (input_buffer && !from_init) {
      char *line_trimmed = ltrim(line);
      rtrim_inplace(line_trimmed);
      if (!strcmp(line_trimmed, ":cancel") || !strcmp(line_trimmed, ":c")) {
        free(line);
        free(input_buffer);
        input_buffer = NULL;
        last_status = 0;
        printf("Canceled multiline input\n");
        continue;
      }
    }
    if (input_buffer && !from_init && strlen(line) == 0) {
      free(line);
      if (!is_input_complete(input_buffer)) {
        cont_empty_rows++;
        continue;
      }
      goto process_input;
    }
    if (!from_init && strlen(line) == 0 && !input_buffer) {
      free(line);
      continue;
    }
    if (input_buffer) {
      size_t old_len = strlen(input_buffer);
      size_t line_len = strlen(line);
      size_t len = old_len + line_len + 2;
      char *grown = realloc(input_buffer, len);
      if (!grown) {
        fprintf(stderr, "oom\n");
        free(input_buffer);
        free(line);
        input_buffer = NULL;
        break;
      }
      input_buffer = grown;
      cont_last_chunk = (int)old_len + 1;
      input_buffer[old_len] = '\n';
      memmove(input_buffer + old_len + 1, line, line_len + 1);
      free(line);
    } else {
      input_buffer = line;
    }
    if (!is_input_complete(input_buffer)) {
      continue;
    }
  process_input:;
    char *full_input = input_buffer;
    input_buffer = NULL;
    if (!full_input || !*full_input) {
      if (full_input)
        free(full_input);
      continue;
    }
    if (!from_init)
      ny_readline_add_history(full_input);
    char *trimmed = ltrim(full_input);
    if (trimmed[0] == ':') {
      char *p = ltrim(trimmed + 1);
      char *cmd = p;
      while (*p && !isspace((unsigned char)*p))
        p++;
      if (*p) {
        *p = '\0';
        p++;
      }
      p = ltrim(p);
      rtrim_inplace(p);
      const char *cn = cmd;
      if (!strcmp(cn, "h") || !strcmp(cn, "doc"))
        cn = "help";
      if (!strcmp(cn, "q") || !strcmp(cn, "quit"))
        cn = "exit";
      if (!strcmp(cn, "complete")) {
        size_t count = 0;
        char **completions = nytrix_get_completions_for_prefix(p, &count);
        printf("__COMPLETIONS__\n");
        if (completions) {
          for (size_t i = 0; i < count; i++)
            printf("%s\n", completions[i]);
          nytrix_free_completions(completions, count);
        }
        printf("__END__\n");
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "exit")) {
        free(full_input);
        break;
      }
      if (!strcmp(cn, "e") || !strcmp(cn, "edit") || !strcmp(cn, "editor")) {
        /*
         * GHCi :edit. No argument opens the last snippet that ran (or the
         * file from :load/:run). Quitting the editor comes back here and,
         * when the buffer changed, runs that source.
         */
        const char *edit_path = NULL;
        const char *seed = "";
        if (*p) {
          edit_path = p;
        } else if (g_repl_last_run_path && *g_repl_last_run_path) {
          edit_path = g_repl_last_run_path;
        } else if (g_repl_last_run_source && *g_repl_last_run_source) {
          seed = g_repl_last_run_source;
        } else if (g_repl_user_source && *g_repl_user_source) {
          seed = g_repl_user_source;
        }
        char *edited = NULL;
        int changed = 0;
        int rc = repl_edit_buffer(edit_path, seed, &edited, &changed);
        if (rc != 0) {
          printf("Editor failed\n");
          last_status = 1;
        } else if (changed && edited && *edited) {
          repl_set_last_run(edited, edit_path);
          repl_set_last_expand_source(edited,
                                      edit_path ? edit_path : "<repl:edit>");
          last_status =
              repl_eval_snippet(edited, 1, NULL, std_mode, tty_in, &docs, 0, 0);
          repl_restore_terminal_state();
        }
        free(edited);
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "clear") || !strcmp(cn, "cls")) {
        printf("\033[2J\033[H");
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "reset")) {
        doclist_free(&docs);
        memset(&docs, 0, sizeof(docs));
        add_builtin_docs(&docs);
        repl_add_language_docs(&docs);
        repl_shutdown_engine();
        if (g_repl_user_source) {
          free(g_repl_user_source);
          g_repl_user_source = NULL;
          g_repl_user_source_len = 0;
        }
        g_repl_core_root_lazy = 0;
        repl_set_last_expand_source(NULL, NULL);
        repl_set_last_run(NULL, NULL);
        repl_init_engine(std_mode, &docs);
        printf("Reset\n");
        last_status = 0;
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "pwd")) {
        char buf[PATH_MAX];
        if (getcwd(buf, sizeof(buf)))
          printf("%s\n", buf);
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "cd")) {
        const char *dst = *p ? p : getenv("HOME");
#ifdef _WIN32
        if (!dst)
          dst = getenv("USERPROFILE");
#endif
        if (chdir(dst ? dst : ".") != 0)
          perror("cd");
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "ls")) {
        const char *path = *p ? p : ".";
        DIR *d = opendir(path);
        if (d) {
          struct dirent *de;
          while ((de = readdir(d))) {
            if (de->d_name[0] == '.')
              continue;
            printf("%s  ", de->d_name);
          }
          printf("\n");
          closedir(d);
        } else
          perror("ls");
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "time")) {
        g_repl_timing = !g_repl_timing;
        printf("Timing: %s\n", g_repl_timing ? "on" : "off");
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "history") || !strcmp(cn, "hist")) {
        printf("History fully implemented using arrows, to list just open the "
               "file.\n");
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "save")) {
        if (!*p)
          printf("Usage: :save <filename>\n");
        else if (repl_write_session_source(p) != 0)
          perror("save");
        else if (g_repl_user_source && *g_repl_user_source)
          printf("Session source saved to %s\n", p);
        else
          printf("Session source saved to %s (empty)\n", p);
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "snapshot")) {
        char *argp = p;
        char *snap_path = repl_next_command_arg(&argp);
        char *out_path = NULL;
        char *extra = NULL;
        bool usage_error = false;
        if (snap_path &&
            (!strcmp(snap_path, "-o") || !strcmp(snap_path, "--output"))) {
          free(snap_path);
          snap_path = NULL;
          out_path = repl_next_command_arg(&argp);
          if (!out_path)
            usage_error = true;
        }
        while ((extra = repl_next_command_arg(&argp)) != NULL) {
          if (!strcmp(extra, "-o") || !strcmp(extra, "--output")) {
            free(extra);
            free(out_path);
            out_path = repl_next_command_arg(&argp);
            if (!out_path) {
              usage_error = true;
              break;
            }
            continue;
          }
          if (!out_path) {
            out_path = extra;
          } else {
            free(extra);
            usage_error = true;
            break;
          }
        }
        const char *path =
            (snap_path && *snap_path) ? snap_path : "repl.snapshot.nys";
        if (usage_error) {
          printf("Usage: :snapshot [snapfile] [-o executable]\n");
          last_status = 1;
        } else if (repl_write_snapshot_image(path, std_mode) != 0) {
          perror("snapshot");
          last_status = 1;
        } else {
          printf("Snapshot saved to %s (%zu bytes source)\n", path,
                 repl_snapshot_source_len());
          fflush(stdout);
          last_status = 0;
          if (out_path && *out_path) {
            int rc = repl_compile_snapshot_image(path, out_path);
            if (rc == 0) {
              printf("AOT snapshot exported to %s\n", out_path);
            } else {
              printf("AOT snapshot export failed with status %d\n", rc);
              last_status = 1;
            }
          }
        }
        free(snap_path);
        free(out_path);
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "load")) {
        if (!*p)
          printf("Usage: :load <filename>\n");
        else {
          char *src = repl_read_file(p);
          if (src) {
            if (strncmp(src, REPL_SNAPSHOT_MAGIC,
                        sizeof(REPL_SNAPSHOT_MAGIC) - 1) == 0) {
              last_status =
                  repl_load_snapshot_image(p, src, std_mode, &docs) == 0 ? 0
                                                                         : 1;
            } else {
              repl_set_last_expand_source(src, p);
              repl_set_last_run(src, p);
              repl_append_user_source(src);
              printf("Loaded %s (%zu bytes)\n", p, strlen(src));
              parser_t ps;
              parser_init(&ps, src, p);
              program_t pr = parse_program(&ps);
              if (!ps.had_error)
                doclist_add_from_prog(&docs, &pr);
              program_free(&pr, ps.arena);
              last_status = 0;
            }
            free(src);
          } else {
            perror("load");
            last_status = 1;
          }
        }
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "run")) {
        if (!*p) {
          printf("Usage: :run <filename>\n");
        } else {
          char *src = repl_read_file(p);
          if (src) {
            repl_set_last_expand_source(src, p);
            repl_set_last_run(src, p);
            last_status =
                repl_eval_snippet(src, 1, NULL, std_mode, tty_in, &docs, 0, 0);
            free(src);
            repl_restore_terminal_state();
          } else {
            perror("run");
            last_status = 1;
          }
        }
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "vars")) {
        if (g_repl_user_source)
          printf("%s--- Persistent Source ---%s\n%s", clr(NY_CLR_BOLD),
                 clr(NY_CLR_RESET), g_repl_user_source);
        else
          printf("No persistent variables defined.\n");
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "std")) {
        printf("Std mode: %s\n", repl_std_mode_name(std_mode));
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "trace")) {
        if (!*p) {
          repl_print_trace_status();
          printf("Usage: :trace "
                 "[on|off|calls|values|verbose|compiler|json|ir|full|phase] "
                 "[filter]\n");
          free(full_input);
          continue;
        }
        char mode[32];
        size_t mi = 0;
        while (*p && !isspace((unsigned char)*p) && mi + 1 < sizeof(mode))
          mode[mi++] = *p++;
        mode[mi] = '\0';
        while (*p && isspace((unsigned char)*p))
          p++;
        const char *filter = *p ? p : NULL;
        int rebuild = 0;
        if (!strcmp(mode, "off") || !strcmp(mode, "0") ||
            !strcmp(mode, "disable")) {
          g_repl_exec_trace_enabled = 0;
          g_repl_exec_trace_values = 0;
          g_repl_exec_trace_verbose = 0;
          g_repl_exec_trace_calls = 0;
          g_repl_exec_trace_compile = 0;
          g_repl_exec_trace_json = 0;
          g_repl_exec_trace_ir = 0;
          repl_set_exec_trace_filter(NULL);
          repl_apply_exec_trace_env();
          rebuild = 1;
          printf("Trace disabled");
        } else if (!strcmp(mode, "phase")) {
          g_repl_phase_trace = !g_repl_phase_trace;
          printf("Phase trace %s", g_repl_phase_trace ? "enabled" : "disabled");
        } else {
          if (!strcmp(mode, "on") || !strcmp(mode, "calls")) {
            g_repl_exec_trace_enabled = 1;
            g_repl_exec_trace_calls = 1;
            g_repl_exec_trace_values = 0;
            g_repl_exec_trace_verbose = 0;
            g_repl_exec_trace_compile = 0;
            g_repl_exec_trace_json = 0;
            g_repl_exec_trace_ir = 0;
          } else if (!strcmp(mode, "values")) {
            g_repl_exec_trace_enabled = 1;
            g_repl_exec_trace_calls = 1;
            g_repl_exec_trace_values = 1;
            g_repl_exec_trace_verbose = 0;
            g_repl_exec_trace_compile = 0;
            g_repl_exec_trace_json = 0;
            g_repl_exec_trace_ir = 0;
          } else if (!strcmp(mode, "verbose")) {
            g_repl_exec_trace_enabled = 1;
            g_repl_exec_trace_calls = 1;
            g_repl_exec_trace_values = 1;
            g_repl_exec_trace_verbose = 1;
            g_repl_exec_trace_compile = 0;
            g_repl_exec_trace_json = 0;
            g_repl_exec_trace_ir = 0;
          } else if (!strcmp(mode, "full") || !strcmp(mode, "deep")) {
            g_repl_exec_trace_enabled = 1;
            g_repl_exec_trace_calls = 1;
            g_repl_exec_trace_values = 1;
            g_repl_exec_trace_verbose = 1;
            g_repl_exec_trace_compile = 1;
            g_repl_exec_trace_json = 1;
            g_repl_exec_trace_ir = 1;
          } else if (!strcmp(mode, "compiler") || !strcmp(mode, "compile") ||
                     !strcmp(mode, "expand")) {
            g_repl_exec_trace_enabled = 0;
            g_repl_exec_trace_calls = 0;
            g_repl_exec_trace_values = 0;
            g_repl_exec_trace_verbose = 0;
            g_repl_exec_trace_compile = 1;
            g_repl_exec_trace_json = 0;
            g_repl_exec_trace_ir = 0;
          } else if (!strcmp(mode, "json") || !strcmp(mode, "ast")) {
            g_repl_exec_trace_enabled = 0;
            g_repl_exec_trace_calls = 0;
            g_repl_exec_trace_values = 0;
            g_repl_exec_trace_verbose = 0;
            g_repl_exec_trace_compile = 1;
            g_repl_exec_trace_json = 1;
            g_repl_exec_trace_ir = 0;
          } else if (!strcmp(mode, "ir") || !strcmp(mode, "llvm")) {
            g_repl_exec_trace_enabled = 0;
            g_repl_exec_trace_calls = 0;
            g_repl_exec_trace_values = 0;
            g_repl_exec_trace_verbose = 0;
            g_repl_exec_trace_compile = 1;
            g_repl_exec_trace_json = 0;
            g_repl_exec_trace_ir = 1;
          } else {
            g_repl_exec_trace_enabled = 1;
            g_repl_exec_trace_calls = 1;
            g_repl_exec_trace_values = 1;
            g_repl_exec_trace_verbose = 1;
            g_repl_exec_trace_compile = 1;
            g_repl_exec_trace_json = 1;
            g_repl_exec_trace_ir = 1;
            filter = mode;
          }
          repl_set_exec_trace_filter(filter);
          repl_apply_exec_trace_env();
          rebuild = 1;
          printf("Trace enabled");
          if (g_repl_exec_trace_compile && !g_repl_exec_trace_enabled)
            printf(" (compiler)");
          else if (g_repl_exec_trace_values)
            printf(" (values)");
          else
            printf(" (calls)");
          if (g_repl_exec_trace_verbose)
            printf(" +loc");
          if (g_repl_exec_trace_compile) {
            if (g_repl_exec_trace_json)
              printf(" +graph +ast");
            else
              printf(" +graph");
          }
          if (g_repl_exec_trace_ir)
            printf(" +ir");
          if (g_repl_exec_trace_filter && *g_repl_exec_trace_filter)
            printf(" filter=%s", g_repl_exec_trace_filter);
        }
        if (rebuild) {
          int rebuild_status =
              repl_rebuild_engine_from_persistent(std_mode, &docs);
          printf("; reloaded persistent defs%s\n",
                 g_repl_user_source && *g_repl_user_source
                     ? " (runtime state reset)"
                     : "");
          last_status = rebuild_status;
        } else {
          printf("\n");
          last_status = 0;
        }
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "expand")) {
        int meta_trace = 0;
        int include_json = 0;
        int from_file = 0;
        while (*p && isspace((unsigned char)*p))
          p++;
        while (*p) {
          char mode[32];
          size_t mi = 0;
          char *mode_start = p;
          while (*p && !isspace((unsigned char)*p) && mi + 1 < sizeof(mode))
            mode[mi++] = *p++;
          mode[mi] = '\0';
          while (*p && isspace((unsigned char)*p))
            p++;
          if (!strcmp(mode, "trace") || !strcmp(mode, "--trace")) {
            meta_trace = 1;
            continue;
          }
          if (!strcmp(mode, "json") || !strcmp(mode, "ast") ||
              !strcmp(mode, "--json")) {
            include_json = 1;
            continue;
          }
          if (!strcmp(mode, "full") || !strcmp(mode, "deep")) {
            meta_trace = 1;
            include_json = 1;
            continue;
          }
          if (!strcmp(mode, "file") || !strcmp(mode, "--file")) {
            from_file = 1;
            continue;
          }
          p = mode_start;
          break;
        }
        while (*p && isspace((unsigned char)*p))
          p++;
        const char *payload = *p ? p : NULL;
        const char *source = NULL;
        const char *source_name = NULL;
        char *owned_source = NULL;
        if (from_file && (!payload || strcmp(payload, "last") == 0)) {
          printf("Usage: :expand file <path>\n");
          last_status = 1;
          free(full_input);
          continue;
        }
        if (payload && strcmp(payload, "last") != 0) {
          if (from_file) {
            owned_source = repl_read_file(payload);
            if (!owned_source) {
              perror("expand");
              last_status = 1;
              free(full_input);
              continue;
            }
            source = owned_source;
            source_name = payload;
            repl_set_last_expand_source(owned_source, payload);
          } else {
            source = payload;
            source_name = "<repl:expand>";
            repl_set_last_expand_source(payload, source_name);
          }
        } else if (g_repl_last_expand_source && *g_repl_last_expand_source) {
          source = g_repl_last_expand_source;
          source_name = (g_repl_last_expand_name && *g_repl_last_expand_name)
                            ? g_repl_last_expand_name
                            : "<repl:last>";
        } else {
          printf("Usage: :expand [trace|json|full] [code]\n");
          printf("       :expand file <path>\n");
          printf("       :expand [trace|json|full] last\n");
          last_status = 1;
          free(full_input);
          continue;
        }
        last_status = repl_expand_source(source, source_name, NULL, meta_trace,
                                         include_json, 0);
        free(owned_source);
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "env")) {
#ifdef _WIN32
        char **envp = _environ;
#else
        char **envp = environ;
#endif
        for (char **env = envp; env && *env; env++)
          printf("%s\n", *env);
        free(full_input);
        continue;
      }
      if (!strcmp(cn, "help")) {
        if (*p) {
          if (!strcmp(p, "syntax")) {
            printf("%sNytrix Syntax Quick Reference:%s\n", clr(NY_CLR_BOLD),
                   clr(NY_CLR_RESET));
            printf("  %-30s %s\n", "def/mut name = val",
                   "Declare variable (not 'let')");
            printf("  %-30s %s\n", "fn name(params) Ret { }",
                   "Function with return type");
            printf("  %-30s %s\n", "Type name field syntax",
                   "Function param / typed field");
            printf("  %-30s %s\n", ";", "Line comment (not '//')");
            printf("  %-30s %s\n", "dict() / []", "Empty dict / list literal");
            printf("  %-30s %s\n", "{key: val} / {a, b, c}",
                   "Dict literal / set literal");
            printf("  %-30s %s\n", "case val { pat -> expr }",
                   "Pattern match (not 'switch')");
            printf("  %-30s %s\n", "list.append(x)",
                   "Returns new list (not in-place)");
            printf("  %-30s %s\n", "f\"{expr}\"", "String interpolation");
            printf("  %-30s %s\n", "if expr { } else { }",
                   "If-else (no parentheses)");
            printf("  %-30s %s\n", "while expr { }", "While loop");
            printf("  %-30s %s\n", "for x in iter { }", "For loop");
            printf("  %-30s %s\n", "struct Name { T: a }",
                   "Struct with type-first fields");
            printf("  %-30s %s\n", "Name(val1, val2)",
                   "Struct constructor (positional)");
            printf("  %-30s %s\n", "use core", "Import module");
            printf("  %-30s %s\n", "embed \"file\"",
                   "Embed file at compile time");
            printf("\n%sTip:%s Use ':doc <name>' to look up any symbol\n",
                   clr(NY_CLR_YELLOW), clr(NY_CLR_RESET));
          } else {
            char query[512];
            repl_normalize_doc_query(p, query, sizeof(query));
            const char *lookup = query[0] ? query : p;
            int printed = repl_print_help_index(&docs, lookup);
            if (!printed)
              printed = repl_print_help_query(&docs, lookup);
            if (!printed && !doclist_print_missing(&docs, lookup))
              fprintf(stderr,
                      "ny: REPL documentation renderer failed for '%s'\n",
                      lookup);
          }
        } else {
          printf("%sCommands:%s\n", clr(NY_CLR_BOLD NY_CLR_CYAN),
                 clr(NY_CLR_RESET));
          printf("  %-15s Exit the REPL\n", ":exit/:quit/:q");
          printf("  %-15s Clear the screen\n", ":clear/:cls");
          printf("  %-15s Reset the REPL state\n", ":reset");
          printf("  %-15s Cancel current multiline input\n", ":cancel/:c");
          printf("  %-15s Toggle execution timing\n", ":time");
          printf("  %-15s Toggle scoped execution tracing\n",
                 ":trace [mode] [filter]");
          printf("  %-15s Inspect AST/expansion of code or last input\n",
                 ":expand [mode] [code]");
          printf("  %-15s Show persistent source (defs/vars)\n", ":vars");
          printf("  %-15s Show environment variables\n", ":env");
          printf("  %-15s Show command history\n", ":history/:hist");
          printf("  %-15s Print working directory\n", ":pwd");
          printf("  %-15s List files in current directory\n", ":ls");
          printf("  %-15s Change current directory\n", ":cd [path]");
          printf("  %-15s Save a REPL image, optionally AOT-export it\n",
                 ":snapshot [file]");
          printf("  %-15s Load a file\n", ":load [file]");
          printf("  %-15s Edit the last run in vim, then run it\n",
                 ":e/:edit [file]");
          printf("  %-15s Evaluate and run a file\n", ":run [file]");
          printf("  %-15s Save session/source to file\n", ":save [file]");
          printf("  %-15s Show standard library info\n", ":std");
          printf("  %-15s Help for commands, modules, and symbols\n",
                 ":help/:h/:doc [name]");
          printf("\n%sPackages:%s\n", clr(NY_CLR_BOLD), clr(NY_CLR_RESET));
          for (size_t i = 0; i < ny_std_package_count(); ++i)
            printf("  %s\n", ny_std_package_name(i));
          printf("\n%sNavigation Examples:%s\n", clr(NY_CLR_BOLD),
                 clr(NY_CLR_RESET));
          printf("  :help core            - Browse the core package\n");
          printf("  :help core.*          - List top-level core namespaces\n");
          printf("  :help core.os.         - List direct children under "
                 "core.os\n");
          printf("  :help core.os.path     - Show module docs and members\n");
          printf("  :help core.os.path.sep - Show a specific symbol\n");
          printf("  :help sep             - Resolve a symbol from imported "
                 "modules\n");
          printf("  :help keywords        - Browse language forms and types\n");
          printf("  :help for             - Show syntax and its reference\n");
          printf(
              "  :help internals       - Browse runtime/compiler builtins\n");
          printf("  F1 on a keyword or internal name - show contextual docs\n");
          printf("  :trace values aes     - Trace matching calls with return "
                 "values\n");
          printf("  :trace compiler       - Show compiler-side AST/expand info "
                 "per eval\n");
          printf("  :trace ir             - Show compact LLVM IR for the "
                 "current eval\n");
          printf("  :trace full core.os    - Graph+AST+IR plus runtime trace "
                 "for matching calls\n");
          printf("  :expand for(x in xs){x} - Show compact AST/expansion for "
                 "inline code\n");
          printf("  :expand trace last      - Re-expand the last snippet with "
                 "call/op graph\n");
          printf("  :expand file foo.ny     - Inspect a whole file without "
                 "executing it\n");
          printf("  :snapshot app.nys -o app - Save image-backed source and "
                 "standalone binary\n");
          printf("  :load app.nys          - Restore a REPL snapshot image\n");
        }
        free(full_input);
        continue;
      }
      printf("Unknown command: :%s\n", cn);
      last_status = 1;
      free(full_input);
      continue;
    }
    trimmed = repl_skip_leading_noncode(full_input);
    if (trimmed[0] == '\0') {
      free(full_input);
      continue;
    }
    if (trimmed[0] == '#' && trimmed[1] == '!') {
      char *nl = strchr(trimmed, '\n');
      if (!nl) {
        free(full_input);
        continue;
      }
      memmove(trimmed, nl + 1, strlen(nl + 1) + 1);
      trimmed = ltrim(full_input);
      if (trimmed[0] == '\0') {
        free(full_input);
        continue;
      }
    }
    int is_stmt = is_repl_stmt(full_input);
    char *eval_input = full_input;
    if (!strncmp(trimmed, "use ", 4)) {
      char *mod_name = ltrim(trimmed + 4);
      char *end = mod_name;
      while (*end && !isspace((unsigned char)*end) && *end != ';' &&
             *end != '(')
        end++;
      char *name = ny_strndup(mod_name, (size_t)(end - mod_name));
      const char *stmt_end = trimmed;
      while (*stmt_end && *stmt_end != '\n')
        stmt_end++;
      bool bare_core = repl_line_is_bare_core_use(trimmed, stmt_end);
      if (bare_core)
        repl_enable_lazy_core_root(std_mode, &docs);
      else
        repl_ensure_module(name, std_mode, &docs);
      free(name);
    }
    repl_set_last_expand_source(full_input, "<repl:last>");
    repl_set_last_run(full_input, NULL);
    char *an = repl_assignment_target(eval_input);
    last_status = repl_eval_snippet(eval_input, is_stmt, an, std_mode, tty_in,
                                    &docs, 0, 0);
    repl_restore_terminal_state();
    if (an)
      free(an);
    free(full_input);
  }
  repl_set_last_expand_source(NULL, NULL);
  if (history_path[0] && !fast_batch_exit)
    ny_readline_write_history(history_path);
  if (!fast_batch_exit)
    doclist_free(&docs);
  if (init_lines) {
    for (size_t i = 0; i < init_lines_len; i++) {
      free(init_lines[i]);
    }
    free(init_lines);
  }
  if (!fast_batch_exit) {
#ifdef __APPLE__
    repl_shutdown_engine();
#else
    repl_drop_engine_refs_on_exit();
#endif
  }
#ifdef _WIN32
  signal(SIGINT, prev_sigint);
#else
  sigaction(SIGINT, &prev_sigint, NULL);
#endif
#ifdef __APPLE__
  if (!fast_batch_exit) {
    repl_restore_terminal_state();
    fflush(NULL);
    _Exit(0);
  }
#endif
}
