/*
 * Statement lowering: AST → NYIR. Translates let/mut bindings, blocks,
 * control flow, and expressions into SSA form.
 * References: Cooper & Torczon, Ch.7; Cytron et al. (TOPLAS 1991) §4–5.
 */
static bool ny_native_stmt_is_stdlib(const stmt_t *s) {
  return s && ny_is_stdlib_tok(s->tok);
}

static bool nyr_stmt_llvm_avx2_vec_enabled(void) {
  static int enabled = -1;
  if (enabled < 0) {
    const char *env = getenv("NYTRIX_NO_LLVM_AVX2_VEC");
    enabled = !(env && *env && strcmp(env, "0") != 0);
  }
  return enabled != 0;
}

static bool nyr_stmt_triple_is_x86_64(const char *triple) {
  if (!triple || !*triple)
    return false;
  return strncmp(triple, "x86_64", 6) == 0 ||
         strncmp(triple, "amd64", 5) == 0;
}

/* Optimizer options for a native compilation: AVX2 targets enable the
 * vector passes (loop/SLP/outer widening) that key off this flag. */
static unsigned nyr_stmt_ir_opt_options(const ny_options *opt) {
  if (!opt)
    return 0;
  nyr_target_request_t request = {0};
  ny_native_target_info_t target = {0};
  if (opt->native_backend == NY_NATIVE_BACKEND_LLVM) {
    if (!nyr_stmt_llvm_avx2_vec_enabled())
      return 0;
    if (!ny_options_target_request(opt, &request))
      return 0;
    const char *triple = request.target_triple;
    if (!triple || !*triple)
      triple = getenv("NYTRIX_HOST_TRIPLE");
    bool is_x86_64 = false;
    if (triple && *triple) {
      is_x86_64 = nyr_stmt_triple_is_x86_64(triple);
    } else {
#if defined(__x86_64__) || defined(_M_X64)
      is_x86_64 = true;
#endif
    }
    if (!is_x86_64)
      return 0;
    request.backend = NY_NATIVE_BACKEND_X86_64;
  } else if (opt->native_backend != NY_NATIVE_BACKEND_X86_64) {
    return 0;
  } else if (!ny_options_target_request(opt, &request)) {
    return 0;
  }
  if (!nyr_target_info_init(&target, &request) ||
      !(target.caps & NY_NATIVE_CAP_MACH_AVX2))
    return 0;
  return NYR_IR_OPT_AVX2_VECTORIZE |
         ((target.caps & NY_NATIVE_CAP_MACH_FMA) ? NYR_IR_OPT_FMA_FUSE : 0u);
}

static int nyr_normalize_return(nyr_builder_t *b, const expr_t *expr,
                                int value);
static bool numeric_init_call(const expr_t *e);
static bool nyr_register_defer(nyr_builder_t *b, const stmt_t *body);

/*
 * `mut any x = 0`: the declaration fixes dynamic storage, so an integer
 * initializer must not make stores decode their value as an integer (that
 * turns a dict or list into its raw address).  Module globals may be named
 * with or without their module prefix, so compare leaf names.
 */
/* The type annotation of a top-level variable, or NULL when it has none. */
static const char *nyr_global_declared_type(nyr_builder_t *b,
                                            const char *name) {
  const stmt_t *decl = nyr_find_top_level_var_stmt(b, name);
  if (!decl || decl->kind != NY_S_VAR || !name)
    return NULL;
  const char *leaf = strrchr(name, '.');
  leaf = leaf ? leaf + 1 : name;
  for (size_t i = 0; i < decl->as.var.names.len; ++i) {
    const char *candidate = decl->as.var.names.data[i];
    if (!candidate)
      continue;
    const char *cleaf = strrchr(candidate, '.');
    cleaf = cleaf ? cleaf + 1 : candidate;
    if (strcmp(cleaf, leaf) != 0)
      continue;
    const char *type =
        i < decl->as.var.types.len ? decl->as.var.types.data[i] : NULL;
    if (!type && decl->as.var.types.len == 1)
      type = decl->as.var.types.data[0];
    return type && *type ? type : NULL;
  }
  return NULL;
}

/* True when some reassignment of `name` inside `s` stores a value that is
 * not an integer (a container, string, float, or dynamic read). An untyped
 * `mut x = 0` takes a raw-int slot from its literal; such a later store
 * must not be decoded into it (a dict handle came back as an int). */
static bool nyr_stmt_declares_ident(const stmt_t *s, const char *name,
                                    int depth) {
  if (!s || depth > 64)
    return false;
  switch (s->kind) {
  case NY_S_VAR:
    if (s->as.var.is_decl)
      for (size_t i = 0; i < s->as.var.names.len; ++i)
        if (s->as.var.names.data[i] &&
            strcmp(s->as.var.names.data[i], name) == 0)
          return true;
    return false;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      if (nyr_stmt_declares_ident(s->as.block.body.data[i], name, depth + 1))
        return true;
    return false;
  case NY_S_IF:
    return nyr_stmt_declares_ident(s->as.iff.init, name, depth + 1) ||
           nyr_stmt_declares_ident(s->as.iff.conseq, name, depth + 1) ||
           nyr_stmt_declares_ident(s->as.iff.alt, name, depth + 1);
  case NY_S_WHILE:
    return nyr_stmt_declares_ident(s->as.whl.init, name, depth + 1) ||
           nyr_stmt_declares_ident(s->as.whl.body, name, depth + 1);
  case NY_S_FOR:
    return (s->as.fr.iter_var && strcmp(s->as.fr.iter_var, name) == 0) ||
           (s->as.fr.iter_index_var &&
            strcmp(s->as.fr.iter_index_var, name) == 0) ||
           nyr_stmt_declares_ident(s->as.fr.init, name, depth + 1) ||
           nyr_stmt_declares_ident(s->as.fr.body, name, depth + 1);
  case NY_S_TRY:
    return nyr_stmt_declares_ident(s->as.tr.body, name, depth + 1) ||
           nyr_stmt_declares_ident(s->as.tr.handler, name, depth + 1);
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len; ++i)
      if (nyr_stmt_declares_ident(s->as.match.arms.data[i].conseq, name,
                                  depth + 1))
        return true;
    return nyr_stmt_declares_ident(s->as.match.default_conseq, name,
                                   depth + 1);
  default:
    return false;
  }
}

/* `file` (when set) limits the walk to statements of that source file: a
 * root global is assigned only by its own module. */
static bool nyr_stmt_assigns_ident_non_int_in(nyr_builder_t *b,
                                              const stmt_t *s,
                                              const char *name, int depth,
                                              const char *file) {
  if (!s || !name || !*name || depth > 64)
    return false;
  if (file && s->tok.filename && strcmp(s->tok.filename, file) != 0)
    return false;
  switch (s->kind) {
  case NY_S_VAR:
    if (s->as.var.is_decl || s->as.var.is_destructure)
      return false;
    for (size_t i = 0; i < s->as.var.names.len; ++i) {
      if (!s->as.var.names.data[i] ||
          strcmp(s->as.var.names.data[i], name) != 0 ||
          i >= s->as.var.exprs.len)
        continue;
      const expr_t *rhs = s->as.var.exprs.data[i];
      if (!rhs)
        continue;
      if (rhs->kind == NY_E_DICT || rhs->kind == NY_E_LIST ||
          rhs->kind == NY_E_SET || rhs->kind == NY_E_TUPLE)
        return true;
      if (rhs->kind == NY_E_LITERAL)
        return rhs->as.literal.kind == NY_LIT_STR ||
               rhs->as.literal.kind == NY_LIT_FLOAT;
      /* Arithmetic and logic keep the integer domain (`k = k + 5`), even
       * when an operand is dynamic. Only a read that may produce any value
       * (call, member call, index, another binding) widens the slot. */
      if (rhs->kind == NY_E_BINARY || rhs->kind == NY_E_UNARY ||
          rhs->kind == NY_E_LOGICAL)
        continue;
      if (rhs->kind == NY_E_FSTRING)
        return true;
      /* Type queries resolve identifiers in the builder's current scope.
       * That is only this function's scope for a local scan, and even there
       * a bare name may not be bound yet: classify only expressions whose
       * type does not depend on a name lookup. */
      if (file || rhs->kind == NY_E_IDENT)
        continue;
      if (nyr_expr_is_dict(b, rhs) || nyr_expr_is_list(b, rhs) ||
          nyr_expr_is_cstr(b, rhs) || nyr_expr_is_f64(b, rhs))
        return true;
      /* A dynamic container read (`found = cache.get(k)`) may hold any
       * value. Only a function local widens on it: every reader of a local
       * follows its slot, while a global's readers in other functions keep
       * the literal's int view (`_d = max(1, n)` must stay raw). */
      if (!file && (rhs->kind == NY_E_INDEX ||
                    (rhs->kind == NY_E_MEMCALL && rhs->as.memcall.name &&
                     (strcmp(rhs->as.memcall.name, "get") == 0 ||
                      strcmp(rhs->as.memcall.name, "pop") == 0))) &&
          nyr_expr_is_any(b, rhs) && !nyr_expr_is_raw_dynamic_read(b, rhs))
        return true;
    }
    return false;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      if (nyr_stmt_assigns_ident_non_int_in(b, s->as.block.body.data[i], name,
                                         depth + 1, file))
        return true;
    return false;
  case NY_S_IF:
    return nyr_stmt_assigns_ident_non_int_in(b, s->as.iff.init, name, depth + 1, file) ||
           nyr_stmt_assigns_ident_non_int_in(b, s->as.iff.conseq, name, depth + 1, file) ||
           nyr_stmt_assigns_ident_non_int_in(b, s->as.iff.alt, name, depth + 1, file);
  case NY_S_GUARD:
    return nyr_stmt_assigns_ident_non_int_in(b, s->as.guard.fallback, name,
                                          depth + 1, file);
  case NY_S_WHILE:
    return nyr_stmt_assigns_ident_non_int_in(b, s->as.whl.body, name, depth + 1, file) ||
           nyr_stmt_assigns_ident_non_int_in(b, s->as.whl.update, name, depth + 1, file);
  case NY_S_FOR:
    return nyr_stmt_assigns_ident_non_int_in(b, s->as.fr.body, name, depth + 1, file) ||
           nyr_stmt_assigns_ident_non_int_in(b, s->as.fr.update, name, depth + 1, file);
  case NY_S_TRY:
    return nyr_stmt_assigns_ident_non_int_in(b, s->as.tr.body, name, depth + 1, file) ||
           nyr_stmt_assigns_ident_non_int_in(b, s->as.tr.handler, name, depth + 1, file);
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len; ++i)
      if (nyr_stmt_assigns_ident_non_int_in(b, s->as.match.arms.data[i].conseq,
                                         name, depth + 1, file))
        return true;
    return nyr_stmt_assigns_ident_non_int_in(b, s->as.match.default_conseq, name,
                                          depth + 1, file);
  case NY_S_FUNC:
    /* A parameter or local of the same name shadows the global. */
    for (size_t i = 0; i < s->as.fn.params.len; ++i)
      if (s->as.fn.params.data[i].name &&
          strcmp(s->as.fn.params.data[i].name, name) == 0)
        return false;
    if (nyr_stmt_declares_ident(s->as.fn.body, name, 0))
      return false;
    return nyr_stmt_assigns_ident_non_int_in(b, s->as.fn.body, name, depth + 1,
                                             file);
  case NY_S_MODULE:
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      if (nyr_stmt_assigns_ident_non_int_in(b, s->as.module.body.data[i], name,
                                         depth + 1, file))
        return true;
    return false;
  default:
    return false;
  }
}

/* Every statement of the program, function and module bodies included: a
 * root global may be reassigned anywhere. */
static bool nyr_stmt_assigns_ident_non_int(nyr_builder_t *b, const stmt_t *s,
                                           const char *name, int depth) {
  return nyr_stmt_assigns_ident_non_int_in(b, s, name, depth, NULL);
}

static bool nyr_program_assigns_ident_non_int(nyr_builder_t *b,
                                              const char *name,
                                              const char *file) {
  if (!b->prog)
    return false;
  for (size_t i = 0; i < b->prog->body.len; ++i)
    if (nyr_stmt_assigns_ident_non_int_in(b, b->prog->body.data[i], name, 0,
                                          file))
      return true;
  return false;
}

/* Untyped `mut g = 0` whose program also stores a non-int into it holds a
 * dynamic value: give it the `mut any` cell. Cached per declaration because
 * every global read asks. */
static bool nyr_global_untyped_int_widens(nyr_builder_t *b, const stmt_t *decl,
                                          size_t index, const char *leaf) {
  const expr_t *init =
      index < decl->as.var.exprs.len ? decl->as.var.exprs.data[index] : NULL;
  if (!decl->as.var.is_mut || !init || init->kind != NY_E_LITERAL ||
      init->as.literal.kind != NY_LIT_INT)
    return false;
  static _Thread_local struct {
    const program_t *prog;
    const stmt_t *decl[512];
    size_t index[512];
    unsigned char result[512];
  } cache;
  if (cache.prog != b->prog) {
    memset(&cache, 0, sizeof(cache));
    cache.prog = b->prog;
  }
  size_t h = (((uintptr_t)decl >> 4) ^ index * 31u) & 511u;
  for (size_t probe = 0; probe < 512; ++probe) {
    size_t at = (h + probe) & 511u;
    if (cache.decl[at] == decl && cache.index[at] == index)
      return cache.result[at] == 2;
    if (!cache.decl[at]) {
      /* Reserve the entry first: the scan's type queries can ask about this
       * same global again, and must see "not widened" instead of
       * recursing. */
      cache.decl[at] = decl;
      cache.index[at] = index;
      cache.result[at] = 1;
      bool widens = nyr_program_assigns_ident_non_int(b, leaf, decl->tok.filename);
      cache.result[at] = widens ? 2 : 1;
      return widens;
    }
  }
  return false;
}

static const char *nyr_global_symbol(const nyr_builder_t *b, const char *name);
static bool nyr_global_declared_any(nyr_builder_t *b, const char *name) {
  /* An imported module's binding is declared under its qualified name. The
   * bare spelling misses it (`mut any _c = 0` later holding a dict lost
   * every `_c[k] = v`), or finds another module's binding instead. */
  const char *symbol =
      name && !strchr(name, '.') ? nyr_global_symbol(b, name) : NULL;
  const stmt_t *decl =
      symbol && strchr(symbol, '.') ? nyr_find_top_level_var_stmt(b, symbol)
                                    : NULL;
  if (!decl)
    decl = nyr_find_top_level_var_stmt(b, name);
  if (!decl || decl->kind != NY_S_VAR || !name)
    return false;
  const char *leaf = strrchr(name, '.');
  leaf = leaf ? leaf + 1 : name;
  for (size_t i = 0; i < decl->as.var.names.len; ++i) {
    const char *candidate = decl->as.var.names.data[i];
    if (!candidate)
      continue;
    const char *cleaf = strrchr(candidate, '.');
    cleaf = cleaf ? cleaf + 1 : candidate;
    if (strcmp(cleaf, leaf) != 0)
      continue;
    const char *type =
        i < decl->as.var.types.len ? decl->as.var.types.data[i] : NULL;
    if (!type && decl->as.var.types.len == 1)
      type = decl->as.var.types.data[0];
    if (!type || !*type)
      return nyr_global_untyped_int_widens(b, decl, i, leaf);
    return strcmp(type, "any") == 0;
  }
  return false;
}

/* An untyped top-level global whose declaration is not initialized by a
 * literal (`mut _stride = _UBO_SIZE`, `mut _n = f()`) is a tagged cell:
 * readers only treat literal-initialized untyped globals as raw ints (see
 * nyr_ident_global_is_raw_int), so every store must tag integer payloads. */
static bool nyr_global_untyped_nonliteral(nyr_builder_t *b, const char *name) {
  const stmt_t *decl = name ? nyr_find_top_level_var_stmt(b, name) : NULL;
  if (!decl || decl->kind != NY_S_VAR)
    return false;
  const char *leaf = strrchr(name, '.');
  leaf = leaf ? leaf + 1 : name;
  for (size_t i = 0; i < decl->as.var.names.len; ++i) {
    const char *candidate = decl->as.var.names.data[i];
    if (!candidate)
      continue;
    const char *cleaf = strrchr(candidate, '.');
    cleaf = cleaf ? cleaf + 1 : candidate;
    if (strcmp(cleaf, leaf) != 0)
      continue;
    const char *type =
        i < decl->as.var.types.len ? decl->as.var.types.data[i] : NULL;
    if (type && *type)
      return false;
    const expr_t *init =
        i < decl->as.var.exprs.len ? decl->as.var.exprs.data[i] : NULL;
    return init && init->kind != NY_E_LITERAL;
  }
  return false;
}

/* A call to a user function with no declared return type: its result
 * reaches untyped globals through the tagged read ABI. Builtins and typed
 * callees (`i64buf_load`, `fn f() int`) keep their raw contract. */
static bool nyr_untyped_user_call(nyr_builder_t *b, const expr_t *call) {
  if (!call || call->kind != NY_E_CALL)
    return false;
  const stmt_t *callee = call->semantic.canonical_callee_stmt;
  if (!callee && call->as.call.callee &&
      call->as.call.callee->kind == NY_E_IDENT &&
      call->as.call.callee->as.ident.name)
    callee = nyr_find_user_function(b, call->as.call.callee->as.ident.name);
  return callee && callee->kind == NY_S_FUNC && !callee->as.fn.is_extern &&
         !callee->as.fn.link_name &&
         (!callee->as.fn.return_type || !*callee->as.fn.return_type) &&
         !ny_is_stdlib_tok(callee->tok);
}

static bool nyr_value_is_tagged_dynamic_call(const nyr_builder_t *b,
                                             int value) {
  if (!b || value < 0)
    return false;
  for (size_t i = b->nyir.len; i > 0; --i) {
    const nyr_inst_t *in = &b->nyir.data[i - 1];
    if (in->dst != value)
      continue;
    if (in->op != NYIR_CALL || !in->symbol)
      return false;
    if (in->scalar_class == NYIR_SCALAR_I64_TAGGED)
      return true;
    /* The ABI record decides first for recorded producers: a tagged-int,
     * tagged-value, or bigint-handle result is already in the dynamic-value
     * domain, while a raw/cstr/pointer/f64 result is a scalar.  Only an
     * unrecorded symbol (or a row without a result class) falls back to the
     * legacy rt_any_* / rt_tag name tests. */
    const ny_native_runtime_abi_decl_t *decl =
        ny_native_runtime_abi_decl(in->symbol);
    if (decl) {
      if (ny_native_runtime_abi_result_is_tagged_int(decl) ||
          ny_native_runtime_abi_result_is_tagged_value(decl) ||
          ny_native_runtime_abi_result_is_bigint(decl))
        return true;
      if (ny_native_runtime_abi_result_is_raw_int(decl) ||
          ny_native_runtime_abi_result_is_raw_word(decl) ||
          ny_native_runtime_abi_result_is_cstr(decl) ||
          ny_native_runtime_abi_result_is_pointer(decl) ||
          (decl->flags & NY_NATIVE_RUNTIME_ABI_RESULT_F64) != 0)
        return false;
    }
    const stmt_t *callee = nyr_find_user_function(b, in->symbol);
    if (callee &&
        ((callee->as.fn.return_type &&
          ny_native_type_name_is_any(callee->as.fn.return_type)) ||
         (callee->as.fn.return_semantic.resolved &&
          callee->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC)))
      return true;
    return strncmp(in->symbol, "rt_any_", 7) == 0 ||
           strcmp(in->symbol, "rt_tag") == 0;
  }
  return false;
}

/* Return-position scalar expressions are already in the native raw-i64 ABI.
 * This is deliberately structural rather than based on `expr_is_any`: a few
 * compatibility intrinsics (notably bshr/bshl) are declared as `any` for the
 * interpreter, while their native lowering returns a raw machine word.  If a
 * raw bitwise tree is classified through that broad declaration, the integer
 * return boundary calls rt_any_to_i64 on an already-raw result and halves odd
 * values. */
static bool numeric_init_call(const expr_t *e);

static bool nyr_expr_is_raw_scalar(const nyr_builder_t *b, const expr_t *expr,
                                   unsigned depth) {
  if (!b || !expr || depth > 24)
    return false;
  /* An unparameterized sequence index already produces a canonical tagged
   * value.  Its stale RAW_INT use-site fact must not make an implicit `any`
   * return tag it a second time after the lexical parameter leaves scope. */
  if (expr->kind == NY_E_INDEX &&
      nyr_expr_is_canonical_dynamic_value((nyr_builder_t *)b, expr))
    return false;
  /* These compatibility intrinsics are declared `any` for the interpreter,
   * but their native lowering uses the raw scalar ABI.  Resolve them before
   * the generic named-call path, which can find their broad stdlib wrapper
   * declaration and classify its return as tagged dynamic. */
  if (expr->kind == NY_E_CALL) {
    const char *leaf = nyr_early_leaf(expr);
    if (leaf && (strcmp(leaf, "bshr") == 0 || strcmp(leaf, "__shr") == 0))
      return true;
  }
  /*
   * A call through a lambda-valued binding follows the ABI of the synthetic
   * function native lowering actually emits, and unannotated lambdas are
   * marked TAGGED_DYNAMIC at collection.  Source-level inference can still
   * stamp the call site itself as RAW_INT from the specialized lambda type;
   * that stale site fact must not classify the tagged body result as a raw
   * scalar, or `def add = fn(x) { x + 1 }` compares its boxed result (85)
   * against 42 and every raw consumer misreads the value.  Compat intrinsics
   * below keep their raw classification because they have no synthetic
   * lambda fact to consult.
   */
  if (expr->kind == NY_E_CALL && expr->as.call.callee &&
      expr->as.call.callee->kind == NY_E_IDENT &&
      expr->as.call.callee->as.ident.name) {
    const nyr_local_t *callable_local =
        nyr_find_expr_local((nyr_builder_t *)b, expr->as.call.callee);
    const expr_t *callable =
        callable_local ? callable_local->callable_expr : NULL;
    if (!callable && !callable_local) {
      const expr_t *global =
          nyr_find_top_level_value(b, expr->as.call.callee->as.ident.name);
      if (global && (global->kind == NY_E_LAMBDA || global->kind == NY_E_FN))
        callable = global;
    }
    ny_native_lambda_entry_t *lambda =
        callable
            ? ny_native_lambda_find(ny_native_lambda_cache_for(b), callable)
            : NULL;
    if (lambda && lambda->fn && !lambda->fn->as.fn.return_type &&
        lambda->fn->as.fn.return_semantic.resolved &&
        lambda->fn->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC)
      return false;
    /* The same mismatch exists for an untyped user function whose inferred
     * return ABI is the canonical tagged value (for example
     * `fn apply(f, v) { f(v) }`): HM stamps the specialized call site as
     * RAW_INT while the body returns a tagged dynamic.  A local ALIAS to a
     * named function (`def fast_ref = fast_add`) resolves through the
     * alias's callable_name because the alias itself is not a function
     * declaration.  Only an explicitly declared return type may keep the
     * raw classification here, because compat intrinsics (`bshr`/`bshl`)
     * declare `any` yet return raw words. */
    const stmt_t *tagged_target = NULL;
    if (!lambda && callable_local && callable_local->callable_name)
      tagged_target = nyr_find_user_function(b, callable_local->callable_name);
    if (!tagged_target && !lambda && !callable_local) {
      const stmt_t *user_fn =
          nyr_find_user_function(b, expr->as.call.callee->as.ident.name);
      if (user_fn && user_fn->kind == NY_S_FUNC &&
          !user_fn->as.fn.return_type &&
          user_fn->as.fn.return_semantic.resolved &&
          user_fn->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC)
        return false;
    }
    if (tagged_target && tagged_target->kind == NY_S_FUNC &&
        !tagged_target->as.fn.return_type &&
        tagged_target->as.fn.return_semantic.resolved &&
        tagged_target->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC)
      return false;
  }
  /*
   * A dynamic lexical/local binding is the representation actually in use
   * inside the current function, so it outranks a resolved expression
   * annotation.  When an untyped parameter shares a name with a top-level
   * binding (`mut x = 5` before `fn sq(x) { x * x }`), inference can leave the
   * parameter's own identifier with the global's RAW_INT fact.  Trusting that
   * stale fact here drops the dynamic parameter to raw arithmetic and
   * multiplies the boxed payload word, so a dynamic binding wins first and
   * only other shapes fall back to the expression annotation below.
   */
  if (expr->kind == NY_E_IDENT && expr->as.ident.name) {
    const nyr_local_t *local =
        nyr_find_local((nyr_builder_t *)b, expr->as.ident.name);
    if (local && (nyr_expr_is_any((nyr_builder_t *)b, expr) ||
                  local->dyn_tag_slot >= 0 ||
                  local->semantic_rep == NY_SEM_REP_TAGGED_DYNAMIC))
      return false;
    /* Root bindings have physical module storage rather than a lexical slot.
     * Their identifier can retain a stale RAW_INT semantic fact even when
     * its initializer calls an untyped function whose body returns a tagged
     * dynamic value.  Use the initializer's call ABI before trusting that
     * refinement; otherwise comparisons load the boxed word and compare it
     * with an unboxed literal (`mut result = add(1, 2); result == 3`). */
    if (!local) {
      const stmt_t *global_decl =
          expr->tok.filename
              ? nyr_find_top_level_var_in_source_in_prog(
                    b, b->prog, expr->as.ident.name, expr->tok.filename)
              : NULL;
      if (!global_decl)
        global_decl =
            nyr_find_top_level_var_in_prog(b, b->prog, expr->as.ident.name);
      const expr_t *global =
          expr->tok.filename ? nyr_find_top_level_value_in_source(
                                   b, expr->as.ident.name, expr->tok.filename)
                             : nyr_find_top_level_value(b, expr->as.ident.name);
      if (!global)
        global = nyr_find_top_level_value(b, expr->as.ident.name);
      if (global && global != expr && global->kind == NY_E_CALL &&
          nyr_expr_is_any((nyr_builder_t *)b, global))
        return false;
    }
  }
  /* HM can refine a dynamic operation from its result type (for example
   * `x * 2` inside an untyped closure) even though native lowering still
   * dispatches through rt_any_* and therefore produces a tagged word.  The
   * physical producer wins over that stale scalar refinement at the return
   * boundary. */
  if (expr->kind == NY_E_BINARY && nyr_expr_is_any((nyr_builder_t *)b, expr)) {
    /* Dynamic modulo is evaluated by rt_any_mod, then explicitly unboxed
     * by arithmetic lowering because modulo feeds raw integer comparisons
     * and branches.  Preserve that physical result representation here so
     * `v % 2 == 0` compares raw scalars instead of sending the untagged
     * remainder through rt_any_eq. */
    if (expr->as.binary.op && strcmp(expr->as.binary.op, "%") == 0 &&
        !nyr_expr_is_f64((nyr_builder_t *)b, expr) &&
        !nyr_expr_is_f32((nyr_builder_t *)b, expr))
      return true;
    return false;
  }
  if (expr->kind == NY_E_TERNARY &&
      (nyr_expr_is_any((nyr_builder_t *)b, expr->as.ternary.true_expr) ||
       nyr_expr_is_any((nyr_builder_t *)b, expr->as.ternary.false_expr)))
    return false;
  /* Consult the call ABI before trusting HM's call-site value category.
   * Explicit integer returns are raw at the source function boundary, and
   * raw runtime bridges (including bshr) keep that representation through
   * native lowering even when their compatibility declarations say `any`. */
  if (expr->kind == NY_E_CALL) {
    const char *leaf = nyr_early_leaf(expr);
    if ((leaf && (strcmp(leaf, "bshr") == 0 || strcmp(leaf, "__shr") == 0)) ||
        nyr_expr_has_raw_int_abi(b, expr, 0))
      return true;
  }
  if (expr->semantic.resolved && expr->semantic.rep == NY_SEM_REP_RAW_INT)
    return true;
  if (expr->kind == NY_E_LITERAL)
    return expr->as.literal.kind == NY_LIT_INT && expr->tok.kind != NY_T_NIL;
  if (nyr_expr_is_raw_int(expr))
    return true;
  if (expr->kind == NY_E_IDENT && expr->as.ident.name) {
    const nyr_local_t *local =
        nyr_find_local((nyr_builder_t *)b, expr->as.ident.name);
    return local && !local->is_any && !local->is_list && !local->is_dict &&
           !local->is_cstr && !local->is_bytes && !local->is_bigint &&
           !local->is_f64 && !local->is_f32 && !local->is_bool &&
           (local->semantic_rep == NY_SEM_REP_RAW_INT ||
            ny_native_type_name_is_int(local->type_name));
  }
  if (expr->kind == NY_E_UNARY && expr->as.unary.op &&
      (strcmp(expr->as.unary.op, "+") == 0 ||
       strcmp(expr->as.unary.op, "-") == 0 ||
       strcmp(expr->as.unary.op, "~") == 0))
    return nyr_expr_is_raw_scalar(b, expr->as.unary.right, depth + 1);
  if (expr->kind != NY_E_BINARY || !expr->as.binary.op)
    return false;
  const char *op = expr->as.binary.op;
  if (strcmp(op, "+") != 0 && strcmp(op, "-") != 0 && strcmp(op, "*") != 0 &&
      strcmp(op, "/") != 0 && strcmp(op, "%") != 0 && strcmp(op, "&") != 0 &&
      strcmp(op, "|") != 0 && strcmp(op, "^") != 0 && strcmp(op, "<<") != 0 &&
      strcmp(op, ">>") != 0)
    return false;
  return nyr_expr_is_raw_scalar(b, expr->as.binary.left, depth + 1) &&
         nyr_expr_is_raw_scalar(b, expr->as.binary.right, depth + 1);
}

/* Return the expression a block contributes as its implicit value. Try/catch
 * joins are lowered as statements, so they do not pass through the ordinary
 * function-tail return normalizer. */
static const expr_t *nyr_stmt_tail_expr(const stmt_t *s) {
  if (!s)
    return NULL;
  if (s->kind == NY_S_EXPR)
    return s->as.expr.expr;
  if (s->kind != NY_S_BLOCK || s->as.block.body.len == 0)
    return NULL;
  const stmt_t *last = s->as.block.body.data[s->as.block.body.len - 1];
  return last && last->kind == NY_S_EXPR ? last->as.expr.expr : NULL;
}

/* Object, typed-buffer, string and pointer registers are already valid
 * dynamic words; rt_tag on them yields 2p+1, an integer. */
static bool nyr_value_is_heap_carrier(nyr_builder_t *b, int value) {
  if (!b || value < 0)
    return false;
  nyr_scalar_class_t c = nyr_value_scalar_class(b, value);
  return c == NYIR_SCALAR_OBJECT || c == NYIR_SCALAR_TYPED_BUFFER ||
         c == NYIR_SCALAR_STRING || c == NYIR_SCALAR_POINTER;
}

static int nyr_try_normalize_value(nyr_builder_t *b, const expr_t *expr,
                                   int value) {
  if (!b || value < 0 || !expr || !b->return_any)
    return value;
  int out = nyr_normalize_return(b, expr, value);
  if (out < 0)
    return out;
  /* Raw native accessors such as `.len` are memcalls and fall outside the
   * normal literal/binary/identifier return cases. Box scalar results once
   * before they enter an any-valued try/catch join. */
  if ((expr->kind == NY_E_MEMCALL || expr->kind == NY_E_MEMBER) &&
      !nyr_expr_is_any(b, expr) && !nyr_expr_is_cstr(b, expr) &&
      !nyr_expr_is_f64(b, expr) && !nyr_expr_is_f32(b, expr) &&
      !nyr_expr_is_list(b, expr) && !nyr_expr_is_dict(b, expr) &&
      !nyr_expr_is_bigint(b, expr) && !nyr_expr_is_bigfloat(b, expr))
    return nyr_emit_runtime_call(b, "rt_tag", out, -1, -1, 1, 0);
  return out;
}

typedef struct {
  const nyr_builder_t *builder;
  const char *name;
  bool escapes;
  bool counter;
  unsigned declarations;
} nyr_entry_binding_scan_t;

static bool nyr_entry_binding_expr(ny_visitor_t *visitor, expr_t *expr) {
  nyr_entry_binding_scan_t *scan = visitor->ctx;
  if ((expr->kind == NY_E_UNARY && expr->as.unary.op &&
       strcmp(expr->as.unary.op, "&") == 0 &&
       nyr_expr_uses_ident(scan->builder, expr->as.unary.right, scan->name)) ||
      ((expr->kind == NY_E_FN || expr->kind == NY_E_LAMBDA) &&
       nyr_expr_uses_ident(scan->builder, expr, scan->name)))
    scan->escapes = true;
  return !scan->escapes;
}

static bool nyr_entry_binding_stmt(ny_visitor_t *visitor, stmt_t *stmt) {
  nyr_entry_binding_scan_t *scan = visitor->ctx;
  if (scan->counter && stmt->kind == NY_S_VAR) {
    for (size_t i = 0; i < stmt->as.var.names.len; ++i) {
      const char *name = stmt->as.var.names.data[i];
      if (!name || strcmp(name, scan->name) != 0)
        continue;
      if (stmt->as.var.is_decl) {
        if (++scan->declarations != 1)
          scan->escapes = true;
        continue;
      }
      const expr_t *value =
          i < stmt->as.var.exprs.len ? stmt->as.var.exprs.data[i] : NULL;
      if (!value || value->kind != NY_E_BINARY || !value->as.binary.op ||
          strcmp(value->as.binary.op, "+") != 0 || !value->as.binary.left ||
          value->as.binary.left->kind != NY_E_IDENT ||
          !value->as.binary.left->as.ident.name ||
          strcmp(value->as.binary.left->as.ident.name, name) != 0 ||
          !value->as.binary.right ||
          value->as.binary.right->kind != NY_E_LITERAL ||
          value->as.binary.right->as.literal.kind != NY_LIT_INT ||
          value->as.binary.right->as.literal.as.i != 1)
        scan->escapes = true;
    }
  }
  return !scan->escapes && stmt->kind != NY_S_MODULE && stmt->kind != NY_S_FUNC;
}

static bool nyr_entry_binding_can_localize(const nyr_builder_t *b,
                                           const char *name, const char *symbol,
                                           const expr_t *init) {
  /* Bundle construction has finished collecting callees before it lowers
   * rt_main. Keep module storage and captured/address-taken bindings intact.
   * Localize before AST loop construction, rather than only after it, so the
   * existing reserve-once append transform can see private entry bindings. */
  if (!b->cache_owner || !b->profile_name ||
      strcmp(b->profile_name, "rt_main") != 0 || b->scope_depth != 0 ||
      (b->module_name && b->module_name[0]) || strchr(name, '.') || !init)
    return false;
  if (init->kind == NY_E_LIST) {
    if (init->as.list_like.len != 0)
      return false;
  } else if (init->kind != NY_E_LITERAL ||
             init->as.literal.kind != NY_LIT_INT ||
             init->tok.kind == NY_T_NIL || init->as.literal.as.i != 0) {
    return false;
  }
  bool counter = init->kind != NY_E_LIST;
  if (counter) {
    /* The early path only supplies induction slots to append-fill building.
     * Other scalars retain the existing post-lowering promotion policy. */
    bool has_list = false;
    for (size_t i = 0; i < b->local_count; ++i)
      has_list |= b->locals[i].is_list;
    if (!has_list)
      return false;
  }
  if (nyr_inline_callees_reference_symbol(symbol, NULL) ||
      (!counter && !ny_top_mut_scan(b, name, true)))
    return false;
  nyr_entry_binding_scan_t scan = {
      .builder = b, .name = name, .counter = counter};
  ny_visitor_t visitor = {.ctx = &scan,
                          .visit_expr_pre = nyr_entry_binding_expr,
                          .visit_stmt_pre = nyr_entry_binding_stmt};
  for (size_t i = 0; i < b->prog->body.len && !scan.escapes; ++i)
    ny_visit_stmt(&visitor, b->prog->body.data[i]);
  return !scan.escapes;
}

static const char *nyr_global_symbol(const nyr_builder_t *b, const char *name) {
  if (!b || !name)
    return NULL;
  const char *symbol = nyr_globaltab_name(name);
  /* An already module-qualified name (a stdlib module's own `mut` global
   * being initialized) is exact. A bare name inside a module must still try
   * the module's qualified spelling first: another module may own a bare
   * global of the same name. */
  if (symbol && strchr(name, '.'))
    return symbol;
  if (b->module_name && b->module_name[0]) {
    char qualified[512];
    int n =
        snprintf(qualified, sizeof(qualified), "%s.%s", b->module_name, name);
    if (n > 0 && (size_t)n < sizeof(qualified)) {
      symbol = nyr_globaltab_name(qualified);
      if (symbol)
        return symbol;
    }
  }
  /* A bare tail is ambiguous once stdlib modules are loaded: a user binding
   * such as `c` must not silently become core.counter.c.  The main
   * program has no namespace-qualified global to fall back to, so accept
   * only an exact registration there. */
  if (symbol)
    return symbol;
  if (b->profile_name && strcmp(b->profile_name, "rt_main") == 0 &&
      (!b->module_name || !b->module_name[0]))
    return nyr_find_imported_value((const nyr_builder_impl_t *)b, name)
               ? nyr_globaltab_name_tail(name)
               : NULL;
  /* The importing module's `use` list decides before the leaf-only lookup,
   * which is ambiguous when two modules own a global of this name. */
  symbol = nyr_imported_global_symbol((const nyr_builder_impl_t *)b, name);
  if (symbol)
    return symbol;
  symbol = nyr_globaltab_name_tail(name);
  if (symbol)
    return symbol;
  if (!b->current_fn_name)
    return NULL;
  const char *dot = strrchr(b->current_fn_name, '.');
  if (!dot || !dot[1])
    return NULL;
  char qualified[512];
  int n = snprintf(qualified, sizeof(qualified), "%.*s.%s",
                   (int)(dot - b->current_fn_name), b->current_fn_name, name);
  return n > 0 && (size_t)n < sizeof(qualified) ? nyr_globaltab_name(qualified)
                                                : NULL;
}
/* Find a function's containing module in one traversal.  The previous
 * implementation recursively searched a subtree and then searched the same
 * subtree again with `ny_native_stmt_contains_fn`; imported stdlib trees made
 * that quadratic and turned module lookup into the dominant native compile
 * cost. */
static bool ny_native_find_fn_module_in_stmt(const stmt_t *s, const stmt_t *fn,
                                             const char **module) {
  if (!s || !fn || !module)
    return false;
  if (s == fn)
    return true;
  const ny_stmt_list *body = NULL;
  switch (s->kind) {
  case NY_S_MODULE:
    body = &s->as.module.body;
    break;
  case NY_S_BLOCK:
    body = &s->as.block.body;
    break;
  case NY_S_IMPL:
    body = &s->as.impl.methods;
    break;
  case NY_S_LAYOUT:
    body = &s->as.layout.methods;
    break;
  case NY_S_STRUCT:
    body = &s->as.struc.methods;
    break;
  default:
    return false;
  }
  for (size_t i = 0; i < body->len; ++i) {
    if (!ny_native_find_fn_module_in_stmt(body->data[i], fn, module))
      continue;
    if (!*module && s->kind == NY_S_MODULE)
      *module = s->as.module.name;
    return true;
  }
  return false;
}

static const char *ny_native_fn_module(ny_native_fn_index_t *index,
                                       const program_t *prog,
                                       const stmt_t *fn) {
  if (!prog || !fn)
    return NULL;
  const char *module = NULL;
  bool indexed = ny_native_fn_cache_module(index, prog, fn, &module);
  if (indexed && module == (const char *)(uintptr_t)1)
    module = NULL;
  if (!indexed) {
    for (size_t i = 0; i < prog->body.len; ++i)
      if (ny_native_find_fn_module_in_stmt(prog->body.data[i], fn, &module) &&
          module)
        break;
    if (index && prog == index->functions.prog &&
        index->functions.module_slots_cap)
      ny_native_fn_extra_mod_put(index, fn, module);
  }
  if (module)
    return module;
  if (fn->kind == NY_S_FUNC && fn->as.fn.name) {
    const char *dot = strrchr(fn->as.fn.name, '.');
    if (dot && dot > fn->as.fn.name) {
      static char mod_buf[8][256];
      static size_t mod_idx = 0;
      size_t len = (size_t)(dot - fn->as.fn.name);
      if (len < sizeof(mod_buf[0])) {
        char *buf = mod_buf[mod_idx++ % 8];
        memcpy(buf, fn->as.fn.name, len);
        buf[len] = '\0';
        return buf;
      }
    }
  }
  return NULL;
}

static bool nyr_expr_uses_ident(const nyr_builder_t *b, const expr_t *e,
                                const char *name);
static bool nyr_stmt_uses_ident(const stmt_t *s, const char *name);

#define NY_NIR_SCAN_DESCEND(EXPR)             \
  do {                                        \
    if (nyr_expr_uses_ident(b, (EXPR), name)) \
      return true;                            \
  } while (0)

/*
 * Representation probe over the identifier walker: while active, every use of
 * the probed name records whether the semantic pass typed it as a tagged
 * dynamic value, and the walk continues instead of stopping at the first use.
 */
static _Thread_local int nyr_rep_probe_active;
static _Thread_local bool nyr_rep_probe_dynamic;
static _Thread_local bool nyr_rep_probe_unresolved;

static bool nyr_expr_uses_ident(const nyr_builder_t *b, const expr_t *e,
                                const char *name) {
  (void)b;
  if (!e || !name || !*name)
    return false;
  switch (e->kind) {
  case NY_E_IDENT:
    if (nyr_rep_probe_active) {
      if (e->as.ident.name && strcmp(e->as.ident.name, name) == 0) {
        if (!e->semantic.resolved)
          nyr_rep_probe_unresolved = true;
        else if (e->semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC)
          nyr_rep_probe_dynamic = true;
      }
      return false;
    }
    return e->as.ident.name && strcmp(e->as.ident.name, name) == 0;
  case NY_E_CALL:
    if (e->as.call.callee)
      NY_NIR_SCAN_DESCEND(e->as.call.callee);
    for (size_t i = 0; i < e->as.call.args.len; ++i)
      NY_NIR_SCAN_DESCEND(e->as.call.args.data[i].val);
    return false;
  case NY_E_MEMCALL:
    if (e->as.memcall.target)
      NY_NIR_SCAN_DESCEND(e->as.memcall.target);
    for (size_t i = 0; i < e->as.memcall.args.len; ++i)
      NY_NIR_SCAN_DESCEND(e->as.memcall.args.data[i].val);
    return false;
  case NY_E_MEMBER:
    if (e->as.member.target)
      NY_NIR_SCAN_DESCEND(e->as.member.target);
    return false;
  case NY_E_UNARY:
    NY_NIR_SCAN_DESCEND(e->as.unary.right);
    return false;
  case NY_E_BINARY:
    NY_NIR_SCAN_DESCEND(e->as.binary.left);
    NY_NIR_SCAN_DESCEND(e->as.binary.right);
    return false;
  case NY_E_LOGICAL:
    NY_NIR_SCAN_DESCEND(e->as.logical.left);
    NY_NIR_SCAN_DESCEND(e->as.logical.right);
    return false;
  case NY_E_TERNARY:
    NY_NIR_SCAN_DESCEND(e->as.ternary.cond);
    NY_NIR_SCAN_DESCEND(e->as.ternary.true_expr);
    NY_NIR_SCAN_DESCEND(e->as.ternary.false_expr);
    return false;
  case NY_E_LIST:
  case NY_E_TUPLE:
  case NY_E_SET:
    for (size_t i = 0; i < e->as.list_like.len; ++i)
      NY_NIR_SCAN_DESCEND(e->as.list_like.data[i]);
    return false;
  case NY_E_DICT:
    for (size_t i = 0; i < e->as.dict.pairs.len; ++i) {
      NY_NIR_SCAN_DESCEND(e->as.dict.pairs.data[i].key);
      NY_NIR_SCAN_DESCEND(e->as.dict.pairs.data[i].value);
    }
    return false;
  case NY_E_INDEX:
    NY_NIR_SCAN_DESCEND(e->as.index.target);
    NY_NIR_SCAN_DESCEND(e->as.index.start);
    NY_NIR_SCAN_DESCEND(e->as.index.stop);
    NY_NIR_SCAN_DESCEND(e->as.index.step);
    return false;
  case NY_E_FSTRING:
    for (size_t i = 0; i < e->as.fstring.parts.len; ++i)
      if (e->as.fstring.parts.data[i].kind == NY_FSP_EXPR)
        NY_NIR_SCAN_DESCEND(e->as.fstring.parts.data[i].as.e);
    return false;
  case NY_E_ASM:
    for (size_t i = 0; i < e->as.as_asm.args.len; ++i)
      NY_NIR_SCAN_DESCEND(e->as.as_asm.args.data[i]);
    return false;
  case NY_E_COMPTIME:
    return e->as.comptime_expr.body &&
           nyr_stmt_uses_ident(e->as.comptime_expr.body, name);
  case NY_E_MATCH:
    NY_NIR_SCAN_DESCEND(e->as.match.test);
    for (size_t i = 0; i < e->as.match.arms.len; ++i) {
      const match_arm_t *arm = &e->as.match.arms.data[i];
      for (size_t j = 0; j < arm->patterns.len; ++j)
        NY_NIR_SCAN_DESCEND(arm->patterns.data[j]);
      NY_NIR_SCAN_DESCEND(arm->guard);
      if (arm->conseq && nyr_stmt_uses_ident(arm->conseq, name))
        return true;
    }
    return e->as.match.default_conseq &&
           nyr_stmt_uses_ident(e->as.match.default_conseq, name);
  case NY_E_PTR_TYPE:
    NY_NIR_SCAN_DESCEND(e->as.ptr_type.target);
    return false;
  case NY_E_DEREF:
    NY_NIR_SCAN_DESCEND(e->as.deref.target);
    return false;
  case NY_E_SIZEOF:
    NY_NIR_SCAN_DESCEND(e->as.szof.target);
    return false;
  case NY_E_TRY:
    NY_NIR_SCAN_DESCEND(e->as.try_expr.target);
    return false;
  case NY_E_LAMBDA:
  case NY_E_FN:
    if (e->as.lambda.body)
      return nyr_stmt_uses_ident(e->as.lambda.body, name);
    return false;
  default:
    return false;
  }
}

static bool nyr_stmt_uses_ident(const stmt_t *s, const char *name) {
  if (!s)
    return false;
  switch (s->kind) {
  case NY_S_VAR:
    if (!s->as.var.is_decl)
      for (size_t i = 0; i < s->as.var.names.len; ++i)
        if (s->as.var.names.data[i] &&
            strcmp(s->as.var.names.data[i], name) == 0)
          return true;
    for (size_t i = 0; i < s->as.var.exprs.len; ++i)
      if (nyr_expr_uses_ident(NULL, s->as.var.exprs.data[i], name))
        return true;
    return false;
  case NY_S_EXPR:
    return nyr_expr_uses_ident(NULL, s->as.expr.expr, name);
  case NY_S_RETURN:
    if (s->as.ret.value)
      return nyr_expr_uses_ident(NULL, s->as.ret.value, name);
    return false;
  case NY_S_BLOCK:
    if (s->as.block.body.data)
      for (size_t i = 0; i < s->as.block.body.len; ++i)
        if (s->as.block.body.data[i] &&
            nyr_stmt_uses_ident(s->as.block.body.data[i], name))
          return true;
    return false;
  case NY_S_IF:
    return nyr_expr_uses_ident(NULL, s->as.iff.test, name) ||
           nyr_stmt_uses_ident(s->as.iff.init, name) ||
           nyr_stmt_uses_ident(s->as.iff.conseq, name) ||
           nyr_stmt_uses_ident(s->as.iff.alt, name);
  case NY_S_GUARD:
    return nyr_expr_uses_ident(NULL, s->as.guard.value, name) ||
           nyr_stmt_uses_ident(s->as.guard.fallback, name);
  case NY_S_WHILE:
    return nyr_stmt_uses_ident(s->as.whl.init, name) ||
           nyr_expr_uses_ident(NULL, s->as.whl.test, name) ||
           nyr_expr_uses_ident(NULL, s->as.whl.invariant, name) ||
           nyr_stmt_uses_ident(s->as.whl.body, name) ||
           nyr_stmt_uses_ident(s->as.whl.update, name);
  case NY_S_FOR:
    return nyr_expr_uses_ident(NULL, s->as.fr.iterable, name) ||
           nyr_expr_uses_ident(NULL, s->as.fr.cond, name) ||
           nyr_stmt_uses_ident(s->as.fr.init, name) ||
           nyr_stmt_uses_ident(s->as.fr.body, name) ||
           nyr_stmt_uses_ident(s->as.fr.update, name);
  case NY_S_TRY:
    return nyr_stmt_uses_ident(s->as.tr.body, name) ||
           nyr_stmt_uses_ident(s->as.tr.handler, name);
  case NY_S_DEFER:
    return nyr_stmt_uses_ident(s->as.de.body, name);
  case NY_S_MATCH:
    if (nyr_expr_uses_ident(NULL, s->as.match.test, name))
      return true;
    for (size_t i = 0; i < s->as.match.arms.len; ++i) {
      const match_arm_t *arm = &s->as.match.arms.data[i];
      for (size_t j = 0; j < arm->patterns.len; ++j)
        if (nyr_expr_uses_ident(NULL, arm->patterns.data[j], name))
          return true;
      if (nyr_expr_uses_ident(NULL, arm->guard, name) ||
          nyr_stmt_uses_ident(arm->conseq, name))
        return true;
    }
    return nyr_stmt_uses_ident(s->as.match.default_conseq, name);
  default:
    return false;
  }
}

static bool nyr_stmt_assigns_ident(const stmt_t *s, const char *name) {
  if (!s || !name || !*name)
    return false;
  switch (s->kind) {
  case NY_S_VAR:
    if (!s->as.var.is_decl)
      for (size_t i = 0; i < s->as.var.names.len; ++i)
        if (s->as.var.names.data[i] &&
            strcmp(s->as.var.names.data[i], name) == 0)
          return true;
    return false;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      if (nyr_stmt_assigns_ident(s->as.block.body.data[i], name))
        return true;
    return false;
  case NY_S_IF:
    return nyr_stmt_assigns_ident(s->as.iff.init, name) ||
           nyr_stmt_assigns_ident(s->as.iff.conseq, name) ||
           nyr_stmt_assigns_ident(s->as.iff.alt, name);
  case NY_S_GUARD:
    return nyr_stmt_assigns_ident(s->as.guard.fallback, name);
  case NY_S_WHILE:
    return nyr_stmt_assigns_ident(s->as.whl.init, name) ||
           nyr_stmt_assigns_ident(s->as.whl.body, name) ||
           nyr_stmt_assigns_ident(s->as.whl.update, name);
  case NY_S_FOR:
    return nyr_stmt_assigns_ident(s->as.fr.init, name) ||
           nyr_stmt_assigns_ident(s->as.fr.body, name) ||
           nyr_stmt_assigns_ident(s->as.fr.update, name);
  case NY_S_TRY:
    return nyr_stmt_assigns_ident(s->as.tr.body, name) ||
           nyr_stmt_assigns_ident(s->as.tr.handler, name);
  case NY_S_DEFER:
    return nyr_stmt_assigns_ident(s->as.de.body, name);
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len; ++i)
      if (nyr_stmt_assigns_ident(s->as.match.arms.data[i].conseq, name))
        return true;
    return nyr_stmt_assigns_ident(s->as.match.default_conseq, name);
  default:
    return false;
  }
}

typedef struct {
  const stmt_t *fn;
  bool found;
} nyr_proves_shadow_scan_t;

/*
 * Return-expression folding runs after the function's lowering scope has
 * been restored. Do not resolve a parameter or local through the flattened
 * program's top-level symbol table: a same-named global may have an
 * unrelated constant value.
 */
static bool nyr_proves_shadow_expr_pre(ny_visitor_t *visitor, expr_t *expr) {
  nyr_proves_shadow_scan_t *scan =
      visitor ? (nyr_proves_shadow_scan_t *)visitor->ctx : NULL;
  if (!scan || !scan->fn || scan->fn->kind != NY_S_FUNC || !expr ||
      expr->kind != NY_E_IDENT || !expr->as.ident.name)
    return true;
  const char *name = expr->as.ident.name;
  for (size_t i = 0; i < scan->fn->as.fn.params.len; ++i) {
    const char *param = scan->fn->as.fn.params.data[i].name;
    if (param && strcmp(param, name) == 0) {
      scan->found = true;
      return true;
    }
  }
  scan->found = nyr_stmt_declares_ident(scan->fn->as.fn.body, name, 0);
  return true;
}

static bool nyr_proves_return_has_local_name(const stmt_t *fn,
                                             const expr_t *ret) {
  if (!fn || fn->kind != NY_S_FUNC || !ret)
    return false;
  nyr_proves_shadow_scan_t scan = {.fn = fn};
  ny_visitor_t visitor = {.ctx = &scan,
                          .visit_expr_pre = nyr_proves_shadow_expr_pre};
  ny_visit_expr(&visitor, (expr_t *)ret);
  return scan.found;
}

#undef NY_NIR_SCAN_DESCEND

/*
 * Check that `e` is a string literal whose raw byte length matches C strlen()
 * (no embedded NUL bytes) and fits in int64_t.
 */
static bool nyr_str_lit_cstr_len_ok(const expr_t *e, int64_t *len_out) {
  if (!e || e->kind != NY_E_LITERAL || e->as.literal.kind != NY_LIT_STR ||
      e->as.literal.as.s.len > INT64_MAX)
    return false;
  size_t len = e->as.literal.as.s.len;
  const char *data = e->as.literal.as.s.data;
  if (len > 0 && (!data || memchr(data, '\0', len) != NULL))
    return false;
  if (len_out)
    *len_out = (int64_t)len;
  return true;
}

/* A constant list literal holding a bool is interned with NY_TBUF_TAG_BOOL in
 * 24-byte descriptor slots, so its binding must not take the elem-8 scalar
 * facts its inferred `list<bool>` type would otherwise give it. */
static bool nyr_list_literal_has_bool(const expr_t *e) {
  if (!e || e->kind != NY_E_LIST)
    return false;
  for (size_t i = 0; i < e->as.list_like.len; ++i) {
    const expr_t *el = e->as.list_like.data[i];
    if (el && el->kind == NY_E_LITERAL &&
        (el->as.literal.kind == NY_LIT_BOOL || el->tok.kind == NY_T_NIL))
      return true;
  }
  return false;
}

static bool nyr_lower_var(nyr_builder_t *b, const stmt_t *s) {
  const stmt_var_t *v = &s->as.var;
  if (v->is_destructure) {
    /*
     * A literal sequence has no observable container identity: lower its
     * elements once, left-to-right, through the ordinary binding path. This
     * also preserves each element's inferred scalar/container ABI instead
     * of forcing every destructured value through a dynamic index accessor.
     */
    const expr_t *source = v->exprs.len == 1 ? v->exprs.data[0] : NULL;
    if (source && (source->kind == NY_E_LIST || source->kind == NY_E_TUPLE) &&
        source->as.list_like.len == v->names.len) {
      stmt_t expanded = *s;
      expanded.as.var = *v;
      expr_t **elements = (expr_t **)alloca(sizeof(*elements) * v->names.len);
      for (size_t i = 0; i < v->names.len; ++i)
        elements[i] = source->as.list_like.data[i];
      expanded.as.var.is_destructure = false;
      expanded.as.var.exprs.data = elements;
      expanded.as.var.exprs.len = v->names.len;
      expanded.as.var.exprs.cap = v->names.len;
      return nyr_lower_var(b, &expanded);
    }
    return nyr_fail(
        b, "native NYIR lower: only simple def/mut bindings are supported");
  }
  /* `mut x = 0` followed by `x = cache.get(k)` (or a dict, list or
   * string): the untyped int literal would give the slot a raw-int ABI and
   * the later store would decode the handle into an integer. Such a slot
   * must hold any value, so lower the declaration as `mut any x = 0`. */
  if (v->is_decl && v->is_mut && (b->current_fn_body || b->prog)) {
    bool widen = false;
    const char **types = NULL;
    for (size_t i = 0; i < v->names.len; ++i) {
      bool untyped = i >= v->types.len || !v->types.data[i] ||
                     !v->types.data[i][0];
      const expr_t *init = i < v->exprs.len ? v->exprs.data[i] : NULL;
      if (!untyped || !init || init->kind != NY_E_LITERAL ||
          init->as.literal.kind != NY_LIT_INT || !v->names.data[i] ||
          !(b->current_fn_body
                ? nyr_stmt_assigns_ident_non_int(b, b->current_fn_body,
                                                 v->names.data[i], 0)
                : nyr_program_assigns_ident_non_int(b, v->names.data[i], s->tok.filename)))
        continue;
      if (!types) {
        types = (const char **)alloca(sizeof(*types) * v->names.len);
        for (size_t j = 0; j < v->names.len; ++j)
          types[j] = j < v->types.len ? v->types.data[j] : NULL;
      }
      types[i] = "any";
      widen = true;
    }
    if (widen) {
      stmt_t expanded = *s;
      expanded.as.var = *v;
      expanded.as.var.types.data = types;
      expanded.as.var.types.len = v->names.len;
      expanded.as.var.types.cap = v->names.len;
      return nyr_lower_var(b, &expanded);
    }
  }
  if (v->is_del) {
    for (size_t i = 0; i < v->names.len; ++i) {
      const char *name = v->names.data[i];
      if (!name || strcmp(name, "_") == 0)
        continue;
      int nil = nyr_emit_const(b, 0);
      if (nil < 0)
        return false;
      nyr_local_t *local = nyr_find_local(b, name);
      if (local) {
        if (!nyr_store_local_value(b, local->slot, nil))
          return false;
        b->last_value = nil;
        continue;
      }
      const char *sym = nyr_global_symbol(b, name);
      if (sym) {
        int addr = nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_ADDR_SYMBOL,
                                                      .dst = -1,
                                                      .a = -1,
                                                      .b = -1,
                                                      .imm = 0,
                                                      .symbol = sym});
        if (addr < 0 || !nyr_emit_store_i64(b, addr, nil))
          return false;
        b->last_value = nil;
        continue;
      }
      nyr_fail(b, "native NYIR lower: cannot del unbound local '%s'", name);
      return false;
    }
    return true;
  }
  int *pre_vals = NULL;
  if (v->names.len > 1) {
    pre_vals = (int *)alloca(sizeof(int) * v->names.len);
    for (size_t i = 0; i < v->names.len; ++i) {
      if (i < v->exprs.len && v->exprs.data[i]) {
        pre_vals[i] = nyr_lower_expr(b, v->exprs.data[i]);
        if (pre_vals[i] < 0)
          return false;
        /*
         * Sequential binding: if a later initializer references this name
         * (for example `def p, k = its.get(i), p.get(0)`), bind and store it
         * now so that reference resolves as a local instead of a bogus named
         * data symbol.
         */
        for (size_t j = i + 1;
             v->is_decl && j < v->names.len && j < v->exprs.len; ++j) {
          if (v->exprs.data[j] &&
              nyr_expr_uses_ident(b, v->exprs.data[j], v->names.data[i])) {
            nyr_local_t *dep = nyr_bind_local(b, v->names.data[i]);
            if (dep && !nyr_store_local_value(b, dep->slot, pre_vals[i]))
              return false;
            break;
          }
        }
      } else {
        pre_vals[i] = -1;
      }
    }
  }
  for (size_t i = 0; i < v->names.len; ++i) {
    const char *name = v->names.data[i];
    if (!name)
      continue;
    if (strcmp(name, "_") == 0) {
      /* `_ = f()` discards the value, not the call: still evaluate it.
       * Skipping it silently dropped side effects such as
       * `_ = _ensure_line_pipeline()`, so Vulkan line drawing never got a
       * pipeline. Multi-binding initializers were already evaluated. */
      if (!pre_vals && i < v->exprs.len && v->exprs.data[i] &&
          nyr_lower_expr(b, v->exprs.data[i]) < 0)
        return false;
      continue;
    }
    if (i >= v->exprs.len || !v->exprs.data[i])
      return nyr_fail(b, "native NYIR lower: local '%s' needs an initializer",
                      name);
    if (i < v->types.len && v->types.data[i]) {
      const char *decl_type = v->types.data[i];
      if (!nyr_check_refine_obligation(b, s->tok, decl_type,
                                       (expr_t *)v->exprs.data[i]))
        return false;
    }
    /* The native lowering path must preserve the source linter contract too.
     * Its compact local table otherwise bypasses scope_bind(), so nested
     * declarations could silently lose W2002 under --warn-all. */
    if (v->is_decl && b->scope_depth > 0 && nyr_find_local(b, name) &&
        ny_diag_should_emit("shadow_local", s->tok, name)) {
      ny_diag_warning_code(s->tok, 2002,
                           "declaration of %s'%s'%s shadows a previous local",
                           clr(NY_CLR_BOLD), name, clr(NY_CLR_RESET));
      ny_diag_hint("this may hide the outer variable — use a different name if "
                   "unintended");
    }
    const expr_t *global_init = v->exprs.data[i];
    const char *global_symbol = NULL;
    /* Top-level bindings are module storage, including mutable bindings.
     * Functions and the entry point must observe the same cell; treating a
     * root `mut` as an entry-frame local disconnects its initializer from
     * accesses emitted in functions and from deferred cleanup. */
    if (!nyr_find_local(b, name) &&
        (!v->is_decl || (b->scope_depth == 0 && b->profile_name &&
                         strcmp(b->profile_name, "rt_main") == 0)))
      global_symbol = nyr_global_symbol(b, name);
    const char *entry_type = i < v->types.len ? v->types.data[i] : NULL;
    if (global_symbol && v->is_decl && v->is_mut &&
        !ny_native_stmt_is_stdlib(s) &&
        (!entry_type || ny_native_type_name_is_int(entry_type) ||
         ny_native_type_name_is_list(entry_type)) &&
        nyr_entry_binding_can_localize(b, name, global_symbol, global_init))
      global_symbol = NULL;
    if (global_symbol) {
      bool typed_global_list =
          i < v->types.len && v->types.data[i] &&
          ny_native_type_name_is_list(v->types.data[i]) &&
          !ny_native_type_name_is_dyn_list(v->types.data[i]);
      int value;
      if (!pre_vals && typed_global_list && global_init &&
          global_init->kind == NY_E_CALL && global_init->as.call.callee &&
          global_init->as.call.callee->kind == NY_E_IDENT &&
          global_init->as.call.callee->as.ident.name &&
          (strcmp(global_init->as.call.callee->as.ident.name, "list") == 0 ||
           strcmp(global_init->as.call.callee->as.ident.name, "core.list") ==
               0) &&
          global_init->as.call.args.len == 1 &&
          !global_init->as.call.args.data[0].name) {
        /* `mut list<int> xs = list(n)` as a global: emit rt_list_new_sized
         * so indexed stores at 0..n-1 succeed immediately. */
        int arg = nyr_lower_int_value(b, global_init->as.call.args.data[0].val);
        value = arg < 0 ? -1
                        : nyr_emit_runtime_call(b, "rt_list_new_sized", arg, -1,
                                                -1, 1, 0);
      } else {
        value = pre_vals ? pre_vals[i] : nyr_lower_expr(b, global_init);
      }
      /* For a reassignment the cell's ABI comes from its declaration, not
       * from a type the checker attached to this assignment: `_d = max(1, n)`
       * carried an inferred `any` and was stored tagged into a raw cell. */
      bool global_decl_any =
          v->is_decl ? (i < v->types.len && v->types.data[i] &&
                        ny_native_type_name_is_any(v->types.data[i]))
                     : (nyr_global_declared_any(b, name) ||
                        (global_symbol &&
                         nyr_global_declared_any(b, global_symbol)));
      bool raw_bitwise_initializer =
          nyr_raw_bitwise_expression(b, global_init, 0);
      bool global_init_tagged_call = false;
      if (global_init && global_init->kind == NY_E_CALL) {
        const stmt_t *callee = global_init->semantic.canonical_callee_stmt;
        if (!callee && global_init->as.call.callee &&
            global_init->as.call.callee->kind == NY_E_IDENT &&
            global_init->as.call.callee->as.ident.name)
          callee = nyr_find_user_function(
              b, global_init->as.call.callee->as.ident.name);
        global_init_tagged_call =
            callee &&
            ((callee->as.fn.return_type &&
              ny_native_type_name_is_any(callee->as.fn.return_type)) ||
             (callee->as.fn.return_semantic.resolved &&
              callee->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC));
      }
      /* The source wrapper for bor/band/bxor has an `any` signature, while
       * native lowering deliberately returns a raw integer. Do not trust the
       * wrapper declaration as evidence that the produced word is tagged. */
      if (raw_bitwise_initializer)
        global_init_tagged_call = false;
      /* Compatibility bitwise primitives return raw integer payloads even
       * though their public wrapper type is `any`.  When such a value
       * initializes an explicitly dynamic global, store the canonical tagged
       * Ny value so later generic reads do not decode the raw integer again. */
      bool inferred_dynamic_global =
          raw_bitwise_initializer &&
          (i >= v->types.len || !v->types.data[i] || global_decl_any);
      /* Readers treat an untyped global as a raw int cell only when its
       * declaration is initialized by a literal (nyr_ident_global_is_raw_int).
       * Any other untyped declaration (`mut _h = _K + 1`, `mut _i = f()`) is
       * a tagged cell, so its initializer must be tagged too; storing the raw
       * word read back as 256 for 513 (Vulkan UBO stride nil -> GL fallback).
       * NYTRIX_NO_UNTYPED_GLOBAL_TAG restores the old raw store. */
      static int untyped_global_tag = -1;
      if (untyped_global_tag < 0)
        untyped_global_tag = getenv("NYTRIX_NO_UNTYPED_GLOBAL_TAG") ? 0 : 1;
      /* Module globals only: the main script's own top-level cells keep the
       * entry's raw/inferred ABI (tagging `mut acc = (a * k + b) % m` there
       * printed 131073 for 65536). */
      bool module_scope_global =
          (b->module_name && *b->module_name) || ny_native_stmt_is_stdlib(s) ||
          (global_symbol && strchr(global_symbol, '.') != NULL);
      bool untyped_nonliteral_decl =
          untyped_global_tag && module_scope_global &&
          (v->is_decl
               ? ((i >= v->types.len || !v->types.data[i] ||
                   !*v->types.data[i]) &&
                  global_init && global_init->kind != NY_E_LITERAL)
               : (global_symbol
                      /* The qualified cell decides; a bare-name lookup can
                       * hit an unrelated same-named binding elsewhere. */
                      ? nyr_global_untyped_nonliteral(b, global_symbol)
                      : nyr_global_untyped_nonliteral(b, name)));
      /* Keep the store in step with nyr_load_global_scalar: an untyped
       * global whose non-literal initializer is not a proven raw integer is
       * read as a tagged word, so a raw producer (`mut v = helper_val()`
       * from an untyped file module) must be tagged here (123 read as 61). */
      if (value >= 0 && untyped_global_tag && v->is_decl && global_symbol &&
          (i >= v->types.len || !v->types.data[i] || !*v->types.data[i]) &&
          global_init && global_init->kind == NY_E_CALL &&
          nyr_untyped_user_call(b, global_init) &&
          !nyr_expr_is_raw_int(global_init) &&
          !nyr_expr_is_bool(b, global_init) &&
          !nyr_expr_is_f64(b, global_init) &&
          !nyr_expr_is_f32(b, global_init) &&
          nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_RAW) {
        value = nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1,
                                      NYIR_SCALAR_I64_TAGGED);
      } else if (value >= 0 &&
          (global_decl_any || inferred_dynamic_global ||
           untyped_nonliteral_decl) &&
          global_init && !global_init_tagged_call &&
          global_init->tok.kind != NY_T_NIL &&
          !nyr_value_is_tagged_dynamic_call(b, value) &&
          nyr_value_scalar_class(b, value) != NYIR_SCALAR_I64_TAGGED &&
          /* Heap carriers (dict objects, typed lists, strings, pointers)
           * are already valid dynamic values; integer-boxing them stored
           * 2p+1, so `mut any x = dict(8)` was never a dict. */
          nyr_value_scalar_class(b, value) != NYIR_SCALAR_OBJECT &&
          nyr_value_scalar_class(b, value) != NYIR_SCALAR_TYPED_BUFFER &&
          nyr_value_scalar_class(b, value) != NYIR_SCALAR_STRING &&
          nyr_value_scalar_class(b, value) != NYIR_SCALAR_POINTER &&
          !nyr_expr_is_dict(b, global_init) &&
          /* An `any`-typed initializer is usually already tagged, but the
           * emitter can decode a dynamic operand and leave a raw sum:
           * `k = k + 5` on a `mut any k` stored raw 5 (read back as 2). */
          /* The emitter's own raw-arithmetic fact is the only proof: some
           * producers keep a raw class label on an already tagged word. */
          (!nyr_expr_is_any(b, global_init) ||
           (b->last_arith_raw && b->last_arith_expr == global_init)) &&
          !nyr_expr_is_f64(b, global_init) &&
          !nyr_expr_is_f32(b, global_init) &&
          !nyr_expr_is_bool(b, global_init) &&
          !nyr_expr_is_cstr(b, global_init) &&
          !nyr_expr_is_bytes(b, global_init) &&
          !nyr_expr_is_ptr(b, global_init))
        value = nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1,
                                      NYIR_SCALAR_I64_TAGGED);
      /* A float result stored into a dynamic cell must be boxed: the raw
       * IEEE bits read back as an unrelated word (`k = k + 1` with
       * `mut any k = 1.5` printed 0). */
      if (value >= 0 && (global_decl_any || untyped_nonliteral_decl) &&
          (nyr_value_scalar_class(b, value) == NYIR_SCALAR_F64 ||
           nyr_value_scalar_class(b, value) == NYIR_SCALAR_F32)) {
        int as_f64 = nyr_value_scalar_class(b, value) == NYIR_SCALAR_F32
                         ? nyr_emit_f32_to_f64(b, value)
                         : value;
        int bits = as_f64 < 0 ? -1
                              : nyr_emit_runtime_call(b, "rt_f64_bits", as_f64,
                                                      -1, -1, 1, 0);
        value = bits < 0 ? -1
                         : nyr_emit_runtime_call(b, "rt_flt_box_val", bits, -1,
                                                 -1, 1, NYIR_SCALAR_I64_TAGGED);
      }
      if (value >= 0 && global_init && global_init->kind == NY_E_BINARY &&
          nyr_expr_is_any(b, global_init) &&
          !(b->last_arith_raw && b->last_arith_expr == global_init) &&
          !nyr_expr_is_raw_dynamic_read(b, global_init) &&
          global_init->as.binary.op &&
          (strcmp(global_init->as.binary.op, "+") == 0 ||
           strcmp(global_init->as.binary.op, "*") == 0 ||
           strcmp(global_init->as.binary.op, "/") == 0 ||
           strcmp(global_init->as.binary.op, "%") == 0)) {
        const expr_t *target_init = nyr_find_top_level_value(b, name);
        if (target_init && target_init->kind == NY_E_LITERAL &&
            target_init->as.literal.kind == NY_LIT_INT &&
            target_init->tok.kind != NY_T_NIL &&
            !nyr_global_declared_any(b, name))
          value =
              nyr_emit_runtime_call(b, "rt_any_to_i64", value, -1, -1, 1, 0);
      }
      /*
       * Element reads return the tagged dynamic payload.  A global declared
       * with an integer literal is a raw slot: decode once here, otherwise
       * `mut a = 0; a = pair.get(0)` stores the encoded word (23) where the
       * source element is 11.
       */
      if (value >= 0 && global_init && global_init->kind == NY_E_MEMCALL &&
          global_init->as.memcall.name &&
          (strcmp(global_init->as.memcall.name, "get") == 0 ||
           strcmp(global_init->as.memcall.name, "pop") == 0) &&
          nyr_value_scalar_class(b, value) != NYIR_SCALAR_I64_RAW &&
          !nyr_expr_is_f64(b, global_init) &&
          !nyr_expr_is_f32(b, global_init) &&
          !nyr_expr_is_cstr(b, global_init) &&
          !nyr_expr_is_bytes(b, global_init) &&
          !nyr_expr_is_range(b, global_init) &&
          !nyr_expr_is_bool(b, global_init)) {
        const expr_t *target_init = nyr_find_top_level_value(b, name);
        if (target_init && target_init->kind == NY_E_LITERAL &&
            target_init->as.literal.kind == NY_LIT_INT &&
            target_init->tok.kind != NY_T_NIL &&
            !nyr_global_declared_any(b, name))
          value =
              nyr_emit_runtime_call(b, "rt_any_to_i64", value, -1, -1, 1, 0);
      }
      /* A subscript read crosses the same tagged boundary as `.get`, and a
       * global re-assignment must decode it before raw slot storage:
       * `mut cur = 0; cur = next_[cur]` otherwise stores tagged 19 where the
       * element is 9, so later raw arithmetic and prints see the encoding. */
      if (value >= 0 && global_init && global_init->kind == NY_E_INDEX &&
          global_init->as.index.target &&
          !(global_init->semantic.resolved &&
            global_init->semantic.rep == NY_SEM_REP_RAW_INT) &&
          (nyr_expr_is_dyn_list(b, global_init->as.index.target) ||
           nyr_expr_is_dict(b, global_init->as.index.target) ||
           nyr_expr_is_any(b, global_init->as.index.target)) &&
          !nyr_expr_is_f64(b, global_init) &&
          !nyr_expr_is_f32(b, global_init) &&
          !nyr_expr_is_cstr(b, global_init) &&
          !nyr_expr_is_bytes(b, global_init) &&
          !nyr_expr_is_range(b, global_init) &&
          !nyr_expr_is_bool(b, global_init)) {
        const expr_t *target_init = nyr_find_top_level_value(b, name);
        if (target_init && target_init->kind == NY_E_LITERAL &&
            target_init->as.literal.kind == NY_LIT_INT &&
            target_init->tok.kind != NY_T_NIL &&
            !nyr_global_declared_any(b, name))
          value =
              nyr_emit_runtime_call(b, "rt_any_to_i64", value, -1, -1, 1, 0);
      }
      if (value >= 0 && global_init && global_init->kind == NY_E_IDENT) {
        nyr_local_t *source_local =
            nyr_find_local(b, global_init->as.ident.name);
        const expr_t *target_init = nyr_find_top_level_value(b, name);
        /* Global slots retain the representation established by their
         * declaration.  In particular, `mut caught = ""` is a raw string
         * slot even when the catch binding is `any`; unboxing that binding as
         * an integer preserves a tagged string handle and loses its C-string
         * ABI at the next call. */
        bool target_is_string = target_init && nyr_expr_is_cstr(b, target_init);
        if (source_local && source_local->is_any && !target_is_string &&
            !nyr_global_declared_any(b, name)) {
          if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
            ny_dbg_heuristic_event(
                "native-global-store",
                "function=%s target=%s source=%s source-bool=%s "
                "action=decode-any-local",
                b->current_fn_name ? b->current_fn_name : "<entry>", name,
                global_init->as.ident.name,
                source_local->is_bool ? "yes" : "no");
          value =
              nyr_emit_runtime_call(b, "rt_any_to_i64", value, -1, -1, 1, 0);
        }
      }
      /* A top-level declaration is an ABI contract just like a local one.
       * Do not infer the global slot only from the initializer: an overloaded
       * expression can retain a conservative dynamic annotation even when
       * `def f64 value = ...` has already fixed the storage and consumer ABI.
       */
      const expr_t *decl_init = nyr_find_top_level_value(b, name);
      /* Inside a module the bare name may not resolve; the qualified cell
       * symbol does (the load path uses the same fallback, and the two must
       * agree on whether the cell is raw). */
      if (!decl_init && global_symbol)
        decl_init = nyr_find_top_level_value(b, global_symbol);
      const stmt_t *global_decl = nyr_find_top_level_var_stmt(b, name);
      if (!global_decl && global_symbol)
        global_decl = nyr_find_top_level_var_stmt(b, global_symbol);
      const char *global_decl_type = NULL;
      if (global_decl && global_decl->kind == NY_S_VAR) {
        for (size_t di = 0; di < global_decl->as.var.names.len; ++di) {
          if (!global_decl->as.var.names.data[di] ||
              strcmp(global_decl->as.var.names.data[di], name) != 0)
            continue;
          if (di < global_decl->as.var.types.len)
            global_decl_type = global_decl->as.var.types.data[di];
          break;
        }
      }
      /* The cell ABI is fixed by the declaration. For a reassignment the
       * right-hand side being a tagged call (`_d = max(1, n)`) says how to
       * convert the value, not what the cell is; it made the store skip the
       * decode and a tagged 3 read back as 7. */
      bool global_raw_integer =
          global_decl_any ? false
          : global_decl_type ? ny_native_type_name_is_int(global_decl_type)
                           : decl_init &&
                                 (!v->is_decl || !global_init_tagged_call) &&
                                 !nyr_expr_is_bool(b, decl_init) &&
                                 nyr_expr_is_raw_int(decl_init);
      /* Reassignments keep the global's declared storage ABI.  Inference may
       * stamp `seen + suffix` as f64 after an earlier dynamic operation, but
       * a global introduced by a string literal is still a C-string pointer.
       * A float store would read the pointer from an XMM value slot and
       * corrupt the global in the in-memory native object path. */
      if (!v->is_decl && global_raw_integer && value >= 0 &&
          nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_TAGGED) {
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event(
              "native-global-store",
              "function=%s target=%s target-type=%s source-bool=%s "
              "action=decode-tagged-integer",
              b->current_fn_name ? b->current_fn_name : "<entry>", name,
              global_decl_type ? global_decl_type : "<inferred>",
              nyr_expr_is_bool(b, global_init) ? "yes" : "no");
        value = nyr_emit_runtime_call(b, "rt_any_to_i64", value, -1, -1, 1,
                                      NYIR_SCALAR_I64_RAW);
        if (value < 0)
          return false;
      }
      /* A dynamic cell keeps boxed values whatever this right-hand side
       * computes; only a float-typed global stores raw float bits. */
      /* A reassignment keeps the declaration's float cell: `mut float y =
       * 1.0` then `y = 2` stored the integer bits 2 into it (read back as
       * 9.9e-324), because only this statement's own annotation or
       * right-hand side was consulted. */
      bool decl_cell_f32 =
          !v->is_decl && global_decl_type &&
          ny_native_type_name_is_f32(global_decl_type);
      bool decl_cell_f64 =
          !v->is_decl && !decl_cell_f32 &&
          ((global_decl_type && ny_native_type_name_is_f64(global_decl_type)) ||
           (!global_decl_type && decl_init &&
            decl_init->kind == NY_E_LITERAL &&
            decl_init->as.literal.kind == NY_LIT_FLOAT));
      bool global_is_f64 = !global_decl_any &&
                           !(decl_init && nyr_expr_is_cstr(b, decl_init)) &&
                           ((i < v->types.len && v->types.data[i] &&
                             ny_native_type_name_is_f64(v->types.data[i])) ||
                            nyr_expr_is_f64(b, global_init) || decl_cell_f64);
      bool global_is_f32 = !global_decl_any &&
                           !(decl_init && nyr_expr_is_cstr(b, decl_init)) &&
                           ((i < v->types.len && v->types.data[i] &&
                             ny_native_type_name_is_f32(v->types.data[i])) ||
                            (decl_init && nyr_expr_is_f32(b, decl_init)) ||
                            decl_cell_f32);
      if (decl_cell_f64 && !global_is_f32 && value >= 0 &&
          nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_RAW &&
          !nyr_expr_is_f64(b, global_init) && !nyr_expr_is_f32(b, global_init)) {
        value = nyr_emit_i64_to_f64(b, value);
        if (value < 0)
          return false;
      }
      if (global_is_f32 && value >= 0) {
        if (!nyr_expr_is_f32(b, global_init))
          value = nyr_expr_is_f64(b, global_init)
                      ? nyr_emit_f64_to_f32(b, value)
                      : nyr_emit_i64_to_f32(b, value);
        if (value >= 0)
          value = nyr_emit_f32_to_f64(b, value);
      }
      /*
       * A float storage contract must receive float bits. When the
       * initializer's operator lowering kept a dynamic operand in the
       * canonical tagged domain (the rt_any_mul bridge and siblings),
       * decode at the cell boundary instead of storing the tagged handle
       * word under the global's f64/f32 storage class.
       */
      if ((global_is_f64 || global_is_f32) && value >= 0 &&
          nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_TAGGED) {
        int as_f64 = nyr_emit_runtime_call(b, "rt_any_to_f64", value, -1, -1, 1,
                                           NYIR_SCALAR_F64);
        if (as_f64 < 0)
          return false;
        if (global_is_f32) {
          as_f64 = nyr_emit_f64_to_f32(b, as_f64);
          if (as_f64 < 0)
            return false;
        }
        value = as_f64;
      }
      /*
       * A top-level bool cell has no local-table entry, so consumers
       * (truthiness tests, formatters, dynamic bridges) classify the load
       * from the value itself.  Keep one canonical representation: store the
       * boxed Ny boolean immediates (2/8) instead of raw 0/1, otherwise a
       * truthiness test that excludes the boxed false word reads a stored
       * raw true as false.
       */
      if (value >= 0 && global_init && nyr_expr_is_bool(b, global_init))
        value = nyr_box_bool(b, value);
      /*
       * The checker typed this declaration's initializer dynamic, so every
       * load of the cell reads a tagged word (nyr_load_global_scalar), but
       * lowering may still produce a raw integer: an inlined module function
       * whose body is a raw intrinsic (`ticks()` -> `__monotonic_ns_raw()`).
       * Box it at the declaration, or `mut start = ticks()` stored raw
       * nanoseconds that a later `print(start)` decoded as a pointer.
       */
      if (value >= 0 && v->is_decl && decl_init == global_init &&
          global_init && global_init->semantic.resolved &&
          global_init->semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC &&
          !global_decl_type && !global_is_f64 && !global_is_f32 &&
          !nyr_expr_is_raw_int(global_init) &&
          nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_RAW) {
        value = nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1,
                                      NYIR_SCALAR_I64_TAGGED);
        if (value < 0)
          return false;
      }
      int addr = value < 0 ? -1
                           : nyr_ir_emit(&b->nyir,
                                         (nyr_inst_t){.op = NYIR_ADDR_SYMBOL,
                                                      .dst = -1,
                                                      .a = -1,
                                                      .b = -1,
                                                      .imm = 0,
                                                      .symbol = global_symbol});
      if (value < 0 || addr < 0 ||
          !((global_is_f64 || global_is_f32)
                ? nyr_emit_store_f64(b, addr, value)
                : nyr_emit_store_i64(b, addr, value)))
        return false;
      b->last_value = value;
      continue;
    }
    bool is_f64 =
        i < v->types.len && ny_native_type_name_is_f64(v->types.data[i]);
    bool is_f32 =
        i < v->types.len && ny_native_type_name_is_f32(v->types.data[i]);
    const char *declared_type = i < v->types.len ? v->types.data[i] : NULL;
    bool is_cstr = i < v->types.len && v->types.data[i] &&
                   strcmp(v->types.data[i], "str") == 0;
    bool is_any = i < v->types.len && v->types.data[i] &&
                  strcmp(v->types.data[i], "any") == 0;
    nyr_local_t *prior_local =
        !v->is_decl ? nyr_find_local_nearest(b, name) : NULL;
    bool prior_raw_integer_slot =
        prior_local && !prior_local->is_any && !prior_local->is_f64 &&
        !prior_local->is_f32 && !prior_local->is_cstr &&
        !prior_local->is_bytes && !prior_local->is_bigint &&
        !prior_local->is_list && !prior_local->is_dict &&
        prior_local->semantic_rep == NY_SEM_REP_RAW_INT;
    bool prior_dynamic_slot =
        prior_local && (prior_local->is_any ||
                        prior_local->semantic_rep == NY_SEM_REP_TAGGED_DYNAMIC);
    /* A local can carry both float flags (a declared f32 that a later
     * widening use marked is_f64); its semantic rep is the slot width. */
    bool prior_rep_f32 =
        prior_local && prior_local->semantic_rep == NY_SEM_REP_F32;
    bool prior_rep_f64 =
        prior_local && prior_local->semantic_rep == NY_SEM_REP_F64;
    bool prior_f32_slot =
        prior_local && (prior_rep_f32 || (prior_local->is_f32 &&
                                          !prior_local->is_f64 &&
                                          !prior_rep_f64));
    bool prior_f64_slot =
        prior_local && !prior_f32_slot &&
        (prior_rep_f64 || prior_local->is_f64);
    bool prior_bigint_slot = prior_local && prior_local->is_bigint;
    /* A mutable local keeps one ABI for its entire lifetime.  Once an
     * inferred local has received a dynamic value, later assignments must
     * remain dynamic even when the new expression is statically numeric;
     * otherwise the f64 assignment marks the physical slot as floating and
     * every earlier/later any load is emitted through XMM instead of GPR.
     * This is the generic representation join used by all mutable locals,
     * not a library-specific rule. */
    if (!v->is_decl && prior_dynamic_slot) {
      is_any = true;
      is_f64 = false;
      is_f32 = false;
    }
    /* Mutable float locals keep their established native storage class across
     * assignments, just as dynamic and raw-integer locals do. HM can attach a
     * stale nominal fact (for example `bigint`) to a later compound update;
     * letting that fact rewrite the slot makes subsequent native float
     * consumers decode an F64 register as a tagged value. */
    if (!v->is_decl && !prior_dynamic_slot && prior_f64_slot) {
      is_any = false;
      is_f64 = true;
      is_f32 = false;
    } else if (!v->is_decl && !prior_dynamic_slot && prior_f32_slot) {
      is_any = false;
      is_f64 = false;
      is_f32 = true;
    }
    /* An assignment updates an existing slot; it does not redeclare the
     * container with the inferred type of the RHS.  Keep the declaration's
     * typed-list ABI available while lowering `xs = xs.append(...)`. */
    const char *prior_type_name = prior_local ? prior_local->type_name : NULL;
    bool prior_typed_scalar_list =
        prior_local && prior_local->is_list && !prior_local->is_any &&
        prior_type_name && !ny_native_type_name_is_dyn_list(prior_type_name);
    bool prior_dyn_list = prior_local && prior_local->is_dyn_list;
    /*
     * Resolve a call initializer's callee once: its declared return type
     * classifies the receiving local (list/bytes container ABI) below.
     */
    const stmt_t *init_call_fn = NULL;
    const char *init_call_return_type = NULL;
    if (i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_MEMBER)
      init_call_return_type = nyr_layout_member_type(b, v->exprs.data[i]);
    if (i < v->exprs.len && v->exprs.data[i] &&
        (v->exprs.data[i]->kind == NY_E_CALL ||
         v->exprs.data[i]->kind == NY_E_MEMCALL)) {
      const expr_t *initializer = v->exprs.data[i];
      init_call_return_type = nyr_expr_type_name(b, initializer);
      init_call_fn = initializer->semantic.canonical_callee_stmt;
      if ((!init_call_fn || init_call_fn->kind != NY_S_FUNC) &&
          initializer->semantic.canonical_callee) {
        init_call_fn =
            nyr_find_user_function(b, initializer->semantic.canonical_callee);
        if (!init_call_fn)
          init_call_fn = nyr_find_imported_function(
              b, initializer->semantic.canonical_callee);
      }
      if (initializer->kind == NY_E_CALL) {
        const expr_t *call = initializer;
        if ((!init_call_fn || init_call_fn->kind != NY_S_FUNC) &&
            call->as.call.callee && call->as.call.callee->kind == NY_E_IDENT &&
            call->as.call.callee->as.ident.name) {
          init_call_fn =
              nyr_find_user_function(b, call->as.call.callee->as.ident.name);
          if (!init_call_fn)
            init_call_fn = nyr_find_imported_function(
                b, call->as.call.callee->as.ident.name);
        }
      }
      /* HM can leave a call expression's result type unresolved even when
       * native name resolution found the declaration in the current module.
       * The declaration's explicit result type is authoritative for an
       * inferred local: losing `int` here made iterator `n` slots load as
       * tagged, so a raw length of 3 was decoded as 1 when passed onward. */
      if (init_call_fn && init_call_fn->kind == NY_S_FUNC &&
          init_call_fn->as.fn.return_type &&
          (ny_native_type_name_is_any(init_call_fn->as.fn.return_type) ||
           !init_call_return_type ||
           ny_native_type_name_is_any(init_call_return_type) ||
           nyr_rep_for_type(b, init_call_return_type) == NY_SEM_REP_UNRESOLVED))
        init_call_return_type = init_call_fn->as.fn.return_type;
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC) &&
          (!declared_type || ny_native_type_name_is_any(declared_type)))
        ny_dbg_heuristic_event(
            "native-abi",
            "function=%s local=%s declared_local=%s call_return=%s "
            "canonical=%s stmt=%s",
            b->current_fn_name ? b->current_fn_name : "<entry>", name,
            declared_type ? declared_type : "<none>",
            init_call_return_type ? init_call_return_type : "<unknown>",
            initializer->semantic.canonical_callee
                ? initializer->semantic.canonical_callee
                : "<none>",
            init_call_fn && init_call_fn->kind == NY_S_FUNC
                ? init_call_fn->as.fn.return_type
                      ? init_call_fn->as.fn.return_type
                      : "<inferred>"
                : "<unresolved>");
    }
    /* A declared call result or layout field type is stronger than HM's
     * generic `any` initializer fallback. Keep the producer's carrier class
     * so later overload, member, and return lowering use that same ABI. */
    bool concrete_call_result =
        init_call_return_type &&
        !ny_native_type_name_is_any(init_call_return_type) &&
        nyr_rep_for_type(b, init_call_return_type) != NY_SEM_REP_UNRESOLVED &&
        nyr_rep_for_type(b, init_call_return_type) != NY_SEM_REP_TAGGED_DYNAMIC;
    /* A resolved callee return rep is the authoritative slot-carrier fact when
     * it does not contradict the declared return type name; the name-derived
     * classification below only fills the gap the semantic layer leaves
     * unresolved. */
    bool init_call_sem_resolved = false;
    ny_sem_rep_t init_call_sem_rep = NY_SEM_REP_UNRESOLVED;
    if (init_call_fn && init_call_fn->kind == NY_S_FUNC &&
        init_call_fn->as.fn.return_semantic.resolved &&
        (!init_call_fn->as.fn.return_type ||
         ny_sem_rep_coherent_with_type(
             init_call_fn->as.fn.return_type,
             init_call_fn->as.fn.return_semantic.rep))) {
      init_call_sem_resolved = true;
      init_call_sem_rep = init_call_fn->as.fn.return_semantic.rep;
    }
    /* BigInt call results are one-word tagged values in native code. HM can
     * stamp an inferred mutable binding as `number` when its initializer is
     * the Z constructor, even though the canonical call contract is bigint.
     * That stale f64 slot stamp survives later bigint assignments and makes
     * comparisons reload the tagged word through an XMM slot. */
    bool bigint_call_result =
        init_call_fn && init_call_fn->kind == NY_S_FUNC &&
        init_call_fn->as.fn.return_type &&
        ny_type_is_bigint(init_call_fn->as.fn.return_type);
    /* `Z(...)` has a concrete BigInt result contract even when HM leaves an
     * inferred binding with its generic `number` fallback.  BigInt's native
     * carrier is a tagged word, so that fallback must not create a raw/f64
     * local or trigger the ordinary tagged-to-integer decode below. */
    bool bigint_result_overrides_inferred_type =
        bigint_call_result &&
        (!declared_type || ny_native_type_name_is_any(declared_type) ||
         ny_type_is(declared_type, "number"));
    if (bigint_result_overrides_inferred_type) {
      is_any = false;
      is_f64 = false;
      is_f32 = false;
      is_cstr = false;
    }
    /* Reassigning a dynamic slot from an integer-returning call
     * (`raw_key = int(data)`) keeps the slot dynamic: other branches stored
     * tagged values into it. Other concrete results still retype the
     * local. */
    bool concrete_int_into_dynamic =
        !v->is_decl && prior_dynamic_slot && concrete_call_result &&
        nyr_rep_for_type(b, init_call_return_type) == NY_SEM_REP_RAW_INT;
    if ((!declared_type || ny_native_type_name_is_any(declared_type)) &&
        !concrete_int_into_dynamic && concrete_call_result) {
      ny_sem_rep_t call_rep = init_call_sem_resolved
                                  ? init_call_sem_rep
                                  : nyr_rep_for_type(b, init_call_return_type);
      /* BigInt is nominally aggregate-like but its native one-word carrier is
       * tagged for both immediate integers and heap handles. */
      if (ny_type_is(init_call_return_type, "bigint"))
        call_rep = NY_SEM_REP_TAGGED_DYNAMIC;
      is_any = false;
      is_f64 = call_rep == NY_SEM_REP_F64;
      is_f32 = call_rep == NY_SEM_REP_F32;
      is_cstr = call_rep == NY_SEM_REP_STRING;
    }
    if (!is_f64 && !is_f32 && i < v->exprs.len) {
      is_f64 = nyr_expr_is_f64(b, v->exprs.data[i]);
      if (is_f64) {
        /*
         * A resolved non-scalar nominal type outranks a stale f64 rep
         * stamp.  HM can resolve an impl operator's `self` result to F64
         * when the operator body flows through float helpers, but the
         * carrier (`def sum = a + b` over vec3 dict handles) is a container
         * handle, not a raw f64 register; binding it as f64 makes every
         * load of the local f64-classified and trips the call scalar-class
         * verifier at the next member chain.
         */
        const char *init_type = nyr_expr_type_name(b, v->exprs.data[i]);
        /* An inferred `any` is not a concrete carrier contract.  Preserve
         * the f64/f32 class proven by the lowered producer (for example
         * `dist * dist * dist` after __flt_sqrt); otherwise the binder boxes
         * the IEEE value while stamping the slot as f64, and a later divide
         * reads that boxed handle as its divisor.  Concrete nominal results
         * such as a vec3 handle still override stale scalar annotations. */
        if (init_type && !ny_native_type_name_is_any(init_type) &&
            !ny_native_type_name_is_f64(init_type) &&
            !ny_native_type_name_is_f32(init_type))
          is_f64 = false;
      }
    }
    /* Reassignments preserve a local's established physical ABI.  In
     * particular, an inferred integer min/max can carry a stale `number`
     * result annotation; widening the destination before lowering its RHS
     * makes a self-reference load the raw slot as f64. */
    if (!v->is_decl && prior_raw_integer_slot && i < v->exprs.len &&
        nyr_expr_has_raw_int_abi(b, v->exprs.data[i], 0)) {
      is_any = false;
      is_f64 = false;
      is_f32 = false;
    }
    const char *init_operator_result_type = NULL;
    bool init_operator_result_known = false;
    if (i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_BINARY &&
        !(i < v->types.len && v->types.data[i] &&
          ny_native_type_name_is_f64(v->types.data[i]))) {
      const stmt_t *init_operator = nyr_find_operator(b, v->exprs.data[i]);
      const char *operator_return =
          init_operator ? init_operator->as.oper.return_type : NULL;
      bool operator_returns_self =
          operator_return && (strcmp(operator_return, "self") == 0 ||
                              strcmp(operator_return, "?self") == 0);
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "native-abi",
            "function=%s local=%s selected_operator=%s return=%s "
            "self_return=%d",
            b->current_fn_name ? b->current_fn_name : "<entry>", name,
            init_operator && init_operator->as.oper.target
                ? init_operator->as.oper.target
                : "<none>",
            operator_return ? operator_return : "<unknown>",
            (int)operator_returns_self);
      if (operator_returns_self)
        init_operator_result_type =
            nyr_expr_type_name(b, v->exprs.data[i]->as.binary.left);
      else
        init_operator_result_type = operator_return;
      if (init_operator_result_type) {
        ny_sem_rep_t operator_rep =
            nyr_rep_for_type(b, init_operator_result_type);
        init_operator_result_known = true;
        if (operator_rep != NY_SEM_REP_F64 && operator_rep != NY_SEM_REP_F32) {
          is_any = operator_rep == NY_SEM_REP_TAGGED_DYNAMIC;
          is_f64 = false;
          is_f32 = false;
        }
      }
    }
    if (!is_f64 && !is_f32 && i < v->exprs.len)
      is_f32 = nyr_expr_is_f32(b, v->exprs.data[i]);
    /* An explicit f32 literal hint is the declared initializer ABI. HM can
     * still leave the containing top-level binding's type slot at its
     * default f64 class, so let the literal representation win for a fresh
     * binding. */
    if (v->is_decl && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_LITERAL &&
        v->exprs.data[i]->as.literal.kind == NY_LIT_FLOAT &&
        v->exprs.data[i]->as.literal.hint == NY_LIT_HINT_F32) {
      is_f32 = true;
      is_f64 = false;
    }
    /* Inferred assignments retain the representation chosen from their
     * concrete operands. Type inference can leave a stale f64 annotation on
     * an inlined f32 calculation (for example `sum = a + b` where `a` and
     * `b` are explicit f32 parameters). An explicitly typed declaration is
     * different: its destination ABI is authoritative and needs a widening
     * conversion when the initializer is f32. */
    if (!v->is_decl && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_BINARY) {
      const expr_t *init = v->exprs.data[i];
      bool operands_f32 = nyr_expr_is_f32(b, init->as.binary.left) &&
                          nyr_expr_is_f32(b, init->as.binary.right);
      bool operands_f64 = nyr_expr_is_f64(b, init->as.binary.left) ||
                          nyr_expr_is_f64(b, init->as.binary.right);
      if (operands_f32 && !operands_f64) {
        is_f64 = false;
        is_f32 = true;
      }
    }
    if (!is_f64 && !is_f32 && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_TERNARY &&
        nyr_expr_has_float_literal(v->exprs.data[i], 0))
      is_f64 = true;
    /* A dynamic sequence accessor returns an already canonical Ny value.
     * Its fallback expression type (often f64) describes a missing element,
     * not the physical result of the accessor. */
    bool canonical_dynamic_init =
        i < v->exprs.len &&
        nyr_expr_is_canonical_dynamic_value(b, v->exprs.data[i]);
    const expr_t *initializer = i < v->exprs.len ? v->exprs.data[i] : NULL;
    bool nil_default_dynamic_get =
        initializer && initializer->kind == NY_E_MEMCALL &&
        initializer->as.memcall.name &&
        strcmp(initializer->as.memcall.name, "get") == 0 &&
        initializer->as.memcall.args.len == 2 &&
        initializer->as.memcall.args.data[1].val &&
        initializer->as.memcall.args.data[1].val->tok.kind == NY_T_NIL &&
        initializer->as.memcall.target &&
        (nyr_expr_is_list(b, initializer->as.memcall.target) ||
         nyr_expr_is_dyn_list(b, initializer->as.memcall.target) ||
         nyr_expr_is_any(b, initializer) ||
         nyr_expr_is_any(b, initializer->as.memcall.target));
    /* A nil-default list read may return either an element or nil, so its
     * inferred float fallback does not fix the slot ABI. Keep it tagged even
     * when later float assignments make the inferred binding look numeric. */
    if (nil_default_dynamic_get &&
        (!declared_type || ny_native_type_name_is_any(declared_type))) {
      is_any = true;
      is_f64 = false;
      is_f32 = false;
    }
    /* A ternary with two proven raw-scalar arms has a scalar join even in a
     * function returning `any`.  The function return ABI must not leak into
     * the temporary's local ABI; return lowering boxes it only if it escapes
     * as the function result. */
    bool ternary_true_raw =
        i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_TERNARY &&
        nyr_expr_is_raw_scalar(b, v->exprs.data[i]->as.ternary.true_expr, 0);
    bool ternary_false_raw =
        i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_TERNARY &&
        nyr_expr_is_raw_scalar(b, v->exprs.data[i]->as.ternary.false_expr, 0);
    bool raw_scalar_ternary = i < v->exprs.len && v->exprs.data[i] &&
                              v->exprs.data[i]->kind == NY_E_TERNARY &&
                              ternary_true_raw && ternary_false_raw &&
                              !nyr_expr_is_f64(b, v->exprs.data[i]) &&
                              !nyr_expr_is_f32(b, v->exprs.data[i]);
    if (i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_TERNARY && getenv("NY_TRACE_ABI") &&
        b->current_fn_name && strstr(b->current_fn_name, "_vec_zip2"))
      fprintf(stderr,
              "[abi-ternary] fn=%s name=%s true_raw=%d false_raw=%d any=%d "
              "canon=%d f64=%d f32=%d\n",
              b->current_fn_name, name ? name : "<unnamed>", ternary_true_raw,
              ternary_false_raw, (int)nyr_expr_is_any(b, v->exprs.data[i]),
              (int)canonical_dynamic_init,
              (int)nyr_expr_is_f64(b, v->exprs.data[i]),
              (int)nyr_expr_is_f32(b, v->exprs.data[i]));
    if (raw_scalar_ternary)
      is_any = false;
    bool declared_raw_scalar =
        is_f64 || is_f32 || is_cstr || raw_scalar_ternary ||
        (declared_type && (strcmp(declared_type, "bool") == 0 ||
                           ny_native_type_name_is_int(declared_type)));
    /* An assignment carries no annotation of its own, so the declaration's
     * `ptr`/`handle` contract is read from the existing slot.  An imported
     * typed cell (`target = _line_pipeline`) can keep a conservative dynamic
     * expression fact while its load is the raw word; flipping the slot to
     * tagged here stored `rt_tag(handle)` next to the raw initializer. */
    bool prior_raw_handle_slot =
        !v->is_decl && prior_raw_integer_slot && prior_type_name &&
        (ny_native_type_name_is_ptr(prior_type_name) ||
         strcmp(prior_type_name[0] == '?' ? prior_type_name + 1
                                          : prior_type_name,
                "handle") == 0);
    if (canonical_dynamic_init && !declared_raw_scalar &&
        !prior_raw_handle_slot) {
      is_any = true;
      is_f64 = false;
      is_f32 = false;
    }
    /* Type inference can rediscover a float RHS after the initial slot join
     * above. An existing dynamic local keeps its tagged ABI across
     * assignments; the value is boxed when stored rather than narrowing the
     * local to an XMM slot. */
    if (!v->is_decl && prior_local && prior_local->is_any) {
      is_any = true;
      is_f64 = false;
      is_f32 = false;
    }
    if (!is_cstr && i < v->exprs.len)
      is_cstr = nyr_expr_is_cstr(b, v->exprs.data[i]);
    const stmt_t *enum_stmt = NULL;
    const stmt_enum_item_t *enum_item = NULL;
    int64_t enum_value = 0;
    bool is_scalar_enum =
        i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_IDENT &&
        nyr_find_enum_member(b, v->exprs.data[i]->as.ident.name, &enum_stmt,
                             &enum_item, &enum_value) &&
        enum_item && enum_item->fields.len == 0;
    if (!is_any && !is_cstr && i < v->exprs.len &&
        nyr_expr_is_any(b, v->exprs.data[i]) &&
        /* A declared scalar type owns the slot ABI: `mut int y = d["k"]`
         * stores the decoded scalar.  Marking the local any from the
         * dynamic-read initializer made the next compound assignment store
         * a raw sum into an any slot (rendered as true/nil). */
        !declared_raw_scalar &&
        /* Untyped integer literals have a raw scalar NYIR representation;
         * treating every conservative semantic fallback as tagged dynamic
         * sends later `mut total += value` operations through the boxed ABI. */
        (v->is_decl || !prior_local || prior_local->is_any) &&
        !is_scalar_enum &&
        !(v->exprs.data[i] && v->exprs.data[i]->kind == NY_E_LITERAL &&
          v->exprs.data[i]->as.literal.kind == NY_LIT_INT) &&
        /* Typed scalar-buffer reads are raw payloads.  Their conservative
         * `any` semantic is provenance of the accessor, not the physical
         * representation of the result. */
        !nyr_expr_is_raw_dynamic_read(b, v->exprs.data[i]))
      is_any = true;
    bool promoted_top_mut_index =
        i < v->exprs.len && nyr_index_of_promoted_top_mut(b, v->exprs.data[i]);
    if (promoted_top_mut_index &&
        !(i < v->types.len && v->types.data[i] &&
          ny_native_type_name_is_any(v->types.data[i])) &&
        !is_f64 && !is_f32 && !is_cstr &&
        !nyr_expr_is_bool(b, v->exprs.data[i]) &&
        !nyr_expr_is_bytes(b, v->exprs.data[i]) &&
        !nyr_expr_is_list(b, v->exprs.data[i]) &&
        !nyr_expr_is_dict(b, v->exprs.data[i]))
      is_any = false;
    if (!is_any && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_DICT)
      is_any = true;
    /* Indexing an `any` value yields a tagged dynamic payload even though the
     * native accessor itself returns a raw slot.  Preserve that provenance on
     * the receiving local so a later consumer (notably `to_str(item)` in the
     * runtime type registry) uses the any formatter instead of rendering a
     * string pointer as a decimal i64.  Typed/untyped list locals are kept on
     * their scalar path; only an explicitly any-typed receiver crosses this
     * boundary. */
    if (!is_any && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_INDEX &&
        v->exprs.data[i]->as.index.target &&
        /* A declared scalar type owns the slot ABI even when the read is
         * dynamic (see the guard above). */
        !(i < v->types.len && v->types.data[i] && v->types.data[i][0] &&
          strcmp(v->types.data[i], "any") != 0 &&
          ny_native_type_name_is_int(v->types.data[i]))) {
      const expr_t *index_target = v->exprs.data[i]->as.index.target;
      nyr_local_t *index_local =
          index_target->kind == NY_E_IDENT
              ? nyr_find_local(b, index_target->as.ident.name)
              : NULL;
      /* A descriptor-backed sequence has no raw scalar element ABI unless
       * whole-program analysis proved this top-level append-built list is
       * elem-8 int storage. Preserve the tagged representation on ordinary
       * dynamic reads, but let that proof govern both the returned value and
       * the receiving local's slot. */
      if (!promoted_top_mut_index &&
          (nyr_expr_is_any(b, index_target) ||
           (index_local && index_local->is_dyn_list)))
        is_any = true;
    }
    bool is_bool = i < v->types.len && v->types.data[i] &&
                   strcmp(v->types.data[i], "bool") == 0;
    if (!is_bool && i < v->exprs.len && nyr_expr_is_bool(b, v->exprs.data[i]))
      is_bool = true;
    /* A dynamic sequence accessor returns a tagged word at the expression
     * boundary, but an untyped scalar temporary such as
     * `mut k = perm[0]` is immediately decoded by the native lowering. Keep
     * the temporary's physical ABI raw so later `k -= 1` does not tag the
     * literal and accidentally subtract a Ny tag value. Container-shaped
     * elements and explicit `any` declarations remain dynamic. */
    bool indexed_raw_scalar = false;
    bool raw_scalar_alias = false;
    bool typed_global_int_index =
        i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_INDEX &&
        nyr_index_of_typed_global_int_list(b, v->exprs.data[i]);
    if (i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_INDEX &&
        v->exprs.data[i]->as.index.target &&
        v->exprs.data[i]->as.index.target->kind == NY_E_IDENT &&
        v->exprs.data[i]->as.index.target->as.ident.name &&
        !(i < v->types.len && v->types.data[i] &&
          ny_native_type_name_is_any(v->types.data[i])) &&
        !is_f64 && !is_f32 && !is_cstr && !is_bool &&
        !nyr_expr_is_bytes(b, v->exprs.data[i]) &&
        !nyr_expr_is_list(b, v->exprs.data[i]) &&
        !nyr_expr_is_dict(b, v->exprs.data[i])) {
      const nyr_local_t *index_local = nyr_find_local_nearest(
          b, v->exprs.data[i]->as.index.target->as.ident.name);
      if (typed_global_int_index || promoted_top_mut_index ||
          (index_local && index_local->is_list && !index_local->is_dyn_list &&
           index_local->type_name && !index_local->is_any)) {
        indexed_raw_scalar = true;
        is_any = false;
      }
    }
    /* A `.len()` member call returns the raw machine count regardless of the
     * receiver's dynamic representation.  `def n = json.len()` stores that
     * raw word into an untyped binding; recording the producer ABI here keeps
     * later consumers from decoding it as a tagged word (a length of 693
     * rendering as 346 through the any printer). */
    bool raw_len_member = false;
    if (i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_MEMCALL &&
        v->exprs.data[i]->as.memcall.name &&
        strcmp(v->exprs.data[i]->as.memcall.name, "len") == 0 &&
        !(i < v->types.len && v->types.data[i] &&
          ny_native_type_name_is_any(v->types.data[i])) &&
        !is_f64 && !is_f32 && !is_cstr && !is_bool) {
      raw_len_member = true;
      is_any = false;
    }
    /* Propagate the physical ABI through scalar aliases.  The semantic AST
     * can still describe `k` as unknown after `k = perm[0]`, but the local
     * table has already recorded that the indexed payload was decoded to a
     * raw integer. Without this join, `mut b = k; b -= 1` re-enters the
     * tagged arithmetic path. */
    if (!is_f64 && !is_f32 && !is_cstr && !is_bool && i < v->exprs.len &&
        v->exprs.data[i] && v->exprs.data[i]->kind == NY_E_IDENT &&
        v->exprs.data[i]->as.ident.name) {
      const nyr_local_t *source_local =
          nyr_find_local_nearest(b, v->exprs.data[i]->as.ident.name);
      if (source_local && !source_local->is_any &&
          source_local->semantic_rep == NY_SEM_REP_RAW_INT) {
        is_any = false;
        raw_scalar_alias = true;
      }
    }
    nyr_local_t *l =
        v->is_decl ? nyr_bind_local_typed(b, name, is_f64, is_f32, is_cstr)
                   : nyr_add_local(b, name);
    /* Declaration line anchors the DIE's scope and DW_AT_decl_line. */
    if (l && v->is_decl && s->tok.line > 0 && b->options &&
        b->options->debug_locals > 0)
      (void)nyr_ir_func_debug_var_line(&b->nyir, l->slot, s->tok.line);
    if (l && i < v->exprs.len && v->exprs.data[i] &&
        !(declared_type && ny_native_type_name_is_any(declared_type)) &&
        nyr_expr_is_dict(b, v->exprs.data[i])) {
      /* Preserve a statically known dictionary return through an unannotated
       * binding.  Treating `def value = make_dict()` as arbitrary `any`
       * routes `value.get()` through the generic reflection bridge, which
       * loses the tagged result ABI for native dictionaries. */
      l->is_any = false;
      l->is_dict = true;
      l->semantic_rep = NY_SEM_REP_OBJECT;
      if (!l->type_name || !l->type_name[0])
        l->type_name = "dict";
    }
    /* Establish the slot ABI before lowering its initializer.  The indexed
     * load can have a conservative tagged semantic stamp while its proven
     * elem-8 producer is raw; waiting until after STORE_LOCAL lets that stale
     * class become the slot's reaching class and makes a later rt_tag look
     * redundant to NYIR optimization. */
    /* An assignment keeps a dynamic slot dynamic (see prior_dynamic_slot);
     * only a declaration takes its ABI from a raw producer. */
    if (l && !canonical_dynamic_init && (v->is_decl || !prior_dynamic_slot) &&
        (indexed_raw_scalar || raw_scalar_alias || raw_len_member)) {
      l->is_any = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    if (l && init_operator_result_known && init_operator_result_type) {
      /* The selected operator declaration determines the initializer's
       * result ABI. This covers `self` and explicit nominal return types such
       * as `vec3`, even when HM retained a stale scalar fact from the body. */
      l->is_any = is_any;
      l->is_f64 = is_f64;
      l->is_f32 = is_f32;
      l->type_name = init_operator_result_type;
      l->semantic_rep = nyr_rep_for_type(b, init_operator_result_type);
      l->is_dict = l->semantic_rep == NY_SEM_REP_AGGREGATE ||
                   l->semantic_rep == NY_SEM_REP_OBJECT;
    }
    /* A mutable local has one physical slot for its whole lifetime.  If a
     * previously raw scalar later receives a dynamic/float/object value,
     * join the slot to the tagged ABI before lowering that assignment.  The
     * old raw scalar is boxed exactly once so the RHS can safely read it in
     * the new representation. */
    const expr_t *assignment_rhs = i < v->exprs.len ? v->exprs.data[i] : NULL;
    /* The primitive bitwise calls below lower to raw NYIR operations inside
     * scalar functions.  Keep an existing raw accumulator raw before
     * lowering their RHS; boxing it here feeds a tagged word into the raw
     * operation even though the result slot is marked raw afterward. */
    bool raw_bitwise_update = false;
    if (prior_local && !prior_local->is_any &&
        prior_local->semantic_rep == NY_SEM_REP_RAW_INT && assignment_rhs &&
        assignment_rhs->kind == NY_E_CALL && b->current_fn_name) {
      const char *bit_leaf = ny_native_call_leaf(assignment_rhs);
      const stmt_t *owner = nyr_find_user_function(b, b->current_fn_name);
      bool raw_owner = owner && owner->as.fn.return_type &&
                       !ny_native_type_name_is_any(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_list(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_f64(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_f32(owner->as.fn.return_type);
      raw_bitwise_update =
          raw_owner && bit_leaf &&
          (strcmp(bit_leaf, "bor") == 0 || strcmp(bit_leaf, "band") == 0 ||
           strcmp(bit_leaf, "bxor") == 0 || strcmp(bit_leaf, "__or") == 0 ||
           strcmp(bit_leaf, "__and") == 0 || strcmp(bit_leaf, "__xor") == 0 ||
           strcmp(bit_leaf, "bshl") == 0 || strcmp(bit_leaf, "bshr") == 0 ||
           strcmp(bit_leaf, "__shl") == 0 || strcmp(bit_leaf, "__shr") == 0);
    }
    bool raw_compound_scalar_update =
        prior_local && !prior_local->is_any &&
        prior_local->semantic_rep == NY_SEM_REP_RAW_INT && assignment_rhs &&
        assignment_rhs->kind == NY_E_BINARY &&
        !nyr_expr_is_f64(b, assignment_rhs) &&
        !nyr_expr_is_f32(b, assignment_rhs) && assignment_rhs->as.binary.left &&
        assignment_rhs->as.binary.left->kind == NY_E_IDENT &&
        assignment_rhs->as.binary.left->as.ident.name &&
        strcmp(assignment_rhs->as.binary.left->as.ident.name, name) == 0;
    /*
     * A raw integer state update may wrap an addition in a mask or another
     * bitwise operation, so the synthetic `x = x + rhs` recognizer above is
     * too narrow. Preserve the slot ABI for these bitwise trees; lowering
     * unboxes genuinely dynamic operands at their input edges. This covers
     * SHA's `va = (va + a) & 0xffffffff` update without changing ordinary
     * integer-typed call arguments such as string-slice bounds.
     */
    bool raw_existing_int_binary_update =
        prior_local && !prior_local->is_any &&
        prior_local->semantic_rep == NY_SEM_REP_RAW_INT && assignment_rhs &&
        assignment_rhs->kind == NY_E_BINARY &&
        nyr_expr_is_bitwise_tree(b, assignment_rhs, 0) &&
        !nyr_expr_is_f64(b, assignment_rhs) &&
        !nyr_expr_is_f32(b, assignment_rhs) &&
        (!init_operator_result_known ||
         (init_operator_result_type &&
          ny_native_type_name_is_int(init_operator_result_type)));
    bool raw_dynamic_read =
        prior_local && !prior_local->is_any &&
        prior_local->semantic_rep == NY_SEM_REP_RAW_INT && assignment_rhs &&
        ((assignment_rhs->kind == NY_E_INDEX &&
          assignment_rhs->as.index.target &&
          !(assignment_rhs->as.index.target->kind == NY_E_IDENT &&
            nyr_index_read_is_proven_scalar(b, assignment_rhs)) &&
          (nyr_expr_is_any(b, assignment_rhs->as.index.target) ||
           nyr_expr_is_dyn_list(b, assignment_rhs->as.index.target) ||
           nyr_expr_is_dict(b, assignment_rhs->as.index.target))) ||
         (assignment_rhs->kind == NY_E_MEMCALL &&
          assignment_rhs->as.memcall.name &&
          strcmp(assignment_rhs->as.memcall.name, "get") == 0 &&
          assignment_rhs->as.memcall.target &&
          (nyr_expr_is_any(b, assignment_rhs->as.memcall.target) ||
           nyr_expr_is_dyn_list(b, assignment_rhs->as.memcall.target) ||
           nyr_expr_is_dict(b, assignment_rhs->as.memcall.target))));
    if (l && !v->is_decl && prior_local && !prior_local->is_any &&
        !prior_local->is_f64 && !prior_local->is_f32 && !prior_local->is_cstr &&
        !prior_local->is_bytes && !prior_local->is_dict &&
        !prior_local->is_list && !prior_local->is_bool && assignment_rhs &&
        !raw_compound_scalar_update) {
      const expr_t *rhs = assignment_rhs;
      bool dynamic_rhs = nyr_expr_is_any(b, rhs) || nyr_expr_is_f64(b, rhs) ||
                         nyr_expr_is_f32(b, rhs) || nyr_expr_is_cstr(b, rhs) ||
                         nyr_expr_is_bytes(b, rhs) ||
                         nyr_expr_is_dict(b, rhs) || nyr_expr_is_list(b, rhs);
      /* A compound scalar update such as `acc += xs[i]` has a raw
       * accumulator on the left and a dynamic sequence read on the right.
       * The arithmetic lowering decodes that read and returns a raw scalar;
       * promoting the accumulator before lowering the RHS would instead box
       * the old value and make every subsequent update use tagged words. */
      bool raw_dynamic_update =
          rhs->kind == NY_E_BINARY && !nyr_expr_is_f64(b, rhs) &&
          !nyr_expr_is_f32(b, rhs) && prior_local && !prior_local->is_any &&
          !prior_local->is_f64 && !prior_local->is_f32 &&
          !prior_local->is_cstr && !prior_local->is_bytes &&
          !prior_local->is_dict && !prior_local->is_list;
      const stmt_t *raw_call_callee =
          rhs->kind == NY_E_CALL && rhs->semantic.canonical_callee_stmt &&
                  rhs->semantic.canonical_callee_stmt->kind == NY_S_FUNC
              ? rhs->semantic.canonical_callee_stmt
              : NULL;
      bool raw_integer_call_update =
          rhs->kind == NY_E_CALL &&
          (nyr_expr_has_raw_int_abi(b, rhs, 0) ||
           (raw_call_callee &&
            raw_call_callee->as.fn.return_semantic.resolved &&
            raw_call_callee->as.fn.return_semantic.rep ==
                NY_SEM_REP_RAW_INT)) &&
          prior_local && !prior_local->is_any && !prior_local->is_f64 &&
          !prior_local->is_f32 && !prior_local->is_cstr &&
          !prior_local->is_bytes && !prior_local->is_dict &&
          !prior_local->is_list;
      raw_dynamic_update = raw_dynamic_update || raw_integer_call_update;

      if (dynamic_rhs && !raw_dynamic_update && !raw_dynamic_read &&
          !raw_bitwise_update) {
        int old = nyr_load_local_value(b, prior_local->slot);
        /* A value already in tagged dynamic form (a dict/list record from a
         * ternary or `get`) must not be tagged again: rt_tag shifts it and
         * stores the record back as a bare handle. */
        int boxed = old < 0                            ? -1
                    : nyr_value_is_heap_carrier(b, old) ||
                            nyr_value_scalar_class(b, old) ==
                                NYIR_SCALAR_I64_TAGGED
                        ? old
                        : nyr_emit_runtime_call(b, "rt_tag", old, -1, -1, 1, 0);
        if (boxed < 0 || !nyr_store_local_value(b, prior_local->slot, boxed))
          return false;
        l->is_any = true;
        l->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
        is_any = true;
      }
    }
    if (l && (raw_compound_scalar_update || raw_existing_int_binary_update)) {
      /* Compound assignments are represented as `x = x op rhs`.  Preserve
       * the established raw slot ABI across this synthetic assignment even
       * when semantic inference conservatively marks the binary expression
       * dynamic. */
      is_any = false;
      is_f64 = false;
      is_f32 = false;
      l->is_any = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    /*
     * A local already bound to the dynamic/tagged representation stays
     * there across reassignments: `mut y = args.get(1, nil)` then `y = 0.0`
     * stores a boxed heap float into an any local.  Flipping the local to
     * is_f64 here re-stamps that boxed (tagged) store as a raw f64 class,
     * and the verifier's local-root merge then poisons every load of the
     * local — including the tagged get result on the other path.
     */
    /*
     * An f64 stamp from a checker guess ("number" for an unknown call)
     * must not survive a non-numeric initializer: the register holds the
     * callee's real result (a Builder handle), and an f64-labeled local
     * made every load of it an f64-classified pointer.
     */
    bool handle_init = l && i < v->exprs.len && v->exprs.data[i] &&
                       v->exprs.data[i]->kind == NY_E_CALL &&
                       !numeric_init_call(v->exprs.data[i]) &&
                       !nyr_expr_is_f64(b, v->exprs.data[i]);

    if (l && is_f64 && !is_any && !l->is_any && !handle_init)
      l->is_f64 = true;
    if (l && is_f32 && !is_any && !l->is_any && !handle_init)
      l->is_f32 = true;
    if (l && is_cstr)
      l->is_cstr = true;
    if (l &&
        ((i < v->types.len && ny_native_type_name_is_bytes(v->types.data[i])) ||
         nyr_expr_is_bytes(b, v->exprs.data[i]) ||
         (init_call_fn && init_call_fn->as.fn.return_type &&
          ny_native_type_name_is_bytes(init_call_fn->as.fn.return_type))))
      l->is_bytes = true;
    if (l && is_bool)
      l->is_bool = true;
    if (l && is_any && !prior_typed_scalar_list) {
      l->is_any = true;
      /*
       * The is_any flag alone is not the classification consumers read:
       * expr_is_any also requires the rep (or a literal `any` type name)
       * to agree.  A canonical dynamic initializer (`comptime{ ... .long }`
       * returning a tagged word) left the rep UNRESOLVED here, so integer
       * compares against raw odd constants matched the tag encoding
       * instead of the value.
       */
      if (nil_default_dynamic_get || l->semantic_rep == NY_SEM_REP_UNRESOLVED)
        l->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
      /*
       * expr_is_any reads the flag AND (rep == TAGGED_DYNAMIC or a literal
       * `any` type name).  Later binder stages re-stamp the rep for
       * raw-bridge producers, so keep the literal type name as the stable
       * half of the contract.
       */
      if (!l->type_name || !l->type_name[0])
        l->type_name = "any";
    }
    if (l && i < v->types.len && v->types.data[i] && v->types.data[i][0] &&
        (v->is_decl || !prior_local || !prior_type_name))
      l->type_name = v->types.data[i];
    if (l && concrete_call_result && !prior_bigint_slot &&
        !concrete_int_into_dynamic &&
        (!declared_type || ny_native_type_name_is_any(declared_type))) {
      ny_sem_rep_t call_rep = init_call_sem_resolved
                                  ? init_call_sem_rep
                                  : nyr_rep_for_type(b, init_call_return_type);
      if (ny_type_is(init_call_return_type, "bigint"))
        call_rep = NY_SEM_REP_TAGGED_DYNAMIC;
      l->type_name = init_call_return_type;
      l->semantic_rep = call_rep;
      l->is_any = call_rep == NY_SEM_REP_TAGGED_DYNAMIC;
      l->is_f64 = call_rep == NY_SEM_REP_F64;
      l->is_f32 = call_rep == NY_SEM_REP_F32;
      l->is_cstr = call_rep == NY_SEM_REP_STRING;
      l->is_list = call_rep == NY_SEM_REP_TYPED_BUFFER;
      l->is_dyn_list = l->is_list && i < v->exprs.len &&
                       nyr_expr_is_dyn_list(b, v->exprs.data[i]);
      l->is_dict =
          call_rep == NY_SEM_REP_AGGREGATE || call_rep == NY_SEM_REP_OBJECT;
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "native-abi",
            "function=%s local=%s type=%s "
            "decision=use-declared-call-return-carrier rep=%d",
            b->current_fn_name ? b->current_fn_name : "<entry>", name,
            init_call_return_type, (int)call_rep);
    }
    if (ny_trace_enabled("NY_TRACE_OPRESOLVE") && l && name)
      ny_trace_line("OPRESOLVE", "%s name=%s semantic=%s owner=%s",
                    b->current_fn_name ? b->current_fn_name : "?", name,
                    (i < v->types.len && v->types.data[i]) ? v->types.data[i]
                                                           : "-",
                    l->type_name ? l->type_name : "-");
    if (l && i < v->exprs.len && v->exprs.data[i]) {
      const char *inferred = nyr_expr_type_name(b, v->exprs.data[i]);
      if (inferred && ((!l->type_name || !l->type_name[0]) ||
                       (ny_native_type_name_is_dyn_list(l->type_name) &&
                        ny_native_type_name_is_list(inferred) &&
                        !ny_native_type_name_is_dyn_list(inferred))))
        l->type_name = inferred;
    }
    /* An imported function's declared list return type is part of the call
     * ABI. Preserve `list<int>` on an unannotated receiving local instead of
     * collapsing every call result to an unknown descriptor list. */
    if (l && init_call_fn && init_call_fn->as.fn.return_type &&
        ny_native_type_name_is_list(init_call_fn->as.fn.return_type) &&
        !ny_native_type_name_is_dyn_list(init_call_fn->as.fn.return_type) &&
        (!l->type_name || ny_native_type_name_is_dyn_list(l->type_name)))
      l->type_name = init_call_fn->as.fn.return_type;
    /* An unannotated local initialized by a pointer-returning function keeps
     * the callee's pointer ABI. HM may leave the binding tagged/number-like,
     * but that would make subsequent pointer formals receive a dynamic word
     * (the Builder comma-binding path in str._utf8_slice). */
    const char *pointer_return_type = init_call_return_type;
    if (init_call_fn && init_call_fn->kind == NY_S_FUNC &&
        init_call_fn->as.fn.return_type &&
        ny_native_type_name_is_ptr(init_call_fn->as.fn.return_type))
      pointer_return_type = init_call_fn->as.fn.return_type;
    if (l && !declared_type && pointer_return_type &&
        ny_native_type_name_is_ptr(pointer_return_type)) {
      l->is_any = false;
      l->is_f64 = false;
      l->is_f32 = false;
      l->semantic_rep = NY_SEM_REP_POINTER;
      l->type_name = pointer_return_type;
      is_any = false;
      is_f64 = false;
      is_f32 = false;
    }
    if (l && i < v->exprs.len && v->exprs.data[i]) {
      /*
       * A canonical dynamic binding keeps the dynamic classification: the
       * `.long` builtin is declared bigint and every rt_long path returns a
       * heap-allocated TAG_BIGINT handle (never a tagged small int), which
       * the dynamic-value domain already models.  A bigint stamp here would
       * route integer compares through the bigint bridge against that
       * dynamic word instead.
       */
      bool bigint_literal =
          v->exprs.data[i]->kind == NY_E_LITERAL &&
          v->exprs.data[i]->as.literal.kind == NY_LIT_INT &&
          v->exprs.data[i]->tok.kind != NY_T_NIL &&
          (v->exprs.data[i]->as.literal.as.i >= (INT64_C(1) << 62) ||
           v->exprs.data[i]->as.literal.as.i <= -(INT64_C(1) << 62));
      bool bigint_alias = v->exprs.data[i]->kind == NY_E_IDENT &&
                          nyr_expr_is_bigint(b, v->exprs.data[i]);
      /* A wide integer literal is always materialized as a BigInt handle.
       * Unlike a general bigint-returning expression (which may return a
       * tagged small int), its physical class is known even if HM marks the
       * binding dynamic. A name bound to a proven BigInt is equally
       * representation-stable; preserve its class through aliases. */
      l->is_bigint = (!is_any || bigint_literal || bigint_alias) &&
                     nyr_expr_is_bigint(b, v->exprs.data[i]);
    }
    if (l && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->semantic.resolved) {
      /* A mutable local owns one physical ABI for its lifetime.  Do not let
       * a later dynamic RHS rewrite an already-proven raw scalar slot before
       * that RHS is lowered: compound assignments such as
       * `acc += dict.get(k, 0)` would otherwise feed a raw accumulator into
       * rt_any_add, then store a tagged result back into a raw slot.  Dynamic
       * or as-yet-unknown locals may still refine normally. */
      if (!concrete_call_result &&
          ((v->is_decl && !nil_default_dynamic_get) || !prior_local ||
           prior_local->semantic_rep == NY_SEM_REP_UNRESOLVED))
        l->semantic_rep = v->exprs.data[i]->semantic.rep;
      l->semantic_ownership = v->exprs.data[i]->semantic.ownership;
      l->alias_class = v->exprs.data[i]->semantic.alias_class;
      l->semantic_mutable = v->exprs.data[i]->semantic.mutable_value;
    }
    if (l && nil_default_dynamic_get &&
        (!declared_type || ny_native_type_name_is_any(declared_type))) {
      /* HM can mark the missing-value branch numeric after a later float
       * assignment. The getter still yields a tagged value-or-nil word. */
      l->is_any = true;
      l->is_f64 = false;
      l->is_f32 = false;
      l->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
      if (!l->type_name || !l->type_name[0])
        l->type_name = "any";
    }
    /* Preserve the independently proven physical class after copying the
     * expression's contextual semantic stamp.  In an `any`-returning helper,
     * HM may label an int ternary `any` solely from the enclosing return
     * context; its local slot and subsequent typed-parameter uses stay raw. */
    if (l && raw_scalar_ternary) {
      l->is_any = false;
      l->is_f64 = false;
      l->is_f32 = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
      if (!l->type_name || !l->type_name[0])
        l->type_name = "int";
    }
    if (l && init_operator_result_known && init_operator_result_type) {
      /* Keep the selected overload's declared result class after copying the
       * expression's contextual HM stamp above. */
      l->semantic_rep = nyr_rep_for_type(b, init_operator_result_type);
      l->type_name = init_operator_result_type;
      l->is_any = l->semantic_rep == NY_SEM_REP_TAGGED_DYNAMIC;
      l->is_f64 = l->semantic_rep == NY_SEM_REP_F64;
      l->is_f32 = l->semantic_rep == NY_SEM_REP_F32;
      l->is_dict = l->semantic_rep == NY_SEM_REP_AGGREGATE ||
                   l->semantic_rep == NY_SEM_REP_OBJECT;
    }
    /* The slot's physical ABI wins over a stale joined semantic rep.  HM
     * stamps f32-parameter arithmetic with the default floating rep (f64),
     * but the store below emits f32 (`movss`) because the operands' raw ABI
     * is f32.  Recording that f64 rep here made the next read classify the
     * local as f64 and load the f32 slot through `movsd`. */
    /*
     * Same handle-init rule as the is_f64 flip above: a checker guess of
     * f64 over a handle-returning call (Builder(...) in a comma binding)
     * stamped the local f64, the inlined handle store kept its own class,
     * and the post-inline union made every load of the builder an
     * f64-classified pointer.
     */
    if (l && is_f32 && !is_any && !handle_init)
      l->semantic_rep = NY_SEM_REP_F32;
    else if (l && is_f64 && !is_any && !handle_init)
      l->semantic_rep = NY_SEM_REP_F64;
    /* An assignment keeps a dynamic slot dynamic (see prior_dynamic_slot);
     * only a declaration takes its ABI from a raw producer. */
    if (l && !canonical_dynamic_init && (v->is_decl || !prior_dynamic_slot) &&
        (indexed_raw_scalar || raw_scalar_alias || raw_len_member)) {
      l->is_any = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    /* Compatibility declarations describe bigint-to-int as dynamic, but
     * the native bridge returns a raw i64.  Preserve that physical ABI on an
     * inferred local, including values outside the tagged small-int range. */
    /*
     * A canonical dynamic initializer (a comptime block returning `.long`,
     * for example) speaks the tagged ABI by construction; the raw-bridge
     * overrides below reason about raw producers and must not reclassify
     * it.  Without this guard `rt_long`'s tagged result was stored into a
     * raw-int slot and integer compares matched the tag encoding.
     */
    if (l && !canonical_dynamic_init && (v->is_decl || !prior_dynamic_slot) &&
        i < v->exprs.len &&
        nyr_expr_is_raw_integer_conversion(b, v->exprs.data[i])) {
      l->is_any = false;
      l->is_bigint = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
      is_any = false;
    }
    if (l && !canonical_dynamic_init && (v->is_decl || !prior_dynamic_slot) &&
        raw_dynamic_read) {
      l->is_any = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    /* Integer literals are emitted as raw NYIR scalars even when the source
     * declaration is unannotated and HM keeps a conservative dynamic rep.
     * Record the physical slot ABI explicitly so later compound arithmetic
     * can stay raw and normalize only the dynamic operand. */
    if (l && (!declared_type || ny_native_type_name_is_int(declared_type)) &&
        (v->is_decl || !prior_dynamic_slot) && !l->is_bigint &&
        i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_LITERAL &&
        v->exprs.data[i]->as.literal.kind == NY_LIT_INT &&
        v->exprs.data[i]->tok.kind != NY_T_NIL) {
      l->is_any = false;
      is_f64 = false;
      is_f32 = false;
      l->is_f64 = false;
      l->is_f32 = false;
      l->scalar_class = NYIR_SCALAR_I64_RAW;
      l->scalar_class_mixed = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
      l->type_name = "int";
    }
    /* A primitive bitwise call with raw operands emits a raw NYIR word,
     * including nested bor/band/bxor calls at top level.  Its source-level
     * `any` annotation must not turn an inferred local into a tagged slot. */
    if (l && i < v->exprs.len && v->exprs.data[i] &&
        !(i < v->types.len && v->types.data[i] &&
          ny_native_type_name_is_any(v->types.data[i])) &&
        /* Assigning to a local that is already dynamic keeps its tagged slot.
         */
        (v->is_decl || !l->is_any) &&
        nyr_raw_bitwise_value(b, v->exprs.data[i], 0)) {
      is_any = false;
      l->is_any = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    /* A sequence index is materialized as a raw slot payload.  Keep that
     * fact on an inferred local so an indirect dynamic callback can box the
     * scalar exactly at its call boundary, while ordinary list writes retain
     * the raw payload. */
    /* Primitive bitwise wrappers are semantically untyped, but a raw integer
     * function can accumulate their result in a mutable scalar. Preserve the
     * producer ABI on the local slot so the next read is not decoded as a
     * tagged value.  Shifts use the same raw adapter as &, |, and ^; leaving
     * them on the conservative any path makes an odd shift result get
     * unboxed twice when it is reused by a later bitwise expression. */
    if (l && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_CALL && b->current_fn_name) {
      const char *bit_leaf = ny_native_call_leaf(v->exprs.data[i]);
      const stmt_t *owner = nyr_find_user_function(b, b->current_fn_name);
      bool raw_owner = owner && owner->as.fn.return_type &&
                       !ny_native_type_name_is_any(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_list(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_f64(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_f32(owner->as.fn.return_type);
      if (raw_owner && bit_leaf && (v->is_decl || !l->is_any) &&
          (strcmp(bit_leaf, "bor") == 0 || strcmp(bit_leaf, "band") == 0 ||
           strcmp(bit_leaf, "bxor") == 0 || strcmp(bit_leaf, "__or") == 0 ||
           strcmp(bit_leaf, "__and") == 0 || strcmp(bit_leaf, "__xor") == 0 ||
           strcmp(bit_leaf, "bshl") == 0 || strcmp(bit_leaf, "bshr") == 0 ||
           strcmp(bit_leaf, "__shl") == 0 || strcmp(bit_leaf, "__shr") == 0)) {
        is_any = false;
        l->is_any = false;
        l->semantic_rep = NY_SEM_REP_RAW_INT;
      }
    }
    /* The result of a composed mask/rotate expression has the same raw
     * scalar ABI as a primitive bitwise call.  Semantic inference often
     * labels the tree `any` because its leaves come from untyped sequences;
     * that label must not change the physical slot when the containing
     * function is explicitly scalar.  Otherwise the next arithmetic use
     * decodes the already-raw tree result a second time. */
    if (l && i < v->exprs.len && v->exprs.data[i] && b->current_fn_name) {
      const stmt_t *owner = nyr_find_user_function(b, b->current_fn_name);
      bool raw_owner = owner && owner->as.fn.return_type &&
                       !ny_native_type_name_is_any(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_list(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_f64(owner->as.fn.return_type) &&
                       !ny_native_type_name_is_f32(owner->as.fn.return_type);
      /* Like the bitwise-call rule above, an assignment into a slot that is
       * already dynamic keeps it dynamic: flipping here inside one arm of an
       * `if` left the other path's tagged word at the join (`flags = c ? K :
       * 0; if u { flags = flags | 2 }; if ix { flags = flags | 8 }` gave 9,
       * drawing glTF triangles as lines). */
      if (raw_owner && (v->is_decl || !l->is_any) &&
          nyr_expr_is_bitwise_tree(b, v->exprs.data[i], 0)) {
        is_any = false;
        l->is_any = false;
        l->semantic_rep = NY_SEM_REP_RAW_INT;
      }
    }
    /* Raw memory loads preserve machine words even when their language
     * declarations use any.  Retain that producer ABI through local slots
     * so offsets and scalar comparisons never decode the word again. */
    if (l && v->exprs.data[i] && v->exprs.data[i]->kind == NY_E_CALL) {
      const char *load_leaf = ny_native_call_leaf(v->exprs.data[i]);
      ny_native_leaf_kind_t load_kind = ny_native_leaf_kind(load_leaf);
      if (load_kind == NY_NATIVE_LEAF_LOAD8 ||
          load_kind == NY_NATIVE_LEAF_LOAD16 ||
          load_kind == NY_NATIVE_LEAF_LOAD64 ||
          load_kind == NY_NATIVE_LEAF_LOAD64_IDX) {
        l->is_any = false;
        l->semantic_rep = NY_SEM_REP_RAW_INT;
      }
    }
    /* Nullary enum members have a proven raw integer ABI even when semantic
     * inference conservatively annotates the identifier as dynamic.  Keep
     * the local slot and its consumers on that representation; otherwise a
     * later `r == 0` tags only the literal and compares unlike encodings. */
    if (l && is_scalar_enum) {
      l->is_any = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    if (l && i < v->exprs.len && v->exprs.data[i] &&
        (v->exprs.data[i]->kind == NY_E_FN ||
         v->exprs.data[i]->kind == NY_E_LAMBDA))
      l->callable_expr = v->exprs.data[i];
    if (l && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_IDENT) {
      const expr_t *init = v->exprs.data[i];
      const nyr_local_t *source_local = nyr_find_expr_local(b, init);
      /* A lexical scalar (including a parameter's synthetic binding) can
       * shadow a library function. Its spelling must never turn the scalar
       * into a callable handle when it is stored in a dynamic container. */
      if (source_local && source_local != l) {
        l->callable_expr = source_local->callable_expr;
        l->callable_name = source_local->callable_name;
      } else if (!source_local && !nyr_ident_value_binding(b, init) &&
                 nyr_find_user_function(b, init->as.ident.name)) {
        l->callable_name = init->as.ident.name;
      }
    }
    if (l && !l->callable_name && i < v->exprs.len && v->exprs.data[i]) {
      const stmt_t *function =
          nyr_namespace_function_value(b, v->exprs.data[i]);
      if (function && function->as.fn.name)
        l->callable_name = function->as.fn.name;
    }
    /*
     * A resolved bigint return type is a heap-handle ABI contract.  Re-assert
     * it after the raw-bridge overrides above: an untyped local bound from
     * `bigint_abs(...)`/`Z(...)` keeps the handle in its slot, and the
     * raw-int classification clobbered by those overrides made the next
     * bitwise/arithmetic use mangle the handle.
     */
    if (l && !canonical_dynamic_init && i < v->exprs.len && v->exprs.data[i]) {
      /*
       * canonical_dynamic_init bindings keep their tagged-any slot: the
       * `.long` builtin is DECLARED bigint but returns a tagged small int
       * when the value fits, so a static bigint classification would send
       * integer compares through the bigint bridge against a tagged word.
       */
      const char *init_type = nyr_expr_type_name(b, v->exprs.data[i]);
      bool bigint_init = init_type && ny_type_is(init_type, "bigint");
      if (!bigint_init && v->exprs.data[i]->kind == NY_E_BINARY) {
        /*
         * The operator result's own type fact can be a stale RAW_INT stamp
         * (HM refines impl `self` results through float helpers), while
         * both operands are proven bigint handles.  The handle domain is
         * then the only sound classification for the slot.
         */
        bigint_init = nyr_expr_is_bigint(b, v->exprs.data[i]->as.binary.left) &&
                      nyr_expr_is_bigint(b, v->exprs.data[i]->as.binary.right);
      }
      if (bigint_init) {
        l->is_any = false;
        l->is_bigint = true;
        /*
         * Publish the handle ABI on the local so later type queries
         * (argument prep, operator dispatch, to_str) resolve it without
         * re-deriving from the initializer.
         */
        if (!l->type_name || !l->type_name[0])
          l->type_name = "bigint";
      }
    }
    /*
     * Symmetric f64 publication: an initializer computed in the f64 domain
     * (`__flt_sqrt(...)`, float arithmetic) leaves an f64-classified
     * register; without the stamp, the first str/any consumer promotes the
     * raw IEEE bits through i64.to.f64 and prints garbage.
     */
    bool binding_has_concrete_nonfloat_type =
        l && l->type_name && !ny_native_type_name_is_any(l->type_name) &&
        !ny_native_type_name_is_f64(l->type_name) &&
        !ny_native_type_name_is_f32(l->type_name) &&
        nyr_rep_for_type(b, l->type_name) != NY_SEM_REP_UNRESOLVED &&
        nyr_rep_for_type(b, l->type_name) != NY_SEM_REP_TAGGED_DYNAMIC;
    if (l && i < v->exprs.len && v->exprs.data[i] &&
        !numeric_init_call(v->exprs.data[i]) && !prior_dynamic_slot &&
        !binding_has_concrete_nonfloat_type &&
        !(init_operator_result_known &&
          nyr_rep_for_type(b, init_operator_result_type) != NY_SEM_REP_F64 &&
          nyr_rep_for_type(b, init_operator_result_type) != NY_SEM_REP_F32) &&
        nyr_expr_is_f64(b, v->exprs.data[i])) {
      l->is_any = false;
      l->is_f64 = true;
      if (!l->type_name || !l->type_name[0])
        l->type_name = "f64";
    }
    const char *dict_decl_type = (i < v->types.len) ? v->types.data[i] : NULL;
    bool explicit_non_dict =
        dict_decl_type && *dict_decl_type &&
        !ny_native_type_name_is_any(dict_decl_type) &&
        strcmp(dict_decl_type, "dict") != 0;
    if (l && ((dict_decl_type && strcmp(dict_decl_type, "dict") == 0) ||
              (!explicit_non_dict && i < v->exprs.len &&
               nyr_expr_is_dict(b, v->exprs.data[i]))))
      l->is_dict = true;
    if (l && i < v->exprs.len && v->exprs.data[i] &&
        v->exprs.data[i]->kind == NY_E_CALL && !l->is_list && !l->is_cstr &&
        !l->is_f64 && !l->is_f32 && !l->is_any)
      l->is_dict = nyr_expr_is_dict(b, v->exprs.data[i]);
    nyr_local_t *source_list_local =
        v->exprs.data[i] && v->exprs.data[i]->kind == NY_E_IDENT
            ? nyr_find_local(b, v->exprs.data[i]->as.ident.name)
            : NULL;
    /* A resolved call declaration is the physical result contract.  The
     * expression's HM carrier can be stale (notably `any`-shaped call sites
     * which retain a typed-buffer use fact); allowing that fallback to mark a
     * concrete scalar result as a list emits a bogus length query on the
     * scalar producer.  Keep the broad expression inference for unresolved
     * calls and non-call initializers only. */
    bool concrete_nonlist_call =
        concrete_call_result && init_call_return_type &&
        !ny_native_type_name_is_list(init_call_return_type);
    bool is_list =
        !concrete_nonlist_call &&
        ((i < v->types.len && ny_native_type_name_is_list(v->types.data[i])) ||
         nyr_expr_is_list(b, v->exprs.data[i]) ||
         (source_list_local && source_list_local->is_list) ||
         (!v->is_decl && prior_local && prior_local->is_list));
    if (init_call_return_type &&
        !ny_native_type_name_is_any(init_call_return_type) &&
        !ny_native_type_name_is_list(init_call_return_type) &&
        nyr_rep_for_type(b, init_call_return_type) != NY_SEM_REP_UNRESOLVED &&
        nyr_rep_for_type(b, init_call_return_type) !=
            NY_SEM_REP_TAGGED_DYNAMIC) {
      /* The lowered call result contract also owns the local's auxiliary
       * list-length state. Clear stale contextual list facts before storing
       * the scalar; otherwise store_local_value queries a length from an
       * f64/pointer result. */
      is_list = false;
      if (l) {
        l->is_list = false;
        l->is_dyn_list = false;
        l->list_len_slot = -1;
      }
    }
    if (l && is_list && source_list_local && source_list_local != l) {
      if (source_list_local->alias_count == 0)
        source_list_local->alias_count = 1;
      if (source_list_local->alias_count < UINT32_MAX)
        source_list_local->alias_count++;
      l->alias_count = source_list_local->alias_count;
    }
    if (!is_list && init_call_fn && init_call_fn->as.fn.return_type &&
        ny_native_type_name_is_list(init_call_fn->as.fn.return_type))
      is_list = true;
    bool proven_list_shape =
        (i < v->types.len && ny_native_type_name_is_list(v->types.data[i])) ||
        (v->exprs.data[i] && v->exprs.data[i]->kind == NY_E_LIST) ||
        (source_list_local && source_list_local->is_list) ||
        (init_call_fn && init_call_fn->as.fn.return_type &&
         ny_native_type_name_is_list(init_call_fn->as.fn.return_type) &&
         !ny_native_type_name_is_dyn_list(init_call_fn->as.fn.return_type));
    /* Indexing produces an element, not a copy of the indexed container.
     * In particular, an untyped list may hold integers, and promoting every
     * `xs[i]` assignment to a list here makes scalar temporaries acquire the
     * list ABI (emitting clone/len calls for values such as fannkuch's `k`).
     * A list-of-lists declaration carries its shape through the declared type
     * and therefore does not need this broad inference fallback. */
    if (l && is_list && !l->is_list) {
      l->is_list = true;
      l->list_len_slot = b->next_local_slot++;
    }
    if (l && is_list && !is_any)
      l->semantic_rep = NY_SEM_REP_TYPED_BUFFER;
    if (l && is_list && proven_list_shape &&
        !(i < v->types.len && v->types.data[i] &&
          ny_native_type_name_is_any(v->types.data[i])))
      l->is_any = false;
    const char *inferred_init_type =
        (i < v->exprs.len && v->exprs.data[i])
            ? nyr_expr_type_name(b, v->exprs.data[i])
            : NULL;
    bool typed_scalar_list =
        prior_typed_scalar_list ||
        (i < v->types.len && v->types.data[i] &&
         ny_native_type_name_is_list(v->types.data[i]) &&
         !ny_native_type_name_is_dyn_list(v->types.data[i])) ||
        (init_call_fn && init_call_fn->as.fn.return_type &&
         ny_native_type_name_is_list(init_call_fn->as.fn.return_type) &&
         !ny_native_type_name_is_dyn_list(init_call_fn->as.fn.return_type)) ||
        (!v->is_mut && inferred_init_type &&
         ny_native_type_name_is_list(inferred_init_type) &&
         !ny_native_type_name_is_dyn_list(inferred_init_type) &&
         !nyr_list_literal_has_bool(v->exprs.data[i]));
    if (l && is_list) {
      l->is_dyn_list = prior_dyn_list ||
                       (!typed_scalar_list &&
                        ((i < v->types.len &&
                          ny_native_type_name_is_dyn_list(v->types.data[i])) ||
                         nyr_expr_is_dyn_list(b, v->exprs.data[i])));
      /* A list-shaped value returned by a dynamic call/member access has no
       * compile-time element stride. Treat it as descriptor-backed so later
       * `.get`/index reads decode raw elem-8 payloads exactly once. Explicit
       * `list<T>` declarations remain on the typed scalar path. */
      if (!typed_scalar_list && v->exprs.data[i] &&
          (v->exprs.data[i]->kind == NY_E_CALL ||
           v->exprs.data[i]->kind == NY_E_MEMCALL))
        l->is_dyn_list = true;
      if (v->is_mut && !typed_scalar_list && v->exprs.data[i] &&
          v->exprs.data[i]->kind == NY_E_LIST)
        l->is_dyn_list = true;
      /* Only immutable declarations have a stable literal. Publishing a
       * reassignment here makes p = [p[0], y, p[2]] resolve its own RHS
       * while classifying the reads of the previous p. */
      l->list_literal = v->is_decl && !v->is_mut
                            ? nyr_resolve_list_literal(b, v->exprs.data[i], 0)
                            : NULL;
      /* An empty-list declaration is the one shape whose element
       * representation is genuinely undetermined: the first append decides
       * it.  Record that start for mut locals too (their list_literal is
       * deliberately NULL) so a raw-int append can promote the local to
       * the elem-8 facts. */
      if (v->exprs.data[i] && v->exprs.data[i]->kind == NY_E_LIST &&
          v->exprs.data[i]->as.list_like.len == 0)
        l->list_started_empty = true;
      /* `xs = append(xs, <proven-int>)` through the stdlib helper is the
       * common append-built int list shape.  The helper call lowers (and
       * later inlines) with the raw append ABI, so the first such
       * assignment settles the receiver's representation: promote it to
       * the elem-8 scalar facts here, before the statement's indexed
       * consumers lower.  Single-use: the empty-start flag is consumed,
       * and any tagged/dynamic append re-marks the list dynamic. */
      if (!v->is_decl && l->list_started_empty && l->is_dyn_list &&
          v->names.len == 1 && v->exprs.len == 1 && v->exprs.data[i] &&
          v->exprs.data[i]->kind == NY_E_CALL &&
          v->exprs.data[i]->as.call.args.len == 2 &&
          !v->exprs.data[i]->as.call.args.data[0].name &&
          !v->exprs.data[i]->as.call.args.data[1].name) {
        const expr_t *call = v->exprs.data[i];
        const char *leaf = ny_native_call_leaf(call);
        const expr_t *recv = call->as.call.args.data[0].val;
        const expr_t *item = call->as.call.args.data[1].val;
        if (leaf && strcmp(leaf, "append") == 0 && recv &&
            recv->kind == NY_E_IDENT && recv->as.ident.name &&
            strcmp(recv->as.ident.name, v->names.data[i]) == 0 && item &&
            item->kind != NY_E_CALL && item->kind != NY_E_MEMCALL &&
            item->kind != NY_E_LIST && !nyr_expr_is_cstr(b, item) &&
            !nyr_expr_is_f64(b, item) && !nyr_expr_is_f32(b, item) &&
            !nyr_expr_is_any(b, item)) {
          l->is_dyn_list = false;
          l->is_any = false;
          l->type_name = "list<int>";
          l->semantic_rep = NY_SEM_REP_TYPED_BUFFER;
          l->list_started_empty = false;
        }
      }
    }
    if (l)
      l->dict_literal =
          v->is_mut ? NULL : nyr_resolve_dict_literal(b, v->exprs.data[i], 0);
    if (typed_scalar_list)
      l->list_literal = NULL;
    int64_t declared_fin_bound =
        i < v->types.len ? ny_native_resolve_fin_bound(b, v->types.data[i]) : 0;
    expr_t *init = v->exprs.data[i];
    int val = -1;
    bool init_arith_raw = false;
    int64_t saved_list_elem_size = b->current_list_elem_size;
    const char *decl_type = i < v->types.len ? v->types.data[i] : NULL;
    b->current_list_elem_size =
        is_list && decl_type && ny_native_type_name_is_list(decl_type) &&
                !ny_native_type_name_is_dyn_list(decl_type) &&
                v->exprs.data[i] && v->exprs.data[i]->kind == NY_E_LIST &&
                v->exprs.data[i]->as.list_like.len == 0
            ? 8
            : 0;
    b->current_list_elem_int = is_list && decl_type && init &&
                               init->kind == NY_E_LIST &&
                               strcmp(decl_type, "list<int>") == 0;
    if (pre_vals) {
      val = pre_vals[i];
      /*
       * A comma-bound scalar local stores the raw representation (`mut a, b =
       * 0, 0` then `a, b = pair.get(0), pair.get(1)`).  A dynamic right-hand
       * side (any-classified call such as a dict/list `.get`) yields the
       * tagged value; decode once so the raw slot holds the true scalar
       * (otherwise the bound name reads 23 where the source said 11).
       */
      /* Float slots (`mut a, b = 0.0, 0.0` then `a, b = l.get(0), ...`) take
       * the ordinary f64 conversion below; an i64 decode here truncated
       * -1.5 to -1 (halved glTF scene bounds in the engine). */
      if (val >= 0 && !is_any && !is_f64 && !is_f32 && v->exprs.data[i] &&
          (prior_raw_integer_slot || v->exprs.data[i]->kind == NY_E_CALL ||
           v->exprs.data[i]->kind == NY_E_MEMCALL) &&
          nyr_value_scalar_class(b, val) != NYIR_SCALAR_I64_RAW &&
          !nyr_expr_is_bigint(b, v->exprs.data[i]) &&
          !nyr_expr_is_f64(b, v->exprs.data[i]) &&
          !nyr_expr_is_f32(b, v->exprs.data[i]) &&
          !nyr_expr_is_cstr(b, v->exprs.data[i]) &&
          !nyr_expr_is_list(b, v->exprs.data[i]) &&
          !nyr_expr_is_dict(b, v->exprs.data[i]) &&
          !nyr_expr_is_bool(b, v->exprs.data[i])) {
        val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1, 0);
        if (val < 0)
          return false;
      }
    } else if (is_f64 && init && init->kind == NY_E_LITERAL &&
               init->as.literal.kind == NY_LIT_FLOAT)
      val = nyr_emit_const_f64(b, init->as.literal.as.f);
    else if (is_f32 && init && init->kind == NY_E_LITERAL &&
             init->as.literal.kind == NY_LIT_FLOAT)
      val = nyr_emit_const_f32(b, init->as.literal.as.f);
    else if (typed_scalar_list && init && init->kind == NY_E_CALL &&
             init->as.call.callee && init->as.call.callee->kind == NY_E_IDENT &&
             init->as.call.callee->as.ident.name &&
             (strcmp(init->as.call.callee->as.ident.name, "list") == 0 ||
              strcmp(init->as.call.callee->as.ident.name, "core.list") == 0) &&
             init->as.call.args.len == 1 && !init->as.call.args.data[0].name) {
      /* Preserve `list(n)`'s contract: n reserves capacity but does not add
       * logical elements. Indexed stores can materialize values through the
       * runtime setter when the destination is preallocated. */
      int arg = nyr_lower_int_value(b, init->as.call.args.data[0].val);
      if (arg < 0)
        return false;
      val = nyr_emit_runtime_call(b, "rt_list_new_raw", arg, -1, -1, 1, 0);
    } else if (is_f64 && init && init->kind == NY_E_TERNARY) {
      /* Normalize conditional arms before joining them into the declared
       * machine-f64 slot.  Lowering the ordinary ternary first would merge
       * tagged and raw representations into an ambiguous i64 word. */
      val = nyr_lower_f64_arg(b, init);
    } else {
      bool saved_index_for_any = b->index_for_any_call;
      if (is_any && init && init->kind == NY_E_INDEX)
        b->index_for_any_call = true;
      val = nyr_lower_expr(b, init);
      b->index_for_any_call = saved_index_for_any;
      /*
       * Representation fact captured before any other lowering runs: an
       * integer binary producer leaves a raw i64 even for a dynamic source
       * expression, and the any-slot boxing below must consult this instead
       * of re-deriving it syntactically.  The pointer match proves the fact
       * describes this initializer, not a nested or stale expression.
       */
      init_arith_raw = init && init->kind == NY_E_BINARY &&
                       b->last_arith_expr == init && b->last_arith_raw;
      bool init_arith_tagged = init && init->kind == NY_E_BINARY &&
                               b->last_arith_expr == init &&
                               b->last_arith_tagged;
      /* A dynamic slot stays dynamic: its type name can be a stale `int`
       * fact from the declaration's literal (`mut any k = 0`). */
      bool raw_integer_call_initializer =
          !v->is_decl && prior_local && !prior_dynamic_slot &&
          prior_local->type_name &&
          ny_native_type_name_is_int(prior_local->type_name) && init &&
          init->kind == NY_E_CALL && nyr_expr_has_raw_int_abi(b, init, 0);
      /* A runtime builtin with a raw integer ABI (`__open_raw`) returns a
       * raw word whatever HM inferred for it; an inferred local holding it
       * stays raw, or `def fd = __open_raw(...)` relabels fd 5 as a tagged
       * word that `__write_off` decodes as fd 2. */
      bool raw_builtin_initializer =
          v->is_decl && !declared_type && is_any && init &&
          init->kind == NY_E_CALL && init->as.call.callee &&
          init->as.call.callee->kind == NY_E_IDENT &&
          init->as.call.callee->as.ident.name &&
          strncmp(init->as.call.callee->as.ident.name, "__", 2) == 0 &&
          val >= 0 && nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_RAW;
      bool inferred_raw_integer_initializer =
          (v->is_decl && !declared_type && is_any && init &&
           init->kind == NY_E_CALL && nyr_expr_has_raw_int_abi(b, init, 0)) ||
          raw_builtin_initializer;
      if (raw_integer_call_initializer || inferred_raw_integer_initializer) {
        /* A typed raw slot remains raw when an inferred direct call returns a
         * proven raw integer. HM can conservatively stamp that call dynamic;
         * allowing the stale stamp to drive assignment boxing makes the next
         * loop iteration read a tagged word as a scalar. */
        is_any = false;
        is_f64 = false;
        is_f32 = false;
        if (l) {
          l->is_any = false;
          l->is_f64 = false;
          l->is_f32 = false;
          l->semantic_rep = NY_SEM_REP_RAW_INT;
          if (inferred_raw_integer_initializer)
            l->type_name = "int";
        }
      }
      if (init_arith_tagged && !(!v->is_decl && prior_raw_integer_slot) &&
          !(i < v->types.len && v->types.data[i] && v->types.data[i][0])) {
        /* A dynamic operator's lowered result ABI is authoritative for an
         * inferred local.  In particular, `def v = dynamic_vec / 2.0` may
         * produce a vector handle even though the float literal made the
         * source expression look scalar before operator dispatch.  An
         * existing raw integer slot keeps its storage contract and decodes
         * the tagged result at the assignment boundary below. */
        is_any = true;
        is_f64 = false;
        is_f32 = false;
        if (l) {
          l->is_any = true;
          l->is_f64 = false;
          l->is_f32 = false;
          l->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
          if (!l->type_name || !l->type_name[0])
            l->type_name = "any";
        }
      }
      /*
       * The integer arithmetic emitter can prove a raw result even when HM
       * left an inferred binding at `any` (notably SHA-256's rotate/xor
       * temporaries).  Apply that producer fact before the dynamic-slot
       * boxing below: boxing the raw word here makes every later local read
       * take the tagged path and corrupts bitwise algorithms.  An explicitly
       * declared `any` still owns the dynamic ABI and is boxed as usual.
       */
      /* Not for an assignment into a slot that already holds tagged words
       * (the declaration of an untyped-parameter copy): retyping it raw
       * mid-loop mixed tagged and raw words in the loop phi
       * (`b = b % p0` made m3(5, 18) return 1).  The raw result is boxed
       * at the store instead.  A slot whose stores were decoded raw
       * (holds_tagged false) still retypes, or `k += 1` after
       * `mut k = ints[i]` stored tagged into a raw phi. */
      if (init_arith_raw && !init_arith_tagged && !declared_type && l &&
          (v->is_decl || !prior_dynamic_slot || !l->holds_tagged ||
           l->is_capture)) {
        is_any = false;
        is_f64 = false;
        is_f32 = false;
        l->is_any = false;
        l->is_f64 = false;
        l->is_f32 = false;
        l->semantic_rep = NY_SEM_REP_RAW_INT;
        if (!l->type_name || !l->type_name[0] ||
            strcmp(l->type_name, "any") == 0)
          l->type_name = "int";
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event(
              "native-abi",
              "function=%s local=%s producer=i64-raw "
              "decision=keep-inferred-local-raw reason=binary-result-class",
              b->current_fn_name ? b->current_fn_name : "<entry>", name);
      }
      if (val >= 0) {
        if (raw_dynamic_read &&
            !(init && init->semantic.resolved &&
              init->semantic.rep == NY_SEM_REP_RAW_INT) &&
            !nyr_expr_is_f64(b, init) && !nyr_expr_is_f32(b, init) &&
            !nyr_expr_is_cstr(b, init) && !nyr_expr_is_bool(b, init)) {
          val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                      NYIR_SCALAR_I64_RAW);
          if (val < 0)
            return false;
          is_any = false;
        }
        /* A tagged index read stored into an inferred scalar local must be
         * decoded regardless of the source container's static/list-literal
         * appearance. The lowered value class is the storage ABI authority;
         * explicit `any` locals keep the tagged value and proven scalar-list
         * reads are already raw. */
        /* A top-level append-built elem-8 list was already read through the
         * raw accessor.  Its conservative dynamic-list fact must not decode
         * odd scalar payloads a second time when binding an alias. */
        if (val >= 0 && !is_any &&
            nyr_value_scalar_class(b, val) != NYIR_SCALAR_I64_RAW && init &&
            init->kind == NY_E_INDEX && !promoted_top_mut_index &&
            init->as.index.target &&
            !nyr_index_read_is_proven_scalar(b, init) && !is_f64 && !is_f32 &&
            !is_cstr && !is_bool && !nyr_expr_is_bytes(b, init) &&
            !nyr_expr_is_list(b, init) && !nyr_expr_is_dict(b, init)) {
          val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                      NYIR_SCALAR_I64_RAW);
          if (val < 0)
            return false;
          if (l) {
            l->is_any = false;
            l->semantic_rep = NY_SEM_REP_RAW_INT;
          }
        }
        /*
         * An untyped callee returns the tagged dynamic ABI, but inference can
         * refine this initializer (and therefore the receiving scalar local)
         * to a raw integer.  Decode exactly once at the store boundary so the
         * local's raw storage holds the true scalar (def r = square(7) then
         * keeps 49, not the tagged encoding 99).
         */
        if (!is_any && !bigint_result_overrides_inferred_type &&
            /* BigInt values are tagged handles even though several native
             * arithmetic paths consume their payload as i64.  The source
             * return contract of bigint_from_str is already tagged; decoding
             * it here stores a truncated payload in the BigInt local. */
            !(declared_type && ny_type_is(declared_type, "bigint")) &&
            !raw_bitwise_update && !nyr_raw_bitwise_value(b, init, 0) && init &&
            init->kind == NY_E_CALL) {
          const stmt_t *init_callee = init->semantic.canonical_callee_stmt;
          if ((!init_callee || init_callee->kind != NY_S_FUNC) &&
              init->as.call.callee &&
              init->as.call.callee->kind == NY_E_IDENT &&
              init->as.call.callee->as.ident.name) {
            /* A lambda-valued binding has no user function under its name;
             * resolve the synthetic function so its TAGGED_DYNAMIC return
             * fact drives the decode below (def r = add_one(41) must keep
             * 42, not the tagged encoding 85). */
            const nyr_local_t *callable_local =
                nyr_find_expr_local(b, init->as.call.callee);
            const expr_t *callable = NULL;
            if (callable_local) {
              if (callable_local->callable_name)
                init_callee =
                    nyr_find_user_function(b, callable_local->callable_name);
              callable = callable_local->callable_expr;
              if (!init_callee && callable) {
                ny_native_lambda_entry_t *lambda = ny_native_lambda_find(
                    ny_native_lambda_cache_for(b), callable);
                if (lambda && lambda->fn)
                  init_callee = lambda->fn;
              }
            } else {
              init_callee = nyr_find_user_function(
                  b, init->as.call.callee->as.ident.name);
              if (!init_callee) {
                const expr_t *global = nyr_find_top_level_value(
                    b, init->as.call.callee->as.ident.name);
                if (global &&
                    (global->kind == NY_E_LAMBDA || global->kind == NY_E_FN))
                  callable = global;
                ny_native_lambda_entry_t *lambda =
                    callable ? ny_native_lambda_find(
                                   ny_native_lambda_cache_for(b), callable)
                             : NULL;
                if (lambda && lambda->fn)
                  init_callee = lambda->fn;
              }
            }
          }
          if (!is_list && !is_f64 && !is_f32 && init_callee &&
              init_callee->kind == NY_S_FUNC &&
              init_callee->as.fn.return_semantic.resolved &&
              init_callee->as.fn.return_semantic.rep ==
                  NY_SEM_REP_TAGGED_DYNAMIC &&
              nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED &&
              /* The expression-level representation is authoritative when
               * lowering has already selected a raw bridge (for example
               * `to_int(any)`).  Decoding that result again changes 1 to 0,
               * and is not a valid ABI conversion.  The raw-scalar check
               * shares that authority: a call site can carry a stale RAW_INT
               * stamp from HM specialization while the callee's body returns
               * the tagged word, and only a genuinely raw producer may skip
               * the decode. */
              (!init->semantic.resolved ||
               init->semantic.rep != NY_SEM_REP_RAW_INT ||
               !nyr_expr_is_raw_scalar(b, init, 0)) &&
              !nyr_expr_is_raw_integer_conversion(b, init) &&
              !nyr_expr_is_raw_int(init) && !nyr_expr_is_f64(b, init) &&
              !nyr_expr_is_f32(b, init) && !nyr_expr_is_bigint(b, init) &&
              !nyr_expr_is_cstr(b, init) && !nyr_expr_is_list(b, init) &&
              !nyr_expr_is_dict(b, init) && !nyr_expr_is_bool(b, init)) {
            val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                        NYIR_SCALAR_I64_RAW);
            if (val < 0)
              return false;
          }
        }
        /*
         * Element reads (.get/.pop on a list, dict, or any receiver) return
         * the tagged dynamic payload.  A scalar local receiving one must
         * store the decoded value, otherwise `a = pair.get(0)` binds the
         * encoded word (23) where the source element is 11.
         */
        if (!is_any && val >= 0 && init && init->kind == NY_E_MEMCALL &&
            init->as.memcall.name &&
            (strcmp(init->as.memcall.name, "get") == 0 ||
             strcmp(init->as.memcall.name, "pop") == 0) &&
            nyr_value_scalar_class(b, val) != NYIR_SCALAR_I64_RAW &&
            !nyr_expr_is_f64(b, init) && !nyr_expr_is_f32(b, init) &&
            !nyr_expr_is_cstr(b, init) && !nyr_expr_is_bytes(b, init) &&
            !nyr_expr_is_range(b, init) && !nyr_expr_is_bool(b, init)) {
          val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                      NYIR_SCALAR_I64_RAW);
          if (val < 0)
            return false;
        }
        /* A typed tbuf `.get` returns a raw slot even when the destination is
         * explicitly `any`. Cross the dynamic boundary once here; otherwise
         * odd scalar payloads are mistaken for tagged values and nested
         * container/string elements become invalid handles. */
        if (is_any && val >= 0 && init && init->kind == NY_E_MEMCALL &&
            init->as.memcall.name &&
            (strcmp(init->as.memcall.name, "get") == 0 ||
             strcmp(init->as.memcall.name, "pop") == 0) &&
            nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_RAW &&
            !nyr_expr_is_f64(b, init) && !nyr_expr_is_f32(b, init) &&
            !nyr_expr_is_cstr(b, init) && !nyr_expr_is_bytes(b, init) &&
            !nyr_expr_is_bool(b, init)) {
          val = nyr_emit_runtime_call(b, "rt_tag", val, -1, -1, 1, 0);
          if (val < 0)
            return false;
        }
        /*
         * Subscript reads on a dictionary keep the tagged dynamic slot word
         * (mirroring .get).  A scalar local receiving one decodes exactly
         * here, or `def int n = d["k"]` stores the encoded word and later
         * raw arithmetic doubles it.
         */
        if (!is_any && val >= 0 && init && init->kind == NY_E_INDEX &&
            init->as.index.target &&
            (nyr_expr_is_dict(b, init->as.index.target) ||
             (init->as.index.target->kind == NY_E_IDENT &&
                      init->as.index.target->as.ident.name &&
                      nyr_find_local(b, init->as.index.target->as.ident.name)
                  ? nyr_find_local(b, init->as.index.target->as.ident.name)
                        ->is_dict
                  : false)) &&
            !nyr_expr_is_f64(b, init) && !nyr_expr_is_f32(b, init) &&
            !nyr_expr_is_cstr(b, init) && !nyr_expr_is_bool(b, init)) {
          val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                      NYIR_SCALAR_I64_RAW);
          if (val < 0)
            return false;
        }
        /*
         * Coerce an initializer whose expression type differs from the
         * declared scalar type.  `def f64 y = <f32 expr>` widens via
         * f32->f64; `def f32 y = <f64 expr>` narrows via f64->f32.  A float
         * literal bound to f32 was already emitted as a F32 constant above.
         */
        bool init_is_f64 = nyr_expr_is_f64(b, init);
        bool init_is_f32 = nyr_expr_is_f32(b, init);
        if (is_f64 && init && init->kind == NY_E_LITERAL &&
            init->as.literal.kind == NY_LIT_FLOAT) {
          init_is_f64 = true;
          init_is_f32 = false;
        }
        /*
         * Whole-number float literals lower as integer constants.  Force
         * numeric conversion for these; otherwise the raw int word is
         * stored directly into the f64 slot.
         */
        bool init_whole_float =
            init && init->kind == NY_E_LITERAL &&
            init->as.literal.kind == NY_LIT_FLOAT &&
            init->as.literal.as.f == (double)(int64_t)init->as.literal.as.f;
        if (init_whole_float) {
          init_is_f64 = false;
          init_is_f32 = false;
        }
        /*
         * Operator dispatch is the representation authority for overloaded
         * arithmetic.  When the selected operator declares an f64 return,
         * the lowered call already yields machine f64; converting it as i64
         * would reinterpret the IEEE bits as an integer.
         */
        if (!init_is_f64 && !init_is_f32 && init && init->kind == NY_E_BINARY &&
            init->as.binary.op) {
          const stmt_t *init_op = nyr_find_operator(b, init);
          if (init_op && init_op->as.oper.return_type &&
              ny_native_type_name_is_f64(init_op->as.oper.return_type))
            init_is_f64 = true;
        }
        if (is_f64 && init_is_f32 && !init_is_f64)
          val = nyr_emit_f32_to_f64(b, val);
        else if (is_f64 && !init_is_f64 && !init_is_f32) {
          /*
           * A declared f64 local owns the machine-f64 ABI — but only a
           * NUMERIC initializer may be converted into it.  A handle-valued
           * call (`Builder(count*4+8)` in a comma binding) decoded through
           * rt_any_to_f64 stored garbage in the local, and every later
           * load of the builder read an f64-classified pointer
           * (float-cmp-oracle / linpack builder corruption).
           */
          bool numeric_init =
              init && (init->kind == NY_E_LITERAL ||
                       init->kind == NY_E_BINARY || init->kind == NY_E_UNARY ||
                       (init->kind == NY_E_CALL && init->semantic.resolved &&
                        init->semantic.rep == NY_SEM_REP_F64));
          if (nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED)
            /*
             * The emitted producer stayed in the canonical tagged domain
             * (the rt_any_mul bridge and siblings): decode the dynamic at
             * this boundary instead of SIToFP-converting the handle word.
             */
            val = nyr_emit_runtime_call(b, "rt_any_to_f64", val, -1, -1, 1,
                                        NYIR_SCALAR_F64);
          else if (nyr_expr_is_any(b, init) && numeric_init)
            val = nyr_emit_runtime_call(b, "rt_any_to_f64", val, -1, -1, 1,
                                        NYIR_SCALAR_F64);
          else if (numeric_init || !init)
            val = nyr_emit_i64_to_f64(b, val);
          /* Non-numeric init (handle-returning call): store the word
           * as-is; register classes carry the representation to consumers. */
        } else if (is_f32 && init_is_f64 && !init_is_f32)
          val = nyr_emit_f64_to_f32(b, val);
      }
    }
    b->current_list_elem_size = saved_list_elem_size;
    b->current_list_elem_int = false;
    if (val < 0)
      return false;
    /*
     * Inferred mutable scalar slots retain their raw-i64 ABI after declaration.
     * A later read can still arrive as a tagged integer when source facts are
     * conservative; decode at the assignment boundary instead of storing the
     * tagged word into the established raw slot.
     */
    if (!v->is_decl && prior_raw_integer_slot && !is_any &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED && init &&
        !nyr_expr_is_bigint(b, init) && !nyr_expr_is_f64(b, init) &&
        !nyr_expr_is_f32(b, init) && !nyr_expr_is_cstr(b, init) &&
        !nyr_expr_is_bytes(b, init) && !nyr_expr_is_list(b, init) &&
        !nyr_expr_is_dict(b, init) && !nyr_expr_is_tuple(b, init) &&
        !nyr_expr_is_range(b, init) && !nyr_expr_is_bool(b, init)) {
      val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                  NYIR_SCALAR_I64_RAW);
      if (val < 0)
        return false;
    }
    /* Typed managed-handle locals can be initialized from an `any` branch
     * of a conditional. Decode tagged immediates while preserving handles,
     * matching the conversion already used for these formal carriers at
     * call boundaries. */
    ny_sem_rep_t declared_rep = declared_type
                                    ? nyr_rep_for_type(b, declared_type)
                                    : NY_SEM_REP_UNRESOLVED;
    if (declared_type &&
        (declared_rep == NY_SEM_REP_OBJECT ||
         declared_rep == NY_SEM_REP_AGGREGATE ||
         declared_rep == NY_SEM_REP_TYPED_BUFFER ||
         declared_rep == NY_SEM_REP_POINTER ||
         declared_rep == NY_SEM_REP_CLOSURE) &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED &&
        !(declared_rep == NY_SEM_REP_TYPED_BUFFER &&
          nyr_peek_list_len_fact(b, val) >= 0)) {
      nyr_scalar_class_t target_class =
          ny_native_scalar_class_from_sem_rep(declared_rep);
      val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                  target_class);
      if (val < 0)
        return false;
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "native-abi",
            "function=%s local=%s action=decode-tagged-handle target=%s "
            "reason=typed-local-initializer",
            b->current_fn_name ? b->current_fn_name : "<entry>", name,
            nyr_scalar_class_name(target_class));
    }
    /* Inference can give an unannotated local a list-handle ABI from its
     * fallback (`def xs = record.get("items", [])`) even though the dynamic
     * lookup itself returns a tagged handle. Normalize that handle at the
     * local boundary, just as an explicitly declared `list<T>` does; dynamic
     * element layout does not change the physical list-handle carrier. */
    if (!declared_type && is_list && l && l->is_list &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED &&
        nyr_peek_list_len_fact(b, val) < 0) {
      val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                  NYIR_SCALAR_TYPED_BUFFER);
      if (val < 0)
        return false;
    }
    /* A dictionary mutation can return through the dynamic runtime ABI even
     * when its receiver/result establishes an inferred dictionary local.
     * Publish the handle class at the store, not just on later loads: otherwise
     * store-class resolution restores TAGGED after call lowering has already
     * selected the object formal. This is a handle refinement, not integer
     * decoding; the dictionary pointer's bits remain unchanged. */
    if (!declared_type && l && l->is_dict && !is_any &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED) {
      val = nyr_ir_emit(&b->nyir,
                        (nyr_inst_t){.op = NYIR_COPY,
                                     .dst = -1,
                                     .a = val,
                                     .b = -1,
                                     .scalar_class = NYIR_SCALAR_OBJECT});
      if (val < 0)
        return false;
    }
    /* A nominal runtime object can flow through a conditional PHI whose
     * aggregate arm gives the joined temporary the broader aggregate class.
     * The typed declaration is the representation boundary: retain the same
     * machine word while publishing the concrete object carrier to its slot. */
    if (declared_rep == NY_SEM_REP_OBJECT && val >= 0 &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_AGGREGATE) {
      val = nyr_ir_emit(&b->nyir,
                        (nyr_inst_t){.op = NYIR_COPY,
                                     .dst = -1,
                                     .a = val,
                                     .b = -1,
                                     .scalar_class = NYIR_SCALAR_OBJECT});
      if (val < 0)
        return false;
    }
    /* A pointer-typed local can be initialized by a low-level load whose
     * producer is still stamped as raw i64 (for example envp's indexed
     * pointer load). Preserve the declared pointer carrier in SSA so passing
     * it to a dynamic `any` formal is recognized as a handle-word move rather
     * than rejected as an implicit integer boxing conversion. */
    if (declared_rep == NY_SEM_REP_POINTER && val >= 0 &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_RAW) {
      val = nyr_ir_emit(&b->nyir,
                        (nyr_inst_t){.op = NYIR_COPY,
                                     .dst = -1,
                                     .a = val,
                                     .b = -1,
                                     .scalar_class = NYIR_SCALAR_POINTER});
      if (val < 0)
        return false;
    }
    /* Explicit raw integer locals are an ABI boundary. Calls to helpers with
     * dynamic/legacy declarations and arithmetic on `any` fields can still
     * produce a tagged word even when the destination is declared `int`.
     * Decode based on the emitted value class so the local and later raw
     * integer formals agree. */
    if (!is_any && declared_type && ny_native_type_name_is_int(declared_type) &&
        !ny_type_is(declared_type, "bigint") && !nyr_expr_is_bigint(b, init) &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED) {
      val = nyr_emit_runtime_call(b, "rt_any_to_i64", val, -1, -1, 1,
                                  NYIR_SCALAR_I64_RAW);
      if (val < 0)
        return false;
      if (l)
        l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    /* An `any` local owns the canonical dynamic representation. The actual
     * NYIR producer class is authoritative here: an inline intrinsic may have
     * a public `any` type while its native lowering produces a raw float.
     * Boxing based only on the AST annotation misses that case and leaves
     * IEEE bits in a slot that later arithmetic treats as a tagged value. */
    /* Reassigning a float local keeps its slot width: `n /= len` with an
     * f64 `len` narrows the quotient into an f32 `n` instead of re-typing
     * the slot, which left an f32/f64 mixed slot and a phi that merged both
     * register classes (glTF vertex normals read back as zero). */
    if (!v->is_decl && !prior_dynamic_slot && val >= 0 &&
        (prior_f32_slot || prior_f64_slot)) {
      nyr_scalar_class_t assigned = nyr_value_scalar_class(b, val);
      /* A dynamic producer (`1.5 * pow(..)` goes through rt_any_mul) stored
       * into a float slot must be decoded here; left tagged, the if/else
       * phi reinterpreted the box pointer as a double on the LLVM route and
       * the EXR half-float LUT (and every HDR sky) decoded to zero. */
      if (assigned == NYIR_SCALAR_I64_TAGGED) {
        val = nyr_emit_runtime_call(b, "rt_any_to_f64", val, -1, -1, 1,
                                    NYIR_SCALAR_F64);
        if (val < 0)
          return false;
        assigned = NYIR_SCALAR_F64;
      }
      /* An integer assigned into a float slot is converted: `if r < 0
       * { r = 0 }` on an f64 parameter left raw 0 on one edge of the merge,
       * and later reads took the f64 bits as an integer (every
       * gfx.draw_sector call returned early). */
      bool int_source =
          assigned == NYIR_SCALAR_I64_RAW && init &&
          ((init->kind == NY_E_LITERAL && init->as.literal.kind == NY_LIT_INT &&
            init->tok.kind != NY_T_NIL) ||
           (init->semantic.resolved && init->semantic.rep == NY_SEM_REP_RAW_INT));
      if (int_source) {
        val = nyr_emit_i64_to_f64(b, val);
        if (val >= 0 && prior_f32_slot)
          val = nyr_emit_f64_to_f32(b, val);
      } else if (prior_f32_slot && assigned == NYIR_SCALAR_F64)
        val = nyr_emit_f64_to_f32(b, val);
      else if (prior_f64_slot && assigned == NYIR_SCALAR_F32)
        val = nyr_emit_f32_to_f64(b, val);
      if (val < 0)
        return false;
    }
    nyr_scalar_class_t init_scalar_class = nyr_value_scalar_class(b, val);
    /* An `any` destination owns the tagged-word slot ABI even when HM
     * propagated an f64 fact from a dynamic accessor's fallback argument.
     * The emitted producer class below decides whether boxing is needed. */
    if (declared_type && ny_native_type_name_is_any(declared_type)) {
      is_any = true;
      is_f64 = false;
      is_f32 = false;
      if (l) {
        l->is_any = true;
        l->is_f64 = false;
        l->is_f32 = false;
        l->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
      }
    }
    /*
     * An inferred scalar's physical storage follows its lowered producer.
     * Contextual HM facts can classify an integer-returning helper such as
     * min(3, xs.len) as f64; keeping that fact makes later int arguments
     * decode a raw i64 local as though it held IEEE bits. Declared and
     * explicitly dynamic slots retain their source-level contracts.
     */
    if (!declared_type && !is_any && !is_bool && !is_cstr && !is_list && l &&
        !l->is_dict && !l->is_bigint &&
        (v->is_decl || prior_raw_integer_slot) &&
        init_scalar_class == NYIR_SCALAR_I64_RAW) {
      is_f64 = false;
      is_f32 = false;
      l->is_any = false;
      l->is_f64 = false;
      l->is_f32 = false;
      l->scalar_class = NYIR_SCALAR_I64_RAW;
      l->scalar_class_mixed = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
      if (!l->type_name || !l->type_name[0] ||
          ny_native_type_name_is_f64(l->type_name) ||
          ny_native_type_name_is_f32(l->type_name))
        l->type_name = "int";
    }
    /* An inferred binding follows a concrete handle producer just as it
     * follows a concrete floating producer.  Keeping __malloc, dict, or
     * buffer results in a generic `any` local loses the exact ABI fact and
     * makes later loads falsely tagged; dynamic producers remain tagged.
     * Clear the fallback `any` spelling too: store and argument classification
     * consult that name as well as the representation flag. */
    /*
     * The generic clone answers whatever container it was given, and its
     * object class only says "a handle". Taking that for a dictionary sent
     * indexed stores into a cloned list through the dictionary entry, which
     * dropped them. Unless the source is known to be one, the copy stays
     * dynamic and each access asks the value.
     */
    const expr_t *clone_init = i < v->exprs.len ? v->exprs.data[i] : NULL;
    bool unknown_clone =
        clone_init && init_scalar_class == NYIR_SCALAR_OBJECT &&
        clone_init->kind == NY_E_MEMCALL && clone_init->as.memcall.name &&
        clone_init->as.memcall.args.len == 0 &&
        strcmp(clone_init->as.memcall.name, "clone") == 0 &&
        !nyr_expr_is_dict(b, clone_init);
    if (!declared_type && l && unknown_clone && !l->is_list) {
      l->is_any = is_any = true;
      l->type_name = "any";
      l->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
    }
    if (!declared_type && l && !unknown_clone &&
        (init_scalar_class == NYIR_SCALAR_STRING ||
         init_scalar_class == NYIR_SCALAR_TYPED_BUFFER ||
         init_scalar_class == NYIR_SCALAR_OBJECT ||
         init_scalar_class == NYIR_SCALAR_POINTER ||
         init_scalar_class == NYIR_SCALAR_CLOSURE ||
         init_scalar_class == NYIR_SCALAR_AGGREGATE)) {
      l->is_any = false;
      if (ny_native_type_name_is_any(l->type_name))
        l->type_name = NULL;
      l->semantic_rep =
          init_scalar_class == NYIR_SCALAR_STRING ? NY_SEM_REP_STRING
          : init_scalar_class == NYIR_SCALAR_TYPED_BUFFER
              ? NY_SEM_REP_TYPED_BUFFER
          : init_scalar_class == NYIR_SCALAR_OBJECT  ? NY_SEM_REP_OBJECT
          : init_scalar_class == NYIR_SCALAR_POINTER ? NY_SEM_REP_POINTER
          : init_scalar_class == NYIR_SCALAR_CLOSURE ? NY_SEM_REP_CLOSURE
                                                     : NY_SEM_REP_AGGREGATE;
      is_any = false;
    }
    bool init_is_machine_float = init_scalar_class == NYIR_SCALAR_F64 ||
                                 init_scalar_class == NYIR_SCALAR_F32;
    bool init_returns_f64 =
        ny_native_type_name_is_f64(init_call_return_type) ||
        (init_call_fn && init_call_fn->kind == NY_S_FUNC &&
         ((init_call_fn->as.fn.return_semantic.resolved &&
           init_call_fn->as.fn.return_semantic.rep == NY_SEM_REP_F64 &&
           ny_sem_rep_coherent_with_type(init_call_fn->as.fn.return_type,
                                         NY_SEM_REP_F64)) ||
          ny_native_type_name_is_f64(init_call_fn->as.fn.return_type)));
    bool init_returns_f32 =
        ny_native_type_name_is_f32(init_call_return_type) ||
        (init_call_fn && init_call_fn->kind == NY_S_FUNC &&
         ((init_call_fn->as.fn.return_semantic.resolved &&
           init_call_fn->as.fn.return_semantic.rep == NY_SEM_REP_F32 &&
           ny_sem_rep_coherent_with_type(init_call_fn->as.fn.return_type,
                                         NY_SEM_REP_F32)) ||
          ny_native_type_name_is_f32(init_call_fn->as.fn.return_type)));
    if (!declared_type && init_scalar_class == NYIR_SCALAR_I64_RAW) {
      /* Overloaded scalar helpers can have a conservative float HM return
       * fact even when lowering selected their raw-integer implementation.
       * Do not let that source-level fallback overwrite the producer ABI. */
      init_returns_f64 = false;
      init_returns_f32 = false;
    }
    bool init_is_known_float =
        init_is_machine_float || init_returns_f64 || init_returns_f32;
    /* The emitted producer class is the final authority for a local's
     * physical representation. Stale HM/list facts can otherwise make an
     * inferred f32/f64 call result look like a typed buffer and cause the
     * list-length companion slot to query the floating value as a pointer. */
    if (init_is_known_float && !prior_dynamic_slot) {
      bool result_is_f64 =
          (prior_local && !v->is_decl && prior_f64_slot)
              ? true
          : (prior_local && !v->is_decl && prior_f32_slot)
              ? false
          : (declared_type && ny_native_type_name_is_f64(declared_type))
              ? true
          : (declared_type && ny_native_type_name_is_f32(declared_type))
              ? false
              : (init_returns_f64 ||
                 (!init_returns_f32 &&
                  init_scalar_class == NYIR_SCALAR_F64));
      is_list = false;
      if (l) {
        l->type_name = result_is_f64 ? "f64" : "f32";
        l->is_any = false;
        l->is_f64 = result_is_f64;
        l->is_f32 = !result_is_f64;
        l->semantic_rep = result_is_f64 ? NY_SEM_REP_F64 : NY_SEM_REP_F32;
        l->is_list = false;
        l->is_dyn_list = false;
        l->list_len_slot = -1;
      }
    }
    /*
     * A machine-float slot contract must receive machine-float bits. When
     * the operator lowering kept a dynamic operand in the canonical tagged
     * domain (the rt_any_mul bridge and siblings), decode at this boundary
     * instead of storing the tagged handle word under the f64/f32 stamp.
     */
    if (init_is_known_float && init_scalar_class == NYIR_SCALAR_I64_TAGGED &&
        val >= 0) {
      int as_f64 = nyr_emit_runtime_call(b, "rt_any_to_f64", val, -1, -1, 1,
                                         NYIR_SCALAR_F64);
      if (as_f64 < 0)
        return false;
      bool slot_wants_f32 = init_returns_f32 && !init_returns_f64;
      val = slot_wants_f32 ? nyr_emit_f64_to_f32(b, as_f64) : as_f64;
      if (val < 0)
        return false;
      init_scalar_class = slot_wants_f32 ? NYIR_SCALAR_F32 : NYIR_SCALAR_F64;
    }
    bool init_is_dynamic_carrier =
        init_scalar_class == NYIR_SCALAR_I64_TAGGED ||
        init_scalar_class == NYIR_SCALAR_STRING ||
        init_scalar_class == NYIR_SCALAR_TYPED_BUFFER ||
        init_scalar_class == NYIR_SCALAR_OBJECT ||
        init_scalar_class == NYIR_SCALAR_POINTER ||
        init_scalar_class == NYIR_SCALAR_CLOSURE ||
        init_scalar_class == NYIR_SCALAR_AGGREGATE;
    /* An unannotated binding follows the emitted producer ABI when semantic
     * inference retained a broader `any`/unknown result type. The later local
     * loads and arithmetic dispatch must consume the same scalar class. */
    if (!declared_type && !is_any && init_is_machine_float) {
      is_f64 = init_scalar_class == NYIR_SCALAR_F64;
      is_f32 = init_scalar_class == NYIR_SCALAR_F32;
      if (l) {
        l->is_f64 = is_f64;
        l->is_f32 = is_f32;
        l->semantic_rep = is_f64 ? NY_SEM_REP_F64 : NY_SEM_REP_F32;
      }
    }
    if (is_any && init && !init_is_dynamic_carrier &&
        ((!canonical_dynamic_init && nyr_expr_is_f64(b, init)) ||
         init_is_machine_float)) {
      int as_f64 = init_scalar_class == NYIR_SCALAR_F32
                       ? nyr_emit_f32_to_f64(b, val)
                       : val;
      int bits = as_f64 < 0 ? -1
                            : nyr_emit_runtime_call(b, "rt_f64_bits", as_f64,
                                                    -1, -1, 1, 0);
      val = bits < 0 ? -1
                     : nyr_emit_runtime_call(b, "rt_flt_box_val", bits, -1, -1,
                                             1, 0);
      if (val < 0)
        return false;
    }
    /* An explicitly dynamic local owns the tagged value ABI. Native scalar
     * expressions stay raw during evaluation, so normalize them at the `any`
     * boundary: integers with `rt_tag`, booleans with `nyr_box_bool`. Without
     * this boundary, `def any x = 42` stores 42 instead of tagged 85, while
     * raw false is confused with the nil/zero representation. */
    bool init_is_bool = init && nyr_expr_is_bool(b, init);
    if (is_any && init && val >= 0 &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_RAW && init_is_bool) {
      val = nyr_box_bool(b, val);
      if (val < 0)
        return false;
    }
    if (is_any && init && val >= 0 &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_RAW &&
        !init_is_bool &&
        ((!canonical_dynamic_init && nyr_expr_is_raw_int(init)) ||
         nyr_raw_bitwise_value(b, init, 0) ||
         nyr_expr_is_raw_integer_conversion(b, init))) {
      val = nyr_emit_runtime_call(b, "rt_tag", val, -1, -1, 1, 0);
      if (val < 0)
        return false;
    }
    /* Dynamic arithmetic is the same story with the producer's own fact:
     * typing stamps `t1 - t0` TAGGED_DYNAMIC while the integer emitter keeps
     * the raw payload, and the predicates above may classify the node as
     * canonical dynamic, so the raw word used to reach the any slot
     * unboxed (printed as <ptr>, retyped "unknown").  The emitter fact is
     * authoritative for binary nodes: box exactly once when it says raw. */
    if (is_any && init_arith_raw && val >= 0 &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_RAW &&
        !nyr_expr_is_raw_int(init)) {
      val = nyr_emit_runtime_call(b, "rt_tag", val, -1, -1, 1, 0);
      if (val < 0)
        return false;
    }
    /*
     * An explicit nominal declaration owns its slot ABI even when the
     * initializer is dynamically typed. Keep the declared representation on
     * the local so later loads cannot inherit a contextual scalar guess.
     */
    if (l && declared_type && !ny_native_type_name_is_any(declared_type) &&
        (declared_rep == NY_SEM_REP_OBJECT ||
         declared_rep == NY_SEM_REP_AGGREGATE) &&
        strcmp(declared_type, "set") != 0) {
      l->type_name = declared_type;
      l->semantic_rep = declared_rep;
      l->is_any = false;
      l->is_f64 = false;
      l->is_f32 = false;
      is_f64 = false;
      is_f32 = false;
      l->is_dict = declared_rep == NY_SEM_REP_OBJECT ||
                   strcmp(declared_type, "dict") == 0 ||
                   ny_type_vector_dimension(declared_type) > 0;
      l->is_bigint = false;
      is_any = false;
    }
    /* The integer emitter may resolve a dynamically typed binary expression
     * to a raw i64 even when typing left the AST fact TAGGED_DYNAMIC or
     * UNKNOWN. Preserve that physical representation on inferred scalar
     * locals so later calls and global stores make the same boxing decision
     * as the initializer. Explicit any locals were boxed above and retain
     * their tagged ABI. */
    if (l && !is_any && init_arith_raw) {
      l->is_any = false;
      l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    /* A comptime numeric operation may preserve a BigInt object even when
     * the receiving declaration explicitly owns an `int` slot.  Convert by
     * representation, not through the tagged-int decoder (which would halve
     * an odd raw i64), so small bigint results remain ordinary native ints. */
    if (!is_any && !is_f64 && !is_f32 && i < v->types.len && v->types.data[i] &&
        ny_native_type_name_is_int(v->types.data[i]) && init &&
        nyr_expr_is_bigint(b, init)) {
      /*
       * Some BigInt expressions cross the dynamic-to-scalar boundary while
       * lowering (for example a comptime block around `"ABC".long`).  The
       * producer may already be a raw call result, constant, or raw scalar
       * expression; feeding it to rt_bigint_to_i64_raw again interprets odd
       * payloads as tagged immediates and halves them.
       */
      if (nyr_value_scalar_class(b, val) != NYIR_SCALAR_I64_RAW &&
          !nyr_value_is_untagged_i64_call(b, val) &&
          !nyr_expr_is_raw_scalar(b, init, 0)) {
        val =
            nyr_emit_runtime_call(b, "rt_bigint_to_i64_raw", val, -1, -1, 1, 0);
        if (val < 0)
          return false;
      }
      if (l) {
        l->is_any = false;
        l->is_bigint = false;
        l->semantic_rep = NY_SEM_REP_RAW_INT;
      }
    }
    if (is_any && init && init->kind == NY_E_INDEX && init->as.index.target &&
        init->as.index.target->kind == NY_E_IDENT &&
        init->as.index.target->as.ident.name) {
      nyr_local_t *index_local =
          nyr_find_local(b, init->as.index.target->as.ident.name);
      if (index_local && (index_local->is_dyn_list ||
                          (index_local->type_name &&
                           strcmp(index_local->type_name, "seq") == 0)))
        l->raw_dynamic_index = true;
    }
    /* The canonical sequence bridge yields the dynamic value/len/tag word
     * even when its use-site semantic refines to RAW_INT.  Mark such defs so
     * callback arguments seed a real length and skip the second tag. */
    if (is_any && init && init->kind == NY_E_CALL && init->as.call.callee &&
        init->as.call.callee->as.ident.name) {
      const char *init_sym = ny_native_runtime_symbol_for_expr(
          init->as.call.callee->as.ident.name, NULL, init);
      if (init_sym && strcmp(init_sym, "rt_tbuf_index_any_raw") == 0)
        l->raw_dynamic_index = true;
    }
    /* A C-string local can receive a tagged result from a dynamic operator
     * even when HM labels the expression as `str` (for example, joining a
     * string loaded from an `any` list). Preserve the local's raw string ABI
     * based on the emitted carrier, not only the AST annotation. */
    if (!v->is_decl && l->is_any && l->is_cstr && assignment_rhs &&
        !nyr_expr_is_cstr(b, assignment_rhs))
      l->is_cstr = false;
    if (l->is_cstr && !l->is_any && init && val >= 0 &&
        nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "native-abi",
            "function=%s local=%s value_class=i64-tagged "
            "decision=decode-into-cstr-slot",
            b->current_fn_name ? b->current_fn_name : "<entry>", name);
      val = nyr_emit_runtime_call(b, "rt_any_to_cstr", val, -1, -1, 1, 0);
      if (val < 0)
        return false;
    }
    /* A declared integer local has a raw-i64 storage contract. Earlier
     * semantic joins may have marked its slot dynamic because the initializer
     * came from an any-returning helper; after the conversion above, restore
     * the declared class before recording the store and its later loads. */
    if (declared_type && ny_native_type_name_is_int(declared_type)) {
      is_any = false;
      if (l) {
        l->is_any = false;
        l->is_f64 = false;
        l->is_f32 = false;
        l->semantic_rep = NY_SEM_REP_RAW_INT;
      }
    }
    /* Explicit float declarations own the local's storage ABI. In
     * particular, an f32-returning call widened for `def f64 x = ...` must
     * leave the slot classified as f64 after the semantic-expression joins
     * above. Otherwise LOAD_LOCAL inherits the f32 class from the producer
     * and later ABI checks reject a valid f64 argument/return. */
    if (declared_type && ny_native_type_name_is_f64(declared_type)) {
      is_any = false;
      is_f64 = true;
      is_f32 = false;
      if (l) {
        l->type_name = declared_type;
        l->is_any = false;
        l->is_f64 = true;
        l->is_f32 = false;
        l->semantic_rep = NY_SEM_REP_F64;
      }
    } else if (declared_type && ny_native_type_name_is_f32(declared_type)) {
      is_any = false;
      is_f64 = false;
      is_f32 = true;
      if (l) {
        l->type_name = declared_type;
        l->is_any = false;
        l->is_f64 = false;
        l->is_f32 = true;
        l->semantic_rep = NY_SEM_REP_F32;
      }
    }
    /* Later expression-semantic propagation can restore HM's stale numeric
     * rep after the call-return decision above. Reassert the physical tagged
     * BigInt ABI at the point where this initializer is committed to its
     * local slot. */
    if (l && !v->is_decl && prior_bigint_slot && !declared_type) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "native-abi",
            "function=%s local=%s previous_slot=bigint "
            "decision=preserve-mutable-bigint-slot",
            b->current_fn_name ? b->current_fn_name : "<entry>", name);
      l->type_name = "bigint";
      l->is_any = false;
      l->is_f64 = false;
      l->is_f32 = false;
      l->is_cstr = false;
      l->is_bigint = true;
      l->is_dict = false;
      l->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
    }
    if (l && bigint_result_overrides_inferred_type) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "native-abi",
            "function=%s local=%s inferred=%s call_return=bigint "
            "decision=preserve-tagged-bigint-result",
            b->current_fn_name ? b->current_fn_name : "<entry>", name,
            declared_type ? declared_type : "<none>");
      l->type_name = "bigint";
      l->is_any = false;
      l->is_f64 = false;
      l->is_f32 = false;
      l->is_cstr = false;
      l->is_bigint = true;
      l->is_dict = false;
      l->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
    }
    if ((indexed_raw_scalar || raw_scalar_alias || raw_len_member) &&
        val >= 0) {
      /* The expression's cached semantic scalar class may have been stamped
       * tagged before the list-layout proof was available.  Carry the proved
       * physical ABI on the producer itself before STORE_LOCAL records its
       * reaching class; otherwise a later tagged boundary can elide boxing. */
      nyr_inst_t *producer = (nyr_inst_t *)nyr_val_def_lookup(b, val);
      if (producer && producer->scalar_class != NYIR_SCALAR_I64_RAW) {
        producer->scalar_class = NYIR_SCALAR_I64_RAW;
        nyr_type_inc_touch(b, (size_t)(producer - b->nyir.data));
      }
    }
    /* A dynamic local keeps tagged words: box a raw result stored into it. */
    if (!v->is_decl && l->is_any && val >= 0 && assignment_rhs) {
      if (nyr_expr_is_bool(b, assignment_rhs)) {
        if (!nyr_value_is_dynamic(b, val))
          val = nyr_box_bool(b, val);
      } else if (nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_RAW) {
        val = nyr_emit_runtime_call(b, "rt_tag", val, -1, -1, 1,
                                    NYIR_SCALAR_I64_TAGGED);
      }
      if (val < 0)
        return false;
    }
    /*
     * Bool locals hold raw 0/1, but a comparison on a dynamic value yields a
     * boxed boolean, whose false is nonzero and would branch as true.
     */
    if (l->is_bool && (v->is_decl || !l->is_any) && val >= 0 &&
        nyr_value_is_dynamic(b, val)) {
      val = nyr_emit_truthy(b, val);
      if (val < 0)
        return false;
      l->is_any = false;
      l->type_name = "bool";
      l->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    if (b->options && b->options->debug_locals > 0 && l->type_name)
      (void)nyr_ir_func_debug_var_type(&b->nyir, l->slot, l->type_name);
    int pre_store_list_len =
        (l->is_list && l->list_len_slot >= 0) ? nyr_peek_list_len_fact(b, val)
                                              : -1;
    if (!nyr_store_local_value(b, l->slot, val))
      return false;
    /* A local list keeps its current logical length in a companion slot for
     * bounds checks and for the extra list argument passed across native
     * calls.  Initializing a list from a call result creates a fresh local
     * slot, so the callee's length fact cannot be assumed to accompany the
     * returned pointer.  Seed it from a known fact when available, otherwise
     * read the length from the actual sequence value. */
    if (l->is_list && l->list_len_slot >= 0) {
      int list_len =
          pre_store_list_len >= 0 ? pre_store_list_len
                                  : nyr_peek_list_len_fact(b, val);
      /* `append(xs, value)` mutates xs and the builtin call lowering updates
       * xs' companion length slot from the same proven post-append value.
       * Reuse that value when the assignment simply writes the returned
       * handle back to the same local. This avoids a redundant runtime length
       * query without carrying facts through arbitrary aliases or calls. */
      bool canonical_stdlib_append =
          init && init->kind == NY_E_CALL &&
          init->semantic.canonical_callee_stmt &&
          init->semantic.canonical_callee_stmt->kind == NY_S_FUNC &&
          ny_is_stdlib_tok(init->semantic.canonical_callee_stmt->tok);
      if (list_len < 0 && init && init->kind == NY_E_CALL &&
          init->as.call.callee && init->as.call.callee->kind == NY_E_IDENT &&
          init->as.call.callee->as.ident.name &&
          (!nyr_user_defined_fn(b, init->as.call.callee->as.ident.name) ||
           canonical_stdlib_append) &&
          (strcmp(init->as.call.callee->as.ident.name, "append") == 0 ||
           strcmp(init->as.call.callee->as.ident.name, "core.append") == 0) &&
          init->as.call.args.len == 2 && !init->as.call.args.data[0].name &&
          !init->as.call.args.data[1].name && init->as.call.args.data[0].val &&
          init->as.call.args.data[0].val->kind == NY_E_IDENT &&
          init->as.call.args.data[0].val->as.ident.name &&
          strcmp(init->as.call.args.data[0].val->as.ident.name, name) == 0)
        list_len = nyr_load_local_value(b, l->list_len_slot);
      if (list_len < 0) {
        /* A list-returning dynamic helper can be tagged at this point even
         * though the destination local is statically a list. rt_len accepts
         * either representation; rt_tbuf_len_raw is the raw-handle ABI. */
        const char *len_fn =
            nyr_value_scalar_class(b, val) == NYIR_SCALAR_I64_TAGGED
                ? "rt_len"
                : "rt_tbuf_len_raw";
        list_len = nyr_emit_runtime_call(b, len_fn, val, -1, -1, 1, 0);
      }
      if (list_len < 0 ||
          !nyr_store_local_value(b, l->list_len_slot, list_len) ||
          !nyr_record_list_len_fact(b, val, list_len))
        return false;
    }
    /*
     * A candidate has one owner: a mutable declaration from a NUL-free string
     * literal. Any subsequent ordinary identifier read clears this bit.
     */
    l->sb_candidate =
        v->is_decl && v->is_mut && nyr_str_lit_cstr_len_ok(init, NULL);
    l->static_string_literal = v->is_decl && !v->is_mut && init &&
                                       init->kind == NY_E_LITERAL &&
                                       init->as.literal.kind == NY_LIT_STR
                                   ? init
                                   : NULL;
    if (declared_fin_bound > 0 && l->fin_bound == 0)
      l->fin_bound = declared_fin_bound;
    b->last_value = val;
  }
  return true;
}

static bool nyr_lower_if(nyr_builder_t *b, const stmt_t *s) {
  if (s->as.iff.init && !nyr_lower_stmt(b, s->as.iff.init))
    return false;
  /*
   * Statement-only `if` has no expression result.  Do not synthesize a
   * merge local from the prior statement's value: that can mix unrelated
   * scalar types across the branch (for example f64 work before int code).
   */
  if (!s->as.iff.alt) {
    int then_label = b->next_label++;
    int end_label = b->next_label++;
    bool entry_return = b->emitted_return;
    int entry_last_value = b->last_value;
    if (!nyr_lower_cond_branch(b, s->as.iff.test, then_label, end_label) ||
        !nyr_emit_label(b, then_label))
      return false;
    b->emitted_return = false;
    if (!nyr_lower_scoped_body(b, s->as.iff.conseq))
      return false;
    if (!b->emitted_return && !nyr_emit_br(b, end_label))
      return false;
    if (!nyr_emit_label(b, end_label))
      return false;
    b->emitted_return = entry_return;
    b->last_value = entry_last_value;
    return true;
  }
  int then_label = b->next_label++;
  int else_label = b->next_label++;
  int merge_label = b->next_label++;
  if (!nyr_lower_cond_branch(b, s->as.iff.test, then_label, else_label) ||
      !nyr_emit_label(b, then_label))
    return false;

  int result_slot = nyr_temp_slot(b);
  bool has_alt = s->as.iff.alt != NULL;
  bool entry_return = b->emitted_return;
  int entry_last_value = b->last_value;

  /*
   * If no else, pre-store entry_last_value as the false-branch result.
   */
  if (!has_alt && !entry_return && entry_last_value >= 0 &&
      !nyr_store_local_value(b, result_slot, entry_last_value))
    return false;

  /*
   * Then branch.
   */
  b->emitted_return = false;
  if (!nyr_lower_scoped_body(b, s->as.iff.conseq))
    return false;
  bool conseq_returns = b->emitted_return;
  int conseq_merged_val = -1;
  if (!conseq_returns) {
    int conseq_val = b->last_value;
    conseq_merged_val = conseq_val;
    if (conseq_val >= 0 && !nyr_store_local_value(b, result_slot, conseq_val))
      return false;

    /*
     * Jump to the merge point (before end_label) so both branches converge
     * before the shared load.local.
     */
    if (!nyr_emit_br(b, merge_label))
      return false;
  }
  if (!nyr_emit_label(b, else_label))
    return false;

  /*
   * Else branch.
   */
  b->emitted_return = false;
  b->last_value = entry_last_value;
  if (has_alt && !nyr_lower_scoped_body(b, s->as.iff.alt))
    return false;
  bool alt_returns = b->emitted_return;
  if (!alt_returns && has_alt) {
    int alt_val = b->last_value;
    /*
     * The merge slot is shared by both arms, so arms whose float-ness differs
     * (an f64 assignment against a call or a stale entry value) would join an
     * f64 with a tagged value in one type-map root and taint both.  Keep the
     * merge for compatible arms (every path then defines the slot) and leave
     * the alternative's store out otherwise; a statement-level chain never
     * reads that value.
     */
    bool stale_conflict = false;
    if (alt_val >= 0 && conseq_merged_val >= 0) {
      nyr_scalar_class_t ac = nyr_value_scalar_class(b, alt_val);
      nyr_scalar_class_t cc = nyr_value_scalar_class(b, conseq_merged_val);
      bool af = ac == NYIR_SCALAR_F64 || ac == NYIR_SCALAR_F32;
      bool cf = cc == NYIR_SCALAR_F64 || cc == NYIR_SCALAR_F32;
      stale_conflict = af != cf;
    }
    if (alt_val >= 0 && !stale_conflict &&
        !nyr_store_local_value(b, result_slot, alt_val))
      return false;
  }

  /*
   * Merge point: both branches converge here.
   */
  b->emitted_return =
      entry_return || (has_alt && conseq_returns && alt_returns);
  if (!b->emitted_return) {
    if (!nyr_emit_label(b, merge_label))
      return false;
  }
  int merged = nyr_load_local_value(b, result_slot);
  if (merged < 0)
    return false;
  b->last_value = merged;
  return true;
}
static bool numeric_init_call(const expr_t *e) {
  return e && e->kind == NY_E_CALL && e->semantic.resolved &&
         (e->semantic.rep == NY_SEM_REP_F64 ||
          e->semantic.rep == NY_SEM_REP_F32 ||
          e->semantic.rep == NY_SEM_REP_RAW_INT);
}

static bool nyr_lower_guard(nyr_builder_t *b, const stmt_t *s) {
  if (s->as.guard.name && s->as.guard.value) {
    char from_fn[256];
    const char *type_name = s->as.guard.type_name;
    const char *from_name = NULL;
    if (type_name) {
      while (*type_name == '?')
        type_name++;
      if (type_name[0] == '*')
        type_name++;
      snprintf(from_fn, sizeof(from_fn), "%s_from", type_name);
      from_name = from_fn;
    }
    expr_t *val_expr = s->as.guard.value;
    call_arg_t arg = {.val = val_expr};
    expr_t callee = {.kind = NY_E_IDENT, .tok = s->tok};
    callee.as.ident.name = from_name;
    expr_t from_call = {.kind = NY_E_CALL, .tok = s->tok};
    from_call.as.call.callee = &callee;
    from_call.as.call.args.data = &arg;
    from_call.as.call.args.len = 1;
    from_call.as.call.args.cap = 1;

    bool has_from_fn = from_name && nyr_find_user_function(b, from_name);
    int value = nyr_lower_expr(b, has_from_fn ? &from_call : val_expr);
    if (value < 0)
      return false;
    nyr_local_t *local = nyr_bind_local(b, s->as.guard.name);
    if (!local)
      return false;
    local->slot = b->next_local_slot++;
    if (!nyr_store_local_value(b, local->slot, value))
      return false;
    int pass_label = b->next_label++;
    int fail_label = b->next_label++;
    if (!nyr_emit_br_if(b, value, pass_label) || !nyr_emit_br(b, fail_label) ||
        !nyr_emit_label(b, fail_label))
      return false;
    b->emitted_return = false;
    if (!nyr_lower_scoped_body(b, s->as.guard.fallback))
      return false;
    if (!b->emitted_return && !nyr_emit_br(b, pass_label))
      return false;
    b->emitted_return = false;
    return nyr_emit_label(b, pass_label);
  } else if (s->as.guard.value) {
    int cond = nyr_lower_expr(b, s->as.guard.value);
    if (cond < 0)
      return false;
    int pass_label = b->next_label++;
    int fail_label = b->next_label++;
    if (!nyr_emit_br_if(b, cond, pass_label) || !nyr_emit_br(b, fail_label) ||
        !nyr_emit_label(b, fail_label))
      return false;
    b->emitted_return = false;
    if (!nyr_lower_scoped_body(b, s->as.guard.fallback))
      return false;
    if (!b->emitted_return && !nyr_emit_br(b, pass_label))
      return false;
    b->emitted_return = false;
    return nyr_emit_label(b, pass_label);
  }
  return true;
}

/*
 * Recognize the canonical bounded builder loop
 *
 *   mut xs = []
 *   mut i = 0
 *   while i < N {
 *      xs = append(xs, value(i))
 *      i += 1
 *   }
 *
 * when N is an immutable integer bound and value(i) is a raw scalar that
 * does not observe xs.  The source loop writes every slot exactly once, so a
 * sized scalar tbuf plus direct stores is representation-equivalent while
 * avoiding the append capacity/header protocol on every iteration.  Keeping
 * this proof in statement lowering also means the generated list length is
 * correct before any following consumer sees the value.
 */
static bool nyr_bounded_fill_bound_expr(nyr_builder_t *b, const expr_t *e) {
  if (!b || !e)
    return false;
  if (e->kind == NY_E_LITERAL)
    return e->as.literal.kind == NY_LIT_INT && e->tok.kind != NY_T_NIL;
  if (e->kind != NY_E_IDENT || !e->as.ident.name)
    return false;
  const nyr_local_t *local = nyr_find_local(b, e->as.ident.name);
  if (local)
    return !local->semantic_mutable && !local->is_any && !local->is_f64 &&
           !local->is_f32 && !local->is_cstr && !local->is_list &&
           !local->is_dict;
  const expr_t *resolved = nyr_find_top_level_value(b, e->as.ident.name);
  return resolved && resolved != e && resolved->kind == NY_E_LITERAL &&
         resolved->as.literal.kind == NY_LIT_INT &&
         resolved->tok.kind != NY_T_NIL;
}

static bool nyr_bounded_fill_i64_expr(const expr_t *e, const char *index_name) {
  if (!e || !index_name)
    return false;
  if (e->kind == NY_E_LITERAL)
    return e->as.literal.kind == NY_LIT_INT && e->tok.kind != NY_T_NIL;
  if (e->kind == NY_E_IDENT)
    return e->as.ident.name && strcmp(e->as.ident.name, index_name) == 0;
  if (e->kind == NY_E_UNARY && e->as.unary.op &&
      (strcmp(e->as.unary.op, "+") == 0 || strcmp(e->as.unary.op, "-") == 0 ||
       strcmp(e->as.unary.op, "~") == 0))
    return nyr_bounded_fill_i64_expr(e->as.unary.right, index_name);
  if (e->kind != NY_E_BINARY || !e->as.binary.op)
    return false;
  const char *op = e->as.binary.op;
  bool raw_op =
      strcmp(op, "+") == 0 || strcmp(op, "-") == 0 || strcmp(op, "*") == 0 ||
      strcmp(op, "%") == 0 || strcmp(op, "&") == 0 || strcmp(op, "|") == 0 ||
      strcmp(op, "^") == 0 || strcmp(op, "<<") == 0 || strcmp(op, ">>") == 0;
  return raw_op && nyr_bounded_fill_i64_expr(e->as.binary.left, index_name) &&
         nyr_bounded_fill_i64_expr(e->as.binary.right, index_name);
}

static bool nyr_bounded_fill_is_module_entry(const nyr_builder_t *b) {
  return b && b->current_fn_name && strcmp(b->current_fn_name, "rt_main") == 0;
}

static bool nyr_match_bounded_scalar_append(
    nyr_builder_t *b, const stmt_t *list_decl, const stmt_t *index_decl,
    const stmt_t *loop, const char **list_name_out, const char **index_name_out,
    const expr_t **item_out, const expr_t **bound_expr_out) {
  if (!b || !list_decl || !index_decl || !loop || !list_name_out ||
      !index_name_out || !item_out || !bound_expr_out ||
      /* Entry bindings remain observable while module initialization runs. */
      nyr_bounded_fill_is_module_entry(b) || list_decl->kind != NY_S_VAR ||
      index_decl->kind != NY_S_VAR || loop->kind != NY_S_WHILE)
    return false;

  const stmt_var_t *lv = &list_decl->as.var;
  const stmt_var_t *iv = &index_decl->as.var;
  if (!lv->is_decl || !lv->is_mut || lv->names.len != 1 || lv->exprs.len != 1 ||
      !lv->names.data[0] || !lv->exprs.data[0] ||
      lv->exprs.data[0]->kind != NY_E_LIST ||
      lv->exprs.data[0]->as.list_like.len != 0 || !iv->is_decl || !iv->is_mut ||
      iv->names.len != 1 || iv->exprs.len != 1 || !iv->names.data[0] ||
      !iv->exprs.data[0] || iv->exprs.data[0]->kind != NY_E_LITERAL ||
      iv->exprs.data[0]->as.literal.kind != NY_LIT_INT ||
      iv->exprs.data[0]->as.literal.as.i != 0)
    return false;

  const char *list_name = lv->names.data[0];
  const char *index_name = iv->names.data[0];
  const expr_t *test = loop->as.whl.test;
  if (loop->as.whl.init || loop->as.whl.update || !test ||
      test->kind != NY_E_BINARY || !test->as.binary.op ||
      strcmp(test->as.binary.op, "<") != 0 || !test->as.binary.left ||
      test->as.binary.left->kind != NY_E_IDENT ||
      !test->as.binary.left->as.ident.name ||
      strcmp(test->as.binary.left->as.ident.name, index_name) != 0 ||
      !nyr_bounded_fill_bound_expr(b, test->as.binary.right))
    return false;

  const stmt_t *body = loop->as.whl.body;
  if (!body || body->kind != NY_S_BLOCK || body->as.block.body.len != 2)
    return false;
  const stmt_t *append_stmt = body->as.block.body.data[0];
  const stmt_t *inc_stmt = body->as.block.body.data[1];
  if (!append_stmt || append_stmt->kind != NY_S_VAR ||
      append_stmt->as.var.is_decl || append_stmt->as.var.names.len != 1 ||
      append_stmt->as.var.exprs.len != 1 ||
      !append_stmt->as.var.names.data[0] ||
      strcmp(append_stmt->as.var.names.data[0], list_name) != 0 ||
      !append_stmt->as.var.exprs.data[0] ||
      append_stmt->as.var.exprs.data[0]->kind != NY_E_CALL)
    return false;

  const expr_t *append = append_stmt->as.var.exprs.data[0];
  const char *leaf = ny_native_call_leaf(append);
  if (!leaf || strcmp(leaf, "append") != 0 || append->as.call.args.len != 2 ||
      append->as.call.args.data[0].name || append->as.call.args.data[1].name)
    return false;
  const expr_t *recv = append->as.call.args.data[0].val;
  const expr_t *item = append->as.call.args.data[1].val;
  if (!recv || recv->kind != NY_E_IDENT || !recv->as.ident.name ||
      strcmp(recv->as.ident.name, list_name) != 0 || !item ||
      nyr_expr_uses_ident(b, item, list_name) ||
      !nyr_bounded_fill_i64_expr(item, index_name))
    return false;

  if (!inc_stmt || inc_stmt->kind != NY_S_VAR || inc_stmt->as.var.is_decl ||
      inc_stmt->as.var.names.len != 1 || inc_stmt->as.var.exprs.len != 1 ||
      !inc_stmt->as.var.names.data[0] ||
      strcmp(inc_stmt->as.var.names.data[0], index_name) != 0)
    return false;
  const expr_t *inc = inc_stmt->as.var.exprs.data[0];
  if (!inc || inc->kind != NY_E_BINARY || !inc->as.binary.op ||
      strcmp(inc->as.binary.op, "+") != 0 || !inc->as.binary.left ||
      inc->as.binary.left->kind != NY_E_IDENT ||
      !inc->as.binary.left->as.ident.name ||
      strcmp(inc->as.binary.left->as.ident.name, index_name) != 0 ||
      !inc->as.binary.right || inc->as.binary.right->kind != NY_E_LITERAL ||
      inc->as.binary.right->as.literal.kind != NY_LIT_INT ||
      inc->as.binary.right->as.literal.as.i != 1)
    return false;

  *list_name_out = list_name;
  *index_name_out = index_name;
  *item_out = item;
  *bound_expr_out = test->as.binary.right;
  return true;
}

static bool nyr_lower_bounded_scalar_append(nyr_builder_t *b,
                                            const stmt_t *list_decl,
                                            const stmt_t *index_decl,
                                            const stmt_t *loop) {
  const char *list_name = NULL;
  const char *index_name = NULL;
  const expr_t *item = NULL;
  const expr_t *bound_expr = NULL;
  if (!nyr_match_bounded_scalar_append(b, list_decl, index_decl, loop,
                                       &list_name, &index_name, &item,
                                       &bound_expr))
    return false;

  nyr_local_t *list_local = nyr_bind_local(b, list_name);
  nyr_local_t *index_local = nyr_bind_local(b, index_name);
  if (!list_local || !index_local)
    return false;
  list_local->is_list = true;
  list_local->is_dyn_list = false;
  list_local->is_any = false;
  list_local->semantic_rep = NY_SEM_REP_TYPED_BUFFER;
  index_local->is_any = false;
  index_local->semantic_rep = NY_SEM_REP_RAW_INT;

  int bound = nyr_lower_expr(b, bound_expr);
  int list = bound < 0 ? -1
                       : nyr_emit_runtime_call(b, "rt_list_new_sized_uninit",
                                               bound, -1, -1, 1, 0);
  if (list < 0 || !nyr_record_list_len_fact(b, list, bound) ||
      !nyr_store_local_value(b, list_local->slot, list))
    return false;
  int zero = nyr_emit_const(b, 0);
  if (zero < 0 || !nyr_store_local_value(b, index_local->slot, zero))
    return false;

  int entry_last_value = zero;
  bool entry_return = b->emitted_return;
  int head_label = b->next_label++;
  int body_label = b->next_label++;
  int end_label = b->next_label++;
  if (!nyr_emit_label(b, head_label))
    return false;
  int index = nyr_load_local_value(b, index_local->slot);
  int cond = index < 0
                 ? -1
                 : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                      .dst = -1,
                                                      .a = index,
                                                      .b = bound,
                                                      .cmp = NYIR_CMP_LT});
  if (cond < 0 || !nyr_emit_br_if(b, cond, body_label) ||
      !nyr_emit_br(b, end_label) || !nyr_emit_label(b, body_label))
    return false;

  int value = nyr_lower_expr(b, item);
  list = nyr_load_local_value(b, list_local->slot);
  index = nyr_load_local_value(b, index_local->slot);
  int shift = nyr_emit_const(b, 3);
  int offset = index < 0 || shift < 0
                   ? -1
                   : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_SHL_I64,
                                                        .dst = -1,
                                                        .a = index,
                                                        .b = shift});
  int address = list < 0 || offset < 0 ? -1 : nyr_emit_add_i64(b, list, offset);
  if (value < 0 || address < 0 || !nyr_emit_store_i64(b, address, value))
    return false;
  int one = nyr_emit_const(b, 1);
  int next = index < 0 || one < 0 ? -1 : nyr_emit_add_i64(b, index, one);
  if (next < 0 || !nyr_store_local_value(b, index_local->slot, next) ||
      !nyr_emit_br(b, head_label) || !nyr_emit_label(b, end_label))
    return false;
  b->emitted_return = entry_return;
  b->last_value = entry_last_value;
  return true;
}

/*
 * Multi-list form of the bounded builder optimization.  This intentionally
 * runs at the while statement because the target lists need not be declared
 * immediately beside the loop (iterator pipelines commonly declare several
 * output lists together).  We only accept loops made entirely from independent
 * self-appends followed by `i = i + 1`; every target must still be an empty,
 * scalar list at this point and no item may observe a target under
 * construction.
 */
typedef struct {
  nyr_local_t *local;
  const char *name;
  const expr_t *item;
} nyr_multi_fill_t;

static bool nyr_reg_is_const_i64(const nyr_func_t *f, int reg, int64_t want) {
  if (!f || reg < 0)
    return false;
  for (size_t i = f->len; i > 0; --i) {
    const nyr_inst_t *in = &f->data[i - 1];
    if (in->dst != reg)
      continue;
    return in->op == NYIR_CONST_I64 && in->imm == want;
  }
  return false;
}

static bool nyr_local_list_len_is_zero(const nyr_builder_t *b,
                                       const nyr_local_t *local) {
  if (!b || !local || !local->is_list || local->list_len_slot < 0)
    return false;
  for (size_t i = b->nyir.len; i > 0; --i) {
    const nyr_inst_t *in = &b->nyir.data[i - 1];
    if (in->op != NYIR_STORE_LOCAL || in->imm != local->list_len_slot)
      continue;
    if (nyr_reg_is_const_i64(&b->nyir, in->a, 0))
      return true;
    const nyr_inst_t *len_call = NULL;
    for (size_t j = b->nyir.len; j > 0; --j)
      if (b->nyir.data[j - 1].dst == in->a) {
        len_call = &b->nyir.data[j - 1];
        break;
      }
    if (!len_call || len_call->op != NYIR_CALL || !len_call->symbol ||
        strcmp(len_call->symbol, "rt_tbuf_len_raw") != 0)
      return false;
    const nyr_inst_t *new_call = NULL;
    for (size_t j = b->nyir.len; j > 0; --j)
      if (b->nyir.data[j - 1].dst == len_call->a) {
        new_call = &b->nyir.data[j - 1];
        break;
      }
    if (!new_call || new_call->op != NYIR_CALL || !new_call->symbol ||
        strcmp(new_call->symbol, "rt_tbuf_new_raw") != 0 ||
        !nyr_reg_is_const_i64(&b->nyir, new_call->a, 0) ||
        !nyr_reg_is_const_i64(&b->nyir, new_call->b, 8))
      return false;
    return true;
  }
  return false;
}

static bool nyr_multi_fill_raw_i64_expr(nyr_builder_t *b, const expr_t *e,
                                        const char *index_name) {
  if (!b || !e || !index_name)
    return false;
  if (nyr_expr_is_f64(b, e) || nyr_expr_is_f32(b, e) ||
      nyr_expr_is_cstr(b, e) || nyr_expr_is_list(b, e) ||
      nyr_expr_is_dict(b, e))
    return false;
  if (e->kind == NY_E_LITERAL)
    return e->as.literal.kind == NY_LIT_INT && e->tok.kind != NY_T_NIL;
  if (e->kind == NY_E_IDENT) {
    if (!e->as.ident.name)
      return false;
    nyr_local_t *l = nyr_find_local(b, e->as.ident.name);
    return l && !l->is_any && !l->is_f64 && !l->is_f32 && !l->is_cstr &&
           !l->is_list && !l->is_dict;
  }
  if (e->kind == NY_E_UNARY && e->as.unary.op &&
      (strcmp(e->as.unary.op, "+") == 0 || strcmp(e->as.unary.op, "-") == 0 ||
       strcmp(e->as.unary.op, "~") == 0))
    return nyr_multi_fill_raw_i64_expr(b, e->as.unary.right, index_name);
  if (e->kind == NY_E_BINARY && e->as.binary.op) {
    const char *op = e->as.binary.op;
    bool raw_op =
        strcmp(op, "+") == 0 || strcmp(op, "-") == 0 || strcmp(op, "*") == 0 ||
        strcmp(op, "%") == 0 || strcmp(op, "&") == 0 || strcmp(op, "|") == 0 ||
        strcmp(op, "^") == 0 || strcmp(op, "<<") == 0 || strcmp(op, ">>") == 0;
    return raw_op &&
           nyr_multi_fill_raw_i64_expr(b, e->as.binary.left, index_name) &&
           nyr_multi_fill_raw_i64_expr(b, e->as.binary.right, index_name);
  }
  if (e->kind == NY_E_INDEX && e->as.index.target && e->as.index.start &&
      e->as.index.target->kind == NY_E_IDENT &&
      e->as.index.target->as.ident.name) {
    const char *name = e->as.index.target->as.ident.name;
    nyr_local_t *list = nyr_find_local(b, name);
    bool scalar_list = list && list->is_list && !list->is_dyn_list;
    if (!scalar_list && list && list->list_len_slot >= 0 &&
        nyr_top_mut_is_append_int_list(b, name)) {
      list->is_list = true;
      list->is_dyn_list = false;
      list->is_any = false;
      list->type_name = "list<int>";
      list->semantic_rep = NY_SEM_REP_TYPED_BUFFER;
      scalar_list = true;
    }
    return scalar_list &&
           nyr_multi_fill_raw_i64_expr(b, e->as.index.start, index_name);
  }
  return false;
}

/*
 * Bounded append pipeline optimization.
 *
 * This is the continuation form of the empty-list multi-fill transform above:
 * a loop may append one scalar value per iteration to one or more already
 * materialized scalar tbufs, optionally after computing immutable scalar
 * temporaries.  We reserve each target once, write at base_len + i, and commit
 * the final length once after the loop.  The transform is deliberately narrow:
 * i must currently be zero, all non-append statements are immutable scalar
 * declarations that precede the appends, each target is appended exactly once
 * per iteration, and neither a temporary nor an appended value may observe a
 * target list while it is under construction.
 */
typedef struct {
  nyr_local_t *local;
  const char *name;
  const expr_t *item;
  int base_len;
  bool replace_empty_dynamic;
  bool base_is_bound;
} nyr_append_fill_t;

static bool nyr_local_last_const_i64(const nyr_builder_t *b,
                                     const nyr_local_t *local, int64_t *out);

static bool nyr_bounded_fill_bound_nonnegative(nyr_builder_t *b,
                                               const expr_t *e) {
  if (!b || !e)
    return false;
  if (e->kind == NY_E_LITERAL && e->as.literal.kind == NY_LIT_INT &&
      e->tok.kind != NY_T_NIL)
    return e->as.literal.as.i >= 0;
  if (e->kind != NY_E_IDENT || !e->as.ident.name)
    return false;
  const nyr_local_t *local = nyr_find_local(b, e->as.ident.name);
  if (local)
    return false;
  const expr_t *resolved = nyr_find_top_level_value(b, e->as.ident.name);
  return resolved && resolved != e &&
         nyr_bounded_fill_bound_nonnegative(b, resolved);
}

static const nyr_inst_t *nyr_reg_def_inst(const nyr_builder_t *b, int reg) {
  if (!b || reg < 0)
    return NULL;
  for (size_t i = b->nyir.len; i > 0; --i)
    if (b->nyir.data[i - 1].dst == reg)
      return &b->nyir.data[i - 1];
  return NULL;
}

static int nyr_latest_local_store_value(const nyr_builder_t *b, int64_t slot) {
  if (!b || slot < 0)
    return -1;
  for (size_t i = b->nyir.len; i > 0; --i) {
    const nyr_inst_t *in = &b->nyir.data[i - 1];
    if (in->op == NYIR_STORE_LOCAL && in->imm == slot)
      return in->a;
  }
  return -1;
}

static bool nyr_simple_values_same(const nyr_builder_t *b, int a, int c) {
  if (!b || a < 0 || c < 0)
    return false;
  if (a == c)
    return true;
  const nyr_inst_t *da = nyr_reg_def_inst(b, a);
  const nyr_inst_t *dc = nyr_reg_def_inst(b, c);
  if (!da || !dc)
    return false;
  if (da->op == NYIR_CONST_I64 && dc->op == NYIR_CONST_I64)
    return da->imm == dc->imm;
  if (da->op == NYIR_LOAD_LOCAL && dc->op == NYIR_LOAD_LOCAL)
    return da->imm == dc->imm;
  return false;
}

static bool nyr_local_value_is_const_i64(const nyr_builder_t *b,
                                         const nyr_local_t *local,
                                         int64_t want) {
  if (!b || !local || local->slot < 0)
    return false;
  for (size_t i = b->nyir.len; i > 0; --i) {
    const nyr_inst_t *in = &b->nyir.data[i - 1];
    if (in->op != NYIR_STORE_LOCAL || in->imm != local->slot)
      continue;
    return nyr_reg_is_const_i64(&b->nyir, in->a, want);
  }
  return false;
}

static bool nyr_local_last_const_i64(const nyr_builder_t *b,
                                     const nyr_local_t *local, int64_t *out) {
  if (!b || !local || !out || local->slot < 0)
    return false;
  for (size_t i = b->nyir.len; i > 0; --i) {
    const nyr_inst_t *in = &b->nyir.data[i - 1];
    if (in->op == NYIR_LABEL || in->op == NYIR_BR || in->op == NYIR_BR_IF ||
        in->op == NYIR_RET)
      return false;
    if (in->op != NYIR_STORE_LOCAL || in->imm != local->slot)
      continue;
    const nyr_inst_t *def = nyr_reg_def_inst(b, in->a);
    if (!def || def->op != NYIR_CONST_I64)
      return false;
    *out = def->imm;
    return true;
  }
  return false;
}

static bool nyr_overwrite_expr_safe(const expr_t *e) {
  if (!e)
    return false;
  if (e->kind == NY_E_LITERAL || e->kind == NY_E_IDENT)
    return true;
  if (e->kind == NY_E_UNARY && e->as.unary.op && e->as.unary.right &&
      (strcmp(e->as.unary.op, "+") == 0 || strcmp(e->as.unary.op, "-") == 0 ||
       strcmp(e->as.unary.op, "~") == 0 || strcmp(e->as.unary.op, "!") == 0))
    return nyr_overwrite_expr_safe(e->as.unary.right);
  if (e->kind == NY_E_BINARY && e->as.binary.op && e->as.binary.left &&
      e->as.binary.right) {
    const char *op = e->as.binary.op;
    bool safe_op = strcmp(op, "+") == 0 || strcmp(op, "-") == 0 ||
                   strcmp(op, "*") == 0 || strcmp(op, "&") == 0 ||
                   strcmp(op, "|") == 0 || strcmp(op, "^") == 0 ||
                   strcmp(op, "==") == 0 || strcmp(op, "!=") == 0 ||
                   strcmp(op, "<") == 0 || strcmp(op, "<=") == 0 ||
                   strcmp(op, ">") == 0 || strcmp(op, ">=") == 0;
    return safe_op && nyr_overwrite_expr_safe(e->as.binary.left) &&
           nyr_overwrite_expr_safe(e->as.binary.right);
  }
  return false;
}

static bool nyr_overwrite_expr_raw_i64(nyr_builder_t *b, const expr_t *e) {
  if (!b || !e)
    return false;
  if (e->kind == NY_E_LITERAL)
    return e->as.literal.kind == NY_LIT_INT ||
           e->as.literal.kind == NY_LIT_BOOL;
  if (e->kind == NY_E_IDENT) {
    nyr_local_t *local =
        e->as.ident.name ? nyr_find_local(b, e->as.ident.name) : NULL;
    return local && !local->is_any && !local->is_f64 && !local->is_f32 &&
           !local->is_cstr && !local->is_list && !local->is_dict &&
           !local->is_bigint && !local->is_capture;
  }
  if (e->kind == NY_E_UNARY)
    return nyr_overwrite_expr_safe(e) &&
           nyr_overwrite_expr_raw_i64(b, e->as.unary.right);
  if (e->kind == NY_E_BINARY)
    return nyr_overwrite_expr_safe(e) &&
           nyr_overwrite_expr_raw_i64(b, e->as.binary.left) &&
           nyr_overwrite_expr_raw_i64(b, e->as.binary.right);
  return false;
}

static bool nyr_name_in_set(const char *name, const char *const *names,
                            size_t n) {
  if (!name)
    return false;
  for (size_t i = 0; i < n; ++i)
    if (names[i] && strcmp(name, names[i]) == 0)
      return true;
  return false;
}

static bool nyr_append_fill_raw_i64_expr(nyr_builder_t *b, const expr_t *e,
                                         const char *index_name,
                                         const char *const *temps,
                                         size_t temp_count) {
  if (!b || !e || !index_name)
    return false;
  if (e->kind == NY_E_IDENT && e->as.ident.name &&
      nyr_name_in_set(e->as.ident.name, temps, temp_count))
    return true;
  if (nyr_expr_is_any(b, e) || nyr_expr_is_f64(b, e) || nyr_expr_is_f32(b, e) ||
      nyr_expr_is_cstr(b, e) || nyr_expr_is_list(b, e) ||
      nyr_expr_is_dict(b, e))
    return false;
  if (e->kind == NY_E_LITERAL)
    return e->as.literal.kind == NY_LIT_INT && e->tok.kind != NY_T_NIL;
  if (e->kind == NY_E_IDENT) {
    if (!e->as.ident.name)
      return false;
    nyr_local_t *l = nyr_find_local(b, e->as.ident.name);
    return l && !l->is_any && !l->is_f64 && !l->is_f32 && !l->is_cstr &&
           !l->is_list && !l->is_dict;
  }
  if (e->kind == NY_E_UNARY && e->as.unary.op &&
      (strcmp(e->as.unary.op, "+") == 0 || strcmp(e->as.unary.op, "-") == 0 ||
       strcmp(e->as.unary.op, "~") == 0))
    return nyr_append_fill_raw_i64_expr(b, e->as.unary.right, index_name, temps,
                                        temp_count);
  if (e->kind == NY_E_BINARY && e->as.binary.op) {
    const char *op = e->as.binary.op;
    bool raw_op =
        strcmp(op, "+") == 0 || strcmp(op, "-") == 0 || strcmp(op, "*") == 0 ||
        strcmp(op, "%") == 0 || strcmp(op, "&") == 0 || strcmp(op, "|") == 0 ||
        strcmp(op, "^") == 0 || strcmp(op, "<<") == 0 || strcmp(op, ">>") == 0;
    return raw_op &&
           nyr_append_fill_raw_i64_expr(b, e->as.binary.left, index_name, temps,
                                        temp_count) &&
           nyr_append_fill_raw_i64_expr(b, e->as.binary.right, index_name,
                                        temps, temp_count);
  }
  if (e->kind == NY_E_INDEX && e->as.index.target && e->as.index.start &&
      e->as.index.target->kind == NY_E_IDENT &&
      e->as.index.target->as.ident.name) {
    nyr_local_t *list = nyr_find_local(b, e->as.index.target->as.ident.name);
    return list && list->is_list && !list->is_dyn_list &&
           nyr_append_fill_raw_i64_expr(b, e->as.index.start, index_name, temps,
                                        temp_count);
  }
  return false;
}

static bool nyr_try_lower_bounded_append_fill(nyr_builder_t *b, const stmt_t *s,
                                              bool *matched) {
  /* Declarations have already passed normal storage lowering. At module
   * entry, only bindings proven private by nyr_entry_binding_can_localize
   * have local slots for this transform; observable globals stay in cells. */
  if (matched)
    *matched = false;
  if (!b || !s || s->kind != NY_S_WHILE || s->as.whl.init || s->as.whl.update ||
      !s->as.whl.test || s->as.whl.test->kind != NY_E_BINARY ||
      !s->as.whl.test->as.binary.op ||
      strcmp(s->as.whl.test->as.binary.op, "<") != 0)
    return true;

  const expr_t *lhs = s->as.whl.test->as.binary.left;
  const expr_t *bound_expr = s->as.whl.test->as.binary.right;
  if (!lhs || lhs->kind != NY_E_IDENT || !lhs->as.ident.name ||
      !nyr_bounded_fill_bound_expr(b, bound_expr))
    return true;
  const char *index_name = lhs->as.ident.name;
  nyr_local_t *index_local = nyr_find_local(b, index_name);
  if (!index_local || index_local->is_any || index_local->is_f64 ||
      index_local->is_f32 || index_local->is_list || index_local->is_dict ||
      !nyr_local_value_is_const_i64(b, index_local, 0))
    return true;

  const stmt_t *body = s->as.whl.body;
  if (!body || body->kind != NY_S_BLOCK || body->as.block.body.len < 3 ||
      body->as.block.body.len > 25)
    return true;

  size_t last = body->as.block.body.len - 1;
  const stmt_t *inc_stmt = body->as.block.body.data[last];
  if (!inc_stmt || inc_stmt->kind != NY_S_VAR || inc_stmt->as.var.is_decl ||
      inc_stmt->as.var.names.len != 1 || inc_stmt->as.var.exprs.len != 1 ||
      !inc_stmt->as.var.names.data[0] ||
      strcmp(inc_stmt->as.var.names.data[0], index_name) != 0)
    return true;
  const expr_t *inc = inc_stmt->as.var.exprs.data[0];
  if (!inc || inc->kind != NY_E_BINARY || !inc->as.binary.op ||
      strcmp(inc->as.binary.op, "+") != 0 || !inc->as.binary.left ||
      inc->as.binary.left->kind != NY_E_IDENT ||
      !inc->as.binary.left->as.ident.name ||
      strcmp(inc->as.binary.left->as.ident.name, index_name) != 0 ||
      !inc->as.binary.right || inc->as.binary.right->kind != NY_E_LITERAL ||
      inc->as.binary.right->as.literal.kind != NY_LIT_INT ||
      inc->as.binary.right->as.literal.as.i != 1)
    return true;

  const stmt_t *temps_stmt[8] = {0};
  const char *temps[8] = {0};
  size_t temp_count = 0;
  nyr_append_fill_t fills[16] = {{0}};
  size_t fill_count = 0;
  bool saw_append = false;

  for (size_t si = 0; si < last; ++si) {
    const stmt_t *st = body->as.block.body.data[si];
    if (!st || st->kind != NY_S_VAR || st->as.var.names.len != 1 ||
        st->as.var.exprs.len != 1 || !st->as.var.names.data[0] ||
        !st->as.var.exprs.data[0])
      return true;

    if (st->as.var.is_decl) {
      if (saw_append || st->as.var.is_mut || temp_count >= 8)
        return true;
      temps_stmt[temp_count] = st;
      temps[temp_count++] = st->as.var.names.data[0];
      continue;
    }

    saw_append = true;
    if (fill_count >= 16 || st->as.var.exprs.data[0]->kind != NY_E_CALL)
      return true;
    const char *name = st->as.var.names.data[0];
    const expr_t *call = st->as.var.exprs.data[0];
    const char *leaf = ny_native_call_leaf(call);
    if (!leaf || strcmp(leaf, "append") != 0 || call->as.call.args.len != 2 ||
        call->as.call.args.data[0].name || call->as.call.args.data[1].name)
      return true;
    const expr_t *recv = call->as.call.args.data[0].val;
    const expr_t *item = call->as.call.args.data[1].val;
    if (!recv || recv->kind != NY_E_IDENT || !recv->as.ident.name ||
        strcmp(recv->as.ident.name, name) != 0 || !item)
      return true;
    nyr_local_t *local = nyr_find_local(b, name);
    if (!local || !local->is_list || local->list_len_slot < 0)
      return true;
    bool replace_empty_dynamic = local->is_dyn_list;
    if (replace_empty_dynamic && !nyr_local_list_len_is_zero(b, local))
      return true;
    for (size_t j = 0; j < fill_count; ++j)
      if (strcmp(fills[j].name, name) == 0)
        return true;
    fills[fill_count++] =
        (nyr_append_fill_t){.local = local,
                            .name = name,
                            .item = item,
                            .base_len = -1,
                            .replace_empty_dynamic = replace_empty_dynamic,
                            .base_is_bound = false};
  }
  if (!saw_append || fill_count == 0)
    return true;

  /* Temporary expressions and append values must not observe any target. */
  for (size_t ti = 0; ti < temp_count; ++ti) {
    const expr_t *e = temps_stmt[ti]->as.var.exprs.data[0];
    for (size_t j = 0; j < fill_count; ++j)
      if (nyr_expr_uses_ident(b, e, fills[j].name))
        return true;
    if (!nyr_append_fill_raw_i64_expr(b, e, index_name, temps, ti))
      return true;
  }
  for (size_t i = 0; i < fill_count; ++i) {
    for (size_t j = 0; j < fill_count; ++j)
      if (nyr_expr_uses_ident(b, fills[i].item, fills[j].name))
        return true;
    if (!nyr_append_fill_raw_i64_expr(b, fills[i].item, index_name, temps,
                                      temp_count))
      return true;
  }

  int bound = nyr_lower_expr(b, bound_expr);
  if (bound < 0)
    return false;

  /* Reserve once while preserving each target's current logical length.
   * A dynamic empty-list literal can be replaced outright by an 8-byte scalar
   * builder because no element (and therefore no descriptor tag) exists yet. */
  for (size_t i = 0; i < fill_count; ++i) {
    int list = nyr_load_local_value(b, fills[i].local->slot);
    int base = nyr_load_local_value(b, fills[i].local->list_len_slot);
    int prior_len_value =
        nyr_latest_local_store_value(b, fills[i].local->list_len_slot);
    bool base_is_bound = nyr_simple_values_same(b, prior_len_value, bound);
    int reserved = -1;
    if (fills[i].replace_empty_dynamic) {
      int zero = nyr_emit_const(b, 0);
      reserved = bound < 0 ? -1
                           : nyr_emit_runtime_call(b, "rt_list_new_raw", bound,
                                                   -1, -1, 1, 0);
      base = zero;
    } else {
      int capacity =
          list < 0 || base < 0 ? -1 : nyr_emit_add_i64(b, base, bound);
      reserved = capacity < 0 ? -1
                              : nyr_emit_runtime_call(b, "rt_tbuf_reserve",
                                                      list, capacity, -1, 2, 0);
    }
    if (reserved < 0 || base < 0 ||
        !nyr_record_list_len_fact(b, reserved, base) ||
        !nyr_store_local_value(b, fills[i].local->slot, reserved))
      return false;
    fills[i].base_is_bound = base_is_bound;
    fills[i].base_len = base;
    fills[i].local->is_dyn_list = false;
    fills[i].local->is_any = false;
    /* The guarded append proof establishes an elem-8 scalar layout even
     * when the source deliberately leaves the list unannotated.  Preserve
     * that inferred contract for all later indexed reads/writes; merely
     * clearing is_dyn_list is not enough because an untyped list otherwise
     * remains on the conservative dynamic accessor path. */
    fills[i].local->type_name = "list<int>";
    fills[i].local->semantic_rep = NY_SEM_REP_TYPED_BUFFER;
  }

  int head_label = b->next_label++;
  int body_label = b->next_label++;
  int end_label = b->next_label++;
  bool entry_return = b->emitted_return;
  int entry_last_value = b->last_value;
  if (!nyr_emit_label(b, head_label))
    return false;
  int index = nyr_load_local_value(b, index_local->slot);
  int cond = index < 0
                 ? -1
                 : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                      .dst = -1,
                                                      .a = index,
                                                      .b = bound,
                                                      .cmp = NYIR_CMP_LT});
  if (cond < 0 || !nyr_emit_br_if(b, cond, body_label) ||
      !nyr_emit_br(b, end_label) || !nyr_emit_label(b, body_label))
    return false;

  /* Lower immutable scalar temporaries in source order. */
  for (size_t ti = 0; ti < temp_count; ++ti)
    if (!nyr_lower_stmt(b, temps_stmt[ti]))
      return false;

  for (size_t i = 0; i < fill_count; ++i) {
    int value = nyr_lower_expr(b, fills[i].item);
    int list = nyr_load_local_value(b, fills[i].local->slot);
    index = nyr_load_local_value(b, index_local->slot);
    int pos = index < 0 || fills[i].base_len < 0
                  ? -1
                  : nyr_emit_add_i64(b, fills[i].base_len, index);
    int shift = nyr_emit_const(b, 3);
    int offset = pos < 0 || shift < 0
                     ? -1
                     : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_SHL_I64,
                                                          .dst = -1,
                                                          .a = pos,
                                                          .b = shift});
    int address =
        list < 0 || offset < 0 ? -1 : nyr_emit_add_i64(b, list, offset);
    if (value < 0 || address < 0 || !nyr_emit_store_i64(b, address, value))
      return false;
  }

  index = nyr_load_local_value(b, index_local->slot);
  int one = nyr_emit_const(b, 1);
  int next = index < 0 || one < 0 ? -1 : nyr_emit_add_i64(b, index, one);
  if (next < 0 || !nyr_store_local_value(b, index_local->slot, next) ||
      !nyr_emit_br(b, head_label) || !nyr_emit_label(b, end_label))
    return false;

  /* Commit exactly the number of elements actually produced.  For a proven
   * non-negative bound this structured loop has no early exit, so its final
   * induction value equals `bound`.  Keeping that SSA identity improves later
   * BCE (list lengths remain visibly tied to the guard expression). */
  int produced = nyr_load_local_value(b, index_local->slot);
  bool exact_bound = nyr_bounded_fill_bound_nonnegative(b, bound_expr);
  int produced_exact = exact_bound ? bound : produced;
  for (size_t i = 0; i < fill_count; ++i) {
    int final_len = -1;
    if (nyr_reg_is_const_i64(&b->nyir, fills[i].base_len, 0)) {
      final_len = produced_exact;
    } else if (exact_bound && fills[i].base_is_bound) {
      int one_shift = nyr_emit_const(b, 1);
      final_len = one_shift < 0
                      ? -1
                      : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_SHL_I64,
                                                           .dst = -1,
                                                           .a = bound,
                                                           .b = one_shift});
    } else if (produced_exact >= 0 && fills[i].base_len >= 0) {
      final_len = nyr_emit_add_i64(b, fills[i].base_len, produced_exact);
    }
    int list = nyr_load_local_value(b, fills[i].local->slot);
    int updated = final_len < 0 || list < 0
                      ? -1
                      : nyr_emit_runtime_call(b, "rt_list_set_len_raw", list,
                                              final_len, -1, 2, 0);
    if (updated < 0 || !nyr_record_list_len_fact(b, updated, final_len) ||
        !nyr_store_local_value(b, fills[i].local->slot, updated))
      return false;
  }

  b->emitted_return = entry_return;
  b->last_value = entry_last_value;
  if (matched)
    *matched = true;
  return true;
}

static bool nyr_try_lower_multi_bounded_fill(nyr_builder_t *b, const stmt_t *s,
                                             bool *matched) {
  if (matched)
    *matched = false;
  if (!b || !s || s->kind != NY_S_WHILE || s->as.whl.init || s->as.whl.update ||
      !s->as.whl.test || s->as.whl.test->kind != NY_E_BINARY ||
      !s->as.whl.test->as.binary.op ||
      strcmp(s->as.whl.test->as.binary.op, "<") != 0)
    return true;
  const expr_t *lhs = s->as.whl.test->as.binary.left;
  const expr_t *bound_expr = s->as.whl.test->as.binary.right;
  if (!lhs || lhs->kind != NY_E_IDENT || !lhs->as.ident.name ||
      !nyr_bounded_fill_bound_expr(b, bound_expr))
    return true;
  const char *index_name = lhs->as.ident.name;
  nyr_local_t *index_local = nyr_find_local(b, index_name);
  if (!index_local || index_local->is_any || index_local->is_f64 ||
      index_local->is_f32 || index_local->is_list || index_local->is_dict)
    return true;

  const stmt_t *body = s->as.whl.body;
  if (!body || body->kind != NY_S_BLOCK || body->as.block.body.len < 2 ||
      body->as.block.body.len > 17)
    return true;
  size_t append_count = body->as.block.body.len - 1;
  nyr_multi_fill_t fills[16] = {{0}};
  if (append_count == 0 || append_count > 16)
    return true;

  for (size_t i = 0; i < append_count; ++i) {
    const stmt_t *st = body->as.block.body.data[i];
    if (!st || st->kind != NY_S_VAR || st->as.var.is_decl ||
        st->as.var.names.len != 1 || st->as.var.exprs.len != 1 ||
        !st->as.var.names.data[0] || !st->as.var.exprs.data[0] ||
        st->as.var.exprs.data[0]->kind != NY_E_CALL)
      return true;
    const char *name = st->as.var.names.data[0];
    const expr_t *call = st->as.var.exprs.data[0];
    const char *leaf = ny_native_call_leaf(call);
    if (!leaf || strcmp(leaf, "append") != 0 || call->as.call.args.len != 2 ||
        call->as.call.args.data[0].name || call->as.call.args.data[1].name)
      return true;
    const expr_t *recv = call->as.call.args.data[0].val;
    const expr_t *item = call->as.call.args.data[1].val;
    if (!recv || recv->kind != NY_E_IDENT || !recv->as.ident.name ||
        strcmp(recv->as.ident.name, name) != 0 || !item)
      return true;
    nyr_local_t *local = nyr_find_local(b, name);
    if (local && local->list_len_slot >= 0 &&
        (!local->is_list || local->is_dyn_list) &&
        nyr_top_mut_is_append_int_list(b, name)) {
      local->is_list = true;
      local->is_dyn_list = false;
      local->is_any = false;
      local->type_name = "list<int>";
      local->semantic_rep = NY_SEM_REP_TYPED_BUFFER;
    }
    if (!local || !local->is_list || !nyr_local_list_len_is_zero(b, local))
      return true;
    for (size_t j = 0; j < i; ++j)
      if (strcmp(fills[j].name, name) == 0)
        return true;
    fills[i] = (nyr_multi_fill_t){local, name, item};
  }

  const stmt_t *inc_stmt = body->as.block.body.data[append_count];
  if (!inc_stmt || inc_stmt->kind != NY_S_VAR || inc_stmt->as.var.is_decl ||
      inc_stmt->as.var.names.len != 1 || inc_stmt->as.var.exprs.len != 1 ||
      !inc_stmt->as.var.names.data[0] ||
      strcmp(inc_stmt->as.var.names.data[0], index_name) != 0)
    return true;
  const expr_t *inc = inc_stmt->as.var.exprs.data[0];
  if (!inc || inc->kind != NY_E_BINARY || !inc->as.binary.op ||
      strcmp(inc->as.binary.op, "+") != 0 || !inc->as.binary.left ||
      inc->as.binary.left->kind != NY_E_IDENT ||
      !inc->as.binary.left->as.ident.name ||
      strcmp(inc->as.binary.left->as.ident.name, index_name) != 0 ||
      !inc->as.binary.right || inc->as.binary.right->kind != NY_E_LITERAL ||
      inc->as.binary.right->as.literal.kind != NY_LIT_INT ||
      inc->as.binary.right->as.literal.as.i != 1)
    return true;

  for (size_t i = 0; i < append_count; ++i) {
    for (size_t j = 0; j < append_count; ++j)
      if (nyr_expr_uses_ident(b, fills[i].item, fills[j].name))
        return true;
    if (!nyr_multi_fill_raw_i64_expr(b, fills[i].item, index_name))
      return true;
  }

  int bound = nyr_lower_expr(b, bound_expr);
  if (bound < 0)
    return false;

  /* The already-proven empty scalar builder can use the runtime's dense
   * range constructor for the identity fill.  Require a straight-line zero
   * initial index and a positive constant bound; preserve the loop's final
   * induction value, and leave all other accepted builders unchanged.
   * The runtime constructor is compiled with the host vectorizer in Release.
   */
  const char *enable_range = getenv("NYTRIX_LIST_RANGE_FILL");
  if (enable_range && strcmp(enable_range, "1") == 0) {
    int64_t initial_index = 0;
    const nyr_inst_t *bound_def = nyr_reg_def_inst(b, bound);
    int64_t bound_value = 0;
    bool known_bound = bound_def && bound_def->op == NYIR_CONST_I64;
    if (known_bound) {
      bound_value = bound_def->imm;
    } else if (bound_def && bound_def->op == NYIR_LOAD_LOCAL &&
               bound_expr->kind == NY_E_IDENT && bound_expr->as.ident.name) {
      nyr_local_t *bl = nyr_find_local(b, bound_expr->as.ident.name);
      known_bound = bl && !bl->semantic_mutable && !bl->is_capture &&
                    bl->slot == bound_def->imm &&
                    nyr_local_last_const_i64(b, bl, &bound_value);
    }
    if (append_count == 1 && !index_local->is_capture && !index_local->is_bool &&
        !index_local->is_bigint && !fills[0].local->is_capture &&
        fills[0].item->kind == NY_E_IDENT && fills[0].item->as.ident.name &&
        strcmp(fills[0].item->as.ident.name, index_name) == 0 &&
        nyr_local_last_const_i64(b, index_local, &initial_index) &&
        initial_index == 0 && known_bound && bound_value > 0) {
      int entry_last_value = b->last_value;
      bool entry_return = b->emitted_return;
      int list = nyr_emit_runtime_call(b, "rt_list_new_i64_range", bound, -1,
                                       -1, 1, 0);
      if (list < 0 || !nyr_record_list_len_fact(b, list, bound) ||
          !nyr_store_local_value(b, fills[0].local->slot, list) ||
          !nyr_store_local_value(b, index_local->slot, bound))
        return false;
      fills[0].local->is_dyn_list = false;
      fills[0].local->is_any = false;
      fills[0].local->type_name = "list<int>";
      fills[0].local->semantic_rep = NY_SEM_REP_TYPED_BUFFER;
      b->emitted_return = entry_return;
      b->last_value = entry_last_value;
      if (matched)
        *matched = true;
      return true;
    }
  }
  for (size_t i = 0; i < append_count; ++i) {
    int list = nyr_emit_runtime_call(b, "rt_list_new_sized_uninit", bound, -1,
                                     -1, 1, 0);
    if (list < 0 || !nyr_record_list_len_fact(b, list, bound) ||
        !nyr_store_local_value(b, fills[i].local->slot, list))
      return false;
    fills[i].local->is_dyn_list = false;
    fills[i].local->is_any = false;
    /* Multi-fill proves the same fixed-width scalar representation as the
     * single-list transform above. */
    fills[i].local->type_name = "list<int>";
    fills[i].local->semantic_rep = NY_SEM_REP_TYPED_BUFFER;
  }

  int head_label = b->next_label++;
  int body_label = b->next_label++;
  int end_label = b->next_label++;
  bool entry_return = b->emitted_return;
  int entry_last_value = b->last_value;
  if (!nyr_emit_label(b, head_label))
    return false;
  int index = nyr_load_local_value(b, index_local->slot);
  int cond = index < 0
                 ? -1
                 : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                      .dst = -1,
                                                      .a = index,
                                                      .b = bound,
                                                      .cmp = NYIR_CMP_LT});
  if (cond < 0 || !nyr_emit_br_if(b, cond, body_label) ||
      !nyr_emit_br(b, end_label) || !nyr_emit_label(b, body_label))
    return false;

  for (size_t i = 0; i < append_count; ++i) {
    int value = nyr_lower_expr(b, fills[i].item);
    int list = nyr_load_local_value(b, fills[i].local->slot);
    index = nyr_load_local_value(b, index_local->slot);
    int shift = nyr_emit_const(b, 3);
    int offset = index < 0 || shift < 0
                     ? -1
                     : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_SHL_I64,
                                                          .dst = -1,
                                                          .a = index,
                                                          .b = shift});
    int address =
        list < 0 || offset < 0 ? -1 : nyr_emit_add_i64(b, list, offset);
    if (value < 0 || address < 0 || !nyr_emit_store_i64(b, address, value))
      return false;
  }

  index = nyr_load_local_value(b, index_local->slot);
  int one = nyr_emit_const(b, 1);
  int next = index < 0 || one < 0 ? -1 : nyr_emit_add_i64(b, index, one);
  if (next < 0 || !nyr_store_local_value(b, index_local->slot, next) ||
      !nyr_emit_br(b, head_label) || !nyr_emit_label(b, end_label))
    return false;
  b->emitted_return = entry_return;
  b->last_value = entry_last_value;
  if (matched)
    *matched = true;
  return true;
}

static bool nyr_lower_while(nyr_builder_t *b, const stmt_t *s) {
  if (s->as.whl.init && !nyr_lower_stmt(b, s->as.whl.init))
    return false;
  if (s->as.whl.test && s->as.whl.test->kind == NY_E_LITERAL) {
    if (s->as.whl.test->as.literal.kind == NY_LIT_INT &&
        s->as.whl.test->as.literal.as.i == 0)
      return true;
    if (s->as.whl.test->as.literal.kind == NY_LIT_BOOL &&
        !s->as.whl.test->as.literal.as.b)
      return true;
  }

  bool append_fill_matched = false;
  if (!nyr_try_lower_bounded_append_fill(b, s, &append_fill_matched))
    return false;
  if (append_fill_matched)
    return true;

  bool multi_fill_matched = false;
  if (!nyr_try_lower_multi_bounded_fill(b, s, &multi_fill_matched))
    return false;
  if (multi_fill_matched)
    return true;

  /*
   * Collapse a constant-trip loop when every iteration overwrites the same
   * scalar and neither arm reads its previous value.  The only accepted
   * shape is `while i < bound { if c { x = a } else { x = b }; i += 1 }`.
   * Evaluating the final iteration is equivalent only when the trip count is
   * positive and representable; otherwise the ordinary CFG lowering applies.
   */
  {
    const stmt_t *body = s->as.whl.body;
    if (body && body->kind == NY_S_BLOCK && body->as.block.body.len == 2 &&
        !s->as.whl.update && !s->as.whl.init && s->as.whl.test &&
        s->as.whl.test->kind == NY_E_BINARY && s->as.whl.test->as.binary.op &&
        strcmp(s->as.whl.test->as.binary.op, "<") == 0 &&
        s->as.whl.test->as.binary.left &&
        s->as.whl.test->as.binary.left->kind == NY_E_IDENT &&
        s->as.whl.test->as.binary.left->as.ident.name &&
        s->as.whl.test->as.binary.right &&
        s->as.whl.test->as.binary.right->kind == NY_E_LITERAL &&
        s->as.whl.test->as.binary.right->as.literal.kind == NY_LIT_INT) {
      const char *iv_name = s->as.whl.test->as.binary.left->as.ident.name;
      int64_t bound = s->as.whl.test->as.binary.right->as.literal.as.i;
      const stmt_t *branch = body->as.block.body.data[0];
      const stmt_t *step = body->as.block.body.data[1];
      if (branch && branch->kind == NY_S_IF && !branch->as.iff.init &&
          branch->as.iff.test && step && step->kind == NY_S_VAR &&
          !step->as.var.is_decl && step->as.var.names.len == 1 &&
          step->as.var.exprs.len == 1 && step->as.var.names.data[0] &&
          strcmp(step->as.var.names.data[0], iv_name) == 0) {
        const expr_t *increment = step->as.var.exprs.data[0];
        bool unit_step =
            increment && increment->kind == NY_E_BINARY &&
            increment->as.binary.op &&
            strcmp(increment->as.binary.op, "+") == 0 &&
            increment->as.binary.left &&
            increment->as.binary.left->kind == NY_E_IDENT &&
            increment->as.binary.left->as.ident.name &&
            strcmp(increment->as.binary.left->as.ident.name, iv_name) == 0 &&
            increment->as.binary.right &&
            increment->as.binary.right->kind == NY_E_LITERAL &&
            increment->as.binary.right->as.literal.kind == NY_LIT_INT &&
            increment->as.binary.right->as.literal.as.i == 1;
        const stmt_t *then_s = branch->as.iff.conseq;
        const stmt_t *else_s = branch->as.iff.alt;
        if (then_s && then_s->kind == NY_S_BLOCK &&
            then_s->as.block.body.len == 1)
          then_s = then_s->as.block.body.data[0];
        if (else_s && else_s->kind == NY_S_BLOCK &&
            else_s->as.block.body.len == 1)
          else_s = else_s->as.block.body.data[0];
        bool simple_assign =
            then_s && else_s && then_s->kind == NY_S_VAR &&
            else_s->kind == NY_S_VAR && !then_s->as.var.is_decl &&
            !else_s->as.var.is_decl && then_s->as.var.names.len == 1 &&
            else_s->as.var.names.len == 1 && then_s->as.var.exprs.len == 1 &&
            else_s->as.var.exprs.len == 1 && then_s->as.var.names.data[0] &&
            else_s->as.var.names.data[0] &&
            strcmp(then_s->as.var.names.data[0],
                   else_s->as.var.names.data[0]) == 0 &&
            strcmp(then_s->as.var.names.data[0], iv_name) != 0;
        const char *dst_name =
            simple_assign ? then_s->as.var.names.data[0] : NULL;
        bool expressions_safe =
            simple_assign && nyr_overwrite_expr_safe(branch->as.iff.test) &&
            !nyr_expr_uses_ident(NULL, branch->as.iff.test, iv_name) &&
            !nyr_expr_uses_ident(NULL, branch->as.iff.test, dst_name) &&
            nyr_overwrite_expr_safe(then_s->as.var.exprs.data[0]) &&
            nyr_overwrite_expr_safe(else_s->as.var.exprs.data[0]) &&
            nyr_overwrite_expr_raw_i64(b, branch->as.iff.test) &&
            nyr_overwrite_expr_raw_i64(b, then_s->as.var.exprs.data[0]) &&
            nyr_overwrite_expr_raw_i64(b, else_s->as.var.exprs.data[0]) &&
            !nyr_expr_uses_ident(NULL, then_s->as.var.exprs.data[0],
                                 dst_name) &&
            !nyr_expr_uses_ident(NULL, else_s->as.var.exprs.data[0], dst_name);
        nyr_local_t *iv = nyr_find_local(b, iv_name);
        nyr_local_t *dst = dst_name ? nyr_find_local(b, dst_name) : NULL;
        int64_t initial = 0;
        if (unit_step && expressions_safe && iv && dst && !iv->is_any &&
            !iv->is_f64 && !iv->is_f32 && !iv->is_bigint && !iv->is_capture &&
            !dst->is_any && !dst->is_f64 && !dst->is_f32 && !dst->is_bigint &&
            !dst->is_capture && nyr_local_last_const_i64(b, iv, &initial) &&
            initial < bound && (uint64_t)bound - (uint64_t)initial <= 1024u &&
            bound != INT64_MIN) {
          int64_t last = bound - 1;
          int64_t trip = 0;
          if (!__builtin_sub_overflow(bound, initial, &trip) && trip > 0 &&
              trip <= 1024) {
            int at_last = nyr_emit_const(b, last);
            int at_exit = nyr_emit_const(b, bound);
            if (at_last < 0 || at_exit < 0 ||
                !nyr_store_local_value(b, iv->slot, at_last))
              return false;
            if (!nyr_lower_stmt(b, branch) ||
                !nyr_store_local_value(b, iv->slot, at_exit))
              return false;
            return true;
          }
        }
      }
    }
  }

  int head_label = b->next_label++;
  int update_label = s->as.whl.update ? b->next_label++ : head_label;
  int body_label = b->next_label++;
  int end_label = b->next_label++;
  if (!nyr_emit_label(b, head_label))
    return false;
  if (!nyr_lower_cond_branch(b, s->as.whl.test, body_label, end_label) ||
      !nyr_emit_label(b, body_label))
    return false;
  bool entry_return = b->emitted_return;
  int entry_last_value = b->last_value;
  size_t loop_i = b->loop_depth;
  if (!nyr_push_loop(b, head_label, update_label, end_label))
    return false;
  b->emitted_return = false;
  bool body_ok = nyr_lower_scoped_body(b, s->as.whl.body);
  bool body_terminated = b->emitted_return;
  if (body_ok && s->as.whl.update) {
    b->emitted_return = false;
    body_ok = nyr_emit_label(b, update_label) &&
              nyr_lower_scoped_body(b, s->as.whl.update);
    body_terminated = b->emitted_return;
  }
  b->loop_depth = loop_i;
  if (!body_ok)
    return false;
  b->emitted_return = entry_return;
  /* A loop statement has no value: a function ending in a loop must not
   * return the statement before it (an f64 `def` then disagreed with a
   * bare `return` on the function return ABI). */
  (void)entry_last_value;
  b->last_value = -1;
  b->last_value_raw_scalar = false;
  b->last_value_f64 = false;
  if (!body_terminated && !nyr_emit_br(b, head_label))
    return false;
  return nyr_emit_label(b, end_label);
}

static bool nyr_iterable_is_range(const expr_t *iterable, const expr_t **lo,
                                  const expr_t **hi) {
  if (!iterable || iterable->kind != NY_E_BINARY || !iterable->as.binary.op ||
      strcmp(iterable->as.binary.op, "..") != 0)
    return false;
  if (lo)
    *lo = iterable->as.binary.left;
  if (hi)
    *hi = iterable->as.binary.right;
  return true;
}

static bool nyr_iterable_is_range_call(const nyr_builder_t *b,
                                       const expr_t *iterable,
                                       const expr_t **start_out,
                                       const expr_t **stop_out,
                                       const expr_t **step_out) {
  if (ny_env_enabled("NYTRIX_NO_FOR_RANGE_DEFOREST"))
    return false;
  if (!iterable || iterable->kind != NY_E_CALL ||
      !iterable->as.call.callee ||
      iterable->as.call.callee->kind != NY_E_IDENT ||
      !iterable->as.call.callee->as.ident.name)
    return false;
  const char *name = iterable->as.call.callee->as.ident.name;
  const char *leaf = strrchr(name, '.');
  leaf = leaf ? leaf + 1 : name;
  if (strcmp(leaf, "range") != 0)
    return false;
  if (nyr_user_defined_fn((nyr_builder_t *)b, name) ||
      nyr_find_local_nearest((nyr_builder_t *)b, name))
    return false;
  size_t argc = iterable->as.call.args.len;
  if (argc < 1 || argc > 3)
    return false;
  for (size_t i = 0; i < argc; ++i) {
    if (iterable->as.call.args.data[i].name ||
        !iterable->as.call.args.data[i].val)
      return false;
  }
  const expr_t *start_e = NULL;
  const expr_t *stop_e = NULL;
  const expr_t *step_e = NULL;
  if (argc == 1) {
    stop_e = iterable->as.call.args.data[0].val;
  } else if (argc == 2) {
    start_e = iterable->as.call.args.data[0].val;
    stop_e = iterable->as.call.args.data[1].val;
  } else {
    start_e = iterable->as.call.args.data[0].val;
    stop_e = iterable->as.call.args.data[1].val;
    step_e = iterable->as.call.args.data[2].val;
  }
  if (start_out)
    *start_out = start_e;
  if (stop_out)
    *stop_out = stop_e;
  if (step_out)
    *step_out = step_e;
  return true;
}

/*
 * Narrow ownership proof for the benchmark shape:
 *   mut s = "literal"; for i in lo..hi { s = s + "literal" }
 * The body is exactly one assignment, the lhs is the same local, and the
 * candidate has not had an ordinary read since its literal initialization.
 * Consequently no alias can observe the builder.  The caller finalizes at the
 * loop join before lowering any following statement.
 */
static bool nyr_self_concat_append(const stmt_t *body, nyr_local_t *local,
                                   nyr_builder_t *b, const expr_t **rhs_out) {
  if (!body || !local || !rhs_out)
    return false;
  if (body->kind == NY_S_BLOCK) {
    if (body->as.block.body.len != 1)
      return false;
    body = body->as.block.body.data[0];
  }
  if (!body || body->kind != NY_S_VAR || body->as.var.is_decl ||
      body->as.var.names.len != 1 || body->as.var.exprs.len != 1 ||
      !body->as.var.names.data[0] ||
      strcmp(body->as.var.names.data[0], local->name))
    return false;
  const expr_t *sum = body->as.var.exprs.data[0];
  if (!sum || sum->kind != NY_E_BINARY || !sum->as.binary.op ||
      strcmp(sum->as.binary.op, "+") || !sum->as.binary.left ||
      sum->as.binary.left->kind != NY_E_IDENT ||
      !sum->as.binary.left->as.ident.name ||
      strcmp(sum->as.binary.left->as.ident.name, local->name))
    return false;
  const expr_t *rhs = sum->as.binary.right;
  if (!rhs ||
      ((rhs->kind != NY_E_LITERAL || rhs->as.literal.kind != NY_LIT_STR) &&
       (rhs->kind != NY_E_IDENT || !rhs->as.ident.name ||
        strcmp(rhs->as.ident.name, local->name) == 0 ||
        !nyr_expr_is_cstr(b, rhs))))
    return false;
  *rhs_out = rhs;
  return true;
}

/*
 * The entry function's root `mut` bindings live in module cells rather than
 * in the compact local table.  Give the same exclusive-builder optimization
 * to a root string as to a local string.  Without this path a loop such as
 * `mut s = ""; for ... { s = s + "abc" }` allocates and copies the complete
 * prefix on every iteration, turning a linear fixture into quadratic memory
 * traffic.  The proof is deliberately structural: the loop body must be the
 * sole assignment to the root string and its right hand side must be a
 * literal, so no alias can observe the intermediate builder.
 */
static bool nyr_global_self_concat_append(nyr_builder_t *b, const stmt_t *body,
                                          const char **name_out,
                                          const expr_t **rhs_out,
                                          const char **symbol_out) {
  if (!b || !b->prog || !body || !name_out || !rhs_out || !symbol_out)
    return false;
  if (body->kind == NY_S_BLOCK) {
    if (body->as.block.body.len != 1)
      return false;
    body = body->as.block.body.data[0];
  }
  if (!body || body->kind != NY_S_VAR || body->as.var.is_decl ||
      body->as.var.names.len != 1 || body->as.var.exprs.len != 1 ||
      !body->as.var.names.data[0])
    return false;
  const char *name = body->as.var.names.data[0];
  const expr_t *sum = body->as.var.exprs.data[0];
  if (!sum || sum->kind != NY_E_BINARY || !sum->as.binary.op ||
      strcmp(sum->as.binary.op, "+") != 0 || !sum->as.binary.left ||
      sum->as.binary.left->kind != NY_E_IDENT ||
      !sum->as.binary.left->as.ident.name ||
      strcmp(sum->as.binary.left->as.ident.name, name) != 0 ||
      !sum->as.binary.right ||
      ((sum->as.binary.right->kind != NY_E_LITERAL ||
        sum->as.binary.right->as.literal.kind != NY_LIT_STR) &&
       (sum->as.binary.right->kind != NY_E_IDENT ||
        !sum->as.binary.right->as.ident.name ||
        strcmp(sum->as.binary.right->as.ident.name, name) == 0 ||
        !nyr_expr_is_cstr(b, sum->as.binary.right))))
    return false;
  for (size_t i = 0; i < b->prog->body.len; ++i) {
    const stmt_t *decl = b->prog->body.data[i];
    if (!decl || decl->kind != NY_S_VAR || !decl->as.var.is_decl ||
        !decl->as.var.is_mut || decl->as.var.names.len != 1 ||
        !decl->as.var.names.data[0] ||
        strcmp(decl->as.var.names.data[0], name) != 0 ||
        decl->as.var.exprs.len != 1 || !decl->as.var.exprs.data[0] ||
        decl->as.var.exprs.data[0]->kind != NY_E_LITERAL ||
        decl->as.var.exprs.data[0]->as.literal.kind != NY_LIT_STR)
      continue;
    const char *symbol = nyr_global_symbol(b, name);
    if (!symbol)
      return false;
    *name_out = name;
    *rhs_out = sum->as.binary.right;
    *symbol_out = symbol;
    return true;
  }
  return false;
}

/* Return a byte length only when the suffix is a literal or an immutable
 * binding initialized directly from one. This lets the builder append path
 * skip strlen without relying on mutable alias facts. */
static bool nyr_cstr_static_literal_len(nyr_builder_t *b, const expr_t *e,
                                        int64_t *len_out) {
  if (!b || !e || !len_out)
    return false;
  if (e->kind == NY_E_LITERAL && e->as.literal.kind == NY_LIT_STR)
    return nyr_str_lit_cstr_len_ok(e, len_out);
  if (e->kind != NY_E_IDENT || !e->as.ident.name || !b->prog)
    return false;
  /*
   * Resolve the actual local binding before considering a top-level
   * declaration. Immutable direct literals are safe to specialize; mutable
   * or aliased locals are not. This also preserves shadowing: never borrow a
   * same-named top-level literal for a local.
   */
  const nyr_local_t *local = nyr_find_local(b, e->as.ident.name);
  if (local)
    return nyr_str_lit_cstr_len_ok(local->static_string_literal, len_out);
  for (size_t i = 0; i < b->prog->body.len; ++i) {
    const stmt_t *decl = b->prog->body.data[i];
    if (!decl || decl->kind != NY_S_VAR || !decl->as.var.is_decl ||
        decl->as.var.is_mut || decl->as.var.names.len != 1 ||
        !decl->as.var.names.data[0] ||
        strcmp(decl->as.var.names.data[0], e->as.ident.name) != 0 ||
        decl->as.var.exprs.len != 1 || !decl->as.var.exprs.data[0])
      continue;
    return nyr_str_lit_cstr_len_ok(decl->as.var.exprs.data[0], len_out);
  }
  return false;
}

static bool nyr_lower_for_range(nyr_builder_t *b, const stmt_t *s) {
  const expr_t *lo_expr = NULL;
  const expr_t *hi_expr = NULL;
  if (!s->as.fr.iter_var ||
      !nyr_iterable_is_range(s->as.fr.iterable, &lo_expr, &hi_expr)) {
    return nyr_fail(
        b,
        "native NYIR lower: for loops currently support `for name in lo..hi` "
        "ranges at %s:%d",
        s->tok.filename ? s->tok.filename : "<source>", s->tok.line);
  }

  nyr_local_t *promoted = NULL;
  const expr_t *append_rhs = NULL;
  const char *promoted_global_name = NULL;
  const char *promoted_global_symbol = NULL;
  bool promoted_global = false;
  int64_t known_suffix_len = 0;
  bool known_suffix = false;
  bool repeat_append = false;
  int64_t repeat_count = 0;
  for (size_t n = b->local_count; n > 0; --n) {
    nyr_local_t *candidate = &b->locals[n - 1];
    if (candidate->is_cstr && candidate->sb_candidate && !candidate->is_sb &&
        nyr_self_concat_append(s->as.fr.body, candidate, b, &append_rhs)) {
      promoted = candidate;
      break;
    }
  }
  if (!promoted && b->profile_name && strcmp(b->profile_name, "rt_main") == 0 &&
      b->scope_depth == 0)
    promoted_global =
        nyr_global_self_concat_append(b, s->as.fr.body, &promoted_global_name,
                                      &append_rhs, &promoted_global_symbol);
  if (promoted || promoted_global) {
    int64_t lo_const = 0, hi_const = 0;
    known_suffix =
        nyr_cstr_static_literal_len(b, append_rhs, &known_suffix_len);
    if (known_suffix && !s->as.fr.iter_index_var &&
        nyr_const_i64_expr(lo_expr, &lo_const, 0) &&
        nyr_const_i64_expr(hi_expr, &hi_const, 0)) {
      ny_i128 trips =
          hi_const < lo_const ? 0 : (ny_i128)hi_const - (ny_i128)lo_const + 1;
      if (trips >= 0 && trips <= INT64_MAX) {
        repeat_append = true;
        repeat_count = (int64_t)trips;
      }
    }
  }
  int promoted_builder_slot = -1;
  if (promoted || promoted_global) {
    int initial;
    if (promoted) {
      initial = nyr_load_local_value(b, promoted->slot);
    } else {
      const expr_t *initial_expr =
          nyr_find_top_level_value(b, promoted_global_name);
      initial = initial_expr ? nyr_lower_expr(b, initial_expr) : -1;
    }
    int builder = initial < 0 ? -1
                              : nyr_emit_runtime_call(b, "rt_cstr_builder_new",
                                                      initial, -1, -1, 1, 0);
    if (builder < 0)
      return false;
    if (promoted) {
      promoted->sb_slot = b->next_local_slot++;
      promoted->is_sb = true;
      promoted->sb_candidate = false;
      if (!nyr_store_local_value(b, promoted->sb_slot, builder))
        return false;
    } else {
      promoted_builder_slot = b->next_local_slot++;
      if (!nyr_store_local_value(b, promoted_builder_slot, builder))
        return false;
    }
    if (repeat_append) {
      int builder_value = promoted
                              ? nyr_load_local_value(b, promoted->sb_slot)
                              : nyr_load_local_value(b, promoted_builder_slot);
      int suffix = nyr_lower_expr(b, append_rhs);
      int suffix_len = nyr_emit_const(b, known_suffix_len);
      int count = nyr_emit_const(b, repeat_count);
      if (builder_value < 0 || suffix < 0 || suffix_len < 0 || count < 0 ||
          nyr_emit_runtime_call4(b, "rt_cstr_builder_repeat_known",
                                 builder_value, suffix, suffix_len, count, -1,
                                 4, 0) < 0)
        return false;
    }
  }

  size_t loop_scope_mark = nyr_scope_mark(b);
  bool ok = true;
  /*
   * The repeat helper has already performed every source-level append.  This
   * specialization proves the induction variable is unobserved, so emitting
   * an otherwise-empty loop would only retain the full trip-count overhead.
   */
  if (!repeat_append) {
    bool discard_iter = strcmp(s->as.fr.iter_var, "_") == 0;
    nyr_local_t *iter =
        discard_iter ? NULL : nyr_bind_local(b, s->as.fr.iter_var);
    if (!iter && !discard_iter)
      return false;
    int iter_slot = iter ? iter->slot : nyr_temp_slot(b);
    if (iter_slot < 0)
      return false;
    /* A range loop induction variable is always a raw integer in NYIR.
     * Record that representation on the local itself so calls made from inside
     * the loop can normalize it correctly at tagged/dynamic ABI boundaries.
     * Without this fact, a typed generated lambda such as `fn(int x){...}`
     * receives raw odd loop values as if they were already tagged and halves
     * them while decoding its parameter. */
    if (iter) {
      iter->type_name = "int";
      iter->semantic_rep = NY_SEM_REP_RAW_INT;
    }
    nyr_local_t *index = NULL;
    if (s->as.fr.iter_index_var) {
      index = nyr_bind_local(b, s->as.fr.iter_index_var);
      if (!index)
        return false;
      index->type_name = "int";
      index->semantic_rep = NY_SEM_REP_RAW_INT;
    }

    int lo = repeat_append ? nyr_emit_const(b, 1) : nyr_lower_expr(b, lo_expr);
    int hi = repeat_append ? nyr_emit_const(b, 0) : nyr_lower_expr(b, hi_expr);
    int hi_slot = nyr_temp_slot(b);
    if (lo < 0 || hi < 0 || !nyr_store_local_value(b, iter_slot, lo) ||
        !nyr_store_local_value(b, hi_slot, hi))
      return false;
    if (index) {
      int zero = nyr_emit_const(b, 0);
      if (zero < 0 || !nyr_store_local_value(b, index->slot, zero))
        return false;
    }

    int head_label = b->next_label++;
    int update_label = b->next_label++;
    int body_label = b->next_label++;
    int end_label = b->next_label++;
    if (!nyr_emit_label(b, head_label))
      return false;

    int cur = nyr_load_local_value(b, iter_slot);
    int end = nyr_load_local_value(b, hi_slot);
    /*
     * `lo..hi` is an inclusive Nytrix range.  Native lowering must keep the
     * terminal iteration; using `<` made every native loop silently omit `hi`,
     * so optimized native output disagreed with both the interpreter and C.
     */
    int in_range = nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                      .dst = -1,
                                                      .a = cur,
                                                      .b = end,
                                                      .cmp = NYIR_CMP_LE});
    if (in_range < 0 || !nyr_emit_br_if(b, in_range, body_label) ||
        !nyr_emit_br(b, end_label) || !nyr_emit_label(b, body_label))
      return false;

    size_t loop_i = b->loop_depth;
    if (!nyr_push_loop(b, head_label, update_label, end_label))
      return false;
    bool entry_return = b->emitted_return;
    int entry_last_value = b->last_value;
    b->emitted_return = false;
    bool body_ok;
    if (repeat_append) {
      body_ok = true;
    } else if (promoted || promoted_global) {
      int builder = promoted ? nyr_load_local_value(b, promoted->sb_slot)
                             : nyr_load_local_value(b, promoted_builder_slot);
      int suffix = nyr_lower_expr(b, append_rhs);
      int ignored;
      if (builder < 0 || suffix < 0) {
        ignored = -1;
      } else if (known_suffix) {
        int suffix_len = nyr_emit_const(b, known_suffix_len);
        ignored =
            suffix_len < 0
                ? -1
                : nyr_emit_runtime_call(b, "rt_cstr_builder_append_known",
                                        builder, suffix, suffix_len, 3, 0);
      } else {
        ignored = nyr_emit_runtime_call(b, "rt_cstr_builder_append", builder,
                                        suffix, -1, 2, 0);
      }
      body_ok = ignored >= 0;
    } else {
      body_ok = nyr_lower_scoped_body(b, s->as.fr.body);
    }
    b->loop_depth = loop_i;
    if (!body_ok)
      return false;

    b->emitted_return = false;
    if (!nyr_emit_label(b, update_label))
      return false;
    int one = nyr_emit_const(b, 1);
    cur = nyr_load_local_value(b, iter_slot);
    int next = one >= 0 && cur >= 0
                   ? nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_ADD_I64,
                                                        .dst = -1,
                                                        .a = cur,
                                                        .b = one})
                   : -1;
    if (next < 0 || !nyr_store_local_value(b, iter_slot, next))
      return false;
    if (index) {
      int old_idx = nyr_load_local_value(b, index->slot);
      int next_idx =
          old_idx >= 0 ? nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_ADD_I64,
                                                            .dst = -1,
                                                            .a = old_idx,
                                                            .b = one})
                       : -1;
      if (next_idx < 0 || !nyr_store_local_value(b, index->slot, next_idx))
        return false;
    }

    b->emitted_return = entry_return;
    /* A loop statement has no value: a function ending in a loop must not
     * return the statement before it (an f64 `def` then disagreed with a
     * bare `return` on the function return ABI). */
    (void)entry_last_value;
    b->last_value = -1;
    b->last_value_raw_scalar = false;
    b->last_value_f64 = false;
    ok = nyr_emit_br(b, head_label) && nyr_emit_label(b, end_label);
    if (!ok)
      return false;
  }
  /*
   * The promoted value becomes an ordinary immutable C string before the
   * first post-loop read, scope exit, or control-flow merge.
   */
  if (ok && promoted) {
    int builder = nyr_load_local_value(b, promoted->sb_slot);
    int value = builder < 0
                    ? -1
                    : nyr_emit_runtime_call(b, "rt_cstr_builder_finalize",
                                            builder, -1, -1, 1, 0);
    /*
     * Compute finalized C-string length and tag BEFORE storing `value` into
     * `promoted->slot` so `pre_len` reads the pre-loop literal length and
     * `nyr_store_local_value` records the exact companion metadata in one step.
     */
    if (value < 0) {
      ok = false;
    } else {
      int length = -1;
      if (repeat_append && known_suffix && known_suffix_len >= 0 &&
          repeat_count >= 0 && promoted->dyn_str_len_slot >= 0 &&
          (ny_i128)repeat_count * (ny_i128)known_suffix_len <=
              (ny_i128)(INT64_MAX / 2)) {
        int64_t added_len =
            (int64_t)((ny_i128)repeat_count * (ny_i128)known_suffix_len);
        int pre_len = nyr_load_local_value(b, promoted->dyn_str_len_slot);
        if (added_len == 0) {
          length = pre_len;
        } else {
          int delta = nyr_emit_const(b, added_len);
          length = (pre_len >= 0 && delta >= 0)
                       ? nyr_ir_emit(&b->nyir,
                                     (nyr_inst_t){.op = NYIR_ADD_I64,
                                                  .dst = -1,
                                                  .a = pre_len,
                                                  .b = delta})
                       : -1;
        }
      } else {
        length = nyr_emit_runtime_call(b, "rt_cstr_len", value, -1, -1, 1, 0);
      }
      int tag = length < 0 ? -1 : nyr_emit_const(b, TAG_STR_CONST);
      if (length < 0 || tag < 0 ||
          !nyr_record_dyn_fact(b, value, NYR_FACT_DYN_STR_LEN, length) ||
          !nyr_record_dyn_fact(b, value, NYR_FACT_DYN_TAG, tag) ||
          !nyr_store_local_value(b, promoted->slot, value))
        ok = false;
    }
    promoted->is_sb = false;
    promoted->sb_slot = -1;
  } else if (promoted_global) {
    int builder = nyr_load_local_value(b, promoted_builder_slot);
    int value = builder < 0
                    ? -1
                    : nyr_emit_runtime_call(b, "rt_cstr_builder_finalize",
                                            builder, -1, -1, 1, 0);
    int addr =
        value < 0 ? -1
                  : nyr_ir_emit(&b->nyir,
                                (nyr_inst_t){.op = NYIR_ADDR_SYMBOL,
                                             .dst = -1,
                                             .a = -1,
                                             .b = -1,
                                             .imm = 0,
                                             .symbol = promoted_global_symbol});
    if (value < 0 || addr < 0 || !nyr_emit_store_i64(b, addr, value))
      ok = false;
  }
  nyr_scope_restore(b, loop_scope_mark);
  return true;
}
/*
 * How the semantic pass typed the uses of a loop variable: 2 = some use is a
 * tagged dynamic value, 1 = some use is unresolved (imported modules are not
 * fully annotated), 0 = every use is a resolved non-dynamic representation.
 */
static int nyr_for_var_use_state(const stmt_t *body, const char *name) {
  if (!body || !name || !*name)
    return 0;
  nyr_rep_probe_active++;
  bool saved_dynamic = nyr_rep_probe_dynamic;
  bool saved_unresolved = nyr_rep_probe_unresolved;
  nyr_rep_probe_dynamic = false;
  nyr_rep_probe_unresolved = false;
  (void)nyr_stmt_uses_ident(body, name);
  int state = nyr_rep_probe_dynamic ? 2 : (nyr_rep_probe_unresolved ? 1 : 0);
  nyr_rep_probe_dynamic = saved_dynamic;
  nyr_rep_probe_unresolved = saved_unresolved;
  nyr_rep_probe_active--;
  return state;
}

static bool nyr_expr_is_int_literal_list(const expr_t *e) {
  if (!e || (e->kind != NY_E_LIST && e->kind != NY_E_TUPLE) ||
      e->as.list_like.len == 0)
    return false;
  for (size_t i = 0; i < e->as.list_like.len; ++i) {
    const expr_t *item = e->as.list_like.data[i];
    if (!item || item->kind != NY_E_LITERAL ||
        item->as.literal.kind != NY_LIT_INT || item->tok.kind == NY_T_NIL)
      return false;
  }
  return true;
}

/*
 * True when iterating `e` yields elements whose type is not known statically:
 * an `any` value, or a local declared as plain `list`/`tuple` (no element
 * type). Literals, element-typed lists, and inferred int lists keep the raw
 * element path.
 */
static bool nyr_for_iterable_elem_unknown(nyr_builder_t *b, const expr_t *e) {
  if (!b || !e)
    return false;
  if (e->kind == NY_E_IDENT && e->as.ident.name) {
    const nyr_local_t *local = nyr_find_local_nearest(b, e->as.ident.name);
    if (local) {
      if (local->is_any)
        return true;
      const char *t = local->type_name;
      return t && (strcmp(t, "list") == 0 || strcmp(t, "tuple") == 0 ||
                   strcmp(t, "any") == 0);
    }
    return false;
  }
  if (e->kind == NY_E_LIST || e->kind == NY_E_TUPLE)
    return false;
  /* Calls and member calls (`d.keys()`, helpers returning plain `list`). */
  if (e->kind == NY_E_CALL || e->kind == NY_E_MEMCALL) {
    if (nyr_expr_is_any(b, e))
      return true;
    const char *t = nyr_expr_type_name(b, e);
    return !t || !*t || strcmp(t, "list") == 0 || strcmp(t, "tuple") == 0 ||
           strcmp(t, "any") == 0;
  }
  return false;
}

static bool nyr_lower_for_list(nyr_builder_t *b, const stmt_t *s) {
  bool is_str = nyr_expr_is_cstr(b, s->as.fr.iterable) ||
                (s->as.fr.iterable && s->as.fr.iterable->kind == NY_E_LITERAL &&
                 s->as.fr.iterable->as.literal.kind == NY_LIT_STR);
  bool is_dyn_list = !is_str && nyr_expr_is_dyn_list(b, s->as.fr.iterable);
  bool is_range = !is_str && nyr_expr_is_range(b, s->as.fr.iterable);
  bool iter_raw_int = false;
  int use_state = (is_str || is_range || is_dyn_list)
                      ? 0
                      : nyr_for_var_use_state(s->as.fr.body, s->as.fr.iter_var);
  if (use_state == 1 && nyr_expr_is_int_literal_list(s->as.fr.iterable)) {
    /* Unannotated uses, but the elements are provably raw ints. */
    use_state = 0;
    iter_raw_int = true;
  }
  if (!is_str && !is_range && !is_dyn_list &&
      (use_state != 0 ||
       nyr_for_iterable_elem_unknown(b, s->as.fr.iterable))) {
    /* Without a static element type the loop variable is dynamic, so it must
     * receive tagged values. A plain `list`/`any` parameter has the raw
     * typed-buffer ABI: rt_tbuf_get returned untagged ints for an int-typed
     * buffer, and int(x) then decoded them a second time (7 -> 3). */
    is_dyn_list = true;
  }
  /* A literal whose elements include bools or nil stores the tagged
   * immediates (false=2, true=8, nil=0), not raw 0/1 words.  Binding the loop
   * variable as a raw int printed 2/8 and made `if x` true for false.  Keep
   * the raw rt_tbuf_get read (the word is already tagged) and type the
   * binding as a tagged dynamic value. */
  bool tagged_literal_elems = false;
  if (!is_str && !is_range && !is_dyn_list) {
    const expr_t *literal =
        s->as.fr.iterable && s->as.fr.iterable->kind == NY_E_TUPLE
            ? s->as.fr.iterable
            : nyr_resolve_list_literal(b, s->as.fr.iterable, 0);
    if (literal &&
        (literal->kind == NY_E_LIST || literal->kind == NY_E_TUPLE)) {
      for (size_t i = 0; i < literal->as.list_like.len; ++i) {
        const expr_t *item = literal->as.list_like.data[i];
        if (item && ((item->kind == NY_E_LITERAL &&
                      item->tok.kind == NY_T_NIL) ||
                     nyr_expr_is_bool(b, item))) {
          tagged_literal_elems = true;
          break;
        }
      }
    }
  }
  if (!s->as.fr.iter_var || !s->as.fr.iterable ||
      (!nyr_expr_is_list(b, s->as.fr.iterable) &&
       !nyr_expr_is_dyn_list(b, s->as.fr.iterable) && !is_str && !is_range &&
       !nyr_expr_is_any(b, s->as.fr.iterable))) {
    return nyr_fail(
        b,
        "native NYIR lower: list iteration requires a list expression at %s:%d",
        s->tok.filename ? s->tok.filename : "<source>", s->tok.line);
  }
  int iterable = nyr_lower_expr(b, s->as.fr.iterable);
  int list_slot = nyr_temp_slot(b);
  int index_slot = nyr_temp_slot(b);
  if (iterable < 0 || list_slot < 0 || index_slot < 0 ||
      !nyr_store_local_value(b, list_slot, iterable))
    return false;
  int zero = nyr_emit_const(b, 0);
  if (zero < 0 || !nyr_store_local_value(b, index_slot, zero))
    return false;

  size_t loop_scope_mark = nyr_scope_mark(b);
  nyr_local_t *iter = nyr_bind_local(b, s->as.fr.iter_var);
  nyr_local_t *index = s->as.fr.iter_index_var
                           ? nyr_bind_local(b, s->as.fr.iter_index_var)
                           : NULL;
  if (!iter || (s->as.fr.iter_index_var && !index))
    return false;
  if (is_str) {
    iter->is_cstr = true;
    iter->semantic_rep = NY_SEM_REP_STRING;
  } else if (iter_raw_int && !is_dyn_list) {
    iter->semantic_rep = NY_SEM_REP_RAW_INT;
  } else if (is_dyn_list || tagged_literal_elems) {
    /* Dynamic list elements are descriptor-backed and must cross the loop
     * binding as tagged values, just like an `any` return or callback arg. */
    iter->is_any = true;
    iter->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
  }
  int head_label = b->next_label++;
  int body_label = b->next_label++;
  int update_label = b->next_label++;
  int end_label = b->next_label++;
  if (!nyr_emit_label(b, head_label))
    return false;
  int list_value = nyr_load_local_value(b, list_slot);
  int current = nyr_load_local_value(b, index_slot);
  int length = list_value < 0
                   ? -1
                   : nyr_emit_runtime_call(b,
                                           is_str     ? "rt_cstr_len"
                                           : is_range ? "rt_range_len_raw"
                                                      : "rt_tbuf_len_raw",
                                           list_value, -1, -1, 1, 0);
  int in_range = length < 0 || current < 0
                     ? -1
                     : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                          .dst = -1,
                                                          .a = current,
                                                          .b = length,
                                                          .cmp = NYIR_CMP_LT});
  if (in_range < 0 || !nyr_emit_br_if(b, in_range, body_label) ||
      !nyr_emit_br(b, end_label) || !nyr_emit_label(b, body_label))
    return false;
  int value = nyr_emit_runtime_call(
      b,
      is_str     ? "rt_cstr_get_raw"
      : is_range ? "rt_range_index_read_raw"
                 : (is_dyn_list ? "rt_tbuf_get_any" : "rt_tbuf_get"),
      list_value, current, is_str || is_range ? -1 : nyr_emit_const(b, 0),
      is_str || is_range ? 2 : 3, 0);
  int bound_value = s->as.fr.iter_by_index ? current : value;
  if (value < 0 || bound_value < 0 ||
      !nyr_store_local_value(b, iter->slot, bound_value) ||
      (index && !nyr_store_local_value(b, index->slot, current)))
    return false;
  size_t loop_i = b->loop_depth;
  if (!nyr_push_loop(b, head_label, update_label, end_label))
    return false;
  bool entry_return = b->emitted_return;
  int entry_last_value = b->last_value;
  b->emitted_return = false;
  bool body_ok = nyr_lower_scoped_body(b, s->as.fr.body);
  b->loop_depth = loop_i;
  if (!body_ok)
    return false;
  b->emitted_return = false;
  if (!nyr_emit_label(b, update_label))
    return false;
  current = nyr_load_local_value(b, index_slot);
  int one = nyr_emit_const(b, 1);
  int next = current < 0 || one < 0
                 ? -1
                 : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_ADD_I64,
                                                      .dst = -1,
                                                      .a = current,
                                                      .b = one});
  if (next < 0 || !nyr_store_local_value(b, index_slot, next))
    return false;
  b->emitted_return = entry_return;
  /* A loop statement has no value: a function ending in a loop must not
   * return the statement before it (an f64 `def` then disagreed with a
   * bare `return` on the function return ABI). */
  (void)entry_last_value;
  b->last_value = -1;
  b->last_value_raw_scalar = false;
  b->last_value_f64 = false;
  bool ok = nyr_emit_br(b, head_label) && nyr_emit_label(b, end_label);
  nyr_scope_restore(b, loop_scope_mark);
  return ok;
}

static bool nyr_lower_for_range_call(nyr_builder_t *b, const stmt_t *s,
                                     const expr_t *start_expr,
                                     const expr_t *stop_expr,
                                     const expr_t *step_expr) {
  if (!s || !s->as.fr.iter_var || !stop_expr)
    return nyr_lower_for_list(b, s);

  int64_t step_const = 1;
  bool step_is_const = true;
  if (step_expr) {
    if (nyr_const_i64_expr(step_expr, &step_const, 0)) {
      if (step_const == 0)
        step_const = 1; /* match rt_range_new_impl */
    } else {
      step_is_const = false;
    }
  }

  size_t loop_scope_mark = nyr_scope_mark(b);
  bool ok = true;
  bool discard_iter = strcmp(s->as.fr.iter_var, "_") == 0;
  nyr_local_t *iter = discard_iter ? NULL : nyr_bind_local(b, s->as.fr.iter_var);
  if (!iter && !discard_iter) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }
  int iter_slot = iter ? iter->slot : nyr_temp_slot(b);
  if (iter_slot < 0) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }
  if (iter) {
    iter->type_name = "int";
    iter->semantic_rep = NY_SEM_REP_RAW_INT;
  }
  nyr_local_t *index = NULL;
  if (s->as.fr.iter_index_var) {
    index = nyr_bind_local(b, s->as.fr.iter_index_var);
    if (!index) {
      nyr_scope_restore(b, loop_scope_mark);
      return false;
    }
    index->type_name = "int";
    index->semantic_rep = NY_SEM_REP_RAW_INT;
  }

  int start_v = start_expr ? nyr_lower_expr(b, start_expr) : nyr_emit_const(b, 0);
  if (start_v >= 0 && start_expr &&
      (nyr_value_scalar_class(b, start_v) == NYIR_SCALAR_I64_TAGGED ||
       nyr_expr_is_any(b, start_expr)))
    start_v = nyr_emit_runtime_call(b, "rt_any_to_i64", start_v, -1, -1, 1,
                                    NYIR_SCALAR_I64_RAW);
  int stop_v = nyr_lower_expr(b, stop_expr);
  if (stop_v >= 0 &&
      (nyr_value_scalar_class(b, stop_v) == NYIR_SCALAR_I64_TAGGED ||
       nyr_expr_is_any(b, stop_expr)))
    stop_v = nyr_emit_runtime_call(b, "rt_any_to_i64", stop_v, -1, -1, 1,
                                   NYIR_SCALAR_I64_RAW);
  int step_v = -1;
  int step_slot = -1;
  if (step_is_const) {
    step_v = nyr_emit_const(b, step_const);
  } else {
    step_v = nyr_lower_expr(b, step_expr);
    if (step_v >= 0 &&
        (nyr_value_scalar_class(b, step_v) == NYIR_SCALAR_I64_TAGGED ||
         nyr_expr_is_any(b, step_expr)))
      step_v = nyr_emit_runtime_call(b, "rt_any_to_i64", step_v, -1, -1, 1,
                                     NYIR_SCALAR_I64_RAW);
    /* Normalize dynamic step == 0 -> 1 to match rt_range_new_impl. */
    step_slot = nyr_temp_slot(b);
    if (step_v >= 0 && step_slot >= 0) {
      int zero = nyr_emit_const(b, 0);
      int one = nyr_emit_const(b, 1);
      int is_zero = zero >= 0
                        ? nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                             .dst = -1,
                                                             .a = step_v,
                                                             .b = zero,
                                                             .cmp = NYIR_CMP_EQ})
                        : -1;
      int nz_lbl = b->next_label++;
      int z_lbl = b->next_label++;
      int done_lbl = b->next_label++;
      if (one < 0 || is_zero < 0 || !nyr_store_local_value(b, step_slot, step_v) ||
          !nyr_emit_br_if(b, is_zero, z_lbl) || !nyr_emit_br(b, nz_lbl) ||
          !nyr_emit_label(b, z_lbl) || !nyr_store_local_value(b, step_slot, one) ||
          !nyr_emit_br(b, done_lbl) || !nyr_emit_label(b, nz_lbl) ||
          !nyr_emit_br(b, done_lbl) || !nyr_emit_label(b, done_lbl)) {
        nyr_scope_restore(b, loop_scope_mark);
        return false;
      }
    }
  }
  int stop_slot = nyr_temp_slot(b);
  if (start_v < 0 || stop_v < 0 || step_v < 0 || stop_slot < 0 ||
      !nyr_store_local_value(b, iter_slot, start_v) ||
      !nyr_store_local_value(b, stop_slot, stop_v)) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }
  if (index) {
    int zero = nyr_emit_const(b, 0);
    if (zero < 0 || !nyr_store_local_value(b, index->slot, zero)) {
      nyr_scope_restore(b, loop_scope_mark);
      return false;
    }
  }

  int head_label = b->next_label++;
  int update_label = b->next_label++;
  int body_label = b->next_label++;
  int end_label = b->next_label++;
  if (!nyr_emit_label(b, head_label)) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }

  int cur = nyr_load_local_value(b, iter_slot);
  int end = nyr_load_local_value(b, stop_slot);
  if (step_is_const) {
    int cmp_op = step_const > 0 ? NYIR_CMP_LT : NYIR_CMP_GT;
    int in_range = nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                      .dst = -1,
                                                      .a = cur,
                                                      .b = end,
                                                      .cmp = cmp_op});
    if (in_range < 0 || !nyr_emit_br_if(b, in_range, body_label) ||
        !nyr_emit_br(b, end_label)) {
      nyr_scope_restore(b, loop_scope_mark);
      return false;
    }
  } else {
    int st = nyr_load_local_value(b, step_slot);
    int zero = nyr_emit_const(b, 0);
    int pos = st >= 0 && zero >= 0
                  ? nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                       .dst = -1,
                                                       .a = st,
                                                       .b = zero,
                                                       .cmp = NYIR_CMP_GT})
                  : -1;
    int pos_lbl = b->next_label++;
    int neg_lbl = b->next_label++;
    int lt = nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                .dst = -1,
                                                .a = cur,
                                                .b = end,
                                                .cmp = NYIR_CMP_LT});
    int gt = nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                .dst = -1,
                                                .a = cur,
                                                .b = end,
                                                .cmp = NYIR_CMP_GT});
    if (pos < 0 || lt < 0 || gt < 0 || !nyr_emit_br_if(b, pos, pos_lbl) ||
        !nyr_emit_br(b, neg_lbl) || !nyr_emit_label(b, pos_lbl) ||
        !nyr_emit_br_if(b, lt, body_label) || !nyr_emit_br(b, end_label) ||
        !nyr_emit_label(b, neg_lbl) || !nyr_emit_br_if(b, gt, body_label) ||
        !nyr_emit_br(b, end_label)) {
      nyr_scope_restore(b, loop_scope_mark);
      return false;
    }
  }
  if (!nyr_emit_label(b, body_label)) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }

  size_t loop_i = b->loop_depth;
  if (!nyr_push_loop(b, head_label, update_label, end_label)) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }
  bool entry_return = b->emitted_return;
  int entry_last_value = b->last_value;
  b->emitted_return = false;
  bool body_ok = nyr_lower_scoped_body(b, s->as.fr.body);
  b->loop_depth = loop_i;
  if (!body_ok) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }

  b->emitted_return = false;
  if (!nyr_emit_label(b, update_label)) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }
  cur = nyr_load_local_value(b, iter_slot);
  int st = step_is_const ? nyr_emit_const(b, step_const)
                         : nyr_load_local_value(b, step_slot);
  int next = cur >= 0 && st >= 0
                 ? nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_ADD_I64,
                                                      .dst = -1,
                                                      .a = cur,
                                                      .b = st})
                 : -1;
  if (next < 0 || !nyr_store_local_value(b, iter_slot, next)) {
    nyr_scope_restore(b, loop_scope_mark);
    return false;
  }
  if (index) {
    int one = nyr_emit_const(b, 1);
    int old_idx = nyr_load_local_value(b, index->slot);
    int next_idx = one >= 0 && old_idx >= 0
                       ? nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_ADD_I64,
                                                            .dst = -1,
                                                            .a = old_idx,
                                                            .b = one})
                       : -1;
    if (next_idx < 0 || !nyr_store_local_value(b, index->slot, next_idx)) {
      nyr_scope_restore(b, loop_scope_mark);
      return false;
    }
  }
  b->emitted_return = entry_return;
  /* A loop statement has no value: a function ending in a loop must not
   * return the statement before it (an f64 `def` then disagreed with a
   * bare `return` on the function return ABI). */
  (void)entry_last_value;
  b->last_value = -1;
  b->last_value_raw_scalar = false;
  b->last_value_f64 = false;
  ok = nyr_emit_br(b, head_label) && nyr_emit_label(b, end_label);
  nyr_scope_restore(b, loop_scope_mark);
  return ok;
}

static bool nyr_lower_for(nyr_builder_t *b, const stmt_t *s) {
  if (s->as.fr.init || s->as.fr.cond || s->as.fr.update) {
    /* C-style `for (init; cond; update)` shares the while-loop CFG, but its
     * init binding must remain visible to both the body and update clause. */
    size_t scope_mark = nyr_scope_mark(b);
    if (s->as.fr.init && !nyr_lower_stmt(b, s->as.fr.init))
      return false;
    int head_label = b->next_label++;
    int update_label = b->next_label++;
    int body_label = b->next_label++;
    int end_label = b->next_label++;
    if (!nyr_emit_label(b, head_label))
      return false;
    int cond =
        s->as.fr.cond ? nyr_lower_expr(b, s->as.fr.cond) : nyr_emit_const(b, 1);
    if (cond < 0 || !nyr_emit_br_if(b, cond, body_label) ||
        !nyr_emit_br(b, end_label) || !nyr_emit_label(b, body_label))
      return false;
    size_t loop_i = b->loop_depth;
    if (!nyr_push_loop(b, head_label, update_label, end_label))
      return false;
    bool entry_return = b->emitted_return;
    int entry_last_value = b->last_value;
    b->emitted_return = false;
    bool body_ok = nyr_lower_scoped_body(b, s->as.fr.body);
    b->loop_depth = loop_i;
    if (!body_ok)
      return false;
    b->emitted_return = false;
    if (!nyr_emit_label(b, update_label))
      return false;
    if (s->as.fr.update && !nyr_lower_stmt(b, s->as.fr.update))
      return false;
    if (!b->emitted_return && !nyr_emit_br(b, head_label))
      return false;
    b->emitted_return = entry_return;
    b->last_value = entry_last_value;
    bool ok = nyr_emit_label(b, end_label);
    nyr_scope_restore(b, scope_mark);
    return ok;
  }
  const expr_t *lo = NULL;
  const expr_t *hi = NULL;
  const expr_t *step = NULL;
  if (nyr_iterable_is_range(s->as.fr.iterable, &lo, &hi))
    return nyr_lower_for_range(b, s);
  if (s->as.fr.iter_var &&
      nyr_iterable_is_range_call(b, s->as.fr.iterable, &lo, &hi, &step))
    return nyr_lower_for_range_call(b, s, lo, hi, step);
  return nyr_lower_for_list(b, s);
}

static bool nyr_pattern_is_wildcard(const expr_t *pat) {
  return pat && pat->kind == NY_E_IDENT && pat->as.ident.name &&
         strcmp(pat->as.ident.name, "_") == 0;
}

static bool nyr_static_int(const expr_t *expr, int64_t *out) {
  if (!expr || !out)
    return false;
  if (expr->kind == NY_E_LITERAL && expr->as.literal.kind == NY_LIT_INT) {
    *out = expr->as.literal.as.i;
    return true;
  }
  if (expr->kind == NY_E_COMPTIME) {
    const stmt_t *body = expr->as.comptime_expr.body;
    if (body && body->kind == NY_S_BLOCK && body->as.block.body.len == 1)
      body = body->as.block.body.data[0];
    if (body && body->kind == NY_S_RETURN)
      return nyr_static_int(body->as.ret.value, out);
    if (body && body->kind == NY_S_EXPR)
      return nyr_static_int(body->as.expr.expr, out);
  }
  return false;
}

/* Return 1 with the selected arm, 2 for the default, or 0 if dynamic. */
static int nyr_static_match_arm(const stmt_t *s, size_t *selected_out) {
  int64_t value = 0;
  if (!s || s->kind != NY_S_MATCH || !s->as.match.test ||
      s->as.match.test->kind != NY_E_COMPTIME ||
      !nyr_static_int(s->as.match.test, &value))
    return 0;
  for (size_t i = 0; i < s->as.match.arms.len; ++i) {
    const match_arm_t *arm = &s->as.match.arms.data[i];
    if (arm->guard)
      return 0;
    for (size_t p = 0; p < arm->patterns.len; ++p) {
      const expr_t *pat = arm->patterns.data[p];
      int64_t exact = 0, lo = 0, hi = 0;
      if (nyr_pattern_is_wildcard(pat)) {
        *selected_out = i;
        return 1;
      }
      if (nyr_static_int(pat, &exact) && exact == value) {
        *selected_out = i;
        return 1;
      }
      if (pat && pat->kind == NY_E_BINARY && pat->as.binary.op &&
          strcmp(pat->as.binary.op, "..") == 0 &&
          nyr_static_int(pat->as.binary.left, &lo) &&
          nyr_static_int(pat->as.binary.right, &hi) && value >= lo &&
          value <= hi) {
        *selected_out = i;
        return 1;
      }
    }
  }
  return 2;
}

static int nyr_emit_cmp(nyr_builder_t *b, int a, int rhs, nyr_cmp_t cmp) {
  int v = nyr_ir_emit(
      &b->nyir,
      (nyr_inst_t){
          .op = NYIR_CMP_I64, .dst = -1, .a = a, .b = rhs, .cmp = cmp});
  if (v < 0)
    nyr_fail(b, NY_NATIVE_ALLOC_FAIL);
  return v;
}

static int nyr_lower_match_pattern(nyr_builder_t *b, int test_value,
                                   const expr_t *pat, bool test_any) {
  if (nyr_pattern_is_wildcard(pat))
    return nyr_emit_const(b, 1);

  if (pat && pat->kind == NY_E_BINARY && pat->as.binary.op &&
      strcmp(pat->as.binary.op, "..") == 0) {
    int lo = nyr_lower_expr(b, pat->as.binary.left);
    int hi = nyr_lower_expr(b, pat->as.binary.right);
    if (lo < 0 || hi < 0)
      return -1;
    if (nyr_expr_is_cstr(b, pat->as.binary.left) ||
        (pat->as.binary.left && pat->as.binary.left->kind == NY_E_LITERAL &&
         pat->as.binary.left->as.literal.kind == NY_LIT_STR)) {
      int cmp_lo =
          nyr_emit_runtime_call(b, "rt_cstr_cmp", test_value, lo, -1, 2, 0);
      int cmp_hi =
          nyr_emit_runtime_call(b, "rt_cstr_cmp", test_value, hi, -1, 2, 0);
      int zero = nyr_emit_const(b, 0);
      int ge = nyr_emit_cmp(b, cmp_lo, zero, NYIR_CMP_GE);
      int le = nyr_emit_cmp(b, cmp_hi, zero, NYIR_CMP_LE);
      return nyr_emit_binop(b, NYIR_AND_I64, ge, le);
    }
    if (nyr_expr_is_f64(b, pat->as.binary.left) ||
        (pat->as.binary.left && pat->as.binary.left->kind == NY_E_LITERAL &&
         pat->as.binary.left->as.literal.kind == NY_LIT_FLOAT)) {
      int ge = nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_F64,
                                                  .dst = -1,
                                                  .a = test_value,
                                                  .b = lo,
                                                  .cmp = NYIR_CMP_GE});
      int le = nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_F64,
                                                  .dst = -1,
                                                  .a = test_value,
                                                  .b = hi,
                                                  .cmp = NYIR_CMP_LE});
      return nyr_emit_binop(b, NYIR_AND_I64, ge, le);
    }
    /* A dynamic match subject carries the tagged NyValue encoding.  Literal
     * arms box their constants before comparing; range arms must untag the
     * subject instead, since ordered compares need the raw integer. */
    int cmp_subject = test_value;
    if (test_any) {
      cmp_subject =
          nyr_emit_runtime_call(b, "rt_untag", test_value, -1, -1, 1, 0);
      if (cmp_subject < 0)
        return -1;
    }
    int ge = nyr_emit_cmp(b, cmp_subject, lo, NYIR_CMP_GE);
    int le = nyr_emit_cmp(b, cmp_subject, hi, NYIR_CMP_LE);
    if (ge < 0 || le < 0)
      return -1;
    return nyr_emit_binop(b, NYIR_AND_I64, ge, le);
  }

  /*
   * Result patterns are predicates over the tagged result value. Their
   * payload identifiers are bindings, not ordinary function arguments.
   */
  if (pat && pat->kind == NY_E_CALL && pat->as.call.callee &&
      pat->as.call.callee->kind == NY_E_IDENT &&
      pat->as.call.callee->as.ident.name &&
      (strcmp(pat->as.call.callee->as.ident.name, "ok") == 0 ||
       strcmp(pat->as.call.callee->as.ident.name, "err") == 0))
    return nyr_emit_runtime_call(
        b,
        strcmp(pat->as.call.callee->as.ident.name, "ok") == 0 ? "rt_is_ok"
                                                              : "rt_is_err",
        test_value, -1, -1, 1, 0);

  if (pat && (pat->kind == NY_E_CALL || pat->kind == NY_E_MEMCALL)) {
    const char *pat_callee_name = NULL;
    char pat_name_buf[128] = {0};
    if (pat->kind == NY_E_CALL && pat->as.call.callee) {
      if (pat->as.call.callee->kind == NY_E_IDENT) {
        pat_callee_name = pat->as.call.callee->as.ident.name;
      } else if (pat->as.call.callee->kind == NY_E_MEMBER &&
                 pat->as.call.callee->as.member.target &&
                 pat->as.call.callee->as.member.target->kind == NY_E_IDENT) {
        snprintf(pat_name_buf, sizeof(pat_name_buf), "%s.%s",
                 pat->as.call.callee->as.member.target->as.ident.name,
                 pat->as.call.callee->as.member.name);
        pat_callee_name = pat_name_buf;
      }
    } else if (pat->kind == NY_E_MEMCALL && pat->as.memcall.name) {
      if (pat->as.memcall.target &&
          pat->as.memcall.target->kind == NY_E_IDENT &&
          pat->as.memcall.target->as.ident.name) {
        snprintf(pat_name_buf, sizeof(pat_name_buf), "%s.%s",
                 pat->as.memcall.target->as.ident.name, pat->as.memcall.name);
        pat_callee_name = pat_name_buf;
      } else {
        pat_callee_name = pat->as.memcall.name;
      }
    }
    const stmt_t *adt_enum = NULL;
    const stmt_enum_item_t *adt_item = NULL;
    int64_t adt_tag = 0;
    if (pat_callee_name &&
        (nyr_find_enum_member(b, pat_callee_name, &adt_enum, &adt_item,
                              &adt_tag) ||
         (strrchr(pat_callee_name, '.') &&
          nyr_find_enum_member(b, strrchr(pat_callee_name, '.') + 1, &adt_enum,
                               &adt_item, &adt_tag)))) {
      if (adt_item && adt_item->fields.len > 0) {
        int actual_tag =
            nyr_emit_runtime_call(b, "rt_adt_tag", test_value, -1, -1, 1, 0);
        int expected_tag = nyr_emit_const(b, adt_tag);
        return nyr_emit_cmp(b, actual_tag, expected_tag, NYIR_CMP_EQ);
      }
    }
  }

  int rhs = nyr_lower_expr(b, pat);
  if (rhs < 0)
    return -1;
  /* A dynamic match value uses the boxed NyValue encoding. Box proven raw
   * integer patterns, including plain enum tags, before comparing them. */
  if (test_any &&
      (nyr_value_scalar_class(b, rhs) == NYIR_SCALAR_I64_RAW ||
       (pat && pat->kind == NY_E_LITERAL &&
        pat->as.literal.kind == NY_LIT_INT && pat->tok.kind != NY_T_NIL &&
        pat->as.literal.as.i < (INT64_C(1) << 62) &&
        pat->as.literal.as.i > -(INT64_C(1) << 62)))) {
    int one = nyr_emit_const(b, 1);
    int shifted = one < 0
                      ? -1
                      : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_SHL_I64,
                                                           .dst = -1,
                                                           .a = rhs,
                                                           .b = one});
    rhs = shifted < 0 ? -1 : nyr_emit_binop(b, NYIR_OR_I64, shifted, one);
    if (rhs < 0)
      return -1;
  }
  if (nyr_expr_is_cstr(b, pat) ||
      (pat && pat->kind == NY_E_LITERAL && pat->as.literal.kind == NY_LIT_STR))
    return nyr_emit_runtime_call(b, "rt_cstr_eq", test_value, rhs, -1, 2,
                                 NYIR_SCALAR_I64_RAW);
  if (pat && (pat->kind == NY_E_LIST || pat->kind == NY_E_TUPLE ||
              pat->kind == NY_E_DICT || pat->kind == NY_E_SET ||
              nyr_expr_is_list(b, pat) || nyr_expr_is_dyn_list(b, pat))) {
    int equal =
        nyr_emit_runtime_call(b, "rt_any_eq", test_value, rhs, -1, 2, 0);
    int true_imm = nyr_emit_const(b, NY_IMM_TRUE);
    return nyr_emit_cmp(b, equal, true_imm, NYIR_CMP_EQ);
  }
  if (nyr_expr_is_f64(b, pat) || (pat && pat->kind == NY_E_LITERAL &&
                                  pat->as.literal.kind == NY_LIT_FLOAT))
    return nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_F64,
                                              .dst = -1,
                                              .a = test_value,
                                              .b = rhs,
                                              .cmp = NYIR_CMP_EQ});
  return nyr_emit_cmp(b, test_value, rhs, NYIR_CMP_EQ);
}

/*
 * Return the `index`-th top-level parameter of a `Result<ok, err>` spelling
 * (`0` = Ok payload, `1` = Err payload), or NULL when the type is not a
 * Result instantiation.  Nested instantiations keep their own commas, so the
 * split tracks bracket depth.
 */
static const char *nyr_result_generic_arg(nyr_builder_t *b,
                                          const char *type_name, int index) {
  if (!type_name || strncmp(type_name, "Result<", 7) != 0 || index < 0)
    return NULL;
  const char *start = type_name + 7;
  unsigned depth = 0;
  int seen = 0;
  const char *arg_start = start;
  for (const char *p = start;; ++p) {
    bool at_end = *p == '\0';
    bool at_sep = !at_end && depth == 0 && (*p == ',' || *p == '>');
    if (at_end || at_sep) {
      if (seen == index) {
        size_t len = (size_t)(p - arg_start);
        while (len > 0 &&
               (arg_start[len - 1] == ' ' || arg_start[len - 1] == '\t'))
          --len;
        while (len > 0 && (*arg_start == ' ' || *arg_start == '\t')) {
          ++arg_start;
          --len;
        }
        if (len == 0)
          return NULL;
        char *payload_type = ny_strndup(arg_start, len);
        if (!payload_type)
          return NULL;
        const char *owned_type = nyr_builder_own_string(b, payload_type);
        free(payload_type);
        return owned_type;
      }
      if (at_end || *p == '>')
        return NULL;
      ++seen;
      arg_start = p + 1;
    } else if (*p == '<') {
      ++depth;
    } else if (*p == '>') {
      --depth;
    }
  }
}

static const char *nyr_result_payload_type(nyr_builder_t *b, const expr_t *test,
                                           bool err_payload) {
  const char *type_name = test ? test->semantic.resolved_type_name : NULL;
  if (!type_name && test)
    type_name = test->semantic.hm_type_name;
  const stmt_t *fn = test ? test->semantic.canonical_callee_stmt : NULL;
  if ((!type_name || !*type_name) && test && test->kind == NY_E_CALL &&
      test->as.call.callee && test->as.call.callee->kind == NY_E_IDENT &&
      test->as.call.callee->as.ident.name)
    fn = fn ? fn
            : nyr_find_user_function(b, test->as.call.callee->as.ident.name);
  if ((!type_name || !*type_name) && fn && fn->kind == NY_S_FUNC)
    type_name = fn->as.fn.return_type;
  return nyr_result_generic_arg(b, type_name, err_payload ? 1 : 0);
}

static bool nyr_result_payload_is_scalar(const char *payload_type) {
  /* An uninstantiated payload type has no scalar contract: take the stored
   * language value verbatim and let the dynamic representation decode it. */
  if (!payload_type || !*payload_type)
    return false;
  if (ny_native_type_name_is_str(payload_type) ||
      ny_native_type_name_is_list(payload_type) ||
      ny_native_type_name_is_bytes(payload_type) ||
      ny_native_type_name_is_any(payload_type) ||
      ny_type_is(payload_type, "dict") || ny_type_is(payload_type, "range") ||
      ny_type_is(payload_type, "dynamic"))
    return false;
  return true;
}

static bool nyr_bind_result_pattern(nyr_builder_t *b, int test_value,
                                    const char *ok_type, const char *err_type,
                                    const expr_t *pat) {
  if (!b || !pat || (pat->kind != NY_E_CALL && pat->kind != NY_E_MEMCALL))
    return true;

  if (pat->kind == NY_E_CALL && pat->as.call.callee &&
      pat->as.call.callee->kind == NY_E_IDENT &&
      pat->as.call.callee->as.ident.name &&
      (strcmp(pat->as.call.callee->as.ident.name, "ok") == 0 ||
       strcmp(pat->as.call.callee->as.ident.name, "err") == 0)) {
    if (pat->as.call.args.len == 0)
      return true;
    /*
     * The two arms carry different instantiated payload types: `ok` holds
     * Result<A, B>::A and `err` holds Result<A, B>::B.  Scalar payloads are
     * stored raw, so they decode through rt_result_unwrap_raw; aggregates
     * (notably str) must come back as the stored language value, because the
     * scalar decoder would turn a managed string into a bare address.
     */
    bool err_arm = strcmp(pat->as.call.callee->as.ident.name, "err") == 0;
    const char *payload_type = err_arm ? err_type : ok_type;
    /* The binding's resolved type also fixes the payload contract: without
     * it an uninstantiated `ok(42)` decoded through rt_unwrap kept its tag
     * while the binding was re-typed as a raw `int` below (42 read as 85). */
    const char *decode_type = payload_type;
    for (size_t i = 0; !decode_type && i < pat->as.call.args.len; ++i) {
      const expr_t *arg = pat->as.call.args.data[i].val;
      if (arg && arg->kind == NY_E_IDENT && arg->semantic.resolved_type_name)
        decode_type = arg->semantic.resolved_type_name;
    }
    const char *unwrap = nyr_result_payload_is_scalar(decode_type)
                             ? "rt_result_unwrap_raw"
                             : "rt_unwrap";
    int payload = nyr_emit_runtime_call(b, unwrap, test_value, -1, -1, 1, 0);
    if (payload < 0)
      return false;
    for (size_t i = 0; i < pat->as.call.args.len; ++i) {
      const expr_t *arg = pat->as.call.args.data[i].val;
      if (!arg || arg->kind != NY_E_IDENT || !arg->as.ident.name ||
          strcmp(arg->as.ident.name, "_") == 0)
        continue;
      nyr_local_t *local = nyr_bind_local(b, arg->as.ident.name);
      if (!local)
        return false;
      /* Result constructors preserve scalar payloads raw. Keep that ABI for
       * scalar arms, but retain the instantiated payload type for aggregates
       * so later member/index lowering uses the right representation. */
      if (payload_type) {
        local->type_name = payload_type;
        local->is_any = ny_native_type_name_is_any(payload_type);
        local->is_list = ny_native_type_name_is_list(payload_type);
        local->is_dict = ny_type_is(payload_type, "dict");
        local->is_bytes = ny_native_type_name_is_bytes(payload_type);
        local->is_cstr = ny_native_type_name_is_str(payload_type);
        local->is_bigint = ny_type_is(payload_type, "bigint");
        local->is_f64 = ny_native_type_name_is_f64(payload_type);
        local->is_f32 = ny_native_type_name_is_f32(payload_type);
        local->semantic_rep = ny_semantic_rep_for_type(payload_type);
      } else {
        /*
         * An uninstantiated Result payload carries whatever the constructor
         * stored: a tagged scalar, a managed string, or a container handle.
         * Keep the dynamic representation so consumers format and compare the
         * binding by its runtime kind instead of assuming a raw integer
         * (which printed a captured string as its address).
         */
        local->is_any = true;
        local->semantic_rep = NY_SEM_REP_TAGGED_DYNAMIC;
        local->type_name = "any";
      }
      if (arg->semantic.resolved_type_name)
        local->type_name = arg->semantic.resolved_type_name;
      else if (payload_type)
        local->type_name = payload_type;
      if (local->type_name) {
        local->is_list = ny_native_type_name_is_list(local->type_name);
        local->is_dyn_list = ny_native_type_name_is_dyn_list(local->type_name);
        local->is_dict = ny_type_is(local->type_name, "dict");
        local->is_bytes = ny_native_type_name_is_bytes(local->type_name);
        local->is_any = ny_native_type_name_is_any(local->type_name);
        local->is_bigint = ny_type_is(local->type_name, "bigint");
        local->semantic_rep = nyr_rep_for_type(b, local->type_name);
        local->list_len_slot = -1;
      }
      if (!nyr_store_local_value(b, local->slot, payload))
        return false;
    }
    return true;
  }

  const char *pat_callee_name = NULL;
  char pat_name_buf[128] = {0};
  if (pat->kind == NY_E_CALL && pat->as.call.callee) {
    if (pat->as.call.callee->kind == NY_E_IDENT) {
      pat_callee_name = pat->as.call.callee->as.ident.name;
    } else if (pat->as.call.callee->kind == NY_E_MEMBER &&
               pat->as.call.callee->as.member.target &&
               pat->as.call.callee->as.member.target->kind == NY_E_IDENT) {
      snprintf(pat_name_buf, sizeof(pat_name_buf), "%s.%s",
               pat->as.call.callee->as.member.target->as.ident.name,
               pat->as.call.callee->as.member.name);
      pat_callee_name = pat_name_buf;
    }
  } else if (pat->kind == NY_E_MEMCALL && pat->as.memcall.name) {
    if (pat->as.memcall.target && pat->as.memcall.target->kind == NY_E_IDENT &&
        pat->as.memcall.target->as.ident.name) {
      snprintf(pat_name_buf, sizeof(pat_name_buf), "%s.%s",
               pat->as.memcall.target->as.ident.name, pat->as.memcall.name);
      pat_callee_name = pat_name_buf;
    } else {
      pat_callee_name = pat->as.memcall.name;
    }
  }
  const stmt_t *adt_enum = NULL;
  const stmt_enum_item_t *adt_item = NULL;
  int64_t adt_tag = 0;
  if (pat_callee_name &&
      (nyr_find_enum_member(b, pat_callee_name, &adt_enum, &adt_item,
                            &adt_tag) ||
       (strrchr(pat_callee_name, '.') &&
        nyr_find_enum_member(b, strrchr(pat_callee_name, '.') + 1, &adt_enum,
                             &adt_item, &adt_tag)))) {
    size_t pat_args = pat->kind == NY_E_CALL ? pat->as.call.args.len
                                             : pat->as.memcall.args.len;
    if (adt_item && adt_item->fields.len > 0) {
      for (size_t i = 0; i < pat_args && i < adt_item->fields.len; ++i) {
        const expr_t *arg = pat->kind == NY_E_CALL
                                ? pat->as.call.args.data[i].val
                                : pat->as.memcall.args.data[i].val;
        if (!arg || arg->kind != NY_E_IDENT || !arg->as.ident.name ||
            strcmp(arg->as.ident.name, "_") == 0)
          continue;
        int off = nyr_emit_const(b, (int64_t)(i * 8));
        int fptr = nyr_emit_binop(b, NYIR_ADD_I64, test_value, off);
        if (fptr < 0)
          return false;
        const enum_field_t *field_decl = &adt_item->fields.data[i];
        bool str_payload = field_decl->type_name &&
                           ny_native_type_name_is_str(field_decl->type_name);
        int val = nyr_ir_emit(
            &b->nyir, (nyr_inst_t){.op = NYIR_LOAD_I64,
                                   .dst = -1,
                                   .a = fptr,
                                   .scalar_class = str_payload
                                                       ? NYIR_SCALAR_STRING
                                                       : NYIR_SCALAR_UNKNOWN});
        if (val < 0)
          return false;
        nyr_local_t *local = nyr_bind_local(b, arg->as.ident.name);
        if (!local || !nyr_store_local_value(b, local->slot, val))
          return false;
        /* The payload word is stored raw; record the declared field type so
         * bodies the semantic pass does not annotate (stdlib modules) still
         * know the local is a raw int and tag it when it is appended. */
        const enum_field_t *payload_field = &adt_item->fields.data[i];
        if (local->semantic_rep == NY_SEM_REP_UNRESOLVED &&
            ny_native_type_name_is_int(payload_field->type_name))
          local->semantic_rep = NY_SEM_REP_RAW_INT;
        /* A function-typed payload is a callable value; without the closure
         * representation a call through the bound name lowered to zero. */
        else if (local->semantic_rep == NY_SEM_REP_UNRESOLVED &&
                 ((payload_field->type_name &&
                   strcmp(payload_field->type_name, "fnptr") == 0) ||
                  (payload_field->type_src &&
                   strncmp(payload_field->type_src, "fn(", 3) == 0)))
          local->semantic_rep = NY_SEM_REP_CLOSURE;
      }
      return true;
    }
  }

  return true;
}
static int nyr_lower_match_patterns(nyr_builder_t *b, int test_value,
                                    const match_arm_t *arm, bool test_any) {
  if (!arm || arm->patterns.len == 0)
    return nyr_emit_const(b, 0);
  int combined = -1;
  for (size_t i = 0; i < arm->patterns.len; ++i) {
    int cur =
        nyr_lower_match_pattern(b, test_value, arm->patterns.data[i], test_any);
    if (cur < 0)
      return -1;
    combined =
        combined < 0 ? cur : nyr_emit_binop(b, NYIR_OR_I64, combined, cur);
    if (combined < 0)
      return -1;
  }
  return combined;
}

/*
 * A small, dense integer match can use a
 * comparison tree instead of testing every
 * arm in source order. Keep this
 * deliberately narrow: guarded arms,
 * ranges, duplicate literals, and sparse
 * values retain the general matcher below
 * so first-match semantics and arbitrary
 * pattern evaluation stay exact.
 */
typedef struct {
  int64_t value;
  size_t arm_index;
  int label;
} ny_native_dense_case_t;

static bool nyr_collect_dense_cases(const stmt_t *s,
                                    ny_native_dense_case_t *cases,
                                    size_t *count_out,
                                    const stmt_t **default_conseq_out,
                                    size_t *wildcard_arm_out) {
  if (!s || !cases || !count_out || !default_conseq_out || !wildcard_arm_out ||
      s->kind != NY_S_MATCH || s->as.match.arms.len < 3 ||
      s->as.match.arms.len > 33) {
    return false;
  }

  *default_conseq_out = s->as.match.default_conseq;
  *wildcard_arm_out = SIZE_MAX;
  size_t count = 0;
  for (size_t i = 0; i < s->as.match.arms.len; ++i) {
    const match_arm_t *arm = &s->as.match.arms.data[i];
    if (arm->guard || arm->patterns.len != 1) {
      return false;
    }
    const expr_t *pat = arm->patterns.data[0];
    if (i == s->as.match.arms.len - 1 && !s->as.match.default_conseq &&
        nyr_pattern_is_wildcard(pat)) {
      *default_conseq_out = arm->conseq;
      *wildcard_arm_out = i;
      continue;
    }
    if (count >= 32 || !pat || pat->kind != NY_E_LITERAL ||
        pat->as.literal.kind != NY_LIT_INT || pat->tok.kind == NY_T_NIL) {
      return false;
    }

    int64_t value = pat->as.literal.as.i;
    size_t pos = count;
    while (pos > 0 && cases[pos - 1].value > value) {
      cases[pos] = cases[pos - 1];
      --pos;
    }
    if ((pos > 0 && cases[pos - 1].value == value) ||
        (pos < count && cases[pos].value == value)) {
      return false;
    }
    cases[pos] =
        (ny_native_dense_case_t){.value = value, .arm_index = i, .label = -1};
    ++count;
  }

  if (count < 3) {
    return false;
  }
  uint64_t span = (uint64_t)cases[count - 1].value - (uint64_t)cases[0].value;
  if (span > (uint64_t)count * 2u) {
    return false;
  }
  *count_out = count;
  return true;
}

static bool nyr_emit_dense_dispatch(nyr_builder_t *b,
                                    const ny_native_dense_case_t *cases,
                                    size_t lo, size_t hi, int test_value,
                                    int default_label, bool contiguous) {
  if (lo > hi)
    return nyr_emit_br(b, default_label);
  size_t mid = lo + (hi - lo) / 2;
  if (lo == hi) {
    if (contiguous)
      return nyr_emit_br(b, cases[mid].label);
    int rhs = nyr_emit_const(b, cases[mid].value);
    if (rhs < 0)
      return false;
    int equal = nyr_emit_cmp(b, test_value, rhs, NYIR_CMP_EQ);
    return equal >= 0 && nyr_emit_br_if(b, equal, cases[mid].label) &&
           nyr_emit_br(b, default_label);
  }
  int rhs = nyr_emit_const(b, cases[mid].value);
  if (rhs < 0)
    return false;

  int left_label = b->next_label++;
  int right_label = b->next_label++;
  int at_most = nyr_emit_cmp(b, test_value, rhs, NYIR_CMP_LE);
  if (at_most < 0 || !nyr_emit_br_if(b, at_most, left_label) ||
      !nyr_emit_br(b, right_label) || !nyr_emit_label(b, left_label) ||
      !nyr_emit_dense_dispatch(b, cases, lo, mid, test_value, default_label,
                               contiguous) ||
      !nyr_emit_label(b, right_label) ||
      !nyr_emit_dense_dispatch(b, cases, mid + 1, hi, test_value, default_label,
                               contiguous))
    return false;
  return true;
}

/* A match's slot records the physical
 * carriers of its arm values. Preserve
 * unanimous raw integer producers before
 * conservative expression inference. */
static void nyr_stamp_match_join(nyr_builder_t *b, int slot, int value) {
  bool found = false;
  for (size_t i = 0; i < b->nyir.len; ++i) {
    const nyr_inst_t *inst = &b->nyir.data[i];
    if (inst->op != NYIR_STORE_LOCAL || inst->imm != slot)
      continue;
    nyr_scalar_class_t cls = nyr_value_scalar_class(b, inst->a);
    if (cls != NYIR_SCALAR_I64_RAW) {
      bool initial_zero = !found && cls == NYIR_SCALAR_UNKNOWN;
      if (initial_zero) {
        initial_zero = false;
        for (size_t j = 0; j < i; ++j)
          if (b->nyir.data[j].dst == inst->a &&
              b->nyir.data[j].op == NYIR_CONST_I64 && b->nyir.data[j].imm == 0)
            initial_zero = true;
      }
      if (!initial_zero)
        return;
    }
    found = true;
  }
  if (found && b->nyir.len && b->nyir.data[b->nyir.len - 1].dst == value)
    b->nyir.data[b->nyir.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
}

static bool nyr_lower_dense_match(nyr_builder_t *b, const stmt_t *s,
                                  int test_value, int result_slot,
                                  int merge_label, bool entry_return,
                                  bool *lowered_out) {
  ny_native_dense_case_t cases[32];
  size_t count = 0;
  const stmt_t *default_conseq = NULL;
  size_t wildcard_arm = SIZE_MAX;
  if (!nyr_collect_dense_cases(s, cases, &count, &default_conseq,
                               &wildcard_arm)) {
    *lowered_out = false;
    return true;
  }

  int default_label = b->next_label++;
  int lower_label = b->next_label++;
  int dispatch_label = b->next_label++;
  for (size_t i = 0; i < count; ++i)
    cases[i].label = b->next_label++;

  bool contiguous = (uint64_t)cases[count - 1].value - (uint64_t)cases[0].value ==
                    (uint64_t)(count - 1u);
  int min_value = nyr_emit_const(b, cases[0].value);
  int max_value = nyr_emit_const(b, cases[count - 1].value);
  int at_least =
      min_value < 0 ? -1 : nyr_emit_cmp(b, test_value, min_value, NYIR_CMP_GE);
  int at_most =
      max_value < 0 ? -1 : nyr_emit_cmp(b, test_value, max_value, NYIR_CMP_LE);
  if (at_least < 0 || at_most < 0 ||
      !nyr_emit_br_if(b, at_least, lower_label) ||
      !nyr_emit_br(b, default_label) || !nyr_emit_label(b, lower_label) ||
      !nyr_emit_br_if(b, at_most, dispatch_label) ||
      !nyr_emit_br(b, default_label) || !nyr_emit_label(b, dispatch_label) ||
      !nyr_emit_dense_dispatch(b, cases, 0, count - 1, test_value,
                               default_label, contiguous))
    return false;

  bool all_taken_paths_return = true;
  for (size_t arm_index = 0; arm_index < s->as.match.arms.len; ++arm_index) {
    if (arm_index == wildcard_arm)
      continue;
    size_t case_index = count;
    for (size_t i = 0; i < count; ++i) {
      if (cases[i].arm_index == arm_index) {
        case_index = i;
        break;
      }
    }
    if (case_index == count || !nyr_emit_label(b, cases[case_index].label))
      return false;
    b->last_value = -1;
    b->emitted_return = false;
    if (!nyr_lower_scoped_body(b, s->as.match.arms.data[arm_index].conseq))
      return false;
    if (!b->emitted_return) {
      all_taken_paths_return = false;
      nyr_scalar_class_t result_class =
          b->last_value >= 0 ? nyr_value_scalar_class(b, b->last_value)
                             : NYIR_SCALAR_UNKNOWN;
      if (b->last_value >= 0 && (b->match_result_any || b->match_box_return) &&
          (result_class == NYIR_SCALAR_I64_RAW ||
           result_class == NYIR_SCALAR_F64 ||
           result_class == NYIR_SCALAR_F32)) {
        b->last_value = nyr_emit_runtime_call(b, "rt_tag", b->last_value, -1,
                                              -1, 1, NYIR_SCALAR_I64_TAGGED);
        if (b->last_value < 0)
          return false;
      }
      if (b->last_value >= 0 &&
          !nyr_store_local_value(b, result_slot, b->last_value))
        return false;
      if (!nyr_emit_br(b, merge_label))
        return false;
    }
  }

  if (default_conseq) {
    if (!nyr_emit_label(b, default_label))
      return false;
    b->last_value = -1;
    b->emitted_return = false;
    if (!nyr_lower_scoped_body(b, default_conseq))
      return false;
    if (!b->emitted_return) {
      all_taken_paths_return = false;
      nyr_scalar_class_t result_class =
          b->last_value >= 0 ? nyr_value_scalar_class(b, b->last_value)
                             : NYIR_SCALAR_UNKNOWN;
      if (b->last_value >= 0 && (b->match_result_any || b->match_box_return) &&
          (result_class == NYIR_SCALAR_I64_RAW ||
           result_class == NYIR_SCALAR_F64 ||
           result_class == NYIR_SCALAR_F32)) {
        b->last_value = nyr_emit_runtime_call(b, "rt_tag", b->last_value, -1,
                                              -1, 1, NYIR_SCALAR_I64_TAGGED);
        if (b->last_value < 0)
          return false;
      }
      if (b->last_value >= 0 &&
          !nyr_store_local_value(b, result_slot, b->last_value))
        return false;
      if (!nyr_emit_br(b, merge_label))
        return false;
    }
  } else {
    all_taken_paths_return = false;
    if (!nyr_emit_label(b, default_label) || !nyr_emit_br(b, merge_label))
      return false;
  }

  b->emitted_return = entry_return || all_taken_paths_return;
  if (!b->emitted_return) {
    if (!nyr_emit_label(b, merge_label))
      return false;
    int loaded = nyr_load_local_value(b, result_slot);
    if (loaded < 0)
      return false;
    nyr_stamp_match_join(b, result_slot, loaded);
    b->last_value = loaded;
  }
  *lowered_out = true;
  return true;
}

static bool nyr_match_arm_statically_dead(const expr_t *test,
                                          const match_arm_t *arm) {
  if (!test || test->kind != NY_E_LITERAL || !arm || arm->patterns.len == 0)
    return false;
  if (test->as.literal.kind == NY_LIT_INT) {
    int64_t tv = test->as.literal.as.i;
    for (size_t i = 0; i < arm->patterns.len; ++i) {
      const expr_t *p = arm->patterns.data[i];
      if (!p || p->kind != NY_E_LITERAL || p->as.literal.kind != NY_LIT_INT)
        return false;
      if (p->as.literal.as.i == tv)
        return false;
    }
    return true;
  }
  return false;
}

/* A `case` expression feeding a dynamic
 * consumer must hand it the tagged ABI. Arm
 * bodies whose tail is an unboxed raw
 * scalar (int literal, native scalar
 * arithmetic over scalar operands, or a raw
 * local) are the producers this predicate
 * recognizes; pointers/strings/any-valued
 * tails already carry their ABI value and
 * must not be tagged a second time. */
static bool nyr_arm_tail_is_raw_scalar(nyr_builder_t *b, const stmt_t *body) {
  const stmt_t *s = body;
  if (s && s->kind == NY_S_BLOCK && s->as.block.body.len > 0)
    s = s->as.block.body.data[s->as.block.body.len - 1];
  if (!s)
    return false;
  const expr_t *e = NULL;
  if (s->kind == NY_S_EXPR)
    e = s->as.expr.expr;
  else if (s->kind == NY_S_RETURN)
    e = s->as.ret.value;
  if (!e)
    return false;
  if (e->kind == NY_E_LITERAL && e->as.literal.kind == NY_LIT_INT &&
      e->tok.kind != NY_T_NIL)
    return true;
  if (e->kind == NY_E_BINARY && e->as.binary.op && !nyr_expr_is_f64(b, e) &&
      !nyr_expr_is_f32(b, e) && !nyr_expr_is_any(b, e) &&
      !nyr_expr_is_bool(b, e))
    return true;
  if (e->kind == NY_E_IDENT && e->as.ident.name) {
    const nyr_local_t *l = nyr_find_local(b, e->as.ident.name);
    return l && !l->is_any && !l->is_cstr && !l->is_bytes && !l->is_dict &&
           !l->is_list && !l->is_bigint && !l->is_f64 && !l->is_f32;
  }
  return false;
}

static bool nyr_lower_match_impl(nyr_builder_t *b, const stmt_t *s);
static bool nyr_value_is_dynamic_arith_result(nyr_builder_t *b, int value);

/* Whether some arm (or the default) of a match ends in a raw integer
 * scalar, which makes HM type the match result as a raw `int`. */
static bool nyr_arm_tail_is_raw_int(nyr_builder_t *b, const stmt_t *body) {
  if (nyr_arm_tail_is_raw_scalar(b, body))
    return true;
  /* `-1`: unary minus over an integer literal. */
  const stmt_t *t = body;
  if (t && t->kind == NY_S_BLOCK && t->as.block.body.len > 0)
    t = t->as.block.body.data[t->as.block.body.len - 1];
  const expr_t *e = t && t->kind == NY_S_EXPR ? t->as.expr.expr : NULL;
  return e && e->kind == NY_E_UNARY && e->as.unary.op &&
         strcmp(e->as.unary.op, "-") == 0 && e->as.unary.right &&
         e->as.unary.right->kind == NY_E_LITERAL &&
         e->as.unary.right->as.literal.kind == NY_LIT_INT &&
         e->as.unary.right->tok.kind != NY_T_NIL;
}

static bool nyr_match_has_raw_int_arm(nyr_builder_t *b, const stmt_t *s) {
  for (size_t i = 0; i < s->as.match.arms.len; ++i)
    if (nyr_arm_tail_is_raw_int(b, s->as.match.arms.data[i].conseq))
      return true;
  return s->as.match.default_conseq &&
         nyr_arm_tail_is_raw_int(b, s->as.match.default_conseq);
}

/* Whether a lowered arm value carries the dynamic (tagged) representation:
 * an `any` binding (e.g. an uninstantiated Result payload), a tagged value,
 * or an `rt_any_*` arithmetic result. */
static bool nyr_arm_value_is_dynamic(nyr_builder_t *b, const stmt_t *body,
                                     int value) {
  if (value < 0)
    return false;
  if (nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_TAGGED ||
      nyr_value_is_dynamic_arith_result(b, value))
    return true;
  const stmt_t *t = body;
  if (t && t->kind == NY_S_BLOCK && t->as.block.body.len > 0)
    t = t->as.block.body.data[t->as.block.body.len - 1];
  if (!t || t->kind != NY_S_EXPR || !t->as.expr.expr ||
      t->as.expr.expr->kind != NY_E_IDENT || !t->as.expr.expr->as.ident.name)
    return false;
  const nyr_local_t *l = nyr_find_local(b, t->as.expr.expr->as.ident.name);
  return l && l->is_any;
}

/*
 * A value-expression match (`def d = match ...`) feeds its consumer, whose
 * type decides the representation; boxing its arms for an `any` function
 * return stored a tagged word where HM typed a raw `int` (42 read as 85).
 * Nested matches inherit the decision of the enclosing one.
 */
static bool nyr_lower_match(nyr_builder_t *b, const stmt_t *s) {
  bool saved_box = b->match_box_return;
  b->match_box_return = b->match_value_expr ? false
                        : b->match_depth    ? saved_box
                                            : b->return_any;
  b->match_value_expr = false;
  ++b->match_depth;
  bool ok = nyr_lower_match_impl(b, s);
  --b->match_depth;
  b->match_box_return = saved_box;
  return ok;
}

static bool nyr_lower_match_impl(nyr_builder_t *b, const stmt_t *s) {
  if (!s || s->kind != NY_S_MATCH || !s->as.match.test)
    return nyr_fail(b, "native NYIR lower: "
                       "malformed case/match");

  size_t static_arm = 0;
  int static_selection = nyr_static_match_arm(s, &static_arm);
  if (static_selection == 1)
    return nyr_lower_scoped_body(b, s->as.match.arms.data[static_arm].conseq);
  if (static_selection == 2)
    return !s->as.match.default_conseq ||
           nyr_lower_scoped_body(b, s->as.match.default_conseq);

  int test_value = nyr_lower_expr(b, s->as.match.test);
  if (test_value < 0)
    return false;
  /* The emitted producer class decides: a scrutinee the checker left as
   * `any` (an enum member read at top level, for one) can still lower to a
   * raw tag, and tagging the patterns against it made `Red`'s tagged 0 equal
   * `Green`'s raw 1. */
  nyr_scalar_class_t test_class = nyr_value_scalar_class(b, test_value);
  bool test_any = test_class == NYIR_SCALAR_I64_TAGGED ||
                  (test_class != NYIR_SCALAR_I64_RAW &&
                   nyr_expr_is_any(b, s->as.match.test));
  const char *result_ok_type =
      nyr_result_payload_type(b, s->as.match.test, false);
  const char *result_err_type =
      nyr_result_payload_type(b, s->as.match.test, true);

  int result_slot = nyr_temp_slot(b);
  /* A raw-`int` match result (no boxing, a raw integer arm elsewhere) must
   * not store a dynamic arm value as is: `ok(n) -> n` on an uninstantiated
   * `ok(42)` stored the tagged 85 where the consumer reads a raw 42. */
  bool decode_dynamic_arms = !b->match_result_any && !b->match_box_return &&
                             nyr_match_has_raw_int_arm(b, s);
  int merge_label = b->next_label++;
  bool entry_return = b->emitted_return;
  int entry_last_value = b->last_value;
  bool all_taken_paths_return = true;
  bool wildcard_default = false;

  /* The seed is the result only when no arm runs. With a catch-all arm
   * (default branch or an unguarded `_`) some arm always stores, so the seed
   * is dead: seed with 0 rather than the previous statement's value, whose
   * class (an f64 local before `match i%6 {...}`) would otherwise type the
   * join and stamp an int function's return as f64. */
  bool catch_all = s->as.match.default_conseq != NULL;
  for (size_t i = 0; !catch_all && i < s->as.match.arms.len; ++i) {
    const match_arm_t *arm = &s->as.match.arms.data[i];
    if (arm->guard)
      continue;
    for (size_t p = 0; p < arm->patterns.len && !catch_all; ++p)
      catch_all = nyr_pattern_is_wildcard(arm->patterns.data[p]);
  }
  int initial = entry_last_value >= 0 && !catch_all ? entry_last_value
                                                    : nyr_emit_const(b, 0);
  if (initial < 0 || !nyr_store_local_value(b, result_slot, initial))
    return false;
  bool dense_lowered = false;
  /* Dense dispatch compares raw integers. Tagged dynamic subjects must use
   * the general matcher so literal patterns retain their runtime tags. */
  if (!test_any &&
      !nyr_lower_dense_match(b, s, test_value, result_slot, merge_label,
                             entry_return, &dense_lowered))
    return false;
  if (dense_lowered)
    return true;

  for (size_t i = 0; i < s->as.match.arms.len; ++i) {
    match_arm_t *arm = &s->as.match.arms.data[i];
    size_t arm_scope = nyr_scope_mark(b);
    if (nyr_match_arm_statically_dead(s->as.match.test, arm)) {
      nyr_scope_restore(b, arm_scope);
      continue;
    }
    int next_label = b->next_label++;
    bool has_wildcard = false;
    for (size_t p = 0; p < arm->patterns.len; ++p)
      has_wildcard |= nyr_pattern_is_wildcard(arm->patterns.data[p]);
    bool unconditional_wildcard = has_wildcard && !arm->guard;
    int pat = nyr_lower_match_patterns(b, test_value, arm, test_any);
    if (pat < 0)
      return false;
    /* Match predicates may be raw NYIR
     * booleans (0/1) or boxed runtime
     * booleans (NY_IMM_FALSE/NY_IMM_TRUE).
     * Branch through an explicit success
     * block so the shared branch normalizer
     * handles both forms without carrying a
     * negated value across the arm
     * boundary. */
    int pat_pass_label = b->next_label++;
    if (unconditional_wildcard) {
      if (!nyr_emit_br(b, pat_pass_label) || !nyr_emit_label(b, pat_pass_label))
        return false;
      wildcard_default = true;
    } else if (!nyr_emit_br_if(b, pat, pat_pass_label) ||
               !nyr_emit_br(b, next_label) ||
               !nyr_emit_label(b, pat_pass_label)) {
      return false;
    }

    if (!nyr_bind_result_pattern(b, test_value, result_ok_type, result_err_type,
                                 arm->patterns.len == 1 ? arm->patterns.data[0]
                                                        : NULL))
      return false;
    if (arm->guard) {
      int guard = nyr_lower_expr(b, arm->guard);
      int guard_pass_label = b->next_label++;
      if (guard < 0 || !nyr_emit_br_if(b, guard, guard_pass_label) ||
          !nyr_emit_br(b, next_label) || !nyr_emit_label(b, guard_pass_label))
        return false;
    }

    b->last_value = -1;
    b->emitted_return = false;
    if (!nyr_lower_scoped_body(b, arm->conseq))
      return false;
    bool arm_returns = b->emitted_return;
    if (!arm_returns) {
      all_taken_paths_return = false;
      nyr_scalar_class_t result_class =
          b->last_value >= 0 ? nyr_value_scalar_class(b, b->last_value)
                             : NYIR_SCALAR_UNKNOWN;
      if (b->last_value >= 0 && (b->match_result_any || b->match_box_return) &&
          (nyr_arm_tail_is_raw_scalar(b, arm->conseq) ||
           result_class == NYIR_SCALAR_F64 ||
           result_class == NYIR_SCALAR_F32)) {
        int boxed = nyr_emit_runtime_call(b, "rt_tag", b->last_value, -1, -1, 1,
                                          NYIR_SCALAR_I64_TAGGED);
        if (boxed < 0)
          return false;
        b->last_value = boxed;
      } else if (decode_dynamic_arms &&
                 nyr_arm_value_is_dynamic(b, arm->conseq, b->last_value)) {
        int raw = nyr_emit_runtime_call(b, "rt_any_to_i64", b->last_value, -1,
                                        -1, 1, NYIR_SCALAR_I64_RAW);
        if (raw < 0)
          return false;
        b->last_value = raw;
      }
      if (b->last_value >= 0 &&
          !nyr_store_local_value(b, result_slot, b->last_value))
        return false;
      if (!nyr_emit_br(b, merge_label))
        return false;
    }
    nyr_scope_restore(b, arm_scope);

    if (unconditional_wildcard)
      break;
    if (!nyr_emit_label(b, next_label))
      return false;
  }

  if (s->as.match.default_conseq) {
    b->last_value = -1;
    b->emitted_return = false;
    if (!nyr_lower_scoped_body(b, s->as.match.default_conseq))
      return false;
    bool default_returns = b->emitted_return;
    if (!default_returns) {
      all_taken_paths_return = false;
      nyr_scalar_class_t result_class =
          b->last_value >= 0 ? nyr_value_scalar_class(b, b->last_value)
                             : NYIR_SCALAR_UNKNOWN;
      if (b->last_value >= 0 && (b->match_result_any || b->match_box_return) &&
          (nyr_arm_tail_is_raw_scalar(b, s->as.match.default_conseq) ||
           result_class == NYIR_SCALAR_F64 ||
           result_class == NYIR_SCALAR_F32)) {
        int boxed = nyr_emit_runtime_call(b, "rt_tag", b->last_value, -1, -1, 1,
                                          NYIR_SCALAR_I64_TAGGED);
        if (boxed < 0)
          return false;
        b->last_value = boxed;
      } else if (decode_dynamic_arms &&
                 nyr_arm_value_is_dynamic(b, s->as.match.default_conseq,
                                          b->last_value)) {
        int raw = nyr_emit_runtime_call(b, "rt_any_to_i64", b->last_value, -1,
                                        -1, 1, NYIR_SCALAR_I64_RAW);
        if (raw < 0)
          return false;
        b->last_value = raw;
      }
      if (b->last_value >= 0 &&
          !nyr_store_local_value(b, result_slot, b->last_value))
        return false;
      if (!nyr_emit_br(b, merge_label))
        return false;
    }
  } else if (!wildcard_default) {
    all_taken_paths_return = false;
  }

  b->emitted_return = entry_return || all_taken_paths_return;
  if (!b->emitted_return) {
    if (!nyr_emit_label(b, merge_label))
      return false;
    int loaded = nyr_load_local_value(b, result_slot);
    if (loaded < 0)
      return false;
    nyr_stamp_match_join(b, result_slot, loaded);
    b->last_value = loaded;
  }
  return true;
}

/*
 * Convert only a direct self-call in return
 * position and only when all parameters use
 * the scalar ABI.  Argument expressions are
 * evaluated before any parameter slot is
 * overwritten, preserving ordinary call
 * semantics.
 */
static int nyr_lower_tail_return(nyr_builder_t *b, const expr_t *value) {
  if (!b || !b->tail_recur_enabled || b->loop_depth != 0 ||
      b->defer_count != 0 || !value || value->kind != NY_E_CALL ||
      !value->as.call.callee || value->as.call.callee->kind != NY_E_IDENT ||
      !b->current_fn_name ||
      strcmp(value->as.call.callee->as.ident.name, b->current_fn_name) != 0 ||
      value->as.call.args.len != b->tail_param_count)
    return 0;
  size_t count = b->tail_param_count;
  int *args = count ? malloc(count * sizeof(*args)) : NULL;
  if (count && !args) {
    return nyr_fail(b, NY_NATIVE_ALLOC_FAIL), -1;
  }
  for (size_t i = 0; i < count; ++i) {
    args[i] = nyr_lower_expr(b, value->as.call.args.data[i].val);
    if (args[i] < 0) {
      free(args);
      return -1;
    }
  }
  for (size_t i = 0; i < count; ++i) {
    if (!nyr_store_local_value(b, b->tail_param_slots[i], args[i])) {
      free(args);
      return -1;
    }
  }
  free(args);
  if (!nyr_emit_br(b, b->tail_loop_label))
    return -1;
  b->emitted_return = true;
  b->last_value = -1;
  return 1;
}

/* Whether a function body contains a value-less `return` (outside nested
 * lambdas, which are separate statements trees). */
static bool nyr_stmt_has_bare_return(const stmt_t *s, unsigned depth) {
  if (!s || depth > 256)
    return false;
  switch (s->kind) {
  case NY_S_RETURN:
    return !s->as.ret.value;
  case NY_S_BLOCK:
    for (size_t i = 0; s->as.block.body.data && i < s->as.block.body.len; ++i)
      if (nyr_stmt_has_bare_return(s->as.block.body.data[i], depth + 1))
        return true;
    return false;
  case NY_S_IF:
    return nyr_stmt_has_bare_return(s->as.iff.conseq, depth + 1) ||
           nyr_stmt_has_bare_return(s->as.iff.alt, depth + 1);
  case NY_S_WHILE:
    return nyr_stmt_has_bare_return(s->as.whl.body, depth + 1);
  case NY_S_FOR:
    return nyr_stmt_has_bare_return(s->as.fr.body, depth + 1);
  case NY_S_TRY:
    return nyr_stmt_has_bare_return(s->as.tr.body, depth + 1) ||
           nyr_stmt_has_bare_return(s->as.tr.handler, depth + 1);
  default:
    return false;
  }
}

/* Whether an `if` statement used as a function tail produces a value on
 * every path: it needs an `else`, and each branch must end in an expression
 * statement or in another such `if`/block. */
static bool nyr_if_stmt_yields_value(const stmt_t *s) {
  for (int depth = 0; s && depth < 64; ++depth) {
    if (s->kind == NY_S_EXPR)
      return true;
    if (s->kind == NY_S_BLOCK) {
      if (s->as.block.body.len == 0)
        return false;
      s = s->as.block.body.data[s->as.block.body.len - 1];
      continue;
    }
    if (s->kind == NY_S_IF) {
      if (!s->as.iff.alt || !nyr_if_stmt_yields_value(s->as.iff.conseq))
        return false;
      s = s->as.iff.alt;
      continue;
    }
    return false;
  }
  return false;
}

/* Result of rt_any_add/sub/mul/...: a tagged language value even when the
 * expression's static type is int. */
static bool nyr_value_is_dynamic_arith_result(nyr_builder_t *b, int value) {
  const nyr_inst_t *def = nyr_reg_def_inst(b, value);
  return def && def->op == NYIR_CALL && def->symbol &&
         strncmp(def->symbol, "rt_any_", 7) == 0;
}

static int nyr_normalize_return(nyr_builder_t *b, const expr_t *expr,
                                int value) {
  if (!b || value < 0)
    return value;

  if (!expr) {
    /* A function whose body ends in a value-producing statement (case/if)
     * rather than a tail expression has no expression to classify here, but
     * a declared bool result still crosses the user-function ABI as a
     * dynamic boolean. Raw 0/1 predicate producers must be boxed once so
     * callers see NY_IMM_TRUE/NY_IMM_FALSE instead of untagging 1 to 0. */
    if (b->return_type && strcmp(b->return_type, "bool") == 0 &&
        nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_RAW)
      return nyr_box_bool(b, value);
    return value;
  }
  /* A tail local can leave scope before its
   * implicit return is normalized. In that
   * case its load may have unknown class
   * even though every write to the slot is
   * machine-f64. Recover that physical fact
   * before choosing the declared return
   * conversion, including when contextual
   * inference made an any return look like
   * a float return. */
  if (expr->kind == NY_E_IDENT && expr->as.ident.name &&
      !nyr_value_is_f64(b, value, 0)) {
    const nyr_local_t *local = nyr_find_local_nearest(b, expr->as.ident.name);
    const nyr_inst_t *value_def = nyr_reg_def_inst(b, value);
    int64_t slot = local ? local->slot
                   : value_def && value_def->op == NYIR_LOAD_LOCAL
                       ? value_def->imm
                       : -1;
    bool saw_store = false;
    bool all_f64_stores = slot >= 0;
    for (size_t si = 0; slot >= 0 && si < b->nyir.len; ++si) {
      const nyr_inst_t *store_inst = &b->nyir.data[si];
      if (store_inst->op != NYIR_STORE_LOCAL || store_inst->imm != slot)
        continue;
      saw_store = true;
      if (store_inst->scalar_class != NYIR_SCALAR_F64 &&
          nyr_value_scalar_class(b, store_inst->a) != NYIR_SCALAR_F64) {
        all_f64_stores = false;
        break;
      }
    }
    if (saw_store && all_f64_stores) {
      value =
          nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                             .dst = -1,
                                             .a = -1,
                                             .b = -1,
                                             .imm = slot,
                                             .scalar_class = NYIR_SCALAR_F64});
      if (value < 0)
        return -1;
    }
  }
  /* Nullable returns use the tagged nil
   * immediate at their ABI boundary. NYIR's
   * ordinary scalar literal lowering keeps
   * nil as raw zero for arithmetic
   * compatibility, but returning that zero
   * from `?T` makes `is_nil`
   * indistinguishable from integer zero. */
  if (expr->tok.kind == NY_T_NIL && b->return_type &&
      (b->return_type[0] == '?' || strchr(b->return_type, '?') != NULL))
    return nyr_emit_const(b, NY_IMM_NIL);
  /* Numeric operators can retain
   * machine-f64 form through a dynamic
   * local even in an integer-returning
   * helper (for example the unboxed
   * accumulator in str.parse_int). Convert
   * at the declared ABI boundary. */
  if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
      nyr_value_is_f64(b, value, 0))
    return nyr_emit_runtime_call(b, "rt_f64_to_i64", value, -1, -1, 1,
                                 NYIR_SCALAR_I64_RAW);
  if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
      nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_RAW)
    return value;
  /* A call through an untyped/fnptr
   * callable yields the canonical tagged
   * word.  A declared raw-scalar return
   * must unbox it here, or the tagged
   * payload (raw 5 returned as tagged 11)
   * leaks as the function's result and
   * every later comparison shifts by the
   * tag bit. */
  if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
      nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_TAGGED) {
    /*
     * `load_layout(...)` of a narrow field
     * is lowered by the dedicated special
     * case into an already-decoded raw
     * machine word (untag + sign-extend).
     * Its generic builtin declaration is
     * `any`, so the TAGGED_DYNAMIC stamp on
     * the call would make this boundary
     * decode the value a second time:
     * `TypeTextureInfo_load_index` returned
     * 1 where the stored field was 3 (odd
     * raw words halve).  The layout special
     * case owns the conversion.
     */
    bool layout_load_call =
        expr->kind == NY_E_CALL && expr->as.call.callee &&
        expr->as.call.callee->kind == NY_E_IDENT &&
        expr->as.call.callee->as.ident.name && expr->as.call.args.len == 3 &&
        strcmp(expr->as.call.callee->as.ident.name, "load_layout") == 0 &&
        expr->as.call.args.data[1].val &&
        expr->as.call.args.data[1].val->kind == NY_E_LITERAL &&
        expr->as.call.args.data[1].val->as.literal.kind == NY_LIT_STR &&
        expr->as.call.args.data[2].val &&
        expr->as.call.args.data[2].val->kind == NY_E_LITERAL &&
        expr->as.call.args.data[2].val->as.literal.kind == NY_LIT_STR;
    if (!layout_load_call)
      return nyr_emit_runtime_call(b, "rt_any_to_i64", value, -1, -1, 1, 0);
  }
  /* Captured lambda frames store scalar
   * environment slots in the raw NYIR ABI.
   * Calls through a closure are dynamic, so
   * a scalar returned directly from a
   * captured local must be boxed before it
   * leaves the lambda frame. */
  if (b->lambda_entry && b->lambda_entry->capture_count > 0 &&
      expr->kind == NY_E_IDENT && expr->as.ident.name) {
    const nyr_local_t *local = nyr_find_local(b, expr->as.ident.name);
    if (local && local->is_capture && !local->is_any && !local->is_cstr &&
        !local->is_bytes && !local->is_dict && !local->is_list &&
        !local->is_bigint && !local->is_f64 && !local->is_f32)
      return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
  }
  /* A declared bool crosses the
   * user-function ABI as a dynamic boolean.
   * Comparisons and logical operators are
   * intentionally raw 0/1 inside NYIR, but
   * callers pass the result to dynamic
   * runtime predicates and assertions. Box
   * it once at the typed function boundary
   * so native and VM calls agree. */
  if (b->return_type && strcmp(b->return_type, "bool") == 0 &&
      (nyr_expr_is_bool(b, expr) ||
       nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_RAW))
    return nyr_box_bool(b, value);
  /* A typed f64 result uses the machine
   * floating return ABI.  Dynamic helpers
   * return a boxed Ny float, while a raw
   * integer expression is still an integer
   * value; normalize each representation
   * explicitly instead of bitcasting a
   * pointer or tagged word as IEEE bits. */
  if (b->return_type &&
      (ny_native_type_name_is_f64(b->return_type) ||
       nyr_rep_for_type(b, b->return_type) == NY_SEM_REP_F64)) {
    /* `load_layout` is typed by the
     * selected layout field.  Its native
     * lowering returns a real f64 for wide
     * floating fields, but the generic
     * builtin declaration is `any`, so
     * expression inference cannot identify
     * that result on its own.  Preserve the
     * floating ABI here instead of feeding
     * the f64 register through the
     * integer-to-f64 numeric cast. */
    bool layout_f64 = false;
    if (expr && expr->kind == NY_E_CALL && ny_native_call_leaf(expr) &&
        strcmp(ny_native_call_leaf(expr), "load_layout") == 0 &&
        expr->as.call.args.len == 3 && expr->as.call.args.data[1].val &&
        expr->as.call.args.data[1].val->kind == NY_E_LITERAL &&
        expr->as.call.args.data[1].val->as.literal.kind == NY_LIT_STR &&
        expr->as.call.args.data[2].val &&
        expr->as.call.args.data[2].val->kind == NY_E_LITERAL &&
        expr->as.call.args.data[2].val->as.literal.kind == NY_LIT_STR) {
      size_t field_size = 0;
      layout_f64 = nyr_ast_layout_query(
                       b, expr->as.call.args.data[1].val->as.literal.as.s.data,
                       expr->as.call.args.data[2].val->as.literal.as.s.data,
                       &field_size, NULL, NULL) &&
                   field_size >= 8;
    }
    if (layout_f64)
      return value;
    /* The expression's declared type can
     * describe the formal/contextual ABI
     * rather than the bits currently in the
     * NYIR value (notably an integer passed
     * through a `number` parameter).
     * Preserve only a value whose emitted
     * scalar class is actually floating
     * point; otherwise convert the raw
     * integer or tagged dynamic payload
     * below. */
    /* A dynamic accessor can inherit an f64 class from its fallback even
     * though the runtime ABI still returns a tagged value.  The producer's
     * canonical representation takes precedence at this boundary. */
    if (nyr_expr_is_canonical_dynamic_value(b, expr) ||
        nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_TAGGED)
      return nyr_emit_runtime_call(b, "rt_any_to_f64", value, -1, -1, 1,
                                   NYIR_SCALAR_F64);
    if (nyr_value_is_f64(b, value, 0))
      return value;
    if (nyr_value_is_f32(b, value, 0))
      return nyr_emit_f32_to_f64(b, value);
    if (nyr_expr_is_any(b, expr))
      return nyr_emit_runtime_call(b, "rt_any_to_f64", value, -1, -1, 1,
                                   NYIR_SCALAR_F64);
    return nyr_emit_i64_to_f64(b, value);
  }
  /*
   * A declared f32 return owns the
   * machine-f32 scalar ABI.  Unhinted float
   * literals and dynamic locals reach this
   * boundary classified f64, so the
   * boundary narrows them here instead of
   * shipping an f64 producer under an f32
   * ret contract.
   */
  if (b->return_type &&
      (ny_native_type_name_is_f32(b->return_type) ||
       nyr_rep_for_type(b, b->return_type) == NY_SEM_REP_F32)) {
    if (nyr_value_is_f32(b, value, 0))
      return value;
    if (nyr_value_is_f64(b, value, 0))
      return nyr_emit_f64_to_f32(b, value);
    if (nyr_expr_is_any(b, expr)) {
      int as_f64 = nyr_emit_runtime_call(b, "rt_any_to_f64", value, -1, -1, 1,
                                         NYIR_SCALAR_F64);
      return as_f64 < 0 ? -1 : nyr_emit_f64_to_f32(b, as_f64);
    }
    int as_f64 = nyr_emit_i64_to_f64(b, value);
    return as_f64 < 0 ? -1 : nyr_emit_f64_to_f32(b, as_f64);
  }
  if (b->return_any) {
    nyr_scalar_class_t dynamic_return_class = nyr_value_scalar_class(b, value);
    if ((dynamic_return_class != NYIR_SCALAR_F64 &&
         dynamic_return_class != NYIR_SCALAR_F32) &&
        expr->kind == NY_E_IDENT && expr->as.ident.name) {
      const nyr_local_t *local = nyr_find_local_nearest(b, expr->as.ident.name);
      const nyr_inst_t *value_def = nyr_reg_def_inst(b, value);
      int64_t slot = local ? local->slot
                     : value_def && value_def->op == NYIR_LOAD_LOCAL
                         ? value_def->imm
                         : -1;
      bool saw_store = false;
      bool all_f64_stores = slot >= 0;
      for (size_t si = 0; slot >= 0 && si < b->nyir.len; ++si) {
        const nyr_inst_t *store_inst = &b->nyir.data[si];
        if (store_inst->op != NYIR_STORE_LOCAL || store_inst->imm != slot)
          continue;
        saw_store = true;
        if (store_inst->scalar_class != NYIR_SCALAR_F64 &&
            nyr_value_scalar_class(b, store_inst->a) != NYIR_SCALAR_F64) {
          all_f64_stores = false;
          break;
        }
      }
      if (saw_store && all_f64_stores) {
        value = nyr_ir_emit(&b->nyir,
                            (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                         .dst = -1,
                                         .a = -1,
                                         .b = -1,
                                         .imm = slot,
                                         .scalar_class = NYIR_SCALAR_F64});
        if (value < 0)
          return -1;
        dynamic_return_class = NYIR_SCALAR_F64;
      }
    }
    if (nyr_value_is_tagged_dynamic_call(b, value) &&
        dynamic_return_class != NYIR_SCALAR_F64 &&
        dynamic_return_class != NYIR_SCALAR_F32)
      return value;
    /* Lists, tuples, and sets share the
     * typed-buffer machine-word carrier. An
     * `any` return transports that handle
     * unchanged; `rt_tag` is reserved for
     * scalar i64 payloads and corrupts the
     * allocation header pointer. */
    if (nyr_value_scalar_class(b, value) == NYIR_SCALAR_TYPED_BUFFER) {
      const char *return_type = nyr_expr_type_name(b, expr);
      ny_dbg_heuristic_event("native-abi",
                             "function=%s return=%s "
                             "producer=typed-buffer "
                             "decision=preserve-handle "
                             "through=any",
                             b->current_fn_name ? b->current_fn_name
                                                : "<entry>",
                             return_type ? return_type : "collection");
      return value;
    }
    /* String-typed native values may be raw
     * C-string pointers in NYIR. An `any`
     * return promises a canonical dynamic
     * value, so establish managed string
     * provenance here instead of leaking
     * that raw pointer through the return
     * register. Besides fixing callers that
     * pass the result to an untyped runtime
     * builtin, this keeps rt_is_str free to
     * reject arbitrary raw pointers.
     * rt_cstr_to_str is idempotent for
     * already-managed strings.
     */
    if (nyr_expr_is_cstr(b, expr))
      return nyr_emit_runtime_call(b, "rt_cstr_to_str", value, -1, -1, 1, 0);
    if (expr->kind == NY_E_TERNARY &&
        (nyr_expr_is_any(b, expr->as.ternary.true_expr) ||
         nyr_expr_is_canonical_dynamic_value(b, expr->as.ternary.true_expr) ||
         nyr_expr_is_any(b, expr->as.ternary.false_expr) ||
         nyr_expr_is_canonical_dynamic_value(b, expr->as.ternary.false_expr)))
      return value;
    /* Untyped functions expose the dynamic
     * tagged ABI. Literal integers are
     * still emitted as raw NYIR constants,
     * so box only this unambiguous
     * producer; calls and dynamic locals
     * already carry their ABI value. */
    if (expr->kind == NY_E_LITERAL && expr->as.literal.kind == NY_LIT_INT &&
        expr->tok.kind != NY_T_NIL)
      return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
    /* Container reads use the
     * representation of their element, not
     * the representation of the enclosing
     * `any` function.  A raw integer read
     * must be boxed before returning
     * through the dynamic ABI; otherwise
     * the caller interprets payload 9 as
     * tagged integer 4. */
    if ((expr->kind == NY_E_INDEX ||
         (expr->kind == NY_E_MEMCALL && expr->as.memcall.name &&
          strcmp(expr->as.memcall.name, "get") == 0)) &&
        expr->semantic.resolved && expr->semantic.rep == NY_SEM_REP_RAW_INT &&
        !nyr_expr_is_canonical_dynamic_value(b, expr) &&
        !nyr_expr_is_f64(b, expr))
      return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
    /* A proven scalar integer expression
     * leaves the frame as a raw payload
     * too: typed locals, integer
     * arithmetic, and ternaries over ints
     * all lower to raw NYIR words even when
     * the function returns `any`.  Box them
     * at this boundary, or the caller reads
     * payload 7 as tagged integer 3 (the
     * JSON decoder returned halved
     * integers).  A stale TAGGED_DYNAMIC
     * stamp means the payload is already
     * boxed, so those shapes are excluded
     * here; index/get reads have their own
     * branches above because their element
     * proof is the representation, not the
     * static type. */
    {
      /*
       * Contextual inference can stamp an
       * untyped function's arithmetic tail
       * as tagged even though its operator
       * lowered to a raw i64 (for example
       * `fn add(a, b) { a + b }`).  The
       * return ABI is dynamic, so determine
       * whether to box from the produced
       * NYIR value, not the potentially
       * stale expression stamp.
       */
      bool value_is_raw_scalar =
          nyr_value_scalar_class(b, value) == NYIR_SCALAR_I64_RAW;
      bool dynamic_read =
          expr->kind == NY_E_INDEX ||
          (expr->kind == NY_E_MEMCALL && expr->as.memcall.name &&
           strcmp(expr->as.memcall.name, "get") == 0);
      if (value_is_raw_scalar && !dynamic_read && !nyr_expr_is_bool(b, expr) &&
          !nyr_expr_is_bigint(b, expr) && !nyr_expr_is_bigfloat(b, expr) &&
          !nyr_expr_is_f64(b, expr) && !nyr_expr_is_f32(b, expr) &&
          !nyr_expr_is_cstr(b, expr) && !nyr_expr_is_ptr(b, expr) &&
          !nyr_expr_is_list(b, expr) && !nyr_expr_is_set(b, expr) &&
          !nyr_expr_is_dict(b, expr) && !nyr_expr_is_bytes(b, expr))
        return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
    }
    if (expr->kind == NY_E_INDEX && expr->as.index.target &&
        expr->as.index.target->kind == NY_E_IDENT &&
        expr->as.index.target->as.ident.name) {
      const nyr_local_t *target_local =
          nyr_find_local(b, expr->as.index.target->as.ident.name);
      if (target_local && target_local->is_list && !target_local->is_any &&
          !nyr_expr_is_f64(b, expr) && !nyr_expr_is_f32(b, expr) &&
          !nyr_expr_is_cstr(b, expr) && !nyr_expr_is_list(b, expr) &&
          !nyr_expr_is_dict(b, expr) && !nyr_expr_is_bool(b, expr)) {
        /* The unparameterized list formal
         * is polymorphic at runtime.  Read
         * through the representation-aware
         * accessor so both raw integer
         * slots and descriptor/string slots
         * survive the any return ABI. */
        int target = nyr_lower_expr(b, expr->as.index.target);
        int index = nyr_lower_expr(b, expr->as.index.start);
        int fallback = nyr_emit_const(b, 0);
        if (target < 0 || index < 0 || fallback < 0)
          return -1;
        if (nyr_value_scalar_class(b, index) == NYIR_SCALAR_I64_TAGGED) {
          index = nyr_emit_runtime_call(b, "rt_any_to_i64", index, -1, -1, 1,
                                        NYIR_SCALAR_I64_RAW);
          if (index < 0)
            return -1;
        }
        return nyr_emit_runtime_call(b, "rt_value_get_index_raw", target, index,
                                     fallback, 3, 0);
      }
    }
    nyr_scalar_class_t producer_class = nyr_value_scalar_class(b, value);
    if (nyr_expr_is_f64(b, expr) || nyr_expr_is_f32(b, expr) ||
        producer_class == NYIR_SCALAR_F64 ||
        producer_class == NYIR_SCALAR_F32) {
      /*
       * The classifier publishes f64 for a
       * float-typed operand even when the
       * emitted chain stayed in the dynamic
       * domain. Normalize the producer by
       * register class before taking its
       * IEEE bits: a tagged dynamic decodes
       * via rt_any_to_f64, a raw int
       * converts numerically, and only a
       * classified float goes straight to
       * rt_f64_bits.
       */
      int as_f64 = value;
      if (producer_class == NYIR_SCALAR_I64_TAGGED) {
        as_f64 = nyr_emit_runtime_call(b, "rt_any_to_f64", value, -1, -1, 1,
                                       NYIR_SCALAR_F64);
      } else if (producer_class == NYIR_SCALAR_I64_RAW) {
        as_f64 = nyr_emit_i64_to_f64(b, value);
      } else if (producer_class == NYIR_SCALAR_F32) {
        as_f64 = nyr_emit_f32_to_f64(b, value);
      }
      if (as_f64 < 0)
        return -1;
      int bits = nyr_emit_runtime_call(b, "rt_f64_bits", as_f64, -1, -1, 1, 0);
      return bits < 0 ? -1
                      : nyr_emit_runtime_call(b, "rt_flt_box_val", bits, -1, -1,
                                              1, 0);
    }
    /* Runtime calls with an explicitly raw
     * integer result are still dynamic
     * values when returned by an untyped
     * function.  Keep the conversion at
     * this ABI boundary so a stdlib wrapper
     * cannot leak a raw word that the
     * caller interprets as a
     * pointer/immediate. */
    if (expr->kind == NY_E_CALL) {
      const char *runtime_symbol = ny_native_runtime_symbol_for_expr(
          expr->as.call.callee && expr->as.call.callee->kind == NY_E_IDENT
              ? expr->as.call.callee->as.ident.name
              : NULL,
          ny_native_call_leaf(expr), expr);
      /* Explicit dynamic-to-raw conversions
       * produce a native scalar even though
       * their source declarations
       * intentionally use the compatibility
       * `any` surface.  An `any` function
       * must re-enter the tagged ABI before
       * returning; otherwise the caller's
       * normal dynamic decode consumes the
       * raw result a second time (for
       * example `to_int` turns 16 into 0).
       */
      /* Record-driven rule: a trailing CALL
       * whose ABI row reports a raw
       * int/word result has already been
       * decoded and must re-enter the
       * tagged ABI here; a row reporting a
       * tagged result is already tagged and
       * keeps the value as-is.  Only an
       * unrecorded symbol falls back to the
       * legacy name list below. */
      const ny_native_runtime_abi_decl_t *row =
          runtime_symbol ? ny_native_runtime_abi_decl(runtime_symbol) : NULL;
      if (row && (ny_native_runtime_abi_result_is_raw_int(row) ||
                  ny_native_runtime_abi_result_is_raw_word(row)))
        return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
      if (runtime_symbol && !row &&
          (strcmp(runtime_symbol, "rt_untag") == 0 ||
           strcmp(runtime_symbol, "rt_any_to_i64") == 0))
        return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
      if (runtime_symbol && !row &&
          strcmp(runtime_symbol, "rt_runtime_tag_raw_value") == 0)
        return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
    }
    if (nyr_expr_is_bool(b, expr))
      return nyr_box_bool(b, value);
    /* Raw scalar arithmetic (int-typed
     * operands) lowers to native i64 ops;
     * the untyped ABI contract is a tagged
     * value, so box exactly once here.
     * Dynamic arithmetic (any operands)
     * already returns tagged from the
     * rt_any_* helper and is excluded, as
     * are floats, bools, and bitwise
     * results (raw two's-complement
     * domain).  A dynamic + cstr
     * concatenation resolves semantically
     * to `str`, so it is not `any` here,
     * but its lowering also routes through
     * rt_any_add and returns a canonical
     * dynamic handle; tagging that word a
     * second time corrupts the string into
     * a bogus tagged integer ("map
     * string"). */
    if (expr->kind == NY_E_BINARY && expr->as.binary.op &&
        !nyr_expr_is_f64(b, expr) && !nyr_expr_is_f32(b, expr) &&
        !nyr_expr_is_any(b, expr) && !nyr_expr_is_cstr(b, expr) &&
        !nyr_expr_is_ptr(b, expr) &&
        !nyr_is_bitwise_operator(expr->as.binary.op) &&
        !nyr_expr_is_bool(b, expr) &&
        /* A dynamic operand makes the
         * arithmetic helper produce the
         * canonical tagged result even when
         * HM classifies the whole binary
         * expression as an integer. Inspect
         * the operands before applying a
         * raw-result box; otherwise `fn(v)
         * { v + 1 }` becomes tagged(tagged
         * (2)) at the lambda return
         * boundary. */
        !nyr_expr_is_any(b, expr->as.binary.left) &&
        !nyr_expr_is_any(b, expr->as.binary.right))
      return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
    if (expr->kind == NY_E_IDENT && expr->as.ident.name) {
      const nyr_local_t *local = nyr_find_local(b, expr->as.ident.name);
      if (local && !local->is_any && !local->is_cstr && !local->is_bytes &&
          !local->is_dict && !local->is_list && !nyr_expr_is_set(b, expr) &&
          !local->is_bigint && !local->is_f64 && !local->is_f32 &&
          !local->is_bool && local->semantic_rep != NY_SEM_REP_POINTER &&
          !ny_native_type_name_is_ptr(local->type_name) &&
          !(local->type_name &&
            nyr_rep_for_type(b, local->type_name) == NY_SEM_REP_OBJECT) &&
          !nyr_value_is_heap_carrier(b, value))
        return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
      if (local && local->is_bool)
        return nyr_box_bool(b, value);
    }
    if (nyr_expr_is_bool(b, expr))
      return nyr_box_bool(b, value);
    /* Dynamic functions return canonical
     * tagged values.  Native member
     * accessors such as `x.len` produce a
     * raw i64 even when `x` is a
     * polymorphic sequence, so box that
     * scalar exactly once at the return
     * boundary. */
    if ((expr->kind == NY_E_MEMCALL || expr->kind == NY_E_MEMBER) &&
        !nyr_expr_is_any(b, expr) && !nyr_expr_is_cstr(b, expr) &&
        !nyr_expr_is_f64(b, expr) && !nyr_expr_is_f32(b, expr) &&
        !nyr_expr_is_list(b, expr) && !nyr_expr_is_set(b, expr) &&
        !nyr_expr_is_dict(b, expr) && !nyr_expr_is_bigint(b, expr) &&
        !nyr_expr_is_bigfloat(b, expr) && !nyr_value_is_heap_carrier(b, value))
      return nyr_emit_runtime_call(b, "rt_tag", value, -1, -1, 1, 0);
    return value;
  }
  if (b->return_type && !ny_native_type_name_is_int(b->return_type))
    return value;
  /* An unparameterized `list` formal is
   * carried through the expanded
   * dynamic-sequence ABI.  Its indexed read
   * is canonical tagged-any even when the
   * enclosing function promises `int`;
   * decode that value at the function
   * boundary before the caller applies the
   * raw integer ABI.  Typed list<int>
   * locals are deliberately excluded
   * because their elem-8 accessor already
   * returns a raw payload. */
  if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
      expr->kind == NY_E_INDEX && expr->as.index.target &&
      expr->as.index.target->kind == NY_E_IDENT &&
      expr->as.index.target->as.ident.name) {
    const nyr_local_t *target_local =
        nyr_find_local(b, expr->as.index.target->as.ident.name);
    bool dynamic_sequence =
        target_local && target_local->is_any &&
        ((target_local->type_name &&
          ny_native_type_name_is_list(target_local->type_name)) ||
         target_local->is_dyn_list);
    if (dynamic_sequence)
      return nyr_emit_runtime_call(b, "rt_any_to_i64", value, -1, -1, 1, 0);
  }
  /* A comptime expression is lowered into
   * native control flow/SSA values; its
   * result already follows the declared
   * scalar ABI.  In particular, `comptime
   * match` lowers table arms to raw i64, so
   * decoding the joined value as a tagged
   * dynamic integer halves odd results. */
  if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
      expr->kind == NY_E_COMPTIME)
    return value;
  /* An explicitly integer-returning
   * function owns a raw i64 return ABI.  Do
   * not let a compatibility `any`
   * annotation on a nested native intrinsic
   * turn a fully scalar arithmetic/bitwise
   * tree into a tagged decode. */
  if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
      nyr_expr_is_raw_scalar(b, expr, 0))
    return value;
  /* Arithmetic over dynamic values already
   * returns a raw native scalar from
   * rt_any_*; only an unmodified any local
   * still carries the tagged VM integer
   * encoding at this boundary. */
  bool dynamic = false;
  /* A `case`/match expression may
   * conservatively infer `any`, causing its
   * scalar arms to be boxed at the join. An
   * explicitly integer-returning function
   * owns a raw i64 ABI, so decode that
   * joined value exactly once. Without
   * this, `case c { 48..57 -> c - 48 }`
   * returns 1,3,... for 0,1,... and
   * corrupts consumers such as hexadecimal
   * decoding. */
  if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
      expr->kind == NY_E_MATCH && nyr_expr_is_any(b, expr))
    dynamic = true;
  /* Dictionary accessors expose tagged
   * values, unlike typed-buffer reads.
   * Decode that explicit ABI when returning
   * a declared integer.  The subscript
   * spelling mirrors .get:
   * expr_is_raw_dynamic_read already
   * distinguishes dictionary reads
   * (dynamic, decode) from typed-buffer
   * reads (raw slot payload, keep). */
  if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
      ((expr->kind == NY_E_MEMCALL && expr->as.memcall.name &&
        strcmp(expr->as.memcall.name, "get") == 0) ||
       expr->kind == NY_E_INDEX) &&
      !nyr_expr_is_raw_dynamic_read(b, expr))
    dynamic = true;
  /* Dynamic arithmetic produces a canonical
   * Ny value even when the enclosing
   * function has an explicit integer return
   * type.  Decode that value at the typed
   * return boundary; otherwise a dynamic
   * dictionary/list read is decoded to raw
   * operands, re-tagged by rt_any_add, and
   * leaks (for example 85 for the source
   * integer 42) through an `int` return.
   * The same mismatch exists for an UNTYPED
   * function whose inferred return fact
   * resolved to a raw scalar (`fn
   * fast_add(x, y) { x + y }`): the body
   * lowers the untyped parameters through
   * the dynamic triple ABI, so the tail is
   * the tagged rt_any_add result while the
   * signature promises raw — decode exactly
   * once or every caller comparing the
   * result against a literal sees the
   * encoded word (31 for 15). */
  if ((!b->return_type || ny_native_type_name_is_int(b->return_type)) &&
      !b->return_any && expr->kind == NY_E_BINARY &&
      (nyr_expr_is_any(b, expr) ||
       nyr_expr_is_canonical_dynamic_value(b, expr) ||
       nyr_expr_is_any(b, expr->as.binary.left) ||
       nyr_expr_is_any(b, expr->as.binary.right)) &&
      /* Arithmetic lowering can decode a
       * dynamic operand and finish with a
       * raw scalar even when HM keeps the
       * expression's broad `any` fact.
       * Trust the producer fact captured
       * for this exact tail expression so
       * an odd raw result is not untagged a
       * second time here. */
      !(b->last_arith_raw && b->last_arith_expr == expr))
    dynamic = true;
  if (expr->kind == NY_E_IDENT && expr->as.ident.name) {
    const nyr_local_t *local = nyr_find_local(b, expr->as.ident.name);
    /* A concrete local storage contract
     * outranks a stale expression-level
     * TAGGED_DYNAMIC fact.  Typed-buffer
     * reads (notably i64buf_load) can
     * acquire that stale fact from their
     * generic source annotation while their
     * lowered producer and local slot are
     * raw.  Decoding such a tail again
     * turns odd integers into half values
     * (rotate_left returned 1 instead of
     * 3), and the same mistake corrupts
     * typed crypto words. */
    bool local_raw_scalar = local && !local->is_any && !local->is_f64 &&
                            !local->is_f32 && !local->is_bool &&
                            (local->semantic_rep == NY_SEM_REP_RAW_INT ||
                             ny_native_type_name_is_int(local->type_name));
    if (local_raw_scalar) {
      dynamic = false;
    } else {
      dynamic = dynamic || (local && local->is_any);
      /* A local bound from a case
       * expression carries the tagged
       * result the match join produced
       * (inference falls back to any for
       * `case`, W2101); its declared-int
       * return context must decode exactly
       * once. */
      dynamic = dynamic ||
                (local && local->semantic_rep == NY_SEM_REP_TAGGED_DYNAMIC);
      /* The tail identifier's own semantic
       * is the authority on dynamic
       * provenance only when the local
       * table has no concrete carrier. */
      dynamic = dynamic || (expr->semantic.resolved &&
                            expr->semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC);
    }
  }
  /* Native container reads already return
   * their scalar slot payload in the raw
   * NYIR ABI.  Do not propagate their
   * source-level `any` annotation to a
   * function return: doing so unboxes raw
   * odd values a second time (notably
   * 32-bit words returned from a typed
   * buffer). */
  if (!dynamic)
    return value;
  return nyr_emit_runtime_call(b, "rt_any_to_i64", value, -1, -1, 1, 0);
}

static nyr_label_t *nyr_named_label(nyr_builder_t *b, const char *name) {
  if (!b || !name)
    return NULL;
  for (size_t i = 0; i < b->label_count; ++i)
    if (b->labels[i].name && strcmp(b->labels[i].name, name) == 0)
      return &b->labels[i];
  if (b->label_count == b->label_cap) {
    size_t cap = b->label_cap ? b->label_cap * 2 : 8;
    nyr_label_t *grown = realloc(b->labels, cap * sizeof(*grown));
    if (!grown)
      return NULL;
    b->labels = grown;
    b->label_cap = cap;
  }
  nyr_label_t *entry = &b->labels[b->label_count++];
  *entry = (nyr_label_t){.name = name, .label = b->next_label++};
  return entry;
}

static bool nyr_direct_thread_call(nyr_builder_t *b, const expr_t *e) {
  if (!b || !e || e->kind != NY_E_CALL || !e->as.call.callee ||
      e->as.call.callee->kind != NY_E_IDENT)
    return false;
  const stmt_t *fn =
      nyr_find_user_function(b, e->as.call.callee->as.ident.name);
  return fn && nyr_fn_has_thread_attr(fn);
}

static bool nyr_is_main_guard(const stmt_t *s) {
  if (!s || s->kind != NY_S_IF || !s->as.iff.test ||
      s->as.iff.test->kind != NY_E_COMPTIME)
    return false;
  const stmt_t *body = s->as.iff.test->as.comptime_expr.body;
  if (body && body->kind == NY_S_BLOCK && body->as.block.body.len == 1)
    body = body->as.block.body.data[0];
  const expr_t *value =
      body && body->kind == NY_S_RETURN ? body->as.ret.value : NULL;
  return value && value->kind == NY_E_CALL && value->as.call.args.len == 0 &&
         value->as.call.callee && value->as.call.callee->kind == NY_E_IDENT &&
         value->as.call.callee->as.ident.name &&
         strcmp(value->as.call.callee->as.ident.name, "__main") == 0;
}

/*
 * A side-effect-free, constant-cost initializer: a literal, a list, tuple or
 * dict literal of such values, or `dict(n)` / `list(n)` with literal sizes.
 */
static bool nyr_stdlib_init_is_cheap(nyr_builder_t *b, const expr_t *e,
                                     unsigned depth) {
  if (!e || depth > 4)
    return false;
  switch (e->kind) {
  case NY_E_LITERAL:
    return true;
  case NY_E_UNARY:
    /* `mut f64 lo = -89.9` is a unary minus on a literal. Skipping it left
     * every negative float stdlib global at 0.0 (the play look multiplier's
     * `-1.0` "unset" base latched 0 and froze mouse look). */
    return e->as.unary.op && e->as.unary.right &&
           e->as.unary.right->kind == NY_E_LITERAL &&
           (strcmp(e->as.unary.op, "-") == 0 ||
            strcmp(e->as.unary.op, "+") == 0);
  case NY_E_LIST:
  case NY_E_TUPLE:
    if (e->as.list_like.len > 64)
      return false;
    for (size_t i = 0; i < e->as.list_like.len; ++i)
      if (!nyr_stdlib_init_is_cheap(b, e->as.list_like.data[i], depth + 1))
        return false;
    return true;
  case NY_E_DICT:
    if (e->as.dict.pairs.len > 64)
      return false;
    for (size_t i = 0; i < e->as.dict.pairs.len; ++i)
      if (!nyr_stdlib_init_is_cheap(b, e->as.dict.pairs.data[i].key,
                                    depth + 1) ||
          !nyr_stdlib_init_is_cheap(b, e->as.dict.pairs.data[i].value,
                                    depth + 1))
        return false;
    return true;
  case NY_E_CALL: {
    const expr_t *callee = e->as.call.callee;
    if (!callee || callee->kind != NY_E_IDENT || !callee->as.ident.name)
      return false;
    const char *name = callee->as.ident.name;
    if (strcmp(name, "dict") != 0 && strcmp(name, "list") != 0)
      return false;
    /* A program may define its own `dict`/`list`; then the call is not the
     * builtin constructor and must not run at startup. */
    if (nyr_user_defined_fn(b, name))
      return false;
    for (size_t i = 0; i < e->as.call.args.len; ++i)
      if (!nyr_stdlib_init_is_cheap(b, e->as.call.args.data[i].val, depth + 1))
        return false;
    return true;
  }
  default:
    return false;
  }
}

/*
 * Stdlib module bodies are not run as program code, but their mutable
 * globals still need their declared initial value: without it a stdlib
 * `mut cache = dict(16)` or `mut name = ""` read as integer zero until some
 * function assigned it, and a function that only mutated it in place lost
 * every write. Initialize the globals whose initializer is cheap and pure.
 */
static _Thread_local const char **g_rt_main_live_keys = NULL;
static _Thread_local size_t g_rt_main_live_cap = 0;

static bool nyr_rt_main_sym_is_live(const char *s) {
  if (!g_rt_main_live_keys || !g_rt_main_live_cap || !s || !*s)
    return true;
  uint64_t h = UINT64_C(14695981039346656037);
  for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
    h ^= (uint64_t)*p;
    h *= UINT64_C(1099511628211);
  }
  size_t mask = g_rt_main_live_cap - 1;
  size_t idx = (size_t)h & mask;
  for (;;) {
    const char *k = g_rt_main_live_keys[idx];
    if (!k)
      return false;
    if (strcmp(k, s) == 0)
      return true;
    idx = (idx + 1) & mask;
  }
}

/* Only certify the initializer here. Lower the original identifier in
 * module scope so untyped, nonliteral globals retain their tagged ABI. */
static bool nyr_stdlib_scalar_def(nyr_builder_t *b, const stmt_t *module,
                                   const expr_t *ref) {
  if (!ref || ref->kind != NY_E_IDENT || !ref->as.ident.name)
    return false;
  const char *name = ref->as.ident.name;
  const expr_t *value = nyr_find_module_member_in(b, module, name, 0);
  if (!value)
    value = nyr_find_imported_module_member(b, module, name, 0);
  if (!value || value->kind != NY_E_LITERAL || !value->tok.filename)
    return false;
  /* Module variables can be qualified and imports can rename them. Check
   * the declaration by expression identity, never by its leaf spelling. */
  ny_native_tlv_ensure_build(b, b->prog);
  const nyr_builder_impl_t *owner = b->cache_owner ? b->cache_owner : b;
  if (!owner->tlv_complete || !owner->tlv_val_head)
    return false;
  size_t slot = ((uintptr_t)value >> 4) & (NY_TLV_BUCKETS - 1);
  for (int32_t i = owner->tlv_val_head[slot]; i >= 0;
       i = owner->tlv_ents[i].val_next) {
    const ny_tlv_ent_t *entry = &owner->tlv_ents[i];
    if (entry->val == value)
      return !entry->is_mut && !entry->main_body;
  }
  return false;
}

/*
 * A module-level platform guard (`#linux { mut list cache = [] }`) selects
 * declarations; it does not open a scope. Yields the body of the branch taken
 * on this target. Entry guards are excluded: their body is ordinary code with
 * its own locals.
 */
static bool nyr_platform_guard_body(nyr_builder_t *b, const stmt_t *s,
                                    const ny_stmt_list **body) {
  bool selected = false;
  if (!s || s->kind != NY_S_IF || !s->as.iff.test || s->as.iff.init ||
      s->as.iff.test->kind != NY_E_COMPTIME || nyr_is_main_guard(s) ||
      !nyr_target_eval_bool(b->options, s->as.iff.test, &selected))
    return false;
  const stmt_t *branch = selected ? s->as.iff.conseq : s->as.iff.alt;
  if (branch && branch->kind != NY_S_BLOCK)
    return false;
  *body = branch ? &branch->as.block.body : NULL;
  return true;
}

static bool nyr_lower_stdlib_module_globals(nyr_builder_t *b, const stmt_t *s,
                                            unsigned depth) {
  if (!s || s->kind != NY_S_MODULE || depth > 16)
    return true;
  for (size_t i = 0; i < s->as.module.body.len; ++i) {
    const stmt_t *item = s->as.module.body.data[i];
    if (!item)
      continue;
    if (item->kind == NY_S_MODULE) {
      if (!nyr_lower_stdlib_module_globals(b, item, depth + 1))
        return false;
      continue;
    }
    const ny_stmt_list *guarded = NULL;
    if (nyr_platform_guard_body(b, item, &guarded)) {
      if (guarded) {
        stmt_t view = *s;
        view.as.module.body = *guarded;
        if (!nyr_lower_stdlib_module_globals(b, &view, depth + 1))
          return false;
      }
      continue;
    }
    if (item->kind != NY_S_VAR || !item->as.var.is_mut ||
        item->as.var.exprs.len == 0)
      continue;
    /* Fast pre-filter: when rt_main has a complete live symbol set built from
     * reachable_funcs and non-stdlib top-level code, skip lowering pure stdlib
     * mutable-global initializers that nothing ever references. */
    if (g_rt_main_live_keys && g_rt_main_live_cap) {
      bool any_live = false;
      const char *module_name = s->as.module.name;
      size_t mlen = module_name ? strlen(module_name) : 0;
      for (size_t k = 0; k < item->as.var.names.len && !any_live; ++k) {
        const char *name = item->as.var.names.data[k];
        if (!name || !*name)
          continue;
        if (nyr_rt_main_sym_is_live(name)) {
          any_live = true;
          break;
        }
        /*
         * Module variable names are often stored fully qualified while
         * top-level member references (`ik.labels`) contribute only their
         * leaf (`labels`) to the pre-scan live set. Check the leaf too, or
         * a script with no reachable user function skips the initializer and
         * reads a zeroed global cell.
         */
        const char *leaf = strrchr(name, '.');
        if (leaf && leaf[1] && nyr_rt_main_sym_is_live(leaf + 1)) {
          any_live = true;
          break;
        }
        if (mlen && !(strncmp(name, module_name, mlen) == 0 && name[mlen] == '.')) {
          char qualified[512];
          int qn = snprintf(qualified, sizeof(qualified), "%s.%s", module_name, name);
          if (qn > 0 && (size_t)qn < sizeof(qualified) &&
              nyr_rt_main_sym_is_live(qualified)) {
            any_live = true;
            break;
          }
        }
      }
      if (!any_live)
        continue;
    }
    bool cheap = true;
    for (size_t k = 0; k < item->as.var.exprs.len && cheap; ++k) {
      const expr_t *init = item->as.var.exprs.data[k];
      cheap = nyr_stdlib_init_is_cheap(b, init, 0) ||
              nyr_stdlib_scalar_def(b, s, init);
    }
    if (!cheap)
      continue;
    /* Give each global a registered cell so this store and every function's
     * load agree on one symbol (unregistered stdlib globals otherwise got a
     * private zero cell from the unresolved-data fallback). */
    for (size_t k = 0; k < item->as.var.names.len; ++k) {
      const char *name = item->as.var.names.data[k];
      if (!name || !*name)
        continue;
      const char *module_name = s->as.module.name;
      size_t mlen = module_name ? strlen(module_name) : 0;
      if (!mlen ||
          (strncmp(name, module_name, mlen) == 0 && name[mlen] == '.')) {
        nyr_globaltab_add(name);
      } else {
        char qualified[512];
        int qn =
            snprintf(qualified, sizeof(qualified), "%s.%s", module_name, name);
        if (qn > 0 && (size_t)qn < sizeof(qualified))
          nyr_globaltab_add(qualified);
      }
    }
    const char *saved_name = b->current_fn_name;
    const char *saved_module = b->module_name;
    bool saved_stdlib_init = b->initializing_stdlib_globals;
    int saved_last_value = b->last_value;
    bool saved_last_raw = b->last_value_raw_scalar;
    bool saved_last_f64 = b->last_value_f64;
    char init_name[512];
    snprintf(init_name, sizeof(init_name), "%s.__init__",
             s->as.module.name ? s->as.module.name : "module");
    b->current_fn_name = init_name;
    b->module_name = s->as.module.name;
    b->initializing_stdlib_globals = true;
    size_t span_begin = b->nyir.len;
    bool ok = nyr_lower_stmt(b, item);
    size_t span_end = b->nyir.len;
    b->current_fn_name = saved_name;
    b->module_name = saved_module;
    b->initializing_stdlib_globals = saved_stdlib_init;
    b->last_value = saved_last_value;
    b->last_value_raw_scalar = saved_last_raw;
    b->last_value_f64 = saved_last_f64;
    if (!ok)
      return false;
    if (span_end > span_begin) {
      bool straight_line = true;
      for (size_t pc = span_begin; pc < span_end; ++pc) {
        nyr_op_t op = b->nyir.data[pc].op;
        if (op == NYIR_LABEL || op == NYIR_BR || op == NYIR_BR_IF ||
            op == NYIR_RET || op == NYIR_PHI || op == NYIR_STORE_LOCAL) {
          straight_line = false;
          break;
        }
      }
      if (straight_line) {
        if (b->stdlib_init_spans_len == b->stdlib_init_spans_cap) {
          size_t next_cap =
              b->stdlib_init_spans_cap ? b->stdlib_init_spans_cap * 2 : 64;
          nyr_stdlib_init_span_t *grown = realloc(
              b->stdlib_init_spans, next_cap * sizeof(*b->stdlib_init_spans));
          if (grown) {
            b->stdlib_init_spans = grown;
            b->stdlib_init_spans_cap = next_cap;
          }
        }
        if (b->stdlib_init_spans_len < b->stdlib_init_spans_cap)
          b->stdlib_init_spans[b->stdlib_init_spans_len++] =
              (nyr_stdlib_init_span_t){span_begin, span_end};
      }
    }
  }
  return true;
}

/* Initialize the globals a user module declares, in source order. */
static bool nyr_lower_user_module_globals(nyr_builder_t *b,
                                          const ny_stmt_list *body,
                                          unsigned depth) {
  if (!body || depth > 16)
    return true;
  for (size_t i = 0; i < body->len; ++i) {
    const stmt_t *item = body->data[i];
    if (!item)
      continue;
    const ny_stmt_list *guarded = NULL;
    if (nyr_platform_guard_body(b, item, &guarded)) {
      if (!nyr_lower_user_module_globals(b, guarded, depth + 1))
        return false;
      continue;
    }
    bool wanted = item->kind == NY_S_MODULE;
    if (item->kind == NY_S_VAR)
      wanted = item->as.var.is_mut ||
               (item->as.var.names.len > 0 && item->as.var.exprs.len > 0 &&
                item->as.var.exprs.data[0] &&
                (item->as.var.exprs.data[0]->kind == NY_E_LIST ||
                 item->as.var.exprs.data[0]->kind == NY_E_DICT));
    if (wanted && !nyr_lower_stmt(b, item))
      return false;
  }
  return true;
}

static bool nyr_lower_stmt_impl(nyr_builder_t *b, const stmt_t *s) {
  if (s && s->kind == NY_S_MODULE && b->profile_name &&
      strcmp(b->profile_name, "rt_main") == 0) {
    /* A registered core file retains its stdlib identity when selected as
     * the input. Its own entry guard still belongs to this program. */
    const bool entry_module =
        s->tok.filename && b->source_file &&
        nyr_same_entry_source_file(s->tok.filename, b->source_file);
    if (ny_native_stmt_is_stdlib(s) && !entry_module)
      return ny_env_enabled("NYTRIX_NO_STDLIB_GLOBAL_INIT")
                 ? true
                 : nyr_lower_stdlib_module_globals(b, s, 0);
    char init_name[512];
    int n = snprintf(init_name, sizeof(init_name), "%s.__init__",
                     s->as.module.name ? s->as.module.name : "module");
    if (n < 0 || (size_t)n >= sizeof(init_name))
      return nyr_fail(b, "native NYIR: module "
                         "initializer name too long");
    const char *saved_name = b->current_fn_name;
    /* Global initialization is not an entry
     * expression. Its storage carrier must
     * not become the process result (for
     * example, a list address). */
    int saved_last_value = b->last_value;
    bool saved_last_raw = b->last_value_raw_scalar;
    bool saved_last_f64 = b->last_value_f64;
    b->current_fn_name = init_name;
    const char *saved_module_name = b->module_name;
    if (s->as.module.name && *s->as.module.name)
      b->module_name = s->as.module.name;
    bool init_ok = nyr_lower_user_module_globals(b, &s->as.module.body, 0);
    b->module_name = saved_module_name;
    b->current_fn_name = saved_name;
    if (!init_ok)
      return false;
    b->last_value = saved_last_value;
    b->last_value_raw_scalar = saved_last_raw;
    b->last_value_f64 = saved_last_f64;
    /* Only the root source's entry guard
     * executes; imported self-tests do not
     * participate in the program entry
     * path. */
    if (entry_module) {
      const char *saved_module = b->module_name;
      b->module_name = s->as.module.name;
      b->current_fn_name = init_name;
      for (size_t i = 0; i < s->as.module.body.len; ++i) {
        const stmt_t *item = s->as.module.body.data[i];
        if (nyr_is_main_guard(item) && !nyr_lower_stmt(b, item)) {
          b->module_name = saved_module;
          b->current_fn_name = saved_name;
          return false;
        }
        if (b->emitted_return)
          break;
      }
      b->module_name = saved_module;
      b->current_fn_name = saved_name;
    }
    return true;
  }
  if (nyr_ignored_stmt(s) ||
      (s && (s->kind == NY_S_FUNC || s->kind == NY_S_LEMMA)))
    return true;
  switch (s->kind) {
  case NY_S_BLOCK: {
    /* The function body is the root scope.
     * Top-level rt_main declarations
     * intentionally use global storage,
     * while declarations in nested blocks
     * must receive lexical locals even when
     * their spelling matches a global
     * binding. */
    bool nested_scope = s != b->tail_body && !s->as.block.transparent;
    if (nested_scope)
      b->scope_depth++;
    if (nested_scope && b->options && b->options->debug_locals > 0 &&
        s->as.block.body.len > 0) {
      int start_line = s->tok.line;
      int end_line = start_line;
      for (size_t bi = 0; bi < s->as.block.body.len; ++bi) {
        const stmt_t *bs = s->as.block.body.data[bi];
        if (!bs || bs->tok.line <= 0)
          continue;
        if (start_line <= 0)
          start_line = bs->tok.line;
        if (bs->tok.line > end_line)
          end_line = bs->tok.line;
      }
      (void)nyr_ir_func_debug_scope(&b->nyir, (int)b->scope_depth, start_line,
                                    end_line);
    }
    size_t mark = s->as.block.transparent ? b->local_count : nyr_scope_mark(b);
    size_t defer_mark = b->defer_count;
    for (size_t i = 0; i < s->as.block.body.len; ++i) {
      const stmt_t *item = s->as.block.body.data[i];
      if (i + 2 < s->as.block.body.len &&
          nyr_match_bounded_scalar_append(
              b, item, s->as.block.body.data[i + 1],
              s->as.block.body.data[i + 2], &(const char *){0},
              &(const char *){0}, &(const expr_t *){0}, &(const expr_t *){0})) {
        if (!nyr_lower_bounded_scalar_append(b, item,
                                             s->as.block.body.data[i + 1],
                                             s->as.block.body.data[i + 2])) {
          if (nested_scope)
            b->scope_depth--;
          if (!s->as.block.transparent)
            nyr_scope_restore(b, mark);
          return false;
        }
        i += 2;
        continue;
      }
      if (b->emitted_return && (!item || item->kind != NY_S_LABEL))
        continue;
      if (i + 1 == s->as.block.body.len && s == b->tail_body && item &&
          item->kind == NY_S_EXPR) {
        if (b->return_type && ny_native_type_name_is_int(b->return_type) &&
            nyr_expr_is_bigint(b, item->as.expr.expr))
          return nyr_fail(b, "implicit return value: "
                             "expected int, got bigint");
        int tail = nyr_lower_tail_return(b, item->as.expr.expr);
        if (tail < 0) {
          if (nested_scope)
            b->scope_depth--;
          if (!s->as.block.transparent)
            nyr_scope_restore(b, mark);
          return false;
        }
        if (tail > 0)
          break;
      }
      if (!nyr_lower_stmt(b, item)) {
        if (nested_scope)
          b->scope_depth--;
        if (!s->as.block.transparent)
          nyr_scope_restore(b, mark);
        return false;
      }
      /* Keep scanning so a later named
       * label can reopen a reachable block.
       */
    }
    if (!s->as.block.transparent && !b->capture_defers) {
      /*
       * Defer bodies lower as ordinary
       * statements and would clobber
       * last_value; the block's trailing
       * expression must win for implicit
       * returns.
       */
      int saved_last = b->last_value;
      bool saved_last_raw = b->last_value_raw_scalar;
      bool saved_last_f64 = b->last_value_f64;
      /* An exit inside the block already ran its defers on that path. */
      if (b->emitted_return && b->defer_count > defer_mark)
        b->defer_count = defer_mark;
      if ((!b->capture_defers || b->defer_capture_mark != defer_mark) &&
          !nyr_emit_defers(b, defer_mark)) {
        b->last_value = saved_last;
        b->last_value_raw_scalar = saved_last_raw;
        b->last_value_f64 = saved_last_f64;
        if (nested_scope)
          b->scope_depth--;
        return false;
      }
      b->last_value = saved_last;
      b->last_value_raw_scalar = saved_last_raw;
      b->last_value_f64 = saved_last_f64;
      nyr_scope_restore(b, mark);
    }
    if (nested_scope)
      b->scope_depth--;
    return true;
  }
  case NY_S_VAR:
    return nyr_lower_var(b, s);
  case NY_S_EXPR: {
    bool prev_thread_detach = b->thread_detach_stmt_call;
    if (nyr_direct_thread_call(b, s->as.expr.expr))
      b->thread_detach_stmt_call = true;
    int v = nyr_lower_expr(b, s->as.expr.expr);
    b->thread_detach_stmt_call = prev_thread_detach;
    if (v < 0)
      return false;
    b->last_value = v;
    /* Scope restoration removes the tail
     * local before build_function
     * normalizes an implicit return.
     * Capture its physical representation
     * while the binding is still visible.
     */
    nyr_scalar_class_t tail_class = nyr_value_scalar_class(b, v);
    b->last_value_raw_scalar = nyr_expr_is_raw_scalar(b, s->as.expr.expr, 0) ||
                               tail_class == NYIR_SCALAR_I64_RAW;
    b->last_value_f64 = nyr_expr_is_f64(b, s->as.expr.expr);
    return true;
  }
  case NY_S_IF:
    if (b->profile_name && strcmp(b->profile_name, "rt_main") == 0 &&
        b->scope_depth == 0) {
      const ny_stmt_list *guarded = NULL;
      if (nyr_platform_guard_body(b, s, &guarded)) {
        for (size_t i = 0; guarded && i < guarded->len; ++i)
          if (guarded->data[i] && !nyr_lower_stmt(b, guarded->data[i]))
            return false;
        return true;
      }
    }
    if (s->as.iff.test && s->as.iff.test->kind == NY_E_COMPTIME) {
      bool selected = false;
      /* Platform guards must fold even when
       * the module builder carries no
       * options: target_eval_bool falls
       * back to the host OS/arch, which is
       * what the stdlib's #linux/#macos
       * guards rely on.  Without this,
       * probe_linux_library_once returned
       * [0, 0] and alsa.is_available() read
       * false on a Linux host (sound.ny:
       * "audio backend unavailable"). */
      bool eval_ok =
          nyr_target_eval_bool(b->options, s->as.iff.test, &selected);
      if (eval_ok) {
        if (s->as.iff.init && !nyr_lower_stmt(b, s->as.iff.init))
          return false;
        return nyr_lower_stmt(b, selected ? s->as.iff.conseq : s->as.iff.alt);
      }
    }
    return nyr_lower_if(b, s);
  case NY_S_GUARD:
    return nyr_lower_guard(b, s);
  case NY_S_WHILE:
    return nyr_lower_while(b, s);
  case NY_S_FOR:
    return nyr_lower_for(b, s);
  case NY_S_TRY:
    /*
     * Keep native try/catch ABI-compatible
     * with the LLVM path.  The runtime owns
     * the panic stack, while setjmp itself
     * must execute in this native frame so
     * rt_panic can longjmp back here
     * safely.  All values that must survive
     * the call live in NYIR locals/stack
     * slots, matching the normal native
     * calling convention.
     */
    {
      int jmpbuf = nyr_ir_emit(
          &b->nyir, (nyr_inst_t){.op = NYIR_ALLOCA,
                                 .dst = -1,
                                 .a = -1,
                                 .b = -1,
                                 .c = -1,
                                 .imm = (int64_t)sizeof(jmp_buf) + 16});
      int set_env = jmpbuf < 0 ? -1
                               : nyr_emit_runtime_call(b, "rt_set_panic_env",
                                                       jmpbuf, -1, -1, 1, 0);
      int sj = set_env < 0
                   ? -1
                   : nyr_emit_runtime_call(b, "_setjmp", jmpbuf, -1, -1, 1, 0);
      int zero = sj < 0 ? -1 : nyr_emit_const(b, 0);
      int resumed =
          sj < 0 || zero < 0
              ? -1
              : nyr_ir_emit(&b->nyir, (nyr_inst_t){.op = NYIR_CMP_I64,
                                                   .dst = -1,
                                                   .a = sj,
                                                   .b = zero,
                                                   .cmp = NYIR_CMP_EQ});
      int try_label = b->next_label++;
      int catch_label = b->next_label++;
      int end_label = b->next_label++;
      int result_slot = nyr_temp_slot(b);
      if (jmpbuf < 0 || set_env < 0 || sj < 0 || zero < 0 || resumed < 0 ||
          result_slot < 0 || !nyr_emit_br_if(b, resumed, try_label) ||
          !nyr_emit_br(b, catch_label) || !nyr_emit_label(b, try_label))
        return false;

      bool entry_return = b->emitted_return;
      size_t try_scope_mark = b->local_count;
      size_t try_defer_mark = b->defer_count;
      bool saved_capture_defers = b->capture_defers;
      size_t saved_capture_mark = b->defer_capture_mark;
      b->capture_defers = true;
      b->defer_capture_mark = try_defer_mark;
      b->emitted_return = false;
      b->last_value = -1;
      if (s->as.tr.body && !nyr_lower_stmt(b, s->as.tr.body))
        return false;
      bool body_return = b->emitted_return;
      int body_value = b->last_value;
      const expr_t *body_expr = nyr_stmt_tail_expr(s->as.tr.body);
      size_t captured_count = b->defer_count - try_defer_mark;
      stmt_t **captured_defers = NULL;
      if (captured_count) {
        captured_defers = malloc(captured_count * sizeof(*captured_defers));
        if (!captured_defers) {
          b->capture_defers = saved_capture_defers;
          b->defer_capture_mark = saved_capture_mark;
          return nyr_fail(b, NY_NATIVE_ALLOC_FAIL);
        }
        memcpy(captured_defers, b->defers + try_defer_mark,
               captured_count * sizeof(*captured_defers));
      }
      b->defer_count = try_defer_mark;
      b->capture_defers = saved_capture_defers;
      b->defer_capture_mark = saved_capture_mark;
      if (!body_return) {
        if (body_value < 0)
          body_value = zero;
        body_value = nyr_try_normalize_value(b, body_expr, body_value);
        if (body_value < 0 ||
            !nyr_store_local_value(b, result_slot, body_value))
          goto try_fail;
        for (size_t i = captured_count; i > 0; --i)
          if (nyr_emit_runtime_call(b, "rt_pop_run_defer", -1, -1, -1, 0, 0) <
              0)
            goto try_fail;
        if (nyr_emit_runtime_call(b, "rt_clear_panic_env", -1, -1, -1, 0, 0) <
                0 ||
            !nyr_emit_br(b, end_label))
          goto try_fail;
      }

      b->emitted_return = false;
      if (!nyr_emit_label(b, catch_label))
        goto try_fail;
      /* rt_panic drains this frame's
       * registrations before longjmp;
       * cleanup bodies must not be lowered
       * a second time in the catch arm. */
      /* Cleanup must run while the panic
       * environment is still active.  A
       * defer may update globals, release
       * an owned value, or itself report a
       * secondary failure; clearing the
       * environment first made the panic
       * path observably skip the original
       * resource cleanup in native code. */
      if (nyr_emit_runtime_call(b, "rt_clear_panic_env", -1, -1, -1, 0, 0) < 0)
        goto try_fail;
      b->last_value = -1;
      int error =
          nyr_emit_runtime_call(b, "rt_get_panic_val", -1, -1, -1, 0, 0);
      if (error < 0)
        return false;
      if (s->as.tr.err && s->as.tr.err[0] && strcmp(s->as.tr.err, "_") != 0) {
        nyr_local_t *error_local = nyr_bind_local(b, s->as.tr.err);
        if (error_local)
          error_local->is_any = true;
        if (!error_local || !nyr_store_local_value(b, error_local->slot, error))
          return false;
      }
      if (s->as.tr.handler && !nyr_lower_stmt(b, s->as.tr.handler))
        return false;
      bool handler_return = b->emitted_return;
      int handler_value = b->last_value;
      const expr_t *handler_expr = nyr_stmt_tail_expr(s->as.tr.handler);
      if (!handler_return) {
        if (handler_value < 0)
          handler_value = zero;
        handler_value = nyr_try_normalize_value(b, handler_expr, handler_value);
        if (handler_value < 0 ||
            !nyr_store_local_value(b, result_slot, handler_value) ||
            !nyr_emit_br(b, end_label))
          return false;
      }
      if (body_return && handler_return)
        b->emitted_return = true;
      else {
        b->emitted_return = entry_return;
        if (!nyr_emit_label(b, end_label))
          return false;
        /* A try statement is an
         * expression-like statement in the
         * AST.  The arms have already
         * written their value to the join
         * slot, so the merge is independent
         * of labels introduced inside
         * either arm. */
        if (!body_return && !handler_return) {
          b->last_value = nyr_load_local_value(b, result_slot);
          if (b->last_value < 0)
            return false;
        } else if (!body_return) {
          b->last_value = nyr_load_local_value(b, result_slot);
          if (b->last_value < 0)
            return false;
        } else if (!handler_return) {
          b->last_value = nyr_load_local_value(b, result_slot);
          if (b->last_value < 0)
            return false;
        }
      }
      nyr_scope_restore(b, try_scope_mark);
      free(captured_defers);
      return true;
    try_fail:
      nyr_scope_restore(b, try_scope_mark);
      free(captured_defers);
      return false;
    }
  case NY_S_MATCH:
    return nyr_lower_match(b, s);
  case NY_S_DEFER:
    return nyr_register_defer(b, s->as.de.body);
  case NY_S_BREAK:
    if (b->loop_depth == 0)
      return nyr_fail(b, "native NYIR lower: "
                         "break outside loop");
    if (!nyr_emit_exit_defers(b,
                              b->loop_frames[b->loop_depth - 1].defer_mark))
      return false;
    b->emitted_return = true;
    return nyr_emit_br(b, b->loop_frames[b->loop_depth - 1].end_label);
  case NY_S_CONTINUE:
    if (b->loop_depth == 0)
      return nyr_fail(b, "native NYIR lower: continue "
                         "outside loop");
    if (!nyr_emit_exit_defers(b,
                              b->loop_frames[b->loop_depth - 1].defer_mark))
      return false;
    b->emitted_return = true;
    return nyr_emit_br(b, b->loop_frames[b->loop_depth - 1].continue_label);
  case NY_S_RETURN: {
    int tail = s->as.ret.value ? nyr_lower_tail_return(b, s->as.ret.value) : 0;
    if (tail < 0)
      return false;
    if (tail > 0)
      return true;
    /*
     * A bare `return` still produces a value for the machine ABI. A function
     * whose inferred or declared result is floating point must return a float
     * zero, not a raw integer zero: mixing the two makes the NYIR verifier
     * (and the native caller) see two different return ABIs in one function,
     * for example a guard clause and an f64 tail expression.
     */
    int v = s->as.ret.value ? nyr_lower_expr(b, s->as.ret.value)
                            : (b->return_class == NYIR_SCALAR_F64
                                   ? nyr_emit_const_f64(b, 0.0)
                               : b->return_class == NYIR_SCALAR_F32
                                   ? nyr_emit_const_f32(b, 0.0f)
                                   : nyr_emit_const(b, 0));
    v = nyr_normalize_return(b, s->as.ret.value, v);
    if (v < 0)
      return false;
    if (!nyr_emit_exit_defers(b, 0))
      return false;
    return nyr_emit_ret(b, v);
  }
  case NY_S_LABEL: {
    nyr_label_t *label = nyr_named_label(b, s->as.label.name);
    if (!label)
      return nyr_fail(b,
                      "native NYIR lower: cannot "
                      "allocate label '%s'",
                      s->as.label.name ? s->as.label.name : "");
    if (label->emitted)
      return nyr_fail(b,
                      "native NYIR lower: duplicate "
                      "label '%s'",
                      s->as.label.name);
    label->emitted = true;
    b->emitted_return = false;
    return nyr_emit_label(b, label->label);
  }
  case NY_S_GOTO: {
    nyr_label_t *label = nyr_named_label(b, s->as.go.name);
    if (!label)
      return nyr_fail(b,
                      "native NYIR lower: cannot "
                      "allocate goto '%s'",
                      s->as.go.name ? s->as.go.name : "");
    if (!nyr_emit_exit_defers(b, 0) || !nyr_emit_br(b, label->label))
      return false;
    b->emitted_return = true;
    b->last_value = -1;
    return true;
  }
  default:
    return nyr_fail(b,
                    "native NYIR lower: statement kind "
                    "%d is not in shared NYIR yet",
                    (int)s->kind);
  }
}

static bool nyr_register_defer(nyr_builder_t *b, const stmt_t *body) {
  if (!b || !body)
    return true;
  ny_native_lambda_entry_t *entry =
      ny_native_lambda_find_defer(ny_native_lambda_cache_for(b), body);
  if (!entry || !entry->expr)
    return nyr_fail(b, "native NYIR: defer closure was "
                       "not collected");
  /* Materialize captures from the active
   * frame. Global cells are deliberately
   * excluded: deferred writes to globals
   * must remain shared with the caller,
   * while lexical locals receive a value
   * snapshot per registration. */
  for (size_t i = 0; i < b->local_count; ++i) {
    nyr_local_t *local = &b->locals[i];
    if (!local->name || !nyr_stmt_uses_ident(body, local->name))
      continue;
    if (!ny_native_lambda_capture_add(entry, local->name))
      return nyr_fail(b, "native NYIR: defer capture "
                         "table is full");
  }
  for (size_t i = 0; i < entry->capture_count; ++i) {
    nyr_local_t *local = nyr_find_local(b, entry->capture_names[i]);
    if (!local)
      continue;
    entry->capture_types[i] = *local;
    /*
     * A deferred body that assigns a captured mutable local must observe and
     * write that local, not a per-registration snapshot: the deferred write
     * has to reach the enclosing frame (defer LIFO tests read the value back
     * after scope exit). Mutable locals captured without an assignment keep
     * the snapshot semantics.
     */
    bool _assigns = nyr_stmt_assigns_ident(body, local->name);
    if (getenv("NY_DEFER_DBG"))
      fprintf(stderr,
              "[defer-dbg] %s mut=%d assigns=%d slot=%d any=%d list=%d\n",
              local->name, local->is_mut_binding, _assigns, local->slot,
              local->is_any, local->is_list);
    /* A local the enclosing function reassigns is shared with the frame too.
     * The semantic pass leaves imported std-module bodies partly
     * unannotated, so relying on semantic_mutable alone snapshotted
     * `mut keep = false` there: the later `keep = true` never reached the
     * deferred cleanup, which freed the buffers the function had just
     * returned (WebP animation frames). */
    if (!_assigns && !local->semantic_mutable && b->current_fn_name) {
      const stmt_t *enclosing = nyr_find_user_function(b, b->current_fn_name);
      _assigns = enclosing && enclosing->kind == NY_S_FUNC &&
                 nyr_stmt_assigns_ident(enclosing->as.fn.body, local->name);
    }
    if (_assigns || local->semantic_mutable)
      entry->capture_types[i].capture_by_ref = true;
  }
  int closure = nyr_lower_expr(b, entry->expr);
  if (closure < 0)
    return false;
  int fn = closure;
  int env = nyr_emit_const(b, 0);
  const char *push = "rt_push_defer";
  if (entry->capture_count > 0) {
    int zero = nyr_emit_const(b, 0);
    int eight = nyr_emit_const(b, 8);
    int code_addr = zero < 0 ? -1 : nyr_emit_add_i64(b, closure, zero);
    int env_addr = eight < 0 ? -1 : nyr_emit_add_i64(b, closure, eight);
    fn = code_addr < 0 ? -1 : nyr_emit_load_i64(b, code_addr);
    env = env_addr < 0 ? -1 : nyr_emit_load_i64(b, env_addr);
    /*
     * Each registration builds a fresh closure and environment. The closure
     * object is dead once its two words are read, and the environment once
     * the body has run: both used to stay allocated for good, about five per
     * frame from render-path defers (the museum game's managed-pointer table
     * grew without bound). The runtime frees an owned environment after the
     * body runs.
     */
    if (fn < 0 || env < 0 ||
        nyr_emit_runtime_call(b, "rt_free", closure, -1, -1, 1, 0) < 0)
      return false;
    push = "rt_push_defer_owned";
  }
  if (fn < 0 || env < 0 ||
      nyr_emit_runtime_call(b, push, fn, env, -1, 2, 0) < 0)
    return false;
  return nyr_push_defer(b, (stmt_t *)body);
}

static const char *nyr_trace_function_name;
static size_t nyr_trace_statement_seq;
static unsigned long long nyr_build_rss_kib(void);

static bool nyr_lower_stmt(nyr_builder_t *b, const stmt_t *s) {
  /* The function-level trace gate and filter are already resolved once in
   * nyr_build_function. Avoid re-reading the environment for every nested
   * statement; this wrapper is on the hottest recursive lowering path. */
  const bool trace_stmt = b && s && nyr_trace_function_name;
  const char *trace_name = trace_stmt ? nyr_trace_function_name : "-";
  const size_t trace_seq = trace_stmt ? nyr_trace_statement_seq++ : 0;
  size_t trace_inst_before = trace_stmt ? b->nyir.len : 0;
  if (trace_stmt) {
    fprintf(stderr,
            "[resource] lower-stmt.begin fn=%s "
            "seq=%zu kind=%d at=%s:%d:%d "
            "inst=%zu rss=%lluMiB\n",
            trace_name, trace_seq, s->kind,
            s->tok.filename ? s->tok.filename : "<source>", s->tok.line,
            s->tok.col, b->nyir.len, nyr_build_rss_kib() / 1024ULL);
    fflush(stderr);
  }
  uint32_t prev_ctx = b ? b->current_syntax_ctx : 0;
  if (b && s && s->syntax_ctx != 0)
    b->current_syntax_ctx = s->syntax_ctx;
  bool ok = nyr_lower_stmt_impl(b, s);
  if (!ok && b && b->err && b->err_len > 0 && b->err[0] == '\0') {
    if (s && s->tok.filename) {
      snprintf(b->err, b->err_len,
               "native NYIR: failed to lower "
               "statement kind %d at %s:%d:%d",
               s->kind, s->tok.filename, s->tok.line, s->tok.col);
    } else if (s) {
      snprintf(b->err, b->err_len,
               "native NYIR: failed to lower "
               "statement kind %d at line %d:%d",
               s->kind, s->tok.line, s->tok.col);
    } else {
      snprintf(b->err, b->err_len,
               "native NYIR: failed to "
               "lower null statement");
    }
  }
  if (b)
    b->current_syntax_ctx = prev_ctx;
  if (trace_stmt) {
    fprintf(stderr,
            "[resource] lower-stmt.%s fn=%s "
            "seq=%zu kind=%d inst=%zu->%zu "
            "rss=%lluMiB\n",
            ok ? "complete" : "failed", trace_name, trace_seq, s->kind,
            trace_inst_before, b->nyir.len, nyr_build_rss_kib() / 1024ULL);
    fflush(stderr);
  }
  return ok;
}

/* Branch joins can make a local-store
 * value's float class visible only after
 * the complete function has been lowered.
 * Resolve those still-unknown store facts
 * from the NYIR producer map before the
 * first verifier boundary. */
static bool nyr_resolve_local_store_classes(nyr_func_t *f, char *err,
                                            size_t err_len) {
  /* Building a full type map is only useful for unresolved stores. The
   * verifier independently checks the complete function at this boundary. */
  bool needs_resolution = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_STORE_LOCAL && in->scalar_class == NYIR_SCALAR_UNKNOWN &&
        in->a >= 0 && in->a < f->next_value) {
      needs_resolution = true;
      break;
    }
  }
  if (!needs_resolution)
    return true;
  nyr_type_map_t types = {0};
  if (!nyr_type_map_init(&types, f, nyr_max_local(f))) {
    if (err && err_len)
      snprintf(err, err_len,
               "native NYIR: cannot build "
               "local-store scalar type map");
    return false;
  }
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_STORE_LOCAL || in->scalar_class != NYIR_SCALAR_UNKNOWN ||
        in->a < 0 || (size_t)in->a >= types.value_count)
      continue;
    bool f64 = types.value_f64[in->a];
    bool f32 = types.value_f32[in->a];
    if (f64 == f32)
      continue;
    if (in->scalar_class == (f64 ? NYIR_SCALAR_F64 : NYIR_SCALAR_F32))
      continue;
    in->scalar_class = f64 ? NYIR_SCALAR_F64 : NYIR_SCALAR_F32;
    if (ny_trace_enabled("NY_TRACE_ABI"))
      ny_trace_line("[abi-local-store]",
                    "resolve inst=%zu value=v%d "
                    "class=%s from "
                    "whole-function producer facts",
                    i, in->a, f64 ? "f64" : "f32");
  }
  nyr_type_map_free(&types);
  return true;
}

/*
 * Shared NYIR optimization + verification
 * step.  After calling this the builder's
 * NYIR is ready for codegen or diagnostics.
 */
static bool nyr_finalize_fail(const nyr_func_t *f, const char *fn_name,
                              const char *err) {
  /*
   * Reduced repro dump on failure.
   * NYTRIX_FAIL_IR=<path> writes the full
   * post-optimization IR of the failing
   * function for offline diagnosis.
   */
  size_t focus = (size_t)-1;
  const char *inst_tag = err ? strstr(err, "inst ") : NULL;
  if (inst_tag) {
    size_t parsed = 0;
    if (sscanf(inst_tag, "inst %zu", &parsed) == 1)
      focus = parsed;
  }
  fprintf(stderr, "NYIR failed %s: %s\n", fn_name ? fn_name : "<unknown>",
          err && err[0] ? err : "unknown error");
  nyr_dump_compact_at(stderr, f, "<failed>", focus);
  const char *fail_ir = getenv("NYTRIX_FAIL_IR");
  if (fail_ir && fail_ir[0]) {
    FILE *ir_out = fopen(fail_ir, "w");
    if (ir_out) {
      nyr_dump(ir_out, f, fn_name ? fn_name : "<failed>");
      fclose(ir_out);
    }
  }
  return false;
}

/*
 * Lowering-side half of finalization: class resolution and the initial
 * verifier boundary. It runs on the lowering thread; the optimizer half
 * below touches only the function body, so it may run on a pool thread.
 */
/*
 * A dynamic sequence or dictionary read whose only consumer is a float
 * conversion reads the element as f64 directly.  The generic getters return
 * a canonical dynamic word, so a float stored in a descriptor list was boxed
 * on every read and, under the default heap, never reclaimed: GUI code such
 * as `float(rect.get(0, 0.0))` allocated on each widget, each frame.
 */
static void nyr_fuse_f64_reads(nyr_func_t *f) {
  if (!f || f->len < 2 || f->next_value <= 0)
    return;
  /* Do not allocate def/use tables for the overwhelmingly common function
   * with no dynamic-to-f64 conversion to fuse. */
  bool has_conversion = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_CALL && in->symbol && in->imm == 1 && in->dst >= 0 &&
        in->a >= 0 && in->a < f->next_value &&
        strcmp(in->symbol, "rt_any_to_f64") == 0) {
      has_conversion = true;
      break;
    }
  }
  if (!has_conversion)
    return;
  size_t values = (size_t)f->next_value;
  size_t *def_at = malloc(values * sizeof(*def_at));
  unsigned char *def_count = calloc(values, 1);
  nyr_use_def_t uses = {0};
  if (!def_at || !def_count || !nyr_build_use_def(f, &uses))
    goto done;
  for (size_t i = 0; i < f->len; ++i) {
    int dst = f->data[i].dst;
    if (dst < 0 || (size_t)dst >= values)
      continue;
    def_at[dst] = i;
    if (def_count[dst] < 2)
      def_count[dst]++;
  }
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *conv = &f->data[i];
    if (conv->op != NYIR_CALL || !conv->symbol || conv->imm != 1 ||
        conv->dst < 0 || conv->a < 0 || (size_t)conv->a >= values ||
        strcmp(conv->symbol, "rt_any_to_f64") != 0)
      continue;
    size_t src = (size_t)conv->a;
    if (def_count[src] != 1 || def_count[conv->dst] != 1 ||
        uses.offsets[src + 1] - uses.offsets[src] != 1)
      continue;
    nyr_inst_t *read = &f->data[def_at[src]];
    if (read->op != NYIR_CALL || !read->symbol || def_at[src] >= i)
      continue;
    const char *fused = NULL;
    if (strcmp(read->symbol, "rt_value_get_tagged") == 0 && read->imm == 3)
      fused = "rt_value_get_f64";
    else if (strcmp(read->symbol, "rt_tbuf_index_any_raw") == 0 &&
             read->imm == 2)
      fused = "rt_tbuf_index_any_f64";
    if (!fused)
      continue;
    const char *owned = nyr_func_own_symbol_copy(f, fused);
    if (!owned)
      continue;
    int result = conv->dst;
    read->symbol = owned;
    read->scalar_class = NYIR_SCALAR_F64;
    memset(read->arg_contracts, 0, sizeof(read->arg_contracts));
    nyr_runtime_formal_contracts(fused, (int)read->imm, read->arg_contracts);
    read->dst = result;
    nyr_inst_discard(conv);
  }
done:
  nyr_use_def_free(&uses);
  free(def_at);
  free(def_count);
}

static bool nyr_finalize_prepare(nyr_builder_t *b, char *err, size_t err_len) {
  nyr_fuse_f64_reads(&b->nyir);
  if (b->options && (b->options->native_backend == NY_NATIVE_BACKEND_X86_64 ||
                     b->options->native_backend == NY_NATIVE_BACKEND_AARCH64))
    nyr_set_preserve_phis(true);
  /*
   * Initial lowering is a verifier boundary
   * too: no optimization pass should have
   * to defend itself against malformed
   * values, labels, effects, or CFG
   * structure produced upstream.
   */
  if (!nyr_resolve_local_store_classes(&b->nyir, err, err_len) ||
      !nyr_ir_verify(&b->nyir, err, err_len) ||
      !nyr_verify_constant_time(&b->nyir, err, err_len))
    return nyr_finalize_fail(&b->nyir, b->current_fn_name, err);
  return true;
}

static bool nyr_finalize_optimize(nyr_func_t *f, int opt_level,
                                  const ny_options *options,
                                  const char *fn_name,
                                  const char *profile_name, char *err,
                                  size_t err_len) {
  nyr_opt_stats_t stats;
  bool trace_context = ny_dbg_is_enabled(NY_DBG_PASS);
  bool optimized;
  ny_native_profile_select(profile_name ? profile_name : "rt_main");
  if (trace_context)
    ny_dbg_enter_context(fn_name ? fn_name : "<anonymous>");
  const char *trace_fn = fn_name ? fn_name : "<anonymous>";
  if (ny_trace_enabled("NY_TRACE_O3") && opt_level >= 3 &&
      ny_dbg_function_selected(trace_fn))
    optimized =
        nyr_optimize_debug_with_options(f, stderr, &stats, opt_level,
                                        nyr_stmt_ir_opt_options(options));
  else
    optimized = verbose_enabled >= 1
                    ? nyr_optimize_with_stats_options(
                          f, &stats, opt_level, nyr_stmt_ir_opt_options(options))
                    : nyr_ir_optimize_with_options(
                          f, opt_level, nyr_stmt_ir_opt_options(options));
  if (trace_context)
    ny_dbg_exit_context(trace_fn);
  if (!optimized) {
    if (verbose_enabled >= 1)
      fprintf(stderr, "nyir opt FAILED\n");
    if (err && err_len > 0 && err[0] == '\0')
      snprintf(err, err_len,
               "native NYIR: optimization "
               "failed");
    goto fail;
  }
  /* Self tail calls become loops, and the linear `f(n-1) + f(n-2)` shape
   * becomes an accumulator loop; re-optimize when either rewrite fired.
   * Peel one non-tail self-recursion level first: the base-case returns in
   * the clone then reach the call's continuation directly, and preserving
   * the source entry leaf path lets the x64 emitter shrink-wrap it. */
  if (opt_level >= 2) {
    size_t before_self_peel = f->len;
    int before_self_values = f->next_value;
    if (!nyr_inline_self_recursive(f, fn_name))
      goto fail;
    if (f->len != before_self_peel || f->next_value != before_self_values) {
      if (!nyr_ir_verify(f, err, err_len) ||
          !nyr_optimize_with_stats_options(f, NULL, opt_level,
                                           nyr_stmt_ir_opt_options(options)))
        goto fail;
    }
    size_t before_tail_calls = f->len;
    if (!nyr_tail_call(f, fn_name))
      goto fail;
    if (f->len != before_tail_calls) {
      if (!nyr_ir_verify(f, err, err_len) ||
          !nyr_optimize_with_stats_options(f, NULL, opt_level,
                                           nyr_stmt_ir_opt_options(options)))
        goto fail;
    }
  }
  if (!nyr_ir_verify(f, err, err_len) ||
      !nyr_verify_constant_time(f, err, err_len))
    goto fail;
  if (verbose_enabled >= 1 && stats.total_time_ms > 0.001) {
    bool grew = stats.after_insts > stats.before_insts;
    size_t delta = grew ? stats.after_insts - stats.before_insts
                        : stats.before_insts - stats.after_insts;
    double pct =
        stats.before_insts > 0 && delta > 0
            ? (grew ? 1.0 : -1.0) * 100.0 * (double)delta / stats.before_insts
            : 0.0;
    if (ny_dbg_json_enabled() || ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event("NYIR_FINALIZE",
                             "instructions=%zu->%zu delta=%zu "
                             "direction=%s "
                             "percent=%+.1f time_ms=%.2f",
                             stats.before_insts, stats.after_insts, delta,
                             delta == 0 ? "flat"
                             : grew     ? "growth"
                                        : "shrink",
                             pct, stats.total_time_ms);
    else if (verbose_enabled >= 2)
      NY_LOG_V2("NYIR finalize: %zu→%zu "
                "instructions (%s, "
                "%+.1f%%) in %.2f ms\n",
                stats.before_insts, stats.after_insts,
                delta == 0 ? "flat"
                : grew     ? "growth"
                           : "shrink",
                pct, stats.total_time_ms);
    else
      fprintf(stderr,
              "nyir finalize: %zu→%zu insts "
              "(%c%zu, %+.1f%%) in %.2fms\n",
              stats.before_insts, stats.after_insts,
              delta == 0 ? '='
              : grew     ? '+'
                         : '-',
              delta, pct, stats.total_time_ms);
  }
  return true;
fail:
  return nyr_finalize_fail(f, fn_name, err);
}

static bool nyr_finalize(nyr_builder_t *b, char *err, size_t err_len) {
  return nyr_finalize_prepare(b, err, err_len) &&
         nyr_finalize_optimize(&b->nyir, b->opt_level, b->options,
                               b->current_fn_name, b->profile_name, err,
                               err_len);
}

static bool nyr_opt_dump(FILE *out, nyr_builder_t *b, const char *name,
                         const ny_options *opt) {
  nyr_opt_stats_t stats;
  if (b->options && (b->options->native_backend == NY_NATIVE_BACKEND_X86_64 ||
                     b->options->native_backend == NY_NATIVE_BACKEND_AARCH64))
    nyr_set_preserve_phis(true);
  nyr_fuse_f64_reads(&b->nyir);
  if (!nyr_resolve_local_store_classes(&b->nyir, b->err, b->err_len) ||
      !nyr_ir_verify(&b->nyir, b->err, b->err_len)) {
    if (b->err && b->err_len > 0 && b->err[0] == '\0')
      nyr_set_error(b->err, b->err_len,
                    "native NYIR dump: initial "
                    "verifier rejected input");
    return false;
  }
  bool optimized =
      opt && opt->nyr_dump_raw
          ? nyr_optimize_debug(&b->nyir, out, &stats, b->opt_level)
          : nyr_optimize_with_stats(&b->nyir, &stats, b->opt_level);
  if (!optimized || !nyr_ir_verify(&b->nyir, b->err, b->err_len)) {
    if (b->err && b->err_len > 0 && b->err[0] == '\0')
      nyr_set_error(b->err, b->err_len,
                    "native NYIR dump: optimization "
                    "failed");
    return false;
  }
  if (opt && opt->nyr_dump_stats)
    nyr_dump_stats(out, &stats);
  nyr_dump(out, &b->nyir, name);
  if (opt && opt->nyr_dump_cfg)
    nyr_dump_cfg(out, &b->nyir, name);
  return true;
}

/*
 * Lower a single function stmt into a
 * finalized nyr_func_t. Returns true on
 * success; caller must nyr_ir_func_free(out)
 * when done.
 */
static bool nyr_stmt_has_return(const stmt_t *s) {
  if (!s)
    return false;
  if (s->kind == NY_S_RETURN)
    return true;
  if (s->kind == NY_S_BLOCK) {
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      if (nyr_stmt_has_return(s->as.block.body.data[i]))
        return true;
  } else if (s->kind == NY_S_IF) {
    return nyr_stmt_has_return(s->as.iff.conseq) ||
           nyr_stmt_has_return(s->as.iff.alt);
  } else if (s->kind == NY_S_WHILE) {
    return nyr_stmt_has_return(s->as.whl.body);
  } else if (s->kind == NY_S_FOR) {
    return nyr_stmt_has_return(s->as.fr.body);
  } else if (s->kind == NY_S_GUARD) {
    return nyr_stmt_has_return(s->as.guard.fallback);
  } else if (s->kind == NY_S_MATCH) {
    for (size_t i = 0; i < s->as.match.arms.len; ++i)
      if (nyr_stmt_has_return(s->as.match.arms.data[i].conseq))
        return true;
    return nyr_stmt_has_return(s->as.match.default_conseq);
  }
  return false;
}

static bool nyr_stmt_has_control_flow(const stmt_t *s) {
  if (!s)
    return false;
  if (s->kind == NY_S_IF || s->kind == NY_S_WHILE || s->kind == NY_S_FOR ||
      s->kind == NY_S_GUARD || s->kind == NY_S_MATCH)
    return true;
  if (s->kind == NY_S_BLOCK)
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      if (nyr_stmt_has_control_flow(s->as.block.body.data[i]))
        return true;
  return false;
}

/* Expensive compile-stage diagnostics are
 * opt-in and function-filterable so a
 * whole-program trace stays useful instead
 * of emitting a line per stdlib fn. RSS is
 * best-effort on Linux; other platforms
 * report `rss=unavailable`. */
static bool nyr_build_trace_match(const stmt_t *fn) {
  if (!ny_trace_enabled("NY_TRACE_NATIVE_BUILD") || !fn ||
      fn->kind != NY_S_FUNC)
    return false;
  const char *filter = getenv("NY_TRACE_NATIVE_BUILD_FILTER");
  return !filter || !*filter ||
         (fn->as.fn.name && strstr(fn->as.fn.name, filter));
}

static unsigned long long nyr_build_rss_kib(void) {
#if defined(__linux__)
  FILE *status = fopen("/proc/self/status", "r");
  if (!status)
    return 0;
  char line[128];
  unsigned long long kib = 0;
  while (fgets(line, sizeof(line), status))
    if (sscanf(line, "VmRSS: %llu kB", &kib) == 1)
      break;
  fclose(status);
  return kib;
#else
  return 0;
#endif
}

static void nyr_build_trace(const stmt_t *fn, const char *stage,
                            ny_tick_t start, unsigned long long start_rss_kib,
                            const nyr_func_t *ir) {
  const unsigned long long rss = nyr_build_rss_kib();
  const double elapsed_ms = ny_ticks_elapsed_sec(start) * 1000.0;
  char rss_text[64];
  if (rss)
    snprintf(rss_text, sizeof(rss_text), "%lluKiB %+lldKiB", rss,
             (long long)rss - (long long)start_rss_kib);
  else
    snprintf(rss_text, sizeof(rss_text), "unavailable");
  ny_dbg_heuristic_event("NATIVE_BUILD",
                         "function=%s stage=%s elapsed=%.2fms "
                         "ir=%zu inst/%d values rss=%s",
                         fn->as.fn.name ? fn->as.fn.name : "<anonymous>", stage,
                         elapsed_ms, ir ? ir->len : 0, ir ? ir->next_value : 0,
                         rss_text);
}

static void nyr_trace_function_boundary(size_t index, size_t count,
                                        const stmt_t *fn, const char *stage) {
  if (!ny_trace_enabled("NY_TRACE_PHASE_MEMORY"))
    return;
  if (!getenv("NYTRIX_VERBOSE_RAW") && !getenv("NYTRIX_TRACE_FUNCTION_MEMORY"))
    return;
  fprintf(stderr,
          "[resource] "
          "phase=native-nir.function.%s "
          "index=%zu/%zu name=%s "
          "rss=%lluMiB\n",
          stage, index + 1, count,
          fn && fn->kind == NY_S_FUNC && fn->as.fn.name ? fn->as.fn.name
                                                        : "<body>",
          nyr_build_rss_kib() / 1024ULL);
  fflush(stderr);
}

static char *nyr_proves_strip_proof(char *full) {
  if (!full)
    return NULL;
  const char *inner = full;
  if (strncmp(inner, "proof<", 6) == 0)
    inner += 6;
  size_t ilen = strlen(inner);
  char *canon = (ilen > 0 && inner[ilen - 1] == '>')
                    ? ny_strndup(inner, ilen - 1)
                    : ny_strdup(inner);
  free(full);
  return canon;
}

static void nyr_proves_collect_returns(const stmt_t *stmt,
                                       const expr_t **returns, size_t cap,
                                       size_t *count, bool *overflow) {
  if (!stmt || !returns || !count || !overflow)
    return;
  switch (stmt->kind) {
  case NY_S_RETURN:
    if (!stmt->as.ret.value)
      break;
    if (*count >= cap) {
      *overflow = true;
      break;
    }
    returns[(*count)++] = stmt->as.ret.value;
    break;
  case NY_S_BLOCK:
    for (size_t i = 0; i < stmt->as.block.body.len; ++i)
      nyr_proves_collect_returns(stmt->as.block.body.data[i], returns, cap,
                                 count, overflow);
    break;
  case NY_S_IF:
    nyr_proves_collect_returns(stmt->as.iff.init, returns, cap, count,
                               overflow);
    nyr_proves_collect_returns(stmt->as.iff.conseq, returns, cap, count,
                               overflow);
    nyr_proves_collect_returns(stmt->as.iff.alt, returns, cap, count, overflow);
    break;
  case NY_S_GUARD:
    nyr_proves_collect_returns(stmt->as.guard.fallback, returns, cap, count,
                               overflow);
    break;
  case NY_S_WHILE:
    nyr_proves_collect_returns(stmt->as.whl.init, returns, cap, count,
                               overflow);
    nyr_proves_collect_returns(stmt->as.whl.body, returns, cap, count,
                               overflow);
    nyr_proves_collect_returns(stmt->as.whl.update, returns, cap, count,
                               overflow);
    break;
  case NY_S_FOR:
    nyr_proves_collect_returns(stmt->as.fr.init, returns, cap, count, overflow);
    nyr_proves_collect_returns(stmt->as.fr.body, returns, cap, count, overflow);
    nyr_proves_collect_returns(stmt->as.fr.update, returns, cap, count,
                               overflow);
    break;
  case NY_S_TRY:
    nyr_proves_collect_returns(stmt->as.tr.body, returns, cap, count, overflow);
    nyr_proves_collect_returns(stmt->as.tr.handler, returns, cap, count,
                               overflow);
    break;
  case NY_S_MATCH:
    for (size_t i = 0; i < stmt->as.match.arms.len; ++i)
      nyr_proves_collect_returns(stmt->as.match.arms.data[i].conseq, returns,
                                 cap, count, overflow);
    nyr_proves_collect_returns(stmt->as.match.default_conseq, returns, cap,
                               count, overflow);
    break;
  case NY_S_DEFER:
    nyr_proves_collect_returns(stmt->as.de.body, returns, cap, count, overflow);
    break;
  case NY_S_MACRO:
    nyr_proves_collect_returns(stmt->as.macro.body, returns, cap, count,
                               overflow);
    break;
  default:
    /* Nested functions have independent postconditions and return paths. */
    break;
  }
}

/*
 * Optimizer inputs captured when a function's optimization is deferred to
 * the parallel finalize sweep in nyr_build_ir.
 */
typedef struct {
  int opt_level;
  const char *fn_name;
  const char *profile_name;
} nyr_deferred_finalize_t;

static bool nyr_stmt_has_loop(const stmt_t *s, int depth) {
  if (!s || depth > 24)
    return depth > 24;
  switch (s->kind) {
  case NY_S_WHILE:
  case NY_S_FOR:
  case NY_S_GOTO:
    return true;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      if (nyr_stmt_has_loop(s->as.block.body.data[i], depth + 1))
        return true;
    return false;
  case NY_S_IF:
    return nyr_stmt_has_loop(s->as.iff.init, depth + 1) ||
           nyr_stmt_has_loop(s->as.iff.conseq, depth + 1) ||
           nyr_stmt_has_loop(s->as.iff.alt, depth + 1);
  case NY_S_TRY:
    return nyr_stmt_has_loop(s->as.tr.body, depth + 1) ||
           nyr_stmt_has_loop(s->as.tr.handler, depth + 1);
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len; ++i)
      if (nyr_stmt_has_loop(s->as.match.arms.data[i].conseq, depth + 1))
        return true;
    return nyr_stmt_has_loop(s->as.match.default_conseq, depth + 1);
  case NY_S_DEFER:
    return nyr_stmt_has_loop(s->as.de.body, depth + 1);
  case NY_S_GUARD:
    return nyr_stmt_has_loop(s->as.guard.fallback, depth + 1);
  default:
    return false;
  }
}

static bool nyr_build_function(const program_t *prog, const stmt_t *fn,
                               const ny_extern_table_t *externs,
                               nyr_func_t *out, char *err, size_t err_len,
                               int opt_level, const ny_options *options,
                               nyr_builder_t *cache_owner,
                               nyr_deferred_finalize_t *deferred) {
  if (!fn || fn->kind != NY_S_FUNC || !out)
    return false;
  const bool build_trace = nyr_build_trace_match(fn);
  const ny_tick_t build_start = build_trace ? ny_ticks_now() : 0;
  const unsigned long long build_start_rss =
      build_trace ? nyr_build_rss_kib() : 0;
  if (build_trace)
    nyr_build_trace(fn, "begin", build_start, build_start_rss, NULL);
  const ny_native_lambda_entry_t *lambda_entry = ny_native_lambda_find_name(
      ny_native_lambda_cache_for(cache_owner), fn->as.fn.name);
  memset(out, 0, sizeof(*out));
  int function_opt_level =
      fn->as.fn.attr_optimize ? fn->as.fn.attr_optimize_level : opt_level;
  /* Broad import surfaces can make hundreds
   * of stdlib helpers reachable. Their
   * per-function O3 cleanup dominates
   * compile time while the hot entrypoint
   * is optimized separately; keep imported
   * library bodies at the lightweight
   * baseline unless they explicitly request
   * a level. */
  if (!fn->as.fn.attr_optimize && ny_is_stdlib_tok(fn->tok) &&
      function_opt_level > 0) {
    static _Atomic int stdlib_o0 = -1;
    int force_o0 = atomic_load_explicit(&stdlib_o0, memory_order_relaxed);
    if (force_o0 < 0) {
      const char *e = getenv("NYTRIX_STDLIB_OPT_O0");
      force_o0 = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
      atomic_store_explicit(&stdlib_o0, force_o0, memory_order_relaxed);
    }
    if (force_o0)
      function_opt_level = 0;
    else if (function_opt_level >= 2 && !fn->as.fn.attr_inline) {
      static _Atomic int no_stdlib_o1 = -1;
      int no_o1 = atomic_load_explicit(&no_stdlib_o1, memory_order_relaxed);
      if (no_o1 < 0) {
        const char *e = getenv("NYTRIX_NO_STDLIB_LOOPFREE_O1");
        no_o1 = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
        atomic_store_explicit(&no_stdlib_o1, no_o1, memory_order_relaxed);
      }
      if (!no_o1 && !nyr_stmt_has_loop(fn->as.fn.body, 0))
        function_opt_level = 1;
    }
  }
  /* Native NYIR carries raw C-string
   * pointers for stdlib ABI calls.  The
   * legacy stdlib bodies still use
   * boxed-string trace inspection, so
   * tracing those bodies would reinterpret
   * raw addresses and crash while printing
   * a frame.  Keep user/source frames and
   * rt_main instrumented until that ABI
   * boundary is unified. */
  nyr_builder_t b = {
      .type_inc_epoch = nyr_next_builder_epoch(),
      .last_value = -1,
      .err = err,
      .err_len = err_len,
      .externs = externs,
      .prog = prog,
      .options = options,
      .cache_owner = cache_owner,
      .profile_name = fn->as.fn.name ? fn->as.fn.name : "<fn>",
      .source_file = fn->tok.filename,
      .source_main_file = cache_owner ? cache_owner->source_main_file
                                      : (options ? options->input_file : NULL),
      .module_name =
          ny_native_fn_module(ny_native_fn_index_for(cache_owner), prog, fn),
      .lambda_entry = lambda_entry,
      .closure_env_slot = -1,
      .trace_instrumented =
          nyr_trace_requested(options) &&
          !(fn->tok.module_features & NY_MODULE_FEATURE_STDLIB),
      .opt_level = function_opt_level};
  b.nyir.is_constant_time = nyr_fn_has_constant_time_attr(fn);

  /* An explicit source return type is
   * authoritative.  In particular,
   * generated captured lambdas may retain a
   * conservative tagged semantic fact from
   * the original expression node, but
   * `fn(...) int { ... }` still has a raw
   * integer return ABI. */
  /* An omitted return annotation is not
   * itself an `any` return.  The typing
   * pass records the inferred semantic
   * representation on the function; use
   * that fact when it is available and keep
   * the conservative dynamic ABI only for
   * genuinely unresolved functions.
   * Treating every omitted annotation as
   * `any` widened otherwise inferred scalar
   * functions to the six-word dynamic ABI,
   * so calls from the LLVM path disagreed
   * with the body lowered from the same
   * typed facts. */
  b.return_any = (fn->as.fn.return_type &&
                  ny_native_type_name_is_any(fn->as.fn.return_type)) ||
                 (fn->as.fn.return_semantic.resolved &&
                  fn->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC &&
                  ny_sem_rep_coherent_with_type(fn->as.fn.return_type,
                                                NY_SEM_REP_TAGGED_DYNAMIC)) ||
                 (!fn->as.fn.return_type &&
                  (!fn->as.fn.return_semantic.resolved ||
                   fn->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC));
  b.return_type = fn ? fn->as.fn.return_type : NULL;
  if (!b.return_any &&
      ((fn->as.fn.return_semantic.resolved &&
        fn->as.fn.return_semantic.rep == NY_SEM_REP_F64) ||
       ny_native_type_name_is_f64(fn->as.fn.return_type) ||
       nyr_rep_for_type(&b, fn->as.fn.return_type) == NY_SEM_REP_F64))
    b.return_class = NYIR_SCALAR_F64;
  else if (!b.return_any &&
           ((fn->as.fn.return_semantic.resolved &&
             fn->as.fn.return_semantic.rep == NY_SEM_REP_F32) ||
            ny_native_type_name_is_f32(fn->as.fn.return_type) ||
            nyr_rep_for_type(&b, fn->as.fn.return_type) == NY_SEM_REP_F32))
    b.return_class = NYIR_SCALAR_F32;
  else if (!b.return_any && fn->as.fn.return_type &&
           ny_type_is_bigint(fn->as.fn.return_type))
    b.return_class = NYIR_SCALAR_I64_TAGGED;
  if (!nyr_set_param_types(&b, fn)) {
    nyr_ir_func_free(&b.nyir);
    nyr_builder_dispose(&b);
    return false;
  }
  if (build_trace)
    nyr_build_trace(fn, "parameters", build_start, build_start_rss, &b.nyir);
  /*
   * Incoming ABI arguments and addressable
   * locals share NYIR's local-slot operand.
   * Keep their index ranges disjoint:
   * otherwise an expanded formal (for
   * example `any x, fnptr k`) can alias a
   * metadata local such as x's tag with k's
   * incoming argument, and mem2reg will
   * substitute that tag for k.
   */
  b.next_local_slot = b.nyir.param_count;
  if (lambda_entry && lambda_entry->capture_count > 0) {
    nyr_local_t *env =
        nyr_bind_local_typed(&b, "__ny_env", false, false, false);
    if (!env) {
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      return false;
    }
    env->arg_slot = 0;
    b.closure_env_slot = env->slot;
    int env_arg = nyr_ir_emit(
        &b.nyir,
        (nyr_inst_t){
            .op = NYIR_LOAD_LOCAL, .dst = -1, .a = -1, .b = -1, .imm = 0});
    if (env_arg < 0 || !nyr_store_local_value(&b, env->slot, env_arg)) {
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      return false;
    }
    for (size_t i = 0; i < lambda_entry->capture_count; ++i) {
      nyr_local_t *capture = nyr_bind_local(&b, lambda_entry->capture_names[i]);
      if (!capture) {
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
      capture->is_capture = true;
      capture->capture_index = i;
      const nyr_local_t *src = &lambda_entry->capture_types[i];
      capture->capture_by_ref = src->capture_by_ref;
      capture->capture_ref_is_env_bits = src->capture_ref_is_env_bits;
      capture->is_list = src->is_list;
      capture->is_dyn_list = src->is_dyn_list;
      capture->is_cstr = src->is_cstr;
      capture->is_bytes = src->is_bytes;
      capture->is_dict = src->is_dict;
      capture->is_any = src->is_any;
      capture->is_f64 = src->is_f64;
      capture->is_f32 = src->is_f32;
      capture->is_bool = src->is_bool;
      capture->semantic_rep = src->semantic_rep;
      capture->semantic_ownership = src->semantic_ownership;
      capture->alias_class = src->alias_class;
      capture->semantic_mutable = src->semantic_mutable;
      capture->fin_bound = src->fin_bound;
    }
  }
  if (fn->as.fn.attr_proves) {
    char *full = ny_proof_type_from_expr(fn->as.fn.attr_proves);
    if (full) {
      const char *inner = full;
      if (strncmp(inner, "proof<", 6) == 0)
        inner += 6;
      size_t ilen = strlen(inner);
      char *canon = (ilen > 0 && inner[ilen - 1] == '>')
                        ? ny_strndup(inner, ilen - 1)
                        : ny_strdup(inner);
      const expr_t *rets[16] = {0};
      size_t nret = 0;
      bool too_many_returns = false;
      if (fn->as.fn.body) {
        nyr_proves_collect_returns(fn->as.fn.body, rets,
                                   sizeof(rets) / sizeof(rets[0]), &nret,
                                   &too_many_returns);
        if (fn->as.fn.body->kind == NY_S_BLOCK &&
            fn->as.fn.body->as.block.body.len > 0) {
          stmt_t *last = fn->as.fn.body->as.block.body
                             .data[fn->as.fn.body->as.block.body.len - 1];
          if (last && last->kind == NY_S_EXPR && last->as.expr.expr) {
            if (nret < sizeof(rets) / sizeof(rets[0]))
              rets[nret++] = last->as.expr.expr;
            else
              too_many_returns = true;
          }
        } else if (fn->as.fn.body->kind == NY_S_EXPR &&
                   fn->as.fn.body->as.expr.expr) {
          if (nret < sizeof(rets) / sizeof(rets[0]))
            rets[nret++] = fn->as.fn.body->as.expr.expr;
          else
            too_many_returns = true;
        }
      }
      if (too_many_returns) {
        nyr_fail(&b, "@proves cannot validate every return path");
        free(canon);
        free(full);
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
      if (nret == 0) {
        nyr_fail(&b, "@proves has no verifiable return value");
        free(canon);
        free(full);
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
      for (size_t r = 0; r < nret; ++r) {
        int64_t val = 0;
        int d = 0;
        if (rets[r] && !nyr_proves_return_has_local_name(fn, rets[r]) &&
            nyr_eval_proof_i64(&b, rets[r], 0, &val)) {
          char replaced[512] = {0};
          char *hit = strstr(canon, "name:result");
          if (hit) {
            size_t prefix_len = (size_t)(hit - canon);
            snprintf(replaced, sizeof(replaced), "%.*sint:%lld%s",
                     (int)prefix_len, canon, (long long)val,
                     hit + strlen("name:result"));
            d = ny_proof_canon_decide(replaced, NULL, NULL, 0);
          } else {
            hit = strstr(canon, "result");
            if (hit) {
              size_t prefix_len = (size_t)(hit - canon);
              snprintf(replaced, sizeof(replaced), "%.*s%lld%s",
                       (int)prefix_len, canon, (long long)val,
                       hit + strlen("result"));
              d = ny_proof_canon_decide(replaced, NULL, NULL, 0);
            }
          }
        }
        if (d != 1 && rets[r]) {
          nyr_proves_env_t penv = {
              fn,
              nyr_proves_strip_proof(
                  ny_proof_type_from_expr((expr_t *)rets[r])),
              fn->as.fn.requires_cond
                  ? nyr_proves_strip_proof(
                        ny_proof_type_from_expr(fn->as.fn.requires_cond))
                  : NULL};
          d = ny_proof_canon_decide(canon, nyr_proves_env_range, &penv, 0);
          free((char *)penv.ret_canon);
          free(penv.req_canon);
        }
        if (d != 1) {
          nyr_fail(&b,
                   "@proves condition '%s' "
                   "is not proved for a "
                   "returned value range",
                   canon);
          free(canon);
          free(full);
          nyr_ir_func_free(&b.nyir);
          nyr_builder_dispose(&b);
          return false;
        }
      }
      free(canon);
      free(full);
    }
  }
  int arg_index = lambda_entry && lambda_entry->capture_count > 0 ? 1 : 0;
  for (size_t i = 0; i < fn->as.fn.params.len; ++i) {
    const char *param_name = fn->as.fn.params.data[i].name;
    if (param_name && strcmp(param_name, "_") == 0) {
      /* Discarded formals still occupy their declared ABI words, including
       * the length/tag words of expanded dynamic parameters. */
      arg_index += b.nyir.source_param_widths[i];
      continue;
    }
    const char *param_type = fn->as.fn.params.data[i].type;
    const ny_expr_semantic_t *sem = &fn->as.fn.params.data[i].semantic;
    bool try_dynamic = nyr_param_is_try_dynamic(&b, fn, i);
    bool dynamic_sequence =
        !try_dynamic && nyr_param_uses_dynamic_sequence_abi(fn, i);
    ny_sem_rep_t effective_rep =
        try_dynamic ? NY_SEM_REP_TAGGED_DYNAMIC
                    : (param_type && strstr(param_type, "fnptr")
                           ? NY_SEM_REP_CLOSURE
                           : (param_type && *param_type &&
                                      strcmp(param_type, "set") != 0 &&
                                      (nyr_find_refine_in_prog(&b, b.prog,
                                                               param_type) ||
                                       nyr_find_impl_type(&b, param_type))
                                  ? nyr_rep_for_type(&b, param_type)
                                  : (sem->resolved ? sem->rep
                                                   : NY_SEM_REP_UNRESOLVED)));
    bool is_list = !try_dynamic && !dynamic_sequence &&
                   (ny_native_type_name_is_list(param_type) ||
                    nyr_param_is_inferred_list(fn, i) ||
                    (!param_type && effective_rep == NY_SEM_REP_TYPED_BUFFER) ||
                    (fn->as.fn.is_variadic && i == fn->as.fn.params.len - 1));
    bool is_str =
        !try_dynamic && (ny_native_type_name_is_str(param_type) ||
                         (!param_type && effective_rep == NY_SEM_REP_STRING));
    bool is_f64 =
        ny_native_type_name_is_f64(param_type) ||
        (!try_dynamic && !param_type && effective_rep == NY_SEM_REP_F64) ||
        (!try_dynamic && sem->resolved && sem->rep == NY_SEM_REP_F64 &&
         ny_sem_rep_coherent_with_type(param_type, NY_SEM_REP_F64));
    bool is_f32 =
        ny_native_type_name_is_f32(param_type) ||
        (!try_dynamic && !param_type && effective_rep == NY_SEM_REP_F32) ||
        (!try_dynamic && sem->resolved && sem->rep == NY_SEM_REP_F32 &&
         ny_sem_rep_coherent_with_type(param_type, NY_SEM_REP_F32));
    /* BigInt is a tagged runtime handle (or
     * tagged small int), not an
     * aggregate/dictionary payload. Keep
     * its physical local carrier aligned
     * with the one-word call ABI even
     * though semantic type resolution
     * groups user-defined value types into
     * the aggregate representation. */
    bool is_bigint =
        !try_dynamic && param_type && ny_type_is_bigint(param_type);
    /* Keep the expanded ABI for
     * unresolved/tagged values, but honor a
     * resolved raw_int proof for an omitted
     * scalar annotation.  This second ABI
     * assembly must agree with
     * nyr_set_param_types above; a mismatch
     * here changes both the call arity and
     * the local interpretation.
     */
    bool is_any = try_dynamic || dynamic_sequence ||
                  ny_native_type_name_is_any(param_type) ||
                  (!param_type && !is_list && !is_str && !is_f64 && !is_f32 &&
                   effective_rep != NY_SEM_REP_RAW_INT);
    nyr_local_t *param = nyr_bind_local_typed(&b, fn->as.fn.params.data[i].name,
                                              is_f64, is_f32, is_str);
    if (!param) {
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      return false;
    }
    param->is_any = is_any;
    param->type_name = param_type;
    if (!param->type_name) {
      if (is_f64)
        param->type_name = "f64";
      else if (is_f32)
        param->type_name = "f32";
    }
    param->is_bigint = is_bigint;
    param->semantic_rep = is_any ? NY_SEM_REP_TAGGED_DYNAMIC : effective_rep;
    param->semantic_ownership = sem->ownership;
    param->alias_class = sem->alias_class;
    param->semantic_mutable = sem->mutable_value;
    param->is_dict =
        (!is_bigint && param_type && !ny_native_type_name_is_any(param_type) &&
         (sem->resolved && effective_rep == NY_SEM_REP_OBJECT)) ||
        (param_type && (strcmp(param_type, "dict") == 0 ||
                        ny_type_vector_dimension(param_type) > 0));
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC) && is_bigint)
      ny_dbg_heuristic_event(
          "native-abi",
          "function=%s param=%s "
          "logical=bigint "
          "decision=tagged-word is_dict=%d "
          "try_dynamic=%d semantic_rep=%d",
          fn->as.fn.name ? fn->as.fn.name : "<anonymous>",
          fn->as.fn.params.data[i].name ? fn->as.fn.params.data[i].name : "?",
          param->is_dict, try_dynamic, (int)param->semantic_rep);
    param->is_list = is_list;
    param->is_dyn_list =
        (is_list && ((fn->as.fn.is_variadic && i == fn->as.fn.params.len - 1) ||
                     ny_native_type_name_is_dyn_list(param_type) ||
                     nyr_function_param_is_dyn_list(cache_owner, prog, fn, i)));
    param->is_cstr = is_str;
    param->is_bytes = ny_native_type_name_is_bytes(param_type);
    param->arg_slot = arg_index;
    arg_index++;
    if (is_list) {
      param->list_len_slot = b.next_local_slot++;
      param->list_len_arg_slot = arg_index;
      arg_index++;
    } else if (is_str || is_any) {
      param->dyn_str_len_slot = b.next_local_slot++;
      param->dyn_tag_slot = b.next_local_slot++;
      param->dyn_str_len_arg_slot = arg_index;
      arg_index++;
      param->dyn_tag_arg_slot = arg_index;
      arg_index++;
    }
    param->fin_bound = ny_native_resolve_fin_bound(&b, param_type);
  }
  b.current_fn_name = fn->as.fn.name;
  b.current_fn_body = fn->as.fn.body;
  b.nyir.param_count = (unsigned)arg_index;
  if (!nyr_emit_trace_enter(&b, fn->as.fn.name, fn->tok.filename,
                            fn->tok.line)) {
    nyr_ir_func_free(&b.nyir);
    nyr_builder_dispose(&b);
    return false;
  }
  /*
   * Function prologue: move expanded
   * arguments from their incoming positions
   * (ld #arg_slot) into the local slots
   * that the body expects.
   */
  for (size_t i = 0; i < fn->as.fn.params.len; ++i) {
    nyr_local_t *param = nyr_find_local(&b, fn->as.fn.params.data[i].name);
    if (!param)
      continue;
    if (param->arg_slot >= 0) {
      nyr_inst_t param_ld = {.op = NYIR_LOAD_LOCAL,
                             .dst = -1,
                             .a = -1,
                             .b = -1,
                             .imm = param->arg_slot};
      param_ld.scalar_class =
          ny_native_scalar_class_from_sem_rep(param->semantic_rep);
      if (param->semantic_ownership)
        param_ld.semantic_ownership = (uint8_t)param->semantic_ownership;
      if (param->alias_class)
        param_ld.alias_class = param->alias_class;
      param_ld.semantic_mutable = param->semantic_mutable;
      if (param->fin_bound > 0) {
        param_ld.range.has_min = true;
        param_ld.range.has_max = true;
        param_ld.range.min = 0;
        param_ld.range.max = param->fin_bound - 1;
      }
      int arg_val = nyr_ir_emit(&b.nyir, param_ld);
      if (arg_val >= 0) {
        /* Callable creation records whether
         * the entry uses raw word or tagged
         * arguments. Typed scalar
         * parameters retain their declared
         * word ABI; the runtime adapter
         * performs any required decoding.
         */
        /*
         * List parameters carry their
         * length in the next ABI slot. Do
         * not inspect the pointer as a
         * managed tbuf here: constant
         * pooled arrays have no tbuf
         * header, and the companion slot is
         * authoritative.
         */
        if (param->is_list && param->list_len_arg_slot >= 0) {
          size_t before = b.nyir.len;
          nyr_ir_emit(&b.nyir, (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                                            .dst = -1,
                                            .a = arg_val,
                                            .b = -1,
                                            .imm = param->slot});
          if (b.nyir.len == before) {
            nyr_ir_func_free(&b.nyir);
            nyr_builder_dispose(&b);
            return false;
          }
        } else {
          if ((param->is_cstr || param->is_any) &&
              param->dyn_str_len_arg_slot >= 0) {
            int len_val = nyr_ir_emit(
                &b.nyir, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                      .dst = -1,
                                      .a = -1,
                                      .b = -1,
                                      .imm = param->dyn_str_len_arg_slot,
                                      .scalar_class = NYIR_SCALAR_I64_RAW});
            int tag_val = nyr_ir_emit(
                &b.nyir, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                      .dst = -1,
                                      .a = -1,
                                      .b = -1,
                                      .imm = param->dyn_tag_arg_slot,
                                      .scalar_class = NYIR_SCALAR_I64_RAW});
            if (len_val >= 0)
              (void)nyr_record_dyn_fact(&b, arg_val, NYR_FACT_DYN_STR_LEN,
                                        len_val);
            if (tag_val >= 0)
              (void)nyr_record_dyn_fact(&b, arg_val, NYR_FACT_DYN_TAG, tag_val);
          }
          if (!nyr_store_local_value(&b, param->slot, arg_val)) {
            nyr_ir_func_free(&b.nyir);
            nyr_builder_dispose(&b);
            return false;
          }
        }
      }
    }
    if (param->is_list && param->list_len_arg_slot >= 0) {
      int len_val = nyr_ir_emit(
          &b.nyir, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                .dst = -1,
                                .a = -1,
                                .b = -1,
                                .imm = param->list_len_arg_slot,
                                .scalar_class = NYIR_SCALAR_I64_RAW});
      if (len_val >= 0)
        nyr_store_local_value(&b, param->list_len_slot, len_val);
    } else if (param->arg_slot < 0 && (param->is_cstr || param->is_any) &&
               param->dyn_str_len_arg_slot >= 0) {
      int len_val = nyr_ir_emit(
          &b.nyir, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                .dst = -1,
                                .a = -1,
                                .b = -1,
                                .imm = param->dyn_str_len_arg_slot,
                                .scalar_class = NYIR_SCALAR_I64_RAW});
      int tag_val = nyr_ir_emit(
          &b.nyir, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                .dst = -1,
                                .a = -1,
                                .b = -1,
                                .imm = param->dyn_tag_arg_slot,
                                .scalar_class = NYIR_SCALAR_I64_RAW});
      if (len_val >= 0)
        nyr_store_local_value(&b, param->dyn_str_len_slot, len_val);
      if (tag_val >= 0)
        nyr_store_local_value(&b, param->dyn_tag_slot, tag_val);
    }
  }
  if (b.trace_instrumented) {
    for (size_t i = 0; i < fn->as.fn.params.len; ++i) {
      nyr_local_t *param = nyr_find_local(&b, fn->as.fn.params.data[i].name);
      if (!param)
        continue;
      int value = nyr_load_local_value(&b, param->slot);
      if (value < 0)
        continue;
      nyr_scalar_class_t param_class =
          ny_native_scalar_class_from_sem_rep(param->semantic_rep);
      bool param_f64 = param->is_f64 || param_class == NYIR_SCALAR_F64;
      bool param_f32 = param->is_f32 || param_class == NYIR_SCALAR_F32;
      const char *trace_symbol =
          (param_f64 || param_f32) ? "rt_trace_arg_f64"
          : (!param->is_any && !param->is_list && !param->is_cstr &&
             !param_f64 && !param_f32 &&
             param->semantic_rep == NY_SEM_REP_RAW_INT)
              ? "rt_trace_arg_i64"
              : "rt_trace_arg_tagged";
      if (param_f32) {
        value = nyr_emit_f32_to_f64(&b, value);
        if (value < 0)
          continue;
      }
      if (nyr_emit_runtime_call(&b, trace_symbol, value, -1, -1, 1, 0) < 0) {
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
    }
  }
  b.tail_body = fn->as.fn.body;
  bool scalar_tail = b.current_fn_name && fn->as.fn.body &&
                     !nyr_stmt_has_defer(fn->as.fn.body, 0);
  /* Tail-call lowering is only valid when
   * the recursive call itself is the
   * returned value.  A binary expression
   * such as `1 + tree(depth - 1) +
   * tree(depth - 1)` contains non-tail
   * recursive calls; enabling the
   * parameter-rewrite loop for it corrupts
   * the ordinary call frame and crashes
   * recursive tree benchmarks. */
  if (scalar_tail && fn->as.fn.body->kind == NY_S_BLOCK &&
      fn->as.fn.body->as.block.body.len > 0) {
    const stmt_t *last = fn->as.fn.body->as.block.body
                             .data[fn->as.fn.body->as.block.body.len - 1];
    if (last && last->kind == NY_S_EXPR && last->as.expr.expr &&
        last->as.expr.expr->kind == NY_E_BINARY)
      scalar_tail = false;
  }
  for (size_t i = 0; scalar_tail && i < fn->as.fn.params.len; ++i) {
    const char *type = fn->as.fn.params.data[i].type;
    if (ny_native_type_name_is_list(type) || ny_native_type_name_is_str(type) ||
        ny_native_type_name_is_any(type))
      scalar_tail = false;
  }
  if (scalar_tail) {
    b.tail_param_count = fn->as.fn.params.len;
    if (b.tail_param_count > 0) {
      b.tail_param_slots =
          calloc(b.tail_param_count, sizeof(*b.tail_param_slots));
      if (!b.tail_param_slots) {
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return nyr_fail(&b, NY_NATIVE_ALLOC_FAIL);
      }
      for (size_t i = 0; i < b.tail_param_count; ++i) {
        nyr_local_t *param = nyr_find_local(&b, fn->as.fn.params.data[i].name);
        if (!param) {
          scalar_tail = false;
          break;
        }
        b.tail_param_slots[i] = param->slot;
      }
    }
    if (scalar_tail) {
      b.tail_loop_label = b.next_label++;
      b.tail_recur_enabled = true;
      if (!nyr_emit_label(&b, b.tail_loop_label)) {
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
    }
  }
  static _Atomic int build_filter_init = -1;
  static const char *build_filter = NULL;
  if (atomic_load_explicit(&build_filter_init, memory_order_acquire) < 0) {
    build_filter = getenv("NY_TRACE_NATIVE_BUILD_FILTER");
    atomic_store_explicit(&build_filter_init, 1, memory_order_release);
  }
  const char *trace_filter = build_filter;
  bool trace_body = ny_trace_enabled("NY_TRACE_PHASE_MEMORY") && trace_filter &&
                    *trace_filter && fn->as.fn.name &&
                    strstr(fn->as.fn.name, trace_filter);
  const char *previous_trace_function = nyr_trace_function_name;
  const size_t previous_trace_seq = nyr_trace_statement_seq;
  nyr_trace_function_name = trace_body ? fn->as.fn.name : NULL;
  nyr_trace_statement_seq = 0;
  bool ok = nyr_lower_stmt(&b, fn->as.fn.body);
  nyr_trace_function_name = previous_trace_function;
  nyr_trace_statement_seq = previous_trace_seq;
  if (build_trace)
    nyr_build_trace(fn, ok ? "body-lowered" : "body-failed", build_start,
                    build_start_rss, &b.nyir);
  bool has_implicit_tail =
      fn->as.fn.body && (fn->as.fn.body->kind == NY_S_EXPR ||
                         (fn->as.fn.body->kind == NY_S_BLOCK &&
                          fn->as.fn.body->as.block.body.len > 0 &&
                          fn->as.fn.body->as.block.body
                                  .data[fn->as.fn.body->as.block.body.len - 1]
                                  ->kind == NY_S_EXPR));
  if (ok && !b.emitted_return && !has_implicit_tail &&
      !nyr_stmt_has_return(fn->as.fn.body) &&
      !nyr_stmt_has_control_flow(fn->as.fn.body)) {
    const char *rt = fn->as.fn.return_type;
    const char *dot = rt ? strrchr(rt, '.') : NULL;
    const char *base = dot ? dot + 1 : rt;
    if (base && *base && strcmp(base, "void") != 0 &&
        strcmp(base, "any") != 0 && strcmp(base, "nil") != 0) {
      if (strcmp(base, "dict") == 0) {
        ok = nyr_fail(&b,
                      "function '%s' falls off the end without returning a %s "
                      "value (hint: a trailing '{}' parses as an empty block; "
                      "use dict() for an empty dict)",
                      fn->as.fn.name ? fn->as.fn.name : "<fn>", base);
      } else {
        ok = nyr_fail(&b,
                      "function '%s' falls off the end "
                      "without returning a %s value",
                      fn->as.fn.name ? fn->as.fn.name : "<fn>", base);
      }
    }
  }
  if (ok && !b.emitted_return) {
    /*
     * Capture the implicit return value
     * before defer bodies run: defer
     * statements lower as expression
     * statements and would clobber
     * last_value.
     */
    /*
     * An `if` without `else` as the last statement produces no value on
     * every path. `last_value` then names whatever its branch (or an earlier
     * statement) computed last, which need not dominate the exit and can
     * carry another ABI class than a bare `return` in the same function
     * (an f64 tail beside an i64 `return` failed NYIR verification).
     */
    bool tail_without_value = false;
    if (fn->as.fn.body && fn->as.fn.body->kind == NY_S_BLOCK &&
        fn->as.fn.body->as.block.body.len > 0) {
      const stmt_t *tail = fn->as.fn.body->as.block.body
                               .data[fn->as.fn.body->as.block.body.len - 1];
      /* Only where it matters for the return ABI: a bare `return` elsewhere
       * returns 0, so a valueless `if` tail must not return a stale value of
       * another class. Other functions keep the last-value behaviour. */
      tail_without_value = tail && tail->kind == NY_S_IF &&
                           !nyr_if_stmt_yields_value(tail) &&
                           (nyr_stmt_has_bare_return(fn->as.fn.body, 0) ||
                            /* A stale float from inside the function (a
                             * `def f64` before the final valueless `if`)
                             * is never the result of an untyped function;
                             * returning it made `ret double` in an i64
                             * function on the LLVM route. */
                            (b.last_value >= 0 &&
                             (nyr_value_is_f64(&b, b.last_value, 0) ||
                              nyr_value_scalar_class(&b, b.last_value) ==
                                  NYIR_SCALAR_F32) &&
                             !(fn->as.fn.return_type &&
                               (ny_native_type_name_is_f64(
                                    fn->as.fn.return_type) ||
                                strcmp(fn->as.fn.return_type, "f32") == 0))));
      /* An assignment or declaration tail (`_ = paint()`, `def z = f()`) is
       * a statement as well. Beside a bare `return` (nil) the stored value
       * can be another ABI class: an f64 tail failed NYIR verification. */
      if (tail && tail->kind == NY_S_VAR && !fn->as.fn.return_type &&
          nyr_stmt_has_bare_return(fn->as.fn.body, 0))
        tail_without_value = true;
    }
    int ret = b.last_value >= 0 && !tail_without_value ? b.last_value
                                                       : nyr_emit_const(&b, 0);
    /* Preserve the implicit expression's
     * producer kind.  Passing NULL here
     * made captured dynamic lambdas
     * conservatively tag an already-tagged
     * `any` arithmetic result a second time
     * (closure 5 became 31/63). */
    const expr_t *implicit_expr = NULL;
    if (fn->as.fn.body && fn->as.fn.body->kind == NY_S_EXPR)
      implicit_expr = fn->as.fn.body->as.expr.expr;
    else if (fn->as.fn.body && fn->as.fn.body->kind == NY_S_BLOCK &&
             fn->as.fn.body->as.block.body.len > 0) {
      const stmt_t *last = fn->as.fn.body->as.block.body
                               .data[fn->as.fn.body->as.block.body.len - 1];
      if (last && last->kind == NY_S_EXPR)
        implicit_expr = last->as.expr.expr;
    }
    bool implicit_dynamic_ternary =
        implicit_expr && implicit_expr->kind == NY_E_TERNARY &&
        (nyr_expr_is_any(&b, implicit_expr->as.ternary.true_expr) ||
         nyr_expr_is_canonical_dynamic_value(
             &b, implicit_expr->as.ternary.true_expr) ||
         nyr_expr_is_any(&b, implicit_expr->as.ternary.false_expr) ||
         nyr_expr_is_canonical_dynamic_value(
             &b, implicit_expr->as.ternary.false_expr));
    /* The tail local's binding has already
     * been removed by block scope
     * restoration. Recover its machine
     * representation from the emitted slot
     * stores so the dynamic return path
     * boxes an existing f64 instead of
     * decoding it as though it were still
     * tagged. */
    if (has_implicit_tail && implicit_expr &&
        implicit_expr->kind == NY_E_IDENT) {
      const nyr_inst_t *value_def = nyr_reg_def_inst(&b, ret);
      int64_t slot =
          value_def && value_def->op == NYIR_LOAD_LOCAL ? value_def->imm : -1;
      bool saw_store = false;
      bool all_f64_stores = slot >= 0;
      for (size_t si = 0; slot >= 0 && si < b.nyir.len; ++si) {
        const nyr_inst_t *store_inst = &b.nyir.data[si];
        if (store_inst->op != NYIR_STORE_LOCAL || store_inst->imm != slot)
          continue;
        saw_store = true;
        if (store_inst->scalar_class != NYIR_SCALAR_F64 &&
            nyr_value_scalar_class(&b, store_inst->a) != NYIR_SCALAR_F64) {
          all_f64_stores = false;
          break;
        }
      }
      if (saw_store && all_f64_stores) {
        ret =
            nyr_ir_emit(&b.nyir, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                              .dst = -1,
                                              .a = -1,
                                              .b = -1,
                                              .imm = slot,
                                              .scalar_class = NYIR_SCALAR_F64});
        if (ret < 0)
          ok = false;
        b.last_value_f64 = ret >= 0;
      }
    }
    nyr_scalar_class_t implicit_value_class = nyr_value_scalar_class(&b, ret);
    bool implicit_value_is_f64 =
        implicit_value_class == NYIR_SCALAR_F64 ||
        (b.last_value_f64 && implicit_value_class != NYIR_SCALAR_I64_TAGGED);
    /* Scope restoration removed the tail
     * local, so normalize_return cannot see
     * its raw slot ABI.  Preserve the fact
     * captured while lowering the
     * expression and box once for an
     * untyped/dynamic result. */
    if (has_implicit_tail && b.return_any &&
        (implicit_value_is_f64 || implicit_value_class == NYIR_SCALAR_F32)) {
      int as_f64 = implicit_value_class == NYIR_SCALAR_F32
                       ? nyr_emit_f32_to_f64(&b, ret)
                       : ret;
      int bits = as_f64 < 0 ? -1
                            : nyr_emit_runtime_call(&b, "rt_f64_bits", as_f64,
                                                    -1, -1, 1, 0);
      ret = bits < 0 ? -1
                     : nyr_emit_runtime_call(&b, "rt_flt_box_val", bits, -1, -1,
                                             1, NYIR_SCALAR_I64_TAGGED);
    } else if (has_implicit_tail && b.last_value_raw_scalar && b.return_any) {
      /* A bool-marked callback adapter owns
       * bool boxing/normalization. Its
       * lambda body must return the raw
       * predicate word; tagging 0/1 here
       * turns a false predicate into tagged
       * integer zero and causes filter
       * callbacks to select the wrong
       * elements. */
      if (!(b.lambda_entry && nyr_expr_is_bool(&b, implicit_expr)) &&
          !implicit_dynamic_ternary &&
          nyr_value_scalar_class(&b, ret) != NYIR_SCALAR_I64_TAGGED &&
          !nyr_value_is_tagged_dynamic_call(&b, ret))
        ret = nyr_emit_runtime_call(&b, "rt_tag", ret, -1, -1, 1, 0);
    } else if (!(has_implicit_tail && implicit_value_is_f64 && b.return_type &&
                 ny_native_type_name_is_f64(b.return_type)) &&
               !(has_implicit_tail && b.last_value_raw_scalar &&
                 b.return_type && ny_native_type_name_is_int(b.return_type) &&
                 /* A statically-int tail computed by a dynamic arithmetic
                  * helper (rt_any_add of two typed-dict reads) is still a
                  * tagged word; let normalization unbox it. Other TAGGED
                  * stamps (raw intrinsics such as __dict_len_raw) keep the
                  * raw fast path. */
                 !nyr_value_is_dynamic_arith_result(&b, ret)))
      ret = nyr_normalize_return(&b, implicit_expr, ret);
    ok = ret >= 0 && nyr_emit_defers(&b, 0);
    if (ok)
      ok = nyr_emit_ret(&b, ret);
  }
  if (ok && deferred) {
    nyr_fuse_f64_reads(&b.nyir);
    if (b.options && (b.options->native_backend == NY_NATIVE_BACKEND_X86_64 ||
                      b.options->native_backend == NY_NATIVE_BACKEND_AARCH64))
      nyr_set_preserve_phis(true);
    deferred->opt_level = b.opt_level;
    deferred->fn_name = b.current_fn_name;
    deferred->profile_name = b.profile_name;
  } else if (ok)
    ok = nyr_finalize(&b, err, err_len);
  if (build_trace)
    nyr_build_trace(fn, ok ? "finalized" : "finalize-failed", build_start,
                    build_start_rss, &b.nyir);
  if (ok)
    *out = b.nyir;
  else
    nyr_ir_func_free(&b.nyir);
  nyr_builder_dispose(&b);
  return ok;
}

/*
 * Build extern table from #include and
 * extern top-level statements. Populates
 * the table with NY name → C symbol
 * mappings so the call lowerer can emit
 * correct linker symbols for extern C
 * functions.
 *
 * Like
 * codegen_collect_links()/process_links(),
 * this recurses through the program: extern
 * declarations are not guaranteed to be
 * top-level. The prelude/stdlib and the
 * script wrapper nest user declarations
 * inside NY_S_MODULE/NY_S_BLOCK (and
 * control-flow bodies), so a flat scan of
 * prog->body would silently miss them.
 */
static bool ny_native_target_platform_ident(const ny_options *opt,
                                            const char *name, bool *out) {
  if (!name || !out)
    return false;
  const char *triple = opt ? opt->host_triple : NULL;
  const char *host_os = ny_host_os_name();
  const char *host_arch = ny_host_arch_name();
  bool is_windows =
      triple && (strstr(triple, "windows") || strstr(triple, "mingw") ||
                 strstr(triple, "msvc") || strstr(triple, "win32"));
  bool is_macos =
      triple && (strstr(triple, "apple") || strstr(triple, "darwin") ||
                 strstr(triple, "macos"));
  bool is_web = triple && (strstr(triple, "wasm") || strstr(triple, "emscripten"));
  bool is_linux = triple && strstr(triple, "linux");
  if (!triple || !*triple) {
    is_windows = strcmp(host_os, "windows") == 0;
    is_macos = strcmp(host_os, "macos") == 0;
    is_linux = strcmp(host_os, "linux") == 0;
  }
  if (opt && opt->native_abi == NY_NATIVE_ABI_WIN64)
    is_windows = true, is_macos = false, is_linux = false;
  /* A WebAssembly module never runs on the host, with or without a triple. */
  if (opt && opt->native_backend == NY_NATIVE_BACKEND_WASM)
    is_web = true, is_windows = is_macos = is_linux = false;

  bool is_x86_64 = false, is_x86 = false, is_aarch64 = false;
  bool is_arm = false, is_riscv = false;
  if (opt) {
    switch (opt->native_backend) {
    case NY_NATIVE_BACKEND_X86_64:
      is_x86_64 = is_x86 = true;
      break;
    case NY_NATIVE_BACKEND_X86:
      is_x86 = true;
      break;
    case NY_NATIVE_BACKEND_AARCH64:
      is_aarch64 = is_arm = true;
      break;
    case NY_NATIVE_BACKEND_ARM:
      is_arm = true;
      break;
    case NY_NATIVE_BACKEND_RISCV:
      is_riscv = true;
      break;
    default:
      break;
    }
  }
  if (!is_x86 && !is_aarch64 && !is_arm && !is_riscv) {
    const char *arch = triple && *triple ? triple : host_arch;
    is_x86_64 = strstr(arch, "x86_64") || strstr(arch, "amd64");
    is_x86 = is_x86_64 || strstr(arch, "i386") || strstr(arch, "i686") ||
             strcmp(arch, "x86") == 0;
    is_aarch64 = strstr(arch, "aarch64") || strstr(arch, "arm64");
    is_arm = is_aarch64 || (strstr(arch, "arm") && !strstr(arch, "aarch64"));
    is_riscv = strstr(arch, "riscv") != NULL;
  }
  bool is_unix =
      !is_web && !is_windows &&
      (is_linux || is_macos || strcmp(host_os, "unknown") != 0);
  const struct {
    const char *name;
    bool value;
  } values[] = {
      {"linux", is_linux},
      {"LINUX", is_linux},
      {"IS_LINUX", is_linux},
      {"macos", is_macos},
      {"mac", is_macos},
      {"MACOS", is_macos},
      {"IS_MACOS", is_macos},
      {"windows", is_windows},
      {"IS_WINDOWS", is_windows},
      {"web", is_web},
      {"wasm", is_web},
      {"IS_WEB", is_web},
      {"unix", is_unix},
      {"posix", is_unix},
      {"UNIX", is_unix},
      {"IS_UNIX", is_unix},
      {"x86_64", is_x86_64},
      {"x64", is_x86_64},
      {"IS_X86_64", is_x86_64},
      {"x86", is_x86},
      {"IS_X86", is_x86},
      {"aarch64", is_aarch64},
      {"arm64", is_aarch64},
      {"IS_AARCH64", is_aarch64},
      {"arm", is_arm},
      {"IS_ARM", is_arm},
      {"riscv", is_riscv},
      {"IS_RISCV", is_riscv},
  };
  for (size_t i = 0; i < sizeof(values) / sizeof(values[0]); ++i) {
    if (strcmp(name, values[i].name) == 0) {
      *out = values[i].value;
      return true;
    }
  }
  return false;
}

/*
 * Evaluate the platform queries accepted in
 * comptime branch conditions.  This
 * deliberately recognizes only
 * zero-argument host queries: an arbitrary
 * call must remain unknown so extern
 * collection continues to inspect both
 * paths.
 */
static bool ny_native_target_platform_string(const ny_options *opt,
                                             const expr_t *e,
                                             const char **out) {
  if (!e || !out)
    return false;
  if (e->kind == NY_E_LITERAL && e->as.literal.kind == NY_LIT_STR) {
    *out = e->as.literal.as.s.data;
    return true;
  }
  if (e->kind != NY_E_CALL || !e->as.call.callee ||
      e->as.call.callee->kind != NY_E_IDENT || e->as.call.args.len != 0)
    return false;

  const char *name = e->as.call.callee->as.ident.name;
  if (!name)
    return false;
  bool value = false;
  if (strcmp(name, "__os_name") == 0 || strcmp(name, "os") == 0) {
    if (ny_native_target_platform_ident(opt, "windows", &value) && value)
      *out = "windows";
    else if (ny_native_target_platform_ident(opt, "macos", &value) && value)
      *out = "macos";
    else if (ny_native_target_platform_ident(opt, "linux", &value) && value)
      *out = "linux";
    else if (ny_native_target_platform_ident(opt, "web", &value) && value)
      *out = "web";
    else
      *out = ny_host_os_name();
    return true;
  }
  if (strcmp(name, "__arch_name") == 0 || strcmp(name, "arch") == 0) {
    if (ny_native_target_platform_ident(opt, "web", &value) && value)
      *out = "wasm32";
    else if (ny_native_target_platform_ident(opt, "x86_64", &value) && value)
      *out = "x86_64";
    else if (ny_native_target_platform_ident(opt, "aarch64", &value) && value)
      *out = "aarch64";
    else if (ny_native_target_platform_ident(opt, "riscv", &value) && value)
      *out = "riscv";
    else if (ny_native_target_platform_ident(opt, "x86", &value) && value)
      *out = "x86";
    else if (ny_native_target_platform_ident(opt, "arm", &value) && value)
      *out = "arm";
    else
      *out = ny_host_arch_name();
    return true;
  }
  return false;
}

bool nyr_target_eval_bool(const ny_options *opt, const expr_t *e, bool *out) {
  if (!e || !out)
    return false;
  switch (e->kind) {
  case NY_E_LITERAL:
    if (e->as.literal.kind == NY_LIT_BOOL) {
      *out = e->as.literal.as.b;
      return true;
    }
    if (e->as.literal.kind == NY_LIT_INT) {
      *out = e->as.literal.as.i != 0;
      return true;
    }
    return false;
  case NY_E_IDENT:
    return ny_native_target_platform_ident(opt, e->as.ident.name, out);
  case NY_E_CALL:
    if (e->as.call.callee && e->as.call.callee->kind == NY_E_IDENT &&
        e->as.call.callee->as.ident.name &&
        strcmp(e->as.call.callee->as.ident.name, "__main") == 0 &&
        e->as.call.args.len == 0) {
      *out = true;
      return true;
    }
    return false;
  case NY_E_UNARY: {
    bool v = false;
    if (!e->as.unary.op || strcmp(e->as.unary.op, "!") != 0 ||
        !nyr_target_eval_bool(opt, e->as.unary.right, &v))
      return false;
    *out = !v;
    return true;
  }
  case NY_E_LOGICAL: {
    bool l = false, r = false;
    if (!e->as.logical.op || !nyr_target_eval_bool(opt, e->as.logical.left, &l))
      return false;
    if (strcmp(e->as.logical.op, "&&") == 0) {
      if (!l) {
        *out = false;
        return true;
      }
      if (!nyr_target_eval_bool(opt, e->as.logical.right, &r))
        return false;
      *out = r;
      return true;
    }
    if (strcmp(e->as.logical.op, "||") == 0) {
      if (l) {
        *out = true;
        return true;
      }
      if (!nyr_target_eval_bool(opt, e->as.logical.right, &r))
        return false;
      *out = r;
      return true;
    }
    return false;
  }
  case NY_E_BINARY: {
    if (!e->as.binary.op || (strcmp(e->as.binary.op, "==") != 0 &&
                             strcmp(e->as.binary.op, "!=") != 0))
      return false;
    const char *left = NULL;
    const char *right = NULL;
    if (!ny_native_target_platform_string(opt, e->as.binary.left, &left) ||
        !ny_native_target_platform_string(opt, e->as.binary.right, &right))
      return false;
    bool equal = strcmp(left, right) == 0;
    *out = strcmp(e->as.binary.op, "==") == 0 ? equal : !equal;
    return true;
  }
  case NY_E_COMPTIME: {
    const stmt_t *body = e->as.comptime_expr.body;
    if (!body)
      return false;
    if (body->kind == NY_S_BLOCK && body->as.block.body.len == 1)
      body = body->as.block.body.data[0];
    if (!body)
      return false;
    if (body->kind == NY_S_RETURN)
      return nyr_target_eval_bool(opt, body->as.ret.value, out);
    if (body->kind == NY_S_EXPR)
      return nyr_target_eval_bool(opt, body->as.expr.expr, out);
    return false;
  }
  default:
    return false;
  }
}

static char *nyr_read_c_include(const char *path, bool is_std, void *userdata) {
  (void)userdata;
  char *src = path ? ny_read_file(path) : NULL;
  if (src || !is_std || !path)
    return src;
  /* Match the public header layout used by the LLVM FFI importer, even
   * when the compiler is invoked from another working directory. Apply the
   * same search to transitive angle-bracket includes. */
  char fullpath[4096];
  const char *root = ny_src_root();
  if (root && *root) {
    int n = snprintf(fullpath, sizeof(fullpath), "%s/src/include/%s", root,
                     path);
    if (n > 0 && (size_t)n < sizeof(fullpath)) {
      src = ny_read_file(fullpath);
      if (src)
        return src;
    }
  }
  static const char *const roots[] = {"/usr/local/include", "/usr/include",
#if defined(__x86_64__)
                                      "/usr/include/x86_64-linux-gnu",
#elif defined(__aarch64__)
                                      "/usr/include/aarch64-linux-gnu",
#elif defined(__i386__)
                                      "/usr/include/i386-linux-gnu",
#endif
                                      NULL};
  for (size_t i = 0; roots[i]; ++i) {
    int n = snprintf(fullpath, sizeof(fullpath), "%s/%s", roots[i], path);
    if (n > 0 && (size_t)n < sizeof(fullpath)) {
      src = ny_read_file(fullpath);
      if (src)
        return src;
    }
  }
  return NULL;
}

static bool nyr_wasm_classify_aggregate(const ny_parser_t *parser,
                                        const ny_ctype_t *type,
                                        ny_sysv_agg_class_t classes[2]) {
  if (!type || type->aggregate_size == 0)
    return false;
  classes[0] = NY_SYSV_AGG_NONE;
  classes[1] = NY_SYSV_AGG_NONE;
  if (type->aggregate_size > 8) {
    classes[0] = NY_SYSV_AGG_MEMORY;
    return true;
  }
  if (type->aggregate_fields != 1) {
    classes[0] = NY_SYSV_AGG_MEMORY;
    return true;
  }
  if (!ny_native_sysv_classify_aggregate(parser, type, classes))
    return false;
  return classes[1] == NY_SYSV_AGG_NONE &&
         (classes[0] == NY_SYSV_AGG_INTEGER || classes[0] == NY_SYSV_AGG_SSE);
}

static bool nyr_collect_extern(const stmt_t *s, ny_extern_table_t *t,
                               bool aapcs, const ny_options *opt, char *err,
                               size_t err_len) {
  if (!s)
    return true;
  if (s->kind == NY_S_EXTERN) {
    const char *ny_name = s->as.ext.name;
    const char *c_sym = s->as.ext.link_name ? s->as.ext.link_name : ny_name;
    unsigned pc = (unsigned)s->as.ext.params.len;
    if (!ny_extern_table_add(t, ny_name, c_sym, pc, false, 0, NULL, NULL, false,
                             false, false, NULL, NULL)) {
      if (err && err_len > 0)
        snprintf(err, err_len,
                 "NYIR extern: conflicting or "
                 "duplicate extern '%s' "
                 "(C symbol '%s' conflicts with "
                 "earlier declaration)",
                 ny_name, c_sym);
      ny_diag_error(s->tok,
                    "NYIR extern: conflicting or "
                    "duplicate extern '%s' "
                    "(C symbol '%s' conflicts with "
                    "earlier declaration)",
                    ny_name, c_sym);
      return false;
    }
    return true;
  }
  if (s->kind == NY_S_INCLUDE) {
    const char *prefix = s->as.inc.prefix;
    /* Top-level imports historically search system roots even for quoted
     * paths. Retain that fallback while sharing the transitive resolver. */
    char *src = nyr_read_c_include(s->as.inc.path, true, NULL);
    if (!src)
      return true;
    size_t srclen = strlen(src);
    ny_parser_t *parser = malloc(sizeof(*parser));
    if (!parser) {
      free(src);
      if (err && err_len > 0)
        snprintf(err, err_len,
                 "NYIR extern: out of "
                 "memory parsing #include");
      return false;
    }
    ny_parse_init(parser, src, srclen);
    parser->include_read = nyr_read_c_include;
    parser->source_file = s->as.inc.path;
    if (s->as.inc.path) {
      static char source_dir[4096];
      const char *slash = strrchr(s->as.inc.path, '/');
      if (slash) {
        size_t dlen = (size_t)(slash - s->as.inc.path);
        if (dlen < sizeof(source_dir)) {
          memcpy(source_dir, s->as.inc.path, dlen);
          source_dir[dlen] = '\0';
          parser->source_dir = source_dir;
        }
      }
    }
    ny_cdecl_t decl;
    for (;;) {
      const char *stall_pos = parser->tok.start;
      int rc = ny_parse_decl(parser, &decl);
      if (rc <= 0)
        break;
      if (decl.kind != NY_CDECL_FUNC)
        goto extern_next_decl;
      size_t nlen = decl.name.len;
      char cname[256];
      if (nlen >= sizeof(cname))
        nlen = sizeof(cname) - 1;
      memcpy(cname, decl.name.start, nlen);
      cname[nlen] = '\0';
      char ny_name[512];
      if (prefix && prefix[0]) {
        int nn = snprintf(ny_name, sizeof(ny_name), "%s.%s", prefix, cname);
        if (nn < 0 || (size_t)nn >= sizeof(ny_name))
          goto extern_next_decl;
      } else {
        size_t nn = nlen;
        if (nn >= sizeof(ny_name))
          nn = sizeof(ny_name) - 1;
        memcpy(ny_name, cname, nn);
        ny_name[nn] = '\0';
      }
      /*
       * Compute aggregate return size and
       * per-argument aggregate sizes
       */
      uint32_t ret_agg = 0;
      ny_sysv_agg_class_t ret_agg_classes[2] = {NY_SYSV_AGG_NONE,
                                                NY_SYSV_AGG_NONE};
      if (decl.type.kind == NY_CTYPE_STRUCT ||
          decl.type.kind == NY_CTYPE_UNION) {
        ret_agg = (uint32_t)decl.type.aggregate_size;
      } else if (decl.type.kind == NY_CTYPE_NAMED && decl.type.ptr_depth == 0) {
        /*
         * Named typedef that may be a
         * struct — aggregate_size if
         * present
         */
        ret_agg = (uint32_t)decl.type.aggregate_size;
      }
      bool wasm = opt && opt->native_backend == NY_NATIVE_BACKEND_WASM;
      if (ret_agg > 0 && !(wasm    ? nyr_wasm_classify_aggregate(
                                         parser, &decl.type, ret_agg_classes)
                           : aapcs ? ny_native_aapcs_classify_aggregate(
                                         parser, &decl.type, ret_agg_classes)
                                   : ny_native_sysv_classify_aggregate(
                                         parser, &decl.type, ret_agg_classes)))
        ret_agg_classes[0] = NY_SYSV_AGG_UNSUPPORTED;
      uint32_t arg_agg[NY_C_MAX_PARAMS] = {0};
      bool param_f64[NY_C_MAX_PARAMS] = {0};
      bool param_f32[NY_C_MAX_PARAMS] = {0};
      for (unsigned pi = 0; pi < decl.param_count && pi < NY_C_MAX_PARAMS;
           pi++) {
        const ny_ctype_t *pt = &decl.params[pi];
        param_f64[pi] = ny_native_c_type_is_f64(pt);
        param_f32[pi] = ny_native_c_type_is_f32(pt);
        if ((pt->kind == NY_CTYPE_STRUCT || pt->kind == NY_CTYPE_UNION) &&
            pt->ptr_depth == 0) {
          arg_agg[pi] = (uint32_t)pt->aggregate_size;
        } else if (pt->kind == NY_CTYPE_NAMED && pt->ptr_depth == 0) {
          arg_agg[pi] = (uint32_t)pt->aggregate_size;
        }
        if (arg_agg[pi] > 0) {
          ny_sysv_agg_class_t classes[2] = {NY_SYSV_AGG_NONE, NY_SYSV_AGG_NONE};
          if (arg_agg[pi] > NYIR_ARG_AGG_SIZE_MASK ||
              !(wasm ? nyr_wasm_classify_aggregate(parser, pt, classes)
                : aapcs
                    ? ny_native_aapcs_classify_aggregate(parser, pt, classes)
                    : ny_native_sysv_classify_aggregate(parser, pt, classes))) {
            classes[0] = NY_SYSV_AGG_UNSUPPORTED;
            classes[1] = NY_SYSV_AGG_NONE;
          }
          arg_agg[pi] = (arg_agg[pi] & NYIR_ARG_AGG_SIZE_MASK) |
                        ((uint32_t)classes[0] << NYIR_ARG_AGG_CLASS0_SHIFT) |
                        ((uint32_t)classes[1] << NYIR_ARG_AGG_CLASS1_SHIFT);
        }
      }
      char *ny_name_dup = ny_strdup(ny_name);
      char *c_sym = ny_strdup(cname);
      if (!ny_name_dup || !c_sym ||
          !ny_extern_table_add(
              t, ny_name_dup, c_sym, decl.param_count, true, ret_agg,
              ret_agg_classes, arg_agg, ny_native_c_type_is_f64(&decl.type),
              ny_native_c_type_is_f32(&decl.type),
              ny_native_c_type_is_signed_i64(&decl.type, parser->abi),
              param_f64, param_f32)) {
        free(ny_name_dup);
        free(c_sym);
        ny_parse_cleanup(parser);
        free(parser);
        free(src);
        if (err && err_len > 0)
          snprintf(err, err_len,
                   "NYIR extern: table "
                   "full from #include");
        return false;
      }
      if (!prefix || !prefix[0]) {
        char default_name[512];
        int nn = snprintf(default_name, sizeof(default_name), "c.%s", cname);
        char *default_name_dup = nn > 0 && (size_t)nn < sizeof(default_name)
                                     ? ny_strdup(default_name)
                                     : NULL;
        char *default_c_sym = ny_strdup(cname);
        if (!default_name_dup || !default_c_sym ||
            !ny_extern_table_add(
                t, default_name_dup, default_c_sym, decl.param_count, true,
                ret_agg, ret_agg_classes, arg_agg,
                ny_native_c_type_is_f64(&decl.type),
                ny_native_c_type_is_f32(&decl.type),
                ny_native_c_type_is_signed_i64(&decl.type, parser->abi),
                param_f64, param_f32)) {
          free(default_name_dup);
          free(default_c_sym);
          ny_parse_cleanup(parser);
          free(parser);
          free(src);
          if (err && err_len > 0)
            snprintf(err, err_len,
                     "NYIR extern: table full "
                     "from default C namespace");
          return false;
        }
      }
    extern_next_decl:
      if (parser->tok.kind != NY_CTOK_EOF && parser->tok.start == stall_pos)
        parser->tok = ny_lex_next(&parser->lx);
    }
    if (!ny_native_c_layout_collect_parser(&t->layouts, parser)) {
      ny_parse_cleanup(parser);
      free(parser);
      free(src);
      if (err && err_len > 0)
        snprintf(err, err_len,
                 "NYIR extern: C layout table "
                 "full or out of memory");
      return false;
    }
    for (unsigned i = 0; i < parser->define_count; ++i) {
      char *define_name = ny_native_c_token_dup(parser->define_names[i]);
      if (!define_name)
        continue;
      bool define_ok = ny_native_c_define_add(&t->defines, define_name,
                                              parser->define_values[i]);
      if (define_ok && prefix && prefix[0]) {
        char qualified[512];
        int n = snprintf(qualified, sizeof(qualified), "%s.%s", prefix,
                         define_name);
        define_ok = n > 0 && (size_t)n < sizeof(qualified) &&
                    ny_native_c_define_add(&t->defines, qualified,
                                           parser->define_values[i]);
      }
      if (define_ok && (!prefix || !prefix[0])) {
        char qualified[512];
        int n = snprintf(qualified, sizeof(qualified), "c.%s", define_name);
        define_ok = n > 0 && (size_t)n < sizeof(qualified) &&
                    ny_native_c_define_add(&t->defines, qualified,
                                           parser->define_values[i]);
      }
      free(define_name);
      if (!define_ok) {
        ny_parse_cleanup(parser);
        free(parser);
        free(src);
        if (err && err_len > 0)
          snprintf(err, err_len,
                   "NYIR extern: C define table "
                   "full or out of memory");
        return false;
      }
    }
    ny_parse_cleanup(parser);
    free(parser);
    free(src);
    return true;
  }
  /*
   * Recurse through container statements,
   * mirroring process_links().
   */
  if (s->kind == NY_S_MODULE) {
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      if (!nyr_collect_extern(s->as.module.body.data[i], t, aapcs, opt, err,
                              err_len))
        return false;
    return true;
  }
  if (s->kind == NY_S_BLOCK) {
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      if (!nyr_collect_extern(s->as.block.body.data[i], t, aapcs, opt, err,
                              err_len))
        return false;
    return true;
  }
  if (s->kind == NY_S_IF) {
    bool selected = false;
    if (s->as.iff.test && s->as.iff.test->kind == NY_E_COMPTIME &&
        nyr_target_eval_bool(opt, s->as.iff.test, &selected)) {
      const stmt_t *branch = selected ? s->as.iff.conseq : s->as.iff.alt;
      return !branch || nyr_collect_extern(branch, t, aapcs, opt, err, err_len);
    }
    if (s->as.iff.conseq &&
        !nyr_collect_extern(s->as.iff.conseq, t, aapcs, opt, err, err_len))
      return false;
    if (s->as.iff.alt &&
        !nyr_collect_extern(s->as.iff.alt, t, aapcs, opt, err, err_len))
      return false;
    return true;
  }
  if (s->kind == NY_S_WHILE) {
    if (s->as.whl.body &&
        !nyr_collect_extern(s->as.whl.body, t, aapcs, opt, err, err_len))
      return false;
    if (s->as.whl.update &&
        !nyr_collect_extern(s->as.whl.update, t, aapcs, opt, err, err_len))
      return false;
    if (s->as.whl.init &&
        !nyr_collect_extern(s->as.whl.init, t, aapcs, opt, err, err_len))
      return false;
    return true;
  }
  if (s->kind == NY_S_FOR) {
    if (s->as.fr.init &&
        !nyr_collect_extern(s->as.fr.init, t, aapcs, opt, err, err_len))
      return false;
    if (s->as.fr.body &&
        !nyr_collect_extern(s->as.fr.body, t, aapcs, opt, err, err_len))
      return false;
    if (s->as.fr.update &&
        !nyr_collect_extern(s->as.fr.update, t, aapcs, opt, err, err_len))
      return false;
    return true;
  }
  if (s->kind == NY_S_TRY) {
    if (s->as.tr.body &&
        !nyr_collect_extern(s->as.tr.body, t, aapcs, opt, err, err_len))
      return false;
    if (s->as.tr.handler &&
        !nyr_collect_extern(s->as.tr.handler, t, aapcs, opt, err, err_len))
      return false;
    return true;
  }
  if (s->kind == NY_S_DEFER) {
    if (s->as.de.body &&
        !nyr_collect_extern(s->as.de.body, t, aapcs, opt, err, err_len))
      return false;
    return true;
  }
  if (s->kind == NY_S_MATCH) {
    for (size_t i = 0; i < s->as.match.arms.len; ++i)
      if (s->as.match.arms.data[i].conseq &&
          !nyr_collect_extern(s->as.match.arms.data[i].conseq, t, aapcs, opt,
                              err, err_len))
        return false;
    if (s->as.match.default_conseq &&
        !nyr_collect_extern(s->as.match.default_conseq, t, aapcs, opt, err,
                            err_len))
      return false;
    return true;
  }
  return true;
}

static bool nyr_build_extern_table(const program_t *prog, ny_extern_table_t *t,
                                   bool aapcs, const ny_options *opt, char *err,
                                   size_t err_len) {
  if (!t)
    return false;
  ny_extern_table_init(t);
  if (!prog)
    return true;
  const bool emit_std_module =
      opt && opt->emit_module && strcmp(opt->emit_module, "std") == 0;
  for (size_t i = 0; i < prog->body.len; ++i) {
    const stmt_t *s = prog->body.data[i];
    /* Imported stdlib modules are
     * declarations, not source-level link
     * manifests for the current native
     * unit.  Walking every nested #include
     * in core.os here repeatedly reparses
     * the system headers and defeats the
     * reachable-function pruning below.
     * User/source-file includes remain
     * fully collected; runtime-backed
     * stdlib calls are represented by their
     * rt_* lowering symbols instead. */
    if (ny_native_stmt_is_stdlib(s) && !emit_std_module)
      continue;
    if (!nyr_collect_extern(s, t, aapcs, opt, err, err_len))
      return false;
  }
  return true;
}

/*
 * Per-pass oracle callback state.  The IR
 * layer calls this after every successful
 * verifier checkpoint while optimizing
 * rt_main.
 */
typedef struct {
  const ny_options *opt;
  nyr_func_t *rt_main;
  nyr_func_t *funcs;
  const char **names;
  size_t count;
} ny_native_oracle_ctx_t;

static bool ny_native_per_pass_oracle_cb(const nyr_func_t *f,
                                         const char *pass_name,
                                         void *userdata) {
  ny_native_oracle_ctx_t *ctx = (ny_native_oracle_ctx_t *)userdata;
  /* The callback is globally installed
   * while collected helper functions are
   * finalized too.  Only rt_main has the
   * program-result contract; comparing a
   * helper's return value against the
   * top-level expected result produces a
   * false failure at the first const-fold
   * checkpoint. */
  if (!ctx || !f || f != ctx->rt_main)
    return true;
  char err[512] = {0};
  bool ok = nyr_native_result_oracle_for_nir(
      (nyr_func_t *)f, ctx->funcs, ctx->names, ctx->count, ctx->opt,
      ny_pipeline_runtime_services_get(), err, sizeof(err));
  if (!ok) {
    fprintf(stderr,
            "native NYIR: per-pass oracle "
            "failed after %s: %s\n",
            pass_name ? pass_name : "pass",
            err[0] ? err : NY_NATIVE_UNKNOWN_ERR);
  }
  return ok;
}

typedef struct {
  const char **keys;
  size_t cap;
  size_t len;
  bool failed;
} nyr_sym_set_t;

static uint64_t nyr_sym_set_hash(const char *s) {
  uint64_t h = UINT64_C(14695981039346656037);
  for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
    h ^= (uint64_t)*p;
    h *= UINT64_C(1099511628211);
  }
  return h;
}

static bool nyr_sym_set_has(const nyr_sym_set_t *set, const char *s) {
  if (!set || !set->keys || !set->cap || !s || !*s)
    return false;
  size_t mask = set->cap - 1;
  size_t idx = (size_t)nyr_sym_set_hash(s) & mask;
  for (;;) {
    const char *k = set->keys[idx];
    if (!k)
      return false;
    if (strcmp(k, s) == 0)
      return true;
    idx = (idx + 1) & mask;
  }
}

static bool nyr_sym_set_add(nyr_sym_set_t *set, const char *s) {
  if (!set || set->failed || !s || !*s)
    return false;
  if (!set->keys || set->len >= set->cap / 2) {
    if (set->cap > SIZE_MAX / 2 / sizeof(*set->keys)) {
      set->failed = true;
      return false;
    }
    size_t ncap = set->cap ? set->cap * 2 : 512;
    const char **nkeys = calloc(ncap, sizeof(*nkeys));
    if (!nkeys) {
      set->failed = true;
      return false;
    }
    size_t mask = ncap - 1;
    for (size_t i = 0; i < set->cap; ++i) {
      if (!set->keys[i])
        continue;
      size_t idx = (size_t)nyr_sym_set_hash(set->keys[i]) & mask;
      while (nkeys[idx])
        idx = (idx + 1) & mask;
      nkeys[idx] = set->keys[i];
    }
    free(set->keys);
    set->keys = nkeys;
    set->cap = ncap;
  }
  size_t mask = set->cap - 1;
  size_t idx = (size_t)nyr_sym_set_hash(s) & mask;
  for (;;) {
    const char *k = set->keys[idx];
    if (!k) {
      set->keys[idx] = s;
      set->len++;
      return true;
    }
    if (strcmp(k, s) == 0)
      return false;
    idx = (idx + 1) & mask;
  }
}

static bool nyr_stdlib_init_call_pure_alloc(const char *sym) {
  if (!sym)
    return false;
  return strcmp(sym, "rt_dict_new_internal_raw") == 0 ||
         strcmp(sym, "rt_dict_new_raw") == 0 ||
         strcmp(sym, "rt_dict_set_raw") == 0 ||
         strcmp(sym, "rt_list_new_raw") == 0 ||
         strcmp(sym, "rt_list_new_sized") == 0 ||
         strcmp(sym, "rt_tbuf_new_raw") == 0 ||
         strcmp(sym, "rt_tbuf_new_typed_raw") == 0 ||
         strcmp(sym, "rt_cstr_to_str") == 0 ||
         strcmp(sym, "rt_cstr_concat") == 0;
}

/*
 * Drop stdlib mutable-global initializers from rt_main when no reachable
 * function and no user top-level code ever references the initialized global.
 * Eliminates ~15 startup heap allocations (unused info/type/math caches) in
 * minimal scripts without affecting any reachable stdlib state.
 */
static void nyr_prune_unused_stdlib_global_inits(
    nyr_builder_t *b, const nyr_func_t *reachable_funcs,
    size_t reachable_count) {
  if (!b || b->stdlib_init_spans_len == 0 || b->nyir.len == 0 ||
      ny_env_enabled("NYTRIX_KEEP_ALL_STDLIB_INITS"))
    return;
  const nyr_func_t *f = &b->nyir;
  /* Bail out conservatively if reflection touches the global table. */
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_CALL && f->data[i].symbol &&
        (strcmp(f->data[i].symbol, "rt_globals_get") == 0 ||
         strcmp(f->data[i].symbol, "rt_globals_set") == 0))
      return;
  }
  for (size_t fi = 0; fi < reachable_count; ++fi) {
    const nyr_func_t *rf = &reachable_funcs[fi];
    for (size_t i = 0; i < rf->len; ++i) {
      if (rf->data[i].op == NYIR_CALL && rf->data[i].symbol &&
          (strcmp(rf->data[i].symbol, "rt_globals_get") == 0 ||
           strcmp(rf->data[i].symbol, "rt_globals_set") == 0))
        return;
    }
  }
  size_t nspans = b->stdlib_init_spans_len;
  if (f->len > INT_MAX || nspans > INT_MAX ||
      f->len > SIZE_MAX / sizeof(int) ||
      (f->next_value > 0 && (size_t)f->next_value > SIZE_MAX / sizeof(int)))
    return;
  int *pc_span = malloc(f->len * sizeof(*pc_span));
  int *val_span =
      f->next_value > 0 ? malloc((size_t)f->next_value * sizeof(*val_span)) : NULL;
  bool *span_live = calloc(nspans, sizeof(*span_live));
  int *defs = f->next_value > 0 ? malloc((size_t)f->next_value * sizeof(*defs))
                                : NULL;
  if (!pc_span || !span_live ||
      (f->next_value > 0 && (!val_span || !defs))) {
    free(pc_span);
    free(val_span);
    free(span_live);
    free(defs);
    return;
  }
  for (size_t i = 0; i < f->len; ++i)
    pc_span[i] = -1;
  for (int v = 0; v < f->next_value; ++v) {
    val_span[v] = -1;
    defs[v] = -1;
  }
  for (size_t k = 0; k < nspans; ++k) {
    size_t beg = b->stdlib_init_spans[k].begin_pc;
    size_t end = b->stdlib_init_spans[k].end_pc;
    if (end > f->len)
      end = f->len;
    for (size_t pc = beg; pc < end; ++pc)
      pc_span[pc] = (int)k;
  }
  for (size_t i = 0; i < f->len; ++i) {
    int d = f->data[i].dst;
    if (d >= 0 && d < f->next_value) {
      defs[d] = (int)i;
      val_span[d] = pc_span[i];
    }
  }
  /* If any value defined inside span k is used outside span k, keep span k. */
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    int cur_s = pc_span[i];
    const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t oi = 0; oi < sizeof(ops) / sizeof(ops[0]); ++oi) {
      int v = ops[oi];
      if (v >= 0 && v < f->next_value && val_span[v] >= 0 &&
          val_span[v] != cur_s)
        span_live[val_span[v]] = true;
    }
    for (size_t oi = 0; oi < in->extra_args_len; ++oi) {
      int v = in->extra_args[oi];
      if (v >= 0 && v < f->next_value && val_span[v] >= 0 &&
          val_span[v] != cur_s)
        span_live[val_span[v]] = true;
    }
    for (size_t oi = 0; oi < in->phi_incoming_len; ++oi) {
      int v = in->phi_incoming[oi].value;
      if (v >= 0 && v < f->next_value && val_span[v] >= 0 &&
          val_span[v] != cur_s)
        span_live[val_span[v]] = true;
    }
  }
  nyr_sym_set_t live_syms = {0};
  for (size_t fi = 0; fi < reachable_count; ++fi) {
    const nyr_func_t *rf = &reachable_funcs[fi];
    for (size_t i = 0; i < rf->len; ++i)
      if (rf->data[i].op == NYIR_ADDR_SYMBOL && rf->data[i].symbol)
        (void)nyr_sym_set_add(&live_syms, rf->data[i].symbol);
  }
  for (size_t i = 0; i < f->len; ++i)
    if (pc_span[i] < 0 && f->data[i].op == NYIR_ADDR_SYMBOL &&
        f->data[i].symbol)
      (void)nyr_sym_set_add(&live_syms, f->data[i].symbol);

  /* Mark spans with unexpected side effects live, and propagate liveness. */
  for (size_t k = 0; k < nspans; ++k) {
    size_t beg = b->stdlib_init_spans[k].begin_pc;
    size_t end = b->stdlib_init_spans[k].end_pc;
    if (end > f->len)
      end = f->len;
    for (size_t pc = beg; pc < end && !span_live[k]; ++pc) {
      const nyr_inst_t *in = &f->data[pc];
      if (in->op == NYIR_CALL && !nyr_stdlib_init_call_pure_alloc(in->symbol)) {
        span_live[k] = true;
      } else if (in->op == NYIR_STORE_I64) {
        int a = in->a;
        const char *sym = NULL;
        if (a >= 0 && a < f->next_value && defs[a] >= 0 &&
            f->data[defs[a]].op == NYIR_ADDR_SYMBOL)
          sym = f->data[defs[a]].symbol;
        if (!sym)
          span_live[k] = true;
      }
    }
  }
  bool changed = true;
  while (changed && !live_syms.failed) {
    changed = false;
    for (size_t k = 0; k < nspans; ++k) {
      size_t beg = b->stdlib_init_spans[k].begin_pc;
      size_t end = b->stdlib_init_spans[k].end_pc;
      if (end > f->len)
        end = f->len;
      if (!span_live[k]) {
        for (size_t pc = beg; pc < end; ++pc) {
          const nyr_inst_t *in = &f->data[pc];
          if (in->op == NYIR_STORE_I64 && in->a >= 0 &&
              in->a < f->next_value && defs[in->a] >= 0 &&
              f->data[defs[in->a]].op == NYIR_ADDR_SYMBOL &&
              nyr_sym_set_has(&live_syms, f->data[defs[in->a]].symbol)) {
            span_live[k] = true;
            changed = true;
            break;
          }
        }
      }
      if (span_live[k]) {
        for (size_t pc = beg; pc < end; ++pc)
          if (f->data[pc].op == NYIR_ADDR_SYMBOL && f->data[pc].symbol &&
              nyr_sym_set_add(&live_syms, f->data[pc].symbol))
            changed = true;
      }
    }
  }
  /* An incomplete symbol set cannot prove an initializer dead. */
  bool any_pruned = false;
  for (size_t k = 0; !live_syms.failed && k < nspans; ++k) {
    if (span_live[k])
      continue;
    size_t beg = b->stdlib_init_spans[k].begin_pc;
    size_t end = b->stdlib_init_spans[k].end_pc;
    if (end > f->len)
      end = f->len;
    for (size_t pc = beg; pc < end; ++pc)
      nyr_inst_discard(&b->nyir.data[pc]);
    if (beg < end) {
      nyr_type_inc_touch(b, beg);
      any_pruned = true;
    }
  }
  free(live_syms.keys);
  free(pc_span);
  free(val_span);
  free(span_live);
  free(defs);
  if (any_pruned) {
    (void)nyr_compact(&b->nyir);
    b->type_inc_epoch = nyr_next_builder_epoch();
  }
}

/*
 * Lower the top-level program statements
 * into a finalized nyr_func_t for rt_main.
 * Returns true on success; caller must
 * nyr_ir_func_free(out).
 */
static bool nyr_build_rt_main(const program_t *prog, nyr_func_t *out,
                              const ny_extern_table_t *externs, char *err,
                              size_t err_len, int opt_level,
                              const ny_options *options,
                              nyr_builder_t *cache_owner,
                              const nyr_func_t *reachable_funcs,
                              size_t reachable_count) {
  if (!out)
    return false;
  const char *source_file = options ? options->input_file : NULL;
  /* Test runners and embedded callers can feed the root program through
   * stdin, leaving input_file unset.  In that case the first non-module
   * statement still carries the root file's source location; imported
   * module bodies are separate NY_S_MODULE nodes and must not establish the
   * main-file identity. */
  if (!source_file || !*source_file) {
    for (size_t i = 0; prog && i < prog->body.len; ++i) {
      const stmt_t *stmt = prog->body.data[i];
      if (stmt && stmt->kind != NY_S_MODULE && stmt->tok.filename &&
          *stmt->tok.filename) {
        source_file = stmt->tok.filename;
        break;
      }
    }
  }
  memset(out, 0, sizeof(*out));
  nyr_builder_t b = {.type_inc_epoch = nyr_next_builder_epoch(),
                     .last_value = -1,
                     .err = err,
                     .err_len = err_len,
                     .externs = externs,
                     .prog = prog,
                     .options = options,
                     .cache_owner = cache_owner,
                     .profile_name = "rt_main",
                     .current_fn_name = "rt_main",
                     .source_file = source_file,
                     .source_main_file = source_file,
                     .trace_instrumented = nyr_trace_requested(options),
                     .opt_level = opt_level};
  if (!nyr_emit_trace_enter(&b, "rt_main", NULL, 1)) {
    nyr_ir_func_free(&b.nyir);
    nyr_builder_dispose(&b);
    return false;
  }
  /*
   * `--heap=safe`: arm the guard-page heap as the program starts, so only
   * user allocations (not the compiler's own) go through it.
   */
  if (ny_env_enabled("NYTRIX_SAFE_HEAP_BUILD") &&
      nyr_emit_runtime_call(&b, "rt_safe_heap_arm", -1, -1, -1, 0,
                            NYIR_SCALAR_I64_RAW) < 0) {
    nyr_ir_func_free(&b.nyir);
    nyr_builder_dispose(&b);
    return false;
  }
  /*
   * Pre-collect global symbols referenced by reachable functions and non-stdlib
   * top-level code so nyr_lower_stdlib_module_globals skips lowering hundreds
   * of pure stdlib mutable-global initializers that would only be discarded
   * later by nyr_prune_unused_stdlib_global_inits.
   */
  nyr_sym_set_t pre_live = {0};
  bool use_pre_live = false;
  if (reachable_funcs && reachable_count > 0 &&
      (!options || !options->emit_module || !*options->emit_module) &&
      !ny_env_enabled("NYTRIX_KEEP_ALL_STDLIB_INITS")) {
    bool reflect_used = false;
    for (size_t fi = 0; fi < reachable_count && !reflect_used; ++fi) {
      const nyr_func_t *rf = &reachable_funcs[fi];
      for (size_t ii = 0; ii < rf->len; ++ii) {
        const nyr_inst_t *in = &rf->data[ii];
        if (in->op == NYIR_CALL && in->symbol &&
            (strcmp(in->symbol, "rt_globals_get") == 0 ||
             strcmp(in->symbol, "rt_globals_set") == 0)) {
          reflect_used = true;
          break;
        }
        if (in->op == NYIR_ADDR_SYMBOL && in->symbol)
          (void)nyr_sym_set_add(&pre_live, in->symbol);
      }
    }
    if (!reflect_used && !pre_live.failed) {
      use_pre_live = true;
      for (size_t i = 0; prog && i < prog->body.len && use_pre_live; ++i) {
        const stmt_t *ts = prog->body.data[i];
        if (!ts ||
            (ny_native_stmt_is_stdlib(ts) &&
             !(source_file && ts->tok.filename &&
               nyr_same_entry_source_file(ts->tok.filename, source_file))))
          continue;
        /* Collect all identifier/member names referenced by user top-level code
         * using a heap-growing iterative AST worklist. Abort conservatively on
         * asm, comptime/macro, or reflection calls. */
        size_t s_cap = 256, e_cap = 256, sp_s = 0, sp_e = 0;
        const stmt_t **stk_s = malloc(s_cap * sizeof(*stk_s));
        const expr_t **stk_e = malloc(e_cap * sizeof(*stk_e));
        if (!stk_s || !stk_e) {
          free(stk_s);
          free(stk_e);
          use_pre_live = false;
          break;
        }
#define NY_PL_PUSH_S(node)                                                     \
  do {                                                                         \
    const stmt_t *_ns = (node);                                                \
    if (_ns) {                                                                 \
      if (sp_s == s_cap) {                                                     \
        size_t _nc = s_cap * 2;                                                \
        const stmt_t **_nb = realloc(stk_s, _nc * sizeof(*stk_s));             \
        if (!_nb) {                                                            \
          use_pre_live = false;                                                \
          break;                                                               \
        }                                                                      \
        stk_s = _nb;                                                           \
        s_cap = _nc;                                                           \
      }                                                                        \
      stk_s[sp_s++] = _ns;                                                     \
    }                                                                          \
  } while (0)
#define NY_PL_PUSH_E(node)                                                     \
  do {                                                                         \
    const expr_t *_ne = (node);                                                \
    if (_ne) {                                                                 \
      if (sp_e == e_cap) {                                                     \
        size_t _nc = e_cap * 2;                                                \
        const expr_t **_nb = realloc(stk_e, _nc * sizeof(*stk_e));             \
        if (!_nb) {                                                            \
          use_pre_live = false;                                                \
          break;                                                               \
        }                                                                      \
        stk_e = _nb;                                                           \
        e_cap = _nc;                                                           \
      }                                                                        \
      stk_e[sp_e++] = _ne;                                                     \
    }                                                                          \
  } while (0)
        NY_PL_PUSH_S(ts);
        while ((sp_s || sp_e) && use_pre_live) {
          if (sp_s) {
            const stmt_t *cur = stk_s[--sp_s];
            if (!cur)
              continue;
            switch (cur->kind) {
            case NY_S_FUNC:
            case NY_S_EXTERN:
            case NY_S_USE:
            case NY_S_EXPORT:
            case NY_S_STRUCT:
            case NY_S_LAYOUT:
            case NY_S_IMPL:
            case NY_S_ENUM:
            case NY_S_LEMMA:
            case NY_S_TRAIT:
            case NY_S_LINK:
            case NY_S_DEFINE:
            case NY_S_MACRO:
            case NY_S_INCLUDE:
            case NY_S_OPERATOR:
            case NY_S_REFINE:
            case NY_S_LABEL:
            case NY_S_GOTO:
            case NY_S_BREAK:
            case NY_S_CONTINUE:
              break;
            case NY_S_MODULE:
              for (size_t j = 0; j < cur->as.module.body.len && use_pre_live; ++j)
                NY_PL_PUSH_S(cur->as.module.body.data[j]);
              break;
            case NY_S_BLOCK:
              for (size_t j = 0; j < cur->as.block.body.len && use_pre_live; ++j)
                NY_PL_PUSH_S(cur->as.block.body.data[j]);
              break;
            case NY_S_VAR:
              for (size_t j = 0; j < cur->as.var.names.len; ++j)
                if (cur->as.var.names.data[j])
                  (void)nyr_sym_set_add(&pre_live, cur->as.var.names.data[j]);
              for (size_t j = 0; j < cur->as.var.exprs.len && use_pre_live; ++j)
                NY_PL_PUSH_E(cur->as.var.exprs.data[j]);
              break;
            case NY_S_EXPR:
              NY_PL_PUSH_E(cur->as.expr.expr);
              break;
            case NY_S_RETURN:
              NY_PL_PUSH_E(cur->as.ret.value);
              break;
            case NY_S_IF:
              NY_PL_PUSH_S(cur->as.iff.init);
              NY_PL_PUSH_E(cur->as.iff.test);
              NY_PL_PUSH_S(cur->as.iff.conseq);
              NY_PL_PUSH_S(cur->as.iff.alt);
              break;
            case NY_S_GUARD:
              if (cur->as.guard.name)
                (void)nyr_sym_set_add(&pre_live, cur->as.guard.name);
              NY_PL_PUSH_E(cur->as.guard.value);
              NY_PL_PUSH_S(cur->as.guard.fallback);
              break;
            case NY_S_WHILE:
              NY_PL_PUSH_S(cur->as.whl.init);
              NY_PL_PUSH_E(cur->as.whl.test);
              NY_PL_PUSH_S(cur->as.whl.body);
              NY_PL_PUSH_S(cur->as.whl.update);
              break;
            case NY_S_FOR:
              NY_PL_PUSH_S(cur->as.fr.init);
              NY_PL_PUSH_E(cur->as.fr.cond);
              NY_PL_PUSH_E(cur->as.fr.iterable);
              NY_PL_PUSH_S(cur->as.fr.update);
              NY_PL_PUSH_S(cur->as.fr.body);
              break;
            case NY_S_TRY:
              NY_PL_PUSH_S(cur->as.tr.body);
              NY_PL_PUSH_S(cur->as.tr.handler);
              break;
            case NY_S_DEFER:
              NY_PL_PUSH_S(cur->as.de.body);
              break;
            case NY_S_AUG:
              NY_PL_PUSH_E(cur->as.aug.target);
              NY_PL_PUSH_E(cur->as.aug.rhs);
              break;
            case NY_S_MATCH:
              NY_PL_PUSH_E(cur->as.match.test);
              NY_PL_PUSH_S(cur->as.match.default_conseq);
              for (size_t j = 0; j < cur->as.match.arms.len && use_pre_live; ++j) {
                const match_arm_t *arm = &cur->as.match.arms.data[j];
                for (size_t k = 0; k < arm->patterns.len && use_pre_live; ++k)
                  NY_PL_PUSH_E(arm->patterns.data[k]);
                NY_PL_PUSH_E(arm->guard);
                NY_PL_PUSH_S(arm->conseq);
              }
              break;
            default:
              use_pre_live = false;
              break;
            }
          } else {
            const expr_t *e = stk_e[--sp_e];
            if (!e)
              continue;
            switch (e->kind) {
            case NY_E_LITERAL:
            case NY_E_INFERRED_MEMBER:
            case NY_E_EMBED:
              break;
            case NY_E_IDENT:
              if (e->as.ident.name) {
                if (strcmp(e->as.ident.name, "rt_globals_get") == 0 ||
                    strcmp(e->as.ident.name, "rt_globals_set") == 0) {
                  use_pre_live = false;
                  break;
                }
                (void)nyr_sym_set_add(&pre_live, e->as.ident.name);
              }
              break;
            case NY_E_MEMBER:
              if (e->as.member.name)
                (void)nyr_sym_set_add(&pre_live, e->as.member.name);
              NY_PL_PUSH_E(e->as.member.target);
              NY_PL_PUSH_E(e->as.member.computed_name);
              break;
            case NY_E_CALL:
              NY_PL_PUSH_E(e->as.call.callee);
              for (size_t j = 0; j < e->as.call.args.len && use_pre_live; ++j)
                NY_PL_PUSH_E(e->as.call.args.data[j].val);
              break;
            case NY_E_MEMCALL:
              if (e->as.memcall.name)
                (void)nyr_sym_set_add(&pre_live, e->as.memcall.name);
              NY_PL_PUSH_E(e->as.memcall.target);
              for (size_t j = 0; j < e->as.memcall.args.len && use_pre_live; ++j)
                NY_PL_PUSH_E(e->as.memcall.args.data[j].val);
              break;
            case NY_E_UNARY:
              NY_PL_PUSH_E(e->as.unary.right);
              break;
            case NY_E_BINARY:
              NY_PL_PUSH_E(e->as.binary.left);
              NY_PL_PUSH_E(e->as.binary.right);
              break;
            case NY_E_LOGICAL:
              NY_PL_PUSH_E(e->as.logical.left);
              NY_PL_PUSH_E(e->as.logical.right);
              break;
            case NY_E_TERNARY:
              NY_PL_PUSH_E(e->as.ternary.cond);
              NY_PL_PUSH_E(e->as.ternary.true_expr);
              NY_PL_PUSH_E(e->as.ternary.false_expr);
              break;
            case NY_E_LIST:
            case NY_E_TUPLE:
            case NY_E_SET:
              for (size_t j = 0; j < e->as.list_like.len && use_pre_live; ++j)
                NY_PL_PUSH_E(e->as.list_like.data[j]);
              break;
            case NY_E_DICT:
              for (size_t j = 0; j < e->as.dict.pairs.len && use_pre_live; ++j) {
                NY_PL_PUSH_E(e->as.dict.pairs.data[j].key);
                NY_PL_PUSH_E(e->as.dict.pairs.data[j].value);
              }
              break;
            case NY_E_INDEX:
              NY_PL_PUSH_E(e->as.index.target);
              NY_PL_PUSH_E(e->as.index.start);
              NY_PL_PUSH_E(e->as.index.stop);
              NY_PL_PUSH_E(e->as.index.step);
              break;
            case NY_E_PTR_TYPE:
              NY_PL_PUSH_E(e->as.ptr_type.target);
              break;
            case NY_E_DEREF:
              NY_PL_PUSH_E(e->as.deref.target);
              break;
            case NY_E_SIZEOF:
              NY_PL_PUSH_E(e->as.szof.target);
              break;
            case NY_E_TRY:
              NY_PL_PUSH_E(e->as.try_expr.target);
              break;
            case NY_E_FSTRING:
              for (size_t j = 0; j < e->as.fstring.parts.len && use_pre_live; ++j)
                if (e->as.fstring.parts.data[j].kind == NY_FSP_EXPR)
                  NY_PL_PUSH_E(e->as.fstring.parts.data[j].as.e);
              break;
            case NY_E_LAMBDA:
            case NY_E_FN:
              for (size_t j = 0; j < e->as.lambda.params.len && use_pre_live; ++j)
                NY_PL_PUSH_E(e->as.lambda.params.data[j].def);
              NY_PL_PUSH_S(e->as.lambda.body);
              break;
            case NY_E_MATCH:
              NY_PL_PUSH_E(e->as.match.test);
              NY_PL_PUSH_S(e->as.match.default_conseq);
              for (size_t j = 0; j < e->as.match.arms.len && use_pre_live; ++j) {
                const match_arm_t *arm = &e->as.match.arms.data[j];
                for (size_t k = 0; k < arm->patterns.len && use_pre_live; ++k)
                  NY_PL_PUSH_E(arm->patterns.data[k]);
                NY_PL_PUSH_E(arm->guard);
                NY_PL_PUSH_S(arm->conseq);
              }
              break;
            default:
              use_pre_live = false;
              break;
            }
          }
        }
#undef NY_PL_PUSH_S
#undef NY_PL_PUSH_E
        free(stk_s);
        free(stk_e);
      }
      if (pre_live.failed)
        use_pre_live = false;
    }
  }
  const char **prev_live_keys = g_rt_main_live_keys;
  size_t prev_live_cap = g_rt_main_live_cap;
  if (use_pre_live) {
    g_rt_main_live_keys = pre_live.keys;
    g_rt_main_live_cap = pre_live.cap;
  }
  const bool trace_lower = ny_dbg_verbosity() >= 5;
  const clock_t lower_started = trace_lower ? clock() : (clock_t)0;
  size_t user_stmt_count = 0;
  for (size_t i = 0; prog && i < prog->body.len; ++i) {
    const stmt_t *top_stmt = prog->body.data[i];
    if (trace_lower && top_stmt && !ny_native_stmt_is_stdlib(top_stmt))
      ++user_stmt_count;
    if (i + 2 < prog->body.len &&
        nyr_match_bounded_scalar_append(
            &b, prog->body.data[i], prog->body.data[i + 1],
            prog->body.data[i + 2], &(const char *){0}, &(const char *){0},
            &(const expr_t *){0}, &(const expr_t *){0})) {
      if (trace_lower) {
        for (size_t j = 1; j < 3; ++j) {
          const stmt_t *matched_stmt = prog->body.data[i + j];
          if (matched_stmt && !ny_native_stmt_is_stdlib(matched_stmt))
            ++user_stmt_count;
        }
      }
      if (!nyr_lower_bounded_scalar_append(&b, prog->body.data[i],
                                           prog->body.data[i + 1],
                                           prog->body.data[i + 2])) {
        g_rt_main_live_keys = prev_live_keys;
        g_rt_main_live_cap = prev_live_cap;
        free(pre_live.keys);
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
      i += 2;
      continue;
    }
    if (!nyr_lower_stmt(&b, prog->body.data[i])) {
      g_rt_main_live_keys = prev_live_keys;
      g_rt_main_live_cap = prev_live_cap;
      free(pre_live.keys);
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      return false;
    }
    if (b.emitted_return)
      break;
  }
  g_rt_main_live_keys = prev_live_keys;
  g_rt_main_live_cap = prev_live_cap;
  free(pre_live.keys);
  if (trace_lower) {
    double cpu_ms =
        1000.0 * (double)(clock() - lower_started) / (double)CLOCKS_PER_SEC;
    ny_dbg_heuristic_event(
        "native-lower",
        "function=rt_main source-stmts=%zu insts=%zu cpu_ms=%.3f",
        user_stmt_count, b.nyir.len, cpu_ms);
  }
  if (!b.emitted_return) {
    /*
     * A user-defined main is the documented
     * executable entrypoint: top-level
     * statements run first, then rt_main
     * calls main and returns its value.
     * Deciding on `last_value < 0` alone
     * let any trailing top-level statement
     * (including a plain `def`) suppress
     * the call, so main never ran.
     */
    const stmt_t *main_fn = NULL;
    for (size_t i = 0; prog && i < prog->body.len; ++i) {
      const stmt_t *s = prog->body.data[i];
      if (s && s->kind == NY_S_FUNC && s->as.fn.name &&
          strcmp(s->as.fn.name, "main") == 0) {
        main_fn = s;
        break;
      }
    }
    /* The implicit native entry has no source-level arguments.  A
     * parameterized main must only run through an explicit call in the
     * program; emitting a zero-argument call here gives its lowered ABI
     * an invalid arity (dynamic/list parameters expand to multiple words). */
    if (main_fn && main_fn->as.fn.params.len == 0) {
      int call_val = nyr_ir_emit(
          &b.nyir,
          (nyr_inst_t){.op = NYIR_CALL,
                       .dst = -1,
                       .a = -1,
                       .b = -1,
                       .c = -1,
                       .imm = 0,
                       .flags = 0,
                       .scalar_class =
                           main_fn->as.fn.return_semantic.resolved
                               ? ny_native_scalar_class_from_sem_rep(
                                     main_fn->as.fn.return_semantic.rep)
                               : NYIR_SCALAR_UNKNOWN,
                       .symbol = "main"});
      if (call_val < 0) {
        nyr_fail(&b, "native NYIR: failed to "
                     "emit call to main");
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
      b.last_value = call_val;
    } else if (b.last_value < 0) {
      /* A module-only compilation unit has
       * no executable expression.  It is
       * still a valid native artifact; make
       * its entry a no-op so incremental
       * provider modules can be compiled
       * independently. */
      b.last_value = nyr_emit_const(&b, 0);
      if (b.last_value < 0) {
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
    }
    int ret_val = b.last_value;
    /* The native result oracle calls
     * rt_main through a type-specific
     * harness and compares the raw IEEE
     * result bits. Preserve the top-level
     * floating ABI for that diagnostic
     * route; ordinary executables still
     * return an integer process status. */
    if (options && (options->native_result_oracle || options->emit_only) &&
        ret_val >= 0 && nyr_value_is_f64(&b, ret_val, 0))
      b.return_class = NYIR_SCALAR_F64;
    else if (options && (options->native_result_oracle || options->emit_only) &&
             ret_val >= 0 && nyr_value_is_f32(&b, ret_val, 0))
      b.return_class = NYIR_SCALAR_F32;
    /* Ordinary execution uses the script's
     * tail value as its status; keep that
     * conversion out of object-link
     * fixtures (which inspect the typed
     * return ABI) and the oracle route
     * (which compares the raw float bits).
     */
    if ((!options || (!options->native_result_oracle && !options->emit_only)) &&
        ret_val >= 0 && nyr_value_is_f64(&b, ret_val, 0)) {
      int as_int =
          nyr_emit_runtime_call(&b, "rt_f64_to_i64", ret_val, -1, -1, 1, 0);
      ret_val = as_int < 0 ? 0 : as_int;
    }
    if ((!options || (!options->native_result_oracle && !options->emit_only)) &&
        ret_val >= 0 &&
        nyr_value_scalar_class(&b, ret_val) == NYIR_SCALAR_I64_TAGGED) {
      ret_val = nyr_emit_runtime_call(&b, "rt_any_to_i64", ret_val, -1, -1, 1,
                                      NYIR_SCALAR_I64_RAW);
      if (ret_val < 0) {
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
    }
    /* The implicit `ny file` route matches the JIT: a script's tail value
     * is not its process status (explicit exit() still is). */
    if (options && options->run_default_native && ret_val >= 0) {
      ret_val = nyr_emit_const(&b, 0);
      if (ret_val < 0) {
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        return false;
      }
    }
    if (!nyr_emit_defers(&b, 0)) {
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      return false;
    }
    if (!nyr_emit_ret(&b, ret_val)) {
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      return false;
    }
  }
  if (!options || !options->emit_module || !*options->emit_module) {
    nyr_prune_unused_stdlib_global_inits(&b, reachable_funcs, reachable_count);
    if (!nyr_promote_private_entry_globals(&b.nyir)) {
      nyr_fail(&b, "failed to localize private entry globals");
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      return false;
    }
  }
  bool ok = nyr_finalize(&b, err, err_len);
  if (ok)
    *out = b.nyir;
  else
    nyr_ir_func_free(&b.nyir);
  nyr_builder_dispose(&b);
  return ok;
}

typedef struct {
  const char *filename;
  const char *name;
  const expr_t *init;
  bool occupied;
} ny_dynlist_global_init_entry_t;

typedef struct ny_reach_arena_chunk_t {
  struct ny_reach_arena_chunk_t *next;
  size_t used;
  size_t cap;
  char data[];
} ny_reach_arena_chunk_t;

typedef struct {
  uint32_t gen;
  uint32_t hash;
  const char *name;
  const expr_t *init;
  const char *param_type;
  const char *init_type;
  uint8_t init_type_valid;
} ny_scope_local_slot_t;

typedef struct {
  uint32_t gen;
  uint8_t kind; /* 0 = init expr_t*, 1 = untyped ident name */
  uint64_t hash;
  const void *key_ptr;
  const char *method;
  const stmt_t *res;
} ny_scope_attached_slot_t;

typedef struct ny_native_neg_slot_t {
  uint64_t hash;
  const char *scope_module;
  const char *scope_source;
  const char *name; /* arena-owned */
} ny_native_neg_slot_t;

typedef struct {
  uint64_t hash;
  const char *scope_module;
  const char *scope_source;
  const char *tok_source;
  const char *name; /* arena-owned */
  uint8_t flags;    /* bit0: is_closure_rep, bit1: scanning_global_init */
} ny_reach_ident_slot_t;

typedef struct {
  uint64_t hash;
  const char *scope_module;
  const char *scope_source;
  const char *target_source;
  const char *qualified; /* arena-owned */
  uint8_t result;
} ny_reach_qual_slot_t;

typedef struct {
  uint64_t hash;
  const char *scope_module;
  const char *tok_source;
  const char *path;   /* arena-owned */
  const char *member; /* AST-owned */
} ny_reach_minit_slot_t;

typedef struct {
  uint64_t hash;
  const char *scope_module;
  const char *tok_source;
  const char *mod_path; /* arena-owned */
  const stmt_t *mod;
} ny_reach_modwalk_slot_t;

typedef struct {
  const char *op;
  const stmt_t **impls;
  size_t len;
  size_t cap;
} ny_reach_op_bucket_t;

typedef struct {
  const program_t *prog;
  const ny_options *opt;
  const stmt_t **funcs;
  size_t count;
  size_t max_funcs;
  bool overflow;
  size_t *seen_fn_slots;
  size_t *seen_name_slots;
  size_t seen_slot_cap;
  const stmt_t *scope_fn;
  const stmt_t *query_scope;
  struct nyr_builder_impl_t *shared_cache;
  bool is_precompile;
  bool is_dynlist_prewarm;
  bool hot_closures_only;
  /* Open-addressed pointer set for visited global initializers. */
  const expr_t **scanned_global_init_slots;
  size_t scanned_global_init_cap;
  size_t scanned_global_init_len;
  size_t scanned_global_initializer_count;
  bool scanning_global_initializer;
  ny_dynlist_global_init_entry_t *dynlist_global_inits;
  size_t dynlist_global_inits_cap;
  const char *seen_fallback_ops[128];
  size_t seen_fallback_op_count;
  bool seen_value_fallback;
  /* Cached module name for the active worklist scope_fn. */
  const char *scope_module;
  const stmt_t *scope_module_fn;
  /* Generation-stamped per-scope_fn local table (name -> init, param_type, cached init_type). */
  const stmt_t *scope_locals_fn;
  ny_scope_local_slot_t *scope_local_slots;
  size_t scope_local_cap;
  size_t scope_local_len;
  uint32_t scope_local_gen;
  /* Generation-stamped per-scope_fn attached-method cache (shares scope_local_gen). */
  ny_scope_attached_slot_t *scope_attached_slots;
  size_t scope_attached_cap;
  size_t scope_attached_len;
  /* Open-addressed done-set of (scope_module, scope_source, name) keys already
   * fully processed by ny_native_add_reachable_fn (both positive and negative). */
  ny_native_neg_slot_t *neg_name_slots;
  size_t neg_name_cap;
  size_t neg_name_len;
  /* Per-collector caches for NY_E_IDENT, qualified calls, member global inits, module walks. */
  ny_reach_ident_slot_t *ident_done_slots;
  size_t ident_done_cap;
  size_t ident_done_len;
  ny_reach_qual_slot_t *qual_cache_slots;
  size_t qual_cache_cap;
  size_t qual_cache_len;
  ny_reach_minit_slot_t *minit_done_slots;
  size_t minit_done_cap;
  size_t minit_done_len;
  ny_reach_modwalk_slot_t *modwalk_slots;
  size_t modwalk_cap;
  size_t modwalk_len;
  /* Lazy operator-string -> declaring impls index. */
  ny_reach_op_bucket_t *op_buckets;
  size_t op_bucket_count;
  size_t op_bucket_cap;
  bool op_index_built;
  bool op_index_valid;
  /* Bump arena for copied cache key strings. */
  ny_reach_arena_chunk_t *arena;
} ny_native_fn_collector_t;

static const char *ny_reach_arena_strdup(ny_native_fn_collector_t *col,
                                         const char *s) {
  size_t len = strlen(s) + 1u;
  ny_reach_arena_chunk_t *c = col->arena;
  if (!c || c->cap - c->used < len) {
    size_t cap = len > 65536u ? len : 65536u;
    c = malloc(sizeof(*c) + cap);
    if (!c)
      return NULL;
    c->next = col->arena;
    c->used = 0;
    c->cap = cap;
    col->arena = c;
  }
  char *out = c->data + c->used;
  memcpy(out, s, len);
  c->used += len;
  return out;
}

static inline const char *
ny_native_collector_scope_module(ny_native_fn_collector_t *col) {
  if (!col || !col->scope_fn)
    return NULL;
  if (col->scope_module_fn != col->scope_fn) {
    col->scope_module_fn = col->scope_fn;
    col->scope_module = ny_native_fn_module(
        ny_native_fn_index_for(col->shared_cache), col->prog, col->scope_fn);
  }
  return col->scope_module;
}

static inline uint64_t ny_reach_hash_mix_ptr(uint64_t h, const void *p) {
  h ^= (uint64_t)(uintptr_t)p;
  return h * UINT64_C(1099511628211);
}

static inline uint64_t ny_reach_hash_mix_str(uint64_t h, const char *s) {
  for (const unsigned char *p = (const unsigned char *)s; *p; ++p)
    h = (h ^ *p) * UINT64_C(1099511628211);
  return h;
}

static uint64_t ny_native_neg_hash(const char *mod, const char *src,
                                   const char *name) {
  uint64_t h = UINT64_C(1469598103934665603);
  h = ny_reach_hash_mix_ptr(h, mod);
  h = ny_reach_hash_mix_ptr(h, src);
  h = ny_reach_hash_mix_str(h, name);
  return h ? h : 1u;
}

static bool ny_native_neg_has(ny_native_fn_collector_t *col, const char *mod,
                              const char *src, const char *name,
                              uint64_t *hash_out) {
  uint64_t h = ny_native_neg_hash(mod, src, name);
  if (hash_out)
    *hash_out = h;
  if (!col || !col->neg_name_slots || !col->neg_name_cap)
    return false;
  size_t mask = col->neg_name_cap - 1u;
  size_t pos = (size_t)h & mask;
  for (; col->neg_name_slots[pos].hash; pos = (pos + 1u) & mask) {
    const ny_native_neg_slot_t *s = &col->neg_name_slots[pos];
    if (s->hash == h && s->scope_module == mod && s->scope_source == src &&
        strcmp(s->name, name) == 0)
      return true;
  }
  return false;
}

static void ny_native_neg_put(ny_native_fn_collector_t *col, const char *mod,
                              const char *src, const char *name, uint64_t h) {
  if (!col || !name || !*name || col->overflow)
    return;
  if ((col->neg_name_len + 1u) * 10u >= col->neg_name_cap * 7u) {
    size_t cap = col->neg_name_cap ? col->neg_name_cap * 2u : 8192u;
    ny_native_neg_slot_t *t = calloc(cap, sizeof(*t));
    if (!t)
      return;
    size_t mask = cap - 1u;
    for (size_t i = 0; i < col->neg_name_cap; ++i) {
      if (!col->neg_name_slots[i].hash)
        continue;
      size_t pos = (size_t)col->neg_name_slots[i].hash & mask;
      while (t[pos].hash)
        pos = (pos + 1u) & mask;
      t[pos] = col->neg_name_slots[i];
    }
    free(col->neg_name_slots);
    col->neg_name_slots = t;
    col->neg_name_cap = cap;
  }
  size_t mask = col->neg_name_cap - 1u;
  size_t pos = (size_t)h & mask;
  for (; col->neg_name_slots[pos].hash; pos = (pos + 1u) & mask) {
    const ny_native_neg_slot_t *s = &col->neg_name_slots[pos];
    if (s->hash == h && s->scope_module == mod && s->scope_source == src &&
        strcmp(s->name, name) == 0)
      return;
  }
  const char *dup = ny_reach_arena_strdup(col, name);
  if (!dup)
    return;
  col->neg_name_slots[pos] = (ny_native_neg_slot_t){
      .hash = h, .scope_module = mod, .scope_source = src, .name = dup};
  col->neg_name_len++;
}

static bool ny_native_mark_global_initializer(ny_native_fn_collector_t *col,
                                              const expr_t *init) {
  if (!init || col->overflow)
    return false;
  if ((col->scanned_global_init_len + 1u) * 10u >=
      col->scanned_global_init_cap * 7u) {
    size_t cap =
        col->scanned_global_init_cap ? col->scanned_global_init_cap * 2u : 512u;
    const expr_t **t = calloc(cap, sizeof(*t));
    if (!t) {
      col->overflow = true;
      return false;
    }
    size_t mask = cap - 1u;
    for (size_t i = 0; i < col->scanned_global_init_cap; ++i) {
      const expr_t *p = col->scanned_global_init_slots[i];
      if (!p)
        continue;
      size_t pos = (size_t)(((uint64_t)(uintptr_t)p *
                             UINT64_C(0x9E3779B97F4A7C15)) >>
                            32) &
                   mask;
      while (t[pos])
        pos = (pos + 1u) & mask;
      t[pos] = p;
    }
    free(col->scanned_global_init_slots);
    col->scanned_global_init_slots = t;
    col->scanned_global_init_cap = cap;
  }
  size_t mask = col->scanned_global_init_cap - 1u;
  size_t pos =
      (size_t)(((uint64_t)(uintptr_t)init * UINT64_C(0x9E3779B97F4A7C15)) >>
               32) &
      mask;
  while (col->scanned_global_init_slots[pos]) {
    if (col->scanned_global_init_slots[pos] == init)
      return false;
    pos = (pos + 1u) & mask;
  }
  col->scanned_global_init_slots[pos] = init;
  col->scanned_global_init_len++;
  col->scanned_global_initializer_count++;
  return true;
}

static void ny_native_collector_free_extras(ny_native_fn_collector_t *col) {
  if (!col)
    return;
  free(col->scanned_global_init_slots);
  col->scanned_global_init_slots = NULL;
  col->scanned_global_init_cap = 0;
  col->scanned_global_init_len = 0;
  free(col->scope_local_slots);
  col->scope_local_slots = NULL;
  col->scope_local_cap = 0;
  col->scope_local_len = 0;
  col->scope_locals_fn = NULL;
  free(col->scope_attached_slots);
  col->scope_attached_slots = NULL;
  col->scope_attached_cap = 0;
  col->scope_attached_len = 0;
  free(col->neg_name_slots);
  col->neg_name_slots = NULL;
  col->neg_name_cap = 0;
  col->neg_name_len = 0;
  free(col->ident_done_slots);
  col->ident_done_slots = NULL;
  col->ident_done_cap = 0;
  col->ident_done_len = 0;
  free(col->qual_cache_slots);
  col->qual_cache_slots = NULL;
  col->qual_cache_cap = 0;
  col->qual_cache_len = 0;
  free(col->minit_done_slots);
  col->minit_done_slots = NULL;
  col->minit_done_cap = 0;
  col->minit_done_len = 0;
  free(col->modwalk_slots);
  col->modwalk_slots = NULL;
  col->modwalk_cap = 0;
  col->modwalk_len = 0;
  for (size_t i = 0; i < col->op_bucket_count; ++i)
    free(col->op_buckets[i].impls);
  free(col->op_buckets);
  col->op_buckets = NULL;
  col->op_bucket_count = 0;
  col->op_bucket_cap = 0;
  col->op_index_built = false;
  col->op_index_valid = false;
  for (ny_reach_arena_chunk_t *c = col->arena; c;) {
    ny_reach_arena_chunk_t *next = c->next;
    free(c);
    c = next;
  }
  col->arena = NULL;
}

static bool ny_native_collector_index_init(ny_native_fn_collector_t *col) {
  if (!col || col->seen_slot_cap)
    return col && col->seen_slot_cap;
  if (col->max_funcs == 0 || col->max_funcs > SIZE_MAX / 2)
    return false;
  size_t capacity = 64;
  while (capacity < col->max_funcs * 2) {
    if (capacity > SIZE_MAX / 2)
      return false;
    capacity *= 2;
  }
  if (capacity > SIZE_MAX / sizeof(*col->seen_fn_slots))
    return false;
  size_t *fn_slots = calloc(capacity, sizeof(*fn_slots));
  size_t *name_slots = calloc(capacity, sizeof(*name_slots));
  if (!fn_slots || !name_slots) {
    free(fn_slots);
    free(name_slots);
    return false;
  }
  col->seen_fn_slots = fn_slots;
  col->seen_name_slots = name_slots;
  col->seen_slot_cap = capacity;
  return true;
}

static size_t ny_native_collector_fn_slot(const stmt_t *fn, size_t mask) {
  uintptr_t p = (uintptr_t)fn;
  uint64_t h = (uint64_t)p * UINT64_C(0x9E3779B97F4A7C15);
  return (size_t)((h >> 32) & mask);
}

static size_t ny_native_collector_name_slot(const char *name, size_t mask) {
  uint32_t h = 2166136261u;
  h = ny_fnv1a32_str(h, name);
  return (size_t)h & mask;
}

static bool ny_native_collector_has_fn(const ny_native_fn_collector_t *col,
                                       const stmt_t *fn) {
  if (!col || !col->seen_fn_slots || !fn)
    return false;
  size_t mask = col->seen_slot_cap - 1;
  size_t slot = ny_native_collector_fn_slot(fn, mask);
  while (col->seen_fn_slots[slot]) {
    size_t index = col->seen_fn_slots[slot] - 1;
    if (col->funcs[index] == fn)
      return true;
    slot = (slot + 1) & mask;
  }
  return false;
}

static void ny_native_collector_record_fn(ny_native_fn_collector_t *col,
                                          const stmt_t *fn, size_t index) {
  if (!col || !col->seen_fn_slots || !fn)
    return;
  size_t mask = col->seen_slot_cap - 1;
  size_t slot = ny_native_collector_fn_slot(fn, mask);
  while (col->seen_fn_slots[slot])
    slot = (slot + 1) & mask;
  col->seen_fn_slots[slot] = index + 1;
}

static bool ny_native_collector_has_name(const ny_native_fn_collector_t *col,
                                         const char *name) {
  if (!col || !col->seen_name_slots || !name)
    return false;
  size_t mask = col->seen_slot_cap - 1;
  size_t slot = ny_native_collector_name_slot(name, mask);
  while (col->seen_name_slots[slot]) {
    size_t index = col->seen_name_slots[slot] - 1;
    const stmt_t *fn = col->funcs[index];
    if (fn && fn->as.fn.name && strcmp(fn->as.fn.name, name) == 0)
      return true;
    slot = (slot + 1) & mask;
  }
  return false;
}

static void ny_native_collector_record_name(ny_native_fn_collector_t *col,
                                            const char *name, size_t index) {
  if (!col || !col->seen_name_slots || !name)
    return;
  size_t mask = col->seen_slot_cap - 1;
  size_t slot = ny_native_collector_name_slot(name, mask);
  while (col->seen_name_slots[slot])
    slot = (slot + 1) & mask;
  col->seen_name_slots[slot] = index + 1;
}

static void ny_native_collector_add_fn(ny_native_fn_collector_t *col,
                                       const stmt_t *fn) {
  if (!col || !col->funcs || col->max_funcs == 0 || !fn ||
      fn->kind != NY_S_FUNC || !fn->as.fn.name)
    return;
  if (col->hot_closures_only &&
      (!col->shared_cache ||
       !ny_native_lambda_find_name(
           ny_native_lambda_cache_for(col->shared_cache), fn->as.fn.name)))
    return;
  if (ny_native_collector_index_init(col) &&
      ny_native_collector_has_fn(col, fn))
    return;
  for (size_t i = 0; !col->seen_fn_slots && i < col->count; ++i)
    if (col->funcs[i] == fn)
      return;
  if (col->count < col->max_funcs) {
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_ADDS"))
      ny_trace_line("NATIVE_REACHABLE_ADDS", "native-reach-add %s -> %s",
                    col->scope_fn && col->scope_fn->as.fn.name
                        ? col->scope_fn->as.fn.name
                        : "<entry-roots>",
                    fn->as.fn.name);
    size_t index = col->count++;
    col->funcs[index] = fn;
    ny_native_collector_record_fn(col, fn, index);
    ny_native_collector_record_name(col, fn->as.fn.name, index);
  } else
    col->overflow = true;
}

/* An emitted module's exports and attached methods are roots even when no
 * entry-point expression calls them. Private helpers are added transitively
 * from those roots, so consumers get the full callable API without compiling
 * every unreachable implementation detail or self-test. */
static bool ny_native_emit_module_matches(const char *wanted,
                                          const char *module) {
  if (!wanted || !*wanted || !module || !*module)
    return false;
  if (strcmp(wanted, module) == 0)
    return true;
  if ((strcmp(wanted, "std") == 0 || strcmp(wanted, "lib") == 0) &&
      strncmp(module, wanted, strlen(wanted)) == 0 &&
      module[strlen(wanted)] == '.')
    return true;
  if (strcmp(wanted, "core") == 0 && strncmp(module, "core.", 5) == 0)
    return true;
  return false;
}

static bool ny_native_module_exports_function(const stmt_t *module,
                                              const stmt_t *fn) {
  if (!module || module->kind != NY_S_MODULE || !fn || fn->kind != NY_S_FUNC ||
      !fn->as.fn.name)
    return false;
  /* A module without an export list exposes its declarations, just as
   * ordinary imports do. These functions must survive library emission even
   * when no other library function happens to call them. */
  if (module->as.module.export_all || !module_has_export_list(module))
    return true;
  const char *leaf = ny_name_leaf(fn->as.fn.name);
  if (!leaf)
    return false;
  for (size_t i = 0; i < module->as.module.body.len; ++i) {
    const stmt_t *stmt = module->as.module.body.data[i];
    if (!stmt || stmt->kind != NY_S_EXPORT || stmt->as.exprt.is_internal)
      continue;
    for (size_t j = 0; j < stmt->as.exprt.names.len; ++j)
      if (stmt->as.exprt.names.data[j] &&
          strcmp(stmt->as.exprt.names.data[j], leaf) == 0)
        return true;
  }
  return false;
}

static void ny_native_seed_module_functions(ny_native_fn_collector_t *col,
                                            const stmt_t *module,
                                            const stmt_t *stmt,
                                            unsigned depth) {
  if (!col || !module || !stmt || depth > 64)
    return;
  switch (stmt->kind) {
  case NY_S_FUNC:
    if (ny_native_module_exports_function(module, stmt))
      ny_native_collector_add_fn(col, stmt);
    return;
  case NY_S_MODULE:
    return;
  case NY_S_BLOCK:
    for (size_t i = 0; i < stmt->as.block.body.len; ++i)
      ny_native_seed_module_functions(col, module, stmt->as.block.body.data[i],
                                      depth + 1);
    return;
  case NY_S_IF: {
    bool selected = false;
    if (stmt->as.iff.test &&
        nyr_target_eval_bool(col->opt, stmt->as.iff.test, &selected)) {
      ny_native_seed_module_functions(
          col, module, selected ? stmt->as.iff.conseq : stmt->as.iff.alt,
          depth + 1);
    } else {
      ny_native_seed_module_functions(col, module, stmt->as.iff.conseq,
                                      depth + 1);
      ny_native_seed_module_functions(col, module, stmt->as.iff.alt, depth + 1);
    }
    return;
  }
  default:
    return;
  }
}

static void ny_native_seed_module_methods(ny_native_fn_collector_t *col,
                                          const stmt_t *stmt, unsigned depth) {
  if (!stmt || depth > 64)
    return;
  const ny_stmt_list *methods = NULL;
  switch (stmt->kind) {
  case NY_S_IMPL:
    methods = &stmt->as.impl.methods;
    break;
  case NY_S_LAYOUT:
    methods = &stmt->as.layout.methods;
    break;
  case NY_S_STRUCT:
    methods = &stmt->as.struc.methods;
    break;
  case NY_S_MODULE:
    for (size_t i = 0; i < stmt->as.module.body.len; ++i)
      ny_native_seed_module_methods(col, stmt->as.module.body.data[i],
                                    depth + 1);
    return;
  case NY_S_BLOCK:
    for (size_t i = 0; i < stmt->as.block.body.len; ++i)
      ny_native_seed_module_methods(col, stmt->as.block.body.data[i],
                                    depth + 1);
    return;
  case NY_S_IF: {
    bool selected = false;
    if (stmt->as.iff.test &&
        nyr_target_eval_bool(col->opt, stmt->as.iff.test, &selected)) {
      ny_native_seed_module_methods(
          col, selected ? stmt->as.iff.conseq : stmt->as.iff.alt, depth + 1);
    } else {
      ny_native_seed_module_methods(col, stmt->as.iff.conseq, depth + 1);
      ny_native_seed_module_methods(col, stmt->as.iff.alt, depth + 1);
    }
    return;
  }
  default:
    return;
  }
  for (size_t i = 0; methods && i < methods->len; ++i)
    ny_native_collector_add_fn(col, methods->data[i]);
}

static void ny_native_seed_emitted_module(const program_t *prog,
                                          const ny_options *opt,
                                          ny_native_fn_collector_t *col) {
  if (!prog || !opt || !opt->emit_module || !*opt->emit_module || !col)
    return;
  ny_native_fn_index_t *index = ny_native_fn_index_for(col->shared_cache);
  for (size_t mi = 0; mi < index->modules.count; ++mi) {
    const stmt_t *module_stmt = index->modules.modules[mi];
    const char *module = module_stmt && module_stmt->kind == NY_S_MODULE
                             ? module_stmt->as.module.name
                             : NULL;
    bool stdlib_module = module_stmt && module_stmt->kind == NY_S_MODULE &&
                         ny_is_stdlib_tok(module_stmt->tok);
    bool emit_stdlib_module = stdlib_module && opt->emit_module &&
                              (strcmp(opt->emit_module, "std") == 0 ||
                               strcmp(opt->emit_module, "lib") == 0);
    if (!emit_stdlib_module &&
        !ny_native_emit_module_matches(opt->emit_module, module))
      continue;
    for (size_t si = 0; si < module_stmt->as.module.body.len; ++si)
      ny_native_seed_module_functions(col, module_stmt,
                                      module_stmt->as.module.body.data[si], 0);
    ny_native_seed_module_methods(col, module_stmt, 0);
  }
}

static const char *ny_native_emitted_fn_name(ny_native_fn_index_t *index,
                                             const program_t *prog,
                                             const ny_options *opt,
                                             const stmt_t *fn) {
  if (!fn || !fn->as.fn.name)
    return fn && fn->as.fn.name ? fn->as.fn.name : "<fn>";
  /* Calls to declarations inside a module use their canonical module name,
   * including private helpers and impl methods.  Always emit the definition
   * under that same name; previously only --emit-module builds prefixed
   * names, leaving ordinary native builds with unresolved calls such as
   * `core.os.parallel._normalize_parallel_mode` and
   * `core.math.big.bigint.ne`. */
  (void)opt;
  const char *module = ny_native_fn_module(index, prog, fn);
  size_t module_len = module ? strlen(module) : 0;
  size_t fn_len = strlen(fn->as.fn.name);
  if (!module || !*module ||
      (fn_len > module_len &&
       strncmp(fn->as.fn.name, module, module_len) == 0 &&
       fn->as.fn.name[module_len] == '.'))
    return fn->as.fn.name;
  static char names[4096][1024];
  static size_t next_name;
  char *out = names[next_name++ % 4096];
  int n = snprintf(out, 1024, "%s.%s", module, fn->as.fn.name);
  return n > 0 && n < 1024 ? out : fn->as.fn.name;
}
static const expr_t *
nyr_find_var_init_in_stmt(const stmt_t *s, const char *name, unsigned depth) {
  if (!s || !name || !*name || depth > 32)
    return NULL;
  switch (s->kind) {
  case NY_S_VAR:
    for (size_t i = 0; i < s->as.var.names.len; ++i)
      if (s->as.var.names.data[i] &&
          strcmp(s->as.var.names.data[i], name) == 0 && i < s->as.var.exprs.len)
        return s->as.var.exprs.data[i];
    return NULL;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i) {
      const expr_t *found =
          nyr_find_var_init_in_stmt(s->as.block.body.data[i], name, depth + 1);
      if (found)
        return found;
    }
    return NULL;
  case NY_S_MODULE:
    for (size_t i = 0; i < s->as.module.body.len; ++i) {
      const expr_t *found =
          nyr_find_var_init_in_stmt(s->as.module.body.data[i], name, depth + 1);
      if (found)
        return found;
    }
    return NULL;
  case NY_S_FUNC:
    return nyr_find_var_init_in_stmt(s->as.fn.body, name, depth + 1);
  case NY_S_IF: {
    const expr_t *found =
        nyr_find_var_init_in_stmt(s->as.iff.conseq, name, depth + 1);
    return found ? found
                 : nyr_find_var_init_in_stmt(s->as.iff.alt, name, depth + 1);
  }
  case NY_S_WHILE:
    return nyr_find_var_init_in_stmt(s->as.whl.body, name, depth + 1);
  case NY_S_FOR:
    return nyr_find_var_init_in_stmt(s->as.fr.body, name, depth + 1);
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len; ++i) {
      const expr_t *found = nyr_find_var_init_in_stmt(
          s->as.match.arms.data[i].conseq, name, depth + 1);
      if (found)
        return found;
    }
    return nyr_find_var_init_in_stmt(s->as.match.default_conseq, name,
                                     depth + 1);
  default:
    return NULL;
  }
}

static void ny_native_scope_locals_put_ex(ny_native_fn_collector_t *col,
                                          const char *name, const expr_t *init,
                                          const char *param_type) {
  if (!col || !name || !*name)
    return;
  if ((col->scope_local_len + 1u) * 10u >= col->scope_local_cap * 7u) {
    size_t cap = col->scope_local_cap ? col->scope_local_cap * 2u : 64u;
    ny_scope_local_slot_t *t = calloc(cap, sizeof(*t));
    if (!t)
      return;
    size_t mask = cap - 1u;
    uint32_t gen = col->scope_local_gen;
    for (size_t i = 0; i < col->scope_local_cap; ++i) {
      if (col->scope_local_slots[i].gen != gen)
        continue;
      size_t pos = (size_t)col->scope_local_slots[i].hash & mask;
      while (t[pos].gen == gen)
        pos = (pos + 1u) & mask;
      t[pos] = col->scope_local_slots[i];
    }
    free(col->scope_local_slots);
    col->scope_local_slots = t;
    col->scope_local_cap = cap;
  }
  uint32_t h = ny_fnv1a32_str(2166136261u, name);
  uint32_t gen = col->scope_local_gen;
  size_t mask = col->scope_local_cap - 1u;
  size_t pos = (size_t)h & mask;
  while (col->scope_local_slots[pos].gen == gen) {
    ny_scope_local_slot_t *s = &col->scope_local_slots[pos];
    if (s->name == name || (s->hash == h && strcmp(s->name, name) == 0)) {
      if (!s->init && init)
        s->init = init;
      if (!s->param_type && param_type && *param_type)
        s->param_type = param_type;
      return;
    }
    pos = (pos + 1u) & mask;
  }
  col->scope_local_slots[pos] = (ny_scope_local_slot_t){
      .gen = gen,
      .hash = h,
      .name = name,
      .init = init,
      .param_type = (param_type && *param_type) ? param_type : NULL,
      .init_type = NULL,
      .init_type_valid = 0};
  col->scope_local_len++;
}

static void ny_native_scope_locals_collect_stmt(ny_native_fn_collector_t *col,
                                                const stmt_t *s, int depth) {
  if (!s || depth > 32)
    return;
  switch (s->kind) {
  case NY_S_VAR:
    for (size_t i = 0; i < s->as.var.names.len; ++i) {
      const char *nm = s->as.var.names.data[i];
      const expr_t *init =
          i < s->as.var.exprs.len ? s->as.var.exprs.data[i] : NULL;
      if (nm && init)
        ny_native_scope_locals_put_ex(col, nm, init, NULL);
    }
    return;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      ny_native_scope_locals_collect_stmt(col, s->as.block.body.data[i],
                                          depth + 1);
    return;
  case NY_S_MODULE:
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_native_scope_locals_collect_stmt(col, s->as.module.body.data[i],
                                          depth + 1);
    return;
  case NY_S_FUNC:
    ny_native_scope_locals_collect_stmt(col, s->as.fn.body, depth + 1);
    return;
  case NY_S_IF:
    ny_native_scope_locals_collect_stmt(col, s->as.iff.conseq, depth + 1);
    ny_native_scope_locals_collect_stmt(col, s->as.iff.alt, depth + 1);
    return;
  case NY_S_WHILE:
    ny_native_scope_locals_collect_stmt(col, s->as.whl.body, depth + 1);
    return;
  case NY_S_FOR:
    ny_native_scope_locals_collect_stmt(col, s->as.fr.body, depth + 1);
    return;
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len; ++i)
      ny_native_scope_locals_collect_stmt(col, s->as.match.arms.data[i].conseq,
                                          depth + 1);
    ny_native_scope_locals_collect_stmt(col, s->as.match.default_conseq,
                                        depth + 1);
    return;
  default:
    return;
  }
}

static void ny_native_scope_locals_ensure(ny_native_fn_collector_t *col) {
  if (!col || !col->scope_fn || col->scope_locals_fn == col->scope_fn)
    return;
  col->scope_locals_fn = col->scope_fn;
  col->scope_local_len = 0;
  col->scope_attached_len = 0;
  if (++col->scope_local_gen == 0) {
    col->scope_local_gen = 1;
    if (col->scope_local_slots)
      memset(col->scope_local_slots, 0,
             col->scope_local_cap * sizeof(*col->scope_local_slots));
    if (col->scope_attached_slots)
      memset(col->scope_attached_slots, 0,
             col->scope_attached_cap * sizeof(*col->scope_attached_slots));
  }
  if (col->scope_fn->kind == NY_S_FUNC) {
    for (size_t i = 0; i < col->scope_fn->as.fn.params.len; ++i) {
      const param_t *p = &col->scope_fn->as.fn.params.data[i];
      if (p->name && *p->name)
        ny_native_scope_locals_put_ex(col, p->name, NULL, p->type);
    }
    ny_native_scope_locals_collect_stmt(col, col->scope_fn->as.fn.body, 0);
  }
}

static ny_scope_local_slot_t *
ny_native_scope_locals_find_slot(ny_native_fn_collector_t *col,
                                 const char *name) {
  if (!col || !col->scope_fn || !name || !*name)
    return NULL;
  if (col->scope_locals_fn != col->scope_fn)
    ny_native_scope_locals_ensure(col);
  if (!col->scope_local_cap || !col->scope_local_len)
    return NULL;
  uint32_t h = ny_fnv1a32_str(2166136261u, name);
  uint32_t gen = col->scope_local_gen;
  size_t mask = col->scope_local_cap - 1u;
  size_t pos = (size_t)h & mask;
  while (col->scope_local_slots[pos].gen == gen) {
    ny_scope_local_slot_t *s = &col->scope_local_slots[pos];
    if (s->name == name || (s->hash == h && strcmp(s->name, name) == 0))
      return s;
    pos = (pos + 1u) & mask;
  }
  return NULL;
}

static const expr_t *
ny_native_scope_locals_find(ny_native_fn_collector_t *col, const char *name,
                            bool *found_out) {
  ny_scope_local_slot_t *s = ny_native_scope_locals_find_slot(col, name);
  if (found_out)
    *found_out = (s != NULL);
  return s ? s->init : NULL;
}

static bool ny_native_collector_ident_is_local(ny_native_fn_collector_t *col,
                                               const char *name) {
  if (!col || !col->scope_fn || col->scope_fn->kind != NY_S_FUNC || !name ||
      !*name)
    return false;
  return ny_native_scope_locals_find_slot(col, name) != NULL;
}

static uint64_t ny_scope_attached_hash(uint8_t kind, const void *key_ptr,
                                       const char *method) {
  uint64_t h = UINT64_C(1469598103934665603) ^ kind;
  h *= UINT64_C(1099511628211);
  if (kind == 0)
    h = ny_reach_hash_mix_ptr(h, key_ptr);
  else
    h = ny_reach_hash_mix_str(h, (const char *)key_ptr);
  h = ny_reach_hash_mix_str(h, method);
  return h ? h : 1u;
}

static bool ny_scope_attached_get(ny_native_fn_collector_t *col, uint8_t kind,
                                  const void *key_ptr, const char *method,
                                  uint64_t *hash_out, const stmt_t **res_out) {
  uint64_t h = ny_scope_attached_hash(kind, key_ptr, method);
  if (hash_out)
    *hash_out = h;
  if (!col->scope_attached_slots || !col->scope_attached_len)
    return false;
  uint32_t gen = col->scope_local_gen;
  size_t mask = col->scope_attached_cap - 1u;
  size_t pos = (size_t)h & mask;
  while (col->scope_attached_slots[pos].gen == gen) {
    const ny_scope_attached_slot_t *s = &col->scope_attached_slots[pos];
    if (s->hash == h && s->kind == kind &&
        (s->method == method || strcmp(s->method, method) == 0) &&
        (kind == 0 ? s->key_ptr == key_ptr
                   : (s->key_ptr == key_ptr ||
                      strcmp((const char *)s->key_ptr, (const char *)key_ptr) ==
                          0))) {
      *res_out = s->res;
      return true;
    }
    pos = (pos + 1u) & mask;
  }
  return false;
}

static void ny_scope_attached_put(ny_native_fn_collector_t *col, uint8_t kind,
                                  const void *key_ptr, const char *method,
                                  uint64_t h, const stmt_t *res) {
  if ((col->scope_attached_len + 1u) * 10u >= col->scope_attached_cap * 7u) {
    size_t cap = col->scope_attached_cap ? col->scope_attached_cap * 2u : 64u;
    ny_scope_attached_slot_t *t = calloc(cap, sizeof(*t));
    if (!t)
      return;
    size_t mask = cap - 1u;
    uint32_t gen = col->scope_local_gen;
    for (size_t i = 0; i < col->scope_attached_cap; ++i) {
      if (col->scope_attached_slots[i].gen != gen)
        continue;
      size_t pos = (size_t)col->scope_attached_slots[i].hash & mask;
      while (t[pos].gen == gen)
        pos = (pos + 1u) & mask;
      t[pos] = col->scope_attached_slots[i];
    }
    free(col->scope_attached_slots);
    col->scope_attached_slots = t;
    col->scope_attached_cap = cap;
  }
  uint32_t gen = col->scope_local_gen;
  size_t mask = col->scope_attached_cap - 1u;
  size_t pos = (size_t)h & mask;
  while (col->scope_attached_slots[pos].gen == gen)
    pos = (pos + 1u) & mask;
  col->scope_attached_slots[pos] = (ny_scope_attached_slot_t){
      .gen = gen,
      .kind = kind,
      .hash = h,
      .key_ptr = key_ptr,
      .method = method,
      .res = res};
  col->scope_attached_len++;
}

static const stmt_t *
ny_native_collector_attached_method(ny_native_fn_collector_t *col,
                                    const expr_t *target, const char *method) {
  if (!col || !target || !method || !*method)
    return NULL;
  uint8_t cache_kind = 0;
  const char *cache_key = NULL;
  if (col->scope_fn) {
    if (target->kind != NY_E_IDENT && target->semantic.resolved &&
        target->semantic.resolved_type_name &&
        *target->semantic.resolved_type_name) {
      cache_kind = 2;
      cache_key = target->semantic.resolved_type_name;
    } else if (target->kind == NY_E_IDENT && target->as.ident.name) {
      cache_kind = 1;
      cache_key = target->as.ident.name;
    }
  }
  uint64_t ident_h = 0;
  if (cache_kind) {
    if (col->scope_locals_fn != col->scope_fn)
      ny_native_scope_locals_ensure(col);
    const stmt_t *cached = NULL;
    if (ny_scope_attached_get(col, cache_kind, cache_key, method, &ident_h,
                              &cached))
      return cached;
  }
  nyr_builder_impl_t probe = {
      .prog = col->prog,
      .options = col->opt,
      .module_name = ny_native_collector_scope_module(col),
      .source_file = NULL,
      .cache_owner = col->shared_cache,
      .current_fn_name = col->scope_fn && col->scope_fn->kind == NY_S_FUNC
                             ? col->scope_fn->as.fn.name
                             : NULL};
  const stmt_t *attached = nyr_find_attached_method(&probe, target, method);
  if (attached || target->kind != NY_E_IDENT || !target->as.ident.name) {
    if (cache_kind)
      ny_scope_attached_put(col, cache_kind, cache_key, method, ident_h,
                            attached);
    return attached;
  }
  const expr_t *init = NULL;
  if (col->scope_fn)
    init = ny_native_scope_locals_find(col, target->as.ident.name, NULL);
  else
    init = nyr_find_top_level_value(&probe, target->as.ident.name);
  const stmt_t *res = NULL;
  if (init) {
    uint64_t init_h = 0;
    if (col->scope_fn &&
        ny_scope_attached_get(col, 0, init, method, &init_h, &res)) {
      if (cache_kind)
        ny_scope_attached_put(col, cache_kind, cache_key, method, ident_h, res);
      return res;
    }
    res = nyr_find_attached_method(&probe, init, method);
    if (col->scope_fn)
      ny_scope_attached_put(col, 0, init, method, init_h, res);
  }
  if (cache_kind)
    ny_scope_attached_put(col, cache_kind, cache_key, method, ident_h, res);
  return res;
}

static const char *ny_native_collector_expr_type(ny_native_fn_collector_t *col,
                                                 const expr_t *expr) {
  if (!col || !expr)
    return NULL;
  ny_scope_local_slot_t *local_slot = NULL;
  if (expr->kind == NY_E_IDENT && expr->as.ident.name && col->scope_fn &&
      col->scope_fn->kind == NY_S_FUNC) {
    local_slot = ny_native_scope_locals_find_slot(col, expr->as.ident.name);
    if (local_slot && local_slot->param_type)
      return local_slot->param_type;
  }
  nyr_builder_impl_t probe = {.prog = col->prog,
                              .options = col->opt,
                              .module_name =
                                  ny_native_collector_scope_module(col),
                              .source_file = NULL,
                              .cache_owner = col->shared_cache};
  const char *type = nyr_expr_type_name(&probe, expr);
  if (type || expr->kind != NY_E_IDENT || !expr->as.ident.name)
    return type;
  if (col->scope_fn) {
    if (!local_slot)
      local_slot = ny_native_scope_locals_find_slot(col, expr->as.ident.name);
    if (!local_slot || !local_slot->init)
      return NULL;
    if (local_slot->init_type_valid)
      return local_slot->init_type;
    const char *res = nyr_expr_type_name(&probe, local_slot->init);
    local_slot->init_type = res;
    local_slot->init_type_valid = 1;
    return res;
  }
  const expr_t *init = nyr_find_top_level_value(&probe, expr->as.ident.name);
  return init ? nyr_expr_type_name(&probe, init) : NULL;
}

static void ny_native_add_reachable_fn(ny_native_fn_collector_t *col,
                                       const char *name);

static void ny_native_collector_add_typed_member(ny_native_fn_collector_t *col,
                                                 const expr_t *target,
                                                 const char *method) {
  if (!col || !target || !method || !*method)
    return;
  const char *owner = ny_native_collector_expr_type(col, target);
  if (!owner || !*owner || strcmp(owner, "any") == 0)
    return;
  const char *module = ny_native_collector_scope_module(col);
  char qualified[512];
  int n = strchr(owner, '.') || !module
              ? snprintf(qualified, sizeof(qualified), "%s.%s", owner, method)
              : snprintf(qualified, sizeof(qualified), "%s.%s.%s", module,
                         owner, method);
  if (n > 0 && (size_t)n < sizeof(qualified))
    ny_native_add_reachable_fn(col, qualified);
}

/*
 * Owner-less operator reachability: collect
 * the target body of every `operator <op>`
 * declaration in any impl, regardless of
 * operand-type annotations. Used when the
 * receiver-type probe cannot type the left
 * operand (an intermediate call
 * expression); the lowering's own dispatch
 * stays strictly typed, so over-collection
 * here only costs compile time bounded by
 * impls declaring the same operator symbol.
 */
static const stmt_t *ny_native_impl_method_for_target(const stmt_t *impl,
                                                      const char *target) {
  if (!impl || impl->kind != NY_S_IMPL || !target)
    return NULL;
  const char *leaf = strrchr(target, '.');
  leaf = leaf ? leaf + 1 : target;
  for (size_t i = 0; i < impl->as.impl.methods.len; ++i) {
    const stmt_t *m = impl->as.impl.methods.data[i];
    if (!m || m->kind != NY_S_FUNC || !m->as.fn.name)
      continue;
    const char *mleaf = strrchr(m->as.fn.name, '.');
    mleaf = mleaf ? mleaf + 1 : m->as.fn.name;
    if (strcmp(mleaf, leaf) == 0)
      return m;
  }
  return NULL;
}

static const stmt_t *
ny_native_find_impl_method_for_target(const stmt_t *s, const char *owner,
                                      const char *target,
                                      ny_native_operator_walk_t *walk) {
  if (!s || !target)
    return NULL;
  if (s->kind == NY_S_IMPL &&
      (!owner || (s->as.impl.type_name &&
                  ny_native_type_alias_eq(s->as.impl.type_name, owner)))) {
    const stmt_t *m = ny_native_impl_method_for_target(s, target);
    if (m)
      return m;
    return NULL;
  }
  if (s->kind == NY_S_MODULE) {
    if (!ny_native_operator_walk_mark_module(walk, s))
      return NULL;
    for (size_t i = 0; i < s->as.module.body.len; ++i) {
      const stmt_t *m = ny_native_find_impl_method_for_target(
          s->as.module.body.data[i], owner, target, walk);
      if (m)
        return m;
    }
  }
  return NULL;
}

static void ny_native_collect_impl_op_bodies(ny_native_fn_collector_t *col,
                                             const stmt_t *s, const char *op) {
  if (!col || !s || !op)
    return;
  if (s->kind == NY_S_IMPL) {
    for (size_t i = 0; i < s->as.impl.methods.len; ++i) {
      const stmt_t *m = s->as.impl.methods.data[i];
      if (!m || m->kind != NY_S_OPERATOR || !m->as.oper.op ||
          strcmp(m->as.oper.op, op) != 0 || !m->as.oper.target)
        continue;
      const stmt_t *target_fn =
          ny_native_impl_method_for_target(s, m->as.oper.target);
      if (target_fn)
        ny_native_collector_add_fn(col, target_fn);
    }
    return;
  }
  if (s->kind == NY_S_MODULE) {
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_native_collect_impl_op_bodies(col, s->as.module.body.data[i], op);
    return;
  }
}

/*
 * Collect single-parameter impl methods matching a member name, for member
 * reads that static resolution cannot pin to one body (dynamic receivers
 * later narrowed by flow typing). Mirrors ny_native_collect_impl_op_bodies.
 */
static void ny_native_collect_impl_method_bodies(ny_native_fn_collector_t *col,
                                                 const stmt_t *s,
                                                 const char *method) {
  if (!col || !s || !method || !*method)
    return;
  if (s->kind == NY_S_IMPL) {
    for (size_t i = 0; i < s->as.impl.methods.len; ++i) {
      const stmt_t *m = s->as.impl.methods.data[i];
      const char *leaf;
      if (!m || m->kind != NY_S_FUNC || !m->as.fn.name)
        continue;
      if (m->as.fn.params.len != 1)
        continue;
      leaf = strrchr(m->as.fn.name, '.');
      leaf = leaf ? leaf + 1 : m->as.fn.name;
      if (strcmp(leaf, method) == 0)
        ny_native_collector_add_fn(col, m);
    }
    return;
  }
  if (s->kind == NY_S_MODULE) {
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_native_collect_impl_method_bodies(col, s->as.module.body.data[i],
                                           method);
    return;
  }
}

static void ny_reach_op_index_add_stmt(ny_native_fn_collector_t *col,
                                       const stmt_t *s) {
  if (!s)
    return;
  if (s->kind == NY_S_MODULE) {
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_reach_op_index_add_stmt(col, s->as.module.body.data[i]);
    return;
  }
  if (s->kind != NY_S_IMPL)
    return;
  for (size_t i = 0; i < s->as.impl.methods.len; ++i) {
    const stmt_t *m = s->as.impl.methods.data[i];
    if (!m || m->kind != NY_S_OPERATOR || !m->as.oper.op || !m->as.oper.target)
      continue;
    const char *op = m->as.oper.op;
    ny_reach_op_bucket_t *b = NULL;
    for (size_t bi = 0; bi < col->op_bucket_count; ++bi) {
      if (strcmp(col->op_buckets[bi].op, op) == 0) {
        b = &col->op_buckets[bi];
        break;
      }
    }
    if (!b) {
      if (col->op_bucket_count == col->op_bucket_cap) {
        size_t cap = col->op_bucket_cap ? col->op_bucket_cap * 2u : 32u;
        ny_reach_op_bucket_t *nb =
            realloc(col->op_buckets, cap * sizeof(*nb));
        if (!nb)
          return;
        col->op_buckets = nb;
        col->op_bucket_cap = cap;
      }
      b = &col->op_buckets[col->op_bucket_count++];
      *b = (ny_reach_op_bucket_t){.op = op};
    }
    if (b->len > 0 && b->impls[b->len - 1] == s)
      continue;
    if (b->len == b->cap) {
      size_t cap = b->cap ? b->cap * 2u : 8u;
      const stmt_t **ni = realloc(b->impls, cap * sizeof(*ni));
      if (!ni)
        return;
      b->impls = ni;
      b->cap = cap;
    }
    b->impls[b->len++] = s;
  }
}

static ny_reach_op_bucket_t *
ny_reach_op_bucket_find(ny_native_fn_collector_t *col,
                        ny_native_fn_index_t *fn_index, const char *op) {
  if (!col->op_index_built) {
    col->op_index_built = true;
    col->op_index_valid = ny_native_impl_index_ensure(fn_index, col->prog);
    if (col->op_index_valid) {
      for (size_t i = 0; i < fn_index->impl_stmt_count; ++i)
        ny_reach_op_index_add_stmt(col, fn_index->impl_stmts[i]);
    }
  }
  if (!col->op_index_valid)
    return NULL;
  for (size_t i = 0; i < col->op_bucket_count; ++i) {
    const char *bop = col->op_buckets[i].op;
    if (bop == op || (bop[0] == op[0] && strcmp(bop, op) == 0))
      return &col->op_buckets[i];
  }
  return NULL;
}

static const stmt_t *ny_native_collector_operator(ny_native_fn_collector_t *col,
                                                  const expr_t *expr) {
  if (!col || !expr || expr->kind != NY_E_BINARY || !expr->as.binary.op)
    return NULL;
  const stmt_t *selected = expr->semantic.canonical_callee_stmt;
  if (selected && selected->kind == NY_S_OPERATOR && selected->as.oper.target &&
      *selected->as.oper.target) {
    const stmt_t *fn =
        ny_native_operator_target_function(col->shared_cache, selected);
    if (fn) {
      ny_native_collector_add_fn(col, fn);
      return fn;
    }
  }
  if (expr->semantic.resolved && (!selected || selected->kind != NY_S_OPERATOR))
    return NULL;

  const char *op_str = expr->as.binary.op;
  /* Once an untyped operand has triggered the fallback sweep for this operator
   * symbol, every impl declaring that operator is already collected. Skip all
   * subsequent bucket/type probes for the same symbol. */
  for (size_t si = 0; si < col->seen_fallback_op_count; ++si) {
    const char *seen = col->seen_fallback_ops[si];
    if (seen == op_str || strcmp(seen, op_str) == 0)
      return NULL;
  }

  ny_native_fn_index_t *fn_index = ny_native_fn_index_for(col->shared_cache);
  ny_reach_op_bucket_t *bucket =
      ny_reach_op_bucket_find(col, fn_index, op_str);
  if (col->op_index_valid) {
    /* No impl in the entire program declares this operator symbol. */
    if (!bucket && !ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_MISSES"))
      return NULL;
    const char *owner = ny_native_collector_expr_type(col, expr->as.binary.left);
    if (!owner) {
      if (col->seen_fallback_op_count <
          sizeof(col->seen_fallback_ops) / sizeof(col->seen_fallback_ops[0]))
        col->seen_fallback_ops[col->seen_fallback_op_count++] = op_str;
      if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_MISSES"))
        ny_trace_line("NATIVE_REACHABLE_MISSES",
                      "native-reach-operator-fallback %s: '%s' at %s:%d "
                      "(resolved=%d selected=%d) collects every impl body",
                      col->scope_fn && col->scope_fn->as.fn.name
                          ? col->scope_fn->as.fn.name
                          : "<entry-roots>",
                      op_str ? op_str : "?",
                      expr->tok.filename ? expr->tok.filename : "?",
                      expr->tok.line, (int)expr->semantic.resolved,
                      selected != NULL);
      if (bucket) {
        for (size_t i = 0; i < bucket->len; ++i)
          ny_native_collect_impl_op_bodies(col, bucket->impls[i], op_str);
      }
      return NULL;
    }
    if (!bucket)
      return NULL;
    /* Only compute right operand type if at least one impl for this op matches owner. */
    bool any_owner_match = false;
    for (size_t i = 0; i < bucket->len; ++i) {
      const stmt_t *impl = bucket->impls[i];
      if (impl->as.impl.type_name &&
          ny_native_type_alias_eq(impl->as.impl.type_name, owner)) {
        any_owner_match = true;
        break;
      }
    }
    if (!any_owner_match)
      return NULL;
    const char *right =
        ny_native_collector_expr_type(col, expr->as.binary.right);
    for (size_t i = 0; i < bucket->len; ++i) {
      const stmt_t *op = ny_native_find_impl_operator_in_stmt(
          bucket->impls[i], owner, expr->as.binary.op, right, NULL);
      if (!op || !op->as.oper.target)
        continue;
      const stmt_t *method = ny_native_collector_attached_method(
          col, expr->as.binary.left, op->as.oper.target);
      if (method)
        return method;
      for (size_t k = 0; k < fn_index->impl_stmt_count; ++k) {
        const stmt_t *target_fn = ny_native_find_impl_method_for_target(
            fn_index->impl_stmts[k], owner, op->as.oper.target, NULL);
        if (target_fn) {
          ny_native_collector_add_fn(col, target_fn);
          return target_fn;
        }
      }
    }
    return NULL;
  }

  /* Fallback when impl index is unavailable: unchanged except deferring right. */
  const char *owner = ny_native_collector_expr_type(col, expr->as.binary.left);
  if (!owner) {
    const char *op = expr->as.binary.op;
    for (size_t si = 0; si < col->seen_fallback_op_count; ++si)
      if (strcmp(col->seen_fallback_ops[si], op) == 0)
        return NULL;
    if (col->seen_fallback_op_count <
        sizeof(col->seen_fallback_ops) / sizeof(col->seen_fallback_ops[0]))
      col->seen_fallback_ops[col->seen_fallback_op_count++] = op;
    for (size_t i = 0; i < col->prog->body.len; ++i)
      ny_native_collect_impl_op_bodies(col, col->prog->body.data[i], op);
    return NULL;
  }
  const char *right = ny_native_collector_expr_type(col, expr->as.binary.right);
  ny_native_operator_walk_t walk = {0};
  for (size_t i = 0; i < col->prog->body.len; ++i) {
    const stmt_t *op = ny_native_find_impl_operator_in_stmt(
        col->prog->body.data[i], owner, expr->as.binary.op, right, &walk);
    if (!op || !op->as.oper.target)
      continue;
    const stmt_t *method = ny_native_collector_attached_method(
        col, expr->as.binary.left, op->as.oper.target);
    if (method) {
      free(walk.modules);
      return method;
    }
    ny_native_operator_walk_t owner_walk = {0};
    for (size_t k = 0; k < col->prog->body.len; ++k) {
      const stmt_t *target_fn = ny_native_find_impl_method_for_target(
          col->prog->body.data[k], owner, op->as.oper.target, &owner_walk);
      if (target_fn) {
        free(owner_walk.modules);
        free(walk.modules);
        ny_native_collector_add_fn(col, target_fn);
        return target_fn;
      }
    }
    free(owner_walk.modules);
  }
  free(walk.modules);
  return NULL;
}
static bool nyr_expr_has_dyn_list_shape(const program_t *prog, const expr_t *e,
                                        unsigned depth);

static const expr_t *nyr_find_global_var_init(const stmt_t *s, const char *name,
                                              const char *filename,
                                              unsigned depth) {
  if (!s || !name || !*name || depth > 32)
    return NULL;
  switch (s->kind) {
  case NY_S_VAR:
    if (filename && s->tok.filename && strcmp(filename, s->tok.filename) != 0)
      return NULL;
    for (size_t i = 0; i < s->as.var.names.len; ++i)
      if (s->as.var.names.data[i] &&
          strcmp(s->as.var.names.data[i], name) == 0 && i < s->as.var.exprs.len)
        return s->as.var.exprs.data[i];
    return NULL;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i) {
      const expr_t *found = nyr_find_global_var_init(s->as.block.body.data[i],
                                                     name, filename, depth + 1);
      if (found)
        return found;
    }
    return NULL;
  case NY_S_MODULE:
    for (size_t i = 0; i < s->as.module.body.len; ++i) {
      const expr_t *found = nyr_find_global_var_init(s->as.module.body.data[i],
                                                     name, filename, depth + 1);
      if (found)
        return found;
    }
    return NULL;
  default:
    return NULL;
  }
}

static size_t nyr_dynlist_global_init_hash(const char *filename,
                                           const char *name) {
  size_t hash = (size_t)1469598103934665603ULL;
  const char *parts[] = {filename ? filename : "", name ? name : ""};
  for (size_t p = 0; p < sizeof(parts) / sizeof(parts[0]); ++p) {
    for (const unsigned char *s = (const unsigned char *)parts[p]; *s; ++s) {
      hash ^= *s;
      hash *= (size_t)1099511628211ULL;
    }
    hash ^= (unsigned char)0xff;
    hash *= (size_t)1099511628211ULL;
  }
  return hash;
}

static const expr_t *nyr_find_global_var_init_in_program(const program_t *prog,
                                                         const char *name,
                                                         const char *filename) {
  if (!prog)
    return NULL;
  for (size_t i = 0; i < prog->body.len; ++i) {
    const expr_t *init =
        nyr_find_global_var_init(prog->body.data[i], name, filename, 0);
    if (init)
      return init;
  }
  return NULL;
}

static const expr_t *
nyr_find_global_var_init_cached(ny_native_fn_collector_t *col,
                                const program_t *prog, const char *name,
                                const char *filename) {
  if (!col || !col->dynlist_global_inits || !col->dynlist_global_inits_cap ||
      (col->dynlist_global_inits_cap & (col->dynlist_global_inits_cap - 1)) !=
          0)
    return nyr_find_global_var_init_in_program(prog, name, filename);
  size_t mask = col->dynlist_global_inits_cap - 1;
  size_t slot = nyr_dynlist_global_init_hash(filename, name) & mask;
  for (size_t probe = 0; probe < col->dynlist_global_inits_cap; ++probe) {
    ny_dynlist_global_init_entry_t *entry =
        &col->dynlist_global_inits[(slot + probe) & mask];
    if (!entry->occupied) {
      const expr_t *init =
          nyr_find_global_var_init_in_program(prog, name, filename);
      *entry = (ny_dynlist_global_init_entry_t){
          .filename = filename, .name = name, .init = init, .occupied = true};
      return init;
    }
    if ((!filename && !entry->filename) ||
        (filename && entry->filename &&
         strcmp(filename, entry->filename) == 0)) {
      if (name && entry->name && strcmp(name, entry->name) == 0)
        return entry->init;
    }
  }
  return nyr_find_global_var_init_in_program(prog, name, filename);
}

static bool nyr_expr_has_dyn_list_shape_in_scope(const program_t *prog,
                                                 ny_native_fn_collector_t *col,
                                                 const stmt_t *scope_ref,
                                                 const expr_t *e,
                                                 unsigned depth) {
  if (!e || depth > 32)
    return false;
  if (e->kind == NY_E_IDENT && prog) {
    const expr_t *init = nyr_find_var_init_in_stmt(scope_ref, e->as.ident.name, 0);
    if (init && e->tok.filename && init->tok.filename &&
        strcmp(e->tok.filename, init->tok.filename) != 0)
      init = NULL;
    if (!init) {
      init = nyr_find_global_var_init_cached(col, prog, e->as.ident.name,
                                             e->tok.filename);
    }
    if (init && init != e)
      return nyr_expr_has_dyn_list_shape_in_scope(prog, col, scope_ref, init,
                                                  depth + 1);
    return false;
  }
  return nyr_expr_has_dyn_list_shape(prog, e, depth);
}

static bool nyr_expr_has_dyn_list_shape(const program_t *prog, const expr_t *e,
                                        unsigned depth) {
  if (!e || depth > 32)
    return false;
  if (e->kind == NY_E_LIST) {
    if (e->as.list_like.len == 0)
      return true;
    bool has_f64 = false, has_int = false;
    for (size_t i = 0; i < e->as.list_like.len; ++i) {
      const expr_t *el = e->as.list_like.data[i];
      const expr_t *scalar = el;
      if (scalar && scalar->kind == NY_E_UNARY && scalar->as.unary.op &&
          (strcmp(scalar->as.unary.op, "+") == 0 ||
           strcmp(scalar->as.unary.op, "-") == 0))
        scalar = scalar->as.unary.right;
      if (!scalar || scalar->kind != NY_E_LITERAL)
        return true;
      if (scalar->as.literal.kind == NY_LIT_STR)
        return true;
      if (scalar->as.literal.kind == NY_LIT_FLOAT)
        has_f64 = true;
      else
        has_int = true;
    }
    return has_f64 && has_int;
  }
  if (e->kind == NY_E_MEMCALL && e->as.memcall.name &&
      strcmp(e->as.memcall.name, "append") == 0)
    return true;
  if (e->kind == NY_E_IDENT && prog) {
    for (size_t i = 0; i < prog->body.len; ++i) {
      const expr_t *init = nyr_find_var_init_in_stmt(
          prog->body.data[i], e->as.ident.name, depth + 1);
      if (init && nyr_expr_has_dyn_list_shape(prog, init, depth + 1))
        return true;
    }
  }
  return false;
}

static void ny_native_add_reachable_fn(ny_native_fn_collector_t *col,
                                       const char *name);
static bool ny_native_add_semantic_callee(ny_native_fn_collector_t *col,
                                          const expr_t *expr);
static bool nyr_qualified_expr(const expr_t *e, char *out, size_t out_len);
static bool ny_reach_qual_get(ny_native_fn_collector_t *col, const char *mod,
                              const char *scope_src, const char *target_src,
                              const char *qualified, uint64_t *hash_out,
                              bool *res_out) {
  uint64_t h = UINT64_C(1469598103934665603);
  h = ny_reach_hash_mix_ptr(h, mod);
  h = ny_reach_hash_mix_ptr(h, scope_src);
  h = ny_reach_hash_mix_ptr(h, target_src);
  h = ny_reach_hash_mix_str(h, qualified);
  if (!h)
    h = 1u;
  if (hash_out)
    *hash_out = h;
  if (!col->qual_cache_slots || !col->qual_cache_len)
    return false;
  size_t mask = col->qual_cache_cap - 1u;
  size_t pos = (size_t)h & mask;
  for (; col->qual_cache_slots[pos].hash; pos = (pos + 1u) & mask) {
    const ny_reach_qual_slot_t *s = &col->qual_cache_slots[pos];
    if (s->hash == h && s->scope_module == mod &&
        s->scope_source == scope_src && s->target_source == target_src &&
        strcmp(s->qualified, qualified) == 0) {
      *res_out = s->result != 0;
      return true;
    }
  }
  return false;
}

static void ny_reach_qual_put(ny_native_fn_collector_t *col, const char *mod,
                              const char *scope_src, const char *target_src,
                              const char *qualified, uint64_t h, bool res) {
  if (col->overflow)
    return;
  if ((col->qual_cache_len + 1u) * 10u >= col->qual_cache_cap * 7u) {
    size_t cap = col->qual_cache_cap ? col->qual_cache_cap * 2u : 4096u;
    ny_reach_qual_slot_t *t = calloc(cap, sizeof(*t));
    if (!t)
      return;
    size_t mask = cap - 1u;
    for (size_t i = 0; i < col->qual_cache_cap; ++i) {
      if (!col->qual_cache_slots[i].hash)
        continue;
      size_t pos = (size_t)col->qual_cache_slots[i].hash & mask;
      while (t[pos].hash)
        pos = (pos + 1u) & mask;
      t[pos] = col->qual_cache_slots[i];
    }
    free(col->qual_cache_slots);
    col->qual_cache_slots = t;
    col->qual_cache_cap = cap;
  }
  size_t mask = col->qual_cache_cap - 1u;
  size_t pos = (size_t)h & mask;
  for (; col->qual_cache_slots[pos].hash; pos = (pos + 1u) & mask) {
    const ny_reach_qual_slot_t *s = &col->qual_cache_slots[pos];
    if (s->hash == h && s->scope_module == mod &&
        s->scope_source == scope_src && s->target_source == target_src &&
        strcmp(s->qualified, qualified) == 0)
      return;
  }
  const char *dup = ny_reach_arena_strdup(col, qualified);
  if (!dup)
    return;
  col->qual_cache_slots[pos] = (ny_reach_qual_slot_t){
      .hash = h,
      .scope_module = mod,
      .scope_source = scope_src,
      .target_source = target_src,
      .qualified = dup,
      .result = res ? 1u : 0u};
  col->qual_cache_len++;
}

static bool ny_native_scan_qualified_call(ny_native_fn_collector_t *col,
                                          const expr_t *target,
                                          const char *method) {
  if (!col || !target || !method || !*method)
    return false;
  /*
   * A local receiver is not a module, unless the function also uses a module
   * of that name before the local is declared or outside its block. The local
   * table is flat, so `hot.step()` next to a later `def hot=...` looked local
   * here: the call was lowered but its target never built (link error).
   */
  if (target->kind == NY_E_IDENT && target->as.ident.name &&
      ny_native_collector_ident_is_local(col, target->as.ident.name)) {
    nyr_builder_impl_t alias_probe = {
        .prog = col->prog,
        .options = col->opt,
        .module_name = ny_native_collector_scope_module(col),
        .source_file = target->tok.filename,
        .cache_owner = col->shared_cache};
    if (!nyr_resolve_use_alias(&alias_probe, target->as.ident.name))
      return false;
  }
  char qualified[512];
  if (!nyr_qualified_expr(target, qualified, sizeof(qualified)))
    return false;
  size_t used = strlen(qualified);
  size_t mlen = strlen(method);
  if (used + 1 + mlen >= sizeof(qualified))
    return false;
  qualified[used++] = '.';
  memcpy(qualified + used, method, mlen + 1);
  const char *dot = strchr(qualified, '.');
  if (!dot || dot == qualified)
    return false;
  char alias[256];
  size_t alias_len = (size_t)(dot - qualified);
  if (alias_len >= sizeof(alias))
    return false;
  memcpy(alias, qualified, alias_len);
  alias[alias_len] = '\0';

  const char *scope_mod = ny_native_collector_scope_module(col);
  const char *scope_src = col->scope_fn ? col->scope_fn->tok.filename : NULL;
  uint64_t qh = 0;
  bool cached_res = false;
  if (ny_reach_qual_get(col, scope_mod, scope_src, target->tok.filename,
                        qualified, &qh, &cached_res))
    return cached_res;

  nyr_builder_impl_t probe = {.prog = col->prog,
                              .options = col->opt,
                              .module_name = scope_mod,
                              .source_file = target->tok.filename,
                              .cache_owner = col->shared_cache};
  const stmt_t *declared = nyr_find_user_function(&probe, qualified);
  if (declared && !ny_is_stdlib_tok(declared->tok)) {
    ny_native_collector_add_fn(col, declared);
    ny_reach_qual_put(col, scope_mod, scope_src, target->tok.filename,
                      qualified, qh, true);
    return true;
  }
  const char *module = nyr_resolve_use_alias(&probe, alias);
  if (!module) {
    if (!declared) {
      ny_reach_qual_put(col, scope_mod, scope_src, target->tok.filename,
                        qualified, qh, false);
      return false;
    }
    ny_native_collector_add_fn(col, declared);
    ny_reach_qual_put(col, scope_mod, scope_src, target->tok.filename,
                      qualified, qh, true);
    return true;
  }
  char canonical[512];
  int n = snprintf(canonical, sizeof(canonical), "%s%s", module, dot);
  if (n < 0 || (size_t)n >= sizeof(canonical)) {
    ny_reach_qual_put(col, scope_mod, scope_src, target->tok.filename,
                      qualified, qh, false);
    return false;
  }
  const stmt_t *target_fn = nyr_find_user_function(&probe, canonical);
  if (target_fn && target_fn->kind == NY_S_FUNC &&
      !target_fn->as.fn.is_extern && !target_fn->as.fn.link_name) {
    expr_t resolved = {0};
    resolved.semantic.canonical_callee = canonical;
    resolved.semantic.canonical_callee_stmt = (stmt_t *)target_fn;
    if (ny_native_add_semantic_callee(col, &resolved)) {
      ny_reach_qual_put(col, scope_mod, scope_src, target->tok.filename,
                        qualified, qh, true);
      return true;
    }
  }
  ny_native_add_reachable_fn(col, canonical);
  ny_reach_qual_put(col, scope_mod, scope_src, target->tok.filename, qualified,
                    qh, true);
  return true;
}
static bool ny_reach_ident_has(ny_native_fn_collector_t *col, const char *mod,
                               const char *scope_src, const char *tok_src,
                               const char *name, uint8_t flags,
                               uint64_t *hash_out) {
  uint64_t h = UINT64_C(1469598103934665603) ^ flags;
  h *= UINT64_C(1099511628211);
  h = ny_reach_hash_mix_ptr(h, mod);
  h = ny_reach_hash_mix_ptr(h, scope_src);
  h = ny_reach_hash_mix_ptr(h, tok_src);
  h = ny_reach_hash_mix_str(h, name);
  if (!h)
    h = 1u;
  if (hash_out)
    *hash_out = h;
  if (!col->ident_done_slots || !col->ident_done_len)
    return false;
  size_t mask = col->ident_done_cap - 1u;
  size_t pos = (size_t)h & mask;
  for (; col->ident_done_slots[pos].hash; pos = (pos + 1u) & mask) {
    const ny_reach_ident_slot_t *s = &col->ident_done_slots[pos];
    if (s->hash == h && s->flags == flags && s->scope_module == mod &&
        s->scope_source == scope_src && s->tok_source == tok_src &&
        strcmp(s->name, name) == 0)
      return true;
  }
  return false;
}

static void ny_reach_ident_put(ny_native_fn_collector_t *col, const char *mod,
                               const char *scope_src, const char *tok_src,
                               const char *name, uint8_t flags, uint64_t h) {
  if (col->overflow)
    return;
  if ((col->ident_done_len + 1u) * 10u >= col->ident_done_cap * 7u) {
    size_t cap = col->ident_done_cap ? col->ident_done_cap * 2u : 8192u;
    ny_reach_ident_slot_t *t = calloc(cap, sizeof(*t));
    if (!t)
      return;
    size_t mask = cap - 1u;
    for (size_t i = 0; i < col->ident_done_cap; ++i) {
      if (!col->ident_done_slots[i].hash)
        continue;
      size_t pos = (size_t)col->ident_done_slots[i].hash & mask;
      while (t[pos].hash)
        pos = (pos + 1u) & mask;
      t[pos] = col->ident_done_slots[i];
    }
    free(col->ident_done_slots);
    col->ident_done_slots = t;
    col->ident_done_cap = cap;
  }
  size_t mask = col->ident_done_cap - 1u;
  size_t pos = (size_t)h & mask;
  for (; col->ident_done_slots[pos].hash; pos = (pos + 1u) & mask) {
    const ny_reach_ident_slot_t *s = &col->ident_done_slots[pos];
    if (s->hash == h && s->flags == flags && s->scope_module == mod &&
        s->scope_source == scope_src && s->tok_source == tok_src &&
        strcmp(s->name, name) == 0)
      return;
  }
  const char *dup = ny_reach_arena_strdup(col, name);
  if (!dup)
    return;
  col->ident_done_slots[pos] = (ny_reach_ident_slot_t){
      .hash = h,
      .scope_module = mod,
      .scope_source = scope_src,
      .tok_source = tok_src,
      .name = dup,
      .flags = flags};
  col->ident_done_len++;
}

static void ny_native_scan_expr_for_calls(const expr_t *e,
                                          ny_native_fn_collector_t *col);
static void ny_native_scan_stmt_for_calls(const stmt_t *s,
                                          ny_native_fn_collector_t *col);
static void ny_native_dynlist_note_call(nyr_builder_impl_t *cache_owner,
                                        const char *callee_name,
                                        size_t arg_index);

static bool nyr_stdlib_call_lowered_inline(const char *name) {
  if (!name || !*name)
    return false;
  const char *leaf = strrchr(name, '.');
  leaf = leaf ? leaf + 1 : name;
  if (strcmp(leaf, "to_str") == 0 || strcmp(leaf, "__to_str") == 0 ||
      strcmp(leaf, "abs") == 0 || strcmp(leaf, "lerp") == 0 ||
      strcmp(leaf, "min") == 0 || strcmp(leaf, "max") == 0 ||
      strcmp(leaf, "prove") == 0 || strcmp(leaf, "static_assert") == 0 ||
      strcmp(leaf, "memchr") == 0 || strcmp(leaf, "memcmp") == 0 ||
      strcmp(leaf, "memcpy") == 0 || strcmp(leaf, "memset") == 0 ||
      strcmp(leaf, "strchr") == 0 || strcmp(leaf, "strcmp") == 0)
    return true;
  return false;
}

/* Single-flow buffer for the
 * NY_TRACE_NATIVE_REACHABLE report: names
 * are appended here per reachable function
 * and flushed as one wrapped line at the
 * collector summary (compact wide output
 * instead of one line per fn). */
static char ny_reach_flow[16384];
static void ny_native_add_reachable_fn(ny_native_fn_collector_t *col,
                                       const char *name) {
  if (!col || !col->funcs || col->max_funcs == 0 || !name || !*name ||
      col->hot_closures_only)
    {
      return;
    }
  /* The by-name shortcut is only sound when the spelling identifies one
   * function. An unqualified name seen from inside a module can resolve to
   * a different function than an already collected program-level one: a
   * user `fn set_idx` shadowing the builtin made the stdlib's implicit
   * `core.set_idx` look collected, so AOT links failed with an undefined
   * ny_fn_core.set_idx. Resolve such names in their own scope first. */
  static int scoped_names_disabled = -1;
  if (scoped_names_disabled < 0)
    scoped_names_disabled = getenv("NYTRIX_NO_SCOPED_REACH_NAMES") ? 1 : 0;
  const char *scope_mod = ny_native_collector_scope_module(col);
  const char *scope_src = col->scope_fn ? col->scope_fn->tok.filename : NULL;
  uint64_t neg_h = 0;
  if (ny_native_neg_has(col, scope_mod, scope_src, name, &neg_h)) {
    return;
  }
  bool scoped_unqualified =
      !strchr(name, '.') && scope_mod != NULL && !scoped_names_disabled;
  if (!scoped_unqualified && ny_native_collector_index_init(col) &&
      ny_native_collector_has_name(col, name)) {
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_MISSES")) {
      const char *from = col->scope_fn && col->scope_fn->as.fn.name
                             ? col->scope_fn->as.fn.name
                             : "<entry-roots>";
      ny_trace_line("NATIVE_REACHABLE_MISSES",
                    "native-reach-skip %s -> %s: already collected by name",
                    from, name);
    }
    {
      return;
    }
  }
  for (size_t i = 0; !scoped_unqualified && !col->seen_name_slots &&
                     i < col->count;
       ++i) {
    if (col->funcs[i] && col->funcs[i]->as.fn.name &&
        strcmp(col->funcs[i]->as.fn.name, name) == 0)
      {
        return;
      }
  }
  nyr_builder_impl_t probe = {.prog = col->prog,
                              .options = col->opt,
                              .module_name = scope_mod,
                              .source_file = scope_src,
                              .cache_owner = col->shared_cache};
  const stmt_t *fn = nyr_find_user_function(&probe, name);
  if (!fn) {
    ny_native_neg_put(col, scope_mod, scope_src, name, neg_h);
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_MISSES")) {
      const char *from = col->scope_fn && col->scope_fn->as.fn.name
                             ? col->scope_fn->as.fn.name
                             : "<entry-roots>";
      ny_trace_line(
          "NATIVE_REACHABLE_MISSES",
          "native-reach-skip %s -> %s: unresolved in module=%s source=%s", from,
          name, probe.module_name ? probe.module_name : "<none>",
          probe.source_file ? probe.source_file : "<none>");
    }
    {
      return;
    }
  }
  if (fn->as.fn.is_extern || fn->as.fn.link_name) {
    ny_native_neg_put(col, scope_mod, scope_src, name, neg_h);
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_MISSES")) {
      const char *from = col->scope_fn && col->scope_fn->as.fn.name
                             ? col->scope_fn->as.fn.name
                             : "<entry-roots>";
      ny_trace_line("NATIVE_REACHABLE_MISSES",
                    "native-reach-skip %s -> %s: external declaration", from,
                    name);
    }
    {
      return;
    }
  }
  /* Public names with a raw runtime bridge
   * do not need their stdlib bodies. A
   * source function is different: it
   * deliberately shadows that bridge and
   * must be collected under the normal
   * native-function symbol.  Inert
   * TUI/audio stubs are the exception in
   * the other direction: the stdlib defines
   * the real implementation, so its body
   * must be collected instead of silently
   * calling the no-op bridge. */
  const char *fn_module = ny_native_fn_module(
      ny_native_fn_index_for(col->shared_cache), col->prog, fn);
  const char *fn_leaf = ny_name_leaf(fn->as.fn.name);
  bool core_runtime_module =
      fn_module && (strcmp(fn_module, "core") == 0 ||
                    strncmp(fn_module, "core.", sizeof("core.") - 1) == 0);
  bool boxed_float_converter = fn_module &&
                               strcmp(fn_module, "core.math.float") == 0 &&
                               fn_leaf && strcmp(fn_leaf, "float") == 0;
  if (strcmp(name, "core.math.float.floor") == 0 ||
      strcmp(name, "core.math.float.ceil") == 0 ||
      strcmp(name, "core.math.float.round") == 0)
    ny_native_add_reachable_fn(col, "core.math.float.float");
  if (nyr_runtime_symbol(name) && ny_is_stdlib_tok(fn->tok) &&
      core_runtime_module && !boxed_float_converter &&
      !ny_native_runtime_stub_yields_to_source(nyr_runtime_symbol(name))) {
    ny_native_neg_put(col, scope_mod, scope_src, name, neg_h);
    {
      return;
    }
  }
  /* `float(i)` inside the boxed core.math.float floor/ceil implementations
   * is an ordinary call to the module's boxed converter.  The frontend also
   * recognizes `float` as a native scalar leaf, so its dependency edge is
   * absent from the syntax walk even though these bodies call it directly.
   * Keep the boxed converter body reachable with those callers. */
  if (fn_module && strcmp(fn_module, "core.math.float") == 0 &&
      fn->as.fn.name &&
      (strcmp(fn->as.fn.name, "floor") == 0 ||
       strcmp(fn->as.fn.name, "ceil") == 0 ||
       strcmp(fn->as.fn.name, "round") == 0))
    ny_native_add_reachable_fn(col, "core.math.float.float");
  /*
   * Native leaf / builtin-alloc names
   * (print, addr_of, borrow, float, malloc,
   * free, ...) are lowered directly to
   * runtime calls in the shared-NYIR path,
   * so their stdlib bodies must not be
   * force-built: those bodies use NY_E_LIST
   * / NY_E_MEMBER constructs the shared
   * lowerer does not support yet.  `zalloc`
   * is retained because modules also pass
   * it as a function value.
   */
  const char *leaf = ny_name_leaf(name);
  if (ny_is_stdlib_tok(fn->tok) && core_runtime_module &&
      ((!boxed_float_converter &&
        ny_native_leaf_kind(leaf) != NY_NATIVE_LEAF_NONE) ||
       (ny_builtin_alloc_kind(leaf) != NY_BUILTIN_ALLOC_NONE &&
        strcmp(leaf, "zalloc") != 0) ||
       nyr_stdlib_call_lowered_inline(name))) {
    ny_native_neg_put(col, scope_mod, scope_src, name, neg_h);
    {
      return;
    }
  }
  if (ny_native_collector_index_init(col) &&
      ny_native_collector_has_name(col, fn->as.fn.name)) {
    ny_native_neg_put(col, scope_mod, scope_src, name, neg_h);
    {
      return;
    }
  }
  for (size_t i = 0; !col->seen_name_slots && i < col->count; ++i) {
    if (col->funcs[i] == fn ||
        (col->funcs[i]->as.fn.name && fn->as.fn.name &&
         strcmp(col->funcs[i]->as.fn.name, fn->as.fn.name) == 0)) {
      {
        return;
      }
    }
  }
  if (col->count < col->max_funcs) {
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_"
                         "EDGES")) {
      const char *from = col->scope_fn && col->scope_fn->as.fn.name
                             ? col->scope_fn->as.fn.name
                             : "<entry-roots>";
      ny_trace_line("NATIVE_REACHABLE_EDGES", "native-reach %s -> %s [%s]",
                    from, name, fn->as.fn.name);
    }
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE")) {
      /* Compact single-flow report: buffer
       * the names here and print one
       * wrapped line at the collector
       * summary instead of one line per
       * function (hundreds of lines for a
       * hello-world at -vvvvv). */
      size_t len = strlen(ny_reach_flow);
      if (len < sizeof(ny_reach_flow) - 64) {
        if (len)
          ny_reach_flow[len++] = ' ';
        for (const char *p2 = name; *p2 && len < sizeof(ny_reach_flow) - 2;
             ++p2)
          ny_reach_flow[len++] = *p2;
        ny_reach_flow[len] = '\0';
      }
    }
    size_t index = col->count++;
    col->funcs[index] = fn;
    ny_native_collector_record_fn(col, fn, index);
    ny_native_collector_record_name(col, fn->as.fn.name, index);
  } else
    col->overflow = true;
  ny_native_neg_put(col, scope_mod, scope_src, name, neg_h);
  /* The scoped resolver above selects the
   * body that lowering will call. Rooting
   * every stdlib declaration with the same
   * unqualified spelling defeats
   * reachability for common helpers (and
   * can pull large unrelated hash/cipher
   * dependency graphs into an otherwise
   * small program). Canonical semantic
   * callees and attached methods are added
   * explicitly at their call sites;
   * unresolved dynamic calls remain on
   * their generic path. */
}

/* A resolved call already identifies its declaration. Keep that identity
 * through reachability collection: suffix lookup by the canonical name can
 * select a same-leaf attached method instead of the imported free function. */
static bool ny_native_add_semantic_callee(ny_native_fn_collector_t *col,
                                          const expr_t *expr) {
  const stmt_t *fn =
      expr && expr->semantic.canonical_callee_stmt &&
              expr->semantic.canonical_callee_stmt->kind == NY_S_FUNC
          ? expr->semantic.canonical_callee_stmt
          : NULL;
  if (!fn)
    {
      return false;
    }
  if (fn->as.fn.is_extern || fn->as.fn.link_name)
    {
      return true;
    }

  const char *name = expr->semantic.canonical_callee;
  if (ny_is_stdlib_tok(fn->tok)) {
    const char *module = ny_native_fn_module(
        ny_native_fn_index_for(col->shared_cache), col->prog, fn);
    bool core_runtime_module =
        module && (strcmp(module, "core") == 0 ||
                   strncmp(module, "core.", sizeof("core.") - 1) == 0);
    /* An `impl` method (`core.str.str.upper`) is called by its own symbol;
     * only the free function of the same leaf is lowered inline. Skipping the
     * body here left typed receivers (`fn f(str a) { a.upper() }`) calling a
     * function that was never built. */
    size_t module_len = module ? strlen(module) : 0;
    const char *decl_name = fn->as.fn.name;
    const char *decl_rest = decl_name;
    if (decl_name && module && strncmp(decl_name, module, module_len) == 0 &&
        decl_name[module_len] == '.')
      decl_rest = decl_name + module_len + 1;
    bool impl_method = decl_rest && strchr(decl_rest, '.') != NULL;
    if (impl_method)
      core_runtime_module = false;
    const char *runtime = name ? nyr_runtime_symbol(name) : NULL;
    if (runtime && core_runtime_module &&
        !ny_native_runtime_stub_yields_to_source(runtime))
      {
        return true;
      }
    const char *leaf = ny_name_leaf(fn->as.fn.name);
    bool boxed_float_converter = module &&
                                 strcmp(module, "core.math.float") == 0 &&
                                 leaf && strcmp(leaf, "float") == 0;
    if (core_runtime_module &&
        ((!boxed_float_converter && leaf &&
          ny_native_leaf_kind(leaf) != NY_NATIVE_LEAF_NONE) ||
         (leaf && ny_builtin_alloc_kind(leaf) != NY_BUILTIN_ALLOC_NONE &&
          strcmp(leaf, "zalloc") != 0) ||
         (name && nyr_stdlib_call_lowered_inline(name))))
      {
        return true;
      }
  }
  ny_native_collector_add_fn(col, fn);
  if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_EDGES")) {
    const char *from = col->scope_fn && col->scope_fn->as.fn.name
                           ? col->scope_fn->as.fn.name
                           : "<entry-roots>";
    ny_trace_line("NATIVE_REACHABLE_EDGES", "native-reach %s -> %s", from,
                  name ? name : fn->as.fn.name);
  }
  {
    return true;
  }
}

/* Synthetic lambda functions are emitted before the enclosing function is
 * lowered.  Discover lexical locals here, while the enclosing function is
 * available, so the lambda's hidden environment ABI is fixed before codegen.
 * The closure materialization path still completes the capture list for
 * unusual contexts, but that late discovery cannot change an already-built
 * lambda's parameter layout. */
static void ny_native_lambda_capture_locals(const stmt_t *s,
                                            const expr_t *lambda_expr,
                                            ny_native_lambda_entry_t *entry,
                                            ny_native_fn_collector_t *col,
                                            unsigned depth) {
  if (!s || !lambda_expr || !entry || !col || depth > 64)
    return;
  switch (s->kind) {
  case NY_S_VAR:
    if (!s->as.var.is_decl)
      return;
    for (size_t i = 0; i < s->as.var.names.len; ++i) {
      const char *name = s->as.var.names.data[i];
      if (!name || !*name || ny_native_lambda_param_named(lambda_expr, name) ||
          !nyr_stmt_uses_ident(lambda_expr->as.lambda.body, name))
        continue;
      /* Do not capture a same-named declaration that appears after the
       * closure.  AST nodes from one function share the source file and carry
       * stable line/column positions. */
      if (s->tok.filename && lambda_expr->tok.filename &&
          strcmp(s->tok.filename, lambda_expr->tok.filename) == 0 &&
          (s->tok.line > lambda_expr->tok.line ||
           (s->tok.line == lambda_expr->tok.line &&
            s->tok.col > lambda_expr->tok.col)))
        continue;
      if (!ny_native_lambda_capture_add(entry, name))
        return;
      size_t ci = 0;
      while (ci < entry->capture_count &&
             strcmp(entry->capture_names[ci], name) != 0)
        ++ci;
      if (ci >= entry->capture_count || i >= s->as.var.exprs.len)
        continue;
      const expr_t *init = s->as.var.exprs.data[i];
      if (!init)
        continue;
      nyr_builder_impl_t probe = {
          .prog = col->prog,
          .options = col->opt,
          .module_name = col->scope_fn
                             ? ny_native_fn_module(
                                   ny_native_fn_index_for(col->shared_cache),
                                   col->prog, col->scope_fn)
                             : NULL,
          .source_file = s->tok.filename,
          .cache_owner = col->shared_cache};
      nyr_local_t *dst = &entry->capture_types[ci];
      memset(dst, 0, sizeof(*dst));
      dst->is_list = nyr_expr_is_list(&probe, init);
      dst->is_dyn_list = nyr_expr_is_dyn_list(&probe, init);
      dst->is_cstr = nyr_expr_is_cstr(&probe, (expr_t *)init);
      dst->is_bytes = nyr_expr_is_bytes(&probe, init);
      dst->is_dict = nyr_expr_is_dict(&probe, init);
      dst->is_any = nyr_expr_is_any(&probe, (expr_t *)init);
      dst->is_f64 = nyr_expr_is_f64(&probe, init);
      dst->is_f32 = nyr_expr_is_f32(&probe, init);
      dst->is_bool = nyr_expr_is_bool(&probe, (expr_t *)init);
      if (init->semantic.resolved) {
        dst->semantic_rep = init->semantic.rep;
        dst->semantic_ownership = init->semantic.ownership;
        dst->alias_class = init->semantic.alias_class;
        dst->semantic_mutable = init->semantic.mutable_value;
      } else if ((init->kind == NY_E_LITERAL &&
                  init->as.literal.kind == NY_LIT_INT &&
                  init->tok.kind != NY_T_NIL) ||
                 nyr_expr_is_raw_int(init)) {
        dst->semantic_rep = NY_SEM_REP_RAW_INT;
      }
      if (entry->defer_body &&
          (nyr_stmt_assigns_ident(entry->defer_body, name) ||
           dst->semantic_mutable))
        dst->capture_by_ref = true;
    }
    break;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      ny_native_lambda_capture_locals(s->as.block.body.data[i], lambda_expr,
                                      entry, col, depth + 1);
    break;
  case NY_S_IF:
    ny_native_lambda_capture_locals(s->as.iff.init, lambda_expr, entry, col,
                                    depth + 1);
    ny_native_lambda_capture_locals(s->as.iff.conseq, lambda_expr, entry, col,
                                    depth + 1);
    ny_native_lambda_capture_locals(s->as.iff.alt, lambda_expr, entry, col,
                                    depth + 1);
    break;
  case NY_S_WHILE:
    ny_native_lambda_capture_locals(s->as.whl.init, lambda_expr, entry, col,
                                    depth + 1);
    ny_native_lambda_capture_locals(s->as.whl.body, lambda_expr, entry, col,
                                    depth + 1);
    ny_native_lambda_capture_locals(s->as.whl.update, lambda_expr, entry, col,
                                    depth + 1);
    break;
  case NY_S_FOR:
    ny_native_lambda_capture_locals(s->as.fr.init, lambda_expr, entry, col,
                                    depth + 1);
    ny_native_lambda_capture_locals(s->as.fr.body, lambda_expr, entry, col,
                                    depth + 1);
    ny_native_lambda_capture_locals(s->as.fr.update, lambda_expr, entry, col,
                                    depth + 1);
    break;
  case NY_S_TRY:
    ny_native_lambda_capture_locals(s->as.tr.body, lambda_expr, entry, col,
                                    depth + 1);
    ny_native_lambda_capture_locals(s->as.tr.handler, lambda_expr, entry, col,
                                    depth + 1);
    break;
  case NY_S_GUARD:
    ny_native_lambda_capture_locals(s->as.guard.fallback, lambda_expr, entry,
                                    col, depth + 1);
    break;
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len; ++i)
      ny_native_lambda_capture_locals(s->as.match.arms.data[i].conseq,
                                      lambda_expr, entry, col, depth + 1);
    ny_native_lambda_capture_locals(s->as.match.default_conseq, lambda_expr,
                                    entry, col, depth + 1);
    break;
  case NY_S_MODULE:
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_native_lambda_capture_locals(s->as.module.body.data[i], lambda_expr,
                                      entry, col, depth + 1);
    break;
  default:
    break;
  }
}

/* `alias.VALUE` read through a module alias: a folded `def` is lowered
 * inline at the read, so the calls in its initializer are reachable from
 * here (`def X = other.mk(...)` in an imported module left `mk` unemitted:
 * "unresolved symbol ny_fn_...mk"). The identifier path does the same for
 * bare names. */
static const stmt_t *ny_reach_find_module_cached(ny_native_fn_collector_t *col,
                                                 nyr_builder_impl_t *probe,
                                                 const char *mod_path) {
  uint64_t h = UINT64_C(1469598103934665603);
  h = ny_reach_hash_mix_ptr(h, probe->module_name);
  h = ny_reach_hash_mix_ptr(h, probe->source_file);
  h = ny_reach_hash_mix_str(h, mod_path);
  if (!h)
    h = 1u;
  if (col->modwalk_slots && col->modwalk_len) {
    size_t mask = col->modwalk_cap - 1u;
    size_t pos = (size_t)h & mask;
    for (; col->modwalk_slots[pos].hash; pos = (pos + 1u) & mask) {
      const ny_reach_modwalk_slot_t *s = &col->modwalk_slots[pos];
      if (s->hash == h && s->scope_module == probe->module_name &&
          s->tok_source == probe->source_file &&
          strcmp(s->mod_path, mod_path) == 0)
        return s->mod;
    }
  }
  const stmt_t *mod = nyr_find_module_walk_in_prog(probe, col->prog, mod_path);
  if ((col->modwalk_len + 1u) * 10u >= col->modwalk_cap * 7u) {
    size_t cap = col->modwalk_cap ? col->modwalk_cap * 2u : 1024u;
    ny_reach_modwalk_slot_t *t = calloc(cap, sizeof(*t));
    if (!t)
      return mod;
    size_t mask = cap - 1u;
    for (size_t i = 0; i < col->modwalk_cap; ++i) {
      if (!col->modwalk_slots[i].hash)
        continue;
      size_t pos = (size_t)col->modwalk_slots[i].hash & mask;
      while (t[pos].hash)
        pos = (pos + 1u) & mask;
      t[pos] = col->modwalk_slots[i];
    }
    free(col->modwalk_slots);
    col->modwalk_slots = t;
    col->modwalk_cap = cap;
  }
  const char *dup = ny_reach_arena_strdup(col, mod_path);
  if (!dup)
    return mod;
  size_t mask = col->modwalk_cap - 1u;
  size_t pos = (size_t)h & mask;
  while (col->modwalk_slots[pos].hash)
    pos = (pos + 1u) & mask;
  col->modwalk_slots[pos] = (ny_reach_modwalk_slot_t){
      .hash = h,
      .scope_module = probe->module_name,
      .tok_source = probe->source_file,
      .mod_path = dup,
      .mod = mod};
  col->modwalk_len++;
  return mod;
}

static bool ny_reach_minit_has(ny_native_fn_collector_t *col, const char *mod,
                               const char *src, const char *path,
                               const char *member, uint64_t *hash_out) {
  uint64_t h = UINT64_C(1469598103934665603);
  h = ny_reach_hash_mix_ptr(h, mod);
  h = ny_reach_hash_mix_ptr(h, src);
  h = ny_reach_hash_mix_str(h, path);
  h = (h ^ 0xffu) * UINT64_C(1099511628211);
  h = ny_reach_hash_mix_str(h, member);
  if (!h)
    h = 1u;
  if (hash_out)
    *hash_out = h;
  if (!col->minit_done_slots || !col->minit_done_len)
    return false;
  size_t mask = col->minit_done_cap - 1u;
  size_t pos = (size_t)h & mask;
  for (; col->minit_done_slots[pos].hash; pos = (pos + 1u) & mask) {
    const ny_reach_minit_slot_t *s = &col->minit_done_slots[pos];
    if (s->hash == h && s->scope_module == mod && s->tok_source == src &&
        (s->member == member || strcmp(s->member, member) == 0) &&
        strcmp(s->path, path) == 0)
      return true;
  }
  return false;
}

static void ny_reach_minit_put(ny_native_fn_collector_t *col, const char *mod,
                               const char *src, const char *path,
                               const char *member, uint64_t h) {
  if (col->overflow)
    return;
  if ((col->minit_done_len + 1u) * 10u >= col->minit_done_cap * 7u) {
    size_t cap = col->minit_done_cap ? col->minit_done_cap * 2u : 4096u;
    ny_reach_minit_slot_t *t = calloc(cap, sizeof(*t));
    if (!t)
      return;
    size_t mask = cap - 1u;
    for (size_t i = 0; i < col->minit_done_cap; ++i) {
      if (!col->minit_done_slots[i].hash)
        continue;
      size_t pos = (size_t)col->minit_done_slots[i].hash & mask;
      while (t[pos].hash)
        pos = (pos + 1u) & mask;
      t[pos] = col->minit_done_slots[i];
    }
    free(col->minit_done_slots);
    col->minit_done_slots = t;
    col->minit_done_cap = cap;
  }
  const char *dup = ny_reach_arena_strdup(col, path);
  if (!dup)
    return;
  size_t mask = col->minit_done_cap - 1u;
  size_t pos = (size_t)h & mask;
  while (col->minit_done_slots[pos].hash)
    pos = (pos + 1u) & mask;
  col->minit_done_slots[pos] = (ny_reach_minit_slot_t){
      .hash = h,
      .scope_module = mod,
      .tok_source = src,
      .path = dup,
      .member = member};
  col->minit_done_len++;
}

static void ny_native_scan_member_global_initializer(const expr_t *e,
                                                     ny_native_fn_collector_t *col) {
  if (!e || !col || e->kind != NY_E_MEMBER || !e->as.member.name ||
      !e->as.member.target)
    return;
  char path[512];
  if (!nyr_qualified_expr(e->as.member.target, path, sizeof(path)))
    return;
  const char *scope_mod = ny_native_collector_scope_module(col);
  uint64_t mh = 0;
  if (ny_reach_minit_has(col, scope_mod, e->tok.filename, path,
                         e->as.member.name, &mh))
    return;
  nyr_builder_impl_t probe = {.prog = col->prog,
                              .options = col->opt,
                              .module_name = scope_mod,
                              .source_file = e->tok.filename,
                              .cache_owner = col->shared_cache};
  char root[256];
  const char *dot = strchr(path, '.');
  size_t root_len = dot ? (size_t)(dot - path) : strlen(path);
  if (root_len == 0 || root_len >= sizeof(root)) {
    ny_reach_minit_put(col, scope_mod, e->tok.filename, path, e->as.member.name,
                       mh);
    return;
  }
  memcpy(root, path, root_len);
  root[root_len] = '\0';
  const char *resolved = nyr_resolve_use_alias(&probe, root);
  char module_path[768];
  int n = snprintf(module_path, sizeof(module_path), "%s%s",
                   resolved ? resolved : root, dot ? dot : "");
  if (n <= 0 || (size_t)n >= sizeof(module_path)) {
    ny_reach_minit_put(col, scope_mod, e->tok.filename, path, e->as.member.name,
                       mh);
    return;
  }
  const stmt_t *mod = ny_reach_find_module_cached(col, &probe, module_path);
  if (!mod) {
    ny_reach_minit_put(col, scope_mod, e->tok.filename, path, e->as.member.name,
                       mh);
    return;
  }
  const expr_t *initializer =
      nyr_find_module_member_in(&probe, mod, e->as.member.name, 0);
  if (initializer == e)
    return; /* Do not cache self-reference; another site may still need to scan it. */
  ny_reach_minit_put(col, scope_mod, e->tok.filename, path, e->as.member.name,
                     mh);
  if (!ny_native_mark_global_initializer(col, initializer))
    return;
  bool was_scanning_initializer = col->scanning_global_initializer;
  col->scanning_global_initializer = true;
  ny_native_scan_expr_for_calls(initializer, col);
  col->scanning_global_initializer = was_scanning_initializer;
}

/* The scalar cast families in nyr_lower_call handle a positional argument
 * directly, before ordinary calls. Do not collect the boxed converter for
 * that exact call form. The boxed body is still required as a function value
 * and for calls within its own module (floor/ceil, for example). */
static bool ny_native_collect_raw_cast(ny_native_fn_collector_t *col,
                                       const expr_t *e) {
  if (!col->funcs || col->is_precompile || col->is_dynlist_prewarm ||
      ny_is_stdlib_tok(e->tok) || e->semantic.member_call_kind != NY_SEM_CALL_NONE ||
      !e->as.call.callee || e->as.call.callee->kind != NY_E_IDENT ||
      e->as.call.args.len != 1 || e->as.call.args.data[0].name)
    return false;
  const char *name = e->as.call.callee->as.ident.name;
  const char *canonical = e->semantic.canonical_callee;
  const stmt_t *fn = e->semantic.canonical_callee_stmt;
  const expr_t *arg = e->as.call.args.data[0].val;
  if (!name || !canonical || !fn || fn->kind != NY_S_FUNC ||
      !ny_is_stdlib_tok(fn->tok) || fn->as.fn.attr_async_effects_lowered ||
      !arg || !arg->semantic.resolved ||
      (arg->semantic.rep != NY_SEM_REP_RAW_INT &&
       arg->semantic.rep != NY_SEM_REP_F64 && arg->semantic.rep != NY_SEM_REP_F32))
    return false;
  if (!((strcmp(name, "float") == 0 &&
         strcmp(canonical, "core.math.float.float") == 0) ||
        (strcmp(name, "int") == 0 &&
         strcmp(canonical, "core.math.float.int") == 0)))
    return false;
  const char *module = ny_native_fn_module(
      ny_native_fn_index_for(col->shared_cache), col->prog, fn);
  if (!module || strcmp(module, "core.math.float") != 0 ||
      ny_native_collector_ident_is_local(col, name))
    return false;
  nyr_builder_impl_t probe = {
      .prog = col->prog,
      .options = col->opt,
      .module_name = ny_native_collector_scope_module(col),
      .source_file = col->scope_fn ? col->scope_fn->tok.filename : e->tok.filename,
      .cache_owner = col->shared_cache};
  return !nyr_user_defined_fn(&probe, name) &&
         !nyr_find_top_level_value(&probe, name);
}

static void ny_native_scan_expr_for_calls(const expr_t *e,
                                          ny_native_fn_collector_t *col) {
  if (!e || !col)
    return;
  /* Precompiles must still follow identifier references to function values
   * and module-global initializers through the scoped, cycle-bounded path
   * below. The remaining fast paths only need a syntax walk. Prewarm records
   * call argument shapes;
   * running reachability and operator
   * overload discovery here repeats
   * whole-program work for every expression
   * and can dominate compilation for
   * ordinary function bodies. */
  /* Lambdas keep the full path even in a precompile: their hidden
   * environment is populated here, when the enclosing function's scope is
   * known. The syntax-only fast path created the lambda function but never
   * recorded its captures, so module emission compiled every closure body
   * with unresolved outer names. */
  if ((col->is_precompile && e->kind != NY_E_IDENT &&
       e->kind != NY_E_LAMBDA && e->kind != NY_E_FN) ||
      col->is_dynlist_prewarm) {
    switch (e->kind) {
    case NY_E_CALL:
      if (col->is_precompile) {
        const stmt_t *resolved = e->semantic.canonical_callee_stmt;
        if (resolved && resolved->kind == NY_S_FUNC &&
            !resolved->as.fn.is_extern && !resolved->as.fn.link_name) {
          ny_native_collector_add_fn(col, resolved);
        } else if (e->as.call.callee && e->as.call.callee->kind == NY_E_IDENT &&
                   e->as.call.callee->as.ident.name) {
          ny_native_add_reachable_fn(col, e->as.call.callee->as.ident.name);
        } else if (e->as.call.callee &&
                   e->as.call.callee->kind == NY_E_MEMBER) {
          bool qualified = ny_native_scan_qualified_call(
              col, e->as.call.callee->as.member.target,
              e->as.call.callee->as.member.name);
          if (!qualified && e->semantic.canonical_callee)
            ny_native_add_reachable_fn(col, e->semantic.canonical_callee);
        }
      }
      if (col->is_dynlist_prewarm && e->as.call.callee &&
          e->as.call.callee->kind == NY_E_IDENT &&
          e->as.call.callee->as.ident.name) {
        for (size_t ai = 0; ai < e->as.call.args.len; ++ai)
          if (nyr_expr_has_dyn_list_shape_in_scope(
                  col->prog, col, col->query_scope,
                  e->as.call.args.data[ai].val, 0))
            ny_native_dynlist_note_call(col->shared_cache,
                                        e->as.call.callee->as.ident.name, ai);
      }
      if (!col->is_dynlist_prewarm && e->as.call.callee &&
          (e->as.call.callee->kind == NY_E_FN ||
           e->as.call.callee->kind == NY_E_LAMBDA)) {
        stmt_t *lambda = ny_native_lambda_create(
            ny_native_lambda_cache_for(col->shared_cache), e->as.call.callee);
        if (lambda)
          ny_native_collector_add_fn(col, lambda);
      }
      if (e->as.call.callee)
        ny_native_scan_expr_for_calls(e->as.call.callee, col);
      for (size_t i = 0; i < e->as.call.args.len; ++i) {
        const expr_t *arg = e->as.call.args.data[i].val;
        if (!col->is_dynlist_prewarm && arg && arg->semantic.resolved &&
            arg->semantic.rep == NY_SEM_REP_CLOSURE) {
          if (arg->kind == NY_E_FN || arg->kind == NY_E_LAMBDA) {
            stmt_t *lambda = ny_native_lambda_create(
                ny_native_lambda_cache_for(col->shared_cache), arg);
            if (lambda)
              ny_native_collector_add_fn(col, lambda);
          }
        }
        ny_native_scan_expr_for_calls(arg, col);
      }
      break;
    case NY_E_MEMCALL:
      if (col->is_precompile) {
        const stmt_t *resolved = e->semantic.canonical_callee_stmt;
        if (resolved && resolved->kind == NY_S_FUNC &&
            !resolved->as.fn.is_extern && !resolved->as.fn.link_name) {
          ny_native_collector_add_fn(col, resolved);
        } else if (e->as.memcall.target && e->as.memcall.name) {
          bool qualified = ny_native_scan_qualified_call(
              col, e->as.memcall.target, e->as.memcall.name);
          if (!qualified) {
            /* Module artifacts seed every attached method in the selected
             * module set. Re-resolving each unannotated method receiver here
             * performs repeated local type inference across the entire
             * stdlib without adding any new roots. */
            const bool methods_are_seeded =
                col->opt && col->opt->emit_module && *col->opt->emit_module;
            if (!methods_are_seeded) {
              const stmt_t *attached = ny_native_collector_attached_method(
                  col, e->as.memcall.target, e->as.memcall.name);
              if (attached)
                ny_native_collector_add_fn(col, attached);
            }
            if (!qualified && e->semantic.canonical_callee)
              ny_native_add_reachable_fn(col, e->semantic.canonical_callee);
          }
        }
      }
      ny_native_scan_expr_for_calls(e->as.memcall.target, col);
      for (size_t i = 0; i < e->as.memcall.args.len; ++i)
        ny_native_scan_expr_for_calls(e->as.memcall.args.data[i].val, col);
      break;
    case NY_E_MEMBER:
      ny_native_scan_expr_for_calls(e->as.member.target, col);
      break;
    case NY_E_UNARY:
      ny_native_scan_expr_for_calls(e->as.unary.right, col);
      break;
    case NY_E_BINARY:
    case NY_E_LOGICAL:
      ny_native_scan_expr_for_calls(
          e->kind == NY_E_BINARY ? e->as.binary.left : e->as.logical.left, col);
      ny_native_scan_expr_for_calls(
          e->kind == NY_E_BINARY ? e->as.binary.right : e->as.logical.right,
          col);
      break;
    case NY_E_TERNARY:
      ny_native_scan_expr_for_calls(e->as.ternary.cond, col);
      ny_native_scan_expr_for_calls(e->as.ternary.true_expr, col);
      ny_native_scan_expr_for_calls(e->as.ternary.false_expr, col);
      break;
    case NY_E_LIST:
    case NY_E_TUPLE:
    case NY_E_SET:
      for (size_t i = 0; i < e->as.list_like.len; ++i)
        ny_native_scan_expr_for_calls(e->as.list_like.data[i], col);
      break;
    case NY_E_DICT:
      for (size_t i = 0; i < e->as.dict.pairs.len; ++i) {
        ny_native_scan_expr_for_calls(e->as.dict.pairs.data[i].key, col);
        ny_native_scan_expr_for_calls(e->as.dict.pairs.data[i].value, col);
      }
      break;
    case NY_E_INDEX:
      ny_native_scan_expr_for_calls(e->as.index.target, col);
      ny_native_scan_expr_for_calls(e->as.index.start, col);
      ny_native_scan_expr_for_calls(e->as.index.stop, col);
      ny_native_scan_expr_for_calls(e->as.index.step, col);
      break;
    case NY_E_MATCH: {
      stmt_t match_stmt = {
          .kind = NY_S_MATCH, .tok = e->tok, .as = {.match = e->as.match}};
      size_t static_arm = 0;
      int static_selection = nyr_static_match_arm(&match_stmt, &static_arm);
      if (static_selection == 1) {
        ny_native_scan_stmt_for_calls(e->as.match.arms.data[static_arm].conseq,
                                      col);
        break;
      }
      if (static_selection == 2) {
        ny_native_scan_stmt_for_calls(e->as.match.default_conseq, col);
        break;
      }
      ny_native_scan_expr_for_calls(e->as.match.test, col);
      for (size_t i = 0; i < e->as.match.arms.len; ++i) {
        ny_native_scan_expr_for_calls(e->as.match.arms.data[i].guard, col);
        ny_native_scan_stmt_for_calls(e->as.match.arms.data[i].conseq, col);
      }
      ny_native_scan_stmt_for_calls(e->as.match.default_conseq, col);
      break;
    }
    case NY_E_LAMBDA:
    case NY_E_FN: {
      if (!col->is_dynlist_prewarm) {
        stmt_t *lambda = ny_native_lambda_create(
            ny_native_lambda_cache_for(col->shared_cache), e);
        if (lambda)
          ny_native_collector_add_fn(col, lambda);
      }
      ny_native_scan_stmt_for_calls(e->as.lambda.body, col);
      break;
    }
    case NY_E_COMPTIME:
      ny_native_scan_stmt_for_calls(e->as.comptime_expr.body, col);
      break;
    case NY_E_FSTRING:
      for (size_t fi = 0; fi < e->as.fstring.parts.len; ++fi)
        if (e->as.fstring.parts.data[fi].kind == NY_FSP_EXPR)
          ny_native_scan_expr_for_calls(e->as.fstring.parts.data[fi].as.e, col);
      break;
    default:
      break;
    }
    return;
  }
  switch (e->kind) {
  case NY_E_IDENT: {
    if (e->as.ident.name && col->funcs && col->max_funcs > 0) {
      const char *name = e->as.ident.name;
      if (!ny_native_collector_ident_is_local(col, name)) {
        const char *scope_mod = ny_native_collector_scope_module(col);
        const char *scope_src =
            col->scope_fn ? col->scope_fn->tok.filename : NULL;
        uint8_t flags =
            (e->semantic.resolved && e->semantic.rep == NY_SEM_REP_CLOSURE)
                ? 1u
                : 0u;
        uint64_t ih = 0;
        if (!ny_reach_ident_has(col, scope_mod, scope_src, e->tok.filename,
                                name, flags, &ih)) {
          ny_native_fn_index_t *fn_idx =
              ny_native_fn_index_for(col->shared_cache);
          bool maybe_fn = (flags != 0) || !fn_idx || !fn_idx->fn_leaf_next ||
                          ny_native_fn_index_might_have_name(fn_idx, name);
          nyr_builder_impl_t source_probe = {.prog = col->prog,
                                             .options = col->opt,
                                             .source_file = e->tok.filename,
                                             .cache_owner = col->shared_cache};
          if (maybe_fn) {
            const stmt_t *source_fn =
                nyr_find_user_function(&source_probe, name);
            if (source_fn && !ny_is_stdlib_tok(source_fn->tok) &&
                !source_fn->as.fn.is_extern && !source_fn->as.fn.link_name)
              ny_native_collector_add_fn(col, source_fn);
          }

          bool is_fn = (flags != 0);
          if (!is_fn && maybe_fn) {
            bool known = false;
            const stmt_t *cached = ny_native_fn_resolve_cache_get(
                col->shared_cache, name, NULL, &known);
            if (!known) {
              cached = ny_native_fn_cache_lookup_exact_with_builder(
                  col->shared_cache, name);
              ny_native_fn_resolve_cache_put(col->shared_cache, name, NULL,
                                             cached);
            }
            is_fn = (cached != NULL);
          }

          bool self_init = false;
          if (is_fn) {
            ny_native_add_reachable_fn(col, name);
          } else {
            nyr_builder_impl_t probe = {.prog = col->prog,
                                        .options = col->opt,
                                        .module_name = scope_mod,
                                        .source_file = scope_src,
                                        .cache_owner = col->shared_cache};
            if (maybe_fn) {
              const stmt_t *target = nyr_find_user_function(&probe, name);
              if (target && target->kind == NY_S_FUNC && target->as.fn.name &&
                  !target->as.fn.is_extern && !target->as.fn.link_name)
                ny_native_add_reachable_fn(col, target->as.fn.name);
            }

            const expr_t *initializer =
                scope_src ? nyr_find_top_level_value_in_source(&probe, name,
                                                               scope_src)
                          : NULL;
            if (!initializer && scope_mod) {
              size_t mlen = strlen(scope_mod);
              size_t nlen = strlen(name);
              if (mlen + 1 + nlen < 512) {
                char qualified[512];
                memcpy(qualified, scope_mod, mlen);
                qualified[mlen] = '.';
                memcpy(qualified + mlen + 1, name, nlen + 1);
                if (scope_src)
                  initializer = nyr_find_top_level_value_in_source(
                      &probe, qualified, scope_src);
                if (!initializer)
                  initializer = nyr_find_imported_value(&probe, qualified);
              }
            }
            if (!initializer)
              initializer = nyr_find_imported_value(&probe, name);
            if (initializer == e) {
              self_init = true;
            } else if (ny_native_mark_global_initializer(col, initializer)) {
              bool was_scanning_initializer = col->scanning_global_initializer;
              col->scanning_global_initializer = true;
              ny_native_scan_expr_for_calls(initializer, col);
              col->scanning_global_initializer = was_scanning_initializer;
            }
          }
          if (!self_init)
            ny_reach_ident_put(col, scope_mod, scope_src, e->tok.filename, name,
                               flags, ih);
        }
      }
    }
    if (col->scanning_global_initializer && e->as.ident.name) {
      uint64_t gh = 0;
      if (!ny_reach_ident_has(col, NULL, NULL, e->tok.filename,
                              e->as.ident.name, 2u, &gh)) {
        nyr_builder_impl_t probe = {.prog = col->prog,
                                    .options = col->opt,
                                    .source_file = e->tok.filename,
                                    .cache_owner = col->shared_cache};
        const expr_t *initializer =
            probe.source_file ? nyr_find_top_level_value_in_source(
                                    &probe, e->as.ident.name, probe.source_file)
                              : NULL;
        if (!initializer)
          initializer = nyr_find_imported_value(&probe, e->as.ident.name);
        if (initializer != e) {
          ny_reach_ident_put(col, NULL, NULL, e->tok.filename,
                             e->as.ident.name, 2u, gh);
          if (ny_native_mark_global_initializer(col, initializer))
            ny_native_scan_expr_for_calls(initializer, col);
        }
      }
    }
    break;
  }
  case NY_E_CALL: {
    if (ny_native_collect_raw_cast(col, e)) {
      ny_native_scan_expr_for_calls(e->as.call.args.data[0].val, col);
      break;
    }
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE") && col->scope_fn &&
        col->scope_fn->as.fn.name &&
        strcmp(col->scope_fn->as.fn.name, "create_window") == 0 &&
        e->as.call.callee && e->as.call.callee->kind == NY_E_IDENT &&
        e->as.call.callee->as.ident.name &&
        strcmp(e->as.call.callee->as.ident.name, "_x11_open_display") == 0) {
      const stmt_t *resolved = e->semantic.canonical_callee_stmt;
      ny_trace_line("NATIVE_REACHABLE",
                    "native-call-scan %s -> %s canonical=%s declaration=%s",
                    col->scope_fn->as.fn.name, e->as.call.callee->as.ident.name,
                    e->semantic.canonical_callee ? e->semantic.canonical_callee
                                                 : "<none>",
                    resolved && resolved->kind == NY_S_FUNC &&
                            resolved->as.fn.name
                        ? resolved->as.fn.name
                        : "<none>");
    }
    static int debug_call_scan = -1;
    if (debug_call_scan < 0)
      debug_call_scan = getenv("NY_DEBUG_CALL_SCAN") ? 1 : 0;
    if (debug_call_scan && e->as.call.callee &&
        e->as.call.callee->kind == NY_E_MEMBER &&
        e->as.call.callee->as.member.name &&
        strcmp(e->as.call.callee->as.member.name, "add") == 0)
      fprintf(stderr,
              "scan call member add "
              "canonical=%s kind=%d\n",
              e->semantic.canonical_callee ? e->semantic.canonical_callee
                                           : "<null>",
              (int)e->semantic.member_call_kind);
    /* The semantic resolver may retain a
     * canonical attached-method symbol
     * while leaving the surface call kind
     * as NONE (the parser represents
     * `value.method(args)` as an ordinary
     * call whose callee is a member).
     * Reachability must follow the
     * canonical symbol independently of
     * that presentation detail, or the
     * later lowerer can emit a valid method
     * call whose body was never collected.
     */
    const char *semantic_callee = e->semantic.canonical_callee;
    bool semantic_decl_collected = ny_native_add_semantic_callee(col, e);
    /*
     * Lowering calls the explicit import, not the same-file declaration,
     * when that declaration comes after the call (call lowering's
     * position rule: a later `fn code_expr` shadows only later uses). Collect
     * the import too, or its body is never built and the link fails with an
     * undefined ny_fn_core.comp.ast.code_expr.
     */
    const stmt_t *semantic_fn = e->semantic.canonical_callee_stmt;
    if (e->as.call.callee && e->as.call.callee->kind == NY_E_IDENT &&
        e->as.call.callee->as.ident.name && semantic_fn &&
        semantic_fn->kind == NY_S_FUNC && e->tok.filename &&
        semantic_fn->tok.filename &&
        nyr_same_source_file(semantic_fn->tok.filename, e->tok.filename) &&
        semantic_fn->tok.line > e->tok.line) {
      nyr_builder_impl_t import_probe = {
          .prog = col->prog,
          .options = col->opt,
          .module_name = ny_native_collector_scope_module(col),
          .source_file = e->tok.filename,
          .cache_owner = col->shared_cache};
      const stmt_t *imported = nyr_find_imported_function(
          &import_probe, e->as.call.callee->as.ident.name);
      if (imported && imported != semantic_fn &&
          nyr_native_user_fn_accepts_arity(imported, e->as.call.args.len)) {
        expr_t resolved = {0};
        resolved.semantic.canonical_callee = imported->as.fn.name;
        resolved.semantic.canonical_callee_stmt = (stmt_t *)imported;
        (void)ny_native_add_semantic_callee(col, &resolved);
      }
    }
    if (semantic_callee && !semantic_decl_collected) {
      ny_native_add_reachable_fn(col, semantic_callee);
      if (strncmp(semantic_callee, "core.", sizeof("core.") - 1) == 0)
        ny_native_add_reachable_fn(col, semantic_callee + sizeof("core.") - 1);
      else if (strchr(semantic_callee, '.')) {
        char qualified[512];
        int qn =
            snprintf(qualified, sizeof(qualified), "core.%s", semantic_callee);
        if (qn > 0 && (size_t)qn < sizeof(qualified))
          ny_native_add_reachable_fn(col, qualified);
      }
      /* Attached methods can be indexed
       * under their short impl name while
       * the semantic call carries the
       * module-qualified spelling.  Resolve
       * the declaration here so collection
       * and emission use the same body. */
      nyr_builder_impl_t probe = {.prog = col->prog,
                                  .options = col->opt,
                                  .module_name = NULL,
                                  .source_file = NULL,
                                  .cache_owner = col->shared_cache};
      const stmt_t *target = nyr_find_user_function(&probe, semantic_callee);
      if (target && target->kind == NY_S_FUNC && target->as.fn.name)
        ny_native_add_reachable_fn(col, target->as.fn.name);
    }
    if (e->as.call.callee) {
      if (e->as.call.callee->kind == NY_E_IDENT) {
        const char *callee_name = e->as.call.callee->as.ident.name;
        if (callee_name) {
          /*
           * Pre-pass collection: record
           * every (callee, arg-index) whose
           * argument has a dynamic-list
           * shape so per-parameter queries
           * never need to rescan the
           * program.
           */
          if (!col->funcs) {
            for (size_t ai = 0; ai < e->as.call.args.len; ++ai)
              if (nyr_expr_has_dyn_list_shape_in_scope(
                      col->prog, col, col->query_scope,
                      e->as.call.args.data[ai].val, 0))
                ny_native_dynlist_note_call(col->shared_cache, callee_name, ai);
          }
        }
        if (callee_name) {
          bool same_mod_resolved = false;
          const char *module = NULL;
          if (col->scope_fn && !strchr(callee_name, '.')) {
            module = ny_native_collector_scope_module(col);
            if (semantic_decl_collected && semantic_fn &&
                semantic_fn->kind == NY_S_FUNC && semantic_fn->as.fn.name) {
              const char *smod = ny_native_fn_module(
                  ny_native_fn_index_for(col->shared_cache), col->prog,
                  semantic_fn);
              const char *sleaf = ny_name_leaf(semantic_fn->as.fn.name);
              if (module && smod && (smod == module || strcmp(smod, module) == 0) &&
                  sleaf && (sleaf == callee_name || strcmp(sleaf, callee_name) == 0))
                same_mod_resolved = true;
            }
          }
          if (!same_mod_resolved)
            ny_native_add_reachable_fn(col, callee_name);
          /*
           * A bundled stdlib body can call a private helper whose leaf name
           * also exists in the user program. The semantic resolver may bind
           * that leaf to the user function while lowering and emission scope
           * the symbol to the caller's module, so the module-qualified body
           * must be collected too; otherwise the emitted call target is only
           * a declaration and the JIT resolves it to a null address.
           */
          if (module && *module && !same_mod_resolved) {
            bool may_exist_in_module = true;
            ny_native_fn_index_t *fn_idx =
                ny_native_fn_index_for(col->shared_cache);
            if (fn_idx && fn_idx->functions.prog == col->prog &&
                fn_idx->fn_leaf_next) {
              may_exist_in_module = false;
              uint32_t slot =
                  ny_fn_name_hash(callee_name) & (NY_FN_BUCKET_SIZE - 1);
              const int32_t *heads[2] = {fn_idx->fn_leaf_user_buckets,
                                         fn_idx->fn_leaf_stdlib_buckets};
              for (size_t hi = 0; hi < 2 && !may_exist_in_module; ++hi) {
                for (int32_t bi = heads[hi][slot]; bi >= 0;
                     bi = fn_idx->fn_leaf_next[bi]) {
                  const stmt_t *cand = fn_idx->functions.funcs[bi];
                  if (!cand || !cand->as.fn.name ||
                      !ny_native_name_matches(cand->as.fn.name, callee_name))
                    continue;
                  const char *cmod =
                      ny_native_fn_module(fn_idx, col->prog, cand);
                  if (cmod && (cmod == module || strcmp(cmod, module) == 0)) {
                    may_exist_in_module = true;
                    break;
                  }
                }
              }
            }
            if (may_exist_in_module) {
              size_t mlen = strlen(module);
              size_t clen = strlen(callee_name);
              if (mlen + 1 + clen < 512) {
                char scoped[512];
                memcpy(scoped, module, mlen);
                scoped[mlen] = '.';
                memcpy(scoped + mlen + 1, callee_name, clen + 1);
                ny_native_add_reachable_fn(col, scoped);
              }
            }
          }
          const char *dot = strrchr(callee_name, '.');
          if (dot && dot > callee_name) {
            size_t llen = strlen(dot + 1);
            if (5 + llen < 256) {
              char candidate[256];
              memcpy(candidate, "core.", 5);
              memcpy(candidate + 5, dot + 1, llen + 1);
              ny_native_add_reachable_fn(col, candidate);
            }
          }
        }
      } else if (e->as.call.callee->kind == NY_E_MEMBER) {
        const expr_t *mcallee = e->as.call.callee;
        const expr_t *mtarget = mcallee->as.member.target;
        const char *mname = mcallee->as.member.name;
        if (mname && strcmp(mname, "value") == 0 &&
            !mcallee->semantic.canonical_callee_stmt &&
            !col->seen_value_fallback) {
          col->seen_value_fallback = true;
          ny_native_fn_index_t *fn_index =
              ny_native_fn_index_for(col->shared_cache);
          if (ny_native_impl_index_ensure(fn_index, col->prog)) {
            for (size_t i = 0; i < fn_index->impl_stmt_count; ++i)
              ny_native_collect_impl_method_bodies(col, fn_index->impl_stmts[i],
                                                   "value");
          } else {
            for (size_t i = 0; i < col->prog->body.len; ++i)
              ny_native_collect_impl_method_bodies(col, col->prog->body.data[i],
                                                   "value");
          }
        }
        if (mcallee->semantic.canonical_callee)
          ny_native_add_reachable_fn(col, mcallee->semantic.canonical_callee);
        if (mcallee->semantic.canonical_callee_stmt &&
            mcallee->semantic.canonical_callee_stmt->kind == NY_S_FUNC)
          ny_native_collector_add_fn(col, mcallee->semantic.canonical_callee_stmt);
        const char *owner = ny_native_collector_expr_type(col, mtarget);
        if (owner && mname) {
          char qual[512];
          int n = snprintf(qual, sizeof(qual), "%s.%s", owner, mname);
          if (n > 0 && (size_t)n < sizeof(qual))
            ny_native_add_reachable_fn(col, qual);
        }
        const stmt_t *attached =
            mname ? ny_native_collector_attached_method(col, mtarget, mname)
                  : NULL;
        if (attached) {
          ny_native_collector_add_fn(col, attached);
        } else if (mname) {
          ny_native_collector_add_typed_member(col, mtarget, mname);
        }
        if (mname && !ny_native_scan_qualified_call(col, mtarget, mname))
          ny_native_add_reachable_fn(col, mname);
        ny_native_scan_member_global_initializer(mcallee, col);
        /* Callee NY_E_MEMBER is fully handled above; scan only its target. */
        ny_native_scan_expr_for_calls(mtarget, col);
      } else if (e->as.call.callee->kind == NY_E_FN ||
                 e->as.call.callee->kind == NY_E_LAMBDA) {
        stmt_t *lambda = ny_native_lambda_create(
            ny_native_lambda_cache_for(col->shared_cache), e->as.call.callee);
        if (lambda)
          ny_native_collector_add_fn(col, lambda);
        ny_native_scan_expr_for_calls(e->as.call.callee, col);
      } else {
        ny_native_scan_expr_for_calls(e->as.call.callee, col);
      }
    }
    for (size_t i = 0; i < e->as.call.args.len; ++i) {
      const expr_t *arg = e->as.call.args.data[i].val;
      if (arg && arg->semantic.resolved &&
          arg->semantic.rep == NY_SEM_REP_CLOSURE) {
        if (arg->kind == NY_E_IDENT && arg->as.ident.name) {
          ny_native_add_reachable_fn(col, arg->as.ident.name);
        } else if (arg->kind == NY_E_FN || arg->kind == NY_E_LAMBDA) {
          stmt_t *lambda = ny_native_lambda_create(
              ny_native_lambda_cache_for(col->shared_cache), arg);
          if (lambda)
            ny_native_collector_add_fn(col, lambda);
        }
      }
      ny_native_scan_expr_for_calls(arg, col);
    }
    break;
  }
  case NY_E_MEMCALL: {
    /* Lowering binds a member call to the declaration type validation chose
     * (an impl method such as core.str's `str.split`, emitted as
     * core.str.str.split). The name lookups below resolve the same spelling
     * to the free function of that leaf, so collect the selected declaration
     * itself first. An impl declared in `core` (`impl set` -> core.set.sub)
     * shares its emitted name with a sibling module's free function; calls
     * there keep binding to that function, so do not build the impl body. */
    const stmt_t *semantic_decl = e->semantic.canonical_callee_stmt;
    if (semantic_decl && semantic_decl->kind == NY_S_FUNC) {
      const char *emitted = ny_native_emitted_fn_name(
          ny_native_fn_index_for(col->shared_cache), col->prog, col->opt,
          semantic_decl);
      const stmt_t *same_name =
          emitted ? ny_native_fn_cache_lookup_exact_with_builder(
                        col->shared_cache, emitted)
                  : NULL;
      if (!same_name || same_name == semantic_decl)
        ny_native_add_semantic_callee(col, e);
    }
    if (e->semantic.canonical_callee) {
      ny_native_add_reachable_fn(col, e->semantic.canonical_callee);
      if (strncmp(e->semantic.canonical_callee, "core.", sizeof("core.") - 1) ==
          0)
        ny_native_add_reachable_fn(col, e->semantic.canonical_callee +
                                            sizeof("core.") - 1);
    }
    const bool qualified_call =
        e->as.memcall.target && e->as.memcall.name &&
        ny_native_scan_qualified_call(col, e->as.memcall.target,
                                      e->as.memcall.name);
    if (e->as.memcall.name) {
      bool runtime_method = strcmp(e->as.memcall.name, "append") == 0 ||
                            strcmp(e->as.memcall.name, "get") == 0 ||
                            strcmp(e->as.memcall.name, "set") == 0 ||
                            strcmp(e->as.memcall.name, "len") == 0 ||
                            strcmp(e->as.memcall.name, "has") == 0 ||
                            strcmp(e->as.memcall.name, "contains") == 0 ||
                            strcmp(e->as.memcall.name, "exists") == 0 ||
                            strcmp(e->as.memcall.name, "delete") == 0 ||
                            strcmp(e->as.memcall.name, "remove") == 0;
      if (!e->semantic.canonical_callee && !qualified_call && !runtime_method)
        ny_native_add_reachable_fn(col, e->as.memcall.name);
    }
    /*
     * The call site may dispatch a receiver
     * method through the attached-method
     * lookup with an owner-qualified
     * spelling (tuple literals are
     * list-backed, so `(1, 2, 3).first()`
     * emits list.first while the semantic
     * canonical names the tuple overload).
     * Collect the same attached-method
     * target the emitter can choose so the
     * body exists under the emitted symbol.
     */
    if (e->as.memcall.target && e->as.memcall.name && !qualified_call) {
      const stmt_t *attached = ny_native_collector_attached_method(
          col, e->as.memcall.target, e->as.memcall.name);
      if (attached)
        ny_native_collector_add_fn(col, attached);
      /* The general `any` implementation
       * may be returned even when the
       * receiver has a concrete declared
       * type. Lowering can select the
       * concrete owner implementation from
       * its local facts, so retain that
       * same owner-qualified body as well.
       */
      ny_native_collector_add_typed_member(col, e->as.memcall.target,
                                           e->as.memcall.name);
    }
    ny_native_scan_expr_for_calls(e->as.memcall.target, col);
    for (size_t i = 0; i < e->as.memcall.args.len; ++i)
      ny_native_scan_expr_for_calls(e->as.memcall.args.data[i].val, col);
    break;
  }
  case NY_E_MEMBER: {
    if (col->is_dynlist_prewarm) {
      ny_native_scan_expr_for_calls(e->as.member.target, col);
      break;
    }
    if (e->as.member.name && strcmp(e->as.member.name, "value") == 0 &&
        !e->semantic.canonical_callee_stmt && !col->seen_value_fallback) {
      /*
       * Narrow fan-out 2026-10-11: `value` reads that lack a resolved body
       * lower to single-argument attached calls once flow typing narrows
       * the receiver. Collect same-leaf single-parameter bodies so those
       * late-synthesized calls link. Bounded: only impl methods named
       * exactly `value` taking exactly one parameter.
       */
      col->seen_value_fallback = true;
      ny_native_fn_index_t *fn_index =
          ny_native_fn_index_for(col->shared_cache);
      if (ny_native_impl_index_ensure(fn_index, col->prog)) {
        for (size_t i = 0; i < fn_index->impl_stmt_count; ++i)
          ny_native_collect_impl_method_bodies(col, fn_index->impl_stmts[i],
                                               "value");
      } else {
        for (size_t i = 0; i < col->prog->body.len; ++i)
          ny_native_collect_impl_method_bodies(col, col->prog->body.data[i],
                                               "value");
      }
    }
    if (e->semantic.canonical_callee)
      ny_native_add_reachable_fn(col, e->semantic.canonical_callee);
    /* A method used as a property is
     * emitted as a zero-argument call by
     * the native lowerer (for example
     * `field.degree`).  Follow the exact
     * attached declaration selected for
     * this receiver; leaf-name collection
     * alone can miss module-qualified impl
     * methods and leave an unresolved LLVM
     * call. */
    if (e->semantic.canonical_callee_stmt &&
        e->semantic.canonical_callee_stmt->kind == NY_S_FUNC)
      ny_native_collector_add_fn(col, e->semantic.canonical_callee_stmt);
    bool qualified_member =
        e->as.member.name &&
        ny_native_scan_qualified_call(col, e->as.member.target,
                                      e->as.member.name);
    if (e->as.member.name && !qualified_member) {
      const stmt_t *attached = ny_native_collector_attached_method(
          col, e->as.member.target, e->as.member.name);
      if (attached) {
        ny_native_collector_add_fn(col, attached);
      } else {
        ny_native_collector_add_typed_member(col, e->as.member.target,
                                             e->as.member.name);
      }
      /* Type/impl member dispatch often has
       * a local receiver, so it cannot be
       * reconstructed as an alias-qualified
       * expression by this syntax pass.
       * Resolve the method leaf and let the
       * bounded scoped fan-out in
       * ny_native_add_reachable_fn retain
       * ambiguous impl bodies. */
      ny_native_add_reachable_fn(col, e->as.member.name);
    }
    ny_native_scan_member_global_initializer(e, col);
    ny_native_scan_expr_for_calls(e->as.member.target, col);
    break;
  }
  case NY_E_UNARY:
    ny_native_scan_expr_for_calls(e->as.unary.right, col);
    break;
  case NY_E_BINARY:
    if (!col->is_dynlist_prewarm && e->as.binary.op) {
      if (e->as.binary.op[0] == '*' && e->as.binary.op[1] == '*' &&
          e->as.binary.op[2] == '\0')
        ny_native_add_reachable_fn(col, "core.pow");
      const stmt_t *method = ny_native_collector_operator(col, e);
      if (method)
        ny_native_collector_add_fn(col, method);
      /* Root the selected overload above.
       * Rooting every same-owner operator
       * from every loaded module pulled
       * unrelated stdlib routines into each
       * native compilation unit. Unknown or
       * dynamic operators remain on the
       * generic lowering path; uncertainty
       * is not a reachability proof. */
    }
    ny_native_scan_expr_for_calls(e->as.binary.left, col);
    ny_native_scan_expr_for_calls(e->as.binary.right, col);
    break;
  case NY_E_LOGICAL:
    ny_native_scan_expr_for_calls(e->as.logical.left, col);
    ny_native_scan_expr_for_calls(e->as.logical.right, col);
    break;
  case NY_E_TERNARY: {
    const expr_t *branches[] = {e->as.ternary.true_expr,
                                e->as.ternary.false_expr};
    for (size_t i = 0; i < sizeof(branches) / sizeof(branches[0]); ++i)
      if (branches[i] && branches[i]->kind == NY_E_IDENT &&
          branches[i]->as.ident.name)
        ny_native_add_reachable_fn(col, branches[i]->as.ident.name);
    ny_native_scan_expr_for_calls(e->as.ternary.cond, col);
    ny_native_scan_expr_for_calls(e->as.ternary.true_expr, col);
    ny_native_scan_expr_for_calls(e->as.ternary.false_expr, col);
    break;
  }
  case NY_E_LIST:
  case NY_E_TUPLE:
  case NY_E_SET:
    for (size_t i = 0; i < e->as.list_like.len; ++i)
      ny_native_scan_expr_for_calls(e->as.list_like.data[i], col);
    break;
  case NY_E_DICT:
    for (size_t i = 0; i < e->as.dict.pairs.len; ++i) {
      ny_native_scan_expr_for_calls(e->as.dict.pairs.data[i].key, col);
      ny_native_scan_expr_for_calls(e->as.dict.pairs.data[i].value, col);
    }
    break;
  case NY_E_INDEX:
    ny_native_scan_expr_for_calls(e->as.index.target, col);
    ny_native_scan_expr_for_calls(e->as.index.start, col);
    ny_native_scan_expr_for_calls(e->as.index.stop, col);
    ny_native_scan_expr_for_calls(e->as.index.step, col);
    break;
  case NY_E_MATCH: {
    stmt_t match_stmt = {
        .kind = NY_S_MATCH, .tok = e->tok, .as = {.match = e->as.match}};
    size_t static_arm = 0;
    int static_selection = nyr_static_match_arm(&match_stmt, &static_arm);
    if (static_selection == 1) {
      ny_native_scan_stmt_for_calls(e->as.match.arms.data[static_arm].conseq,
                                    col);
      break;
    }
    if (static_selection == 2) {
      ny_native_scan_stmt_for_calls(e->as.match.default_conseq, col);
      break;
    }
    ny_native_scan_expr_for_calls(e->as.match.test, col);
    for (size_t i = 0; i < e->as.match.arms.len; ++i) {
      ny_native_scan_expr_for_calls(e->as.match.arms.data[i].guard, col);
      ny_native_scan_stmt_for_calls(e->as.match.arms.data[i].conseq, col);
    }
    ny_native_scan_stmt_for_calls(e->as.match.default_conseq, col);
    break;
  }
  case NY_E_LAMBDA:
  case NY_E_FN: {
    stmt_t *lambda = ny_native_lambda_create(
        ny_native_lambda_cache_for(col->shared_cache), e);
    if (lambda) {
      ny_native_lambda_entry_t *entry = ny_native_lambda_find(
          ny_native_lambda_cache_for(col->shared_cache), e);
      /* Function parameters are the common
       * enclosing captures.  Record them
       * during reachability so the lambda
       * body is built with its hidden env
       * parameter before function lowering
       * starts. */
      if (entry && col->scope_fn) {
        for (size_t i = 0; i < col->scope_fn->as.fn.params.len; ++i) {
          const char *name = col->scope_fn->as.fn.params.data[i].name;
          if (!name || ny_native_lambda_param_named(e, name) ||
              !nyr_stmt_uses_ident(e->as.lambda.body, name))
            continue;
          if (!ny_native_lambda_capture_add(entry, name))
            break;
          size_t ci = 0;
          while (ci < entry->capture_count &&
                 strcmp(entry->capture_names[ci], name) != 0)
            ++ci;
          if (ci >= entry->capture_count)
            continue;
          nyr_param_abi_t param_abi;
          if (!nyr_param_abi(col->shared_cache, col->scope_fn, i, &param_abi))
            continue;
          const param_t *param = &col->scope_fn->as.fn.params.data[i];
          nyr_local_t *dst = &entry->capture_types[ci];
          memset(dst, 0, sizeof(*dst));
          dst->is_list = param_abi.is_list;
          dst->is_dyn_list = param_abi.dynamic_sequence;
          dst->is_cstr = param_abi.is_str;
          dst->is_bytes = ny_native_type_name_is_bytes(param->type);
          dst->is_dict = param->type && strcmp(param->type, "dict") == 0;
          dst->is_any = param_abi.is_any;
          dst->is_f64 = param_abi.value_type == NYIR_PARAM_F64;
          dst->is_f32 = param_abi.value_type == NYIR_PARAM_F32;
          dst->is_bool = ny_type_name_is_bool(param->type);
          dst->semantic_rep =
              param->semantic.resolved ? param->semantic.rep : param_abi.rep;
          dst->semantic_ownership = param->semantic.ownership;
          dst->alias_class = param->semantic.alias_class;
          dst->semantic_mutable = param->semantic.mutable_value;
        }
        ny_native_lambda_capture_locals(col->scope_fn->as.fn.body, e, entry,
                                        col, 0);
      }
      /*
       * Top-level `def`/`mut` bindings live
       * in rt_main locals, not in the
       * global symbol table.  Discover
       * those captures during reachability,
       * before generated lambda functions
       * are lowered.  Waiting until the
       * closure value is materialized in
       * rt_main is too late: the synthetic
       * lambda would already have been
       * compiled without its hidden env
       * parameter, so the closure
       * trampoline shifts every real
       * argument by one slot (the classic
       * `range(4).map(fn(i){ i + base })`
       * failure).
       */
      if (entry && !col->scope_fn && col->prog) {
        nyr_builder_impl_t probe = {
            .prog = col->prog,
            .options = col->opt,
            .source_file = col->query_scope ? col->query_scope->tok.filename
                                            : e->tok.filename,
            .cache_owner = col->shared_cache};
        for (size_t si = 0; si < col->prog->body.len; ++si) {
          const stmt_t *decl = col->prog->body.data[si];
          if (!decl || decl->kind != NY_S_VAR)
            continue;
          for (size_t vi = 0; vi < decl->as.var.names.len; ++vi) {
            const char *name = decl->as.var.names.data[vi];
            if (!name || !*name || ny_native_lambda_param_named(e, name) ||
                /* Root `mut` bindings are
                 * module cells, not lexical
                 * values. Capturing their
                 * current payload would
                 * turn a shared global into
                 * a stale closure snapshot
                 * (and cannot represent
                 * non-local container
                 * values reliably).  Let
                 * the lambda resolve the
                 * registered global symbol
                 * at its use site. */
                /* Both the initial `mut`
                 * binding and later root
                 * assignments are emitted
                 * as module-cell
                 * operations. */
                decl->as.var.is_mut || !decl->as.var.is_decl ||
                !nyr_stmt_uses_ident(e->as.lambda.body, name))
              continue;
            if (!ny_native_lambda_capture_add(entry, name))
              break;
            size_t ci = 0;
            while (ci < entry->capture_count &&
                   strcmp(entry->capture_names[ci], name) != 0)
              ++ci;
            if (ci >= entry->capture_count)
              continue;
            const expr_t *init = vi < decl->as.var.exprs.len
                                     ? decl->as.var.exprs.data[vi]
                                     : nyr_find_top_level_value(&probe, name);
            if (!init)
              continue;
            nyr_local_t *dst = &entry->capture_types[ci];
            memset(dst, 0, sizeof(*dst));
            dst->is_list = nyr_expr_is_list(&probe, init);
            dst->is_dyn_list = nyr_expr_is_dyn_list(&probe, init);
            dst->is_cstr = nyr_expr_is_cstr(&probe, (expr_t *)init);
            dst->is_bytes = nyr_expr_is_bytes(&probe, init);
            dst->is_dict = nyr_expr_is_dict(&probe, init);
            dst->is_any = nyr_expr_is_any(&probe, (expr_t *)init);
            dst->is_f64 = nyr_expr_is_f64(&probe, init);
            dst->is_f32 = nyr_expr_is_f32(&probe, init);
            dst->is_bool = nyr_expr_is_bool(&probe, (expr_t *)init);
            if (init->semantic.resolved) {
              dst->semantic_rep = init->semantic.rep;
              dst->semantic_ownership = init->semantic.ownership;
              dst->alias_class = init->semantic.alias_class;
              dst->semantic_mutable = init->semantic.mutable_value;
            } else if ((init->kind == NY_E_LITERAL &&
                        init->as.literal.kind == NY_LIT_INT &&
                        init->tok.kind != NY_T_NIL) ||
                       nyr_expr_is_raw_int(init)) {
              dst->semantic_rep = NY_SEM_REP_RAW_INT;
            }
          }
        }
      }
      ny_native_collector_add_fn(col, lambda);
    }
    ny_native_scan_stmt_for_calls(e->as.lambda.body, col);
    break;
  }
  case NY_E_COMPTIME:
    /* Comptime blocks can contain ordinary
     * calls and lambdas whose code is still
     * emitted by the native backend.
     * Reachability must descend into the
     * block before synthetic lambda
     * functions are lowered; otherwise a
     * `comptime{ xs.map(fn(v){ ... }) }`
     * silently loses its callback. */
    ny_native_scan_stmt_for_calls(e->as.comptime_expr.body, col);
    break;
  case NY_E_FSTRING:
    /*
     * Callees referenced only inside an
     * f-string interpolation are real
     * calls: assert_type formats
     * {_type_spec_to_str(spec)} and
     * {type_name(x)}, and both bodies must
     * stay reachable for linking.
     */
    for (size_t fi = 0; fi < e->as.fstring.parts.len; ++fi)
      if (e->as.fstring.parts.data[fi].kind == NY_FSP_EXPR)
        ny_native_scan_expr_for_calls(e->as.fstring.parts.data[fi].as.e, col);
    break;
  default:
    break;
  }
}
/*
 * Memoization for dyn-list parameter
 * queries. Each query rescans the ENTIRE
 * program AST, and the query fires once per
 * list-typed parameter of every lowered
 * function: O(functions x params x program)
 * node visits. Real modules
 * (core.os.render alone is ~3k lines with
 * hundreds of functions) turned that into
 * minutes of pure scanning.
 *
 * The cache is populated by ONE
 * whole-program pre-pass
 * (ny_native_dynlist_prewarm) that records
 * every callee/argument-index pair whose
 * call-site argument has a dynamic-list
 * shape; lookups are then O(1). Cleared
 * with the other session-lifetime native
 * pools.
 */
static uint64_t ny_native_dynlist_key_hash(const char *name, unsigned param) {
  uint64_t hash = UINT64_C(14695981039346656037);
  for (const unsigned char *p = (const unsigned char *)name; *p; ++p)
    hash = (hash ^ *p) * UINT64_C(1099511628211);
  for (unsigned shift = 0; shift < sizeof(param) * 8; shift += 8)
    hash = (hash ^ (uint8_t)(param >> shift)) * UINT64_C(1099511628211);
  return hash;
}

static size_t ny_native_dynlist_cache_find(const nyr_builder_impl_t *owner,
                                           const char *name, size_t param) {
  if (!owner || !name || param > (size_t)(unsigned)param)
    return SIZE_MAX;
  unsigned key_param = (unsigned)param;
  if (owner->dynlist_name_slots && owner->dynlist_name_slot_cap) {
    size_t slot = (size_t)ny_native_dynlist_key_hash(name, key_param) &
                  (owner->dynlist_name_slot_cap - 1);
    while (owner->dynlist_name_slots[slot]) {
      size_t index = owner->dynlist_name_slots[slot] - 1;
      const ny_dynlist_cache_ent_t *entry = &owner->dynlist_cache[index];
      if (entry->param == key_param && strcmp(entry->name, name) == 0)
        return index;
      slot = (slot + 1) & (owner->dynlist_name_slot_cap - 1);
    }
    return SIZE_MAX;
  }
  for (size_t i = 0; i < owner->dynlist_cache_len; ++i)
    if (owner->dynlist_cache[i].param == key_param &&
        strcmp(owner->dynlist_cache[i].name, name) == 0)
      return i;
  return SIZE_MAX;
}

static bool ny_native_dynlist_name_index_reserve(nyr_builder_impl_t *owner,
                                                 size_t required) {
  size_t cap = owner->dynlist_name_slot_cap;
  if (cap && required < cap - cap / 3)
    return true;
  if (!cap)
    cap = 128;
  while (required >= cap - cap / 3) {
    if (cap > SIZE_MAX / 2)
      return false;
    cap *= 2;
  }
  if (cap > SIZE_MAX / sizeof(*owner->dynlist_name_slots))
    return false;
  size_t *slots = calloc(cap, sizeof(*slots));
  if (!slots)
    return false;
  for (size_t i = 0; i < owner->dynlist_cache_len; ++i) {
    const ny_dynlist_cache_ent_t *entry = &owner->dynlist_cache[i];
    size_t slot =
        (size_t)ny_native_dynlist_key_hash(entry->name, entry->param) &
        (cap - 1);
    while (slots[slot])
      slot = (slot + 1) & (cap - 1);
    slots[slot] = i + 1;
  }
  free(owner->dynlist_name_slots);
  owner->dynlist_name_slots = slots;
  owner->dynlist_name_slot_cap = cap;
  return true;
}

static void ny_native_dynlist_name_index_insert(nyr_builder_impl_t *owner,
                                                size_t index) {
  const ny_dynlist_cache_ent_t *entry = &owner->dynlist_cache[index];
  if (!owner->dynlist_name_slots || !entry->name[0])
    return;
  size_t slot = (size_t)ny_native_dynlist_key_hash(entry->name, entry->param) &
                (owner->dynlist_name_slot_cap - 1);
  while (owner->dynlist_name_slots[slot])
    slot = (slot + 1) & (owner->dynlist_name_slot_cap - 1);
  owner->dynlist_name_slots[slot] = index + 1;
}

static bool
nyr_function_param_is_dyn_list(const nyr_builder_impl_t *cache_owner,
                               const program_t *prog, const stmt_t *fn,
                               size_t param_index) {
  (void)prog;
  if (!fn || fn->kind != NY_S_FUNC || !fn->as.fn.name)
    return false;
  const char *qname = fn->as.fn.name;
  if (strlen(qname) >= NY_DYNLIST_NAME)
    return false;
  const nyr_builder_impl_t *owner = cache_owner && cache_owner->cache_owner
                                        ? cache_owner->cache_owner
                                        : cache_owner;
  size_t index = ny_native_dynlist_cache_find(owner, qname, param_index);
  return index != SIZE_MAX && owner->dynlist_cache[index].dyn_list;
}

static void ny_native_dynlist_note_call(nyr_builder_impl_t *cache_owner,
                                        const char *callee_name,
                                        size_t arg_index) {
  nyr_builder_impl_t *owner = cache_owner && cache_owner->cache_owner
                                  ? cache_owner->cache_owner
                                  : cache_owner;
  if (!owner || !callee_name || strlen(callee_name) >= NY_DYNLIST_NAME ||
      arg_index > (size_t)(unsigned)arg_index)
    return;
  unsigned key_param = (unsigned)arg_index;
  if (ny_native_dynlist_cache_find(owner, callee_name, key_param) != SIZE_MAX ||
      owner->dynlist_cache_len >= NY_DYNLIST_CACHE_MAX)
    return;
  if (!ny_native_dynlist_name_index_reserve(owner,
                                            owner->dynlist_cache_len + 1)) {
    free(owner->dynlist_name_slots);
    owner->dynlist_name_slots = NULL;
    owner->dynlist_name_slot_cap = 0;
  }
  if (owner->dynlist_cache_len == owner->dynlist_cache_cap) {
    size_t next = owner->dynlist_cache_cap ? owner->dynlist_cache_cap * 2 : 64;
    if (next > NY_DYNLIST_CACHE_MAX)
      next = NY_DYNLIST_CACHE_MAX;
    ny_dynlist_cache_ent_t *grown =
        realloc(owner->dynlist_cache, next * sizeof(*grown));
    if (!grown)
      return;
    owner->dynlist_cache = grown;
    owner->dynlist_cache_cap = next;
  }
  size_t index = owner->dynlist_cache_len++;
  ny_dynlist_cache_ent_t *entry = &owner->dynlist_cache[index];
  snprintf(entry->name, sizeof(entry->name), "%s", callee_name);
  entry->param = key_param;
  entry->dyn_list = true;
  ny_native_dynlist_name_index_insert(owner, index);
}

/*
 * A deferred body is a value created at the
 * registration point.  Mutable module
 * bindings normally remain shared for
 * ordinary closures, but defer uses the
 * value captured at registration just like
 * the source-level defer contract. Discover
 * only mutable bindings from the same
 * module as the enclosing function; this
 * avoids turning unrelated imported globals
 * with the same leaf name into captures.
 */
static void ny_native_defer_capture_globals(const program_t *prog,
                                            const stmt_t *s, const stmt_t *body,
                                            ny_native_lambda_entry_t *entry,
                                            const char *module_name,
                                            nyr_builder_impl_t *shared_cache,
                                            unsigned depth) {
  if (!prog || !s || !body || !entry || depth > 64)
    return;
  switch (s->kind) {
  case NY_S_VAR:
    if (!s->as.var.is_mut)
      return;
    for (size_t i = 0; i < s->as.var.names.len; ++i) {
      const char *name = s->as.var.names.data[i];
      if (!name || !*name || !nyr_stmt_uses_ident(body, name) ||
          nyr_stmt_assigns_ident(body, name))
        continue;
      if (!ny_native_lambda_capture_add(entry, name))
        return;
      size_t ci = 0;
      while (ci < entry->capture_count &&
             strcmp(entry->capture_names[ci], name) != 0)
        ++ci;
      if (ci >= entry->capture_count)
        continue;
      const expr_t *init =
          i < s->as.var.exprs.len ? s->as.var.exprs.data[i] : NULL;
      if (!init)
        continue;
      nyr_builder_t probe = {.prog = prog,
                             .module_name = module_name,
                             .source_file = s->tok.filename,
                             .cache_owner = shared_cache};
      nyr_local_t *dst = &entry->capture_types[ci];
      memset(dst, 0, sizeof(*dst));
      dst->is_list = nyr_expr_is_list(&probe, init);
      dst->is_dyn_list = nyr_expr_is_dyn_list(&probe, init);
      dst->is_cstr = nyr_expr_is_cstr(&probe, (expr_t *)init);
      dst->is_bytes = nyr_expr_is_bytes(&probe, init);
      dst->is_dict = nyr_expr_is_dict(&probe, init);
      dst->is_any = nyr_expr_is_any(&probe, (expr_t *)init);
      dst->is_f64 = nyr_expr_is_f64(&probe, init);
      dst->is_f32 = nyr_expr_is_f32(&probe, init);
      dst->is_bool = nyr_expr_is_bool(&probe, (expr_t *)init);
      if (init->semantic.resolved) {
        dst->semantic_rep = init->semantic.rep;
        dst->semantic_ownership = init->semantic.ownership;
        dst->alias_class = init->semantic.alias_class;
        dst->semantic_mutable = init->semantic.mutable_value;
      }
    }
    return;
  case NY_S_MODULE: {
    const char *child = s->as.module.name && *s->as.module.name
                            ? s->as.module.name
                            : module_name;
    if ((!module_name && child) ||
        (module_name && (!child || strcmp(module_name, child) != 0)))
      return;
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_native_defer_capture_globals(prog, s->as.module.body.data[i], body,
                                      entry, child, shared_cache, depth + 1);
    return;
  }
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      ny_native_defer_capture_globals(prog, s->as.block.body.data[i], body,
                                      entry, module_name, shared_cache,
                                      depth + 1);
    return;
  case NY_S_IF:
    ny_native_defer_capture_globals(prog, s->as.iff.conseq, body, entry,
                                    module_name, shared_cache, depth + 1);
    ny_native_defer_capture_globals(prog, s->as.iff.alt, body, entry,
                                    module_name, shared_cache, depth + 1);
    return;
  default:
    return;
  }
}

static void ny_native_scan_stmt_for_calls(const stmt_t *s,
                                          ny_native_fn_collector_t *col) {
  if (!s || !col)
    return;
  /* The general reachability walk must
   * enter stdlib bodies to retain their
   * dependencies. The one-shot dynamic-list
   * prewarm is different: its cache answers
   * questions about source call sites, so
   * stdlib implementation bodies are
   * irrelevant and can be very large. Use
   * registered token features rather than
   * filename or qualified-name guesses. */
  if (col->is_dynlist_prewarm && ny_native_stmt_is_stdlib(s) &&
      !(col->opt && col->opt->emit_module && *col->opt->emit_module))
    return;
  switch (s->kind) {
  case NY_S_EXPR:
    ny_native_scan_expr_for_calls(s->as.expr.expr, col);
    break;
  case NY_S_VAR:
    for (size_t i = 0; i < s->as.var.exprs.len; ++i)
      ny_native_scan_expr_for_calls(s->as.var.exprs.data[i], col);
    break;
  case NY_S_RETURN:
    ny_native_scan_expr_for_calls(s->as.ret.value, col);
    break;
  case NY_S_IF: {
    bool selected = false;
    if (s->as.iff.test && s->as.iff.test->kind == NY_E_COMPTIME &&
        nyr_target_eval_bool(col->opt, s->as.iff.test, &selected)) {
      ny_native_scan_stmt_for_calls(selected ? s->as.iff.conseq : s->as.iff.alt,
                                    col);
      break;
    }
    ny_native_scan_stmt_for_calls(s->as.iff.init, col);
    ny_native_scan_expr_for_calls(s->as.iff.test, col);
    ny_native_scan_stmt_for_calls(s->as.iff.conseq, col);
    ny_native_scan_stmt_for_calls(s->as.iff.alt, col);
    break;
  }
  case NY_S_WHILE:
    ny_native_scan_stmt_for_calls(s->as.whl.init, col);
    ny_native_scan_expr_for_calls(s->as.whl.test, col);
    ny_native_scan_expr_for_calls(s->as.whl.invariant, col);
    ny_native_scan_stmt_for_calls(s->as.whl.body, col);
    ny_native_scan_stmt_for_calls(s->as.whl.update, col);
    break;
  case NY_S_FOR:
    ny_native_scan_expr_for_calls(s->as.fr.iterable, col);
    ny_native_scan_expr_for_calls(s->as.fr.cond, col);
    ny_native_scan_stmt_for_calls(s->as.fr.init, col);
    ny_native_scan_stmt_for_calls(s->as.fr.update, col);
    ny_native_scan_stmt_for_calls(s->as.fr.body, col);
    break;
  case NY_S_TRY:
    ny_native_scan_stmt_for_calls(s->as.tr.body, col);
    ny_native_scan_stmt_for_calls(s->as.tr.handler, col);
    break;
  case NY_S_GUARD:
    if (s->as.guard.type_name) {
      const char *type = s->as.guard.type_name;
      while (*type == '?' || *type == '*')
        ++type;
      char converter[256];
      int n = snprintf(converter, sizeof(converter), "%s_from", type);
      if (n > 0 && (size_t)n < sizeof(converter))
        ny_native_add_reachable_fn(col, converter);
    }
    ny_native_scan_expr_for_calls(s->as.guard.value, col);
    ny_native_scan_stmt_for_calls(s->as.guard.fallback, col);
    break;
  case NY_S_DEFER:
    if (s->as.de.body) {
      ny_native_lambda_entry_t *entry = ny_native_defer_lambda_create(
          ny_native_lambda_cache_for(col->shared_cache), s->as.de.body);
      if (entry && col->scope_fn) {
        for (size_t i = 0; i < col->scope_fn->as.fn.params.len; ++i) {
          const char *name = col->scope_fn->as.fn.params.data[i].name;
          if (name && nyr_stmt_uses_ident(s->as.de.body, name) &&
              !ny_native_lambda_capture_add(entry, name))
            break;
        }
      }
      if (entry) {
        /* Defer bodies are closures too. Their environment layout must be
         * known before helper functions are emitted, including lexical
         * resource scopes in rt_main. Registration is too late. */
        const stmt_t *scope_ref =
            col->scope_fn ? col->scope_fn->as.fn.body : col->query_scope;
        if (scope_ref && scope_ref->kind == NY_S_FUNC)
          scope_ref = scope_ref->as.fn.body;
        ny_native_lambda_capture_locals(scope_ref, entry->expr, entry, col, 0);
      }
      if (entry && col->prog) {
        const char *module =
            col->scope_fn
                ? ny_native_fn_module(ny_native_fn_index_for(col->shared_cache),
                                      col->prog, col->scope_fn)
                : NULL;
        for (size_t i = 0; i < col->prog->body.len; ++i)
          ny_native_defer_capture_globals(col->prog, col->prog->body.data[i],
                                          s->as.de.body, entry, module,
                                          col->shared_cache, 0);
      }
      if (entry)
        ny_native_collector_add_fn(col, entry->fn);
    }
    ny_native_scan_stmt_for_calls(s->as.de.body, col);
    break;
  case NY_S_MATCH: {
    size_t static_arm = 0;
    int static_selection = nyr_static_match_arm(s, &static_arm);
    if (static_selection == 1) {
      ny_native_scan_stmt_for_calls(s->as.match.arms.data[static_arm].conseq,
                                    col);
      break;
    }
    if (static_selection == 2) {
      ny_native_scan_stmt_for_calls(s->as.match.default_conseq, col);
      break;
    }
  }
    ny_native_scan_expr_for_calls(s->as.match.test, col);
    for (size_t i = 0; i < s->as.match.arms.len; ++i) {
      ny_native_scan_expr_for_calls(s->as.match.arms.data[i].guard, col);
      ny_native_scan_stmt_for_calls(s->as.match.arms.data[i].conseq, col);
    }
    ny_native_scan_stmt_for_calls(s->as.match.default_conseq, col);
    break;
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len; ++i)
      ny_native_scan_stmt_for_calls(s->as.block.body.data[i], col);
    break;
  case NY_S_MODULE:
    for (size_t i = 0; i < s->as.module.body.len; ++i)
      ny_native_scan_stmt_for_calls(s->as.module.body.data[i], col);
    break;
  case NY_S_FUNC:
    /* Nested declarations are executable
     * code when their enclosing function
     * calls them.  The body scanner reaches
     * this node while walking the parent,
     * so register it explicitly instead of
     * only scanning its defaults/body. */
    if (!col->is_dynlist_prewarm && s->as.fn.name && !ny_is_stdlib_tok(s->tok))
      ny_native_add_reachable_fn(col, s->as.fn.name);
    for (size_t i = 0; i < s->as.fn.params.len; ++i)
      ny_native_scan_expr_for_calls(s->as.fn.params.data[i].def, col);
    ny_native_scan_stmt_for_calls(s->as.fn.body, col);
    break;
  default:
    break;
  }
}

/*
 * A non-stdlib module lowers every global initializer into its `__init__`,
 * whether or not anything reads the global (see nyr_lower_stmt_impl). Its
 * callees must be reachable too: an imported module whose `mut cache =
 * _mk(8)` nothing referenced linked against an undefined `ny_fn_mm._mk`, and
 * the REPL's `use core.dict` called a null `core.dict.dict`.
 */
static void ny_native_seed_module_initializers(const stmt_t *s,
                                               ny_native_fn_collector_t *col,
                                               int depth) {
  if (!s || s->kind != NY_S_MODULE || depth > 32)
    return;
  for (size_t i = 0; i < s->as.module.body.len; ++i) {
    const stmt_t *item = s->as.module.body.data[i];
    if (!item)
      continue;
    if (item->kind == NY_S_MODULE) {
      ny_native_seed_module_initializers(item, col, depth + 1);
      continue;
    }
    if (item->kind != NY_S_VAR)
      continue;
    for (size_t k = 0; k < item->as.var.exprs.len; ++k) {
      const expr_t *init = item->as.var.exprs.data[k];
      if (!ny_native_mark_global_initializer(col, init))
        continue;
      bool was_scanning = col->scanning_global_initializer;
      col->scanning_global_initializer = true;
      ny_native_scan_expr_for_calls(init, col);
      col->scanning_global_initializer = was_scanning;
    }
  }
}

#ifndef _WIN32
static inline uint64_t nyr_std_hash_mix(uint64_t h, const void *p, size_t n) {
  const unsigned char *s = (const unsigned char *)p;
  for (size_t i = 0; i < n; ++i)
    h = (h ^ s[i]) * UINT64_C(1099511628211);
  return h;
}

static inline uint64_t nyr_std_hash_str(uint64_t h, const char *s) {
  if (!s)
    return nyr_std_hash_mix(h, "\xff", 1);
  return nyr_std_hash_mix(h, s, strlen(s) + 1);
}

static uint64_t nyr_std_hash_file(uint64_t h, const char *path) {
  if (!path || !*path)
    return h;
  int fd = open(path, O_RDONLY);
  if (fd < 0)
    return h;
  struct stat st;
  if (fstat(fd, &st) == 0 && st.st_size > 0) {
    uint64_t sz = (uint64_t)st.st_size;
    h = nyr_std_hash_mix(h, &sz, sizeof(sz));
    unsigned char *m = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    if (m != MAP_FAILED) {
      size_t len = (size_t)st.st_size;
      uint64_t a = h, b = h ^ UINT64_C(0x9e3779b97f4a7c15);
      size_t i = 0;
      for (; i + 16 <= len; i += 16) {
        uint64_t w0, w1;
        memcpy(&w0, m + i, 8);
        memcpy(&w1, m + i + 8, 8);
        a = (a ^ w0) * UINT64_C(1099511628211);
        b = (b ^ w1) * UINT64_C(0xbf58476d1ce4e5b9);
      }
      h = a ^ ((b << 17) | (b >> 47));
      for (; i < len; ++i)
        h = (h ^ m[i]) * UINT64_C(1099511628211);
      munmap(m, len);
    }
  }
  close(fd);
  return h;
}

/*
 * The stdlib IR cache is opt-in (NYTRIX_STD_IR_CACHE=1). Programs built from
 * a warm cache have lost code that a cold build keeps, and one cache file for
 * the editor is 1.6 GB per stdlib version.
 */
static bool nyr_std_cache_enabled_for(const ny_options *opt) {
  const char *on = getenv("NYTRIX_STD_IR_CACHE");
  if (!on || strcmp(on, "1") != 0)
    return false;
  const char *e = getenv("NYTRIX_STD_CACHE");
  if (e && strcmp(e, "0") == 0)
    return false;
  if (!opt)
    return false;
  if (opt->emit_module || opt->native_dump_ir_path || opt->nyr_dump_bin_path ||
      opt->debug_locals > 0 || opt->native_profile_use_path ||
      opt->native_oracle_per_pass || opt->native_tv_seed_trials > 0 ||
      opt->nyr_track_value >= 0 || opt->nyr_pass_stats || opt->nyr_dump_stats ||
      (opt->nyr_stop_after && opt->nyr_stop_after[0]) ||
      (opt->nyr_disable_pass && opt->nyr_disable_pass[0]))
    return false;
  if (getenv("NY_DUMP_FN") || getenv("NY_LIST_FNS") ||
      getenv("NYTRIX_DEBUG_POOLNAME") || ny_dbg_is_enabled(NY_DBG_ABI) ||
      ny_dbg_is_enabled(NY_DBG_HEURISTIC) || ny_dbg_json_enabled() ||
      ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE") ||
      ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE_ADDS") ||
      ny_trace_enabled("NY_TRACE_LOWER"))
    return false;
  return true;
}

static const char *nyr_std_cache_dir(char *buf, size_t cap) {
  struct stat st;
  if (stat("build/cache", &st) == 0 && S_ISDIR(st.st_mode)) {
    snprintf(buf, cap, "build/cache");
    return buf;
  }
  if (stat("build", &st) == 0 && S_ISDIR(st.st_mode)) {
    (void)mkdir("build/cache", 0755);
    if (stat("build/cache", &st) == 0 && S_ISDIR(st.st_mode)) {
      snprintf(buf, cap, "build/cache");
      return buf;
    }
  }
  const char *tmp = ny_get_temp_dir();
  snprintf(buf, cap, "%s", tmp && *tmp ? tmp : "/tmp");
  return buf;
}

static uint64_t nyr_std_cache_key_compute(const program_t *prog,
                                          const ny_options *opt,
                                          int opt_level) {
  static const char magic[8] = "NYSTDC2";
  uint64_t h = UINT64_C(1469598103934665603);
  h = nyr_std_hash_mix(h, magic, sizeof(magic));
  h = nyr_std_hash_mix(h, &opt_level, sizeof(opt_level));
  int nb = opt ? (int)opt->native_backend : 0;
  int rm = opt ? (int)opt->runtime_mode : 0;
  int irv = opt && opt->nyr_ir_verify ? 1 : 0;
  int osz = opt ? (int)opt->opt_size : 0;
  h = nyr_std_hash_mix(h, &nb, sizeof(nb));
  h = nyr_std_hash_mix(h, &rm, sizeof(rm));
  h = nyr_std_hash_mix(h, &irv, sizeof(irv));
  h = nyr_std_hash_mix(h, &osz, sizeof(osz));
  h = nyr_std_hash_str(h, opt ? opt->opt_profile : NULL);
  h = nyr_std_hash_str(h, opt ? opt->host_triple : NULL);
  int nabi = opt ? (int)opt->native_abi : 0;
  h = nyr_std_hash_mix(h, &nabi, sizeof(nabi));
  struct stat exe_st;
  if (stat("/proc/self/exe", &exe_st) == 0) {
    uint64_t meta[3] = {(uint64_t)exe_st.st_size,
                        (uint64_t)exe_st.st_mtim.tv_sec,
                        (uint64_t)exe_st.st_mtim.tv_nsec};
    h = nyr_std_hash_mix(h, meta, sizeof(meta));
  }
  const char *std_file = NULL;
  for (size_t i = 0; prog && i < prog->body.len; ++i) {
    const stmt_t *s = prog->body.data[i];
    if (s && s->tok.filename && *s->tok.filename && ny_is_stdlib_tok(s->tok)) {
      std_file = s->tok.filename;
      break;
    }
  }
  if (!std_file)
    std_file = getenv("NYTRIX_CORE_PATH");
  if (!std_file) {
    struct stat cst;
    if (stat("build/release/core.ny", &cst) == 0)
      std_file = "build/release/core.ny";
  }
  if (!std_file)
    return 0;
  h = nyr_std_hash_file(h, std_file);
  return h ? h : 1;
}

typedef struct {
  const char *name;
  const stmt_t *fn;
} nyr_std_fn_map_ent_t;

typedef struct {
  const stmt_t *fn;
  const char *name;
} nyr_std_fn_rev_ent_t;

typedef struct {
  nyr_std_fn_map_ent_t *slots;
  nyr_std_fn_rev_ent_t *rev_slots;
  size_t mask;
} nyr_std_fn_map_t;

static inline size_t nyr_std_ptr_hash(const void *p) {
  uintptr_t x = (uintptr_t)p;
  x ^= x >> 30;
  x *= UINT64_C(0xbf58476d1ce4e5b9);
  x ^= x >> 27;
  x *= UINT64_C(0x94d049bb133111eb);
  x ^= x >> 31;
  return (size_t)x;
}

static void nyr_std_fn_map_build(nyr_std_fn_map_t *m,
                                 ny_native_fn_index_t *idx,
                                 const program_t *prog,
                                 const ny_options *opt) {
  memset(m, 0, sizeof(*m));
  if (!idx || !prog)
    return;
  size_t n = idx->functions.count;
  if (!n)
    return;
  size_t cap = 1024;
  while (cap < n * 2u)
    cap <<= 1;
  m->slots = calloc(cap, sizeof(*m->slots));
  m->rev_slots = calloc(cap, sizeof(*m->rev_slots));
  if (!m->slots || !m->rev_slots) {
    free(m->slots);
    free(m->rev_slots);
    memset(m, 0, sizeof(*m));
    return;
  }
  m->mask = cap - 1u;
  for (size_t i = 0; i < n; ++i) {
    const stmt_t *fn = idx->functions.funcs[i];
    if (!fn || fn->kind != NY_S_FUNC || !fn->as.fn.name ||
        !ny_is_stdlib_tok(fn->tok))
      continue;
    const char *en = ny_native_emitted_fn_name(idx, prog, opt, fn);
    if (!en || !*en)
      continue;
    char *copy = strdup(en);
    if (!copy)
      continue;
    size_t sl = (size_t)ny_fn_name_hash(copy) & m->mask;
    while (m->slots[sl].name) {
      if (strcmp(m->slots[sl].name, copy) == 0) {
        free(copy);
        copy = NULL;
        break;
      }
      sl = (sl + 1u) & m->mask;
    }
    if (copy) {
      m->slots[sl].name = copy;
      m->slots[sl].fn = fn;
      size_t rs = nyr_std_ptr_hash(fn) & m->mask;
      while (m->rev_slots[rs].fn) {
        if (m->rev_slots[rs].fn == fn)
          break;
        rs = (rs + 1u) & m->mask;
      }
      if (!m->rev_slots[rs].fn) {
        m->rev_slots[rs].fn = fn;
        m->rev_slots[rs].name = copy;
      }
    }
  }
}

static const stmt_t *nyr_std_fn_map_find(const nyr_std_fn_map_t *m,
                                         const char *name) {
  if (!m->slots || !name)
    return NULL;
  size_t sl = (size_t)ny_fn_name_hash(name) & m->mask;
  while (m->slots[sl].name) {
    if (strcmp(m->slots[sl].name, name) == 0)
      return m->slots[sl].fn;
    sl = (sl + 1u) & m->mask;
  }
  return NULL;
}

static const char *nyr_std_fn_map_find_ptr(const nyr_std_fn_map_t *m,
                                           const stmt_t *fn) {
  if (!m->rev_slots || !fn)
    return NULL;
  size_t rs = nyr_std_ptr_hash(fn) & m->mask;
  while (m->rev_slots[rs].fn) {
    if (m->rev_slots[rs].fn == fn)
      return m->rev_slots[rs].name;
    rs = (rs + 1u) & m->mask;
  }
  return NULL;
}

static void nyr_std_fn_map_free(nyr_std_fn_map_t *m) {
  if (!m->slots)
    return;
  for (size_t i = 0; i <= m->mask; ++i)
    free((void *)m->slots[i].name);
  free(m->slots);
  free(m->rev_slots);
  memset(m, 0, sizeof(*m));
}

static int nyr_std_cstr_cmp(const void *a, const void *b) {
  const char *sa = *(const char *const *)a;
  const char *sb = *(const char *const *)b;
  return strcmp(sa, sb);
}

static uint64_t nyr_std_reach_roots_hash(uint64_t std_key,
                                         const char *const *roots,
                                         size_t root_count) {
  static const char magic[8] = "NYSTRCH1";
  uint64_t h = UINT64_C(1469598103934665603);
  h = nyr_std_hash_mix(h, magic, sizeof(magic));
  h = nyr_std_hash_mix(h, &std_key, sizeof(std_key));
  uint64_t rc = (uint64_t)root_count;
  h = nyr_std_hash_mix(h, &rc, sizeof(rc));
  for (size_t i = 0; i < root_count; ++i) {
    size_t len = strlen(roots[i]) + 1u;
    h = nyr_std_hash_mix(h, roots[i], len);
  }
  return h ? h : 1;
}

static bool nyr_std_reach_try_load(const char *path, uint64_t std_key,
                                   uint64_t rhash, const char *const *roots,
                                   size_t root_count,
                                   const nyr_std_fn_map_t *fn_map,
                                   const stmt_t ***out_fns,
                                   unsigned char **out_flags,
                                   size_t *out_count) {
  *out_fns = NULL;
  *out_flags = NULL;
  *out_count = 0;
  int fd = open(path, O_RDONLY);
  if (fd < 0)
    return false;
  struct stat st;
  if (fstat(fd, &st) != 0 || st.st_size < 32) {
    close(fd);
    return false;
  }
  size_t len = (size_t)st.st_size;
  unsigned char *m = mmap(NULL, len, PROT_READ, MAP_PRIVATE, fd, 0);
  close(fd);
  if (m == MAP_FAILED)
    return false;
  uint64_t fkey = 0, frhash = 0;
  uint32_t f_rc = 0, f_ec = 0;
  memcpy(&fkey, m + 8, 8);
  memcpy(&frhash, m + 16, 8);
  memcpy(&f_rc, m + 24, 4);
  memcpy(&f_ec, m + 28, 4);
  if (memcmp(m, "NYSTRCH1", 8) != 0 || fkey != std_key || frhash != rhash ||
      (size_t)f_rc != root_count || f_ec > 500000u) {
    munmap(m, len);
    return false;
  }
  size_t off = 32;
  for (uint32_t i = 0; i < f_rc; ++i) {
    if (off + 4 > len) {
      munmap(m, len);
      return false;
    }
    uint32_t nl = 0;
    memcpy(&nl, m + off, 4);
    off += 4;
    if (off + nl + 1 > len || m[off + nl] != '\0' ||
        strcmp((const char *)(m + off), roots[i]) != 0) {
      munmap(m, len);
      return false;
    }
    off += nl + 1;
  }
  const stmt_t **fns = f_ec ? malloc((size_t)f_ec * sizeof(*fns)) : NULL;
  unsigned char *flags = f_ec ? malloc((size_t)f_ec) : NULL;
  if (f_ec && (!fns || !flags)) {
    free(fns);
    free(flags);
    munmap(m, len);
    return false;
  }
  for (uint32_t i = 0; i < f_ec; ++i) {
    if (off + 5 > len) {
      free(fns);
      free(flags);
      munmap(m, len);
      return false;
    }
    uint32_t nl = 0;
    memcpy(&nl, m + off, 4);
    unsigned char fl = m[off + 4];
    off += 5;
    if (off + nl + 1 > len || nl == 0 || m[off + nl] != '\0') {
      free(fns);
      free(flags);
      munmap(m, len);
      return false;
    }
    const stmt_t *tfn = nyr_std_fn_map_find(fn_map, (const char *)(m + off));
    if (!tfn) {
      free(fns);
      free(flags);
      munmap(m, len);
      return false;
    }
    fns[i] = tfn;
    flags[i] = fl;
    off += nl + 1;
  }
  munmap(m, len);
  *out_fns = fns;
  *out_flags = flags;
  *out_count = f_ec;
  return true;
}

static void nyr_std_reach_save(const char *path, uint64_t std_key,
                               uint64_t rhash, const char *const *roots,
                               size_t root_count, const char *const *names,
                               const unsigned char *flags, size_t count) {
  if (!path || !path[0])
    return;
  char tmp[680];
  snprintf(tmp, sizeof(tmp), "%s.tmp.%ld", path, (long)getpid());
  FILE *fp = fopen(tmp, "wb");
  if (!fp)
    return;
  uint32_t rc = (uint32_t)root_count;
  uint32_t ec = (uint32_t)count;
  fwrite("NYSTRCH1", 1, 8, fp);
  fwrite(&std_key, 8, 1, fp);
  fwrite(&rhash, 8, 1, fp);
  fwrite(&rc, 4, 1, fp);
  fwrite(&ec, 4, 1, fp);
  for (size_t i = 0; i < root_count; ++i) {
    uint32_t nl = (uint32_t)strlen(roots[i]);
    fwrite(&nl, 4, 1, fp);
    fwrite(roots[i], 1, nl + 1, fp);
  }
  /* Store needs_rescan (flag==1) entries first in exact discovery order. */
  for (int pass = 1; pass >= 0; --pass) {
    for (size_t i = 0; i < count; ++i) {
      if ((int)(flags[i] ? 1 : 0) != pass)
        continue;
      uint32_t nl = (uint32_t)strlen(names[i]);
      unsigned char fl = flags[i] ? 1 : 0;
      fwrite(&nl, 4, 1, fp);
      fwrite(&fl, 1, 1, fp);
      fwrite(names[i], 1, nl + 1, fp);
    }
  }
  if (fclose(fp) == 0)
    (void)rename(tmp, path);
  else
    (void)unlink(tmp);
}
#endif

static size_t
ny_native_collect_reachable_fns(const program_t *prog, const ny_options *opt,
                                const stmt_t **out_funcs, size_t max_funcs,
                                nyr_builder_impl_t *shared_owner) {
  if (!prog || !out_funcs || max_funcs == 0 || !shared_owner)
    return 0;
  /* The caller owns this context through
   * function and rt_main lowering. */
  shared_owner->prog = prog;
  shared_owner->options = opt;
  shared_owner->cache_owner = shared_owner;
  ny_native_fn_collector_t col = {
      .prog = prog,
      .opt = opt,
      .funcs = out_funcs,
      .max_funcs = max_funcs,
      .shared_cache = shared_owner,
  };
  bool trace_stage_timing = ny_env_enabled("NYTRIX_TRACE_NYIR_EMIT_TIMING");
  ny_tick_t stage_start = trace_stage_timing ? ny_ticks_now() : 0;
#define NY_NATIVE_REACH_TIMED(label)                                     \
  do {                                                                   \
    if (trace_stage_timing) {                                            \
      ny_tick_t stage_end = ny_ticks_now();                              \
      fprintf(stderr,                                                    \
              "[nyir-reach-timing] stage=%s elapsed=%.3f s count=%zu\n", \
              label, ny_ticks_elapsed_sec(stage_start), col.count);      \
      stage_start = stage_end;                                           \
    }                                                                    \
  } while (0)
  ny_native_seed_emitted_module(prog, opt, &col);
  NY_NATIVE_REACH_TIMED("emitted-module-roots");
  /* Library precompiles root exports above, then follow their function and
   * initializer dependencies without repeated attached/operator/type walks.
   * Those whole-program queries dominated std.bc time and RSS. */
  if (opt && opt->emit_module && *opt->emit_module)
    col.is_precompile = true;
  /* The expanded program contains test/main
   * blocks from imported packages. Seed the
   * call graph only from the root source
   * block; imported-module bodies become
   * reachable when an actually called
   * function is scanned. */
  const char *root_source = opt ? opt->input_file : NULL;
  if (root_source && (!*root_source || strcmp(root_source, "-") == 0))
    root_source = NULL;
  for (size_t i = 0; i < prog->body.len && !root_source; ++i) {
    const stmt_t *s = prog->body.data[i];
    if (s && s->kind == NY_S_FUNC && s->as.fn.name &&
        strcmp(s->as.fn.name, "main") == 0 && !ny_native_stmt_is_stdlib(s)) {
      root_source = s->tok.filename;
      break;
    }
  }
  for (size_t i = 0; i < prog->body.len && !root_source; ++i) {
    const stmt_t *s = prog->body.data[i];
    if (s && s->tok.filename && !ny_native_stmt_is_stdlib(s))
      root_source = s->tok.filename;
  }

  /*
   * Seed only from executable top-level
   * statements below.  Pre-seeding every
   * user function consumes the bounded
   * native function/object tables with dead
   * helpers before the actual entry-point
   * call graph is traversed.
   */

  /*
   * 2. Scan top-level user statements in
   * prog->body for calls.  Skipping
   * stdlib-token statements is what keeps
   * the whole standard library out of the
   * native build: prog->body contains every
   * stdlib module body, and scanning them
   * here would force-build the full stdlib
   * (borrow of unary, store.local
   * dominance, ... fail in the shared-NYIR
   * lowerer).  Stdlib helpers are pulled in
   * only when user code actually calls
   * them.
   */
  for (size_t i = 0; i < prog->body.len; ++i) {
    const stmt_t *s = prog->body.data[i];
    if (!s)
      continue;
    if (s->kind == NY_S_BLOCK && root_source && s->tok.filename &&
        !nyr_same_entry_source_file(s->tok.filename, root_source))
      continue;
    /* Impl methods are executable functions
     * too, but their declarations are
     * nested under NY_S_IMPL rather than
     * appearing as top-level NY_S_FUNC
     * nodes.  Seed source impl methods so
     * operator/attached dispatch cannot
     * leave a referenced method as an
     * unresolved JIT declaration. */
    if ((s->kind == NY_S_IMPL || s->kind == NY_S_LAYOUT ||
         s->kind == NY_S_STRUCT) &&
        !ny_native_stmt_is_stdlib(s)) {
      const ny_stmt_list *methods = s->kind == NY_S_IMPL ? &s->as.impl.methods
                                    : s->kind == NY_S_LAYOUT
                                        ? &s->as.layout.methods
                                        : &s->as.struc.methods;
      for (size_t j = 0; j < methods->len; ++j) {
        const stmt_t *m = methods->data[j];
        if (m && m->kind == NY_S_FUNC && m->as.fn.name)
          ny_native_add_reachable_fn(&col, m->as.fn.name);
      }
    }
    /* Imported user modules contribute
     * declarations, not executable
     * top-level statements to the root.
     * Scanning every function body in each
     * module here over-approximates the
     * call graph (and can pull hundreds of
     * dead helpers into native lowering);
     * reachable function bodies are scanned
     * by the worklist below instead. */
    if (s->kind == NY_S_MODULE && !col.is_precompile &&
        !ny_native_stmt_is_stdlib(s))
      ny_native_seed_module_initializers(s, &col, 0);
    if (s->kind == NY_S_MODULE && root_source && s->tok.filename &&
        nyr_same_entry_source_file(s->tok.filename, root_source)) {
      for (size_t j = 0; j < s->as.module.body.len; ++j)
        if (nyr_is_main_guard(s->as.module.body.data[j]))
          ny_native_scan_stmt_for_calls(s->as.module.body.data[j], &col);
    }
    if (s->kind != NY_S_FUNC && s->kind != NY_S_MODULE &&
        (!ny_native_stmt_is_stdlib(s) ||
         (root_source && s->tok.filename &&
          nyr_same_entry_source_file(s->tok.filename, root_source)))) {
      ny_native_scan_stmt_for_calls(s, &col);
    }
  }
  NY_NATIVE_REACH_TIMED("top-level-roots");

  /*
   * 1b. Seed the entry point function so programs consisting entirely of
   * function definitions (no top-level statements) still have their call
   * graph traversed. Without this, `fn main() { ... }` programs produce zero
   * reachable functions, leaving the inline callee table empty and forcing
   * every call through the slow ABI path.
   */
  for (size_t i = 0; i < prog->body.len; ++i) {
    const stmt_t *s = prog->body.data[i];
    /*
     * Root the declaration itself. Re-resolving its bare name from the
     * entry scope (no module, no source file) matched the stdlib first: a
     * user `fn add` rooted core.any.add, `fn mul` core.mul, and with them
     * the reflect/matrix/ring/bigint dispatch graphs (call-chain compiled
     * 286 functions instead of 3).
     */
    if (s && s->kind == NY_S_FUNC && s->as.fn.name &&
        !ny_is_stdlib_tok(s->tok) &&
        (s->as.fn.body != NULL ||
         (!s->as.fn.is_extern && !s->as.fn.link_name))) {
      ny_native_collector_add_fn(&col, s);
    }
  }
  NY_NATIVE_REACH_TIMED("function-roots");

  /*
   * 3. Transitive worklist loop over
   * collected functions
   */
#ifndef _WIN32
  bool use_std_reach = nyr_std_cache_enabled_for(opt) && !col.is_precompile;
  uint64_t reach_key = 0;
  char reach_dir[512] = {0};
  nyr_std_fn_map_t std_fn_map = {0};
  if (use_std_reach) {
    reach_key = nyr_std_cache_key_compute(prog, opt, opt ? opt->opt_level : 1);
    if (reach_key) {
      nyr_std_cache_dir(reach_dir, sizeof(reach_dir));
      nyr_std_fn_map_build(&std_fn_map, ny_native_fn_index_for(shared_owner),
                           prog, opt);
      if (!std_fn_map.slots)
        use_std_reach = false;
    } else {
      use_std_reach = false;
    }
  }
  if (use_std_reach) {
    /* Phase A: scan all non-stdlib functions first, deferring stdlib roots. */
    size_t scan_cap = col.count > 256 ? col.count * 2u : 256u;
    unsigned char *scanned = calloc(scan_cap, 1);
    const char **std_roots = NULL;
    size_t root_count = 0, root_cap = 0;
    bool roots_ok = (scanned != NULL);
    for (size_t i = 0; roots_ok && i < col.count;) {
      if (col.count > scan_cap) {
        size_t ncap = scan_cap * 2u;
        while (ncap < col.count)
          ncap *= 2u;
        unsigned char *ns = realloc(scanned, ncap);
        if (!ns) {
          roots_ok = false;
          break;
        }
        memset(ns + scan_cap, 0, ncap - scan_cap);
        scanned = ns;
        scan_cap = ncap;
      }
      if (scanned[i]) {
        i++;
        continue;
      }
      const stmt_t *fn = col.funcs[i];
      if (!ny_is_stdlib_tok(fn->tok)) {
        scanned[i] = 1;
        col.scope_fn = fn;
        ny_native_scan_stmt_for_calls(fn->as.fn.body, &col);
        i = 0;
        continue;
      }
      i++;
    }
    if (roots_ok) {
      for (size_t i = 0; i < col.count; ++i) {
        if (scanned[i])
          continue;
        const stmt_t *fn = col.funcs[i];
        if (!ny_is_stdlib_tok(fn->tok))
          continue;
        const char *en = nyr_std_fn_map_find_ptr(&std_fn_map, fn);
        if (!en) {
          roots_ok = false;
          break;
        }
        if (root_count == root_cap) {
          size_t nc = root_cap ? root_cap * 2u : 256u;
          const char **nr = realloc(std_roots, nc * sizeof(*nr));
          if (!nr) {
            roots_ok = false;
            break;
          }
          std_roots = nr;
          root_cap = nc;
        }
        std_roots[root_count++] = en;
      }
    }
    if (roots_ok && root_count > 0) {
      qsort(std_roots, root_count, sizeof(*std_roots), nyr_std_cstr_cmp);
      size_t u = 1;
      for (size_t i = 1; i < root_count; ++i)
        if (strcmp(std_roots[i], std_roots[u - 1]) != 0)
          std_roots[u++] = std_roots[i];
      root_count = u;
      uint64_t rhash =
          nyr_std_reach_roots_hash(reach_key, std_roots, root_count);
      char rpath[640];
      snprintf(rpath, sizeof(rpath), "%s/nyr-std-reach-%016llx-%016llx.bin",
               reach_dir, (unsigned long long)reach_key,
               (unsigned long long)rhash);
      const stmt_t **cached_fns = NULL;
      unsigned char *cached_flags = NULL;
      size_t cached_count = 0;
      if (nyr_std_reach_try_load(rpath, reach_key, rhash, std_roots, root_count,
                                 &std_fn_map, &cached_fns, &cached_flags,
                                 &cached_count)) {
        if (trace_stage_timing)
          fprintf(stderr,
                  "[std-reach-cache] HIT roots=%zu fns=%zu path=%s\n",
                  root_count, cached_count, rpath);
        /* Replay side-effecting stdlib functions first in recorded order. */
        size_t rescan_count = 0;
        for (size_t i = 0; i < cached_count; ++i) {
          if (cached_flags[i]) {
            rescan_count++;
            ny_native_collector_add_fn(&col, cached_fns[i]);
            col.scope_fn = cached_fns[i];
            ny_native_scan_stmt_for_calls(cached_fns[i]->as.fn.body, &col);
          }
        }
        for (size_t i = 0; i < cached_count; ++i) {
          if (!cached_flags[i])
            ny_native_collector_add_fn(&col, cached_fns[i]);
        }
        /* Drain any non-stdlib functions discovered during replay. */
        for (size_t i = 0; i < col.count; ++i) {
          if (i < scan_cap && scanned[i])
            continue;
          const stmt_t *fn = col.funcs[i];
          if (!ny_is_stdlib_tok(fn->tok)) {
            col.scope_fn = fn;
            ny_native_scan_stmt_for_calls(fn->as.fn.body, &col);
          }
        }
        if (trace_stage_timing)
          fprintf(stderr, "[std-reach-cache] rescan=%zu total=%zu\n",
                  rescan_count, col.count);
        free(cached_fns);
        free(cached_flags);
        free(std_roots);
        free(scanned);
        nyr_std_fn_map_free(&std_fn_map);
        goto reach_worklist_done;
      }
      /* MISS: run exact full scan, recording stdlib functions + rescan flags. */
      ny_native_lambda_cache_t *lam = ny_native_lambda_cache_for(shared_owner);
      size_t s_cap = col.count > 1024 ? col.count * 2u : 1024u;
      const char **s_names = calloc(s_cap, sizeof(*s_names));
      unsigned char *s_flags = calloc(s_cap, 1);
      size_t s_len = 0;
      bool can_save = (s_names != NULL && s_flags != NULL);
      for (size_t i = 0; i < col.count; ++i) {
        if (i < scan_cap && scanned[i])
          continue;
        const stmt_t *fn = col.funcs[i];
        col.scope_fn = fn;
        size_t gi0 = col.scanned_global_initializer_count;
        size_t lam0 = lam ? lam->count : 0;
        size_t cnt0 = col.count;
        ny_native_scan_stmt_for_calls(fn->as.fn.body, &col);
        if (can_save && ny_is_stdlib_tok(fn->tok)) {
          const char *en = nyr_std_fn_map_find_ptr(&std_fn_map, fn);
          if (!en) {
            can_save = false;
          } else {
            bool added_user = false;
            for (size_t k = cnt0; k < col.count; ++k) {
              if (!ny_is_stdlib_tok(col.funcs[k]->tok)) {
                added_user = true;
                break;
              }
            }
            bool needs_rescan =
                (col.scanned_global_initializer_count != gi0) ||
                ((lam ? lam->count : 0) != lam0) || added_user;
            if (s_len == s_cap) {
              size_t nc = s_cap * 2u;
              const char **nn = realloc(s_names, nc * sizeof(*nn));
              unsigned char *nf = realloc(s_flags, nc);
              if (!nn || !nf) {
                can_save = false;
                if (nn)
                  s_names = nn;
                if (nf)
                  s_flags = nf;
              } else {
                s_names = nn;
                s_flags = nf;
                s_cap = nc;
              }
            }
            if (can_save) {
              s_names[s_len] = en;
              s_flags[s_len] = needs_rescan ? 1 : 0;
              s_len++;
            }
          }
        }
      }
      if (can_save && s_len > 0) {
        nyr_std_reach_save(rpath, reach_key, rhash, std_roots, root_count,
                           s_names, s_flags, s_len);
        if (trace_stage_timing) {
          size_t rc_cnt = 0;
          for (size_t i = 0; i < s_len; ++i)
            rc_cnt += s_flags[i] ? 1 : 0;
          fprintf(stderr,
                  "[std-reach-cache] MISS saved roots=%zu fns=%zu rescan=%zu\n",
                  root_count, s_len, rc_cnt);
        }
      }
      free(s_names);
      free(s_flags);
      free(std_roots);
      free(scanned);
      nyr_std_fn_map_free(&std_fn_map);
      goto reach_worklist_done;
    }
    free(std_roots);
    free(scanned);
    nyr_std_fn_map_free(&std_fn_map);
  }
  {
    size_t idx = 0;
    while (idx < col.count) {
      const stmt_t *fn = col.funcs[idx++];
      col.scope_fn = fn;
      ny_native_scan_stmt_for_calls(fn->as.fn.body, &col);
    }
  }
reach_worklist_done:
#else
  size_t idx = 0;
  while (idx < col.count) {
    const stmt_t *fn = col.funcs[idx++];
    col.scope_fn = fn;
    ny_native_scan_stmt_for_calls(fn->as.fn.body, &col);
  }
#endif
  NY_NATIVE_REACH_TIMED("transitive-worklist");

  size_t reachable_count = col.count;
  if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE"))
    fprintf(stderr, "native global initializers: %zu\n", col.scanned_global_initializer_count);
  ny_native_collector_free_extras(&col);
  free(col.seen_fn_slots);
  free(col.seen_name_slots);
  return col.overflow ? SIZE_MAX : reachable_count;
#undef NY_NATIVE_REACH_TIMED
}

/*
 * Interprocedural effect inference for
 * user-function calls.
 *
 * The runtime-symbol table
 * (nyr_call_effect_summary) classifies
 * known rt_* helpers but reports
 * CALL|FFI|UNKNOWN_SIDE_EFFECT for every
 * user function, which makes LICM (and DCE)
 * treat all user calls as opaque. After all
 * reachable function bodies are built and
 * optimized, we compute the true observable
 * effect set of each body -- including what
 * its own callees do, iterated to a fixed
 * point for recursion -- and tag the CALL
 * instructions with that summary
 * (NYIR_INST_F_EFFECTS_KNOWN).  A function
 * whose body (and transitively its callees)
 * only reads its own frame and computes
 * arithmetic is then hoistable out of
 * loops, which is exactly the gap that made
 * recursive pure helpers like gcbench's
 * tree_count stay inside hot loops while C
 * hoists them.
 *
 * Only caller-observable effects are
 * tracked: a function's own
 * READ_LOCAL/WRITE_LOCAL (private frame)
 * and CONTROL (internal branches) are
 * invisible to the caller and stripped from
 * the summary.
 */

typedef struct {
  const char *name;
  size_t function_index;
} ny_native_call_effect_index_entry_t;

typedef struct {
  ny_native_call_effect_index_entry_t *entries;
  size_t len;
  uint32_t *slots; /* open-addressed: entry index + 1, 0 is empty */
  size_t slot_mask;
} ny_native_call_effect_index_t;

static inline uint64_t ny_native_call_effect_hash(const char *name) {
  uint64_t h = 1469598103934665603ULL;
  for (const unsigned char *p = (const unsigned char *)name; *p; ++p)
    h = (h ^ *p) * 1099511628211ULL;
  return h;
}

static int ny_native_call_effect_index_compare(const void *left,
                                               const void *right) {
  const ny_native_call_effect_index_entry_t *a = left;
  const ny_native_call_effect_index_entry_t *b = right;
  int names = strcmp(a->name, b->name);
  if (names)
    return names;
  return a->function_index < b->function_index   ? -1
         : a->function_index > b->function_index ? 1
                                                 : 0;
}

static bool
ny_native_call_effect_index_build(ny_native_call_effect_index_t *index,
                                  const char **names, size_t count) {
  if (!index || !names || count == 0)
    return false;
  index->entries = malloc(count * sizeof(*index->entries));
  if (!index->entries)
    return false;
  for (size_t i = 0; i < count; ++i) {
    if (!names[i])
      continue;
    index->entries[index->len++] = (ny_native_call_effect_index_entry_t){
        .name = names[i], .function_index = i};
  }
  qsort(index->entries, index->len, sizeof(*index->entries),
        ny_native_call_effect_index_compare);
  /* Mangled names share long prefixes, so a sorted search pays many expensive
   * strcmps per call site.  Inserting in sorted order keeps the lowest
   * function index for a duplicated name.  A failed allocation falls back to
   * the sorted search. */
  size_t capacity = 16;
  while (capacity < index->len * 2)
    capacity <<= 1;
  index->slots = calloc(capacity, sizeof(*index->slots));
  if (index->slots) {
    index->slot_mask = capacity - 1;
    for (size_t e = 0; e < index->len; ++e) {
      size_t i = (size_t)ny_native_call_effect_hash(index->entries[e].name) &
                 index->slot_mask;
      bool duplicate = false;
      while (index->slots[i]) {
        if (strcmp(index->entries[index->slots[i] - 1].name,
                   index->entries[e].name) == 0) {
          duplicate = true;
          break;
        }
        i = (i + 1) & index->slot_mask;
      }
      if (!duplicate)
        index->slots[i] = (uint32_t)e + 1;
    }
  }
  return true;
}

static bool
ny_native_call_effect_index_find(const ny_native_call_effect_index_t *index,
                                 const char *name, size_t *function_index) {
  if (!index || !index->entries || !name)
    return false;
  if (index->slots) {
    for (size_t i = (size_t)ny_native_call_effect_hash(name) & index->slot_mask;
         index->slots[i]; i = (i + 1) & index->slot_mask) {
      const ny_native_call_effect_index_entry_t *entry =
          &index->entries[index->slots[i] - 1];
      if (strcmp(entry->name, name) == 0) {
        if (function_index)
          *function_index = entry->function_index;
        return true;
      }
    }
    return false;
  }
  size_t lo = 0, hi = index->len;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    int cmp = strcmp(index->entries[mid].name, name);
    if (cmp < 0)
      lo = mid + 1;
    else
      hi = mid;
  }
  if (lo == index->len || strcmp(index->entries[lo].name, name) != 0)
    return false;
  if (function_index)
    *function_index = index->entries[lo].function_index;
  return true;
}

#include "hotdeps.h"

static unsigned
nyr_observable_effects(const nyr_inst_t *in, const char **names, size_t count,
                       const ny_native_call_effect_index_t *index,
                       const unsigned *summaries) {
  if (!in)
    return 0;
  unsigned e;
  if (in->op == NYIR_CALL) {
    size_t callee_index;
    if (in->symbol &&
        ny_native_call_effect_index_find(index, in->symbol, &callee_index))
      return NYIR_EFFECT_CALL | summaries[callee_index];
    /* Keep the conservative compatibility
     * path if index allocation failed. With
     * an index, a miss is definitive: every
     * named function is indexed. */
    if (in->symbol && names && count && (!index || !index->entries)) {
      for (size_t i = 0; i < count; ++i) {
        if (names[i] && strcmp(names[i], in->symbol) == 0)
          return summaries[i]; /* already includes
                                  NYIR_EFFECT_CALL */
      }
    }
    /* A partial live-reload build: a live function outside it keeps the
     * summary its callers were built with. */
    unsigned live_effects = 0;
    if (in->symbol && index && index->entries &&
        nyr_hot_external_effects(in->symbol, &live_effects))
      return live_effects; /* as the summary worklist joins callees */
    e = nyr_call_effect_summary(in);
  } else {
    e = in->effects | nyr_inst_effects(in);
  }
  e &=
      ~(NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_CONTROL);
  return e;
}

static void nyr_compute_call_effects_fixed_point(
    nyr_func_t *funcs, const char **names, size_t count,
    const ny_native_call_effect_index_t *index, unsigned *summaries) {
  for (size_t i = 0; i < count; ++i)
    summaries[i] = 0;
  /*
   * Gauss-Seidel fixed point over the call
   * graph.  Summaries only grow (OR), so
   * starting from zero and iterating to a
   * fixpoint is sound and terminates;
   * recursion keeps a self-call's
   * contribution fixed after the first pass
   * because its summary is already folded
   * in.
   */
  size_t max_iters = count + 2;
  for (size_t iter = 0; iter < max_iters; ++iter) {
    bool changed = false;
    for (size_t i = 0; i < count; ++i) {
      unsigned s = 0;
      for (size_t j = 0; j < funcs[i].len; ++j)
        s |= nyr_observable_effects(&funcs[i].data[j], names, count, index,
                                    summaries);
      if (s != summaries[i]) {
        summaries[i] = s;
        changed = true;
      }
    }
    if (!changed)
      break;
  }
}

typedef struct {
  nyr_func_t *funcs;
  const char **names;
  size_t count;
  const ny_native_call_effect_index_t *index;
  unsigned *summaries;
  unsigned char *has_edge;
} nyr_parallel_direct_effects_ctx_t;

static size_t nyr_func_range_work(const nyr_func_t *funcs, size_t count);

static bool nyr_parallel_direct_effects_task(size_t i, void *ctx_ptr) {
  nyr_parallel_direct_effects_ctx_t *ctx = ctx_ptr;
  nyr_func_t *f = &ctx->funcs[i];
  unsigned direct = 0;
  unsigned char edge = 0;
  for (size_t j = 0; j < f->len; ++j) {
    const nyr_inst_t *in = &f->data[j];
    size_t callee;
    if (in->op == NYIR_CALL && in->symbol &&
        ny_native_call_effect_index_find(ctx->index, in->symbol, &callee)) {
      edge = 1;
    } else {
      direct |= nyr_observable_effects(in, ctx->names, ctx->count, ctx->index,
                                       ctx->summaries);
    }
  }
  ctx->summaries[i] = direct;
  ctx->has_edge[i] = edge;
  return true;
}

static const unsigned char *g_nyr_std_skip = NULL;

static bool nyr_parallel_temp_recycle_task(size_t i, void *ctx_ptr) {
  if (g_nyr_std_skip && g_nyr_std_skip[i])
    return true;
  nyr_func_t *funcs = ctx_ptr;
  if (nyr_temp_recycle(&funcs[i]))
    nyr_refresh_metadata(&funcs[i]);
  return true;
}

typedef struct {
  nyr_func_t *funcs;
  const nyr_local_free_ctx_t *lf;
} nyr_parallel_local_free_ctx_t;

typedef struct {
  nyr_func_t *funcs;
  size_t count;
} nyr_local_free_par_ctx_t;

static bool nyr_local_free_par(size_t n, bool (*task)(size_t, void *),
                               void *arg, void *par_ctx) {
  nyr_local_free_par_ctx_t *p = par_ctx;
  return p && n == p->count &&
         ny_parallel_for(n, nyr_func_range_work(p->funcs, n), task, arg);
}

static bool nyr_parallel_local_free_task(size_t i, void *ctx_ptr) {
  if (g_nyr_std_skip && g_nyr_std_skip[i])
    return true;
  nyr_parallel_local_free_ctx_t *ctx = ctx_ptr;
  if (nyr_local_free(&ctx->funcs[i], ctx->lf))
    nyr_refresh_metadata(&ctx->funcs[i]);
  return true;
}

/*
 * Function attributes by emitted name. Lowering drops duplicate symbols and
 * lowers lambdas in the same output array, and the early dead-function prune
 * compacts it, so `funcs_out[k]` is not `all_fns[k]` in large programs. A
 * positional lookup read `@inline`/`@noinline` from an unrelated declaration
 * (bvh.overlap lost `@inline`, bvh._node_bounds gained it). Match by the
 * emitted name instead.
 */
enum {
  NYR_FN_ATTR_INLINE = 1u,
  NYR_FN_ATTR_NOINLINE = 2u,
  NYR_FN_ATTR_STDLIB = 4u,
  NYR_FN_ATTR_FUNC = 8u,
};
typedef struct {
  char *name;
  unsigned flags;
} nyr_fn_attr_ent_t;
typedef struct {
  nyr_fn_attr_ent_t *ents;
  size_t len;
} nyr_fn_attr_table_t;
static int nyr_fn_attr_cmp(const void *a, const void *b) {
  return strcmp(((const nyr_fn_attr_ent_t *)a)->name,
                ((const nyr_fn_attr_ent_t *)b)->name);
}
static void nyr_fn_attr_table_free(nyr_fn_attr_table_t *t) {
  if (!t)
    return;
  for (size_t i = 0; i < t->len; ++i)
    free(t->ents[i].name);
  free(t->ents);
  t->ents = NULL;
  t->len = 0;
}
static void nyr_fn_attr_table_build(nyr_fn_attr_table_t *t,
                                    ny_native_fn_index_t *index,
                                    const program_t *prog,
                                    const ny_options *opt,
                                    const stmt_t *const *all_fns,
                                    size_t all_fn_count) {
  t->ents = NULL;
  t->len = 0;
  if (!all_fns || !all_fn_count)
    return;
  t->ents = calloc(all_fn_count, sizeof(*t->ents));
  if (!t->ents)
    return;
  for (size_t i = 0; i < all_fn_count; ++i) {
    const stmt_t *fn = all_fns[i];
    if (!fn || fn->kind != NY_S_FUNC || !fn->as.fn.name)
      continue;
    const char *nm = ny_native_emitted_fn_name(index, prog, opt, fn);
    char *copy = nm ? strdup(nm) : NULL;
    if (!copy)
      continue;
    unsigned flags = NYR_FN_ATTR_FUNC;
    if (fn->as.fn.attr_inline)
      flags |= NYR_FN_ATTR_INLINE;
    if (fn->as.fn.attr_noinline)
      flags |= NYR_FN_ATTR_NOINLINE;
    if (ny_is_stdlib_tok(fn->tok))
      flags |= NYR_FN_ATTR_STDLIB;
    t->ents[t->len].name = copy;
    t->ents[t->len].flags = flags;
    t->len++;
  }
  qsort(t->ents, t->len, sizeof(*t->ents), nyr_fn_attr_cmp);
}
/* 0 when the name is not a known declaration (lambdas, synthesized). */
static unsigned nyr_fn_attr_lookup(const nyr_fn_attr_table_t *t,
                                   const char *name) {
  if (!t || !t->len || !name)
    return 0;
  nyr_fn_attr_ent_t key = {.name = (char *)name};
  const nyr_fn_attr_ent_t *hit =
      bsearch(&key, t->ents, t->len, sizeof(*t->ents), nyr_fn_attr_cmp);
  /* Two declarations can share an emitted name; keep their union. */
  if (!hit)
    return 0;
  unsigned flags = hit->flags;
  for (const nyr_fn_attr_ent_t *p = hit; p > t->ents && strcmp((p - 1)->name, name) == 0; --p)
    flags |= (p - 1)->flags;
  for (const nyr_fn_attr_ent_t *p = hit + 1;
       p < t->ents + t->len && strcmp(p->name, name) == 0; ++p)
    flags |= p->flags;
  return flags;
}

typedef struct {
  nyr_func_t *funcs;
  unsigned char *changed;
  const char **names;
  const size_t *schedule;
} nyr_parallel_small_inline_ctx_t;

typedef struct {
  const nyr_inline_callee_t *src;
  const size_t *indices;
  nyr_inline_callee_t *dst_callees;
  nyr_func_t *dst_clones;
  unsigned char *ok;
} nyr_parallel_small_clone_ctx_t;

static bool nyr_parallel_small_clone_task(size_t idx, void *ctx_ptr) {
  nyr_parallel_small_clone_ctx_t *ctx = ctx_ptr;
  size_t r = ctx->indices[idx];
  const nyr_func_t *cf = ctx->src[r].func;
  if (!nyr_ir_func_clone(cf, &ctx->dst_clones[idx])) {
    ctx->ok[idx] = 0;
    return true;
  }
  ctx->dst_callees[idx].name = ctx->src[r].name;
  ctx->dst_callees[idx].func = &ctx->dst_clones[idx];
  ctx->dst_callees[idx].force = ctx->src[r].force;
  ctx->ok[idx] = 1;
  return true;
}

static bool nyr_parallel_small_inline_task(size_t slot, void *ctx_ptr) {
  nyr_parallel_small_inline_ctx_t *ctx = ctx_ptr;
  size_t i = ctx->schedule ? ctx->schedule[slot] : slot;
  if (g_nyr_std_skip && g_nyr_std_skip[i])
    return true;
  nyr_func_t *f = &ctx->funcs[i];
  if (!f->has_symbol_calls)
    return true;
  size_t len_before = f->len;
  int nv_before = f->next_value;
  uint64_t fp_before = (uint64_t)len_before * UINT64_C(1099511628211);
  for (size_t k = 0; k < len_before; ++k)
    fp_before = (fp_before ^ (uint64_t)f->data[k].op ^
                 ((uint64_t)(uintptr_t)f->data[k].symbol << 8) ^
                 ((uint64_t)f->data[k].imm << 16)) *
                UINT64_C(1099511628211);
  nyr_hot_calls_t hot_before;
  nyr_hot_calls_begin(f, &hot_before);
  const char *hot_prev =
      nyr_hot_dep_set_current(ctx->names ? ctx->names[i] : NULL);
  bool inlined = nyr_inline_small(f);
  if (inlined && f->len <= 8192) {
    size_t len_mid = f->len;
    int nv_mid = f->next_value;
    inlined = nyr_inline_general(f);
    if (inlined && (f->len != len_mid || f->next_value != nv_mid))
      inlined = nyr_inline_small(f);
  }
  nyr_hot_dep_set_current(hot_prev);
  nyr_hot_calls_end(f, ctx->names ? ctx->names[i] : NULL, &hot_before);
  if (inlined) {
    bool modified = (f->len != len_before || f->next_value != nv_before);
    if (!modified) {
      size_t len_after = f->len;
      uint64_t fp_after = (uint64_t)len_after * UINT64_C(1099511628211);
      for (size_t k = 0; k < len_after; ++k)
        fp_after = (fp_after ^ (uint64_t)f->data[k].op ^
                    ((uint64_t)(uintptr_t)f->data[k].symbol << 8) ^
                    ((uint64_t)f->data[k].imm << 16)) *
                   UINT64_C(1099511628211);
      modified = (fp_after != fp_before);
    }
    if (modified) {
      ctx->changed[i] = 1;
      (void)nyr_mem2reg(f);
      (void)nyr_copy_prop(f);
      (void)nyr_dce(f);
      (void)nyr_compact(f);
      nyr_refresh_metadata(f);
    }
  }
  return true;
}

typedef struct {
  nyr_func_t *funcs;
  const unsigned char *changed;
  int opt_level;
  const ny_options *opt;
  const size_t *schedule;
  size_t skip_prefix;
} nyr_parallel_post_small_opt_ctx_t;

static bool nyr_parallel_post_small_opt_task(size_t slot, void *ctx_ptr) {
  nyr_parallel_post_small_opt_ctx_t *ctx = ctx_ptr;
  size_t i = ctx->schedule ? ctx->schedule[slot] : slot;
  if (g_nyr_std_skip && g_nyr_std_skip[i])
    return true;
  if (!ctx->changed[i] || (ctx->skip_prefix && i < ctx->skip_prefix))
    return true;
  nyr_func_t *f = &ctx->funcs[i];
  char err[256] = {0};
  if (nyr_resolve_local_store_classes(f, err, sizeof(err))) {
    (void)nyr_ir_optimize_with_options(f, ctx->opt_level,
                                       nyr_stmt_ir_opt_options(ctx->opt));
    nyr_refresh_metadata(f);
  }
  return true;
}

static bool nyr_parallel_reconcile_classes_task(size_t i, void *ctx_ptr) {
  nyr_func_t *funcs = ctx_ptr;
  nyr_reconcile_local_scalar_classes(&funcs[i]);
  return true;
}

static void nyr_compute_call_effects(nyr_func_t *funcs, const char **names,
                                     size_t count,
                                     const ny_native_call_effect_index_t *index,
                                     unsigned *summaries) {
  if (!funcs || !names || !summaries || count == 0)
    return;
  /* Without the name index we cannot build
   * reverse edges, so preserve the complete
   * compatibility fixed point instead of
   * under-propagating effects. */
  if (!index || !index->entries) {
    nyr_compute_call_effects_fixed_point(funcs, names, count, index, summaries);
    return;
  }
  if (count == SIZE_MAX || count + 1 > SIZE_MAX / sizeof(size_t)) {
    nyr_compute_call_effects_fixed_point(funcs, names, count, index, summaries);
    return;
  }

  /*
   * Infer direct effects once and build the
   * reverse call graph. The former global
   * fixed-point loop rescanned every
   * instruction in every function on every
   * iteration, even when only one leaf
   * summary had changed. A worklist only
   * revisits callers whose callee's summary
   * grows.
   */
  size_t *caller_offsets = calloc(count + 1, sizeof(*caller_offsets));
  unsigned char *has_edge = calloc(count, sizeof(*has_edge));
  if (!caller_offsets || !has_edge) {
    free(caller_offsets);
    free(has_edge);
    nyr_compute_call_effects_fixed_point(funcs, names, count, index, summaries);
    return;
  }
  memset(summaries, 0, count * sizeof(*summaries));
  nyr_parallel_direct_effects_ctx_t dctx = {.funcs = funcs,
                                            .names = names,
                                            .count = count,
                                            .index = index,
                                            .summaries = summaries,
                                            .has_edge = has_edge};
  if (!ny_parallel_for(count, nyr_func_range_work(funcs, count),
                       nyr_parallel_direct_effects_task, &dctx)) {
    for (size_t i = 0; i < count; ++i)
      (void)nyr_parallel_direct_effects_task(i, &dctx);
  }
  size_t edge_count = 0;
  bool graph_ok = true;
  for (size_t i = 0; i < count && graph_ok; ++i) {
    if (!has_edge[i])
      continue;
    for (size_t j = 0; j < funcs[i].len; ++j) {
      const nyr_inst_t *in = &funcs[i].data[j];
      size_t callee;
      if (in->op == NYIR_CALL && in->symbol &&
          ny_native_call_effect_index_find(index, in->symbol, &callee)) {
        if (caller_offsets[callee + 1] == SIZE_MAX || edge_count == SIZE_MAX) {
          graph_ok = false;
          break;
        }
        caller_offsets[callee + 1]++;
        edge_count++;
      }
    }
  }
  if (!graph_ok || edge_count > SIZE_MAX / sizeof(size_t)) {
    free(has_edge);
    free(caller_offsets);
    nyr_compute_call_effects_fixed_point(funcs, names, count, index, summaries);
    return;
  }
  for (size_t i = 1; i <= count; ++i) {
    if (caller_offsets[i] > SIZE_MAX - caller_offsets[i - 1]) {
      graph_ok = false;
      break;
    }
    caller_offsets[i] += caller_offsets[i - 1];
  }
  size_t *callers =
      graph_ok && edge_count ? malloc(edge_count * sizeof(*callers)) : NULL;
  size_t *cursor = graph_ok ? malloc(count * sizeof(*cursor)) : NULL;
  size_t *queue = graph_ok ? malloc(count * sizeof(*queue)) : NULL;
  bool *queued = graph_ok ? calloc(count, sizeof(*queued)) : NULL;
  if (!graph_ok || (edge_count && !callers) || !cursor || !queue || !queued) {
    free(has_edge);
    free(caller_offsets);
    free(callers);
    free(cursor);
    free(queue);
    free(queued);
    nyr_compute_call_effects_fixed_point(funcs, names, count, index, summaries);
    return;
  }
  memcpy(cursor, caller_offsets, count * sizeof(*cursor));
  for (size_t i = 0; i < count; ++i) {
    if (!has_edge[i])
      continue;
    for (size_t j = 0; j < funcs[i].len; ++j) {
      const nyr_inst_t *in = &funcs[i].data[j];
      size_t callee;
      if (in->op == NYIR_CALL && in->symbol &&
          ny_native_call_effect_index_find(index, in->symbol, &callee))
        callers[cursor[callee]++] = i;
    }
  }
  free(has_edge);

  size_t head = 0, tail = 0, pending = 0;
  for (size_t i = 0; i < count; ++i) {
    if (!summaries[i])
      continue;
    queue[tail] = i;
    tail = (tail + 1) % count;
    queued[i] = true;
    pending++;
  }
  while (pending) {
    size_t callee = queue[head];
    head = (head + 1) % count;
    pending--;
    queued[callee] = false;
    unsigned effects = summaries[callee];
    for (size_t e = caller_offsets[callee]; e < caller_offsets[callee + 1];
         ++e) {
      size_t caller = callers[e];
      unsigned joined = summaries[caller] | effects;
      if (joined == summaries[caller])
        continue;
      summaries[caller] = joined;
      if (!queued[caller]) {
        queue[tail] = caller;
        tail = (tail + 1) % count;
        queued[caller] = true;
        pending++;
      }
    }
  }
  free(caller_offsets);
  free(callers);
  free(cursor);
  free(queue);
  free(queued);
}

/*
 * Attach the inferred summary to calls of
 * user functions whose effects are provably
 * pure (no writes, allocation, IO, threads,
 * FFI, or unknown behavior).  Such calls
 * become LICM candidates and result-unused
 * DCE candidates, matching how C compilers
 * treat pure helpers.
 */
static bool nyr_patch_call_effects(nyr_func_t *f, const char **names,
                                   size_t count,
                                   const ny_native_call_effect_index_t *index,
                                   const unsigned *summaries) {
  if (!f || !names || !summaries || count == 0)
    return false;
  bool has_tagged_call = false;
  for (size_t j = 0; j < f->len; ++j) {
    nyr_inst_t *in = &f->data[j];
    if (in->op != NYIR_CALL || !in->symbol)
      continue;
    size_t k;
    bool found = ny_native_call_effect_index_find(index, in->symbol, &k);
    if (!found && (!index || !index->entries)) {
      for (k = 0; k < count; ++k)
        if (names[k] && strcmp(names[k], in->symbol) == 0) {
          found = true;
          break;
        }
    }
    if (found) {
      unsigned s = summaries[k];
      const unsigned cse_safe = NYIR_EFFECT_CALL | NYIR_EFFECT_READ_LOCAL |
                                NYIR_EFFECT_CONTROL | NYIR_EFFECT_MAY_TRAP;
      /* Compact classification report:
       * per-site lines defer to -vvvvvv;
       * below that, unique callees and site
       * counts summarize once. */
      bool tagged = (s & ~cse_safe) == 0;
      if (tagged) {
        in->flags |= NYIR_INST_F_EFFECTS_KNOWN;
        in->effects = NYIR_EFFECT_CALL | s;
        has_tagged_call = true;
      }
    }
  }
  return has_tagged_call;
}
static bool nyr_has_phi(const nyr_func_t *f) {
  if (!f)
    return false;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_PHI)
      return true;
  return false;
}

/*
 * Parallel NYIR construction.
 *
 * Lowering reads and fills the shared compilation caches, so it stays on the
 * calling thread. The per-function optimizer sweeps afterwards touch only
 * their own body (plus read-only tables), and run on the thread pool. Each
 * sweep reproduces the sequential result exactly: the only cross-function
 * reads are the inliner's callee bodies, and the post-inline sweep gives each
 * caller the same callee bodies the sequential order would (see
 * nyr_post_inline_levels). Diagnostics that print or carry state between
 * functions keep the sequential path.
 */
static bool nyr_build_parallel_enabled(const ny_options *opt) {
  if (ny_parallel_threads() < 2 || ny_env_enabled("NYTRIX_SERIAL_NYIR_BUILD"))
    return false;
  if (verbose_enabled > 0 || ny_dbg_verbosity() > 0 || ny_dbg_enabled ||
      ny_trace_all_enabled())
    return false;
  if (opt &&
      (opt->nyr_ir_verify || opt->nyr_pass_stats || opt->nyr_dump_stats ||
       opt->native_oracle_per_pass || opt->native_tv_seed_trials > 0 ||
       opt->mixed_disasm || opt->nyr_track_value >= 0 ||
       opt->native_dump_ir_path || opt->nyr_dump_bin_path ||
       opt->native_profile_use_path ||
       (opt->nyr_stop_after && opt->nyr_stop_after[0])))
    return false;
  static const char *const serial_env[] = {
      "NY_DUMP_FN",          "NY_LIST_FNS",         "NYTRIX_FINGERPRINT_PROFILE",
      "NY_TRACE_O3",         "NY_TRACE_LOWER",      "NY_TRACE_NATIVE_BUILD",
      "NY_TRACE_PHASE_MEMORY", "NYTRIX_DEBUG_POOLNAME", "NYTRIX_FAIL_IR",
      "NYTRIX_INLINE_TRACE_ALL"};
  for (size_t i = 0; i < sizeof(serial_env) / sizeof(serial_env[0]); ++i)
    if (getenv(serial_env[i]))
      return false;
  return true;
}

static size_t nyr_func_range_work(const nyr_func_t *funcs, size_t count) {
  size_t work = 0;
  for (size_t i = 0; i < count; ++i)
    work += funcs[i].len > SIZE_MAX - work ? 0 : funcs[i].len;
  return work;
}

typedef struct {
  nyr_func_t *funcs;
  const nyr_deferred_finalize_t *deferred;
  const ny_options *opt;
  char (*errors)[256];
  const size_t *schedule; /* task -> function, largest first */
} nyr_parallel_finalize_ctx_t;

/* Function indexes ordered by instruction count, largest first, so the
 * biggest bodies start early instead of ending a parallel region alone. */
static size_t *nyr_schedule_largest_first(const nyr_func_t *funcs,
                                          const size_t *ids, size_t n) {
  size_t *s = malloc((n ? n : 1) * sizeof(*s));
  if (!s)
    return NULL;
  for (size_t i = 0; i < n; ++i)
    s[i] = ids ? ids[i] : i;
  /* stable bottom-up merge sort: ties keep their input order */
  size_t *tmp = malloc((n ? n : 1) * sizeof(*tmp));
  if (!tmp)
    return s;
  for (size_t width = 1; width < n; width *= 2) {
    for (size_t lo = 0; lo < n; lo += 2 * width) {
      size_t mid = lo + width < n ? lo + width : n;
      size_t hi = lo + 2 * width < n ? lo + 2 * width : n;
      size_t a = lo, b = mid, k = lo;
      while (a < mid && b < hi)
        tmp[k++] = funcs[s[b]].len > funcs[s[a]].len ? s[b++] : s[a++];
      while (a < mid)
        tmp[k++] = s[a++];
      while (b < hi)
        tmp[k++] = s[b++];
    }
    memcpy(s, tmp, n * sizeof(*s));
  }
  free(tmp);
  return s;
}

static bool nyr_parallel_finalize_task(size_t task, void *opaque) {
  nyr_parallel_finalize_ctx_t *ctx = opaque;
  size_t i = ctx->schedule ? ctx->schedule[task] : task;
  if (g_nyr_std_skip && g_nyr_std_skip[i])
    return true;
  const nyr_deferred_finalize_t *d = &ctx->deferred[i];
  nyr_func_t *f = &ctx->funcs[i];
  char *err = ctx->errors[i];
  size_t err_len = sizeof(ctx->errors[i]);
  static _Atomic int nyr_verify_env = -1;
  int verify_on = atomic_load_explicit(&nyr_verify_env, memory_order_relaxed);
  if (verify_on < 0) {
    const char *e = getenv("NYTRIX_NYR_VERIFY");
    verify_on = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&nyr_verify_env, verify_on, memory_order_relaxed);
  }
  const bool run_verify =
      verify_on != 0 || (ctx->opt && ctx->opt->nyr_ir_verify);
  if (!nyr_resolve_local_store_classes(f, err, err_len) ||
      (run_verify && !nyr_ir_verify(f, err, err_len)) ||
      !nyr_verify_constant_time(f, err, err_len))
    return nyr_finalize_fail(f, d->fn_name, err);
  return nyr_finalize_optimize(f, d->opt_level, ctx->opt, d->fn_name,
                               d->profile_name, err, err_len);
}

/* mem2reg/copy-prop/DCE/compact cleanup that precedes inlining. */
static bool nyr_parallel_cleanup_task(size_t i, void *opaque) {
  if (g_nyr_std_skip && g_nyr_std_skip[i])
    return true;
  nyr_func_t *funcs = opaque;
  (void)nyr_mem2reg(&funcs[i]);
  (void)nyr_copy_prop(&funcs[i]);
  (void)nyr_dce(&funcs[i]);
  (void)nyr_compact(&funcs[i]);
  nyr_refresh_metadata(&funcs[i]);
  return true;
}

typedef struct {
  nyr_func_t *funcs;
  const char **names;
  size_t count;
  const ny_native_call_effect_index_t *index;
  const unsigned *summaries;
} nyr_parallel_effect_patch_ctx_t;

static bool nyr_parallel_effect_patch_task(size_t i, void *opaque) {
  nyr_parallel_effect_patch_ctx_t *ctx = opaque;
  nyr_func_t *f = &ctx->funcs[i];
  if (!nyr_patch_call_effects(f, ctx->names, ctx->count, ctx->index,
                              ctx->summaries))
    return true;
  (void)nyr_cse(f);
  (void)nyr_copy_prop(f);
  (void)nyr_dce(f);
  (void)nyr_compact(f);
  nyr_refresh_metadata(f);
  return true;
}

typedef struct {
  nyr_func_t *funcs;
  const char **names;
  const size_t *order;
  /* Registry view: snapshot bodies by registry index, and for each function
   * the first registry index that must still read its pre-sweep body. */
  const nyr_func_t *const *snapshot;
  const size_t *view_first;
  int opt_level;
  const ny_options *opt;
  char (*errors)[256];
  bool general_inline_only;
  bool *inline_changed_out;
} nyr_parallel_post_inline_ctx_t;

static bool nyr_parallel_post_inline_task(size_t k, void *opaque) {
  nyr_parallel_post_inline_ctx_t *ctx = opaque;
  size_t i = ctx->order[k];
  if (g_nyr_std_skip && g_nyr_std_skip[i])
    return true;
  nyr_func_t *f = &ctx->funcs[i];
  char *err = ctx->errors[i];
  size_t err_len = sizeof(ctx->errors[i]);
  const char *trace_fn =
      ctx->names && ctx->names[i] ? ctx->names[i] : "<anonymous>";
  if (ctx->general_inline_only) {
    size_t len_before = f->len;
    int nv_before = f->next_value;
    nyr_hot_calls_t hot_before;
    nyr_hot_calls_begin(f, &hot_before);
    const char *hot_prev =
        nyr_hot_dep_set_current(ctx->names ? ctx->names[i] : NULL);
    nyr_inline_set_thread_snapshot(ctx->snapshot, ctx->view_first[i]);
    bool ok = nyr_inline_general(f);
    nyr_inline_set_thread_snapshot(NULL, 0);
    nyr_hot_dep_set_current(hot_prev);
    nyr_hot_calls_end(f, ctx->names ? ctx->names[i] : NULL, &hot_before);
    if (!ok) {
      nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
      return false;
    }
    if (f->len != len_before || f->next_value != nv_before) {
      if (ctx->inline_changed_out)
        ctx->inline_changed_out[i] = true;
      nyr_refresh_metadata(f);
    }
    return true;
  }
  if (!nyr_resolve_local_store_classes(f, err, err_len)) {
    if (!err[0])
      snprintf(err, err_len, "native NYIR: local store classes failed");
    return false;
  }
  nyr_hot_calls_t hot_before;
  nyr_hot_calls_begin(f, &hot_before);
  const char *hot_prev =
      nyr_hot_dep_set_current(ctx->names ? ctx->names[i] : NULL);
  nyr_inline_set_thread_snapshot(ctx->snapshot, ctx->view_first[i]);
  bool ok = nyr_ir_optimize_with_options(f, ctx->opt_level,
                                         nyr_stmt_ir_opt_options(ctx->opt));
  if (ok && ctx->opt_level >= 2) {
    size_t before_self_peel = f->len;
    int before_self_values = f->next_value;
    if (!nyr_inline_self_recursive(f, trace_fn)) {
      nyr_set_error(err, err_len,
                    "native NYIR: self-recursive peel failed verification");
      ok = false;
    } else if (f->len != before_self_peel ||
               f->next_value != before_self_values) {
      if (!nyr_ir_verify(f, err, err_len)) {
        nyr_set_error(err, err_len,
                      "native NYIR: self-recursive peel failed verification");
        ok = false;
      } else {
        ok = nyr_optimize_with_stats_options(f, NULL, ctx->opt_level,
                                             nyr_stmt_ir_opt_options(ctx->opt));
      }
    }
  }
  if (ok && ctx->opt_level >= 2) {
    size_t before_tail_calls = f->len;
    if (!nyr_tail_call(f, trace_fn)) {
      nyr_set_error(err, err_len,
                    "native NYIR: recursive-call rewrite failed verification");
      ok = false;
    } else if (f->len != before_tail_calls) {
      if (!nyr_ir_verify(f, err, err_len)) {
        nyr_set_error(err, err_len,
                      "native NYIR: recursive-call rewrite failed verification");
        ok = false;
      } else {
        ok = nyr_optimize_with_stats_options(f, NULL, ctx->opt_level,
                                             nyr_stmt_ir_opt_options(ctx->opt));
      }
    }
  }
  nyr_inline_set_thread_snapshot(NULL, 0);
  nyr_hot_dep_set_current(hot_prev);
  nyr_hot_calls_end(f, ctx->names ? ctx->names[i] : NULL, &hot_before);
  if (ok && !nyr_verify_constant_time(f, err, err_len)) {
    return false;
  }
  if (!ok) {
    nyr_set_error(err, err_len,
                  "native NYIR optimization failed "
                  "in '%s'",
                  trace_fn);
    return false;
  }
  nyr_refresh_metadata(f);
  return true;
}

/*
 * Name -> function index, with the inline registry's matching rule: an
 * optional `ny_fn_` prefix is ignored and the first duplicate wins.
 */
typedef struct {
  const char *name;
  size_t index;
} nyr_build_name_slot_t;

typedef struct {
  nyr_build_name_slot_t *slots;
  size_t mask;
} nyr_build_name_map_t;

static const char *nyr_build_name_normalize(const char *name) {
  return name && strncmp(name, "ny_fn_", 6) == 0 ? name + 6 : name;
}

static uint64_t nyr_build_name_hash(const char *name) {
  uint64_t h = UINT64_C(1469598103934665603);
  for (const unsigned char *p = (const unsigned char *)name; *p; ++p) {
    h ^= *p;
    h *= UINT64_C(1099511628211);
  }
  return h;
}

static bool nyr_build_name_map_init(nyr_build_name_map_t *map,
                                    const char **names, size_t count) {
  size_t cap = 16;
  if (count > SIZE_MAX / 2)
    return false;
  while (cap < count * 2) {
    if (cap > SIZE_MAX / 2)
      return false;
    cap <<= 1;
  }
  if (cap > SIZE_MAX / sizeof(*map->slots))
    return false;
  map->slots = calloc(cap, sizeof(*map->slots));
  if (!map->slots)
    return false;
  map->mask = cap - 1;
  for (size_t i = 0; i < count; ++i) {
    const char *name = nyr_build_name_normalize(names[i]);
    if (!name)
      continue;
    size_t slot = (size_t)nyr_build_name_hash(name) & map->mask;
    while (map->slots[slot].name && strcmp(map->slots[slot].name, name) != 0)
      slot = (slot + 1) & map->mask;
    if (!map->slots[slot].name)
      map->slots[slot] = (nyr_build_name_slot_t){.name = name, .index = i};
  }
  return true;
}

static size_t nyr_build_name_map_find(const nyr_build_name_map_t *map,
                                      const char *symbol) {
  const char *name = nyr_build_name_normalize(symbol);
  if (!name || !map->slots)
    return SIZE_MAX;
  for (size_t slot = (size_t)nyr_build_name_hash(name) & map->mask;
       map->slots[slot].name; slot = (slot + 1) & map->mask)
    if (strcmp(map->slots[slot].name, name) == 0)
      return map->slots[slot].index;
  return SIZE_MAX;
}

static token_t nyr_worker_warning_token(nyr_debug_loc_t loc) {
  /* The diagnostic renderer requires an interned path, even after inlining. */
  token_t tok = {.line = (int)loc.line, .col = (int)loc.column};
  if (loc.file)
    tok.filename = ny_intern_get(ny_intern_cstr(loc.file));
  return tok;
}

/* Find a shortest heap call. A transitive allocation bit alone includes
 * stack temporaries and misses callbacks with opaque effects. Keep the
 * first opaque edge as a fallback if there is no concrete allocation. */
static void nyr_warn_worker_allocs(const nyr_func_t *main_fn,
                                   const nyr_func_t *funcs, const char **names,
                                   size_t count,
                                   const ny_native_call_effect_index_t *index) {
  if (!index->entries)
    return;
  bool *checked = calloc(count, sizeof(*checked));
  bool *seen = calloc(count, sizeof(*seen));
  size_t *queue = calloc(count, sizeof(*queue));
  if (!checked || !seen || !queue)
    goto done;
  for (size_t i = 0; i <= count; ++i) {
    const nyr_func_t *f = i == count ? main_fn : &funcs[i];
    for (size_t j = 0; j < f->len; ++j) {
      const nyr_inst_t *spawn = &f->data[j];
      if (spawn->op != NYIR_CALL || !spawn->symbol || spawn->imm < 1 ||
          (strcmp(spawn->symbol, "rt_thread_spawn_raw") &&
           strcmp(spawn->symbol, "rt_thread_spawn_call_abi") &&
           strcmp(spawn->symbol, "rt_thread_launch_call_abi")))
        continue;
      int arg = spawn->a;
      size_t entry = SIZE_MAX;
      for (size_t k = j; k && arg >= 0;) {
        const nyr_inst_t *def = &f->data[--k];
        if (def->dst != arg)
          continue;
        if (def->op == NYIR_COPY) {
          arg = def->a;
          continue;
        }
        if (def->op == NYIR_ADDR_SYMBOL && def->symbol)
          ny_native_call_effect_index_find(
              index, nyr_build_name_normalize(def->symbol), &entry);
        break;
      }
      if (entry >= count) {
        ny_diag_warning_code(nyr_worker_warning_token(spawn->debug), 2103,
                             "dynamic worker target: allocation behavior is "
                             "unknown. Check ownership before spawning");
        continue;
      }
      if (checked[entry])
        continue;
      checked[entry] = true;
      memset(seen, 0, count * sizeof(*seen));
      queue[0] = entry;
      seen[entry] = true;
      size_t end = 1;
      const nyr_inst_t *witness = NULL;
      size_t witness_owner = entry;
      const char *opaque = NULL;
      for (size_t head = 0; head < end; ++head) {
        size_t owner = queue[head];
        const nyr_func_t *body = &funcs[owner];
        for (size_t k = 0; k < body->len; ++k) {
          const nyr_inst_t *call = &body->data[k];
          if (call->op != NYIR_CALL)
            continue;
          size_t callee;
          const char *symbol = call->symbol;
          if (symbol && !(call->flags & NYIR_INST_F_EXTERN) &&
              ny_native_call_effect_index_find(
                  index, nyr_build_name_normalize(symbol), &callee)) {
            if (callee < count && !seen[callee]) {
              seen[callee] = true;
              queue[end++] = callee;
            }
          } else if (nyr_call_effect_summary(call) & NYIR_EFFECT_ALLOCATION) {
            witness = call;
            witness_owner = owner;
            opaque = NULL;
            end = 0;
            break;
          } else if (!witness) {
            if (!symbol || !*symbol || strncmp(symbol, "rt_call_any", 11) == 0)
              opaque = "dynamic callback";
            else if ((call->flags & NYIR_INST_F_EXTERN) &&
                     strncmp(symbol, "rt_", 3) != 0 &&
                     (nyr_call_effect_summary(call) & NYIR_EFFECT_FFI))
              opaque = "foreign call";
            if (opaque) {
              witness = call;
              witness_owner = owner;
            }
          }
        }
      }
      if (!witness)
        continue;
      token_t tok = nyr_worker_warning_token(
          witness->debug.file && *witness->debug.file ? witness->debug
                                                       : spawn->debug);
      if (opaque)
        ny_diag_warning_code(
            tok, 2103,
            "worker '%s' reaches a %s in '%s' via %s. Allocation behavior "
            "is unknown. Check ownership before spawning",
            names[entry], opaque, names[witness_owner],
            witness->symbol ? witness->symbol : "indirect call");
      else
        ny_diag_warning_code(
            tok, 2103,
            "worker '%s' may allocate in '%s' via %s. Check ownership "
            "because worker allocations bypass frame collection",
            names[entry], names[witness_owner], witness->symbol);
    }
  }
done:
  free(queue);
  free(seen);
  free(checked);
}

/*
 * Schedule for the post-inline sweep over functions [0, n).
 *
 * Sequentially, function c is optimized while functions j < c already hold
 * their post-sweep bodies and functions j > c still hold their pre-sweep
 * bodies; the inliner (directly, or transitively through inlined bodies) may
 * read any body reachable from c. Each worker therefore reads the live body
 * for j <= c and a pre-sweep snapshot for j > c, and c waits for every
 * reachable j < c. Reachability uses every symbol reference (calls and
 * function addresses, which devirtualization can turn into calls) over the
 * pre-sweep bodies; a post-sweep body references only symbols reachable
 * from its pre-sweep body, so the closure is conservative. Functions are
 * grouped into levels: level(c) = 1 + max level(j) over its dependencies.
 *
 * Returns the number of levels (0 on allocation failure); `level_of` gets
 * each function's level.
 */
static size_t nyr_post_inline_levels(const nyr_func_t *funcs, size_t func_count,
                                     size_t n, const nyr_build_name_map_t *map,
                                     const bool *inline_changed, int opt_level,
                                     size_t *level_of, bool *needs_opt,
                                     bool *need_snapshot) {
  if (n > func_count || n > UINT32_MAX ||
      func_count >= SIZE_MAX / sizeof(size_t))
    return 0;
  size_t *edge_off = calloc(func_count + 1, sizeof(*edge_off));
  size_t *stack = malloc(func_count * sizeof(*stack));
  uint32_t *mark = calloc(func_count, sizeof(*mark));
  if (!edge_off || !stack || !mark) {
    free(edge_off);
    free(stack);
    free(mark);
    return 0;
  }
  size_t edge_count = 0;
  for (size_t i = 0; i < func_count; ++i) {
    const nyr_inst_t *data = funcs[i].data;
    size_t len = funcs[i].len;
    for (size_t k = 0; k < len; ++k) {
      const char *sym = data[k].symbol;
      if (!sym)
        continue;
      size_t t = nyr_build_name_map_find(map, sym);
      if (t != SIZE_MAX && t != i) {
        if (edge_count == SIZE_MAX / sizeof(size_t)) {
          free(edge_off);
          free(stack);
          free(mark);
          return 0;
        }
        edge_count++;
      }
    }
    edge_off[i + 1] = edge_count;
  }
  size_t *edges = malloc((edge_count ? edge_count : 1) * sizeof(*edges));
  if (!edges) {
    free(edge_off);
    free(stack);
    free(mark);
    return 0;
  }
  for (size_t i = 0, e = 0; i < func_count; ++i) {
    const nyr_inst_t *data = funcs[i].data;
    size_t len = funcs[i].len;
    for (size_t k = 0; k < len; ++k) {
      const char *sym = data[k].symbol;
      if (!sym)
        continue;
      size_t t = nyr_build_name_map_find(map, sym);
      if (t != SIZE_MAX && t != i)
        edges[e++] = t;
    }
  }
  size_t levels = 0;
  bool force_all = (opt_level >= 3 || !inline_changed ||
                    ny_env_enabled("NYTRIX_FORCE_O2_POST_INLINE_ALL"));
  for (size_t c = 0; c < n; ++c) {
    /*
     * At -O3 (and during general-inline-only), every function gets the
     * post-inline optimizer run, matching the sequential sweep: the second O3
     * run is what fully unrolls and if-converts leaf helpers (radix-tree 2.3x,
     * records 2x slower without it). At -O2 and below, unchanged bodies only
     * re-run when a transitive callee below them was updated.
     */
    bool want = force_all ? true : inline_changed[c];
    uint32_t stamp = (uint32_t)c + 1;
    size_t level = 0, sp = 0;
    mark[c] = stamp;
    stack[sp++] = c;
    while (sp) {
      size_t u = stack[--sp];
      for (size_t e = edge_off[u]; e < edge_off[u + 1]; ++e) {
        size_t v = edges[e];
        if (mark[v] == stamp)
          continue;
        mark[v] = stamp;
        stack[sp++] = v;
        if (need_snapshot && v > c && v < n)
          need_snapshot[v] = true;
        if (v < c) {
          if (needs_opt && !needs_opt[v])
            continue;
          want = true;
          if (level_of[v] + 1 > level)
            level = level_of[v] + 1;
        }
      }
    }
    if (needs_opt)
      needs_opt[c] = want;
    if (!want) {
      level_of[c] = 0;
      continue;
    }
    level_of[c] = level;
    if (level + 1 > levels)
      levels = level + 1;
  }
  free(edges);
  free(edge_off);
  free(stack);
  free(mark);
  return levels ? levels : 1;
}

typedef struct {
  const nyr_func_t *funcs;
  nyr_func_t *clones;
  const nyr_func_t **snapshot;
  const size_t *clone_reg_indices;
  const size_t *reg_fi;
} nyr_parallel_clone_ctx_t;

static bool nyr_parallel_clone_task(size_t k, void *opaque) {
  nyr_parallel_clone_ctx_t *ctx = opaque;
  size_t r = ctx->clone_reg_indices[k];
  if (!nyr_ir_func_clone(&ctx->funcs[ctx->reg_fi[r]], &ctx->clones[r]))
    return false;
  ctx->snapshot[r] = &ctx->clones[r];
  return true;
}

/*
 * Post-inline optimization of functions [0, n) on the thread pool, in the
 * dependency levels computed by nyr_post_inline_levels. Returns 1 when done,
 * 0 when nothing was changed (the caller runs the sequential sweep), and -1
 * on an optimization failure (`err` names the first failing function).
 */
static int nyr_parallel_inline_sweep(nyr_func_t *funcs, size_t func_count,
                                     const char **names, size_t n,
                                     const nyr_inline_callee_t *callees,
                                     size_t callee_count,
                                     bool *inline_changed, int opt_level,
                                     const ny_options *opt,
                                     bool general_inline_only, char *err,
                                     size_t err_len) {
  if (!funcs || n < 2 || n > func_count || !callees || !callee_count)
    return 0;
  int result = 0;
  const char **reg_names = calloc(callee_count, sizeof(*reg_names));
  size_t *reg_fi = calloc(callee_count, sizeof(*reg_fi));
  nyr_func_t *clones = calloc(callee_count, sizeof(*clones));
  const nyr_func_t **snapshot = calloc(callee_count, sizeof(*snapshot));
  size_t *view_first = calloc(n, sizeof(*view_first));
  size_t *level_of = calloc(n, sizeof(*level_of));
  bool *needs_opt = calloc(n, sizeof(*needs_opt));
  bool *need_snapshot = calloc(n, sizeof(*need_snapshot));
  size_t *order = calloc(n, sizeof(*order));
  size_t *clone_reg_indices = calloc(callee_count, sizeof(*clone_reg_indices));
  size_t *level_start = NULL;
  char(*errors)[256] = calloc(n, sizeof(*errors));
  nyr_build_name_map_t map = {0};
  if (!reg_names || !reg_fi || !clones || !snapshot || !view_first ||
      !level_of || !needs_opt || !need_snapshot || !order ||
      !clone_reg_indices || !errors)
    goto done;
  for (size_t r = 0; r < callee_count; ++r) {
    reg_names[r] = callees[r].name;
    reg_fi[r] = callees[r].func >= funcs && callees[r].func < funcs + func_count
                    ? (size_t)(callees[r].func - funcs)
                    : SIZE_MAX;
    /* The view relies on registry order following function order. */
    if (reg_fi[r] == SIZE_MAX || (r && reg_fi[r] <= reg_fi[r - 1]))
      goto done;
  }
  if (!nyr_build_name_map_init(&map, reg_names, callee_count))
    goto done;
  for (size_t slot = 0; slot <= map.mask; ++slot)
    if (map.slots[slot].name)
      map.slots[slot].index = reg_fi[map.slots[slot].index];
  size_t levels = nyr_post_inline_levels(
      funcs, func_count, n, &map, general_inline_only ? NULL : inline_changed,
      opt_level, level_of, needs_opt, need_snapshot);
  if (!levels)
    goto done;
  size_t clone_count = 0;
  size_t clone_work = 0;
  for (size_t r = 0; r < callee_count && reg_fi[r] < n; ++r) {
    if (!need_snapshot[reg_fi[r]] || !needs_opt[reg_fi[r]])
      continue;
    clone_reg_indices[clone_count++] = r;
    clone_work += funcs[reg_fi[r]].len;
  }
  if (clone_count) {
    nyr_parallel_clone_ctx_t clone_ctx = {.funcs = funcs,
                                          .clones = clones,
                                          .snapshot = snapshot,
                                          .clone_reg_indices =
                                              clone_reg_indices,
                                          .reg_fi = reg_fi};
    if (!ny_parallel_for(clone_count, clone_work, nyr_parallel_clone_task,
                         &clone_ctx))
      goto done;
  }
  for (size_t i = 0, r = 0; i < n; ++i) {
    while (r < callee_count && reg_fi[r] <= i)
      ++r;
    view_first[i] = r;
  }
  level_start = calloc(levels + 1, sizeof(*level_start));
  if (!level_start)
    goto done;
  size_t active_count = 0;
  for (size_t i = 0; i < n; ++i) {
    if (!needs_opt[i])
      continue;
    level_start[level_of[i] + 1]++;
    active_count++;
  }
  for (size_t l = 0; l < levels; ++l)
    level_start[l + 1] += level_start[l];
  {
    size_t *cursor = malloc(levels * sizeof(*cursor));
    if (!cursor)
      goto done;
    memcpy(cursor, level_start, levels * sizeof(*cursor));
    for (size_t i = 0; i < n; ++i)
      if (needs_opt[i])
        order[cursor[level_of[i]]++] = i;
    free(cursor);
  }
  if (!general_inline_only && ny_trace_enabled("NYTRIX_TRACE_NYIR_EMIT_TIMING"))
    fprintf(stderr,
            "[nyir-build-timing] post-inline functions=%zu/%zu clones=%zu "
            "levels=%zu\n",
            active_count, n, clone_count, levels);
  result = 1;
  for (size_t l = 0; l < levels && result > 0; ++l) {
    size_t begin = level_start[l], end = level_start[l + 1];
    if (begin == end)
      continue;
    {
      size_t *sorted =
          nyr_schedule_largest_first(funcs, order + begin, end - begin);
      if (sorted) {
        memcpy(order + begin, sorted, (end - begin) * sizeof(*order));
        free(sorted);
      }
    }
    nyr_parallel_post_inline_ctx_t ctx = {.funcs = funcs,
                                          .names = names,
                                          .order = order + begin,
                                          .snapshot = snapshot,
                                          .view_first = view_first,
                                          .opt_level = opt_level,
                                          .opt = opt,
                                          .errors = errors,
                                          .general_inline_only =
                                              general_inline_only,
                                          .inline_changed_out =
                                              inline_changed};
    size_t work = 0;
    for (size_t k = begin; k < end; ++k)
      work += funcs[order[k]].len;
    if (!ny_parallel_for(end - begin, work, nyr_parallel_post_inline_task,
                         &ctx)) {
      size_t failed = 0;
      while (failed < n && !errors[failed][0])
        ++failed;
      nyr_set_error(err, err_len, "%s",
                    failed < n ? errors[failed]
                               : "native NYIR optimization failed");
      result = -1;
    }
  }
done:
  free(map.slots);
  if (clones)
    for (size_t r = 0; r < callee_count; ++r)
      if (snapshot && snapshot[r])
        nyr_ir_func_free(&clones[r]);
  free(clones);
  free(snapshot);
  free(reg_names);
  free(reg_fi);
  free(view_first);
  free(level_of);
  free(needs_opt);
  free(need_snapshot);
  free(order);
  free(clone_reg_indices);
  free(level_start);
  free(errors);
  return result;
}

/*
 * Fork-parallel function lowering (Linux). nyr_build_function is serial by
 * design: it shares the compilation's lazy caches, the global intern and
 * string/array tables, and writes semantic facts into the AST. Forked
 * workers get a private copy-on-write snapshot of all of that, pull function
 * indexes from a shared counter, and send each lowered function back through
 * a memfd. The parent merges in function order: string and array table
 * entries a worker created are re-interned in that order, so numbering does
 * not depend on which worker lowered what. Any worker failure, crash or
 * debug/dump mode falls back to the serial loop, which then reports
 * diagnostics exactly as before.
 */
typedef struct {
  size_t *slots; /* 1-based index into func_names, 0 = empty */
  size_t mask;
} ny_emitted_sym_set_t;

static void ny_emitted_sym_set_init(ny_emitted_sym_set_t *set,
                                    size_t max_entries) {
  set->slots = NULL;
  set->mask = 0;
  size_t cap = 64;
  while (cap < max_entries * 2 && cap <= SIZE_MAX / 2)
    cap *= 2;
  if (cap <= SIZE_MAX / sizeof(*set->slots)) {
    set->slots = calloc(cap, sizeof(*set->slots));
    if (set->slots)
      set->mask = cap - 1;
  }
}

static bool ny_emitted_sym_set_check_or_insert(ny_emitted_sym_set_t *set,
                                               const char *const *func_names,
                                               size_t count) {
  const char *name = func_names[count];
  if (!name)
    return false;
  if (!set->slots) {
    for (size_t j = 0; j < count; ++j)
      if (func_names[j] && strcmp(func_names[j], name) == 0)
        return true;
    return false;
  }
  uint64_t h = ny_native_call_effect_hash(name);
  size_t pos = (size_t)h & set->mask;
  while (set->slots[pos]) {
    size_t idx = set->slots[pos] - 1;
    if (func_names[idx] && strcmp(func_names[idx], name) == 0)
      return true;
    pos = (pos + 1) & set->mask;
  }
  set->slots[pos] = count + 1;
  return false;
}

#if defined(__linux__)
#include <stdatomic.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct {
  unsigned char *data;
  size_t len, cap;
  bool oom;
} nyr_fl_buf_t;

static void nyr_fl_put(nyr_fl_buf_t *b, const void *p, size_t n) {
  if (b->oom)
    return;
  if (b->len + n > b->cap) {
    size_t cap = b->cap ? b->cap : (1u << 20);
    while (cap < b->len + n)
      cap *= 2;
    unsigned char *d = realloc(b->data, cap);
    if (!d) {
      b->oom = true;
      return;
    }
    b->data = d;
    b->cap = cap;
  }
  memcpy(b->data + b->len, p, n);
  b->len += n;
}
static void nyr_fl_u64(nyr_fl_buf_t *b, uint64_t v) { nyr_fl_put(b, &v, 8); }
static void nyr_fl_str(nyr_fl_buf_t *b, const char *s) {
  uint64_t n = s ? strlen(s) : UINT64_MAX;
  nyr_fl_u64(b, n);
  if (s)
    nyr_fl_put(b, s, (size_t)n);
}

typedef struct {
  const unsigned char *p, *end;
  bool bad;
} nyr_fl_rd_t;

static const void *nyr_fl_get(nyr_fl_rd_t *r, size_t n) {
  if (r->bad || (size_t)(r->end - r->p) < n) {
    r->bad = true;
    return NULL;
  }
  const void *q = r->p;
  r->p += n;
  return q;
}
static uint64_t nyr_fl_ru64(nyr_fl_rd_t *r) {
  const void *q = nyr_fl_get(r, 8);
  uint64_t v = 0;
  if (q)
    memcpy(&v, q, 8);
  return v;
}
/* Frames contain byte strings between records, so typed fields need not be
 * naturally aligned. Never dereference a typed pointer into the mapping. */
static bool nyr_fl_copy(nyr_fl_rd_t *r, void *out, size_t size) {
  const void *bytes = nyr_fl_get(r, size);
  if (!bytes)
    return false;
  memcpy(out, bytes, size);
  return true;
}
/* Returns a pointer into the buffer (not terminated) or NULL. */
static const char *nyr_fl_rstr(nyr_fl_rd_t *r, size_t *len, bool *present) {
  uint64_t n = nyr_fl_ru64(r);
  *present = n != UINT64_MAX;
  *len = *present ? (size_t)n : 0;
  return *present ? nyr_fl_get(r, (size_t)n) : NULL;
}

/* Symbol kinds in the transport. */
enum { NYR_FL_SYM_PLAIN = 0, NYR_FL_SYM_STR = 1, NYR_FL_SYM_ARR = 2 };

static void nyr_fl_put_symbol(nyr_fl_buf_t *b, const char *sym, size_t str0,
                              size_t arr0) {
  unsigned long long n = 0;
  int used = 0;
  if (sscanf(sym, "ny_str_%llu%n", &n, &used) == 1 && sym[used] == '\0' &&
      n >= str0) {
    const char *bytes = NULL;
    size_t len = 0;
    if (nyr_strtab_entry((size_t)n, &bytes, &len)) {
      unsigned char k = NYR_FL_SYM_STR;
      nyr_fl_put(b, &k, 1);
      nyr_fl_u64(b, len);
      nyr_fl_put(b, bytes, len);
      return;
    }
  }
  if (sscanf(sym, ".Lnyarr.%llu%n", &n, &used) == 1 && sym[used] == '\0' &&
      n >= arr0 && n < nyr_arraytab_len) {
    const ny_arraytab_ent_t *e = &nyr_arraytab[n];
    unsigned char k = NYR_FL_SYM_ARR;
    nyr_fl_put(b, &k, 1);
    nyr_fl_u64(b, e->count);
    nyr_fl_u64(b, e->stride);
    for (size_t i = 0; i < e->count; ++i) {
      nyr_fl_u64(b, (uint64_t)e->values[i].value);
      nyr_fl_u64(b, (uint64_t)e->values[i].tag);
      nyr_fl_u64(b, e->values[i].str_len);
      const char *s = e->strings ? e->strings[i] : NULL;
      unsigned char has = s != NULL;
      nyr_fl_put(b, &has, 1);
      if (s)
        nyr_fl_put(b, s, e->values[i].str_len);
    }
    return;
  }
  unsigned char k = NYR_FL_SYM_PLAIN;
  nyr_fl_put(b, &k, 1);
  nyr_fl_str(b, sym);
}

static void nyr_fl_put_func(nyr_fl_buf_t *b, const nyr_func_t *f, size_t str0,
                            size_t arr0) {
  nyr_fl_put(b, f, sizeof(*f));
  if (f->param_count)
    nyr_fl_put(b, f->param_types, f->param_count * sizeof(*f->param_types));
  unsigned char has_abi = f->param_abi != NULL;
  nyr_fl_put(b, &has_abi, 1);
  if (has_abi)
    nyr_fl_put(b, f->param_abi, f->param_count * sizeof(*f->param_abi));
  if (f->source_param_count)
    nyr_fl_put(b, f->source_param_widths, f->source_param_count);
  const char *prev_file = NULL;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    nyr_fl_put(b, in, sizeof(*in));
    bool has_file = in->debug.file && in->debug.file[0];
    bool reuse_file = has_file && prev_file &&
                      (in->debug.file == prev_file ||
                       strcmp(in->debug.file, prev_file) == 0);
    unsigned char mask = (in->symbol ? 1 : 0) |
                         (has_file && !reuse_file ? 2 : 0) |
                         (in->extra_args && in->extra_args_len ? 4 : 0) |
                         (in->arg_sizes && in->imm > 0 ? 8 : 0) |
                         (in->phi_incoming && in->phi_incoming_len ? 16 : 0) |
                         (reuse_file ? 32 : 0);
    nyr_fl_put(b, &mask, 1);
    if (mask & 1)
      nyr_fl_put_symbol(b, in->symbol, str0, arr0);
    if (mask & 2) {
      nyr_fl_str(b, in->debug.file);
      prev_file = in->debug.file;
    }
    if (mask & 4)
      nyr_fl_put(b, in->extra_args, in->extra_args_len * sizeof(int));
    if (mask & 8)
      nyr_fl_put(b, in->arg_sizes, (size_t)in->imm * sizeof(uint32_t));
    if (mask & 16)
      nyr_fl_put(b, in->phi_incoming,
                 in->phi_incoming_len * sizeof(*in->phi_incoming));
  }
  /* --debug-locals data; its pointers mean nothing in the parent process. */
  for (size_t i = 0; i < f->debug_var_count; ++i) {
    nyr_fl_put(b, &f->debug_vars[i], sizeof(*f->debug_vars));
    nyr_fl_str(b, f->debug_vars[i].name);
    nyr_fl_str(b, f->debug_vars[i].type_name);
  }
  if (f->debug_scope_count)
    nyr_fl_put(b, f->debug_scopes,
               f->debug_scope_count * sizeof(*f->debug_scopes));
}

static const char *nyr_fl_own(nyr_func_t *f, const char *p, size_t n) {
  char stack[512];
  char *tmp = n < sizeof(stack) ? stack : malloc(n + 1);
  if (!tmp)
    return NULL;
  memcpy(tmp, p, n);
  tmp[n] = '\0';
  const char *owned = nyr_func_own_symbol_copy(f, tmp);
  if (tmp != stack)
    free(tmp);
  return owned;
}

#ifndef _WIN32
static pthread_mutex_t nyr_fl_sym_mu = PTHREAD_MUTEX_INITIALIZER;
#endif

static const char *nyr_fl_get_symbol(nyr_fl_rd_t *r, nyr_func_t *f) {
  const unsigned char *k = nyr_fl_get(r, 1);
  if (!k)
    return NULL;
  if (*k == NYR_FL_SYM_STR) {
    size_t len = (size_t)nyr_fl_ru64(r);
    const char *bytes = nyr_fl_get(r, len);
    const char *name = NULL;
    if (bytes) {
#ifndef _WIN32
      pthread_mutex_lock(&nyr_fl_sym_mu);
#endif
      name = nyr_strtab_intern(bytes, len, NULL, 0);
#ifndef _WIN32
      pthread_mutex_unlock(&nyr_fl_sym_mu);
#endif
      if (name)
        name = nyr_func_own_symbol_copy(f, name);
    }
    return name;
  }
  if (*k == NYR_FL_SYM_ARR) {
    size_t count = (size_t)nyr_fl_ru64(r);
    size_t stride = (size_t)nyr_fl_ru64(r);
    if (r->bad || !count || count > (1u << 20))
      return r->bad = true, NULL;
    nyr_array_elem_t *v = calloc(count, sizeof(*v));
    if (!v)
      return r->bad = true, NULL;
    for (size_t i = 0; i < count && !r->bad; ++i) {
      v[i].value = (int64_t)nyr_fl_ru64(r);
      v[i].tag = (int64_t)nyr_fl_ru64(r);
      v[i].str_len = (size_t)nyr_fl_ru64(r);
      const unsigned char *has = nyr_fl_get(r, 1);
      if (has && *has)
        v[i].str = nyr_fl_get(r, v[i].str_len);
    }
    const char *name = NULL;
    if (!r->bad) {
#ifndef _WIN32
      pthread_mutex_lock(&nyr_fl_sym_mu);
#endif
      name = nyr_arraytab_intern(v, count, stride, NULL, 0);
#ifndef _WIN32
      pthread_mutex_unlock(&nyr_fl_sym_mu);
#endif
      if (name)
        name = nyr_func_own_symbol_copy(f, name);
    }
    free(v);
    return name;
  }
  size_t len = 0;
  bool present = false;
  const char *s = nyr_fl_rstr(r, &len, &present);
  return s ? nyr_fl_own(f, s, len) : NULL;
}

static bool nyr_fl_get_func(nyr_fl_rd_t *r, nyr_func_t *out) {
  nyr_func_t raw;
  if (!nyr_fl_copy(r, &raw, sizeof(raw)))
    return false;
  nyr_func_t f = raw;
  f.data = NULL;
  f.cap = 0;
  f.param_types = NULL;
  f.param_abi = NULL;
  f.source_param_widths = NULL;
  f.owned_symbols = NULL;
  f.owned_symbols_len = f.owned_symbols_cap = 0;
  f.debug_vars = NULL;
  f.debug_var_count = f.debug_var_cap = 0;
  f.debug_scopes = NULL;
  f.debug_scope_count = f.debug_scope_cap = 0;
  size_t len = raw.len;
  f.len = 0;
  bool ok = true;
  if (f.param_count) {
    const void *pt = nyr_fl_get(r, f.param_count * sizeof(*f.param_types));
    f.param_types = pt ? malloc(f.param_count * sizeof(*f.param_types)) : NULL;
    ok = f.param_types != NULL;
    if (ok)
      memcpy(f.param_types, pt, f.param_count * sizeof(*f.param_types));
  }
  const unsigned char *has_abi = ok ? nyr_fl_get(r, 1) : NULL;
  ok = ok && has_abi;
  if (ok && *has_abi) {
    const void *pa = nyr_fl_get(r, f.param_count * sizeof(*f.param_abi));
    f.param_abi = pa ? malloc(f.param_count * sizeof(*f.param_abi) + 1) : NULL;
    ok = f.param_abi != NULL;
    if (ok)
      memcpy(f.param_abi, pa, f.param_count * sizeof(*f.param_abi));
  }
  if (ok && f.source_param_count) {
    const void *w = nyr_fl_get(r, f.source_param_count);
    f.source_param_widths = w ? malloc(f.source_param_count) : NULL;
    ok = f.source_param_widths != NULL;
    if (ok)
      memcpy(f.source_param_widths, w, f.source_param_count);
  }
  if (ok && len) {
    f.data = malloc(len * sizeof(*f.data));
    ok = f.data != NULL;
    f.cap = ok ? len : 0;
  }
  const char *prev_file = NULL;
  for (size_t i = 0; ok && i < len; ++i) {
    nyr_inst_t raw_inst;
    const nyr_inst_t *rin = &raw_inst;
    const unsigned char *mask = nyr_fl_copy(r, &raw_inst, sizeof(raw_inst))
                                    ? nyr_fl_get(r, 1) : NULL;
    if (!mask) {
      ok = false;
      break;
    }
    nyr_inst_t in = *rin;
    in.symbol = NULL;
    in.debug.file = NULL;
    in.extra_args = NULL;
    in.arg_sizes = NULL;
    in.phi_incoming = NULL;
    if (!(*mask & 4))
      in.extra_args_len = 0;
    if (!(*mask & 16))
      in.phi_incoming_len = 0;
    f.data[f.len++] = in; /* owned pointers attach below; free-safe */
    nyr_inst_t *d = &f.data[f.len - 1];
    if (*mask & 1)
      ok = (d->symbol = nyr_fl_get_symbol(r, &f)) != NULL;
    if (ok && (*mask & 32)) {
      d->debug.file = prev_file;
    } else if (ok && (*mask & 2)) {
      size_t n = 0;
      bool present = false;
      const char *s = nyr_fl_rstr(r, &n, &present);
      ok = s && (d->debug.file = nyr_fl_own(&f, s, n)) != NULL;
      if (ok)
        prev_file = d->debug.file;
    }
    if (ok && (*mask & 4)) {
      const void *a = nyr_fl_get(r, rin->extra_args_len * sizeof(int));
      d->extra_args = a ? malloc(rin->extra_args_len * sizeof(int)) : NULL;
      ok = d->extra_args != NULL;
      if (ok)
        memcpy(d->extra_args, a, rin->extra_args_len * sizeof(int));
    }
    if (ok && (*mask & 8)) {
      const void *a = nyr_fl_get(r, (size_t)rin->imm * sizeof(uint32_t));
      d->arg_sizes = a ? malloc((size_t)rin->imm * sizeof(uint32_t)) : NULL;
      ok = d->arg_sizes != NULL;
      if (ok)
        memcpy(d->arg_sizes, a, (size_t)rin->imm * sizeof(uint32_t));
    }
    if (ok && (*mask & 16)) {
      size_t bytes = rin->phi_incoming_len * sizeof(*rin->phi_incoming);
      const void *a = nyr_fl_get(r, bytes);
      d->phi_incoming = a ? malloc(bytes) : NULL;
      ok = d->phi_incoming != NULL;
      if (ok)
        memcpy(d->phi_incoming, a, bytes);
    }
  }
  if (ok && raw.debug_var_count) {
    f.debug_vars = calloc(raw.debug_var_count, sizeof(*f.debug_vars));
    ok = f.debug_vars != NULL;
    f.debug_var_cap = ok ? raw.debug_var_count : 0;
  }
  for (size_t i = 0; ok && i < raw.debug_var_count; ++i) {
    nyr_debug_var_t var;
    size_t n = 0;
    bool present = false;
    ok = nyr_fl_copy(r, &var, sizeof(var));
    const char *text = ok ? nyr_fl_rstr(r, &n, &present) : NULL;
    ok = text && (var.name = nyr_fl_own(&f, text, n)) != NULL;
    text = ok ? nyr_fl_rstr(r, &n, &present) : NULL;
    var.type_name = text ? nyr_fl_own(&f, text, n) : NULL;
    ok = ok && (!present || var.type_name);
    if (ok)
      f.debug_vars[f.debug_var_count++] = var;
  }
  if (ok && raw.debug_scope_count) {
    size_t bytes = raw.debug_scope_count * sizeof(*f.debug_scopes);
    const void *scopes = nyr_fl_get(r, bytes);
    f.debug_scopes = scopes ? malloc(bytes) : NULL;
    ok = f.debug_scopes != NULL;
    if (ok) {
      memcpy(f.debug_scopes, scopes, bytes);
      f.debug_scope_count = f.debug_scope_cap = raw.debug_scope_count;
    }
  }
  if (!ok || r->bad) {
    nyr_ir_func_free(&f);
    return false;
  }
  *out = f;
  return true;
}

typedef struct {
  uint32_t index;
  const unsigned char *rec;     /* start of the record body after the index */
  const unsigned char *rec_end; /* end of the worker mapping containing rec */
} nyr_fl_rec_t;

typedef struct {
  const char *name;
  const unsigned char *rec;
  const unsigned char *rec_end;
  uint32_t name_len;
  uint32_t rec_len;
} nyr_std_ir_ent_t;

typedef struct {
  unsigned char *map;
  size_t map_len;
  nyr_std_ir_ent_t *ents;
  size_t ent_count;
  uint32_t *slots;
  size_t mask;
  uint64_t key;
  char path[640];
} nyr_std_ir_cache_t;

static bool nyr_std_ir_open(nyr_std_ir_cache_t *c, uint64_t key,
                            const char *dir) {
  memset(c, 0, sizeof(*c));
  c->key = key;
  snprintf(c->path, sizeof(c->path), "%s/nyr-std-ir-%016llx.nyirc", dir,
           (unsigned long long)key);
  int fd = open(c->path, O_RDONLY);
  if (fd < 0)
    return false;
  struct stat st;
  if (fstat(fd, &st) != 0 || st.st_size < 24) {
    close(fd);
    return false;
  }
  size_t len = (size_t)st.st_size;
  unsigned char *m = mmap(NULL, len, PROT_READ, MAP_PRIVATE, fd, 0);
  close(fd);
  if (m == MAP_FAILED)
    return false;
  uint64_t fkey = 0;
  uint32_t count = 0;
  memcpy(&fkey, m + 8, 8);
  memcpy(&count, m + 16, 4);
  if (memcmp(m, "NYSTDIR2", 8) != 0 || fkey != key || count > 500000u) {
    munmap(m, len);
    return false;
  }
  size_t cap = 1024;
  while (cap < (size_t)count * 2u)
    cap <<= 1;
  nyr_std_ir_ent_t *ents = calloc(count ? count : 1, sizeof(*ents));
  uint32_t *slots = calloc(cap, sizeof(*slots));
  if (!ents || !slots) {
    free(ents);
    free(slots);
    munmap(m, len);
    return false;
  }
  size_t off = 24;
  bool ok = true;
  for (uint32_t i = 0; i < count; ++i) {
    if (off + 8 > len) {
      ok = false;
      break;
    }
    uint32_t nlen = 0, rlen = 0;
    memcpy(&nlen, m + off, 4);
    memcpy(&rlen, m + off + 4, 4);
    off += 8;
    if (off + nlen + 1 + rlen > len || nlen == 0 || m[off + nlen] != '\0') {
      ok = false;
      break;
    }
    ents[i].name = (const char *)(m + off);
    ents[i].name_len = nlen;
    off += nlen + 1;
    ents[i].rec = m + off;
    ents[i].rec_len = rlen;
    ents[i].rec_end = m + off + rlen;
    off += rlen;
    size_t sl = (size_t)ny_fn_name_hash(ents[i].name) & (cap - 1u);
    while (slots[sl])
      sl = (sl + 1u) & (cap - 1u);
    slots[sl] = i + 1u;
  }
  if (!ok) {
    free(ents);
    free(slots);
    munmap(m, len);
    return false;
  }
  c->map = m;
  c->map_len = len;
  c->ents = ents;
  c->ent_count = count;
  c->slots = slots;
  c->mask = cap - 1u;
  return true;
}

static const nyr_std_ir_ent_t *nyr_std_ir_find(const nyr_std_ir_cache_t *c,
                                               const char *name) {
  if (!c->slots || !name)
    return NULL;
  size_t sl = (size_t)ny_fn_name_hash(name) & c->mask;
  while (c->slots[sl]) {
    const nyr_std_ir_ent_t *e = &c->ents[c->slots[sl] - 1u];
    if (strcmp(e->name, name) == 0)
      return e;
    sl = (sl + 1u) & c->mask;
  }
  return NULL;
}

static void nyr_std_ir_close(nyr_std_ir_cache_t *c) {
  free(c->ents);
  free(c->slots);
  if (c->map)
    munmap(c->map, c->map_len);
  memset(c, 0, sizeof(*c));
}

static void nyr_std_ir_save(const nyr_std_ir_cache_t *old_c,
                            const nyr_func_t *funcs, const char **names,
                            const unsigned char *is_std_save,
                            const unsigned char *from_cache, size_t count) {
  if (!old_c || !old_c->path[0])
    return;
  size_t new_cnt = 0;
  for (size_t i = 0; i < count; ++i) {
    if (is_std_save[i] && !from_cache[i] && names[i] && names[i][0] &&
        !nyr_std_ir_find(old_c, names[i]))
      new_cnt++;
  }
  if (!new_cnt)
    return;
  char tmp[680];
  snprintf(tmp, sizeof(tmp), "%s.tmp.%ld", old_c->path, (long)getpid());
  FILE *fp = fopen(tmp, "wb");
  if (!fp)
    return;
  uint32_t total = (uint32_t)(old_c->ent_count + new_cnt);
  uint32_t zero = 0;
  fwrite("NYSTDIR2", 1, 8, fp);
  fwrite(&old_c->key, 8, 1, fp);
  fwrite(&total, 4, 1, fp);
  fwrite(&zero, 4, 1, fp);
  for (size_t i = 0; i < old_c->ent_count; ++i) {
    const nyr_std_ir_ent_t *e = &old_c->ents[i];
    fwrite(&e->name_len, 4, 1, fp);
    fwrite(&e->rec_len, 4, 1, fp);
    fwrite(e->name, 1, e->name_len + 1, fp);
    fwrite(e->rec, 1, e->rec_len, fp);
  }
  nyr_fl_buf_t b = {0};
  bool ok = true;
  for (size_t i = 0; ok && i < count; ++i) {
    if (!is_std_save[i] || from_cache[i] || !names[i] || !names[i][0] ||
        nyr_std_ir_find(old_c, names[i]))
      continue;
    b.len = 0;
    nyr_fl_put_func(&b, &funcs[i], 0, 0);
    if (b.oom) {
      ok = false;
      break;
    }
    uint32_t nlen = (uint32_t)strlen(names[i]);
    uint32_t rlen = (uint32_t)b.len;
    fwrite(&nlen, 4, 1, fp);
    fwrite(&rlen, 4, 1, fp);
    fwrite(names[i], 1, nlen + 1, fp);
    if (rlen)
      fwrite(b.data, 1, rlen, fp);
  }
  free(b.data);
  if (fclose(fp) == 0 && ok)
    (void)rename(tmp, old_c->path);
  else
    (void)unlink(tmp);
}

typedef struct {
  const nyr_fl_rec_t *recs;
  const bool *have;
  const stmt_t *const *all_fns;
  nyr_func_t *funcs;
  nyr_deferred_finalize_t *defs;
  const char **names;
  size_t *nlens;
  unsigned char *done;
} nyr_fl_decode_ctx_t;

static bool nyr_fl_decode_task(size_t i, void *opaque) {
  nyr_fl_decode_ctx_t *ctx = opaque;
  if (!ctx->all_fns[i] || !ctx->have[i])
    return true;
  nyr_fl_rd_t r = {ctx->recs[i].rec, ctx->recs[i].rec_end, false};
  nyr_deferred_finalize_t d;
  bool have_deferred = nyr_fl_copy(&r, &d, sizeof(d));
  size_t nlen = 0;
  bool present = false;
  const char *name = nyr_fl_rstr(&r, &nlen, &present);
  if (!have_deferred || !name)
    return false;
  if (!nyr_fl_get_func(&r, &ctx->funcs[i]))
    return false;
  ctx->defs[i] = d;
  ctx->names[i] = name;
  ctx->nlens[i] = nlen;
  ctx->done[i] = 1;
  return true;
}

static bool nyr_fork_lower_wanted(const ny_options *opt, size_t fn_count) {
  const char *on = getenv("NYTRIX_FORK_LOWER");
  if (on && strcmp(on, "0") == 0)
    return false;
  const char *min_s = getenv("NYTRIX_FORK_LOWER_MIN");
  size_t min_fns = min_s ? (size_t)strtoull(min_s, NULL, 10) : 128;
  if (fn_count < min_fns || fn_count < 2)
    return false;
  if (opt && (opt->native_dump_ir_path || opt->nyr_dump_bin_path))
    return false;
  if (getenv("NY_DUMP_FN") || getenv("NY_LIST_FNS") ||
      getenv("NYTRIX_DEBUG_POOLNAME") || ny_dbg_is_enabled(NY_DBG_ABI) ||
      ny_dbg_is_enabled(NY_DBG_HEURISTIC) || ny_dbg_json_enabled())
    return false;
  return true;
}

/*
 * Returns true when every reachable function was lowered and merged into
 * funcs_out/func_names/deferred (count updated). False leaves all outputs
 * untouched; the caller then runs the serial loop.
 */
typedef struct {
  size_t idx;
  uint32_t weight;
} nyr_fork_order_t;

static uint32_t nyr_stmt_rough_weight(const stmt_t *s, int depth) {
  if (!s || depth > 16)
    return 0;
  uint32_t w = 1;
  switch (s->kind) {
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len && w < 1000000u; ++i)
      w += nyr_stmt_rough_weight(s->as.block.body.data[i], depth + 1);
    break;
  case NY_S_IF:
    w += nyr_stmt_rough_weight(s->as.iff.init, depth + 1);
    w += nyr_stmt_rough_weight(s->as.iff.conseq, depth + 1);
    w += nyr_stmt_rough_weight(s->as.iff.alt, depth + 1);
    break;
  case NY_S_WHILE: {
    uint32_t bw = nyr_stmt_rough_weight(s->as.whl.body, depth + 1);
    w += nyr_stmt_rough_weight(s->as.whl.init, depth + 1);
    w += (bw > 500000u ? 1000000u : bw * 2u);
    w += nyr_stmt_rough_weight(s->as.whl.update, depth + 1);
    break;
  }
  case NY_S_FOR: {
    uint32_t bw = nyr_stmt_rough_weight(s->as.fr.body, depth + 1);
    w += nyr_stmt_rough_weight(s->as.fr.init, depth + 1);
    w += (bw > 500000u ? 1000000u : bw * 2u);
    w += nyr_stmt_rough_weight(s->as.fr.update, depth + 1);
    break;
  }
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len && w < 1000000u; ++i)
      w += nyr_stmt_rough_weight(s->as.match.arms.data[i].conseq, depth + 1);
    w += nyr_stmt_rough_weight(s->as.match.default_conseq, depth + 1);
    break;
  case NY_S_TRY:
    w += nyr_stmt_rough_weight(s->as.tr.body, depth + 1);
    w += nyr_stmt_rough_weight(s->as.tr.handler, depth + 1);
    break;
  case NY_S_DEFER:
    w += nyr_stmt_rough_weight(s->as.de.body, depth + 1);
    break;
  default:
    break;
  }
  return w > 1000000u ? 1000000u : w;
}

static int nyr_fork_order_cmp(const void *a, const void *b) {
  const nyr_fork_order_t *x = (const nyr_fork_order_t *)a;
  const nyr_fork_order_t *y = (const nyr_fork_order_t *)b;
  if (x->weight != y->weight)
    return x->weight > y->weight ? -1 : 1;
  return x->idx < y->idx ? -1 : (x->idx > y->idx ? 1 : 0);
}

static bool nyr_fork_lower_functions(
    const program_t *prog, const stmt_t **all_fns, size_t all_fn_count,
    const ny_extern_table_t *externs, nyr_func_t *funcs_out,
    const char **func_names, size_t *count_io,
    nyr_deferred_finalize_t *deferred, int opt_level, const ny_options *opt,
    nyr_builder_impl_t *cache, const nyr_std_ir_cache_t *std_ir,
    unsigned char *from_std_cache_out, unsigned char *is_std_save_out,
    size_t *std_hits_out, size_t *std_misses_out) {
  if (!nyr_fork_lower_wanted(opt, all_fn_count) || *count_io != 0)
    return false;
  size_t workers = (size_t)ny_parallel_physical_cores();
  if (!workers)
    workers = 1;
  /* Cap default fork fan-out so kernel page-table duplication and COW faults
   * across many workers do not outweigh lowering work. With the start-gate pipe
   * eliminating mmap_lock contention during fork(), 24 workers wins on large
   * builds (48-core hosts) with ~49ms total spawn. */
  size_t default_cap = all_fn_count < 384    ? 4
                       : all_fn_count < 1200 ? 8
                       : all_fn_count < 3500 ? 16
                                             : 48;
  if (workers > default_cap)
    workers = default_cap;
  /* Respect the compiler's thread budget (NYTRIX_PARALLEL_THREADS,
   * OMP_NUM_THREADS, NYTRIX_PARALLEL_MODE=off) so concurrent compiles, as in
   * the test runner, do not each spawn a worker per core. */
  if (!ny_parallel_enabled(2, SIZE_MAX / 2))
    return false;
  if ((size_t)ny_parallel_threads() < workers)
    workers = (size_t)ny_parallel_threads();
  const char *w_s = getenv("NYTRIX_FORK_LOWER_WORKERS");
  if (w_s && atoi(w_s) > 0)
    workers = (size_t)atoi(w_s);
  if (workers > 64)
    workers = 64;
  if (workers > all_fn_count / 8)
    workers = all_fn_count / 8 ? all_fn_count / 8 : 1;
  if (workers < 1)
    return false;
  size_t str0 = nyr_strtab_count(), arr0 = nyr_arraytab_len;
  bool fork_prof = getenv("NYTRIX_PROFILE_NATIVE_STAGES") != NULL;
  ny_tick_t fork_setup_t0 = fork_prof ? ny_ticks_now() : 0;
  /* Pre-warm all lazy lowering indexes before fork() so workers inherit them
   * read-only via COW instead of each rebuilding them independently. */
  ny_native_tlv_ensure_build(cache, prog);
  nyr_mod_var_index_ensure(prog);
  ny_native_fn_index_t *pre_idx = ny_native_fn_index_for(cache);
  if (pre_idx) {
    nyr_init_maps_ensure(pre_idx, prog);
    (void)ny_native_refine_index_ensure(pre_idx, prog);
    (void)nyr_mut_top_var_ensure(pre_idx, prog);
    (void)ny_native_impl_index_ensure(pre_idx, prog);
    (void)nyr_attached_idx_ensure(pre_idx, prog);
  }
  /*
   * A lambda's capture types are recorded while its enclosing function is
   * lowered, so lambdas with captures must be lowered by the worker that
   * lowered their owner. Snapshot each lambda's capture types here; a worker
   * recognises "its" lambdas by a change from the snapshot and claims them.
   */
  ny_native_lambda_cache_t *lambdas = ny_native_lambda_cache_for(cache);
  bool *is_lambda = calloc(all_fn_count, sizeof(*is_lambda));
  nyr_local_t (*snap)[16] = calloc(all_fn_count, sizeof(*snap));
  size_t *order = NULL;
  if (!is_lambda || !snap) {
    free(is_lambda);
    free(snap);
    return false;
  }
  for (size_t i = 0; i < all_fn_count; ++i) {
    const stmt_t *s = all_fns[i];
    if (!s || s->kind != NY_S_FUNC || !s->as.fn.name)
      continue;
    const ny_native_lambda_entry_t *e =
        ny_native_lambda_find_name(lambdas, s->as.fn.name);
    if (!e)
      continue;
    is_lambda[i] = true;
    memcpy(snap[i], e->capture_types, sizeof(snap[i]));
  }
  /* Pre-populate stdlib functions directly from the post-opt NYIR disk cache.
   * Only uncached functions are handed to fork workers. */
  bool *pre_cached = calloc(all_fn_count, sizeof(*pre_cached));
  const char **pre_names = calloc(all_fn_count, sizeof(*pre_names));
  const nyr_std_ir_ent_t **pre_ents = calloc(all_fn_count, sizeof(*pre_ents));
  size_t pre_cache_hits = 0, pre_need_lower = 0, pre_std_misses = 0;
  ny_native_fn_index_t *fn_idx_pre = ny_native_fn_index_for(cache);
  if (pre_cached && pre_names && pre_ents) {
    for (size_t i = 0; i < all_fn_count; ++i) {
      const stmt_t *s = all_fns[i];
      if (!s)
        continue;
      if (!is_lambda[i] && ny_is_stdlib_tok(s->tok) && std_ir && std_ir->slots) {
        const char *en = ny_native_emitted_fn_name(fn_idx_pre, prog, opt, s);
        const nyr_std_ir_ent_t *hit = en ? nyr_std_ir_find(std_ir, en) : NULL;
        if (hit) {
          pre_cached[i] = true;
          pre_names[i] = hit->name;
          pre_ents[i] = hit;
          pre_cache_hits++;
          continue;
        }
        pre_std_misses++;
      } else if (!is_lambda[i] && ny_is_stdlib_tok(s->tok)) {
        pre_std_misses++;
      }
      if (!is_lambda[i])
        pre_need_lower++;
    }
  }
  if (std_hits_out)
    *std_hits_out = pre_cache_hits;
  if (std_misses_out)
    *std_misses_out = pre_std_misses;
  bool skip_fork = (pre_need_lower <= 32 && pre_cache_hits > 0);
  if (skip_fork)
    workers = 1;
  if (!ny_env_enabled("NYTRIX_NO_FORK_LOWER_SORT") && all_fn_count > 16) {
    nyr_fork_order_t *ord = malloc(all_fn_count * sizeof(*ord));
    order = malloc(all_fn_count * sizeof(*order));
    if (ord && order) {
      for (size_t i = 0; i < all_fn_count; ++i) {
        const stmt_t *s = all_fns[i];
        ord[i].idx = i;
        ord[i].weight = (s && s->kind == NY_S_FUNC)
                            ? nyr_stmt_rough_weight(s->as.fn.body, 0)
                            : 0u;
      }
      qsort(ord, all_fn_count, sizeof(*ord), nyr_fork_order_cmp);
      for (size_t i = 0; i < all_fn_count; ++i)
        order[i] = ord[i].idx;
    } else {
      free(order);
      order = NULL;
    }
    free(ord);
  }
  size_t single_limit = order ? workers * 8u : 0u;
  size_t shared_bytes = 64 + all_fn_count;
  _Atomic size_t *next = mmap(NULL, shared_bytes, PROT_READ | PROT_WRITE,
                              MAP_SHARED | MAP_ANONYMOUS, -1, 0);
  if (next == MAP_FAILED) {
    free(order);
    free(is_lambda);
    free(snap);
    return false;
  }
  atomic_store(next, 0);
  _Atomic unsigned char *claimed = (_Atomic unsigned char *)((char *)next + 64);
  int *fds = calloc(workers, sizeof(*fds));
  pid_t *pids = calloc(workers, sizeof(*pids));
  if (!fds || !pids) {
    free(fds);
    free(pids);
    munmap((void *)next, shared_bytes);
    free(order);
    free(is_lambda);
    free(snap);
    return false;
  }
  for (size_t w = 0; w < workers; ++w)
    fds[w] = -1;
  bool ok = true;
  fflush(stdout);
  fflush(stderr);
  static _Atomic int no_tree_fork = -1;
  if (no_tree_fork < 0) {
    const char *env = getenv("NYTRIX_NO_TREE_FORK_LOWER");
    no_tree_fork = env && *env && strcmp(env, "0") != 0;
  }
  bool use_tree_fork = (!skip_fork && !no_tree_fork && workers > 2);
  /* Start-gate pipe so flat-forked children do not touch malloc/mmap_lock while
   * the parent is still calling fork() for the remaining workers. */
  int gate_fds[2] = {-1, -1};
  bool use_gate = (!skip_fork && !use_tree_fork && workers > 1 && pipe(gate_fds) == 0);
  double fork_setup_s = fork_prof ? ny_ticks_elapsed_sec(fork_setup_t0) : 0.0;
  ny_tick_t fork_spawn_t0 = fork_prof ? ny_ticks_now() : 0;
  double fork_spawn_s = 0.0;
  double fork_wait_s = 0.0;
  ny_tick_t fork_t0 = 0;
  size_t started = 0;
  if (skip_fork) {
    /* Lower the tiny set of uncached functions right in parent without fork(). */
    started = 0;
    fork_spawn_s = 0.0;
    fork_wait_s = 0.0;
  } else if (use_tree_fork) {
    for (size_t w = 0; w < workers; ++w) {
      fds[w] = memfd_create("nyr-lower", 0);
      if (fds[w] < 0) {
        ok = false;
        break;
      }
    }
    if (ok) {
      pid_t root_pid = fork();
      if (root_pid < 0) {
        ok = false;
      } else if (root_pid == 0) {
        size_t lo = 0, hi = workers;
        pid_t sub_pids[16];
        size_t sub_n = 0;
        bool spawn_ok = true;
        while (hi - lo > 1) {
          size_t mid = lo + (hi - lo) / 2;
          if (sub_n >= sizeof(sub_pids) / sizeof(sub_pids[0])) {
            spawn_ok = false;
            break;
          }
          pid_t c = fork();
          if (c < 0) {
            spawn_ok = false;
            break;
          }
          if (c == 0) {
            lo = mid;
            sub_n = 0;
          } else {
            sub_pids[sub_n++] = c;
            hi = mid;
          }
        }
        size_t w = lo;
        bool child_ok = spawn_ok;
        if (child_ok) {
          ny_parallel_force_serial(true);
          nyr_fl_buf_t out = {0};
          size_t lambda_scan = 0;
          bool lambda_phase = false, progress = false;
          size_t batch_cur = 0, batch_end = 0;
          for (;;) {
            size_t i;
            if (!lambda_phase) {
              if (batch_cur >= batch_end) {
                size_t cur_est = atomic_load_explicit(next, memory_order_relaxed);
                size_t rem = all_fn_count > cur_est ? (all_fn_count - cur_est) : 0;
                size_t step = (cur_est < single_limit || rem <= workers * 4u)
                                  ? 1u
                                  : (rem <= workers * 24u ? 2u : 8u);
                batch_cur = atomic_fetch_add(next, step);
                batch_end = batch_cur + step;
                if (batch_end > all_fn_count)
                  batch_end = all_fn_count;
              }
              if (batch_cur >= all_fn_count) {
                lambda_phase = true;
                lambda_scan = 0;
                progress = false;
                continue;
              }
              size_t pos = batch_cur++;
              i = order ? order[pos] : pos;
              if (is_lambda[i] || (pre_cached && pre_cached[i]))
                continue;
            } else {
              if (lambda_scan >= all_fn_count) {
                if (!progress)
                  break;
                lambda_scan = 0;
                progress = false;
                continue;
              }
              i = lambda_scan++;
              if (!is_lambda[i] || atomic_load(&claimed[i]))
                continue;
              const ny_native_lambda_entry_t *e =
                  ny_native_lambda_find_name(lambdas, all_fns[i]->as.fn.name);
              if (!e ||
                  (e->capture_count > 0 &&
                   memcmp(snap[i], e->capture_types, sizeof(snap[i])) == 0))
                continue;
              unsigned char expected = 0;
              if (!atomic_compare_exchange_strong(&claimed[i], &expected, 1))
                continue;
              progress = true;
            }
            const stmt_t *s = all_fns[i];
            if (!s)
              continue;
            char local_err[256] = {0};
            nyr_func_t f = {0};
            nyr_deferred_finalize_t d = {0};
            if (!nyr_build_function(prog, s, externs, &f, local_err,
                                    sizeof(local_err), opt_level, opt, cache,
                                    deferred ? &d : NULL)) {
              child_ok = false;
              break;
            }
            const char *emitted = ny_native_emitted_fn_name(
                ny_native_fn_index_for(cache), prog, opt, s);
            uint32_t idx = (uint32_t)i;
            uint32_t payload_len = 0;
            nyr_fl_put(&out, &idx, 4);
            size_t len_off = out.len;
            nyr_fl_put(&out, &payload_len, 4);
            size_t payload_start = out.len;
            nyr_fl_put(&out, &d, sizeof(d));
            nyr_fl_str(&out, emitted);
            nyr_fl_put_func(&out, &f, str0, arr0);
            if (!out.oom) {
              payload_len = (uint32_t)(out.len - payload_start);
              memcpy(out.data + len_off, &payload_len, 4);
            }
          }
          if (out.oom)
            child_ok = false;
          size_t off = 0;
          while (child_ok && off < out.len) {
            ssize_t n = write(fds[w], out.data + off, out.len - off);
            if (n <= 0) {
              child_ok = false;
              break;
            }
            off += (size_t)n;
          }
          close(fds[w]);
        }
        for (size_t s = 0; s < sub_n; ++s) {
          int st = 0;
          pid_t r;
          do {
            r = waitpid(sub_pids[s], &st, 0);
          } while (r < 0 && errno == EINTR);
          if (r < 0 || !WIFEXITED(st) || WEXITSTATUS(st) != 0)
            child_ok = false;
        }
        _exit(child_ok ? 0 : 3);
      } else {
        started = workers;
        fork_spawn_s = fork_prof ? ny_ticks_elapsed_sec(fork_spawn_t0) : 0.0;
        if (fork_prof)
          fork_t0 = ny_ticks_now();
        int status = 0;
        pid_t r;
        do {
          r = waitpid(root_pid, &status, 0);
        } while (r < 0 && errno == EINTR);
        if (r < 0 || !WIFEXITED(status) || WEXITSTATUS(status) != 0)
          ok = false;
        fork_wait_s = fork_prof ? ny_ticks_elapsed_sec(fork_t0) : 0.0;
      }
    }
  } else {
    for (size_t w = 0; w < workers && ok; ++w) {
      fds[w] = memfd_create("nyr-lower", 0);
      if (fds[w] < 0) {
        ok = false;
        break;
      }
      pid_t pid = fork();
      if (pid < 0) {
        ok = false;
        break;
      }
      if (pid == 0) {
        if (use_gate) {
          close(gate_fds[1]);
          char gb = 0;
          ssize_t gr = read(gate_fds[0], &gb, 1);
          (void)gr;
          close(gate_fds[0]);
        }
        ny_parallel_force_serial(true);
        nyr_fl_buf_t out = {0};
        bool child_ok = true;
        size_t lambda_scan = 0;
        bool lambda_phase = false, progress = false;
        size_t batch_cur = 0, batch_end = 0;
        for (;;) {
          size_t i;
          if (!lambda_phase) {
            if (batch_cur >= batch_end) {
              size_t cur_est = atomic_load_explicit(next, memory_order_relaxed);
              size_t rem = all_fn_count > cur_est ? (all_fn_count - cur_est) : 0;
              size_t step = (cur_est < single_limit || rem <= workers * 4u)
                                ? 1u
                                : (rem <= workers * 24u ? 2u : 8u);
              batch_cur = atomic_fetch_add(next, step);
              batch_end = batch_cur + step;
              if (batch_end > all_fn_count)
                batch_end = all_fn_count;
            }
            if (batch_cur >= all_fn_count) {
              lambda_phase = true;
              lambda_scan = 0;
              progress = false;
              continue;
            }
            size_t pos = batch_cur++;
            i = order ? order[pos] : pos;
            if (is_lambda[i] || (pre_cached && pre_cached[i]))
              continue;
          } else {
            /* Claim lambdas whose capture types this worker recorded (or that
             * capture nothing); rescan while that lowers further lambdas. */
            if (lambda_scan >= all_fn_count) {
              if (!progress)
                break;
              lambda_scan = 0;
              progress = false;
              continue;
            }
            i = lambda_scan++;
            if (!is_lambda[i] || atomic_load(&claimed[i]))
              continue;
            const ny_native_lambda_entry_t *e =
                ny_native_lambda_find_name(lambdas, all_fns[i]->as.fn.name);
            if (!e || (e->capture_count > 0 &&
                       memcmp(snap[i], e->capture_types, sizeof(snap[i])) == 0))
              continue;
            unsigned char expected = 0;
            if (!atomic_compare_exchange_strong(&claimed[i], &expected, 1))
              continue;
            progress = true;
          }
          const stmt_t *s = all_fns[i];
          if (!s)
            continue;
          char local_err[256] = {0};
          nyr_func_t f = {0};
          nyr_deferred_finalize_t d = {0};
          if (!nyr_build_function(prog, s, externs, &f, local_err,
                                  sizeof(local_err), opt_level, opt, cache,
                                  deferred ? &d : NULL)) {
            child_ok = false;
            break;
          }
          const char *emitted = ny_native_emitted_fn_name(
              ny_native_fn_index_for(cache), prog, opt, s);
          uint32_t idx = (uint32_t)i;
          uint32_t payload_len = 0;
          nyr_fl_put(&out, &idx, 4);
          size_t len_off = out.len;
          nyr_fl_put(&out, &payload_len, 4);
          size_t payload_start = out.len;
          nyr_fl_put(&out, &d, sizeof(d));
          nyr_fl_str(&out, emitted);
          nyr_fl_put_func(&out, &f, str0, arr0);
          if (!out.oom) {
            payload_len = (uint32_t)(out.len - payload_start);
            memcpy(out.data + len_off, &payload_len, 4);
          }
        }
        if (out.oom)
          child_ok = false;
        size_t off = 0;
        while (child_ok && off < out.len) {
          ssize_t n = write(fds[w], out.data + off, out.len - off);
          if (n <= 0) {
            child_ok = false;
            break;
          }
          off += (size_t)n;
        }
        _exit(child_ok ? 0 : 3);
      }
      pids[w] = pid;
      started++;
    }
    if (use_gate) {
      close(gate_fds[0]);
      close(gate_fds[1]); /* EOF wakes all waiting children simultaneously */
    }
    fork_spawn_s = fork_prof ? ny_ticks_elapsed_sec(fork_spawn_t0) : 0.0;
    if (fork_prof)
      fork_t0 = ny_ticks_now();
    for (size_t w = 0; w < started; ++w) {
      int status = 0;
      if (waitpid(pids[w], &status, 0) < 0 || !WIFEXITED(status) ||
          WEXITSTATUS(status) != 0)
        ok = false;
    }
    fork_wait_s = fork_prof ? ny_ticks_elapsed_sec(fork_t0) : 0.0;
  }
  if (fork_prof)
    fork_t0 = ny_ticks_now();
  munmap((void *)next, shared_bytes);
  free(order);
  free(snap);
  unsigned char **maps = calloc(workers, sizeof(*maps));
  size_t *map_len = calloc(workers, sizeof(*map_len));
  nyr_fl_rec_t *recs = calloc(all_fn_count, sizeof(*recs));
  bool *have = calloc(all_fn_count, sizeof(*have));
  ok = ok && maps && map_len && recs && have;
  for (size_t w = 0; ok && w < started; ++w) {
    struct stat st;
    if (fstat(fds[w], &st) != 0) {
      ok = false;
      break;
    }
    map_len[w] = (size_t)st.st_size;
    if (!map_len[w])
      continue;
    maps[w] = mmap(NULL, map_len[w], PROT_READ, MAP_PRIVATE, fds[w], 0);
    if (maps[w] == MAP_FAILED) {
      maps[w] = NULL;
      ok = false;
      break;
    }
    /* Index the records in O(1) per function using the length-prefixed frame. */
    nyr_fl_rd_t r = {maps[w], maps[w] + map_len[w], false};
    while (ok && r.p < r.end) {
      uint32_t idx = 0, plen = 0;
      if (!nyr_fl_copy(&r, &idx, sizeof(idx)) ||
          !nyr_fl_copy(&r, &plen, sizeof(plen)) ||
          idx >= all_fn_count || have[idx]) {
        ok = false;
        break;
      }
      const unsigned char *payload = nyr_fl_get(&r, plen);
      if (!payload) {
        ok = false;
        break;
      }
      recs[idx].index = idx;
      recs[idx].rec = payload;
      recs[idx].rec_end = payload + plen;
      have[idx] = true;
    }
  }
  for (size_t i = 0; ok && i < all_fn_count; ++i)
    if (all_fns[i] && !have[i] && !is_lambda[i] &&
        !(pre_cached && pre_cached[i]) && !skip_fork)
      ok = false;
  size_t count = 0;
  ny_emitted_sym_set_t sym_set = {0};
  nyr_func_t *tmp_funcs = NULL;
  nyr_deferred_finalize_t *tmp_defs = NULL;
  const char **tmp_names = NULL;
  size_t *tmp_nlens = NULL;
  unsigned char *tmp_done = NULL;
  if (ok && all_fn_count) {
    ny_emitted_sym_set_init(&sym_set, all_fn_count);
    tmp_funcs = calloc(all_fn_count, sizeof(*tmp_funcs));
    tmp_defs = calloc(all_fn_count, sizeof(*tmp_defs));
    tmp_names = calloc(all_fn_count, sizeof(*tmp_names));
    tmp_nlens = calloc(all_fn_count, sizeof(*tmp_nlens));
    tmp_done = calloc(all_fn_count, sizeof(*tmp_done));
    if (tmp_funcs && tmp_defs && tmp_names && tmp_nlens && tmp_done) {
      /* Populate cached stdlib function records and decode them in parallel. */
      bool *cache_have = calloc(all_fn_count, sizeof(*cache_have));
      if (pre_cached && pre_ents && cache_have) {
        for (size_t i = 0; i < all_fn_count; ++i) {
          if (pre_cached[i] && pre_ents[i]) {
            recs[i].index = (uint32_t)i;
            recs[i].rec = pre_ents[i]->rec;
            recs[i].rec_end = pre_ents[i]->rec_end;
            cache_have[i] = true;
          }
        }
      }
      nyr_fl_decode_ctx_t dctx = {.recs = recs,
                                  .have = have,
                                  .all_fns = all_fns,
                                  .funcs = tmp_funcs,
                                  .defs = tmp_defs,
                                  .names = tmp_names,
                                  .nlens = tmp_nlens,
                                  .done = tmp_done};
      if (!ny_parallel_for(all_fn_count, all_fn_count, nyr_fl_decode_task,
                           &dctx))
        ok = false;
      /* Decode post-opt stdlib NYIR records (no deferred header prefix). */
      if (ok && pre_cached && cache_have) {
        for (size_t i = 0; ok && i < all_fn_count; ++i) {
          if (!cache_have[i])
            continue;
          nyr_fl_rd_t r = {recs[i].rec, recs[i].rec_end, false};
          if (!nyr_fl_get_func(&r, &tmp_funcs[i])) {
            /* Fall back to normal lowering for this function if corrupt. */
            pre_cached[i] = false;
            have[i] = false;
            continue;
          }
          tmp_names[i] = pre_names[i];
          tmp_nlens[i] = strlen(pre_names[i]);
          tmp_done[i] = 1;
          have[i] = true;
        }
      }
      free(cache_have);
    } else {
      ok = false;
    }
  }
  for (size_t i = 0; ok && i < all_fn_count; ++i) {
    if (!all_fns[i])
      continue;
    if (!have[i]) {
      /*
       * A lambda whose capture types stayed at their initial snapshot (e.g.
       * owned by rt_main or capturing default `any` slots) was not claimed by
       * any worker. Lower it directly in the parent instead of discarding the
       * entire parallel lowering batch.
       */
      char local_err[256] = {0};
      nyr_deferred_finalize_t d = {0};
      if (!nyr_build_function(prog, all_fns[i], externs, &funcs_out[count],
                              local_err, sizeof(local_err), opt_level, opt,
                              cache, deferred ? &d : NULL)) {
        ok = false;
        break;
      }
      if (deferred)
        deferred[count] = d;
      const char *emitted = ny_native_emitted_fn_name(
          ny_native_fn_index_for(cache), prog, opt, all_fns[i]);
      func_names[count] = nyr_builder_own_string(cache, emitted);
      if (!func_names[count]) {
        nyr_ir_func_free(&funcs_out[count]);
        ok = false;
        break;
      }
      bool duplicate_symbol =
          ny_emitted_sym_set_check_or_insert(&sym_set, func_names, count);
      if (duplicate_symbol) {
        nyr_ir_func_free(&funcs_out[count]);
        func_names[count] = NULL;
        continue;
      }
      if (from_std_cache_out)
        from_std_cache_out[count] = 0;
      if (is_std_save_out)
        is_std_save_out[count] =
            (!is_lambda[i] && ny_is_stdlib_tok(all_fns[i]->tok)) ? 1 : 0;
      count++;
      continue;
    }
    if (!tmp_done[i]) {
      ok = false;
      break;
    }
    funcs_out[count] = tmp_funcs[i];
    tmp_done[i] = 0;
    if (deferred)
      deferred[count] = tmp_defs[i];
    size_t nlen = tmp_nlens[i];
    const char *name = tmp_names[i];
    char stack[1024];
    if (nlen >= sizeof(stack)) {
      nyr_ir_func_free(&funcs_out[count]);
      ok = false;
      break;
    }
    memcpy(stack, name, nlen);
    stack[nlen] = '\0';
    func_names[count] = nyr_builder_own_string(cache, stack);
    if (!func_names[count]) {
      nyr_ir_func_free(&funcs_out[count]);
      ok = false;
      break;
    }
    bool duplicate_symbol =
        ny_emitted_sym_set_check_or_insert(&sym_set, func_names, count);
    if (duplicate_symbol) {
      nyr_ir_func_free(&funcs_out[count]);
      func_names[count] = NULL;
      continue;
    }
    if (from_std_cache_out)
      from_std_cache_out[count] = (pre_cached && pre_cached[i]) ? 1 : 0;
    if (is_std_save_out)
      is_std_save_out[count] =
          (!is_lambda[i] && ny_is_stdlib_tok(all_fns[i]->tok)) ? 1 : 0;
    count++;
  }
  free(pre_cached);
  free(pre_names);
  free(pre_ents);
  if (tmp_done && tmp_funcs) {
    for (size_t i = 0; i < all_fn_count; ++i)
      if (tmp_done[i])
        nyr_ir_func_free(&tmp_funcs[i]);
  }
  free(tmp_done);
  free(tmp_nlens);
  free(tmp_names);
  free(tmp_defs);
  free(tmp_funcs);
  free(is_lambda);
  free(sym_set.slots);
  for (size_t w = 0; w < workers; ++w) {
    if (maps && maps[w])
      munmap(maps[w], map_len[w]);
    if (fds[w] >= 0)
      close(fds[w]);
  }
  free(maps);
  free(map_len);
  free(recs);
  free(have);
  free(fds);
  free(pids);
  if (fork_prof)
    fprintf(stderr,
            "[native-stage] fork-lower workers=%zu setup=%.4fs spawn=%.4fs "
            "wait=%.4fs merge=%.4fs count=%zu\n",
            workers, fork_setup_s, fork_spawn_s, fork_wait_s,
            ny_ticks_elapsed_sec(fork_t0), count);
  if (!ok) {
    for (size_t j = 0; j < count; ++j) {
      nyr_ir_func_free(&funcs_out[j]);
      func_names[j] = NULL;
    }
    /* Tables may have grown during a partial merge; entries are unused. */
    return false;
  }
  /*
   * nyr_finalize_prepare switches PHI preservation on for these backends as
   * a process-wide setting; the workers that lowered did so in their own
   * copies, and the deferred finalize runs here.
   */
  if (count && opt && (opt->native_backend == NY_NATIVE_BACKEND_X86_64 ||
                       opt->native_backend == NY_NATIVE_BACKEND_AARCH64))
    nyr_set_preserve_phis(true);
  *count_io = count;
  return true;
}
#else
typedef struct {
  size_t idx;
  uint32_t weight;
} nyr_fork_order_t;

static uint32_t nyr_stmt_rough_weight(const stmt_t *s, int depth) {
  if (!s || depth > 16)
    return 0;
  uint32_t w = 1;
  switch (s->kind) {
  case NY_S_BLOCK:
    for (size_t i = 0; i < s->as.block.body.len && w < 1000000u; ++i)
      w += nyr_stmt_rough_weight(s->as.block.body.data[i], depth + 1);
    break;
  case NY_S_IF:
    w += nyr_stmt_rough_weight(s->as.iff.init, depth + 1);
    w += nyr_stmt_rough_weight(s->as.iff.conseq, depth + 1);
    w += nyr_stmt_rough_weight(s->as.iff.alt, depth + 1);
    break;
  case NY_S_WHILE: {
    uint32_t bw = nyr_stmt_rough_weight(s->as.whl.body, depth + 1);
    w += nyr_stmt_rough_weight(s->as.whl.init, depth + 1);
    w += (bw > 500000u ? 1000000u : bw * 2u);
    w += nyr_stmt_rough_weight(s->as.whl.update, depth + 1);
    break;
  }
  case NY_S_FOR: {
    uint32_t bw = nyr_stmt_rough_weight(s->as.fr.body, depth + 1);
    w += nyr_stmt_rough_weight(s->as.fr.init, depth + 1);
    w += (bw > 500000u ? 1000000u : bw * 2u);
    w += nyr_stmt_rough_weight(s->as.fr.update, depth + 1);
    break;
  }
  case NY_S_MATCH:
    for (size_t i = 0; i < s->as.match.arms.len && w < 1000000u; ++i)
      w += nyr_stmt_rough_weight(s->as.match.arms.data[i].conseq, depth + 1);
    w += nyr_stmt_rough_weight(s->as.match.default_conseq, depth + 1);
    break;
  case NY_S_TRY:
    w += nyr_stmt_rough_weight(s->as.tr.body, depth + 1);
    w += nyr_stmt_rough_weight(s->as.tr.handler, depth + 1);
    break;
  case NY_S_DEFER:
    w += nyr_stmt_rough_weight(s->as.de.body, depth + 1);
    break;
  default:
    break;
  }
  return w > 1000000u ? 1000000u : w;
}

static int nyr_fork_order_cmp(const void *a, const void *b) {
  const nyr_fork_order_t *x = (const nyr_fork_order_t *)a;
  const nyr_fork_order_t *y = (const nyr_fork_order_t *)b;
  if (x->weight != y->weight)
    return x->weight > y->weight ? -1 : 1;
  return x->idx < y->idx ? -1 : (x->idx > y->idx ? 1 : 0);
}

static bool nyr_fork_lower_functions(
    const program_t *prog, const stmt_t **all_fns, size_t all_fn_count,
    const ny_extern_table_t *externs, nyr_func_t *funcs_out,
    const char **func_names, size_t *count_io,
    nyr_deferred_finalize_t *deferred, int opt_level, const ny_options *opt,
    nyr_builder_impl_t *cache, const void *std_ir,
    unsigned char *from_std_cache_out, unsigned char *is_std_save_out,
    size_t *std_hits_out, size_t *std_misses_out) {
  (void)prog, (void)all_fns, (void)all_fn_count, (void)externs,
      (void)funcs_out, (void)func_names, (void)count_io, (void)deferred,
      (void)opt_level, (void)opt, (void)cache, (void)std_ir,
      (void)from_std_cache_out, (void)is_std_save_out, (void)std_hits_out,
      (void)std_misses_out;
  return false;
}
#endif

static void nyr_prune_mark_index(size_t idx, unsigned char *keep, size_t *queue,
                                 size_t *tail) {
  if (idx != SIZE_MAX && !keep[idx]) {
    keep[idx] = 1;
    queue[(*tail)++] = idx;
  }
}

static bool nyr_prune_mod_alias_matches(const char *cand, const char *fully) {
  const char *last_dot = strrchr(cand, '.');
  if (!last_dot || last_dot == cand)
    return false;
  const char *seg_start = last_dot;
  while (seg_start > cand && seg_start[-1] != '.')
    --seg_start;
  size_t seg_len = (size_t)(last_dot - seg_start);
  if (seg_len < 4 || strncmp(seg_start + seg_len - 4, "_mod", 4) != 0)
    return false;
  size_t prefix_len = (size_t)(seg_start - cand);
  if (prefix_len < 1 || prefix_len >= 256)
    return false;
  char munged[256];
  size_t k = 0;
  if (prefix_len > 1) {
    memcpy(munged, cand, prefix_len - 1);
    k = prefix_len - 1;
  }
  munged[k] = '\0';
  return strcmp(munged, fully) == 0;
}

typedef struct nyr_prune_index_t {
  const char **norm_names;
  size_t *norm_lens;
  size_t mask;
  size_t *base_head;
  size_t *base_next;
  size_t *alias_head;
  size_t *alias_next;
} nyr_prune_index_t;

static const char *nyr_prune_base_name(const char *s) {
  const char *dot = strrchr(s, '.');
  return dot ? (dot + 1) : s;
}

static bool nyr_prune_extract_mod_alias(const char *cand, char *out,
                                        size_t out_cap) {
  const char *last_dot = strrchr(cand, '.');
  if (!last_dot || last_dot == cand)
    return false;
  const char *seg_start = last_dot;
  while (seg_start > cand && seg_start[-1] != '.')
    --seg_start;
  size_t seg_len = (size_t)(last_dot - seg_start);
  if (seg_len < 4 || strncmp(seg_start + seg_len - 4, "_mod", 4) != 0)
    return false;
  size_t prefix_len = (size_t)(seg_start - cand);
  if (prefix_len < 1 || prefix_len >= out_cap)
    return false;
  size_t k = 0;
  if (prefix_len > 1) {
    memcpy(out, cand, prefix_len - 1);
    k = prefix_len - 1;
  }
  out[k] = '\0';
  return true;
}

static void nyr_prune_index_free(nyr_prune_index_t *pidx) {
  if (!pidx)
    return;
  free(pidx->norm_names);
  free(pidx->norm_lens);
  free(pidx->base_head);
  free(pidx->base_next);
  free(pidx->alias_head);
  free(pidx->alias_next);
  memset(pidx, 0, sizeof(*pidx));
}

static bool nyr_prune_index_init(nyr_prune_index_t *pidx,
                                 const char **func_names, size_t n) {
  memset(pidx, 0, sizeof(*pidx));
  size_t cap = 1024;
  while (cap < n * 2u)
    cap <<= 1;
  pidx->mask = cap - 1u;
  pidx->norm_names = calloc(n, sizeof(*pidx->norm_names));
  pidx->norm_lens = calloc(n, sizeof(*pidx->norm_lens));
  pidx->base_head = malloc(cap * sizeof(*pidx->base_head));
  pidx->base_next = malloc(n * sizeof(*pidx->base_next));
  pidx->alias_head = malloc(cap * sizeof(*pidx->alias_head));
  pidx->alias_next = malloc(n * sizeof(*pidx->alias_next));
  if (!pidx->norm_names || !pidx->norm_lens || !pidx->base_head ||
      !pidx->base_next || !pidx->alias_head || !pidx->alias_next) {
    nyr_prune_index_free(pidx);
    return false;
  }
  for (size_t i = 0; i < cap; ++i) {
    pidx->base_head[i] = SIZE_MAX;
    pidx->alias_head[i] = SIZE_MAX;
  }
  char munged[256];
  for (size_t z = 0; z < n; ++z) {
    pidx->base_next[z] = SIZE_MAX;
    pidx->alias_next[z] = SIZE_MAX;
    const char *cand = nyr_build_name_normalize(func_names[z]);
    if (!cand || !*cand)
      continue;
    pidx->norm_names[z] = cand;
    pidx->norm_lens[z] = strlen(cand);
    const char *base = nyr_prune_base_name(cand);
    size_t bslot = (size_t)nyr_build_name_hash(base) & pidx->mask;
    pidx->base_next[z] = pidx->base_head[bslot];
    pidx->base_head[bslot] = z;
    if (nyr_prune_extract_mod_alias(cand, munged, sizeof(munged))) {
      size_t aslot = (size_t)nyr_build_name_hash(munged) & pidx->mask;
      pidx->alias_next[z] = pidx->alias_head[aslot];
      pidx->alias_head[aslot] = z;
    }
  }
  return true;
}

static void nyr_prune_mark_symbol(const nyr_build_name_map_t *map,
                                  const nyr_prune_index_t *pidx,
                                  const char **miss_seen, size_t miss_mask,
                                  const char *symbol, unsigned char *keep,
                                  size_t *queue, size_t *tail) {
  if (!symbol || !*symbol || symbol[0] == '.' ||
      strncmp(symbol, "rt_", 3) == 0 || strncmp(symbol, "ny_str_", 7) == 0 ||
      strncmp(symbol, "ny_arr_", 7) == 0 || strncmp(symbol, "ny_g_", 5) == 0 ||
      strncmp(symbol, "ny_c_", 5) == 0)
    return;
  size_t idx = nyr_build_name_map_find(map, symbol);
  if (idx != SIZE_MAX) {
    nyr_prune_mark_index(idx, keep, queue, tail);
    return;
  }
  const char *fully = nyr_build_name_normalize(symbol);
  if (!fully || !*fully)
    return;
  if (strncmp(fully, "core.", 5) == 0) {
    idx = nyr_build_name_map_find(map, fully + 5);
    if (idx != SIZE_MAX) {
      nyr_prune_mark_index(idx, keep, queue, tail);
      return;
    }
  }
  if (miss_seen && miss_mask) {
    size_t slot = (size_t)nyr_build_name_hash(fully) & miss_mask;
    for (size_t probes = 0; probes < 16; ++probes) {
      const char *present = miss_seen[slot];
      if (!present) {
        miss_seen[slot] = fully;
        break;
      }
      if (strcmp(present, fully) == 0)
        return;
      slot = (slot + 1u) & miss_mask;
    }
  }
  size_t fully_len = strlen(fully);
  const char *fbase = nyr_prune_base_name(fully);
  size_t bslot = (size_t)nyr_build_name_hash(fbase) & pidx->mask;
  for (size_t z = pidx->base_head[bslot]; z != SIZE_MAX;
       z = pidx->base_next[z]) {
    if (keep[z])
      continue;
    const char *cand = pidx->norm_names[z];
    size_t cand_len = pidx->norm_lens[z];
    if ((cand_len > fully_len && cand[cand_len - fully_len - 1] == '.' &&
         strcmp(cand + cand_len - fully_len, fully) == 0) ||
        (fully_len > cand_len && fully[fully_len - cand_len - 1] == '.' &&
         strcmp(fully + fully_len - cand_len, cand) == 0)) {
      nyr_prune_mark_index(z, keep, queue, tail);
    }
  }
  size_t aslot = (size_t)nyr_build_name_hash(fully) & pidx->mask;
  for (size_t z = pidx->alias_head[aslot]; z != SIZE_MAX;
       z = pidx->alias_next[z]) {
    if (keep[z])
      continue;
    if (nyr_prune_mod_alias_matches(pidx->norm_names[z], fully))
      nyr_prune_mark_index(z, keep, queue, tail);
  }
}

static bool nyr_prune_is_linkable_output(const char *path) {
  if (!path || !*path)
    return false;
  const char *dot = strrchr(path, '.');
  if (!dot)
    return false;
  return strcasecmp(dot, ".o") == 0 || strcasecmp(dot, ".obj") == 0 ||
         strcasecmp(dot, ".a") == 0 || strcasecmp(dot, ".so") == 0 ||
         strcasecmp(dot, ".dylib") == 0 || strcasecmp(dot, ".dll") == 0 ||
         strcasecmp(dot, ".lib") == 0;
}

static bool nyr_prune_keep_all(const ny_options *opt) {
  if (getenv("NY_DUMP_FN") != NULL)
    return true;
  if (!opt)
    return false;
  /* A relocatable object / shared library / archive requested explicitly (or
   * bare -emit-only with no output executable) can be linked by a foreign
   * caller. Standalone executable builds (-o/--output=<exe>) also set
   * opt->emit_only, so only keep all when no executable output is targeted. */
  bool emit_only_non_exe =
      opt->emit_only &&
      (!opt->output_file || !*opt->output_file ||
       nyr_prune_is_linkable_output(opt->output_file));
  return emit_only_non_exe || (opt->emit_module && *opt->emit_module) ||
         opt->emit_shapes ||
         opt->stop_after != NY_STOP_AFTER_NONE || opt->nyr_stop_after ||
         opt->emit_ir_path || opt->emit_ir_pre_path || opt->emit_bc_path ||
         opt->emit_asm_path || opt->emit_wasm_path || opt->emit_artifact_path ||
         opt->emit_report_path || opt->mode == NY_MODE_REPL ||
         opt->mode == NY_MODE_BUNDLE || opt->repl_explicit || opt->repl_plain ||
         opt->dump_funcs || opt->dump_obj_full || opt->native_dump_ir ||
         opt->native_dump_ir_path || opt->nyr_dump_text || opt->nyr_dump_raw ||
         opt->nyr_dump_cfg || opt->nyr_dump_stats || opt->nyr_dump_bin ||
         opt->nyr_dump_bin_path || opt->callgraph || opt->callgraph_json ||
         opt->mixed_disasm || opt->dbg_elf_dump;
}

static void nyr_prune_unreachable_funcs(const ny_options *opt,
                                        const nyr_func_t *rt_main,
                                        nyr_func_t *funcs,
                                        const char **func_names,
                                        size_t *func_count_io,
                                        bool trace_timing,
                                        unsigned char *keep_out) {
  static int enabled = -1;
  if (enabled < 0) {
    const char *v = getenv("NYTRIX_NO_NYIR_DEAD_FN_PRUNE");
    enabled = (v && v[0] == '1' && !v[1]) ? 0 : 1;
  }
  if (!rt_main || !funcs || !func_names || !func_count_io ||
      *func_count_io == 0)
    return;
  size_t n = *func_count_io;
  if (keep_out)
    memset(keep_out, 1, n);
  if (!enabled || nyr_prune_keep_all(opt))
    return;
  nyr_build_name_map_t map = {0};
  nyr_prune_index_t pidx = {0};
  size_t miss_cap = 1024;
  while (miss_cap < n * 4u)
    miss_cap <<= 1;
  const char **miss_seen = calloc(miss_cap, sizeof(*miss_seen));
  unsigned char *keep = calloc(n, 1);
  size_t *queue = malloc(n * sizeof(*queue));
  if (!keep || !queue || !nyr_build_name_map_init(&map, func_names, n) ||
      !nyr_prune_index_init(&pidx, func_names, n)) {
    free(map.slots);
    nyr_prune_index_free(&pidx);
    free(miss_seen);
    free(keep);
    free(queue);
    return;
  }
  size_t miss_mask = miss_seen ? miss_cap - 1u : 0;
  size_t head = 0, tail = 0;
  for (size_t i = 0; i < n; ++i) {
    const char *norm = pidx.norm_names[i];
    if (!norm)
      continue;
    if (strcmp(norm, "main") == 0 || strcmp(norm, "ny_main") == 0 ||
        strncmp(norm, "__ny_", 5) == 0 || strncmp(norm, "ny_init", 7) == 0) {
      keep[i] = 1;
      queue[tail++] = i;
    }
  }
  for (size_t k = 0; k < rt_main->len; ++k)
    nyr_prune_mark_symbol(&map, &pidx, miss_seen, miss_mask,
                          rt_main->data[k].symbol, keep, queue, &tail);
  while (head < tail) {
    const nyr_func_t *f = &funcs[queue[head++]];
    for (size_t k = 0; k < f->len; ++k)
      nyr_prune_mark_symbol(&map, &pidx, miss_seen, miss_mask,
                            f->data[k].symbol, keep, queue, &tail);
  }
  if (keep_out)
    memcpy(keep_out, keep, n);
  size_t kept = 0;
  for (size_t i = 0; i < n; ++i) {
    if (keep[i]) {
      if (kept != i) {
        funcs[kept] = funcs[i];
        func_names[kept] = func_names[i];
      }
      ++kept;
    } else {
      nyr_ir_func_free(&funcs[i]);
    }
  }
  for (size_t i = kept; i < n; ++i) {
    memset(&funcs[i], 0, sizeof(funcs[i]));
    func_names[i] = NULL;
  }
  *func_count_io = kept;
  if (trace_timing || ny_env_enabled("NYTRIX_TRACE_NYIR_DEAD_FN_PRUNE")) {
    fprintf(stderr, "[nyir-dead-fn-prune] kept=%zu/%zu dropped=%zu\n", kept, n,
            n - kept);
  }
  free(map.slots);
  nyr_prune_index_free(&pidx);
  free(miss_seen);
  free(keep);
  free(queue);
}

/* Bounded direct-recursive constant specialization. The generic function and
 * its ABI stay intact. Only calls with an actual literal argument enter a
 * private clone; the recursive-formal proof redirects its self edges. */
static void nyr_specialize_recursive_calls(nyr_func_t *entry, nyr_func_t *funcs,
                                            const char **names, size_t *count,
                                            size_t capacity, int level,
                                            const ny_options *opt) {
  if (!entry || !funcs || !names || !count || *count >= capacity ||
      level < 3 || entry->len > 16384 || entry->is_constant_time ||
      getenv("NYTRIX_NO_RECURSIVE_FORMAL_SPECIALIZE") ||
      (opt && (opt->native_oracle_per_pass || opt->native_tv_seed_trials ||
               (opt->nyr_stop_after && *opt->nyr_stop_after) ||
               (opt->nyr_disable_pass && *opt->nyr_disable_pass) ||
               (opt->emit_module && *opt->emit_module))))
    return;
  nyr_build_name_map_t map = {0};
  if (!nyr_build_name_map_init(&map, names, *count))
    return;
  const size_t original_count = *count;
  struct { size_t callee, formal; int64_t value; const char *name; } clones[8];
  size_t used = 0, scan_work = 0, attempts = 0;
  /* Prefer entry and small caller functions. Bound total scanning and clones
   * even when a large imported library has many recursive routines. */
  for (size_t k = 0; k <= original_count && scan_work < 65536; ++k) {
    nyr_func_t *caller = k == 0 ? entry : &funcs[k - 1];
    if (caller->is_constant_time || !caller->has_symbol_calls ||
        caller->len > 16384 || caller->next_value <= 0)
      continue;
    scan_work += caller->len;
    int *defs = nyr_build_defs(caller);
    if (!defs)
      break;
    for (size_t i = 0; i < caller->len; ++i) {
      nyr_inst_t *in = &caller->data[i];
      if (in->op != NYIR_CALL || !in->symbol ||
          (in->flags & (NYIR_INST_F_EXTERN | NYIR_INST_F_SRET |
                        NYIR_INST_F_INDIRECT | NYIR_INST_F_VARIADIC |
                        NYIR_INST_F_CONSTANT_TIME)))
        continue;
      size_t target = nyr_build_name_map_find(&map, in->symbol);
      if (target >= original_count || caller == &funcs[target] ||
          !funcs[target].has_symbol_calls ||
          funcs[target].param_count > 6 || funcs[target].len > 320)
        continue;
      int args[NYIR_CALL_MAX_ARGS], argc = 0;
      if (!nyr_call_args(in, caller->next_value, args, NYIR_CALL_MAX_ARGS,
                         &argc, NULL, 0) || argc != (int)funcs[target].param_count)
        continue;
      bool recursive = false;
      for (size_t j = 0; j < funcs[target].len; ++j) {
        const nyr_inst_t *edge = &funcs[target].data[j];
        if (edge->op == NYIR_CALL && edge->symbol &&
            nyr_build_name_map_find(&map, edge->symbol) == target) {
          recursive = true;
          break;
        }
      }
      if (!recursive) continue;
      /* Do not clone a nonrecursive routine merely because a call has a
       * literal argument. The body proof below requires a self edge. */
      for (int p = 0; p < argc; ++p) {
        nyr_scalar_class_t arg_class = nyr_call_arg_class_get(in, (size_t)p);
        if (arg_class != NYIR_SCALAR_I64_RAW && arg_class != NYIR_SCALAR_UNKNOWN)
          continue;
        int v = args[p];
        size_t before = i;
        int64_t value = 0;
        bool literal = false;
        for (unsigned d = 0; d < 16; ++d) {
          if (v < 0 || v >= caller->next_value || defs[v] < 0 ||
              (size_t)defs[v] >= before) break;
          const nyr_inst_t *arg = &caller->data[defs[v]];
          if ((arg->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME)) ||
              (arg->scalar_class != NYIR_SCALAR_I64_RAW &&
               arg->scalar_class != NYIR_SCALAR_UNKNOWN)) break;
          if (arg->op == NYIR_CONST_I64) {
            literal = true; value = arg->imm; break;
          }
          if (arg->op != NYIR_COPY) break;
          before = (size_t)defs[v]; v = arg->a;
        }
        if (!literal) continue;
        size_t c = 0;
        while (c < used && (clones[c].callee != target ||
                            clones[c].formal != (size_t)p ||
                            clones[c].value != value))
          ++c;
        if (c == used) {
          if (used == sizeof(clones) / sizeof(clones[0]) || *count == capacity ||
              attempts++ >= 32)
            continue;
          char name[96];
          snprintf(name, sizeof(name), "__nyr_private_rec_%zu_%zu", target, used);
          /* A generated name must not collide with any real symbol reference,
           * including externs that are not in the local-function index. */
          bool collision = nyr_build_name_map_find(&map, name) != SIZE_MAX;
          for (size_t j = 0; !collision && j <= original_count; ++j) {
            const nyr_func_t *body = j ? &funcs[j - 1] : entry;
            for (size_t z = 0; z < body->len; ++z)
              if (body->data[z].symbol && (!strcmp(body->data[z].symbol, name) ||
                  (!strncmp(body->data[z].symbol, "ny_fn_", 6) &&
                   !strcmp(body->data[z].symbol + 6, name)))) {
                collision = true;
                break;
              }
          }
          if (collision)
            continue;
          nyr_func_t clone = {0};
          if (!nyr_specialize_recursive_formal(&funcs[target], names[target],
                                               (size_t)p, value, name, &clone))
            continue;
          bool optimized = opt && opt->nyr_ir_verify
              ? nyr_optimize_debug_with_options(&clone, NULL, NULL, level,
                                                nyr_stmt_ir_opt_options(opt))
              : nyr_ir_optimize_with_options(&clone, level,
                                             nyr_stmt_ir_opt_options(opt));
          if (!optimized ||
              !nyr_ir_verify(&clone, NULL, 0) ||
              clone.len > funcs[target].len + 32) {
            nyr_ir_func_free(&clone);
            continue;
          }
          const char *owned = nyr_func_own_symbol_copy(&clone, name);
          if (!owned) {
            nyr_ir_func_free(&clone);
            continue;
          }
          funcs[*count] = clone;
          names[(*count)++] = owned;
          clones[used].callee = target;
          clones[used].formal = (size_t)p;
          clones[used].value = value;
          clones[used++].name = owned;
          if (getenv("NY_TRACE_RECURSIVE_FORMAL"))
            fprintf(stderr, "[recursive-formal] %s #%d -> %s\n",
                    names[target], p, owned);
        }
        const char *redirect = nyr_func_own_symbol_copy(caller, clones[c].name);
        if (redirect)
          in->symbol = redirect;
        break;
      }
    }
    free(defs);
  }
  free(map.slots);
}

static void nyr_module_export_policy(const stmt_t *stmt,
                                     const char *module_name,
                                     size_t module_name_len,
                                     const char *symbol, const char *leaf,
                                     bool *found, bool *exported) {
  if (!stmt || stmt->kind != NY_S_MODULE)
    return;
  const char *name = stmt->as.module.name;
  if (name && strlen(name) == module_name_len &&
      memcmp(name, module_name, module_name_len) == 0) {
    bool internal = false;
    bool public = stmt->as.module.export_all;
    for (size_t i = 0; i < stmt->as.module.body.len; ++i) {
      const stmt_t *child = stmt->as.module.body.data[i];
      if (!child || child->kind != NY_S_EXPORT)
        continue;
      for (size_t j = 0; j < child->as.exprt.names.len; ++j) {
        const char *export_name = child->as.exprt.names.data[j];
        if (!export_name ||
            (strcmp(export_name, leaf) != 0 &&
             strcmp(export_name, symbol) != 0))
          continue;
        if (child->as.exprt.is_internal)
          internal = true;
        else
          public = true;
      }
    }
    *found = true;
    *exported = public && !internal;
    return;
  }
  for (size_t i = 0; i < stmt->as.module.body.len; ++i)
    nyr_module_export_policy(stmt->as.module.body.data[i], module_name,
                             module_name_len, symbol, leaf, found, exported);
}

static bool nyr_program_symbol_is_private_global(const program_t *prog,
                                                 const char *symbol) {
  if (!prog || !symbol)
    return false;
  const char *dot = strrchr(symbol, '.');
  if (!dot || dot == symbol || !dot[1])
    return false;
  const char *leaf = dot + 1;
  bool found = false;
  bool exported = false;
  for (size_t i = 0; i < prog->body.len; ++i)
    nyr_module_export_policy(prog->body.data[i], symbol,
                             (size_t)(dot - symbol), symbol, leaf, &found,
                             &exported);
  return found && !exported;
}

/* Symbol occurrence table for the entry-global prune: one pass over every
 * function and the entry replaces the per-global rescans (G x all-insts
 * strcmp), which cost ~17 s on the engine. */
typedef struct {
  const char *name;
  uint32_t fn_refs;     /* references from non-entry functions */
  uint32_t entry_addrs; /* NYIR_ADDR_SYMBOL occurrences in the entry */
  uint32_t entry_other; /* other entry instructions naming the symbol */
  int8_t private_global; /* -1 unknown, 0 no, 1 yes */
} nyr_gprune_slot_t;

typedef struct {
  nyr_gprune_slot_t *slots;
  size_t mask;
} nyr_gprune_table_t;

static nyr_gprune_slot_t *nyr_gprune_slot(nyr_gprune_table_t *t,
                                          const char *name) {
  size_t slot = (size_t)nyr_build_name_hash(name) & t->mask;
  for (;;) {
    nyr_gprune_slot_t *e = &t->slots[slot];
    if (!e->name) {
      e->name = name;
      e->private_global = -1;
      return e;
    }
    if (e->name == name || strcmp(e->name, name) == 0)
      return e;
    slot = (slot + 1) & t->mask;
  }
}

static bool nyr_prune_unreferenced_entry_global_stores(
    const program_t *prog, nyr_func_t *entry, const nyr_func_t *functions,
    size_t function_count) {
  if (!prog || !entry || !entry->len)
    return true;
  size_t total = entry->len;
  for (size_t fi = 0; fi < function_count; ++fi)
    total += functions[fi].len;
  size_t cap = 64;
  while (cap < total * 2)
    cap <<= 1;
  nyr_gprune_table_t table = {calloc(cap, sizeof(nyr_gprune_slot_t)),
                              cap - 1};
  if (!table.slots)
    return false;
  for (size_t fi = 0; fi < function_count; ++fi)
    for (size_t ii = 0; ii < functions[fi].len; ++ii)
      if (functions[fi].data[ii].symbol)
        nyr_gprune_slot(&table, functions[fi].data[ii].symbol)->fn_refs++;
  for (size_t ii = 0; ii < entry->len; ++ii) {
    const nyr_inst_t *in = &entry->data[ii];
    if (!in->symbol)
      continue;
    nyr_gprune_slot_t *e = nyr_gprune_slot(&table, in->symbol);
    if (in->op == NYIR_ADDR_SYMBOL)
      e->entry_addrs++;
    else
      e->entry_other++;
  }
  nyr_use_def_t uses = {0};
  if (!nyr_build_use_def(entry, &uses)) {
    free(table.slots);
    return false;
  }
  bool *remove = calloc(entry->len, sizeof(*remove));
  if (!remove) {
    nyr_use_def_free(&uses);
    free(table.slots);
    return false;
  }
  for (size_t i = 0; i < entry->len; ++i) {
    const nyr_inst_t *addr = &entry->data[i];
    if (addr->op != NYIR_ADDR_SYMBOL || !addr->symbol || addr->dst < 0 ||
        (size_t)addr->dst >= uses.value_count)
      continue;
    nyr_gprune_slot_t *e = nyr_gprune_slot(&table, addr->symbol);
    /* Same rule as before: unreferenced by any function, exactly one
     * address in the entry, no other entry instruction names it, and that
     * address feeds exactly one initializer store. */
    if (e->fn_refs || e->entry_other || e->entry_addrs != 1)
      continue;
    if (e->private_global < 0)
      e->private_global =
          nyr_program_symbol_is_private_global(prog, addr->symbol) ? 1 : 0;
    if (!e->private_global)
      continue;
    size_t begin = uses.offsets[addr->dst];
    size_t end = uses.offsets[addr->dst + 1];
    if (end - begin != 1)
      continue;
    size_t user_index = uses.users[begin];
    const nyr_inst_t *user = &entry->data[user_index];
    if (user->op != NYIR_STORE_I64 || user->a != addr->dst || user->c < 0)
      continue;
    remove[i] = true;
    remove[user_index] = true;
  }
  size_t removed = 0;
  for (size_t i = 0; i < entry->len; ++i) {
    if (!remove[i])
      continue;
    nyr_inst_discard(&entry->data[i]);
    ++removed;
  }
  free(table.slots);
  if (removed) {
    if (!nyr_dce(entry) || !nyr_compact(entry)) {
      free(remove);
      nyr_use_def_free(&uses);
      return false;
    }
    nyr_refresh_metadata(entry);
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event("ENTRY_GLOBAL_PRUNE",
                             "removed %zu dead private global initializer "
                             "instructions",
                             removed);
  }
  free(remove);
  nyr_use_def_free(&uses);
  return true;
}

static bool nyr_build_hot_dummy_main(nyr_func_t *out) {
  if (!out)
    return false;
  memset(out, 0, sizeof(*out));
  int z = nyr_ir_emit(out, (nyr_inst_t){.op = NYIR_CONST_I64,
                                        .dst = -1,
                                        .a = -1,
                                        .b = -1,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .imm = 0});
  if (z < 0)
    return false;
  (void)nyr_ir_emit(out, (nyr_inst_t){.op = NYIR_RET,
                                      .dst = -1,
                                      .a = z,
                                      .b = -1,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1});
  return true;
}

bool nyr_build_ir(const program_t *prog, const ny_options *opt,
                  nyr_func_t *rt_main_out, nyr_func_t *funcs_out,
                  size_t *func_count, const char **func_names_out,
                  size_t max_funcs, char *err, size_t err_len) {
  if (!prog || !rt_main_out)
    return false;
  bool trace_stage_timing = ny_env_enabled("NYTRIX_TRACE_NYIR_EMIT_TIMING");
  ny_tick_t native_stage_start = trace_stage_timing ? ny_ticks_now() : 0;
#define NY_NATIVE_STAGE(label)                          \
  do {                                                  \
    ny_dbg_flush_scope();                               \
    if (ny_trace_enabled("NY_NATIVE_TRACE"))            \
      ny_trace_line("STAGE", "%s", label);              \
    if (ny_trace_enabled("NY_TRACE_PHASE_MEMORY")) {    \
      unsigned long long rss_kib = nyr_build_rss_kib(); \
      fprintf(stderr,                                   \
              "[resource] phase=native-nir.%s "         \
              "rss=%lluMiB\n",                          \
              label, rss_kib / 1024ULL);                \
      fflush(stderr);                                   \
    }                                                   \
  } while (0)
#define NY_NATIVE_STAGE_TIMED(label)                                          \
  do {                                                                        \
    NY_NATIVE_STAGE(label);                                                   \
    if (trace_stage_timing) {                                                 \
      ny_tick_t stage_end = ny_ticks_now();                                   \
      fprintf(stderr, "[nyir-build-timing] stage=%s elapsed=%.3f s\n", label, \
              ny_ticks_elapsed_sec(native_stage_start));                      \
      native_stage_start = stage_end;                                         \
    }                                                                         \
  } while (0)
  NY_NATIVE_STAGE_TIMED("begin");
  /* Live-reload dependency record of this build (lower/parts/hotdeps.h). */
  nyr_hot_reset_build_state();
  nyr_hotrec_free(g_nyr_hot_build_rec);
  g_nyr_hot_build_rec = funcs_out ? nyr_hotrec_new() : NULL;
  nyr_hot_dep_set_sink(g_nyr_hot_build_rec ? nyr_hot_dep_sink : NULL);
  /* Outside the function sweeps below, this thread builds the entry body. */
  (void)nyr_hot_dep_set_current("rt_main");
  /* Create the shared owner before building
   * either function/module index; every
   * later lowering helper observes this
   * immutable compilation snapshot.
   */
  nyr_builder_impl_t compilation_cache = {0};
  compilation_cache.prog = prog;
  compilation_cache.options = opt;
  compilation_cache.source_main_file = opt ? opt->input_file : NULL;
  if (!compilation_cache.source_main_file ||
      !*compilation_cache.source_main_file) {
    for (size_t i = 0; i < prog->body.len; ++i) {
      const stmt_t *stmt = prog->body.data[i];
      if (stmt && stmt->kind != NY_S_MODULE && stmt->tok.filename &&
          *stmt->tok.filename) {
        compilation_cache.source_main_file = stmt->tok.filename;
        break;
      }
    }
  }
  compilation_cache.cache_owner = &compilation_cache;
  compilation_cache.resolve_alias_stats_enabled =
      ny_trace_enabled("NYTRIX_TRACE_IMPORTS");
  compilation_cache.layout_stats_enabled =
      ny_trace_enabled("NYTRIX_TRACE_LAYOUTS");
  ny_native_fn_index_t *fn_index = ny_native_fn_index_for(&compilation_cache);
  if (!fn_index) {
    nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
    return false;
  }
  ny_native_fn_cache_build(fn_index, prog, opt);
  if (fn_index->build_failed) {
    nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
    nyr_builder_dispose(&compilation_cache);
    return false;
  }
  NY_NATIVE_STAGE_TIMED("function-cache");
  /* Only programs that can live-reload keep a dependency record. */
  if (g_nyr_hot_build_rec && !nyr_hot_should_record(fn_index)) {
    nyr_hot_dep_set_sink(NULL);
    nyr_hotrec_free(g_nyr_hot_build_rec);
    g_nyr_hot_build_rec = NULL;
  }
  nyr_strtab_clear();
  nyr_consttab_clear();
  nyr_globaltab_clear();
  for (size_t i = 0; i < prog->body.len; ++i)
    ny_native_register_const_defs(&compilation_cache, prog, prog->body.data[i],
                                  NULL, opt);
  NY_NATIVE_STAGE_TIMED("const-table");
  ny_native_profile_clear();
  int opt_level = opt ? opt->opt_level : 1;
  /*
   * Native tiers select real NYIR
   * optimization pipelines.  Previously the
   * tier name only changed the report label
   * and budgets, so cache entries and
   * emitted code were identical across
   * explicit tiers.
   */
  if (opt) {
    switch (opt->native_tier) {
    case NY_NATIVE_TIER_BASELINE:
      opt_level = 0;
      break;
    case NY_NATIVE_TIER_STENCIL:
      opt_level = 1;
      break;
    case NY_NATIVE_TIER_FAST:
      opt_level = 2;
      break;
    case NY_NATIVE_TIER_OPT:
      opt_level = 3;
      break;
    case NY_NATIVE_TIER_AUTO:
    case NY_NATIVE_TIER_LLVM:
    default:
      break;
    }
  }
  if (opt && opt->llvm_lto && opt_level < 3)
    opt_level = 3;
  nyr_set_cf_mem2reg_enabled(!opt || opt->native_enable_cf_mem2reg);
  nyr_set_pass_controls(opt ? opt->nyr_disable_pass : NULL,
                        opt ? opt->nyr_stop_after : NULL);
  nyr_set_verify_each_pass(opt && opt->nyr_ir_verify);
  nyr_set_rollback_on_verify_fail(opt && opt->nyr_rollback_on_verify_fail);
  nyr_set_mixed_disasm(opt && opt->mixed_disasm,
                       opt ? opt->mixed_disasm_filter : NULL);
  nyr_set_global_inst_cap(opt ? opt->nyr_global_inst_cap : 0);
  nyr_set_pass_growth_factor(opt ? opt->nyr_pass_growth_factor : 0.0);
  nyr_set_tv_seed(opt ? opt->native_tv_seed_trials : 0);
  ny_dbg_init_from_verbosity(opt ? opt->verbosity : 0);
  nyr_set_track_value(opt ? opt->nyr_track_value : -1);
  const bool parallel_build = nyr_build_parallel_enabled(opt);
  char profile_err[256] = {0};
  if (opt && opt->native_profile_use_path &&
      !ny_native_profile_load_path(opt->native_profile_use_path, profile_err,
                                   sizeof(profile_err))) {
    nyr_set_error(err, err_len, "native PGO: %s", profile_err);
    return false;
  }
  memset(rt_main_out, 0, sizeof(*rt_main_out));
  if (func_count)
    *func_count = 0;
  if (func_names_out)
    memset((void *)func_names_out, 0, max_funcs * sizeof(*func_names_out));

  /*
   * Build extern table from #include and
   * extern statements.
   */
  ny_extern_table_t externs;
  bool aapcs = opt && (opt->native_backend == NY_NATIVE_BACKEND_AARCH64 ||
                       opt->native_abi == NY_NATIVE_ABI_AAPCS);
  char extern_err[256] = {0};
  if (!nyr_build_extern_table(prog, &externs, aapcs, opt, extern_err,
                              sizeof(extern_err))) {
    nyr_set_error(err, err_len, "NYIR extern: %s", extern_err);
    ny_extern_table_free(&externs);
    ny_native_profile_clear();
    nyr_builder_dispose(&compilation_cache);
    return false;
  }
  NY_NATIVE_STAGE_TIMED("extern-table");

  /* All function and rt_main builders share
   * one owner for immutable lowering query
   * results. The owner is scoped to this
   * whole-program construction. */
  /*
   * Collect and build reachable non-extern
   * Nytrix functions found anywhere in the
   * program.  This lets rt_main call stdlib
   * helpers like key_down that live inside
   * module bodies without exceeding
   * max_funcs capacity.
   */
  const stmt_t **all_fns = NULL;
  size_t all_fn_count = 0;
  const char **func_names = NULL;
#ifndef _WIN32
  nyr_std_ir_cache_t std_ir = {0};
  bool use_std_ir = false;
  unsigned char *from_std_cache = NULL;
  unsigned char *is_std_save = NULL;
  size_t std_ir_hits = 0, std_ir_misses = 0;
#endif
  const char *hot_emit_env = getenv("NYTRIX_HOT_EMIT");
  const char *hot_only_env = getenv("NYTRIX_HOT_ONLY");
  bool hot_only_active = false;
  if (funcs_out && func_count && max_funcs > 0) {
    all_fns = calloc(max_funcs, sizeof(*all_fns));
    func_names = calloc(max_funcs, sizeof(*func_names));
    if (!all_fns || !func_names) {
      free(all_fns);
      free(func_names);
      nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
      ny_extern_table_free(&externs);
      ny_native_profile_clear();
      nyr_builder_dispose(&compilation_cache);
      return false;
    }
    if (hot_emit_env && *hot_emit_env && hot_only_env && *hot_only_env) {
      all_fn_count = nyr_hot_partial_select(prog, opt, &compilation_cache,
                                            hot_only_env, all_fns, max_funcs);
      if (all_fn_count > 0) {
        hot_only_active = true;
      } else {
        /* The caller rebuilds the whole program. */
        if (!g_nyr_hot_partial_abandoned)
          nyr_hot_abandon("nothing selected");
        if (nyr_hot_trace())
          fprintf(stderr, "[hot] whole-program build: %s\n",
                  g_nyr_hot_abandon_reason);
        free(all_fns);
        free(func_names);
        nyr_set_error(err, err_len, "hot partial build abandoned: %s",
                      g_nyr_hot_abandon_reason);
        ny_extern_table_free(&externs);
        ny_native_profile_clear();
        nyr_builder_dispose(&compilation_cache);
        nyr_hot_dep_set_sink(NULL);
        (void)nyr_hot_dep_set_current(NULL);
        return false;
      }
    }
    if (!hot_only_active)
      all_fn_count = ny_native_collect_reachable_fns(
          prog, opt, all_fns, max_funcs, &compilation_cache);
    if (all_fn_count == SIZE_MAX) {
      free(all_fns);
      free(func_names);
      nyr_set_error(err, err_len,
                    "native reachable function limit exceeded (%zu)",
                    max_funcs);
      ny_extern_table_free(&externs);
      ny_native_profile_clear();
      nyr_builder_dispose(&compilation_cache);
      return false;
    }
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE"))
      fprintf(stderr, "native reachable collection complete: %zu/%zu\n",
              all_fn_count, max_funcs);
    NY_NATIVE_STAGE_TIMED("reachable-functions");
    ny_type_pipeline_persist_native_reachable_facts(
        (program_t *)prog, all_fns, all_fn_count,
        all_fn_count && all_fns[0] ? all_fns[0]->tok.filename : NULL);
    /* Prewarm only functions that will be lowered. Scanning every function
     * in a bundled stdlib repeats the same AST walk for dead private helpers
     * and self-tests; module artifacts already have an export-rooted,
     * transitive function set from the collector above. */
    ny_native_fn_collector_t warm = {.prog = prog,
                                     .opt = opt,
                                     .shared_cache = &compilation_cache,
                                     .is_dynlist_prewarm = true,
                                     .dynlist_global_inits_cap = 32768};
    warm.dynlist_global_inits = calloc(warm.dynlist_global_inits_cap,
                                       sizeof(*warm.dynlist_global_inits));
    NY_NATIVE_STAGE_TIMED("dynamic-list-prewarm.begin");
    for (size_t i = 0; i < all_fn_count; ++i) {
      const stmt_t *fn = all_fns[i];
      if (!fn || fn->kind != NY_S_FUNC)
        continue;
      warm.query_scope = fn;
      for (size_t p = 0; p < fn->as.fn.params.len; ++p)
        ny_native_scan_expr_for_calls(fn->as.fn.params.data[p].def, &warm);
      ny_native_scan_stmt_for_calls(fn->as.fn.body, &warm);
    }
    if (!hot_only_active) {
      for (size_t i = 0; i < prog->body.len; ++i) {
        const stmt_t *stmt = prog->body.data[i];
        if (!stmt || stmt->kind == NY_S_FUNC || stmt->kind == NY_S_MODULE ||
            ny_native_stmt_is_stdlib(stmt))
          continue;
        warm.query_scope = stmt;
        ny_native_scan_stmt_for_calls(stmt, &warm);
      }
    }
    free(warm.dynlist_global_inits);
    ny_native_collector_free_extras(&warm);
    NY_NATIVE_STAGE_TIMED("dynamic-list-prewarm");
    if (ny_trace_enabled("NY_TRACE_NATIVE_REACHABLE")) {
      if (ny_dbg_json_enabled() || ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event("NATIVE_REACHABLE", "functions=%zu capacity=%zu",
                               all_fn_count, max_funcs);
      else {
        fprintf(stderr,
                "native reachable functions: "
                "%zu (capacity %zu)\n",
                all_fn_count, max_funcs);
        /* One wrapped flow of the reachable
         * names (wide, not tall). */
        if (ny_reach_flow[0]) {
          const char *p2 = ny_reach_flow;
          int flow_col = 2;
          fputs("  ", stderr);
          while (*p2) {
            if (flow_col >= 96 && *p2 == ' ') {
              fputc('\n', stderr);
              fputs("  ", stderr);
              flow_col = 2;
              p2++;
              continue;
            }
            fputc(*p2, stderr);
            flow_col++;
            p2++;
          }
          fputc('\n', stderr);
          ny_reach_flow[0] = '\0';
        }
      }
    }
    size_t count = 0;
    nyr_deferred_finalize_t *deferred =
        parallel_build && all_fn_count
            ? calloc(all_fn_count, sizeof(*deferred))
            : NULL;
    ny_native_target_info_t abi_target = {0};
    nyr_target_request_t abi_request = {0};
    bool have_abi_target = ny_options_target_request(opt, &abi_request) &&
                           nyr_target_info_init(&abi_target, &abi_request);
#ifndef _WIN32
    use_std_ir = nyr_std_cache_enabled_for(opt) && !hot_only_active &&
                 all_fn_count > 0;
    from_std_cache =
        use_std_ir ? calloc(all_fn_count, sizeof(*from_std_cache)) : NULL;
    is_std_save =
        use_std_ir ? calloc(all_fn_count, sizeof(*is_std_save)) : NULL;
    std_ir_hits = 0;
    std_ir_misses = 0;
    if (use_std_ir && from_std_cache && is_std_save) {
      char cdir[512];
      uint64_t std_key = nyr_std_cache_key_compute(prog, opt, opt_level);
      if (std_key) {
        nyr_std_cache_dir(cdir, sizeof(cdir));
        (void)nyr_std_ir_open(&std_ir, std_key, cdir);
      } else {
        use_std_ir = false;
      }
    } else {
      use_std_ir = false;
    }
    bool fork_lowered = nyr_fork_lower_functions(
        prog, (const stmt_t **)all_fns, all_fn_count, &externs, funcs_out,
        func_names, &count, deferred, opt_level, opt, &compilation_cache,
        use_std_ir ? &std_ir : NULL, use_std_ir ? from_std_cache : NULL,
        use_std_ir ? is_std_save : NULL, &std_ir_hits, &std_ir_misses);
    if (use_std_ir && fork_lowered)
      g_nyr_std_skip = from_std_cache;
    if (trace_stage_timing && use_std_ir)
      fprintf(stderr, "[std-ir-cache] fork=%d hits=%zu misses=%zu loaded=%zu\n",
              fork_lowered ? 1 : 0, std_ir_hits, std_ir_misses,
              std_ir.ent_count);
#else
    bool fork_lowered = nyr_fork_lower_functions(
        prog, (const stmt_t **)all_fns, all_fn_count, &externs, funcs_out,
        func_names, &count, deferred, opt_level, opt, &compilation_cache,
        NULL, NULL, NULL, NULL, NULL);
#endif
    const char *dbg_poolname_env = getenv("NYTRIX_DEBUG_POOLNAME");
    const char *ny_dump_fn_env = getenv("NY_DUMP_FN");
    const char *ny_list_fns_env = getenv("NY_LIST_FNS");
    ny_emitted_sym_set_t serial_sym_set = {0};
    if (!fork_lowered && all_fn_count)
      ny_emitted_sym_set_init(&serial_sym_set, all_fn_count);
    for (size_t i = 0; !fork_lowered && i < all_fn_count; ++i) {
      const stmt_t *s = all_fns[i];
      if (!s)
        continue;
      if (ny_dbg_is_enabled(NY_DBG_ABI) && s->kind == NY_S_FUNC) {
        const char *abi_name = s->as.fn.name ? s->as.fn.name : "<anonymous>";
        size_t gp_index = 0, fp_index = 0, ordinal = 0, stack_index = 0;
        for (size_t p = 0; p < s->as.fn.params.len; ++p) {
          const param_t *param = &s->as.fn.params.data[p];
          ny_sem_rep_t rep = param->semantic.resolved
                                 ? param->semantic.rep
                                 : ny_semantic_rep_for_type(param->type);
          char arg_name[192], detail[192];
          snprintf(arg_name, sizeof(arg_name), "%s arg#%zu %s", abi_name, p + 1,
                   param->name ? param->name : "?");
          nyr_scalar_class_t sc = ny_native_scalar_class_from_sem_rep(rep);
          bool is_fp = sc == NYIR_SCALAR_F32 || sc == NYIR_SCALAR_F64;
          const char *reg = NULL;
          char location[96] = {0}, abi_class[64];
          if (have_abi_target) {
            if (abi_target.abi == NY_NATIVE_ABI_WIN64) {
              size_t pos = ordinal++;
              if (pos < abi_target.gp_arg_reg_count &&
                  pos < abi_target.fp_arg_reg_count)
                reg = is_fp ? abi_target.fp_arg_regs[pos]
                            : abi_target.gp_arg_regs[pos];
              else if (pos >= 4)
                snprintf(location, sizeof(location), "STACK+%zu",
                         abi_target.shadow_space_bytes + (pos - 4) * 8);
            } else if (is_fp) {
              if (fp_index < abi_target.fp_arg_reg_count)
                reg = abi_target.fp_arg_regs[fp_index++];
              else
                snprintf(location, sizeof(location), "STACK+%zu",
                         stack_index++ * 8);
            } else {
              if (gp_index < abi_target.gp_arg_reg_count)
                reg = abi_target.gp_arg_regs[gp_index++];
              else
                snprintf(location, sizeof(location), "STACK+%zu",
                         stack_index++ * 8);
            }
          }
          if (reg)
            snprintf(location, sizeof(location), "%s", reg);
          else if (!location[0])
            snprintf(location, sizeof(location), "%s",
                     opt && opt->native_backend == NY_NATIVE_BACKEND_LLVM
                         ? "LLVM-managed"
                         : "target unavailable");
          snprintf(abi_class, sizeof(abi_class), "%s %s",
                   reg ? (is_fp ? "SSE" : "GPR")
                       : (have_abi_target ? "STACK" : "ABI"),
                   location);
          snprintf(detail, sizeof(detail),
                   "logical type=%s; value "
                   "class=%s; location=%s",
                   param->type ? param->type : "inferred",
                   nyr_scalar_class_name(sc), location);
          ny_dbg_abi_classify(arg_name, abi_class, detail);
        }
        char ret_name[192], ret_detail[192];
        snprintf(ret_name, sizeof(ret_name), "%s return", abi_name);
        snprintf(ret_detail, sizeof(ret_detail), "logical result type=%s",
                 s->as.fn.return_type ? s->as.fn.return_type : "inferred");
        nyr_scalar_class_t ret_class = ny_native_scalar_class_from_sem_rep(
            ny_semantic_rep_for_type(s->as.fn.return_type));
        bool ret_fp =
            ret_class == NYIR_SCALAR_F32 || ret_class == NYIR_SCALAR_F64;
        const char *ret_reg = NULL;
        if (have_abi_target) {
          if (abi_target.target == NY_NATIVE_TARGET_X86_64)
            ret_reg = ret_fp ? "%xmm0" : "%rax";
          else
            ret_reg = ret_fp ? abi_target.fp_arg_regs[0]
                             : abi_target.gp_arg_regs[0];
        }
        char ret_abi[64], ret_location[64];
        snprintf(ret_location, sizeof(ret_location), "%s",
                 ret_reg ? ret_reg
                 : opt && opt->native_backend == NY_NATIVE_BACKEND_LLVM
                     ? "LLVM-managed"
                     : "target unavailable");
        snprintf(ret_abi, sizeof(ret_abi), "%s %s", ret_fp ? "SSE" : "GPR",
                 ret_location);
        size_t detail_len = strlen(ret_detail);
        snprintf(ret_detail + detail_len, sizeof(ret_detail) - detail_len,
                 "; location=%s", ret_location);
        ny_dbg_abi_classify(ret_name, ret_abi, ret_detail);
      }
      char local_err[256] = {0};
      nyr_trace_function_boundary(i, all_fn_count, s, "begin");
      if (!nyr_build_function(prog, s, &externs, &funcs_out[count], local_err,
                              sizeof(local_err), opt_level, opt,
                              &compilation_cache,
                              deferred ? &deferred[count] : NULL)) {
        nyr_trace_function_boundary(i, all_fn_count, s, "failed");
        /*
         * Lowering failure: free
         * already-built functions.
         */
        for (size_t j = 0; j < count; ++j)
          nyr_ir_func_free(&funcs_out[j]);
        *func_count = 0;
        if (err && err_len > 0) {
          if (local_err[0])
            nyr_set_error(err, err_len, "%s", local_err);
          else
            nyr_set_error(
                err, err_len,
                "native NYIR lower: function '%s' failed without a diagnostic",
                s->as.fn.name ? s->as.fn.name : "<anonymous>");
        }
        if (!opt || (!opt->native_dump_ir_path && !opt->nyr_dump_bin_path)) {
          free(serial_sym_set.slots);
          free(deferred);
          free(all_fns);
          free(func_names);
          ny_native_profile_clear();
          nyr_builder_dispose(&compilation_cache);
          return false;
        }
      } else {
        nyr_trace_function_boundary(i, all_fn_count, s, "complete");
        const char *emitted_name = ny_native_emitted_fn_name(
            ny_native_fn_index_for(&compilation_cache), prog, opt, s);
        if (dbg_poolname_env && emitted_name &&
            (strstr(emitted_name, "zmod.value") ||
             strstr(emitted_name, "strip") ||
             strstr(emitted_name, "zmod.same"))) {
          const char *rawname = (s && s->kind == NY_S_FUNC && s->as.fn.name)
                                    ? s->as.fn.name
                                    : "(nonfunc)";
          fprintf(stderr, "poolname-dbg: emitted=[%s] rawfn=[%s]\n",
                  emitted_name, rawname);
        }
        /* Scope the debug channels to this
         * function: stdlib detail defers to
         * -vvvvvv while the IR is being
         * built, not just at emission. */
        ny_dbg_lower_fn(emitted_name);
        ny_dbg_scope_stdlib(ny_is_stdlib_tok(s->tok));
        func_names[count] =
            nyr_builder_own_string(&compilation_cache, emitted_name);
        if (!func_names[count]) {
          for (size_t j = 0; j <= count; ++j)
            nyr_ir_func_free(&funcs_out[j]);
          *func_count = 0;
          free(serial_sym_set.slots);
          free(deferred);
          free(all_fns);
          free(func_names);
          ny_native_profile_clear();
          ny_extern_table_free(&externs);
          nyr_builder_dispose(&compilation_cache);
          nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
          return false;
        }
        /*
         * A module function and an impl method can share one emitted symbol
         * (`core.str.len` from `module core.str` and from `impl str` in
         * `core`).  The object writer rejects duplicate definitions, so keep
         * the first definition; calls resolve by name and reach it.
         */
        bool duplicate_symbol = ny_emitted_sym_set_check_or_insert(
            &serial_sym_set, func_names, count);
        if (duplicate_symbol) {
          nyr_ir_func_free(&funcs_out[count]);
          func_names[count] = NULL;
          continue;
        }
        if (ny_dump_fn_env && func_names[count] &&
            strstr(func_names[count], ny_dump_fn_env))
          nyr_dump(stderr, &funcs_out[count], func_names[count]);
        if (ny_list_fns_env)
          fprintf(stderr, "[built] %s\n", func_names[count]);
        count++;
      }
    }
    free(serial_sym_set.slots);
    NY_NATIVE_STAGE_TIMED("function-lowering");
    if (deferred && count) {
      /* Lowering only verified each body; optimize them all concurrently. */
      char(*finalize_errors)[256] = calloc(count, sizeof(*finalize_errors));
      size_t *finalize_schedule =
          nyr_schedule_largest_first(funcs_out, NULL, count);
      nyr_parallel_finalize_ctx_t finalize_ctx = {.funcs = funcs_out,
                                                  .deferred = deferred,
                                                  .opt = opt,
                                                  .errors = finalize_errors,
                                                  .schedule = finalize_schedule};
      bool finalized =
          finalize_errors &&
          ny_parallel_for(count, nyr_func_range_work(funcs_out, count),
                          nyr_parallel_finalize_task, &finalize_ctx);
      free(finalize_schedule);
      if (!finalized) {
        size_t failed = 0;
        while (finalize_errors && failed < count && !finalize_errors[failed][0])
          ++failed;
        if (finalize_errors && failed < count)
          nyr_set_error(err, err_len, "%s", finalize_errors[failed]);
        else
          nyr_set_error(err, err_len, "native NYIR: optimization failed");
        free(finalize_errors);
        for (size_t j = 0; j < count; ++j)
          nyr_ir_func_free(&funcs_out[j]);
        *func_count = 0;
        free(deferred);
        free(all_fns);
        free(func_names);
        ny_native_profile_clear();
        ny_extern_table_free(&externs);
        nyr_builder_dispose(&compilation_cache);
        return false;
      }
      free(finalize_errors);
      NY_NATIVE_STAGE_TIMED("function-finalize-parallel");
    }
    free(deferred);
    *func_count = count;
    /* Calling convention of every lowered body, before any other body is
     * inlined into it. */
    if (g_nyr_hot_build_rec)
      for (size_t i = 0; i < count; ++i) {
        long k = func_names[i]
                     ? nyr_hotrec_intern(g_nyr_hot_build_rec, func_names[i])
                     : -1;
        if (k >= 0)
          g_nyr_hot_build_rec->fns[k].abi = nyr_hot_abi_hash(&funcs_out[i]);
      }
  }

  /*
   * Offer user functions as inlining
   * candidates for rt_main. Library
   * precompiles (--emit-module) keep every
   * body out-of-line: consumers inline at
   * use time, and holding all bodies for
   * cross-function inlining doubles peak
   * RSS on whole-stdlib bitcode (std.bc
   * retention path).
   */
  nyr_inline_callee_t *inline_callees = NULL;
  size_t inline_count = 0;
  bool early_rt_main_done = false;
  /* Always register inline callees so that @inline functions and other
   * candidates are available for the inliner and IPA optimizations
   * (constant propagation, raw_load/raw_store, etc.). The previous
   * want_inline gate disabled these when emit_module was set, which
   * blocked safe optimizations like raw_load/raw_store in fannkuch. */
  if (funcs_out && func_count && *func_count > 0) {
    inline_callees = calloc(*func_count, sizeof(*inline_callees));
    if (!inline_callees) {
      nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
      for (size_t j = 0; j < *func_count; ++j)
        nyr_ir_func_free(&funcs_out[j]);
      *func_count = 0;
      free(all_fns);
      free(func_names);
      ny_native_profile_clear();
      ny_extern_table_free(&externs);
      nyr_builder_dispose(&compilation_cache);
      return false;
    }
    /* A partial live-reload build orders its functions as the full build
     * treated them: inlined generally first, then optimised after inlining
     * only, then the rest; the first two form the bounded prefixes. */
    size_t hot_pre_count = *func_count, hot_post_count = *func_count;
    if (hot_only_active && *func_count == all_fn_count) {
      size_t w = 0;
      for (int tier = 0; tier < 3; ++tier) {
        for (size_t i = w; i < *func_count; ++i) {
          if (nyr_hot_partial_tier(func_names[i]) != tier)
            continue;
          if (i != w) {
            /* rotate i down to w, keeping the order of the rest */
            nyr_func_t fi = funcs_out[i];
            const char *ni = func_names[i];
            const stmt_t *si = all_fns[i];
            memmove(&funcs_out[w + 1], &funcs_out[w],
                    (i - w) * sizeof(*funcs_out));
            memmove(&func_names[w + 1], &func_names[w],
                    (i - w) * sizeof(*func_names));
            memmove(&all_fns[w + 1], &all_fns[w], (i - w) * sizeof(*all_fns));
            funcs_out[w] = fi;
            func_names[w] = ni;
            all_fns[w] = si;
          }
          ++w;
        }
        if (tier == 0)
          hot_pre_count = w;
        else if (tier == 1)
          hot_post_count = w;
      }
    }
    nyr_fn_attr_table_t fn_attrs;
    nyr_fn_attr_table_build(&fn_attrs, ny_native_fn_index_for(&compilation_cache),
                            prog, opt, (const stmt_t *const *)all_fns,
                            all_fn_count);
    for (size_t i = 0; i < *func_count; ++i) {
      if (!func_names[i])
        continue;
      unsigned attrs = nyr_fn_attr_lookup(&fn_attrs, func_names[i]);
      /* Keep explicit noinline contracts consistent with LLVM. In
       * particular, borrow-returning identity helpers carry semantic facts
       * on their call sites; replacing the call with its body would erase the
       * place where NYIR records those facts. */
      if (attrs & NYR_FN_ATTR_NOINLINE)
        continue;
      if (nyr_hot_frame_func(&funcs_out[i]))
        continue;
      /*
       * -O0 is the debugging level: a user function keeps its own body and
       * call sites, so breakpoints, stepping and stack frames land where the
       * source says. Explicit @inline functions and the standard library
       * still inline, as they would past the inlining work bound below.
       */
      if (opt_level <= 0 &&
          !(attrs & (NYR_FN_ATTR_INLINE | NYR_FN_ATTR_STDLIB)))
        continue;
      /*
       * Bodies with any-to-scalar decodes
       * (`rt_any_to_i64`/`rt_any_to_f64`)
       * are inline candidates like any
       * other.  The inliner substitutes the
       * call's own operand values for the
       * callee formals, so a cloned decode
       * consumes exactly the boundary state
       * a real call would have delivered —
       * boxed where the caller boxes for an
       * `any` formal, raw where the caller
       * passes the raw ABI.  Decodes were
       * formerly excluded here pending that
       * guarantee; operand-identity
       * substitution provides it.
       */
      inline_callees[inline_count].name = func_names[i];
      inline_callees[inline_count].func = &funcs_out[i];
      inline_callees[inline_count].force = (attrs & NYR_FN_ATTR_INLINE) != 0;
      inline_count++;
    }
    nyr_set_inline_callees(inline_callees, inline_count);
    nyr_set_symbol_reference_funcs(funcs_out, *func_count);
    /*
     * Bound cross-function inlining work without disabling it for the whole
     * program once stdlib loading pushes the function count over the limit.
     * User functions are lowered before their imported dependencies, so this
     * preserves a bounded prefix of the same order while keeping hot user
     * helpers eligible in large programs.
     */
    size_t inline_func_count = *func_count < 512 ? *func_count : 512;
    /* A partial live-reload build: the prefix of functions the full build
     * inlined generally (ordered first above). */
    if (hot_only_active)
      inline_func_count = hot_pre_count;
    else
      nyr_hot_note_targets(func_names, inline_func_count, true);
    if (ny_trace_enabled("NY_TRACE_LOWER") && ny_dbg_function_selected(NULL))
      if (ny_dbg_verbosity() >= 6)
        fprintf(stderr, "[build_nir] "
                        "mem2reg/cleanup sweep\n");
    /*
     * Clean and promote all raw function
     * bodies to SSA before offering them to
     * the inliner. This removes raw
     * parameter stores/loads so small leaf
     * functions like add(a, b) and mul(a,
     * b) become immediate inlining
     * candidates.
     */
    if (!parallel_build ||
        !ny_parallel_for(*func_count, nyr_func_range_work(funcs_out, *func_count),
                         nyr_parallel_cleanup_task, funcs_out))
      for (size_t i = 0; i < *func_count; ++i)
        (void)nyr_parallel_cleanup_task(i, funcs_out);
    NY_NATIVE_STAGE_TIMED("function-inline-cleanup");
    bool *inline_changed =
        inline_func_count ? calloc(inline_func_count, sizeof(*inline_changed))
                          : NULL;
    for (int pass = 0; pass < 3; ++pass) {
      if (ny_trace_enabled("NY_TRACE_LOWER") && ny_dbg_function_selected(NULL))
        if (ny_dbg_verbosity() >= 6)
          fprintf(stderr,
                  "[build_nir] "
                  "inline_small pass %d\n",
                  pass);
      bool pass_changed = false;
      for (size_t i = 0; i < inline_func_count; ++i) {
        if (g_nyr_std_skip && g_nyr_std_skip[i])
          continue;
        if (!funcs_out[i].has_symbol_calls)
          continue;
        size_t len_before = funcs_out[i].len;
        uint64_t fp_before = (uint64_t)len_before * UINT64_C(1099511628211);
        for (size_t k = 0; k < len_before; ++k)
          fp_before = (fp_before ^ (uint64_t)funcs_out[i].data[k].op ^
                       ((uint64_t)(uintptr_t)funcs_out[i].data[k].symbol << 8) ^
                       ((uint64_t)funcs_out[i].data[k].imm << 16)) *
                      UINT64_C(1099511628211);
        nyr_hot_calls_t hot_before;
        nyr_hot_calls_begin(&funcs_out[i], &hot_before);
        const char *hot_prev = nyr_hot_dep_set_current(func_names[i]);
        bool small_ok = nyr_inline_small(&funcs_out[i]);
        nyr_hot_dep_set_current(hot_prev);
        if (small_ok) {
          size_t len_after = funcs_out[i].len;
          uint64_t fp_after = (uint64_t)len_after * UINT64_C(1099511628211);
          for (size_t k = 0; k < len_after; ++k)
            fp_after =
                (fp_after ^ (uint64_t)funcs_out[i].data[k].op ^
                 ((uint64_t)(uintptr_t)funcs_out[i].data[k].symbol << 8) ^
                 ((uint64_t)funcs_out[i].data[k].imm << 16)) *
                UINT64_C(1099511628211);
          if (fp_after != fp_before) {
            pass_changed = true;
            if (inline_changed)
              inline_changed[i] = true;
            (void)nyr_mem2reg(&funcs_out[i]);
            (void)nyr_copy_prop(&funcs_out[i]);
            (void)nyr_dce(&funcs_out[i]);
            (void)nyr_compact(&funcs_out[i]);
            nyr_refresh_metadata(&funcs_out[i]);
          }
        }
        nyr_hot_calls_end(&funcs_out[i], func_names[i], &hot_before);
      }
      if (!pass_changed)
        break;
    }
    NY_NATIVE_STAGE_TIMED("function-small-inline");
    /*
     * Inline larger pure wrappers after
     * leaf calls are folded.  This second
     * sweep is what turns a call chain into
     * one direct arithmetic body; the
     * general inliner still enforces its
     * existing size, ABI, and CFG guards.
     */
    size_t gen_inline_done = 0;
    bool fast_compile_profile =
        opt_level <= 0 ||
        (opt && opt->opt_profile &&
         ny_opt_profile_kind_from_name(opt->opt_profile) ==
             NY_OPT_PROFILE_COMPILE);
    if (!fast_compile_profile &&
        parallel_build && inline_func_count > 1 && ny_dbg_verbosity() < 6 &&
        !ny_trace_enabled("NY_TRACE_LOWER")) {
      char gen_err[256] = {0};
      int gi = nyr_parallel_inline_sweep(
          funcs_out, *func_count, func_names, inline_func_count, inline_callees,
          inline_count, inline_changed, opt_level, opt, true, gen_err,
          sizeof(gen_err));
      if (gi < 0) {
        free(inline_changed);
        nyr_set_error(err, err_len, "%s", gen_err);
        for (size_t j = 0; j < *func_count; ++j)
          nyr_ir_func_free(&funcs_out[j]);
        *func_count = 0;
        nyr_set_inline_callees(NULL, 0);
        free(inline_callees);
        free(all_fns);
        free(func_names);
        ny_native_profile_clear();
        ny_extern_table_free(&externs);
        nyr_builder_dispose(&compilation_cache);
        return false;
      }
      if (gi > 0)
        gen_inline_done = inline_func_count;
    }
    for (size_t i = gen_inline_done; i < inline_func_count; ++i) {
      if (g_nyr_std_skip && g_nyr_std_skip[i])
        continue;
      const char *trace_fn =
          func_names && func_names[i] ? func_names[i] : "<anonymous>";
      bool trace_context = ny_dbg_verbosity() >= 6;
      if (trace_context)
        ny_dbg_enter_context(trace_fn);
      if (ny_trace_enabled("NY_TRACE_LOWER") &&
          ny_dbg_function_selected(trace_fn))
        if (ny_dbg_verbosity() >= 6 && getenv("NYTRIX_VERBOSE_RAW"))
          fprintf(stderr,
                  "[build_nir] "
                  "inline_general fn %zu\n",
                  i);
      size_t len_before = funcs_out[i].len;
      int nv_before = funcs_out[i].next_value;
      nyr_hot_calls_t hot_before;
      nyr_hot_calls_begin(&funcs_out[i], &hot_before);
      const char *hot_prev = nyr_hot_dep_set_current(func_names[i]);
      bool inline_ok = nyr_inline_general(&funcs_out[i]);
      nyr_hot_dep_set_current(hot_prev);
      nyr_hot_calls_end(&funcs_out[i], func_names[i], &hot_before);
      if (trace_context)
        ny_dbg_exit_context(trace_fn);
      if (inline_ok) {
        if (funcs_out[i].len != len_before ||
            funcs_out[i].next_value != nv_before) {
          if (inline_changed)
            inline_changed[i] = true;
          nyr_refresh_metadata(&funcs_out[i]);
        }
        continue;
      }
      free(inline_changed);
      for (size_t j = 0; j < *func_count; ++j)
        nyr_ir_func_free(&funcs_out[j]);
      *func_count = 0;
      nyr_set_inline_callees(NULL, 0);
      free(inline_callees);
      free(all_fns);
      free(func_names);
      ny_native_profile_clear();
      ny_extern_table_free(&externs);
      nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
      nyr_builder_dispose(&compilation_cache);
      return false;
    }
    NY_NATIVE_STAGE_TIMED("function-general-inline");
    /*
     * Reachability prune before the expensive post-inline optimization
     * pipeline. Lower rt_main first so its direct call graph is known,
     * then drop collected functions that rt_main never references. This
     * avoids running O3 over hundreds of unused stdlib wrappers.
     */
    if (hot_only_active && hot_post_count > inline_func_count) {
      /* As after the full build's prune: the post-inline optimisation also
       * takes the functions past the pre-prune prefix. */
      bool *grown = calloc(hot_post_count, sizeof(*grown));
      if (grown) {
        for (size_t i = 0; i < hot_post_count; ++i)
          grown[i] = i < inline_func_count
                         ? (inline_changed ? inline_changed[i] : false)
                         : true;
        free(inline_changed);
        inline_changed = grown;
        inline_func_count = hot_post_count;
      }
    }
    size_t old_count_before_early = *func_count;
    size_t old_inline_func_count = inline_func_count;
    if (!hot_only_active && !nyr_prune_keep_all(opt) &&
        !getenv("NYTRIX_NO_EARLY_DEAD_FN_PRUNE") &&
        old_count_before_early > 0) {
      unsigned char *early_keep =
          calloc(old_count_before_early, sizeof(*early_keep));
      if (early_keep) {
        if (ny_trace_enabled("NY_TRACE_LOWER"))
          ny_trace_line("LOWER", "building rt_main");
        if (!nyr_build_rt_main(prog, rt_main_out, &externs, err, err_len,
                               opt_level, opt, &compilation_cache, funcs_out,
                               *func_count)) {
          free(early_keep);
          free(inline_changed);
          for (size_t j = 0; j < *func_count; ++j)
            nyr_ir_func_free(&funcs_out[j]);
          *func_count = 0;
          nyr_set_inline_callees(NULL, 0);
          free(inline_callees);
          free(all_fns);
          free(func_names);
          ny_native_profile_clear();
          ny_extern_table_free(&externs);
          nyr_builder_dispose(&compilation_cache);
          return false;
        }
        early_rt_main_done = true;
        NY_NATIVE_STAGE_TIMED("early-rt-main-lowering");
        nyr_prune_unreachable_funcs(opt, rt_main_out, funcs_out, func_names,
                                    func_count, trace_stage_timing, early_keep);
        size_t new_count = *func_count;
        size_t new_inline_count = 0;
        size_t new_inline_func_count = new_count < 512 ? new_count : 512;
        bool *new_inline_changed =
            new_inline_func_count
                ? calloc(new_inline_func_count, sizeof(*new_inline_changed))
                : NULL;
        size_t kept_idx = 0;
        for (size_t i = 0; i < old_count_before_early; ++i) {
          if (!early_keep[i])
            continue;
#ifndef _WIN32
          if (from_std_cache)
            from_std_cache[kept_idx] = from_std_cache[i];
          if (is_std_save)
            is_std_save[kept_idx] = is_std_save[i];
#endif
          const char *name = func_names[kept_idx];
          bool eligible = name != NULL;
          unsigned attrs = nyr_fn_attr_lookup(&fn_attrs, name);
          bool force = (attrs & NYR_FN_ATTR_INLINE) != 0;
          if (attrs & NYR_FN_ATTR_NOINLINE)
            eligible = false;
          if (nyr_hot_frame_func(&funcs_out[kept_idx]))
            eligible = false;
          if (opt_level <= 0 && !force && !(attrs & NYR_FN_ATTR_STDLIB))
            eligible = false;
          if (eligible) {
            inline_callees[new_inline_count].name = name;
            inline_callees[new_inline_count].func = &funcs_out[kept_idx];
            inline_callees[new_inline_count].force = force;
            if (new_inline_changed && new_inline_count < new_inline_func_count)
              new_inline_changed[new_inline_count] =
                  (i < old_inline_func_count && inline_changed)
                      ? inline_changed[i]
                      : (i >= old_inline_func_count ? true : false);
            new_inline_count++;
          }
          kept_idx++;
        }
        free(inline_changed);
        inline_changed = new_inline_changed;
        inline_func_count = new_inline_func_count;
        inline_count = new_inline_count;
        nyr_set_inline_callees(inline_callees, inline_count);
        nyr_set_symbol_reference_funcs(funcs_out, *func_count);
        free(early_keep);
        NY_NATIVE_STAGE_TIMED("early-dead-fn-prune");
      }
    }
    nyr_fn_attr_table_free(&fn_attrs);
    /*
     * Bounded post-prune full-program inline sweep (B2): runs ONLY on
     * reachable functions after early-dead-fn-prune, 1 round, cloning only
     * forced/@inline, small (<= 48), or pure leaf (<= 112) callees so peak
     * RAM stays low while lifting the 512-fn cap for hot helpers like
     * bvh.read_f/low/high, vector.vdot/vscale, and meshopt._quad_add.
     */
    if (!fast_compile_profile && opt_level >= 2 &&
        (hot_only_active ? nyr_hot_partial_sweep() : *func_count > 512) &&
        !ny_env_enabled("NYTRIX_NO_FULL_INLINE_SWEEP")) {
      if (!hot_only_active)
        nyr_hot_note_sweep();
      unsigned char *full_changed = calloc(*func_count, sizeof(*full_changed));
      nyr_inline_callee_t *small_callees =
          inline_count ? calloc(inline_count, sizeof(*small_callees)) : NULL;
      nyr_func_t *small_clones =
          inline_count ? calloc(inline_count, sizeof(*small_clones)) : NULL;
      if (full_changed && small_callees && small_clones) {
        size_t *small_indices =
            inline_count ? malloc(inline_count * sizeof(*small_indices)) : NULL;
        unsigned char *small_ok =
            inline_count ? calloc(inline_count, sizeof(*small_ok)) : NULL;
        size_t small_cand = 0;
        for (size_t r = 0; r < inline_count; ++r) {
          const nyr_func_t *cf = inline_callees[r].func;
          if (!cf || cf->len == 0)
            continue;
          bool keep_callee = inline_callees[r].force || cf->len <= 48 ||
                             (!cf->has_symbol_calls && cf->len <= 112);
          if (!keep_callee)
            continue;
          if (small_indices)
            small_indices[small_cand] = r;
          small_cand++;
        }
        size_t small_count = 0;
        bool clone_prof = getenv("NYTRIX_PROFILE_NATIVE_STAGES") != NULL;
        ny_tick_t clone_t0 = clone_prof ? ny_ticks_now() : 0;
        if (small_cand && small_indices && small_ok) {
          nyr_parallel_small_clone_ctx_t cctx = {
              inline_callees, small_indices, small_callees, small_clones,
              small_ok};
          if (!parallel_build || small_cand < 64 ||
              !ny_parallel_for(small_cand, small_cand * 16,
                               nyr_parallel_small_clone_task, &cctx)) {
            for (size_t k = 0; k < small_cand; ++k)
              (void)nyr_parallel_small_clone_task(k, &cctx);
          }
          for (size_t k = 0; k < small_cand; ++k) {
            if (!small_ok[k])
              continue;
            if (small_count != k) {
              small_clones[small_count] = small_clones[k];
              small_callees[small_count] = small_callees[k];
              small_callees[small_count].func = &small_clones[small_count];
            }
            small_count++;
          }
        }
        free(small_ok);
        free(small_indices);
        double clone_s = clone_prof ? ny_ticks_elapsed_sec(clone_t0) : 0.0;
        ny_tick_t inline_t0 = clone_prof ? ny_ticks_now() : 0;
        if (small_count > 0) {
          size_t *small_sched =
              parallel_build ? nyr_schedule_largest_first(funcs_out, NULL, *func_count)
                             : NULL;
          nyr_set_inline_callees(small_callees, small_count);
          nyr_parallel_small_inline_ctx_t sctx = {funcs_out, full_changed,
                                                 func_names, small_sched};
          if (!parallel_build ||
              !ny_parallel_for(*func_count,
                               nyr_func_range_work(funcs_out, *func_count),
                               nyr_parallel_small_inline_task, &sctx)) {
            for (size_t i = 0; i < *func_count; ++i)
              (void)nyr_parallel_small_inline_task(i, &sctx);
          }
          free(small_sched);
          nyr_set_inline_callees(NULL, 0);
          for (size_t r = 0; r < small_count; ++r)
            nyr_ir_func_free(&small_clones[r]);
          double inline_s = clone_prof ? ny_ticks_elapsed_sec(inline_t0) : 0.0;
          ny_tick_t post_t0 = clone_prof ? ny_ticks_now() : 0;
          bool any_changed = false;
          for (size_t i = 0; i < *func_count; ++i) {
            if (full_changed[i]) {
              any_changed = true;
              if (inline_changed && i < inline_func_count)
                inline_changed[i] = true;
            }
          }
          if (any_changed) {
            size_t *post_sched =
                parallel_build
                    ? nyr_schedule_largest_first(funcs_out, NULL, *func_count)
                    : NULL;
            size_t skip_post_prefix =
                (parallel_build && inline_func_count > 1) ? inline_func_count
                                                          : 0;
            nyr_parallel_post_small_opt_ctx_t octx = {
                funcs_out, full_changed, opt_level, opt, post_sched,
                skip_post_prefix};
            if (!parallel_build ||
                !ny_parallel_for(*func_count,
                                 nyr_func_range_work(funcs_out, *func_count),
                                 nyr_parallel_post_small_opt_task, &octx)) {
              for (size_t i = 0; i < *func_count; ++i)
                (void)nyr_parallel_post_small_opt_task(i, &octx);
            }
            free(post_sched);
          }
          if (clone_prof)
            fprintf(stderr,
                    "[native-stage] full-small-inline clone=%.4fs inline=%.4fs "
                    "post=%.4fs small=%zu\n",
                    clone_s, inline_s, ny_ticks_elapsed_sec(post_t0),
                    small_count);
          nyr_set_inline_callees(inline_callees, inline_count);
        }
      }
      free(small_clones);
      free(small_callees);
      free(full_changed);
      NY_NATIVE_STAGE_TIMED("function-full-small-inline");
    }
    /*
     * Function bodies were initially
     * finalized before the callee registry
     * was available, so post-build inlining
     * can expose new loops, bounds checks,
     * scalar-replacement opportunities, and
     * vectorizable arithmetic after the
     * original O2 pipeline has already run.
     * Re-run the normal optimizer now while
     * the monomorphic callee table is live.
     * This makes optimization ordering
     * intentional instead of leaving
     * inlined wrapper bodies in a
     * half-optimized state when rt_main
     * later clones them into hot loops.
     */
    if (!hot_only_active)
      nyr_hot_note_targets(func_names, inline_func_count, false);
    size_t post_inline_done = 0;
    if (!fast_compile_profile && parallel_build && inline_func_count > 1) {
      static _Atomic int no_post_prune = -1;
      if (no_post_prune < 0) {
        const char *env = getenv("NYTRIX_NO_POST_INLINE_EDGE_PRUNE");
        no_post_prune = env && *env && strcmp(env, "0") != 0;
      }
      nyr_inline_callee_t *post_callees = NULL;
      const nyr_inline_callee_t *sweep_callees = inline_callees;
      size_t sweep_callee_count = inline_count;
      if (!no_post_prune && inline_callees && inline_count > 0) {
        post_callees = malloc(inline_count * sizeof(*post_callees));
        if (post_callees) {
          size_t pn = 0;
          for (size_t r = 0; r < inline_count; ++r) {
            if (inline_callees[r].force ||
                (inline_callees[r].func && inline_callees[r].func->len <= 192))
              post_callees[pn++] = inline_callees[r];
          }
          if (pn < inline_count) {
            sweep_callees = post_callees;
            sweep_callee_count = pn;
            nyr_set_inline_callees(sweep_callees, sweep_callee_count);
          }
        }
      }
      char post_err[256] = {0};
      int post = nyr_parallel_inline_sweep(
          funcs_out, *func_count, func_names, inline_func_count, sweep_callees,
          sweep_callee_count, inline_changed, opt_level, opt, false, post_err,
          sizeof(post_err));
      if (sweep_callees != inline_callees)
        nyr_set_inline_callees(inline_callees, inline_count);
      free(post_callees);
      if (post < 0) {
        free(inline_changed);
        nyr_set_error(err, err_len, "%s", post_err);
        for (size_t j = 0; j < *func_count; ++j)
          nyr_ir_func_free(&funcs_out[j]);
        *func_count = 0;
        nyr_set_inline_callees(NULL, 0);
        free(inline_callees);
        free(all_fns);
        free(func_names);
        ny_native_profile_clear();
        ny_extern_table_free(&externs);
        nyr_builder_dispose(&compilation_cache);
        return false;
      }
      if (post > 0)
        post_inline_done = inline_func_count;
    }
    free(inline_changed);
    const char *dump_fn_env = getenv("NY_DUMP_FN");
    for (size_t i = post_inline_done; i < inline_func_count; ++i) {
      if (g_nyr_std_skip && g_nyr_std_skip[i])
        continue;
      if (ny_trace_enabled("NY_TRACE_LOWER") &&
          ny_dbg_function_selected(func_names && func_names[i] ? func_names[i]
                                                               : "<anonymous>"))
        if (ny_dbg_verbosity() >= 6 && getenv("NYTRIX_VERBOSE_RAW"))
          fprintf(stderr,
                  "[build_nir] post-inline "
                  "optimize fn %zu\n",
                  i);
      char class_err[256] = {0};
      if (!nyr_resolve_local_store_classes(&funcs_out[i], class_err,
                                           sizeof(class_err))) {
        nyr_set_error(err, err_len, "%s", class_err);
        for (size_t j = 0; j < *func_count; ++j)
          nyr_ir_func_free(&funcs_out[j]);
        *func_count = 0;
        nyr_set_inline_callees(NULL, 0);
        free(inline_callees);
        free(all_fns);
        free(func_names);
        ny_native_profile_clear();
        ny_extern_table_free(&externs);
        nyr_builder_dispose(&compilation_cache);
        return false;
      }
      const char *trace_fn =
          func_names && func_names[i] ? func_names[i] : "<anonymous>";
      /* Scope the optimization-pass detail
       * to this function: stdlib defers to
       * -vvvvvv here too, not only at build
       * time. */
      ny_dbg_lower_fn(trace_fn);
      ny_dbg_scope_stdlib(strchr(trace_fn, '.') != NULL);
      bool trace_context = ny_dbg_is_enabled(NY_DBG_PASS);
      if (trace_context)
        ny_dbg_enter_context(trace_fn);
      /* Stdlib functions defer their
       * per-pass IR dumps to -vvvvvv: the
       * raw dump sink is the direct-fprintf
       * channel the tier gates can't see.
       */
      bool fn_suppressed = ny_dbg_suppressed_by_scope();
      bool function_selected = ny_dbg_function_selected(trace_fn);
      nyr_hot_calls_t hot_before;
      nyr_hot_calls_begin(&funcs_out[i], &hot_before);
      const char *hot_prev = nyr_hot_dep_set_current(func_names[i]);
      nyr_opt_stats_t function_stats = {0};
      bool opt_ok = false;
      if (opt && opt->nyr_ir_verify) {
        opt_ok = nyr_optimize_debug_with_options(
            &funcs_out[i],
            (fn_suppressed || !function_selected) ? NULL : stderr,
            &function_stats, opt_level, nyr_stmt_ir_opt_options(opt));
      } else if (opt && opt->nyr_pass_stats) {
        opt_ok = nyr_optimize_with_stats_options(&funcs_out[i], &function_stats,
                                                 opt_level,
                                                 nyr_stmt_ir_opt_options(opt));
      } else {
        opt_ok = nyr_ir_optimize_with_options(&funcs_out[i], opt_level,
                                              nyr_stmt_ir_opt_options(opt));
      }
      if (opt_ok && opt_level >= 2) {
        size_t before_self_peel = funcs_out[i].len;
        int before_self_values = funcs_out[i].next_value;
        if (!nyr_inline_self_recursive(&funcs_out[i], trace_fn)) {
          nyr_set_error(
              err, err_len,
              "native NYIR: self-recursive peel failed verification");
          opt_ok = false;
        } else if (funcs_out[i].len != before_self_peel ||
                   funcs_out[i].next_value != before_self_values) {
          if (!nyr_ir_verify(&funcs_out[i], err, err_len)) {
            nyr_set_error(
                err, err_len,
                "native NYIR: self-recursive peel failed verification");
            opt_ok = false;
          } else {
            opt_ok = nyr_optimize_with_stats_options(
                &funcs_out[i], NULL, opt_level, nyr_stmt_ir_opt_options(opt));
          }
        }
      }
      if (opt_ok && opt_level >= 2) {
        size_t before_tail_calls = funcs_out[i].len;
        if (!nyr_tail_call(&funcs_out[i], trace_fn)) {
          nyr_set_error(
              err, err_len,
              "native NYIR: recursive-call rewrite failed verification");
          opt_ok = false;
        } else if (funcs_out[i].len != before_tail_calls) {
          if (!nyr_ir_verify(&funcs_out[i], err, err_len)) {
            nyr_set_error(
                err, err_len,
                "native NYIR: recursive-call rewrite failed verification");
            opt_ok = false;
          } else {
            opt_ok = nyr_optimize_with_stats_options(
                &funcs_out[i], NULL, opt_level, nyr_stmt_ir_opt_options(opt));
          }
        }
      }
      /* Zero-information filter: a run
       * where nothing changed prints at
       * -vvvvvv; at -vvvvv only functions
       * whose NYIR actually moved report.
       */
      bool stats_changed =
          function_stats.before_insts != function_stats.after_insts;
      if (opt_ok && opt && opt->nyr_pass_stats && !opt->nyr_ir_verify &&
          (ny_dbg_verbosity() >= 6 || stats_changed) && function_selected)
        nyr_dump_stats(stderr, &function_stats);
      if (opt_ok && dump_fn_env && strstr(trace_fn, dump_fn_env))
        nyr_dump(stderr, &funcs_out[i],
                 "optimized function "
                 "before inline");
      if (trace_context)
        ny_dbg_exit_context(trace_fn);
      nyr_hot_dep_set_current(hot_prev);
      nyr_hot_calls_end(&funcs_out[i], func_names[i], &hot_before);
      if (opt_ok && !nyr_verify_constant_time(&funcs_out[i], err, err_len))
        opt_ok = false;
      if (opt_ok) {
        nyr_refresh_metadata(&funcs_out[i]);
        continue;
      }
      if (dump_fn_env && strstr(trace_fn, dump_fn_env))
        nyr_dump(stderr, &funcs_out[i],
                 "failed function after "
                 "NYIR optimize");
      char failed_name[256];
      snprintf(failed_name, sizeof(failed_name), "%s", trace_fn);
      for (size_t j = 0; j < *func_count; ++j)
        nyr_ir_func_free(&funcs_out[j]);
      *func_count = 0;
      nyr_set_inline_callees(NULL, 0);
      free(inline_callees);
      free(all_fns);
      free(func_names);
      ny_native_profile_clear();
      ny_extern_table_free(&externs);
      if (!err || !err[0])
        nyr_set_error(err, err_len,
                      "native NYIR optimization failed "
                      "in '%s'",
                      failed_name);
      nyr_builder_dispose(&compilation_cache);
      return false;
    }
    NY_NATIVE_STAGE_TIMED("function-post-inline-opt");
  }

  /*
   * Bodies are now final (dead allocations,
   * stores, and wrappers have been
   * eliminated), so their observable effect
   * sets are trustworthy.  Infer them and
   * tag user-function calls so LICM can
   * hoist provably pure calls (recursive
   * helpers included) out of rt_main's hot
   * loops. Skipped for library precompiles
   * (--emit-module): no rt_main hot loop
   * exists and the fixed-point over
   * thousands of stdlib bodies dominates
   * time/RSS.
   */
  unsigned *call_effect_summaries = NULL;
  ny_native_call_effect_index_t call_effect_index = {0};
  bool want_effects = funcs_out && func_count && *func_count > 0 &&
                      (!opt || !opt->emit_module || !*opt->emit_module);
  if (want_effects) {
    call_effect_summaries = calloc(*func_count, sizeof(*call_effect_summaries));
    if (!call_effect_summaries) {
      nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
      for (size_t j = 0; j < *func_count; ++j)
        nyr_ir_func_free(&funcs_out[j]);
      *func_count = 0;
      nyr_set_inline_callees(NULL, 0);
      free(inline_callees);
      free(all_fns);
      free(func_names);
      ny_native_profile_clear();
      ny_extern_table_free(&externs);
      nyr_builder_dispose(&compilation_cache);
      return false;
    }
    (void)ny_native_call_effect_index_build(&call_effect_index, func_names,
                                            *func_count);
    nyr_compute_call_effects(funcs_out, func_names, *func_count,
                             &call_effect_index, call_effect_summaries);
    if (g_nyr_hot_build_rec)
      for (size_t i = 0; i < *func_count; ++i) {
        long k = func_names[i]
                     ? nyr_hotrec_intern(g_nyr_hot_build_rec, func_names[i])
                     : -1;
        if (k >= 0) {
          g_nyr_hot_build_rec->fns[k].eff_known = true;
          g_nyr_hot_build_rec->fns[k].eff = call_effect_summaries[i];
        }
      }
    /*
     * Tag inside the collected bodies too:
     * any call inlined from them into
     * rt_main later keeps its trusted
     * effect summary.
     */
    NY_NATIVE_STAGE_TIMED("call-effect-summaries");
    nyr_parallel_effect_patch_ctx_t patch_ctx = {
        .funcs = funcs_out,
        .names = func_names,
        .count = *func_count,
        .index = &call_effect_index,
        .summaries = call_effect_summaries};
    if (!parallel_build ||
        !ny_parallel_for(*func_count, nyr_func_range_work(funcs_out, *func_count),
                         nyr_parallel_effect_patch_task, &patch_ctx))
      for (size_t i = 0; i < *func_count; ++i)
        (void)nyr_parallel_effect_patch_task(i, &patch_ctx);
  }

  NY_NATIVE_STAGE_TIMED("call-effect-inference");
  /*
   * Build rt_main with extern table.  When
   * requested, run the VM/native result
   * oracle after every optimization pass on
   * rt_main so any pass-level bug is caught
   * before final codegen.
   */
  ny_native_oracle_ctx_t oracle_ctx = {opt, rt_main_out, funcs_out,
                                       (const char **)func_names,
                                       func_count ? *func_count : 0};
  if (ny_trace_enabled("NY_TRACE_LOWER"))
    ny_trace_line("LOWER", "building rt_main");
  if (opt && opt->native_oracle_per_pass && funcs_out && func_count)
    nyr_set_per_pass_oracle(true, ny_native_per_pass_oracle_cb, &oracle_ctx);
  bool ok = true;
  if (hot_only_active) {
    ok = nyr_build_hot_dummy_main(rt_main_out);
    early_rt_main_done = true;
    NY_NATIVE_STAGE_TIMED("rt-main-hot-stub");
  } else if (!early_rt_main_done) {
    ok = nyr_build_rt_main(prog, rt_main_out, &externs, err, err_len,
                           opt_level, opt, &compilation_cache, funcs_out,
                           func_count ? *func_count : 0);
    NY_NATIVE_STAGE_TIMED("rt-main-lowering");
  }
  /*
   * Tag rt_main's direct calls to pure user
   * functions before the first optimization
   * pass, so loop-invariant pure calls
   * (e.g. tree_count(4)) are hoisted by
   * LICM instead of re-executed every
   * iteration.
   */
  if (ok && call_effect_summaries && func_count && *func_count > 0)
    nyr_patch_call_effects(rt_main_out, func_names, *func_count,
                           &call_effect_index, call_effect_summaries);
  if (ok && call_effect_summaries && ny_env_enabled("NYTRIX_WARN_WORKER_ALLOC"))
    nyr_warn_worker_allocs(rt_main_out, funcs_out, func_names, *func_count,
                           &call_effect_index);
  if (ok && !nyr_promote_private_entry_globals(rt_main_out)) {
    nyr_set_error(err, err_len,
                  "failed to localize private entry "
                  "globals");
    ok = false;
  }
  /* Expose induction and reduction
   * recurrences before the root optimizer's
   * early memory-aware vectorization pass.
   * Entry-only globals just localized above
   * are now ordinary private slots, so
   * immediate promotion is safe. */
  if (ok && !nyr_mem2reg(rt_main_out)) {
    nyr_set_error(err, err_len,
                  "failed to promote private entry "
                  "locals");
    ok = false;
  }
  NY_NATIVE_STAGE_TIMED("rt-main-initial-prepare");
  /* `NY_DUMP_FN=rt_main` also covers the
   * synthesized entry function.  It is the
   * most important body for source-only
   * repros, but historically the filter was
   * applied only to collected user
   * functions. */
  const char *dump_fn = getenv("NY_DUMP_FN");
  bool dump_rt_main = dump_fn && strstr("rt_main", dump_fn) != NULL;
  if (ok && dump_rt_main)
    nyr_dump(stderr, rt_main_out, "rt_main before registry optimize");
  uint64_t rt_main_registry_opt_fingerprint = 0;
  bool rt_main_registry_opt_fingerprint_valid = false;
  /*
   * Run the full optimization pipeline on
   * rt_main to enable vectorization, loop
   * optimizations, and other transforms
   * before inlining.
   */
  if (ok) {
    bool trace_context = ny_dbg_is_enabled(NY_DBG_PASS);
    if (trace_context)
      ny_dbg_enter_context("rt_main registry optimize");
    nyr_opt_stats_t rt_main_stats = {0};
    bool function_selected = ny_dbg_function_selected("rt_main");
    if (opt && opt->nyr_ir_verify) {
      ok = nyr_optimize_debug_with_options(
          rt_main_out, function_selected ? stderr : NULL, &rt_main_stats,
          opt_level, nyr_stmt_ir_opt_options(opt));
    } else if (opt && opt->nyr_pass_stats) {
      ok = nyr_optimize_with_stats_options(
          rt_main_out, &rt_main_stats, opt_level, nyr_stmt_ir_opt_options(opt));
    } else {
      ok = nyr_ir_optimize_with_options(rt_main_out, opt_level,
                                        nyr_stmt_ir_opt_options(opt));
    }
    if (ok) {
      rt_main_registry_opt_fingerprint = nyr_debug_fingerprint(rt_main_out);
      rt_main_registry_opt_fingerprint_valid = true;
    }
    if (ok && opt && opt->nyr_pass_stats && !opt->nyr_ir_verify &&
        (ny_dbg_verbosity() >= 6 ||
         rt_main_stats.before_insts != rt_main_stats.after_insts) &&
        function_selected)
      nyr_dump_stats(stderr, &rt_main_stats);
    if (ok && dump_rt_main)
      nyr_dump(stderr, rt_main_out,
               "rt_main after registry "
               "optimize");
    if (trace_context)
      ny_dbg_exit_context("rt_main registry optimize");
  }
  NY_NATIVE_STAGE_TIMED("rt-main-first-opt");
  /*
   * The general inliner deliberately
   * rejects callees that still carry local
   * stores.  The small pure-body splice can
   * remap those private slots safely, so
   * give rt_main the same leaf-wrapper
   * sweep already used for collected user
   * functions.  This is the hot call-chain
   * path: it removes the rt_main -> wrapper
   * call without changing the externally
   * visible ABI.
   */
  if (ok && inline_count > 0) {
    (void)nyr_inline_small(rt_main_out);
    (void)nyr_copy_prop(rt_main_out);
    (void)nyr_dce(rt_main_out);
    nyr_refresh_metadata(rt_main_out);
    if (dump_rt_main)
      nyr_dump(stderr, rt_main_out,
               "rt_main after "
               "leaf-wrapper inline");
    NY_NATIVE_STAGE_TIMED("rt-main-small-inline");
    if (dump_rt_main)
      nyr_dump(stderr, rt_main_out,
               "rt_main before "
               "post-inline optimize");
    char class_err[256] = {0};
    if (!nyr_resolve_local_store_classes(rt_main_out, class_err,
                                         sizeof(class_err))) {
      nyr_set_error(err, err_len, "%s", class_err);
      ok = false;
    }
    nyr_refresh_metadata(rt_main_out);
    bool needs_post_inline_opt =
        !rt_main_registry_opt_fingerprint_valid ||
        nyr_debug_fingerprint(rt_main_out) !=
            rt_main_registry_opt_fingerprint;
    nyr_opt_stats_t post_inline_stats = {0};
    bool optimized = ok && !needs_post_inline_opt;
    bool function_selected = ny_dbg_function_selected("rt_main");
    bool trace_context = ny_dbg_is_enabled(NY_DBG_PASS);
    if (trace_context && needs_post_inline_opt)
      ny_dbg_enter_context("rt_main post-inline optimize");
    if (ok && needs_post_inline_opt && opt && opt->nyr_ir_verify) {
      optimized = nyr_optimize_debug_with_options(
          rt_main_out, function_selected ? stderr : NULL, &post_inline_stats,
          opt_level, nyr_stmt_ir_opt_options(opt));
    } else if (ok && needs_post_inline_opt && opt && opt->nyr_pass_stats) {
      optimized = nyr_optimize_with_stats_options(rt_main_out,
                                                  &post_inline_stats, opt_level,
                                                  nyr_stmt_ir_opt_options(opt));
    } else if (ok && needs_post_inline_opt) {
      optimized = nyr_ir_optimize_with_options(rt_main_out, opt_level,
                                               nyr_stmt_ir_opt_options(opt));
    }
    if (optimized && opt && opt->nyr_pass_stats && !opt->nyr_ir_verify &&
        (ny_dbg_verbosity() >= 6 ||
         post_inline_stats.before_insts != post_inline_stats.after_insts) &&
        function_selected)
      nyr_dump_stats(stderr, &post_inline_stats);
    if (trace_context && needs_post_inline_opt)
      ny_dbg_exit_context("rt_main post-inline optimize");
    if (!optimized) {
      if (dump_rt_main)
        nyr_dump(stderr, rt_main_out,
                 "rt_main post-inline "
                 "optimization failed");
      nyr_set_error(err, err_len,
                    "native NYIR: post-inline "
                    "rt_main optimization failed");
      ok = false;
    } else {
      nyr_refresh_metadata(rt_main_out);
      if (dump_rt_main)
        nyr_dump(stderr, rt_main_out,
                 needs_post_inline_opt
                     ? "rt_main after post-inline optimize"
                     : "rt_main unchanged; skipped post-inline optimize");
    }
  }
  NY_NATIVE_STAGE_TIMED("rt-main-post-inline-opt");
  if (ok && !hot_only_active) {
    if (!early_rt_main_done) {
      g_nyr_std_skip = NULL;
      nyr_prune_unreachable_funcs(opt, rt_main_out, funcs_out, func_names,
                                  func_count, trace_stage_timing, NULL);
    }
    if (!nyr_prune_unreferenced_entry_global_stores(
            prog, rt_main_out, funcs_out, func_count ? *func_count : 0)) {
      nyr_set_error(err, err_len,
                    "failed to prune dead private entry global initializers");
      ok = false;
    }
  }
  NY_NATIVE_STAGE_TIMED("dead-fn-prune");
  if (ok && opt_level >= 1) {
    if (funcs_out && *func_count > 0) {
      if (!parallel_build ||
          !ny_parallel_for(*func_count,
                           nyr_func_range_work(funcs_out, *func_count),
                           nyr_parallel_temp_recycle_task, funcs_out)) {
        for (size_t i = 0; i < *func_count; ++i)
          (void)nyr_parallel_temp_recycle_task(i, funcs_out);
      }
    }
    if (rt_main_out && nyr_temp_recycle(rt_main_out))
      nyr_refresh_metadata(rt_main_out);
    /* Free lists that never leave their function (passes/mem/local_free.c);
     * the summary lets callers free lists that callees return fresh. */
    /* Bare builds link no runtime, so there is no rt_free_local. */
    bool lf_enabled = !(opt && opt->runtime_mode == NY_RUNTIME_MODE_BARE);
    if (hot_only_active)
      nyr_local_free_set_external(nyr_hot_lf_external);
    nyr_local_free_ctx_t *lf_ctx =
        (lf_enabled && funcs_out && *func_count > 0)
            ? nyr_local_free_ctx_build(
                  funcs_out, func_names, *func_count,
                  parallel_build ? nyr_local_free_par : NULL,
                  &(nyr_local_free_par_ctx_t){funcs_out, *func_count})
            : NULL;
    if (lf_enabled && funcs_out && *func_count > 0) {
      nyr_parallel_local_free_ctx_t lf_task = {funcs_out, lf_ctx};
      if (!parallel_build ||
          !ny_parallel_for(*func_count,
                           nyr_func_range_work(funcs_out, *func_count),
                           nyr_parallel_local_free_task, &lf_task)) {
        for (size_t i = 0; i < *func_count; ++i)
          (void)nyr_parallel_local_free_task(i, &lf_task);
      }
    }
    if (lf_enabled && rt_main_out && nyr_local_free(rt_main_out, lf_ctx))
      nyr_refresh_metadata(rt_main_out);
    if (g_nyr_hot_build_rec && lf_ctx)
      for (size_t i = 0; i < *func_count; ++i) {
        long k = func_names[i]
                     ? nyr_hotrec_intern(g_nyr_hot_build_rec, func_names[i])
                     : -1;
        if (k >= 0)
          (void)nyr_local_free_ctx_facts(
              lf_ctx, func_names[i], &g_nyr_hot_build_rec->fns[k].fresh,
              &g_nyr_hot_build_rec->fns[k].borrow,
              &g_nyr_hot_build_rec->fns[k].passthrough);
      }
    nyr_local_free_set_external(NULL);
    nyr_local_free_ctx_free(lf_ctx);
  }
  NY_NATIVE_STAGE_TIMED("temp-recycle");
  /* Keep the pass oracle installed through
   * rt_main's registry and post-inline
   * optimization pipelines. Disabling it
   * immediately after initial lowering
   * silently skipped the two pipelines
   * where most entry-function rewrites run.
   */
  nyr_set_per_pass_oracle(false, NULL, NULL);
  nyr_set_inline_callees(NULL, 0);
  free(inline_callees);
  nyr_set_tv_seed(0);
  if (ok)
    nyr_specialize_recursive_calls(rt_main_out, funcs_out, func_names,
                                    func_count, max_funcs, opt_level, opt);

  /*
   * Inlining passes (including mem2reg) may
   * have introduced PHIs in user functions
   * and rt_main.  For backends that don't
   * preserve PHIs (i386, portable, etc.),
   * eliminate them now before codegen.
   */
  if (!nyr_get_preserve_phis()) {
    for (size_t i = 0; funcs_out && i < *func_count; ++i) {
      if (!nyr_phi_elim(&funcs_out[i]) || nyr_has_phi(&funcs_out[i])) {
        if (err && err_len > 0 && err[0] == '\0')
          snprintf(err, err_len,
                   "native NYIR: phi "
                   "elimination could not "
                   "lower PHI in %s",
                   func_names && func_names[i] ? func_names[i] : "unknown_fn");
        ok = false;
        break;
      }
      nyr_refresh_metadata(&funcs_out[i]);
    }
    if (ok && rt_main_out) {
      if (!nyr_phi_elim(rt_main_out) || nyr_has_phi(rt_main_out)) {
        if (err && err_len > 0 && err[0] == '\0')
          snprintf(err, err_len,
                   "native NYIR: phi "
                   "elimination could not "
                   "lower PHI in rt_main");
        ok = false;
      }
      nyr_refresh_metadata(rt_main_out);
    }
  }

  /* PHI elimination runs after the normal
   * optimizer/verifier pipeline and may
   * introduce local stores whose
   * scalar-class metadata is not carried
   * from the incoming edge. Restore the
   * agreed slot facts at the shared build
   * boundary so every backend sees the same
   * final ABI classes. */
  if (ok && funcs_out && *func_count > 0) {
    if (!parallel_build ||
        !ny_parallel_for(*func_count, nyr_func_range_work(funcs_out, *func_count),
                         nyr_parallel_reconcile_classes_task, funcs_out)) {
      for (size_t i = 0; i < *func_count; ++i)
        nyr_reconcile_local_scalar_classes(&funcs_out[i]);
    }
  }
  if (ok && rt_main_out)
    nyr_reconcile_local_scalar_classes(rt_main_out);

  /* Function bodies may change again during
   * cross-function inlining and class
   * reconciliation. The earlier dump alone
   * is not the encoder input. */
  const char *final_dump_fn = getenv("NY_DUMP_FN");
  for (size_t i = 0; ok && final_dump_fn && funcs_out && i < *func_count; ++i) {
    if (!func_names[i] || !strstr(func_names[i], final_dump_fn))
      continue;
    char dump_name[384];
    snprintf(dump_name, sizeof(dump_name), "%s final NYIR", func_names[i]);
    nyr_dump(stderr, &funcs_out[i], dump_name);
  }

  if (ok && funcs_out && func_count) {
    if (hot_only_active &&
        !nyr_hot_partial_finish(funcs_out, func_names, func_count)) {
      for (size_t j = 0; j < *func_count; ++j)
        nyr_ir_func_free(&funcs_out[j]);
      *func_count = 0;
      g_nyr_hot_partial_active = false;
      if (nyr_hot_trace())
        fprintf(stderr,
                g_nyr_hot_retry ? "[hot] partial build stopped: %s\n"
                                : "[hot] whole-program build: %s\n",
                g_nyr_hot_abandon_reason);
      nyr_set_error(err, err_len, "hot partial build abandoned: %s",
                    g_nyr_hot_abandon_reason);
      ok = false;
    }
    if (ok)
      nyr_hot_record_final(funcs_out, func_names, *func_count,
                           hot_only_active ? NULL : rt_main_out);
  } else if (hot_only_active) {
    g_nyr_hot_partial_active = false;
    nyr_hot_abandon("partial build failed: %s", err && *err ? err : "?");
  }
  nyr_hot_dep_set_sink(NULL);
  (void)nyr_hot_dep_set_current(NULL);
  free(call_effect_summaries);
  free(call_effect_index.entries);
  free(call_effect_index.slots);
  /* The temporary compilation owner goes
   * away on return. Keep the public
   * function-name views with their NYIR
   * bodies, which callers free together. */
  if (func_names_out) {
    for (size_t i = 0; funcs_out && i < *func_count; ++i) {
      func_names_out[i] =
          nyr_func_own_symbol_copy(&funcs_out[i], func_names[i]);
      if (!func_names_out[i]) {
        for (size_t j = 0; j < *func_count; ++j)
          nyr_ir_func_free(&funcs_out[j]);
        *func_count = 0;
        nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
        ok = false;
        break;
      }
    }
  }
  ny_extern_table_free(&externs);
  ny_native_profile_clear();
#ifndef _WIN32
  g_nyr_std_skip = NULL;
  if (use_std_ir && ok && funcs_out && func_count && *func_count > 0 &&
      std_ir_misses > 0) {
    ny_tick_t save_t0 = trace_stage_timing ? ny_ticks_now() : 0;
    nyr_std_ir_save(&std_ir, funcs_out, func_names, is_std_save, from_std_cache,
                    *func_count);
    if (trace_stage_timing)
      fprintf(stderr, "[std-ir-cache] save elapsed=%.3f s\n",
              ny_ticks_elapsed_sec(save_t0));
  }
  nyr_std_ir_close(&std_ir);
  free(from_std_cache);
  free(is_std_save);
#endif
  free(all_fns);
  free(func_names);
  nyr_builder_dispose(&compilation_cache);
#undef NY_NATIVE_STAGE_TIMED
  return ok;
}

bool nyr_dump_function(FILE *out, const program_t *prog, const stmt_t *fn,
                       char *err, size_t err_len, const ny_options *opt) {
  if (!fn || fn->kind != NY_S_FUNC)
    return true;
  nyr_set_cf_mem2reg_enabled(!opt || opt->native_enable_cf_mem2reg);
  nyr_set_pass_controls(opt ? opt->nyr_disable_pass : NULL,
                        opt ? opt->nyr_stop_after : NULL);
  nyr_set_verify_each_pass(opt && opt->nyr_ir_verify);
  nyr_set_rollback_on_verify_fail(opt && opt->nyr_rollback_on_verify_fail);
  nyr_set_tv_seed(opt ? opt->native_tv_seed_trials : 0);
  ny_dbg_init_from_verbosity(opt ? opt->verbosity : 0);
  nyr_set_track_value(opt ? opt->nyr_track_value : -1);
  nyr_builder_impl_t b = {.type_inc_epoch = nyr_next_builder_epoch(),
                          .last_value = -1,
                          .err = err,
                          .err_len = err_len,
                          .prog = prog,
                          .options = opt,
                          .cache_owner = &b,
                          .current_fn_name = fn->as.fn.name,
                          .source_file = fn->tok.filename,
                          .module_name = NULL,
                          .opt_level = opt ? opt->opt_level : 1};
  ny_native_fn_index_t *fn_index = ny_native_fn_index_for(&b);
  if (!fn_index) {
    nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
    nyr_builder_dispose(&b);
    return false;
  }
  ny_native_fn_cache_build(fn_index, prog, opt);
  if (fn_index->build_failed) {
    nyr_set_error(err, err_len, NY_NATIVE_ALLOC_FAIL);
    nyr_builder_dispose(&b);
    return false;
  }
  b.module_name = ny_native_fn_module(fn_index, prog, fn);
  b.return_type = fn ? fn->as.fn.return_type : NULL;
  b.return_any =
      (fn->as.fn.return_type &&
       ny_native_type_name_is_any(fn->as.fn.return_type)) ||
      (fn->as.fn.return_semantic.resolved &&
       fn->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC &&
       ny_sem_rep_coherent_with_type(fn->as.fn.return_type,
                                     NY_SEM_REP_TAGGED_DYNAMIC)) ||
      (!fn->as.fn.return_type && fn->as.fn.return_semantic.resolved &&
       fn->as.fn.return_semantic.rep == NY_SEM_REP_TAGGED_DYNAMIC);
  if (ny_native_type_name_is_f64(fn->as.fn.return_type) ||
      nyr_rep_for_type(&b, fn->as.fn.return_type) == NY_SEM_REP_F64 ||
      (!fn->as.fn.return_type && fn->as.fn.return_semantic.resolved &&
       fn->as.fn.return_semantic.rep == NY_SEM_REP_F64 && !b.return_any))
    b.return_class = NYIR_SCALAR_F64;
  else if (ny_native_type_name_is_f32(fn->as.fn.return_type) ||
           nyr_rep_for_type(&b, fn->as.fn.return_type) == NY_SEM_REP_F32 ||
           (!fn->as.fn.return_type && fn->as.fn.return_semantic.resolved &&
            fn->as.fn.return_semantic.rep == NY_SEM_REP_F32 && !b.return_any))
    b.return_class = NYIR_SCALAR_F32;
  else if (!b.return_any && fn->as.fn.return_type &&
           ny_type_is_bigint(fn->as.fn.return_type))
    b.return_class = NYIR_SCALAR_I64_TAGGED;
  if (!nyr_set_param_types(&b, fn)) {
    nyr_ir_func_free(&b.nyir);
    nyr_builder_dispose(&b);
    return false;
  }
  for (size_t i = 0; i < fn->as.fn.params.len; ++i) {
    const char *param_name = fn->as.fn.params.data[i].name;
    if (param_name && strcmp(param_name, "_") == 0)
      continue;
    const ny_expr_semantic_t *sem = &fn->as.fn.params.data[i].semantic;
    bool try_dynamic = nyr_param_is_try_dynamic(&b, fn, i);
    bool dynamic_sequence =
        !try_dynamic && nyr_param_uses_dynamic_sequence_abi(fn, i);
    ny_sem_rep_t effective_rep =
        try_dynamic
            ? NY_SEM_REP_TAGGED_DYNAMIC
            : (fn->as.fn.params.data[i].type &&
                       strstr(fn->as.fn.params.data[i].type, "fnptr")
                   ? NY_SEM_REP_CLOSURE
                   : (fn->as.fn.params.data[i].type &&
                              *fn->as.fn.params.data[i].type &&
                              strcmp(fn->as.fn.params.data[i].type, "set") !=
                                  0 &&
                              (nyr_find_refine_in_prog(
                                   &b, b.prog, fn->as.fn.params.data[i].type) ||
                               nyr_find_impl_type(
                                   &b, fn->as.fn.params.data[i].type))
                          ? nyr_rep_for_type(&b, fn->as.fn.params.data[i].type)
                          : (sem->resolved ? sem->rep
                                           : NY_SEM_REP_UNRESOLVED)));
    bool is_list =
        !try_dynamic && !dynamic_sequence &&
        (ny_native_type_name_is_list(fn->as.fn.params.data[i].type) ||
         nyr_param_is_inferred_list(fn, i) ||
         (!fn->as.fn.params.data[i].type &&
          effective_rep == NY_SEM_REP_TYPED_BUFFER) ||
         (fn->as.fn.is_variadic && i == fn->as.fn.params.len - 1));
    bool is_str = !try_dynamic &&
                  (ny_native_type_name_is_str(fn->as.fn.params.data[i].type) ||
                   (!fn->as.fn.params.data[i].type &&
                    effective_rep == NY_SEM_REP_STRING));
    bool is_f64 =
        ny_native_type_name_is_f64(fn->as.fn.params.data[i].type) ||
        (!try_dynamic && !fn->as.fn.params.data[i].type && sem->resolved &&
         sem->rep == NY_SEM_REP_F64) ||
        (!try_dynamic && sem->resolved && sem->rep == NY_SEM_REP_F64 &&
         ny_sem_rep_coherent_with_type(fn->as.fn.params.data[i].type,
                                       NY_SEM_REP_F64));
    bool is_f32 =
        ny_native_type_name_is_f32(fn->as.fn.params.data[i].type) ||
        (!try_dynamic && !fn->as.fn.params.data[i].type && sem->resolved &&
         sem->rep == NY_SEM_REP_F32) ||
        (!try_dynamic && sem->resolved && sem->rep == NY_SEM_REP_F32 &&
         ny_sem_rep_coherent_with_type(fn->as.fn.params.data[i].type,
                                       NY_SEM_REP_F32));
    bool is_bigint = !try_dynamic && fn->as.fn.params.data[i].type &&
                     ny_type_is_bigint(fn->as.fn.params.data[i].type);
    bool is_any = try_dynamic || dynamic_sequence ||
                  ny_native_type_name_is_any(fn->as.fn.params.data[i].type) ||
                  (!fn->as.fn.params.data[i].type && !is_list && !is_str &&
                   !is_f64 && !is_f32 && effective_rep != NY_SEM_REP_RAW_INT);
    nyr_local_t *param = nyr_bind_local_typed(
        &b, fn->as.fn.params.data[i].name, is_f64, is_f32,
        fn->as.fn.params.data[i].type &&
            strcmp(fn->as.fn.params.data[i].type, "str") == 0);
    if (!param) {
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      return false;
    }
    param->semantic_rep = is_any ? NY_SEM_REP_TAGGED_DYNAMIC : effective_rep;
    param->semantic_ownership = sem->ownership;
    param->alias_class = sem->alias_class;
    param->semantic_mutable = sem->mutable_value;
    /* Keep the local representation
     * identical to the ABI assembled by
     * nyr_set_param_types above.  An
     * unannotated scalar whose HM type is
     * still unresolved is a dynamic value
     * at the function boundary; treating
     * its local as raw while reserving the
     * extra value/tag slots lets the body
     * consume the first metadata word as an
     * integer. */
    param->is_any = try_dynamic || dynamic_sequence ||
                    ny_native_type_name_is_any(fn->as.fn.params.data[i].type) ||
                    (!fn->as.fn.params.data[i].type && !is_list && !is_str &&
                     !is_f64 && !is_f32 && effective_rep != NY_SEM_REP_RAW_INT);
    param->type_name = fn->as.fn.params.data[i].type;
    param->is_bigint = is_bigint;
    param->is_dict =
        (!is_bigint && fn->as.fn.params.data[i].type &&
         !ny_native_type_name_is_any(fn->as.fn.params.data[i].type) &&
         (sem->resolved && effective_rep == NY_SEM_REP_OBJECT)) ||
        (fn->as.fn.params.data[i].type &&
         (strcmp(fn->as.fn.params.data[i].type, "dict") == 0 ||
          ny_type_vector_dimension(fn->as.fn.params.data[i].type) > 0));
    param->is_list =
        !try_dynamic && !dynamic_sequence &&
        ((sem->resolved && sem->rep == NY_SEM_REP_TYPED_BUFFER) ||
         ny_native_type_name_is_list(fn->as.fn.params.data[i].type) ||
         nyr_param_is_inferred_list(fn, i) ||
         (fn->as.fn.is_variadic && i == fn->as.fn.params.len - 1));
    param->is_dyn_list =
        param->is_list &&
        ((fn->as.fn.is_variadic && i + 1 == fn->as.fn.params.len) ||
         ny_native_type_name_is_dyn_list(fn->as.fn.params.data[i].type) ||
         nyr_function_param_is_dyn_list(b.cache_owner, b.prog, fn, i));
    if (param->is_list)
      param->list_len_slot = b.next_local_slot++;
    else if (param->is_cstr || param->is_any) {
      param->dyn_str_len_slot = b.next_local_slot++;
      param->dyn_tag_slot = b.next_local_slot++;
    }
    param->fin_bound =
        ny_native_resolve_fin_bound(&b, fn->as.fn.params.data[i].type);
  }
  b.current_fn_name = fn->as.fn.name;
  bool ok = nyr_lower_stmt(&b, fn->as.fn.body);
  bool has_implicit_tail =
      fn->as.fn.body && (fn->as.fn.body->kind == NY_S_EXPR ||
                         (fn->as.fn.body->kind == NY_S_BLOCK &&
                          fn->as.fn.body->as.block.body.len > 0 &&
                          fn->as.fn.body->as.block.body
                                  .data[fn->as.fn.body->as.block.body.len - 1]
                                  ->kind == NY_S_EXPR));
  if (ok && !b.emitted_return && !has_implicit_tail &&
      !nyr_stmt_has_return(fn->as.fn.body) &&
      !nyr_stmt_has_control_flow(fn->as.fn.body)) {
    const char *rt = fn->as.fn.return_type;
    const char *dot = rt ? strrchr(rt, '.') : NULL;
    const char *base = dot ? dot + 1 : rt;
    if (base && *base && strcmp(base, "void") != 0 &&
        strcmp(base, "any") != 0 && strcmp(base, "nil") != 0) {
      if (strcmp(base, "dict") == 0) {
        ok = nyr_fail(&b,
                      "function '%s' falls off the end without returning a %s "
                      "value (hint: a trailing '{}' parses as an empty block; "
                      "use dict() for an empty dict)",
                      fn->as.fn.name ? fn->as.fn.name : "<fn>", base);
      } else {
        ok = nyr_fail(&b,
                      "function '%s' falls off the end "
                      "without returning a %s value",
                      fn->as.fn.name ? fn->as.fn.name : "<fn>", base);
      }
    }
  }
  if (ok && !b.emitted_return) {
    /*
     * Capture the implicit return value
     * before defer bodies run: defer
     * statements lower as expression
     * statements and would clobber
     * last_value.
     */
    int ret = b.last_value >= 0 ? b.last_value : nyr_emit_const(&b, 0);
    ok = ret >= 0 && nyr_emit_defers(&b, 0);
    if (ok)
      ok = nyr_emit_ret(&b, ret);
  }
  if (ok)
    ok = nyr_opt_dump(out, &b, fn->as.fn.name ? fn->as.fn.name : "<fn>", opt);
  nyr_ir_func_free(&b.nyir);
  nyr_builder_dispose(&b);
  return ok;
}

bool nyr_dump_rt_main(FILE *out, const program_t *prog, char *err,
                      size_t err_len, const ny_options *opt) {
  nyr_set_cf_mem2reg_enabled(!opt || opt->native_enable_cf_mem2reg);
  nyr_set_pass_controls(opt ? opt->nyr_disable_pass : NULL,
                        opt ? opt->nyr_stop_after : NULL);
  nyr_set_verify_each_pass(opt && opt->nyr_ir_verify);
  nyr_set_rollback_on_verify_fail(opt && opt->nyr_rollback_on_verify_fail);
  nyr_set_mixed_disasm(opt && opt->mixed_disasm,
                       opt ? opt->mixed_disasm_filter : NULL);
  nyr_set_global_inst_cap(opt ? opt->nyr_global_inst_cap : 0);
  nyr_set_pass_growth_factor(opt ? opt->nyr_pass_growth_factor : 0.0);
  nyr_set_tv_seed(opt ? opt->native_tv_seed_trials : 0);
  ny_dbg_init_from_verbosity(opt ? opt->verbosity : 0);
  nyr_set_track_value(opt ? opt->nyr_track_value : -1);
  ny_extern_table_t externs;
  bool aapcs = opt && (opt->native_backend == NY_NATIVE_BACKEND_AARCH64 ||
                       opt->native_abi == NY_NATIVE_ABI_AAPCS);
  if (!nyr_build_extern_table(prog, &externs, aapcs, opt, err, err_len)) {
    ny_extern_table_free(&externs);
    return false;
  }
  nyr_builder_impl_t b = {.type_inc_epoch = nyr_next_builder_epoch(),
                          .last_value = -1,
                          .err = err,
                          .err_len = err_len,
                          .externs = &externs,
                          .prog = prog,
                          .options = opt,
                          .profile_name = "rt_main",
                          .current_fn_name = "rt_main",
                          .opt_level = opt ? opt->opt_level : 1};
  for (size_t i = 0; prog && i < prog->body.len; ++i) {
    if (!nyr_lower_stmt(&b, prog->body.data[i])) {
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      ny_extern_table_free(&externs);
      return false;
    }
    if (b.emitted_return)
      break;
  }
  if (!b.emitted_return) {
    if (b.last_value < 0) {
      b.last_value = nyr_emit_const(&b, 0);
      if (b.last_value < 0) {
        nyr_ir_func_free(&b.nyir);
        nyr_builder_dispose(&b);
        ny_extern_table_free(&externs);
        return false;
      }
    }
    if (!nyr_emit_ret(&b, b.last_value)) {
      nyr_ir_func_free(&b.nyir);
      nyr_builder_dispose(&b);
      ny_extern_table_free(&externs);
      return false;
    }
  }
  bool ok = nyr_opt_dump(out, &b, "rt_main", opt);
  nyr_ir_func_free(&b.nyir);
  nyr_builder_dispose(&b);
  ny_extern_table_free(&externs);
  NY_NATIVE_STAGE("done");
#undef NY_NATIVE_STAGE
  return ok;
}

size_t nyr_local_count(const nyr_func_t *f);
bool nyr_ensure_parent_dir_for_path(const char *path);

static bool nyr_write_u16le(FILE *out, uint16_t value) {
  unsigned char bytes[2] = {(unsigned char)value, (unsigned char)(value >> 8)};
  return fwrite(bytes, 1, sizeof(bytes), out) == sizeof(bytes);
}

static bool nyr_write_u32le(FILE *out, uint32_t value) {
  unsigned char bytes[4] = {(unsigned char)value, (unsigned char)(value >> 8),
                            (unsigned char)(value >> 16),
                            (unsigned char)(value >> 24)};
  return fwrite(bytes, 1, sizeof(bytes), out) == sizeof(bytes);
}

static bool nyr_write_binary_blob(FILE *out, const nyr_func_t *nyir,
                                  const char *name, char *err, size_t err_len) {
  FILE *tmp = tmpfile();
  if (!tmp)
    return nyr_set_error(err, err_len,
                         "native NYIR bundle: failed "
                         "to create temporary blob"),
           false;
  bool ok = nyr_dump_binary(tmp, nyir, name);
  long bytes =
      ok && fflush(tmp) == 0 && fseek(tmp, 0, SEEK_END) == 0 ? ftell(tmp) : -1;
  if (!ok || bytes < 0 || (unsigned long)bytes > UINT32_MAX ||
      fseek(tmp, 0, SEEK_SET) != 0 || !nyr_write_u32le(out, (uint32_t)bytes)) {
    fclose(tmp);
    return nyr_set_error(err, err_len,
                         "native NYIR bundle: failed "
                         "to encode %s",
                         name),
           false;
  }
  unsigned char buffer[4096];
  size_t left = (size_t)bytes;
  while (left > 0) {
    size_t want = left < sizeof(buffer) ? left : sizeof(buffer);
    size_t got = fread(buffer, 1, want, tmp);
    if (got != want || fwrite(buffer, 1, got, out) != got) {
      fclose(tmp);
      return nyr_set_error(err, err_len,
                           "native NYIR bundle: "
                           "failed to write %s",
                           name),
             false;
    }
    left -= got;
  }
  fclose(tmp);
  return true;
}

bool nyr_dump_program_binary(FILE *out, const program_t *prog,
                             const ny_options *opt, char *err, size_t err_len) {
  if (!out || !prog)
    return nyr_set_error(err, err_len,
                         "native NYIR bundle: "
                         "missing program output"),
           false;
  enum { NYR_BUNDLE_VERSION = 2 };
  nyr_func_t rt_main = {0};
  /*
   * The builder lowers every reachable function, library code included, so
   * the program's own top-level function count is not an upper bound.
   */
  size_t capacity = NYR_BUNDLE_MAX_FUNCS;
  nyr_func_t *funcs = calloc(capacity, sizeof(*funcs));
  const char **names = calloc(capacity, sizeof(*names));
  if (!funcs || !names) {
    free(funcs);
    free(names);
    return nyr_set_error(err, err_len, NY_NATIVE_BUNDLE_OOM), false;
  }
  size_t count = 0;
  bool ok = nyr_build_ir(prog, opt, &rt_main, funcs, &count, names, capacity,
                         err, err_len);
  if (!ok)
    goto done;
  if (fwrite("NYIP", 1, 4, out) != 4 ||
      !nyr_write_u16le(out, NYR_BUNDLE_VERSION) || !nyr_write_u16le(out, 0) ||
      !nyr_write_u32le(out, (uint32_t)(count + 1)) ||
      !nyr_write_binary_blob(out, &rt_main, "rt_main", err, err_len)) {
    ok = false;
    goto done;
  }
  for (size_t i = 0; i < count; ++i)
    if (!nyr_write_binary_blob(out, &funcs[i], names[i], err, err_len)) {
      ok = false;
      goto done;
    }
  ok = nyr_native_data_write(out, err, err_len);
done:
  nyr_ir_func_free(&rt_main);
  for (size_t i = 0; i < count; ++i)
    nyr_ir_func_free(&funcs[i]);
  free(funcs);
  free(names);
  return ok;
}

bool nyr_write_ir_metadata_report(const program_t *prog, const ny_options *opt,
                                  char *err, size_t err_len) {
  if (!opt || !opt->nyr_metadata_report)
    return true;
  FILE *out = stderr;
  if (opt->nyr_metadata_report_path && opt->nyr_metadata_report_path[0]) {
    nyr_ensure_parent_dir_for_path(opt->nyr_metadata_report_path);
    out = fopen(opt->nyr_metadata_report_path, "wb");
    if (!out) {
      nyr_set_error(err, err_len,
                    "native NYIR metadata: failed to "
                    "open %s: %s",
                    opt->nyr_metadata_report_path, strerror(errno));
      return false;
    }
  }

  if (opt->nyr_metadata_bin_path && opt->nyr_metadata_bin_path[0]) {
    FILE *in = fopen(opt->nyr_metadata_bin_path, "rb");
    if (!in) {
      if (out != stderr)
        fclose(out);
      nyr_set_error(err, err_len,
                    "native NYIR metadata: failed to "
                    "open %s: %s",
                    opt->nyr_metadata_bin_path, strerror(errno));
      return false;
    }
    nyr_func_t f = {0};
    char name[128] = {0};
    char local_err[512] = {0};
    bool ok = nyr_load_binary(in, &f, name, sizeof(name), local_err,
                              sizeof(local_err));
    fclose(in);
    if (ok) {
      nyr_metadata_summary_t summary = {0};
      ok = nyr_metadata_summary(&f, &summary, local_err, sizeof(local_err));
      if (ok) {
        fprintf(out,
                "nyir metadata report "
                "functions=1 source=binary "
                "path=%s\n",
                opt->nyr_metadata_bin_path);
        nyr_metadata_summary_dump(out, name[0] ? name : "rt_main", &summary);
      }
    }
    nyr_ir_func_free(&f);
    if (out != stderr)
      fclose(out);
    if (!ok) {
      nyr_set_error(err, err_len, "%s",
                    local_err[0] ? local_err
                                 : "native NYIR binary "
                                   "metadata failed");
      return false;
    }
    if (err && err_len > 0)
      err[0] = '\0';
    return true;
  }

  nyr_func_t rt_main = {0};
  size_t func_cap = NYR_BUNDLE_MAX_FUNCS;
  nyr_func_t *funcs = calloc(func_cap, sizeof(*funcs));
  const char **names = calloc(func_cap, sizeof(*names));
  size_t func_count = 0;
  char local_err[512] = {0};
  if (!funcs || !names) {
    free(funcs);
    free(names);
    if (out != stderr)
      fclose(out);
    nyr_set_error(err, err_len,
                  "native metadata function pool "
                  "allocation failed");
    return false;
  }
  bool ok = nyr_build_ir(prog, opt, &rt_main, funcs, &func_count, names,
                         func_cap, local_err, sizeof(local_err));

  if (!ok) {
    if (out != stderr)
      fclose(out);
    nyr_set_error(err, err_len, "%s",
                  local_err[0] ? local_err : "native NYIR build failed");
    return false;
  }

  fprintf(out,
          "nyir metadata report "
          "functions=%zu\n",
          func_count + 1);
  for (size_t i = 0; i < func_count; ++i) {
    nyr_metadata_summary_t summary = {0};
    if (!nyr_metadata_summary(&funcs[i], &summary, local_err,
                              sizeof(local_err))) {
      ok = false;
      break;
    }
    nyr_metadata_summary_dump(out, names[i] ? names[i] : "<fn>", &summary);
  }
  if (ok) {
    nyr_metadata_summary_t summary = {0};
    if (nyr_metadata_summary(&rt_main, &summary, local_err, sizeof(local_err)))
      nyr_metadata_summary_dump(out, "rt_main", &summary);
    else
      ok = false;
  }

  nyr_ir_func_free(&rt_main);
  for (size_t i = 0; i < func_count; ++i)
    nyr_ir_func_free(&funcs[i]);
  free(funcs);
  free(names);
  if (out != stderr)
    fclose(out);
  if (!ok) {
    nyr_set_error(err, err_len, "%s",
                  local_err[0] ? local_err
                               : "native NYIR "
                                 "metadata failed");
    return false;
  }
  if (err && err_len > 0)
    err[0] = '\0';
  return true;
}
