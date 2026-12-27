/*
 * Parser core: top-level driver, token dispatch, error recovery,
 * and the main parse loop that orchestrates statement/expression lowering.
 */
#include "base/common.h"
#include "base/util.h"
#include "internal.h"
#include <ctype.h>
#include <stdarg.h>
#include <stdint.h>

typedef struct {
  char *key;
  int count;
} parse_diag_entry_t;

static parse_diag_entry_t *g_parse_diag_tbl = NULL;
static size_t g_parse_diag_cap = 0;
static size_t g_parse_diag_len = 0;

static uint64_t parse_diag_hash(const char *s) { return ny_hash64_cstr(s); }

static char *g_parse_cached_file = NULL;
static char *g_parse_cached_src = NULL;

__attribute__((unused)) static const char *
parse_load_source(const char *filename) {
  if (!filename || filename[0] == '<')
    return NULL;
  if (g_parse_cached_file && strcmp(g_parse_cached_file, filename) == 0)
    return g_parse_cached_src;
  free(g_parse_cached_file);
  free(g_parse_cached_src);
  g_parse_cached_file = ny_strdup(filename);
  g_parse_cached_src = ny_read_file(filename);
  return g_parse_cached_src;
}

static void parse_print_snippet(parser_t *p, const char *filename, int line,
                                int real_line, int col, size_t len) {
  if (!p || col <= 0)
    return;
  const char *src = NULL;
  int snippet_line = 0;
  if (filename && filename[0] != '<') {
    src = parse_load_source(filename);
    snippet_line = line;
  } else if (p->lex.split_pos > 0 && p->lex.split_filename && filename &&
             strcmp(filename, p->lex.split_filename) == 0) {
    src = p->src + p->lex.split_pos;
    snippet_line = line;
  } else if (p->src && real_line > 0) {
    src = p->src;
    snippet_line = real_line;
  }
  if (!src || snippet_line <= 0)
    return;
  ny_print_snippet(src, snippet_line, col, len, NY_CLR_RED);
}

static bool parse_diag_grow(void) {
  size_t old_cap = g_parse_diag_cap;
  parse_diag_entry_t *old_tbl = g_parse_diag_tbl;
  g_parse_diag_cap = g_parse_diag_cap ? g_parse_diag_cap * 2 : 1024;
  g_parse_diag_tbl = calloc(g_parse_diag_cap, sizeof(parse_diag_entry_t));
  if (!g_parse_diag_tbl)
    return false;
  size_t mask = g_parse_diag_cap - 1;
  for (size_t i = 0; i < old_cap; ++i) {
    if (!old_tbl[i].key)
      continue;
    uint64_t h = parse_diag_hash(old_tbl[i].key);
    size_t idx = (size_t)h & mask;
    while (g_parse_diag_tbl[idx].key)
      idx = (idx + 1) & mask;
    g_parse_diag_tbl[idx] = old_tbl[i];
  }
  free(old_tbl);
  return true;
}

static bool parser_diag_should_emit(const char *filename, int line, int col,
                                    const char *msg, const char *got) {
  char key[1024];
  snprintf(key, sizeof(key), "%s|%d|%d|%s|%s", filename ? filename : "<input>",
           line, col, msg ? msg : "", got ? got : "");
  if (g_parse_diag_cap == 0 ||
      (g_parse_diag_len + 1) * 3 >= g_parse_diag_cap * 2) {
    if (!parse_diag_grow())
      return true;
  }
  size_t mask = g_parse_diag_cap - 1;
  size_t idx = (size_t)parse_diag_hash(key) & mask;
  while (g_parse_diag_tbl[idx].key) {
    if (strcmp(g_parse_diag_tbl[idx].key, key) == 0) {
      g_parse_diag_tbl[idx].count++;
      return g_parse_diag_tbl[idx].count <= 3;
    }
    idx = (idx + 1) & mask;
  }
  g_parse_diag_tbl[idx].key = ny_strdup(key);
  g_parse_diag_tbl[idx].count = 1;
  g_parse_diag_len++;
  return true;
}

static bool parser_intern_grow(parser_t *p) {
  static _Atomic int no_cap_fast = -1;
  bool cap_fast = !ny_env_flag_cached(&no_cap_fast,
                                      "NYTRIX_NO_PARSER_INTERN_CAP_FAST", false);
  size_t new_cap = p->intern_cap ? p->intern_cap * 2 : (cap_fast ? 4096 : 1024);
  parser_intern_entry *new_tbl = (parser_intern_entry *)arena_alloc(
      p->arena, new_cap * sizeof(parser_intern_entry));
  if (!new_tbl)
    return false;
  if (!cap_fast)
    memset(new_tbl, 0, new_cap * sizeof(parser_intern_entry));
  for (size_t i = 0; i < p->intern_cap; ++i) {
    parser_intern_entry *e = &p->intern_table[i];
    if (!e->str)
      continue;
    size_t mask = new_cap - 1;
    size_t idx = (size_t)e->hash & mask;
    while (new_tbl[idx].str)
      idx = (idx + 1) & mask;
    new_tbl[idx] = *e;
  }
  p->intern_table = new_tbl;
  p->intern_cap = new_cap;
  return true;
}

const char *parser_intern_hash(parser_t *p, const char *s, size_t len,
                               uint64_t hash) {
  if (!p || !s)
    return s;
  if (!p->intern_cap && !parser_intern_grow(p))
    return arena_strndup(p->arena, s, len);
  if ((p->intern_len + 1) * 3 >= p->intern_cap * 2) {
    if (!parser_intern_grow(p))
      return arena_strndup(p->arena, s, len);
  }
  if (!hash)
    hash = ny_hash64(s, len);
  size_t mask = p->intern_cap - 1;
  size_t idx = (size_t)hash & mask;
  while (p->intern_table[idx].str) {
    parser_intern_entry *e = &p->intern_table[idx];
    if (e->hash == hash && e->len == (uint32_t)len &&
        memcmp(e->str, s, len) == 0) {
      return e->str;
    }
    idx = (idx + 1) & mask;
  }
  const char *dup = arena_strndup(p->arena, s, len);
  p->intern_table[idx] =
      (parser_intern_entry){.hash = hash, .len = (uint32_t)len, .str = dup};
  p->intern_len++;
  return dup;
}

const char *parser_token_name(token_kind k) {
  switch (k) {
  case NY_T_EOF:
    return "EOF";
  case NY_T_IDENT:
    return "identifier";
  case NY_T_NUMBER:
    return "number";
  case NY_T_STRING:
    return "string";
  case NY_T_FSTRING:
    return "f-string";
  case NY_T_FN:
    return "fn";
  case NY_T_RETURN:
    return "return";
  case NY_T_IF:
    return "if";
  case NY_T_ELSE:
    return "else";
  case NY_T_WHILE:
    return "while";
  case NY_T_FOR:
    return "for";
  case NY_T_IN:
    return "in";
  case NY_T_TRUE:
    return "true";
  case NY_T_FALSE:
    return "false";
  case NY_T_TRY:
    return "try";
  case NY_T_CATCH:
    return "catch";
  case NY_T_USE:
    return "use";
  case NY_T_STRUCT:
    return "struct";
  case NY_T_GOTO:
    return "goto";
  case NY_T_LAMBDA:
    return "lambda";
  case NY_T_DEFER:
    return "defer";
  case NY_T_DEF:
    return "def";
  case NY_T_MUT:
    return "mut";
  case NY_T_NIL:
    return "nil";
  case NY_T_DEL:
    return "del";
  case NY_T_BREAK:
    return "break";
  case NY_T_CONTINUE:
    return "continue";
  case NY_T_ELIF:
    return "elif";
  case NY_T_ASM:
    return "asm";
  case NY_T_AS:
    return "as";
  case NY_T_MATCH:
    return "match";
  case NY_T_EMBED:
    return "embed";
  case NY_T_SIZEOF:
    return "sizeof";
  case NY_T_EXTERN:
    return "extern";
  case NY_T_MODULE:
    return "module";
  case NY_T_COMPTIME:
    return "comptime";
  case NY_T_ENUM:
    return "enum";
  case NY_T_PLUS:
    return "+";
  case NY_T_MINUS:
    return "-";
  case NY_T_STAR:
    return "*";
  case NY_T_SLASH:
    return "/";
  case NY_T_PERCENT:
    return "%";
  case NY_T_EQ:
    return "==";
  case NY_T_NEQ:
    return "!=";
  case NY_T_LT:
    return "<";
  case NY_T_GT:
    return ">";
  case NY_T_LE:
    return "<=";
  case NY_T_GE:
    return ">=";
  case NY_T_AND:
    return "&&";
  case NY_T_OR:
    return "||";
  case NY_T_NOT:
    return "!";
  case NY_T_ASSIGN:
    return "=";
  case NY_T_PLUS_EQ:
    return "+=";
  case NY_T_MINUS_EQ:
    return "-=";
  case NY_T_STAR_EQ:
    return "*=";
  case NY_T_SLASH_EQ:
    return "/=";
  case NY_T_PERCENT_EQ:
    return "%=";
  case NY_T_POW_EQ:
    return "**=";
  case NY_T_BITXOR_EQ:
    return "^=";
  case NY_T_LSHIFT_EQ:
    return "<<=";
  case NY_T_RSHIFT_EQ:
    return ">>=";
  case NY_T_ARROW:
    return "->";
  case NY_T_BITOR:
    return "|";
  case NY_T_BITAND:
    return "&";
  case NY_T_POW:
    return "**";
  case NY_T_BITXOR:
    return "^";
  case NY_T_LSHIFT:
    return "<<";
  case NY_T_RSHIFT:
    return ">>";
  case NY_T_BITNOT:
    return "~";
  case NY_T_LPAREN:
    return "(";
  case NY_T_RPAREN:
    return ")";
  case NY_T_LBRACE:
    return "{";
  case NY_T_RBRACE:
    return "}";
  case NY_T_LBRACK:
    return "[";
  case NY_T_RBRACK:
    return "]";
  case NY_T_COMMA:
    return ",";
  case NY_T_DOT:
    return ".";
  case NY_T_RANGE:
    return "..";
  case NY_T_COLON:
    return ":";
  case NY_T_QUESTION:
    return "?";
  case NY_T_AT:
    return "@";
  case NY_T_HASH:
    return "#";
  case NY_T_ELLIPSIS:
    return "...";
  case NY_T_PLUS_PLUS:
    return "++";
  case NY_T_MINUS_MINUS:
    return "--";
  case NY_T_PIPE:
    return "|>";
  case NY_T_QUESTION_QUESTION:
    return "??";
  case NY_T_QUESTION_DOT:
    return "?.";
  case NY_T_QUOTE:
    return "quote";
  case NY_T_DOLLAR:
    return "$";
  case NY_T_DOLLAR_LBRACE:
    return "${";
  case NY_T_ERROR:
    return "error";
  default:
    return "unknown";
  }
}

static void print_error_line(parser_t *p, const char *filename, int line,
                             int real_line, int col, int span_len,
                             const char *msg, const char *got,
                             const char *hint) {
  /*
   * Diagnostic de-duplication controls output only.  A parser must retain its
   * failure state even when the same diagnostic was already emitted.
   */
  p->had_error = true;
  const char *out_file =
      filename ? filename : (p->filename ? p->filename : "<input>");
  if (!parser_diag_should_emit(out_file, line, col, msg, got))
    return;
  p->error_count++;
  p->last_error_line = line;
  p->last_error_col = col;
  p->last_error_end_col = col + (span_len > 0 ? span_len : 1);
  p->last_error_msg = msg ? arena_strndup(p->arena, msg, strlen(msg)) : "";
  p->last_error_hint =
      hint && *hint ? arena_strndup(p->arena, hint, strlen(hint)) : NULL;
  if (!p->quiet) {
    fprintf(stderr, "%s:%d:%d: %s[parse]%s %serror:%s %s (got %s)\n", out_file,
            line, col, clr(NY_CLR_BRIGHT_CYAN), clr(NY_CLR_RESET),
            clr(NY_CLR_BRIGHT_RED), clr(NY_CLR_RESET), msg, got);
    if (hint) {
      fprintf(stderr, "       %shint:%s %s\n", clr(NY_CLR_BRIGHT_YELLOW),
              clr(NY_CLR_RESET), hint);
    }
    parse_print_snippet(p, filename, line, real_line, col,
                        span_len > 0 ? span_len : 1);
  }
  if (p->error_limit > 0 && p->error_count >= p->error_limit) {
    if (!p->quiet)
      fprintf(stderr,
              "[parse] %d error(s) reported; further errors suppressed "
              "(set --max-errors=N to see more)\n",
              p->error_count);
    if (p->exit_on_limit)
      exit(1);
    p->cur.kind = NY_T_EOF;
    p->error_limit = 0;
  }
}

static const char *token_desc(token_t tok, char *buf, size_t cap) {
  const char *kind = parser_token_name(tok.kind);
  if (tok.kind == NY_T_IDENT || tok.kind == NY_T_NUMBER ||
      tok.kind == NY_T_STRING) {
    if (!tok.lexeme) {
      snprintf(buf, cap, "%s '<null>'", kind);
      return buf;
    }
    size_t n = tok.len < 24 ? tok.len : 24;
    if (n > tok.len)
      n = tok.len;
    snprintf(buf, cap, "%s '%.*s'%s", kind, (int)n, tok.lexeme,
             tok.len > n ? "..." : "");
    return buf;
  }
  return kind;
}

void parser_error(parser_t *p, token_t tok, const char *msg, const char *hint) {
  if (!hint && tok.kind == NY_T_EOF)
    hint = "check for missing ';' or unmatched brace";
  char buf[64];
  const char *got = token_desc(tok, buf, sizeof(buf));
  print_error_line(p, tok.filename, tok.line, tok.real_line, tok.col,
                   (int)tok.len, msg, got, hint);
}

void parser_expect_slow(parser_t *p, token_kind kind, const char *msg,
                        const char *hint) {
  if (p->cur.kind == kind) {
    parser_advance(p);
    return;
  }
  if (!msg) {
    char def_msg[128];
    snprintf(def_msg, sizeof(def_msg), "expected %s", parser_token_name(kind));
    if (!hint) {

      hint = "check syntax";
    }
    char buf[64];
    const char *got_desc = token_desc(p->cur, buf, sizeof(buf));
    print_error_line(p, p->cur.filename, p->cur.line, p->cur.real_line,
                     p->cur.col, (int)p->cur.len, def_msg, got_desc, hint);
  } else {
    parser_error(p, p->cur, msg, hint);
  }
  if (p->cur.kind != NY_T_EOF)
    parser_advance(p);
}

token_t parser_peek(parser_t *p) {
  lexer_t lx = p->lex;
  return lexer_next(&lx);
}

char *parser_unescape_string(arena_t *arena, const char *cur, size_t len,
                             size_t *out_len) {
  if (len == SIZE_MAX)
    return NULL;
  const char *end = cur + len;
  char *out = arena_alloc_uninit(arena, len + 1);
  size_t oi = 0;
  while (cur < end) {
    if (*cur == '\\' && cur + 1 < end) {
      cur++;
      switch (*cur) {
      case 'n':
        out[oi++] = '\n';
        break;
      case 't':
        out[oi++] = '\t';
        break;
      case 'r':
        out[oi++] = '\r';
        break;
      case 'v':
        out[oi++] = '\v';
        break;
      case 'f':
        out[oi++] = '\f';
        break;
      case 'a':
        out[oi++] = '\a';
        break;
      case 'b':
        out[oi++] = '\b';
        break;
      case 'e':
        out[oi++] = '\x1b';
        break;
      case '"':
        out[oi++] = '"';
        break;
      case '\'':
        out[oi++] = '\'';
        break;
      case '\\':
        out[oi++] = '\\';
        break;
      case 'x': {
        if (cur + 2 < end) {
          char hex[3] = {cur[1], cur[2], 0};
          out[oi++] = (char)strtol(hex, NULL, 16);
          cur += 2;
        }
        break;
      }
      case 'u':
      case 'U': {
        /*
         * \uXXXX, \UXXXXXXXX and \u{X..XXXXXX} encode one code point as
         * UTF-8 (never longer than the escape itself). A malformed or
         * out-of-range escape keeps its letter, as before.
         */
        const char *p = cur + 1;
        bool braced = *cur == 'u' && p < end && *p == '{';
        size_t want = braced ? 6 : (*cur == 'u' ? 4 : 8);
        if (braced)
          p++;
        uint32_t cp = 0;
        size_t digits = 0;
        while (p < end && digits < want && isxdigit((unsigned char)*p)) {
          char d = *p++;
          cp = cp * 16u + (uint32_t)(d <= '9' ? d - '0' : (d | 32) - 'a' + 10);
          digits++;
        }
        bool ok = braced ? (digits > 0 && p < end && *p == '}')
                         : digits == want;
        if (!ok || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
          out[oi++] = *cur;
          break;
        }
        if (cp < 0x80) {
          out[oi++] = (char)cp;
        } else if (cp < 0x800) {
          out[oi++] = (char)(0xC0 | (cp >> 6));
          out[oi++] = (char)(0x80 | (cp & 0x3F));
        } else if (cp < 0x10000) {
          out[oi++] = (char)(0xE0 | (cp >> 12));
          out[oi++] = (char)(0x80 | ((cp >> 6) & 0x3F));
          out[oi++] = (char)(0x80 | (cp & 0x3F));
        } else {
          out[oi++] = (char)(0xF0 | (cp >> 18));
          out[oi++] = (char)(0x80 | ((cp >> 12) & 0x3F));
          out[oi++] = (char)(0x80 | ((cp >> 6) & 0x3F));
          out[oi++] = (char)(0x80 | (cp & 0x3F));
        }
        cur = braced ? p : p - 1;
        break;
      }
      case '0':
      case '1':
      case '2':
      case '3':
      case '4':
      case '5':
      case '6':
      case '7': {
        char oct_s[4] = {0};
        int oct_len = 0;
        while (oct_len < 3 && cur < end && *cur >= '0' && *cur <= '7') {
          oct_s[oct_len++] = *cur++;
        }
        int oct = (int)strtol(oct_s, NULL, 8);
        if (oct > 255) {
        }
        out[oi++] = (char)oct;
        cur--;
        break;
      }
      default:
        out[oi++] = *cur;
        break;
      }
      cur++;
      continue;
    }
    out[oi++] = *cur++;
  }
  out[oi] = '\0';
  if (out_len)
    *out_len = oi;
  return out;
}

const char *parser_decode_string(parser_t *p, token_t tok, size_t *out_len) {
  const char *lex = tok.lexeme;
  size_t len = tok.len;
  bool triple = len >= 6 && lex[0] == lex[1] && lex[1] == lex[2];
  size_t head = triple ? 3 : 1;
  size_t tail = triple ? 3 : 1;
  if (len < head + tail) {
    if (out_len)
      *out_len = 0;
    return "";
  }
  const char *cur = lex + head;
  size_t inner_len = len - head - tail;
  return parser_unescape_string(p->arena, cur, inner_len, out_len);
}

static void parser_init_with_arena_opts(parser_t *p, const char *src,
                                        const char *filename,
                                        arena_t *arena_ptr, bool quiet) {
  memset(p, 0, sizeof(parser_t));
  p->src = src;
  p->filename = filename ? filename : "<input>";
  lexer_init(&p->lex, src, p->filename);
  p->current_module_id = p->lex.module_id;
  p->current_module_features = p->lex.module_features;
  p->lex.quiet = quiet;
  p->arena = arena_ptr;
  p->had_error = false;
  p->error_count = 0;
  p->lex_error_count_seen = 0;
  p->error_limit = 10;
  p->quiet = quiet;
  p->exit_on_limit = true;
  p->intern_fast = !parser_intern_fast_disabled();
  p->error_ctx = NULL;
  p->last_error_line = 0;
  p->last_error_col = 0;
  p->last_error_end_col = 0;
  p->last_error_msg = NULL;
  p->last_error_hint = NULL;
  p->block_depth = 0;
  p->loop_depth = 0;
  p->current_syntax_ctx = 0;
  p->next_syntax_ctx = 1;
  p->gensym_counter = 0;
  p->syntax_ctx_depth = 0;
  parser_advance(p);
}

const char *ny_parser_gensym(parser_t *p, const char *prefix) {
  if (!p)
    return NULL;
  const char *stem = (prefix && *prefix) ? prefix : "g";
  uint32_t *counter = &p->gensym_counter;
  const char *module = p->current_module;
  char *namespace = NULL;
  if (module && *module) {
    parser_gensym_scope *scope_ref = p->gensym_scopes;
    while (scope_ref && strcmp(scope_ref->module, module) != 0)
      scope_ref = scope_ref->next;
    if (!scope_ref) {
      scope_ref = arena_alloc(p->arena, sizeof(*scope_ref));
      scope_ref->module = parser_intern(p, module, strlen(module));
      scope_ref->counter = 0;
      scope_ref->next = p->gensym_scopes;
      p->gensym_scopes = scope_ref;
    }
    counter = &scope_ref->counter;
    /*
     * Encode the entire module name reversibly. A hash would permit two
     * library namespaces to produce the same generated identifier.
     */
    size_t module_len = strlen(module);
    namespace = arena_alloc(p->arena, module_len * 2 + 2);
    namespace[0] = 'm';
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < module_len; ++i) {
      unsigned char byte = (unsigned char)module[i];
      namespace[i * 2 + 1] = hex[byte >> 4];
      namespace[i * 2 + 2] = hex[byte & 15];
    }
    namespace[module_len * 2 + 1] = '\0';
  }
  if (*counter == UINT32_MAX) {
    parser_error(p, p->cur, "generated name limit exceeded", NULL);
    return parser_intern(p, "__ny_gensym_exhausted", 21);
  }
  unsigned number = ++*counter;
  const char *format = namespace ? "__ny_gensym_%s_%u_%s" : "__ny_gensym_%u_%s";
  int length = namespace ? snprintf(NULL, 0, format, namespace, number, stem)
                         : snprintf(NULL, 0, format, number, stem);
  if (length < 0) {
    parser_error(p, p->cur, "cannot construct generated name", NULL);
    return parser_intern(p, "__ny_gensym_error", 17);
  }
  char *buf = arena_alloc(p->arena, (size_t)length + 1);
  if (namespace)
    snprintf(buf, (size_t)length + 1, format, namespace, number, stem);
  else
    snprintf(buf, (size_t)length + 1, format, number, stem);
  return parser_intern(p, buf, (size_t)length);
}

void parser_init_with_arena(parser_t *p, const char *src, const char *filename,
                            arena_t *arena_ptr) {
  parser_init_with_arena_opts(p, src, filename, arena_ptr, false);
}

void parser_init_with_arena_quiet(parser_t *p, const char *src,
                                  const char *filename, arena_t *arena_ptr) {
  parser_init_with_arena_opts(p, src, filename, arena_ptr, true);
}

static arena_t *parser_new_owned_arena(void) {
  arena_t *arena = (arena_t *)malloc(sizeof(*arena));
  if (!arena) {
    fprintf(stderr, "oom\n");
    exit(1);
  }
  memset(arena, 0, sizeof(*arena));
  return arena;
}

void parser_init(parser_t *p, const char *src, const char *filename) {
  parser_init_with_arena(p, src, filename, parser_new_owned_arena());
}

void parser_add_module_features(parser_t *p, uint32_t features) {
  if (!p)
    return;
  lexer_add_module_features(&p->lex, features);
  p->current_module_id = p->lex.module_id;
  p->current_module_features = p->lex.module_features;
  /*
   * parser_init has already fetched the first token; keep its provenance in
   * sync with tokens fetched after this explicit parser setup.
   */
  p->cur.module_id = p->lex.module_id;
  p->cur.module_features = p->lex.module_features;
}

parser_module_origin_scope_t
parser_enter_module_origin(parser_t *p, const char *name, token_t *module_tok) {
  parser_module_origin_scope_t previous = {0};
  if (!p || !name || !*name)
    return previous;
  previous.module = p->current_module;
  previous.module_id = p->current_module_id;
  previous.module_features = p->current_module_features;
  /*
   * A bundled parse starts with a synthetic stdlib identity, then switches
   * back to the user's filename at split_pos. The parser may still be
   * leaving the last std module when the first user module token is already
   * buffered, so use that token's source file as the authority.
   */
  ny_module_id_t source_module_id =
      module_tok ? ny_std_find_module_id_by_path(module_tok->filename)
                 : NY_MODULE_ID_UNKNOWN;
  int registered_module_index = ny_std_find_module_by_name(name);
  ny_module_id_t registered_module_id =
      registered_module_index >= 0
          ? ny_std_module_id((size_t)registered_module_index)
          : NY_MODULE_ID_UNKNOWN;
  bool synthetic_std_source =
      module_tok && module_tok->filename &&
      strcmp(module_tok->filename, "<stdlib>") == 0 &&
      (module_tok->module_features & NY_MODULE_FEATURE_STDLIB) != 0;
  bool is_std =
      source_module_id != NY_MODULE_ID_UNKNOWN || synthetic_std_source;
  p->current_module = (char *)name;
  p->current_module_features =
      is_std ? NY_MODULE_FEATURE_STDLIB : NY_MODULE_FEATURE_USER;
  p->current_module_id =
      is_std ? (source_module_id != NY_MODULE_ID_UNKNOWN ? source_module_id
                : module_tok && module_tok->module_id != NY_MODULE_ID_UNKNOWN
                    ? module_tok->module_id
                    : registered_module_id)
             : ny_user_module_id(name);
  if (module_tok) {
    module_tok->module_id = p->current_module_id;
    module_tok->module_features = p->current_module_features;
  }
  p->cur.module_id = p->current_module_id;
  p->cur.module_features = p->current_module_features;
  return previous;
}

void parser_leave_module_origin(parser_t *p,
                                parser_module_origin_scope_t scope_ref) {
  if (!p)
    return;
  p->current_module = scope_ref.module;
  p->current_module_id = scope_ref.module_id;
  p->current_module_features = scope_ref.module_features;
  if (scope_ref.module) {
    p->cur.module_id = scope_ref.module_id;
    p->cur.module_features = scope_ref.module_features;
  } else {
    /*
     * A parser can cross the bundled-stdlib/user split while unwinding the
     * final std module.  Restore the lexer identity now active at the buffered
     * token instead of the stale identity from parser initialization.
     */
    p->current_module_id = p->lex.module_id;
    p->current_module_features = p->lex.module_features;
    p->cur.module_id = p->lex.module_id;
    p->cur.module_features = p->lex.module_features;
  }
}

void parser_init_quiet(parser_t *p, const char *src, const char *filename) {
  parser_init_with_arena_opts(p, src, filename, parser_new_owned_arena(), true);
}

void parser_global_cleanup(void) {
  if (g_parse_diag_tbl) {
    for (size_t i = 0; i < g_parse_diag_cap; ++i) {
      free(g_parse_diag_tbl[i].key);
      g_parse_diag_tbl[i].key = NULL;
      g_parse_diag_tbl[i].count = 0;
    }
    free(g_parse_diag_tbl);
    g_parse_diag_tbl = NULL;
  }
  g_parse_diag_cap = 0;
  g_parse_diag_len = 0;

  free(g_parse_cached_file);
  g_parse_cached_file = NULL;
  free(g_parse_cached_src);
  g_parse_cached_src = NULL;
}
