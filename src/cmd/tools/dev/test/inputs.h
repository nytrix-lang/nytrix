/* Included by runner.c after the fixture reader. Rebuild the dependency
 * closure before lookup, including negative lookup candidates. Never trust a
 * prior positive edge to prove that a new local shadow has not appeared. */
typedef struct {
  StrVec seen;
  const char *selector;
  ny_strbuf_t graph;
  uint64_t hash;
  bool incomplete;
} TestInputs;

static uint64_t test_config;
static bool changed_only;
static size_t test_hits, test_affected;
static StrVec force_files;
static ny_strbuf_t current_graph;

static bool test_forced(const char *p) {
  if (!changed_only) return false;
  char file[PATH_MAX];
  const char *name;
  shape_path_split(p, file, sizeof(file), &name);
  for (size_t i = 0; i < force_files.len; ++i)
    if (!strcmp(p, force_files.items[i]) || !strcmp(file, force_files.items[i]))
      return true;
  return false;
}

static uint64_t test_configuration(int timeout, const char *triple,
                                   const char *emulator) {
  uint64_t h = ny_hash64_u64(file_content_hash(ny_get_executable_path()), timeout);
  if (triple) h = ny_hash64_u64(h, ny_hash64_cstr(triple));
  if (emulator) {
    h = ny_hash64_u64(h, ny_hash64_cstr(emulator));
    h = ny_hash64_u64(h, file_content_hash(emulator));
  }
  /* The build driver gives each invocation its own trace directory and
   * frozen binaries. Hash the images, not the ephemeral snapshot names. */
#ifdef _WIN32
  char **env = _environ;
#else
  extern char **environ;
  char **env = environ;
#endif
  StrVec keys = {0};
  for (; env && *env; ++env) {
    const char *eq = strchr(*env, '=');
    if (!eq) continue;
    size_t n = eq - *env;
#define INPUT_KEY(k) (n == sizeof(k)-1 && !memcmp(*env, k, n))
    if (INPUT_KEY("_") || INPUT_KEY("NYTRIX_TEST_TRACE_DIR") ||
        INPUT_KEY("NYTRIX_TEST_PROFILE_JSON") || INPUT_KEY("NYTRIX_TEST_DIAG_DIR"))
      continue;
    if ((n >= 4 && !memcmp(eq-4, "_BIN", 4)) ||
        INPUT_KEY("NYTRIX_TEST_HOST_CC") || INPUT_KEY("NYTRIX_TEST_CORE_BC")) {
      uint64_t image = file_content_hash(eq+1);
      if (image) {
        h ^= ny_hash64_u64(ny_hash64(*env, n), image);
        continue;
      }
    }
#undef INPUT_KEY
    sv_push(&keys, *env);
  }
  if (keys.len) qsort(keys.items, keys.len, sizeof(char *), path_lex_cmp);
  for (size_t i = 0; i < keys.len; ++i)
    h = ny_hash64_u64(h, ny_hash64_cstr(keys.items[i]));
  sv_free(&keys);
  /* The implicit prelude and re-exports can pull in modules with no use
   * directive in the fixture. Treat the source library as one input. */
  StrVec core = {0};
  if (!test_collect_native("core", &core, false)) return 0;
  for (size_t i = 0; i < core.len; ++i) {
    uint64_t content = file_content_hash(core.items[i]);
    if (!content) { h = 0; break; }
    h = ny_hash64_u64(ny_hash64_u64(h, ny_hash64_cstr(core.items[i])), content);
  }
  sv_free(&core);
  return h;
}

static bool test_input_edge(TestInputs *g, const char *file, int depth,
                            bool asset) {
  if (g->incomplete || depth > 64 || g->seen.len >= 1024 ||
      strpbrk(file, "\n\r\t") || strlen(file) >= PATH_MAX-16) {
    g->incomplete = true;
    return false;
  }
  size_t before = g->seen.len;
  sv_push_unique(&g->seen, file);
  if (before == g->seen.len) return nyt_is_file(file);
  uint64_t content = file_content_hash(file);
  g->hash = ny_hash64_u64(ny_hash64_u64(g->hash, ny_hash64_cstr(file)), content);
  if (!ny_strbuf_appendf(&g->graph, "%d:%016" PRIx64 ":%s|", depth, content, file))
    g->incomplete = true;
  if (!content) {
    if (nyt_is_file(file)) g->incomplete = true;
    return false;
  }
  if (asset) return true;
  bool shape = nyt_ends_with(file, ".nshape");
  char *source = !depth && shape && g->selector
                     ? shape_source_block(g->selector, "ny")
                     : read_whole_file(file);
  if (!source) { g->incomplete = true; return false; }
  char dir[PATH_MAX];
  snprintf(dir, sizeof(dir), "%s", file);
  char *slash = strrchr(dir, '/');
  if (slash) *slash = 0;
  else strcpy(dir, ".");
  for (const char *p = source; *p && !g->incomplete;) {
    if (*p == ';' && p[1] == '{') {
      const char *end = strstr(p+2, "};");
      if (!end) { g->incomplete = true; break; }
      p = end+2;
      continue;
    }
    if (*p == ';') { p += strcspn(p, "\n"); continue; }
    if (*p == '"' || *p == '\'') {
      char quote = *p++;
      while (*p && *p != quote && *p != '\n') {
        if (*p == '\\' && p[1]) ++p;
        ++p;
      }
      if (*p == quote) ++p;
      continue;
    }
    if (!isalpha((unsigned char)*p) && *p != '_') { ++p; continue; }
    const char *word = p++;
    while (isalnum((unsigned char)*p) || *p == '_') ++p;
    size_t len = p-word;
    bool embed = len == 5 && !memcmp(word, "embed", 5);
    if (!embed && !(len == 3 && !memcmp(word, "use", 3))) continue;
    p += strspn(p, " \t\r\n");
    if (embed && *p == '(') { ++p; p += strspn(p, " \t\r\n"); }
    char quote = (*p == '"' || *p == '\'') ? *p++ : 0;
    const char *start = p;
    if (quote) {
      while (*p && *p != quote && *p != '\n' && *p != '\\') ++p;
      if (*p != quote) { g->incomplete = true; break; }
    } else {
      while (isalnum((unsigned char)*p) || *p == '_' || *p == '.') ++p;
    }
    size_t size = p-start;
    if (!size || size >= PATH_MAX/2 || (!quote && embed)) {
      g->incomplete = true;
      break;
    }
    char name[PATH_MAX], path[PATH_MAX];
    memcpy(name, start, size);
    name[size] = 0;
    if (quote) ++p;
    if (embed) {
      bool found = test_input_edge(g, name, depth+1, true);
      if (snprintf(path, sizeof(path), "%s/%s", dir, name) >= (int)sizeof(path))
        g->incomplete = true;
      else if (!test_input_edge(g, path, depth+1, true) && !found)
        g->incomplete = true;
      continue;
    }
    bool core = !strcmp(name, "core") || !strncmp(name, "core.", 5);
    if (nyt_ends_with(name, ".ny")) name[size-3] = 0;
    else if (!quote)
      for (char *q = name; *q; ++q) if (*q == '.') *q = '/';
    bool found = false;
    const char *suffixes[] = {".ny", "/mod.ny", ".nshape", "/mod.nshape"};
    for (int i = 0; i < (shape ? 4 : 2); ++i) {
      if (snprintf(path, sizeof(path), "%s/%s%s", dir, name, suffixes[i]) >=
          (int)sizeof(path)) { g->incomplete = true; break; }
      if (test_input_edge(g, path, depth+1, false)) found = true;
    }
    if (!found && !core) g->incomplete = true; /* package/remote resolver */
    const char *next = p + strspn(p, " \t");
    if (*next == ',') g->incomplete = true;
  }
  free(source);
  return true;
}

static uint64_t test_input_signature(const char *path, uint64_t h) {
  char file[PATH_MAX];
  const char *name;
  shape_path_split(path, file, sizeof(file), &name);
  TestInputs g = {.hash = ny_hash64_u64(h, test_config), .selector = name ? path : NULL};
  bool ok = test_input_edge(&g, file, 0, false);
  sv_free(&g.seen);
  ny_strbuf_free(&current_graph);
  current_graph = g.graph;
  return ok && !g.incomplete && test_config ? g.hash : 0;
}
