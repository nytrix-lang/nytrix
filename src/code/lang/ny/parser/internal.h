/* Private lexer and parser state shared across language parsing modules. */
#ifndef NY_PARSER_INTERNAL_H
#define NY_PARSER_INTERNAL_H

#include "base/common.h"
#include "base/loader.h"
#include "code/lang/ny/parser/parser.h"
#include "code/lang/ny/parser/proof.h"
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static inline void parser_advance(parser_t *p) {
  p->prev = p->cur;
  p->cur = lexer_next(&p->lex);
  /* A declared module scope overrides source-file identity. Outside such a
   * scope, leave lexer provenance intact so split bundled/user sources can
   * switch identities at their file boundary. */
  if (p->current_module) {
    p->cur.module_id = p->current_module_id;
    p->cur.module_features = p->current_module_features;
  }
  if (p->lex.error_count > p->lex_error_count_seen) {
    int delta = p->lex.error_count - p->lex_error_count_seen;
    p->lex_error_count_seen = p->lex.error_count;
    p->had_error = true;
    p->error_count += delta;
    if (p->error_limit > 0 && p->error_count >= p->error_limit)
      p->cur.kind = NY_T_EOF;
  }
  p->skipped_newline = p->lex.skipped_newline;
}

static inline bool parser_match(parser_t *p, token_kind kind) {
  if (p->cur.kind == kind) {
    parser_advance(p);
    return true;
  }
  return false;
}

/* Assignment spelling is accepted in both the expression and statement
 * parsers. Keep this mapping here so dereference assignment cannot drift
 * between those two entry points. */
static inline bool parser_token_is_assign_op(token_t tok) {
  if (tok.kind == NY_T_ASSIGN || tok.kind == NY_T_PLUS_EQ ||
      tok.kind == NY_T_MINUS_EQ || tok.kind == NY_T_STAR_EQ ||
      tok.kind == NY_T_SLASH_EQ || tok.kind == NY_T_PERCENT_EQ ||
      tok.kind == NY_T_POW_EQ || tok.kind == NY_T_BITXOR_EQ ||
      tok.kind == NY_T_LSHIFT_EQ || tok.kind == NY_T_RSHIFT_EQ)
    return true;
  return (tok.len == 2 && tok.lexeme &&
          ((tok.lexeme[0] == '+' && tok.lexeme[1] == '=') ||
           (tok.lexeme[0] == '-' && tok.lexeme[1] == '=') ||
           (tok.lexeme[0] == '*' && tok.lexeme[1] == '=') ||
           (tok.lexeme[0] == '/' && tok.lexeme[1] == '=') ||
           (tok.lexeme[0] == '%' && tok.lexeme[1] == '=') ||
           (tok.lexeme[0] == '^' && tok.lexeme[1] == '='))) ||
         (tok.len == 3 && tok.lexeme && tok.lexeme[0] == '*' &&
          tok.lexeme[1] == '*' && tok.lexeme[2] == '=');
}

static inline bool parser_assign_op_is_plain(token_t tok) {
  return tok.kind == NY_T_ASSIGN ||
         (tok.len == 1 && tok.lexeme && tok.lexeme[0] == '=');
}

static inline token_kind parser_assign_op_binary_kind(token_t tok) {
  if (tok.kind == NY_T_PLUS_EQ ||
      (tok.len == 2 && tok.lexeme && tok.lexeme[0] == '+'))
    return NY_T_PLUS;
  if (tok.kind == NY_T_MINUS_EQ ||
      (tok.len == 2 && tok.lexeme && tok.lexeme[0] == '-'))
    return NY_T_MINUS;
  if (tok.kind == NY_T_STAR_EQ ||
      (tok.len == 2 && tok.lexeme && tok.lexeme[0] == '*'))
    return NY_T_STAR;
  if (tok.kind == NY_T_SLASH_EQ ||
      (tok.len == 2 && tok.lexeme && tok.lexeme[0] == '/'))
    return NY_T_SLASH;
  if (tok.kind == NY_T_PERCENT_EQ ||
      (tok.len == 2 && tok.lexeme && tok.lexeme[0] == '%'))
    return NY_T_PERCENT;
  if (tok.kind == NY_T_POW_EQ)
    return NY_T_POW;
  if (tok.kind == NY_T_BITXOR_EQ)
    return NY_T_BITXOR;
  if (tok.kind == NY_T_LSHIFT_EQ)
    return NY_T_LSHIFT;
  if (tok.kind == NY_T_RSHIFT_EQ)
    return NY_T_RSHIFT;
  return NY_T_PERCENT;
}

static inline void parser_sync_stmt_boundary(parser_t *p) {
  while (p->cur.kind != NY_T_EOF && p->cur.kind != NY_T_RBRACE) {
    parser_advance(p);
  }
}

void parser_expect_slow(parser_t *p, token_kind kind, const char *msg,
                        const char *hint);
static inline void parser_expect(parser_t *p, token_kind kind, const char *msg,
                                 const char *hint) {
  if (p->cur.kind == kind) {
    parser_advance(p);
    return;
  }
  parser_expect_slow(p, kind, msg, hint);
}
void parser_error(parser_t *p, token_t tok, const char *msg, const char *hint);
void ny_diag_warning(token_t tok, const char *fmt, ...);
token_t parser_peek(parser_t *p);
const char *parser_token_name(token_kind k);
const char *parser_decode_string(parser_t *p, token_t tok, size_t *out_len);
char *parser_unescape_string(arena_t *arena_t, const char *in_str, size_t len,
                             size_t *out_len);
const char *parser_intern_hash(parser_t *p, const char *s, size_t len,
                               uint64_t hash);
static inline const char *parser_intern(parser_t *p, const char *s,
                                        size_t len) {
  return parser_intern_hash(p, s, len, 0);
}
static inline bool parser_intern_fast_disabled(void) {
  static _Atomic int disabled = -1;
  return ny_env_flag_cached(&disabled, "NYTRIX_NO_PARSER_INTERN_FAST", false);
}
static inline const char *parser_intern_hash_fast(parser_t *p, const char *s,
                                                 size_t len, uint64_t hash) {
  if (!p->intern_fast)
    return arena_strndup(p->arena, s, len);
  return parser_intern_hash(p, s, len, hash);
}
static inline const char *parser_intern_fast(parser_t *p, const char *s,
                                             size_t len) {
  return parser_intern_hash_fast(p, s, len, 0);
}
static inline const char *parser_intern_tok(parser_t *p, token_t tok) {
  if (!p->intern_fast)
    return arena_strndup(p->arena, tok.lexeme, tok.len);
  if (tok.sym_id)
    return ny_intern_get(tok.sym_id);
  return parser_intern_hash(p, tok.lexeme, tok.len, tok.hash);
}

static inline uint64_t ny_parser_type_pack8(const char *s, size_t len) {
  uint64_t v = 0;
  memcpy(&v, s, len);
#if defined(__BYTE_ORDER__) && defined(__ORDER_BIG_ENDIAN__) && \
    (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
  v = __builtin_bswap64(v);
#endif
  return v;
}

static inline uint64_t ny_parser_type_lit8(const char lit[8], size_t len) {
  uint64_t v = 0;
  memcpy(&v, lit, len);
#if defined(__BYTE_ORDER__) && defined(__ORDER_BIG_ENDIAN__) && \
    (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
  v = __builtin_bswap64(v);
#endif
  return v;
}

static inline bool parser_str_is_builtin_type(const char *s, size_t n) {
  if (n < 2 || n > 6)
    return false;
  uint64_t w = ny_parser_type_pack8(s, n);
  switch (n) {
  case 2:
    return w == ny_parser_type_lit8("i8", 2) ||
           w == ny_parser_type_lit8("u8", 2);
  case 3:
    return w == ny_parser_type_lit8("any", 3) ||
           w == ny_parser_type_lit8("int", 3) ||
           w == ny_parser_type_lit8("i16", 3) ||
           w == ny_parser_type_lit8("i32", 3) ||
           w == ny_parser_type_lit8("i64", 3) ||
           w == ny_parser_type_lit8("u16", 3) ||
           w == ny_parser_type_lit8("u32", 3) ||
           w == ny_parser_type_lit8("u64", 3) ||
           w == ny_parser_type_lit8("str", 3) ||
           w == ny_parser_type_lit8("f32", 3) ||
           w == ny_parser_type_lit8("f64", 3) ||
           w == ny_parser_type_lit8("ptr", 3) ||
           w == ny_parser_type_lit8("set", 3) ||
           w == ny_parser_type_lit8("seq", 3);
  case 4:
    return w == ny_parser_type_lit8("i128", 4) ||
           w == ny_parser_type_lit8("u128", 4) ||
           w == ny_parser_type_lit8("char", 4) ||
           w == ny_parser_type_lit8("bool", 4) ||
           w == ny_parser_type_lit8("f128", 4) ||
           w == ny_parser_type_lit8("list", 4) ||
           w == ny_parser_type_lit8("dict", 4) ||
           w == ny_parser_type_lit8("void", 4) ||
           w == ny_parser_type_lit8("vec2", 4) ||
           w == ny_parser_type_lit8("vec3", 4) ||
           w == ny_parser_type_lit8("vec4", 4);
  case 5:
    return w == ny_parser_type_lit8("fnptr", 5) ||
           w == ny_parser_type_lit8("bytes", 5) ||
           w == ny_parser_type_lit8("tuple", 5) ||
           w == ny_parser_type_lit8("range", 5);
  case 6:
    return w == ny_parser_type_lit8("number", 6) ||
           w == ny_parser_type_lit8("bigint", 6) ||
           w == ny_parser_type_lit8("handle", 6);
  default:
    return false;
  }
}

static inline bool parser_token_is_builtin_type(token_t tok) {
  if (tok.kind != NY_T_IDENT)
    return false;
  return parser_str_is_builtin_type(tok.lexeme, tok.len);
}

static inline bool parser_type_ref_is_builtin_type(const char *type_name) {
  if (!type_name || !*type_name)
    return false;
  while (*type_name == '?' || *type_name == '*')
    type_name++;
  const char *tail = strrchr(type_name, '.');
  tail = tail ? tail + 1 : type_name;
  return parser_str_is_builtin_type(tail, strlen(tail));
}

typedef const char *(*parser_type_ref_fn)(parser_t *p, const char *err_msg);

static inline bool parser_current_token_is_type_alias(parser_t *p) {
  if (!p || p->cur.kind != NY_T_IDENT || !p->cur.lexeme || p->cur.len == 0)
    return false;
  char buf[256];
  if (p->cur.len >= sizeof(buf))
    return false;
  memcpy(buf, p->cur.lexeme, p->cur.len);
  buf[p->cur.len] = '\0';
  return parser_find_type_alias(p, buf) != NULL;
}

static inline bool parser_token_can_start_type_ref(token_t tok) {
  return tok.kind == NY_T_IDENT || tok.kind == NY_T_NUMBER ||
         tok.kind == NY_T_QUESTION || tok.kind == NY_T_STAR ||
         tok.kind == NY_T_DOLLAR_LBRACE;
}

static inline bool parser_kind_after_return_type(token_kind kind) {
  /* `match`, `if`, and `comptime` are unambiguous expression-body starters.
   * Accept them after a return type just like `{`/`=` so forms such as
   * `fn decode(i32 op) str match op { ... }` do not misparse `str` as the
   * function body and leave `match op` at module scope. */
  return kind == NY_T_LBRACE || kind == NY_T_ASSIGN ||
         kind == NY_T_MATCH || kind == NY_T_IF || kind == NY_T_COMPTIME ||
         kind == NY_T_AS || kind == NY_T_FN || kind == NY_T_RBRACE ||
         kind == NY_T_EOF;
}

static inline const char *
parser_parse_return_type_suffix(parser_t *p, parser_type_ref_fn parse_type_ref,
                                const char *err_msg, bool allow_eof) {
  if (!parser_token_can_start_type_ref(p->cur))
    return NULL;
  parser_t probe = *p;
  probe.quiet = true;
  const char *type = parse_type_ref(&probe, NULL);
  if (!type || !parser_kind_after_return_type(probe.cur.kind) ||
      (!allow_eof && probe.cur.kind == NY_T_EOF))
    return NULL;
  return parse_type_ref(p, err_msg ? err_msg : "expected return type");
}

static inline bool
parser_parse_param_type_first(parser_t *p, param_t *pr,
                              parser_type_ref_fn parse_type_ref) {
  pr->tok = p->cur;
  pr->syntax_ctx = p->current_syntax_ctx;
  token_t next = parser_peek(p);
  /* `exists(T n) U` is a dependent-pair type, never a parameter name. */
  bool sigma_type = p->cur.kind == NY_T_IDENT && p->cur.len == 6 &&
                    strncmp(p->cur.lexeme, "exists", 6) == 0 &&
                    next.kind == NY_T_LPAREN;
  bool alias_apply =
      next.kind == NY_T_LPAREN && parser_current_token_is_type_alias(p);
  /* `Type 0 A`: a leveled universe annotation, never a parameter name. */
  bool leveled_universe = p->cur.kind == NY_T_IDENT && p->cur.len == 4 &&
                          strncmp(p->cur.lexeme, "Type", 4) == 0 &&
                          next.kind == NY_T_NUMBER;
  if (!sigma_type && !alias_apply && !leveled_universe &&
      p->cur.kind == NY_T_IDENT && next.kind != NY_T_COLON &&
      next.kind != NY_T_DOT && next.kind != NY_T_LT &&
      next.kind != NY_T_IDENT) {
    pr->name = parser_intern_tok(p, p->cur);
    parser_advance(p);
    return true;
  }
  /* `fn(int) int f`: a function-typed parameter (erased to fnptr). */
  if (!parser_token_can_start_type_ref(p->cur) && p->cur.kind != NY_T_FN) {
    parser_error(p, p->cur, "param must be identifier or type", NULL);
    return false;
  }
  pr->type = parse_type_ref(p, "expected parameter type");
  parser_match(p, NY_T_COLON);
  if (p->cur.kind != NY_T_IDENT) {
    parser_error(p, p->cur, "expected parameter name after type",
                 "write 'Type name'");
    return false;
  }
  if (parser_token_is_builtin_type(p->cur) &&
      !parser_type_ref_is_builtin_type(pr->type)) {
    parser_error(p, p->cur, "typed parameters are type-first",
                 "write 'int value', not 'value int'");
    return false;
  }
  pr->name = parser_intern_tok(p, p->cur);
  parser_advance(p);
  return true;
}

expr_t *p_parse_expr(parser_t *p, int prec);

stmt_t *p_parse_stmt(parser_t *p);
stmt_t *p_parse_block(parser_t *p);
stmt_t *p_parse_match(parser_t *p);
const char *ny_parser_type_ref(parser_t *p, const char *err_msg);
const char *parser_type_src_text(parser_t *p, const char *start,
                                 const char *end);
stmt_t *ny_parse_stmt_or_block(parser_t *p);
stmt_t *ny_parse_if_stmt(parser_t *p);
stmt_t *ny_parse_while_stmt(parser_t *p);
stmt_t *ny_parse_for_stmt(parser_t *p);
stmt_t *ny_parse_while_stmt_with_attr(parser_t *p, const char *attr_name,
                                      size_t attr_len);
stmt_t *ny_parse_try_stmt(parser_t *p);
stmt_t *ny_parse_return_stmt(parser_t *p);
stmt_t *ny_parse_break_stmt(parser_t *p);
stmt_t *ny_parse_continue_stmt(parser_t *p);
stmt_t *ny_parse_goto_stmt(parser_t *p);

#endif
