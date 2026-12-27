/* Ny source lexer state, tokenization, and source-location interfaces. */
#ifndef NY_LEXER_H
#define NY_LEXER_H

#include "base/common.h"
#include "base/intern.h"

typedef enum token_kind {
  NY_T_EOF = 0,
  NY_T_IDENT,
  NY_T_NUMBER,
  NY_T_STRING,
  NY_T_FSTRING,
  NY_T_FN,
  NY_T_RETURN,
  NY_T_IF,
  NY_T_ELSE,
  NY_T_WHILE,
  NY_T_FOR,
  NY_T_IN,
  NY_T_TRUE,
  NY_T_FALSE,
  NY_T_TRY,
  NY_T_CATCH,
  NY_T_USE,
  NY_T_GOTO,
  NY_T_LAMBDA,
  NY_T_DEFER,
  NY_T_BREAK,
  NY_T_CONTINUE,
  NY_T_ELIF,
  NY_T_ASM,
  NY_T_AS,
  NY_T_COMPTIME,
  NY_T_STRUCT,
  NY_T_MATCH,
  NY_T_EMBED,
  NY_T_SIZEOF,
  NY_T_EXTERN,
  NY_T_DEF,
  NY_T_MUT,
  NY_T_NIL,
  NY_T_DEL,
  NY_T_MODULE,
  NY_T_ENUM,
  NY_T_PLUS,
  NY_T_MINUS,
  NY_T_STAR,
  NY_T_SLASH,
  NY_T_PERCENT,
  NY_T_EQ,
  NY_T_NEQ,
  NY_T_LT,
  NY_T_GT,
  NY_T_LE,
  NY_T_GE,
  NY_T_AND,
  NY_T_OR,
  NY_T_NOT,
  NY_T_ASSIGN,
  NY_T_PLUS_EQ,
  NY_T_MINUS_EQ,
  NY_T_STAR_EQ,
  NY_T_SLASH_EQ,
  NY_T_PERCENT_EQ,
  NY_T_POW_EQ,
  NY_T_BITXOR_EQ,
  NY_T_LSHIFT_EQ,
  NY_T_RSHIFT_EQ,
  NY_T_ARROW,
  NY_T_BITOR,
  NY_T_BITAND,
  NY_T_POW,
  NY_T_BITXOR,
  NY_T_LSHIFT,
  NY_T_RSHIFT,
  NY_T_BITNOT,
  NY_T_LPAREN,
  NY_T_RPAREN,
  NY_T_LBRACE,
  NY_T_RBRACE,
  NY_T_LBRACK,
  NY_T_RBRACK,
  NY_T_COMMA,
  NY_T_COLON,
  NY_T_DOT,
  NY_T_RANGE,
  NY_T_ELLIPSIS,
  NY_T_QUESTION,
  NY_T_AT,
  NY_T_HASH,
  NY_T_PLUS_PLUS,
  NY_T_MINUS_MINUS,
  NY_T_PIPE,
  NY_T_QUESTION_QUESTION,
  NY_T_QUESTION_DOT,
  NY_T_QUOTE,
  NY_T_DOLLAR,
  NY_T_DOLLAR_LBRACE,
  NY_T_ERROR,
} token_kind;

typedef struct token_t {
  token_kind kind;
  int line;
  int real_line;
  int col;
  uint32_t module_features;
  ny_sym_id sym_id;
  const char *lexeme;
  const char *filename;
  size_t len;
  uint64_t hash;
  uint64_t module_id;
} token_t;

typedef struct lexer_t {
  const char *src;
  const char *filename;
  size_t len;
  bool source_has_newline;
  size_t pos;
  int line;
  int real_line;
  int col;
  size_t split_pos;
  size_t split_check;
  const char *split_filename;
  bool skipped_newline;
  bool intern_identifiers;
  bool scan_fast;
  bool loop_fast;
  bool quiet;
  bool had_error;
  int error_count;
  int quote_depth;
  /* Inside a `comptime template` body, `${param}` stays a literal
   * placeholder identifier; only quote splices switch to DOLLAR_LBRACE. */
  int template_depth;
  uint64_t module_id;
  uint32_t module_features;
} lexer_t;

void lexer_init(lexer_t *lx, const char *src, const char *filename);
void lexer_add_module_features(lexer_t *lx, uint32_t features);
token_t lexer_next(lexer_t *lx);
char *dup_token_lexeme(token_t t);
char *dup_string_token(token_t t);
char *parse_use_name(lexer_t *lx, token_t *entry_tok, token_t *out_last_tok);

#endif
