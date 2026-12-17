/*
 * AST definitions: node constructors, helpers, and utilities for the
 * parser-produced abstract syntax tree consumed by semantic analysis.
 */
#include "code/lang/ny/parser/ast.h"
#include "base/json.h"
#include "base/util.h"
#include "code/lang/ny/gen/internal.h"
#include "code/backend/runtime/runtime.h"
#include <inttypes.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>

static const uint16_t ny_expr_payload_zero_size[] = {
    [NY_E_IDENT] = sizeof(((expr_t *)0)->as.ident),
    [NY_E_LITERAL] = sizeof(((expr_t *)0)->as.literal),
    [NY_E_UNARY] = sizeof(((expr_t *)0)->as.unary),
    [NY_E_BINARY] = sizeof(((expr_t *)0)->as.binary),
    [NY_E_LOGICAL] = sizeof(((expr_t *)0)->as.logical),
    [NY_E_TERNARY] = sizeof(((expr_t *)0)->as.ternary),
    [NY_E_CALL] = sizeof(((expr_t *)0)->as.call),
    [NY_E_MEMCALL] = sizeof(((expr_t *)0)->as.memcall),
    [NY_E_INDEX] = sizeof(((expr_t *)0)->as.index),
    [NY_E_LAMBDA] = sizeof(((expr_t *)0)->as.lambda),
    [NY_E_FN] = sizeof(((expr_t *)0)->as.lambda),
    [NY_E_LIST] = sizeof(((expr_t *)0)->as.list_like),
    [NY_E_TUPLE] = sizeof(((expr_t *)0)->as.list_like),
    [NY_E_DICT] = sizeof(((expr_t *)0)->as.dict),
    [NY_E_SET] = sizeof(((expr_t *)0)->as.list_like),
    [NY_E_ASM] = sizeof(((expr_t *)0)->as.as_asm),
    [NY_E_COMPTIME] = sizeof(((expr_t *)0)->as.comptime_expr),
    [NY_E_FSTRING] = sizeof(((expr_t *)0)->as.fstring),
    [NY_E_INFERRED_MEMBER] = sizeof(((expr_t *)0)->as.inferred_member),
    [NY_E_EMBED] = sizeof(((expr_t *)0)->as.embed),
    [NY_E_MATCH] = sizeof(((expr_t *)0)->as.match),
    [NY_E_MEMBER] = sizeof(((expr_t *)0)->as.member),
    [NY_E_PTR_TYPE] = sizeof(((expr_t *)0)->as.ptr_type),
    [NY_E_DEREF] = sizeof(((expr_t *)0)->as.deref),
    [NY_E_SIZEOF] = sizeof(((expr_t *)0)->as.szof),
    [NY_E_TRY] = sizeof(((expr_t *)0)->as.try_expr),
    [NY_E_QUOTE] = sizeof(((expr_t *)0)->as.quote),
    [NY_E_SPLICE] = sizeof(((expr_t *)0)->as.splice),
    [NY_E_EXISTS] = sizeof(((expr_t *)0)->as.exists),
};

expr_t *expr_new(arena_t *arena, expr_kind_t kind, token_t tok) {
  if (!arena) {
    NY_LOG_DEBUG("expr_new called with NULL arena!\n");
  }
  expr_t *e = NULL;
  if (arena && arena->expr_pool_left) {
    e = (expr_t *)arena->expr_pool;
    arena->expr_pool = (char *)arena->expr_pool + sizeof(expr_t);
    arena->expr_pool_left--;
  } else if (arena) {
    static _Atomic int no_ast_build_fast = -1;
#ifndef NY_EXPR_POOL_SIZE_FAST
#define NY_EXPR_POOL_SIZE_FAST 1024
#endif
    size_t pool_sz = ny_env_flag_cached(&no_ast_build_fast, "NYTRIX_NO_AST_BUILD_FAST", false)
                         ? 256
                         : NY_EXPR_POOL_SIZE_FAST;
    expr_t *pool =
        (expr_t *)arena_alloc_uninit(arena, sizeof(expr_t) * pool_sz);
    arena->expr_pool = (char *)pool + sizeof(expr_t);
    arena->expr_pool_left = pool_sz - 1;
    e = pool;
  } else {
    e = (expr_t *)arena_alloc_uninit(arena, sizeof(expr_t));
  }
  size_t zero_len = sizeof(expr_t);
  if ((unsigned)kind <= (unsigned)NY_E_EXISTS)
    zero_len = offsetof(expr_t, as) + ny_expr_payload_zero_size[kind];
  memset(e, 0, zero_len);
  e->kind = kind;
  e->tok = tok;
  return e;
}

static const uint16_t ny_stmt_payload_zero_size[] = {
    [NY_S_BLOCK] = sizeof(((stmt_t *)0)->as.block),
    [NY_S_USE] = sizeof(((stmt_t *)0)->as.use),
    [NY_S_VAR] = sizeof(((stmt_t *)0)->as.var),
    [NY_S_EXPR] = sizeof(((stmt_t *)0)->as.expr),
    [NY_S_IF] = sizeof(((stmt_t *)0)->as.iff),
    [NY_S_GUARD] = sizeof(((stmt_t *)0)->as.guard),
    [NY_S_WHILE] = sizeof(((stmt_t *)0)->as.whl),
    [NY_S_FOR] = sizeof(((stmt_t *)0)->as.fr),
    [NY_S_TRY] = sizeof(((stmt_t *)0)->as.tr),
    [NY_S_FUNC] = sizeof(((stmt_t *)0)->as.fn),
    [NY_S_LEMMA] = sizeof(((stmt_t *)0)->as.lemma),
    [NY_S_EXTERN] = sizeof(((stmt_t *)0)->as.ext),
    [NY_S_LINK] = sizeof(((stmt_t *)0)->as.link),
    [NY_S_RETURN] = sizeof(((stmt_t *)0)->as.ret),
    [NY_S_LABEL] = sizeof(((stmt_t *)0)->as.label),
    [NY_S_DEFER] = sizeof(((stmt_t *)0)->as.de),
    [NY_S_GOTO] = sizeof(((stmt_t *)0)->as.go),
    [NY_S_BREAK] = 0,
    [NY_S_CONTINUE] = 0,
    [NY_S_LAYOUT] = sizeof(((stmt_t *)0)->as.layout),
    [NY_S_MATCH] = sizeof(((stmt_t *)0)->as.match),
    [NY_S_MODULE] = sizeof(((stmt_t *)0)->as.module),
    [NY_S_EXPORT] = sizeof(((stmt_t *)0)->as.exprt),
    [NY_S_STRUCT] = sizeof(((stmt_t *)0)->as.struc),
    [NY_S_ENUM] = sizeof(((stmt_t *)0)->as.enu),
    [NY_S_MACRO] = sizeof(((stmt_t *)0)->as.macro),
    [NY_S_INCLUDE] = sizeof(((stmt_t *)0)->as.inc),
    [NY_S_DEFINE] = sizeof(((stmt_t *)0)->as.def),
    [NY_S_OPERATOR] = sizeof(((stmt_t *)0)->as.oper),
    [NY_S_IMPL] = sizeof(((stmt_t *)0)->as.impl),
    [NY_S_REFINE] = sizeof(((stmt_t *)0)->as.refine),
    [NY_S_TRAIT] = sizeof(((stmt_t *)0)->as.trait),
    [NY_S_AUG] = sizeof(((stmt_t *)0)->as.aug),
};

stmt_t *stmt_new(arena_t *arena, stmt_kind_t kind, token_t tok) {
  if (!arena) {
    NY_LOG_DEBUG("stmt_new called with NULL arena!\n");
  }
  stmt_t *s = NULL;
  if (arena && arena->stmt_pool_left) {
    s = (stmt_t *)arena->stmt_pool;
    arena->stmt_pool = (char *)arena->stmt_pool + sizeof(stmt_t);
    arena->stmt_pool_left--;
  } else if (arena) {
    static _Atomic int no_ast_build_fast = -1;
#ifndef NY_STMT_POOL_SIZE_FAST
#define NY_STMT_POOL_SIZE_FAST 512
#endif
    size_t pool_sz = ny_env_flag_cached(&no_ast_build_fast, "NYTRIX_NO_AST_BUILD_FAST", false)
                         ? 128
                         : NY_STMT_POOL_SIZE_FAST;
    stmt_t *pool =
        (stmt_t *)arena_alloc_uninit(arena, sizeof(stmt_t) * pool_sz);
    arena->stmt_pool = (char *)pool + sizeof(stmt_t);
    arena->stmt_pool_left = pool_sz - 1;
    s = pool;
  } else {
    s = (stmt_t *)arena_alloc_uninit(arena, sizeof(stmt_t));
  }
  size_t zero_len = sizeof(stmt_t);
  if ((unsigned)kind <= (unsigned)NY_S_AUG)
    zero_len = offsetof(stmt_t, as) + ny_stmt_payload_zero_size[kind];
  memset(s, 0, zero_len);
  s->kind = kind;
  s->tok = tok;
  s->sema = NULL;
  s->sema_kind = NY_STMT_SEMA_NONE;
  return s;
}

void stmt_free_members(stmt_t *s) { (void)s; }

void program_free(program_t *prog, arena_t *arena) {
  (void)prog;
  arena_free(arena);
  free(arena);
}

static void ny_ast_verify_expr(expr_t *e, const char *phase);
static void ny_ast_verify_stmt(stmt_t *s, const char *phase);

/*
 * Trait declarations own body-less method signatures.  The generic NY_S_FUNC
 * rule requires a body, so method verification runs with this depth counter
 * set; extern prototypes keep their own representation but the attributed
 * spelling is also a legitimate NULL body.
 */
static int g_ast_verify_trait_depth;

static void ny_ast_fail(const char *phase, token_t tok, const char *fmt, ...) {
  if (!ny_compiler_asserts_enabled())
    return;
  char detail[512];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(detail, sizeof(detail), fmt, ap);
  va_end(ap);
  ny_compiler_invariant_fail(
      __FILE__, __LINE__, "ny_ast_require", "ast invariant", tok.filename,
      tok.line, tok.col, phase ? phase : "parser/ast", "malformed ast", "%s",
      detail);
}

/*
 * Materialize the source token and diagnostic arguments only on failure.
 */
#define ny_ast_require(condition, ...)                                        \
  do {                                                                        \
    if (!(condition))                                                         \
      ny_ast_fail(__VA_ARGS__);                                               \
  } while (0)

static void ny_ast_verify_vec_storage(const void *data, size_t len, size_t cap,
                                      const char *phase, token_t tok,
                                      const char *what) {
  ny_ast_require(len <= cap, phase, tok, "%s vector len=%zu exceeds cap=%zu",
                 what ? what : "unknown", len, cap);
  ny_ast_require(data != NULL || len == 0, phase, tok,
                 "%s vector has len=%zu but null data", what ? what : "unknown",
                 len);
  ny_ast_require(data != NULL || cap == 0, phase, tok,
                 "%s vector has cap=%zu but null data", what ? what : "unknown",
                 cap);
}

static void ny_ast_verify_expr_list(ny_expr_list *items, const char *phase,
                                    token_t tok) {
  if (!items)
    return;
  ny_ast_verify_vec_storage(items->data, items->len, items->cap, phase, tok,
                            "expr list");
  for (size_t i = 0; i < items->len; ++i) {
    ny_ast_require(items->data[i] != NULL, phase, tok, "null expr at index %zu",
                   i);
    ny_ast_verify_expr(items->data[i], phase);
  }
}

static void ny_ast_verify_call_args(ny_call_arg_list *args, const char *phase,
                                    token_t tok) {
  if (!args)
    return;
  ny_ast_verify_vec_storage(args->data, args->len, args->cap, phase, tok,
                            "call args");
  for (size_t i = 0; i < args->len; ++i) {
    if (args->data[i].name)
      ny_ast_require(*args->data[i].name, phase, tok,
                     "call arg %zu has empty name", i);
    ny_ast_require(args->data[i].val != NULL, phase, tok,
                   "null call arg at index %zu", i);
    ny_ast_verify_expr(args->data[i].val, phase);
  }
}

static void ny_ast_verify_layout_fields(ny_layout_field_list *fields,
                                        const char *phase, token_t tok) {
  if (!fields)
    return;
  ny_ast_verify_vec_storage(fields->data, fields->len, fields->cap, phase, tok,
                            "layout fields");
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *f = &fields->data[i];
    ny_ast_require(f->name && *f->name, phase, tok,
                   "layout field %zu missing name", i);
    ny_ast_require(f->type_name && *f->type_name, phase, tok,
                   "layout field %zu missing type", i);
    if (f->default_value)
      ny_ast_verify_expr(f->default_value, phase);
  }
}

static void ny_ast_verify_params(ny_param_list *params, const char *phase,
                                 token_t tok, const char *what) {
  if (!params)
    return;
  ny_ast_verify_vec_storage(params->data, params->len, params->cap, phase, tok,
                            what);
  for (size_t i = 0; i < params->len; ++i) {
    if (params->data[i].comptime_fields_layout) {
      ny_ast_require(
          what && strcmp(what, "fn") == 0 && params->data[i].name == NULL &&
              params->data[i].type == NULL && params->data[i].def == NULL,
          phase, params->data[i].tok,
          "%s param %zu has malformed field sequence splice",
          what ? what : "callable", i);
      continue;
    }
    ny_ast_require(params->data[i].name && *params->data[i].name, phase, tok,
                   "%s param %zu missing name", what ? what : "callable", i);
    if (params->data[i].type)
      ny_ast_require(*params->data[i].type, phase, tok,
                     "%s param %zu has empty type", what ? what : "callable",
                     i);
    if (params->data[i].def)
      ny_ast_verify_expr(params->data[i].def, phase);
  }
}

static void ny_ast_verify_type_params(ny_type_param_list *params,
                                      const char *phase, token_t tok,
                                      const char *what) {
  if (!params)
    return;
  ny_ast_verify_vec_storage(params->data, params->len, params->cap, phase, tok,
                            what);
  for (size_t i = 0; i < params->len; ++i)
    ny_ast_require(params->data[i] && *params->data[i], phase, tok,
                   "%s type param %zu missing name", what ? what : "node", i);
}

static void ny_ast_verify_use_items(ny_use_item_list *items, const char *phase,
                                    token_t tok) {
  if (!items)
    return;
  ny_ast_verify_vec_storage(items->data, items->len, items->cap, phase, tok,
                            "use imports");
  for (size_t i = 0; i < items->len; ++i) {
    ny_ast_require(items->data[i].name && *items->data[i].name, phase, tok,
                   "use import %zu missing name", i);
    if (items->data[i].alias)
      ny_ast_require(*items->data[i].alias, phase, tok,
                     "use import %zu has empty alias", i);
  }
}

static void ny_ast_verify_export_names(stmt_export_t *exprt, const char *phase,
                                       token_t tok) {
  if (!exprt)
    return;
  ny_ast_verify_vec_storage(exprt->names.data, exprt->names.len,
                            exprt->names.cap, phase, tok, "export names");
  ny_ast_verify_vec_storage(exprt->name_tokens.data, exprt->name_tokens.len,
                            exprt->name_tokens.cap, phase, tok,
                            "export name tokens");
  ny_ast_verify_vec_storage(
      exprt->name_expansion_origins.data, exprt->name_expansion_origins.len,
      exprt->name_expansion_origins.cap, phase, tok, "export name origins");
  if (exprt->profile)
    ny_ast_require(*exprt->profile, phase, tok, "export profile is empty");
  for (size_t i = 0; i < exprt->names.len; ++i)
    ny_ast_require(exprt->names.data[i] && *exprt->names.data[i], phase, tok,
                   "export name %zu missing", i);
}

static void ny_ast_verify_enum_fields(ny_enum_field_list *fields,
                                      const char *phase, token_t tok) {
  if (!fields)
    return;
  ny_ast_verify_vec_storage(fields->data, fields->len, fields->cap, phase, tok,
                            "enum fields");
  for (size_t i = 0; i < fields->len; ++i) {
    ny_ast_require(fields->data[i].name && *fields->data[i].name, phase, tok,
                   "enum field %zu missing name", i);
    ny_ast_require(fields->data[i].type_name && *fields->data[i].type_name,
                   phase, tok, "enum field %zu missing type", i);
  }
}

static void ny_ast_verify_expr(expr_t *e, const char *phase) {
  ny_ast_require(e != NULL, phase, (token_t){0}, "null expression");
  if (!e)
    return;
  ny_ast_require(e->kind >= NY_E_IDENT && e->kind <= NY_E_EXISTS, phase, e->tok,
                 "expr kind out of range: %d", (int)e->kind);
  switch (e->kind) {
  case NY_E_IDENT:
    ny_ast_require(e->as.ident.name && *e->as.ident.name, phase, e->tok,
                   "ident missing name");
    return;
  case NY_E_LITERAL:
    ny_ast_require(e->as.literal.kind >= NY_LIT_INT &&
                       e->as.literal.kind <= NY_LIT_STR,
                   phase, e->tok, "literal kind out of range: %d",
                   (int)e->as.literal.kind);
    ny_ast_require(e->as.literal.hint >= NY_LIT_HINT_NONE &&
                       e->as.literal.hint <= NY_LIT_HINT_F128,
                   phase, e->tok, "literal hint out of range: %d",
                   (int)e->as.literal.hint);
    if (e->as.literal.kind == NY_LIT_STR)
      ny_ast_require(e->as.literal.as.s.data != NULL ||
                         e->as.literal.as.s.len == 0,
                     phase, e->tok, "string literal missing data");
    return;
  case NY_E_UNARY:
    ny_ast_require(e->as.unary.op && *e->as.unary.op, phase, e->tok,
                   "unary missing op");
    ny_ast_require(e->as.unary.right != NULL, phase, e->tok,
                   "unary missing operand");
    ny_ast_verify_expr(e->as.unary.right, phase);
    return;
  case NY_E_BINARY:
    ny_ast_require(e->as.binary.op && *e->as.binary.op, phase, e->tok,
                   "binary missing op");
    ny_ast_require(e->as.binary.left != NULL && e->as.binary.right != NULL,
                   phase, e->tok, "binary missing operand");
    ny_ast_verify_expr(e->as.binary.left, phase);
    ny_ast_verify_expr(e->as.binary.right, phase);
    return;
  case NY_E_LOGICAL:
    ny_ast_require(e->as.logical.op && *e->as.logical.op, phase, e->tok,
                   "logical missing op");
    ny_ast_require(e->as.logical.left != NULL && e->as.logical.right != NULL,
                   phase, e->tok, "logical missing operand");
    ny_ast_verify_expr(e->as.logical.left, phase);
    ny_ast_verify_expr(e->as.logical.right, phase);
    return;
  case NY_E_TERNARY:
    ny_ast_require(e->as.ternary.cond && e->as.ternary.true_expr &&
                       e->as.ternary.false_expr,
                   phase, e->tok, "ternary missing arm");
    ny_ast_verify_expr(e->as.ternary.cond, phase);
    ny_ast_verify_expr(e->as.ternary.true_expr, phase);
    ny_ast_verify_expr(e->as.ternary.false_expr, phase);
    return;
  case NY_E_CALL:
    ny_ast_require(e->as.call.callee != NULL, phase, e->tok,
                   "call missing callee");
    ny_ast_verify_expr(e->as.call.callee, phase);
    ny_ast_verify_call_args(&e->as.call.args, phase, e->tok);
    return;
  case NY_E_MEMCALL:
    ny_ast_require(e->as.memcall.target != NULL, phase, e->tok,
                   "memcall missing target");
    ny_ast_require(e->as.memcall.name && *e->as.memcall.name, phase, e->tok,
                   "memcall missing name");
    ny_ast_verify_expr(e->as.memcall.target, phase);
    ny_ast_verify_call_args(&e->as.memcall.args, phase, e->tok);
    return;
  case NY_E_INDEX:
    ny_ast_require(e->as.index.target != NULL, phase, e->tok,
                   "index missing target");
    ny_ast_verify_expr(e->as.index.target, phase);
    if (e->as.index.start)
      ny_ast_verify_expr(e->as.index.start, phase);
    if (e->as.index.stop)
      ny_ast_verify_expr(e->as.index.stop, phase);
    if (e->as.index.step)
      ny_ast_verify_expr(e->as.index.step, phase);
    return;
  case NY_E_LAMBDA:
  case NY_E_FN:
    ny_ast_require(e->as.lambda.body != NULL, phase, e->tok,
                   "lambda missing body");
    if (e->as.lambda.return_type)
      ny_ast_require(*e->as.lambda.return_type, phase, e->tok,
                     "lambda has empty return type");
    ny_ast_verify_params(&e->as.lambda.params, phase, e->tok, "lambda");
    ny_ast_verify_stmt(e->as.lambda.body, phase);
    return;
  case NY_E_LIST:
  case NY_E_TUPLE:
  case NY_E_SET:
    ny_ast_verify_expr_list(&e->as.list_like, phase, e->tok);
    return;
  case NY_E_DICT:
    ny_ast_verify_vec_storage(e->as.dict.pairs.data, e->as.dict.pairs.len,
                              e->as.dict.pairs.cap, phase, e->tok,
                              "dict pairs");
    for (size_t i = 0; i < e->as.dict.pairs.len; ++i) {
      ny_ast_require(e->as.dict.pairs.data[i].key &&
                         e->as.dict.pairs.data[i].value,
                     phase, e->tok, "dict pair %zu missing key/value", i);
      ny_ast_verify_expr(e->as.dict.pairs.data[i].key, phase);
      ny_ast_verify_expr(e->as.dict.pairs.data[i].value, phase);
    }
    return;
  case NY_E_ASM:
    ny_ast_require(e->as.as_asm.code != NULL, phase, e->tok,
                   "asm missing code");
    ny_ast_verify_expr_list(&e->as.as_asm.args, phase, e->tok);
    return;
  case NY_E_COMPTIME:
    ny_ast_require(e->as.comptime_expr.body != NULL, phase, e->tok,
                   "comptime missing body");
    ny_ast_verify_stmt(e->as.comptime_expr.body, phase);
    return;
  case NY_E_FSTRING:
    ny_ast_verify_vec_storage(e->as.fstring.parts.data, e->as.fstring.parts.len,
                              e->as.fstring.parts.cap, phase, e->tok,
                              "fstring parts");
    for (size_t i = 0; i < e->as.fstring.parts.len; ++i) {
      fstring_part_t *part = &e->as.fstring.parts.data[i];
      ny_ast_require(part->kind == NY_FSP_STR || part->kind == NY_FSP_EXPR,
                     phase, e->tok, "fstring part %zu kind out of range: %d", i,
                     (int)part->kind);
      if (part->kind == NY_FSP_EXPR) {
        ny_ast_require(part->as.e != NULL, phase, e->tok,
                       "fstring expr part %zu missing expr", i);
        ny_ast_verify_expr(part->as.e, phase);
      } else {
        ny_ast_require(part->as.s.data != NULL || part->as.s.len == 0, phase,
                       e->tok, "fstring str part %zu missing data", i);
      }
    }
    return;
  case NY_E_INFERRED_MEMBER:
    ny_ast_require(e->as.inferred_member.name && *e->as.inferred_member.name,
                   phase, e->tok, "inferred member missing name");
    return;
  case NY_E_EMBED:
    ny_ast_require(e->as.embed.path && *e->as.embed.path, phase, e->tok,
                   "embed missing path");
    return;
  case NY_E_MATCH:
    ny_ast_require(e->as.match.test != NULL, phase, e->tok,
                   "match missing test");
    ny_ast_verify_expr(e->as.match.test, phase);
    ny_ast_verify_vec_storage(e->as.match.arms.data, e->as.match.arms.len,
                              e->as.match.arms.cap, phase, e->tok,
                              "match arms");
    for (size_t i = 0; i < e->as.match.arms.len; ++i) {
      match_arm_t *arm = &e->as.match.arms.data[i];
      ny_ast_require(arm->patterns.len > 0, phase, e->tok,
                     "match arm %zu missing patterns", i);
      ny_ast_require(arm->conseq != NULL, phase, e->tok,
                     "match arm %zu missing body", i);
      ny_ast_verify_vec_storage(arm->patterns.data, arm->patterns.len,
                                arm->patterns.cap, phase, e->tok,
                                "match patterns");
      for (size_t j = 0; j < arm->patterns.len; ++j) {
        ny_ast_require(arm->patterns.data[j] != NULL, phase, e->tok,
                       "match arm %zu pattern %zu null", i, j);
        ny_ast_verify_expr(arm->patterns.data[j], phase);
      }
      if (arm->guard)
        ny_ast_verify_expr(arm->guard, phase);
      ny_ast_verify_stmt(arm->conseq, phase);
    }
    if (e->as.match.default_conseq)
      ny_ast_verify_stmt(e->as.match.default_conseq, phase);
    return;
  case NY_E_MEMBER:
    ny_ast_require(e->as.member.target != NULL, phase, e->tok,
                   "member missing target");
    ny_ast_require(e->as.member.computed_name ||
                       (e->as.member.name && *e->as.member.name),
                   phase, e->tok, "member missing static name");
    ny_ast_verify_expr(e->as.member.target, phase);
    if (e->as.member.computed_name)
      ny_ast_verify_expr(e->as.member.computed_name, phase);
    return;
  case NY_E_PTR_TYPE:
    ny_ast_require(e->as.ptr_type.target != NULL, phase, e->tok,
                   "ptr type missing target");
    ny_ast_verify_expr(e->as.ptr_type.target, phase);
    return;
  case NY_E_DEREF:
    ny_ast_require(e->as.deref.target != NULL, phase, e->tok,
                   "deref missing target");
    ny_ast_verify_expr(e->as.deref.target, phase);
    return;
  case NY_E_SIZEOF:
    ny_ast_require((e->as.szof.is_type && e->as.szof.type_name) ||
                       (!e->as.szof.is_type && e->as.szof.target != NULL),
                   phase, e->tok, "sizeof missing target/type");
    if (e->as.szof.is_type)
      ny_ast_require(*e->as.szof.type_name, phase, e->tok,
                     "sizeof type is empty");
    if (!e->as.szof.is_type)
      ny_ast_verify_expr(e->as.szof.target, phase);
    return;
  case NY_E_TRY:
    ny_ast_require(e->as.try_expr.target != NULL, phase, e->tok,
                   "try missing target");
    ny_ast_verify_expr(e->as.try_expr.target, phase);
    return;
  case NY_E_QUOTE:
    if (e->as.quote.body)
      ny_ast_verify_stmt(e->as.quote.body, phase);
    if (e->as.quote.expr)
      ny_ast_verify_expr(e->as.quote.expr, phase);
    return;
  case NY_E_SPLICE:
    ny_ast_require(e->as.splice.expr != NULL, phase, e->tok,
                   "splice missing expr");
    ny_ast_verify_expr(e->as.splice.expr, phase);
    return;
  case NY_E_EXISTS:
    ny_ast_require(e->as.exists.var && *e->as.exists.var, phase, e->tok,
                   "exists missing binder");
    ny_ast_require(e->as.exists.body != NULL, phase, e->tok,
                   "exists missing body");
    ny_ast_verify_expr(e->as.exists.body, phase);
    return;
  }
}

static void ny_ast_verify_stmt_list(ny_stmt_list *body, const char *phase,
                                    token_t tok) {
  if (!body)
    return;
  ny_ast_verify_vec_storage(body->data, body->len, body->cap, phase, tok,
                            "stmt list");
  for (size_t i = 0; i < body->len; ++i) {
    ny_ast_require(body->data[i] != NULL, phase, tok, "null stmt at index %zu",
                   i);
    ny_ast_verify_stmt(body->data[i], phase);
  }
}

static void ny_ast_verify_stmt(stmt_t *s, const char *phase) {
  ny_ast_require(s != NULL, phase, (token_t){0}, "null statement");
  if (!s)
    return;
  ny_ast_require(s->kind >= NY_S_BLOCK && s->kind <= NY_S_TRAIT, phase, s->tok,
                 "stmt kind out of range: %d", (int)s->kind);
  ny_ast_verify_vec_storage(s->attributes.data, s->attributes.len,
                            s->attributes.cap, phase, s->tok, "attributes");
  for (size_t i = 0; i < s->attributes.len; ++i) {
    attribute_t *attr = &s->attributes.data[i];
    ny_ast_require(attr->name && *attr->name, phase, attr->tok,
                   "attribute %zu missing name", i);
    ny_ast_verify_expr_list(&attr->args, phase, attr->tok);
  }

  switch (s->kind) {
  case NY_S_BLOCK:
    ny_ast_verify_stmt_list(&s->as.block.body, phase, s->tok);
    return;
  case NY_S_AUG:
    ny_ast_require(s->as.aug.target != NULL, phase, s->tok,
                   "aug assignment missing target");
    ny_ast_require(s->as.aug.rhs != NULL, phase, s->tok,
                   "aug assignment missing value");
    ny_ast_require(s->as.aug.op && *s->as.aug.op, phase, s->tok,
                   "aug assignment missing operator");
    if (s->as.aug.target)
      ny_ast_verify_expr(s->as.aug.target, phase);
    if (s->as.aug.rhs)
      ny_ast_verify_expr(s->as.aug.rhs, phase);
    return;
  case NY_S_USE:
    ny_ast_require(s->as.use.module && *s->as.use.module, phase, s->tok,
                   "use missing module");
    if (s->as.use.alias)
      ny_ast_require(*s->as.use.alias, phase, s->tok, "use alias is empty");
    if (s->as.use.profile)
      ny_ast_require(*s->as.use.profile, phase, s->tok, "use profile is empty");
    ny_ast_verify_use_items(&s->as.use.imports, phase, s->tok);
    ny_ast_require(!s->as.use.import_all || s->as.use.imports.len == 0, phase,
                   s->tok, "use '*' combined with import list");
    ny_ast_require(!s->as.use.alias ||
                       (!s->as.use.import_all && s->as.use.imports.len == 0),
                   phase, s->tok,
                   "module alias combined with import list/star");
    return;
  case NY_S_VAR:
    ny_ast_verify_vec_storage(s->as.var.names.data, s->as.var.names.len,
                              s->as.var.names.cap, phase, s->tok, "var names");
    ny_ast_verify_vec_storage(s->as.var.types.data, s->as.var.types.len,
                              s->as.var.types.cap, phase, s->tok, "var types");
    ny_ast_verify_vec_storage(s->as.var.exprs.data, s->as.var.exprs.len,
                              s->as.var.exprs.cap, phase, s->tok, "var exprs");
    ny_ast_require(s->as.var.names.len > 0, phase, s->tok, "var missing names");
    ny_ast_require(s->as.var.types.len == 0 || s->as.var.types.len == 1 ||
                       s->as.var.types.len == s->as.var.names.len,
                   phase, s->tok, "var type arity mismatch names=%zu types=%zu",
                   s->as.var.names.len, s->as.var.types.len);
    for (size_t i = 0; i < s->as.var.names.len; ++i) {
      ny_ast_require(s->as.var.names.data[i] && *s->as.var.names.data[i], phase,
                     s->tok, "var binding %zu missing name", i);
      if (i < s->as.var.types.len)
        ny_ast_require(!s->as.var.types.data[i] || *s->as.var.types.data[i],
                       phase, s->tok, "var binding %zu has empty type", i);
    }
    ny_ast_verify_expr_list((ny_expr_list *)&s->as.var.exprs, phase, s->tok);
    return;
  case NY_S_EXPR:
    ny_ast_require(s->as.expr.expr != NULL, phase, s->tok,
                   "expr stmt missing expr");
    ny_ast_verify_expr(s->as.expr.expr, phase);
    return;
  case NY_S_IF:
    ny_ast_require(s->as.iff.test && s->as.iff.conseq, phase, s->tok,
                   "if missing test/body");
    if (s->as.iff.init)
      ny_ast_verify_stmt(s->as.iff.init, phase);
    ny_ast_verify_expr(s->as.iff.test, phase);
    ny_ast_verify_stmt(s->as.iff.conseq, phase);
    if (s->as.iff.alt)
      ny_ast_verify_stmt(s->as.iff.alt, phase);
    return;
  case NY_S_GUARD:
    ny_ast_require(s->as.guard.type_name && *s->as.guard.type_name, phase,
                   s->tok, "guard missing type");
    ny_ast_require(s->as.guard.name && *s->as.guard.name, phase, s->tok,
                   "guard missing name");
    ny_ast_require(s->as.guard.value && s->as.guard.fallback, phase, s->tok,
                   "guard missing value/fallback");
    ny_ast_verify_expr(s->as.guard.value, phase);
    ny_ast_verify_stmt(s->as.guard.fallback, phase);
    return;
  case NY_S_WHILE:
    ny_ast_require(s->as.whl.test && s->as.whl.body, phase, s->tok,
                   "while missing test/body");
    ny_ast_verify_expr(s->as.whl.test, phase);
    ny_ast_verify_stmt(s->as.whl.body, phase);
    if (s->as.whl.update)
      ny_ast_verify_stmt(s->as.whl.update, phase);
    if (s->as.whl.init)
      ny_ast_verify_stmt(s->as.whl.init, phase);
    return;
  case NY_S_FOR:
    ny_ast_require(s->as.fr.body != NULL, phase, s->tok, "for missing body");
    if (s->as.fr.iterable) {
      ny_ast_require(s->as.fr.iter_var && *s->as.fr.iter_var, phase, s->tok,
                     "iterator for missing iter var");
      ny_ast_require(!s->as.fr.init && !s->as.fr.cond && !s->as.fr.update,
                     phase, s->tok, "iterator for has c-style fields");
      if (s->as.fr.iter_index_var)
        ny_ast_require(*s->as.fr.iter_index_var, phase, s->tok,
                       "iterator for has empty index var");
      ny_ast_verify_expr(s->as.fr.iterable, phase);
    } else {
      ny_ast_require(!s->as.fr.iter_var, phase, s->tok,
                     "header-style for has iter var");
      ny_ast_require(!s->as.fr.iter_index_var, phase, s->tok,
                     "header-style for has index var");
      ny_ast_require(s->as.fr.init && s->as.fr.cond, phase, s->tok,
                     "header-style for missing init/cond");
      ny_ast_verify_stmt(s->as.fr.init, phase);
      ny_ast_verify_expr(s->as.fr.cond, phase);
      if (s->as.fr.update)
        ny_ast_verify_stmt(s->as.fr.update, phase);
    }
    ny_ast_verify_stmt(s->as.fr.body, phase);
    return;
  case NY_S_TRY:
    ny_ast_require(s->as.tr.body && s->as.tr.handler, phase, s->tok,
                   "try missing body/handler");
    if (s->as.tr.err)
      ny_ast_require(*s->as.tr.err, phase, s->tok,
                     "try handler error name is empty");
    ny_ast_verify_stmt(s->as.tr.body, phase);
    ny_ast_verify_stmt(s->as.tr.handler, phase);
    return;
  case NY_S_FUNC:
    ny_ast_require(s->as.fn.name && *s->as.fn.name, phase, s->tok,
                   "fn missing name");
    ny_ast_require(s->as.fn.body != NULL || s->as.fn.is_extern ||
                       g_ast_verify_trait_depth > 0,
                   phase, s->tok, "fn missing body");
    if (s->as.fn.return_type)
      ny_ast_require(*s->as.fn.return_type, phase, s->tok,
                     "fn has empty return type");
    if (s->as.fn.link_name)
      ny_ast_require(*s->as.fn.link_name, phase, s->tok,
                     "fn has empty link name");
    ny_ast_verify_params(&s->as.fn.params, phase, s->tok, "fn");
    if (s->as.fn.body)
      ny_ast_verify_stmt(s->as.fn.body, phase);
    if (s->as.fn.requires_cond)
      ny_ast_verify_expr(s->as.fn.requires_cond, phase);
    if (s->as.fn.decreases_expr)
      ny_ast_verify_expr(s->as.fn.decreases_expr, phase);
    return;
  case NY_S_LEMMA:
    ny_ast_require(s->as.lemma.name && *s->as.lemma.name, phase, s->tok,
                   "lemma missing name");
    ny_ast_require(s->as.lemma.proposition != NULL, phase, s->tok,
                   "lemma missing proposition");
    ny_ast_verify_params(&s->as.lemma.params, phase, s->tok, "lemma");
    ny_ast_verify_expr(s->as.lemma.proposition, phase);
    return;
  case NY_S_EXTERN:
    ny_ast_require(s->as.ext.name && *s->as.ext.name, phase, s->tok,
                   "extern missing name");
    if (s->as.ext.return_type)
      ny_ast_require(*s->as.ext.return_type, phase, s->tok,
                     "extern has empty return type");
    if (s->as.ext.link_name)
      ny_ast_require(*s->as.ext.link_name, phase, s->tok,
                     "extern has empty link name");
    ny_ast_verify_params(&s->as.ext.params, phase, s->tok, "extern");
    return;
  case NY_S_LINK:
    ny_ast_require(s->as.link.lib && *s->as.link.lib, phase, s->tok,
                   "link missing lib");
    return;
  case NY_S_RETURN:
    if (s->as.ret.value)
      ny_ast_verify_expr(s->as.ret.value, phase);
    return;
  case NY_S_LABEL:
    ny_ast_require(s->as.label.name && *s->as.label.name, phase, s->tok,
                   "label missing name");
    return;
  case NY_S_DEFER:
    ny_ast_require(s->as.de.body != NULL, phase, s->tok, "defer missing body");
    ny_ast_verify_stmt(s->as.de.body, phase);
    return;
  case NY_S_GOTO:
    ny_ast_require(s->as.go.name && *s->as.go.name, phase, s->tok,
                   "goto missing target");
    return;
  case NY_S_BREAK:
  case NY_S_CONTINUE:
    return;
  case NY_S_LAYOUT:
    ny_ast_require(s->as.layout.name && *s->as.layout.name, phase, s->tok,
                   "layout missing name");
    ny_ast_verify_layout_fields(&s->as.layout.fields, phase, s->tok);
    ny_ast_verify_stmt_list(&s->as.layout.methods, phase, s->tok);
    return;
  case NY_S_MATCH:
    ny_ast_require(s->as.match.test != NULL, phase, s->tok,
                   "match stmt missing test");
    ny_ast_verify_expr(s->as.match.test, phase);
    ny_ast_verify_vec_storage(s->as.match.arms.data, s->as.match.arms.len,
                              s->as.match.arms.cap, phase, s->tok,
                              "match stmt arms");
    for (size_t i = 0; i < s->as.match.arms.len; ++i) {
      match_arm_t *arm = &s->as.match.arms.data[i];
      ny_ast_require(arm->patterns.len > 0 && arm->conseq != NULL, phase,
                     s->tok, "match stmt arm %zu incomplete", i);
      ny_ast_verify_vec_storage(arm->patterns.data, arm->patterns.len,
                                arm->patterns.cap, phase, s->tok,
                                "match stmt patterns");
      for (size_t j = 0; j < arm->patterns.len; ++j) {
        ny_ast_require(arm->patterns.data[j] != NULL, phase, s->tok,
                       "match stmt arm %zu pattern %zu null", i, j);
        ny_ast_verify_expr(arm->patterns.data[j], phase);
      }
      if (arm->guard)
        ny_ast_verify_expr(arm->guard, phase);
      ny_ast_verify_stmt(arm->conseq, phase);
    }
    if (s->as.match.default_conseq)
      ny_ast_verify_stmt(s->as.match.default_conseq, phase);
    return;
  case NY_S_MODULE:
    ny_ast_require(s->as.module.name && *s->as.module.name, phase, s->tok,
                   "module missing name");
    if (s->as.module.path)
      ny_ast_require(*s->as.module.path, phase, s->tok,
                     "module has empty path");
    ny_ast_verify_stmt_list(&s->as.module.body, phase, s->tok);
    return;
  case NY_S_EXPORT:
    ny_ast_verify_export_names(&s->as.exprt, phase, s->tok);
    ny_ast_require(s->as.exprt.names.len > 0, phase, s->tok,
                   "export missing names");
    return;
  case NY_S_STRUCT:
    ny_ast_require(s->as.struc.name && *s->as.struc.name, phase, s->tok,
                   "struct missing name");
    ny_ast_verify_layout_fields(&s->as.struc.fields, phase, s->tok);
    ny_ast_verify_stmt_list(&s->as.struc.methods, phase, s->tok);
    return;
  case NY_S_ENUM:
    ny_ast_require(s->as.enu.name && *s->as.enu.name, phase, s->tok,
                   "enum missing name");
    ny_ast_verify_type_params(&s->as.enu.type_params, phase, s->tok, "enum");
    ny_ast_verify_vec_storage(s->as.enu.items.data, s->as.enu.items.len,
                              s->as.enu.items.cap, phase, s->tok, "enum items");
    for (size_t i = 0; i < s->as.enu.items.len; ++i) {
      ny_ast_require(s->as.enu.items.data[i].name &&
                         *s->as.enu.items.data[i].name,
                     phase, s->tok, "enum item %zu missing name", i);
      ny_ast_verify_enum_fields(&s->as.enu.items.data[i].fields, phase, s->tok);
      if (s->as.enu.items.data[i].value)
        ny_ast_verify_expr(s->as.enu.items.data[i].value, phase);
    }
    return;
  case NY_S_MACRO:
    ny_ast_require(s->as.macro.name && *s->as.macro.name && s->as.macro.body,
                   phase, s->tok, "macro missing name/body");
    ny_ast_verify_expr_list(&s->as.macro.args, phase, s->tok);
    ny_ast_verify_stmt(s->as.macro.body, phase);
    return;
  case NY_S_INCLUDE:
    ny_ast_require(s->as.inc.path && *s->as.inc.path, phase, s->tok,
                   "include missing path");
    return;
  case NY_S_DEFINE:
    ny_ast_require(s->as.def.name && *s->as.def.name, phase, s->tok,
                   "define missing name");
    return;
  case NY_S_OPERATOR:
    ny_ast_require(s->as.oper.op && *s->as.oper.op, phase, s->tok,
                   "operator missing op");
    ny_ast_require(s->as.oper.target && *s->as.oper.target, phase, s->tok,
                   "operator missing target");
    if (s->as.oper.left_type)
      ny_ast_require(*s->as.oper.left_type, phase, s->tok,
                     "operator has empty left type");
    if (s->as.oper.right_type)
      ny_ast_require(*s->as.oper.right_type, phase, s->tok,
                     "operator has empty right type");
    if (s->as.oper.return_type)
      ny_ast_require(*s->as.oper.return_type, phase, s->tok,
                     "operator has empty return type");
    return;
  case NY_S_IMPL:
    ny_ast_require(s->as.impl.type_name && *s->as.impl.type_name, phase, s->tok,
                   "impl missing type");
    ny_ast_verify_stmt_list(&s->as.impl.methods, phase, s->tok);
    ny_ast_verify_expr_list(&s->as.impl.laws, phase, s->tok);
    return;
  case NY_S_REFINE:
    ny_ast_require(s->as.refine.name && *s->as.refine.name, phase, s->tok,
                   "refine missing name");
    ny_ast_require(s->as.refine.base_type && *s->as.refine.base_type, phase,
                   s->tok, "refine missing base type");
    ny_ast_require(s->as.refine.param && *s->as.refine.param, phase, s->tok,
                   "refine missing param");
    ny_ast_require(s->as.refine.predicate != NULL, phase, s->tok,
                   "refine missing predicate");
    ny_ast_verify_expr(s->as.refine.predicate, phase);
    return;
  case NY_S_TRAIT:
    ny_ast_require(s->as.trait.name && *s->as.trait.name, phase, s->tok,
                   "trait missing name");
    g_ast_verify_trait_depth++;
    ny_ast_verify_stmt_list(&s->as.trait.methods, phase, s->tok);
    g_ast_verify_trait_depth--;
    return;
  }
}

void ny_ast_verify_program(program_t *prog, const char *phase) {
  if (!ny_compiler_asserts_enabled())
    return;
  ny_ast_require(prog != NULL, phase, (token_t){0}, "null program");
  if (!prog)
    return;
  ny_ast_verify_vec_storage(prog->body.data, prog->body.len, prog->body.cap,
                            phase, (token_t){0}, "program body");
  for (size_t i = 0; i < prog->body.len; ++i) {
    ny_ast_require(prog->body.data[i] != NULL, phase, (token_t){0},
                   "null top-level stmt %zu", i);
    ny_ast_verify_stmt(prog->body.data[i], phase);
  }
}

#include "code/lang/ny/parser/json.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct json_writer_t json_writer_t;
static void dump_expr(expr_t *e, json_writer_t *out);
static void dump_stmt(stmt_t *s, json_writer_t *out);
static void dump_expr_raw(expr_t *e, json_writer_t *out);
static void dump_stmt_raw(stmt_t *s, json_writer_t *out);
static size_t ny_src_line_count(const char *start, const char *end,
                                size_t fallback);

static void append(char **buf, size_t *len, size_t *cap, const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(NULL, 0, fmt, ap);
  va_end(ap);
  if (*len + n + 1 > *cap) {
    *cap = (*len + n + 1) * 2;
    *buf = (char *)(uintptr_t)rt_realloc((int64_t)(uintptr_t)*buf, *cap);
  }
  va_start(ap, fmt);
  vsnprintf(*buf + *len, n + 1, fmt, ap);
  va_end(ap);
  *len += n;
}

static void append_json_str(char **buf, size_t *len, size_t *cap,
                            const char *s) {
  append(buf, len, cap, "\"");
  if (s) {
    for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
      char escaped[7];
      (void)ny_json_escape_byte(*p, escaped);
      append(buf, len, cap, "%s", escaped);
    }
  }
  append(buf, len, cap, "\"");
}

typedef struct json_writer_t {
  char *buf;
  size_t len;
  size_t cap;
  bool include_origin;
} json_writer_t;

static void json_writer_init(json_writer_t *j, size_t cap) {
  j->len = 0;
  j->cap = cap ? cap : 256;
  j->include_origin = false;
  j->buf = (char *)(uintptr_t)rt_malloc(j->cap);
  if (!j->buf) {
    fprintf(stderr, "oom\n");
    exit(1);
  }
  j->buf[0] = '\0';
}

static char *json_writer_take(json_writer_t *j) { return j->buf; }

static void json_append(json_writer_t *j, const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(NULL, 0, fmt, ap);
  va_end(ap);
  if (n < 0)
    return;
  if (j->len + (size_t)n + 1 > j->cap) {
    j->cap = (j->len + (size_t)n + 1) * 2;
    j->buf = (char *)(uintptr_t)rt_realloc((int64_t)(uintptr_t)j->buf, j->cap);
    if (!j->buf) {
      fprintf(stderr, "oom\n");
      exit(1);
    }
  }
  va_start(ap, fmt);
  vsnprintf(j->buf + j->len, (size_t)n + 1, fmt, ap);
  va_end(ap);
  j->len += (size_t)n;
}

static void json_string_n(json_writer_t *j, const char *s, size_t len) {
  json_append(j, "\"");
  if (s) {
    for (size_t i = 0; i < len; ++i) {
      char escaped[7];
      (void)ny_json_escape_byte((unsigned char)s[i], escaped);
      json_append(j, "%s", escaped);
    }
  }
  json_append(j, "\"");
}

static void json_string(json_writer_t *j, const char *s) {
  json_string_n(j, s, s ? strlen(s) : 0);
}

static size_t json_encoded_string_len(const char *s) {
  size_t len = 2;
  for (const unsigned char *p = (const unsigned char *)(s ? s : ""); *p; ++p) {
    char escaped[7];
    len += ny_json_escape_byte(*p, escaped);
  }
  return len;
}

static char *json_write_string(char *dst, const char *s) {
  *dst++ = '"';
  for (const unsigned char *p = (const unsigned char *)(s ? s : ""); *p; ++p) {
    char escaped[7];
    size_t n = ny_json_escape_byte(*p, escaped);
    memcpy(dst, escaped, n);
    dst += n;
  }
  *dst++ = '"';
  return dst;
}

static void json_add_node_origin(json_writer_t *out, size_t start, token_t tok,
                                 const char *key) {
  if (!out->include_origin || start >= out->len || out->buf[start] != '{' ||
      out->buf[out->len - 1] != '}')
    return;
  /*
   * Each raw syntax-node serializer ends at its own closing brace, even
   * though its recursively emitted children already have their origins.
   */
  size_t close = out->len - 1;

  const char *file = tok.filename ? tok.filename : "";
  char suffix[96];
  int suffix_len = snprintf(suffix, sizeof(suffix),
                            ",\"line\":%d,\"column\":%d}", tok.line, tok.col);
  if (suffix_len < 0 || (size_t)suffix_len >= sizeof(suffix))
    return;
  char prefix[96];
  int prefix_size = snprintf(prefix, sizeof(prefix), "\"%s\":{\"file\":", key);
  if (prefix_size < 0 || (size_t)prefix_size >= sizeof(prefix))
    return;
  size_t prefix_len = (size_t)prefix_size;
  size_t file_len = json_encoded_string_len(file);
  size_t add_len = 1 + prefix_len + file_len + (size_t)suffix_len;
  if (out->len + add_len + 1 > out->cap) {
    size_t cap = (out->len + add_len + 1) * 2;
    out->buf = (char *)(uintptr_t)rt_realloc((int64_t)(uintptr_t)out->buf, cap);
    if (!out->buf) {
      fprintf(stderr, "oom\n");
      exit(1);
    }
    out->cap = cap;
  }
  memmove(out->buf + close + add_len, out->buf + close, out->len - close + 1);
  char *dst = out->buf + close;
  *dst++ = ',';
  memcpy(dst, prefix, prefix_len);
  dst += prefix_len;
  dst = json_write_string(dst, file);
  memcpy(dst, suffix, (size_t)suffix_len);
  out->len += add_len;
}

static void dump_expr(expr_t *e, json_writer_t *out) {
  size_t start = out->len;
  dump_expr_raw(e, out);
  if (e) {
    json_add_node_origin(out, start, e->tok, "source_origin");
    if (e->expansion_origin)
      json_add_node_origin(out, start, *e->expansion_origin,
                           "expansion_origin");
  }
}

static void dump_stmt_attributes(stmt_t *s, json_writer_t *out,
                                 const char *field_name) {
  json_append(out, ",");
  json_string(out, field_name);
  json_append(out, ":[");
  for (size_t i = 0; i < s->attributes.len; ++i) {
    attribute_t *attribute = &s->attributes.data[i];
    if (i)
      json_append(out, ",");
    size_t attr_start = out->len;
    json_append(out, "{\"name\":");
    json_string(out, attribute->name ? attribute->name : "");
    json_append(out, ",\"args\":[");
    for (size_t j = 0; j < attribute->args.len; ++j) {
      if (j)
        json_append(out, ",");
      dump_expr(attribute->args.data[j], out);
    }
    json_append(out, "]}");
    if (out->include_origin)
      json_add_node_origin(out, attr_start, attribute->tok, "source_origin");
    if (out->include_origin && s->expansion_origin)
      json_add_node_origin(out, attr_start, *s->expansion_origin,
                           "expansion_origin");
  }
  json_append(out, "]");
}

static void dump_stmt(stmt_t *s, json_writer_t *out) {
  size_t start = out->len;
  dump_stmt_raw(s, out);
  if (s) {
    if ((out->include_origin || s->attributes.len > 0) && out->len > start &&
        out->buf[start] == '{' && out->buf[out->len - 1] == '}') {
      --out->len;
      out->buf[out->len] = '\0';
      if (out->include_origin)
        json_append(out, ",\"syntax_ctx\":%u", (unsigned)s->syntax_ctx);
      /*
       * Keep the legacy record's public shape while carrying decorator
       * metadata for code_has_attribute, which also accepts legacy records.
       */
      dump_stmt_attributes(s, out,
                           out->include_origin ? "attributes" : "_attributes");
      if (out->include_origin && s->kind == NY_S_VAR) {
        json_append(
            out,
            ",\"is_decl\":%s,\"is_mut\":%s,\"is_destructure\":%s,\"types\":[",
            s->as.var.is_decl ? "true" : "false",
            s->as.var.is_mut ? "true" : "false",
            s->as.var.is_destructure ? "true" : "false");
        for (size_t i = 0; i < s->as.var.types.len; ++i) {
          if (i)
            json_append(out, ",");
          if (s->as.var.types.data[i])
            json_string(out, s->as.var.types.data[i]);
          else
            json_append(out, "null");
        }
        json_append(out, "]");
      }
      if (out->include_origin && s->kind == NY_S_FUNC) {
        json_append(out, ",\"requires\":");
        dump_expr(s->as.fn.requires_cond, out);
        json_append(out, ",\"decreases\":");
        dump_expr(s->as.fn.decreases_expr, out);
        json_append(out, ",\"doc\":");
        if (s->as.fn.doc)
          json_string(out, s->as.fn.doc);
        else
          json_append(out, "null");
      }
      if (out->include_origin && s->kind == NY_S_USE) {
        json_append(out, ",\"is_local\":%s,\"import_all\":%s,\"imports\":[",
                    s->as.use.is_local ? "true" : "false",
                    s->as.use.import_all ? "true" : "false");
        for (size_t i = 0; i < s->as.use.imports.len; ++i) {
          use_item_t *item = &s->as.use.imports.data[i];
          if (i)
            json_append(out, ",");
          size_t item_start = out->len;
          json_append(out, "{\"name\":");
          json_string(out, item->name ? item->name : "");
          json_append(out, ",\"alias\":");
          if (item->alias)
            json_string(out, item->alias);
          else
            json_append(out, "null");
          json_append(out, "}");
          if (item->alias_tok.filename)
            json_add_node_origin(out, item_start, item->alias_tok,
                                 "alias_source_origin");
          if (item->alias_expansion_origin)
            json_add_node_origin(out, item_start, *item->alias_expansion_origin,
                                 "alias_expansion_origin");
          if (item->tok.filename)
            json_add_node_origin(out, item_start, item->tok, "source_origin");
          if (item->expansion_origin)
            json_add_node_origin(out, item_start, *item->expansion_origin,
                                 "expansion_origin");
        }
        json_append(out, "]");
      }
      json_append(out, "}");
    }
    json_add_node_origin(out, start, s->tok, "source_origin");
    if (s->expansion_origin)
      json_add_node_origin(out, start, *s->expansion_origin,
                           "expansion_origin");
  }
}

static void dump_params(ny_param_list *params, json_writer_t *out) {
  json_append(out, "[");
  for (size_t i = 0; params && i < params->len; ++i) {
    param_t *p = &params->data[i];
    size_t start = out->len;
    json_append(out, "{\"name\":");
    json_string(out, p->name ? p->name : "");
    if (p->type) {
      json_append(out, ",\"type\":");
      json_string(out, p->type);
    }
    if (p->def) {
      json_append(out, ",\"default\":");
      dump_expr(p->def, out);
    }
    if (out->include_origin)
      json_append(out, ",\"syntax_ctx\":%u", (unsigned)p->syntax_ctx);
    json_append(out, "}");
    if (p->tok.filename)
      json_add_node_origin(out, start, p->tok, "source_origin");
    if (p->expansion_origin)
      json_add_node_origin(out, start, *p->expansion_origin,
                           "expansion_origin");
    if (i + 1 < params->len)
      json_append(out, ",");
  }
  json_append(out, "]");
}

static void dump_layout_fields(ny_layout_field_list *fields,
                               json_writer_t *out) {
  json_append(out, "[");
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *field = &fields->data[i];
    if (i)
      json_append(out, ",");
    size_t start = out->len;
    json_append(out, "{\"name\":");
    json_string(out, field->name ? field->name : "");
    json_append(out, ",\"type\":");
    json_string(out, field->type_name ? field->type_name : "");
    json_append(out, ",\"width\":%d", field->width);
    if (out->include_origin) {
      json_append(out, ",\"is_array\":%s,\"array_len\":",
                  field->is_array ? "true" : "false");
      dump_expr(field->array_len, out);
      json_append(out, ",\"default\":");
      dump_expr(field->default_value, out);
      json_append(out, ",\"default_src\":");
      if (field->default_src)
        json_string(out, field->default_src);
      else
        json_append(out, "null");
    }
    json_append(out, "}");
    if (out->include_origin) {
      json_add_node_origin(out, start, field->tok, "source_origin");
      if (field->expansion_origin)
        json_add_node_origin(out, start, *field->expansion_origin,
                             "expansion_origin");
    }
  }
  json_append(out, "]");
}

static void dump_methods(ny_stmt_list *methods, json_writer_t *out) {
  json_append(out, "[");
  for (size_t i = 0; i < methods->len; ++i) {
    if (i)
      json_append(out, ",");
    dump_stmt(methods->data[i], out);
  }
  json_append(out, "]");
}

static void dump_literal(literal_t *l, json_writer_t *out) {
  const char *hint = NULL;
  switch (l->hint) {
  case NY_LIT_HINT_I8:
    hint = "i8";
    break;
  case NY_LIT_HINT_I16:
    hint = "i16";
    break;
  case NY_LIT_HINT_I32:
    hint = "i32";
    break;
  case NY_LIT_HINT_I64:
    hint = "i64";
    break;
  case NY_LIT_HINT_U8:
    hint = "u8";
    break;
  case NY_LIT_HINT_U16:
    hint = "u16";
    break;
  case NY_LIT_HINT_U32:
    hint = "u32";
    break;
  case NY_LIT_HINT_U64:
    hint = "u64";
    break;
  case NY_LIT_HINT_F32:
    hint = "f32";
    break;
  case NY_LIT_HINT_F64:
    hint = "f64";
    break;
  case NY_LIT_HINT_F128:
    hint = "f128";
    break;
  case NY_LIT_HINT_NONE:
  default:
    hint = NULL;
    break;
  }
  json_append(out, "{\"type\":\"literal\",\"kind\":");
  switch (l->kind) {
  case NY_LIT_INT:
    if (l->integer_outside_i64) {
      json_append(out, "\"int\"");
      if (hint)
        json_append(out, ",\"hint\":\"%s\"", hint);
      /*
       * The saturated parser payload is not the literal value. Expose
       * its source spelling explicitly rather than manufacturing a number.
       */
      json_append(
          out,
          ",\"value\":null,\"integer_outside_i64\":true,\"numeric_text\":");
      json_string(out, l->numeric_text ? l->numeric_text : "");
      json_append(out, "}");
      break;
    }
    if (hint)
      json_append(out, "\"int\",\"hint\":\"%s\",\"value\":%" PRId64 "}", hint,
                  l->as.i);
    else
      json_append(out, "\"int\",\"value\":%" PRId64 "}", l->as.i);
    break;
  case NY_LIT_FLOAT:
    if (hint)
      json_append(out, "\"float\",\"hint\":\"%s\",\"value\":%.17g}", hint,
                  l->as.f);
    else
      json_append(out, "\"float\",\"value\":%.17g}", l->as.f);
    break;
  case NY_LIT_BOOL:
    if (hint)
      json_append(out, "\"bool\",\"hint\":\"%s\",\"value\":%s}", hint,
                  l->as.b ? "true" : "false");
    else
      json_append(out, "\"bool\",\"value\":%s}", l->as.b ? "true" : "false");
    break;
  case NY_LIT_STR:
    if (hint)
      json_append(out, "\"string\",\"hint\":\"%s\",\"value\":", hint);
    else
      json_append(out, "\"string\",\"value\":");
    json_string_n(out, l->as.s.data, l->as.s.len);
    json_append(out, "}");
    break;
  }
}

static const char *ast_code_stmt_category(const stmt_t *stmt) {
  if (!stmt)
    return "invalid";
  switch (stmt->kind) {
  case NY_S_USE:
  case NY_S_FUNC:
  case NY_S_LEMMA:
  case NY_S_EXTERN:
  case NY_S_LINK:
  case NY_S_LAYOUT:
  case NY_S_MODULE:
  case NY_S_EXPORT:
  case NY_S_STRUCT:
  case NY_S_ENUM:
  case NY_S_MACRO:
  case NY_S_INCLUDE:
  case NY_S_DEFINE:
  case NY_S_OPERATOR:
  case NY_S_IMPL:
  case NY_S_REFINE:
  case NY_S_TRAIT:
    return "decl";
  case NY_S_VAR:
    return stmt->as.var.is_decl ? "decl" : "stmt";
  case NY_S_EXPR:
    if (stmt->as.expr.expr && stmt->as.expr.expr->kind == NY_E_BINARY &&
        stmt->as.expr.expr->as.binary.op &&
        strcmp(stmt->as.expr.expr->as.binary.op, "=") == 0)
      return "stmt";
    return "expr";
  case NY_S_BLOCK:
  case NY_S_IF:
  case NY_S_GUARD:
  case NY_S_WHILE:
  case NY_S_FOR:
  case NY_S_TRY:
  case NY_S_RETURN:
  case NY_S_LABEL:
  case NY_S_DEFER:
  case NY_S_GOTO:
  case NY_S_BREAK:
  case NY_S_CONTINUE:
  case NY_S_MATCH:
  case NY_S_AUG:
    return "stmt";
  }
  return "invalid";
}

static const char *ast_quote_code_category(const expr_t *quote) {
  if (!quote || quote->kind != NY_E_QUOTE)
    return "invalid";
  if (quote->as.quote.expr)
    return "expr";
  const stmt_t *body = quote->as.quote.body;
  if (!body)
    return "invalid";
  if (body->kind != NY_S_BLOCK)
    return ast_code_stmt_category(body);
  if (body->as.block.body.len == 0)
    return "empty";
  if (body->as.block.body.len == 1) {
    const stmt_t *only = body->as.block.body.data[0];
    const char *category = ast_code_stmt_category(only);
    if (category && strcmp(category, "expr") == 0)
      return "expr";
  }
  const char *category = ast_code_stmt_category(body->as.block.body.data[0]);
  for (size_t i = 1; i < body->as.block.body.len; ++i) {
    if (strcmp(category, ast_code_stmt_category(body->as.block.body.data[i])) !=
        0)
      return "mixed";
  }
  return category;
}

static void dump_expr_raw(expr_t *e, json_writer_t *out) {
  if (!e) {
    json_append(out, "null");
    return;
  }
  switch (e->kind) {
  case NY_E_IDENT:
    json_append(out, "{\"type\":\"ident\",\"name\":\"%s\",\"syntax_ctx\":%u}",
                e->as.ident.name, (unsigned)e->as.ident.syntax_ctx);
    break;
  case NY_E_LITERAL:
    dump_literal(&e->as.literal, out);
    break;
  case NY_E_UNARY:
    json_append(out,
                "{\"type\":\"unary\",\"op\":\"%s\",\"right\":", e->as.unary.op);
    dump_expr(e->as.unary.right, out);
    json_append(out, "}");
    break;
  case NY_E_BINARY:
    json_append(
        out, "{\"type\":\"binary\",\"op\":\"%s\",\"left\":", e->as.binary.op);
    dump_expr(e->as.binary.left, out);
    json_append(out, ",\"right\":");
    dump_expr(e->as.binary.right, out);
    json_append(out, "}");
    break;
  case NY_E_LOGICAL:
    json_append(
        out, "{\"type\":\"logical\",\"op\":\"%s\",\"left\":", e->as.logical.op);
    dump_expr(e->as.logical.left, out);
    json_append(out, ",\"right\":");
    dump_expr(e->as.logical.right, out);
    json_append(out, "}");
    break;
  case NY_E_TERNARY:
    json_append(out, "{\"type\":\"ternary\",\"cond\":");
    dump_expr(e->as.ternary.cond, out);
    json_append(out, ",\"then\":");
    dump_expr(e->as.ternary.true_expr, out);
    json_append(out, ",\"else\":");
    dump_expr(e->as.ternary.false_expr, out);
    json_append(out, "}");
    break;
  case NY_E_CALL:
    json_append(out, "{\"type\":\"call\",\"callee\":");
    dump_expr(e->as.call.callee, out);
    json_append(out, ",\"args\":[");
    for (size_t i = 0; i < e->as.call.args.len; ++i) {
      if (e->as.call.args.data[i].name) {
        json_append(out, "{\"name\":");
        json_string(out, e->as.call.args.data[i].name);
        json_append(out, ",\"value\":");
      }
      dump_expr(e->as.call.args.data[i].val, out);
      if (e->as.call.args.data[i].name)
        json_append(out, "}");
      if (i < e->as.call.args.len - 1)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_E_MEMCALL:
    json_append(out, "{\"type\":\"memcall\",\"target\":");
    dump_expr(e->as.memcall.target, out);
    json_append(out, ",\"name\":\"%s\",\"args\":[", e->as.memcall.name);
    for (size_t i = 0; i < e->as.memcall.args.len; ++i) {
      if (e->as.memcall.args.data[i].name) {
        json_append(out, "{\"name\":");
        json_string(out, e->as.memcall.args.data[i].name);
        json_append(out, ",\"value\":");
      }
      dump_expr(e->as.memcall.args.data[i].val, out);
      if (e->as.memcall.args.data[i].name)
        json_append(out, "}");
      if (i < e->as.memcall.args.len - 1)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_E_INDEX:
    json_append(out, "{\"type\":\"index\",\"target\":");
    dump_expr(e->as.index.target, out);
    json_append(out, ",\"start\":");
    dump_expr(e->as.index.start, out);
    json_append(out, ",\"stop\":");
    dump_expr(e->as.index.stop, out);
    json_append(out, ",\"step\":");
    dump_expr(e->as.index.step, out);
    json_append(out, "}");
    break;
  case NY_E_LAMBDA:
  case NY_E_FN:
    json_append(out, "{\"type\":\"%s\",\"return\":",
                e->kind == NY_E_FN ? "fn" : "lambda");
    json_string(out, e->as.lambda.return_type ? e->as.lambda.return_type : "");
    json_append(out, ",\"params\":");
    dump_params(&e->as.lambda.params, out);
    json_append(out, ",\"variadic\":%s,\"body\":",
                e->as.lambda.is_variadic ? "true" : "false");
    dump_stmt(e->as.lambda.body, out);
    json_append(out, "}");
    break;
  case NY_E_LIST:
  case NY_E_TUPLE:
  case NY_E_SET:
    json_append(out, "{\"type\":\"%s\",\"elements\":[",
                e->kind == NY_E_LIST
                    ? "list"
                    : (e->kind == NY_E_TUPLE ? "tuple" : "set"));
    for (size_t i = 0; i < e->as.list_like.len; ++i) {
      dump_expr(e->as.list_like.data[i], out);
      if (i < e->as.list_like.len - 1)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_E_DICT:
    json_append(out, "{\"type\":\"dict\",\"pairs\":[");
    for (size_t i = 0; i < e->as.dict.pairs.len; ++i) {
      json_append(out, "{\"key\":");
      dump_expr(e->as.dict.pairs.data[i].key, out);
      json_append(out, ",\"value\":");
      dump_expr(e->as.dict.pairs.data[i].value, out);
      json_append(out, "}");
      if (i < e->as.dict.pairs.len - 1)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_E_ASM:
    json_append(out, "{\"type\":\"asm\",\"code\":");
    json_string(out, e->as.as_asm.code);
    json_append(out, ",\"constraints\":");
    json_string(out, e->as.as_asm.constraints);
    json_append(out, ",\"args\":[");
    for (size_t i = 0; i < e->as.as_asm.args.len; ++i) {
      dump_expr(e->as.as_asm.args.data[i], out);
      if (i < e->as.as_asm.args.len - 1)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_E_COMPTIME:
    json_append(out, "{\"type\":\"comptime\",\"origin\":\"%s\",\"body\":",
                e->as.comptime_expr.origin == NY_COMPTIME_ORIGIN_HASH_RUN
                    ? "hash_run"
                : e->as.comptime_expr.origin == NY_COMPTIME_ORIGIN_HASH_COMPTIME
                    ? "hash_comptime"
                : e->as.comptime_expr.origin == NY_COMPTIME_ORIGIN_SYNTHETIC
                    ? "synthetic"
                    : "comptime");
    dump_stmt(e->as.comptime_expr.body, out);
    json_append(out, "}");
    break;
  case NY_E_QUOTE:
    json_append(out, "{\"type\":\"quote\",\"syntax_ctx\":%u",
                (unsigned)e->as.quote.syntax_ctx);
    if (out->include_origin) {
      json_append(out, ",\"code_type\":{\"schema\":\"nytrix.code\","
                       "\"version\":1,\"category\":");
      json_string(out, ast_quote_code_category(e));
      json_append(out, "}");
    }
    json_append(out, ",\"body\":");
    dump_stmt(e->as.quote.body, out);
    json_append(out, ",\"expr\":");
    dump_expr(e->as.quote.expr, out);
    json_append(out, "}");
    break;
  case NY_E_EXISTS:
    json_append(out, "{\"type\":\"exists\",\"var\":");
    json_string(out, e->as.exists.var ? e->as.exists.var : "");
    json_append(
        out, ",\"syntax_ctx\":%u,\"body\":", (unsigned)e->as.exists.syntax_ctx);
    dump_expr(e->as.exists.body, out);
    json_append(out, "}");
    break;
  case NY_E_SPLICE:
    json_append(out, "{\"type\":\"splice\",\"syntax_ctx\":%u,\"expr\":",
                (unsigned)e->as.splice.syntax_ctx);
    dump_expr(e->as.splice.expr, out);
    json_append(out, "}");
    break;
  case NY_E_FSTRING:
    json_append(out, "{\"type\":\"fstring\",\"parts\":[");
    for (size_t i = 0; i < e->as.fstring.parts.len; ++i) {
      fstring_part_t *part = &e->as.fstring.parts.data[i];
      if (part->kind == NY_FSP_STR) {
        json_append(out, "{\"kind\":\"str\",\"value\":");
        json_string_n(out, part->as.s.data, part->as.s.len);
        json_append(out, "}");
      } else {
        json_append(out, "{\"kind\":\"expr\",\"value\":");
        dump_expr(part->as.e, out);
        json_append(out, "}");
      }
      if (i + 1 < e->as.fstring.parts.len)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_E_INFERRED_MEMBER:
    json_append(out, "{\"type\":\"inferred_member\",\"name\":");
    json_string(out,
                e->as.inferred_member.name ? e->as.inferred_member.name : "");
    json_append(out, "}");
    break;
  case NY_E_EMBED:
    json_append(out, "{\"type\":\"embed\",\"path\":");
    json_string(out, e->as.embed.path ? e->as.embed.path : "");
    json_append(out, "}");
    break;
  case NY_E_MATCH:
    json_append(out, "{\"type\":\"match\",\"test\":");
    dump_expr(e->as.match.test, out);
    json_append(out, ",\"arms\":[");
    for (size_t i = 0; i < e->as.match.arms.len; ++i) {
      match_arm_t *arm = &e->as.match.arms.data[i];
      json_append(out, "{\"patterns\":[");
      for (size_t j = 0; j < arm->patterns.len; ++j) {
        dump_expr(arm->patterns.data[j], out);
        if (j + 1 < arm->patterns.len)
          json_append(out, ",");
      }
      json_append(out, "],\"guard\":");
      dump_expr(arm->guard, out);
      json_append(out, ",\"conseq\":");
      dump_stmt(arm->conseq, out);
      json_append(out, "}");
      if (i + 1 < e->as.match.arms.len)
        json_append(out, ",");
    }
    json_append(out, "],\"default\":");
    dump_stmt(e->as.match.default_conseq, out);
    json_append(out, "}");
    break;
  case NY_E_MEMBER:
    json_append(out, "{\"type\":\"member\",\"target\":");
    dump_expr(e->as.member.target, out);
    json_append(out, ",\"name\":");
    json_string(out, e->as.member.name ? e->as.member.name : "");
    json_append(out, ",\"computed_name\":");
    dump_expr(e->as.member.computed_name, out);
    json_append(out, "}");
    break;
  case NY_E_PTR_TYPE:
    json_append(out, "{\"type\":\"ptr_type\",\"target\":");
    dump_expr(e->as.ptr_type.target, out);
    json_append(out, "}");
    break;
  case NY_E_DEREF:
    json_append(out, "{\"type\":\"deref\",\"target\":");
    dump_expr(e->as.deref.target, out);
    json_append(out, "}");
    break;
  case NY_E_SIZEOF:
    json_append(out, "{\"type\":\"sizeof\",\"is_type\":%s,\"type_name\":",
                e->as.szof.is_type ? "true" : "false");
    json_string(out, e->as.szof.type_name ? e->as.szof.type_name : "");
    json_append(out, ",\"target\":");
    dump_expr(e->as.szof.target, out);
    json_append(out, "}");
    break;
  case NY_E_TRY:
    json_append(out, "{\"type\":\"try_expr\",\"target\":");
    dump_expr(e->as.try_expr.target, out);
    json_append(out, "}");
    break;
  default:
    json_append(out, "{\"type\":\"unknown\"}");
    break;
  }
}

static void dump_stmt_raw(stmt_t *s, json_writer_t *out) {
  if (!s) {
    json_append(out, "null");
    return;
  }
  switch (s->kind) {
  case NY_S_BLOCK:
    json_append(out, "{\"type\":\"block\",\"body\":[");
    for (size_t i = 0; i < s->as.block.body.len; ++i) {
      dump_stmt(s->as.block.body.data[i], out);
      if (i < s->as.block.body.len - 1)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_S_USE:
    json_append(out, "{\"type\":\"use\",\"module\":\"%s\"", s->as.use.module);
    if (s->as.use.alias) {
      json_append(out, ",\"alias\":\"%s\"", s->as.use.alias);
    }
    if (s->as.use.profile) {
      json_append(out, ",\"profile\":\"%s\"", s->as.use.profile);
    }
    if (s->as.use.is_local) {
      json_append(out, ",\"local\":true");
    }
    json_append(out, "}");
    break;
  case NY_S_VAR:
    json_append(out, "{\"type\":\"var\",\"names\":[");
    for (size_t i = 0; i < s->as.var.names.len; ++i) {
      json_append(out, "\"%s\"", s->as.var.names.data[i]);
      if (i < s->as.var.names.len - 1)
        json_append(out, ",");
    }
    json_append(out, "],\"types\":[");
    for (size_t i = 0; i < s->as.var.types.len; ++i) {
      if (i)
        json_append(out, ",");
      if (s->as.var.types.data[i])
        json_string(out, s->as.var.types.data[i]);
      else
        json_append(out, "null");
    }
    json_append(out, "],\"del\":%s,\"exprs\":[",
                s->as.var.is_del ? "true" : "false");
    for (size_t i = 0; i < s->as.var.exprs.len; ++i) {
      dump_expr(s->as.var.exprs.data[i], out);
      if (i < s->as.var.exprs.len - 1)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_S_EXPR:
    json_append(out, "{\"type\":\"expr_stmt\",\"expr_t\":");
    dump_expr(s->as.expr.expr, out);
    json_append(out, "}");
    break;
  case NY_S_IF:
    json_append(out, "{\"type\":\"if\"");
    if (s->as.iff.init) {
      json_append(out, ",\"init\":");
      dump_stmt(s->as.iff.init, out);
    }
    json_append(out, ",\"test\":");
    dump_expr(s->as.iff.test, out);
    json_append(out, ",\"conseq\":");
    dump_stmt(s->as.iff.conseq, out);
    json_append(out, ",\"alt\":");
    dump_stmt(s->as.iff.alt, out);
    json_append(out, "}");
    break;
  case NY_S_GUARD:
    json_append(out, "{\"type\":\"layout_guard\",\"layout\":");
    json_string(out, s->as.guard.type_name);
    json_append(out, ",\"name\":");
    json_string(out, s->as.guard.name);
    json_append(out, ",\"value\":");
    dump_expr(s->as.guard.value, out);
    json_append(out, ",\"fallback\":");
    dump_stmt(s->as.guard.fallback, out);
    json_append(out, "}");
    break;
  case NY_S_WHILE:
    json_append(out, "{\"type\":\"while\",\"test\":");
    dump_expr(s->as.whl.test, out);
    if (out->include_origin) {
      json_append(out, ",\"invariant\":");
      dump_expr(s->as.whl.invariant, out);
    }
    json_append(out, ",\"body\":");
    dump_stmt(s->as.whl.body, out);
    if (s->as.whl.update) {
      json_append(out, ",\"update\":");
      dump_stmt(s->as.whl.update, out);
    }
    if (s->as.whl.init) {
      json_append(out, ",\"init\":");
      dump_stmt(s->as.whl.init, out);
    }
    json_append(out, "}");
    break;
  case NY_S_FOR:
    if (s->as.fr.iter_var) {
      json_append(out, "{\"type\":\"for\",\"var\":\"%s\",\"iterable\":",
                  s->as.fr.iter_var);
      dump_expr(s->as.fr.iterable, out);
      json_append(out, ",\"by_index\":%s",
                  s->as.fr.iter_by_index ? "true" : "false");
      if (s->as.fr.iter_index_var)
        json_append(out, ",\"index_var\":\"%s\"", s->as.fr.iter_index_var);
    } else {
      json_append(out, "{\"type\":\"for_cstyle\",\"init\":");
      dump_stmt(s->as.fr.init, out);
      json_append(out, ",\"cond\":");
      dump_expr(s->as.fr.cond, out);
      json_append(out, ",\"update\":");
      dump_stmt(s->as.fr.update, out);
    }
    json_append(out, ",\"body\":");
    dump_stmt(s->as.fr.body, out);
    json_append(out, "}");
    break;
  case NY_S_TRY:
    json_append(out, "{\"type\":\"try\",\"body\":");
    dump_stmt(s->as.tr.body, out);
    json_append(out, ",\"err\":\"%s\",\"handler\":",
                s->as.tr.err ? s->as.tr.err : "null");
    dump_stmt(s->as.tr.handler, out);
    json_append(out, "}");
    break;
  case NY_S_FUNC:
    json_append(out, "{\"type\":\"func\",\"name\":");
    json_string(out, s->as.fn.name ? s->as.fn.name : "");
    json_append(out, ",\"return\":");
    json_string(out, s->as.fn.return_type ? s->as.fn.return_type : "");
    json_append(out, ",\"params\":");
    dump_params(&s->as.fn.params, out);
    json_append(out, ",\"variadic\":%s,\"body\":",
                s->as.fn.is_variadic ? "true" : "false");
    dump_stmt(s->as.fn.body, out);
    json_append(out, "}");
    break;
  case NY_S_LEMMA:
    json_append(out, "{\"type\":\"lemma\",\"name\":");
    json_string(out, s->as.lemma.name ? s->as.lemma.name : "");
    json_append(out, ",\"params\":");
    dump_params(&s->as.lemma.params, out);
    json_append(out, ",\"proposition\":");
    dump_expr(s->as.lemma.proposition, out);
    json_append(out, "}");
    break;
  case NY_S_EXTERN:
    json_append(out, "{\"type\":\"extern\",\"name\":");
    json_string(out, s->as.ext.name ? s->as.ext.name : "");
    json_append(out, ",\"return\":");
    json_string(out, s->as.ext.return_type ? s->as.ext.return_type : "");
    json_append(out, ",\"link_name\":");
    json_string(out, s->as.ext.link_name ? s->as.ext.link_name : "");
    json_append(out, ",\"params\":");
    dump_params(&s->as.ext.params, out);
    json_append(out, ",\"variadic\":%s}",
                s->as.ext.is_variadic ? "true" : "false");
    break;
  case NY_S_RETURN:
    json_append(out, "{\"type\":\"return\",\"value\":");
    dump_expr(s->as.ret.value, out);
    json_append(out, "}");
    break;
  case NY_S_LINK:
    json_append(out, "{\"type\":\"link\",\"lib\":");
    json_string(out, s->as.link.lib);
    json_append(out, "}");
    break;
  case NY_S_LABEL:
    json_append(out, "{\"type\":\"label\",\"name\":\"%s\"}", s->as.label.name);
    break;
  case NY_S_GOTO:
    json_append(out, "{\"type\":\"goto\",\"name\":\"%s\"}", s->as.go.name);
    break;
  case NY_S_DEFER:
    json_append(out, "{\"type\":\"defer\",\"body\":");
    dump_stmt(s->as.de.body, out);
    json_append(out, "}");
    break;
  case NY_S_BREAK:
    json_append(out, "{\"type\":\"break\"}");
    break;
  case NY_S_CONTINUE:
    json_append(out, "{\"type\":\"continue\"}");
    break;
  case NY_S_LAYOUT:
    json_append(out, "{\"type\":\"layout\",\"name\":");
    json_string(out, s->as.layout.name ? s->as.layout.name : "");
    json_append(out,
                ",\"pack\":%zu,\"align\":%zu,\"fields\":", s->as.layout.pack,
                s->as.layout.align_override);
    dump_layout_fields(&s->as.layout.fields, out);
    if (out->include_origin) {
      json_append(out, ",\"params\":");
      dump_params(&s->as.layout.deftype_params, out);
      json_append(out, ",\"resource_qualifier\":");
      if (s->as.layout.resource_qualifier)
        json_string(out, s->as.layout.resource_qualifier);
      else
        json_append(out, "null");
      json_append(out, ",\"flavor\":");
      if (s->as.layout.flavor)
        json_string(out, s->as.layout.flavor);
      else
        json_append(out, "null");
      json_append(out, ",\"methods\":");
      dump_methods(&s->as.layout.methods, out);
    }
    json_append(out, "}");
    break;
  case NY_S_STRUCT:
    json_append(out, "{\"type\":\"struct\",\"name\":");
    json_string(out, s->as.struc.name ? s->as.struc.name : "");
    json_append(out,
                ",\"pack\":%zu,\"align\":%zu,\"fields\":", s->as.struc.pack,
                s->as.struc.align_override);
    dump_layout_fields(&s->as.struc.fields, out);
    if (out->include_origin) {
      json_append(out, ",\"methods\":");
      dump_methods(&s->as.struc.methods, out);
    }
    json_append(out, "}");
    break;
  case NY_S_MATCH:
    json_append(out, "{\"type\":\"match_stmt\",\"test\":");
    dump_expr(s->as.match.test, out);
    json_append(out, ",\"arms\":[");
    for (size_t i = 0; i < s->as.match.arms.len; ++i) {
      match_arm_t *arm = &s->as.match.arms.data[i];
      json_append(out, "{\"patterns\":[");
      for (size_t j = 0; j < arm->patterns.len; ++j) {
        dump_expr(arm->patterns.data[j], out);
        if (j + 1 < arm->patterns.len)
          json_append(out, ",");
      }
      json_append(out, "],\"guard\":");
      dump_expr(arm->guard, out);
      json_append(out, ",\"conseq\":");
      dump_stmt(arm->conseq, out);
      json_append(out, "}");
      if (i + 1 < s->as.match.arms.len)
        json_append(out, ",");
    }
    json_append(out, "],\"default\":");
    dump_stmt(s->as.match.default_conseq, out);
    json_append(out, "}");
    break;
  case NY_S_MODULE:
    json_append(out, "{\"type\":\"module\",\"name\":");
    json_string(out, s->as.module.name ? s->as.module.name : "");
    json_append(out, ",\"export_all\":%s,\"body\":[",
                s->as.module.export_all ? "true" : "false");
    for (size_t i = 0; i < s->as.module.body.len; ++i) {
      dump_stmt(s->as.module.body.data[i], out);
      if (i + 1 < s->as.module.body.len)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_S_EXPORT:
    json_append(out, "{\"type\":\"export\",\"names\":[");
    for (size_t i = 0; i < s->as.exprt.names.len; ++i) {
      json_string(out,
                  s->as.exprt.names.data[i] ? s->as.exprt.names.data[i] : "");
      if (i + 1 < s->as.exprt.names.len)
        json_append(out, ",");
    }
    json_append(out, "]");
    if (out->include_origin) {
      json_append(out, ",\"name_nodes\":[");
      for (size_t i = 0; i < s->as.exprt.names.len; ++i) {
        if (i)
          json_append(out, ",");
        size_t name_start = out->len;
        json_append(out, "{\"name\":");
        json_string(out,
                    s->as.exprt.names.data[i] ? s->as.exprt.names.data[i] : "");
        json_append(out, "}");
        if (i < s->as.exprt.name_tokens.len)
          json_add_node_origin(out, name_start, s->as.exprt.name_tokens.data[i],
                               "source_origin");
        if (i < s->as.exprt.name_expansion_origins.len &&
            s->as.exprt.name_expansion_origins.data[i])
          json_add_node_origin(out, name_start,
                               *s->as.exprt.name_expansion_origins.data[i],
                               "expansion_origin");
      }
      json_append(out, "]");
    }
    if (s->as.exprt.profile) {
      json_append(out, ",\"profile\":");
      json_string(out, s->as.exprt.profile);
    }
    if (s->as.exprt.is_internal)
      json_append(out, ",\"internal\":true");
    json_append(out, "}");
    break;
  case NY_S_ENUM:
    json_append(out, "{\"type\":\"enum\",\"name\":");
    json_string(out, s->as.enu.name ? s->as.enu.name : "");
    if (out->include_origin) {
      json_append(out, ",\"type_params\":[");
      for (size_t i = 0; i < s->as.enu.type_params.len; ++i) {
        if (i)
          json_append(out, ",");
        json_string(out, s->as.enu.type_params.data[i]);
      }
      json_append(out, "],\"type_param_nodes\":[");
      for (size_t i = 0; i < s->as.enu.type_params.len; ++i) {
        if (i)
          json_append(out, ",");
        size_t param_start = out->len;
        json_append(out, "{\"name\":");
        json_string(out, s->as.enu.type_params.data[i]);
        json_append(out, "}");
        if (i < s->as.enu.type_param_tokens.len)
          json_add_node_origin(out, param_start,
                               s->as.enu.type_param_tokens.data[i],
                               "source_origin");
        if (s->expansion_origin)
          json_add_node_origin(out, param_start, *s->expansion_origin,
                               "expansion_origin");
      }
      json_append(out, "],\"indexed_family\":%s,\"index_param\":",
                  s->as.enu.is_indexed_family ? "true" : "false");
      if (s->as.enu.index_param_name)
        json_string(out, s->as.enu.index_param_name);
      else
        json_append(out, "null");
      json_append(out, ",\"index_param_node\":");
      if (s->as.enu.index_param_name) {
        size_t param_start = out->len;
        json_append(out, "{\"type\":\"type\",\"name\":");
        json_string(out, s->as.enu.index_param_name);
        json_append(out, "}");
        json_add_node_origin(out, param_start, s->as.enu.index_param_tok,
                             "source_origin");
        if (s->as.enu.index_param_expansion_origin)
          json_add_node_origin(out, param_start,
                               *s->as.enu.index_param_expansion_origin,
                               "expansion_origin");
      } else {
        json_append(out, "null");
      }
    }
    json_append(out, ",\"items\":[");
    for (size_t i = 0; i < s->as.enu.items.len; ++i) {
      size_t item_start = out->len;
      json_append(out, "{\"name\":");
      json_string(out, s->as.enu.items.data[i].name);
      json_append(out, ",\"value\":");
      dump_expr(s->as.enu.items.data[i].value, out);
      if (out->include_origin) {
        json_append(out, ",\"fields\":[");
        ny_enum_field_list *fields = &s->as.enu.items.data[i].fields;
        for (size_t j = 0; j < fields->len; ++j) {
          if (j)
            json_append(out, ",");
          size_t field_start = out->len;
          json_append(out, "{\"name\":");
          json_string(out, fields->data[j].name ? fields->data[j].name : "");
          json_append(out, ",\"type\":");
          json_string(out, fields->data[j].type_name ? fields->data[j].type_name
                                                     : "");
          json_append(out, "}");
          json_add_node_origin(out, field_start, fields->data[j].tok,
                               "source_origin");
          if (fields->data[j].expansion_origin)
            json_add_node_origin(out, field_start,
                                 *fields->data[j].expansion_origin,
                                 "expansion_origin");
        }
        json_append(out, "]");
      }
      json_append(out, "}");
      if (out->include_origin) {
        json_add_node_origin(out, item_start, s->as.enu.items.data[i].tok,
                             "source_origin");
        if (s->as.enu.items.data[i].expansion_origin)
          json_add_node_origin(out, item_start,
                               *s->as.enu.items.data[i].expansion_origin,
                               "expansion_origin");
      }
      if (i + 1 < s->as.enu.items.len)
        json_append(out, ",");
    }
    json_append(out, "]}");
    break;
  case NY_S_MACRO:
    json_append(out, "{\"type\":\"macro\",\"name\":\"%s\",\"args\":[",
                s->as.macro.name);
    for (size_t i = 0; i < s->as.macro.args.len; ++i) {
      dump_expr(s->as.macro.args.data[i], out);
      if (i < s->as.macro.args.len - 1)
        json_append(out, ",");
    }
    json_append(out, "],\"body\":");
    dump_stmt(s->as.macro.body, out);
    json_append(out, "}");
    break;
  case NY_S_INCLUDE:
    json_append(out, "{\"type\":\"include\",\"path\":");
    json_string(out, s->as.inc.path);
    json_append(out, ",\"prefix\":");
    json_string(out, s->as.inc.prefix ? s->as.inc.prefix : "");
    json_append(out, "}");
    break;
  case NY_S_DEFINE:
    json_append(out, "{\"type\":\"define\",\"name\":");
    json_string(out, s->as.def.name ? s->as.def.name : "");
    json_append(out, ",\"value\":");
    json_string(out, s->as.def.value ? s->as.def.value : "");
    json_append(out, "}");
    break;
  case NY_S_OPERATOR:
    json_append(
        out,
        "{\"type\":\"operator\",\"op\":\"%s\",\"left\":\"%s\",\"right\":\"%s\","
        "\"return\":\"%s\",\"target\":\"%s\"}",
        s->as.oper.op ? s->as.oper.op : "",
        s->as.oper.left_type ? s->as.oper.left_type : "",
        s->as.oper.right_type ? s->as.oper.right_type : "",
        s->as.oper.return_type ? s->as.oper.return_type : "",
        s->as.oper.target ? s->as.oper.target : "");
    break;
  case NY_S_REFINE:
    json_append(out, "{\"type\":\"refine\",\"name\":");
    json_string(out, s->as.refine.name ? s->as.refine.name : "");
    json_append(out, ",\"base\":");
    json_string(out, s->as.refine.base_type ? s->as.refine.base_type : "");
    json_append(out, ",\"param\":");
    json_string(out, s->as.refine.param ? s->as.refine.param : "");
    json_append(out, ",\"predicate\":");
    dump_expr(s->as.refine.predicate, out);
    json_append(out, "}");
    break;
  case NY_S_TRAIT:
    json_append(out, "{\"type\":\"trait\",\"name\":");
    json_string(out, s->as.trait.name ? s->as.trait.name : "");
    json_append(out, ",\"methods\":[");
    for (size_t i = 0; i < s->as.trait.methods.len; ++i) {
      if (i)
        json_append(out, ",");
      dump_stmt(s->as.trait.methods.data[i], out);
    }
    json_append(out, "]}");
    break;
  case NY_S_IMPL:
    json_append(out, "{\"type\":\"impl\",\"for\":\"%s\",\"methods\":[",
                s->as.impl.type_name ? s->as.impl.type_name : "");
    for (size_t i = 0; i < s->as.impl.methods.len; ++i) {
      dump_stmt(s->as.impl.methods.data[i], out);
      if (i + 1 < s->as.impl.methods.len)
        json_append(out, ",");
    }
    json_append(out, "]");
    if (out->include_origin) {
      json_append(out, ",\"trait\":");
      if (s->as.impl.trait_name)
        json_string(out, s->as.impl.trait_name);
      else
        json_append(out, "null");
      json_append(out, ",\"laws\":[");
      for (size_t i = 0; i < s->as.impl.laws.len; ++i) {
        if (i)
          json_append(out, ",");
        dump_expr(s->as.impl.laws.data[i], out);
      }
      json_append(out, "]");
    }
    json_append(out, "}");
    break;
  case NY_S_AUG:
    json_append(out,
                "{\"type\":\"aug\",\"op\":\"%s\",\"target_kind\":\"%s\","
                "\"target\":",
                s->as.aug.op ? s->as.aug.op : "",
                s->as.aug.target && s->as.aug.target->kind == NY_E_INDEX
                    ? "index"
                    : (s->as.aug.target && s->as.aug.target->kind == NY_E_DEREF
                           ? "deref"
                           : "ident"));
    dump_expr(s->as.aug.target, out);
    json_append(out, ",\"value\":");
    dump_expr(s->as.aug.rhs, out);
    /*
     * `offs` carries the same spans positionally because the desugar pass
     * reads them by index: dynamic dict member lookup by name has proven
     * unreliable for these keys in library context.
     */
    json_append(out,
                ",\"offs\":[%lld,%lld,%lld,%lld,%lld,%lld]"
                ",\"target_start\":%lld,\"op_start\":%lld,\"rhs_start\":%lld,"
                "\"stmt_end\":%lld,\"idx_start\":%lld,\"deref_start\":%lld}",
                (long long)(ssize_t)s->as.aug.target_start,
                (long long)(ssize_t)s->as.aug.op_start,
                (long long)(ssize_t)s->as.aug.rhs_start,
                (long long)(ssize_t)s->as.aug.stmt_end,
                (long long)(ssize_t)s->as.aug.idx_start,
                (long long)(ssize_t)s->as.aug.deref_target_start,
                (long long)(ssize_t)s->as.aug.target_start,
                (long long)(ssize_t)s->as.aug.op_start,
                (long long)(ssize_t)s->as.aug.rhs_start,
                (long long)(ssize_t)s->as.aug.stmt_end,
                (long long)(ssize_t)s->as.aug.idx_start,
                (long long)(ssize_t)s->as.aug.deref_target_start);
    break;
  default:
    json_append(out, "{\"type\":\"unknown_stmt\"}");
    break;
  }
}

char *ny_ast_to_json(program_t *prog) {
  json_writer_t jw;
  json_writer_init(&jw, 1024);
  json_append(&jw, "[");
  for (size_t i = 0; prog && i < prog->body.len; ++i) {
    dump_stmt(prog->body.data[i], &jw);
    if (i < prog->body.len - 1)
      json_append(&jw, ",");
  }
  json_append(&jw, "]");
  return json_writer_take(&jw);
}

char *ny_ast_to_json_versioned(program_t *prog) {
  json_writer_t jw;
  json_writer_init(&jw, 1024);
  jw.include_origin = true;
  json_append(&jw, "{\"schema\":\"nytrix.ast\",\"version\":1,\"nodes\":[");
  for (size_t i = 0; prog && i < prog->body.len; ++i) {
    dump_stmt(prog->body.data[i], &jw);
    if (i + 1 < prog->body.len)
      json_append(&jw, ",");
  }
  json_append(&jw, "]}");
  return json_writer_take(&jw);
}

char *ny_expr_to_json(expr_t *expr) {
  json_writer_t jw;
  json_writer_init(&jw, 512);
  dump_expr(expr, &jw);
  return json_writer_take(&jw);
}

static bool ny_ast_token_in_file(token_t tok, const char *filename) {
  if (!filename || !*filename)
    return true;
  if (!tok.filename)
    return false;
  if (strcmp(tok.filename, filename) == 0)
    return true;
  size_t n = strlen(filename);
  return strncmp(tok.filename, filename, n) == 0 && tok.filename[n] == ':';
}

char *ny_ast_to_json_filtered(program_t *prog, const char *filename) {
  json_writer_t jw;
  json_writer_init(&jw, 1024);
  json_append(&jw, "[");
  bool first = true;
  for (size_t i = 0; prog && i < prog->body.len; ++i) {
    stmt_t *s = prog->body.data[i];
    if (!ny_ast_token_in_file(s->tok, filename))
      continue;
    if (!first)
      json_append(&jw, ",");
    dump_stmt(s, &jw);
    first = false;
  }
  json_append(&jw, "]");
  return json_writer_take(&jw);
}

static void ny_ast_append_param_signature(char **buf, size_t *len, size_t *cap,
                                          const param_t *p) {
  if (!p)
    return;
  if (p->type && *p->type)
    append(buf, len, cap, "%s %s", p->type, p->name ? p->name : "");
  else
    append(buf, len, cap, "%s", p->name ? p->name : "");
}

static void ny_ast_append_params_signature(char **buf, size_t *len, size_t *cap,
                                           const ny_param_list *params) {
  append(buf, len, cap, "(");
  for (size_t i = 0; params && i < params->len; ++i) {
    if (i)
      append(buf, len, cap, ", ");
    ny_ast_append_param_signature(buf, len, cap, &params->data[i]);
  }
  append(buf, len, cap, ")");
}

static void ny_ast_append_params_json(char **buf, size_t *len, size_t *cap,
                                      const ny_param_list *params) {
  append(buf, len, cap, "[");
  for (size_t i = 0; params && i < params->len; ++i) {
    const param_t *p = &params->data[i];
    if (i)
      append(buf, len, cap, ",");
    append(buf, len, cap, "{\"name\":");
    append_json_str(buf, len, cap, p->name ? p->name : "");
    append(buf, len, cap, ",\"type\":");
    append_json_str(buf, len, cap, p->type ? p->type : "");
    append(buf, len, cap, "}");
  }
  append(buf, len, cap, "]");
}

static size_t ny_ast_symbol_span_lines(stmt_t *s) {
  if (!s)
    return 1;
  if (s->kind == NY_S_FUNC)
    return ny_src_line_count(s->as.fn.src_start, s->as.fn.src_end, 1);
  if (s->kind == NY_S_MODULE)
    return ny_src_line_count(s->as.module.src_start, s->as.module.src_end, 1);
  if (s->kind == NY_S_LAYOUT)
    return s->as.layout.fields.len + 2;
  if (s->kind == NY_S_STRUCT)
    return s->as.struc.fields.len + 2;
  if (s->kind == NY_S_IMPL)
    return s->as.impl.methods.len + 2;
  return 1;
}

static void ny_ast_append_symbol_common(char **buf, size_t *len, size_t *cap,
                                        const char *kind, const char *name,
                                        stmt_t *s, const char *signature,
                                        const char *doc) {
  int line = s ? s->tok.line : 1;
  int col = s ? s->tok.col : 1;
  size_t span = ny_ast_symbol_span_lines(s);
  int end_line = line + (span > 0 ? (int)span - 1 : 0);
  append(buf, len, cap, "{\"kind\":");
  append_json_str(buf, len, cap, kind ? kind : "");
  append(buf, len, cap, ",\"name\":");
  append_json_str(buf, len, cap, name ? name : "");
  append(buf, len, cap,
         ",\"line\":%d,\"col\":%d,\"end_line\":%d,\"signature\":",
         line > 0 ? line : 1, col > 0 ? col : 1, end_line > 0 ? end_line : 1);
  append_json_str(buf, len, cap, signature ? signature : "");
  if (doc && *doc) {
    append(buf, len, cap, ",\"doc\":");
    append_json_str(buf, len, cap, doc);
  }
}

static void ny_ast_append_symbol_for_stmt(char **buf, size_t *len, size_t *cap,
                                          stmt_t *s, const char *override_name,
                                          bool *first) {
  if (!s)
    return;
  const char *kind = NULL;
  const char *name = override_name;
  size_t sig_len = 0, sig_cap = 256;
  char *sig = (char *)(uintptr_t)rt_malloc(sig_cap);
  if (!sig)
    return;
  sig[0] = '\0';
  switch (s->kind) {
  case NY_S_MODULE:
    kind = "module";
    name = name ? name : s->as.module.name;
    append(&sig, &sig_len, &sig_cap, "module %s", name ? name : "");
    break;
  case NY_S_USE:
    kind = "use";
    name = name ? name : s->as.use.module;
    append(&sig, &sig_len, &sig_cap, "use %s", name ? name : "");
    if (s->as.use.alias)
      append(&sig, &sig_len, &sig_cap, " as %s", s->as.use.alias);
    break;
  case NY_S_VAR:
    kind = s->as.var.is_mut ? "mut" : (s->as.var.is_del ? "del" : "def");
    name = name ? name : (s->as.var.names.len ? s->as.var.names.data[0] : "");
    append(&sig, &sig_len, &sig_cap, "%s %s", kind, name ? name : "");
    break;
  case NY_S_FUNC:
    kind = "fn";
    name = name ? name : s->as.fn.name;
    append(&sig, &sig_len, &sig_cap, "fn %s", name ? name : "");
    ny_ast_append_params_signature(&sig, &sig_len, &sig_cap, &s->as.fn.params);
    if (s->as.fn.return_type && *s->as.fn.return_type)
      append(&sig, &sig_len, &sig_cap, " %s", s->as.fn.return_type);
    break;
  case NY_S_EXTERN:
    kind = "extern";
    name = name ? name : s->as.ext.name;
    append(&sig, &sig_len, &sig_cap, "extern fn %s", name ? name : "");
    ny_ast_append_params_signature(&sig, &sig_len, &sig_cap, &s->as.ext.params);
    if (s->as.ext.return_type && *s->as.ext.return_type)
      append(&sig, &sig_len, &sig_cap, " %s", s->as.ext.return_type);
    break;
  case NY_S_LEMMA:
    kind = "lemma";
    name = name ? name : s->as.lemma.name;
    append(&sig, &sig_len, &sig_cap, "lemma %s", name ? name : "");
    ny_ast_append_params_signature(&sig, &sig_len, &sig_cap,
                                   &s->as.lemma.params);
    break;
  case NY_S_LAYOUT:
    kind = "layout";
    name = name ? name : s->as.layout.name;
    append(&sig, &sig_len, &sig_cap, "layout %s", name ? name : "");
    break;
  case NY_S_STRUCT:
    kind = "struct";
    name = name ? name : s->as.struc.name;
    append(&sig, &sig_len, &sig_cap, "struct %s", name ? name : "");
    break;
  case NY_S_ENUM:
    kind = "enum";
    name = name ? name : s->as.enu.name;
    append(&sig, &sig_len, &sig_cap, "enum %s", name ? name : "");
    break;
  case NY_S_DEFINE:
    kind = "define";
    name = name ? name : s->as.def.name;
    append(&sig, &sig_len, &sig_cap, "#define %s", name ? name : "");
    break;
  case NY_S_OPERATOR:
    kind = "operator";
    name = name ? name : s->as.oper.target;
    append(&sig, &sig_len, &sig_cap, "operator %s: %s = %s",
           s->as.oper.op ? s->as.oper.op : "",
           s->as.oper.return_type ? s->as.oper.return_type : "",
           s->as.oper.target ? s->as.oper.target : "");
    break;
  case NY_S_IMPL:
    kind = "impl";
    name = name ? name : s->as.impl.type_name;
    append(&sig, &sig_len, &sig_cap, "impl %s", name ? name : "");
    break;
  case NY_S_MACRO:
    kind = "macro";
    name = name ? name : s->as.macro.name;
    append(&sig, &sig_len, &sig_cap, "macro %s", name ? name : "");
    break;
  default:
    rt_free((int64_t)(uintptr_t)sig);
    return;
  }
  if (!name || !*name) {
    rt_free((int64_t)(uintptr_t)sig);
    return;
  }
  if (!*first)
    append(buf, len, cap, ",");
  *first = false;
  ny_ast_append_symbol_common(buf, len, cap, kind, name, s, sig,
                              s->kind == NY_S_FUNC ? s->as.fn.doc : NULL);
  if (s->kind == NY_S_FUNC) {
    append(buf, len, cap, ",\"params\":");
    ny_ast_append_params_json(buf, len, cap, &s->as.fn.params);
    append(buf, len, cap, ",\"return\":");
    append_json_str(buf, len, cap,
                    s->as.fn.return_type ? s->as.fn.return_type : "");
  } else if (s->kind == NY_S_EXTERN) {
    append(buf, len, cap, ",\"params\":");
    ny_ast_append_params_json(buf, len, cap, &s->as.ext.params);
    append(buf, len, cap, ",\"return\":");
    append_json_str(buf, len, cap,
                    s->as.ext.return_type ? s->as.ext.return_type : "");
  } else if (s->kind == NY_S_LEMMA) {
    append(buf, len, cap, ",\"params\":");
    ny_ast_append_params_json(buf, len, cap, &s->as.lemma.params);
  }
  append(buf, len, cap, "}");
  rt_free((int64_t)(uintptr_t)sig);
}

static void ny_ast_collect_symbols(char **buf, size_t *len, size_t *cap,
                                   stmt_t *s, const char *filename,
                                   bool *first) {
  if (!s || !ny_ast_token_in_file(s->tok, filename))
    return;
  if (s->kind == NY_S_VAR && s->as.var.names.len > 1) {
    for (size_t i = 0; i < s->as.var.names.len; ++i)
      ny_ast_append_symbol_for_stmt(buf, len, cap, s, s->as.var.names.data[i],
                                    first);
  } else {
    ny_ast_append_symbol_for_stmt(buf, len, cap, s, NULL, first);
  }
  switch (s->kind) {
  case NY_S_MODULE:
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_ast_collect_symbols(buf, len, cap, s->as.module.body.data[i], filename,
                             first);
    break;
  case NY_S_IMPL:
    for (size_t i = 0; i < s->as.impl.methods.len; ++i)
      ny_ast_collect_symbols(buf, len, cap, s->as.impl.methods.data[i],
                             filename, first);
    break;
  default:
    break;
  }
}

char *ny_ast_symbols_to_json_filtered(program_t *prog, const char *filename) {
  size_t len = 0, cap = 1024;
  char *buf = (char *)(uintptr_t)rt_malloc(cap);
  append(&buf, &len, &cap, "[");
  bool first = true;
  for (size_t i = 0; prog && i < prog->body.len; ++i)
    ny_ast_collect_symbols(&buf, &len, &cap, prog->body.data[i], filename,
                           &first);
  append(&buf, &len, &cap, "]");
  return buf;
}

typedef struct ny_expand_stats_t {
  size_t funcs;
  size_t externs;
  size_t layouts;
  size_t structs;
  size_t modules;
  size_t operators;
  size_t macros;
  size_t comptime_exprs;
  size_t calls;
  size_t matched_sites;
} ny_expand_stats_t;

static bool ny_contains(const char *haystack, const char *needle) {
  return haystack && needle && *needle && strstr(haystack, needle) != NULL;
}

static bool ny_expand_filter_match(const char *filter, const char *kind,
                                   const char *name, const char *extra) {
  if (!filter || !*filter)
    return true;
  if (ny_contains(kind, filter) || ny_contains(name, filter) ||
      ny_contains(extra, filter))
    return true;
  if (name && *name) {
    char derive_name[512];
    snprintf(derive_name, sizeof(derive_name), "%s.derive", name);
    if (strcmp(filter, derive_name) == 0 || ny_contains(derive_name, filter))
      return true;
  }
  return false;
}

static bool ny_expand_trace_filter_match(const char *filter, const char *kind,
                                         const char *name, const char *extra) {
  if (!filter || !*filter)
    return false;
  if ((kind && strcmp(filter, kind) == 0) ||
      (name && strcmp(filter, name) == 0) || ny_contains(extra, filter))
    return true;
  return false;
}

static bool ny_ast_stmt_matches_filter(stmt_t *s, const char *filter) {
  if (!filter || !*filter || !s)
    return true;
  switch (s->kind) {
  case NY_S_FUNC:
    return ny_expand_filter_match(filter, "func", s->as.fn.name,
                                  s->as.fn.return_type);
  case NY_S_LEMMA:
    return ny_expand_filter_match(filter, "lemma", s->as.lemma.name, NULL);
  case NY_S_EXTERN:
    return ny_expand_filter_match(filter, "extern", s->as.ext.name,
                                  s->as.ext.link_name);
  case NY_S_LAYOUT:
    return ny_expand_filter_match(filter, "layout", s->as.layout.name,
                                  "derive");
  case NY_S_STRUCT:
    return ny_expand_filter_match(filter, "struct", s->as.struc.name, "derive");
  case NY_S_MODULE:
    return ny_expand_filter_match(filter, "module", s->as.module.name, NULL);
  case NY_S_MACRO:
    return ny_expand_filter_match(filter, "macro", s->as.macro.name,
                                  "template");
  case NY_S_OPERATOR:
    return ny_expand_filter_match(filter, "operator", s->as.oper.target,
                                  s->as.oper.op);
  case NY_S_IMPL:
    return ny_expand_filter_match(filter, "impl", s->as.impl.type_name, NULL);
  default:
    return false;
  }
}

static char *ny_ast_to_json_filtered_by_name(program_t *prog,
                                             const char *filename,
                                             const char *filter) {
  json_writer_t jw;
  json_writer_init(&jw, 1024);
  json_append(&jw, "[");
  bool first = true;
  for (size_t i = 0; prog && i < prog->body.len; ++i) {
    stmt_t *s = prog->body.data[i];
    if (!ny_ast_token_in_file(s->tok, filename) ||
        !ny_ast_stmt_matches_filter(s, filter))
      continue;
    if (!first)
      json_append(&jw, ",");
    dump_stmt(s, &jw);
    first = false;
  }
  json_append(&jw, "]");
  return json_writer_take(&jw);
}

static const char *ny_expr_callee_name(expr_t *e) {
  if (!e)
    return NULL;
  if (e->kind == NY_E_IDENT)
    return e->as.ident.name;
  if (e->kind == NY_E_MEMBER)
    return e->as.member.name;
  if (e->kind == NY_E_MEMCALL)
    return e->as.memcall.name;
  return NULL;
}

static size_t ny_src_line_count(const char *start, const char *end,
                                size_t fallback) {
  if (!start || !end || end <= start)
    return fallback ? fallback : 1;
  size_t lines = 1;
  for (const char *p = start; p < end; ++p) {
    if (*p == '\n')
      lines++;
  }
  return lines;
}

static size_t ny_stmt_input_lines(stmt_t *s) {
  if (!s)
    return 0;
  if (s->kind == NY_S_FUNC)
    return ny_src_line_count(s->as.fn.src_start, s->as.fn.src_end, 3);
  if (s->kind == NY_S_MODULE)
    return ny_src_line_count(s->as.module.src_start, s->as.module.src_end,
                             s->as.module.body.len);
  if (s->kind == NY_S_LAYOUT)
    return s->as.layout.fields.len + 2;
  if (s->kind == NY_S_STRUCT)
    return s->as.struc.fields.len + 2;
  if (s->kind == NY_S_IMPL)
    return s->as.impl.methods.len + 2;
  return 1;
}

static void ny_expand_report_expr(expr_t *e, char **buf, size_t *len,
                                  size_t *cap, const char *filter,
                                  bool meta_trace, ny_expand_stats_t *stats);
static void ny_expand_report_stmt(stmt_t *s, char **buf, size_t *len,
                                  size_t *cap, const char *source_name,
                                  const char *filter, bool meta_trace,
                                  const char *explain,
                                  ny_expand_stats_t *stats);

static void ny_expand_report_rule(char **buf, size_t *len, size_t *cap) {
  append(
      buf, len, cap,
      "%s----------------------------------------------------------------%s\n",
      clr(NY_CLR_GRAY), clr(NY_CLR_RESET));
}

static const char *ny_expand_short_file(const char *path) {
  if (!path || !*path)
    return "<unknown>";
  const char *slash = strrchr(path, '/');
#ifdef _WIN32
  const char *bslash = strrchr(path, '\\');
  if (!slash || (bslash && bslash > slash))
    slash = bslash;
#endif
  return slash ? slash + 1 : path;
}

static void ny_expand_report_kv(char **buf, size_t *len, size_t *cap,
                                const char *key, const char *fmt, ...) {
  append(buf, len, cap, "%s%-8s%s ", clr(NY_CLR_GRAY), key ? key : "",
         clr(NY_CLR_RESET));
  va_list ap;
  va_start(ap, fmt);
  char tmp[1024];
  vsnprintf(tmp, sizeof(tmp), fmt, ap);
  va_end(ap);
  append(buf, len, cap, "%s\n", tmp);
}

static void ny_expand_report_section(char **buf, size_t *len, size_t *cap,
                                     const char *name) {
  append(buf, len, cap, "%s%s%s%s\n", clr(NY_CLR_BOLD), clr(NY_CLR_CYAN),
         name ? name : "graph", clr(NY_CLR_RESET));
}

static void ny_expand_append_trimmed(char **buf, size_t *len, size_t *cap,
                                     const char *s, size_t max) {
  if (!s || !*s)
    return;
  size_t n = strlen(s);
  if (n <= max) {
    append(buf, len, cap, "%s", s);
    return;
  }
  if (max <= 3) {
    append(buf, len, cap, "%.*s", (int)max, s);
    return;
  }
  append(buf, len, cap, "%.*s...", (int)(max - 3), s);
}

static void ny_expand_emit_site(char **buf, size_t *len, size_t *cap,
                                ny_expand_stats_t *stats, const char *kind,
                                const char *name, token_t tok, const char *why,
                                const char *symbols, size_t input_lines) {
  size_t idx = stats ? stats->matched_sites + 1 : 0;
  append(buf, len, cap, "  %s|--%s %s%03zu%s %s%-13s%s", clr(NY_CLR_GRAY),
         clr(NY_CLR_RESET), clr(NY_CLR_GRAY), idx, clr(NY_CLR_RESET),
         clr(NY_CLR_BOLD), kind ? kind : "site", clr(NY_CLR_RESET));
  if (name && *name)
    append(buf, len, cap, " %-28s", name);
  else
    append(buf, len, cap, " %-28s", "-");
  append(buf, len, cap, " %s@%s %s:%d:%d", clr(NY_CLR_GRAY), clr(NY_CLR_RESET),
         ny_expand_short_file(tok.filename), tok.line, tok.col);
  append(buf, len, cap, " %s%zuL%s", clr(NY_CLR_GREEN),
         input_lines ? input_lines : 1, clr(NY_CLR_RESET));
  if (symbols && *symbols) {
    append(buf, len, cap, " %s->%s ", clr(NY_CLR_MAGENTA), clr(NY_CLR_RESET));
    ny_expand_append_trimmed(buf, len, cap, symbols, 76);
  } else if (why && *why) {
    append(buf, len, cap, " %s->%s ", clr(NY_CLR_MAGENTA), clr(NY_CLR_RESET));
    ny_expand_append_trimmed(buf, len, cap, why, 76);
  }
  append(buf, len, cap, "\n");
  if (stats)
    stats->matched_sites++;
}

static void ny_expand_count_expr(expr_t *e, ny_expand_stats_t *stats) {
  if (!e || !stats)
    return;
  if (e->kind == NY_E_CALL || e->kind == NY_E_MEMCALL)
    stats->calls++;
  if (e->kind == NY_E_COMPTIME)
    stats->comptime_exprs++;
  switch (e->kind) {
  case NY_E_UNARY:
    ny_expand_count_expr(e->as.unary.right, stats);
    break;
  case NY_E_BINARY:
    ny_expand_count_expr(e->as.binary.left, stats);
    ny_expand_count_expr(e->as.binary.right, stats);
    break;
  case NY_E_LOGICAL:
    ny_expand_count_expr(e->as.logical.left, stats);
    ny_expand_count_expr(e->as.logical.right, stats);
    break;
  case NY_E_TERNARY:
    ny_expand_count_expr(e->as.ternary.cond, stats);
    ny_expand_count_expr(e->as.ternary.true_expr, stats);
    ny_expand_count_expr(e->as.ternary.false_expr, stats);
    break;
  case NY_E_CALL:
    ny_expand_count_expr(e->as.call.callee, stats);
    for (size_t i = 0; i < e->as.call.args.len; ++i)
      ny_expand_count_expr(e->as.call.args.data[i].val, stats);
    break;
  case NY_E_MEMCALL:
    ny_expand_count_expr(e->as.memcall.target, stats);
    for (size_t i = 0; i < e->as.memcall.args.len; ++i)
      ny_expand_count_expr(e->as.memcall.args.data[i].val, stats);
    break;
  case NY_E_INDEX:
    ny_expand_count_expr(e->as.index.target, stats);
    ny_expand_count_expr(e->as.index.start, stats);
    ny_expand_count_expr(e->as.index.stop, stats);
    ny_expand_count_expr(e->as.index.step, stats);
    break;
  case NY_E_LAMBDA:
  case NY_E_FN:
    for (size_t i = 0; i < e->as.lambda.params.len; ++i)
      ny_expand_count_expr(e->as.lambda.params.data[i].def, stats);
    break;
  case NY_E_LIST:
  case NY_E_TUPLE:
  case NY_E_SET:
    for (size_t i = 0; i < e->as.list_like.len; ++i)
      ny_expand_count_expr(e->as.list_like.data[i], stats);
    break;
  case NY_E_DICT:
    for (size_t i = 0; i < e->as.dict.pairs.len; ++i) {
      ny_expand_count_expr(e->as.dict.pairs.data[i].key, stats);
      ny_expand_count_expr(e->as.dict.pairs.data[i].value, stats);
    }
    break;
  case NY_E_ASM:
    for (size_t i = 0; i < e->as.as_asm.args.len; ++i)
      ny_expand_count_expr(e->as.as_asm.args.data[i], stats);
    break;
  case NY_E_FSTRING:
    for (size_t i = 0; i < e->as.fstring.parts.len; ++i) {
      if (e->as.fstring.parts.data[i].kind == NY_FSP_EXPR)
        ny_expand_count_expr(e->as.fstring.parts.data[i].as.e, stats);
    }
    break;
  case NY_E_MEMBER:
    ny_expand_count_expr(e->as.member.target, stats);
    ny_expand_count_expr(e->as.member.computed_name, stats);
    break;
  case NY_E_PTR_TYPE:
    ny_expand_count_expr(e->as.ptr_type.target, stats);
    break;
  case NY_E_DEREF:
    ny_expand_count_expr(e->as.deref.target, stats);
    break;
  case NY_E_SIZEOF:
    ny_expand_count_expr(e->as.szof.target, stats);
    break;
  case NY_E_TRY:
    ny_expand_count_expr(e->as.try_expr.target, stats);
    break;
  case NY_E_QUOTE:
    if (e->as.quote.expr)
      ny_expand_count_expr(e->as.quote.expr, stats);
    break;
  case NY_E_SPLICE:
    if (e->as.splice.expr)
      ny_expand_count_expr(e->as.splice.expr, stats);
    break;
  default:
    break;
  }
}

static void ny_expand_count_stmt(stmt_t *s, ny_expand_stats_t *stats) {
  if (!s || !stats)
    return;
  switch (s->kind) {
  case NY_S_FUNC:
    stats->funcs++;
    for (size_t i = 0; i < s->as.fn.params.len; ++i)
      ny_expand_count_expr(s->as.fn.params.data[i].def, stats);
    ny_expand_count_stmt(s->as.fn.body, stats);
    break;
  case NY_S_LEMMA:
    for (size_t i = 0; i < s->as.lemma.params.len; ++i)
      ny_expand_count_expr(s->as.lemma.params.data[i].def, stats);
    ny_expand_count_expr(s->as.lemma.proposition, stats);
    break;
  case NY_S_EXTERN:
    stats->externs++;
    break;
  case NY_S_LAYOUT:
    stats->layouts++;
    for (size_t i = 0; i < s->as.layout.methods.len; ++i)
      ny_expand_count_stmt(s->as.layout.methods.data[i], stats);
    break;
  case NY_S_STRUCT:
    stats->structs++;
    for (size_t i = 0; i < s->as.struc.methods.len; ++i)
      ny_expand_count_stmt(s->as.struc.methods.data[i], stats);
    break;
  case NY_S_MODULE:
    stats->modules++;
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_expand_count_stmt(s->as.module.body.data[i], stats);
    break;
  case NY_S_OPERATOR:
    stats->operators++;
    break;
  case NY_S_MACRO:
    stats->macros++;
    ny_expand_count_stmt(s->as.macro.body, stats);
    break;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      ny_expand_count_stmt(s->as.block.body.data[i], stats);
    break;
  case NY_S_VAR:
    for (size_t i = 0; i < s->as.var.exprs.len; ++i)
      ny_expand_count_expr(s->as.var.exprs.data[i], stats);
    break;
  case NY_S_EXPR:
    ny_expand_count_expr(s->as.expr.expr, stats);
    break;
  case NY_S_IF:
    ny_expand_count_stmt(s->as.iff.init, stats);
    ny_expand_count_expr(s->as.iff.test, stats);
    ny_expand_count_stmt(s->as.iff.conseq, stats);
    ny_expand_count_stmt(s->as.iff.alt, stats);
    break;
  case NY_S_GUARD:
    ny_expand_count_expr(s->as.guard.value, stats);
    ny_expand_count_stmt(s->as.guard.fallback, stats);
    break;
  case NY_S_WHILE:
    ny_expand_count_stmt(s->as.whl.init, stats);
    ny_expand_count_expr(s->as.whl.test, stats);
    ny_expand_count_stmt(s->as.whl.update, stats);
    ny_expand_count_stmt(s->as.whl.body, stats);
    break;
  case NY_S_FOR:
    ny_expand_count_stmt(s->as.fr.init, stats);
    ny_expand_count_expr(s->as.fr.cond, stats);
    ny_expand_count_expr(s->as.fr.iterable, stats);
    ny_expand_count_stmt(s->as.fr.update, stats);
    ny_expand_count_stmt(s->as.fr.body, stats);
    break;
  case NY_S_RETURN:
    ny_expand_count_expr(s->as.ret.value, stats);
    break;
  case NY_S_DEFER:
    ny_expand_count_stmt(s->as.de.body, stats);
    break;
  case NY_S_MATCH:
    ny_expand_count_expr(s->as.match.test, stats);
    for (size_t i = 0; i < s->as.match.arms.len; ++i) {
      match_arm_t *arm = &s->as.match.arms.data[i];
      for (size_t j = 0; j < arm->patterns.len; ++j)
        ny_expand_count_expr(arm->patterns.data[j], stats);
      ny_expand_count_expr(arm->guard, stats);
      ny_expand_count_stmt(arm->conseq, stats);
    }
    ny_expand_count_stmt(s->as.match.default_conseq, stats);
    break;
  case NY_S_IMPL:
    for (size_t i = 0; i < s->as.impl.methods.len; ++i)
      ny_expand_count_stmt(s->as.impl.methods.data[i], stats);
    break;
  default:
    break;
  }
}

static void ny_expand_report_expr(expr_t *e, char **buf, size_t *len,
                                  size_t *cap, const char *filter,
                                  bool meta_trace, ny_expand_stats_t *stats) {
  if (!e)
    return;
  if (e->kind == NY_E_COMPTIME &&
      ny_expand_filter_match(filter, "comptime", "comptime", NULL)) {
    ny_expand_emit_site(
        buf, len, cap, stats, "comptime-expr", "comptime", e->tok,
        "compile-time expression body is evaluated before runtime codegen",
        "ct_eval.block", 1);
  }
  if (e->kind == NY_E_CALL) {
    const char *name = ny_expr_callee_name(e->as.call.callee);
    if (name && meta_trace &&
        ny_expand_filter_match(filter, "call", name, NULL)) {
      ny_expand_emit_site(
          buf, len, cap, stats, "call", name, e->tok,
          "meta trace records the parsed call before overload/codegen lowering",
          "resolve_overload -> gen_call_expr", 1);
    }
    if (name && strcmp(name, "expand") == 0 &&
        ((meta_trace && ny_expand_filter_match(filter, "expand", name, NULL)) ||
         ny_expand_trace_filter_match(filter, "expand", name, NULL))) {
      ny_expand_emit_site(
          buf, len, cap, stats, "expand-form", name, e->tok,
          "compiler dumps the argument AST and returns the argument unchanged",
          "ny_expr_to_json + gen_expr(arg)", 1);
    } else if (name && strcmp(name, "store_layout") == 0 &&
               ((meta_trace &&
                 ny_expand_filter_match(filter, "store_layout", name, NULL)) ||
                ny_expand_trace_filter_match(filter, "store_layout", name,
                                             NULL))) {
      ny_expand_emit_site(
          buf, len, cap, stats, "layout-store", name, e->tok,
          "callgen lowers known layout stores into direct field stores",
          "emit_store_layout / __layout_offset", 1);
    } else if (name && strcmp(name, "load_layout") == 0 &&
               ((meta_trace &&
                 ny_expand_filter_match(filter, "load_layout", name, NULL)) ||
                ny_expand_trace_filter_match(filter, "load_layout", name,
                                             NULL))) {
      ny_expand_emit_site(
          buf, len, cap, stats, "layout-load", name, e->tok,
          "callgen lowers known layout loads into direct typed field loads",
          "emit_load_layout / __layout_offset", 1);
    } else if (name &&
               (strcmp(name, "__layout_size") == 0 ||
                strcmp(name, "__layout_align") == 0 ||
                strcmp(name, "__layout_offset") == 0) &&
               ((meta_trace &&
                 ny_expand_filter_match(filter, "layout-query", name, NULL)) ||
                ny_expand_trace_filter_match(filter, "layout-query", name,
                                             NULL))) {
      ny_expand_emit_site(buf, len, cap, stats, "layout-query", name, e->tok,
                          "layout query folds to a compile-time constant when "
                          "names are literals",
                          "emit_layout_query", 1);
    }
    ny_expand_report_expr(e->as.call.callee, buf, len, cap, filter, meta_trace,
                          stats);
    for (size_t i = 0; i < e->as.call.args.len; ++i)
      ny_expand_report_expr(e->as.call.args.data[i].val, buf, len, cap, filter,
                            meta_trace, stats);
    return;
  }
  if (e->kind == NY_E_MEMCALL) {
    if (meta_trace &&
        ny_expand_filter_match(filter, "memcall", e->as.memcall.name, NULL)) {
      ny_expand_emit_site(
          buf, len, cap, stats, "memcall", e->as.memcall.name, e->tok,
          "member-call sugar resolves to module/attached method lookup",
          "lookup_attached_method -> gen_call_expr", 1);
    }
    ny_expand_report_expr(e->as.memcall.target, buf, len, cap, filter,
                          meta_trace, stats);
    for (size_t i = 0; i < e->as.memcall.args.len; ++i)
      ny_expand_report_expr(e->as.memcall.args.data[i].val, buf, len, cap,
                            filter, meta_trace, stats);
    return;
  }
  switch (e->kind) {
  case NY_E_UNARY:
    ny_expand_report_expr(e->as.unary.right, buf, len, cap, filter, meta_trace,
                          stats);
    break;
  case NY_E_BINARY:
    if (meta_trace &&
        ny_expand_filter_match(filter, "operator", e->as.binary.op, NULL)) {
      ny_expand_emit_site(buf, len, cap, stats, "binary-op", e->as.binary.op,
                          e->tok,
                          "typed operator registry can redirect this op during "
                          "semantic/callgen",
                          "operator table -> gen_binary_expr", 1);
    }
    ny_expand_report_expr(e->as.binary.left, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_expr(e->as.binary.right, buf, len, cap, filter, meta_trace,
                          stats);
    break;
  case NY_E_LOGICAL:
    ny_expand_report_expr(e->as.logical.left, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_expr(e->as.logical.right, buf, len, cap, filter,
                          meta_trace, stats);
    break;
  case NY_E_TERNARY:
    ny_expand_report_expr(e->as.ternary.cond, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_expr(e->as.ternary.true_expr, buf, len, cap, filter,
                          meta_trace, stats);
    ny_expand_report_expr(e->as.ternary.false_expr, buf, len, cap, filter,
                          meta_trace, stats);
    break;
  case NY_E_INDEX:
    ny_expand_report_expr(e->as.index.target, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_expr(e->as.index.start, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_expr(e->as.index.stop, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_expr(e->as.index.step, buf, len, cap, filter, meta_trace,
                          stats);
    break;
  case NY_E_LAMBDA:
  case NY_E_FN:
    for (size_t i = 0; i < e->as.lambda.params.len; ++i)
      ny_expand_report_expr(e->as.lambda.params.data[i].def, buf, len, cap,
                            filter, meta_trace, stats);
    ny_expand_report_stmt(e->as.lambda.body, buf, len, cap, NULL, filter,
                          meta_trace, NULL, stats);
    break;
  case NY_E_LIST:
  case NY_E_TUPLE:
  case NY_E_SET:
    for (size_t i = 0; i < e->as.list_like.len; ++i)
      ny_expand_report_expr(e->as.list_like.data[i], buf, len, cap, filter,
                            meta_trace, stats);
    break;
  case NY_E_DICT:
    for (size_t i = 0; i < e->as.dict.pairs.len; ++i) {
      ny_expand_report_expr(e->as.dict.pairs.data[i].key, buf, len, cap, filter,
                            meta_trace, stats);
      ny_expand_report_expr(e->as.dict.pairs.data[i].value, buf, len, cap,
                            filter, meta_trace, stats);
    }
    break;
  case NY_E_ASM:
    for (size_t i = 0; i < e->as.as_asm.args.len; ++i)
      ny_expand_report_expr(e->as.as_asm.args.data[i], buf, len, cap, filter,
                            meta_trace, stats);
    break;
  case NY_E_FSTRING:
    for (size_t i = 0; i < e->as.fstring.parts.len; ++i) {
      if (e->as.fstring.parts.data[i].kind == NY_FSP_EXPR)
        ny_expand_report_expr(e->as.fstring.parts.data[i].as.e, buf, len, cap,
                              filter, meta_trace, stats);
    }
    break;
  case NY_E_MEMBER:
    ny_expand_report_expr(e->as.member.target, buf, len, cap, filter,
                          meta_trace, stats);
    ny_expand_report_expr(e->as.member.computed_name, buf, len, cap, filter,
                          meta_trace, stats);
    break;
  case NY_E_PTR_TYPE:
    ny_expand_report_expr(e->as.ptr_type.target, buf, len, cap, filter,
                          meta_trace, stats);
    break;
  case NY_E_DEREF:
    ny_expand_report_expr(e->as.deref.target, buf, len, cap, filter, meta_trace,
                          stats);
    break;
  case NY_E_SIZEOF:
    ny_expand_report_expr(e->as.szof.target, buf, len, cap, filter, meta_trace,
                          stats);
    break;
  case NY_E_TRY:
    ny_expand_report_expr(e->as.try_expr.target, buf, len, cap, filter,
                          meta_trace, stats);
    break;
  case NY_E_QUOTE:
    if (e->as.quote.expr)
      ny_expand_report_expr(e->as.quote.expr, buf, len, cap, filter, meta_trace,
                            stats);
    break;
  case NY_E_SPLICE:
    if (e->as.splice.expr)
      ny_expand_report_expr(e->as.splice.expr, buf, len, cap, filter,
                            meta_trace, stats);
    break;
  default:
    break;
  }
}

static void ny_expand_report_stmt(stmt_t *s, char **buf, size_t *len,
                                  size_t *cap, const char *source_name,
                                  const char *filter, bool meta_trace,
                                  const char *explain,
                                  ny_expand_stats_t *stats) {
  if (!s)
    return;
  if (source_name && *source_name && !ny_ast_token_in_file(s->tok, source_name))
    return;
  switch (s->kind) {
  case NY_S_LAYOUT:
    if (ny_expand_filter_match(filter, "layout", s->as.layout.name, "derive")) {
      char symbols[512];
      snprintf(symbols, sizeof(symbols),
               "__layout_size __layout_align __layout_offset");
      ny_expand_emit_site(
          buf, len, cap, stats, "layout", s->as.layout.name, s->tok,
          "layout metadata and direct field accessor constants are generated",
          symbols, ny_stmt_input_lines(s));
    }
    for (size_t i = 0; i < s->as.layout.methods.len; ++i)
      ny_expand_report_stmt(s->as.layout.methods.data[i], buf, len, cap, NULL,
                            filter, meta_trace, explain, stats);
    break;
  case NY_S_STRUCT:
    if (ny_expand_filter_match(filter, "struct", s->as.struc.name, "derive")) {
      char symbols[512];
      snprintf(symbols, sizeof(symbols), "%s.init %s.field_offsets",
               s->as.struc.name ? s->as.struc.name : "",
               s->as.struc.name ? s->as.struc.name : "");
      ny_expand_emit_site(buf, len, cap, stats, "struct", s->as.struc.name,
                          s->tok,
                          "typed struct shape feeds layout, field access, and "
                          "constructor lowering",
                          symbols, ny_stmt_input_lines(s));
    }
    for (size_t i = 0; i < s->as.struc.methods.len; ++i)
      ny_expand_report_stmt(s->as.struc.methods.data[i], buf, len, cap, NULL,
                            filter, meta_trace, explain, stats);
    break;
  case NY_S_OPERATOR:
    if (ny_expand_filter_match(filter, "operator", s->as.oper.target,
                               s->as.oper.op)) {
      char name[512];
      snprintf(name, sizeof(name), "%s %s %s: %s -> %s",
               s->as.oper.left_type ? s->as.oper.left_type : "_",
               s->as.oper.op ? s->as.oper.op : "",
               s->as.oper.right_type ? s->as.oper.right_type : "_",
               s->as.oper.return_type ? s->as.oper.return_type : "_",
               s->as.oper.target ? s->as.oper.target : "_");
      ny_expand_emit_site(
          buf, len, cap, stats, "operator", name, s->tok,
          "typed operator dispatch is resolved before runtime fallback",
          "operator registry -> direct call target", ny_stmt_input_lines(s));
    }
    break;
  case NY_S_MACRO:
    if (ny_expand_filter_match(filter, "macro", s->as.macro.name, "template")) {
      ny_expand_emit_site(buf, len, cap, stats, "macro", s->as.macro.name,
                          s->tok,
                          "macro/template body is visible to expansion tooling "
                          "before fallback codegen",
                          "macro.body AST", ny_stmt_input_lines(s));
    }
    ny_expand_report_stmt(s->as.macro.body, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    break;
  case NY_S_FUNC:
    if (explain && *explain &&
        ny_expand_filter_match(explain, "func", s->as.fn.name, NULL)) {
      char symbols[512];
      snprintf(symbols, sizeof(symbols), "llvm=%s argc=%zu return=%s",
               s->as.fn.link_name ? s->as.fn.link_name
                                  : (s->as.fn.name ? s->as.fn.name : "<anon>"),
               s->as.fn.params.len,
               s->as.fn.return_type ? s->as.fn.return_type : "dynamic");
      ny_expand_emit_site(buf, len, cap, stats, "specialization", s->as.fn.name,
                          s->tok,
                          "specialization candidate: typed params/return let "
                          "callgen skip dynamic ABI work",
                          symbols, ny_stmt_input_lines(s));
    }
    for (size_t i = 0; i < s->as.fn.params.len; ++i)
      ny_expand_report_expr(s->as.fn.params.data[i].def, buf, len, cap, filter,
                            meta_trace, stats);
    ny_expand_report_stmt(s->as.fn.body, buf, len, cap, NULL, filter,
                          meta_trace, NULL, stats);
    break;
  case NY_S_LEMMA:
    if (meta_trace &&
        ny_expand_filter_match(filter, "lemma", s->as.lemma.name, NULL)) {
      ny_expand_emit_site(
          buf, len, cap, stats, "lemma", s->as.lemma.name, s->tok,
          "lemma proposition is verified at compile-time", "proof pipeline", 1);
    }
    for (size_t i = 0; i < s->as.lemma.params.len; ++i)
      ny_expand_report_expr(s->as.lemma.params.data[i].def, buf, len, cap,
                            filter, meta_trace, stats);
    ny_expand_report_expr(s->as.lemma.proposition, buf, len, cap, filter,
                          meta_trace, stats);
    break;
  case NY_S_EXTERN:
    if (meta_trace &&
        ny_expand_filter_match(filter, "extern", s->as.ext.name, NULL)) {
      ny_expand_emit_site(
          buf, len, cap, stats, "extern", s->as.ext.name, s->tok,
          "extern declaration creates a typed ABI boundary without Ny wrapper "
          "code",
          s->as.ext.link_name ? s->as.ext.link_name : s->as.ext.name,
          ny_stmt_input_lines(s));
    }
    break;
  case NY_S_MODULE:
    if (meta_trace &&
        ny_expand_filter_match(filter, "module", s->as.module.name, NULL)) {
      ny_expand_emit_site(
          buf, len, cap, stats, "module", s->as.module.name, s->tok,
          "module body is scoped, exported, and contributes import aliases",
          "module scope + alias table", ny_stmt_input_lines(s));
    }
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_expand_report_stmt(s->as.module.body.data[i], buf, len, cap, NULL,
                            filter, meta_trace, explain, stats);
    break;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      ny_expand_report_stmt(s->as.block.body.data[i], buf, len, cap, NULL,
                            filter, meta_trace, explain, stats);
    break;
  case NY_S_VAR:
    for (size_t i = 0; i < s->as.var.exprs.len; ++i)
      ny_expand_report_expr(s->as.var.exprs.data[i], buf, len, cap, filter,
                            meta_trace, stats);
    break;
  case NY_S_EXPR:
    ny_expand_report_expr(s->as.expr.expr, buf, len, cap, filter, meta_trace,
                          stats);
    break;
  case NY_S_IF:
    ny_expand_report_stmt(s->as.iff.init, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    ny_expand_report_expr(s->as.iff.test, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_stmt(s->as.iff.conseq, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    ny_expand_report_stmt(s->as.iff.alt, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    break;
  case NY_S_GUARD:
    ny_expand_report_expr(s->as.guard.value, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_stmt(s->as.guard.fallback, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    break;
  case NY_S_WHILE:
    ny_expand_report_stmt(s->as.whl.init, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    ny_expand_report_expr(s->as.whl.test, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_stmt(s->as.whl.update, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    ny_expand_report_stmt(s->as.whl.body, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    break;
  case NY_S_FOR:
    ny_expand_report_stmt(s->as.fr.init, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    ny_expand_report_expr(s->as.fr.cond, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_expr(s->as.fr.iterable, buf, len, cap, filter, meta_trace,
                          stats);
    ny_expand_report_stmt(s->as.fr.update, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    ny_expand_report_stmt(s->as.fr.body, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    break;
  case NY_S_RETURN:
    ny_expand_report_expr(s->as.ret.value, buf, len, cap, filter, meta_trace,
                          stats);
    break;
  case NY_S_DEFER:
    ny_expand_report_stmt(s->as.de.body, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    break;
  case NY_S_TRY:
    ny_expand_report_stmt(s->as.tr.body, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    ny_expand_report_stmt(s->as.tr.handler, buf, len, cap, NULL, filter,
                          meta_trace, explain, stats);
    break;
  case NY_S_MATCH:
    ny_expand_report_expr(s->as.match.test, buf, len, cap, filter, meta_trace,
                          stats);
    for (size_t i = 0; i < s->as.match.arms.len; ++i) {
      match_arm_t *arm = &s->as.match.arms.data[i];
      for (size_t j = 0; j < arm->patterns.len; ++j)
        ny_expand_report_expr(arm->patterns.data[j], buf, len, cap, filter,
                              meta_trace, stats);
      ny_expand_report_expr(arm->guard, buf, len, cap, filter, meta_trace,
                            stats);
      ny_expand_report_stmt(arm->conseq, buf, len, cap, NULL, filter,
                            meta_trace, explain, stats);
    }
    ny_expand_report_stmt(s->as.match.default_conseq, buf, len, cap, NULL,
                          filter, meta_trace, explain, stats);
    break;
  case NY_S_IMPL:
    if (meta_trace &&
        ny_expand_filter_match(filter, "impl", s->as.impl.type_name, NULL)) {
      ny_expand_emit_site(
          buf, len, cap, stats, "impl", s->as.impl.type_name, s->tok,
          "impl block attaches method names to a concrete owner type",
          "attached method table", ny_stmt_input_lines(s));
    }
    for (size_t i = 0; i < s->as.impl.methods.len; ++i)
      ny_expand_report_stmt(s->as.impl.methods.data[i], buf, len, cap, NULL,
                            filter, meta_trace, explain, stats);
    break;
  default:
    break;
  }
}

char *ny_ast_expand_report(program_t *prog, const char *source_name,
                           const char *filter,
                           const char *explain_specialization, bool meta_trace,
                           bool include_json) {
  size_t len = 0, cap = 8192;
  char *buf = (char *)(uintptr_t)rt_malloc(cap);
  const char *tree_filter =
      (filter && *filter) ? filter
                          : ((explain_specialization && *explain_specialization)
                                 ? explain_specialization
                                 : NULL);
  ny_expand_stats_t stats = {0};
  for (size_t i = 0; prog && i < prog->body.len; ++i) {
    stmt_t *s = prog->body.data[i];
    if (ny_ast_token_in_file(s->tok, source_name))
      ny_expand_count_stmt(s, &stats);
  }

  append(&buf, &len, &cap, "%s%sEXPAND%s %s\n", clr(NY_CLR_BOLD),
         clr(NY_CLR_CYAN), clr(NY_CLR_RESET),
         source_name ? source_name : "<all>");
  ny_expand_report_rule(&buf, &len, &cap);
  ny_expand_report_kv(&buf, &len, &cap, "stats",
                      "fn=%zu ext=%zu layout=%zu struct=%zu module=%zu op=%zu "
                      "macro=%zu ct=%zu call=%zu",
                      stats.funcs, stats.externs, stats.layouts, stats.structs,
                      stats.modules, stats.operators, stats.macros,
                      stats.comptime_exprs, stats.calls);
  if (filter && *filter)
    ny_expand_report_kv(&buf, &len, &cap, "filter", "%s", filter);
  if (explain_specialization && *explain_specialization)
    ny_expand_report_kv(&buf, &len, &cap, "spec", "%s", explain_specialization);
  if (meta_trace)
    ny_expand_report_kv(&buf, &len, &cap, "trace",
                        "calls/operators/extern/module/impl included");

  append(&buf, &len, &cap, "\n");
  ny_expand_report_section(&buf, &len, &cap, "graph");
  size_t before_sites = stats.matched_sites;
  for (size_t i = 0; prog && i < prog->body.len; ++i)
    ny_expand_report_stmt(prog->body.data[i], &buf, &len, &cap, source_name,
                          tree_filter, meta_trace, explain_specialization,
                          &stats);
  if (stats.matched_sites == before_sites)
    append(&buf, &len, &cap, "  %s(no expansion sites matched)%s\n",
           clr(NY_CLR_GRAY), clr(NY_CLR_RESET));
  ny_expand_report_kv(&buf, &len, &cap, "matched", "%zu site(s)",
                      stats.matched_sites - before_sites);
  ny_expand_report_kv(
      &buf, &len, &cap, "hint",
      "use --meta-trace for call/op graph; --expand-json for AST");

  if (include_json) {
    append(&buf, &len, &cap, "\n");
    ny_expand_report_section(&buf, &len, &cap, "ast-json");
    char *json =
        tree_filter && *tree_filter
            ? ny_ast_to_json_filtered_by_name(prog, source_name, tree_filter)
            : ny_ast_to_json_filtered(prog, source_name);
    append(&buf, &len, &cap, "%s\n", json ? json : "[]");
    if (json)
      rt_free((int64_t)(uintptr_t)json);
  }
  return buf;
}

/*
 * Implicit RAII cleanup for raw owners (`--heap=raii`, `--mode=safe`).
 *
 * `with ptr p = alloc { body }` desugars at parse time to
 *
 *    def p = alloc; defer { if p != 0 { free(p) } }; body
 *
 * so the supported implicit shape inserts exactly that defer after a local
 * declaration. The inserted defer is ordinary AST: it reaches NYIR and every
 * backend through the same lowering as an authored defer, including block
 * exit, return, break, continue, and panic.
 *
 * The analysis is deliberately conservative and syntactic. A declaration is
 * eligible only when it binds one name to a raw allocation call and every
 * later use in the same block is a raw access through a known intrinsic
 * (`load*`/`store*`, `memset`, `memcpy`, `__copy_mem`, `ptr_add`/`ptr_sub`),
 * an index into the pointer, a pointer offset, or a nil test. Returning,
 * storing, aliasing into another binding, passing to any other callee,
 * capturing in a lambda, taking the address, exposing to a defer, or
 * explicitly freeing the pointer all leave the declaration on the previous
 * manual contract, so an escaping owner is never released at scope exit.
 */
#include "code/lang/ny/parser/visitor.h"

typedef struct ny_cleanup_scan_t {
  const char *name;
  bool found;
} ny_cleanup_scan_t;

static bool ny_cleanup_scan_expr_pre(ny_visitor_t *v, expr_t *e) {
  ny_cleanup_scan_t *scan = (ny_cleanup_scan_t *)v->ctx;
  if (scan->found || !e)
    return false;
  if (e->kind == NY_E_IDENT && e->as.ident.name &&
      strcmp(e->as.ident.name, scan->name) == 0) {
    scan->found = true;
    return false;
  }
  return true;
}

static bool ny_cleanup_scan_stmt_pre(ny_visitor_t *v, stmt_t *s) {
  ny_cleanup_scan_t *scan = (ny_cleanup_scan_t *)v->ctx;
  (void)s;
  return !scan->found;
}

static bool ny_cleanup_name_in_expr(expr_t *e, const char *name) {
  if (!e || !name)
    return false;
  ny_cleanup_scan_t scan = {.name = name, .found = false};
  ny_visitor_t v = {.ctx = &scan,
                    .visit_expr_pre = ny_cleanup_scan_expr_pre,
                    .visit_expr_post = NULL,
                    .visit_stmt_pre = ny_cleanup_scan_stmt_pre,
                    .visit_stmt_post = NULL};
  ny_visit_expr(&v, e);
  return scan.found;
}

static bool ny_cleanup_name_in_stmt(stmt_t *s, const char *name) {
  if (!s || !name)
    return false;
  ny_cleanup_scan_t scan = {.name = name, .found = false};
  ny_visitor_t v = {.ctx = &scan,
                    .visit_expr_pre = ny_cleanup_scan_expr_pre,
                    .visit_expr_post = NULL,
                    .visit_stmt_pre = ny_cleanup_scan_stmt_pre,
                    .visit_stmt_post = NULL};
  ny_visit_stmt(&v, s);
  return scan.found;
}

static bool ny_cleanup_is_raw_alloc(const char *name) {
  return name &&
         (strcmp(name, "malloc") == 0 || strcmp(name, "zalloc") == 0 ||
          strcmp(name, "calloc_raw") == 0 || strcmp(name, "__malloc") == 0);
}

static bool ny_cleanup_is_raw_access(const char *name) {
  static const char *const allowed[] = {
      "load8",    "load16",    "load32",      "load64",      "store8",
      "store16",  "store32",   "store64",     "load32_f32",  "store32_f32",
      "load_f64", "store_f64", "memset",      "memcpy",      "__copy_mem",
      "ptr_add",  "ptr_sub",   "ptr_add_i64", "ptr_sub_i64",
  };
  if (!name)
    return false;
  for (size_t i = 0; i < sizeof(allowed) / sizeof(allowed[0]); i++)
    if (strcmp(name, allowed[i]) == 0)
      return true;
  return false;
}

static bool ny_cleanup_is_offset(const char *name) {
  return name &&
         (strcmp(name, "ptr_add") == 0 || strcmp(name, "ptr_sub") == 0 ||
          strcmp(name, "ptr_add_i64") == 0 || strcmp(name, "ptr_sub_i64") == 0);
}

static bool ny_cleanup_is_zero(const expr_t *e) {
  if (!e)
    return false;
  if (e->kind == NY_E_LITERAL)
    return e->as.literal.kind == NY_LIT_INT && e->as.literal.as.i == 0;
  return e->kind == NY_E_IDENT && e->as.ident.name &&
         strcmp(e->as.ident.name, "nil") == 0;
}

static bool ny_cleanup_ptr_value_ok(const expr_t *e, const char *name);

static bool ny_cleanup_args_mention(const ny_call_arg_list *args, size_t from,
                                    const char *name) {
  if (!args)
    return false;
  for (size_t i = from; i < args->len; i++)
    if (ny_cleanup_name_in_expr(args->data[i].val, name))
      return true;
  return false;
}

static bool ny_cleanup_ptr_value_ok(const expr_t *e, const char *name) {
  if (!e)
    return false;
  switch (e->kind) {
  case NY_E_IDENT:
    return ny_expr_ident_is_name(e, name);
  case NY_E_BINARY:
    if (e->as.binary.op && (strcmp(e->as.binary.op, "+") == 0 ||
                            strcmp(e->as.binary.op, "-") == 0))
      return ny_cleanup_ptr_value_ok(e->as.binary.left, name) &&
             !ny_cleanup_name_in_expr(e->as.binary.right, name);
    return false;
  case NY_E_CALL:
    if (e->as.call.callee && e->as.call.callee->kind == NY_E_IDENT &&
        ny_cleanup_is_offset(e->as.call.callee->as.ident.name) &&
        e->as.call.args.len >= 1)
      return ny_cleanup_ptr_value_ok(e->as.call.args.data[0].val, name) &&
             !ny_cleanup_args_mention(&e->as.call.args, 1, name);
    return false;
  default:
    return false;
  }
}

/*
 * A boolean condition may test the owner for nil; anything else escapes.
 */
static bool ny_cleanup_bool_ok(expr_t *e, const char *name) {
  if (!e)
    return true;
  if (!ny_cleanup_name_in_expr(e, name))
    return true;
  if (e->kind == NY_E_IDENT)
    return ny_expr_ident_is_name(e, name);
  if (e->kind == NY_E_UNARY && e->as.unary.op &&
      strcmp(e->as.unary.op, "!") == 0)
    return ny_cleanup_bool_ok(e->as.unary.right, name);
  if (e->kind == NY_E_LOGICAL)
    return ny_cleanup_bool_ok(e->as.logical.left, name) &&
           ny_cleanup_bool_ok(e->as.logical.right, name);
  if (e->kind == NY_E_BINARY && e->as.binary.op &&
      (strcmp(e->as.binary.op, "==") == 0 ||
       strcmp(e->as.binary.op, "!=") == 0)) {
    if (ny_cleanup_is_zero(e->as.binary.right))
      return ny_cleanup_ptr_value_ok(e->as.binary.left, name);
    if (ny_cleanup_is_zero(e->as.binary.left))
      return ny_cleanup_ptr_value_ok(e->as.binary.right, name);
    return false;
  }
  return false;
}

/*
 * Every occurrence of `name` in `e` is an allowed raw-access position. Value
 * expressions may combine a raw read with ordinary arithmetic (`total +=
 * load8(p, i)`), so the walk recurses through parents; only leaves that hand
 * the pointer to something unknown, store it, or return it fail.
 */
static bool ny_cleanup_expr_ok(expr_t *e, const char *name) {
  if (!e)
    return true;
  if (!ny_cleanup_name_in_expr(e, name))
    return true;
  switch (e->kind) {
  case NY_E_CALL:
    if (e->as.call.callee && e->as.call.callee->kind == NY_E_IDENT &&
        ny_cleanup_is_raw_access(e->as.call.callee->as.ident.name) &&
        e->as.call.args.len >= 1)
      return ny_cleanup_ptr_value_ok(e->as.call.args.data[0].val, name) &&
             !ny_cleanup_args_mention(&e->as.call.args, 1, name);
    /*
     * Passing the owner to any other callee may retain or store it.
     */
    return false;
  case NY_E_INDEX:
    return (ny_cleanup_name_in_expr(e->as.index.target, name)
                ? ny_cleanup_ptr_value_ok(e->as.index.target, name)
                : true) &&
           ny_cleanup_expr_ok(e->as.index.start, name) &&
           ny_cleanup_expr_ok(e->as.index.stop, name) &&
           ny_cleanup_expr_ok(e->as.index.step, name);
  case NY_E_BINARY:
    if (e->as.binary.op && (strcmp(e->as.binary.op, "==") == 0 ||
                            strcmp(e->as.binary.op, "!=") == 0))
      return ny_cleanup_bool_ok(e, name);
    return ny_cleanup_expr_ok(e->as.binary.left, name) &&
           ny_cleanup_expr_ok(e->as.binary.right, name);
  case NY_E_LOGICAL:
    return ny_cleanup_bool_ok(e->as.logical.left, name) &&
           ny_cleanup_bool_ok(e->as.logical.right, name);
  case NY_E_UNARY:
    if (e->as.unary.op && strcmp(e->as.unary.op, "!") == 0)
      return ny_cleanup_bool_ok(e->as.unary.right, name);
    return ny_cleanup_expr_ok(e->as.unary.right, name);
  case NY_E_TERNARY:
    return ny_cleanup_bool_ok(e->as.ternary.cond, name) &&
           ny_cleanup_expr_ok(e->as.ternary.true_expr, name) &&
           ny_cleanup_expr_ok(e->as.ternary.false_expr, name);
  case NY_E_DEREF:
    return ny_cleanup_ptr_value_ok(e->as.deref.target, name);
  case NY_E_TRY:
    return ny_cleanup_expr_ok(e->as.try_expr.target, name);
  default:
    /*
     * A bare identifier, container/string storage, a lambda capture, or an
     * unrecognized shape hands the pointer to something the pass cannot
     * bound.
     */
    return false;
  }
}

/*
 * Every occurrence of `name` in `s` is an allowed raw-access position.
 */
static bool ny_cleanup_stmt_ok(stmt_t *s, const char *name) {
  if (!s)
    return true;
  if (!ny_cleanup_name_in_stmt(s, name))
    return true;
  switch (s->kind) {
  case NY_S_EXPR:
    return ny_cleanup_expr_ok(s->as.expr.expr, name);
  case NY_S_VAR:
    if (s->as.var.is_decl) /* a second binding aliases the owner */
      return false;
    for (size_t i = 0; i < s->as.var.names.len; i++)
      if (s->as.var.names.data[i] && strcmp(s->as.var.names.data[i], name) == 0)
        return false; /* reassignment of the owner */
    for (size_t i = 0; i < s->as.var.exprs.len; i++)
      if (!ny_cleanup_expr_ok(s->as.var.exprs.data[i], name))
        return false;
    return true;
  case NY_S_IF:
    return ny_cleanup_stmt_ok(s->as.iff.init, name) &&
           ny_cleanup_bool_ok(s->as.iff.test, name) &&
           ny_cleanup_stmt_ok(s->as.iff.conseq, name) &&
           ny_cleanup_stmt_ok(s->as.iff.alt, name);
  case NY_S_WHILE:
    return ny_cleanup_stmt_ok(s->as.whl.init, name) &&
           ny_cleanup_bool_ok(s->as.whl.test, name) &&
           ny_cleanup_stmt_ok(s->as.whl.body, name) &&
           ny_cleanup_stmt_ok(s->as.whl.update, name);
  case NY_S_FOR:
    return ny_cleanup_stmt_ok(s->as.fr.init, name) &&
           ny_cleanup_bool_ok(s->as.fr.cond, name) &&
           !ny_cleanup_name_in_expr(s->as.fr.iterable, name) &&
           ny_cleanup_stmt_ok(s->as.fr.update, name) &&
           ny_cleanup_stmt_ok(s->as.fr.body, name);
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; i++)
      if (!ny_cleanup_stmt_ok(s->as.block.body.data[i], name))
        return false;
    return true;
  case NY_S_MATCH:
    if (!ny_cleanup_expr_ok(s->as.match.test, name))
      return false;
    for (size_t i = 0; i < s->as.match.arms.len; i++) {
      match_arm_t *arm = &s->as.match.arms.data[i];
      for (size_t p = 0; p < arm->patterns.len; p++)
        if (ny_cleanup_name_in_expr(arm->patterns.data[p], name))
          return false;
      if (ny_cleanup_name_in_expr(arm->guard, name) ||
          !ny_cleanup_stmt_ok(arm->conseq, name))
        return false;
    }
    return ny_cleanup_stmt_ok(s->as.match.default_conseq, name);
  case NY_S_TRY:
    return ny_cleanup_stmt_ok(s->as.tr.body, name) &&
           ny_cleanup_stmt_ok(s->as.tr.handler, name);
  default:
    /*
     * Returned, stored, deferred, address-taken, or any unrecognized use.
     */
    return false;
  }
}

static bool ny_cleanup_decl_eligible(stmt_t *s, const char *user_filename,
                                     const char **out_name) {
  if (!user_filename || !s->tok.filename ||
      strcmp(s->tok.filename, user_filename) != 0)
    return false;
  if (!s || s->kind != NY_S_VAR || !s->as.var.is_decl || s->as.var.is_del ||
      s->as.var.is_destructure)
    return false;
  if (s->as.var.names.len != 1 || s->as.var.exprs.len != 1)
    return false;
  const char *name = s->as.var.names.data[0];
  if (!name || !*name || strcmp(name, "_") == 0)
    return false;
  const char *type = s->as.var.types.len ? s->as.var.types.data[0] : NULL;
  if (type && *type && strcmp(type, "ptr") != 0 && strcmp(type, "?ptr") != 0)
    return false;
  expr_t *init = s->as.var.exprs.data[0];
  if (!init || init->kind != NY_E_CALL || !init->as.call.callee ||
      init->as.call.callee->kind != NY_E_IDENT)
    return false;
  if (!ny_cleanup_is_raw_alloc(init->as.call.callee->as.ident.name))
    return false;
  *out_name = name;
  return true;
}

/*
 * Arena-backed vector growth: AST storage outlives any realloc-based vec.
 */
static bool ny_cleanup_push(arena_t *arena, void **data, size_t *len,
                            size_t *cap, size_t elem_size, const void *value) {
  if (*len == *cap) {
    size_t grown_cap = *cap ? *cap * 2 : 4;
    if (grown_cap > SIZE_MAX / elem_size)
      return false;
    void *grown = arena_alloc(arena, grown_cap * elem_size);
    if (!grown)
      return false;
    if (*len)
      memcpy(grown, *data, *len * elem_size);
    *data = grown;
    *cap = grown_cap;
  }
  memcpy((char *)*data + (*len) * elem_size, value, elem_size);
  *len += 1;
  return true;
}

static expr_t *ny_cleanup_ident(arena_t *arena, token_t tok, const char *name) {
  expr_t *e = expr_new(arena, NY_E_IDENT, tok);
  if (e)
    e->as.ident.name = name;
  return e;
}

static stmt_t *ny_cleanup_make_defer(arena_t *arena, token_t tok,
                                     const char *name) {
  stmt_t *defer = stmt_new(arena, NY_S_DEFER, tok);
  stmt_t *guard = stmt_new(arena, NY_S_IF, tok);
  stmt_t *conseq = stmt_new(arena, NY_S_BLOCK, tok);
  stmt_t *call_stmt = stmt_new(arena, NY_S_EXPR, tok);
  expr_t *call = expr_new(arena, NY_E_CALL, tok);
  expr_t *test = expr_new(arena, NY_E_BINARY, tok);
  expr_t *zero = expr_new(arena, NY_E_LITERAL, tok);
  call_arg_t arg = {0};
  if (!defer || !guard || !conseq || !call_stmt || !call || !test || !zero)
    return NULL;
  /*
   * `if name != 0 { free(name) }`
   */
  test->as.binary.op = "!=";
  test->as.binary.left = ny_cleanup_ident(arena, tok, name);
  zero->as.literal.kind = NY_LIT_INT;
  zero->as.literal.as.i = 0;
  test->as.binary.right = zero;
  guard->as.iff.test = test;
  call->as.call.callee = ny_cleanup_ident(arena, tok, "free");
  arg.val = ny_cleanup_ident(arena, tok, name);
  if (!ny_cleanup_push(arena, (void **)&call->as.call.args.data,
                       &call->as.call.args.len, &call->as.call.args.cap,
                       sizeof(arg), &arg))
    return NULL;
  call_stmt->as.expr.expr = call;
  if (!ny_cleanup_push(arena, (void **)&conseq->as.block.body.data,
                       &conseq->as.block.body.len, &conseq->as.block.body.cap,
                       sizeof(call_stmt), &call_stmt))
    return NULL;
  guard->as.iff.conseq = conseq;
  stmt_t *body = stmt_new(arena, NY_S_BLOCK, tok);
  if (!body ||
      !ny_cleanup_push(arena, (void **)&body->as.block.body.data,
                       &body->as.block.body.len, &body->as.block.body.cap,
                       sizeof(guard), &guard))
    return NULL;
  defer->as.de.body = body;
  return defer;
}

static void ny_cleanup_walk_stmt(arena_t *arena, stmt_t *s,
                                 const char *user_filename);
static void ny_cleanup_walk_list(arena_t *arena, ny_stmt_list *list,
                                 const char *user_filename);

static void ny_cleanup_walk_list(arena_t *arena, ny_stmt_list *list,
                                 const char *user_filename) {
  if (!list)
    return;
  for (size_t i = 0; i < list->len; i++) {
    stmt_t *s = list->data[i];
    const char *name = NULL;
    ny_cleanup_walk_stmt(arena, s, user_filename);
    if (!ny_cleanup_decl_eligible(s, user_filename, &name))
      continue;
    bool eligible = true;
    for (size_t j = i + 1; j < list->len; j++) {
      if (!ny_cleanup_stmt_ok(list->data[j], name)) {
        eligible = false;
        break;
      }
    }
    if (!eligible)
      continue;
    stmt_t *defer = ny_cleanup_make_defer(arena, s->tok, name);
    if (!defer)
      continue;
    if (!ny_cleanup_push(arena, (void **)&list->data, &list->len, &list->cap,
                         sizeof(stmt_t *), &defer))
      continue;
    size_t moved = list->len - (i + 2);
    if (moved)
      memmove(&list->data[i + 2], &list->data[i + 1],
              moved * sizeof(list->data[0]));
    list->data[i + 1] = defer;
    i += 1; /* skip the inserted defer; the next statement follows it */
  }
}

static void ny_cleanup_walk_stmt(arena_t *arena, stmt_t *s,
                                 const char *user_filename) {
  if (!s)
    return;
  switch (s->kind) {
  case NY_S_BLOCK:
    ny_cleanup_walk_list(arena, &s->as.block.body, user_filename);
    break;
  case NY_S_MODULE:
    ny_cleanup_walk_list(arena, &s->as.module.body, user_filename);
    break;
  case NY_S_FUNC:
    ny_cleanup_walk_stmt(arena, s->as.fn.body, user_filename);
    break;
  case NY_S_IF:
    ny_cleanup_walk_stmt(arena, s->as.iff.init, user_filename);
    ny_cleanup_walk_stmt(arena, s->as.iff.conseq, user_filename);
    ny_cleanup_walk_stmt(arena, s->as.iff.alt, user_filename);
    break;
  case NY_S_WHILE:
    ny_cleanup_walk_stmt(arena, s->as.whl.init, user_filename);
    ny_cleanup_walk_stmt(arena, s->as.whl.body, user_filename);
    ny_cleanup_walk_stmt(arena, s->as.whl.update, user_filename);
    break;
  case NY_S_FOR:
    ny_cleanup_walk_stmt(arena, s->as.fr.init, user_filename);
    ny_cleanup_walk_stmt(arena, s->as.fr.update, user_filename);
    ny_cleanup_walk_stmt(arena, s->as.fr.body, user_filename);
    break;
  case NY_S_TRY:
    ny_cleanup_walk_stmt(arena, s->as.tr.body, user_filename);
    ny_cleanup_walk_stmt(arena, s->as.tr.handler, user_filename);
    break;
  case NY_S_DEFER:
    ny_cleanup_walk_stmt(arena, s->as.de.body, user_filename);
    break;
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len; i++)
      ny_cleanup_walk_stmt(arena, s->as.match.arms.data[i].conseq,
                           user_filename);
    ny_cleanup_walk_stmt(arena, s->as.match.default_conseq, user_filename);
    break;
  case NY_S_TRAIT:
    ny_cleanup_walk_list(arena, &s->as.trait.methods, user_filename);
    break;
  case NY_S_IMPL:
    ny_cleanup_walk_list(arena, &s->as.impl.methods, user_filename);
    break;
  default:
    break;
  }
}

void ny_ast_insert_implicit_cleanup(program_t *prog, arena_t *ast_arena,
                                    const char *user_filename) {
  if (!prog || !ast_arena || !user_filename)
    return;
  ny_cleanup_walk_list(ast_arena, &prog->body, user_filename);
}
