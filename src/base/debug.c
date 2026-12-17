/*
 * Environment-controlled compiler diagnostics, tracing, and NYIR dumps.
 */
#include "base/debug.h"
#include "base/common.h"
#include "base/json.h"
#include "code/backend/passes/util.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <nyr/ir.h>
#include <signal.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#if defined(NY_TOOL_ENTRY) && !defined(NYR_BACKEND_LINKED)
/*
 * Small tools use the shared logger without linking the NYIR implementation.
 */
bool nyr_diff_is_empty(const nyr_func_t *before, const nyr_func_t *after) {
  (void)before;
  (void)after;
  return 1;
}

void nyr_dump_diff(FILE *out, const nyr_func_t *before, const nyr_func_t *after, const char *tag) {
  (void)out;
  (void)before;
  (void)after;
  (void)tag;
}

void nyr_dump(FILE *out, const nyr_func_t *func, const char *phase) {
  (void)out;
  (void)func;
  (void)phase;
}

uint64_t nyr_debug_fingerprint(const nyr_func_t *func) {
  (void)func;
  return 0;
}

uint64_t nyr_debug_semantic_fingerprint(const nyr_func_t *func) {
  (void)func;
  return 0;
}
#endif

ny_dbg_flag_t ny_dbg_enabled = 0;

static bool dbg_color_enabled = false;
static int dbg_indent_level = 0;
#define DBG_CONTEXT_MAX 64
static const char *dbg_context_stack[DBG_CONTEXT_MAX];
static bool dbg_show_location = false;
static size_t dbg_last_lower_length = 0;
static uint64_t dbg_last_lower_fingerprint = 0;
static bool dbg_have_last_lower = false;
static uint64_t dbg_last_ir_full_fingerprint;
static bool dbg_have_last_ir_full;
static int dbg_ir_unchanged_strikes; /* skipped identical full dumps */
static unsigned long long dbg_ir_unchanged_total; /* suppressed across contexts */
static _Atomic unsigned long long dbg_ir_dump_seen;
static bool dbg_ir_summary_registered;
static _Atomic int dbg_ir_full_cached = -1;
static _Atomic int dbg_fingerprint_full_cached = -1;
static char dbg_last_ir_full_context[256];
#define DBG_HEURISTIC_DEDUP_CAP 1024
#define DBG_HEURISTIC_SAMPLE_CAP 8
#define DBG_HEURISTIC_TOKEN_MAX 40
typedef struct {
  char algorithm[48];
  char context[64];
  char key[192];
  char detail[384];
  char tokens[DBG_HEURISTIC_SAMPLE_CAP][DBG_HEURISTIC_TOKEN_MAX];
  unsigned token_count;
  long long first_num;
  long long last_num;
  long long sum_count;
  double sum_ms;
  bool has_num;
  unsigned repeats;
} dbg_heuristic_seen_t;
static dbg_heuristic_seen_t dbg_heuristic_seen[DBG_HEURISTIC_DEDUP_CAP];
static size_t dbg_heuristic_seen_count;
static bool dbg_heuristic_flush_registered;
static unsigned long long dbg_noop_events;
static unsigned long long dbg_noop_passes;
static double dbg_noop_ms;
static bool dbg_noop_registered;
static _Atomic int dbg_heuristic_full_cached = -1;
static _Atomic int dbg_verbose_raw_cached = -1;
static atomic_flag dbg_batch_lock = ATOMIC_FLAG_INIT;
static void dbg_print_prefix(ny_dbg_flag_t flag);
static void dbg_line_batch_flush_locked(void);

static void dbg_batch_lock_acquire(void) {
  while (atomic_flag_test_and_set_explicit(&dbg_batch_lock, memory_order_acquire)) {
  }
}

static void dbg_batch_lock_release(void) {
  atomic_flag_clear_explicit(&dbg_batch_lock, memory_order_release);
}

/*
 * Exact-duplicate coalescer for single-line debug channels (MEM, ABI,
 * REGALLOC block summaries). Producer-side aggregation removes huge vreg /
 * home runs; this folds identical pass restatements across the whole run into
 * one record with a repeat count.  JSON output keeps per-record ordering.
 */
#define DBG_LINE_BATCH_CAP 1024
typedef struct {
  unsigned flag;
  char body[448];
  unsigned count;
} dbg_line_bucket_t;
static dbg_line_bucket_t dbg_line_buckets[DBG_LINE_BATCH_CAP];
static size_t dbg_line_bucket_count;
static bool dbg_line_batch_registered;
static void dbg_line_batch_flush(void);

static bool dbg_verbose_raw_enabled(void) {
  return ny_env_flag_cached(&dbg_verbose_raw_cached, "NYTRIX_VERBOSE_RAW", false);
}

static bool dbg_ir_full_enabled(void) {
  return dbg_verbose_raw_enabled() ||
         ny_env_flag_cached(&dbg_ir_full_cached, "NYTRIX_FULL_NYIR_DUMP", false);
}

static bool dbg_fingerprint_full_enabled(void) {
  return dbg_verbose_raw_enabled() ||
         ny_env_flag_cached(&dbg_fingerprint_full_cached, "NYTRIX_TRACE_FINGERPRINT_FULL", false);
}

static void dbg_line_batch_add(ny_dbg_flag_t flag, const char *body) {
  if (!body || !*body)
    return;
  if (dbg_verbose_raw_enabled()) {
    dbg_print_prefix(flag);
    fputs(body, stderr);
    fputc('\n', stderr);
    return;
  }
  dbg_batch_lock_acquire();
  for (size_t i = 0; i < dbg_line_bucket_count; ++i) {
    if (dbg_line_buckets[i].flag == (unsigned)flag &&
        strcmp(dbg_line_buckets[i].body, body) == 0) {
      dbg_line_buckets[i].count++;
      dbg_batch_lock_release();
      return;
    }
  }
  if (dbg_line_bucket_count == DBG_LINE_BATCH_CAP)
    dbg_line_batch_flush_locked();
  dbg_line_bucket_t *bucket = &dbg_line_buckets[dbg_line_bucket_count++];
  bucket->flag = (unsigned)flag;
  snprintf(bucket->body, sizeof(bucket->body), "%s", body);
  bucket->count = 1;
  if (!dbg_line_batch_registered) {
    atexit(dbg_line_batch_flush);
    dbg_line_batch_registered = true;
  }
  dbg_batch_lock_release();
}

static void dbg_line_batch_flush_locked(void) {
  for (size_t i = 0; i < dbg_line_bucket_count; ++i) {
    const dbg_line_bucket_t *bucket = &dbg_line_buckets[i];
    dbg_print_prefix((ny_dbg_flag_t)bucket->flag);
    fputs(bucket->body, stderr);
    if (bucket->count > 1)
      fprintf(stderr, "  (×%u)", bucket->count);
    fputc('\n', stderr);
  }
  memset(dbg_line_buckets, 0, sizeof(dbg_line_buckets));
  dbg_line_bucket_count = 0;
}

static void dbg_line_batch_flush(void) {
  dbg_batch_lock_acquire();
  dbg_line_batch_flush_locked();
  dbg_batch_lock_release();
}
typedef struct {
  int vreg;
  int preg;
  char reason[128];
  unsigned count;
} dbg_regalloc_entry_t;
/*
 * A regalloc batch belongs to one function's encoding, and functions are
 * encoded on parallel worker threads. Sharing this buffer across threads let
 * two encoders realloc and write the same array, which corrupted the heap and
 * aborted the compiler with a glibc malloc message under -vvvvvv.
 */
static _Thread_local dbg_regalloc_entry_t *dbg_regalloc_entries;
static _Thread_local size_t dbg_regalloc_count;
static _Thread_local size_t dbg_regalloc_capacity;
static char dbg_filter_value[512];
static bool dbg_filter_active = false;
static bool dbg_delta_only = false;
static bool dbg_json_enabled = false;
static ny_dbg_flag_t dbg_forced_on = 0;
static ny_dbg_flag_t dbg_forced_off = 0;
static const char *dbg_flag_name(ny_dbg_flag_t flag);
static void dbg_flush_heuristic_repeat(void);
int ny_dbg_msg_names_module_fn(const char *msg);
static void dbg_json_emit(ny_dbg_flag_t flag, const char *event, const char *detail);

void ny_dbg_set_filter(const char *filter) {
  if (!filter || !*filter) {
    dbg_filter_value[0] = '\0';
    dbg_filter_active = false;
    return;
  }
  snprintf(dbg_filter_value, sizeof(dbg_filter_value), "%s", filter);
  dbg_filter_active = true;
}

void ny_dbg_set_delta_only(bool enabled) {
  dbg_delta_only = enabled;
  if (enabled) {
    dbg_forced_on |= NY_DBG_IR_DIFF;
    dbg_forced_off &= ~NY_DBG_IR_DIFF;
    ny_dbg_enabled |= NY_DBG_IR_DIFF;
  } else {
    dbg_forced_on &= ~NY_DBG_IR_DIFF;
  }
}

void ny_dbg_set_json(bool enabled) { dbg_json_enabled = enabled; }
bool ny_dbg_json_enabled(void) { return dbg_json_enabled; }

void ny_dbg_logv(const char *marker, const char *fmt, va_list ap) {
  if (!dbg_json_enabled || !fmt)
    return;
  char message[2048];
  vsnprintf(message, sizeof(message), fmt, ap);
  dbg_json_emit(NY_DBG_PASS, marker && marker[0] ? marker : "MESSAGE", message);
}

static void dbg_json_string(const char *s) {
  fputc('"', stderr);
  if (!s)
    s = "";
  size_t len = strlen(s);
  for (size_t i = 0; i < len; ++i) {
    char escaped[7];
    size_t n = ny_json_escape_byte((unsigned char)s[i], escaped);
    (void)fwrite(escaped, 1, n, stderr);
  }
  fputc('"', stderr);
}

static void dbg_json_emit(ny_dbg_flag_t flag, const char *event, const char *detail) {
  char timebuf[32];
  time_t t = time(NULL);
  struct tm tm;
  localtime_r(&t, &tm);
  strftime(timebuf, sizeof(timebuf), "%Y-%m-%dT%H:%M:%S%z", &tm);
  fputs("{\"time\":", stderr);
  dbg_json_string(timebuf);
  fputs(",\"category\":", stderr);
  dbg_json_string(dbg_flag_name(flag));
  fputs(",\"event\":", stderr);
  dbg_json_string(event);
  fputs(",\"detail\":", stderr);
  dbg_json_string(detail);
  if (dbg_indent_level > 0 && dbg_indent_level <= DBG_CONTEXT_MAX &&
      dbg_context_stack[dbg_indent_level - 1]) {
    fputs(",\"context\":", stderr);
    dbg_json_string(dbg_context_stack[dbg_indent_level - 1]);
  }
  fputs("}\n", stderr);
}

static void dbg_json_printf(ny_dbg_flag_t flag, const char *event, const char *fmt, ...) {
  char detail[2048];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(detail, sizeof(detail), fmt ? fmt : "", ap);
  va_end(ap);
  dbg_json_emit(flag, event, detail);
}

static void dbg_json_emit_file(ny_dbg_flag_t flag, const char *event, FILE *stream) {
  if (!stream)
    return;
  long end = ftell(stream);
  if (end < 0 || fseek(stream, 0, SEEK_SET) != 0)
    return;
  size_t cap = (size_t)end;
  char *contents = (char *)malloc(cap + 1);
  if (!contents)
    return;
  size_t n = fread(contents, 1, cap, stream);
  contents[n] = '\0';
  dbg_json_emit(flag, event, contents);
  free(contents);
}

static bool dbg_filter_category_matches(const char *list, ny_dbg_flag_t flag) {
  if (!list)
    return false;
  const char *name = dbg_flag_name(flag);
  size_t name_len = strlen(name);
  const char *p = list;
  while (*p) {
    while (*p == ',')
      ++p;
    const char *end = strchr(p, ',');
    size_t len = end ? (size_t)(end - p) : strlen(p);
    if (len == name_len && strncmp(p, name, len) == 0)
      return true;
    if (!end)
      break;
    p = end + 1;
  }
  return false;
}

static bool dbg_filter_value_matches(const char *needle, const char *message) {
  if (!needle || !*needle || !message)
    return false;
  char *end = NULL;
  long wanted = strtol(needle, &end, 10);
  if (end == needle || *end || wanted < 0)
    return false;
  char token[32];
  snprintf(token, sizeof(token), "v%ld", wanted);
  size_t len = strlen(token);
  const char *p = message;
  while ((p = strstr(p, token)) != NULL) {
    bool left = p == message ||
                !(p[-1] == '0' || p[-1] == '1' || p[-1] == '2' || p[-1] == '3' || p[-1] == '4' ||
                  p[-1] == '5' || p[-1] == '6' || p[-1] == '7' || p[-1] == '8' || p[-1] == '9');
    char next = p[len];
    bool right = !(next == '0' || next == '1' || next == '2' || next == '3' || next == '4' ||
                   next == '5' || next == '6' || next == '7' || next == '8' || next == '9');
    if (left && right)
      return true;
    p += len;
  }
  return false;
}

/*
 * Filters are ORed clauses separated by ';'. The category list itself may
 * contain commas: --dbg-filter='cat:PASS,IR_DIFF;func:main'.
 */
static bool dbg_filter_allows(ny_dbg_flag_t flag, const char *message, const char *pass) {
  if (!dbg_filter_active)
    return true;
  char clauses[sizeof(dbg_filter_value)];
  memcpy(clauses, dbg_filter_value, sizeof(clauses));
  clauses[sizeof(clauses) - 1] = '\0';
  for (char *clause = clauses; clause && *clause;) {
    char *next = strchr(clause, ';');
    if (next)
      *next++ = '\0';
    while (*clause == ' ' || *clause == '\t')
      ++clause;
    char *tail = clause + strlen(clause);
    while (tail > clause && (tail[-1] == ' ' || tail[-1] == '\t'))
      *--tail = '\0';
    if (strncmp(clause, "cat:", 4) == 0 && dbg_filter_category_matches(clause + 4, flag))
      return true;
    if (strncmp(clause, "pass:", 5) == 0 && pass && strcmp(clause + 5, pass) == 0)
      return true;
    if (strncmp(clause, "func:", 5) == 0 && clause[5]) {
      const char *ctx =
          dbg_indent_level > 0
              ? dbg_context_stack[(dbg_indent_level - 1) < DBG_CONTEXT_MAX ? dbg_indent_level - 1
                                                                           : DBG_CONTEXT_MAX - 1]
              : NULL;
      if ((ctx && strstr(ctx, clause + 5)) || (message && strstr(message, clause + 5)))
        return true;
    }
    if (strncmp(clause, "value:", 6) == 0 && dbg_filter_value_matches(clause + 6, message))
      return true;
    clause = next;
  }
  return false;
}

bool ny_dbg_function_selected(const char *function) {
  if (!dbg_filter_active)
    return true;
  char clauses[sizeof(dbg_filter_value)];
  memcpy(clauses, dbg_filter_value, sizeof(clauses));
  clauses[sizeof(clauses) - 1] = '\0';
  bool has_func_clause = false;
  bool selected = false;
  for (char *clause = clauses; clause && *clause;) {
    char *next = strchr(clause, ';');
    if (next)
      *next++ = '\0';
    while (*clause == ' ' || *clause == '\t')
      ++clause;
    char *tail = clause + strlen(clause);
    while (tail > clause && (tail[-1] == ' ' || tail[-1] == '\t'))
      *--tail = '\0';
    if (strncmp(clause, "func:", 5) == 0 && clause[5]) {
      has_func_clause = true;
      const char *ctx =
          dbg_indent_level > 0
              ? dbg_context_stack[(dbg_indent_level - 1) < DBG_CONTEXT_MAX ? dbg_indent_level - 1
                                                                           : DBG_CONTEXT_MAX - 1]
              : NULL;
      if ((function && strstr(function, clause + 5)) ||
          (!function && ctx && strstr(ctx, clause + 5)))
        selected = true;
    } else if (*clause) {
      /*
       * The public filter combines clauses with OR. A category or
       * pass clause may independently select raw records, so only
       * apply this cheap prefilter for function-only filters.
       */
      return true;
    }
    clause = next;
  }
  return !has_func_clause || selected;
}

static bool dbg_parse_transition(const char *number, long *before, long *after) {
  if (!number || !before || !after)
    return false;
  int saved_errno = errno;
  char *end = NULL;
  errno = 0;
  long first = strtol(number, &end, 10);
  bool first_invalid = end == number || errno == ERANGE || strncmp(end, "->", 2) != 0;
  errno = saved_errno;
  if (first_invalid)
    return false;
  const char *second_start = end + 2;
  errno = 0;
  long second = strtol(second_start, &end, 10);
  bool second_invalid = end == second_start || errno == ERANGE;
  errno = saved_errno;
  if (second_invalid)
    return false;
  *before = first;
  *after = second;
  return true;
}

static bool dbg_pass_has_delta(const char *message) {
  if (!message)
    return true;
  const char *insts = strstr(message, "insts=");
  const char *values = strstr(message, "values=");
  if (!insts || !values)
    return true;
  long before_i = 0, after_i = 0, before_v = 0, after_v = 0;
  if (!dbg_parse_transition(insts + sizeof("insts=") - 1, &before_i, &after_i) ||
      !dbg_parse_transition(values + sizeof("values=") - 1, &before_v, &after_v))
    return true;
  return before_i != after_i || before_v != after_v;
}

/*
 * Nerd-font glyph per category: same icon vocabulary as the CLI banners,
 * ASCII fallback via ny_ui_glyph.
 * Per-category mark: plain BMP Unicode that renders in any terminal font
 * (check/arrow/gear/bolt/document/...), same vocabulary as the CLI marks.
 */
static const char *dbg_flag_icon(ny_dbg_flag_t flag) {
  switch (flag) {
  case NY_DBG_PASS:
    return "\xe2\x9c\x93"; /* check */
  case NY_DBG_LOWER:
    return "\xe2\x86\x92"; /* arrow */
  case NY_DBG_REGALLOC:
    return "\xe2\x9a\x99"; /* gear */
  case NY_DBG_ABI:
    return "\xe2\x87\x84"; /* interface */
  case NY_DBG_IR_FULL:
    return "\xe2\x96\xa4"; /* document */
  case NY_DBG_IR_DIFF:
    return "\xc2\xb1"; /* plus/minus */
  case NY_DBG_TYPE:
  case NY_DBG_TYPE_DETAIL:
    return "\xe2\x89\xa1"; /* identical */
  case NY_DBG_EFFECT:
    return "\xe2\x88\x85"; /* effects set */
  case NY_DBG_OPT_MISS:
    return "\xe2\x97\x8c"; /* dotted circle */
  case NY_DBG_MEM:
    return "\xe2\x96\xa6"; /* grid */
  case NY_DBG_HEURISTIC:
    return "\xe2\x9c\xa6"; /* star */
  case NY_DBG_VERIFY:
    return "\xe2\x9a\x91"; /* flag */
  case NY_DBG_TRAIT:
    return "\xe2\x97\x87"; /* diamond */
  case NY_DBG_ELF:
    return "\xe2\x96\xa3"; /* box */
  default:
    return "";
  }
}

static const char *dbg_flag_name(ny_dbg_flag_t flag) {
  switch (flag) {
  case NY_DBG_PASS:
    return "PASS";
  case NY_DBG_IR_DIFF:
    return "IR_DIFF";
  case NY_DBG_CFG:
    return "CFG";
  case NY_DBG_INST:
    return "INST";
  case NY_DBG_VALUE:
    return "VALUE";
  case NY_DBG_LOWER:
    return "LOWER";
  case NY_DBG_REGALLOC:
    return "REGALLOC";
  case NY_DBG_ABI:
    return "ABI";
  case NY_DBG_ELF:
    return "ELF";
  case NY_DBG_TYPE:
    return "TYPE";
  case NY_DBG_EFFECT:
    return "EFFECT";
  case NY_DBG_LEX:
    return "LEX";
  case NY_DBG_PARSE:
    return "PARSE";
  case NY_DBG_VERIFY:
    return "VERIFY";
  case NY_DBG_ROLLBACK:
    return "ROLLBACK";
  case NY_DBG_ESCAPE:
    return "ESCAPE";
  case NY_DBG_IR_FULL:
    return "IR_FULL";
  case NY_DBG_VALUE_TRACE:
    return "VALUE_TRACE";
  case NY_DBG_LOWER_DETAILED:
    return "LOWER_DETAIL";
  case NY_DBG_TYPE_DETAIL:
    return "TYPE_DETAIL";
  case NY_DBG_OPT_MISS:
    return "OPT_MISS";
  case NY_DBG_MEM:
    return "MEM";
  case NY_DBG_HEURISTIC:
    return "HEURISTIC";
  case NY_DBG_TRAIT:
    return "TRAIT";
  case NY_DBG_DEEP:
    return "DEEP";
  default:
    return "UNKNOWN";
  }
}

static const char *dbg_flag_color(ny_dbg_flag_t flag) {
  if (!dbg_color_enabled)
    return "";
  switch (flag) {
  case NY_DBG_PASS:
    return "\x1b[36m"; // cyan
  case NY_DBG_IR_DIFF:
    return "\x1b[35m"; // magenta
  case NY_DBG_CFG:
    return "\x1b[33m"; // yellow
  case NY_DBG_INST:
    return "\x1b[32m"; // green
  case NY_DBG_VALUE:
    return "\x1b[34m"; // blue
  case NY_DBG_LOWER:
    return "\x1b[93m"; // bright yellow
  case NY_DBG_REGALLOC:
    return "\x1b[31m"; // red
  case NY_DBG_ABI:
    return "\x1b[95m"; // bright magenta
  case NY_DBG_ELF:
    return "\x1b[93m"; // bright yellow
  case NY_DBG_TYPE:
    return "\x1b[96m"; // bright cyan
  case NY_DBG_EFFECT:
    return "\x1b[95m"; // bright magenta
  case NY_DBG_LEX:
    return "\x1b[33m"; // yellow
  case NY_DBG_PARSE:
    return "\x1b[93m"; // bright yellow
  case NY_DBG_VERIFY:
    return "\x1b[31;1m"; // bright red
  case NY_DBG_ROLLBACK:
    return "\x1b[33;1m"; // bright yellow
  case NY_DBG_ESCAPE:
    return "\x1b[92m"; // bright green
  case NY_DBG_IR_FULL:
    return "\x1b[95m"; // bright magenta
  case NY_DBG_VALUE_TRACE:
    return "\x1b[96m"; // bright cyan
  case NY_DBG_LOWER_DETAILED:
    return "\x1b[93m"; // bright yellow
  case NY_DBG_TYPE_DETAIL:
    return "\x1b[96m"; // bright cyan
  case NY_DBG_OPT_MISS:
    return "\x1b[91m"; // bright red
  case NY_DBG_MEM:
    return "\x1b[93m"; // bright yellow
  case NY_DBG_HEURISTIC:
    return "\x1b[1;93m"; // bright yellow
  case NY_DBG_TRAIT:
    return "\x1b[1;96m";
  default:
    return "\x1b[0m";
  }
}

static const char *dbg_reset_color(void) { return dbg_color_enabled ? "\x1b[0m" : ""; }

/*
 * Give the action word a second visual cue while keeping every diagnostic
 * readable on the standard 16-color terminal palette.
 */
static const char *dbg_event_color(const char *message) {
  if (!dbg_color_enabled || !message)
    return NULL;
  if (strncmp(message, "FAIL", 4) == 0 || strncmp(message, "ERROR", 5) == 0 ||
      strncmp(message, "GLOBAL", 6) == 0)
    return "\x1b[1;31m";
  if (strncmp(message, "ENTER", 5) == 0)
    return "\x1b[1;32m";
  if (strncmp(message, "EXIT", 4) == 0 || strncmp(message, "TRACK", 5) == 0)
    return "\x1b[1;36m";
  if (strncmp(message, "PASS", 4) == 0)
    return "\x1b[1;34m";
  if (strncmp(message, "pass=", 5) == 0)
    return "\x1b[1;34m";
  if (strncmp(message, "suppressing", 11) == 0)
    return "\x1b[2m";
  return NULL;
}

/*
 * Debug crash sink: the last NY_DBG_RING_LINES formatted debug lines are
 * kept in a fixed static ring while debug verbosity is active.  On a fatal
 * signal (SIGSEGV/SIGABRT/SIGBUS/SIGFPE) the handler writes the ring to
 * NYTRIX_DBG_CRASH_DUMP (default build/debug/last_debug.log) using only
 * async-signal-safe write(), so the final diagnostics before a crash
 * survive even when stderr scrolling or buffering lost them.  Zero cost
 * when debug output is disabled: the capture hook and the handler
 * registration are both gated on ny_dbg_enabled.
 */
static int dbg_verbosity;
static int dbg_scope_stdlib;
int ny_dbg_verbosity(void) { return dbg_verbosity; }
void ny_dbg_scope_stdlib(int on) { dbg_scope_stdlib = on; }
int ny_dbg_scope_is_stdlib(void) { return dbg_scope_stdlib; }
/*
 * Stdlib-scoped detail is reserved for the deepest tier (-vvvvvv).
 */
int ny_dbg_suppressed_by_scope(void) { return dbg_scope_stdlib && dbg_verbosity < 6; }

#define NY_DBG_RING_LINES    256
#define NY_DBG_RING_LINE_MAX 240
static char dbg_ring[NY_DBG_RING_LINES][NY_DBG_RING_LINE_MAX];
static unsigned dbg_ring_head;
static int dbg_ring_active;
static char dbg_ring_path[512];

static void ny_dbg_crash_sink(int sig) {
  ny_dbg_crash_flush(sig, NULL);
  if (!dbg_ring_active)
    return;
  int fd = open(dbg_ring_path[0] ? dbg_ring_path : "build/debug/last_debug.log",
                O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0)
    return;
  const char *header = "nytrix debug crash sink\n";
  size_t header_len = 25;
  if (write(fd, header, header_len) < 0) {}
  unsigned i = dbg_ring_head;
  do {
    if (dbg_ring[i][0]) {
      size_t len = 0;
      while (len < NY_DBG_RING_LINE_MAX - 1 && dbg_ring[i][len])
        len++;
      dbg_ring[i][len] = '\n';
      if (write(fd, dbg_ring[i], len + 1) < 0) {}
      dbg_ring[i][len] = '\0';
    }
    i = (i + 1) % NY_DBG_RING_LINES;
  } while (i != dbg_ring_head);
  close(fd);
  /*
   * Re-raise with the default disposition: returning from a fault handler
   * re-executes the faulting instruction, which would spin forever.
   */
  signal(sig, SIG_DFL);
  raise(sig);
}

static void ny_dbg_ring_capture(const char *flag_name, const char *message) {
  if (!dbg_ring_active || !message)
    return;
  char *dst = dbg_ring[dbg_ring_head];
  unsigned used = 0;
  const char *src = flag_name;
  while (src && *src && used < NY_DBG_RING_LINE_MAX - 2)
    dst[used++] = *src++;
  if (used < NY_DBG_RING_LINE_MAX - 2)
    dst[used++] = ' ';
  src = message;
  while (src && *src && used < NY_DBG_RING_LINE_MAX - 2)
    dst[used++] = *src++;
  dst[used] = '\0';
  dbg_ring_head = (dbg_ring_head + 1) % NY_DBG_RING_LINES;
}

void ny_dbg_init_from_verbosity(int verbosity) {
  dbg_verbosity = verbosity;
  ny_dbg_enabled = 0;
  if (verbosity >= 1)
    ny_dbg_enabled |= NY_DBG_PASS;
  if (verbosity >= 2)
    ny_dbg_enabled |= NY_DBG_IR_DIFF | NY_DBG_CFG | NY_DBG_VALUE | NY_DBG_VERIFY | NY_DBG_ROLLBACK |
                      NY_DBG_TYPE | NY_DBG_EFFECT;
  if (verbosity >= 3)
    ny_dbg_enabled |=
        NY_DBG_INST | NY_DBG_LOWER | NY_DBG_ABI | NY_DBG_ESCAPE | NY_DBG_LEX | NY_DBG_PARSE;
  if (verbosity >= 4)
    ny_dbg_enabled |= NY_DBG_REGALLOC | NY_DBG_ELF | NY_DBG_IR_FULL | NY_DBG_VALUE_TRACE |
                      NY_DBG_LOWER_DETAILED | NY_DBG_TYPE_DETAIL | NY_DBG_HEURISTIC;
  if (verbosity >= 5)
    ny_dbg_enabled |= NY_DBG_OPT_MISS | NY_DBG_MEM | NY_DBG_REGALLOC | NY_DBG_ELF;
  if (verbosity >= 6)
    ny_dbg_enabled |= NY_DBG_DEEP;
  ny_dbg_enabled |= dbg_forced_on;
  ny_dbg_enabled &= ~dbg_forced_off;

  /*
   * Routine pass output stays compact. Source locations are useful for the
   * detailed tiers and can be forced on without increasing verbosity.
   */
  dbg_show_location = ny_env_truthy(getenv("NY_DEBUG_LOCATION"));

  /*
   * Crash sink: only while debug output is active.
   */
  dbg_ring_active = ny_dbg_enabled != 0;
  if (dbg_ring_active) {
    const char *dump = getenv("NYTRIX_DBG_CRASH_DUMP");
    snprintf(dbg_ring_path, sizeof(dbg_ring_path), "%s",
             dump && *dump ? dump : "build/debug/last_debug.log");
    signal(SIGSEGV, ny_dbg_crash_sink);
    signal(SIGABRT, ny_dbg_crash_sink);
#ifdef SIGBUS
    signal(SIGBUS, ny_dbg_crash_sink);
#endif
    signal(SIGFPE, ny_dbg_crash_sink);
    dbg_ring_head = 0;
    memset(dbg_ring, 0, sizeof(dbg_ring));
  }

  /*
   * Auto-detect color support
   */
  dbg_color_enabled = ny_color_enabled_for_fd(STDERR_FILENO);
}

void ny_dbg_set_color(bool enable) { dbg_color_enabled = enable; }

void ny_dbg_set_flag(ny_dbg_flag_t flag, bool on) {
  if (on) {
    dbg_forced_on |= flag;
    dbg_forced_off &= ~flag;
    ny_dbg_enabled |= flag;
  } else {
    dbg_forced_off |= flag;
    dbg_forced_on &= ~flag;
    ny_dbg_enabled &= ~flag;
  }
}

bool ny_dbg_is_enabled(ny_dbg_flag_t flag) { return (ny_dbg_enabled & flag) != 0; }

static void dbg_print_prefix(ny_dbg_flag_t flag) {
  char timebuf[32];
  time_t t = time(NULL);
  struct tm tm;
  localtime_r(&t, &tm);
  strftime(timebuf, sizeof(timebuf), "%H:%M:%S", &tm);

  const char *color = dbg_flag_color(flag);

  /*
   * Compact horizontal format: [TIME] CATEGORY message
   * ASCII glyph mode collapses icons to "" (the category name carries
   * the meaning), keeping the format clean on plain terminals.
   */
  const char *icon = ny_ui_ascii() ? "" : dbg_flag_icon(flag);
  if (dbg_color_enabled) {
    fprintf(stderr, "\x1b[90m[%s]\x1b[0m %s%s%s%-12s\x1b[0m ", timebuf, icon, icon[0] ? " " : "",
            color, dbg_flag_name(flag));
  } else {
    fprintf(stderr, "[%s] %s%s%-12s ", timebuf, icon, icon[0] ? " " : "", dbg_flag_name(flag));
  }
}

static bool dbg_heuristic_full_enabled(void) {
  return dbg_verbose_raw_enabled() ||
         ny_env_flag_cached(&dbg_heuristic_full_cached, "NYTRIX_DBG_HEURISTIC_FULL", false);
}

static void dbg_heuristic_token(const char *detail, const char *marker, char *out,
                                size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  if (!detail || !marker)
    return;
  const char *p = strstr(detail, marker);
  if (!p)
    return;
  p += strlen(marker);
  size_t n = strcspn(p, ", \t)]'\"");
  if (n >= out_sz)
    n = out_sz - 1;
  memcpy(out, p, n);
  out[n] = '\0';
}

static void dbg_heuristic_append_norm(char *out, size_t out_sz, size_t *off,
                                      const char *s, size_t n) {
  while (n-- > 0 && *off + 1 < out_sz)
    out[(*off)++] = *s++;
}

/*
 * Collapse volatile tokens (indices, addresses, hashes, module symbols and
 * source paths) into stable pattern placeholders so decision traces from a
 * large compilation group by behavior instead of by callsite.
 */
static void dbg_normalize_pattern(const char *in, char *out, size_t out_sz) {
  if (!out || out_sz == 0)
    return;
  out[0] = '\0';
  if (!in)
    return;
  size_t len = strlen(in);
  /*
   * Drop trace-ring repeat suffixes: " (×N)" / " (xN)".
   */
  while (len > 0) {
    const char *end = in + len;
    while (end > in && isspace((unsigned char)end[-1]))
      --end;
    if (end <= in || end[-1] != ')')
      break;
    const char *open = end - 1;
    while (open > in && open[-1] != '(')
      --open;
    bool times = open + 1 < end - 1 && (unsigned char)open[0] == 0xC3 &&
                 (unsigned char)open[1] == 0x97;
    if (open <= in || open >= end - 2 ||
        !(times || open[0] == 'x' || open[0] == 'X'))
      break;
    bool digits_only = true;
    for (const char *q = open + (times ? 2 : 1); q < end - 1; ++q) {
      if (!isdigit((unsigned char)*q)) {
        digits_only = false;
        break;
      }
    }
    if (!digits_only)
      break;
    len = (size_t)(open - in);
    while (len > 0 && isspace((unsigned char)in[len - 1]))
      --len;
  }
  const char *p = in;
  const char *end = in + len;
  size_t o = 0;
  while (p < end && o + 1 < out_sz) {
    unsigned char c = (unsigned char)*p;
    if (isspace(c)) {
      if (o > 0 && out[o - 1] != ' ')
        out[o++] = ' ';
      ++p;
      continue;
    }
    if (c == '/' && p + 1 < end && !isspace((unsigned char)p[1])) {
      while (p < end && !isspace((unsigned char)*p) && *p != ',' && *p != ')' && *p != ']')
        ++p;
      dbg_heuristic_append_norm(out, out_sz, &o, "<path>", 6);
      continue;
    }
    if (isalpha(c) || c == '_' || c == '.' || c == '$') {
      const char *tok = p;
      while (p < end && (isalnum((unsigned char)*p) || *p == '_' || *p == '.' || *p == '$'))
        ++p;
      size_t tlen = (size_t)(p - tok);
      int dots = 0;
      bool hasdigit = false;
      bool allhex = true;
      for (size_t i = 0; i < tlen; ++i) {
        char ch = tok[i];
        if (ch == '.')
          ++dots;
        if (isdigit((unsigned char)ch))
          hasdigit = true;
        if (!isxdigit((unsigned char)ch))
          allhex = false;
      }
      if (dots >= 1 && tlen > 1)
        dbg_heuristic_append_norm(out, out_sz, &o, "<sym>", 5);
      else if (tlen >= 8 && allhex && hasdigit)
        dbg_heuristic_append_norm(out, out_sz, &o, "<hex>", 5);
      else if (tlen >= 12 && hasdigit)
        dbg_heuristic_append_norm(out, out_sz, &o, "<id>", 4);
      else {
        for (size_t k = 0; k < tlen;) {
          if (isdigit((unsigned char)tok[k])) {
            while (k < tlen && isdigit((unsigned char)tok[k]))
              ++k;
            dbg_heuristic_append_norm(out, out_sz, &o, "#", 1);
          } else {
            dbg_heuristic_append_norm(out, out_sz, &o, tok + k, 1);
            ++k;
          }
        }
      }
      continue;
    }
    if (c == '0' && p + 1 < end && (p[1] == 'x' || p[1] == 'X')) {
      p += 2;
      while (p < end && isxdigit((unsigned char)*p))
        ++p;
      dbg_heuristic_append_norm(out, out_sz, &o, "#", 1);
      continue;
    }
    if (isdigit(c)) {
      while (p < end && isdigit((unsigned char)*p))
        ++p;
      if (p + 1 < end && *p == '.' && isdigit((unsigned char)p[1])) {
        ++p;
        while (p < end && isdigit((unsigned char)*p))
          ++p;
      }
      dbg_heuristic_append_norm(out, out_sz, &o, "#", 1);
      continue;
    }
    out[o++] = (char)c;
    ++p;
  }
  while (o > 0 && out[o - 1] == ' ')
    --o;
  out[o] = '\0';
}

static void dbg_heuristic_generic_key(const char *name, const char *ctx,
                                      const char *detail, char *key, size_t key_sz,
                                      char *token, size_t token_sz) {
  char norm[256];
  dbg_normalize_pattern(detail, norm, sizeof(norm));
  snprintf(key, key_sz, "%s|gen|%s", name ? name : "", norm);
  if (token && token_sz) {
    if (ctx && ctx[0])
      snprintf(token, token_sz, "%s", ctx);
    else
      token[0] = '\0';
  }
}

static void dbg_heuristic_key(const char *name, const char *ctx, const char *detail,
                              char *key, size_t key_sz, char *token,
                              size_t token_sz, long long *num, bool *has_num) {
  if (token && token_sz)
    token[0] = '\0';
  if (num)
    *num = 0;
  if (has_num)
    *has_num = false;
  const char *context = ctx ? ctx : "";
  if (strcmp(name, "native-constant") == 0 && strstr(detail, "binding=missing")) {
    dbg_heuristic_token(detail, "identifier=", token, token_sz);
    snprintf(key, key_sz, "native-constant|missing-binding");
    return;
  }
  if (strcmp(name, "NATIVE_ABI") == 0 && strstr(detail, "preserve raw constant")) {
    dbg_heuristic_token(detail, "literal=", token, token_sz);
    snprintf(key, key_sz, "NATIVE_ABI|raw-const");
    return;
  }
  if (strcmp(name, "STAGE") == 0) {
    if (token && token_sz)
      snprintf(token, token_sz, "%s", detail ? detail : "");
    snprintf(key, key_sz, "STAGE|%s|stages", context);
    return;
  }
  if (strcmp(name, "DEVIRT") == 0 && strncmp(detail, "keep-direct ", 12) == 0) {
    const char *at = strchr(detail, '@');
    if (at && num && has_num) {
      char *end = NULL;
      long long v = strtoll(at + 1, &end, 10);
      if (end != at + 1) {
        *num = v;
        *has_num = true;
      }
    }
    const char *colon = strchr(detail, ':');
    if (colon && token && token_sz) {
      const char *sym = colon + 1;
      while (*sym == ' ')
        ++sym;
      snprintf(token, token_sz, "%s", sym);
    }
    snprintf(key, key_sz, "DEVIRT|keep-direct");
    return;
  }
  if (strcmp(name, "RESOLVE") == 0) {
    dbg_heuristic_token(detail, "name='", token, token_sz);
    char path[72] = {0}, result[32] = {0};
    dbg_heuristic_token(detail, "path=", path, sizeof(path));
    dbg_heuristic_token(detail, "result=", result, sizeof(result));
    if (path[0] || result[0]) {
      snprintf(key, key_sz, "RESOLVE|path=%s|result=%s", path, result);
      return;
    }
  }
  if (strcmp(name, "NYIR_PASS") == 0) {
    if (strncmp(detail, "no-op×", 6) == 0) {
      snprintf(key, key_sz, "NYIR_PASS|noops");
      if (token && token_sz)
        snprintf(token, token_sz, "%s", ctx ? ctx : "");
      return;
    }
    size_t len = strlen(detail);
    while (len > 0 && detail[len - 1] == ' ')
      --len;
    size_t space = len;
    while (space > 0 && detail[space - 1] != ' ')
      --space;
    if (space > 0 && space < len && detail[len - 1] == 's' &&
        detail[space] >= '0' && detail[space] <= '9') {
      char label[192];
      size_t label_len = space - 1;
      if (label_len >= sizeof(label))
        label_len = sizeof(label) - 1;
      memcpy(label, detail, label_len);
      label[label_len] = '\0';
      dbg_heuristic_generic_key(name, ctx, label, key, key_sz, token, token_sz);
      return;
    }
    dbg_heuristic_generic_key(name, ctx, detail, key, key_sz, token, token_sz);
    return;
  }
  if (strcmp(name, "native-call") == 0 || strcmp(name, "native-expr") == 0) {
    if (token && token_sz) {
      size_t n = strcspn(detail, " \t");
      if (n >= token_sz)
        n = token_sz - 1;
      memcpy(token, detail, n);
      token[n] = '\0';
    }
    if (strcmp(name, "native-call") == 0) {
      char args[24] = {0};
      dbg_heuristic_token(detail, "args=", args, sizeof(args));
      snprintf(key, key_sz, "native-call|args=%s|begin", args);
    } else {
      char call[24] = {0};
      dbg_heuristic_token(detail, "call=", call, sizeof(call));
      snprintf(key, key_sz, "native-expr|call=%s", call);
    }
    return;
  }
  dbg_heuristic_generic_key(name, ctx, detail, key, key_sz, token, token_sz);
}

static void dbg_heuristic_emit_bucket(const dbg_heuristic_seen_t *seen) {
  if (!seen)
    return;
  if (dbg_verbosity < 6 && ny_dbg_msg_names_module_fn(seen->detail))
    return;
  unsigned total = seen->repeats + 1;
  char summary[640];
  if (strcmp(seen->algorithm, "native-constant") == 0 &&
      strstr(seen->detail, "binding=missing")) {
    char list[192] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    snprintf(summary, sizeof(summary), "binding=missing ×%u [%s%s]", total,
             list, total > seen->token_count ? ",..." : "");
  } else if (strcmp(seen->algorithm, "NATIVE_ABI") == 0 &&
             strstr(seen->detail, "preserve raw constant")) {
    char list[160] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    snprintf(summary, sizeof(summary), "preserve raw constant ×%u literals=[%s%s]",
             total, list, total > seen->token_count ? ",..." : "");
  } else if (strcmp(seen->algorithm, "STAGE") == 0) {
    char list[320] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? " → " : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    snprintf(summary, sizeof(summary), "×%u: %s%s", total, list,
             total > seen->token_count ? " → ..." : "");
  } else if (strcmp(seen->algorithm, "DEVIRT") == 0 && seen->has_num) {
    char list[160] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    snprintf(summary, sizeof(summary), "keep-direct ×%u @%lld..%lld [%s%s]", total,
             seen->first_num, seen->last_num, list,
             total > seen->token_count ? ",..." : "");
  } else if (strcmp(seen->key, "NYIR_PASS|noops") == 0) {
    char list[192] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    if (seen->sum_count > 0)
      snprintf(summary, sizeof(summary), "no-op summaries ×%u (passes=%lld, %.2fms) [%s%s]",
               total, seen->sum_count, seen->sum_ms, list,
               total > seen->token_count ? ",..." : "");
    else
      snprintf(summary, sizeof(summary), "%s (×%u)", seen->detail, total);
  } else if (strstr(seen->key, "|overflow")) {
    char norm[192] = {0};
    dbg_normalize_pattern(seen->detail, norm, sizeof(norm));
    char list[144] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    if (list[0])
      snprintf(summary, sizeof(summary), "other patterns ×%u e.g. %s [%s%s]", total,
               norm, list, total > seen->token_count ? ",..." : "");
    else
      snprintf(summary, sizeof(summary), "other patterns ×%u e.g. %s", total, norm);
  } else if (strstr(seen->key, "|gen|")) {
    const char *pat = strstr(seen->key, "|gen|") + 5;
    char list[192] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    if (list[0])
      snprintf(summary, sizeof(summary), "%s ×%u [%s%s]", pat, total, list,
               total > seen->token_count ? ",..." : "");
    else
      snprintf(summary, sizeof(summary), "%s ×%u", pat, total);
  } else if (strcmp(seen->algorithm, "NYIR_PASS") == 0 && total > 1 &&
             strncmp(seen->detail, "no-op×", 6) != 0) {
    char list[128] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    char label[192] = "NYIR_PASS";
    const char *bar = strchr(seen->key, '|');
    if (bar) {
      const char *bar2 = strchr(bar + 1, '|');
      if (bar2 && bar2[1])
        snprintf(label, sizeof(label), "%s", bar2 + 1);
    }
    snprintf(summary, sizeof(summary), "%s ×%u [%s%s]", label, total, list,
             total > seen->token_count ? ",..." : "");
  } else if (strcmp(seen->algorithm, "native-call") == 0 ||
             strcmp(seen->algorithm, "native-expr") == 0) {
    char list[192] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    char label[112] = {0};
    const char *p = seen->key;
    const char *bar = strchr(p, '|');
    if (bar) {
      const char *bar2 = strchr(bar + 1, '|');
      if (bar2 && bar2[1]) {
        snprintf(label, sizeof(label), "%s", bar2 + 1);
        char *sep = strchr(label, '|');
        if (sep)
          *sep = ' ';
      }
    }
    if (label[0])
      snprintf(summary, sizeof(summary), "%s ×%u [%s%s]", label, total, list,
               total > seen->token_count ? ",..." : "");
    else
      snprintf(summary, sizeof(summary), "%s ×%u [%s%s]", seen->detail, total,
               list, total > seen->token_count ? ",..." : "");
  } else if (strncmp(seen->key, "RESOLVE|", 8) == 0 && total > 1) {
    char list[192] = {0};
    size_t off = 0;
    for (unsigned s = 0; s < seen->token_count; ++s) {
      int n = snprintf(list + off, sizeof(list) - off, "%s%s",
                       s ? "," : "", seen->tokens[s]);
      if (n > 0 && (size_t)n < sizeof(list) - off)
        off += (size_t)n;
    }
    char kind[160] = "lookup";
    const char *p = seen->key + 8;
    if (p[0]) {
      snprintf(kind, sizeof(kind), "lookup %s", p);
      for (char *sep = kind; *sep; ++sep)
        if (*sep == '|')
          *sep = ' ';
    }
    snprintf(summary, sizeof(summary), "%s ×%u names=[%s%s]", kind, total, list,
             total > seen->token_count ? ",..." : "");
  } else if (total > 1) {
    snprintf(summary, sizeof(summary), "%s (×%u)", seen->detail, total);
  } else {
    snprintf(summary, sizeof(summary), "%s", seen->detail);
  }
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_HEURISTIC, seen->algorithm, summary);
    return;
  }
  dbg_print_prefix(NY_DBG_HEURISTIC);
  const char *color = dbg_flag_color(NY_DBG_HEURISTIC);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%-12s%s ", color, seen->algorithm, reset);
  if (seen->context[0])
    fprintf(stderr, "{%s} ", seen->context);
  fputs(summary, stderr);
  fputc('\n', stderr);
}

static void dbg_flush_heuristic_repeat_locked(void) {
  for (size_t i = 0; i < dbg_heuristic_seen_count; ++i)
    dbg_heuristic_emit_bucket(&dbg_heuristic_seen[i]);
  memset(dbg_heuristic_seen, 0, sizeof(dbg_heuristic_seen));
  dbg_heuristic_seen_count = 0;
}

static void dbg_flush_heuristic_repeat(void) {
  dbg_batch_lock_acquire();
  dbg_flush_heuristic_repeat_locked();
  dbg_batch_lock_release();
}

void ny_dbg_enter_context(const char *context) {
  if (!ny_dbg_enabled)
    return;
  /*
   * Filtering controls which records are printed, not whether the context
   * exists.  Skipping a filtered push makes child records inherit the
   * caller's context and can accidentally let them through an outer
   * func: filter.
   */
  bool show_context = dbg_filter_allows(NY_DBG_PASS, context, NULL);
  ny_dbg_flush_scope();
  if (dbg_indent_level < DBG_CONTEXT_MAX)
    dbg_context_stack[dbg_indent_level] = context;
  dbg_indent_level++;
  if (!show_context)
    return;
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_PASS, "context_enter", context);
    return;
  }
  if (!ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    return;
  if (ny_dbg_suppressed_by_scope())
    return;
  fprintf(stderr, "%*s%s%s%s %s\n", dbg_indent_level * 2, "", dbg_flag_color(NY_DBG_PASS),
          ny_ui_glyph("▶", ">"), dbg_reset_color(), context ? context : "(unnamed)");
}

static void dbg_ir_unchanged_summary_flush(void) {
  if (dbg_ir_unchanged_total == 0)
    return;
  dbg_print_prefix(NY_DBG_IR_FULL);
  fprintf(stderr, "%s%llu pass dump%s unchanged and omitted (NYTRIX_VERBOSE_RAW=1 for per-change)%s\n",
          dbg_flag_color(NY_DBG_IR_FULL), dbg_ir_unchanged_total,
          dbg_ir_unchanged_total == 1 ? "" : "s", dbg_reset_color());
  dbg_ir_unchanged_total = 0;
}

static void dbg_flush_ir_unchanged_strikes(void) {
  if (dbg_ir_unchanged_strikes <= 0)
    return;
  if (!dbg_verbose_raw_enabled()) {
    dbg_ir_unchanged_total += (unsigned long long)dbg_ir_unchanged_strikes;
    dbg_ir_unchanged_strikes = 0;
    if (!dbg_ir_summary_registered) {
      atexit(dbg_ir_unchanged_summary_flush);
      dbg_ir_summary_registered = true;
    }
    return;
  }
  dbg_print_prefix(NY_DBG_IR_FULL);
  fprintf(stderr, "%s%d pass dump%s unchanged since last print%s\n", dbg_flag_color(NY_DBG_IR_FULL),
          dbg_ir_unchanged_strikes, dbg_ir_unchanged_strikes == 1 ? "" : "s", dbg_reset_color());
  dbg_ir_unchanged_strikes = 0;
}

void ny_dbg_flush_scope(void) {
  dbg_flush_ir_unchanged_strikes();
}

void ny_dbg_exit_context(const char *context) {
  ny_dbg_flush_scope();
  if (!ny_dbg_enabled)
    return;
  bool show_context = dbg_filter_allows(NY_DBG_PASS, context, NULL);
  if (dbg_indent_level > 0) {
    dbg_indent_level--;
    if (dbg_indent_level < DBG_CONTEXT_MAX)
      dbg_context_stack[dbg_indent_level] = NULL;
  }
  if (!show_context)
    return;
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_PASS, "context_exit", context);
    return;
  }
  if (!ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    return;
  if (ny_dbg_suppressed_by_scope())
    return;
  if (!dbg_filter_active && !dbg_verbose_raw_enabled() && ny_dbg_verbosity() >= 6)
    return; /* compact default: next ▶ marks the boundary */
  fprintf(stderr, "%*s%s%s%s %s\n", dbg_indent_level * 2, "", dbg_flag_color(NY_DBG_PASS),
          ny_ui_glyph("◀", "<"), dbg_reset_color(), context ? context : "(unnamed)");
}

void ny_dbg_print(ny_dbg_flag_t flag, const char *file, int line, const char *fn, const char *fmt,
                  ...) {
  if (!(ny_dbg_enabled & flag))
    return;
  va_list ap;
  va_start(ap, fmt);
  char message[4096];
  vsnprintf(message, sizeof(message), fmt, ap);
  va_end(ap);
  ny_dbg_ring_capture(dbg_flag_name(flag), message);
  if (flag == NY_DBG_PASS && dbg_scope_stdlib &&
      (strncmp(message, "PHASE ", 6) == 0 || strncmp(message, "ROUTE ", 6) == 0 ||
       strncmp(message, "PIPELINE ", 9) == 0))
    dbg_scope_stdlib = 0;
  if (ny_dbg_suppressed_by_scope())
    return;
  const char *pass = NULL;
  if (strncmp(message, "pass='", 6) == 0) {
    pass = message + 6;
    const char *end = strchr(pass, '\'');
    if (end) {
      static char pass_name[128];
      size_t len = (size_t)(end - pass);
      if (len >= sizeof(pass_name))
        len = sizeof(pass_name) - 1;
      memcpy(pass_name, pass, len);
      pass_name[len] = '\0';
      pass = pass_name;
    }
  }
  if (!dbg_filter_allows(flag, message, pass))
    return;
  if (dbg_delta_only && flag == NY_DBG_PASS && strncmp(message, "pass=", 5) == 0 &&
      !dbg_pass_has_delta(message))
    return;
  if (flag == NY_DBG_PASS && !dbg_json_enabled && !dbg_fingerprint_full_enabled() &&
      strncmp(message, "IR FINGERPRINT ", 15) == 0) {
    char pass_name[128] = "?";
    const char *p = strstr(message, "pass='");
    if (p) {
      p += 6;
      const char *e = strchr(p, '\'');
      if (e && e > p) {
        size_t n = (size_t)(e - p);
        if (n >= sizeof(pass_name))
          n = sizeof(pass_name) - 1;
        memcpy(pass_name, p, n);
        pass_name[n] = '\0';
      }
    }
    char changed[16] = "?";
    const char *c = strstr(message, "changed=");
    if (c) {
      c += 8;
      size_t n = strcspn(c, " \t");
      if (n >= sizeof(changed))
        n = sizeof(changed) - 1;
      memcpy(changed, c, n);
      changed[n] = '\0';
    }
    char body[256];
    snprintf(body, sizeof(body), "IR FINGERPRINT pass='%s' changed=%s", pass_name, changed);
    dbg_line_batch_add(NY_DBG_PASS, body);
    return;
  }
  if (flag == NY_DBG_PASS && !dbg_json_enabled && !dbg_verbose_raw_enabled() &&
      strncmp(message, "OPT REGRESSION CANDIDATE ", 25) == 0) {
    char pass_name[128] = "?";
    const char *p = strstr(message, "pass='");
    if (p) {
      p += 6;
      const char *e = strchr(p, '\'');
      if (e && e > p) {
        size_t n = (size_t)(e - p);
        if (n >= sizeof(pass_name))
          n = sizeof(pass_name) - 1;
        memcpy(pass_name, p, n);
        pass_name[n] = '\0';
      }
    }
    char body[256];
    snprintf(body, sizeof(body), "OPT REGRESSION CANDIDATE pass='%s'", pass_name);
    dbg_line_batch_add(NY_DBG_PASS, body);
    return;
  }
  if (dbg_json_enabled) {
    const char *end = strpbrk(message, " \t");
    char event[96];
    size_t n = end ? (size_t)(end - message) : strlen(message);
    if (n >= sizeof(event))
      n = sizeof(event) - 1;
    memcpy(event, message, n);
    event[n] = '\0';
    dbg_json_emit(flag, event, end ? end + 1 : "");
    return;
  }
  if ((flag == NY_DBG_OPT_MISS || flag == NY_DBG_TYPE_DETAIL) &&
      !dbg_json_enabled && !dbg_verbose_raw_enabled()) {
    dbg_line_batch_add(flag, message);
    return;
  }
  dbg_print_prefix(flag);
  const char *event_color = dbg_event_color(message);
  if (event_color) {
    size_t word_len = strcspn(message, " \t");
    fprintf(stderr, "%s%.*s%s%s", event_color, (int)word_len, message, dbg_reset_color(),
            message + word_len);
  } else {
    fputs(message, stderr);
  }
  if (dbg_show_location && file && fn) {
    const char *base = strrchr(file, '/');
    base = base ? base + 1 : file;
    fprintf(stderr, "  %s%s:%d %s%s()\n", dbg_reset_color(), base, line, dbg_flag_color(flag), fn);
  } else {
    fputc('\n', stderr);
  }
}

void ny_dbg_ir_diff(ny_dbg_flag_t flag, const void *func, const char *tag, const void *before,
                    const void *after) {
  if (!(ny_dbg_enabled & flag))
    return;
  if (ny_dbg_suppressed_by_scope())
    return;
  (void)func;
  const nyr_func_t *b = (const nyr_func_t *)before;
  const nyr_func_t *a = (const nyr_func_t *)after;
  if (!a)
    return;
  if (!dbg_filter_allows(flag, tag, tag))
    return;
  if (dbg_delta_only && nyr_diff_is_empty(b, a))
    return;
  /*
   * The pass event already reports unchanged IR; reserve diffs for edits.
   */
  if (nyr_diff_is_empty(b, a))
    return;
  if (dbg_json_enabled) {
    FILE *capture = tmpfile();
    if (capture) {
      nyr_dump_diff(capture, b, a, tag);
      fflush(capture);
      dbg_json_emit_file(flag, tag ? tag : "ir_diff", capture);
      fclose(capture);
    }
    return;
  }
  dbg_print_prefix(flag);
  const char *color = dbg_flag_color(flag);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%s%s  ▸ ", color, tag, reset);
  /*
   * Use the existing IR diff engine
   */
  nyr_dump_diff(stderr, b, a, tag);
}

void ny_dbg_inst_rewrite(const void *before, const void *after, const char *reason) {
  if (!dbg_filter_allows(NY_DBG_INST, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_INST))
    return;
  (void)before;
  (void)after;
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_INST, "rewrite", reason);
    return;
  }
  dbg_line_batch_add(NY_DBG_INST, reason ? reason : "");
}

void ny_dbg_value_lifetime(int value, const char *event, const char *detail) {
  if (!dbg_filter_allows(NY_DBG_VALUE, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_VALUE))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_VALUE, event, "v%d %s", value, detail ? detail : "");
    return;
  }
  dbg_print_prefix(NY_DBG_VALUE);
  const char *color = dbg_flag_color(NY_DBG_VALUE);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%sv%-4d%s %s  %s\n", color, value, reset, event, detail);
}

/*
 * Per-function lowering flow: instruction lines accumulate into one wide
 * buffer and flush as a single wrapped line at the next function boundary,
 * turning ~66 lines per function into one (width over height at -vvvv+).
 */
#define NY_LOWER_FLOW_MAX 24576
static char dbg_lower_flow[NY_LOWER_FLOW_MAX];
static size_t dbg_lower_flow_len;
static char dbg_lower_fn[128];
static size_t dbg_lower_inst_count;

static void dbg_lower_flow_flush(void);

/*
 * Module prefixes seen on armed function names (e.g. "str", "core"):
 * heuristic/ABI lines reference functions mid-message, so the tier gate
 * matches these prefixes instead of exact position.
 */
#define DBG_MODULE_PREFIX_MAX 48
#define DBG_MODULE_PREFIX_CAP 64
static char dbg_module_prefixes[DBG_MODULE_PREFIX_CAP][DBG_MODULE_PREFIX_MAX];
static size_t dbg_module_prefix_count;

static void dbg_module_prefix_add(const char *name) {
  if (!name)
    return;
  /*
   * Register every dot-delimited prefix of the qualified name so trace
   * lines match at any spelling: "core.str.find" registers "std",
   * "core", "core.str", and the full name.
   */
  const char *start = name;
  for (const char *scan = name;; ++scan) {
    if (*scan == '.' || *scan == '\0') {
      size_t len = (size_t)(scan - start);
      if (len > 0 && len < DBG_MODULE_PREFIX_MAX) {
        char prefix[DBG_MODULE_PREFIX_MAX];
        memcpy(prefix, start, len);
        prefix[len] = '\0';
        bool known = false;
        for (size_t i = 0; i < dbg_module_prefix_count; ++i)
          if (strcmp(dbg_module_prefixes[i], prefix) == 0) {
            known = true;
            break;
          }
        if (!known && dbg_module_prefix_count < DBG_MODULE_PREFIX_CAP)
          snprintf(dbg_module_prefixes[dbg_module_prefix_count++], DBG_MODULE_PREFIX_MAX, "%s",
                   prefix);
      }
      if (*scan == '\0')
        break;
      start = scan + 1;
    }
  }
}

/*
 * Module leaves seeded at stdlib load ("str", "dict", "iter", ...).  A
 * message token starting with "<leaf>." names a module function and
 * defers to -vvvvvv.
 */
static char dbg_module_leaves[DBG_MODULE_PREFIX_CAP][DBG_MODULE_PREFIX_MAX];
static size_t dbg_module_leaf_count;

void ny_dbg_register_module_prefix(const char *module_name) {
  if (!module_name)
    return;
  const char *leaf = strrchr(module_name, '.');
  leaf = leaf ? leaf + 1 : module_name;
  if (!*leaf)
    return;
  for (size_t i = 0; i < dbg_module_leaf_count; ++i)
    if (strcmp(dbg_module_leaves[i], leaf) == 0)
      return;
  if (dbg_module_leaf_count < DBG_MODULE_PREFIX_CAP)
    snprintf(dbg_module_leaves[dbg_module_leaf_count++], DBG_MODULE_PREFIX_MAX, "%s", leaf);
}

/*
 * True when any whitespace/bracket-delimited token starts with
 * "<module-leaf>." (e.g. "str.find", "dict.dict_clone") — a reference to
 * module code, which defers to -vvvvvv.  "string"/"str/str" don't match.
 */
int ny_dbg_msg_names_module_fn(const char *msg) {
  if (!msg || dbg_module_leaf_count == 0)
    return 0;
  const char *p = msg;
  while (*p) {
    while (*p == ' ' || *p == '[' || *p == ']' || *p == '(' || *p == ')' || *p == '=' ||
           *p == ':' || *p == ',')
      p++;
    if (!*p)
      break;
    const char *start = p;
    while (*p && *p != ' ' && *p != ']' && *p != ',' && *p != ')')
      p++;
    /*
     * Every outer-loop iteration must consume input, even if a future
     * token delimiter is added to the scanner without being added to the
     * leading-skip set above.  In particular, a trace ending in `)` used
     * to leave p unchanged forever while classifying `(no overload)`.
     */
    if (p == start) {
      ++p;
      continue;
    }
    for (size_t i = 0; i < dbg_module_leaf_count; ++i) {
      size_t llen = strlen(dbg_module_leaves[i]);
      size_t tlen = (size_t)(p - start);
      if (tlen > llen && strncmp(start, dbg_module_leaves[i], llen) == 0 && start[llen] == '.')
        return 1;
    }
  }
  return 0;
}

void ny_dbg_lower_fn(const char *name) {
  dbg_module_prefix_add(name);
  if (name)
    ny_dbg_register_module_prefix(name);
  dbg_lower_flow_flush();
  snprintf(dbg_lower_fn, sizeof(dbg_lower_fn), "%s", name && *name ? name : "<fn>");
}

static void dbg_lower_flow_flush(void) {
  if (!dbg_lower_flow_len)
    return;
  /*
   * Module-qualified functions (stdlib and user modules) defer their
   * per-instruction detail to -vvvvvv; the user's own top-level code
   * always reports. Width-preserving: the packed flow keeps every
   * instruction, the tier decides who sees it.
   */
  if (dbg_verbosity < 6 && strchr(dbg_lower_fn, '.')) {
    dbg_lower_flow_len = 0;
    dbg_lower_inst_count = 0;
    dbg_lower_fn[0] = '\0';
    return;
  }
  dbg_print_prefix(NY_DBG_LOWER);
  const char *color = dbg_flag_color(NY_DBG_LOWER);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%s%s  %zu insts: ", color, dbg_lower_fn[0] ? dbg_lower_fn : "<fn>", reset,
          dbg_lower_inst_count);
  size_t off = 0;
  while (off < dbg_lower_flow_len) {
    if (dbg_lower_flow[off] == '\n') {
      fputc('\n', stderr);
      fputs("  ", stderr);
      off++;
      continue;
    }
    fputc(dbg_lower_flow[off], stderr);
    off++;
  }
  fputc('\n', stderr);
  dbg_lower_flow_len = 0;
  dbg_lower_inst_count = 0;
  dbg_lower_fn[0] = '\0';
}

void ny_dbg_lower_step(const char *stage, const void *input, const void *output,
                       const char *detail) {
  if (!dbg_filter_allows(NY_DBG_LOWER, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_LOWER))
    return;
  (void)input;
  (void)output;
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_LOWER, stage, detail);
    return;
  }
  /*
   * A new function's "building <name>" marker flushes the previous
   * function's packed flow and opens a fresh one.
   */
  if (stage && strncmp(stage, "building ", 9) == 0) {
    dbg_lower_flow_flush();
    snprintf(dbg_lower_fn, sizeof(dbg_lower_fn), "%s", stage + 9);
    return;
  }
  dbg_lower_flow_flush();
  if (ny_dbg_suppressed_by_scope())
    return;
  dbg_print_prefix(NY_DBG_LOWER);
  const char *color = dbg_flag_color(NY_DBG_LOWER);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%s%s  %s\n", color, stage, reset, detail);
}

void ny_dbg_lower_instruction(size_t index, const char *op, int dst, int a, int b, int c,
                              int64_t imm, const char *symbol) {
  if (!dbg_filter_allows(NY_DBG_LOWER, NULL, NULL))
    return;
  /*
   * Value summaries at -vv must not expand into a full instruction dump.
   */
  if (!(ny_dbg_enabled & NY_DBG_LOWER))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_LOWER, "instruction",
                    "index=%zu op=%s dst=%d args=%d,%d,%d imm=%lld symbol=%s", index, op ? op : "?",
                    dst, a, b, c, (long long)imm, symbol ? symbol : "");
    return;
  }
  /*
   * Append one compact token to the per-function flow (flushed as a
   * single wrapped line at the function boundary).
   */
  char token[192];
  size_t used = 0;
  used += (size_t)snprintf(token + used, sizeof(token) - used, "i%zu ", index);
  used += (size_t)snprintf(token + used, sizeof(token) - used, "%s ", op ? op : "<unknown>");
  if (symbol && *symbol)
    used += (size_t)snprintf(token + used, sizeof(token) - used, "@%s ", symbol);
  else if (op && strncmp(op, "const.", 6) == 0)
    used += (size_t)snprintf(token + used, sizeof(token) - used, "#%lld ", (long long)imm);
  else if (op && (strcmp(op, "load.local") == 0 || strcmp(op, "store.local") == 0))
    used += (size_t)snprintf(token + used, sizeof(token) - used, "slot=%lld ", (long long)imm);
  if (dst >= 0)
    used += (size_t)snprintf(token + used, sizeof(token) - used, "v%d", dst);
  int inputs[] = {a, b, c};
  bool first = true;
  for (size_t i = 0; i < sizeof(inputs) / sizeof(inputs[0]); ++i) {
    if (inputs[i] < 0)
      continue;
    used += (size_t)snprintf(token + used, sizeof(token) - used, "%sv%d", first ? " [" : ",",
                             inputs[i]);
    first = false;
  }
  if (!first)
    used += (size_t)snprintf(token + used, sizeof(token) - used, "]");
  if (used >= sizeof(token))
    used = sizeof(token) - 1;
  token[used] = '\0';
  if (dbg_lower_flow_len + used + 4 < NY_LOWER_FLOW_MAX) {
    if (dbg_lower_flow_len)
      dbg_lower_flow[dbg_lower_flow_len++] = ' ';
    memcpy(dbg_lower_flow + dbg_lower_flow_len, token, used);
    dbg_lower_flow_len += used;
    dbg_lower_flow[dbg_lower_flow_len] = '\0';
    dbg_lower_inst_count++;
  } else {
    dbg_lower_flow_flush();
  }
}

bool ny_dbg_lower_sequence_duplicate(size_t length, uint64_t fingerprint) {
  bool duplicate = dbg_have_last_lower && dbg_last_lower_length == length &&
                   dbg_last_lower_fingerprint == fingerprint &&
                   !ny_env_truthy(getenv("NY_DEBUG_LOWER_DUPLICATES"));
  dbg_last_lower_length = length;
  dbg_last_lower_fingerprint = fingerprint;
  dbg_have_last_lower = true;
  return duplicate;
}

void ny_dbg_regalloc_batch_begin(void) {
  if (!ny_dbg_is_enabled(NY_DBG_REGALLOC) || !dbg_filter_allows(NY_DBG_REGALLOC, NULL, NULL))
    return;
  dbg_regalloc_count = 0;
}

static const char *dbg_regalloc_class(const char *reason, const char **choice) {
  static const struct {
    const char *name;
    const char *short_name;
  } classes[] = {{"class=GPR ", "G"}, {"class=FPR ", "F"}, {"class=VEC ", "V"}, {"class=", "?"}};
  if (choice)
    *choice = reason ? reason : "";
  if (!reason)
    return "?";
  for (size_t i = 0; i < sizeof(classes) / sizeof(classes[0]); ++i) {
    size_t n = strlen(classes[i].name);
    if (strncmp(reason, classes[i].name, n) == 0) {
      if (choice)
        *choice = reason + n;
      return classes[i].short_name;
    }
  }
  return "?";
}

void ny_dbg_regalloc_batch_end(void) {
  if (!dbg_regalloc_count) {
    free(dbg_regalloc_entries);
    dbg_regalloc_entries = NULL;
    dbg_regalloc_capacity = 0;
    return;
  }
  /*
   * A batch belongs to one function's allocation: stdlib-scoped batches
   * defer their detail to -vvvvvv like every other channel.
   */
  if (ny_dbg_suppressed_by_scope()) {
    free(dbg_regalloc_entries);
    dbg_regalloc_entries = NULL;
    dbg_regalloc_capacity = 0;
    dbg_regalloc_count = 0;
    return;
  }
  if (dbg_json_enabled) {
    for (size_t i = 0; i < dbg_regalloc_count; ++i) {
      const dbg_regalloc_entry_t *entry = &dbg_regalloc_entries[i];
      dbg_json_printf(NY_DBG_REGALLOC, "allocation_summary",
                      "vreg=%d preg=%d reason=%s segments=%u", entry->vreg,
                      entry->preg, entry->reason, entry->count);
    }
  } else {
    size_t groups = dbg_regalloc_count;
    unsigned long long segments = 0;
    for (size_t i = 0; i < groups; ++i)
      segments += dbg_regalloc_entries[i].count;
    static _Atomic int dbg_regalloc_full_cached = -1;
    bool full = groups <= 24 ||
                ny_env_flag_cached(&dbg_regalloc_full_cached, "NYTRIX_DBG_REGALLOC_FULL", false);
    dbg_print_prefix(NY_DBG_REGALLOC);
    fprintf(stderr,
            "assignments=%zu segments=%llu (G=GPR, F=FPR, V=VEC; "
            "!reason only for non-default choices; ×N=segments)\n",
            groups, segments);
    if (full) {
      for (size_t base = 0; base < groups; base += 6) {
        dbg_print_prefix(NY_DBG_REGALLOC);
        fputs("  ", stderr);
        size_t end = base + 6;
        if (end > groups)
          end = groups;
        for (size_t i = base; i < end; ++i) {
          const dbg_regalloc_entry_t *entry = &dbg_regalloc_entries[i];
          const char *choice = NULL;
          const char *reg_class = dbg_regalloc_class(entry->reason, &choice);
          if (i > base)
            fputs("  ", stderr);
          fprintf(stderr, "%s:", reg_class);
          if (entry->preg >= 0)
            fprintf(stderr, "v%d→r%d", entry->vreg, entry->preg);
          else
            fprintf(stderr, "v%d→SPILL%d", entry->vreg, -entry->preg);
          if (strcmp(choice, "lowest-free") != 0)
            fprintf(stderr, "!%s", choice);
          if (entry->count > 1)
            fprintf(stderr, "×%u", entry->count);
        }
        fputc('\n', stderr);
      }
    } else {
      /*
       * Large functions emit tens of thousands of assignments.  Print an
       * aggregate instead of thousands of lines: counts per reason and per
       * register class/register, plus a short head/tail sample.  The full
       * map stays available through NYTRIX_DBG_REGALLOC_FULL=1.
       */
      typedef struct {
        char reason[96];
        size_t groups;
        unsigned long long segments;
      } dbg_reason_row_t;
      dbg_reason_row_t reasons[32] = {{0}};
      size_t reason_count = 0, reason_overflow_groups = 0;
      unsigned long long reason_overflow_segments = 0;
      size_t reg_entries[4][256] = {{0}};
      size_t reg_overflow_entries = 0;
      size_t spill_entries = 0;
      for (size_t i = 0; i < groups; ++i) {
        const dbg_regalloc_entry_t *entry = &dbg_regalloc_entries[i];
        const char *choice = NULL;
        const char *reg_class = dbg_regalloc_class(entry->reason, &choice);
        int ci = strcmp(reg_class, "G") == 0   ? 0
                 : strcmp(reg_class, "F") == 0 ? 1
                 : strcmp(reg_class, "V") == 0 ? 2
                                                : 3;
        if (entry->preg >= 0 && entry->preg < 256)
          ++reg_entries[ci][entry->preg];
        else if (entry->preg >= 256)
          ++reg_overflow_entries;
        else
          ++spill_entries;
        int found = -1;
        for (size_t r = 0; r < reason_count; ++r)
          if (strcmp(reasons[r].reason, choice) == 0) {
            found = (int)r;
            break;
          }
        if (found < 0 && reason_count < sizeof(reasons) / sizeof(reasons[0])) {
          found = (int)reason_count++;
          snprintf(reasons[found].reason, sizeof(reasons[found].reason), "%s",
                   choice);
        }
        if (found >= 0) {
          ++reasons[found].groups;
          reasons[found].segments += entry->count;
        } else {
          ++reason_overflow_groups;
          reason_overflow_segments += entry->count;
        }
      }
      dbg_print_prefix(NY_DBG_REGALLOC);
      fputs("  by-reason:", stderr);
      size_t shown_reasons = 0;
      for (size_t r = 0; r < reason_count; ++r) {
        if (shown_reasons >= 8)
          break;
        fprintf(stderr, "%s%s=%zu/%llu", shown_reasons ? "  " : " ",
                reasons[r].reason[0] ? reasons[r].reason : "default",
                reasons[r].groups, reasons[r].segments);
        ++shown_reasons;
      }
      if (reason_count > shown_reasons)
        fprintf(stderr, "  +%zu more", reason_count - shown_reasons);
      if (reason_overflow_groups)
        fprintf(stderr, "  other=%zu/%llu", reason_overflow_groups,
                reason_overflow_segments);
      if (!reason_count && !reason_overflow_groups)
        fputs(" none", stderr);
      fputc('\n', stderr);
      static const char *const class_names[4] = {"G", "F", "V", "?"};
      for (int ci = 0; ci < 4; ++ci) {
        size_t total = 0;
        for (int r = 0; r < 256; ++r)
          total += reg_entries[ci][r];
        if (!total)
          continue;
        size_t reg_kinds = 0;
        for (int r = 0; r < 256; ++r)
          if (reg_entries[ci][r])
            ++reg_kinds;
        dbg_print_prefix(NY_DBG_REGALLOC);
        fprintf(stderr, "  %s:", class_names[ci]);
        size_t printed = 0;
        for (int r = 0; r < 256; ++r) {
          if (!reg_entries[ci][r])
            continue;
          if (printed >= 16) {
            fprintf(stderr, " ... (+%zu regs)", reg_kinds - printed);
            break;
          }
          fprintf(stderr, " r%d×%zu", r, reg_entries[ci][r]);
          ++printed;
        }
        fputc('\n', stderr);
      }
      if (reg_overflow_entries) {
        dbg_print_prefix(NY_DBG_REGALLOC);
        fprintf(stderr, "  reg>=256 entries=%zu\n", reg_overflow_entries);
      }
      if (spill_entries) {
        dbg_print_prefix(NY_DBG_REGALLOC);
        fprintf(stderr, "  SPILL entries=%zu\n", spill_entries);
      }
      size_t head = groups < 6 ? groups : 6;
      size_t tail = groups > head + 2 ? 2 : 0;
      for (int part = 0; part < 2; ++part) {
        size_t begin = part == 0 ? 0 : groups - tail;
        size_t end = part == 0 ? head : groups;
        if (begin >= end)
          continue;
        dbg_print_prefix(NY_DBG_REGALLOC);
        fputs(part == 0 ? "  head:" : "  tail:", stderr);
        for (size_t i = begin; i < end; ++i) {
          const dbg_regalloc_entry_t *entry = &dbg_regalloc_entries[i];
          const char *choice = NULL;
          const char *reg_class = dbg_regalloc_class(entry->reason, &choice);
          fprintf(stderr, "  %s:v%d→%s%d", reg_class, entry->vreg,
                  entry->preg >= 0 ? "r" : "SPILL",
                  entry->preg >= 0 ? entry->preg : -entry->preg);
          if (strcmp(choice, "lowest-free") != 0)
            fprintf(stderr, "!%s", choice);
          if (entry->count > 1)
            fprintf(stderr, "×%u", entry->count);
        }
        fputc('\n', stderr);
      }
      size_t elided = groups > head + tail ? groups - head - tail : 0;
      if (elided) {
        dbg_print_prefix(NY_DBG_REGALLOC);
        fprintf(stderr,
                "  ... %zu assignments elided (NYTRIX_DBG_REGALLOC_FULL=1 "
                "shows all)\n",
                elided);
      }
    }
  }
  free(dbg_regalloc_entries);
  dbg_regalloc_entries = NULL;
  dbg_regalloc_count = 0;
  dbg_regalloc_capacity = 0;
}

void ny_dbg_regalloc_decision(int vreg, int preg, const char *reason) {
  if (!dbg_filter_allows(NY_DBG_REGALLOC, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_REGALLOC))
    return;
  const char *why = reason ? reason : "";
  for (size_t i = 0; i < dbg_regalloc_count; ++i) {
    dbg_regalloc_entry_t *entry = &dbg_regalloc_entries[i];
    if (entry->vreg == vreg && entry->preg == preg && strcmp(entry->reason, why) == 0) {
      if (entry->count < UINT_MAX)
        ++entry->count;
      return;
    }
  }
  if (dbg_regalloc_count == dbg_regalloc_capacity) {
    size_t capacity = dbg_regalloc_capacity ? dbg_regalloc_capacity * 2 : 32;
    dbg_regalloc_entry_t *entries = realloc(dbg_regalloc_entries, capacity * sizeof(*entries));
    if (!entries) {
      /*
       * Debug output must never make allocation fail.
       */
      if (dbg_json_enabled)
        dbg_json_printf(NY_DBG_REGALLOC, "allocation", "vreg=%d preg=%d reason=%s", vreg, preg,
                        why);
      else {
        dbg_print_prefix(NY_DBG_REGALLOC);
        if (ny_dbg_suppressed_by_scope())
          return;
        fprintf(stderr, "v%-4d → %s%d  %s\n", vreg, preg >= 0 ? "r" : "SPILL",
                preg >= 0 ? preg : -preg, why);
      }
      return;
    }
    dbg_regalloc_entries = entries;
    dbg_regalloc_capacity = capacity;
  }
  dbg_regalloc_entry_t *entry = &dbg_regalloc_entries[dbg_regalloc_count++];
  entry->vreg = vreg;
  entry->preg = preg;
  snprintf(entry->reason, sizeof(entry->reason), "%s", why);
  entry->count = 1;
}

void ny_dbg_regalloc_block(size_t block, size_t peak_live, size_t live_in, size_t live_out,
                           size_t spills, size_t reloads) {
  if (!dbg_filter_allows(NY_DBG_REGALLOC, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_REGALLOC))
    return;
  if (ny_dbg_suppressed_by_scope())
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_REGALLOC, "block_pressure",
                    "block=%zu peak_live=%zu live_in=%zu live_out=%zu "
                    "home_stores=%zu home_reloads=%zu",
                    block, peak_live, live_in, live_out, spills, reloads);
    return;
  }
  char body[256];
  snprintf(body, sizeof(body),
           "B%-4zu peak_live=%zu live=%zu→%zu home_stores=%zu home_reloads=%zu",
           block, peak_live, live_in, live_out, spills, reloads);
  dbg_line_batch_add(NY_DBG_REGALLOC, body);
}

void ny_dbg_abi_classify(const char *name, const char *cls, const char *detail) {
  if (!dbg_filter_allows(NY_DBG_ABI, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_ABI))
    return;
  /*
   * Module-qualified functions defer ABI detail to -vvvvvv.
   */
  if (dbg_verbosity < 6 && name && strchr(name, '.'))
    return;
  if (dbg_json_enabled) {
    char payload[1024];
    snprintf(payload, sizeof(payload), "%s: %s", cls ? cls : "?", detail ? detail : "");
    dbg_json_emit(NY_DBG_ABI, name ? name : "classification", payload);
    return;
  }
  const char *color = dbg_flag_color(NY_DBG_ABI);
  const char *reset = dbg_reset_color();
  char body[384];
  snprintf(body, sizeof(body), "%s%-20s%s  %s  %s", color, name, reset, cls, detail);
  dbg_line_batch_add(NY_DBG_ABI, body);
}

void ny_dbg_elf_section(const char *name, size_t offset, size_t size, int flags) {
  if (!dbg_filter_allows(NY_DBG_ELF, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_ELF))
    return;
  if (dbg_json_enabled) {
    char payload[256];
    snprintf(payload, sizeof(payload), "offset=%#zx size=%#zx flags=%#x", offset, size, flags);
    dbg_json_emit(NY_DBG_ELF, name ? name : "section", payload);
    return;
  }
  dbg_print_prefix(NY_DBG_ELF);
  const char *color = dbg_flag_color(NY_DBG_ELF);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%-10s%s  off=%#zx sz=%#zx flg=%#x\n", color, name, reset, offset, size, flags);
}

void ny_dbg_elf_reloc(size_t offset, const char *symbol, const char *type) {
  if (!dbg_filter_allows(NY_DBG_ELF, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_ELF))
    return;
  if (dbg_json_enabled) {
    char payload[512];
    snprintf(payload, sizeof(payload), "offset=%#zx type=%s symbol=%s", offset, type ? type : "?",
             symbol ? symbol : "?");
    dbg_json_emit(NY_DBG_ELF, "relocation", payload);
    return;
  }
  dbg_print_prefix(NY_DBG_ELF);
  fprintf(stderr, "reloc off=%#zx type=%s symbol=%s\n", offset, type ? type : "?",
          symbol ? symbol : "?");
}

void ny_dbg_elf_symbol(const char *name, const char *section, size_t value, size_t size) {
  if (!dbg_filter_allows(NY_DBG_ELF, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_ELF))
    return;
  if (dbg_json_enabled) {
    char payload[512];
    snprintf(payload, sizeof(payload), "section=%s value=%#zx size=%#zx", section ? section : "?",
             value, size);
    dbg_json_emit(NY_DBG_ELF, name ? name : "symbol", payload);
    return;
  }
  dbg_print_prefix(NY_DBG_ELF);
  fprintf(stderr, "symbol %-28s section=%s value=%#zx size=%#zx\n", name ? name : "?",
          section ? section : "?", value, size);
}

void ny_dbg_type_unify(const char *a, const char *b, const char *result) {
  if (!dbg_filter_allows(NY_DBG_TYPE, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_TYPE))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_TYPE, "unify", "%s ~ %s => %s", a ? a : "?", b ? b : "?",
                    result ? result : "?");
    return;
  }
  dbg_print_prefix(NY_DBG_TYPE);
  const char *color = dbg_flag_color(NY_DBG_TYPE);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%s%s ~ %s%s%s → %s%s%s\n", color, a, reset, color, b, reset, color, result,
          reset);
}

void ny_dbg_effect_row(const char *fn, const char *reads, const char *writes, int alloc) {
  if (!dbg_filter_allows(NY_DBG_EFFECT, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_EFFECT))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_EFFECT, "effect_row", "fn=%s reads=%s writes=%s alloc=%d", fn ? fn : "?",
                    reads ? reads : "", writes ? writes : "", alloc);
    return;
  }
  dbg_print_prefix(NY_DBG_EFFECT);
  const char *color = dbg_flag_color(NY_DBG_EFFECT);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%-25s%s  R:{%s} W:{%s} A:%d\n", color, fn, reset, reads, writes, alloc);
}

void ny_dbg_verify_fail(const char *pass, const char *err) {
  if (!dbg_filter_allows(NY_DBG_VERIFY, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_VERIFY))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_VERIFY, "verify_fail", "pass=%s error=%s", pass ? pass : "?",
                    err ? err : "?");
    return;
  }
  dbg_print_prefix(NY_DBG_VERIFY);
  const char *color = dbg_flag_color(NY_DBG_VERIFY);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s✗ FAIL%s after %s: %s\n", color, reset, pass, err);
}

void ny_dbg_rollback(const char *pass) {
  if (!dbg_filter_allows(NY_DBG_ROLLBACK, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_ROLLBACK))
    return;
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_ROLLBACK, "rollback", pass);
    return;
  }
  dbg_print_prefix(NY_DBG_ROLLBACK);
  const char *color = dbg_flag_color(NY_DBG_ROLLBACK);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s↩ ROLLBACK%s %s\n", color, reset, pass);
}

void ny_dbg_cfg_mutate(const char *mutate, int from_block, int to_block) {
  if (!dbg_filter_allows(NY_DBG_CFG, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_CFG))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_CFG, "cfg_mutation", "%s from=B%d to=B%d", mutate ? mutate : "?",
                    from_block, to_block);
    return;
  }
  dbg_print_prefix(NY_DBG_CFG);
  const char *color = dbg_flag_color(NY_DBG_CFG);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%s%s  B%d → B%d\n", color, mutate, reset, from_block, to_block);
}

void ny_dbg_escape_mark(int slot, const char *reason) {
  if (!dbg_filter_allows(NY_DBG_ESCAPE, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_ESCAPE))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_ESCAPE, "escape", "slot=%d reason=%s", slot, reason ? reason : "");
    return;
  }
  dbg_print_prefix(NY_DBG_ESCAPE);
  const char *color = dbg_flag_color(NY_DBG_ESCAPE);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%ssl%03d%s  %s\n", color, slot, reset, reason);
}

void ny_dbg_sroa_promote(int slot, const char *detail) {
  if (!dbg_filter_allows(NY_DBG_ESCAPE, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_ESCAPE))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_ESCAPE, "sroa_promote", "slot=%d %s", slot, detail ? detail : "");
    return;
  }
  dbg_print_prefix(NY_DBG_ESCAPE);
  const char *color = dbg_flag_color(NY_DBG_ESCAPE);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%sPROMOTE sl%03d%s  %s\n", color, slot, reset, detail);
}

void ny_dbg_sccp_overdefined(int value, const char *reason) {
  if (!dbg_filter_allows(NY_DBG_VALUE, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_VALUE))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_VALUE, "overdefined", "value=%d reason=%s", value, reason ? reason : "");
    return;
  }
  dbg_print_prefix(NY_DBG_VALUE);
  const char *color = dbg_flag_color(NY_DBG_VALUE);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%sv%-4d OVERDEFINED%s  %s\n", color, value, reset, reason);
}

void ny_dbg_licm_hoist(int inst_idx, const char *detail) {
  if (!dbg_filter_allows(NY_DBG_INST, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_INST))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_INST, "licm_hoist", "inst=%d %s", inst_idx, detail ? detail : "");
    return;
  }
  dbg_print_prefix(NY_DBG_INST);
  const char *color = dbg_flag_color(NY_DBG_INST);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%sHOIST i%04d%s  %s\n", color, inst_idx, reset, detail);
}

void ny_dbg_value_trace(int value, const char *event, const char *detail) {
  if (!dbg_filter_allows(NY_DBG_VALUE_TRACE, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_VALUE_TRACE))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_VALUE_TRACE, event, "value=%d %s", value, detail ? detail : "");
    return;
  }
  dbg_print_prefix(NY_DBG_VALUE_TRACE);
  const char *color = dbg_flag_color(NY_DBG_VALUE_TRACE);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%sv%-4d %s%s  %s\n", color, value, event, reset, detail);
}

void ny_dbg_lower_detailed(const char *stage, const void *input, const void *output,
                           const char *detail) {
  if (!dbg_filter_allows(NY_DBG_LOWER_DETAILED, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_LOWER_DETAILED))
    return;
  (void)input;
  (void)output;
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_LOWER_DETAILED, stage, detail);
    return;
  }
  dbg_print_prefix(NY_DBG_LOWER_DETAILED);
  const char *color = dbg_flag_color(NY_DBG_LOWER_DETAILED);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%s%s  %s\n", color, stage, reset, detail);
}

void ny_dbg_type_detail(const char *phase, const char *detail) {
  if (!dbg_filter_allows(NY_DBG_TYPE_DETAIL, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_TYPE_DETAIL))
    return;
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_TYPE_DETAIL, phase ? phase : "type", detail);
    return;
  }
  char body[512];
  snprintf(body, sizeof(body), "%s  %s", phase ? phase : "type", detail ? detail : "");
  dbg_line_batch_add(NY_DBG_TYPE_DETAIL, body);
}

void ny_dbg_trait_detail(const char *detail) {
  if (!dbg_filter_allows(NY_DBG_TRAIT, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_TRAIT))
    return;
  if (dbg_json_enabled) {
    dbg_json_emit(NY_DBG_TRAIT, "resolution", detail);
    return;
  }
  dbg_print_prefix(NY_DBG_TRAIT);
  fprintf(stderr, "%s\n", detail ? detail : "trait resolution");
}

void ny_dbg_opt_missed(const char *pass, const char *pattern, const char *detail) {
  if (!dbg_filter_allows(NY_DBG_OPT_MISS, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_OPT_MISS))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_OPT_MISS, "missed_optimization", "pass=%s pattern=%s %s",
                    pass ? pass : "?", pattern ? pattern : "?", detail ? detail : "");
    return;
  }
  char body[512];
  snprintf(body, sizeof(body), "MISSED %s  %s: %s", pass ? pass : "?",
           pattern ? pattern : "?", detail ? detail : "");
  dbg_line_batch_add(NY_DBG_OPT_MISS, body);
}

void ny_dbg_mem_layout(const char *name, size_t offset, size_t size, int align,
                       const char *detail) {
  if (!dbg_filter_allows(NY_DBG_MEM, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_MEM))
    return;
  if (ny_dbg_suppressed_by_scope())
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_MEM, "memory_layout", "name=%s offset=%zu size=%zu align=%d %s",
                    name ? name : "?", offset, size, align, detail ? detail : "");
    return;
  }
  const char *color = dbg_flag_color(NY_DBG_MEM);
  const char *reset = dbg_reset_color();
  char body[416];
  snprintf(body, sizeof(body), "%s%s%s  off=%#zx sz=%#zx al=%d  %s", color, name, reset,
           offset, size, align, detail);
  dbg_line_batch_add(NY_DBG_MEM, body);
}

void ny_dbg_opt_profile(const char *name, const char *metric, double value) {
  if (!dbg_filter_allows(NY_DBG_PASS, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_PASS))
    return;
  if (dbg_json_enabled) {
    dbg_json_printf(NY_DBG_PASS, "profile", "name=%s metric=%s value=%.9g", name ? name : "",
                    metric ? metric : "?", value);
    return;
  }
  (void)name;
  dbg_print_prefix(NY_DBG_PASS);
  const char *color = dbg_flag_color(NY_DBG_PASS);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%s%s %s=%.6f\n", color, "PROFILE", reset, metric, value);
}

void ny_dbg_ir_full_dump(const void *func, const char *phase) {
  if (!dbg_filter_allows(NY_DBG_IR_FULL, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_IR_FULL))
    return;
  if (ny_dbg_suppressed_by_scope())
    return;
  const nyr_func_t *f = (const nyr_func_t *)func;
  bool full_dump = dbg_ir_full_enabled();
  unsigned long long dump_idx =
      atomic_fetch_add_explicit(&dbg_ir_dump_seen, 1, memory_order_relaxed);
  if (f) {
    uint64_t fingerprint = nyr_debug_semantic_fingerprint(f);
    const char *context = dbg_indent_level > 0 && dbg_indent_level <= DBG_CONTEXT_MAX
                              ? dbg_context_stack[dbg_indent_level - 1]
                              : NULL;
    if (dbg_have_last_ir_full && fingerprint == dbg_last_ir_full_fingerprint &&
        strcmp(context ? context : "", dbg_last_ir_full_context) == 0) {
      if (dbg_json_enabled)
        dbg_json_printf(NY_DBG_IR_FULL, "ir_unchanged", "%s fingerprint=%016llx dump=omitted",
                        phase ? phase : "IR", (unsigned long long)fingerprint);
      else if (dbg_verbose_raw_enabled())
        dbg_ir_unchanged_strikes++;
      else {
        dbg_ir_unchanged_total++;
        if (!dbg_ir_summary_registered) {
          atexit(dbg_ir_unchanged_summary_flush);
          dbg_ir_summary_registered = true;
        }
      }
      return;
    }
    if (!dbg_json_enabled && dbg_ir_unchanged_strikes > 0)
      dbg_flush_ir_unchanged_strikes();
    dbg_last_ir_full_fingerprint = fingerprint;
    snprintf(dbg_last_ir_full_context, sizeof(dbg_last_ir_full_context), "%s",
             context ? context : "");
    dbg_have_last_ir_full = true;
  }
  size_t live = 0, blocks = 0, calls = 0, loads = 0, stores = 0, brs = 0;
  if (f) {
    for (size_t i = 0; i < f->len; ++i) {
      nyr_op_t op = f->data[i].op;
      if (op == NYIR_NOP)
        continue;
      ++live;
      if (op == NYIR_CALL)
        ++calls;
      else if (op == NYIR_LABEL)
        ++blocks;
      else if (op == NYIR_LOAD_I64 || op == NYIR_LOAD_LOCAL || op == NYIR_ADDR_LOCAL ||
               op == NYIR_ADDR_SYMBOL)
        ++loads;
      else if (op == NYIR_STORE_I64 || op == NYIR_STORE_LOCAL || op == NYIR_COPY_STRUCT)
        ++stores;
      else if (op == NYIR_BR || op == NYIR_BR_IF || op == NYIR_RET)
        ++brs;
    }
    if (blocks == 0 && live > 0)
      blocks = 1;
  }
  bool compact =
      f && !full_dump && !dbg_filter_active && (live > 24 || dump_idx >= 64);
  if (compact && phase && strstr(phase, " input"))
    return; /* output/diff already documents the state change */
  char compact_line[256];
  if (compact) {
    snprintf(compact_line, sizeof(compact_line),
             "%s  %zui/%zuv/%zub  %zuld/%zust/%zubr/%zuc  (full: NYTRIX_FULL_NYIR_DUMP=1)",
             phase ? phase : "IR", live,
             (size_t)(f->next_value > 0 ? f->next_value : 0), blocks, loads, stores, brs, calls);
  }
  if (dbg_json_enabled) {
    if (compact) {
      dbg_json_emit(NY_DBG_IR_FULL, phase ? phase : "ir_dump", compact_line);
      return;
    }
    FILE *capture = tmpfile();
    if (capture && f) {
      nyr_dump(capture, f, phase);
      fflush(capture);
      dbg_json_emit_file(NY_DBG_IR_FULL, phase ? phase : "ir_dump", capture);
    }
    if (capture)
      fclose(capture);
    return;
  }
  dbg_print_prefix(NY_DBG_IR_FULL);
  const char *color = dbg_flag_color(NY_DBG_IR_FULL);
  const char *reset = dbg_reset_color();
  if (compact) {
    fprintf(stderr, "%s%.*s%s%s\n", color, (int)strcspn(compact_line, " "), compact_line,
            reset, compact_line + strcspn(compact_line, " "));
    return;
  }
  fprintf(stderr, "%s%s%s  %s\n", color, phase, reset, "");
  /*
   * Delegate to the existing IR dump function
   */
  if (f) {
    nyr_dump(stderr, f, phase);
  }
}

/*
 * Crash forensics ring: the last N heuristic records (the pass-history and
 * decision trace at -vvvv) are retained in static storage so a fatal signal
 * can flush them without allocating or formatting.  The SIGSEGV/SIGABRT/
 * SIGFPE/SIGBUS/SIGILL handler writes only pre-formatted bytes with write(2)
 * and then restores the default disposition so the process still dies with
 * the expected signal code.
 */
#define NY_CRASH_RING_CAP 96
typedef struct {
  char text[176];
  unsigned repeats; /* consecutive duplicates folded into this slot */
} ny_crash_ent_t;
static ny_crash_ent_t g_ny_crash_ring[NY_CRASH_RING_CAP];
static volatile unsigned g_ny_crash_ring_at;

static size_t ny_crash_write_all(int fd, const char *buf, size_t len) {
  size_t off = 0;
  while (off < len) {
    ssize_t w = write(fd, buf + off, len - off);
    if (w <= 0) {
      if (w < 0 && errno == EINTR)
        continue;
      break;
    }
    off += (size_t)w;
  }
  return off;
}

static void ny_crash_write_uint(int fd, unsigned v) {
  char buf[12];
  int n = 0;
  do {
    buf[sizeof(buf) - 1 - n] = (char)('0' + (v % 10u));
    v /= 10u;
    n++;
  } while (v && n < (int)sizeof(buf));
  ny_crash_write_all(fd, buf + sizeof(buf) - 1 - (size_t)n, (size_t)n);
}

static void ny_crash_record(const char *algorithm, const char *detail) {
  if (g_ny_crash_ring_at) {
    ny_crash_ent_t *prev = &g_ny_crash_ring[(g_ny_crash_ring_at - 1) % NY_CRASH_RING_CAP];
    if (strncmp(prev->text, detail, sizeof(prev->text)) == 0) {
      prev->repeats++;
      return;
    }
  }
  ny_crash_ent_t *ent = &g_ny_crash_ring[g_ny_crash_ring_at % NY_CRASH_RING_CAP];
  ent->repeats = 0;
  size_t at = 0;
  size_t cap = sizeof(ent->text) - 1;
  for (const char *p = algorithm; p && *p && at < cap; ++p)
    ent->text[at++] = *p;
  if (at < cap)
    ent->text[at++] = ' ';
  for (const char *p = detail; p && *p && at < cap; ++p)
    ent->text[at++] = *p;
  ent->text[at] = '\0';
  g_ny_crash_ring_at++;
}

/*
 * Called from main's fatal-signal handler before its own report: writes the
 * recorded pass history to $NYTRIX_CRASH_DIR (or TMPDIR, or /tmp) using only
 * async-signal-safe primitives, then returns so the caller's report and exit
 * code stay unchanged.
 */
void ny_dbg_crash_flush(int sig, const void *fault_addr) {
  char path[256];
  const char *dir = getenv("NYTRIX_CRASH_DIR");
  if (!dir || !dir[0])
    dir = getenv("TMPDIR");
  if (!dir || !dir[0])
    dir = "/tmp";
  snprintf(path, sizeof(path), "%s/nytrix-crash-%ld.log", dir, (long)getpid());
  int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0)
    return;
  char header[192];
  int n = snprintf(header, sizeof(header),
                   "Nytrix crash log\nsignal=%d address=%p pid=%ld\n"
                   "last compiler decision records (most recent last):\n",
                   sig, fault_addr, (long)getpid());
  if (n > 0)
    ny_crash_write_all(fd, header, (size_t)n);
  unsigned total = g_ny_crash_ring_at;
  unsigned start = total > NY_CRASH_RING_CAP ? total - NY_CRASH_RING_CAP : 0;
  for (unsigned i = start; i < total; ++i) {
    const ny_crash_ent_t *ent = &g_ny_crash_ring[i % NY_CRASH_RING_CAP];
    if (!ent->text[0])
      continue;
    ny_crash_write_all(fd, ent->text, strlen(ent->text));
    if (ent->repeats) {
      static const char suffix[] = " (x";
      ny_crash_write_all(fd, suffix, sizeof(suffix) - 1);
      ny_crash_write_uint(fd, ent->repeats + 1);
      ny_crash_write_all(fd, ")", 1);
    }
    ny_crash_write_all(fd, "\n", 1);
  }
  close(fd);
}

static void dbg_heuristic_noop_accumulate(dbg_heuristic_seen_t *seen, const char *detail) {
  if (!seen || !detail || strcmp(seen->key, "NYIR_PASS|noops") != 0)
    return;
  long long passes = 0;
  double ms = 0;
  int got = sscanf(detail, "no-op×%lld (%lfms", &passes, &ms);
  if (got >= 1)
    seen->sum_count += passes;
  if (got >= 2)
    seen->sum_ms += ms;
}

static unsigned dbg_heuristic_algo_cap(const char *name) {
  if (!name)
    return 8;
  if (strcmp(name, "NYIR_PASS") == 0)
    return 48;
  if (strcmp(name, "RESOLVE") == 0 || strncmp(name, "native-", 7) == 0 ||
      strcmp(name, "NATIVE_ABI") == 0)
    return 24;
  return 8;
}

static void dbg_noop_summary_flush(void) {
  if (dbg_noop_events == 0)
    return;
  dbg_print_prefix(NY_DBG_HEURISTIC);
  const char *color = dbg_flag_color(NY_DBG_HEURISTIC);
  const char *reset = dbg_reset_color();
  fprintf(stderr, "%s%-12s%s no-op summaries ×%llu (passes=%llu, %.2fms)\n", color,
          "NYIR_PASS", reset, dbg_noop_events, dbg_noop_passes, dbg_noop_ms);
  dbg_noop_events = 0;
  dbg_noop_passes = 0;
  dbg_noop_ms = 0.0;
}

static void dbg_noop_record(const char *detail) {
  long long passes = 0;
  double ms = 0;
  int got = sscanf(detail, "no-op×%lld (%lfms", &passes, &ms);
  dbg_batch_lock_acquire();
  dbg_noop_events++;
  if (got >= 1)
    dbg_noop_passes += (unsigned long long)passes;
  if (got >= 2)
    dbg_noop_ms += ms;
  if (!dbg_noop_registered) {
    atexit(dbg_noop_summary_flush);
    dbg_noop_registered = true;
  }
  dbg_batch_lock_release();
}

void ny_dbg_heuristic_event(const char *algorithm, const char *fmt, ...) {
  if (!dbg_filter_allows(NY_DBG_HEURISTIC, NULL, NULL))
    return;
  if (!(ny_dbg_enabled & NY_DBG_HEURISTIC) && !dbg_json_enabled)
    return;
  char detail[2048];
  va_list ap;
  va_start(ap, fmt);
  if (fmt)
    vsnprintf(detail, sizeof(detail), fmt, ap);
  else
    detail[0] = '\0';
  va_end(ap);
  if (ny_dbg_suppressed_by_scope())
    return;
  /*
   * -vvvv is the decision-trace tier: retain function-scoped records here
   * so heuristics can be audited at the same point as their pass output.
   * Deduplication and the normal debug filters keep repeated records
   * manageable without hiding module-qualified compiler decisions.
   */
  const char *name = algorithm && *algorithm ? algorithm : "compiler";
  const char *ctx = (dbg_indent_level > 0 && dbg_indent_level <= DBG_CONTEXT_MAX &&
                     dbg_context_stack[dbg_indent_level - 1])
                        ? dbg_context_stack[dbg_indent_level - 1]
                        : "";
  ny_crash_record(name, detail);

  if (dbg_json_enabled || dbg_heuristic_full_enabled()) {
    if (dbg_json_enabled) {
      dbg_json_emit(NY_DBG_HEURISTIC, name, detail);
      return;
    }
    dbg_print_prefix(NY_DBG_HEURISTIC);
    const char *color = dbg_flag_color(NY_DBG_HEURISTIC);
    const char *reset = dbg_reset_color();
    fprintf(stderr, "%s%-12s%s ", color, name, reset);
    if (*ctx)
      fprintf(stderr, "{%s} ", ctx);
    fputs(detail, stderr);
    fputc('\n', stderr);
    return;
  }

  if (strcmp(name, "NYIR_PASS") == 0 && strncmp(detail, "no-op×", 6) == 0) {
    dbg_noop_record(detail);
    return;
  }

  char key[192];
  char token[DBG_HEURISTIC_TOKEN_MAX];
  long long num = 0;
  bool has_num = false;
  dbg_heuristic_key(name, ctx, detail, key, sizeof(key), token, sizeof(token),
                    &num, &has_num);
  dbg_batch_lock_acquire();
  for (size_t attempt = 0; attempt < 2; ++attempt) {
    for (size_t i = 0; i < dbg_heuristic_seen_count; ++i) {
      dbg_heuristic_seen_t *seen = &dbg_heuristic_seen[i];
      if (strcmp(key, seen->key) != 0)
        continue;
      ++seen->repeats;
      if (has_num) {
        if (!seen->has_num || num < seen->first_num)
          seen->first_num = num;
        seen->last_num = num;
        seen->has_num = true;
      }
      dbg_heuristic_noop_accumulate(seen, detail);
      if (token[0] && seen->token_count < DBG_HEURISTIC_SAMPLE_CAP) {
        bool duplicate = false;
        for (unsigned s = 0; s < seen->token_count; ++s)
          if (strcmp(seen->tokens[s], token) == 0) {
            duplicate = true;
            break;
          }
        if (!duplicate)
          snprintf(seen->tokens[seen->token_count++], DBG_HEURISTIC_TOKEN_MAX, "%s", token);
      }
      dbg_batch_lock_release();
      return;
    }
    if (attempt > 0 || !strstr(key, "|gen|"))
      break;
    size_t used = 0;
    char prefix[64];
    snprintf(prefix, sizeof(prefix), "%s|gen|", name);
    size_t plen = strlen(prefix);
    for (size_t i = 0; i < dbg_heuristic_seen_count; ++i)
      if (strncmp(dbg_heuristic_seen[i].key, prefix, plen) == 0)
        ++used;
    if (used < dbg_heuristic_algo_cap(name))
      break;
    snprintf(key, sizeof(key), "%s|overflow", name);
    if (key[0] && token[0]) {
      /*
       * Keep the context sample for the overflow rollup.
       */
    }
  }
  if (dbg_heuristic_seen_count == DBG_HEURISTIC_DEDUP_CAP)
    dbg_flush_heuristic_repeat_locked();
  dbg_heuristic_seen_t *seen = &dbg_heuristic_seen[dbg_heuristic_seen_count++];
  memset(seen, 0, sizeof(*seen));
  snprintf(seen->algorithm, sizeof(seen->algorithm), "%s", name);
  snprintf(seen->context, sizeof(seen->context), "%s", ctx);
  snprintf(seen->key, sizeof(seen->key), "%s", key);
  snprintf(seen->detail, sizeof(seen->detail), "%s", detail);
  dbg_heuristic_noop_accumulate(seen, detail);
  if (token[0])
    snprintf(seen->tokens[seen->token_count++], DBG_HEURISTIC_TOKEN_MAX, "%s", token);
  if (has_num) {
    seen->has_num = true;
    seen->first_num = num;
    seen->last_num = num;
  }
  if (!dbg_heuristic_flush_registered) {
    atexit(dbg_flush_heuristic_repeat);
    dbg_heuristic_flush_registered = true;
  }
  dbg_batch_lock_release();
}
