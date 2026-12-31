/*
 * ny-web entry point: CLI dispatch for the documentation generator
 * and website builder bundled under `ny web` / `ny doc`.
 */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "web.h"
#include "base/args.h"
#include "base/util.h"
#include "base/repo.h"

#include "core.c"
static char *ny_web_doc_collect_paths(const char *docs_dir);

static char *ny_doc_meta_keywords_json(const char *source) {
  sb_t out = {0};
  size_t len = source ? strlen(source) : 0, start = 0;
  char *raw = calloc(768, 1);
  if (!raw) return NULL;
  while (start < len) {
    size_t stop = start;
    while (stop < len && source[stop] != '\n') ++stop;
    size_t left = start, right = stop;
    while (left < right && (source[left] == ' ' || source[left] == '\t')) ++left;
    if (right > left && source[right-1] == '\r') --right;
    if (right-left >= 12 && strncasecmp(source+left, ";; keywords:", 12) == 0) {
      left += 12;
      while (left < right && (source[left] == ' ' || source[left] == '\t')) ++left;
      size_t n = right-left < 767 ? right-left : 767;
      memcpy(raw, source+left, n);
      break;
    }
    if (right > left && !(source[left] == '#' ||
        (right-left >= 2 && source[left] == ';' && source[left+1] == ';'))) break;
    start = stop < len ? stop+1 : len;
  }
  int ok = sb_add(&out, "[");
  char *cursor = raw;
  while (ok && *cursor) {
    char *end = strchr(cursor, ',');
    if (end) *end = '\0';
    char *p = cursor;
    while (*p) {
      while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') ++p;
      if (!*p) break;
      char *word = p;
      while (*p && *p != ' ' && *p != '\t' && *p != '\r' && *p != '\n') ++p;
      size_t n = (size_t)(p-word); if (n > 127) n = 127;
      char saved = word[n]; word[n] = '\0';
      for (size_t i=0;i<n;++i) word[i]=(char)tolower((unsigned char)word[i]);
      if (out.len > 1) ok = sb_add(&out, ",");
      if (ok) ok = sb_add_json_str(&out, word);
      word[n] = saved;
    }
    if (!end) break;
    cursor = end+1;
  }
  if (ok) ok = sb_add(&out, "]");
  free(raw);
  if (!ok) { free(out.data); return NULL; }
  return out.data;
}

/*
 * C still owns JSON escaping and field order on both routes.
 */
static char *ny_worker_metadata(const char *source) {
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  char *data = NULL;
  if (strlen(source) < 1048576 && !strpbrk(source, "\f\v") &&
      ny_read_field(batch, source))
    data = ny_read_run(batch, "meta", 2048);
  fclose(batch);
  if (!data) return NULL;
  sb_t out = {0};
  char *next = strchr(data, '\n');
  if (next) *next++ = 0;
  int ok = strlen(data) < 256 && sb_add(&out, "{\"title\":") &&
           sb_add_json_str(&out, data) && sb_add(&out, ",\"keywords\":[");
  int count = 0;
  while (ok && next) {
    char *word = next;
    next = strchr(word, '\n');
    if (next) *next++ = 0;
    ok = *word && strlen(word) < 128 && (!count++ || sb_add(&out, ",")) &&
         sb_add_json_str(&out, word);
  }
  free(data);
  if (ok && sb_add(&out, "]}")) return out.data;
  free(out.data);
  return NULL;
}

static int ny_web_meta_request(const char *path, int mode, char **result_json) {
  if (result_json) *result_json = NULL;
  if (!path || !*path || !result_json) return 2;
  sb_t out = {0};
  int ok = 1;
  if (mode == 0) {
    char *source = ny_read_file_raw(path, NULL);
    if (!source) { nyt_err("ny-doc", "metadata: cannot read %s", path); return 2; }
    *result_json = ny_worker_metadata(source);
    if (*result_json) { free(source); return 0; }
    char *title = ny_doc_meta_title_from_source(source);
    char *keywords = ny_doc_meta_keywords_json(source);
    ok = keywords && sb_add(&out, "{\"title\":") &&
         sb_add_json_str(&out, title ? title : "") &&
         sb_add(&out, ",\"keywords\":") && sb_add(&out, keywords) &&
         sb_add(&out, "}");
    free(source); free(title); free(keywords);
  } else {
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISDIR(st.st_mode)) {
      nyt_err("ny-doc", "metadata: cannot collect %s", path); return 2;
    }
    char *paths = ny_web_doc_collect_paths(path);
    if (!paths) return 2;
    const char *p = paths;
    FILE *batch = ny_read_begin();
    int batch_ok = batch != NULL;
    while (isspace((unsigned char)*p)) ++p;
    if (*p++ != '[' || !sb_add(&out, "[")) ok = 0;
    int first = 1;
    while (ok) {
      while (isspace((unsigned char)*p)) ++p;
      if (*p == ']') { ++p; break; }
      char *file = json_read_string(&p);
      if (!file) { ok = 0; break; }
      char *source = ny_read_file_raw(file, NULL);
      char *route = doc_route_name(path, file);
      char *title = source ? ny_doc_meta_title_from_source(source) : NULL;
      char *keywords = source ? ny_doc_meta_keywords_json(source) : NULL;
      if (!title && route) title = doc_title_from_route(route);
      if (!source || !route || !title || !keywords) ok = 0;
      if (ok && batch_ok) {
        long used = ftell(batch);
        size_t need = strlen(path) + strlen(file) + strlen(source) + 3;
        if (used < 0 || need > NY_READ_LIMIT ||
            (size_t)used > NY_READ_LIMIT - need ||
            !ny_read_field(batch, path) || !ny_read_field(batch, file) ||
            !ny_read_field(batch, source))
          batch_ok = 0;
      }
      if (ok && !first) ok = sb_add(&out, ",");
      if (ok) ok = sb_add(&out, "{\"route\":") && sb_add_json_str(&out, route) &&
          sb_add(&out, ",\"title\":") && sb_add_json_str(&out, title) &&
          sb_add(&out, ",\"keywords\":") && sb_add(&out, keywords) &&
          sb_add(&out, ",\"path\":") && sb_add_json_str(&out, file) &&
          sb_add(&out, "}");
      first = 0;
      free(file); free(source); free(route); free(title); free(keywords);
      while (isspace((unsigned char)*p)) ++p;
      if (*p == ',') ++p;
      else if (*p != ']') ok = 0;
    }
    while (isspace((unsigned char)*p)) ++p;
    ok = ok && !*p && sb_add(&out, "]");
    free(paths);
    if (ok && out.data && batch) {
      FILE *reference = tmpfile();
      if (reference) {
        if (fwrite(out.data, 1, out.len, reference) == out.len &&
            fputc('\n', reference) != EOF) {
          char *validated = batch_ok
                                ? ny_read_verified(batch, "doc-meta-list", reference)
                                : NULL;
          if (validated) {
            fclose(reference);
            fclose(batch);
            free(out.data);
            *result_json = validated;
            return 0;
          }
        }
        fclose(reference);
      }
    }
    if (batch) fclose(batch);
  }
  if (!ok) { free(out.data); return 1; }
  *result_json = out.data ? out.data : strdup("");
  return *result_json ? 0 : 1;
}

typedef struct ny_web_doc_paths {
  char **items;
  size_t len;
  size_t cap;
} ny_web_doc_paths_t;

static int ny_web_doc_path_compare(const void *a, const void *b) {
  const char *const *left = (const char *const *)a;
  const char *const *right = (const char *const *)b;
  return strcmp(*left, *right);
}

static int ny_web_doc_paths_walk(const char *dir, ny_web_doc_paths_t *paths,
                                 unsigned depth) {
  if (!dir || !paths || depth > 32 || paths->len > 100000)
    return 0;
  DIR *stream = opendir(dir);
  if (!stream)
    return 0;
  int ok = 1;
  struct dirent *entry;
  while (ok && (entry = readdir(stream)) != NULL) {
    if (entry->d_name[0] == '.')
      continue;
    char path[PATH_MAX];
    if (!join_path(path, sizeof(path), dir, entry->d_name)) {
      ok = 0;
      break;
    }
    struct stat st;
    if (stat(path, &st) != 0)
      continue;
    if (S_ISDIR(st.st_mode)) {
      if (strcmp(entry->d_name, "build") == 0 ||
          strcmp(entry->d_name, "tmp") == 0 ||
          strcmp(entry->d_name, "node_modules") == 0 ||
          strcmp(entry->d_name, "__pycache__") == 0)
        continue;
      ok = ny_web_doc_paths_walk(path, paths, depth + 1);
      continue;
    }
    if (!S_ISREG(st.st_mode) || !docs_file_supported(path))
      continue;
    if (paths->len >= 100000) {
      ok = 0;
      break;
    }
    if (paths->len == paths->cap) {
      size_t next_cap = paths->cap ? paths->cap * 2 : 32;
      if (next_cap < paths->cap || next_cap > 100000 ||
          next_cap > SIZE_MAX / sizeof(*paths->items)) {
        ok = 0;
        break;
      }
      char **next = (char **)realloc(paths->items,
                                     next_cap * sizeof(*paths->items));
      if (!next) {
        ok = 0;
        break;
      }
      paths->items = next;
      paths->cap = next_cap;
    }
    paths->items[paths->len] = strdup(path);
    if (!paths->items[paths->len]) {
      ok = 0;
      break;
    }
    ++paths->len;
  }
  if (closedir(stream) != 0)
    ok = 0;
  return ok;
}

static char *ny_web_doc_collect_paths(const char *docs_dir) {
  ny_web_doc_paths_t paths = {0};
  if (!ny_web_doc_paths_walk(docs_dir, &paths, 0)) {
    for (size_t i = 0; i < paths.len; ++i)
      free(paths.items[i]);
    free(paths.items);
    return NULL;
  }
  qsort(paths.items, paths.len, sizeof(*paths.items), ny_web_doc_path_compare);
  sb_t json = {0};
  int ok = sb_add(&json, "[");
  for (size_t i = 0; ok && i < paths.len; ++i) {
    if (i)
      ok = sb_add(&json, ",");
    if (ok)
      ok = sb_add_json_str(&json, paths.items[i]);
  }
  if (ok)
    ok = sb_add(&json, "]");
  for (size_t i = 0; i < paths.len; ++i)
    free(paths.items[i]);
  free(paths.items);
  if (!ok) {
    free(json.data);
    return NULL;
  }
  return json.data ? json.data : strdup("[]");
}

static int ny_web_meta_main(const char *path, bool collect_docs) {
  char *json = NULL;
  int rc = ny_web_meta_request(path, collect_docs ? 1 : 0, &json);
  if (rc == 0 && json)
    fprintf(stdout, "%s\n", json);
  free(json);
  return rc;
}

#ifndef _WIN32
static int web_remove_tree(const char *path) {
  struct stat st;
  if (lstat(path, &st) != 0)
    return errno == ENOENT;
  if (!S_ISDIR(st.st_mode) || S_ISLNK(st.st_mode))
    return unlink(path) == 0;
  DIR *d = opendir(path);
  if (!d)
    return 0;
  int ok = 1;
  struct dirent *ent;
  while (ok && (ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
      continue;
    char child[PATH_MAX];
    if (!join_path(child, sizeof(child), path, ent->d_name))
      ok = 0;
    else
      ok = web_remove_tree(child);
  }
  closedir(d);
  if (ok && rmdir(path) != 0)
    ok = 0;
  return ok;
}

static void web_trim_output_path(const char *path, char *out, size_t out_n) {
  snprintf(out, out_n, "%s", path ? path : "");
  size_t len = strlen(out);
  while (len > 1 && out[len - 1] == '/')
    out[--len] = '\0';
}

/*
 * Only replace an empty directory or a previous documentation export.
 */
static int web_output_directory(const char *base) {
  DIR *d = opendir(base);
  if (!d)
    return 0;
  int empty = 1;
  struct dirent *entry;
  errno = 0;
  while ((entry = readdir(d))) {
    if (strcmp(entry->d_name, ".") && strcmp(entry->d_name, "..")) {
      empty = 0;
      break;
    }
  }
  int failed = errno;
  closedir(d);
  if (failed || empty)
    return !failed;
  char path[PATH_MAX];
  struct stat st;
  return join_path(path, sizeof(path), base, "index.html") &&
         !lstat(path, &st) && S_ISREG(st.st_mode) &&
         join_path(path, sizeof(path), base, "manual.txt") &&
         !lstat(path, &st) && S_ISREG(st.st_mode);
}

static int web_stage_prepare(const char *out_dir, char *stage,
                             size_t stage_n) {
  char base[PATH_MAX], parent[PATH_MAX];
  if (!out_dir || strlen(out_dir) >= sizeof(base))
    return 0;
  web_trim_output_path(out_dir, base, sizeof(base));
  if (!*base || strcmp(base, "/") == 0 || strcmp(base, ".") == 0 ||
      strcmp(base, "..") == 0)
    return 0;
  struct stat st;
  int exists = lstat(base, &st) == 0;
  if (exists && (!S_ISDIR(st.st_mode) || !web_output_directory(base)))
    return 0;
  if (!exists && errno != ENOENT)
    return 0;
  char *slash = strrchr(base, '/');
  if (!slash) {
    snprintf(parent, sizeof(parent), ".");
  } else if (slash == base) {
    snprintf(parent, sizeof(parent), "/");
  } else {
    size_t n = (size_t)(slash - base);
    if (n >= sizeof(parent))
      return 0;
    memcpy(parent, base, n);
    parent[n] = '\0';
  }
  if (!ny_mkdir_p(parent))
    return 0;
  int n = snprintf(stage, stage_n, "%s.ny-doc-XXXXXX", base);
  if (n <= 0 || (size_t)n >= stage_n || !mkdtemp(stage))
    return 0;
  if (exists)
    (void)chmod(stage, st.st_mode & 0777);
  else {
    mode_t mask = umask(0);
    umask(mask);
    (void)chmod(stage, (mode_t)(0777 & ~mask));
  }
  return 1;
}

static int web_stage_publish(const char *stage, const char *out_dir) {
  char base[PATH_MAX];
  web_trim_output_path(out_dir, base, sizeof(base));
  struct stat st;
  if (lstat(base, &st) == 0) {
    if (!S_ISDIR(st.st_mode) || !web_output_directory(base))
      return 0;
    char backup[PATH_MAX];
    int n = snprintf(backup, sizeof(backup), "%s.ny-doc-old-XXXXXX", base);
    if (n <= 0 || (size_t)n >= sizeof(backup) || !mkdtemp(backup))
      return 0;
    if (rmdir(backup) != 0) {
      web_remove_tree(backup);
      return 0;
    }
    if (rename(base, backup) != 0)
      return 0;
    if (rename(stage, base) != 0) {
      (void)rename(backup, base);
      return 0;
    }
    if (!web_remove_tree(backup))
      nyt_err("ny-doc", "warning: could not remove previous output: %s",
              backup);
    return 1;
  }
  if (errno != ENOENT)
    return 0;
  return rename(stage, base) == 0;
}
#endif

int ny_web_main(int argc, char **argv) {
  if (argc > 1 && argv[1] && strcmp(argv[1], "meta") == 0) {
    if (argc == 3)
      return ny_web_meta_main(argv[2], false);
    if (argc == 4 && argv[2] && strcmp(argv[2], "--collect") == 0)
      return ny_web_meta_main(argv[3], true);
    {
      nyt_err("ny-doc", "usage: ny doc meta SOURCE | ny doc meta --collect DOCS_DIR");
      return 2;
    }
  }
  if (argc > 1 && argv[1] &&
      (strcmp(argv[1], "search") == 0 || strcmp(argv[1], "find") == 0 ||
       strcmp(argv[1], "get") == 0 || strcmp(argv[1], "show") == 0)) {
    int get_one = strcmp(argv[1], "get") == 0 || strcmp(argv[1], "show") == 0;
    return ny_doc_search_main(argc, argv, get_one);
  }

  web_opts_t opts = {0};
  char err[256];
  int rc = web_parse_args(argc, argv, &opts, err, sizeof(err));
  if (rc != 0)
    return rc == 1 ? 0 : rc;

  if (opts.serve_only) {
    char page[PATH_MAX];
    if (opts.input || !join_path(page, sizeof(page), opts.out_dir, "index.html") ||
        !ny_path_readable(page)) {
      nyt_err("ny-doc", "--serve-only expects -o DIR containing index.html");
      return 2;
    }
    return serve_http_forever(opts.out_dir, opts.port);
  }

  char root[PATH_MAX];
  const char *src_root = find_nytrix_share_root();
  if (!src_root || !*src_root) {
    nyt_err("ny-doc", "failed to resolve nytrix share root");
    return 1;
  }
  snprintf(root, sizeof(root), "%s", src_root);

  char default_input[PATH_MAX];
  const char *input = web_resolve_input(root, opts.input, default_input);

  int source_files = 0;
  char *bundle = read_web_input_bundle(input, root, &source_files);
  if (!bundle) {
    nyt_err("ny-doc", "failed to read input: %s", input);
    return 1;
  }
  char cache_docs_dir[PATH_MAX], cache_website_dir[PATH_MAX];
  if (!join_path(cache_docs_dir, sizeof(cache_docs_dir), root,
                 "build/cache/docs")) {
    free(bundle);
    nyt_err("ny-doc", "repository path is too long");
    return 1;
  }
  if (!ny_mkdir_p(cache_docs_dir)) {
    nyt_path_join(cache_docs_dir, sizeof(cache_docs_dir),
                  nyt_default_cache_root_dir(), "docs");
    if (!ny_mkdir_p(cache_docs_dir)) {
      free(bundle);
      nyt_err("ny-doc", "failed to create cache dir: %s", cache_docs_dir);
      return 1;
    }
  }
  if (!join_path(cache_website_dir, sizeof(cache_website_dir), cache_docs_dir,
                 "website") ||
      !ny_mkdir_p(cache_website_dir)) {
    free(bundle);
    nyt_err("ny-doc", "failed to create cache dir: %s", cache_website_dir);
    return 1;
  }

  char stage_dir[PATH_MAX] = {0};
  const char *output_root = opts.out_dir;
#ifndef _WIN32
  if (!web_stage_prepare(opts.out_dir, stage_dir, sizeof(stage_dir))) {
    free(bundle);
    nyt_err("ny-doc", "failed to create output dir: %s", opts.out_dir);
    return 1;
  }
  output_root = stage_dir;
#else
  if (!ny_mkdir_p(opts.out_dir)) {
    free(bundle);
    nyt_err("ny-doc", "failed to create output dir: %s", opts.out_dir);
    return 1;
  }
#endif

  web_paths_t paths = {0};
  if (!web_build_asset_paths(root, output_root, cache_docs_dir,
                             cache_website_dir, &paths)) {
    free(bundle);
#ifndef _WIN32
    web_remove_tree(stage_dir);
#endif
    nyt_err("ny-doc", "repository path is too long");
    return 1;
  }

  int parsed_modules = 0, parsed_symbols = 0;
  if (!web_render_docs_page(root, opts.site_url, bundle, source_files,
                            output_root, &paths, &parsed_modules,
                            &parsed_symbols)) {
    free(bundle);
#ifndef _WIN32
    web_remove_tree(stage_dir);
#endif
    return 1;
  }
  free(bundle);

  if (!web_copy_output_assets(&paths)) {
#ifndef _WIN32
    web_remove_tree(stage_dir);
#endif
    nyt_err("ny-doc", "failed copying output assets");
    return 1;
  }
#ifndef _WIN32
  if (!web_validate_publication(output_root)) {
    web_remove_tree(stage_dir);
    nyt_err("ny-doc", "failed validating staged output");
    return 1;
  }
  if (!web_stage_publish(stage_dir, opts.out_dir)) {
    web_remove_tree(stage_dir);
    nyt_err("ny-doc", "failed publishing output: %s", opts.out_dir);
    return 1;
  }
  if (!join_path(paths.index_path, sizeof(paths.index_path), opts.out_dir,
                 "index.html")) {
    nyt_err("ny-doc", "output path is too long");
    return 1;
  }
#endif

  nyt_msg("DOCS", NYT_CYAN,
          "parsed %d modules, %d symbols from %d source files", parsed_modules,
          parsed_symbols, source_files);
  nyt_msg("CACHE", NYT_CYAN, "website OG assets: %s", cache_website_dir);
  nyt_msg("OK", NYT_GREEN, "docs ready: %s", opts.out_dir);
  char display_index_path[PATH_MAX];
  abs_path_for_display(display_index_path, sizeof(display_index_path),
                       paths.index_path);
  nyt_msg("OPEN", NYT_GREEN, "%s",
          display_index_path[0] ? display_index_path : paths.index_path);

  if (opts.serve)
    return serve_http_forever(opts.out_dir, opts.port);
  return 0;
}
