/* Included by runner.c after the fixture reader. Rebuild the dependency
 * closure before lookup, including negative lookup candidates. Never trust a
 * prior positive edge to prove that a new local shadow has not appeared. */
typedef struct {
  char *name;
  bool embed;
  bool quote;
  bool comma;
} TestImport;

typedef struct {
  TestImport *items;
  size_t len;
  size_t cap;
  bool incomplete;
} TestImports;

typedef struct {
  char *path;
  uint64_t content;
} TestInputEdge;

typedef struct {
  char *env;
  size_t key_len;
  uint64_t image;
} TestConfigEnv;

typedef struct {
  StrVec seen;
  const char *selector;
  ny_strbuf_t graph;
  TestInputEdge *edges;
  size_t edges_len;
  size_t edges_cap;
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

static void test_imports_free(TestImports *v) {
  if (!v) return;
  for (size_t i = 0; i < v->len; ++i)
    free(v->items[i].name);
  free(v->items);
  v->items = NULL;
  v->len = v->cap = 0;
}

static bool test_imports_push(TestImports *v, const char *name, size_t len,
                              bool embed, bool quote, bool comma) {
  if (v->len == v->cap) {
    size_t cap = v->cap ? v->cap * 2 : 8;
    TestImport *items = (TestImport *)realloc(v->items, cap * sizeof(*items));
    if (!items) return false;
    v->items = items;
    v->cap = cap;
  }
  char *copy = (char *)malloc(len + 1);
  if (!copy) return false;
  memcpy(copy, name, len);
  copy[len] = '\0';
  v->items[v->len++] = (TestImport){.name = copy,
                                    .embed = embed,
                                    .quote = quote,
                                    .comma = comma};
  return true;
}

static TestImports *test_imports_clone(const TestImports *src) {
  TestImports *copy = (TestImports *)calloc(1, sizeof(*copy));
  if (!copy) return NULL;
  copy->incomplete = src->incomplete;
  for (size_t i = 0; i < src->len; ++i) {
    TestImport *item = &src->items[i];
    if (!test_imports_push(copy, item->name, strlen(item->name), item->embed,
                           item->quote, item->comma))
      goto fail;
  }
  return copy;
fail:
  test_imports_free(copy);
  free(copy);
  return NULL;
}

static void test_scan_source_c(const char *source, size_t max_name,
                               TestImports *out) {
  const char *p = source;
  while (*p && !out->incomplete) {
    if (*p == ';' && p[1] == '{') {
      const char *end = strstr(p + 2, "};");
      if (!end) {
        out->incomplete = true;
        break;
      }
      p = end + 2;
      continue;
    }
    if (*p == ';') {
      p += strcspn(p, "\n");
      continue;
    }
    if (*p == '"' || *p == '\'') {
      char quote = *p++;
      while (*p && *p != quote && *p != '\n') {
        if (*p == '\\' && p[1]) ++p;
        ++p;
      }
      if (*p == quote) ++p;
      continue;
    }
    if (!isalpha((unsigned char)*p) && *p != '_') {
      ++p;
      continue;
    }
    const char *word = p++;
    while (isalnum((unsigned char)*p) || *p == '_') ++p;
    size_t len = (size_t)(p - word);
    bool embed = len == 5 && !memcmp(word, "embed", 5);
    if (!embed && !(len == 3 && !memcmp(word, "use", 3))) continue;
    p += strspn(p, " \t\r\n");
    if (embed && *p == '(') {
      ++p;
      p += strspn(p, " \t\r\n");
    }
    char quote = (*p == '"' || *p == '\'') ? *p++ : 0;
    const char *start = p;
    if (quote) {
      while (*p && *p != quote && *p != '\n' && *p != '\\') ++p;
      if (*p != quote) {
        out->incomplete = true;
        break;
      }
    } else {
      while (isalnum((unsigned char)*p) || *p == '_' || *p == '.') ++p;
    }
    size_t size = (size_t)(p - start);
    if (!size || size >= max_name || (!quote && embed)) {
      out->incomplete = true;
      break;
    }
    if (quote) ++p;
    bool comma = false;
    if (!embed) {
      const char *next = p + strspn(p, " \t");
      if (*next == ',') comma = true;
    }
    if (!test_imports_push(out, start, size, embed, quote != 0, comma)) {
      out->incomplete = true;
      break;
    }
  }
}

static char *test_imports_encode(const TestImports *v) {
  ny_strbuf_t sb = {0};
  if (!ny_strbuf_append(&sb, v->incomplete ? "bad" : "ok")) {
    ny_strbuf_free(&sb);
    return NULL;
  }
  static const char hex[] = "0123456789abcdef";
  for (size_t i = 0; i < v->len; ++i) {
    TestImport *item = &v->items[i];
    if (!ny_strbuf_appendf(&sb, "\n%c%c%c ", item->embed ? '1' : '0',
                           item->quote ? '1' : '0', item->comma ? '1' : '0')) {
      ny_strbuf_free(&sb);
      return NULL;
    }
    for (const unsigned char *s = (const unsigned char *)item->name; *s; ++s) {
      if (!ny_strbuf_append_c(&sb, hex[*s >> 4]) ||
          !ny_strbuf_append_c(&sb, hex[*s & 15])) {
        ny_strbuf_free(&sb);
        return NULL;
      }
    }
  }
  return ny_strbuf_take(&sb);
}

static int test_hex_value(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  return -1;
}

static void test_format_hex16(uint64_t v, char *out, size_t cap) {
  snprintf(out, cap, "%016" PRIx64, v);
}

static bool test_parse_hex16(const char *s, uint64_t *out) {
  if (!s || strlen(s) != 16) return false;
  uint64_t v = 0;
  for (int i = 0; i < 16; ++i) {
    int d = test_hex_value(s[i]);
    if (d < 0) return false;
    v = (v << 4) | (uint64_t)d;
  }
  *out = v;
  return true;
}

static bool test_write_hex16_field(FILE *f, uint64_t v) {
  char hex[17];
  test_format_hex16(v, hex, sizeof(hex));
  return ny_read_field(f, hex) != 0;
}

static bool test_imports_decode(const char *text, TestImports *out) {
  if (!text) return false;
  if (!strncmp(text, "ok", 2) && text[2] == '\0')
    return true;
  bool bad = !strncmp(text, "bad", 3);
  if (bad && text[3] == '\0') {
    out->incomplete = true;
    return true;
  }
  size_t prefix = bad ? 3 : 2;
  if (text[prefix] != '\n') return false;
  if (bad) {
    out->incomplete = true;
  }
  const char *line = text + prefix + 1;
  while (*line) {
    const char *end = strchr(line, '\n');
    size_t len = end ? (size_t)(end - line) : strlen(line);
    if (len < 5 || line[3] != ' ' || (line[0] != '0' && line[0] != '1') ||
        (line[1] != '0' && line[1] != '1') ||
        (line[2] != '0' && line[2] != '1'))
      return false;
    size_t hex_len = len - 4;
    if (hex_len == 0 || (hex_len & 1)) return false;
    char *name = (char *)malloc(hex_len / 2 + 1);
    if (!name) return false;
    size_t at = 0;
    for (size_t i = 0; i < hex_len; i += 2) {
      int hi = test_hex_value(line[4 + i]);
      int lo = test_hex_value(line[4 + i + 1]);
      if (hi < 0 || lo < 0) {
        free(name);
        return false;
      }
      name[at++] = (char)((hi << 4) | lo);
    }
    name[at] = '\0';
    if (!test_imports_push(out, name, at, line[0] == '1', line[1] == '1',
                           line[2] == '1')) {
      free(name);
      return false;
    }
    free(name);
    if (!end) break;
    line = end + 1;
  }
  return true;
}

typedef struct {
  char *key;
  TestImports imports;
} TestImportCacheEntry;

static TestImportCacheEntry
    test_import_cache[1 << 14];
static size_t test_import_cache_count;

static TestImports *test_imports_scan(const char *key, const char *source,
                                      size_t max_name) {
  for (size_t i = 0; i < test_import_cache_count; ++i) {
    if (strcmp(test_import_cache[i].key, key) == 0)
      return test_imports_clone(&test_import_cache[i].imports);
  }
  TestImports *chosen = (TestImports *)calloc(1, sizeof(*chosen));
  if (!chosen) return NULL;
  test_scan_source_c(source, max_name, chosen);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    char *ref_text = test_imports_encode(chosen);
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (ref_text && batch && reference) {
      int written = fprintf(reference, "%s\n", ref_text) > 0;
      char max_s[32];
      snprintf(max_s, sizeof(max_s), "%zu", max_name);
      char *validated = NULL;
      if (written && ny_read_field(batch, source) &&
          ny_read_field(batch, max_s))
        validated = ny_read_verified(batch, "test-scan", reference);
      if (validated) {
        TestImports parsed = {0};
        if (test_imports_decode(validated, &parsed)) {
          test_imports_free(chosen);
          *chosen = parsed;
        } else {
          test_imports_free(&parsed);
        }
      }
      free(validated);
    }
    if (reference) fclose(reference);
    if (batch) fclose(batch);
    free(ref_text);
  }
#endif
  if (test_import_cache_count <
      sizeof(test_import_cache) / sizeof(test_import_cache[0])) {
    TestImports *copy = test_imports_clone(chosen);
    char *key_copy = strdup(key);
    if (copy && key_copy) {
      test_import_cache[test_import_cache_count++] =
          (TestImportCacheEntry){.key = key_copy, .imports = *copy};
      free(copy);
    } else {
      if (copy) {
        test_imports_free(copy);
        free(copy);
      }
      free(key_copy);
    }
  }
  return chosen;
}

static bool test_input_edge_add(TestInputs *g, const char *path,
                                uint64_t content) {
  if (g->edges_len == g->edges_cap) {
    size_t cap = g->edges_cap ? g->edges_cap * 2 : 8;
    TestInputEdge *edges =
        (TestInputEdge *)realloc(g->edges, cap * sizeof(*edges));
    if (!edges) return false;
    g->edges = edges;
    g->edges_cap = cap;
  }
  char *copy = strdup(path);
  if (!copy) return false;
  g->edges[g->edges_len++] =
      (TestInputEdge){.path = copy, .content = content};
  return true;
}

static void test_config_env_free(TestConfigEnv *items, size_t len) {
  for (size_t i = 0; i < len; ++i) free(items[i].env);
  free(items);
}

static bool test_config_env_push(TestConfigEnv **items, size_t *len,
                                 size_t *cap, const char *env, size_t key_len,
                                 uint64_t image) {
  if (*len == *cap) {
    size_t next = *cap ? *cap * 2 : 8;
    TestConfigEnv *grown =
        (TestConfigEnv *)realloc(*items, next * sizeof(**items));
    if (!grown) return false;
    *items = grown;
    *cap = next;
  }
  char *copy = strdup(env);
  if (!copy) return false;
  (*items)[*len] = (TestConfigEnv){.env = copy, .key_len = key_len, .image = image};
  ++*len;
  return true;
}

static uint64_t test_configuration_worker(
    int timeout, uint64_t exe_hash, const char *triple, const char *emulator,
    uint64_t emu_hash, const TestConfigEnv *env_images, size_t env_img_count,
    const StrVec *keys, const StrVec *core, const uint64_t *core_contents,
    uint64_t ref) {
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    if (env_img_count > 100000 || keys->len > 100000 || core->len > 100000)
      return ref;
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = fprintf(reference, "%016" PRIx64 "\n", ref) > 0;
      int ok = written && test_write_hex16_field(batch, (uint64_t)timeout) &&
               test_write_hex16_field(batch, exe_hash) &&
               ny_read_field(batch, triple ? "1" : "0") &&
               ny_read_field(batch, triple ? triple : "") &&
               ny_read_field(batch, emulator ? "1" : "0") &&
               ny_read_field(batch, emulator ? emulator : "") &&
               test_write_hex16_field(batch, emu_hash) &&
               test_write_hex16_field(batch, (uint64_t)env_img_count);
      for (size_t i = 0; ok && i < env_img_count; ++i)
        ok = ny_read_field(batch, env_images[i].env) &&
             test_write_hex16_field(batch, (uint64_t)env_images[i].key_len) &&
             test_write_hex16_field(batch, env_images[i].image);
      ok = ok && test_write_hex16_field(batch, (uint64_t)keys->len);
      for (size_t i = 0; ok && i < keys->len; ++i)
        ok = ny_read_field(batch, keys->items[i]) != 0;
      ok = ok && test_write_hex16_field(batch, (uint64_t)core->len);
      for (size_t i = 0; ok && i < core->len; ++i)
        ok = ny_read_field(batch, core->items[i]) &&
             test_write_hex16_field(batch, core_contents[i]);
      char *validated =
          ok ? ny_read_verified(batch, "test-config", reference) : NULL;
      fclose(reference);
      fclose(batch);
      if (validated) {
        uint64_t result = ref;
        bool valid = test_parse_hex16(validated, &result);
        free(validated);
        if (valid) return result;
      }
      return ref;
    }
    if (reference) fclose(reference);
    if (batch) fclose(batch);
  }
#endif
  return ref;
}

static uint64_t test_configuration(int timeout, const char *triple,
                                   const char *emulator) {
  uint64_t exe_hash = file_content_hash(ny_get_executable_path());
  uint64_t emu_hash = emulator ? file_content_hash(emulator) : 0;
  /* The build driver gives each invocation its own trace directory and
   * frozen binaries. Hash the images, not the ephemeral snapshot names. */
#ifdef _WIN32
  char **env = _environ;
#else
  extern char **environ;
  char **env = environ;
#endif
  StrVec keys = {0};
  TestConfigEnv *env_images = NULL;
  size_t env_img_count = 0, env_img_cap = 0;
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
        if (!test_config_env_push(&env_images, &env_img_count, &env_img_cap,
                                  *env, n, image)) {
          test_config_env_free(env_images, env_img_count);
          sv_free(&keys);
          return 0;
        }
        continue;
      }
    }
#undef INPUT_KEY
    sv_push(&keys, *env);
  }
  if (keys.len) qsort(keys.items, keys.len, sizeof(char *), path_lex_cmp);
  /* The implicit prelude and re-exports can pull in modules with no use
   * directive in the fixture. Treat the source library as one input. */
  StrVec core = {0};
  if (!test_collect_native("core", &core, false)) {
    test_config_env_free(env_images, env_img_count);
    sv_free(&keys);
    return 0;
  }
  uint64_t *core_contents =
      (uint64_t *)calloc(core.len ? core.len : 1, sizeof(uint64_t));
  if (!core_contents) {
    test_config_env_free(env_images, env_img_count);
    sv_free(&keys);
    sv_free(&core);
    return 0;
  }
  uint64_t h = ny_hash64_u64(exe_hash, timeout);
  if (triple) h = ny_hash64_u64(h, ny_hash64_cstr(triple));
  if (emulator) {
    h = ny_hash64_u64(h, ny_hash64_cstr(emulator));
    h = ny_hash64_u64(h, emu_hash);
  }
  for (size_t i = 0; i < env_img_count; ++i)
    h ^= ny_hash64_u64(ny_hash64(env_images[i].env, env_images[i].key_len),
                       env_images[i].image);
  for (size_t i = 0; i < keys.len; ++i)
    h = ny_hash64_u64(h, ny_hash64_cstr(keys.items[i]));
  for (size_t i = 0; i < core.len; ++i) {
    uint64_t content = file_content_hash(core.items[i]);
    core_contents[i] = content;
    if (!content) { h = 0; break; }
    h = ny_hash64_u64(ny_hash64_u64(h, ny_hash64_cstr(core.items[i])), content);
  }
  h = test_configuration_worker(timeout, exe_hash, triple, emulator, emu_hash,
                                env_images, env_img_count, &keys, &core,
                                core_contents, h);
  free(core_contents);
  test_config_env_free(env_images, env_img_count);
  sv_free(&keys);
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
  if (!test_input_edge_add(g, file, content)) {
    g->incomplete = true;
    return false;
  }
  if (!ny_strbuf_appendf(&g->graph, "%d:%016" PRIx64 ":%s|", depth, content,
                         file))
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
  const char *cache_key = !depth && shape && g->selector ? g->selector : file;
  TestImports *imports = test_imports_scan(cache_key, source, PATH_MAX / 2);
  if (!imports) {
    g->incomplete = true;
    free(source);
    return false;
  }
  for (size_t ti = 0; ti < imports->len && !g->incomplete; ++ti) {
    TestImport *imp = &imports->items[ti];
    char name[PATH_MAX], path[PATH_MAX];
    size_t size = strlen(imp->name);
    memcpy(name, imp->name, size + 1);
    if (imp->embed) {
      bool found = test_input_edge(g, name, depth + 1, true);
      if (snprintf(path, sizeof(path), "%s/%s", dir, name) >= (int)sizeof(path))
        g->incomplete = true;
      else if (!test_input_edge(g, path, depth + 1, true) && !found)
        g->incomplete = true;
      continue;
    }
    bool core = !strcmp(name, "core") || !strncmp(name, "core.", 5);
    if (nyt_ends_with(name, ".ny")) name[size - 3] = 0;
    else if (!imp->quote)
      for (char *q = name; *q; ++q) if (*q == '.') *q = '/';
    bool found = false;
    const char *suffixes[] = {".ny", "/mod.ny", ".nshape", "/mod.nshape"};
    for (int i = 0; i < (shape ? 4 : 2); ++i) {
      if (snprintf(path, sizeof(path), "%s/%s%s", dir, name, suffixes[i]) >=
          (int)sizeof(path)) { g->incomplete = true; break; }
      if (test_input_edge(g, path, depth + 1, false)) found = true;
    }
    if (!found && !core) g->incomplete = true; /* package/remote resolver */
    if (imp->comma) g->incomplete = true;
  }
  if (imports->incomplete) g->incomplete = true;
  test_imports_free(imports);
  free(imports);
  free(source);
  return true;
}

static uint64_t test_input_fingerprint(uint64_t prefix, uint64_t config,
                                       bool incomplete,
                                       const TestInputEdge *edges, size_t count,
                                       uint64_t ref) {
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = ref ? fprintf(reference, "1\n%016" PRIx64 "\n", ref) > 0
                        : fputs("0\n", reference) >= 0;
      char prefix_hex[17], config_hex[17];
      snprintf(prefix_hex, sizeof(prefix_hex), "%016" PRIx64, prefix);
      snprintf(config_hex, sizeof(config_hex), "%016" PRIx64, config);
      int ok = written && ny_read_field(batch, prefix_hex) &&
               ny_read_field(batch, config_hex) &&
               ny_read_field(batch, incomplete ? "1" : "0");
      for (size_t i = 0; ok && i < count; ++i) {
        char content_hex[17];
        snprintf(content_hex, sizeof(content_hex), "%016" PRIx64,
                 edges[i].content);
        ok = ny_read_field(batch, edges[i].path) &&
             ny_read_field(batch, content_hex);
      }
      char *validated =
          ok ? ny_read_verified(batch, "test-fingerprint", reference) : NULL;
      fclose(reference);
      fclose(batch);
      if (validated) {
        uint64_t result = ref;
        bool malformed = false;
        if (validated[0] == '0' && validated[1] == '\0') {
          result = 0;
        } else if (validated[0] == '1' && validated[1] == '\n' &&
                   strlen(validated + 2) == 16) {
          char *end = NULL;
          result = strtoull(validated + 2, &end, 16);
          if (end != validated + 18) malformed = true;
        } else {
          malformed = true;
        }
        free(validated);
        if (!malformed) return result;
      }
      return ref;
    }
    if (reference) fclose(reference);
    if (batch) fclose(batch);
  }
#endif
  return ref;
}

static uint64_t test_signature_bin_fold(uint64_t bin, uint64_t full,
                                        uint64_t fmt, uint64_t worker,
                                        uint64_t ref) {
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = fprintf(reference, "%016" PRIx64 "\n", ref) > 0;
      int ok = written && test_write_hex16_field(batch, bin) &&
               test_write_hex16_field(batch, full) &&
               test_write_hex16_field(batch, fmt) &&
               test_write_hex16_field(batch, worker);
      char *validated =
          ok ? ny_read_verified(batch, "test-sig-bin", reference) : NULL;
      fclose(reference);
      fclose(batch);
      if (validated) {
        uint64_t result = ref;
        bool valid = test_parse_hex16(validated, &result);
        free(validated);
        if (valid) return result;
      }
      return ref;
    }
    if (reference) fclose(reference);
    if (batch) fclose(batch);
  }
#endif
  return ref;
}

static uint64_t test_signature_prefix_worker(const char *path,
                                             const uint64_t hashes[4],
                                             const char *mode, uint64_t ref) {
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = fprintf(reference, "%016" PRIx64 "\n", ref) > 0;
      char bin_hex[17], std_path_hex[17], std_bc_hex[17];
      test_format_hex16(hashes[1], bin_hex, sizeof(bin_hex));
      test_format_hex16(hashes[2], std_path_hex, sizeof(std_path_hex));
      test_format_hex16(hashes[3], std_bc_hex, sizeof(std_bc_hex));
      int ok = written && ny_read_field(batch, path) &&
               ny_read_field(batch, bin_hex) &&
               ny_read_field(batch, std_path_hex) &&
               ny_read_field(batch, std_bc_hex) &&
               ny_read_field(batch, mode);
      char *validated =
          ok ? ny_read_verified(batch, "test-sig-batch", reference) : NULL;
      fclose(reference);
      fclose(batch);
      if (validated) {
        uint64_t result = ref;
        bool valid = test_parse_hex16(validated, &result);
        free(validated);
        if (valid) return result;
      }
      return ref;
    }
    if (reference) fclose(reference);
    if (batch) fclose(batch);
  }
#endif
  return ref;
}

static uint64_t test_input_signature(const char *path, uint64_t h) {
  char file[PATH_MAX];
  const char *name;
  shape_path_split(path, file, sizeof(file), &name);
  TestInputs g = {.selector = name ? path : NULL};
  bool ok = test_input_edge(&g, file, 0, false);
  uint64_t result = 0;
  if (ok && !g.incomplete && test_config) {
    uint64_t ref = ny_hash64_u64(h, test_config);
    for (size_t i = 0; i < g.edges_len; ++i)
      ref = ny_hash64_u64(
          ny_hash64_u64(ref, ny_hash64_cstr(g.edges[i].path)),
          g.edges[i].content);
    result = test_input_fingerprint(h, test_config, false, g.edges,
                                    g.edges_len, ref);
  }
  for (size_t i = 0; i < g.edges_len; ++i)
    free(g.edges[i].path);
  free(g.edges);
  sv_free(&g.seen);
  ny_strbuf_free(&current_graph);
  current_graph = g.graph;
  return result;
}
