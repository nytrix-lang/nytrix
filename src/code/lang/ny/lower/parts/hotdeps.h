/*
 * Incremental live-reload builds.
 *
 * A live program (backend/runtime/hot.c) rebuilds itself in a child process
 * with NYTRIX_HOT_EMIT=<out> and, when only stdlib/module files changed,
 * NYTRIX_HOT_ONLY=<module,...>. The child may then emit a PARTIAL image: the
 * functions of those modules plus every live function whose code was built
 * from their bodies. Everything else stays undefined and links by name to
 * the live program.
 *
 * Which live functions embed which bodies is recorded by every native build
 * in a dependency record (`<native cache path>.hotdeps`):
 *
 *   F <name> <live> <abi> <effects|-> <fresh> <borrow> <passthrough>
 *   E <function> <callee>   function's code was built from callee's body
 *   K <const> <value>       an integer constant folded into users
 *
 * Edges come from the build driver: a callee whose call disappears from a
 * function while the inliner / interprocedural passes run on it (inlined,
 * constant-folded, specialised, removed as pure) and callees a pass reports
 * itself (nyr_hot_dep_note). A partial build also checks that facts other
 * functions were compiled against (ABI, effect summary, local-free summary,
 * folded constants) still hold; anything it cannot prove makes it give up
 * and build the whole program, the old behaviour.
 */

static bool nyr_hot_only_matches(const char *filter, const char *mod_name) {
  if (!filter || !*filter || !mod_name || !*mod_name)
    return false;
  size_t mlen = strlen(mod_name);
  const char *p = filter;
  while (*p) {
    while (*p == ',' || *p == ' ' || *p == '\t')
      ++p;
    if (!*p)
      break;
    const char *start = p;
    while (*p && *p != ',' && *p != ' ' && *p != '\t')
      ++p;
    size_t len = (size_t)(p - start);
    if (len == mlen && strncmp(start, mod_name, mlen) == 0)
      return true;
    if (len == 1 && *start == '*')
      return true;
  }
  return false;
}

typedef struct {
  char *name;
  bool live;
  bool inlined_somewhere; /* some edge targets it */
  bool eff_known;
  bool fresh;
  uint64_t abi;
  unsigned eff;
  uint64_t borrow;
  uint64_t passthrough;
  /* adjacency (indices into edges arrays), built on demand */
  size_t out_first, out_count;
  size_t in_first, in_count;
  bool target; /* took part in the full build's post-inline optimisation */
  bool pre;    /* took part in its small and general inlining passes */
} nyr_hotrec_fn_t;

typedef struct {
  uint32_t from, to;
} nyr_hotrec_edge_t;

typedef struct {
  char *name;
  int64_t value;
} nyr_hotrec_const_t;

typedef struct nyr_hotrec {
  nyr_hotrec_fn_t *fns;
  size_t fn_count, fn_cap;
  uint32_t *fn_slots; /* open addressing: index + 1 */
  size_t fn_slot_cap;
  nyr_hotrec_edge_t *edges;
  size_t edge_count, edge_cap;
  uint32_t *edge_slots; /* dedupe set: index + 1 */
  size_t edge_slot_cap;
  nyr_hotrec_const_t *consts;
  size_t const_count, const_cap;
  uint32_t *out_list, *in_list; /* adjacency payloads */
  bool adjacency_ready;
  bool invalid;
  bool sweep; /* the full build ran the bounded full-program inline sweep */
  struct nyr_hotrec *calls; /* direct calls in live code: caller -> callee */
} nyr_hotrec_t;

static const char *nyr_hotrec_norm(const char *name) {
  return name && strncmp(name, "ny_fn_", 6) == 0 ? name + 6 : name;
}

static uint64_t nyr_hotrec_hash(const char *s) {
  uint64_t h = UINT64_C(1469598103934665603);
  for (; *s; ++s)
    h = (h ^ (unsigned char)*s) * UINT64_C(1099511628211);
  return h;
}

static void nyr_hotrec_free(nyr_hotrec_t *r) {
  if (!r)
    return;
  for (size_t i = 0; i < r->fn_count; ++i)
    free(r->fns[i].name);
  for (size_t i = 0; i < r->const_count; ++i)
    free(r->consts[i].name);
  free(r->fns);
  free(r->fn_slots);
  free(r->edges);
  free(r->edge_slots);
  free(r->consts);
  free(r->out_list);
  free(r->in_list);
  nyr_hotrec_free(r->calls);
  free(r);
}

static bool nyr_hotrec_rehash_fns(nyr_hotrec_t *r, size_t cap) {
  uint32_t *slots = calloc(cap, sizeof(*slots));
  if (!slots)
    return false;
  for (size_t i = 0; i < r->fn_count; ++i) {
    size_t k = (size_t)nyr_hotrec_hash(r->fns[i].name) & (cap - 1);
    while (slots[k])
      k = (k + 1) & (cap - 1);
    slots[k] = (uint32_t)i + 1;
  }
  free(r->fn_slots);
  r->fn_slots = slots;
  r->fn_slot_cap = cap;
  return true;
}

static long nyr_hotrec_find(const nyr_hotrec_t *r, const char *name) {
  name = nyr_hotrec_norm(name);
  if (!r || !name || !r->fn_slot_cap)
    return -1;
  size_t k = (size_t)nyr_hotrec_hash(name) & (r->fn_slot_cap - 1);
  while (r->fn_slots[k]) {
    const nyr_hotrec_fn_t *f = &r->fns[r->fn_slots[k] - 1];
    if (strcmp(f->name, name) == 0)
      return (long)(r->fn_slots[k] - 1);
    k = (k + 1) & (r->fn_slot_cap - 1);
  }
  return -1;
}

static long nyr_hotrec_intern(nyr_hotrec_t *r, const char *name) {
  name = nyr_hotrec_norm(name);
  if (!r || !name || !*name)
    return -1;
  long found = nyr_hotrec_find(r, name);
  if (found >= 0)
    return found;
  if ((r->fn_count + 1) * 2 > r->fn_slot_cap &&
      !nyr_hotrec_rehash_fns(r, r->fn_slot_cap ? r->fn_slot_cap * 2 : 1024))
    return -1;
  if (r->fn_count == r->fn_cap) {
    size_t cap = r->fn_cap ? r->fn_cap * 2 : 512;
    nyr_hotrec_fn_t *grown = realloc(r->fns, cap * sizeof(*grown));
    if (!grown)
      return -1;
    r->fns = grown;
    r->fn_cap = cap;
  }
  nyr_hotrec_fn_t *f = &r->fns[r->fn_count];
  memset(f, 0, sizeof(*f));
  f->name = strdup(name);
  if (!f->name)
    return -1;
  size_t k = (size_t)nyr_hotrec_hash(name) & (r->fn_slot_cap - 1);
  while (r->fn_slots[k])
    k = (k + 1) & (r->fn_slot_cap - 1);
  r->fn_slots[k] = (uint32_t)r->fn_count + 1;
  r->adjacency_ready = false;
  return (long)r->fn_count++;
}

static bool nyr_hotrec_add_edge_ix(nyr_hotrec_t *r, uint32_t from,
                                   uint32_t to) {
  if (from == to)
    return true;
  if ((r->edge_count + 1) * 2 > r->edge_slot_cap) {
    size_t cap = r->edge_slot_cap ? r->edge_slot_cap * 2 : 4096;
    uint32_t *slots = calloc(cap, sizeof(*slots));
    if (!slots)
      return false;
    for (size_t i = 0; i < r->edge_count; ++i) {
      uint64_t h = ((uint64_t)r->edges[i].from << 32 | r->edges[i].to) *
                   UINT64_C(0x9e3779b97f4a7c15);
      size_t k = (size_t)(h >> 20) & (cap - 1);
      while (slots[k])
        k = (k + 1) & (cap - 1);
      slots[k] = (uint32_t)i + 1;
    }
    free(r->edge_slots);
    r->edge_slots = slots;
    r->edge_slot_cap = cap;
  }
  uint64_t h = ((uint64_t)from << 32 | to) * UINT64_C(0x9e3779b97f4a7c15);
  size_t k = (size_t)(h >> 20) & (r->edge_slot_cap - 1);
  while (r->edge_slots[k]) {
    const nyr_hotrec_edge_t *e = &r->edges[r->edge_slots[k] - 1];
    if (e->from == from && e->to == to)
      return true;
    k = (k + 1) & (r->edge_slot_cap - 1);
  }
  if (r->edge_count == r->edge_cap) {
    size_t cap = r->edge_cap ? r->edge_cap * 2 : 4096;
    nyr_hotrec_edge_t *grown = realloc(r->edges, cap * sizeof(*grown));
    if (!grown)
      return false;
    r->edges = grown;
    r->edge_cap = cap;
  }
  r->edges[r->edge_count] = (nyr_hotrec_edge_t){from, to};
  r->edge_slots[k] = (uint32_t)r->edge_count + 1;
  r->edge_count++;
  r->fns[to].inlined_somewhere = true;
  r->adjacency_ready = false;
  return true;
}

static bool nyr_hotrec_add_edge(nyr_hotrec_t *r, const char *from,
                                const char *to) {
  long a = nyr_hotrec_intern(r, from);
  long b = nyr_hotrec_intern(r, to);
  if (a < 0 || b < 0) {
    r->invalid = true;
    return false;
  }
  if (!nyr_hotrec_add_edge_ix(r, (uint32_t)a, (uint32_t)b)) {
    r->invalid = true;
    return false;
  }
  return true;
}

static bool nyr_hotrec_set_const(nyr_hotrec_t *r, const char *name,
                                 int64_t value) {
  for (size_t i = 0; i < r->const_count; ++i)
    if (strcmp(r->consts[i].name, name) == 0) {
      r->consts[i].value = value;
      return true;
    }
  if (r->const_count == r->const_cap) {
    size_t cap = r->const_cap ? r->const_cap * 2 : 256;
    nyr_hotrec_const_t *grown = realloc(r->consts, cap * sizeof(*grown));
    if (!grown)
      return false;
    r->consts = grown;
    r->const_cap = cap;
  }
  r->consts[r->const_count].name = strdup(name);
  r->consts[r->const_count].value = value;
  return r->consts[r->const_count++].name != NULL;
}

static bool nyr_hotrec_adjacency(nyr_hotrec_t *r) {
  if (r->adjacency_ready)
    return true;
  free(r->out_list);
  free(r->in_list);
  r->out_list = malloc((r->edge_count + 1) * sizeof(uint32_t));
  r->in_list = malloc((r->edge_count + 1) * sizeof(uint32_t));
  if (!r->out_list || !r->in_list)
    return false;
  for (size_t i = 0; i < r->fn_count; ++i)
    r->fns[i].out_count = r->fns[i].in_count = 0;
  for (size_t e = 0; e < r->edge_count; ++e) {
    r->fns[r->edges[e].from].out_count++;
    r->fns[r->edges[e].to].in_count++;
  }
  size_t o = 0, n = 0;
  for (size_t i = 0; i < r->fn_count; ++i) {
    r->fns[i].out_first = o;
    r->fns[i].in_first = n;
    o += r->fns[i].out_count;
    n += r->fns[i].in_count;
    r->fns[i].out_count = r->fns[i].in_count = 0;
  }
  for (size_t e = 0; e < r->edge_count; ++e) {
    nyr_hotrec_fn_t *a = &r->fns[r->edges[e].from];
    nyr_hotrec_fn_t *b = &r->fns[r->edges[e].to];
    r->out_list[a->out_first + a->out_count++] = r->edges[e].to;
    r->in_list[b->in_first + b->in_count++] = r->edges[e].from;
  }
  r->adjacency_ready = true;
  return true;
}

static nyr_hotrec_t *nyr_hotrec_new(void) {
  return calloc(1, sizeof(nyr_hotrec_t));
}

#define NYR_HOTREC_MAGIC "NYHOTDEPS 1"

static nyr_hotrec_t *nyr_hotrec_load(const char *path) {
  FILE *f = path ? fopen(path, "r") : NULL;
  if (!f)
    return NULL;
  nyr_hotrec_t *r = nyr_hotrec_new();
  size_t cap = 8192;
  char *line = malloc(cap);
  bool ok = r && line && fgets(line, (int)cap, f) &&
            strncmp(line, NYR_HOTREC_MAGIC, strlen(NYR_HOTREC_MAGIC)) == 0;
  bool complete = false;
  while (ok && fgets(line, (int)cap, f)) {
    size_t len = strlen(line);
    if (len && line[len - 1] == '\n')
      line[--len] = '\0';
    else if (!feof(f)) {
      ok = false; /* over-long line: treat the record as unusable */
      break;
    }
    char *save = NULL;
    char *tag = strtok_r(line, " ", &save);
    if (!tag)
      continue;
    if (strcmp(tag, "F") == 0) {
      char *name = strtok_r(NULL, " ", &save);
      char *live = strtok_r(NULL, " ", &save);
      char *abi = strtok_r(NULL, " ", &save);
      char *eff = strtok_r(NULL, " ", &save);
      char *fresh = strtok_r(NULL, " ", &save);
      char *borrow = strtok_r(NULL, " ", &save);
      char *pt = strtok_r(NULL, " ", &save);
      if (!name || !live || !abi || !eff || !fresh || !borrow || !pt) {
        ok = false;
        break;
      }
      long i = nyr_hotrec_intern(r, name);
      if (i < 0) {
        ok = false;
        break;
      }
      nyr_hotrec_fn_t *fn = &r->fns[i];
      fn->live = live[0] == '1';
      fn->abi = strtoull(abi, NULL, 16);
      fn->eff_known = eff[0] != '-';
      fn->eff = fn->eff_known ? (unsigned)strtoul(eff, NULL, 16) : 0;
      fn->fresh = fresh[0] == '1';
      fn->borrow = strtoull(borrow, NULL, 16);
      fn->passthrough = strtoull(pt, NULL, 16);
    } else if (strcmp(tag, "E") == 0) {
      char *a = strtok_r(NULL, " ", &save);
      char *b = strtok_r(NULL, " ", &save);
      if (!a || !b || !nyr_hotrec_add_edge(r, a, b)) {
        ok = false;
        break;
      }
    } else if (strcmp(tag, "K") == 0) {
      char *a = strtok_r(NULL, " ", &save);
      char *b = strtok_r(NULL, " ", &save);
      if (!a || !b || !nyr_hotrec_set_const(r, a, strtoll(b, NULL, 10))) {
        ok = false;
        break;
      }
    } else if (strcmp(tag, "C") == 0) {
      char *a = strtok_r(NULL, " ", &save);
      char *b = strtok_r(NULL, " ", &save);
      if (!r->calls)
        r->calls = nyr_hotrec_new();
      if (!a || !b || !r->calls || !nyr_hotrec_add_edge(r->calls, a, b)) {
        ok = false;
        break;
      }
    } else if (strcmp(tag, "T") == 0) {
      char *a = strtok_r(NULL, " ", &save);
      long i = a ? nyr_hotrec_intern(r, a) : -1;
      if (i < 0) {
        ok = false;
        break;
      }
      r->fns[i].target = true;
    } else if (strcmp(tag, "P") == 0) {
      char *a = strtok_r(NULL, " ", &save);
      long i = a ? nyr_hotrec_intern(r, a) : -1;
      if (i < 0) {
        ok = false;
        break;
      }
      r->fns[i].pre = true;
    } else if (strcmp(tag, "S") == 0) {
      r->sweep = true;
    } else if (strcmp(tag, "END") == 0) {
      complete = true;
    } else if (strcmp(tag, "INVALID") == 0) {
      r->invalid = true;
    }
  }
  free(line);
  fclose(f);
  if (!ok || !complete || r->invalid) {
    nyr_hotrec_free(r);
    return NULL;
  }
  return r;
}

static bool nyr_hotrec_save(const nyr_hotrec_t *r, const char *path) {
  if (!r || !path || !*path)
    return false;
  char tmp[4400];
  snprintf(tmp, sizeof(tmp), "%s.tmp.%ld", path, (long)getpid());
  FILE *f = fopen(tmp, "w");
  if (!f)
    return false;
  fprintf(f, "%s\n", NYR_HOTREC_MAGIC);
  if (r->invalid)
    fputs("INVALID\n", f);
  for (size_t i = 0; i < r->fn_count; ++i) {
    const nyr_hotrec_fn_t *fn = &r->fns[i];
    if (fn->eff_known)
      fprintf(f, "F %s %d %" PRIx64 " %x %d %" PRIx64 " %" PRIx64 "\n",
              fn->name, fn->live ? 1 : 0, fn->abi, fn->eff, fn->fresh ? 1 : 0,
              fn->borrow, fn->passthrough);
    else
      fprintf(f, "F %s %d %" PRIx64 " - %d %" PRIx64 " %" PRIx64 "\n",
              fn->name, fn->live ? 1 : 0, fn->abi, fn->fresh ? 1 : 0,
              fn->borrow, fn->passthrough);
  }
  for (size_t e = 0; e < r->edge_count; ++e)
    fprintf(f, "E %s %s\n", r->fns[r->edges[e].from].name,
            r->fns[r->edges[e].to].name);
  for (size_t i = 0; i < r->const_count; ++i)
    fprintf(f, "K %s %" PRId64 "\n", r->consts[i].name, r->consts[i].value);
  for (size_t i = 0; i < r->fn_count; ++i)
    if (r->fns[i].target)
      fprintf(f, "T %s\n", r->fns[i].name);
  for (size_t i = 0; i < r->fn_count; ++i)
    if (r->fns[i].pre)
      fprintf(f, "P %s\n", r->fns[i].name);
  if (r->sweep)
    fputs("S\n", f);
  for (size_t e = 0; r->calls && e < r->calls->edge_count; ++e)
    fprintf(f, "C %s %s\n", r->calls->fns[r->calls->edges[e].from].name,
            r->calls->fns[r->calls->edges[e].to].name);
  fputs("END\n", f);
  bool ok = !ferror(f);
  ok = fclose(f) == 0 && ok;
  if (!ok || rename(tmp, path) != 0) {
    remove(tmp);
    return false;
  }
  return true;
}

/* ---- per-build state ------------------------------------------------- */

/* Recorded by the build that is running in this process. */
static nyr_hotrec_t *g_nyr_hot_build_rec;
static pthread_mutex_t g_nyr_hot_build_lock = PTHREAD_MUTEX_INITIALIZER;
/* The live program's record, while a partial build runs. */
static const nyr_hotrec_t *g_nyr_hot_live_rec;
/* Functions the partial build lowers (emitted and inline providers). */
static nyr_hotrec_t *g_nyr_hot_lowered;
/* Set when a partial build gave up: the caller rebuilds everything. */
static bool g_nyr_hot_partial_abandoned;
static char g_nyr_hot_abandon_reason[256];

static void nyr_hot_abandon(const char *fmt, ...) {
  if (g_nyr_hot_partial_abandoned)
    return;
  g_nyr_hot_partial_abandoned = true;
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(g_nyr_hot_abandon_reason, sizeof(g_nyr_hot_abandon_reason), fmt,
            ap);
  va_end(ap);
}

static bool nyr_hot_trace(void) {
  static int on = -1;
  if (on < 0)
    on = getenv("NYTRIX_HOT_TRACE") != NULL;
  return on != 0;
}

static void nyr_hot_dep_sink(const char *caller, const char *callee) {
  pthread_mutex_lock(&g_nyr_hot_build_lock);
  if (g_nyr_hot_build_rec) {
    if (!caller) {
      /* Unattributed inlining: the record cannot be trusted. */
      if (!g_nyr_hot_build_rec->invalid && nyr_hot_trace())
        fprintf(stderr, "[hot] unattributed inline of %s: record invalid\n",
                callee ? callee : "?");
      g_nyr_hot_build_rec->invalid = true;
    }
    else if (strcmp(caller, "rt_main") != 0) /* entry: never re-emitted */
      (void)nyr_hotrec_add_edge(g_nyr_hot_build_rec, caller, callee);
  }
  pthread_mutex_unlock(&g_nyr_hot_build_lock);
}

/*
 * Call-site census of one function, taken before and after a transform run:
 * a callee whose calls disappeared had its body (or a fact about it) used.
 */
typedef struct {
  const char **syms;
  size_t len;
} nyr_hot_calls_t;

static int nyr_hot_sym_cmp(const void *a, const void *b) {
  return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static void nyr_hot_calls_take(const nyr_func_t *f, nyr_hot_calls_t *out) {
  out->syms = NULL;
  out->len = 0;
  if (!g_nyr_hot_build_rec || !f)
    return;
  size_t n = 0;
  for (size_t k = 0; k < f->len; ++k)
    if ((f->data[k].op == NYIR_CALL || f->data[k].op == NYIR_ADDR_SYMBOL) &&
        f->data[k].symbol)
      ++n;
  if (!n)
    return;
  out->syms = malloc(n * sizeof(*out->syms));
  if (!out->syms) {
    g_nyr_hot_build_rec->invalid = true;
    return;
  }
  for (size_t k = 0; k < f->len; ++k)
    if ((f->data[k].op == NYIR_CALL || f->data[k].op == NYIR_ADDR_SYMBOL) &&
        f->data[k].symbol)
      out->syms[out->len++] = nyr_hotrec_norm(f->data[k].symbol);
  qsort(out->syms, out->len, sizeof(*out->syms), nyr_hot_sym_cmp);
}

/* Compare against the census taken before; records dropped callees. The
 * symbols of `before` may point into instructions freed since, so the
 * before-census owns copies only when it needs them: copy on take. */
static void nyr_hot_calls_own(nyr_hot_calls_t *c) {
  for (size_t i = 0; i < c->len; ++i) {
    c->syms[i] = strdup(c->syms[i]);
    if (!c->syms[i] && g_nyr_hot_build_rec)
      g_nyr_hot_build_rec->invalid = true;
  }
}

static void nyr_hot_calls_free(nyr_hot_calls_t *c, bool owned) {
  if (owned)
    for (size_t i = 0; i < c->len; ++i)
      free((void *)c->syms[i]);
  free(c->syms);
  c->syms = NULL;
  c->len = 0;
}

static void nyr_hot_calls_begin(const nyr_func_t *f, nyr_hot_calls_t *before) {
  nyr_hot_calls_take(f, before);
  nyr_hot_calls_own(before);
}

static void nyr_hot_calls_end(const nyr_func_t *f, const char *name,
                              nyr_hot_calls_t *before) {
  if (!g_nyr_hot_build_rec) {
    nyr_hot_calls_free(before, true);
    return;
  }
  nyr_hot_calls_t after;
  nyr_hot_calls_take(f, &after);
  size_t i = 0, j = 0;
  while (i < before->len) {
    const char *sym = before->syms[i];
    size_t nb = 0, na = 0;
    while (i < before->len && strcmp(before->syms[i], sym) == 0)
      ++i, ++nb;
    while (j < after.len && strcmp(after.syms[j], sym) < 0)
      ++j;
    while (j < after.len && strcmp(after.syms[j], sym) == 0)
      ++j, ++na;
    if (na < nb && strncmp(sym, "rt_", 3) != 0 && name)
      nyr_hot_dep_sink(name, sym);
  }
  nyr_hot_calls_free(&after, false);
  nyr_hot_calls_free(before, true);
}

static uint64_t nyr_hot_abi_hash(const nyr_func_t *f) {
  uint64_t h = UINT64_C(1469598103934665603);
#define NYR_HOT_MIX(v) (h = (h ^ (uint64_t)(v)) * UINT64_C(1099511628211))
  NYR_HOT_MIX(f->param_count);
  for (size_t i = 0; i < f->param_count; ++i) {
    NYR_HOT_MIX(f->param_types ? (uint64_t)f->param_types[i] : 0);
    NYR_HOT_MIX(f->param_abi ? f->param_abi[i] : 0);
  }
  NYR_HOT_MIX(f->return_aggregate_size);
  NYR_HOT_MIX(f->return_aggregate_classes[0]);
  NYR_HOT_MIX(f->return_aggregate_classes[1]);
  NYR_HOT_MIX(f->source_param_count);
  for (size_t i = 0; i < f->source_param_count; ++i)
    NYR_HOT_MIX(f->source_param_widths ? f->source_param_widths[i] : 0);
  /* Result register class: every RET of the freshly lowered body. */
  unsigned ret_classes = 0;
  for (size_t k = 0; k < f->len; ++k)
    if (f->data[k].op == NYIR_RET && f->data[k].a >= 0 &&
        f->data[k].scalar_class < 32)
      ret_classes |= 1u << f->data[k].scalar_class;
  NYR_HOT_MIX(ret_classes);
#undef NYR_HOT_MIX
  return h;
}

static bool nyr_hot_lf_external(const char *name, bool *fresh,
                                uint64_t *borrow, uint64_t *passthrough) {
  const nyr_hotrec_t *r = g_nyr_hot_live_rec;
  if (!r || !name || nyr_hotrec_find(g_nyr_hot_lowered, name) >= 0)
    return false;
  long i = nyr_hotrec_find(r, name);
  if (i < 0 || !r->fns[i].live)
    return false;
  *fresh = r->fns[i].fresh;
  *borrow = r->fns[i].borrow;
  *passthrough = r->fns[i].passthrough;
  return true;
}

/* Effect summary of a live function outside a partial build. */
static bool nyr_hot_external_effects(const char *name, unsigned *eff) {
  const nyr_hotrec_t *r = g_nyr_hot_live_rec;
  if (!r || !name)
    return false;
  long i = nyr_hotrec_find(r, name);
  if (i < 0 || !r->fns[i].live || !r->fns[i].eff_known)
    return false;
  *eff = r->fns[i].eff;
  return true;
}

/*
 * `<cache>.hot.<pid>.<n>` (runtime/hot.c's rebuild output) names the live
 * program's native cache `<cache>`, whose record describes the live code.
 */
static bool nyr_hot_base_record_path(char *out, size_t out_len) {
  const char *emit = getenv("NYTRIX_HOT_EMIT");
  if (!emit || !*emit)
    return false;
  size_t len = strlen(emit);
  size_t end = len;
  int groups = 0;
  while (groups < 2) {
    size_t digits = 0;
    while (end > 0 && emit[end - 1] >= '0' && emit[end - 1] <= '9')
      --end, ++digits;
    if (!digits || end == 0 || emit[end - 1] != '.')
      return false;
    --end;
    ++groups;
  }
  if (end < 4 || strncmp(emit + end - 4, ".hot", 4) != 0)
    return false;
  end -= 4;
  int n = snprintf(out, out_len, "%.*s.hotdeps", (int)end, emit);
  return n > 0 && (size_t)n < out_len;
}

#ifndef _WIN32
#include <dirent.h>
#endif

/* `rec_path` is `<image>.hotdeps`; find `<other>.hotdeps` whose `<other>.obj`
 * has the same header (size, counts, checksum) as `<image>.obj`. */
static bool nyr_hot_find_twin_record(const char *rec_path, char *out,
                                     size_t out_len) {
#ifdef _WIN32
  (void)rec_path;
  (void)out;
  (void)out_len;
  return false;
#else
  size_t len = strlen(rec_path);
  const size_t sfx = strlen(".hotdeps");
  if (len <= sfx || len - sfx >= 4300)
    return false;
  char obj[4400];
  snprintf(obj, sizeof(obj), "%.*s.obj", (int)(len - sfx), rec_path);
  unsigned char want[72], have[72];
  FILE *f = fopen(obj, "rb");
  if (!f)
    return false;
  bool ok = fread(want, 1, sizeof(want), f) == sizeof(want);
  fclose(f);
  if (!ok)
    return false;
  char dir[4400];
  snprintf(dir, sizeof(dir), "%s", obj);
  char *slash = strrchr(dir, '/');
  if (!slash)
    return false;
  *slash = '\0';
  DIR *d = opendir(dir);
  if (!d)
    return false;
  bool found = false;
  struct dirent *e;
  while (!found && (e = readdir(d)) != NULL) {
    size_t nl = strlen(e->d_name);
    if (nl < 9 || strcmp(e->d_name + nl - 8, ".hotdeps") != 0)
      continue;
    char cand_obj[4400];
    snprintf(cand_obj, sizeof(cand_obj), "%s/%.*s.obj", dir, (int)(nl - 8),
             e->d_name);
    if (strcmp(cand_obj, obj) == 0)
      continue;
    FILE *c = fopen(cand_obj, "rb");
    if (!c)
      continue;
    bool same = fread(have, 1, sizeof(have), c) == sizeof(have) &&
                memcmp(want, have, sizeof(want)) == 0;
    fclose(c);
    if (same) {
      snprintf(out, out_len, "%s/%s", dir, e->d_name);
      found = true;
    }
  }
  closedir(d);
  return found;
#endif
}

/* ---- partial build: selection ---------------------------------------- */

static bool g_nyr_hot_partial_active;
static nyr_hotrec_t *g_nyr_hot_emit;    /* emitted function names */
static nyr_hotrec_t *g_nyr_hot_program; /* every named program function */

static bool nyr_hot_is_lambda(const char *name) {
  name = nyr_hotrec_norm(name);
  return name && strncmp(name, "__ny_lambda_", 12) == 0;
}

/* Functions a retried partial build must rebuild as well: callers of a
 * function whose facts weakened. Kept across the retries of one rebuild. */
static nyr_hotrec_t *g_nyr_hot_extra;
static bool g_nyr_hot_retry;

/* Queue the live callers of `name` for a retry; false when that cannot help
 * (the entry body calls it, or no call record). */
static bool nyr_hot_retry_callers(const nyr_hotrec_t *live, const char *name) {
  const nyr_hotrec_t *calls = live->calls;
  if (!calls || !nyr_hotrec_adjacency((nyr_hotrec_t *)calls))
    return false;
  if (!g_nyr_hot_extra)
    g_nyr_hot_extra = nyr_hotrec_new();
  if (!g_nyr_hot_extra)
    return false;
  long k = nyr_hotrec_find(calls, name);
  if (k < 0)
    return true; /* no live direct caller */
  const nyr_hotrec_fn_t *fn = &calls->fns[k];
  bool added = false;
  for (size_t e = 0; e < fn->in_count; ++e) {
    const char *caller = calls->fns[calls->in_list[fn->in_first + e]].name;
    if (strcmp(caller, "rt_main") == 0)
      return false;
    /* Rebuilt in this build: it saw the new facts. */
    if (g_nyr_hot_emit && nyr_hotrec_find(g_nyr_hot_emit, caller) >= 0)
      continue;
    if (nyr_hotrec_find(g_nyr_hot_extra, caller) >= 0)
      return false; /* queued before, yet not rebuilt: no progress */
    if (nyr_hotrec_intern(g_nyr_hot_extra, caller) < 0)
      return false;
    added = true;
  }
  if (added)
    g_nyr_hot_retry = true;
  return true;
}

/* A program live-reloads when it uses core.os.hot (and reload is not off);
 * a live-reload child always records. */
static bool nyr_hot_should_record(const ny_native_fn_index_t *index) {
  const char *emit = getenv("NYTRIX_HOT_EMIT");
  if (emit && *emit)
    return true;
  const char *off = getenv("NYTRIX_HOT_OFF");
  if (off && *off && strcmp(off, "0") != 0)
    return false;
  for (size_t i = 0; index && i < index->functions.count; ++i) {
    const char *mod = index->functions.modules[i];
    if (mod && strcmp(mod, "core.os.hot") == 0)
      return true;
  }
  return false;
}

static void nyr_hot_reset_build_state(void) {
  nyr_hotrec_free((nyr_hotrec_t *)g_nyr_hot_live_rec);
  nyr_hotrec_free(g_nyr_hot_lowered);
  nyr_hotrec_free(g_nyr_hot_emit);
  nyr_hotrec_free(g_nyr_hot_program);
  g_nyr_hot_live_rec = NULL;
  g_nyr_hot_lowered = NULL;
  g_nyr_hot_emit = NULL;
  g_nyr_hot_program = NULL;
  g_nyr_hot_partial_active = false;
  g_nyr_hot_partial_abandoned = false;
  g_nyr_hot_abandon_reason[0] = '\0';
  nyr_local_free_set_external(NULL);
}

typedef struct {
  const stmt_t **items;
  size_t len, cap;
} nyr_hot_stmt_list_t;

static bool nyr_hot_stmt_push(nyr_hot_stmt_list_t *l, const stmt_t *s) {
  if (l->len == l->cap) {
    size_t cap = l->cap ? l->cap * 2 : 256;
    const stmt_t **grown = realloc(l->items, cap * sizeof(*grown));
    if (!grown)
      return false;
    l->items = grown;
    l->cap = cap;
  }
  l->items[l->len++] = s;
  return true;
}

static bool nyr_hot_seed_push(uint32_t **seeds, size_t *count, size_t *cap,
                              uint32_t value) {
  if (*count == *cap) {
    size_t ncap = *cap ? *cap * 2 : 64;
    uint32_t *grown = realloc(*seeds, ncap * sizeof(*grown));
    if (!grown)
      return false;
    *seeds = grown;
    *cap = ncap;
  }
  (*seeds)[(*count)++] = value;
  return true;
}

/* The live program's record: `path`, or the record of an identical image. */
static double nyr_hot_now(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static nyr_hotrec_t *nyr_hot_load_live(const char *path) {
  double t0 = nyr_hot_now();
  nyr_hotrec_t *live = nyr_hotrec_load(path);
  char found[4400];
  if (!live && nyr_hot_find_twin_record(path, found, sizeof(found)))
    live = nyr_hotrec_load(found);
  if (nyr_hot_trace())
    fprintf(stderr, "[hot] record load %.3f s\n", nyr_hot_now() - t0);
  return live;
}

/*
 * Choose the functions of a partial build. Returns how many were written to
 * `out` (emitted functions first, then inline providers), or 0 to build the
 * whole program.
 */
static size_t nyr_hot_partial_select(const program_t *prog,
                                     const ny_options *opt,
                                     nyr_builder_impl_t *owner,
                                     const char *filter, const stmt_t **out,
                                     size_t max_fns) {
  char path[4400];
  if (!nyr_hot_base_record_path(path, sizeof(path))) {
    nyr_hot_abandon("no live program record path");
    return 0;
  }
  /* (A copy of the image, as the pre-parse cache promotes the native cache
   * under a second key, has the record of the identical image.) */
  nyr_hotrec_t *live = nyr_hot_load_live(path);
  if (!live) {
    nyr_hot_abandon("no usable dependency record %s", path);
    return 0;
  }
  g_nyr_hot_live_rec = live;
  if (!nyr_hotrec_adjacency(live)) {
    nyr_hot_abandon("record adjacency");
    return 0;
  }
  ny_native_fn_index_t *index = ny_native_fn_index_for(owner);
  if (!index) {
    nyr_hot_abandon("no function index");
    return 0;
  }
  nyr_hotrec_t *names = nyr_hotrec_new();
  nyr_hotrec_t *emit = nyr_hotrec_new();
  nyr_hotrec_t *lowered = nyr_hotrec_new();
  g_nyr_hot_program = names;
  g_nyr_hot_emit = emit;
  g_nyr_hot_lowered = lowered;
  size_t fn_total = index->functions.count;
  const stmt_t **by_ix = calloc(fn_total + 1, sizeof(*by_ix));
  unsigned char *ambiguous = calloc(fn_total + 1, 1);
  const char **by_mod = calloc(fn_total + 1, sizeof(*by_mod));
  const stmt_t **scan_buf = calloc(max_fns, sizeof(*scan_buf));
  nyr_hot_stmt_list_t emit_list = {0}, prov_list = {0};
  uint32_t *seeds = NULL; /* changed functions, live or inlined away */
  size_t seed_count = 0, seed_cap = 0;
  size_t result = 0;
  if (!names || !emit || !lowered || !by_ix || !ambiguous || !scan_buf ||
      !by_mod) {
    nyr_hot_abandon("allocation");
    goto done;
  }
  /* Every function definition of the program, by emitted name. */
  for (size_t i = 0; i < fn_total; ++i) {
    const stmt_t *s = index->functions.funcs[i];
    if (!s || s->kind != NY_S_FUNC || !s->as.fn.name || !s->as.fn.body ||
        s->as.fn.is_extern)
      continue;
    const char *nm = ny_native_emitted_fn_name(index, prog, opt, s);
    size_t before = names->fn_count;
    long k = nyr_hotrec_intern(names, nm);
    if (k < 0) {
      nyr_hot_abandon("allocation");
      goto done;
    }
    if ((size_t)k >= fn_total)
      continue; /* cannot happen: one name per function at most */
    if (names->fn_count == before && by_ix[k] && by_ix[k] != s)
      ambiguous[k] = 1;
    else if (!by_ix[k]) {
      by_ix[k] = s;
      by_mod[k] = index->functions.modules[i];
    }
  }
  /* 1. The changed modules' live functions. */
  for (size_t i = 0; i < fn_total; ++i) {
    const stmt_t *s = index->functions.funcs[i];
    const char *mod = index->functions.modules[i];
    if (!s || !mod || s->kind != NY_S_FUNC || !s->as.fn.name ||
        !s->as.fn.body || s->as.fn.is_extern ||
        !nyr_hot_only_matches(filter, mod))
      continue;
    const char *nm = ny_native_emitted_fn_name(index, prog, opt, s);
    long lk = nyr_hotrec_find(live, nm);
    if (lk >= 0 && !nyr_hot_seed_push(&seeds, &seed_count, &seed_cap,
                                      (uint32_t)lk)) {
      nyr_hot_abandon("allocation");
      goto done;
    }
    if (lk < 0 || !live->fns[lk].live || nyr_hotrec_find(emit, nm) >= 0)
      continue;
    long pk = nyr_hotrec_find(names, nm);
    if (pk >= 0 && ambiguous[pk]) {
      nyr_hot_abandon("ambiguous function name %s", nm);
      goto done;
    }
    if (nyr_hotrec_intern(emit, nm) < 0 || !nyr_hot_stmt_push(&emit_list, s)) {
      nyr_hot_abandon("allocation");
      goto done;
    }
  }
  /* 1b. Callers a previous attempt found must be rebuilt. */
  for (size_t x = 0; g_nyr_hot_extra && x < g_nyr_hot_extra->fn_count; ++x) {
    const char *nm = g_nyr_hot_extra->fns[x].name;
    long lk = nyr_hotrec_find(live, nm);
    if (lk < 0 || !live->fns[lk].live) {
      nyr_hot_abandon("caller %s is not live", nm);
      goto done;
    }
    if (!nyr_hot_seed_push(&seeds, &seed_count, &seed_cap, (uint32_t)lk)) {
      nyr_hot_abandon("allocation");
      goto done;
    }
    if (nyr_hot_is_lambda(nm)) {
      /* rebuilt through its creators, found as its dependents */
      if (!live->fns[lk].in_count) {
        nyr_hot_abandon("caller lambda %s is created by the entry body", nm);
        goto done;
      }
      continue;
    }
    if (nyr_hotrec_find(emit, nm) >= 0)
      continue;
    long pk = nyr_hotrec_find(names, nm);
    if (pk < 0 || !by_ix[pk] || ambiguous[pk]) {
      nyr_hot_abandon("caller %s has no unique definition", nm);
      goto done;
    }
    if (nyr_hotrec_intern(emit, nm) < 0 ||
        !nyr_hot_stmt_push(&emit_list, by_ix[pk])) {
      nyr_hot_abandon("allocation");
      goto done;
    }
  }
  if (!seed_count) {
    nyr_hot_abandon("no function of %s in the live program", filter);
    goto done;
  }
  /* 2. Live functions whose code holds a copy of those (transitively). */
  {
    size_t head = 0;
    uint32_t *queue = malloc((live->fn_count + 1) * sizeof(*queue));
    unsigned char *seen = calloc(live->fn_count + 1, 1);
    size_t qn = 0;
    if (!queue || !seen) {
      free(queue);
      free(seen);
      nyr_hot_abandon("allocation");
      goto done;
    }
    for (size_t e = 0; e < seed_count; ++e) {
      uint32_t lk = seeds[e];
      if (!seen[lk]) {
        seen[lk] = 1;
        queue[qn++] = lk;
      }
    }
    bool failed = false;
    while (head < qn && !failed) {
      const nyr_hotrec_fn_t *fn = &live->fns[queue[head++]];
      for (size_t k = 0; k < fn->in_count && !failed; ++k) {
        uint32_t d = live->in_list[fn->in_first + k];
        if (seen[d])
          continue;
        seen[d] = 1;
        queue[qn++] = d;
        const char *dn = live->fns[d].name;
        if (!live->fns[d].live || strcmp(dn, "rt_main") == 0 ||
            nyr_hotrec_find(emit, dn) >= 0)
          continue;
        if (nyr_hot_is_lambda(dn)) {
          /* Rebuilt through its creators (their nested lambdas are emitted
           * with them); one only the entry body creates cannot be. */
          if (!live->fns[d].in_count) {
            nyr_hot_abandon("dependent lambda %s is created by the entry body",
                            dn);
            failed = true;
          }
          continue;
        }
        long pk = nyr_hotrec_find(names, dn);
        if (pk < 0 || !by_ix[pk] || ambiguous[pk]) {
          nyr_hot_abandon("dependent %s has no unique definition", dn);
          failed = true;
          break;
        }
        if (nyr_hotrec_intern(emit, dn) < 0 ||
            !nyr_hot_stmt_push(&emit_list, by_ix[pk])) {
          nyr_hot_abandon("allocation");
          failed = true;
        }
      }
    }
    free(queue);
    free(seen);
    if (failed)
      goto done;
  }
  /*
   * 3. Callees, by scanning every function this build lowers (the scan also
   * registers the nested lambdas and defer bodies lowering needs):
   *  - lambdas nested in emitted functions are emitted;
   *  - a callee other code inlined in the live build is lowered as an inline
   *    provider, along with what it inlined there (its record edges);
   *  - changed code the live program holds only as inlined copies is
   *    lowered too. One the emitted code still calls although the live
   *    program lacks it is emitted after all (nyr_hot_partial_finish).
   */
  {
    ny_native_fn_collector_t col = {
        .prog = prog,
        .opt = opt,
        .funcs = scan_buf,
        .max_funcs = max_fns,
        .shared_cache = owner,
        .is_precompile = true,
    };
    unsigned char *from_emit = calloc(max_fns, 1);
    if (!from_emit) {
      nyr_hot_abandon("allocation");
      goto done;
    }
    for (size_t i = 0; i < emit_list.len; ++i) {
      size_t before = col.count;
      ny_native_collector_add_fn(&col, emit_list.items[i]);
      if (col.count > before)
        from_emit[before] = 1;
    }
    size_t idx = 0;
    bool failed = false;
    while (idx < col.count && !failed) {
      size_t at = idx++;
      const stmt_t *fn = col.funcs[at];
      if (!fn || fn->kind != NY_S_FUNC || !fn->as.fn.name || !fn->as.fn.body ||
          fn->as.fn.is_extern)
        continue;
      const char *nm = ny_native_emitted_fn_name(index, prog, opt, fn);
      bool scan = false, emits = false;
      if (nyr_hotrec_find(emit, nm) >= 0) {
        scan = emits = true;
      } else if (nyr_hot_is_lambda(nm) && from_emit[at]) {
        if (nyr_hotrec_intern(emit, nm) < 0 ||
            !nyr_hot_stmt_push(&emit_list, fn)) {
          nyr_hot_abandon("allocation");
          failed = true;
          break;
        }
        scan = emits = true;
      } else if (nyr_hotrec_find(lowered, nm) < 0) {
        long lk = nyr_hotrec_find(live, nm);
        bool is_live = lk >= 0 && live->fns[lk].live;
        bool inlined = lk >= 0 && live->fns[lk].inlined_somewhere;
        long pk = nyr_hotrec_find(names, nm);
        const char *mod = pk >= 0 ? by_mod[pk] : NULL;
        bool changed = !is_live && mod && nyr_hot_only_matches(filter, mod);
        if (inlined || changed || nyr_hot_is_lambda(nm)) {
          if (nyr_hotrec_intern(lowered, nm) < 0 ||
              !nyr_hot_stmt_push(&prov_list, fn)) {
            nyr_hot_abandon("allocation");
            failed = true;
            break;
          }
          scan = true;
        }
      }
      if (!scan)
        continue;
      /* What it inlined in the live build is needed to rebuild it alike. */
      long lk = nyr_hotrec_find(live, nm);
      if (lk >= 0) {
        const nyr_hotrec_fn_t *rf = &live->fns[lk];
        for (size_t k = 0; k < rf->out_count; ++k) {
          const char *tn = live->fns[live->out_list[rf->out_first + k]].name;
          if (nyr_hot_is_lambda(tn))
            continue; /* lambda names are not stable across builds */
          long pk = nyr_hotrec_find(names, tn);
          if (pk >= 0 && by_ix[pk] && !ambiguous[pk])
            ny_native_collector_add_fn(&col, by_ix[pk]);
        }
      }
      size_t before = col.count;
      col.scope_fn = fn;
      col.query_scope = fn;
      for (size_t p = 0; p < fn->as.fn.params.len; ++p)
        ny_native_scan_expr_for_calls(fn->as.fn.params.data[p].def, &col);
      ny_native_scan_stmt_for_calls(fn->as.fn.body, &col);
      if (emits)
        for (size_t k = before; k < col.count; ++k)
          from_emit[k] = 1;
    }
    if (col.overflow) {
      nyr_hot_abandon("callee scan overflow");
      failed = true;
    }
    free(from_emit);
    ny_native_collector_free_extras(&col);
    free(col.seen_fn_slots);
    free(col.seen_name_slots);
    if (failed)
      goto done;
    for (size_t i = 0; i < emit->fn_count; ++i)
      (void)nyr_hotrec_intern(lowered, emit->fns[i].name);
  }
  if (emit_list.len + prov_list.len > max_fns) {
    nyr_hot_abandon("too many functions");
    goto done;
  }
  for (size_t i = 0; i < emit_list.len; ++i)
    out[result++] = emit_list.items[i];
  for (size_t i = 0; i < prov_list.len; ++i)
    out[result++] = prov_list.items[i];
  g_nyr_hot_partial_active = true;
  if (nyr_hot_trace())
    fprintf(stderr,
            "[hot] partial build of %s: %zu emitted, %zu inline providers\n",
            filter, emit_list.len, prov_list.len);
done:
  free(seeds);
  free(by_ix);
  free(by_mod);
  free(ambiguous);
  free(scan_buf);
  free(emit_list.items);
  free(prov_list.items);
  if (g_nyr_hot_partial_abandoned)
    return 0;
  return result;
}

/* ---- partial build: verification and emitted set --------------------- */

/*
 * Keep only the emitted functions, after checking that the facts unchanged
 * live code was compiled against still hold. False: give up (abandoned).
 */
static bool nyr_hot_partial_finish(nyr_func_t *funcs, const char **names,
                                   size_t *count) {
  const nyr_hotrec_t *live = g_nyr_hot_live_rec;
  nyr_hotrec_t *rec = g_nyr_hot_build_rec;
  if (!live || !rec || rec->invalid) {
    nyr_hot_abandon("dependency record incomplete");
    return false;
  }
  for (size_t c = 0; c < nyr_consttab_count(); ++c) {
    const char *cn = NULL;
    int64_t cv = 0;
    if (!nyr_consttab_at(c, &cn, &cv))
      continue;
    for (size_t k = 0; k < live->const_count; ++k)
      if (strcmp(live->consts[k].name, cn) == 0) {
        if (live->consts[k].value != cv) {
          nyr_hot_abandon("constant %s changed", cn);
          return false;
        }
        break;
      }
  }
  /* Lowered functions by name. */
  nyr_hotrec_t *built = nyr_hotrec_new();
  size_t *queue = malloc((*count + 1) * sizeof(*queue));
  unsigned char *queued = calloc(*count + 1, 1);
  if (!built || !queue || !queued) {
    nyr_hotrec_free(built);
    free(queue);
    free(queued);
    nyr_hot_abandon("allocation");
    return false;
  }
  size_t *built_ix = malloc((*count + 1) * sizeof(*built_ix));
  size_t qn = 0;
  for (size_t i = 0; built_ix && i < *count; ++i) {
    long k = names[i] ? nyr_hotrec_intern(built, names[i]) : -1;
    if (k >= 0 && (size_t)k == built->fn_count - 1)
      built_ix[k] = i;
    if (names[i] && nyr_hotrec_find(g_nyr_hot_emit, names[i]) >= 0) {
      queued[i] = 1;
      queue[qn++] = i;
    }
  }
  bool failed = !built_ix;
  size_t kept = 0, emitted = 0;
  /* Emitted code may call a lowered function the live program lacks (an
   * inlined-away helper the new code calls again): emit it too. */
  for (size_t head = 0; !failed && head < qn; ++head) {
    size_t i = queue[head];
    const char *nm = nyr_hotrec_norm(names[i]);
    ++emitted;
    long lk = nyr_hotrec_find(live, nm);
    long bk = nyr_hotrec_find(rec, nm);
    if (lk >= 0 && live->fns[lk].live && bk >= 0) {
      const nyr_hotrec_fn_t *was = &live->fns[lk], *now = &rec->fns[bk];
      if (was->abi != now->abi) {
        nyr_hot_abandon("calling convention of %s changed", nm);
        failed = true;
        break;
      }
      bool eff_grew =
          was->eff_known && (!now->eff_known || (now->eff & ~was->eff));
      bool weakened = (was->fresh && !now->fresh) ||
                      (was->borrow & ~now->borrow) ||
                      (was->passthrough & ~now->passthrough);
      if (eff_grew || weakened) {
        /* Live callers assumed the old facts: rebuild them too (retry). */
        if (!nyr_hot_retry_callers(live, nm)) {
          nyr_hot_abandon("%s of %s %s", eff_grew ? "effects" : "ownership facts",
                          nm, eff_grew ? "grew" : "weakened");
          failed = true;
          break;
        }
        if (nyr_hot_trace())
          fprintf(stderr, "[hot] %s of %s %s: its callers are rebuilt\n",
                  eff_grew ? "effects" : "ownership facts", nm,
                  eff_grew ? "grew" : "weakened");
      }
    }
    const nyr_func_t *f = &funcs[i];
    for (size_t k = 0; k < f->len && !failed; ++k) {
      const nyr_inst_t *in = &f->data[k];
      if ((in->op != NYIR_CALL && in->op != NYIR_ADDR_SYMBOL) || !in->symbol)
        continue;
      const char *sym = nyr_hotrec_norm(in->symbol);
      long sk = nyr_hotrec_find(live, sym);
      bool lambda = nyr_hot_is_lambda(sym);
      if (nyr_hotrec_find(g_nyr_hot_emit, sym) >= 0 ||
          (!lambda && sk >= 0 && live->fns[sk].live) ||
          (!lambda && nyr_hotrec_find(g_nyr_hot_program, sym) < 0))
        continue; /* emitted, live, or a runtime/foreign/data symbol */
      long fk = nyr_hotrec_find(built, sym);
      if (fk < 0) {
        nyr_hot_abandon("%s calls %s, which neither the live program nor "
                        "this build has",
                        nm, sym);
        failed = true;
        break;
      }
      size_t j = built_ix[fk];
      if (!queued[j]) {
        queued[j] = 1;
        queue[qn++] = j;
        if (nyr_hotrec_intern(g_nyr_hot_emit, sym) < 0) {
          nyr_hot_abandon("allocation");
          failed = true;
        }
      }
    }
  }
  nyr_hotrec_free(built);
  free(built_ix);
  free(queue);
  free(queued);
  if (!failed && g_nyr_hot_retry) {
    nyr_hot_abandon("callers of functions whose facts changed need rebuilding");
    failed = true;
  }
  if (failed)
    return false;
  if (!emitted) {
    nyr_hot_abandon("nothing to emit");
    return false;
  }
  for (size_t i = 0; i < *count; ++i) {
    const char *nm = names[i] ? nyr_hotrec_norm(names[i]) : NULL;
    if (nm && nyr_hotrec_find(g_nyr_hot_emit, nm) >= 0) {
      if (kept != i) {
        funcs[kept] = funcs[i];
        names[kept] = names[i];
        memset(&funcs[i], 0, sizeof(funcs[i]));
        names[i] = NULL;
      }
      ++kept;
    } else {
      nyr_ir_func_free(&funcs[i]);
      memset(&funcs[i], 0, sizeof(funcs[i]));
      names[i] = NULL;
    }
  }
  *count = kept;
  if (nyr_hot_trace())
    fprintf(stderr, "[hot] partial image: %zu function(s)\n", kept);
  return true;
}

/* Record facts of the finished build (full builds: every final function is
 * live code; partial builds: the emitted ones). */
static void nyr_hot_record_calls(nyr_hotrec_t *rec, const nyr_func_t *f,
                                 const char *caller) {
  if (!rec->calls)
    rec->calls = nyr_hotrec_new();
  if (!rec->calls) {
    rec->invalid = true;
    return;
  }
  for (size_t j = 0; j < f->len; ++j) {
    const nyr_inst_t *in = &f->data[j];
    if (in->op != NYIR_CALL || !in->symbol)
      continue;
    const char *callee = nyr_hotrec_norm(in->symbol);
    long k = nyr_hotrec_find(rec, callee);
    if (k >= 0 && rec->fns[k].live &&
        !nyr_hotrec_add_edge(rec->calls, caller, callee))
      rec->invalid = true;
  }
}

static void nyr_hot_record_final(const nyr_func_t *funcs, const char **names,
                                 size_t count, const nyr_func_t *entry) {
  nyr_hotrec_t *rec = g_nyr_hot_build_rec;
  if (!rec)
    return;
  for (size_t i = 0; i < count; ++i) {
    long k = names[i] ? nyr_hotrec_intern(rec, names[i]) : -1;
    if (k >= 0)
      rec->fns[k].live = true;
    else if (names[i])
      rec->invalid = true;
    /*
     * A function creating a closure depends on the lambda: lambda names are
     * not stable across builds, so a lambda that must be rebuilt is rebuilt
     * through the functions that create it (edges creator -> lambda).
     */
    for (size_t j = 0; names[i] && j < funcs[i].len; ++j) {
      const nyr_inst_t *in = &funcs[i].data[j];
      if (in->op == NYIR_ADDR_SYMBOL && in->symbol &&
          nyr_hot_is_lambda(nyr_hotrec_norm(in->symbol)) &&
          !nyr_hotrec_add_edge(rec, names[i], nyr_hotrec_norm(in->symbol)))
        rec->invalid = true;
    }
  }
  /* Direct calls: a rebuilt function whose facts weaken is rebuilt with
   * its callers, which assumed them. */
  for (size_t i = 0; i < count; ++i)
    if (names[i])
      nyr_hot_record_calls(rec, &funcs[i], nyr_hotrec_norm(names[i]));
  if (entry)
    nyr_hot_record_calls(rec, entry, "rt_main");
  for (size_t c = 0; c < nyr_consttab_count(); ++c) {
    const char *cn = NULL;
    int64_t cv = 0;
    if (nyr_consttab_at(c, &cn, &cv) && !nyr_hotrec_set_const(rec, cn, cv))
      rec->invalid = true;
  }
}

/* Merge a rebuild's record into the live program's: union of dependency
 * edges, the strongest facts any live code may assume. */
static void nyr_hot_merge(nyr_hotrec_t *base, const nyr_hotrec_t *add,
                          bool add_live) {
  if (add->invalid) {
    base->invalid = true;
    return;
  }
  for (size_t e = 0; e < add->edge_count; ++e)
    (void)nyr_hotrec_add_edge(base, add->fns[add->edges[e].from].name,
                              add->fns[add->edges[e].to].name);
  if (add->calls && !base->calls)
    base->calls = nyr_hotrec_new();
  for (size_t e = 0; add->calls && base->calls && e < add->calls->edge_count;
       ++e)
    if (!nyr_hotrec_add_edge(base->calls,
                             add->calls->fns[add->calls->edges[e].from].name,
                             add->calls->fns[add->calls->edges[e].to].name))
      base->invalid = true;
  for (size_t i = 0; i < add->fn_count; ++i) {
    const nyr_hotrec_fn_t *a = &add->fns[i];
    if (!a->live)
      continue;
    long k = nyr_hotrec_find(base, a->name);
    if (k < 0 || !base->fns[k].live) {
      if (!add_live)
        continue;
      k = nyr_hotrec_intern(base, a->name);
      if (k < 0) {
        base->invalid = true;
        return;
      }
      nyr_hotrec_fn_t *b = &base->fns[k];
      b->live = true;
      b->target = a->target;
      b->pre = a->pre;
      b->abi = a->abi;
      b->eff_known = a->eff_known;
      b->eff = a->eff;
      b->fresh = a->fresh;
      b->borrow = a->borrow;
      b->passthrough = a->passthrough;
      continue;
    }
    nyr_hotrec_fn_t *b = &base->fns[k];
    if (add_live) {
      b->abi = a->abi;
      b->target = a->target;
      b->pre = a->pre;
    }
    if (a->eff_known) {
      b->eff = b->eff_known ? (b->eff & a->eff) : a->eff;
      b->eff_known = true;
    }
    b->fresh = b->fresh || a->fresh;
    b->borrow |= a->borrow;
    b->passthrough |= a->passthrough;
  }
  for (size_t i = 0; i < add->const_count; ++i)
    (void)nyr_hotrec_set_const(base, add->consts[i].name, add->consts[i].value);
  if (add_live)
    base->sweep = add->sweep;
}

/*
 * A partial build rebuilds each function the way the full build did, so its
 * code and cross-function facts match the live program's: what the full
 * build inlined generally (its bounded target prefix) is inlined generally
 * here, the rest only by the full-program small sweep, if that ran.
 */
/* 0: inlined generally and optimised after inlining; 1: optimised after
 * inlining only; 2: neither (the small sweep only). */
static int nyr_hot_partial_tier(const char *name) {
  const nyr_hotrec_t *live = g_nyr_hot_live_rec;
  if (!live || !name)
    return 0;
  long k = nyr_hotrec_find(live, nyr_hotrec_norm(name));
  if (k < 0 || !live->fns[k].live || live->fns[k].pre)
    return 0;
  return live->fns[k].target ? 1 : 2;
}

static bool nyr_hot_partial_sweep(void) {
  return g_nyr_hot_live_rec && g_nyr_hot_live_rec->sweep;
}

/* Full builds: note the general inlining targets and the sweep. */
static void nyr_hot_note_targets(const char **names, size_t count,
                                 bool pre) {
  pthread_mutex_lock(&g_nyr_hot_build_lock);
  nyr_hotrec_t *rec = g_nyr_hot_build_rec;
  for (size_t i = 0; rec && i < count; ++i) {
    long k = names[i] ? nyr_hotrec_intern(rec, nyr_hotrec_norm(names[i])) : -1;
    if (k >= 0 && pre)
      rec->fns[k].pre = true;
    else if (k >= 0)
      rec->fns[k].target = true;
    else if (names[i])
      rec->invalid = true;
  }
  pthread_mutex_unlock(&g_nyr_hot_build_lock);
}

static void nyr_hot_note_sweep(void) {
  pthread_mutex_lock(&g_nyr_hot_build_lock);
  if (g_nyr_hot_build_rec)
    g_nyr_hot_build_rec->sweep = true;
  pthread_mutex_unlock(&g_nyr_hot_build_lock);
}

bool nyr_hot_build_abandoned(char *reason, size_t reason_len) {
  if (reason && reason_len)
    snprintf(reason, reason_len, "%s", g_nyr_hot_abandon_reason);
  return g_nyr_hot_partial_abandoned && !g_nyr_hot_partial_active;
}

bool nyr_hot_build_partial(void) { return g_nyr_hot_partial_active; }

/* After a failed partial build: true when another attempt, rebuilding more
 * callers, may succeed. Clears the request. */
bool nyr_hot_build_retry(void) {
  bool retry = g_nyr_hot_retry;
  g_nyr_hot_retry = false;
  return retry;
}

/* Forget the callers queued by earlier attempts. */
void nyr_hot_build_retry_reset(void) {
  nyr_hotrec_free(g_nyr_hot_extra);
  g_nyr_hot_extra = NULL;
  g_nyr_hot_retry = false;
}

void nyr_hot_build_commit(const char *cache_path) {
  nyr_hotrec_t *rec = g_nyr_hot_build_rec;
  if (!rec)
    return;
  char base_path[4400];
  bool child = nyr_hot_base_record_path(base_path, sizeof(base_path));
  if (!g_nyr_hot_partial_active && cache_path && *cache_path) {
    char own[4400];
    snprintf(own, sizeof(own), "%s.hotdeps", cache_path);
    if (!nyr_hotrec_save(rec, own) && nyr_hot_trace())
      fprintf(stderr, "[hot] could not save %s\n", own);
  }
  if (child) {
    double t0 = nyr_hot_now();
    /* A partial build loaded the live record already. */
    nyr_hotrec_t *base = (nyr_hotrec_t *)g_nyr_hot_live_rec;
    bool owned = false;
    if (!base) {
      base = nyr_hot_load_live(base_path);
      owned = true;
    }
    if (base) {
      nyr_hot_merge(base, rec, !g_nyr_hot_partial_active);
      if (!nyr_hotrec_save(base, base_path) && nyr_hot_trace())
        fprintf(stderr, "[hot] could not update %s\n", base_path);
      if (owned)
        nyr_hotrec_free(base);
    } else if (!g_nyr_hot_partial_active) {
      /* No live record (an AOT program: its executable came from another
       * route). A full image replaces every function, so after this swap the
       * live code is this build: its record is exact, and the next edit can
       * rebuild incrementally. */
      if (!nyr_hotrec_save(rec, base_path) && nyr_hot_trace())
        fprintf(stderr, "[hot] could not save %s\n", base_path);
    }
    if (nyr_hot_trace())
      fprintf(stderr, "[hot] record update %.3f s\n", nyr_hot_now() - t0);
  }
  nyr_hotrec_free(rec);
  g_nyr_hot_build_rec = NULL;
}
