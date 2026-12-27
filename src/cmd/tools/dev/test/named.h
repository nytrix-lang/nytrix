/* Test-only declarations. The runner consumes the header, then the ordinary
 * compiler checks and lowers the selected body as a Ny function. */
typedef struct NamedCase {
  struct NamedCase *next;
  char *selector, *source;
  int timeout;
  bool budget;
} NamedCase;

static NamedCase *named_cases;
static const char *name_filter, *tag_filter;
static bool list_cases;
static size_t named_matches;

static NamedCase *named_find(const char *selector) {
  for (NamedCase *c = named_cases; c; c = c->next)
    if (!strcmp(c->selector, selector)) return c;
  return NULL;
}

static void named_free(void) {
  while (named_cases) {
    NamedCase *c = named_cases;
    named_cases = c->next;
    free(c->source);
    free(c->selector);
    free(c);
  }
}

static const char *named_space(const char *s) {
  for (;;) {
    s += strspn(s, " \t\r\n");
    if (*s != ';') return s;
    if (s[1] == '{') {
      const char *end = strstr(s+2, "};");
      if (!end) return s;
      s = end+2;
      continue;
    }
    s += strcspn(s, "\n");
  }
}

static const char *named_literal(const char *p, char *out, size_t cap) {
  p = named_space(p);
  if (*p++ != '"') return NULL;
  size_t n = strcspn(p, "\"\r\n\t\\");
  if (p[n] != '"' || !n || n >= cap) return NULL;
  memcpy(out, p, n);
  out[n] = 0;
  return p+n+1;
}

/* Return the start of the next declaration, or the end of one body. */
static const char *named_scan(const char *s, bool body) {
  int depth = 0;
  while (*s) {
    if (*s == ';') {
      const char *next = named_space(s);
      if (s == next) return NULL;
      s = next;
      continue;
    }
    if (*s == '"' || *s == '\'' || *s == '`') {
      char q = *s++;
      bool triple = *s == q && s[1] == q;
      if (triple) s += 2;
      while (*s && !(*s == q && (!triple || (s[1] == q && s[2] == q)))) {
        if (*s == '\\' && s[1]) ++s;
        ++s;
      }
      if (!*s) return NULL;
      s += triple ? 3 : 1;
    } else if (*s == '{') {
      ++depth;
      ++s;
    } else if (*s == '}') {
      ++s;
      if (--depth < 0) return NULL;
      if (body && !depth) return s;
    } else if (isalpha((unsigned char)*s) || *s == '_') {
      const char *word = s++;
      while (isalnum((unsigned char)*s) || *s == '_') ++s;
      if (!depth && !body && s-word == 4 && !memcmp(word, "test", 4) &&
          *named_space(s) == '"') return word;
    } else ++s;
  }
  return NULL;
}

static bool named_read(const char *file, const char *exact, StrVec *out) {
  char *src = read_whole_file(file);
  const char *first = src ? named_scan(src, false) : NULL;
  const char *p = first;
  if (!first || strpbrk(file, "\"\r\n")) goto invalid;
  while (*p) {
    char name[192], tag[96] = "", reason[256] = "", path[PATH_MAX];
    int budget = -1, timeout = 0;
    if (strncmp(p, "test", 4) || !isspace((unsigned char)p[4])) goto invalid;
    p = named_literal(p+4, name, sizeof(name));
    if (!p || strpbrk(name, "/:") || snprintf(path, sizeof(path), "%s:%s",
        file, name) >= (int)sizeof(path) || named_find(path)) goto invalid;
    while (*(p = named_space(p)) != '{') {
      if (!strncmp(p, "tag ", 4) && !tag[0])
        p = named_literal(p+4, tag, sizeof(tag));
      else if (!strncmp(p, "skip ", 5) && !reason[0])
        p = named_literal(p+5, reason, sizeof(reason));
      else {
        bool time = !strncmp(p, "timeout ", 8) && !timeout;
        if (!time && (strncmp(p, "budget ", 7) || budget >= 0)) goto invalid;
        p = named_space(p + (time ? 8 : 7));
        if (!isdigit((unsigned char)*p)) goto invalid;
        char *end;
        long value = strtol(p, &end, 10);
        if (value > INT_MAX || (time && (value < 1 || value > NY_TEST_MAX_TIMEOUT_SEC)) ||
            (!isspace((unsigned char)*end) && *end != '{')) goto invalid;
        if (time) timeout = (int)value;
        else budget = (int)value;
        p = end;
      }
      if (!p) goto invalid;
    }
    const char *body = p;
    p = named_scan(body, true);
    if (!p) goto invalid;
    NamedCase *c = calloc(1, sizeof(*c));
    if (!c || !(c->selector = strdup(path))) { free(c); goto invalid; }
    c->next = named_cases;
    named_cases = c;
    c->timeout = timeout;
    c->budget = budget >= 0;
    if ((!exact || !strcmp(exact, name)) && (!name_filter || strstr(name, name_filter)) &&
        (!tag_filter || !strcmp(tag_filter, tag))) {
      ++named_matches;
      if (reason[0] || list_cases)
        printf("%s%s%s%s%s\n", path, tag[0] ? " tag " : "", tag,
               reason[0] ? " skipped: " : "", reason);
      else {
        int line = 1;
        for (const char *q = src; q < body; ++q) if (*q == '\n') ++line;
        ny_strbuf_t b = {0};
        bool ok = ny_strbuf_appendf(&b, "#line 1 \"%s\"\n%.*s\n#line %d \"%s\"\n"
             "fn __ny_test_case() %.*s\n", file, (int)(first-src), src,
             line, file, (int)(p-body), body);
        if (c->budget)
          ok = ok && ny_strbuf_append(&b,
            "def int __ny_probe_start = __runtime_alloc_count()\n"
            "def __ny_probe = malloc(37)\n"
            "def int __ny_probe_end = __runtime_alloc_count()\n"
            "free(__ny_probe)\n"
            "assert(__ny_probe_end > __ny_probe_start, \"allocation instrumentation unavailable\")\n"
            "def int __ny_before = __runtime_alloc_count()\n");
        ok = ok && ny_strbuf_append(&b, "__ny_test_case()\n");
        if (c->budget)
          ok = ok && ny_strbuf_appendf(&b,
             "def int __ny_used = __runtime_alloc_count() - __ny_before\n"
             "assert(__ny_used >= 0 && __ny_used <= %d, \"allocation budget %d exceeded, used \" + to_str(__ny_used))\n"
             "print(\"ny-budget-complete\")\n", budget, budget);
        if (!ok) { ny_strbuf_free(&b); goto invalid; }
        c->source = ny_strbuf_take(&b);
        sv_push(out,path);
      }
    }
    p = named_space(p);
  }
  free(src);
  return true;
invalid:
  fprintf(stderr, "%s: invalid or duplicate test declaration near byte %zu\n",
          file, p && src ? (size_t)(p-src) : 0);
  free(src);
  return false;
}

static int named_expand(StrVec *files) {
  StrVec out = {0};
  bool focused = list_cases || tag_filter || name_filter;
  for (size_t i = 0; i < files->len; ++i) {
    const char *file = files->items[i];
    char base[PATH_MAX];
    const char *exact;
    shape_path_split(file, base, sizeof(base), &exact);
    if (nyt_ends_with(base, ".test.ny")) {
      size_t before = named_matches;
      if (!named_read(base, exact, &out)) { sv_free(&out); return 2; }
      if (exact && before == named_matches) {
        fprintf(stderr, "ny-test: no matching named test %s\n", file);
        sv_free(&out);
        return 2;
      }
    } else if (!focused) sv_push(&out, file);
  }
  sv_free(files);
  *files = out;
  if (focused && !named_matches) {
    fputs("ny-test: no matching named tests\n", stderr);
    return 2;
  }
  return 0;
}

static bool named_token(const char *token) {
  if (strncmp(token, "nv1.", 4) || strlen(token) > 90200) return false;
  const char *p = token+4;
  long width = 0;
  for (int i = 0; i <= 8192; ++i) {
    if (!isdigit((unsigned char)*p)) return false;
    char *end;
    errno = 0;
    long x = strtol(p, &end, 10);
    if (errno || end-p > 10 || x > 2147483646L) return false;
    if (!i) {
      if (x > 1073741823) return false;
    } else if (i & 1) {
      if (!x) return false;
      width = x;
    } else if (x >= width) return false;
    if (!*end) return !(i & 1);
    if (*end != '.') return false;
    p = end+1;
  }
  return false;
}

static void named_replay(const NamedCase *c, const char *capture) {
  char *output = read_whole_file(capture);
  char *p = output ? strstr(output, "Replay with --replay ") : NULL;
  if (p) {
    p += strlen("Replay with --replay ");
    p += strspn(p, " ");
    p[strcspn(p, " \t\r\n")] = 0;
    if (named_token(p)) {
      fprintf(stderr, "Replay: ny test --replay %s '", p);
      for (const char *q = c->selector; *q; ++q) {
        if (*q == '\'') fputs("'\\''", stderr);
        else fputc(*q, stderr);
      }
      fputs("'\n", stderr);
    }
  }
  free(output);
}
