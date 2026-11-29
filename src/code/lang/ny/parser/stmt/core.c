/*
 * Statement parser core: fn, let, mut, def, type, module, extern,
 * and top-level declaration parsing with attribute/directive handling.
 */
#include <errno.h>

static char *parse_name_splice_owned(parser_t *p) {
  token_t start = p->cur;
  parser_advance(p);
  token_t key = p->cur;
  if (key.kind != NY_T_IDENT) {
    parser_error(p, key, "expected identifier in name splice", NULL);
    return NULL;
  }
  parser_advance(p);
  token_t member = {0};
  if (parser_match(p, NY_T_DOT)) {
    member = p->cur;
    if (member.kind != NY_T_IDENT) {
      parser_error(p, member, "expected property after '.' in splice", NULL);
      return NULL;
    }
    parser_advance(p);
  }
  parser_expect(p, NY_T_RBRACE, "'}' after name splice", NULL);
  size_t cap = key.len + member.len + 40;
  char *text = malloc(cap);
  if (!text) {
    parser_error(p, start, "out of memory", NULL);
    return NULL;
  }
  int n = member.kind == NY_T_IDENT
              ? snprintf(text, cap, "${%.*s.%.*s}", (int)key.len, key.lexeme,
                         (int)member.len, member.lexeme)
              : snprintf(text, cap, "${%.*s}", (int)key.len, key.lexeme);
  if (n < 0) {
    free(text);
    parser_error(p, start, "invalid name splice", NULL);
    return NULL;
  }
  return text;
}

static char *parse_dotted_ident_owned(parser_t *p, const char *first_err,
                                      const char *after_dot_err) {
  if (p->cur.kind == NY_T_DOLLAR_LBRACE) {
    token_t start_tok = p->cur;
    parser_advance(p);
    token_t id_tok = p->cur;
    if (p->cur.kind == NY_T_IDENT) {
      parser_advance(p);
      /*
       * Dotted reflection properties (for example `${field.name}`) are
       * valid splice keys in declaration names just as they are in
       * expressions. Keep the source spelling intact for comptime
       * substitution.
       */
      token_t dot_tok = {0};
      token_t member_tok = {0};
      if (parser_match(p, NY_T_DOT)) {
        dot_tok = p->prev;
        member_tok = p->cur;
        if (p->cur.kind != NY_T_IDENT) {
          parser_error(p, p->cur, "expected property after '.' in splice",
                       NULL);
          return NULL;
        }
        parser_advance(p);
      }
      parser_expect(p, NY_T_RBRACE, "'}' after template parameter", NULL);
      size_t cap = id_tok.len + member_tok.len + 40;
      char *buf = malloc(cap);
      if (!buf) {
        parser_error(p, start_tok, "out of memory", NULL);
        return NULL;
      }
      int n =
          dot_tok.kind == NY_T_DOT
              ? snprintf(buf, cap, "${%.*s.%.*s}", (int)id_tok.len,
                         id_tok.lexeme, (int)member_tok.len, member_tok.lexeme)
              : snprintf(buf, cap, "${%.*s}", (int)id_tok.len, id_tok.lexeme);
      if (n < 0)
        n = 0;
      size_t len = (size_t)n;
      while ((p->cur.kind == NY_T_IDENT || p->cur.kind == NY_T_DOLLAR_LBRACE) &&
             p->cur.col == (int)(p->prev.col + p->prev.len)) {
        bool part_owned = p->cur.kind != NY_T_IDENT;
        char *part =
            !part_owned ? (char *)p->cur.lexeme : parse_name_splice_owned(p);
        size_t part_len = part_owned ? (part ? strlen(part) : 0) : p->cur.len;
        if (!part) {
          free(buf);
          return NULL;
        }
        if (len + part_len + 1 > cap) {
          cap = (len + part_len + 1) * 2;
          char *nb = realloc(buf, cap);
          if (!nb) {
            if (part_owned)
              free(part);
            free(buf);
            return NULL;
          }
          buf = nb;
        }
        memcpy(buf + len, part, part_len);
        len += part_len;
        if (part_owned)
          free(part);
        else
          parser_advance(p);
      }
      buf[len] = '\0';
      return buf;
    }
  }
  if (p->cur.kind != NY_T_IDENT && p->cur.kind != NY_T_NUMBER) {
    parser_error(p, p->cur, first_err ? first_err : "expected identifier",
                 NULL);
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

  while ((p->cur.kind == NY_T_IDENT || p->cur.kind == NY_T_DOLLAR_LBRACE) &&
         p->cur.col == (int)(p->prev.col + p->prev.len)) {
    bool part_owned = p->cur.kind != NY_T_IDENT;
    char *part =
        !part_owned ? (char *)p->cur.lexeme : parse_name_splice_owned(p);
    size_t part_len = part_owned ? (part ? strlen(part) : 0) : p->cur.len;
    if (!part) {
      free(buf);
      return NULL;
    }
    if (len + part_len + 1 > cap) {
      cap = (len + part_len + 1) * 2;
      char *nb = realloc(buf, cap);
      if (!nb) {
        if (part_owned)
          free(part);
        free(buf);
        return NULL;
      }
      buf = nb;
    }
    memcpy(buf + len, part, part_len);
    len += part_len;
    if (part_owned)
      free(part);
    else
      parser_advance(p);
  }

  while (parser_match(p, NY_T_DOT)) {

    if (p->cur.kind != NY_T_IDENT && p->cur.kind != NY_T_NUMBER) {
      parser_error(p, p->cur,
                   after_dot_err ? after_dot_err
                                 : "expected identifier after '.'",
                   NULL);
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

    while (p->cur.kind == NY_T_IDENT &&
           p->cur.col == (int)(p->prev.col + p->prev.len)) {
      if (len + p->cur.len + 1 > cap) {
        cap = (len + p->cur.len + 1) * 2;
        char *nb = realloc(buf, cap);
        if (!nb) {
          free(buf);
          parser_error(p, p->cur, "out of memory", NULL);
          return NULL;
        }
        buf = nb;
      }
      memcpy(buf + len, p->cur.lexeme, p->cur.len);
      len += p->cur.len;
      parser_advance(p);
    }
  }
  buf[len] = '\0';
  return buf;
}

static bool parser_token_starts_file_level_decl(token_t tok) {
  switch (tok.kind) {
  case NY_T_FN:
  case NY_T_USE:
  case NY_T_EXTERN:
  case NY_T_MODULE:
  case NY_T_STRUCT:
  case NY_T_ENUM:
  case NY_T_COMPTIME:
  case NY_T_AT:
    return true;
  default:
    return false;
  }
}

static bool parser_block_allows_file_level_decls(parser_t *p, token_t lbrace) {
  if (!p || !p->src || !lbrace.lexeme)
    return false;
  const char *line = lbrace.lexeme;
  while (line > p->src && line[-1] != '\n' && line[-1] != '\r')
    line--;
  while (*line == ' ' || *line == '\t')
    line++;
  if (*line == '#')
    return true;
  return line + 6 <= lbrace.lexeme && memcmp(line, "module", 6) == 0 &&
         (line[6] == ' ' || line[6] == '\t' || line[6] == '(');
}

/*
 * In Nytrix a ';' followed by whitespace (or end of line) starts a line
 * comment, so a C-style separator such as `{ 1; 2 }` silently drops `2 }` and
 * yields a confusing "missing '}'" at EOF. Returns true when a line comment
 * between the block-open line and EOF likely swallowed the closing '}'.
 */
static bool parser_semicolon_swallowed_rbrace(parser_t *p, int opened_line,
                                              int *semi_line, int *semi_col) {
  if (semi_line)
    *semi_line = 0;
  if (semi_col)
    *semi_col = 0;
  if (!p || !p->src || opened_line < 1)
    return false;
  /*
   * The pipeline concatenates [stdlib][#line 1 "file"][user source] into one
   * buffer; split_pos marks where the user region begins. The lexer resets
   * its line counter to 1 at split_pos, so a raw scan from p->src would
   * count stdlib lines and report a bogus "line 7563". Start the scan at the
   * user region and skip the leading #line directive (if any), exactly the
   * way the lexer maps the region.
   */
  const char *line = p->src;
  int line_no = 1;
  if (p->lex.split_pos > 0) {
    const char *region = p->src + p->lex.split_pos;
    if (strncmp(region, "#line ", 6) == 0) {
      const char *nl = strchr(region, '\n');
      if (nl)
        region = nl + 1;
    }
    line = region;
  } else {
    while (line_no < opened_line && *line) {
      if (*line == '\n')
        line_no++;
      line++;
    }
  }
  while (*line) {
    const char *eol = line;
    while (*eol && *eol != '\n')
      eol++;
    bool in_str = false;
    for (const char *c = line; c < eol; c++) {
      char ch = *c;
      if (in_str) {
        if (ch == '\\') {
          c++;
        } else if (ch == '"') {
          in_str = false;
        }
        continue;
      }
      if (ch == '"') {
        in_str = true;
        continue;
      }
      if (ch != ';')
        continue;
      char nx = (c + 1 < eol) ? c[1] : '\0';
      /*
       * ';{', ';<', ';[', ';(' and ';MARKER' start block comments that the
       * lexer diagnoses on its own; every other ';' is a line comment that
       * swallows the rest of its line.
       */
      if (nx == '{' || nx == '<' || nx == '[' || nx == '(' ||
          (nx >= 'a' && nx <= 'z') || (nx >= 'A' && nx <= 'Z') || nx == '_')
        continue;
      bool has_rbrace = false;
      for (const char *q = c + 1; q < eol; q++) {
        if (*q == '}') {
          has_rbrace = true;
          break;
        }
      }
      if (has_rbrace) {
        if (semi_line)
          *semi_line = line_no;
        if (semi_col)
          *semi_col = (int)(c - line) + 1;
        return true;
      }
    }
    if (!*eol)
      break;
    line = eol + 1;
    line_no++;
  }
  return false;
}

static void parser_report_missing_rbrace_once(parser_t *p, token_t at,
                                              const char *msg,
                                              int opened_line) {
  if (p->last_error_line == at.line && p->last_error_col == at.col &&
      strcmp(p->last_error_msg, msg) == 0)
    return;
  char hint[256];
  if (at.kind == NY_T_EOF) {
    int s_line = 0, s_col = 0;
    if (parser_semicolon_swallowed_rbrace(p, opened_line, &s_line, &s_col)) {
      if (s_line > 0 && s_col > 0) {
        snprintf(hint, sizeof(hint),
                 "';' is a comment in Nytrix (at line %d:%d), so everything "
                 "after it on that line (including the closing '}') was "
                 "ignored; to split statements just use a space instead, or "
                 "put the closing '}' of the block opened at line %d on its "
                 "own line",
                 s_line, s_col, opened_line);
      } else {
        snprintf(
            hint, sizeof(hint),
            "';' is a comment in Nytrix, so everything after it on that line "
            "(including the closing '}') was ignored; to split statements "
            "just use a space instead, or put the closing '}' of the block "
            "opened at line %d on its own line",
            opened_line);
      }
    } else {
      snprintf(
          hint, sizeof(hint),
          "check for an unmatched brace; close the block opened at line %d",
          opened_line);
    }
  } else {
    snprintf(hint, sizeof(hint),
             "close the block opened at line %d before starting this top-level "
             "declaration",
             opened_line);
  }
  parser_error(p, at, msg, hint);
}

static void stmt_list_push_flat(parser_t *p, ny_stmt_list *out, stmt_t *s);
static expr_t *parse_assignment_rhs_expr(parser_t *p) {
  bool prev_stop = p->stop_expr_at_newline;
  p->stop_expr_at_newline = true;
  expr_t *rhs = p_parse_expr(p, 0);
  p->stop_expr_at_newline = prev_stop;
  return rhs;
}

static stmt_t *parse_leading_deref_assign_stmt(parser_t *p) {
  if (!p || p->cur.kind != NY_T_STAR || parser_peek(p).kind != NY_T_IDENT)
    return NULL;
  parser_t save = *p;
  token_t first = p->cur;
  parser_advance(p);
  token_t ident_tok = p->cur;
  expr_t *target = expr_new(p->arena, NY_E_IDENT, ident_tok);
  target->as.ident.name =
      arena_strndup(p->arena, ident_tok.lexeme, ident_tok.len);
  target->as.ident.sym_id = ident_tok.sym_id;
  parser_advance(p);
  if (!parser_token_is_assign_op(p->cur)) {
    *p = save;
    return NULL;
  }
  token_t assign_tok = p->cur;
  parser_advance(p);
  expr_t *rhs = parse_assignment_rhs_expr(p);
  parser_match(p, NY_T_SEMI);
  if (!rhs) {
    parser_error(p, assign_tok,
                 "expected expression after dereference assignment", NULL);
    return NULL;
  }
  if (!parser_assign_op_is_plain(assign_tok)) {
    token_kind bin_kind = parser_assign_op_binary_kind(assign_tok);
    token_t op_tok = assign_tok;
    expr_t *left = expr_new(p->arena, NY_E_DEREF, first);
    left->as.deref.target = target;
    expr_t *bin = expr_new(p->arena, NY_E_BINARY, op_tok);
    bin->as.binary.op = parser_token_name(bin_kind);
    bin->as.binary.left = left;
    bin->as.binary.right = rhs;
    rhs = bin;
  }
  expr_t *callee = expr_new(p->arena, NY_E_IDENT, first);
  callee->as.ident.name = arena_strndup(p->arena, "store64_i", 9);
  callee->as.ident.sym_id = ny_intern_str("store64_i", 9);
  expr_t *call = expr_new(p->arena, NY_E_CALL, first);
  call->as.call.callee = callee;
  vec_push_arena(p->arena, &call->as.call.args, ((call_arg_t){NULL, target}));
  vec_push_arena(p->arena, &call->as.call.args, ((call_arg_t){NULL, rhs}));
  stmt_t *s = stmt_new(p->arena, NY_S_EXPR, first);
  s->as.expr.expr = call;
  return s;
}

static void parse_stmt_append_or_sync(parser_t *p, ny_stmt_list *out) {
  token_t before = p->cur;
  parser_t saved = *p;
  stmt_t *s = parse_leading_deref_assign_stmt(p);
  if (!s)
    s = p_parse_stmt(p);
  if (before.kind == NY_T_STAR && parser_token_is_assign_op(p->cur)) {
    *p = saved;
    s = parse_leading_deref_assign_stmt(p);
  }
  if (s) {
    parser_record_ct_decl(p, s);
    stmt_list_push_flat(p, out, s);
  } else if (p->had_error) {
    parser_sync_stmt_boundary(p);
    if (p->block_depth == 0 && p->cur.kind == NY_T_RBRACE)
      parser_advance(p);
  }
  if (p->cur.kind == before.kind && p->cur.lexeme == before.lexeme &&
      p->cur.len == before.len && p->cur.kind != NY_T_EOF &&
      p->cur.kind != NY_T_RBRACE) {
    parser_advance(p);
  }
}

static stmt_t *stmt_new_transparent_block(parser_t *p, token_t tok) {
  stmt_t *block = stmt_new(p->arena, NY_S_BLOCK, tok);
  block->as.block.transparent = true;
  return block;
}

static void stmt_list_push_flat(parser_t *p, ny_stmt_list *out, stmt_t *s) {
  if (!s)
    return;
  if (s->kind == NY_S_BLOCK && s->as.block.transparent) {
    for (size_t i = 0; i < s->as.block.body.len; i++)
      stmt_list_push_flat(p, out, s->as.block.body.data[i]);
    return;
  }
  vec_push_arena(p->arena, out, s);
}

static bool stmt_lbrace_starts_dict_literal(parser_t *p) {
  if (!p || p->cur.kind != NY_T_LBRACE)
    return false;
  parser_t scan = *p;
  parser_advance(&scan);
  if (scan.cur.kind != NY_T_STRING && scan.cur.kind != NY_T_NUMBER)
    return false;
  int paren = 0;
  int bracket = 0;
  int brace = 0;
  while (scan.cur.kind != NY_T_EOF) {
    token_kind k = scan.cur.kind;
    if (paren == 0 && bracket == 0 && brace == 0) {
      if (k == NY_T_COLON)
        return true;
      if (k == NY_T_COMMA || k == NY_T_RBRACE)
        return false;
    }
    if (k == NY_T_LPAREN)
      paren++;
    else if (k == NY_T_RPAREN)
      paren--;
    else if (k == NY_T_LBRACK)
      bracket++;
    else if (k == NY_T_RBRACK)
      bracket--;
    else if (k == NY_T_LBRACE)
      brace++;
    else if (k == NY_T_RBRACE) {
      if (brace == 0)
        return false;
      brace--;
    }
    parser_advance(&scan);
  }
  return false;
}

static bool stmt_token_looks_type_name(token_t tok) {
  if (tok.kind != NY_T_IDENT || !tok.lexeme || tok.len == 0)
    return false;
  unsigned char ch = (unsigned char)tok.lexeme[0];
  return parser_token_is_builtin_type(tok) || isupper(ch) || ch == '_';
}

static bool stmt_token_can_follow_decl_name(token_kind kind) {
  return kind == NY_T_ASSIGN || kind == NY_T_COMMA || kind == NY_T_SEMI ||
         kind == NY_T_RBRACE || kind == NY_T_EOF;
}

static bool stmt_looks_type_first_binding(parser_t *p) {
  if (!p || !parser_token_can_start_type_ref(p->cur))
    return false;

  if (p->cur.kind == NY_T_IDENT) {
    token_kind next = parser_peek(p).kind;
    bool sigma_type = p->cur.len == 6 &&
                      strncmp(p->cur.lexeme, "exists", 6) == 0 &&
                      next == NY_T_LPAREN;
    bool alias_apply =
        next == NY_T_LPAREN && parser_current_token_is_type_alias(p);
    bool universe_level =
        next == NY_T_NUMBER &&
        parser_type_ref_is_type_universe(
            arena_strndup(p->arena, p->cur.lexeme, p->cur.len));
    if (!sigma_type && !alias_apply && !universe_level && next != NY_T_IDENT &&
        next != NY_T_LT && next != NY_T_DOT)
      return false;
  }

  parser_t probe = *p;
  probe.quiet = true;
  const char *type = parse_type_ref(&probe, NULL);
  if (!type || probe.cur.kind != NY_T_IDENT)
    return false;

  parser_advance(&probe);
  return stmt_token_can_follow_decl_name(probe.cur.kind);
}

static bool stmt_ident_lbrace_starts_named_fields(parser_t *p) {
  if (!p || p->cur.kind != NY_T_IDENT)
    return false;
  parser_t scan = *p;
  parser_advance(&scan);
  if (scan.cur.kind != NY_T_LBRACE)
    return false;
  parser_advance(&scan);
  if (scan.cur.kind != NY_T_IDENT && scan.cur.kind != NY_T_STRING)
    return false;
  parser_advance(&scan);
  return scan.cur.kind == NY_T_COLON;
}

static void stmt_skip_named_field_literal(parser_t *p) {
  if (!p || p->cur.kind != NY_T_IDENT)
    return;
  parser_advance(p);
  if (p->cur.kind != NY_T_LBRACE)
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

static expr_t *make_ident_expr(parser_t *p, token_t tok, const char *name) {
  if (name) {
    tok.lexeme = name;
    tok.len = strlen(name);
  }
  expr_t *e = expr_new(p->arena, NY_E_IDENT, tok);
  e->as.ident.name = name;
  e->as.ident.sym_id = name ? ny_intern_str(name, strlen(name)) : 0;
  e->as.ident.hash = name ? ny_hash64_cstr(name) : 0;
  return e;
}

static expr_t *make_call_expr(parser_t *p, token_t tok, const char *callee_name,
                              const char *arg_name) {
  expr_t *callee = make_ident_expr(p, tok, callee_name);
  expr_t *arg = make_ident_expr(p, tok, arg_name);
  expr_t *call = expr_new(p->arena, NY_E_CALL, tok);
  call->as.call.callee = callee;
  vec_push_arena(p->arena, &call->as.call.args,
                 ((call_arg_t){.name = NULL, .val = arg}));
  return call;
}

static expr_t *make_zero_arg_call_expr(parser_t *p, token_t tok,
                                       const char *callee_name) {
  expr_t *callee = make_ident_expr(p, tok, callee_name);
  expr_t *call = expr_new(p->arena, NY_E_CALL, tok);
  call->as.call.callee = callee;
  return call;
}

static stmt_t *make_expr_stmt(parser_t *p, token_t tok, expr_t *e) {
  stmt_t *s = stmt_new(p->arena, NY_S_EXPR, tok);
  s->as.expr.expr = e;
  return s;
}

static stmt_t *make_call_block(parser_t *p, token_t tok,
                               const char *callee_name, const char *arg_name) {
  stmt_t *blk = stmt_new(p->arena, NY_S_BLOCK, tok);
  vec_push_arena(
      p->arena, &blk->as.block.body,
      make_expr_stmt(p, tok, make_call_expr(p, tok, callee_name, arg_name)));
  return blk;
}

static bool resource_type_uses_free(const char *type_name) {
  if (!type_name)
    return false;
  while (*type_name == '?')
    type_name++;
  return strcmp(type_name, "ptr") == 0 || *type_name == '*';
}

static stmt_t *make_resource_cleanup(parser_t *p, token_t tok,
                                     const char *type_name, const char *name) {
  if (!resource_type_uses_free(type_name))
    return make_call_block(p, tok, "close", name);

  stmt_t *if_stmt = stmt_new(p->arena, NY_S_IF, tok);
  /*
   * Resource pointers are nullable, but strict mode requires an explicit
   * boolean condition.  Desugar the cleanup guard as `name != 0` so the
   * generated AST remains valid under the same rules as user code.
   */
  expr_t *test = expr_new(p->arena, NY_E_BINARY, tok);
  test->as.binary.op = "!=";
  test->as.binary.left = make_ident_expr(p, tok, name);
  expr_t *zero = expr_new(p->arena, NY_E_LITERAL, tok);
  zero->as.literal.kind = NY_LIT_INT;
  zero->as.literal.as.i = 0;
  test->as.binary.right = zero;
  if_stmt->as.iff.test = test;
  if_stmt->as.iff.conseq = make_call_block(p, tok, "free", name);
  return if_stmt;
}

static const char *parse_missing_ident_hint(token_t tok, const char *what) {
  static char buf[192];
  if (tok.kind == NY_T_SEMI) {
    snprintf(buf, sizeof(buf),
             "';' starts a line comment here; all text after it on this line "
             "is ignored. Put the "
             "%s name before ';' or on its own line",
             what ? what : "binding");
    return buf;
  }
  if (tok.kind == NY_T_ASSIGN) {
    snprintf(buf, sizeof(buf), "did you forget the %s name before '='?",
             what ? what : "binding");
    return buf;
  }
  switch (tok.kind) {
  case NY_T_FN:
  case NY_T_IF:
  case NY_T_ELSE:
  case NY_T_WHILE:
  case NY_T_FOR:
  case NY_T_RETURN:
  case NY_T_BREAK:
  case NY_T_CONTINUE:
  case NY_T_MATCH:
  case NY_T_MUT:
  case NY_T_DEF:
  case NY_T_TRY:
  case NY_T_CATCH:
  case NY_T_USE:
  case NY_T_EXTERN:
  case NY_T_MODULE:
  case NY_T_DEFER:
    snprintf(buf, sizeof(buf),
             "'%s' is a keyword and cannot be used as a %s name",
             parser_token_name(tok.kind), what ? what : "binding");
    return buf;
  default:
    return NULL;
  }
}

static char *parse_qualified_name(parser_t *p) {
  char *owned = parse_dotted_ident_owned(p, "expected identifier",
                                         "expected identifier after '.'");
  if (!owned)
    return NULL;
  size_t result_len = strlen(owned);
  if (p->current_module) {
    size_t clen = strlen(p->current_module);
    if (!(result_len >= clen && strncmp(p->current_module, owned, clen) == 0 &&
          (owned[clen] == '.' || owned[clen] == '\0'))) {
      char *prefixed = malloc(clen + 1 + result_len + 1);
      if (!prefixed) {
        free(owned);
        parser_error(p, p->cur, "out of memory", NULL);
        return NULL;
      }
      memcpy(prefixed, p->current_module, clen);
      prefixed[clen] = '.';
      memcpy(prefixed + clen + 1, owned, result_len + 1);
      free(owned);
      owned = prefixed;
      result_len = clen + 1 + result_len;
    }
  }
  const char *name = parser_intern(p, owned, result_len);
  free(owned);
  return (char *)name;
}

/*
 * type-level aliases and type-level functions
 */

static bool alias_ident_start(char c) {
  return isalpha((unsigned char)c) || c == '_';
}

static bool alias_ident_char(char c) {
  return isalnum((unsigned char)c) || c == '_';
}

static const char *alias_skip_space(const char *s) {
  while (s && (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r'))
    s++;
  return s;
}

bool parser_type_ref_is_type_universe(const char *type) {
  if (!type)
    return false;
  const char *t = type;
  while (*t == '?' || *t == '*')
    t++;
  const char *leaf = strrchr(t, '.');
  leaf = leaf ? leaf + 1 : t;
  return strncmp(leaf, "Type", 4) == 0 &&
         (leaf[4] == '\0' || leaf[4] == '<' || leaf[4] == ' ');
}

parser_type_alias *parser_find_type_alias(parser_t *p, const char *name) {
  if (!p || !name || !*name)
    return NULL;
  const char *dot = strrchr(name, '.');
  const char *leaf = dot ? dot + 1 : name;
  size_t qualifier_len = dot ? (size_t)(dot - name) : 0;
  for (parser_type_alias *a = p->type_aliases; a; a = a->next) {
    if (!a->name || strcmp(a->name, leaf) != 0)
      continue;
    if (dot) {
      if (!a->module || strlen(a->module) != qualifier_len ||
          strncmp(a->module, name, qualifier_len) != 0)
        continue;
      return a;
    }
    if (!a->module || !*a->module ||
        (p->current_module && strcmp(a->module, p->current_module) == 0))
      return a;
  }
  return NULL;
}

typedef struct alias_buf_t {
  char *data;
  size_t len;
  size_t cap;
  bool oom;
} alias_buf_t;

static void alias_buf_put(alias_buf_t *b, const char *s, size_t n) {
  if (b->oom || !s || n == 0)
    return;
  if (b->len + n + 1 > b->cap) {
    size_t cap = b->cap ? b->cap : 64;
    while (cap < b->len + n + 1)
      cap *= 2;
    char *next = realloc(b->data, cap);
    if (!next) {
      b->oom = true;
      return;
    }
    b->data = next;
    b->cap = cap;
  }
  memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = '\0';
}

static void alias_buf_puts(alias_buf_t *b, const char *s) {
  alias_buf_put(b, s, s ? strlen(s) : 0);
}

static char *alias_buf_take(alias_buf_t *b) {
  if (b->oom || !b->data)
    return NULL;
  char *out = b->data;
  b->data = NULL;
  return out;
}

/*
 * Split a type text into its head constructor and balanced arguments.
 */
static bool alias_split_apply(const char *text, char **head_out,
                              char ***args_out, size_t *argc_out) {
  if (!text || !head_out || !args_out || !argc_out)
    return false;
  const char *open = NULL;
  for (const char *s = text; *s; ++s) {
    if (*s == '<' || *s == '(') {
      open = s;
      break;
    }
  }
  if (!open)
    return false;
  char close_ch = *open == '<' ? '>' : ')';
  int depth = 0;
  const char *close = NULL;
  for (const char *s = open; *s; ++s) {
    if (*s == *open && *s == close_ch)
      depth++;
    else if (*s == *open)
      depth++;
    else if (*s == close_ch) {
      depth--;
      if (depth == 0) {
        close = s;
        break;
      }
    }
  }
  if (!close || close[1] != '\0')
    return false;
  const char *head_end = open;
  while (head_end > text && (head_end[-1] == ' ' || head_end[-1] == '\t'))
    head_end--;
  char *head = ny_strndup(text, (size_t)(head_end - text));
  if (!head)
    return false;
  size_t cap = 4;
  size_t argc = 0;
  char **args = malloc(cap * sizeof(char *));
  if (!args) {
    free(head);
    return false;
  }
  const char *start = open + 1;
  int paren = 0;
  int angle = 0;
  const char *p = start;
  for (;; ++p) {
    char c = *p;
    bool at_end = p == close;
    if (!at_end) {
      if (c == '(')
        paren++;
      else if (c == ')')
        paren--;
      else if (c == '<')
        angle++;
      else if (c == '>')
        angle--;
    }
    if (at_end || (c == ',' && paren == 0 && angle == 0)) {
      const char *end = p;
      while (end > start && (end[-1] == ' ' || end[-1] == '\t'))
        end--;
      const char *arg_start = start;
      while (arg_start < end && (*arg_start == ' ' || *arg_start == '\t'))
        arg_start++;
      if (end > arg_start) {
        if (argc == cap) {
          cap *= 2;
          char **next = realloc(args, cap * sizeof(char *));
          if (!next) {
            for (size_t i = 0; i < argc; ++i)
              free(args[i]);
            free(args);
            free(head);
            return false;
          }
          args = next;
        }
        args[argc] = ny_strndup(arg_start, (size_t)(end - arg_start));
        if (!args[argc]) {
          for (size_t i = 0; i < argc; ++i)
            free(args[i]);
          free(args);
          free(head);
          return false;
        }
        argc++;
      }
      if (at_end)
        break;
      start = p + 1;
    }
  }
  *head_out = head;
  *args_out = args;
  *argc_out = argc;
  return true;
}

static void alias_free_args(char **args, size_t argc) {
  for (size_t i = 0; i < argc; ++i)
    free(args[i]);
  free(args);
}

static bool alias_collect_binders(parser_t *p, const char *pattern,
                                  const char **out, size_t out_cap,
                                  size_t *count) {
  if (!pattern)
    return false;
  size_t n = 0;
  const char *s = pattern;
  while (*s) {
    if (!alias_ident_start(*s)) {
      s++;
      continue;
    }
    const char *start = s;
    while (alias_ident_char(*s))
      s++;
    size_t len = (size_t)(s - start);
    /*
     * Dotted names are constructors, not binders.
     */
    if (*s == '.')
      continue;
    token_t tok = {.kind = NY_T_IDENT, .lexeme = start, .len = len};
    if (parser_token_is_builtin_type(tok) ||
        parser_type_ref_is_type_universe(arena_strndup(p->arena, start, len)))
      continue;
    const char *next = alias_skip_space(s);
    if (*next == '<' || *next == '(')
      continue;
    if (parser_find_type_alias(p, arena_strndup(p->arena, start, len)))
      continue;
    char *name = arena_strndup(p->arena, start, len);
    bool duplicate = false;
    for (size_t i = 0; i < n; ++i)
      if (strcmp(out[i], name) == 0)
        duplicate = true;
    if (!duplicate && n < out_cap)
      out[n++] = name;
  }
  *count = n;
  return true;
}

static int alias_binder_index(parser_type_alias *a, const char *pattern) {
  if (!a || !pattern)
    return -1;
  for (size_t i = 0; i < a->param_count; ++i)
    if (a->params[i] && strcmp(a->params[i], pattern) == 0)
      return (int)i;
  return -1;
}

static bool alias_match_text(parser_type_alias *a, const char *pattern,
                             const char *arg, const char **bindings) {
  if (!a || !pattern || !arg)
    return false;
  arg = alias_skip_space(arg);
  pattern = alias_skip_space(pattern);
  int binder = alias_binder_index(a, pattern);
  if (binder >= 0) {
    if (bindings[binder]) {
      bool same = strcmp(bindings[binder], arg) == 0;
      return same;
    }
    /*
     * The argument text belongs to a temporary split that the caller
     * releases; keep an owned copy for substitution.
     */
    bindings[binder] = ny_strdup(arg);
    return bindings[binder] != NULL;
  }
  char *phead = NULL;
  char *ahead = NULL;
  char **pargs = NULL;
  char **aargs = NULL;
  size_t parc = 0;
  size_t aarc = 0;
  if (alias_split_apply(pattern, &phead, &pargs, &parc) &&
      alias_split_apply(arg, &ahead, &aargs, &aarc)) {
    bool ok = strcmp(phead, ahead) == 0 && parc == aarc;
    for (size_t i = 0; ok && i < parc; ++i)
      ok = alias_match_text(a, pargs[i], aargs[i], bindings);
    if (ok) {
      /*
       * Bindings were matched against pattern args, not the top pattern.
       */
      free(phead);
      free(ahead);
      alias_free_args(pargs, parc);
      alias_free_args(aargs, aarc);
      return true;
    }
    free(phead);
    free(ahead);
    alias_free_args(pargs, parc);
    alias_free_args(aargs, aarc);
  } else {
    free(phead);
    free(ahead);
    alias_free_args(pargs, parc);
    alias_free_args(aargs, aarc);
  }
  return strcmp(pattern, arg) == 0;
}

static bool alias_match_pattern(parser_type_alias *a, size_t pattern_index,
                                const char *arg, const char **bindings) {
  if (!a || pattern_index >= a->arity)
    return false;
  return alias_match_text(a, a->patterns[pattern_index], arg, bindings);
}

/*
 * Substitute binder bindings in a definition body.  A binding is only
 * inserted where a whole identifier matches, so `list<T>` cannot corrupt a
 * constructor such as `Type`.
 */
static char *alias_substitute_owned(parser_type_alias *a,
                                    const char **bindings) {
  if (!a || !a->body)
    return NULL;
  alias_buf_t out = {0};
  const char *s = a->body;
  while (*s) {
    if (!alias_ident_start(*s)) {
      alias_buf_put(&out, s, 1);
      s++;
      continue;
    }
    const char *start = s;
    while (alias_ident_char(*s))
      s++;
    size_t len = (size_t)(s - start);
    int found = -1;
    for (size_t i = 0; i < a->param_count; ++i) {
      if (a->params[i] && strlen(a->params[i]) == len &&
          memcmp(a->params[i], start, len) == 0) {
        found = (int)i;
        break;
      }
    }
    if (found >= 0 && bindings[found]) {
      alias_buf_puts(&out, bindings[found]);
    } else {
      alias_buf_put(&out, start, len);
    }
  }
  return alias_buf_take(&out);
}

static const char *alias_expand_text(parser_t *p, const char *text,
                                     unsigned depth);

static const char *alias_instantiate(parser_t *p, parser_type_alias *a,
                                     const char *const *args, size_t argc,
                                     token_t tok, unsigned depth) {
  if (!p || !a)
    return NULL;
  if (a->arity != argc) {
    parser_error(p, tok, "type-level definition has the wrong arity",
                 "a type-level function must be applied to one argument per "
                 "declared parameter");
    return NULL;
  }
  const char **bindings = NULL;
  if (a->param_count) {
    bindings = calloc(a->param_count, sizeof(*bindings));
    if (!bindings)
      return NULL;
  }
  bool ok = true;
  for (size_t i = 0; ok && i < a->arity; ++i)
    ok = alias_match_pattern(a, i, args[i], bindings);
  if (!ok) {
    parser_error(p, tok, "type-level definition does not match this type",
                 "check the structural type pattern in the 'type' "
                 "declaration");
    free(bindings);
    return NULL;
  }
  char *substituted = alias_substitute_owned(a, bindings);
  for (size_t i = 0; i < a->param_count; ++i)
    free((char *)bindings[i]);
  free(bindings);
  if (!substituted)
    return NULL;
  const char *expanded = alias_expand_text(p, substituted, depth + 1);
  free(substituted);
  return expanded;
}

static const char *alias_expand_text(parser_t *p, const char *text,
                                     unsigned depth) {
  if (!p || !text)
    return text;
  if (depth > 64) {
    parser_error(p, p->cur, "type-level normalization limit exceeded",
                 "type-level definitions must terminate in a finite number "
                 "of expansions");
    return NULL;
  }
  for (size_t i = 0; text[i];) {
    if (!alias_ident_start(text[i])) {
      i++;
      continue;
    }
    size_t start = i;
    while (alias_ident_char(text[i]))
      i++;
    while (text[i] == '.' && alias_ident_start(text[i + 1])) {
      i++;
      while (alias_ident_char(text[i]))
        i++;
    }
    size_t name_end = i;
    char *name = ny_strndup(text + start, name_end - start);
    if (!name)
      return NULL;
    parser_type_alias *a = parser_find_type_alias(p, name);
    if (!a) {
      free(name);
      continue;
    }
    if (a->expanding) {
      parser_error(p, a->tok,
                   "type-level definition is recursive and does not "
                   "terminate",
                   "type-level functions must decrease or expand to a "
                   "different shape; rewrite the definition without a "
                   "self-reference");
      free(name);
      return NULL;
    }
    const char *open = alias_skip_space(text + name_end);
    size_t open_at = (size_t)(open - text);
    const char *end_ptr = open;
    const char **args = NULL;
    size_t argc = 0;
    char **owned_args = NULL;
    bool applied = false;
    if (*open == '<' || *open == '(') {
      char *head = NULL;
      size_t close_at = 0;
      char close_ch = *open == '<' ? '>' : ')';
      int level = 0;
      for (size_t k = open_at; text[k]; ++k) {
        if (text[k] == *open)
          level++;
        else if (text[k] == close_ch) {
          level--;
          if (level == 0) {
            close_at = k;
            break;
          }
        }
      }
      if (close_at == 0) {
        free(name);
        return NULL;
      }
      char *inner = ny_strndup(text + open_at + 1, close_at - open_at - 1);
      if (!inner) {
        free(name);
        return NULL;
      }
      /*
       * Reuse the splitter through a fabricated application.
       */
      alias_buf_t scratch = {0};
      alias_buf_puts(&scratch, "x<");
      alias_buf_puts(&scratch, inner);
      alias_buf_puts(&scratch, ">");
      free(inner);
      char *wrapped = alias_buf_take(&scratch);
      if (!wrapped) {
        free(name);
        return NULL;
      }
      char **pargs = NULL;
      size_t parc = 0;
      if (!alias_split_apply(wrapped, &head, &pargs, &parc)) {
        free(wrapped);
        free(name);
        return NULL;
      }
      free(wrapped);
      free(head);
      owned_args = pargs;
      argc = parc;
      args = (const char **)pargs;
      end_ptr = text + close_at + 1;
      applied = true;
    }
    if (applied) {
      /*
       * Normalize arguments before expanding the body so a nested use of the
       * same definition (`Wrap<Wrap<int>>`) is not mistaken for recursion.
       */
      const char *expanded_args[16];
      bool args_ok = argc <= 16;
      for (size_t k = 0; args_ok && k < argc; ++k) {
        expanded_args[k] = alias_expand_text(p, args[k], depth + 1);
        if (!expanded_args[k])
          args_ok = false;
      }
      if (!args_ok) {
        a->expanding = false;
        alias_free_args(owned_args, argc);
        free(name);
        return NULL;
      }
      a->expanding = true;
      const char *expanded = alias_instantiate(
          p, a, argc <= 16 ? expanded_args : args, argc, a->tok, depth + 1);
      a->expanding = false;
      alias_free_args(owned_args, argc);
      free(name);
      if (!expanded)
        return NULL;
      alias_buf_t out = {0};
      alias_buf_put(&out, text, start);
      alias_buf_puts(&out, expanded);
      alias_buf_puts(&out, end_ptr);
      char *next = alias_buf_take(&out);
      if (!next)
        return NULL;
      const char *result = alias_expand_text(p, next, depth + 1);
      free(next);
      return result;
    }
    if (a->arity != 0) {
      parser_error(p, a->tok, "type-level definition requires type arguments",
                   "apply the definition to one argument per declared "
                   "parameter, e.g. 'Name<Arg>'");
      free(name);
      return NULL;
    }
    a->expanding = true;
    const char *expanded = alias_expand_text(p, a->body, depth + 1);
    a->expanding = false;
    free(name);
    if (!expanded)
      return NULL;
    alias_buf_t out = {0};
    alias_buf_put(&out, text, start);
    alias_buf_puts(&out, expanded);
    alias_buf_puts(&out, end_ptr);
    char *next = alias_buf_take(&out);
    if (!next)
      return NULL;
    const char *result = alias_expand_text(p, next, depth + 1);
    free(next);
    return result;
  }
  return arena_strndup(p->arena, text, strlen(text));
}

bool parser_register_type_alias(parser_t *p, const char *name,
                                const char **patterns, size_t arity,
                                const char *body, token_t tok, bool validate) {
  if (!p || !name || !*name || !body || !*body)
    return false;
  const char *module = NULL;
  const char *short_name = name;
  if (p->current_module) {
    size_t mlen = strlen(p->current_module);
    if (mlen && strncmp(name, p->current_module, mlen) == 0 &&
        name[mlen] == '.') {
      module = p->current_module;
      short_name = name + mlen + 1;
    }
  }
  const char *dot = strrchr(short_name, '.');
  if (dot) {
    module = arena_strndup(p->arena, short_name, (size_t)(dot - short_name));
    short_name = dot + 1;
  }
  if (parser_type_ref_is_type_universe(short_name)) {
    parser_error(p, tok, "cannot redefine the 'Type' universe",
                 "choose a different type-level definition name");
    return false;
  }
  token_t name_tok = {
      .kind = NY_T_IDENT, .lexeme = short_name, .len = strlen(short_name)};
  if (parser_token_is_builtin_type(name_tok)) {
    parser_error(p, tok, "cannot redefine a builtin type name",
                 "choose a different type-level definition name");
    return false;
  }
  if (parser_find_type_alias(p, short_name)) {
    parser_error(p, tok, "duplicate type-level definition",
                 "each type-level definition may be declared only once");
    return false;
  }
  parser_type_alias *a = arena_alloc(p->arena, sizeof(*a));
  if (!a)
    return false;
  memset(a, 0, sizeof(*a));
  a->name = parser_intern(p, short_name, strlen(short_name));
  a->module = module ? parser_intern(p, module, strlen(module)) : NULL;
  a->body = parser_intern(p, body, strlen(body));
  a->tok = tok;
  a->arity = arity;
  if (arity) {
    /*
     * A single structural pattern can bind more than one parameter
     * (`type Second<Pair<A, B>> = B`), so the binder table is larger than the
     * number of pattern slots.
     */
    size_t param_cap = arity * 4;
    if (param_cap < 4)
      param_cap = 4;
    if (param_cap > 32)
      param_cap = 32;
    a->patterns = arena_alloc(p->arena, arity * sizeof(*a->patterns));
    a->params = arena_alloc(p->arena, param_cap * sizeof(*a->params));
    if (!a->patterns || !a->params)
      return false;
    memset(a->patterns, 0, arity * sizeof(*a->patterns));
    memset(a->params, 0, param_cap * sizeof(*a->params));
    size_t param_count = 0;
    for (size_t i = 0; i < arity; ++i) {
      a->patterns[i] = parser_intern(p, patterns[i], strlen(patterns[i]));
      const char *extra[16];
      size_t extra_count = 0;
      alias_collect_binders(p, patterns[i], extra, 16, &extra_count);
      for (size_t k = 0; k < extra_count && param_count < param_cap; ++k) {
        bool seen = false;
        for (size_t m = 0; m < param_count; ++m)
          if (strcmp(a->params[m], extra[k]) == 0)
            seen = true;
        if (!seen)
          a->params[param_count++] = extra[k];
      }
    }
    a->param_count = param_count;
  }
  a->next = p->type_aliases;
  p->type_aliases = a;
  if (validate) {
    a->expanding = true;
    const char *expanded = alias_expand_text(p, a->body, 0);
    a->expanding = false;
    if (!expanded) {
      /*
       * Unlink the rejected definition so later uses report a parse error.
       */
      if (p->type_aliases == a) {
        p->type_aliases = a->next;
      } else {
        for (parser_type_alias *it = p->type_aliases; it; it = it->next) {
          if (it->next == a) {
            it->next = a->next;
            break;
          }
        }
      }
      return false;
    }
  }
  return true;
}

static const char *parse_type_ref(parser_t *p, const char *err_msg);

/*
 * Continues a value index after its first term: `n` `+ 1` `- k` ... and
 * returns the canonical spelling (`n+1`). `first` is the term already read.
 */
static const char *parse_index_tail(parser_t *p, const char *first) {
  if (p->cur.kind != NY_T_PLUS && p->cur.kind != NY_T_MINUS)
    return first;
  char raw[256];
  size_t n = first ? strlen(first) : 0;
  if (n >= sizeof(raw)) {
    parser_error(p, p->cur, "index expression is too long", NULL);
    return NULL;
  }
  if (n)
    memcpy(raw, first, n);
  while (p->cur.kind == NY_T_PLUS || p->cur.kind == NY_T_MINUS) {
    char op = p->cur.kind == NY_T_PLUS ? '+' : '-';
    parser_advance(p);
    if (p->cur.kind != NY_T_NUMBER && p->cur.kind != NY_T_IDENT) {
      parser_error(p, p->cur, "expected an index term after '+' or '-'",
                   "indices are linear: 'n + 1', 'k - 2', '3'");
      return NULL;
    }
    if (n >= sizeof(raw) - 1 || p->cur.len >= sizeof(raw) - n - 1) {
      parser_error(p, p->cur, "index expression is too long", NULL);
      return NULL;
    }
    raw[n++] = op;
    memcpy(raw + n, p->cur.lexeme, p->cur.len);
    n += p->cur.len;
    parser_advance(p);
  }
  raw[n] = '\0';
  char canon[256];
  ny_index_canon(raw, canon, sizeof(canon));
  return parser_intern(p, canon, strlen(canon));
}

static bool type_src_ident_start(char c) {
  return isalpha((unsigned char)c) || c == '_';
}
static bool type_src_ident_char(char c) {
  return isalnum((unsigned char)c) || c == '_' || c == '.';
}

/*
 * Appends `src` to `out`, replacing each name of a type-level definition by
 * its source body (parameters substituted by the written arguments).
 */
static bool type_src_expand(parser_t *p, const char *src, size_t len,
                            char *out, size_t cap, size_t *used,
                            unsigned depth) {
  if (depth > 16)
    return false;
  size_t i = 0;
  while (i < len) {
    if (!type_src_ident_start(src[i]) ||
        (i > 0 && type_src_ident_char(src[i - 1]))) {
      if (*used + 1 >= cap)
        return false;
      out[(*used)++] = src[i++];
      continue;
    }
    size_t start = i;
    while (i < len && type_src_ident_char(src[i]))
      i++;
    char name[256];
    size_t nlen = i - start < sizeof(name) - 1 ? i - start : sizeof(name) - 1;
    memcpy(name, src + start, nlen);
    name[nlen] = '\0';
    parser_type_alias *a = parser_find_type_alias(p, name);
    if (!a || !a->src_body) {
      if (*used + nlen >= cap)
        return false;
      memcpy(out + *used, src + start, nlen);
      *used += nlen;
      continue;
    }
    /*
     * Arguments `<...>` of an applied definition.
     */
    const char *args[16];
    size_t arg_len[16];
    size_t argc = 0;
    size_t j = i;
    while (j < len && src[j] == ' ')
      j++;
    if (j < len && src[j] == '<') {
      int level = 0;
      size_t arg_start = j + 1;
      for (; j < len; ++j) {
        char c = src[j];
        if (c == '<' || c == '(')
          level++;
        else if (c == '>' || c == ')') {
          level--;
          if (level == 0) {
            if (argc < 16) {
              args[argc] = src + arg_start;
              arg_len[argc++] = j - arg_start;
            }
            j++;
            break;
          }
        } else if (c == ',' && level == 1 && argc < 16) {
          args[argc] = src + arg_start;
          arg_len[argc++] = j - arg_start;
          arg_start = j + 1;
        }
      }
      i = j;
    }
    /*
     * Substitute parameters, then expand the body in turn.
     */
    char body[1024];
    size_t bused = 0;
    const char *b = a->src_body;
    size_t blen = strlen(b);
    for (size_t k = 0; k < blen;) {
      if (type_src_ident_start(b[k]) && (k == 0 || !type_src_ident_char(b[k - 1]))) {
        size_t s0 = k;
        while (k < blen && type_src_ident_char(b[k]))
          k++;
        bool replaced = false;
        for (size_t m = 0; m < a->param_count && m < argc; ++m) {
          if (a->params[m] && strlen(a->params[m]) == k - s0 &&
              strncmp(a->params[m], b + s0, k - s0) == 0) {
            if (bused + arg_len[m] >= sizeof(body))
              return false;
            memcpy(body + bused, args[m], arg_len[m]);
            bused += arg_len[m];
            replaced = true;
            break;
          }
        }
        if (!replaced) {
          if (bused + (k - s0) >= sizeof(body))
            return false;
          memcpy(body + bused, b + s0, k - s0);
          bused += k - s0;
        }
        continue;
      }
      if (bused + 1 >= sizeof(body))
        return false;
      body[bused++] = b[k++];
    }
    if (!type_src_expand(p, body, bused, out, cap, used, depth + 1))
      return false;
  }
  return true;
}

/*
 * Source text of a type between two source positions, whitespace collapsed
 * and type-level definitions expanded.
 * parser_intern copies into the arena; GCC cannot see that through the
 * `!p` early return it inlines, and flags `raw`/`out` as escaping.
 */
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wreturn-local-addr"
#endif
const char *parser_type_src_text(parser_t *p, const char *start,
                                 const char *end) {
  if (!p || !start || !end || end <= start || end - start > 2048)
    return NULL;
  char raw[2048];
  size_t r = 0;
  for (const char *q = start; q < end && r + 1 < sizeof(raw); ++q) {
    char c = *q;
    if (c == '\n' || c == '\t' || c == '\r')
      c = ' ';
    if (c == ' ' && (r == 0 || raw[r - 1] == ' '))
      continue;
    raw[r++] = c;
  }
  while (r > 0 && raw[r - 1] == ' ')
    r--;
  char out[4096];
  size_t used = 0;
  if (!type_src_expand(p, raw, r, out, sizeof(out), &used, 0))
    return parser_intern(p, raw, r);
  return parser_intern(p, out, used);
}
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic pop
#endif

/*
 * Function type spelling `fn(T1, T2) R` (R optional).  Returns the
 * structural text, e.g. `fn(int,Nat) Ord`; type references erase it to the
 * runtime `fnptr`, while enum declarations inspect the domain for strict
 * positivity.
 */
static const char *parse_fn_type_text_in(parser_t *p, bool nested) {
  if (!parser_match(p, NY_T_FN))
    return NULL;
  if (!parser_match(p, NY_T_LPAREN)) {
    parser_error(p, p->cur, "expected '(' in function type",
                 "write 'fn(int) int'");
    return NULL;
  }
  char buf[1024];
  size_t used = 0;
  used += (size_t)snprintf(buf + used, sizeof(buf) - used, "fn(");
  bool first = true;
  while (p->cur.kind != NY_T_RPAREN && p->cur.kind != NY_T_EOF) {
    const char *arg = p->cur.kind == NY_T_FN
                          ? parse_fn_type_text_in(p, true)
                          : parse_type_ref(p, "expected parameter type in "
                                              "function type");
    if (!arg)
      return NULL;
    if (used < sizeof(buf))
      used += (size_t)snprintf(buf + used, sizeof(buf) - used, "%s%s",
                               first ? "" : ",", arg);
    first = false;
    if (!parser_match(p, NY_T_COMMA))
      break;
  }
  if (!parser_match(p, NY_T_RPAREN)) {
    parser_error(p, p->cur, "expected ')' in function type", NULL);
    return NULL;
  }
  if (used < sizeof(buf))
    used += (size_t)snprintf(buf + used, sizeof(buf) - used, ")");
  if (p->cur.kind == NY_T_FN || p->cur.kind == NY_T_IDENT ||
      p->cur.kind == NY_T_QUESTION || p->cur.kind == NY_T_STAR) {
    /*
     * A trailing identifier may be the parameter/field name: only treat it
     * as the result type when another identifier follows it.
     */
    bool has_result = nested || p->cur.kind != NY_T_IDENT;
    if (!has_result) {
      token_t next = parser_peek(p);
      has_result = next.kind == NY_T_IDENT || next.kind == NY_T_LT ||
                   next.kind == NY_T_DOT;
    }
    if (has_result) {
      const char *ret = p->cur.kind == NY_T_FN
                            ? parse_fn_type_text_in(p, nested)
                            : parse_type_ref(p, "expected function result "
                                                "type");
      if (!ret)
        return NULL;
      if (used < sizeof(buf))
        used += (size_t)snprintf(buf + used, sizeof(buf) - used, " %s", ret);
    }
  }
  if (used >= sizeof(buf)) {
    parser_error(p, p->prev, "function type is too long", NULL);
    return NULL;
  }
  return parser_intern(p, buf, used);
}

static const char *parse_fn_type_text(parser_t *p) {
  return parse_fn_type_text_in(p, false);
}

const char *ny_parser_type_ref(parser_t *p, const char *err_msg) {
  return parse_type_ref(p, err_msg);
}

static const char *parse_type_ref(parser_t *p, const char *err_msg) {
  if (p->cur.kind == NY_T_FN)
    return parse_fn_type_text(p) ? "fnptr" : NULL;
  size_t nullable_depth = 0;
  while (parser_match(p, NY_T_QUESTION))
    nullable_depth++;
  size_t ptr_depth = 0;
  while (parser_match(p, NY_T_STAR))
    ptr_depth++;
  char *base =
      parse_dotted_ident_owned(p, err_msg ? err_msg : "expected type name",
                               "expected identifier after '.' in type");
  if (!base)
    return NULL;
  if (p->current_impl_owner && strcmp(base, "self") == 0) {
    size_t owner_len = strlen(p->current_impl_owner);
    char *owner = malloc(owner_len + 1);
    if (!owner) {
      free(base);
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    memcpy(owner, p->current_impl_owner, owner_len + 1);
    free(base);
    base = owner;
  }
  /*
   * Universe levels: `Type 2` canonicalizes to "Type 2" so the level is
   * carried in one place. A bare `Type` stays the base universe (level 0).
   *
   * Level constraint over literals: `Type max(3, 5)` folds to the least upper
   * bound, `Type 5`, so a constraint over closed levels needs no solver. A
   * malformed constraint is an error rather than a silent level 0.
   * `Type w A` where `w` was never declared as a level.
   */
  if (parser_type_ref_is_type_universe(base) && p->cur.kind == NY_T_IDENT &&
      parser_peek(p).kind == NY_T_IDENT) {
    bool known = false;
    for (size_t i = 0; i < p->level_scope_len; ++i)
      known |= strlen(p->level_scope[i]) == p->cur.len &&
               strncmp(p->level_scope[i], p->cur.lexeme, p->cur.len) == 0;
    if (!known) {
      parser_error(p, p->cur, "undeclared universe level",
                   "declare it with '{level u}' on the function");
      free(base);
      return NULL;
    }
  }
  /*
   * `Type u` for a level variable in scope; `Type max(u, 3)`.
   */
  if (parser_type_ref_is_type_universe(base) && p->cur.kind == NY_T_IDENT &&
      p->level_scope_len > 0) {
    for (size_t i = 0; i < p->level_scope_len; ++i) {
      if (strlen(p->level_scope[i]) == p->cur.len &&
          strncmp(p->level_scope[i], p->cur.lexeme, p->cur.len) == 0) {
        size_t total = strlen(base) + p->cur.len + 2;
        char *canon = arena_alloc(p->arena, total);
        if (!canon) {
          free(base);
          return NULL;
        }
        snprintf(canon, total, "%s %s", base, p->level_scope[i]);
        parser_advance(p);
        free(base);
        return canon;
      }
    }
  }
  if (parser_type_ref_is_type_universe(base) && p->cur.kind == NY_T_IDENT &&
      p->cur.len == 3 && strncmp(p->cur.lexeme, "max", 3) == 0 &&
      parser_peek(p).kind == NY_T_LPAREN && p->level_scope_len > 0) {
    parser_t probe = *p;
    parser_advance(&probe);
    parser_advance(&probe);
    bool symbolic = probe.cur.kind == NY_T_IDENT;
    parser_advance(&probe);
    if (probe.cur.kind == NY_T_COMMA) {
      parser_advance(&probe);
      symbolic = symbolic || probe.cur.kind == NY_T_IDENT;
    }
    if (symbolic) {
      parser_advance(p); /* max */
      parser_advance(p); /* ( */
      char parts[2][64] = {{0}, {0}};
      for (int i = 0; i < 2; ++i) {
        if (p->cur.kind != NY_T_IDENT && p->cur.kind != NY_T_NUMBER) {
          parser_error(p, p->cur, "expected a level in max(...)",
                       "write 'Type max(u, 3)'");
          free(base);
          return NULL;
        }
        bool known = p->cur.kind == NY_T_NUMBER;
        for (size_t k = 0; !known && k < p->level_scope_len; ++k)
          known = strlen(p->level_scope[k]) == p->cur.len &&
                  strncmp(p->level_scope[k], p->cur.lexeme, p->cur.len) == 0;
        if (!known) {
          parser_error(p, p->cur, "undeclared universe level",
                       "declare it with '{level u}' on the function");
          free(base);
          return NULL;
        }
        snprintf(parts[i], sizeof(parts[i]), "%.*s", (int)p->cur.len,
                 p->cur.lexeme);
        parser_advance(p);
        if (i == 0 && !parser_match(p, NY_T_COMMA)) {
          parser_error(p, p->cur, "expected ',' between max(...) levels", NULL);
          free(base);
          return NULL;
        }
      }
      if (!parser_match(p, NY_T_RPAREN)) {
        parser_error(p, p->cur, "expected ')' after max(...) levels", NULL);
        free(base);
        return NULL;
      }
      /*
       * max(u, u) is u; otherwise the constraint stays symbolic.
       */
      size_t total = strlen(base) + 140;
      char *canon = arena_alloc(p->arena, total);
      if (!canon) {
        free(base);
        return NULL;
      }
      if (strcmp(parts[0], parts[1]) == 0)
        snprintf(canon, total, "%s %s", base, parts[0]);
      else
        snprintf(canon, total, "%s max(%s,%s)", base, parts[0], parts[1]);
      free(base);
      return canon;
    }
  }
  if (parser_type_ref_is_type_universe(base) && p->cur.kind == NY_T_IDENT &&
      p->cur.len == 3 && strncmp(p->cur.lexeme, "max", 3) == 0 &&
      parser_peek(p).kind == NY_T_LPAREN) {
    parser_advance(p); /* max */
    parser_advance(p); /* ( */
    unsigned long levels[2] = {0, 0};
    bool ok = true;
    for (int i = 0; i < 2 && ok; ++i) {
      if (p->cur.kind != NY_T_NUMBER) {
        parser_error(p, p->cur, "expected an integer level in max(...)",
                     "write 'Type max(2, 3)'");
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
      if (!ok) {
        parser_error(p, p->cur, "level in max(...) must be an integer literal",
                     "levels are unsaturated decimal literals");
        break;
      }
      levels[i] = v > 1000ul ? 1000ul : v;
      parser_advance(p);
      if (i == 0 && !parser_match(p, NY_T_COMMA)) {
        parser_error(p, p->cur, "expected ',' between max(...) levels",
                     "write 'Type max(2, 3)'");
        ok = false;
      }
    }
    if (ok && !parser_match(p, NY_T_RPAREN)) {
      parser_error(p, p->cur, "expected ')' after max(...) levels",
                   "write 'Type max(2, 3)'");
      ok = false;
    }
    if (!ok) {
      free(base);
      return NULL;
    }
    unsigned long folded = levels[0] > levels[1] ? levels[0] : levels[1];
    size_t total = strlen(base) + 32;
    char *canon = arena_alloc(p->arena, total);
    if (!canon) {
      free(base);
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    snprintf(canon, total, "%s %lu", base, folded);
    free(base);
    return canon;
  }
  if (parser_type_ref_is_type_universe(base) && p->cur.kind == NY_T_NUMBER) {
    bool digits = p->cur.len > 0 && p->cur.lexeme;
    unsigned long level = 0;
    for (size_t i = 0; digits && i < p->cur.len; ++i) {
      char c = p->cur.lexeme[i];
      if (c < '0' || c > '9') {
        digits = false;
        break;
      }
      if (level <= 1000ul)
        level = level * 10ul + (unsigned long)(c - '0');
    }
    if (digits) {
      if (level > 1000ul)
        level = 1000ul;
      size_t total = strlen(base) + 32;
      char *canon = arena_alloc(p->arena, total);
      if (!canon) {
        free(base);
        parser_error(p, p->cur, "out of memory", NULL);
        return NULL;
      }
      snprintf(canon, total, "%s %lu", base, level);
      parser_advance(p);
      free(base);
      return canon;
    }
  }
  /*
   * Dependent pair (sigma) type: `exists(IndexType binder) ValueType`.  Keep
   * the binder in the canonical spelling so the type checker can substitute
   * the first component into the payload type at construction.
   */
  if (strcmp(base, "exists") == 0 && p->cur.kind == NY_T_LPAREN) {
    parser_advance(p);
    const char *index_type =
        parse_type_ref(p, "expected dependent pair index type");
    if (!index_type) {
      free(base);
      return NULL;
    }
    if (p->cur.kind != NY_T_IDENT) {
      parser_error(p, p->cur, "expected dependent pair binder name",
                   "write 'exists(Type n) ValueType'");
      free(base);
      return NULL;
    }
    char *binder = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
    parser_advance(p);
    parser_expect(p, NY_T_RPAREN, "')' after dependent pair binder", NULL);
    const char *value_type =
        parse_type_ref(p, "expected dependent pair value type");
    if (!value_type) {
      free(base);
      return NULL;
    }
    size_t total =
        strlen(index_type) + strlen(binder) + strlen(value_type) + 16;
    char *sigma = arena_alloc(p->arena, total);
    if (!sigma) {
      free(base);
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    snprintf(sigma, total, "exists(%s %s) %s", index_type, binder, value_type);
    free(base);
    return sigma;
  }
  /*
   * Type-level application with parentheses: `Element(list<int>)`.  Only a
   * known definition takes this form; other parenthesized type syntax is
   * handled elsewhere (dependent pairs).
   */
  if (parser_find_type_alias(p, base) && p->cur.kind == NY_T_LPAREN) {
    parser_advance(p);
    alias_buf_t applied = {0};
    alias_buf_puts(&applied, base);
    alias_buf_puts(&applied, "<");
    bool applied_first = true;
    while (p->cur.kind != NY_T_RPAREN && p->cur.kind != NY_T_EOF) {
      const char *arg = parse_type_ref(p, "expected type-level argument");
      if (!arg)
        break;
      if (!applied_first)
        alias_buf_puts(&applied, ", ");
      alias_buf_puts(&applied, arg);
      applied_first = false;
      if (!parser_match(p, NY_T_COMMA))
        break;
    }
    parser_expect(p, NY_T_RPAREN, "')' after type-level arguments", NULL);
    alias_buf_puts(&applied, ">");
    char *built = alias_buf_take(&applied);
    if (!built) {
      free(base);
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    free(base);
    base = built;
  }
  if (parser_match(p, NY_T_LT)) {
    if (strcmp(base, "proof") == 0) {
      const char *proof_type = parser_parse_proof_type_arg(p);
      free(base);
      if (!proof_type)
        return NULL;
      size_t total = nullable_depth + ptr_depth + strlen(proof_type);
      char *out = arena_alloc(p->arena, total + 1);
      size_t at = 0;
      for (size_t i = 0; i < nullable_depth; i++)
        out[at++] = '?';
      for (size_t i = 0; i < ptr_depth; i++)
        out[at++] = '*';
      memcpy(out + at, proof_type, strlen(proof_type) + 1);
      return out;
    }
    /*
     * Layout deftype params take comptime integer args (Buf<16>) or def-bound
     * names; the arg loop above passes integer literals through as-is and
     * def-bound names resolve through the type-name path.  The remaining
     * step is instantiating the deftype layout at the concrete bound in the
     * type pipeline (see deftype_param_names in func.c).
     */
    size_t cap = strlen(base) + 32;
    size_t len = strlen(base);
    char *generic = malloc(cap);
    if (!generic) {
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    memcpy(generic, base, len);
    generic[len++] = '<';
    free(base);
    bool first = true;
    while (p->cur.kind != NY_T_GT && p->cur.kind != NY_T_RSHIFT &&
           p->cur.kind != NY_T_EOF) {
      /*
       * Deftype layouts take comptime integer args (e.g. Buf<16>); an
       * integer literal is not a type name, so pass it through as-is.
       */
      const char *arg;
      if (p->cur.kind == NY_T_NUMBER) {
        arg = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
        parser_advance(p);
      } else {
        arg = parse_type_ref(p, "expected generic type argument");
      }
      /*
       * A value index may be linear arithmetic: `Vec<A, n + 1>`.
       */
      if (arg)
        arg = parse_index_tail(p, arg);
      if (!arg)
        break;
      size_t arg_len = strlen(arg);
      size_t need = len + (first ? 0 : 2) + arg_len + 2;
      if (need > cap) {
        while (cap < need)
          cap *= 2;
        char *nb = realloc(generic, cap);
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
    if (len + 2 > cap) {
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
    base = generic;
  }
  size_t len = strlen(base);
  size_t total = nullable_depth + ptr_depth + len;
  char *out = arena_alloc(p->arena, total + 1);
  size_t at = 0;
  for (size_t i = 0; i < nullable_depth; i++)
    out[at++] = '?';
  for (size_t i = 0; i < ptr_depth; i++)
    out[at++] = '*';
  memcpy(out + at, base, len);
  out[total] = '\0';
  free(base);
  return alias_expand_text(p, out, 0);
}

/*
 * `type Name = Body` and `type Name<Pattern...> = Body` declare a type-level
 * alias/function.  Definitions are compile-time only: expansion happens while
 * parsing type references, so no declaration reaches IR lowering.
 */
static stmt_t *parse_type_level_stmt(parser_t *p) {
  token_t type_tok = p->cur;
  parser_advance(p);
  if (p->block_depth != 0) {
    parser_error(p, type_tok, "type-level definitions must be at module scope",
                 "move the 'type' declaration outside the function body");
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  if (p->cur.kind != NY_T_IDENT) {
    parser_error(p, p->cur, "expected name after 'type'",
                 "write 'type Name = ConcreteType' or 'type Name<T> = T'");
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  token_t name_tok = p->cur;
  const char *name = arena_strndup(p->arena, name_tok.lexeme, name_tok.len);
  parser_advance(p);

  const char *patterns[16];
  size_t arity = 0;
  token_kind close_kind = NY_T_EOF;
  if (p->cur.kind == NY_T_LT || p->cur.kind == NY_T_LPAREN) {
    close_kind = p->cur.kind == NY_T_LT ? NY_T_GT : NY_T_RPAREN;
    parser_advance(p);
    while (p->cur.kind != close_kind && p->cur.kind != NY_T_RSHIFT &&
           p->cur.kind != NY_T_EOF) {
      const char *pattern =
          parse_type_ref(p, "expected type-level parameter pattern");
      if (!pattern) {
        parser_sync_stmt_boundary(p);
        return NULL;
      }
      if (arity >= sizeof(patterns) / sizeof(patterns[0])) {
        parser_error(p, p->cur, "too many type-level parameters (maximum 16)",
                     NULL);
        parser_sync_stmt_boundary(p);
        return NULL;
      }
      patterns[arity++] = pattern;
      if (!parser_match(p, NY_T_COMMA))
        break;
    }
    if (p->cur.kind == NY_T_RSHIFT) {
      token_t tok = p->cur;
      p->cur.kind = NY_T_GT;
      p->cur.lexeme = tok.lexeme + 1;
      p->cur.len = 1;
      p->cur.col = tok.col + 1;
    }
    if (p->cur.kind == close_kind) {
      parser_advance(p);
    } else {
      parser_error(p, p->cur,
                   close_kind == NY_T_GT ? "'>' after type-level parameters"
                                         : "')' after type-level parameters",
                   NULL);
      parser_sync_stmt_boundary(p);
      return NULL;
    }
  }
  if (!parser_match(p, NY_T_ASSIGN)) {
    parser_error(p, p->cur, "expected '=' in type-level definition",
                 "write 'type Name = ConcreteType'");
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  const char *body_start = p->cur.lexeme;
  /*
   * A function type here always has its result: nothing follows the body
   * that could be a binder name (`type F = fn(int) int`).
   */
  const char *body =
      p->cur.kind == NY_T_FN
          ? (parse_fn_type_text_in(p, true) ? "fnptr" : NULL)
          : parse_type_ref(p, "expected type-level definition body");
  if (!body) {
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  const char *body_src =
      parser_type_src_text(p, body_start, p->prev.lexeme + p->prev.len);
  parser_match(p, NY_T_SEMI);
  if (parser_register_type_alias(p, name, patterns, arity, body, name_tok,
                                 true)) {
    parser_type_alias *a = parser_find_type_alias(p, name);
    if (a)
      a->src_body = body_src;
  }
  return NULL;
}

static stmt_t *parse_resource_block_stmt(parser_t *p) {
  token_t tok = p->cur;
  parser_advance(p);

  const char *var_type =
      parse_type_ref(p, "expected resource type after 'with'");
  if (!var_type) {
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  if (parser_match(p, NY_T_COLON)) {
    parser_error(p, p->prev, "legacy ':' in resource block",
                 "write 'with Type name = value { ... }'");
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  if (p->cur.kind != NY_T_IDENT) {
    parser_error(p, p->cur,
                 "expected resource binding name after resource type",
                 "write 'with Type name = value { ... }'");
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  if (parser_token_is_builtin_type(p->cur)) {
    parser_error(p, p->cur, "resource bindings are type-first",
                 "write 'with ptr buf = ...', not 'with buf ptr = ...'");
    parser_sync_stmt_boundary(p);
    return NULL;
  }

  token_t name_tok = p->cur;
  const char *name = arena_strndup(p->arena, name_tok.lexeme, name_tok.len);
  parser_advance(p);

  if (!parser_match(p, NY_T_ASSIGN)) {
    parser_error(p, p->cur, "'=' after resource binding",
                 "resource blocks bind one value before the cleanup body");
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  expr_t *init = p_parse_expr(p, 0);
  if (!init) {
    parser_sync_stmt_boundary(p);
    return NULL;
  }
  if (p->cur.kind != NY_T_LBRACE) {
    parser_error(p, p->cur, "expected resource block body",
                 "write 'with Type name = value { ... }'");
    parser_sync_stmt_boundary(p);
    return NULL;
  }

  stmt_t *var = stmt_new(p->arena, NY_S_VAR, tok);
  var->as.var.is_decl = true;
  var->as.var.is_mut = false;
  var->as.var.is_del = false;
  var->as.var.is_destructure = false;
  vec_push_arena(p->arena, &var->as.var.names, name);
  vec_push_arena(p->arena, &var->as.var.types, var_type);
  vec_push_arena(p->arena, &var->as.var.exprs, init);

  stmt_t *defer = stmt_new(p->arena, NY_S_DEFER, tok);
  stmt_t *defer_body = stmt_new(p->arena, NY_S_BLOCK, tok);
  vec_push_arena(p->arena, &defer_body->as.block.body,
                 make_resource_cleanup(p, tok, var_type, name));
  defer->as.de.body = defer_body;

  stmt_t *body = p_parse_block(p);

  stmt_t *outer = stmt_new(p->arena, NY_S_BLOCK, tok);
  vec_push_arena(p->arena, &outer->as.block.body, var);
  vec_push_arena(p->arena, &outer->as.block.body, defer);
  vec_push_arena(p->arena, &outer->as.block.body, body);
  return outer;
}

static bool parse_param_type_first(parser_t *p, param_t *pr) {
  return parser_parse_param_type_first(p, pr, parse_type_ref);
}

static bool parse_operator_token(token_kind kind) {
  switch (kind) {
  case NY_T_PLUS:
  case NY_T_MINUS:
  case NY_T_STAR:
  case NY_T_SLASH:
  case NY_T_PERCENT:
  case NY_T_EQ:
  case NY_T_NEQ:
  case NY_T_LT:
  case NY_T_LE:
  case NY_T_GT:
  case NY_T_GE:
  case NY_T_BITAND:
  case NY_T_BITOR:
  case NY_T_POW:
  case NY_T_BITXOR:
  case NY_T_LSHIFT:
  case NY_T_RSHIFT:
    return true;
  default:
    return false;
  }
}

static const char *parse_operator_target_for_owner(parser_t *p,
                                                   const char *owner) {
  char *owned = parse_dotted_ident_owned(
      p, "expected operator target function",
      "expected identifier after '.' in operator target");
  if (!owned)
    return NULL;
  char *final_name = owned;
  if (owner && *owner && !strchr(owned, '.')) {
    const char *owner_prefix = owner;
    char *scoped_owner = NULL;
    if (p->current_module && *p->current_module && !strchr(owner, '.')) {
      size_t mlen = strlen(p->current_module);
      size_t olen = strlen(owner);
      scoped_owner = malloc(mlen + 1 + olen + 1);
      if (!scoped_owner) {
        free(owned);
        parser_error(p, p->cur, "out of memory", NULL);
        return NULL;
      }
      memcpy(scoped_owner, p->current_module, mlen);
      scoped_owner[mlen] = '.';
      memcpy(scoped_owner + mlen + 1, owner, olen + 1);
      owner_prefix = scoped_owner;
    }
    size_t olen = strlen(owner_prefix);
    size_t nlen = strlen(owned);
    final_name = malloc(olen + 1 + nlen + 1);
    if (!final_name) {
      free(owned);
      if (scoped_owner)
        free(scoped_owner);
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    memcpy(final_name, owner_prefix, olen);
    final_name[olen] = '.';
    memcpy(final_name + olen + 1, owned, nlen + 1);
    if (scoped_owner)
      free(scoped_owner);
  } else if (p->current_module && !strchr(owned, '.')) {
    size_t mlen = strlen(p->current_module);
    size_t nlen = strlen(owned);
    final_name = malloc(mlen + 1 + nlen + 1);
    if (!final_name) {
      free(owned);
      parser_error(p, p->cur, "out of memory", NULL);
      return NULL;
    }
    memcpy(final_name, p->current_module, mlen);
    final_name[mlen] = '.';
    memcpy(final_name + mlen + 1, owned, nlen + 1);
  }
  const char *out = parser_intern(p, final_name, strlen(final_name));
  if (final_name != owned)
    free(final_name);
  free(owned);
  return out;
}

static stmt_t *parse_operator_stmt_with_left(parser_t *p,
                                             const char *left_override,
                                             const char *target_owner) {
  token_t tok = p->cur;
  parser_advance(p);

  const char *left_type = left_override;
  if (!left_type) {
    left_type =
        parse_type_ref(p, "expected left operand type after 'operator'");
    if (!left_type)
      return NULL;
  }
  if (!parse_operator_token(p->cur.kind)) {
    if (left_override) {
      parser_error(p, p->cur, "impl operator omits the left operand type",
                   "write 'operator + Right: Return = target' inside impl");
    } else {
      parser_error(p, p->cur,
                   "expected binary operator in operator declaration",
                   "example: operator vec3 + vec3: vec3 = v_add");
    }
    return NULL;
  }
  const char *op = arena_strndup(p->arena, parser_token_name(p->cur.kind),
                                 strlen(parser_token_name(p->cur.kind)));
  parser_advance(p);
  const char *right_type =
      parse_type_ref(p, "expected right operand type in operator declaration");
  if (!right_type)
    return NULL;
  if (!parser_match(p, NY_T_COLON)) {
    parser_error(p, p->cur, "expected ':' before operator return type",
                 "example: operator vec3 * vec3: f64 = dot3");
    return NULL;
  }
  const char *return_type = parse_type_ref(p, "expected operator return type");
  if (!return_type)
    return NULL;
  if (!parser_match(p, NY_T_ASSIGN)) {
    parser_error(p, p->cur, "expected '=' before operator target function",
                 "example: operator vec3 / f64: vec3 = divs");
    return NULL;
  }
  const char *target = parse_operator_target_for_owner(p, target_owner);
  if (!target)
    return NULL;
  parser_match(p, NY_T_SEMI);

  stmt_t *s = stmt_new(p->arena, NY_S_OPERATOR, tok);
  s->as.oper.op = op;
  s->as.oper.left_type = left_type;
  s->as.oper.right_type = right_type;
  s->as.oper.return_type = return_type;
  s->as.oper.target = target;
  return s;
}

static stmt_t *parse_operator_stmt(parser_t *p) {
  return parse_operator_stmt_with_left(p, NULL, NULL);
}

static bool is_pow2_u64(unsigned long long v) {
  return v && ((v & (v - 1)) == 0);
}

static size_t parse_align_attr(parser_t *p, const char *kind) {
  token_t kw = p->cur;
  parser_advance(p);
  if (!parser_match(p, NY_T_LPAREN)) {
    parser_error(p, kw, "expected '(' after attribute", NULL);
    return 0;
  }
  if (p->cur.kind != NY_T_NUMBER) {
    parser_error(p, p->cur, "expected numeric value for attribute", NULL);
    return 0;
  }
  const char *num = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
  unsigned long long val = strtoull(num, NULL, 0);
  if (val == 0) {
    parser_error(p, p->cur, "attribute value must be > 0", NULL);
    val = 1;
  } else if (!is_pow2_u64(val)) {
    parser_error(p, p->cur, "attribute value must be a power of two", NULL);
  }
  parser_advance(p);
  parser_expect(p, NY_T_RPAREN, "')' after attribute", NULL);
  (void)kind;
  return (size_t)val;
}

/*
 * `offset(N)`: a byte offset, any non-negative integer (not a power of two).
 */
static size_t parse_offset_attr(parser_t *p) {
  token_t kw = p->cur;
  parser_advance(p);
  if (!parser_match(p, NY_T_LPAREN)) {
    parser_error(p, kw, "expected '(' after offset", NULL);
    return 0;
  }
  if (p->cur.kind != NY_T_NUMBER) {
    parser_error(p, p->cur, "expected a byte offset", "write '@offset(16)'");
    return 0;
  }
  const char *num = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
  char *end = NULL;
  errno = 0;
  unsigned long long val = strtoull(num, &end, 0);
  if (errno == ERANGE || !end || *end || val > SIZE_MAX)
    parser_error(p, p->cur, "byte offset is out of range", NULL);
  parser_advance(p);
  parser_expect(p, NY_T_RPAREN, "')' after offset", NULL);
  return (size_t)val;
}

static bool tok_is_field_layout_attr(parser_t *p) {
  if (p->cur.kind != NY_T_AT)
    return false;
  token_t next = parser_peek(p);
  return next.kind == NY_T_IDENT &&
         ((next.len == 5 && strncmp(next.lexeme, "align", 5) == 0) ||
          (next.len == 6 && strncmp(next.lexeme, "offset", 6) == 0));
}

static const char *parse_func_return_type(parser_t *p) {
  /*
   * `fn f(...) _ { ... }`: a hole for the result type, which inference
   * fills exactly as for an unannotated result.
   */
  if (p->cur.kind == NY_T_IDENT && p->cur.len == 1 && p->cur.lexeme[0] == '_' &&
      parser_peek(p).kind == NY_T_LBRACE) {
    parser_advance(p);
    return NULL;
  }
  if (!parser_token_can_start_type_ref(p->cur))
    return NULL;
  parser_t probe = *p;
  probe.quiet = true;
  const char *type = parse_type_ref(&probe, NULL);
  if (!type)
    return NULL;
  token_kind k = probe.cur.kind;
  if (parser_kind_after_return_type(k))
    return parse_type_ref(p, "expected return type");
  if (k == NY_T_IDENT &&
      ((probe.cur.len == 8 && strncmp(probe.cur.lexeme, "requires", 8) == 0) ||
       (probe.cur.len == 9 && strncmp(probe.cur.lexeme, "decreases", 9) == 0)))
    return parse_type_ref(p, "expected return type");
  return NULL;
}

static bool type_ref_contains_ident(const char *type, size_t type_len,
                                    const char *name) {
  if (!type || !name || !*name)
    return false;
  size_t name_len = strlen(name);
  for (size_t i = 0; i < type_len;) {
    unsigned char c = (unsigned char)type[i];
    bool ident_start =
        (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
    if (!ident_start) {
      ++i;
      continue;
    }
    size_t start = i++;
    while (i < type_len) {
      c = (unsigned char)type[i];
      if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '_'))
        break;
      ++i;
    }
    if (i - start == name_len && memcmp(type + start, name, name_len) == 0)
      return true;
  }
  return false;
}

static const char *func_dependent_return_param(const char *return_type,
                                               const ny_param_list *params) {
  if (!return_type || !params)
    return NULL;
  size_t type_len = strlen(return_type);
  for (size_t i = 0; i < params->len; ++i) {
    const char *name = params->data[i].name;
    if (type_ref_contains_ident(return_type, type_len, name))
      return name;
  }
  return NULL;
}

static bool fn_type_names_param(const stmt_func_t *fn, const char *type_name) {
  if (!fn || !type_name)
    return false;
  while (*type_name == '?' || *type_name == '*')
    ++type_name;
  for (size_t i = 0; i < fn->type_params.len; ++i) {
    const char *param = fn->type_params.data[i];
    if (param && strcmp(type_name, param) == 0)
      return true;
  }
  return false;
}

/*
 * A declared type parameter has no runtime representation yet. Erase the
 * annotations that name it so the declaration takes exactly the dynamic path a
 * function with unannotated parameters already takes; a call then passes a
 * tagged value and the body operates on it dynamically. This gives working
 * instantiation for int and str while static per-instance checking remains
 * unimplemented.
 */
static bool type_ref_is_universe(const char *t) {
  if (!t || strncmp(t, "Type", 4) != 0)
    return false;
  if (t[4] == '\0')
    return true;
  if (t[4] != ' ' || !t[5])
    return false;
  /*
   * `Type 3`, `Type u`, `Type max(u,3)`.
   */
  for (const char *d = t + 5; *d; ++d)
    if (!(isalnum((unsigned char)*d) || *d == '_' || *d == '(' || *d == ')' ||
          *d == ','))
      return false;
  return true;
}

static void fn_erase_type_param_annotations(parser_t *p, stmt_t *s) {
  if (!s || s->kind != NY_S_FUNC)
    return;
  /*
   * An implicit value binder must be fixed by some parameter's type, or no
   * call could ever solve it.
   */
  if (s->as.fn.erased_param_types.len == 0)
    for (size_t i = 0; i < s->as.fn.params.len; ++i) {
      const param_t *binder = &s->as.fn.params.data[i];
      if (!binder->implicit || !binder->name)
        continue;
      bool used = false;
      for (size_t j = 0; j < s->as.fn.params.len && !used; ++j) {
        const param_t *other = &s->as.fn.params.data[j];
        used = !other->implicit && other->type &&
               type_ref_contains_ident(other->type, strlen(other->type),
                                       binder->name);
      }
      if (!used)
        parser_error(p, binder->tok,
                     "implicit binder is not determined by any parameter type",
                     "mention it in a parameter's type, e.g. 'Fin<n> i'");
    }
  /*
   * An explicit type binder (`fn id(Type A, A x) A`) is a parameter whose
   * type is a universe: it stays a runtime argument (the erased type value)
   * and also declares `A` for the parameters after it, as `<A>` does.
   */
  if (s->as.fn.erased_param_types.len == 0)
    for (size_t i = 0; i < s->as.fn.params.len; ++i) {
      const param_t *param = &s->as.fn.params.data[i];
      if (!param->name || !type_ref_is_universe(param->type))
        continue;
      bool seen = false;
      for (size_t k = 0; k < s->as.fn.type_params.len; ++k)
        if (strcmp(s->as.fn.type_params.data[k], param->name) == 0)
          seen = true;
      if (!seen)
        vec_push_arena(p->arena, &s->as.fn.type_params, param->name);
    }
  if (s->as.fn.type_params.len == 0)
    return;
  if (s->as.fn.erased_param_types.len == 0) {
    for (size_t i = 0; i < s->as.fn.params.len; ++i)
      vec_push_arena(p->arena, &s->as.fn.erased_param_types,
                     s->as.fn.params.data[i].type);
    s->as.fn.erased_return_type = s->as.fn.return_type;
  }
  for (size_t i = 0; i < s->as.fn.params.len; ++i) {
    if (fn_type_names_param(&s->as.fn, s->as.fn.params.data[i].type))
      s->as.fn.params.data[i].type = NULL;
    /*
     * An explicit binder's argument is the erased type value, a `str`; the
     * universe annotation stays in erased_param_types for checking.
     */
    else if (type_ref_is_universe(s->as.fn.params.data[i].type))
      s->as.fn.params.data[i].type = "str";
  }
  if (fn_type_names_param(&s->as.fn, s->as.fn.return_type))
    s->as.fn.return_type = NULL;
  else if (type_ref_is_universe(s->as.fn.return_type))
    s->as.fn.return_type = "str"; /* a type value result is its name */
  s->as.fn.dependent_return_param = NULL;
}

static stmt_t *parse_func_impl(parser_t *p, ny_attribute_list attrs);

/*
 * Level variables are scoped to the function that declares them.
 */
static stmt_t *parse_func(parser_t *p, ny_attribute_list attrs) {
  size_t saved = p->level_scope_len;
  p->level_scope_len = 0;
  stmt_t *s = parse_func_impl(p, attrs);
  p->level_scope_len = saved;
  return s;
}

static stmt_t *parse_func_impl(parser_t *p, ny_attribute_list attrs) {
  token_t tok = p->cur;
  parser_expect(p, NY_T_FN, "'fn'", NULL);
  bool is_lemma = tok_is_ident_text(p->cur, "lemma");
  if (is_lemma)
    parser_advance(p);
  char *name = parse_qualified_name(p);
  if (!name)
    return NULL;
  stmt_t *fn_stmt = stmt_new(p->arena, is_lemma ? NY_S_LEMMA : NY_S_FUNC, tok);
  /*
   * Explicit type parameters: `fn id<A>(A x) A`. The list is recorded on the
   * declaration so later stages can bind the names; nothing consumes it yet, so
   * `A` in a parameter type still resolves as an ordinary type name.
   */
  if (parser_match(p, NY_T_LT)) {
    if (is_lemma) {
      parser_error(p, p->prev, "lemma declarations cannot take type parameters",
                   NULL);
      return NULL;
    }
    while (p->cur.kind != NY_T_GT && p->cur.kind != NY_T_EOF) {
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "expected function type parameter name",
                     "write 'fn id<A>(A x) A'");
        return NULL;
      }
      const char *param_name = parser_intern(p, p->cur.lexeme, p->cur.len);
      vec_push_arena(p->arena, &fn_stmt->as.fn.type_params, param_name);
      parser_advance(p);
      if (!parser_match(p, NY_T_COMMA))
        break;
    }
    if (!parser_match(p, NY_T_GT)) {
      parser_error(p, p->cur, "expected '>' after function type parameters",
                   "write 'fn id<A>(A x) A'");
      return NULL;
    }
    if (fn_stmt->as.fn.type_params.len == 0) {
      parser_error(p, p->prev, "empty function type parameter list",
                   "remove the '<>' or name at least one parameter");
      return NULL;
    }
  }
  /*
   * Implicit binders: `fn id{Type A}(A x) A` is the elaboration-time
   * spelling of `fn id<A>(A x) A` — the binder is inferred at each call and
   * never passed.  Only type binders (`Type A`, or a bare `A`) are accepted;
   * an implicit value binder (`{int n}`) has no elaboration yet.
   */
  ny_param_list implicit_values = {0};
  size_t value_binders = 0;
  if (p->cur.kind == NY_T_LBRACE &&
      (parser_peek(p).kind == NY_T_IDENT ||
       parser_peek(p).kind == NY_T_RBRACE)) {
    if (is_lemma) {
      parser_error(p, p->cur, "lemma declarations cannot take implicit binders",
                   NULL);
      return NULL;
    }
    parser_advance(p);
    size_t before = fn_stmt->as.fn.type_params.len;
    while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF) {
      if (tok_is_ident_text(p->cur, "Type"))
        parser_advance(p);
      else if (p->cur.kind == NY_T_IDENT &&
               (parser_peek(p).kind == NY_T_IDENT)) {
        /*
         * `{int n}`: an implicit value binder, solved at each call from
         * the argument types (`Fin<5>` gives n = 5).
         */
        param_t binder = {0};
        binder.type = parser_intern(p, p->cur.lexeme, p->cur.len);
        parser_advance(p);
        if (strcmp(binder.type, "level") == 0) {
          /*
           * `{level u}`: a universe level variable, a static index only.
           */
          const char *level = parser_intern(p, p->cur.lexeme, p->cur.len);
          vec_push_arena(p->arena, &fn_stmt->as.fn.level_params, level);
          if (p->level_scope_len < 8)
            p->level_scope[p->level_scope_len++] = level;
          parser_advance(p);
          ++value_binders;
          if (!parser_match(p, NY_T_COMMA))
            break;
          continue;
        }
        binder.tok = p->cur;
        binder.name = parser_intern(p, p->cur.lexeme, p->cur.len);
        binder.implicit = true;
        binder.syntax_ctx = p->current_syntax_ctx;
        vec_push_arena(p->arena, &implicit_values, binder);
        parser_advance(p);
        ++value_binders;
        if (!parser_match(p, NY_T_COMMA))
          break;
        continue;
      }
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "expected implicit binder name",
                     "write 'fn id{Type A}(A x) A'");
        return NULL;
      }
      const char *param_name = parser_intern(p, p->cur.lexeme, p->cur.len);
      for (size_t i = 0; i < fn_stmt->as.fn.type_params.len; ++i)
        if (strcmp(fn_stmt->as.fn.type_params.data[i], param_name) == 0) {
          parser_error(p, p->cur, "duplicate function type parameter", NULL);
          return NULL;
        }
      vec_push_arena(p->arena, &fn_stmt->as.fn.type_params, param_name);
      parser_advance(p);
      if (!parser_match(p, NY_T_COMMA))
        break;
    }
    if (!parser_match(p, NY_T_RBRACE)) {
      parser_error(p, p->cur, "expected '}' after implicit binders",
                   "write 'fn id{Type A}(A x) A'");
      return NULL;
    }
    if (fn_stmt->as.fn.type_params.len == before && value_binders == 0) {
      parser_error(p, p->prev, "empty implicit binder list",
                   "remove the '{}' or name at least one binder");
      return NULL;
    }
  }
  parser_expect(p, NY_T_LPAREN, NULL, "'(' ");
  ny_param_list params = {0};
  for (size_t i = 0; i < implicit_values.len; ++i)
    vec_push_arena(p->arena, &params, implicit_values.data[i]);
  while (p->cur.kind != NY_T_RPAREN) {
    if (p->cur.kind == NY_T_COMPTIME) {
      token_t splice_tok = p->cur;
      parser_advance(p);
      if (is_lemma) {
        parser_error(p, splice_tok,
                     "lemma parameters cannot use field sequence splices",
                     NULL);
        return NULL;
      }
      if (!tok_is_ident_text(p->cur, "fields")) {
        parser_error(p, p->cur,
                     "expected 'fields' after 'comptime' in parameter list",
                     "write `comptime fields(Layout)`");
        return NULL;
      }
      parser_advance(p);
      parser_expect(p, NY_T_LPAREN, "'(' after comptime fields", NULL);
      char *layout_owned = parse_dotted_ident_owned(
          p, "expected layout name in parameter field splice",
          "expected identifier after '.' in layout name");
      if (!layout_owned)
        return NULL;
      const char *layout_name =
          parser_intern(p, layout_owned, strlen(layout_owned));
      free(layout_owned);
      bool fields_required = false;
      if (parser_match(p, NY_T_COMMA)) {
        if (!tok_is_ident_text(p->cur, "required")) {
          parser_error(p, p->cur,
                       "expected 'required' in field parameter splice",
                       "write `comptime fields(Layout, required)` to require "
                       "every value");
          return NULL;
        }
        fields_required = true;
        parser_advance(p);
      }
      parser_expect(p, NY_T_RPAREN, "')' after parameter field splice", NULL);
      parser_ct_layout_meta *layout = parser_find_layout_meta(p, layout_name);
      if (layout) {
        for (size_t i = 0; i < layout->fields.len; ++i) {
          const layout_field_t *field = &layout->fields.data[i];
          param_t field_param = {
              .name = field->name,
              .type = field->type_name,
              .def = fields_required ? NULL : field->default_value,
              .tok = field->tok,
              .expansion_origin = field->expansion_origin,
              .syntax_ctx = 0,
          };
          vec_push_arena(p->arena, &params, field_param);
        }
      } else if (p->lex.template_depth > 0) {
        param_t splice = {.tok = splice_tok,
                          .syntax_ctx = p->current_syntax_ctx,
                          .comptime_fields_layout = layout_name,
                          .comptime_fields_required = fields_required};
        vec_push_arena(p->arena, &params, splice);
      } else {
        parser_error(p, splice_tok, "unknown layout in parameter field splice",
                     "declare the layout before comptime fields(...)");
        return NULL;
      }
      if (!parser_match(p, NY_T_COMMA))
        break;
      if (p->cur.kind == NY_T_RPAREN)
        break;
      continue;
    }
    if (parser_match(p, NY_T_ELLIPSIS)) {
      if (is_lemma) {
        parser_error(p, p->prev, "lemma parameters cannot be variadic", NULL);
        return NULL;
      }
      fn_stmt->as.fn.is_variadic = true;
    }
    param_t pr = {0};
    if (!parse_param_type_first(p, &pr)) {
      stmt_free_members(fn_stmt);
      return NULL;
    }
    if (parser_match(p, NY_T_ASSIGN))
      pr.def = p_parse_expr(p, 0);
    vec_push_arena(p->arena, &params, pr);
    if (fn_stmt->as.fn.is_variadic) {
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
  if (is_lemma) {
    if (!parser_match(p, NY_T_LBRACE)) {
      parser_error(p, p->cur, "expected lemma proposition body",
                   "write 'fn lemma name(params) { proposition }'");
      return NULL;
    }
    expr_t *left = p_parse_expr(p, 0);
    expr_t *proposition = left;
    if (parser_match(p, NY_T_ARROW)) {
      expr_t *right = p_parse_expr(p, 0);
      if (!right) {
        parser_error(p, p->cur, "expected proposition after lemma implication",
                     NULL);
        return NULL;
      }
      expr_t *neg = expr_new(p->arena, NY_E_UNARY, tok);
      neg->as.unary.op = "!";
      neg->as.unary.right = left;
      proposition = expr_new(p->arena, NY_E_LOGICAL, tok);
      proposition->as.logical.op = "||";
      proposition->as.logical.left = neg;
      proposition->as.logical.right = right;
    }
    parser_match(p, NY_T_SEMI);
    parser_expect(p, NY_T_RBRACE, "'}' after lemma proposition", NULL);
    if (!proposition)
      return NULL;
    fn_stmt->as.lemma.name = name;
    fn_stmt->as.lemma.params = params;
    fn_stmt->as.lemma.proposition = proposition;
    fn_stmt->as.lemma.src_start = tok.lexeme;
    fn_stmt->as.lemma.src_end = p->prev.lexeme + p->prev.len;
    return fn_stmt;
  }
  if (parser_match(p, NY_T_ARROW)) {
    parser_error(p, p->prev, "function return types do not use '->'",
                 "write 'fn name(params) RetType { ... }'");
    if (p->cur.kind != NY_T_LBRACE && p->cur.kind != NY_T_ASSIGN &&
        p->cur.kind != NY_T_EOF)
      (void)parse_type_ref(p, "expected return type after '->'");
  }
  if (parser_match(p, NY_T_COLON)) {
    parser_error(p, p->prev, "old function return separator",
                 "write 'fn name(params) RetType { ... }', without ':'");
    if (p->cur.kind != NY_T_LBRACE && p->cur.kind != NY_T_ASSIGN &&
        p->cur.kind != NY_T_SEMI && p->cur.kind != NY_T_EOF)
      (void)parse_type_ref(p, "expected return type");
  } else {
    fn_stmt->as.fn.return_type = parse_func_return_type(p);
    fn_stmt->as.fn.dependent_return_param =
        func_dependent_return_param(fn_stmt->as.fn.return_type, &params);
  }
  if (p->cur.kind == NY_T_ARROW) {
    parser_error(p, p->cur, "function return types do not use '->'",
                 "write 'fn name(params) RetType { ... }'");
    parser_advance(p);
    parse_type_ref(p, NULL);
  }
  bool is_ext = false;
  const char *link_name = NULL;
  for (size_t i = 0; i < attrs.len; i++) {
    if (strcmp(attrs.data[i].name, "extern") == 0) {
      is_ext = true;
      if (attrs.data[i].args.len >= 1) {
        expr_t *arg = attrs.data[i].args.data[0];
        if (arg->kind == NY_E_LITERAL && arg->as.literal.kind == NY_LIT_STR) {
          link_name = arena_strndup(p->arena, arg->as.literal.as.s.data,
                                    arg->as.literal.as.s.len);
        }
      }
      break;
    }
  }
  fn_stmt->as.fn.is_extern = is_ext;
  fn_stmt->as.fn.link_name = link_name;
  for (size_t i = 0; i < attrs.len; i++) {
    if (strcmp(attrs.data[i].name, "total") == 0) {
      fn_stmt->as.fn.attr_total = true;
      break;
    }
  }
  for (;;) {
    if (p->cur.kind == NY_T_IDENT && p->cur.len == 8 &&
        strncmp(p->cur.lexeme, "requires", 8) == 0) {
      parser_advance(p);
      if (fn_stmt->as.fn.requires_cond) {
        parser_error(p, p->cur, "duplicate 'requires' precondition", NULL);
        return NULL;
      }
      fn_stmt->as.fn.requires_cond = p_parse_expr(p, 0);
      continue;
    }
    if (p->cur.kind == NY_T_IDENT && p->cur.len == 9 &&
        strncmp(p->cur.lexeme, "decreases", 9) == 0) {
      parser_advance(p);
      if (fn_stmt->as.fn.decreases_expr) {
        parser_error(p, p->cur, "duplicate 'decreases' measure", NULL);
        return NULL;
      }
      if (parser_match(p, NY_T_LPAREN)) {
        fn_stmt->as.fn.decreases_expr = p_parse_expr(p, 0);
        parser_expect(p, NY_T_RPAREN, "')' after decreases measure", NULL);
      } else {
        fn_stmt->as.fn.decreases_expr = p_parse_expr(p, 0);
      }
      continue;
    }
    break;
  }
  if (parser_match(p, NY_T_ASSIGN)) {
    token_t body_tok = p->prev;
    expr_t *e = p_parse_expr(p, 0);
    parser_match(p, NY_T_SEMI);
    stmt_t *blk = stmt_new(p->arena, NY_S_BLOCK, body_tok);
    vec_reserve_arena(p->arena, &blk->as.block.body, 1);
    if (e) {
      stmt_t *ret = stmt_new(p->arena, NY_S_RETURN, body_tok);
      ret->as.ret.value = e;
      vec_push_arena(p->arena, &blk->as.block.body, ret);
    }
    stmt_t *s = fn_stmt;
    s->as.fn.name = name;
    s->as.fn.params = params;
    fn_erase_type_param_annotations(p, s);
    s->as.fn.body = blk;
    s->as.fn.doc = NULL;
    s->as.fn.src_start = tok.lexeme;
    s->as.fn.src_end = p->prev.lexeme + p->prev.len;
    return s;
  }
  if (parser_match(p, NY_T_SEMI) || (is_ext && p->cur.kind != NY_T_LBRACE) ||
      p->cur.kind == NY_T_RBRACE || p->cur.kind == NY_T_EOF) {
    stmt_t *s = fn_stmt;
    s->as.fn.name = name;
    s->as.fn.params = params;
    fn_erase_type_param_annotations(p, s);
    s->as.fn.body = NULL;
    s->as.fn.doc = NULL;
    s->as.fn.src_start = tok.lexeme;
    s->as.fn.src_end = p->prev.lexeme + p->prev.len;
    return s;
  }
  stmt_t *body = NULL;
  if (p->cur.kind == NY_T_LBRACE) {
    body = p_parse_block(p);
  } else {

    if (p->cur.kind == NY_T_EOF || p->cur.line > p->prev.line) {
      parser_error(p, p->cur, "expected function body",
                   "use '{ ... }', '= expr', or ';' for declarations");
      stmt_free_members(fn_stmt);
      return NULL;
    }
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
  const char *doc = NULL;
  if (body->as.block.body.len > 1) {
    stmt_t *s0 = body->as.block.body.data[0];
    if (s0->kind == NY_S_EXPR && s0->as.expr.expr->kind == NY_E_LITERAL &&
        s0->as.expr.expr->as.literal.kind == NY_LIT_STR) {
      doc = arena_strndup(p->arena, s0->as.expr.expr->as.literal.as.s.data,
                          s0->as.expr.expr->as.literal.as.s.len);
      memmove(body->as.block.body.data, body->as.block.body.data + 1,
              (body->as.block.body.len - 1) * sizeof(stmt_t *));
      body->as.block.body.len -= 1;
    }
  }
  stmt_t *s = fn_stmt;
  s->as.fn.name = name;
  s->as.fn.params = params;
  fn_erase_type_param_annotations(p, s);
  s->as.fn.body = body;
  s->as.fn.doc = doc;
  s->as.fn.src_start = tok.lexeme;
  s->as.fn.src_end = p->prev.lexeme + p->prev.len;
  return s;
}

static bool attached_type_is_builtin(const char *name) {
  if (!name || !*name)
    return false;
  while (*name == '?' || *name == '*')
    name++;
  const char *tail = strrchr(name, '.');
  tail = tail ? tail + 1 : name;
#define NY_ATTACH_TYPE_EQ(lit) (strcmp(tail, lit) == 0)
  return NY_ATTACH_TYPE_EQ("int") || NY_ATTACH_TYPE_EQ("i8") ||
         NY_ATTACH_TYPE_EQ("i16") || NY_ATTACH_TYPE_EQ("i32") ||
         NY_ATTACH_TYPE_EQ("i64") || NY_ATTACH_TYPE_EQ("i128") ||
         NY_ATTACH_TYPE_EQ("u8") || NY_ATTACH_TYPE_EQ("u16") ||
         NY_ATTACH_TYPE_EQ("u32") || NY_ATTACH_TYPE_EQ("u64") ||
         NY_ATTACH_TYPE_EQ("u128") || NY_ATTACH_TYPE_EQ("str") ||
         NY_ATTACH_TYPE_EQ("char") || NY_ATTACH_TYPE_EQ("bool") ||
         NY_ATTACH_TYPE_EQ("f32") || NY_ATTACH_TYPE_EQ("f64") ||
         NY_ATTACH_TYPE_EQ("f128") || NY_ATTACH_TYPE_EQ("ptr") ||
         NY_ATTACH_TYPE_EQ("handle") || NY_ATTACH_TYPE_EQ("fnptr") ||
         NY_ATTACH_TYPE_EQ("seq") || NY_ATTACH_TYPE_EQ("sequence") ||
         NY_ATTACH_TYPE_EQ("number") || NY_ATTACH_TYPE_EQ("numeric") ||
         NY_ATTACH_TYPE_EQ("integer") || NY_ATTACH_TYPE_EQ("float") ||
         NY_ATTACH_TYPE_EQ("scalar") || NY_ATTACH_TYPE_EQ("collection") ||
         NY_ATTACH_TYPE_EQ("container") || NY_ATTACH_TYPE_EQ("iterable") ||
         NY_ATTACH_TYPE_EQ("indexable") || NY_ATTACH_TYPE_EQ("allocator") ||
         NY_ATTACH_TYPE_EQ("vec2") || NY_ATTACH_TYPE_EQ("vec3") ||
         NY_ATTACH_TYPE_EQ("vec4") || NY_ATTACH_TYPE_EQ("list") ||
         NY_ATTACH_TYPE_EQ("tuple") || NY_ATTACH_TYPE_EQ("dict") ||
         NY_ATTACH_TYPE_EQ("set") || NY_ATTACH_TYPE_EQ("bytes") ||
         NY_ATTACH_TYPE_EQ("range") || NY_ATTACH_TYPE_EQ("bigint");
#undef NY_ATTACH_TYPE_EQ
}

static const char *attached_owner_name(parser_t *p, const char *type_name) {
  if (!type_name)
    return NULL;
  while (*type_name == '?' || *type_name == '*')
    type_name++;
  if (!*type_name)
    return NULL;
  if (p->current_module && !strchr(type_name, '.') &&
      !attached_type_is_builtin(type_name)) {
    size_t mlen = strlen(p->current_module);
    size_t tlen = strlen(type_name);
    char *buf = arena_alloc(p->arena, mlen + 1 + tlen + 1);
    memcpy(buf, p->current_module, mlen);
    buf[mlen] = '.';
    memcpy(buf + mlen + 1, type_name, tlen + 1);
    return buf;
  }
  return arena_strndup(p->arena, type_name, strlen(type_name));
}

static void qualify_attached_method(parser_t *p, const char *owner,
                                    stmt_t *method) {
  if (!owner || !method || method->kind != NY_S_FUNC || !method->as.fn.name)
    return;
  const char *name = method->as.fn.name;
  size_t owner_len = strlen(owner);
  if (strncmp(name, owner, owner_len) == 0 && name[owner_len] == '.')
    return;
  const char *tail = strrchr(name, '.');
  tail = tail ? tail + 1 : name;
  size_t tail_len = strlen(tail);
  char *qualified = arena_alloc(p->arena, owner_len + 1 + tail_len + 1);
  memcpy(qualified, owner, owner_len);
  qualified[owner_len] = '.';
  memcpy(qualified + owner_len + 1, tail, tail_len + 1);
  method->as.fn.name = qualified;
}

static stmt_t *parse_attached_method(parser_t *p, const char *owner) {
  ny_attribute_list attrs = {0};
  while (p->cur.kind == NY_T_AT) {
    parser_advance(p);
    attribute_t attr = parse_attr(p);
    if (!attr.name) {
      parser_error(p, p->cur, "expected attribute name", NULL);
      return NULL;
    }
    vec_push_arena(p->arena, &attrs, attr);
  }
  if (p->cur.kind != NY_T_FN) {
    parser_error(p, p->cur, "type attachment expects 'fn'", NULL);
    return NULL;
  }
  char *saved_module = p->current_module;
  p->current_module = NULL;
  stmt_t *method = parse_func(p, attrs);
  p->current_module = saved_module;
  if (method && method->kind == NY_S_FUNC) {
    method->attributes = attrs;
    qualify_attached_method(p, owner, method);
  }
  return method;
}

static stmt_t *parse_impl_stmt(parser_t *p) {
  token_t tok = p->cur;
  parser_advance(p);
  ny_type_param_list owners = {0};
  const char *first_ref = parse_type_ref(p, "expected type name after 'impl'");
  const char *trait_name = NULL;
  if (p->cur.kind == NY_T_FOR) {
    trait_name = arena_strndup(p->arena, first_ref, strlen(first_ref));
    parser_advance(p);
    first_ref =
        parse_type_ref(p, "expected type name after 'impl' trait 'for'");
  }
  const char *type_name = first_ref;
  const char *owner = attached_owner_name(p, type_name);
  if (!type_name || !owner)
    return NULL;
  vec_push_arena(p->arena, &owners, owner);
  while (parser_match(p, NY_T_COMMA)) {
    const char *next_type =
        parse_type_ref(p, "expected type name after ',' in impl list");
    const char *next_owner = attached_owner_name(p, next_type);
    if (!next_type || !next_owner)
      return NULL;
    vec_push_arena(p->arena, &owners, next_owner);
  }
  parser_expect(p, NY_T_LBRACE, "'{' after impl type", NULL);
  stmt_t *s = stmt_new(p->arena, NY_S_IMPL, tok);
  s->as.impl.type_name = owner;
  s->as.impl.trait_name = trait_name;
  const char *prev_impl_owner = p->current_impl_owner;
  p->current_impl_owner = owner;
  while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF) {
    if (p->cur.kind == NY_T_IDENT && p->cur.len == 3 &&
        strncmp(p->cur.lexeme, "law", 3) == 0) {
      parser_advance(p);
      parser_expect(p, NY_T_LBRACE, "'{' after 'law'", NULL);
      expr_t *law = p_parse_expr(p, 0);
      parser_match(p, NY_T_SEMI);
      parser_expect(p, NY_T_RBRACE, "'}' after law expr", NULL);
      if (law)
        vec_push_arena(p->arena, &s->as.impl.laws, law);
      parser_match(p, NY_T_COMMA);
      parser_match(p, NY_T_SEMI);
      continue;
    }
    bool is_operator = (p->cur.kind == NY_T_IDENT && p->cur.len == 8 &&
                        strncmp(p->cur.lexeme, "operator", 8) == 0);
    if (is_operator) {
      stmt_t *oper = parse_operator_stmt_with_left(p, owner, owner);
      if (oper)
        vec_push_arena(p->arena, &s->as.impl.methods, oper);
      parser_match(p, NY_T_COMMA);
      parser_match(p, NY_T_SEMI);
      continue;
    }
    if (p->cur.kind != NY_T_FN && p->cur.kind != NY_T_AT) {
      parser_error(
          p, p->cur,
          "impl blocks only accept attached functions, laws, or operators",
          "example: impl Vec3 { fn len(self value) f64 { ... } "
          "operator + self: self = add; law { add(a, b) == add(b, a) } }");
      parser_sync_stmt_boundary(p);
      if (p->cur.kind == NY_T_RBRACE)
        break;
      continue;
    }
    stmt_t *method = parse_attached_method(p, owner);
    if (method)
      vec_push_arena(p->arena, &s->as.impl.methods, method);
    parser_match(p, NY_T_COMMA);
    parser_match(p, NY_T_SEMI);
  }
  p->current_impl_owner = prev_impl_owner;
  parser_expect(p, NY_T_RBRACE, "'}' after impl block", NULL);
  if (owners.len > 1) {
    stmt_t *block = stmt_new_transparent_block(p, tok);
    vec_push_arena(p->arena, &block->as.block.body, s);
    for (size_t i = 1; i < owners.len; i++) {
      stmt_t *copy = impl_clone_for_owner(p, s, owner, owners.data[i]);
      if (copy)
        vec_push_arena(p->arena, &block->as.block.body, copy);
    }
    return block;
  }
  return s;
}

static const char *extern_default_symbol_name(parser_t *p, const char *name) {
  if (!name)
    return NULL;
  const char *tail = strrchr(name, '.');
  tail = tail ? tail + 1 : name;
  return arena_strndup(p->arena, tail, strlen(tail));
}

static stmt_t *parse_extern_fn_decl(parser_t *p, token_t tok,
                                    bool default_link_name) {
  parser_expect(p, NY_T_FN, "'fn'", NULL);
  char *name = parse_qualified_name(p);
  if (!name)
    return NULL;
  parser_expect(p, NY_T_LPAREN, NULL, "'(' ");
  ny_param_list params = {0};
  bool is_variadic = false;
  while (p->cur.kind != NY_T_RPAREN) {
    if (parser_match(p, NY_T_ELLIPSIS)) {
      is_variadic = true;
      break;
    }
    param_t pr = {0};
    if (!parse_param_type_first(p, &pr)) {
      return NULL;
    }
    vec_push_arena(p->arena, &params, pr);
    if (is_variadic)
      break;
    if (!parser_match(p, NY_T_COMMA))
      break;
    if (p->cur.kind == NY_T_RPAREN)
      break;
  }
  parser_expect(p, NY_T_RPAREN, NULL, NULL);
  const char *return_type = NULL;
  if (parser_match(p, NY_T_COLON)) {
    parser_error(p, p->prev, "old extern return separator",
                 "write 'fn name(params) RetType', without ':'");
    if (p->cur.kind != NY_T_AS && p->cur.kind != NY_T_SEMI &&
        p->cur.kind != NY_T_EOF)
      (void)parse_type_ref(p, "expected return type");
  } else
    return_type = parser_parse_return_type_suffix(p, parse_type_ref,
                                                  "expected return type", true);
  const char *link_name = NULL;
  if (parser_match(p, NY_T_AS)) {
    if (p->cur.kind == NY_T_STRING) {
      size_t len = 0;
      link_name = parser_decode_string(p, p->cur, &len);
      parser_advance(p);
    } else if (p->cur.kind == NY_T_IDENT) {
      link_name = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
      parser_advance(p);
    } else {
      parser_error(p, p->cur,
                   "expected identifier or string literal after 'as'", NULL);
    }
  } else if (default_link_name) {
    link_name = extern_default_symbol_name(p, name);
  }
  parser_match(p, NY_T_SEMI);
  stmt_t *s = stmt_new(p->arena, NY_S_EXTERN, tok);
  s->as.ext.name = name;
  s->as.ext.params = params;
  s->as.ext.return_type = return_type;
  s->as.ext.link_name = link_name;
  s->as.ext.is_variadic = is_variadic;
  return s;
}

static stmt_t *parse_extern_block(parser_t *p, token_t tok, const char *lib) {
  parser_expect(p, NY_T_LBRACE, "'{' after extern", NULL);
  stmt_t *blk = stmt_new(p->arena, NY_S_BLOCK, tok);
  vec_reserve_arena(p->arena, &blk->as.block.body, 8);
  if (lib && *lib) {
    stmt_t *link = stmt_new(p->arena, NY_S_LINK, tok);
    link->as.link.lib = lib;
    vec_push_arena(p->arena, &blk->as.block.body, link);
  }
  while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF) {
    if (parser_match(p, NY_T_SEMI))
      continue;
    token_t fn_tok = p->cur;
    stmt_t *decl = parse_extern_fn_decl(p, fn_tok, true);
    if (decl) {
      vec_push_arena(p->arena, &blk->as.block.body, decl);
      continue;
    }
    while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF &&
           p->cur.kind != NY_T_FN)
      parser_advance(p);
  }
  parser_expect(p, NY_T_RBRACE, "'}' after extern block", NULL);
  return blk;
}

static stmt_t *parse_extern(parser_t *p) {
  token_t tok = p->cur;
  parser_expect(p, NY_T_EXTERN, "'extern'", NULL);
  if (p->cur.kind == NY_T_HASH) {
    parser_advance(p);
    if (p->cur.kind == NY_T_IDENT &&
        strncmp(p->cur.lexeme, "link", p->cur.len) == 0) {

      parser_advance(p);
      if (p->cur.kind != NY_T_STRING) {
        parser_error(p, p->cur, "expected library name string after '#link'",
                     NULL);
        return NULL;
      }
      stmt_t *s = stmt_new(p->arena, NY_S_LINK, tok);
      s->as.link.lib =
          arena_strndup(p->arena, p->cur.lexeme + 1, p->cur.len - 2);
      parser_advance(p);
      parser_match(p, NY_T_SEMI);
      return s;
    }
    if (p->cur.kind == NY_T_IDENT &&
        strncmp(p->cur.lexeme, "include", p->cur.len) == 0) {
      parser_advance(p);
      bool is_std = false;
      const char *path = NULL;
      if (p->cur.kind == NY_T_STRING) {
        size_t len = 0;
        path = parser_decode_string(p, p->cur, &len);
        parser_advance(p);
      } else if (parser_match(p, NY_T_LT)) {
        is_std = true;
        token_t start = p->cur;
        while (p->cur.kind != NY_T_GT && p->cur.kind != NY_T_EOF) {
          parser_advance(p);
        }
        path = arena_strndup(p->arena, start.lexeme,
                             (size_t)(p->cur.lexeme - start.lexeme));
        parser_expect(p, NY_T_GT, "'>' after system header", NULL);
      } else {
        parser_error(p, p->cur,
                     "expected string or '<header>' after '#include'", NULL);
        return NULL;
      }

      const char *prefix = NULL;
      if (parser_match(p, NY_T_AS)) {
        if (p->cur.kind == NY_T_STRING) {
          size_t len = 0;
          prefix = parser_decode_string(p, p->cur, &len);
          parser_advance(p);
        } else if (p->cur.kind == NY_T_IDENT) {
          prefix = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
          parser_advance(p);
        }
      }

      const char *lib = NULL;
      if (p->cur.kind == NY_T_IDENT &&
          strncmp(p->cur.lexeme, "link", p->cur.len) == 0) {
        parser_advance(p);
        if (p->cur.kind == NY_T_STRING) {
          lib = arena_strndup(p->arena, p->cur.lexeme + 1, p->cur.len - 2);
          parser_advance(p);
        }
      }
      parser_match(p, NY_T_SEMI);
      stmt_t *s = stmt_new(p->arena, NY_S_INCLUDE, tok);
      s->as.inc.path = path;
      s->as.inc.prefix = prefix;
      s->as.inc.is_std = is_std;
      s->as.inc.lib = lib;
      return s;
    }

    parser_error(p, p->cur, "expected 'include' or 'link' after 'extern #'",
                 NULL);
    return NULL;
  }
  if (p->cur.kind == NY_T_STRING) {
    size_t len = 0;
    const char *lib = parser_decode_string(p, p->cur, &len);
    parser_advance(p);
    if (parser_match(p, NY_T_SEMI)) {
      stmt_t *s = stmt_new(p->arena, NY_S_LINK, tok);
      s->as.link.lib = lib;
      return s;
    }
    return parse_extern_block(p, tok, lib);
  }
  if (p->cur.kind == NY_T_LBRACE)
    return parse_extern_block(p, tok, NULL);
  return parse_extern_fn_decl(p, tok, false);
}

static stmt_t *parse_use_one(parser_t *p, token_t tok) {
  stmt_t *s = stmt_new(p->arena, NY_S_USE, tok);
  s->as.use.is_local = false;
  s->as.use.import_all = false;
  if (p->cur.kind == NY_T_STRING) {
    size_t slen = 0;
    const char *sval = parser_decode_string(p, p->cur, &slen);
    s->as.use.module = sval;
    s->as.use.is_local = true;
    parser_advance(p);
  } else if (p->cur.kind == NY_T_IDENT) {
    char *owned = parse_dotted_ident_owned(p, "expected module name",
                                           "expected identifier after '.'");
    if (!owned)
      return NULL;
    if (strcmp(owned, "core") == 0 && p->cur.kind == NY_T_IDENT &&
        p->cur.line == p->prev.line) {
      char *tail = parse_dotted_ident_owned(p, "expected core module name",
                                            "expected identifier after '.'");
      if (tail) {
        size_t full_len = strlen(owned) + 1 + strlen(tail);
        char *full = malloc(full_len + 1);
        if (!full) {
          free(owned);
          free(tail);
          parser_error(p, p->cur, "out of memory", NULL);
          return NULL;
        }
        snprintf(full, full_len + 1, "%s.%s", owned, tail);
        free(owned);
        free(tail);
        owned = full;
      }
    }
    s->as.use.module = arena_strndup(p->arena, owned, strlen(owned));
    free(owned);
  } else {
    parser_error(p, p->cur, "use expects module identifier or string path",
                 NULL);
    return NULL;
  }
  if (parser_match(p, NY_T_COLON)) {
    if (p->cur.kind != NY_T_IDENT) {
      parser_error(
          p, p->cur, "expected export profile after ':'",
          "use module:debug imports the core profile plus debug exports");
    } else {
      s->as.use.profile = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
      parser_advance(p);
    }
  }
  if (parser_match(p, NY_T_STAR)) {
    s->as.use.import_all = true;
  }
  if (p->cur.kind == NY_T_LPAREN) {
    if (s->as.use.import_all) {
      parser_error(p, p->cur, "use '*' cannot be combined with an import list",
                   NULL);
    }
    parser_advance(p);
    while (p->cur.kind != NY_T_RPAREN && p->cur.kind != NY_T_EOF) {
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "expected identifier in import list", NULL);
        break;
      }
      use_item_t item = {0};
      item.tok = p->cur;
      item.name = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
      parser_advance(p);
      if (parser_match(p, NY_T_AS)) {
        if (p->cur.kind != NY_T_IDENT) {
          parser_error(p, p->cur, "expected identifier after 'as'", NULL);
        } else {
          item.alias_tok = p->cur;
          item.alias = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
          parser_advance(p);
        }
      }
      vec_push_arena(p->arena, &s->as.use.imports, item);
      if (parser_match(p, NY_T_COMMA)) {
        continue;
      }
      if (p->cur.kind == NY_T_IDENT)
        continue;
      break;
    }
    parser_expect(p, NY_T_RPAREN, ")'", NULL);
  }
  s->as.use.alias = NULL;
  if (!s->as.use.import_all && s->as.use.imports.len == 0 &&
      parser_match(p, NY_T_AS)) {
    if (p->cur.kind != NY_T_IDENT) {
      parser_error(p, p->cur, "expected identifier after 'as'", NULL);
    } else {
      s->as.use.alias = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
      parser_advance(p);
    }
  } else if (s->as.use.import_all || s->as.use.imports.len > 0) {
    if (p->cur.kind == NY_T_AS) {
      parser_error(p, p->cur,
                   "module alias cannot be combined with an import list", NULL);
    }
  }
  return s;
}

static stmt_t *parse_use(parser_t *p) {
  token_t tok = p->cur;
  parser_expect(p, NY_T_USE, "'use'", NULL);
  stmt_t *first = parse_use_one(p, tok);
  if (!first)
    return NULL;
  if (!parser_match(p, NY_T_COMMA)) {
    parser_match(p, NY_T_SEMI);
    return first;
  }
  stmt_t *block = stmt_new_transparent_block(p, tok);
  vec_push_arena(p->arena, &block->as.block.body, first);
  do {
    stmt_t *next = parse_use_one(p, p->cur);
    if (!next)
      break;
    vec_push_arena(p->arena, &block->as.block.body, next);
  } while (parser_match(p, NY_T_COMMA));
  parser_match(p, NY_T_SEMI);
  return block;
}

static void parser_export_meta_push_unique(parser_t *p,
                                           parser_ct_module_meta *meta,
                                           const char *name) {
  if (!name || !*name)
    return;
  for (size_t i = 0; i < meta->exports.len; i++) {
    if (strcmp(meta->exports.data[i], name) == 0)
      return;
  }
  vec_push_arena(p->arena, &meta->exports,
                 parser_intern(p, name, strlen(name)));
}

static void parser_register_layout_meta(parser_t *p, const char *name,
                                        ny_layout_field_list fields) {
  if (!name || !*name)
    return;
  parser_ct_layout_meta meta = {.name = name, .fields = fields};
  vec_push_arena(p->arena, &p->ct_layouts, meta);
}

static void parser_register_module_meta(parser_t *p, stmt_t *mod_stmt) {
  if (!mod_stmt || mod_stmt->kind != NY_S_MODULE || !mod_stmt->as.module.name)
    return;
  parser_ct_module_meta meta = {.name = mod_stmt->as.module.name};
  for (size_t i = 0; i < mod_stmt->as.module.body.len; i++) {
    stmt_t *s = mod_stmt->as.module.body.data[i];
    if (!s)
      continue;
    if (s->kind == NY_S_EXPORT) {
      if (s->as.exprt.is_internal)
        continue;
      for (size_t j = 0; j < s->as.exprt.names.len; j++)
        parser_export_meta_push_unique(p, &meta, s->as.exprt.names.data[j]);
      continue;
    }
    if (!mod_stmt->as.module.export_all)
      continue;
    const char *decl = NULL;
    switch (s->kind) {
    case NY_S_FUNC:
      decl = s->as.fn.name;
      break;
    case NY_S_LAYOUT:
      decl = s->as.layout.name;
      break;
    case NY_S_STRUCT:
      decl = s->as.struc.name;
      break;
    case NY_S_ENUM:
      decl = s->as.enu.name;
      break;
    default:
      break;
    }
    parser_export_meta_push_unique(p, &meta, ny_tail_name(decl));
  }
  vec_push_arena(p->arena, &p->ct_modules, meta);
}

static stmt_t *parse_module_profile_stmt(parser_t *p, bool is_internal) {
  token_t tok = p->cur;
  parser_advance(p);
  const char *profile = NULL;
  if (is_internal) {
    profile = arena_strndup(p->arena, "internal", 8);
  } else if (p->cur.kind == NY_T_IDENT) {
    profile = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
    parser_advance(p);
  } else {
    parser_error(p, p->cur, "expected export profile name",
                 "write export core(name) or export debug(name)");
  }
  parser_expect(p, NY_T_LPAREN, "'(' after module export profile", NULL);
  stmt_t *ex = stmt_new(p->arena, NY_S_EXPORT, tok);
  ex->as.exprt.profile = profile;
  ex->as.exprt.is_internal = is_internal;
  while (p->cur.kind != NY_T_RPAREN && p->cur.kind != NY_T_EOF) {
    if (p->cur.kind != NY_T_IDENT) {
      parser_error(p, p->cur, "expected identifier in module export profile",
                   NULL);
      parser_advance(p);
      continue;
    }
    const char *name = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
    vec_push_arena(p->arena, &ex->as.exprt.name_tokens, p->cur);
    vec_push_arena(p->arena, &ex->as.exprt.names, name);
    vec_push_arena(p->arena, &ex->as.exprt.name_expansion_origins, NULL);
    parser_advance(p);
    if (parser_match(p, NY_T_COMMA))
      continue;
    if (p->cur.kind == NY_T_IDENT)
      continue;
    break;
  }
  parser_expect(p, NY_T_RPAREN, "')' after module export profile", NULL);
  parser_match(p, NY_T_SEMI);
  return ex;
}

static bool module_body_is_profile_header(const stmt_t *mod_stmt) {
  if (!mod_stmt || mod_stmt->kind != NY_S_MODULE ||
      mod_stmt->as.module.body.len == 0)
    return false;
  for (size_t i = 0; i < mod_stmt->as.module.body.len; i++) {
    stmt_t *s = mod_stmt->as.module.body.data[i];
    if (!s || s->kind != NY_S_EXPORT)
      return false;
  }
  return true;
}

typedef struct layout_gen_buf_t {
  char *data;
  size_t len;
  size_t cap;
  bool oom;
} layout_gen_buf_t;
typedef VEC(const char *) layout_derive_list;

static void layout_gen_append(layout_gen_buf_t *b, const char *fmt, ...) {
  if (b->oom)
    return;
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(NULL, 0, fmt, ap);
  va_end(ap);
  if (n <= 0)
    return;
  size_t need = b->len + (size_t)n + 1;
  if (need > b->cap) {
    size_t cap = b->cap ? b->cap : 1024;
    while (cap < need)
      cap *= 2;
    char *nb = realloc(b->data, cap);
    if (!nb) {
      b->oom = true;
      return;
    }
    b->data = nb;
    b->cap = cap;
  }
  va_start(ap, fmt);
  vsnprintf(b->data + b->len, (size_t)n + 1, fmt, ap);
  va_end(ap);
  b->len += (size_t)n;
}

static void layout_gen_append_str_lit(layout_gen_buf_t *b, const char *s) {
  layout_gen_append(b, "\"");
  if (s) {
    for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
      switch (*p) {
      case '\\':
        layout_gen_append(b, "\\\\");
        break;
      case '"':
        layout_gen_append(b, "\\\"");
        break;
      case '\n':
        layout_gen_append(b, "\\n");
        break;
      case '\r':
        layout_gen_append(b, "\\r");
        break;
      case '\t':
        layout_gen_append(b, "\\t");
        break;
      default:
        layout_gen_append(b, "%c", *p);
        break;
      }
    }
  }
  layout_gen_append(b, "\"");
}

static bool layout_type_is_int_like(const char *type_name) {
  if (!type_name)
    return false;
  while (*type_name == '*' || *type_name == '?')
    type_name++;
  return strcmp(type_name, "int") == 0 || strcmp(type_name, "i8") == 0 ||
         strcmp(type_name, "i16") == 0 || strcmp(type_name, "i32") == 0 ||
         strcmp(type_name, "i64") == 0 || strcmp(type_name, "i128") == 0 ||
         strcmp(type_name, "u8") == 0 || strcmp(type_name, "u16") == 0 ||
         strcmp(type_name, "u32") == 0 || strcmp(type_name, "u64") == 0 ||
         strcmp(type_name, "u128") == 0 || strcmp(type_name, "handle") == 0 ||
         strcmp(type_name, "char") == 0;
}

static bool layout_type_is_float_like(const char *type_name) {
  if (!type_name)
    return false;
  while (*type_name == '*' || *type_name == '?')
    type_name++;
  return strcmp(type_name, "f32") == 0 || strcmp(type_name, "f64") == 0 ||
         strcmp(type_name, "f128") == 0;
}

static const char *layout_default_src(layout_field_t *f) {
  if (f && f->default_src && *f->default_src)
    return f->default_src;
  const char *t = f ? f->type_name : NULL;
  while (t && (*t == '*' || *t == '?'))
    t++;
  if (!t)
    return "0";
  if (layout_type_is_float_like(t))
    return "0.0";
  if (strcmp(t, "bool") == 0)
    return "false";
  if (strcmp(t, "str") == 0)
    return "\"\"";
  return "0";
}

static bool layout_derive_has(layout_derive_list *derives, const char *name) {
  for (size_t i = 0; derives && i < derives->len; ++i) {
    if (derives->data[i] && strcmp(derives->data[i], name) == 0)
      return true;
  }
  return false;
}

static void layout_emit_field_cast(layout_gen_buf_t *b, const char *type_name,
                                   const char *raw_expr) {
  const char *t = type_name;
  while (t && (*t == '*' || *t == '?'))
    t++;
  if (layout_type_is_int_like(type_name))
    layout_gen_append(b, "int(%s)", raw_expr);
  else if (layout_type_is_float_like(type_name))
    layout_gen_append(b, "%s", raw_expr);
  else if (t && strcmp(t, "bool") == 0)
    layout_gen_append(b, "bool(%s)", raw_expr);
  else if (t && strcmp(t, "str") == 0)
    layout_gen_append(b, "to_str(%s)", raw_expr);
  else
    layout_gen_append(b, "%s", raw_expr);
}

static void layout_emit_store_call(layout_gen_buf_t *b, const char *owner,
                                   ny_layout_field_list *fields) {
  layout_gen_append(b, "   store_layout(out, ");
  layout_gen_append_str_lit(b, owner);
  for (size_t i = 0; i < fields->len; ++i)
    layout_gen_append(b, ", %s", fields->data[i].name);
  layout_gen_append(b, ")\n");
}

static void layout_emit_default_constructor(layout_gen_buf_t *b,
                                            const char *owner,
                                            ny_layout_field_list *fields,
                                            bool params) {
  layout_gen_append(b, "fn %s(", owner);
  if (params) {
    for (size_t i = 0; i < fields->len; ++i) {
      layout_field_t *f = &fields->data[i];
      layout_gen_append(b, "%s %s=%s", f->type_name, f->name,
                        layout_default_src(f));
      if (i + 1 < fields->len)
        layout_gen_append(b, ", ");
    }
  }
  layout_gen_append(b, ") ptr {\n");
  if (!params) {
    for (size_t i = 0; i < fields->len; ++i) {
      layout_field_t *f = &fields->data[i];
      layout_gen_append(b, "   def %s %s = %s\n", f->type_name, f->name,
                        layout_default_src(f));
    }
  }
  layout_gen_append(b, "   def ptr out = malloc(__layout_size(");
  layout_gen_append_str_lit(b, owner);
  layout_gen_append(b, "))\n   if !out { return 0 }\n");
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *f = &fields->data[i];
    layout_gen_append(b, "   store_layout_field(out, ");
    layout_gen_append_str_lit(b, owner);
    layout_gen_append(b, ", ");
    layout_gen_append_str_lit(b, f->name);
    layout_gen_append(b, ", %s)\n", f->name);
  }
  layout_gen_append(b, "   return out\n}\n");
}

static void layout_emit_shape_from(layout_gen_buf_t *b, const char *owner,
                                   ny_layout_field_list *fields) {
  layout_gen_append(b, "fn %s_from(value) ptr {\n", owner);
  layout_gen_append(b,
                    "   if(!is_dict(value) && !is_list(value)){ return 0 }\n");
  layout_gen_append(b, "   def ptr out = malloc(__layout_size(");
  layout_gen_append_str_lit(b, owner);
  layout_gen_append(b, "))\n");
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *f = &fields->data[i];
    char raw[512];
    snprintf(raw, sizeof(raw),
             "(is_dict(value) ? value.get(\"%s\", %s) : value.get(%zu, %s))",
             f->name, layout_default_src(f), i, layout_default_src(f));
    layout_gen_append(b, "   def %s %s = ", f->type_name, f->name);
    layout_emit_field_cast(b, f->type_name, raw);
    layout_gen_append(b, "\n");
  }
  layout_emit_store_call(b, owner, fields);
  layout_gen_append(b, "   return out\n}\n");
}

static void layout_emit_load_derives(layout_gen_buf_t *b, const char *owner,
                                     ny_layout_field_list *fields) {
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *f = &fields->data[i];
    layout_gen_append(b, "fn %s_load_%s(ptr self) %s {\n", owner, f->name,
                      f->type_name);
    layout_gen_append(b, "   return load_layout(self, ");
    layout_gen_append_str_lit(b, owner);
    layout_gen_append(b, ", ");
    layout_gen_append_str_lit(b, f->name);
    layout_gen_append(b, ")\n}\n");
  }
}

static void layout_emit_store_derive(layout_gen_buf_t *b, const char *owner,
                                     ny_layout_field_list *fields) {
  layout_gen_append(b, "fn %s_store(ptr out", owner);
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *f = &fields->data[i];
    layout_gen_append(b, ", %s %s", f->type_name, f->name);
  }
  layout_gen_append(b, ") ptr {\n");
  layout_gen_append(b, "   if !out { return 0 }\n");
  for (size_t i = 0; i < fields->len; ++i) {
    const layout_field_t *f = &fields->data[i];
    layout_gen_append(b, "   store_layout_field(out, ");
    layout_gen_append_str_lit(b, owner);
    layout_gen_append(b, ", ");
    layout_gen_append_str_lit(b, f->name);
    layout_gen_append(b, ", %s)\n", f->name);
  }
  layout_gen_append(b, "   return out\n}\n");
}

static void layout_emit_zero_derive(layout_gen_buf_t *b, const char *owner) {
  layout_gen_append(b, "fn %s_zero() ptr {\n", owner);
  layout_gen_append(b, "   def ptr out = malloc(__layout_size(");
  layout_gen_append_str_lit(b, owner);
  layout_gen_append(b, "))\n   if !out { return 0 }\n");
  layout_gen_append(b, "   memset(out, 0, __layout_size(");
  layout_gen_append_str_lit(b, owner);
  layout_gen_append(b, "))\n");
  layout_gen_append(b, "   return out\n}\n");
}

static void layout_emit_eq_derive(layout_gen_buf_t *b, const char *owner,
                                  ny_layout_field_list *fields) {
  layout_gen_append(b, "fn %s_eq(ptr a, ptr b) bool {\n", owner);
  layout_gen_append(b, "   if(!a || !b){ return false }\n");
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *f = &fields->data[i];
    layout_gen_append(b, "   if(load_layout(a, ");
    layout_gen_append_str_lit(b, owner);
    layout_gen_append(b, ", ");
    layout_gen_append_str_lit(b, f->name);
    layout_gen_append(b, ") != load_layout(b, ");
    layout_gen_append_str_lit(b, owner);
    layout_gen_append(b, ", ");
    layout_gen_append_str_lit(b, f->name);
    layout_gen_append(b, ")){ return false }\n");
  }
  layout_gen_append(b, "   return true\n}\n");
}

static void layout_emit_hash_derive(layout_gen_buf_t *b, const char *owner,
                                    ny_layout_field_list *fields) {
  layout_gen_append(b, "fn %s_hash(ptr self) int {\n", owner);
  layout_gen_append(b, "   if(!self){ return 0 }\n");
  layout_gen_append(b, "   mut h = 17\n");
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *f = &fields->data[i];
    layout_gen_append(b, "   h = h * 31 + hash(load_layout(self, ");
    layout_gen_append_str_lit(b, owner);
    layout_gen_append(b, ", ");
    layout_gen_append_str_lit(b, f->name);
    layout_gen_append(b, "))\n");
  }
  layout_gen_append(b, "   return h\n}\n");
}

static void layout_emit_debug_str_derive(layout_gen_buf_t *b, const char *owner,
                                         ny_layout_field_list *fields) {
  layout_gen_append(b, "fn %s_debug_str(ptr self) str {\n", owner);
  layout_gen_append(b, "   if(!self){ return ");
  layout_gen_append_str_lit(b, "<null>");
  layout_gen_append(b, " }\n");
  layout_gen_append(b, "   mut result = ");
  const char *leaf = strrchr(owner, '.');
  leaf = leaf ? leaf + 1 : owner;
  size_t leaf_len = strlen(leaf);
  if (leaf_len > SIZE_MAX - 2) {
    b->oom = true;
    return;
  }
  char *initial = malloc(leaf_len + 2);
  if (!initial) {
    b->oom = true;
    return;
  }
  memcpy(initial, leaf, leaf_len);
  initial[leaf_len] = '{';
  initial[leaf_len + 1] = '\0';
  layout_gen_append_str_lit(b, initial);
  free(initial);
  layout_gen_append(b, "\n   mut first = true\n");
  for (size_t i = 0; i < fields->len; ++i) {
    layout_field_t *f = &fields->data[i];
    layout_gen_append(b, "   if !first { result = result + ");
    layout_gen_append_str_lit(b, ", ");
    layout_gen_append(b, " }\n   result = result + ");
    layout_gen_append_str_lit(b, f->name);
    layout_gen_append(b, " + ");
    layout_gen_append_str_lit(b, "=");
    layout_gen_append(b, " + to_str(load_layout(self, ");
    layout_gen_append_str_lit(b, owner);
    layout_gen_append(b, ", ");
    layout_gen_append_str_lit(b, f->name);
    layout_gen_append(b, "))\n   first = false\n");
  }
  layout_gen_append(b, "   result + ");
  layout_gen_append_str_lit(b, "}");
  layout_gen_append(b, "\n}\n");
}

static void layout_mark_store_param_expr(parser_t *p, expr_t **value) {
  if (!value || !*value || (*value)->kind != NY_E_IDENT)
    return;
  expr_t *ident = *value;
  expr_t *splice = expr_new(p->arena, NY_E_SPLICE, ident->tok);
  splice->as.splice.expr = ident;
  splice->as.splice.syntax_ctx = ident->as.ident.syntax_ctx;
  *value = splice;
}

static void layout_mark_store_derive_identifiers(parser_t *p, program_t *prog,
                                                 const char *owner) {
  if (!p || !prog || !owner)
    return;
  size_t owner_len = strlen(owner);
  char *store_name = arena_alloc(p->arena, owner_len + sizeof("_store"));
  if (!store_name)
    return;
  memcpy(store_name, owner, owner_len);
  memcpy(store_name + owner_len, "_store", sizeof("_store"));
  for (size_t i = 0; i < prog->body.len; ++i) {
    stmt_t *fn = prog->body.data[i];
    if (!fn || fn->kind != NY_S_FUNC || !fn->as.fn.name ||
        (strcmp(fn->as.fn.name, store_name) != 0 &&
         strcmp(fn->as.fn.name, owner) != 0) ||
        !fn->as.fn.body || fn->as.fn.body->kind != NY_S_BLOCK)
      continue;
    ny_stmt_list *body = &fn->as.fn.body->as.block.body;
    for (size_t j = 0; j < body->len; ++j) {
      stmt_t *item = body->data[j];
      if (!item || item->kind != NY_S_EXPR || !item->as.expr.expr ||
          item->as.expr.expr->kind != NY_E_CALL)
        continue;
      expr_t *call = item->as.expr.expr;
      expr_t *callee = call->as.call.callee;
      if (!callee || callee->kind != NY_E_IDENT || !callee->as.ident.name ||
          strcmp(callee->as.ident.name, "store_layout_field") != 0 ||
          call->as.call.args.len != 4)
        continue;
      layout_mark_store_param_expr(p, &call->as.call.args.data[3].val);
    }
  }
}

static void layout_append_generated_stmts(parser_t *p, stmt_t *block,
                                          const char *src, const char *owner) {
  if (!src || !*src)
    return;
  size_t src_len = strlen(src);
  const char *stable_src = arena_strndup(p->arena, src, src_len);
  parser_t sub;
  parser_init_with_arena_quiet(&sub, stable_src,
                               p->filename ? p->filename : "<layout-derive>",
                               p->arena);
  sub.current_module = p->current_module;
  sub.gensym_counter = p->gensym_counter;
  sub.gensym_scopes = p->gensym_scopes;
  sub.ct_layouts = p->ct_layouts;
  sub.ct_modules = p->ct_modules;
  sub.ct_templates = p->ct_templates;
  sub.ct_diag_rules = p->ct_diag_rules;
  program_t prog = parse_program(&sub);
  p->gensym_counter = sub.gensym_counter;
  p->gensym_scopes = sub.gensym_scopes;
  if (sub.had_error) {
    p->had_error = true;
    p->error_count += sub.error_count;
  } else {
    layout_mark_store_derive_identifiers(p, &prog, owner);
    ny_ast_verify_program(&prog, "layout-derive");
  }
  for (size_t i = 0; i < prog.body.len; ++i)
    vec_push_arena(p->arena, &block->as.block.body, prog.body.data[i]);
}

static stmt_t *layout_wrap_generated(parser_t *p, stmt_t *layout_stmt,
                                     layout_derive_list *derives,
                                     const char *flavor) {
  if (!layout_stmt || layout_stmt->kind != NY_S_LAYOUT)
    return layout_stmt;
  bool is_record = flavor && strcmp(flavor, "record") == 0;
  bool is_shape = flavor && strcmp(flavor, "shape") == 0;
  bool needs = is_record || is_shape || (derives && derives->len > 0);
  if (!needs)
    return layout_stmt;

  const char *valid[] = {"default", "eq",   "hash", "debug_str",
                         "store",   "load", "zero"};
  for (size_t i = 0; derives && i < derives->len; ++i) {
    bool ok = false;
    for (size_t j = 0; j < sizeof(valid) / sizeof(valid[0]); ++j)
      ok = ok || strcmp(derives->data[i], valid[j]) == 0;
    if (!ok)
      parser_error(
          p, layout_stmt->tok, "unknown layout derive",
          "valid derives are default, eq, hash, debug_str, store, load, zero");
  }

  stmt_t *block = stmt_new(p->arena, NY_S_BLOCK, layout_stmt->tok);
  vec_push_arena(p->arena, &block->as.block.body, layout_stmt);

  layout_gen_buf_t b = {0};
  ny_layout_field_list *fields = &layout_stmt->as.layout.fields;
  const char *owner = layout_stmt->as.layout.name;
  if (is_record || layout_derive_has(derives, "default"))
    layout_emit_default_constructor(&b, owner, fields, true);
  if (is_shape) {
    layout_emit_default_constructor(&b, owner, fields, true);
    layout_emit_shape_from(&b, owner, fields);
  }
  if (layout_derive_has(derives, "load") || is_shape)
    layout_emit_load_derives(&b, owner, fields);
  if (layout_derive_has(derives, "store"))
    layout_emit_store_derive(&b, owner, fields);
  if (layout_derive_has(derives, "zero"))
    layout_emit_zero_derive(&b, owner);
  if (layout_derive_has(derives, "eq"))
    layout_emit_eq_derive(&b, owner, fields);
  if (layout_derive_has(derives, "hash"))
    layout_emit_hash_derive(&b, owner, fields);
  if (layout_derive_has(derives, "debug_str"))
    layout_emit_debug_str_derive(&b, owner, fields);

  if (b.oom) {
    free(b.data);
    parser_error(p, layout_stmt->tok, "out of memory", NULL);
    return NULL;
  }
  if (b.data) {
    layout_append_generated_stmts(p, block, b.data, owner);
    free(b.data);
  }
  return block;
}

static stmt_t *parse_layout_guard_stmt(parser_t *p) {
  token_t tok = p->cur;
  parser_expect(p, NY_T_STRUCT, "'layout'", NULL);
  if (!tok_is_ident_text(p->cur, "guard")) {
    parser_error(p, p->cur, "expected 'guard' after 'layout'",
                 "write: layout guard Shape value = source else { ... }");
    return NULL;
  }
  parser_advance(p);
  char *owned_type =
      parse_dotted_ident_owned(p, "expected layout shape name after guard",
                               "expected identifier after '.' in layout guard");
  if (!owned_type)
    return NULL;
  const char *type_name = parser_intern(p, owned_type, strlen(owned_type));
  free(owned_type);

  if (parser_match(p, NY_T_COLON)) {
  }

  if (p->cur.kind != NY_T_IDENT) {
    parser_error(p, p->cur, "expected binding name in layout guard", NULL);
    return NULL;
  }
  const char *name = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
  parser_advance(p);

  parser_expect(p, NY_T_ASSIGN, "'=' in layout guard", NULL);
  expr_t *value = p_parse_expr(p, 0);
  if (!parser_match(p, NY_T_ELSE)) {
    parser_error(
        p, p->cur, "layout guard requires an 'else' fallback",
        "return a default shape or propagate the failure from the else block");
    return NULL;
  }
  stmt_t *fallback = ny_parse_stmt_or_block(p);
  stmt_t *s = stmt_new(p->arena, NY_S_GUARD, tok);
  s->as.guard.type_name = type_name;
  s->as.guard.name = name;
  s->as.guard.value = value;
  s->as.guard.fallback = fallback;
  return s;
}

/*
 * Layout control written as attributes before `struct`:
 *   @repr(c)   ABI-shaped record (what `layout` declared): C field layout,
 *              by-value FFI, resource qualifiers, deftype params, derive
 *   @packed    pack(1)      @pack(N)   cap field alignment at N
 *   @align(N)  aggregate alignment
 * `layout Name` remains a deprecated spelling of `@repr(c) struct Name`.
 */
typedef struct {
  bool repr_c;
  size_t pack;
  size_t align;
  bool any;
} ny_struct_attrs_t;

static stmt_t *parse_struct_with_attrs(parser_t *p,
                                       const ny_struct_attrs_t *attrs);

static stmt_t *parse_struct(parser_t *p) {
  return parse_struct_with_attrs(p, NULL);
}

/*
 * True when the `@name(...)` run at the cursor ends at a struct declaration
 * (`struct`, `layout`, or `linear`/`affine` followed by one). The parser
 * state is restored either way.
 */
static bool attrs_precede_struct(parser_t *p) {
  parser_t saved = *p;
  while (p->cur.kind == NY_T_AT) {
    parser_advance(p);
    if (p->cur.kind < NY_T_IDENT || p->cur.kind > NY_T_ENUM)
      break;
    parser_advance(p);
    if (p->cur.kind == NY_T_LPAREN) {
      int depth = 0;
      do {
        if (p->cur.kind == NY_T_LPAREN)
          ++depth;
        else if (p->cur.kind == NY_T_RPAREN)
          --depth;
        parser_advance(p);
      } while (depth > 0 && p->cur.kind != NY_T_EOF);
    }
  }
  bool is_struct = p->cur.kind == NY_T_STRUCT ||
                   ((tok_is_ident_text(p->cur, "linear") ||
                     tok_is_ident_text(p->cur, "affine")) &&
                    parser_peek(p).kind == NY_T_STRUCT);
  *p = saved;
  return is_struct;
}

/*
 * Parse `@repr(c) @packed @pack(N) @align(N)` and then the struct, applying
 * a `linear`/`affine` resource qualifier if one follows the attributes.
 */
static stmt_t *parse_attributed_struct(parser_t *p) {
  ny_struct_attrs_t attrs = {0};
  while (p->cur.kind == NY_T_AT) {
    parser_advance(p);
    token_t name = p->cur;
    if (tok_is_ident_text(name, "packed")) {
      parser_advance(p);
      if (attrs.pack)
        parser_error(p, name, "duplicate pack attribute", NULL);
      attrs.pack = 1;
    } else if (tok_is_ident_text(name, "pack")) {
      if (attrs.pack)
        parser_error(p, name, "duplicate pack attribute", NULL);
      attrs.pack = parse_align_attr(p, "pack");
    } else if (tok_is_ident_text(name, "align")) {
      if (attrs.align)
        parser_error(p, name, "duplicate align attribute", NULL);
      attrs.align = parse_align_attr(p, "align");
    } else if (tok_is_ident_text(name, "repr")) {
      parser_advance(p);
      parser_expect(p, NY_T_LPAREN, "'(' after repr", "write '@repr(c)'");
      if (!tok_is_ident_text(p->cur, "c"))
        parser_error(p, p->cur, "unknown struct representation",
                     "the supported representation is '@repr(c)'");
      parser_advance(p);
      parser_expect(p, NY_T_RPAREN, "')' after repr", NULL);
      attrs.repr_c = true;
    } else {
      parser_error(p, name, "unknown struct attribute",
                   "struct attributes are @repr(c), @packed, @pack(N) and "
                   "@align(N)");
      parser_advance(p);
    }
    attrs.any = true;
  }
  const char *qualifier = NULL;
  token_t qual_tok = p->cur;
  if (tok_is_ident_text(p->cur, "linear") ||
      tok_is_ident_text(p->cur, "affine")) {
    qualifier = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
    parser_advance(p);
    /*
     * Resource ownership is tracked on ABI records only.
     */
    attrs.repr_c = true;
  }
  stmt_t *s = parse_struct_with_attrs(p, &attrs);
  if (s && qualifier) {
    if (s->kind == NY_S_LAYOUT)
      s->as.layout.resource_qualifier = qualifier;
    else
      parser_error(p, qual_tok, "resource qualifier requires a struct", NULL);
  }
  return s;
}

static stmt_t *parse_struct_with_attrs(parser_t *p,
                                       const ny_struct_attrs_t *attrs) {
  token_t tok = p->cur;
  bool is_layout = (tok.len == 6 && strncmp(tok.lexeme, "layout", 6) == 0);
  bool is_shape = (tok.len == 5 && strncmp(tok.lexeme, "shape", 5) == 0);
  if (is_layout)
    ny_diag_warning(tok, "'layout' is deprecated; write '@repr(c) struct'");
  if (is_shape)
    is_layout = true;
  if (attrs && attrs->repr_c)
    is_layout = true;
  if (tok.kind == NY_T_IDENT && is_shape) {
    parser_advance(p);
  } else {
    parser_expect(p, NY_T_STRUCT, is_layout ? "'layout'" : "'struct'", NULL);
  }
  const char *flavor = NULL;
  if (is_shape) {
    flavor = parser_intern(p, "shape", 5);
  } else if (is_layout && tok_is_ident_text(p->cur, "record")) {
    flavor = parser_intern(p, "record", 6);
    parser_advance(p);
  } else if (is_layout && tok_is_ident_text(p->cur, "shape")) {
    flavor = parser_intern(p, "shape", 5);
    parser_advance(p);
  }
  const char *name = parse_qualified_name(p);
  if (!name) {
    return NULL;
  }
  const char *composed_base = NULL;
  if (parser_match(p, NY_T_COLON)) {
    composed_base = parse_qualified_name(p);
  }
  stmt_t *s = stmt_new(p->arena, is_layout ? NY_S_LAYOUT : NY_S_STRUCT, tok);
  if (is_layout)
    s->as.layout.name = name;
  else
    s->as.struc.name = name;
  if (is_layout && p->cur.kind == NY_T_LPAREN) {
    parser_advance(p);
    while (p->cur.kind != NY_T_RPAREN && p->cur.kind != NY_T_EOF) {
      param_t pr = {0};
      if (!parse_param_type_first(p, &pr))
        break;
      if (parser_match(p, NY_T_ASSIGN))
        pr.def = p_parse_expr(p, 0);
      vec_push_arena(p->arena, &s->as.layout.deftype_params, pr);
      if (!parser_match(p, NY_T_COMMA))
        break;
      if (p->cur.kind == NY_T_RPAREN)
        break;
    }
    parser_expect(p, NY_T_RPAREN, "')' after deftype params", NULL);
  }
  size_t align_override = attrs ? attrs->align : 0;
  size_t pack = attrs ? attrs->pack : 0;
  layout_derive_list derives = {0};
  while (p->cur.kind == NY_T_IDENT) {
    if (p->cur.len == 5 && strncmp(p->cur.lexeme, "align", 5) == 0) {
      if (align_override != 0) {
        parser_error(p, p->cur, "duplicate align attribute", NULL);
        parser_advance(p);
        continue;
      }
      ny_diag_warning(p->cur, "postfix 'align(N)' is deprecated; write "
                              "'@align(N)' before 'struct'");
      align_override = parse_align_attr(p, "align");
      continue;
    }
    if (p->cur.len == 4 && strncmp(p->cur.lexeme, "pack", 4) == 0) {
      if (pack != 0) {
        parser_error(p, p->cur, "duplicate pack attribute", NULL);
        parser_advance(p);
        continue;
      }
      ny_diag_warning(p->cur, "postfix 'pack(N)' is deprecated; write "
                              "'@packed' or '@pack(N)' before 'struct'");
      pack = parse_align_attr(p, "pack");
      continue;
    }
    if (is_layout && p->cur.len == 6 &&
        strncmp(p->cur.lexeme, "derive", 6) == 0) {
      parser_advance(p);
      parser_expect(p, NY_T_LPAREN, "'(' after derive", NULL);
      while (p->cur.kind != NY_T_RPAREN && p->cur.kind != NY_T_EOF) {
        if (p->cur.kind != NY_T_IDENT) {
          parser_error(p, p->cur, "expected derive name", NULL);
          break;
        }
        vec_push_arena(p->arena, &derives,
                       arena_strndup(p->arena, p->cur.lexeme, p->cur.len));
        parser_advance(p);
        if (!parser_match(p, NY_T_COMMA))
          break;
      }
      parser_expect(p, NY_T_RPAREN, "')' after derive list", NULL);
      continue;
    }
    break;
  }
  if (is_layout) {
    s->as.layout.align_override = align_override;
    s->as.layout.pack = pack;
    s->as.layout.flavor = flavor;
  } else {
    s->as.struc.align_override = align_override;
    s->as.struc.pack = pack;
  }
  parser_expect(p, NY_T_LBRACE, "'{'", NULL);
  ny_layout_field_list *fields =
      is_layout ? &s->as.layout.fields : &s->as.struc.fields;
  ny_stmt_list *methods =
      is_layout ? &s->as.layout.methods : &s->as.struc.methods;
  const char *owner = is_layout ? s->as.layout.name : s->as.struc.name;
  const char *prev_impl_owner = p->current_impl_owner;
  p->current_impl_owner = owner;
  if (composed_base) {
    parser_ct_layout_meta *bmeta = parser_find_layout_meta(p, composed_base);
    if (bmeta) {
      for (size_t i = 0; i < bmeta->fields.len; i++) {
        vec_push_arena(p->arena, fields, bmeta->fields.data[i]);
      }
    }
  }
  while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF) {
    /*
     * Field layout attributes: `@align(N)` and `@offset(N)` before the
     * field type. Any other `@` starts an attached method.
     */
    int attr_align = 0;
    int attr_has_offset = 0;
    size_t attr_offset = 0;
    while (tok_is_field_layout_attr(p)) {
      parser_advance(p);
      if (p->cur.len == 5) {
        if (attr_align)
          parser_error(p, p->cur, "duplicate @align on field", NULL);
        attr_align = (int)parse_align_attr(p, "align");
      } else {
        if (attr_has_offset)
          parser_error(p, p->cur, "duplicate @offset on field", NULL);
        attr_offset = parse_offset_attr(p);
        attr_has_offset = 1;
      }
    }
    if (parser_match(p, NY_T_PLUS)) {
      const char *bname = parse_qualified_name(p);
      if (bname) {
        parser_ct_layout_meta *bmeta = parser_find_layout_meta(p, bname);
        if (bmeta) {
          for (size_t i = 0; i < bmeta->fields.len; i++) {
            vec_push_arena(p->arena, fields, bmeta->fields.data[i]);
          }
        }
      }
      parser_match(p, NY_T_COMMA);
      parser_match(p, NY_T_SEMI);
      continue;
    }
    if (p->cur.kind == NY_T_IDENT && p->cur.len == 8 &&
        strncmp(p->cur.lexeme, "operator", 8) == 0) {
      stmt_t *oper = parse_operator_stmt_with_left(p, owner, owner);
      if (oper)
        vec_push_arena(p->arena, methods, oper);
      parser_match(p, NY_T_COMMA);
      parser_match(p, NY_T_SEMI);
      continue;
    }
    if (p->cur.kind == NY_T_FN || p->cur.kind == NY_T_AT) {
      stmt_t *method = parse_attached_method(p, owner);
      if (method)
        vec_push_arena(p->arena, methods, method);
      parser_match(p, NY_T_COMMA);
      parser_match(p, NY_T_SEMI);
      continue;
    }
    /*
     * Array field: `[elem, size] name` (type-first, comma separator — `;` is
     * a comment in Nytrix). `size` is an integer literal or a def-bound
     * deftype param name.
     */
    if (p->cur.kind == NY_T_LBRACK) {
      parser_advance(p);
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "expected array element type after '['", NULL);
        break;
      }
      const char *elem = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
      parser_advance(p);
      parser_expect(p, NY_T_COMMA,
                    "',' between element type and size in array field",
                    "write '[byte, 32] data' or '[byte, n] data'");
      expr_t *arr_len = p_parse_expr(p, 0);
      parser_expect(p, NY_T_RBRACK, "']' after array field size", NULL);
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "expected field name after array type", NULL);
        break;
      }
      token_t field_tok = p->cur;
      const char *aname = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
      parser_advance(p);
      layout_field_t af = {.tok = field_tok,
                           .name = aname,
                           .type_name = elem,
                           .width = attr_align,
                           .is_array = 1,
                           .array_len = arr_len,
                           .has_offset = attr_has_offset,
                           .offset = attr_offset};
      vec_push_arena(p->arena, fields, af);
      if (p->cur.kind == NY_T_COMMA)
        parser_advance(p);
      continue;
    }
    if (p->cur.kind != NY_T_IDENT) {
      parser_error(p, p->cur, "expected field name",
                   "keywords cannot be used as field names");
      break;
    }
    const char *tname = parse_type_ref(p, "expected layout field type");
    if (!tname)
      break;
    parser_match(p, NY_T_COLON);
    /*
     * Retain the layout spelling `int *field` alongside canonical types.
     */
    size_t ptr_depth = 0;
    while (parser_match(p, NY_T_STAR))
      ptr_depth++;
    if (p->cur.kind != NY_T_IDENT) {
      parser_error(p, p->cur, "expected field name after type", NULL);
      break;
    }
    token_t field_tok = p->cur;
    const char *fname = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
    parser_advance(p);
    if (ptr_depth > 0) {
      size_t base_len = strlen(tname);
      char *ptr_tname = arena_alloc(p->arena, base_len + ptr_depth + 1);
      memset(ptr_tname, '*', ptr_depth);
      memcpy(ptr_tname + ptr_depth, tname, base_len);
      ptr_tname[base_len + ptr_depth] = '\0';
      tname = ptr_tname;
    }
    int field_align = attr_align;
    if (p->cur.kind == NY_T_IDENT && p->cur.len == 5 &&
        strncmp(p->cur.lexeme, "align", 5) == 0) {
      if (field_align)
        parser_error(p, p->cur, "duplicate align on field", NULL);
      ny_diag_warning(p->cur, "postfix field 'align(N)' is deprecated; write "
                              "'@align(N)' before the field type");
      field_align = (int)parse_align_attr(p, "align");
    }
    expr_t *default_value = NULL;
    const char *default_src = NULL;
    if (is_layout && parser_match(p, NY_T_ASSIGN)) {
      const char *start = p->cur.lexeme;
      default_value = p_parse_expr(p, 0);
      if (default_value && start && p->prev.lexeme) {
        const char *end = p->prev.lexeme + p->prev.len;
        if (end >= start)
          default_src = arena_strndup(p->arena, start, (size_t)(end - start));
      }
    }
    layout_field_t f_field = {.tok = field_tok,
                              .name = fname,
                              .type_name = tname,
                              .width = field_align,
                              .default_value = default_value,
                              .default_src = default_src,
                              .has_offset = attr_has_offset,
                              .offset = attr_offset};
    vec_push_arena(p->arena, fields, f_field);
    if (p->cur.kind == NY_T_COMMA)
      parser_advance(p);
  }
  p->current_impl_owner = prev_impl_owner;
  parser_expect(p, NY_T_RBRACE, "'}'", NULL);
  parser_register_layout_meta(p, owner, *fields);
  return layout_wrap_generated(p, s, &derives, flavor);
}

static stmt_t *parse_enum(parser_t *p) {
  token_t tok = p->cur;
  parser_expect(p, NY_T_ENUM, "'enum'", NULL);
  const char *name = parse_qualified_name(p);
  if (!name) {
    return NULL;
  }
  stmt_t *s = stmt_new(p->arena, NY_S_ENUM, tok);
  s->as.enu.name = name;
  if (parser_match(p, NY_T_LPAREN)) {
    s->as.enu.is_indexed_family = true;
    s->as.enu.index_param_tok = p->cur;
    const char *idx_type =
        parse_type_ref(p, "expected index parameter type in enum family");
    s->as.enu.index_param_name = idx_type;
    parser_expect(p, NY_T_RPAREN, "')' after enum index parameter", NULL);
  } else if (parser_match(p, NY_T_LT)) {
    while (p->cur.kind != NY_T_GT && p->cur.kind != NY_T_EOF) {
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "expected enum type parameter name", NULL);
        break;
      }
      token_t param_tok = p->cur;
      const char *param = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
      parser_advance(p);
      for (size_t i = 0; i < s->as.enu.type_params.len; i++) {
        if (strcmp(s->as.enu.type_params.data[i], param) == 0) {
          parser_error(p, tok, "duplicate enum type parameter", param);
          break;
        }
      }
      vec_push_arena(p->arena, &s->as.enu.type_params, param);
      vec_push_arena(p->arena, &s->as.enu.type_param_tokens, param_tok);
      if (!parser_match(p, NY_T_COMMA))
        break;
    }
    parser_expect(p, NY_T_GT, "'>' after enum type parameters", NULL);
  }
  parser_expect(p, NY_T_LBRACE, "'{'", NULL);
  while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF) {
    if (p->cur.kind != NY_T_IDENT) {
      parser_error(p, p->cur, "expected enum variant name", NULL);
      break;
    }
    stmt_enum_item_t item = {0};
    item.tok = p->cur;
    item.name = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
    parser_advance(p);
    if (parser_match(p, NY_T_LPAREN)) {
      while (p->cur.kind != NY_T_RPAREN && p->cur.kind != NY_T_EOF) {
        enum_field_t field = {0};
        field.tok = p->cur;
        /*
         * A function-typed payload is admitted here; whether the family stays
         * strictly positive in it is decided once every enum is known
         * (`ny_check_enum_positivity`), from the source text kept in
         * `type_src`, because aliases, mutual families, and parameterised
         * enums can each hide a negative occurrence.
         */
        const char *field_start = p->cur.lexeme;
        if (p->cur.kind == NY_T_FN) {
          const char *fn_type = parse_fn_type_text(p);
          if (!fn_type)
            break;
          field.type_name = "fnptr";
        } else {
          field.type_name =
              parse_type_ref(p, "expected enum payload field type");
        }
        if (field.type_name)
          field.type_src = parser_type_src_text(
              p, field_start, p->prev.lexeme + p->prev.len);

        parser_match(p, NY_T_COLON);
        if (p->cur.kind == NY_T_IDENT) {
          field.tok = p->cur;
          field.name = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
          parser_advance(p);
        } else {
          char auto_name[32];
          snprintf(auto_name, sizeof(auto_name), "_%zu", item.fields.len);
          field.name = arena_strndup(p->arena, auto_name, strlen(auto_name));
        }
        for (size_t i = 0; i < item.fields.len; i++) {
          if (strcmp(item.fields.data[i].name, field.name) == 0) {
            parser_error(p, tok, "duplicate enum payload field", field.name);
            break;
          }
        }
        vec_push_arena(p->arena, &item.fields, field);
        if (!parser_match(p, NY_T_COMMA))
          break;
      }
      parser_expect(p, NY_T_RPAREN, "')' after enum payload fields", NULL);
    }
    if (parser_match(p, NY_T_ASSIGN)) {
      if (item.fields.len > 0)
        parser_error(p, tok,
                     "payload enum variants cannot also have integer values",
                     item.name);
      item.value = p_parse_expr(p, 0);
    }
    if (tok_is_ident_text(p->cur, "where")) {
      token_t where_tok = p->cur;
      parser_advance(p);
      if (p->cur.kind != NY_T_IDENT) {
        parser_error(p, p->cur, "expected enum type parameter after 'where'",
                     "write 'Variant(...) where t is int'");
      } else {
        const char *param = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
        bool declared = false;
        for (size_t i = 0; i < s->as.enu.type_params.len; i++)
          if (strcmp(s->as.enu.type_params.data[i], param) == 0)
            declared = true;
        if (!declared)
          parser_error(p, p->cur,
                       "enum index constraint names an undeclared type "
                       "parameter",
                       param);
        item.index_constraint_param = param;
        item.index_constraint_tok = where_tok;
        parser_advance(p);
        if (!tok_is_ident_text(p->cur, "is")) {
          parser_error(p, p->cur,
                       "expected 'is' after enum index constraint parameter",
                       "write 'Variant(...) where t is int'");
        } else {
          parser_advance(p);
          /*
           * A type (`where t is int`) or a value index (`where n is 0`,
           * `where n is k + 1`).
           */
          const char *index;
          if (p->cur.kind == NY_T_NUMBER) {
            index = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
            parser_advance(p);
          } else {
            index = parse_type_ref(p, "expected enum index type after 'is'");
          }
          item.index_constraint_type =
              index ? parse_index_tail(p, index) : NULL;
        }
      }
    }
    vec_push_arena(p->arena, &s->as.enu.items, item);
    if (!parser_match(p, NY_T_COMMA))
      break;
  }
  parser_expect(p, NY_T_RBRACE, "'}'", NULL);
  return s;
}

static stmt_t *parse_refine_stmt(parser_t *p) {
  token_t tok = p->cur;
  parser_expect(p, NY_T_IDENT, "'refine'", NULL);
  const char *name = parse_qualified_name(p);
  if (!name)
    return NULL;
  if (p->cur.kind == NY_T_ASSIGN) {
    parser_advance(p);
  } else if (tok_is_ident_text(p->cur, "from")) {
    parser_advance(p);
  } else {
    parser_error(p, p->cur, "expected '=' or 'from' after refine name",
                 "write 'refine Even = int where (v) { ... }' or 'refine Even "
                 "from int where (v) { ... }'");
    return NULL;
  }
  const char *base_type =
      parse_type_ref(p, "expected base type after '=' or 'from'");
  if (!tok_is_ident_text(p->cur, "where")) {
    parser_error(p, p->cur, "expected 'where' after refine base type",
                 "write 'refine Even = int where (v) { v % 2 == 0 }'");
    return NULL;
  }
  parser_advance(p);
  parser_expect(p, NY_T_LPAREN, "'(' after where", NULL);
  const char *param = NULL;
  if (p->cur.kind != NY_T_IDENT) {
    parser_error(p, p->cur, "expected refinement predicate variable",
                 "write 'refine Even = int where (v) { v % 2 == 0 }'");
    return NULL;
  }
  param = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
  parser_advance(p);
  parser_expect(p, NY_T_RPAREN, "')' after predicate variable", NULL);
  parser_expect(p, NY_T_LBRACE, "'{' before refinement predicate", NULL);
  expr_t *predicate = p_parse_expr(p, 0);
  parser_match(p, NY_T_SEMI);
  parser_expect(p, NY_T_RBRACE, "'}' after refinement predicate", NULL);
  if (!base_type || !predicate)
    return NULL;
  stmt_t *s = stmt_new(p->arena, NY_S_REFINE, tok);
  s->as.refine.name = name;
  s->as.refine.base_type = base_type;
  s->as.refine.param = param;
  s->as.refine.predicate = predicate;
  return s;
}

static stmt_t *parse_trait(parser_t *p) {
  token_t tok = p->cur;
  parser_advance(p);
  const char *name = parse_qualified_name(p);
  if (!name)
    return NULL;
  parser_expect(p, NY_T_LBRACE, "'{' after trait name", NULL);
  stmt_t *s = stmt_new(p->arena, NY_S_TRAIT, tok);
  s->as.trait.name = name;
  while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF) {
    if (p->cur.kind != NY_T_FN && p->cur.kind != NY_T_AT) {
      parser_error(p, p->cur, "trait bodies only accept method signatures",
                   "example: trait Eq { fn eq(self value, self other) bool }");
      parser_sync_stmt_boundary(p);
      if (p->cur.kind == NY_T_RBRACE)
        break;
      continue;
    }
    stmt_t *method = parse_attached_method(p, NULL);
    if (method)
      vec_push_arena(p->arena, &s->as.trait.methods, method);
    parser_match(p, NY_T_COMMA);
    parser_match(p, NY_T_SEMI);
  }
  parser_expect(p, NY_T_RBRACE, "'}' after trait body", NULL);
  return s;
}

static stmt_t *parse_module(parser_t *p) {
  token_t tok = p->cur;
  parser_advance(p);
  char *owned_mod = parse_dotted_ident_owned(p, "expected module name",
                                             "expected identifier after '.'");
  if (!owned_mod)
    return NULL;
  char *mod_name = arena_strndup(p->arena, owned_mod, strlen(owned_mod));
  free(owned_mod);
  bool export_all = false;
  if (parser_match(p, NY_T_STAR)) {
    export_all = true;
  }
  if (tok_is_ident_text(p->cur, "generated"))
    return parse_generated_module(p, tok, mod_name, export_all);
  token_kind end_kind = NY_T_EOF;
  if (p->cur.kind == NY_T_LPAREN) {
    parser_advance(p);
    end_kind = NY_T_RPAREN;
  } else if (p->cur.kind == NY_T_LBRACE) {
    parser_advance(p);
    end_kind = NY_T_RBRACE;
  }
  parser_module_origin_scope_t prev_origin =
      parser_enter_module_origin(p, mod_name, &tok);
  stmt_t *mod_stmt = stmt_new(p->arena, NY_S_MODULE, tok);
  mod_stmt->as.module.name = mod_name;
  mod_stmt->as.module.path = p->filename;
  mod_stmt->as.module.export_all = export_all;
  bool file_level = (end_kind == NY_T_EOF || end_kind == NY_T_RPAREN);
  while (p->cur.kind != end_kind && p->cur.kind != NY_T_EOF) {
    if (file_level && end_kind == NY_T_EOF) {
      if (p->cur.filename && tok.filename &&
          strcmp(p->cur.filename, tok.filename) != 0) {
        break;
      }
      if (p->cur.kind == NY_T_MODULE) {
        break;
      }
      if (p->cur.kind == NY_T_RBRACE) {
        break;
      }
    }
    if (p->cur.kind == NY_T_IDENT) {
      if (tok_is_ident_text(p->cur, "export")) {
        stmt_t *ex = parse_module_profile_stmt(p, false);
        if (ex)
          vec_push_arena(p->arena, &mod_stmt->as.module.body, ex);
        continue;
      }
      if (tok_is_ident_text(p->cur, "internal")) {
        stmt_t *ex = parse_module_profile_stmt(p, true);
        if (ex)
          vec_push_arena(p->arena, &mod_stmt->as.module.body, ex);
        continue;
      }
      token_t next = parser_peek(p);
      bool is_export = false;
      if (next.kind == NY_T_COMMA || next.kind == end_kind)
        is_export = true;
      if (next.kind == NY_T_IDENT && end_kind == NY_T_RPAREN)
        is_export = true;
      if (is_export) {
        stmt_t *ex = stmt_new(p->arena, NY_S_EXPORT, p->cur);
        while (p->cur.kind == NY_T_IDENT) {
          char *ename = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
          vec_push_arena(p->arena, &ex->as.exprt.name_tokens, p->cur);
          vec_push_arena(p->arena, &ex->as.exprt.names, ename);
          vec_push_arena(p->arena, &ex->as.exprt.name_expansion_origins, NULL);
          parser_advance(p);
          if (parser_match(p, NY_T_COMMA)) {
          } else {
            if (p->cur.kind == NY_T_IDENT)
              continue;
            break;
          }
        }
        vec_push_arena(p->arena, &mod_stmt->as.module.body, ex);
        continue;
      }
    }
    parse_stmt_append_or_sync(p, &mod_stmt->as.module.body);
  }
  if (end_kind == NY_T_RPAREN) {
    parser_expect(p, NY_T_RPAREN, "')'", NULL);
    if (p->cur.kind == NY_T_LBRACE) {
      parser_advance(p);
      while (p->cur.kind != NY_T_RBRACE && p->cur.kind != NY_T_EOF) {
        parse_stmt_append_or_sync(p, &mod_stmt->as.module.body);
      }
      parser_expect(p, NY_T_RBRACE, "'}'", NULL);
    } else if (p->block_depth == 0) {
      end_kind = NY_T_EOF;
      file_level = true;
      while (p->cur.kind != end_kind && p->cur.kind != NY_T_EOF) {
        if (p->cur.filename && tok.filename &&
            strcmp(p->cur.filename, tok.filename) != 0) {
          break;
        }
        if (p->cur.kind == NY_T_MODULE) {
          break;
        }
        if (p->cur.kind == NY_T_RBRACE) {
          break;
        }
        parse_stmt_append_or_sync(p, &mod_stmt->as.module.body);
      }
    }
  } else if (end_kind == NY_T_RBRACE) {
    parser_expect(p, NY_T_RBRACE, "'}'", NULL);
    if (module_body_is_profile_header(mod_stmt)) {
      while (p->cur.kind != NY_T_EOF) {
        if (p->cur.filename && tok.filename &&
            strcmp(p->cur.filename, tok.filename) != 0) {
          break;
        }
        if (p->cur.kind == NY_T_MODULE) {
          break;
        }
        if (p->cur.kind == NY_T_RBRACE) {
          break;
        }
        parse_stmt_append_or_sync(p, &mod_stmt->as.module.body);
      }
    }
  }
  parser_leave_module_origin(p, prev_origin);
  mod_stmt->as.module.src_start = tok.lexeme;
  mod_stmt->as.module.src_end = p->prev.lexeme + p->prev.len;
  parser_register_module_meta(p, mod_stmt);
  return mod_stmt;
}

static attribute_t parse_attr(parser_t *p) {
  if (p->cur.kind < NY_T_IDENT || p->cur.kind > NY_T_ENUM) {
    parser_error(p, p->cur, "expected identifier after '@'", NULL);
    return (attribute_t){0};
  }
  attribute_t attr = {0};
  attr.tok = p->cur;
  attr.name = arena_strndup(p->arena, p->cur.lexeme, p->cur.len);
  parser_advance(p);
  if (parser_match(p, NY_T_LPAREN)) {
    while (p->cur.kind != NY_T_RPAREN && p->cur.kind != NY_T_EOF) {
      expr_t *e = p_parse_expr(p, 0);
      if (e)
        vec_push_arena(p->arena, &attr.args, e);
      if (!parser_match(p, NY_T_COMMA))
        break;
    }
    parser_expect(p, NY_T_RPAREN, "')' after attribute", NULL);
  }
  return attr;
}
