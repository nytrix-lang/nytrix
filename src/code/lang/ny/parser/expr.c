/*
 * Expression parser: infix/precedence-climbing expression parsing
 * including operators, calls, lambdas, and dotted-field access.
 */
#include "base/ascii.h"
#include "base/debug.h"
#include "internal.h"
#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <stdint.h>

static inline bool expr_ast_build_fast(void) {
  static _Atomic int no_ast_build_fast = -1;
  return !ny_env_flag_cached(&no_ast_build_fast, "NYTRIX_NO_AST_BUILD_FAST", false);
}

static inline bool expr_binop_dedup_enabled(void) {
  static _Atomic int no_ast_name_dedup = -1;
  return !ny_env_flag_cached(&no_ast_name_dedup, "NYTRIX_NO_AST_NAME_DEDUP", false);
}

static bool suffix_eq(const char *s, size_t len, const char *lit) {
  size_t llen = strlen(lit);
  if (len != llen)
    return false;
  for (size_t i = 0; i < llen; i++) {
    if (tolower((unsigned char)s[i]) != lit[i])
      return false;
  }
  return true;
}

/*
 * Structured inline assembly is deliberately only syntax sugar.  It is
 * normalized here to NY_E_ASM, the exact node used by asm("...", "...", ...),
 * so constraints and backend emission cannot drift between spellings.
 */
typedef struct ny_structured_asm_operand {
  const char *name;
  const char *constraint;
  expr_t *value;
  bool output;
} ny_structured_asm_operand_t;

static bool ny_asm_token_is(token_t tok, const char *text) {
  size_t n = strlen(text);
  return tok.len == n && memcmp(tok.lexeme, text, n) == 0;
}

static const char *ny_asm_constraint_for_class(parser_t *p, token_t tok) {
  if (ny_asm_token_is(tok, "reg"))
    return "r";
  if (ny_asm_token_is(tok, "freg"))
    return "f";
  if (ny_asm_token_is(tok, "imm"))
    return "I";
  parser_error(p, tok, "asm operand class must be reg, freg, or imm", NULL);
  return "r";
}

/*
 * Keep compact asm constraints within the target-independent subset that the
 * NYIR lowering understands.  Without this check an unknown GCC constraint
 * is silently treated as a register and only fails (or miscompiles) in one
 * backend.  Structured asm already reaches this subset through its class
 * parser; compact asm must get the same source-level diagnostic.
 */
static bool ny_asm_compact_constraint_valid(const char *constraints,
                                            size_t *input_count) {
  const char *p = constraints ? constraints : "";
  size_t inputs = 0;
  while (*p) {
    while (*p == ',' || isspace((unsigned char)*p))
      p++;
    bool output = false;
    bool readwrite = false;
    while (*p == '=' || *p == '+' || *p == '&' || *p == '%' || *p == '*' ||
           *p == '?' || *p == '!') {
      output |= *p == '=';
      readwrite |= *p == '+';
      p++;
    }
    if (!*p)
      break;
    bool clobber = *p == '~' && p[1] == '{';
    if (clobber) {
      const char *end = strchr(p + 2, '}');
      if (!end)
        return false;
      p = end + 1;
    } else if (*p == '{') {
      const char *end = strchr(p + 1, '}');
      if (!end || end == p + 1)
        return false;
      p = end + 1;
    } else if (isdigit((unsigned char)*p)) {
      while (isdigit((unsigned char)*p))
        p++;
    } else {
      char c = *p++;
      if (!(c == 'r' || c == 'g' || c == 'f' || c == 'x' || c == 'v' ||
            c == 'w' || c == 'q' || c == 'a' || c == 'b' || c == 'c' ||
            c == 'd' || c == 'D' || c == 'm' || c == 'Q' || c == 'U' ||
            c == 'i' || c == 'n' || (c >= 'I' && c <= 'P') || c == 'S'))
        return false;
    }
    if (!clobber && (!output || readwrite))
      inputs++;
    while (*p && *p != ',') {
      if (*p == '|') {
        p++;
        break;
      }
      if (isspace((unsigned char)*p)) {
        p++;
        continue;
      }
      if (*p == '~' || *p == '{' || isdigit((unsigned char)*p))
        break;
      return false;
    }
  }
  if (input_count)
    *input_count = inputs;
  return true;
}

static bool ny_asm_template_valid(const char *code) {
  if (!code)
    return false;
  while (*code && isspace((unsigned char)*code))
    code++;
  return *code != '\0';
}

static bool ny_asm_append(char *buf, size_t cap, size_t *len, const char *text,
                          size_t text_len) {
  if (!buf || !len || !text || *len + text_len + 1 > cap)
    return false;
  memcpy(buf + *len, text, text_len);
  *len += text_len;
  buf[*len] = '\0';
  return true;
}

static bool ny_asm_append_cstr(char *buf, size_t cap, size_t *len,
                               const char *text) {
  return ny_asm_append(buf, cap, len, text, strlen(text));
}

static bool ny_asm_append_template_line(parser_t *p, char *dst, size_t cap,
                                        size_t *dst_len, const char *start,
                                        const ny_structured_asm_operand_t *ops,
                                        size_t op_count) {
  const char *end = start;
  while (*end && *end != '\n' && *end != ';')
    end++;
  for (const char *at = start; at < end;) {
    if ((unsigned char)*at == '_' || isalpha((unsigned char)*at)) {
      const char *word = at++;
      while (at < end &&
             ((unsigned char)*at == '_' || isalnum((unsigned char)*at)))
        at++;
      size_t word_len = (size_t)(at - word);
      size_t operand = op_count;
      for (size_t i = 0; i < op_count; ++i) {
        if (ops[i].name && strlen(ops[i].name) == word_len &&
            memcmp(ops[i].name, word, word_len) == 0) {
          /*
           * Backend constraints are normalized as outputs first, then
           * inputs, even when the block spells its input before `out`.
           */
          size_t outputs = 0, prior_inputs = 0;
          for (size_t j = 0; j < op_count; ++j)
            outputs += ops[j].output ? 1u : 0u;
          for (size_t j = 0; j < i; ++j)
            prior_inputs += ops[j].output ? 0u : 1u;
          operand = ops[i].output ? 0 : outputs;
          operand += ops[i].output ? 0 : prior_inputs;
          if (ops[i].output)
            for (size_t j = 0; j < i; ++j)
              if (ops[j].output)
                operand++;
          break;
        }
      }
      if (operand < op_count) {
        char ref[24];
        int n = snprintf(ref, sizeof(ref), "$%zu", operand);
        if (n < 0 || !ny_asm_append(dst, cap, dst_len, ref, (size_t)n)) {
          parser_error(p, p->cur, "structured asm template is too long", NULL);
          return false;
        }
      } else if (!ny_asm_append(dst, cap, dst_len, word, word_len)) {
        parser_error(p, p->cur, "structured asm template is too long", NULL);
        return false;
      }
      continue;
    }
    if (!ny_asm_append(dst, cap, dst_len, at, 1)) {
      parser_error(p, p->cur, "structured asm template is too long", NULL);
      return false;
    }
    at++;
  }
  return ny_asm_append(dst, cap, dst_len, "\n", 1);
}

static expr_t *ny_parse_structured_asm(parser_t *p, token_t asm_tok) {
  enum { NY_ASM_OPERAND_MAX = 32, NY_ASM_TEXT_MAX = 4096 };
  expr_t *e = expr_new(p->arena, NY_E_ASM, asm_tok);
  ny_structured_asm_operand_t ops[NY_ASM_OPERAND_MAX] = {0};
  size_t op_count = 0;
  char code[NY_ASM_TEXT_MAX] = {0};
  size_t code_len = 0;
  char constraints[NY_ASM_TEXT_MAX] = {0};
  size_t constraints_len = 0;
  char clobbers[NY_ASM_TEXT_MAX] = {0};
  size_t clobbers_len = 0;
  bool saw_instruction = false;

  parser_expect(p, NY_T_LBRACE, "'{' after asm", NULL);
  while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF) {
    if (p->cur.kind == NY_T_IN ||
        (p->cur.kind == NY_T_IDENT && ny_asm_token_is(p->cur, "out"))) {
      bool output = p->cur.kind != NY_T_IN;
      if (saw_instruction) {
        parser_error(p, p->cur,
                     "asm operands must precede assembly instructions", NULL);
        return e;
      }
      if (op_count == NY_ASM_OPERAND_MAX) {
        parser_error(p, p->cur, "too many asm operands", NULL);
        return e;
      }
      parser_advance(p);
      token_t class_tok = p->cur;
      parser_expect(p, NY_T_IDENT, "asm operand class", NULL);
      token_t name_tok = p->cur;
      parser_expect(p, NY_T_IDENT, "asm operand name", NULL);
      if (output) {
        for (size_t i = 0; i < op_count; ++i) {
          if (ops[i].output) {
            parser_error(p, name_tok,
                         "structured asm currently supports one output", NULL);
            return e;
          }
        }
      } else {
        parser_expect(p, NY_T_ASSIGN, "'=' before asm input expression", NULL);
      }
      ops[op_count].name =
          arena_strndup(p->arena, name_tok.lexeme, name_tok.len);
      ops[op_count].constraint = ny_asm_constraint_for_class(p, class_tok);
      ops[op_count].output = output;
      if (!output) {
        bool previous_stop = p->stop_expr_at_newline;
        p->stop_expr_at_newline = true;
        ops[op_count].value = p_parse_expr(p, 0);
        p->stop_expr_at_newline = previous_stop;
      }
      op_count++;
      continue;
    }
    if (p->cur.kind == NY_T_IDENT && ny_asm_token_is(p->cur, "clobber")) {
      if (saw_instruction) {
        parser_error(p, p->cur,
                     "asm clobbers must precede assembly instructions", NULL);
        return e;
      }
      parser_advance(p);
      token_t clobber_tok = p->cur;
      parser_expect(p, NY_T_IDENT, "asm clobber name", NULL);
      if (clobbers_len &&
          !ny_asm_append_cstr(clobbers, sizeof(clobbers), &clobbers_len, ","))
        return e;
      if (!ny_asm_append_cstr(clobbers, sizeof(clobbers), &clobbers_len,
                              "~{") ||
          !ny_asm_append(clobbers, sizeof(clobbers), &clobbers_len,
                         clobber_tok.lexeme, clobber_tok.len) ||
          !ny_asm_append_cstr(clobbers, sizeof(clobbers), &clobbers_len, "}")) {
        parser_error(p, clobber_tok, "structured asm constraints are too long",
                     NULL);
        return e;
      }
      continue;
    }

    saw_instruction = true;
    int line = p->cur.real_line;
    if (!ny_asm_append_template_line(p, code, sizeof(code), &code_len,
                                     p->cur.lexeme, ops, op_count))
      return e;
    do {
      parser_advance(p);
    } while (p->cur.kind != NY_T_EOF && p->cur.kind != NY_T_RBRACE &&
             p->cur.real_line == line);
  }
  parser_expect(p, NY_T_RBRACE, "'}' after structured asm", NULL);

  /*
   * Reject operand-only blocks here so both backends report the same source
   * diagnostic instead of deferring an empty-template failure to emission.
   */
  if (!saw_instruction)
    parser_error(p, asm_tok, "structured asm requires an instruction", NULL);

  /*
   * LLVM/GCC constraints require outputs first, independent of source order.
   */
  for (int pass = 0; pass < 2; ++pass) {
    for (size_t i = 0; i < op_count; ++i) {
      if ((pass == 0) != ops[i].output)
        continue;
      if (constraints_len &&
          !ny_asm_append_cstr(constraints, sizeof(constraints),
                              &constraints_len, ","))
        return e;
      if (ops[i].output && !ny_asm_append_cstr(constraints, sizeof(constraints),
                                               &constraints_len, "="))
        return e;
      if (!ny_asm_append_cstr(constraints, sizeof(constraints),
                              &constraints_len, ops[i].constraint))
        return e;
    }
  }
  if (clobbers_len) {
    if (constraints_len && !ny_asm_append_cstr(constraints, sizeof(constraints),
                                               &constraints_len, ","))
      return e;
    if (!ny_asm_append(constraints, sizeof(constraints), &constraints_len,
                       clobbers, clobbers_len))
      return e;
  }
  for (size_t i = 0; i < op_count; ++i) {
    if (!ops[i].output)
      vec_push_arena(p->arena, &e->as.as_asm.args, ops[i].value);
  }
  e->as.as_asm.code = arena_strndup(p->arena, code, code_len);
  e->as.as_asm.constraints =
      arena_strndup(p->arena, constraints, constraints_len);
  return e;
}

static bool hint_is_float(lit_type_hint_t hint) {
  return hint == NY_LIT_HINT_F32 || hint == NY_LIT_HINT_F64 ||
         hint == NY_LIT_HINT_F128;
}

static bool hint_allows_integer_overflow_bigint(lit_type_hint_t hint,
                                                bool hint_explicit) {
  if (!hint_explicit)
    return true;
  return hint == NY_LIT_HINT_I128 || hint == NY_LIT_HINT_U128;
}

static bool check_int_range(parser_t *p, token_t tok, uint64_t val,
                            lit_type_hint_t hint) {
  switch (hint) {
  case NY_LIT_HINT_I8:
    return val <= (uint64_t)INT8_MAX;
  case NY_LIT_HINT_I16:
    return val <= (uint64_t)INT16_MAX;
  case NY_LIT_HINT_I32:
    return val <= (uint64_t)INT32_MAX;
  case NY_LIT_HINT_I64:
    return val <= (uint64_t)INT64_MAX;
  case NY_LIT_HINT_I128:
    return true;
  case NY_LIT_HINT_U8:
    return val <= UINT8_MAX;
  case NY_LIT_HINT_U16:
    return val <= UINT16_MAX;
  case NY_LIT_HINT_U32:
    return val <= UINT32_MAX;
  case NY_LIT_HINT_U64:
  case NY_LIT_HINT_U128:
    return true;
  default:
    break;
  }
  parser_error(p, tok, "integer literal out of range for suffix", NULL);
  return false;
}

static bool expr_is_type_like_ident(expr_t *e) {
  if (!e || e->kind != NY_E_IDENT || !e->as.ident.name)
    return false;
  unsigned char ch = (unsigned char)e->as.ident.name[0];
  return isupper(ch) || ch == '_';
}

static bool expr_lbrace_starts_named_fields(parser_t *p) {
  if (!p || p->cur.kind != NY_T_LBRACE)
    return false;
  lexer_t lx = p->lex;
  token_t tok = lexer_next(&lx);
  if (tok.kind != NY_T_IDENT && tok.kind != NY_T_STRING)
    return false;
  tok = lexer_next(&lx);
  return tok.kind == NY_T_COLON;
}

static void expr_skip_balanced_brace(parser_t *p) {
  if (!p || p->cur.kind != NY_T_LBRACE)
    return;
  int depth = 0;
  do {
    if (p->cur.kind == NY_T_LBRACE) {
      depth++;
    } else if (p->cur.kind == NY_T_RBRACE) {
      depth--;
      parser_advance(p);
      if (depth <= 0)
        return;
      continue;
    }
    parser_advance(p);
  } while (p->cur.kind != NY_T_EOF);
}

static bool parse_numeric_suffix(const char *s, size_t len, size_t *num_len,
                                 lit_type_hint_t *hint, bool *hint_explicit) {
  *num_len = len;
  *hint = NY_LIT_HINT_NONE;
  *hint_explicit = false;
  if (len < 2)
    return true;
  size_t i = len;
  while (i > 0 && isdigit((unsigned char)s[i - 1]))
    i--;
  if (i == len)
    return true;
  if (i == 0)
    return true;
  char c = s[i - 1];
  bool is_hex = (len >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X'));
  if (c != 'i' && c != 'I' && c != 'u' && c != 'U' && c != 'f' && c != 'F')
    return true;
  if (is_hex && (c == 'f' || c == 'F')) {
    return true;
  }
  size_t suffix_start = i - 1;
  size_t value_end = suffix_start;
  if (suffix_start > 0 && s[suffix_start - 1] == '_')
    value_end = suffix_start - 1;
  const char *suffix = s + suffix_start;
  size_t suffix_len = len - suffix_start;
  if (suffix_eq(suffix, suffix_len, "i8"))
    *hint = NY_LIT_HINT_I8;
  else if (suffix_eq(suffix, suffix_len, "i16"))
    *hint = NY_LIT_HINT_I16;
  else if (suffix_eq(suffix, suffix_len, "i32"))
    *hint = NY_LIT_HINT_I32;
  else if (suffix_eq(suffix, suffix_len, "i64"))
    *hint = NY_LIT_HINT_I64;
  else if (suffix_eq(suffix, suffix_len, "i128"))
    *hint = NY_LIT_HINT_I128;
  else if (suffix_eq(suffix, suffix_len, "u8"))
    *hint = NY_LIT_HINT_U8;
  else if (suffix_eq(suffix, suffix_len, "u16"))
    *hint = NY_LIT_HINT_U16;
  else if (suffix_eq(suffix, suffix_len, "u32"))
    *hint = NY_LIT_HINT_U32;
  else if (suffix_eq(suffix, suffix_len, "u64"))
    *hint = NY_LIT_HINT_U64;
  else if (suffix_eq(suffix, suffix_len, "u128"))
    *hint = NY_LIT_HINT_U128;
  else if (suffix_eq(suffix, suffix_len, "f32"))
    *hint = NY_LIT_HINT_F32;
  else if (suffix_eq(suffix, suffix_len, "f64"))
    *hint = NY_LIT_HINT_F64;
  else if (suffix_eq(suffix, suffix_len, "f128"))
    *hint = NY_LIT_HINT_F128;
  else
    return false;
  *hint_explicit = true;
  *num_len = value_end;
  return true;
}

static char *numeric_literal_value_buf(parser_t *p, const char *s, size_t len,
                                       size_t *out_len) {
  char *out = arena_alloc_uninit(p->arena, len + 1);
  size_t at = 0;
  for (size_t i = 0; i < len; i++) {
    if (s[i] != '_')
      out[at++] = s[i];
  }
  out[at] = '\0';
  if (out_len)
    *out_len = at;
  return out;
}

static bool parse_integer_literal_u64(const char *s, size_t len,
                                      uint64_t *out) {
  unsigned base = 10;
  size_t i = 0;
  if (len > 2 && s[0] == '0') {
    if (s[1] == 'x' || s[1] == 'X') {
      base = 16;
      i = 2;
    } else if (s[1] == 'b' || s[1] == 'B') {
      base = 2;
      i = 2;
    } else if (s[1] == 'o' || s[1] == 'O') {
      base = 8;
      i = 2;
    }
  }
  if (i >= len)
    return false;
  uint64_t acc = 0;
  for (; i < len; i++) {
    int digit_value = ny_ascii_hex_digit_value((unsigned char)s[i]);
    if (digit_value < 0 || (unsigned)digit_value >= base)
      return false;
    unsigned digit = (unsigned)digit_value;
    if (acc > (UINT64_MAX - (uint64_t)digit) / (uint64_t)base) {
      errno = ERANGE;
      return false;
    }
    acc = acc * (uint64_t)base + (uint64_t)digit;
  }
  *out = acc;
  return true;
}

static bool parse_type_name(parser_t *p, char **out_name) {
  parser_t save = *p;
  size_t nullable_depth = 0;
  while (parser_match(p, NY_T_QUESTION))
    nullable_depth++;
  size_t ptr_depth = 0;
  while (parser_match(p, NY_T_STAR))
    ptr_depth++;
  if (p->cur.kind != NY_T_IDENT) {
    *p = save;
    return false;
  }
  size_t cap = 64;
  size_t len = 0;
  char *buf = malloc(cap);
  if (!buf) {
    parser_error(p, p->cur, "out of memory", NULL);
    *p = save;
    return false;
  }
  memcpy(buf, p->cur.lexeme, p->cur.len);
  len += p->cur.len;
  parser_advance(p);
  while (parser_match(p, NY_T_DOT)) {
    if (p->cur.kind != NY_T_IDENT) {
      free(buf);
      *p = save;
      return false;
    }
    if (len + 1 + p->cur.len + 1 > cap) {
      cap = (len + 1 + p->cur.len + 1) * 2;
      char *nb = realloc(buf, cap);
      if (!nb) {
        free(buf);
        parser_error(p, p->cur, "out of memory", NULL);
        *p = save;
        return false;
      }
      buf = nb;
    }
    buf[len++] = '.';
    memcpy(buf + len, p->cur.lexeme, p->cur.len);
    len += p->cur.len;
    parser_advance(p);
  }
  if (p->cur.kind != NY_T_RPAREN) {
    free(buf);
    *p = save;
    return false;
  }
  if (p->current_impl_owner && strcmp(buf, "self") == 0) {
    const char *owner = p->current_impl_owner;
    size_t owner_len = strlen(owner);
    char *owner_buf = malloc(owner_len + 1);
    if (!owner_buf) {
      free(buf);
      parser_error(p, p->cur, "out of memory", NULL);
      *p = save;
      return false;
    }
    memcpy(owner_buf, owner, owner_len + 1);
    free(buf);
    buf = owner_buf;
    len = owner_len;
  }
  size_t total = nullable_depth + ptr_depth + len;
  char *out = arena_alloc_uninit(p->arena, total + 1);
  size_t at = 0;
  for (size_t i = 0; i < nullable_depth; i++)
    out[at++] = '?';
  for (size_t i = 0; i < ptr_depth; i++)
    out[at++] = '*';
  memcpy(out + at, buf, len);
  out[total] = '\0';
  free(buf);
  *out_name = out;
  return true;
}

static const char *expr_parse_type_ref(parser_t *p, const char *err_msg) {
  size_t nullable_depth = 0;
  while (parser_match(p, NY_T_QUESTION))
    nullable_depth++;
  size_t ptr_depth = 0;
  while (parser_match(p, NY_T_STAR))
    ptr_depth++;
  if (p->cur.kind != NY_T_IDENT && p->cur.kind != NY_T_NUMBER) {
    parser_error(p, p->cur, err_msg ? err_msg : "expected type name", NULL);
    return NULL;
  }
  size_t cap = (size_t)p->cur.len + 32;
  size_t len = 0;
  char *buf = malloc(cap);
  if (!buf) {
    parser_error(p, p->cur, "out of memory", NULL);
    return NULL;
  }
  memcpy(buf, p->cur.lexeme, p->cur.len);
  len += p->cur.len;
  parser_advance(p);
  while (parser_match(p, NY_T_DOT)) {
    if (p->cur.kind != NY_T_IDENT && p->cur.kind != NY_T_NUMBER) {
      parser_error(p, p->cur, "expected identifier after '.' in type", NULL);
      free(buf);
      return NULL;
    }
    if (len + 1 + p->cur.len + 1 > cap) {
      cap = (len + 1 + p->cur.len + 1) * 2;
      char *nb = realloc(buf, cap);
      if (!nb) {
        free(buf);
        parser_error(p, p->cur, "out of memory", NULL);
        return NULL;
      }
      buf = nb;
    }
    buf[len++] = '.';
    memcpy(buf + len, p->cur.lexeme, p->cur.len);
    len += p->cur.len;
    parser_advance(p);
  }
  if (p->current_impl_owner && strcmp(buf, "self") == 0) {
    const char *owner = p->current_impl_owner;
    size_t owner_len = strlen(owner);
    char *owner_buf = malloc(owner_len + 1);
    if (!owner_buf) {
      free(buf);
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    memcpy(owner_buf, owner, owner_len + 1);
    free(buf);
    buf = owner_buf;
    len = owner_len;
  }
  if (parser_match(p, NY_T_LT)) {
    if (strcmp(buf, "proof") == 0) {
      const char *proof_type = parser_parse_proof_type_arg(p);
      free(buf);
      if (!proof_type)
        return NULL;
      size_t total = nullable_depth + ptr_depth + strlen(proof_type);
      char *out = arena_alloc_uninit(p->arena, total + 1);
      size_t at = 0;
      for (size_t i = 0; i < nullable_depth; i++)
        out[at++] = '?';
      for (size_t i = 0; i < ptr_depth; i++)
        out[at++] = '*';
      memcpy(out + at, proof_type, strlen(proof_type) + 1);
      return out;
    }
    size_t gcap = len + 32;
    char *generic = malloc(gcap);
    if (!generic) {
      free(buf);
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    memcpy(generic, buf, len);
    generic[len++] = '<';
    free(buf);
    bool first = true;
    while (p->cur.kind != NY_T_GT && p->cur.kind != NY_T_RSHIFT &&
           p->cur.kind != NY_T_EOF) {
      const char *arg;
      if (p->cur.kind == NY_T_NUMBER) {
        arg = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
        parser_advance(p);
      } else {
        arg = expr_parse_type_ref(p, "expected generic type argument");
      }
      if (!arg)
        break;
      size_t arg_len = strlen(arg);
      size_t need = len + (first ? 0 : 2) + arg_len + 2;
      if (need > gcap) {
        while (gcap < need)
          gcap *= 2;
        char *nb = realloc(generic, gcap);
        if (!nb) {
          free(generic);
          parser_error(p, p->cur, "out of memory", NULL);
          return NULL;
        }
        generic = nb;
      }
      if (!first) {
        generic[len++] = ',';
        generic[len++] = ' ';
      }
      memcpy(generic + len, arg, arg_len);
      len += arg_len;
      first = false;
      if (!parser_match(p, NY_T_COMMA))
        break;
    }
    if (parser_match(p, NY_T_GT)) {

    } else if (p->cur.kind == NY_T_RSHIFT) {
      token_t tok = p->cur;
      p->cur.kind = NY_T_GT;
      p->cur.lexeme = tok.lexeme + 1;
      p->cur.len = 1;
      p->cur.col = tok.col + 1;
    } else {
      parser_error(p, p->cur, "'>' after generic type arguments", NULL);
    }
    if (len + 2 > gcap) {
      char *nb = realloc(generic, len + 2);
      if (!nb) {
        free(generic);
        parser_error(p, p->cur, "out of memory", NULL);
        return NULL;
      }
      generic = nb;
    }
    generic[len++] = '>';
    generic[len] = '\0';
    buf = generic;
  }
  size_t total = nullable_depth + ptr_depth + len;
  char *out = arena_alloc_uninit(p->arena, total + 1);
  size_t at = 0;
  for (size_t i = 0; i < nullable_depth; i++)
    out[at++] = '?';
  for (size_t i = 0; i < ptr_depth; i++)
    out[at++] = '*';
  memcpy(out + at, buf, len);
  out[total] = '\0';
  free(buf);
  return out;
}

static bool expr_parse_lambda_param_type_first(parser_t *p, param_t *pr) {
  return parser_parse_param_type_first(p, pr, expr_parse_type_ref);
}

static int precedence(token_kind kind) {
  switch (kind) {
  case NY_T_PIPE:
    return 1;
  case NY_T_OR:
    return 2;
  case NY_T_QUESTION_QUESTION:
    return 3;
  case NY_T_AND:
    return 4;
  case NY_T_BITOR:
    return 5;
  case NY_T_BITXOR:
    return 6;
  case NY_T_BITAND:
    return 7;
  case NY_T_EQ:
  case NY_T_NEQ:
    return 8;
  case NY_T_LT:
  case NY_T_GT:
  case NY_T_LE:
  case NY_T_GE:
  case NY_T_RANGE:
    return 9;
  case NY_T_LSHIFT:
  case NY_T_RSHIFT:
    return 10;
  case NY_T_PLUS:
  case NY_T_MINUS:
    return 11;
  case NY_T_STAR:
  case NY_T_SLASH:
  case NY_T_PERCENT:
    return 12;
  case NY_T_POW:
    return 13;
  default:
    return 0;
  }
}

static const char *decode_fstring_part(parser_t *p, const char *s, size_t len,
                                       size_t *out_len) {
  return parser_unescape_string(p->arena, s, len, out_len);
}

static char *decode_fstring_expr(parser_t *p, const char *s, size_t len,
                                 char quote) {
  char *out = arena_alloc_uninit(p->arena, len + 1);
  if (!out)
    return NULL;
  size_t j = 0;
  for (size_t i = 0; i < len; i++) {
    if (s[i] == '\\' && i + 1 < len &&
        (s[i + 1] == quote || s[i + 1] == '{' || s[i + 1] == '}')) {
      out[j++] = s[++i];
      continue;
    }
    out[j++] = s[i];
  }
  out[j] = '\0';
  return out;
}

static bool fstring_debug_equal_pos(const char *s, size_t len, size_t *out_eq) {
  size_t end = len;
  while (end > 0 && isspace((unsigned char)s[end - 1]))
    end--;
  if (end == 0 || s[end - 1] != '=')
    return false;
  size_t eq = end - 1;
  if (eq == 0)
    return false;
  char prev = s[eq - 1];
  if (prev == '=' || prev == '!' || prev == '<' || prev == '>')
    return false;

  int paren = 0, bracket = 0, brace = 0;
  char quote = 0;
  for (size_t i = 0; i <= eq; i++) {
    char c = s[i];
    if (quote) {
      if (c == '\\' && i + 1 <= eq) {
        i++;
      } else if (c == quote) {
        quote = 0;
      }
      continue;
    }
    if (c == '"' || c == '\'') {
      quote = c;
      continue;
    }
    if (c == '(')
      paren++;
    else if (c == ')' && paren > 0)
      paren--;
    else if (c == '[')
      bracket++;
    else if (c == ']' && bracket > 0)
      bracket--;
    else if (c == '{')
      brace++;
    else if (c == '}' && brace > 0)
      brace--;
    else if (i == eq) {
      bool ok = paren == 0 && bracket == 0 && brace == 0;
      if (ok && out_eq)
        *out_eq = eq;
      return ok;
    }
  }
  return false;
}

/*
 * Finds a format spec in an f-string replacement field: the last ':' at
 * bracket depth 0, outside string literals, that is not part of '::' and not
 * the ':' of a '?:' conditional. The spec must use only format-spec
 * characters, so other ':' uses are left to the expression parser.
 */
static bool fstring_format_spec_pos(const char *s, size_t len, size_t *out) {
  int depth = 0, pending_q = 0;
  char quote = 0;
  size_t found = (size_t)-1;
  for (size_t i = 0; i < len; i++) {
    char c = s[i];
    if (quote) {
      if (c == '\\' && i + 1 < len)
        i++;
      else if (c == quote)
        quote = 0;
      continue;
    }
    if (c == '"' || c == '\'') {
      quote = c;
    } else if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if ((c == ')' || c == ']' || c == '}') && depth > 0) {
      depth--;
    } else if (depth == 0 && c == '?') {
      if (i + 1 < len && (s[i + 1] == '.' || s[i + 1] == '?'))
        i++;
      else
        pending_q++;
    } else if (depth == 0 && c == ':') {
      if (i + 1 < len && s[i + 1] == ':') {
        i++;
      } else if (pending_q > 0) {
        pending_q--;
      } else {
        found = i;
        break;
      }
    }
  }
  if (found == (size_t)-1 || found == 0)
    return false;
  size_t first = found + 1;
  /*
   * A fill character may be anything printable when an alignment follows;
   * quotes and backslashes would break the generated string literal.
   */
  if (first + 1 < len && strchr("<>^=", s[first + 1]) && s[first] != '"' &&
      s[first] != '\\' && isprint((unsigned char)s[first]))
    first++;
  for (size_t i = first; i < len; i++) {
    unsigned char c = (unsigned char)s[i];
    if (!(isalnum(c) || c == '<' || c == '>' || c == '^' || c == '=' ||
          c == '+' || c == '-' || c == ' ' || c == '#' || c == ',' ||
          c == '_' || c == '.' || c == '%'))
      return false;
  }
  if (out)
    *out = found;
  return true;
}

static expr_t *parse_fstring(parser_t *p, token_t tok) {
  parser_advance(p);
  expr_t *e = expr_new(p->arena, NY_E_FSTRING, tok);
  const char *s = tok.lexeme;
  size_t len = tok.len;
  s++;
  len--;
  char quote = *s;
  bool triple = (len >= 6 && s[1] == quote && s[2] == quote);
  s += triple ? 3 : 1;
  len -= triple ? 6 : 2;
  size_t i = 0;
  while (i < len) {
    if (s[i] == '{') {
      i++;
      size_t start = i;
      int depth = 1;
      while (i < len && depth > 0) {
        if (s[i] == '{')
          depth++;
        else if (s[i] == '}')
          depth--;
        if (depth > 0)
          i++;
      }
      if (depth == 0) {
        size_t expr_len = i - start;
        /*
         * Work on the decoded field so escaped quotes inside the expression
         * cannot hide or fake a format-spec ':'.
         */
        char *field = decode_fstring_expr(p, s + start, expr_len, quote);
        size_t field_len = field ? strlen(field) : 0;
        size_t spec_pos = 0;
        bool has_spec =
            field && fstring_format_spec_pos(field, field_len, &spec_pos);
        const char *spec = has_spec ? field + spec_pos + 1 : NULL;
        size_t spec_len = has_spec ? field_len - spec_pos - 1 : 0;
        size_t field_expr_len = has_spec ? spec_pos : field_len;
        size_t debug_eq = 0;
        if (field && fstring_debug_equal_pos(field, field_expr_len, &debug_eq)) {
          char *debug_label = arena_alloc(p->arena, field_expr_len + 1);
          if (debug_label) {
            memcpy(debug_label, field, field_expr_len);
            debug_label[field_expr_len] = '\0';
          }
          fstring_part_t label = {.kind = NY_FSP_STR};
          label.as.s.data = debug_label;
          label.as.s.len = debug_label ? field_expr_len : 0;
          vec_push_arena(p->arena, &e->as.fstring.parts, label);
          field_expr_len = debug_eq;
        }
        char *expr_str = field;
        if (field) {
          /*
           * {expr:spec} lowers to core's format_spec(expr, "spec"); the spec
           * holds only format characters, so it needs no escaping.
           */
          size_t cap = field_expr_len + spec_len + 32;
          char *built = arena_alloc(p->arena, cap);
          if (built) {
            if (has_spec)
              snprintf(built, cap, "format_spec((%.*s), \"%.*s\")",
                       (int)field_expr_len, field, (int)spec_len, spec);
            else
              snprintf(built, cap, "%.*s", (int)field_expr_len, field);
            expr_str = built;
          }
        }
        parser_t sub;
        if (p->quiet)
          parser_init_with_arena_quiet(&sub, expr_str, p->lex.filename,
                                       p->arena);
        else
          parser_init_with_arena(&sub, expr_str, p->lex.filename, p->arena);
        sub.current_module = p->current_module;
        sub.gensym_counter = p->gensym_counter;
        sub.gensym_scopes = p->gensym_scopes;
        expr_t *sub_e = p_parse_expr(&sub, 0);
        p->gensym_counter = sub.gensym_counter;
        p->gensym_scopes = sub.gensym_scopes;
        fstring_part_t part = {.kind = NY_FSP_EXPR, .as.e = sub_e};
        vec_push_arena(p->arena, &e->as.fstring.parts, part);
        i++;
      } else {
        parser_error(p, tok, "unterminated interpolation in f-string", NULL);
        break;
      }
    } else {
      size_t start = i;
      while (i < len && s[i] != '{') {
        if (s[i] == '\\' && i + 1 < len)
          i += 2;
        else
          i++;
      }
      fstring_part_t part;
      part.kind = NY_FSP_STR;
      part.as.s.data =
          decode_fstring_part(p, s + start, i - start, &part.as.s.len);
      vec_push_arena(p->arena, &e->as.fstring.parts, part);
    }
  }
  return e;
}

static const char *expr_parse_dotted_ident(parser_t *p, const char *what) {
  if (p->cur.kind != NY_T_IDENT && p->cur.kind != NY_T_NUMBER) {
    parser_error(p, p->cur, what ? what : "expected identifier", NULL);
    return NULL;
  }
  size_t cap = p->cur.len + 32;
  size_t len = 0;
  char *buf = arena_alloc(p->arena, cap);
  memcpy(buf, p->cur.lexeme, p->cur.len);
  len += p->cur.len;
  parser_advance(p);
  while (parser_match(p, NY_T_DOT)) {
    if (p->cur.kind != NY_T_IDENT && p->cur.kind != NY_T_NUMBER) {
      parser_error(p, p->cur, "expected identifier after '.'", NULL);
      return NULL;
    }
    size_t need = 1 + p->cur.len;
    if (len + need + 1 > cap) {
      size_t ncap = (len + need + 1) * 2;
      char *nbuf = arena_alloc(p->arena, ncap);
      memcpy(nbuf, buf, len);
      buf = nbuf;
      cap = ncap;
    }
    buf[len++] = '.';
    memcpy(buf + len, p->cur.lexeme, p->cur.len);
    len += p->cur.len;
    parser_advance(p);
  }
  buf[len] = '\0';
  return parser_intern(p, buf, len);
}

static const char *expr_comptime_table_matcher(parser_t *p,
                                               const char *table_name) {
  static const char prefix[] = "_ct_table_";
  const char *tail = strrchr(table_name, '.');
  size_t owner_len = tail ? (size_t)(tail - table_name + 1) : 0;
  const char *leaf = tail ? tail + 1 : table_name;
  size_t leaf_len = strlen(leaf);
  size_t prefix_len = sizeof(prefix) - 1;
  size_t total = owner_len + prefix_len + leaf_len;
  char *buf = arena_alloc(p->arena, total + 1);
  if (owner_len)
    memcpy(buf, table_name, owner_len);
  memcpy(buf + owner_len, prefix, prefix_len);
  memcpy(buf + owner_len + prefix_len, leaf, leaf_len);
  buf[total] = '\0';
  return parser_intern(p, buf, total);
}

static expr_t *parse_ct_table_match_expr(parser_t *p, token_t tok) {
  const char *table_name =
      expr_parse_dotted_ident(p, "expected table name after 'comptime match'");
  if (!table_name)
    return NULL;
  parser_expect(p, NY_T_LPAREN, "'(' after comptime match table name",
                "write comptime match Table(value, default)");

  expr_t *key = p_parse_expr(p, 0);
  parser_expect(p, NY_T_COMMA, "',' after comptime match key", NULL);
  expr_t *fallback = p_parse_expr(p, 0);
  parser_expect(p, NY_T_RPAREN, "')' after comptime match default", NULL);

  const char *matcher = expr_comptime_table_matcher(p, table_name);
  token_t callee_tok = tok;
  callee_tok.lexeme = matcher;
  callee_tok.len = strlen(matcher);
  expr_t *callee = expr_new(p->arena, NY_E_IDENT, callee_tok);
  callee->as.ident.name = matcher;
  expr_t *call = expr_new(p->arena, NY_E_CALL, tok);
  call->as.call.callee = callee;
  call_arg_t key_arg = {.name = NULL, .val = key};
  call_arg_t fallback_arg = {.name = NULL, .val = fallback};
  vec_push_arena(p->arena, &call->as.call.args, key_arg);
  vec_push_arena(p->arena, &call->as.call.args, fallback_arg);
  return call;
}

static expr_t *expr_nil_literal(parser_t *p, token_t tok) {
  token_t nil_tok = tok;
  nil_tok.kind = NY_T_NIL;
  nil_tok.lexeme = "nil";
  nil_tok.len = 3;
  expr_t *nil_lit = expr_new(p->arena, NY_E_LITERAL, nil_tok);
  nil_lit->as.literal.kind = NY_LIT_INT;
  nil_lit->as.literal.as.i = 0;
  return nil_lit;
}

static expr_t *parse_if_stmt_as_expr(parser_t *p, stmt_t *s, token_t tok);

static void parse_call_arg_list(parser_t *p, ny_call_arg_list *args,
                                const char *close_msg) {
  while (p->cur.kind != NY_T_RPAREN) {
    call_arg_t arg = {0};
    if (p->cur.kind == NY_T_IDENT) {
      token_t next = parser_peek(p);
      if (next.kind == NY_T_ASSIGN || next.kind == NY_T_COLON) {
        arg.name = parser_intern_tok(p, p->cur);
        parser_advance(p);
        parser_advance(p);
        arg.val = p_parse_expr(p, 0);
      } else {
        arg.val = p_parse_expr(p, 0);
      }
    } else {
      arg.val = p_parse_expr(p, 0);
    }
    vec_push_arena(p->arena, args, arg);
    if (!parser_match(p, NY_T_COMMA))
      break;
  }
  parser_expect(p, NY_T_RPAREN, close_msg, NULL);
}

static expr_t *stmt_value_expr(parser_t *p, stmt_t *s, token_t tok,
                               const char *branch_name) {
  if (!s)
    return expr_nil_literal(p, tok);
  switch (s->kind) {
  case NY_S_BLOCK:
    if (s->as.block.body.len == 0)
      return expr_nil_literal(p, tok);
    if (s->as.block.body.len == 1)
      return stmt_value_expr(p, s->as.block.body.data[0], tok, branch_name);
    parser_error(
        p, tok,
        "if expression branch must be a single value-producing statement",
        "use a value expression in the branch or keep the multi-statement form "
        "as an if statement");
    return expr_nil_literal(p, tok);
  case NY_S_EXPR:
    return s->as.expr.expr ? s->as.expr.expr : expr_nil_literal(p, tok);
  case NY_S_RETURN:
    return s->as.ret.value ? s->as.ret.value : expr_nil_literal(p, tok);
  case NY_S_IF:
    return parse_if_stmt_as_expr(p, s, s->tok);
  default: {
    char msg[128];
    snprintf(msg, sizeof(msg),
             "if expression %s branch does not produce a value",
             branch_name ? branch_name : "");
    parser_error(p, s->tok, msg,
                 "use an expression branch, for example "
                 "if(cond){ value } else { fallback }");
    return expr_nil_literal(p, s->tok);
  }
  }
}

static expr_t *parse_if_stmt_as_expr(parser_t *p, stmt_t *s, token_t tok) {
  if (!s || s->kind != NY_S_IF) {
    parser_error(p, tok, "expected if expression", NULL);
    return expr_nil_literal(p, tok);
  }
  if (s->as.iff.init) {
    parser_error(p, tok, "if expression does not support init bindings yet",
                 "bind the value before the if expression");
  }
  if (!s->as.iff.alt) {
    parser_error(p, tok, "if expression requires an else branch",
                 "write if(cond){ value } else { fallback }");
  }
  expr_t *then_expr = stmt_value_expr(p, s->as.iff.conseq, tok, "then");
  expr_t *else_expr = s->as.iff.alt
                          ? stmt_value_expr(p, s->as.iff.alt, tok, "else")
                          : expr_nil_literal(p, tok);
  expr_t *tern = expr_new(p->arena, NY_E_TERNARY, tok);
  tern->as.ternary.cond = s->as.iff.test;
  tern->as.ternary.true_expr = then_expr;
  tern->as.ternary.false_expr = else_expr;
  return tern;
}

static expr_t *parse_primary(parser_t *p);

static expr_t *parse_hash_comptime_expr(parser_t *p, token_t hash_tok) {
  parser_advance(p); /* # */
  token_t name = p->cur;
  if (name.kind == NY_T_QUOTE)
    return parse_primary(p);
  bool is_match =
      name.kind == NY_T_MATCH || (name.kind == NY_T_IDENT && name.len == 5 &&
                                  memcmp(name.lexeme, "match", 5) == 0);
  bool is_run = name.kind == NY_T_IDENT && name.len == 3 &&
                memcmp(name.lexeme, "run", 3) == 0;
  bool is_comptime =
      name.kind == NY_T_COMPTIME || (name.kind == NY_T_IDENT && name.len == 8 &&
                                     memcmp(name.lexeme, "comptime", 8) == 0);
  if (!is_run && !is_comptime && !is_match) {
    parser_error(p, name, "expected comptime expression, match, or quote",
                 NULL);
    return expr_nil_literal(p, hash_tok);
  }
  parser_advance(p);
  if (is_match)
    return parse_ct_table_match_expr(p, hash_tok);
  if (is_comptime && p->cur.kind == NY_T_MATCH) {
    parser_advance(p);
    return parse_ct_table_match_expr(p, hash_tok);
  }

  stmt_t *body = NULL;
  if (p->cur.kind == NY_T_LBRACE) {
    body = p_parse_block(p);
  } else {
    expr_t *value = p_parse_expr(p, 0);
    stmt_t *ret = stmt_new(p->arena, NY_S_RETURN, hash_tok);
    ret->as.ret.value = value;
    body = stmt_new(p->arena, NY_S_BLOCK, hash_tok);
    vec_push_arena(p->arena, &body->as.block.body, ret);
  }

  expr_t *e = expr_new(p->arena, NY_E_COMPTIME, hash_tok);
  e->as.comptime_expr.body = body;
  e->as.comptime_expr.origin =
      is_run ? NY_COMPTIME_ORIGIN_HASH_RUN : NY_COMPTIME_ORIGIN_HASH_COMPTIME;
  return e;
}

static expr_t *parse_primary(parser_t *p) {
  token_t tok = p->cur;
  switch (tok.kind) {
  case NY_T_HASH:
    return parse_hash_comptime_expr(p, tok);
  case NY_T_COMPTIME: {
    parser_advance(p);
    if (p->cur.kind == NY_T_MATCH) {
      parser_advance(p);
      return parse_ct_table_match_expr(p, tok);
    }
    stmt_t *body = NULL;
    if (p->cur.kind == NY_T_LBRACE) {
      body = p_parse_block(p);
    } else {
      expr_t *val = p_parse_expr(p, 0);
      stmt_t *ret = stmt_new(p->arena, NY_S_RETURN, tok);
      ret->as.ret.value = val;
      body = stmt_new(p->arena, NY_S_BLOCK, tok);
      vec_push_arena(p->arena, &body->as.block.body, ret);
    }
    expr_t *e = expr_new(p->arena, NY_E_COMPTIME, tok);
    e->as.comptime_expr.body = body;
    e->as.comptime_expr.origin = NY_COMPTIME_ORIGIN_PLAIN;
    return e;
  }
  case NY_T_QUOTE: {
    p->lex.quote_depth++;
    parser_advance(p);
    token_t quote_tok = p->prev;
    uint32_t saved_ctx = p->current_syntax_ctx;
    uint32_t q_ctx = p->next_syntax_ctx;
    if (q_ctx == 0) {
      parser_error(p, quote_tok, "quote scope mark space exhausted", NULL);
      q_ctx = saved_ctx;
    } else {
      p->next_syntax_ctx++;
    }
    bool pushed_ctx = p->syntax_ctx_depth < sizeof(p->syntax_ctx_stack) /
                                                sizeof(p->syntax_ctx_stack[0]);
    if (pushed_ctx) {
      p->syntax_ctx_stack[p->syntax_ctx_depth++] = p->current_syntax_ctx;
    } else {
      parser_error(p, quote_tok, "quote nesting exceeds 64 levels",
                   "split deeply nested quotes into separate declarations");
    }
    p->current_syntax_ctx = q_ctx;
    stmt_t *body = NULL;
    expr_t *body_expr = NULL;
    if (p->cur.kind == NY_T_DOLLAR || p->cur.kind == NY_T_DOLLAR_LBRACE)
      parser_error(p, p->cur,
                   "quote bodies use braces; write splices as ${...} inside",
                   "write quote { ... } and use ${value} for a splice");
    if (p->cur.kind == NY_T_LBRACE) {
      body = p_parse_block(p);
    } else {
      body_expr = p_parse_expr(p, 0);
    }
    p->lex.quote_depth--;
    if (pushed_ctx) {
      p->current_syntax_ctx = p->syntax_ctx_stack[--p->syntax_ctx_depth];
    } else {
      p->current_syntax_ctx = saved_ctx;
    }
    expr_t *e = expr_new(p->arena, NY_E_QUOTE, quote_tok);
    e->as.quote.body = body;
    e->as.quote.expr = body_expr;
    e->as.quote.syntax_ctx = q_ctx;
    return e;
  }
  case NY_T_DOLLAR_LBRACE: {
    bool lower_quote_depth = p->lex.quote_depth > 0;
    if (lower_quote_depth)
      p->lex.quote_depth--;
    parser_advance(p);
    token_t splice_tok = p->prev;
    uint32_t saved_ctx = p->current_syntax_ctx;
    /*
     * Spliced syntax keeps the caller's mark, not the surrounding quote's.
     */
    uint32_t splice_ctx = p->syntax_ctx_depth > 0
                              ? p->syntax_ctx_stack[p->syntax_ctx_depth - 1]
                              : 0;
    if (p->syntax_ctx_depth > 0) {
      p->current_syntax_ctx = p->syntax_ctx_stack[p->syntax_ctx_depth - 1];
    } else {
      p->current_syntax_ctx = 0;
    }
    expr_t *inner = p_parse_expr(p, 0);
    if (p->cur.kind == NY_T_RBRACE) {
      if (lower_quote_depth)
        p->lex.quote_depth++;
      parser_advance(p);
    } else {
      parser_expect(p, NY_T_RBRACE, "'}' after splice", NULL);
      if (lower_quote_depth)
        p->lex.quote_depth++;
    }
    p->current_syntax_ctx = saved_ctx;
    expr_t *e = expr_new(p->arena, NY_E_SPLICE, splice_tok);
    e->as.splice.expr = inner;
    e->as.splice.syntax_ctx = splice_ctx;
    return e;
  }
  case NY_T_QUESTION: {
    /*
     * Named hole `?goal`: a typed placeholder.  It parses as an identifier
     * whose name keeps the `?`; HM gives it a fresh type variable and, once
     * inference settles, reports the goal type as an unsolved-hole error.
     * Holes never reach lowering, so they cannot be run or proved.
     */
    token_t next = parser_peek(p);
    if (next.kind == NY_T_IDENT && next.lexeme == tok.lexeme + tok.len) {
      parser_advance(p);
      parser_advance(p);
      size_t n = 1 + (size_t)next.len;
      char *name = arena_alloc_uninit(p->arena, n + 1);
      name[0] = '?';
      memcpy(name + 1, next.lexeme, (size_t)next.len);
      name[n] = '\0';
      token_t hole_tok = tok;
      hole_tok.len = (int)n;
      expr_t *hole = expr_new(p->arena, NY_E_IDENT, hole_tok);
      hole->as.ident.name = name;
      return hole;
    }
    parser_error(p, tok, "unexpected token '?'",
                 "a named hole is written '?name' with no space");
    return NULL;
  }
  case NY_T_IDENT: {
    parser_advance(p);
    if (tok.len == 6 && strncmp(tok.lexeme, "exists", 6) == 0 &&
        p->cur.kind == NY_T_LPAREN) {
      parser_advance(p);
      char bound[64];
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "expected exists binder variable", NULL);
        return NULL;
      }
      size_t blen =
          p->cur.len < sizeof(bound) - 1 ? p->cur.len : sizeof(bound) - 1;
      memcpy(bound, p->cur.lexeme, blen);
      bound[blen] = 0;
      parser_advance(p);
      if (p->cur.kind != NY_T_RPAREN) {
        /*
         * `exists(Fin<8> n) T` would be a dependent pair (sigma) type.
         */
        parser_error(p, p->cur,
                     "typed exists binders (dependent pair types) are not "
                     "supported",
                     "comptime existentials take a bare binder: "
                     "'exists(k) { v == 2 * k }'");
        return NULL;
      }
      parser_expect(p, NY_T_RPAREN, "')' after exists binder", NULL);
      expr_t *body = NULL;
      if (p->cur.kind == NY_T_LBRACE) {
        parser_advance(p);
        body = p_parse_expr(p, 0);
            parser_expect(p, NY_T_RBRACE, "'}' after exists body", NULL);
      } else {
        body = p_parse_expr(p, 0);
      }
      if (!body) {
        parser_error(p, p->cur, "expected exists body expression",
                     "write 'exists(k) { v == 2 * k }'");
        return NULL;
      }
      expr_t *e = expr_new(p->arena, NY_E_EXISTS, tok);
      e->as.exists.var = arena_strndup(p->arena, bound, blen);
      e->as.exists.body = body;
      e->as.exists.syntax_ctx = p->current_syntax_ctx;
      return e;
    }
    if (tok.len == 4 && strncmp(tok.lexeme, "null", 4) == 0) {
      parser_error(p, tok, "unrecognised identifier 'null'",
                   "did you mean '0' or 'nil'?");
    } else if (tok.len == 4 && strncmp(tok.lexeme, "None", 4) == 0) {
      parser_error(p, tok, "unrecognised identifier 'None'",
                   "did you mean '0' or 'nil'?");
    }
    if (tok.len == 6 && strncmp(tok.lexeme, "gensym", 6) == 0 &&
        p->cur.kind == NY_T_LPAREN) {
      parser_advance(p);
      const char *pfx = "g";
      if (p->cur.kind == NY_T_STRING) {
        if (p->cur.len >= 2 && p->cur.lexeme[0] == '"') {
          pfx = arena_strndup(p->arena, p->cur.lexeme + 1, p->cur.len - 2);
        } else {
          pfx = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
        }
        parser_advance(p);
      } else if (p->cur.kind == NY_T_IDENT) {
        pfx = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
        parser_advance(p);
      }
      parser_expect(p, NY_T_RPAREN, "')' after gensym", NULL);
      const char *sym_name = ny_parser_gensym(p, pfx);
      expr_t *lit = expr_new(p->arena, NY_E_LITERAL, tok);
      lit->as.literal.kind = NY_LIT_STR;
      lit->as.literal.as.s.data = sym_name;
      lit->as.literal.as.s.len = strlen(sym_name);
      return lit;
    }
    /*
     * First-class universe value. `Type` and its leveled spellings are erased
     * static indices; a universe shares the `str` runtime representation in the
     * ABI (see the universe ABI note in semantics/types.c), so a universe in
     * expression position evaluates to that tag instead of failing symbol
     * resolution. Only a number on the same line is taken as the level.
     */
    if (tok.len == 4 && strncmp(tok.lexeme, "Type", 4) == 0) {
      char univ[32];
      size_t univ_len = 4;
      memcpy(univ, "Type", 4);
      if (p->cur.kind == NY_T_NUMBER && p->cur.line == tok.line) {
        size_t digits = 0;
        while (digits < p->cur.len && p->cur.lexeme[digits] >= '0' &&
               p->cur.lexeme[digits] <= '9')
          digits++;
        if (digits > 0 && digits <= sizeof(univ) - 6) {
          univ[univ_len++] = ' ';
          memcpy(univ + univ_len, p->cur.lexeme, digits);
          univ_len += digits;
          parser_advance(p);
        }
      } else if (p->cur.kind == NY_T_IDENT && p->cur.len == 3 &&
                 strncmp(p->cur.lexeme, "max", 3) == 0 &&
                 parser_peek(p).kind == NY_T_LPAREN) {
        /*
         * Closed level constraint: `Type max(3, 5)` evaluates to `Type 5`.
         */
        parser_advance(p); /* max */
        parser_advance(p); /* ( */
        unsigned long levels[2] = {0, 0};
        bool ok = true;
        for (int i = 0; i < 2 && ok; ++i) {
          if (p->cur.kind != NY_T_NUMBER) {
            ok = false;
            break;
          }
          unsigned long v = 0;
          for (size_t k = 0; k < p->cur.len; ++k) {
            char c = p->cur.lexeme[k];
            if (c < '0' || c > '9') {
              ok = false;
              break;
            }
            if (v <= 1000ul)
              v = v * 10ul + (unsigned long)(c - '0');
          }
          if (!ok)
            break;
          levels[i] = v > 1000ul ? 1000ul : v;
          parser_advance(p);
          if (i == 0 && !parser_match(p, NY_T_COMMA)) {
            ok = false;
            break;
          }
        }
        if (!ok || !parser_match(p, NY_T_RPAREN)) {
          parser_error(p, p->cur, "malformed max(...) level",
                       "write 'Type max(2, 3)' with integer literals");
        } else {
          unsigned long folded = levels[0] > levels[1] ? levels[0] : levels[1];
          int written = snprintf(univ + 4, sizeof(univ) - 5, " %lu", folded);
          if (written > 0)
            univ_len = 4 + (size_t)written;
        }
      }
      expr_t *lit = expr_new(p->arena, NY_E_LITERAL, tok);
      lit->as.literal.kind = NY_LIT_STR;
      lit->as.literal.as.s.data = arena_strndup(p->arena, univ, univ_len);
      lit->as.literal.as.s.len = univ_len;
      return lit;
    }
    expr_t *id = expr_new(p->arena, NY_E_IDENT, tok);
    id->as.ident.name = parser_intern_tok(p, tok);
    id->as.ident.sym_id = tok.sym_id;
    id->as.ident.hash = tok.hash;
    id->as.ident.syntax_ctx = p->current_syntax_ctx;
    if (tok.len == 6 && strncmp(tok.lexeme, "expand", 6) == 0) {
      expr_t *call = expr_new(p->arena, NY_E_CALL, tok);
      call_arg_t arg = {0};
      arg.val = p_parse_expr(p, 0);
      call->as.call.callee = id;
      vec_push_arena(p->arena, &call->as.call.args, arg);
      return call;
    }
    return id;
  }
  case NY_T_NUMBER: {
    parser_advance(p);
    expr_t *lit = expr_new(p->arena, NY_E_LITERAL, tok);
    size_t num_len = tok.len;
    lit_type_hint_t hint = NY_LIT_HINT_NONE;
    bool hint_explicit = false;
    if (!parse_numeric_suffix(tok.lexeme, tok.len, &num_len, &hint,
                              &hint_explicit)) {
      parser_error(p, tok, "unknown numeric literal suffix", NULL);
    }
    size_t clean_num_len = 0;
    char *num_buf =
        numeric_literal_value_buf(p, tok.lexeme, num_len, &clean_num_len);
    lit->as.literal.numeric_text = num_buf;
    lit->as.literal.numeric_len = clean_num_len;
    bool is_prefixed_int =
        (clean_num_len > 2 && num_buf[0] == '0' &&
         (num_buf[1] == 'x' || num_buf[1] == 'X' || num_buf[1] == 'b' ||
          num_buf[1] == 'B' || num_buf[1] == 'o' || num_buf[1] == 'O'));
    bool is_float = !is_prefixed_int && (memchr(num_buf, '.', clean_num_len) ||
                                         memchr(num_buf, 'e', clean_num_len) ||
                                         memchr(num_buf, 'E', clean_num_len));
    if (hint_is_float(hint) || (!hint_explicit && is_float)) {
      if (is_prefixed_int) {
        parser_error(p, tok, "prefixed float literals are not supported yet",
                     NULL);
        lit->as.literal.kind = NY_LIT_FLOAT;
        lit->as.literal.as.f = 0.0;
      } else {
        errno = 0;
        double val = strtod(num_buf, NULL);
        if (errno == ERANGE)
          parser_error(p, tok, "float literal out of range", NULL);
        lit->as.literal.kind = NY_LIT_FLOAT;
        lit->as.literal.as.f = val;
      }
      if (!hint_explicit)
        hint = NY_LIT_HINT_F64;
    } else {
      if (is_float) {
        parser_error(p, tok, "integer suffix used on float literal", NULL);
      }
      errno = 0;
      uint64_t uval = 0;
      bool parsed = parse_integer_literal_u64(num_buf, clean_num_len, &uval);
      bool overflow_bigint = false;
      if (errno == ERANGE) {
        if (hint_allows_integer_overflow_bigint(hint, hint_explicit)) {
          overflow_bigint = true;
          uval = 0;
        } else {
          parser_error(p, tok, "integer literal out of range for suffix", NULL);
          uval = 0;
        }
      } else if (!parsed) {
        parser_error(p, tok, "malformed integer literal", NULL);
      }
      bool forced_u64 = false;
      if (!hint_explicit && !overflow_bigint && uval > (uint64_t)INT64_MAX) {
        hint = NY_LIT_HINT_U64;
        forced_u64 = true;
      }
      lit->as.literal.kind = NY_LIT_INT;
      lit->as.literal.integer_outside_i64 =
          overflow_bigint || uval > (uint64_t)INT64_MAX;
      lit->as.literal.as.i = (overflow_bigint || uval > (uint64_t)INT64_MAX)
                                 ? INT64_MAX
                                 : (int64_t)uval;
      if (!hint_explicit && !forced_u64)
        hint = NY_LIT_HINT_NONE;
      if (hint_explicit && !overflow_bigint &&
          !check_int_range(p, tok, (uint64_t)uval, hint)) {
      }
    }
    lit->as.literal.hint = hint;
    lit->as.literal.hint_explicit = hint_explicit;
    return lit;
  }
  case NY_T_TRUE:
  case NY_T_FALSE: {
    parser_advance(p);
    expr_t *lit = expr_new(p->arena, NY_E_LITERAL, tok);
    lit->as.literal.kind = NY_LIT_BOOL;
    lit->as.literal.as.b = tok.kind == NY_T_TRUE;
    return lit;
  }
  case NY_T_NIL: {
    parser_advance(p);
    expr_t *lit = expr_new(p->arena, NY_E_LITERAL, tok);
    lit->as.literal.kind = NY_LIT_INT;
    lit->as.literal.as.i = 0;
    return lit;
  }
  case NY_T_SIZEOF: {
    parser_advance(p);
    expr_t *e = expr_new(p->arena, NY_E_SIZEOF, tok);
    parser_expect(p, NY_T_LPAREN, "'('", NULL);
    char *type_name = NULL;
    if (parse_type_name(p, &type_name)) {
      e->as.szof.is_type = true;
      e->as.szof.type_name = type_name;
      e->as.szof.target = NULL;
      parser_expect(p, NY_T_RPAREN, "')'", NULL);
      return e;
    }
    e->as.szof.is_type = false;
    e->as.szof.type_name = NULL;
    e->as.szof.target = p_parse_expr(p, 0);
    parser_expect(p, NY_T_RPAREN, "')'", NULL);
    return e;
  }
  case NY_T_STRING: {
    parser_advance(p);
    expr_t *lit = expr_new(p->arena, NY_E_LITERAL, tok);
    lit->as.literal.kind = NY_LIT_STR;
    size_t slen = 0;
    const char *sval = parser_decode_string(p, tok, &slen);
    lit->as.literal.as.s.data = sval;
    lit->as.literal.as.s.len = slen;
    if ((p->cur.kind == NY_T_STRING || p->cur.kind == NY_T_FSTRING) &&
        p->cur.line == tok.line && parser_peek(p).kind != NY_T_ARROW) {
      parser_error(p, p->cur,
                   "adjacent string literal (missing '+' or separator?)",
                   "strings do not concatenate implicitly; join with '+'");
      return NULL;
    }
    return lit;
  }
  case NY_T_FSTRING:
    return parse_fstring(p, tok);
  case NY_T_MATCH: {
    stmt_t *s = p_parse_match(p);
    expr_t *e = expr_new(p->arena, NY_E_MATCH, tok);
    e->as.match = s->as.match;
    return e;
  }
  case NY_T_IF: {
    stmt_t *s = ny_parse_if_stmt(p);
    return parse_if_stmt_as_expr(p, s, tok);
  }
  case NY_T_DOT: {
    parser_advance(p);
    if (p->cur.kind != NY_T_IDENT) {
      parser_error(p, p->cur, "member access expects identifier", NULL);
      return NULL;
    }
    expr_t *e = expr_new(p->arena, NY_E_INFERRED_MEMBER, tok);
    e->as.inferred_member.name = parser_intern_tok(p, p->cur);
    parser_advance(p);
    return e;
  }
  case NY_T_LPAREN: {
    parser_advance(p);
    if (parser_match(p, NY_T_RPAREN)) {
      return expr_new(p->arena, NY_E_TUPLE, tok);
    }
    expr_t *inner = p_parse_expr(p, 0);
    if (p->cur.kind == NY_T_COMMA) {
      expr_t *tup = expr_new(p->arena, NY_E_TUPLE, tok);
      vec_push_arena(p->arena, &tup->as.list_like, inner);
      while (parser_match(p, NY_T_COMMA)) {
        if (p->cur.kind == NY_T_RPAREN)
          break;
        vec_push_arena(p->arena, &tup->as.list_like, p_parse_expr(p, 0));
      }
      parser_expect(p, NY_T_RPAREN, NULL, NULL);
      return tup;
    }
    parser_expect(p, NY_T_RPAREN, NULL, NULL);
    return inner;
  }
  case NY_T_LBRACK: {
    parser_advance(p);
    expr_t *lit = expr_new(p->arena, NY_E_LIST, tok);
    if (p->cur.kind != NY_T_RBRACK) {
      while (true) {
        expr_t *item = p_parse_expr(p, 0);
        vec_push_arena(p->arena, &lit->as.list_like, item);
        if (!parser_match(p, NY_T_COMMA))
          break;
        if (p->cur.kind == NY_T_RBRACK)
          break;
      }
    }
    parser_expect(p, NY_T_RBRACK, NULL, NULL);
    return lit;
  }
  case NY_T_LBRACE: {
    parser_advance(p);
    if (p->cur.kind == NY_T_RBRACE) {
      parser_expect(p, NY_T_RBRACE, NULL, NULL);
      expr_t *dict = expr_new(p->arena, NY_E_DICT, tok);
      return dict;
    }
    expr_t *first = p_parse_expr(p, 0);
    if (parser_match(p, NY_T_COLON)) {
      expr_t *dict = expr_new(p->arena, NY_E_DICT, tok);
      dict_pair_t pair = {first, p_parse_expr(p, 0)};
      vec_push_arena(p->arena, &dict->as.dict.pairs, pair);
      while (parser_match(p, NY_T_COMMA)) {
        if (p->cur.kind == NY_T_RBRACE)
          break;
        expr_t *k = p_parse_expr(p, 0);
        parser_expect(p, NY_T_COLON, NULL, NULL);
        expr_t *v = p_parse_expr(p, 0);
        pair.key = k;
        pair.value = v;
        vec_push_arena(p->arena, &dict->as.dict.pairs, pair);
      }
      parser_expect(p, NY_T_RBRACE, NULL, NULL);
      return dict;
    } else {
      expr_t *set = expr_new(p->arena, NY_E_SET, tok);
      vec_push_arena(p->arena, &set->as.list_like, first);
      while (parser_match(p, NY_T_COMMA)) {
        if (p->cur.kind == NY_T_RBRACE)
          break;
        vec_push_arena(p->arena, &set->as.list_like, p_parse_expr(p, 0));
      }
      parser_expect(p, NY_T_RBRACE, NULL, NULL);
      return set;
    }
  }
  case NY_T_ASM: {
    parser_advance(p);
    if (p->cur.kind == NY_T_LBRACE)
      return ny_parse_structured_asm(p, tok);
    parser_expect(p, NY_T_LPAREN, NULL, NULL);
    token_t code_tok = p->cur;
    parser_expect(p, NY_T_STRING, "assembly code string", NULL);
    size_t code_len;
    const char *code = parser_decode_string(p, code_tok, &code_len);
    const char *constraints = "";
    if (parser_match(p, NY_T_COMMA)) {
      token_t constr_tok = p->cur;
      parser_expect(p, NY_T_STRING, "constraints string", NULL);
      size_t constr_len;
      constraints = parser_decode_string(p, constr_tok, &constr_len);
    }
    expr_t *e = expr_new(p->arena, NY_E_ASM, tok);
    e->as.as_asm.code = code;
    e->as.as_asm.constraints = constraints;
    if (!ny_asm_template_valid(code))
      parser_error(p, tok, "asm template must not be empty", NULL);
    size_t asm_inputs = 0;
    if (!ny_asm_compact_constraint_valid(constraints, &asm_inputs))
      parser_error(p, tok, "unsupported asm constraint", NULL);
    while (parser_match(p, NY_T_COMMA)) {
      vec_push_arena(p->arena, &e->as.as_asm.args, p_parse_expr(p, 0));
    }
    parser_expect(p, NY_T_RPAREN, NULL, NULL);
    if (asm_inputs != e->as.as_asm.args.len)
      parser_error(p, tok, "asm constraint/input count mismatch", NULL);
    return e;
  }
  case NY_T_EMBED: {
    parser_advance(p);
    parser_expect(p, NY_T_LPAREN, NULL, NULL);
    token_t path_tok = p->cur;
    parser_expect(p, NY_T_STRING, "file path string", NULL);
    size_t path_len;
    const char *path = parser_decode_string(p, path_tok, &path_len);
    parser_expect(p, NY_T_RPAREN, NULL, NULL);
    expr_t *e = expr_new(p->arena, NY_E_EMBED, tok);
    e->as.embed.path = path;
    return e;
  }
  case NY_T_LAMBDA:
  case NY_T_FN: {
    bool is_fn = tok.kind == NY_T_FN;
    parser_advance(p);
    parser_expect(p, NY_T_LPAREN, NULL, NULL);
    expr_t *lam = expr_new(p->arena, is_fn ? NY_E_FN : NY_E_LAMBDA, tok);
    while (p->cur.kind != NY_T_RPAREN) {
      if (parser_match(p, NY_T_ELLIPSIS)) {
        lam->as.lambda.is_variadic = true;
      }
      param_t pr = {0};
      if (!expr_parse_lambda_param_type_first(p, &pr)) {
        return lam;
      }
      if (parser_match(p, NY_T_ASSIGN))
        pr.def = p_parse_expr(p, 0);
      vec_push_arena(p->arena, &lam->as.lambda.params, pr);
      if (lam->as.lambda.is_variadic) {
        if (p->cur.kind == NY_T_COMMA) {
          parser_error(p, p->cur, "variadic parameter must be the last one",
                       NULL);
        }
        break;
      }
      if (!parser_match(p, NY_T_COMMA))
        break;
      if (p->cur.kind == NY_T_RPAREN)
        break;
    }
    parser_expect(p, NY_T_RPAREN, NULL, NULL);
    if (parser_match(p, NY_T_COLON)) {
      parser_error(p, p->prev, "old function return separator",
                   "write 'fn(params) RetType { ... }', without ':'");
      if (p->cur.kind != NY_T_LBRACE && p->cur.kind != NY_T_ASSIGN &&
          p->cur.kind != NY_T_EOF)
        (void)expr_parse_type_ref(p, "expected return type");
    } else if (p->cur.kind == NY_T_ARROW) {
      parser_error(p, p->cur, "function return types do not use '->'",
                   "write 'fn(params) RetType { ... }'");
      parser_advance(p);
      (void)expr_parse_type_ref(p, "expected return type after '->'");
    } else
      lam->as.lambda.return_type = parser_parse_return_type_suffix(
          p, expr_parse_type_ref, "expected return type", false);
    stmt_t *body = NULL;
    if (p->cur.kind == NY_T_LBRACE) {
      body = p_parse_block(p);
    } else {
      token_t body_tok = p->cur;
      expr_t *e = p_parse_expr(p, 0);
      stmt_t *blk = stmt_new(p->arena, NY_S_BLOCK, body_tok);
      vec_reserve_arena(p->arena, &blk->as.block.body, 2);
      if (e) {
        stmt_t *ret = stmt_new(p->arena, NY_S_RETURN, body_tok);
        ret->as.ret.value = e;
        vec_push_arena(p->arena, &blk->as.block.body, ret);
      }
      body = blk;
    }
    lam->as.lambda.body = body;
    return lam;
  }
  default:
    if (tok.kind == NY_T_ASSIGN) {
      parser_error(p, tok, "unexpected '='", "did you mean '=='?");
    } else {
      char msg[64];
      snprintf(msg, sizeof(msg), "unexpected token '%s'",
               parser_token_name(tok.kind));
      parser_error(p, tok, msg, NULL);
    }
    return NULL;
  }
}

/*
 * Decide whether `?` begins a ternary or is the postfix operator. A ternary
 * may continue on the next line only when that line starts with `:`, or when
 * nothing followed the `?` yet. Scanning further would claim an unrelated
 * colon from a later statement.
 */
static bool expr_ternary_has_colon(parser_t *p) {
  lexer_t lx = p->lex;
  lx.quiet = true;
  lx.intern_identifiers = false;
  int depth = 0;
  bool seen_token = false;
  for (;;) {
    token_t tok = lexer_next(&lx);
    if (tok.kind == NY_T_EOF)
      return false;
    if (depth == 0 && lx.skipped_newline) {
      if (tok.kind == NY_T_COLON)
        return true;
      if (seen_token)
        return false;
    }
    if (tok.kind == NY_T_LPAREN || tok.kind == NY_T_LBRACK ||
        tok.kind == NY_T_LBRACE || tok.kind == NY_T_DOLLAR_LBRACE) {
      depth++;
    } else if (tok.kind == NY_T_RPAREN || tok.kind == NY_T_RBRACK ||
               tok.kind == NY_T_RBRACE) {
      if (--depth < 0)
        return false;
    } else if (tok.kind == NY_T_COLON && depth == 0) {
      return true;
    }
    seen_token = true;
  }
}

static expr_t *parse_postfix(parser_t *p) {
  expr_t *expr = parse_primary(p);
  if (!expr && p->expr_depth_exceeded)
    return NULL;
  for (;;) {
    if (p->cur.kind == NY_T_QUESTION) {
      token_t tok = p->cur;
      if (expr_ternary_has_colon(p)) {
        break;
      } else {
        parser_advance(p);
        expr_t *tr = expr_new(p->arena, NY_E_TRY, tok);
        tr->as.try_expr.target = expr;
        expr = tr;
        continue;
      }
    } else if (p->cur.kind == NY_T_LPAREN) {
      if (p->skipped_newline)
        break;
      parser_advance(p);
      expr_t *call = expr_new(p->arena, NY_E_CALL, p->cur);
      call->as.call.callee = expr;
      parse_call_arg_list(p, &call->as.call.args, NULL);
      /*
       * `pair(index, value)` is the dependent-pair constructor.  It has the
       * ordinary two-element tuple representation, so lower it to a tuple
       * literal instead of an unresolved call; the type checker verifies the
       * index and the dependent payload against the declared `exists` type.
       */
      if (expr->kind == NY_E_IDENT && expr->as.ident.name &&
          strcmp(expr->as.ident.name, "pair") == 0 &&
          call->as.call.args.len == 2 && !call->as.call.args.data[0].name &&
          !call->as.call.args.data[1].name) {
        expr_t *tuple = expr_new(p->arena, NY_E_TUPLE, call->tok);
        vec_push_arena(p->arena, &tuple->as.list_like,
                       call->as.call.args.data[0].val);
        vec_push_arena(p->arena, &tuple->as.list_like,
                       call->as.call.args.data[1].val);
        expr = tuple;
        continue;
      }

      expr = call;
    } else if (p->cur.kind == NY_T_DOT) {
      parser_advance(p);
      if (p->cur.kind == NY_T_LPAREN) {
        token_t member_tok = p->cur;
        parser_advance(p);
        expr_t *computed_name = p_parse_expr(p, 0);
        parser_expect(p, NY_T_RPAREN, "')' after compile-time member", NULL);
        expr_t *m = expr_new(p->arena, NY_E_MEMBER, member_tok);
        m->as.member.target = expr;
        m->as.member.computed_name = computed_name;
        expr = m;
        continue;
      }
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "member access expects identifier", NULL);
        return expr;
      }
      token_t id_tok = p->cur;
      const char *name = expr_ast_build_fast()
                             ? parser_intern_tok(p, id_tok)
                             : arena_strndup(p->arena, id_tok.lexeme, id_tok.len);
      parser_advance(p);
      /*
       * A '(' starting the next line begins a new statement, not a call on
       * this member: `b.y` followed by a line beginning with '(' is a field
       * read plus a parenthesized expression, matching the plain-call rule
       * above. Without this, the second line is absorbed as `b.y(...)` and
       * the member becomes an unresolved method call.
       */
      if (p->cur.kind == NY_T_LPAREN && !p->skipped_newline) {
        parser_advance(p);
        expr_t *mc = expr_new(p->arena, NY_E_MEMCALL, id_tok);
        mc->as.memcall.target = expr;
        mc->as.memcall.name = name;
        parse_call_arg_list(p, &mc->as.memcall.args, NULL);
        expr = mc;
      } else {
        expr_t *m = expr_new(p->arena, NY_E_MEMBER, id_tok);
        m->as.member.target = expr;
        m->as.member.name = name;
        expr = m;
      }
    } else if (p->cur.kind == NY_T_QUESTION_DOT) {

      token_t qdot_tok = p->cur;
      parser_advance(p);
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "optional access expects identifier", NULL);
        return expr;
      }
      token_t id_tok = p->cur;
      const char *name = expr_ast_build_fast()
                             ? parser_intern_tok(p, id_tok)
                             : arena_strndup(p->arena, id_tok.lexeme, id_tok.len);
      parser_advance(p);

      expr_t *target = expr;
      expr_t *access;

      if (p->cur.kind == NY_T_LPAREN && !p->skipped_newline) {

        parser_advance(p);
        expr_t *mc = expr_new(p->arena, NY_E_MEMCALL, id_tok);
        mc->as.memcall.target = target;
        mc->as.memcall.name = name;
        parse_call_arg_list(p, &mc->as.memcall.args, NULL);
        access = mc;
      } else {

        expr_t *m = expr_new(p->arena, NY_E_MEMBER, id_tok);
        m->as.member.target = target;
        m->as.member.name = name;
        access = m;
      }

      expr_t *tern = expr_new(p->arena, NY_E_TERNARY, qdot_tok);
      tern->as.ternary.cond = target;
      tern->as.ternary.true_expr = access;

      token_t nil_tok = {.kind = NY_T_NIL, .lexeme = "nil", .len = 3};
      expr_t *nil_lit = expr_new(p->arena, NY_E_LITERAL, nil_tok);
      nil_lit->as.literal.kind = NY_LIT_INT;
      nil_lit->as.literal.as.i = 0;

      tern->as.ternary.false_expr = nil_lit;
      expr = tern;
    } else if (p->cur.kind == NY_T_LBRACK) {
      if (p->skipped_newline)
        break;
      /*
       * `"doc." [a, b]`: a string literal is indexed only when `[` follows
       * it directly (`"abc"[0]`). With a space it is a docstring followed by
       * a list literal, which used to parse as an index expression.
       */
      if (expr->kind == NY_E_LITERAL && expr->as.literal.kind == NY_LIT_STR &&
          (p->cur.line != p->prev.line ||
           p->cur.col != p->prev.col + (int)p->prev.len))
        break;
      parser_advance(p);
      expr_t *idx = expr_new(p->arena, NY_E_INDEX, p->cur);
      idx->as.index.target = expr;
      if (p->cur.kind != NY_T_RBRACK) {
        if (p->cur.kind == NY_T_COLON) {
          idx->as.index.start = NULL;
        } else {
          idx->as.index.start = p_parse_expr(p, 0);
        }
        if (parser_match(p, NY_T_COLON)) {
          if (p->cur.kind == NY_T_COLON) {
            expr_t *sent = expr_new(p->arena, NY_E_LITERAL, p->cur);
            sent->as.literal.kind = NY_LIT_INT;
            sent->as.literal.as.i = 0x3fffffff;
            idx->as.index.stop = sent;
          } else if (p->cur.kind != NY_T_RBRACK) {
            idx->as.index.stop = p_parse_expr(p, 0);
          } else {
            expr_t *sent = expr_new(p->arena, NY_E_LITERAL, p->cur);
            sent->as.literal.kind = NY_LIT_INT;
            sent->as.literal.as.i = 0x3fffffff;
            idx->as.index.stop = sent;
          }
          if (parser_match(p, NY_T_COLON)) {
            if (p->cur.kind != NY_T_RBRACK)
              idx->as.index.step = p_parse_expr(p, 0);
          }
        }
      }
      parser_expect(p, NY_T_RBRACK, NULL, NULL);
      expr = idx;
    } else if (p->cur.kind == NY_T_LBRACE && !p->skipped_newline &&
               expr_is_type_like_ident(expr) &&
               expr_lbrace_starts_named_fields(p)) {
      parser_error(p, p->cur, "named-field struct literals are not supported",
                   "use Type(value, value) positional constructor syntax");
      expr_skip_balanced_brace(p);
      break;
    } else {
      break;
    }
  }
  return expr;
}

static expr_t *parse_unary(parser_t *p) {
  if (p->cur.kind == NY_T_IDENT) {
    token_t tok = p->cur;
    token_t next = parser_peek(p);
    bool is_async = tok.len == 5 && memcmp(tok.lexeme, "async", 5) == 0;
    bool is_await = tok.len == 5 && memcmp(tok.lexeme, "await", 5) == 0;
    bool next_starts_expr = false;
    switch (next.kind) {
    case NY_T_IDENT:
    case NY_T_NUMBER:
    case NY_T_STRING:
    case NY_T_FSTRING:
    case NY_T_TRUE:
    case NY_T_FALSE:
    case NY_T_NIL:
    case NY_T_SIZEOF:
    case NY_T_COMPTIME:
    case NY_T_MATCH:
    case NY_T_DOT:
    case NY_T_LBRACK:
    case NY_T_LBRACE:
    case NY_T_ASM:
    case NY_T_EMBED:
    case NY_T_LAMBDA:
    case NY_T_FN:
    case NY_T_MINUS:
    case NY_T_NOT:
    case NY_T_BITAND:
    case NY_T_BITNOT:
      next_starts_expr = true;
      break;
    default:
      break;
    }
    if ((is_async || is_await) && next.kind != NY_T_LPAREN &&
        next_starts_expr) {
      parser_advance(p);
      expr_t *expr = expr_new(p->arena, NY_E_UNARY, tok);
      expr->as.unary.op = is_async ? "async" : "await";
      expr->as.unary.right = parse_unary(p);
      if (!expr->as.unary.right) {
        parser_error(p, tok,
                     is_async ? "expected expression after 'async'"
                              : "expected expression after 'await'",
                     NULL);
        return NULL;
      }
      return expr;
    }
  }
  if (p->cur.kind == NY_T_MINUS || p->cur.kind == NY_T_NOT ||
      p->cur.kind == NY_T_BITNOT) {
    token_t tok = p->cur;
    parser_advance(p);
    expr_t *expr = expr_new(p->arena, NY_E_UNARY, tok);
    if (tok.kind == NY_T_MINUS)
      expr->as.unary.op = "-";
    else if (tok.kind == NY_T_NOT)
      expr->as.unary.op = "!";
    else
      expr->as.unary.op = "~";
    expr->as.unary.right = p_parse_expr(p, precedence(NY_T_POW));
    if (!expr->as.unary.right) {
      parser_error(p, tok, "expected expression after unary operator", NULL);
      return NULL;
    }
    return expr;
  }
  if (p->cur.kind == NY_T_BITAND) {
    token_t tok = p->cur;
    parser_advance(p);
    /*
     * `&mut x` is an exclusive borrow; `&x` is shared. `mut` is a keyword
     * and cannot name a value, so this is unambiguous.
     */
    bool exclusive = false;
    if (p->cur.kind == NY_T_MUT) {
      exclusive = true;
      parser_advance(p);
    }
    expr_t *arg = parse_unary(p);
    if (!arg) {
      parser_error(p, tok, "expected expression after borrow operator '&'",
                   NULL);
      return NULL;
    }
    expr_t *callee = expr_new(p->arena, NY_E_IDENT, tok);
    if (exclusive) {
      callee->as.ident.name = parser_intern(p, "borrow_mut", 10);
      callee->as.ident.sym_id = ny_intern_str("borrow_mut", 10);
      callee->as.ident.hash = ny_hash64("borrow_mut", 10);
    } else {
      callee->as.ident.name = parser_intern(p, "borrow", 6);
      callee->as.ident.sym_id = ny_intern_str("borrow", 6);
      callee->as.ident.hash = ny_hash64("borrow", 6);
    }
    expr_t *call = expr_new(p->arena, NY_E_CALL, tok);
    call->as.call.callee = callee;
    call_arg_t call_arg = {.name = NULL, .val = arg};
    vec_push_arena(p->arena, &call->as.call.args, call_arg);
    return call;
  }
  if (p->cur.kind == NY_T_STAR) {
    token_t tok = p->cur;
    parser_advance(p);
    expr_t *target = parse_unary(p);
    if (!target) {
      parser_error(p, tok, "expected expression after dereference operator '*'",
                   NULL);
      return NULL;
    }
    if (parser_token_is_assign_op(p->cur)) {
      token_t assign_tok = p->cur;
      parser_advance(p);
      expr_t *rhs = p_parse_expr(p, 0);
      if (!rhs) {
        parser_error(p, assign_tok,
                     "expected expression after dereference assignment", NULL);
        return NULL;
      }
      if (!parser_assign_op_is_plain(assign_tok)) {
        token_kind bin_kind = parser_assign_op_binary_kind(assign_tok);
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC) &&
            (assign_tok.module_features & NY_MODULE_FEATURE_USER))
          ny_dbg_heuristic_event(
              "AST_DESUGAR",
              "%u:%u dereference %s -> store64_i(target, old %s rhs)",
              assign_tok.line, assign_tok.col,
              parser_token_name(assign_tok.kind), parser_token_name(bin_kind));
        token_t op_tok = assign_tok;
        expr_t *left = expr_new(p->arena, NY_E_DEREF, tok);
        left->as.deref.target = target;
        expr_t *bin = expr_new(p->arena, NY_E_BINARY, op_tok);
        bin->as.binary.op = parser_token_name(bin_kind);
        bin->as.binary.left = left;
        bin->as.binary.right = rhs;
        rhs = bin;
      }
      expr_t *callee = expr_new(p->arena, NY_E_IDENT, tok);
      callee->as.ident.name = parser_intern(p, "store64_i", 9);
      callee->as.ident.sym_id = ny_intern_str("store64_i", 9);
      callee->as.ident.hash = ny_hash64("store64_i", 9);
      expr_t *call = expr_new(p->arena, NY_E_CALL, tok);
      call->as.call.callee = callee;
      vec_push_arena(p->arena, &call->as.call.args,
                     ((call_arg_t){.name = NULL, .val = target}));
      vec_push_arena(p->arena, &call->as.call.args,
                     ((call_arg_t){.name = NULL, .val = rhs}));
      return call;
    }
    expr_t *e = expr_new(p->arena, NY_E_DEREF, tok);
    e->as.deref.target = target;
    return e;
  }
  return parse_postfix(p);
}
static expr_t *parse_expr_impl(parser_t *p, int prec) {

  expr_t *left = parse_unary(p);
  while (true) {
    /*
     * A leading minus on the next statement is unary, not a continuation of
     * the expression we just parsed.  Only apply this at the outer statement
     * expression level: recursive expressions preserve newlines inside
     * grouped forms and after an operator.
     */
    if (p->skipped_newline &&
        (p->stop_expr_at_newline ||
         (p->expr_depth == p->stmt_expr_depth && p->cur.kind == NY_T_MINUS)))
      break;
    if (p->proof_type_depth > 0 && p->cur.kind == NY_T_GT) {
      /*
       * A proof type ends in `> name`, `> )`, `> {`, or `> =`.  Looking two
       * tokens ahead keeps ordinary `left > right` comparisons intact.
       */
      lexer_t look = p->lex;
      token_t look_tok = lexer_next(&look);
      token_kind after = look_tok.kind;
      if (after == NY_T_IDENT) {
        look_tok = lexer_next(&look);
        after = look_tok.kind;
      }
      if (after == NY_T_COMMA || after == NY_T_RPAREN || after == NY_T_LBRACE ||
          after == NY_T_ASSIGN || after == NY_T_ARROW)
        break;
    }
    int pcur = precedence(p->cur.kind);
    if (pcur < prec || pcur == 0)
      break;
    token_t op = p->cur;

    if (parser_match(p, NY_T_PIPE)) {
      token_t pipe_tok = op;
      if (p->cur.kind == NY_T_LBRACK) {
        token_t lbrack = p->cur;
        parser_advance(p);
        expr_t *idx = p_parse_expr(p, 0);
        parser_expect(p, NY_T_RBRACK, "']' in piped index", NULL);
        expr_t *ix = expr_new(p->arena, NY_E_INDEX, lbrack);
        ix->as.index.target = left;
        ix->as.index.start = idx;
        left = ix;
        continue;
      }
      if (p->cur.kind == NY_T_DOT) {
        parser_advance(p);
        if (p->cur.kind != NY_T_IDENT) {
          parser_error(p, p->cur, "expected identifier after '|> .'", NULL);
          return left;
        }
        token_t id_tok = p->cur;
        const char *name = expr_ast_build_fast()
                               ? parser_intern_tok(p, id_tok)
                               : arena_strndup(p->arena, id_tok.lexeme, id_tok.len);
        parser_advance(p);
        if (p->cur.kind == NY_T_LPAREN) {
          parser_advance(p);
          expr_t *mc = expr_new(p->arena, NY_E_MEMCALL, id_tok);
          mc->as.memcall.target = left;
          mc->as.memcall.name = name;
          parse_call_arg_list(p, &mc->as.memcall.args,
                              "')' in piped member call");
          left = mc;
        } else {
          expr_t *m = expr_new(p->arena, NY_E_MEMBER, id_tok);
          m->as.member.target = left;
          m->as.member.name = name;
          left = m;
        }
        continue;
      }
      expr_t *rhs = p_parse_expr(p, pcur + 1);
      if (rhs->kind == NY_E_CALL) {
        call_arg_t arg = {.name = NULL, .val = left};
        vec_insert_arena(p->arena, &rhs->as.call.args, 0, arg);
        left = rhs;
      } else {
        expr_t *call = expr_new(p->arena, NY_E_CALL, pipe_tok);
        call->as.call.callee = rhs;
        call_arg_t arg = {.name = NULL, .val = left};
        vec_push_arena(p->arena, &call->as.call.args, arg);
        left = call;
      }
      continue;
    }

    parser_advance(p);
    expr_t *right = p_parse_expr(p, op.kind == NY_T_POW ? pcur : pcur + 1);

    if (op.kind == NY_T_QUESTION_QUESTION) {
      /*
       * Nil coalescing selects the left value unless it is exactly nil. Keep
       * the branch value itself unchanged so falsy values such as 0, false,
       * and the empty string do not select the fallback.
       */
      expr_t *nil = expr_new(p->arena, NY_E_LITERAL, op);
      if (!nil)
        return NULL;
      nil->tok.kind = NY_T_NIL;
      nil->as.literal.kind = NY_LIT_INT;
      nil->as.literal.as.i = 0;
      expr_t *is_not_nil = expr_new(p->arena, NY_E_BINARY, op);
      if (!is_not_nil)
        return NULL;
      is_not_nil->as.binary.op = "!=";
      is_not_nil->as.binary.left = left;
      is_not_nil->as.binary.right = nil;
      expr_t *tern = expr_new(p->arena, NY_E_TERNARY, op);
      if (!tern)
        return NULL;
      tern->as.ternary.cond = is_not_nil;
      tern->as.ternary.true_expr = left;
      tern->as.ternary.false_expr = right;
      tern->as.ternary.nil_coalesce = true;
      left = tern;
    } else if (op.kind == NY_T_AND || op.kind == NY_T_OR) {
      expr_t *bin = expr_new(p->arena, NY_E_LOGICAL, op);
      bin->as.logical.op = (op.kind == NY_T_AND) ? "&&" : "||";
      bin->as.logical.left = left;
      bin->as.logical.right = right;
      left = bin;
    } else {
      expr_t *bin = expr_new(p->arena, NY_E_BINARY, op);
      bin->as.binary.op = (op.kind == NY_T_POW || op.kind == NY_T_BITXOR)
                              ? parser_token_name(op.kind)
                          : expr_binop_dedup_enabled()
                              ? parser_intern_fast(p, op.lexeme, op.len)
                              : arena_strndup(p->arena, op.lexeme, op.len);
      bin->as.binary.left = left;
      bin->as.binary.right = right;
      left = bin;
    }
  }
  if (prec == 0 && p->cur.kind == NY_T_QUESTION) {
    token_t tok = p->cur;
    if (expr_ternary_has_colon(p)) {
      parser_advance(p);
      expr_t *true_expr = p_parse_expr(p, 0);
      parser_expect(p, NY_T_COLON, ":", "ternary operator requires ':'");
      expr_t *false_expr = p_parse_expr(p, 0);
      expr_t *ternary = expr_new(p->arena, NY_E_TERNARY, tok);
      ternary->as.ternary.cond = left;
      ternary->as.ternary.true_expr = true_expr;
      ternary->as.ternary.false_expr = false_expr;
      left = ternary;
    }
  }
  return left;
}
#define NY_MAX_PARSE_DEPTH 512

expr_t *p_parse_expr(parser_t *p, int prec) {
  if (!p)
    return NULL;
  if (p->expr_depth_exceeded)
    return NULL;
  if (p->expr_depth >= NY_MAX_PARSE_DEPTH) {
    parser_error(
        p, p->cur, "maximum expression nesting depth exceeded (512)",
        "simplify the expression or split it into intermediate values");
    p->expr_depth_exceeded = true;
    return NULL;
  }
  p->expr_depth++;
  expr_t *result = parse_expr_impl(p, prec);
  p->expr_depth--;
  return result;
}
