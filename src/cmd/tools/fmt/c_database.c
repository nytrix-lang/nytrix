/*
 * Compilation database decoding and shell-free GCC analyzer invocation.
 */
static void fmt_db_ws(const char **p) {
  while (isspace((unsigned char)**p))
    ++*p;
}

static int fmt_db_take(const char **p, char c) {
  if (**p != c)
    return 0;
  ++*p;
  return 1;
}

static char *fmt_db_string(const char **cursor) {
  const char *p = *cursor;
  if (*p != '"')
    return NULL;
  ++p;
  const char *end = p;
  while (*end && *end != '"') {
    if (*end++ == '\\' && *end)
      ++end;
  }
  char *out = malloc((size_t)(end - p) + 1);
  if (!out)
    return NULL;
  size_t n = 0;
  while (*p && *p != '"') {
    unsigned char c = (unsigned char)*p++;
    if (c < 32)
      goto bad;
    if (c == '\\') {
      c = (unsigned char)*p++;
      switch (c) {
      case '"':
      case '\\':
      case '/':
        break;
      case 'b':
        c = '\b';
        break;
      case 'f':
        c = '\f';
        break;
      case 'n':
        c = '\n';
        break;
      case 'r':
        c = '\r';
        break;
      case 't':
        c = '\t';
        break;
      case 'u': {
        unsigned code = 0;
        for (int i = 0; i < 4; ++i) {
          unsigned char h = (unsigned char)*p;
          if (!isxdigit(h))
            goto bad;
          ++p;
          code = code * 16 + (h <= '9' ? h - '0' : (unsigned)(tolower(h) - 'a' + 10));
        }
        /*
         * Reject embedded NUL and surrogate code units rather than alter paths.
         */
        if (!code || (code >= 0xd800 && code <= 0xdfff))
          goto bad;
        if (code >= 0x800)
          out[n++] = (char)(0xe0 | (code >> 12));
        if (code >= 0x80)
          out[n++] =
              (char)((code >= 0x800 ? 0x80 : 0xc0) | ((code >> 6) & (code >= 0x800 ? 0x3f : 0x1f)));
        c = code >= 0x80 ? (unsigned char)(0x80 | (code & 0x3f)) : (unsigned char)code;
        break;
      }
      default:
        goto bad;
      }
    }
    out[n++] = (char)c;
  }
  if (*p != '"')
    goto bad;
  out[n] = 0;
  *cursor = p + 1;
  return out;
bad:
  free(out);
  return NULL;
}

/*
 * Decode quoting only. No shell is invoked and no substitutions are evaluated.
 */
static int fmt_db_command(const char *p, StrVec *args) {
  char *word = malloc(strlen(p) + 1);
  if (!word)
    return 0;
  while (*p) {
    while (isspace((unsigned char)*p))
      ++p;
    if (!*p)
      break;
    size_t n = 0;
    char quote = 0;
    while (*p && (quote || !isspace((unsigned char)*p))) {
      char c = *p++;
      if (c == quote)
        quote = 0;
      else if (!quote && (c == '\'' || c == '"'))
        quote = c;
      else if (c == '\\' && quote != '\'') {
        if (!*p)
          goto bad;
        if (quote == '"' && !strchr("$`\"\\\n", *p))
          word[n++] = '\\';
        word[n++] = *p++;
      } else {
        /*
         * Shell expansion would make the compiler flags ambiguous.
         */
        if (quote != '\'' && (c == '$' || c == '`'))
          goto bad;
        if (!quote && strchr(";|&<>\n", c))
          goto bad;
        word[n++] = c;
      }
    }
    if (quote)
      goto bad;
    word[n] = 0;
    sv_push(args, word);
  }
  free(word);
  return args->len > 0;
bad:
  free(word);
  return 0;
}

static int fmt_gcc_entry(const char *directory, const char *file, StrVec *raw,
                         const StrVec *selected, size_t *matched) {
  if (!directory || !file || !raw->len)
    return 2;
  char root[PATH_MAX];
  if (!getcwd(root, sizeof(root)) || chdir(directory) != 0)
    return 2;
  struct stat source;
  int wanted = 0;
  if (stat(file, &source) == 0) {
    for (size_t i = 0; i < selected->len; ++i) {
      char path[PATH_MAX];
      int n = snprintf(path, sizeof(path), "%s/%s", root, selected->items[i]);
      const char *candidate = selected->items[i][0] == '/' ? selected->items[i] : path;
      struct stat target;
      if (n > 0 && (size_t)n < sizeof(path) && stat(candidate, &target) == 0 &&
          source.st_dev == target.st_dev && source.st_ino == target.st_ino) {
        wanted = 1;
        break;
      }
    }
  }
  int rc = 0;
  if (wanted) {
    ++*matched;
    const char **args = calloc(raw->len + 16, sizeof(*args));
    if (!args) {
      rc = 2;
      goto done;
    }
    size_t n = 0;
    args[n++] = "gcc";
    args[n++] = "-fanalyzer";
    args[n++] = "-Werror";
    args[n++] = "-Wformat=2";
    args[n++] = "-Wshadow";
    args[n++] = "-Wnull-dereference";
    args[n++] = "-Wstrict-prototypes";
    for (size_t i = 1; i < raw->len; ++i) {
      const char *a = raw->items[i];
      if (!strcmp(a, "-o") || !strcmp(a, "-MF") || !strcmp(a, "-MT") || !strcmp(a, "-MQ")) {
        if (++i == raw->len) {
          free(args);
          rc = 2;
          goto done;
        }
      } else if (!strcmp(a, "-fsyntax-only") || !strcmp(a, "-E") || !strcmp(a, "-S") ||
                 !strcmp(a, "-c") || !strcmp(a, "-MD") || !strcmp(a, "-MMD") || !strcmp(a, "-MP") ||
                 !strcmp(a, "-fcolor-diagnostics") || !strncmp(a, "-Wno-gnu-", 9) ||
                 !strcmp(a, "-Wno-language-extension-token") ||
                 !strcmp(a, "-Wno-unneeded-internal-declaration")) {
        continue;
      } else
        args[n++] = a;
    }
    args[n++] = "-c";
    args[n++] = "-o";
#ifdef _WIN32
    args[n++] = "NUL";
#else
    args[n++] = "/dev/null";
#endif
    args[n] = NULL;
    rc = ny_exec_spawn(args) != 0;
    free(args);
  }
done:
  if (chdir(root) != 0) {
    nyt_err("ny-fmt", "failed to restore working directory %s", root);
    return 2;
  }
  return rc;
}

static int fmt_gcc_database(const char *path, const StrVec *selected) {
  size_t data_len = 0;
  char *data = ny_read_file_raw(path, &data_len);
  if (!data)
    return 2;
  if (memchr(data, 0, data_len)) {
    nyt_err("ny-fmt", "embedded NUL in compilation database: %s", path);
    free(data);
    return 2;
  }
  const char *p = data;
  int rc = 0;
  size_t matched = 0;
  fmt_db_ws(&p);
  if (!fmt_db_take(&p, '['))
    goto bad;
  fmt_db_ws(&p);
  while (*p != ']') {
    char *directory = NULL, *file = NULL, *command = NULL;
    StrVec args = {0};
    int valid = 1;
    if (!fmt_db_take(&p, '{'))
      goto bad;
    fmt_db_ws(&p);
    while (*p && *p != '}') {
      char *key = fmt_db_string(&p);
      if (!key) {
        valid = 0;
        break;
      }
      fmt_db_ws(&p);
      if (!fmt_db_take(&p, ':')) {
        free(key);
        valid = 0;
        break;
      }
      fmt_db_ws(&p);
      if (!strcmp(key, "arguments") && *p == '[' && !args.len) {
        ++p;
        fmt_db_ws(&p);
        while (*p != ']') {
          char *value = fmt_db_string(&p);
          if (!value) {
            valid = 0;
            break;
          }
          sv_push(&args, value);
          free(value);
          fmt_db_ws(&p);
          if (*p == ']')
            break;
          if (!fmt_db_take(&p, ',')) {
            valid = 0;
            break;
          }
          fmt_db_ws(&p);
          if (*p == ']') {
            valid = 0;
            break;
          }
        }
        if (valid)
          ++p;
      } else {
        char *value = fmt_db_string(&p);
        if (!value)
          valid = 0;
        else if (!strcmp(key, "directory") && !directory)
          directory = value;
        else if (!strcmp(key, "file") && !file)
          file = value;
        else if (!strcmp(key, "command") && !command)
          command = value;
        else
          free(value);
      }
      free(key);
      if (!valid)
        break;
      fmt_db_ws(&p);
      if (*p == '}')
        break;
      if (!fmt_db_take(&p, ',')) {
        valid = 0;
        break;
      }
      fmt_db_ws(&p);
      if (*p == '}') {
        valid = 0;
        break;
      }
    }
    if (!fmt_db_take(&p, '}'))
      valid = 0;
    if (!args.len && command && !fmt_db_command(command, &args))
      valid = 0;
    if (valid) {
      int status = fmt_gcc_entry(directory, file, &args, selected, &matched);
      if (status)
        rc = status;
    }
    free(directory);
    free(file);
    free(command);
    sv_free(&args);
    if (!valid)
      goto bad;
    fmt_db_ws(&p);
    if (*p == ']')
      break;
    if (!fmt_db_take(&p, ','))
      goto bad;
    fmt_db_ws(&p);
    if (*p == ']')
      goto bad;
  }
  ++p;
  fmt_db_ws(&p);
  if (*p || !matched)
    goto bad;
  free(data);
  return rc;
bad:
  nyt_err("ny-fmt", "invalid/unsupported compilation database or no matching C entries: %s", path);
  free(data);
  return 2;
}
