/* Ny language parser entry points and AST construction interfaces. */
#ifndef NY_PARSER_H
#define NY_PARSER_H

#include "code/lang/ny/parser/ast.h"
#include "code/lang/ny/parser/lexer.h"
#include <stdint.h>

typedef struct parser_intern_entry {
  uint64_t hash;
  uint32_t len;
  const char *str;
} parser_intern_entry;

typedef struct parser_ct_layout_meta {
  const char *name;
  ny_layout_field_list fields;
} parser_ct_layout_meta;
typedef VEC(parser_ct_layout_meta) parser_ct_layout_meta_list;

typedef struct parser_ct_module_meta {
  const char *name;
  VEC(const char *) exports;
  VEC(uint64_t) export_hashes;
} parser_ct_module_meta;
typedef VEC(parser_ct_module_meta) parser_ct_module_meta_list;

typedef struct parser_ct_template_meta {
  const char *name;
  VEC(const char *) params;
  /* Optional `code<expr|stmt|decl|ident>` boundary contracts. */
  VEC(const char *) param_categories;
  ny_stmt_list body;
} parser_ct_template_meta;
typedef VEC(parser_ct_template_meta) parser_ct_template_meta_list;

typedef struct parser_ct_decl_meta {
  const char *name;
  stmt_t *decl;
} parser_ct_decl_meta;
typedef VEC(parser_ct_decl_meta) parser_ct_decl_meta_list;

typedef struct parser_gensym_scope {
  const char *module;
  uint32_t counter;
  struct parser_gensym_scope *next;
} parser_gensym_scope;

/*
 * A `type Name<P...> = Body` declaration.  Parameters are type patterns, so
 * `type Element(list<T>) = T` matches `list<int>` and binds `T` to `int`.
 * Definitions are expanded at parse time and never reach the runtime; the
 * expansion is bounded and cycle-checked so non-terminating definitions are
 * rejected instead of looping.
 */
typedef struct parser_type_alias {
  const char *name;
  const char *module;
  const char **patterns;
  const char **params;
  size_t arity;
  size_t param_count;
  const char *body;
  /* The definition as written (`fn(Bad) int` where body is `fnptr`), for
   * the strict-positivity check of enum payloads. */
  const char *src_body;
  token_t tok;
  bool expanding;
  struct parser_type_alias *next;
} parser_type_alias;

typedef struct parser_t {
  lexer_t lex;
  token_t cur;
  token_t prev;
  arena_t *arena;
  const char *src;
  const char *filename;
  char *current_module;
  uint64_t current_module_id;
  uint32_t current_module_features;
  const char *current_impl_owner;
  struct parser_intern_entry *intern_table;
  size_t intern_cap;
  size_t intern_len;
  int error_count;
  int lex_error_count_seen;
  int error_limit;
  bool had_error;
  bool skipped_newline;
  bool stop_expr_at_newline;
  /* While parsing proof<proposition>, a closing '>' is also a comparison
   * token.  The Pratt parser uses this depth to leave the type delimiter for
   * the type parser once the following parameter/return syntax proves it is
   * not an operator. */
  int proof_type_depth;
  int last_error_line;
  int last_error_col;
  int last_error_end_col;
  const char *last_error_msg;
  const char *last_error_hint;
  const char *error_ctx;
  int block_depth;
  int loop_depth;
  int expr_depth;
  int stmt_expr_depth;
  /* Latched once the nesting limit fires: the rest of the parse unwinds
   * instead of re-entering the expression parser (a `(` after a failed
   * primary would otherwise parse as a call and recurse until the C stack
   * overflowed). */
  bool expr_depth_exceeded;
  bool quiet;
  bool exit_on_limit;
  bool intern_fast;
  /* Parse compound assignments into NY_S_AUG statements instead of
   * desugaring them inline.  Used by the __parse_ast_raw inspection API so
   * an out-of-parser pass can perform the desugar; the normal compile path
   * keeps the in-parser desugar. */
  bool raw_compound_assign;
  parser_type_alias *type_aliases;
  parser_ct_layout_meta_list ct_layouts;
  parser_ct_module_meta_list ct_modules;
  parser_ct_template_meta_list ct_templates;
  parser_ct_decl_meta_list ct_decls;
  ny_diag_rule_list ct_diag_rules;
  uint32_t current_syntax_ctx;
  uint32_t next_syntax_ctx;
  unsigned ct_value_eval_depth;
  uint32_t gensym_counter;
  parser_gensym_scope *gensym_scopes;
  uint32_t syntax_ctx_stack[64];
  size_t syntax_ctx_depth;
  /* Level variables in scope while a function signature is parsed. */
  const char *level_scope[8];
  size_t level_scope_len;
} parser_t;

typedef struct parser_module_origin_scope_t {
  char *module;
  uint64_t module_id;
  uint32_t module_features;
} parser_module_origin_scope_t;

const char *ny_parser_gensym(parser_t *p, const char *prefix);
parser_ct_layout_meta *parser_find_layout_meta(parser_t *p, const char *name);
void parser_record_ct_decl(parser_t *p, stmt_t *stmt);
parser_type_alias *parser_find_type_alias(parser_t *p, const char *name);
bool parser_register_type_alias(parser_t *p, const char *name,
                                const char **params, size_t arity,
                                const char *body, token_t tok, bool validate);
bool parser_type_ref_is_type_universe(const char *type);

void parser_init(parser_t *p, const char *src, const char *filename);
void parser_add_module_features(parser_t *p, uint32_t features);
parser_module_origin_scope_t
parser_enter_module_origin(parser_t *p, const char *name, token_t *module_tok);
void parser_leave_module_origin(parser_t *p,
                                parser_module_origin_scope_t scope);
void parser_init_with_arena(parser_t *p, const char *src, const char *filename,
                            arena_t *arena);
void parser_init_with_arena_quiet(parser_t *p, const char *src,
                                  const char *filename, arena_t *arena);
void parser_init_quiet(parser_t *p, const char *src, const char *filename);
void parser_global_cleanup(void);
program_t parse_program(parser_t *p);
stmt_t *ny_ast_clone_stmt(parser_t *p, stmt_t *s);

#endif
