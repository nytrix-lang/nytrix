/*
 * Package manager: registry queries, dependency resolution, install,
 * and vendoring for Nytrix packages bundled under `ny pkg`.
 */
#ifndef _WIN32
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#endif

#include "pkg.h"
#include "base/args.h"
#include "base/sha256.h"
#include "base/subprocess.h"
#include "base/ui.h"
#include "base/util.h"
#include "code/lang/ny/pipeline/build.h"

#include <ctype.h>
#include <stdint.h>
#ifndef _WIN32
#include <dirent.h>
#endif
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <termios.h>
#endif
#ifdef _WIN32
#include "base/compat.h"
#include <direct.h>
#include <fcntl.h>
#include <process.h>
#define getcwd _getcwd
#define getpid _getpid
#else
#include <fcntl.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/syscall.h>
#endif
#endif
#ifndef STDERR_FILENO
#define STDERR_FILENO 2
#endif

typedef struct {
  char *name;
  char *source;
  char *ref;
} ny_pkg_dep_t;

typedef struct {
  ny_pkg_dep_t *items;
  size_t len;
  size_t cap;
  char *name;
  char *version;
  char *description;
  char *author;
  char *license;
  char *repository;
  bool has_capabilities;
  bool cap_ffi;
  bool cap_callback;
  bool cap_invalid;
  char path[4096];
  char root[4096];
} ny_pkg_manifest_t;

typedef struct {
  ny_pkg_dep_t dep;
  char *path;
  char *commit;
  char *checksum;
} ny_pkg_lock_entry_t;

typedef struct {
  char *parent;
  char *child;
} ny_pkg_lock_edge_t;

typedef struct {
  ny_pkg_lock_entry_t *items;
  size_t len;
  size_t cap;
  ny_pkg_lock_edge_t *edges;
  size_t edge_len;
  size_t edge_cap;
} ny_pkg_lock_t;

typedef struct {
  char *name;
  char *source;
  char *kind;
  char *repo;
  char *path;
  char *version;
  char *description;
  int score;
} ny_pkg_search_entry_t;

typedef struct {
  ny_pkg_search_entry_t *items;
  size_t len;
  size_t cap;
} ny_pkg_search_list_t;

typedef struct {
  bool global;
  bool system;
  bool venv;
  bool vendor;
  bool force;
  bool offline;
  bool strict_caps;
  bool verbose;
  bool interactive;
  int limit;
  char manifest[4096];
  char root[4096];
  char install_root[4096];
  const char *init_name;
  const char *init_version;
  const char *init_description;
  const char *init_author;
  const char *init_license;
  const char *init_repository;
} ny_pkg_opts_t;

typedef struct {
  const char *name;
  const char *desc;
} ny_pkg_usage_entry_t;

static void ny_pkg_usage_section(const char *title,
                                 const ny_pkg_usage_entry_t *items, size_t len,
                                 const char *color) {
  printf("%s%s:%s\n", nyt_clr(NYT_BOLD), title, nyt_clr(NYT_RESET));
  for (size_t i = 0; i < len; ++i)
    printf("  %s%s%s %s\n", nyt_clr(color), items[i].name, nyt_clr(NYT_RESET),
           items[i].desc);
}

static void ny_pkg_usage(void) {
  static const ny_pkg_usage_entry_t package_commands[] = {
      {"init [name]            ", "create ny.pkg.json"},
      {"add <name> <source>    ", "add, fetch, and lock a package"},
      {"get <name> [source]    ",
       "alias for add; source may come from registry"},
      {"install [name [source]]", "install manifest deps or one dep"},
      {"uninstall <name>       ", "remove local install and manifest dep"},
      {"sync                   ", "install manifest deps"},
      {"update [name]          ", "refresh git packages and lockfile"},
      {"list                   ", "list manifest dependencies"},
      {"path [name]            ", "print install root or package path"},
      {"info                   ", "print package metadata and deps"},
      {"audit [dir]            ", "verify declared package capabilities"},
      {"venv                   ", "create/print .nytrix/venv/lib"},
  };
  static const ny_pkg_usage_entry_t discovery_commands[] = {
      {"search [query]         ",
       "fuzzy-search configured registries and repositories"},
      {"repo add <r> <source>  ", "add a package repository for name lookup"},
      {"repo list|sync|rm      ", "inspect, cache, or remove repositories"},
      {"registry [name]        ", "read NYTRIX_PKG_REGISTRY/.ny.registry"},
  };
  static const ny_pkg_usage_entry_t options[] = {
      {"--manifest PATH        ", "manifest path (default ny.pkg.json)"},
      {"--inplace              ", "install into ./ny_modules (default)"},
      {"--venv                 ", "install into ./.nytrix/venv/lib"},
      {"--vendor               ", "install into ./vendor/ny_modules"},
      {"--user, --global       ",
       "install into $NYTRIX_PKG_HOME or ~/.nytrix/pkg"},
      {"--system, --syswide    ", "install into /usr/local/share/nytrix/pkg"},
      {"--root DIR             ", "install root override"},
      {"--ref REF              ", "git ref/version for add/get/install"},
      {"--author NAME          ", "metadata for init"},
      {"--version VER          ", "metadata for init (default 0.1.0)"},
      {"--license NAME         ", "metadata for init"},
      {"--description TEXT     ", "metadata for init"},
      {"--repository URL       ", "metadata for init"},
      {"-i, --interactive      ", "open the built-in fuzzy package picker"},
      {"--limit N              ", "cap package search results"},
      {"--force                ", "replace local copies when possible"},
      {"--offline              ",
       "install strictly from lockfile/local package cache"},
      {"--strict-caps          ",
       "require declared ffi/callback capabilities on audit/install"},
      {"--color MODE           ", "auto | always | never"},
  };
  nyt_heading("Nytrix Packages");
  printf("%susage:%s %sny pkg%s %s<command> [args]%s\n", nyt_clr(NYT_BOLD),
         nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET),
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("       %sny get%s %s<name> [source]%s\n", nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("       %sny install%s %s[name [source]]%s\n\n", nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  ny_pkg_usage_section("Packages", package_commands,
                       sizeof(package_commands) / sizeof(package_commands[0]),
                       NYT_CYAN);
  printf("\n");
  ny_pkg_usage_section(
      "Discovery and repositories", discovery_commands,
      sizeof(discovery_commands) / sizeof(discovery_commands[0]), NYT_CYAN);
  printf("\n");
  ny_pkg_usage_section("Options", options, sizeof(options) / sizeof(options[0]),
                       NYT_GREEN);
  printf("\n%sSources:%s local dir/file, git+URL, git@host:path, URL.git, "
         "archive tar/zip, archive+PATH\n",
         nyt_clr(NYT_BOLD), nyt_clr(NYT_RESET));
  printf("%sRepositories:%s none are configured by default. Add repositories "
         "you trust; they provide package search and name lookup, while each "
         "project declares its own dependencies.\n",
         nyt_clr(NYT_BOLD), nyt_clr(NYT_RESET));
}

static bool ny_pkg_path_exists(const char *path) {
  return path && *path && ny_access(path, F_OK) == 0;
}

static bool ny_pkg_is_dir(const char *path) {
  if (!path || !*path)
    return false;
  struct stat st;
  return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

static char *ny_pkg_strndup(const char *s, size_t n) {
  char *out = (char *)malloc(n + 1);
  if (!out)
    return NULL;
  for (size_t i = 0; i < n; ++i)
    out[i] = s[i];
  out[n] = '\0';
  return out;
}

static char *ny_pkg_trim_dup(const char *s, size_t n) {
  while (n > 0 && isspace((unsigned char)*s)) {
    s++;
    n--;
  }
  while (n > 0 && isspace((unsigned char)s[n - 1]))
    n--;
  if (n >= 2 && ((s[0] == '"' && s[n - 1] == '"') ||
                 (s[0] == '\'' && s[n - 1] == '\''))) {
    s++;
    n -= 2;
  }
  return ny_pkg_strndup(s, n);
}

static void ny_pkg_join(char *out, size_t out_len, const char *a,
                        const char *b) {
  ny_join_path(out, out_len, a && *a ? a : ".", b && *b ? b : "");
}

static int ny_pkg_run_argv(const char *const argv[], bool verbose) {
  if (verbose && argv && argv[0]) {
    fprintf(stderr, "[pkg]");
    for (size_t i = 0; argv[i]; ++i)
      fprintf(stderr, " %s", argv[i]);
    fputc('\n', stderr);
  }
  int rc = ny_exec_spawn(argv);
  if (rc != 0 && argv && argv[0])
    nyt_err("ny pkg", "command failed: %s (rc=%d)", argv[0], rc);
  return rc == 0 ? 0 : 1;
}

static char *ny_pkg_capture_argv(const char *const argv[]) {
  char *out = NULL;
  int rc = ny_process_capture(argv, &out, true);
  if (rc != 0 || !out) {
    free(out);
    return NULL;
  }
  /*
   * trim trailing whitespace
   */
  size_t n = strlen(out);
  while (n > 0 &&
         (out[n - 1] == '\n' || out[n - 1] == '\r' || out[n - 1] == ' '))
    out[--n] = '\0';
  if (n == 0) {
    free(out);
    return NULL;
  }
  return out;
}

static char *ny_pkg_guess_author(void) {
  const char *env_author = getenv("NYTRIX_AUTHOR");
  if (env_author && *env_author)
    return ny_strdup(env_author);

  char *name = NULL;
  char *email = NULL;
  const char *env_name = getenv("GIT_AUTHOR_NAME");
  const char *env_email = getenv("GIT_AUTHOR_EMAIL");
  if (env_name && *env_name)
    name = ny_strdup(env_name);
  if (env_email && *env_email)
    email = ny_strdup(env_email);
  if (!name) {
    const char *git_name_argv[] = {"git", "config", "--get", "user.name", NULL};
    name = ny_pkg_capture_argv(git_name_argv);
  }
  if (!email) {
    const char *git_email_argv[] = {"git", "config", "--get", "user.email",
                                    NULL};
    email = ny_pkg_capture_argv(git_email_argv);
  }

  char *out = NULL;
  if (name && *name && email && *email) {
    size_t n = strlen(name) + strlen(email) + 4;
    out = (char *)malloc(n);
    if (out)
      snprintf(out, n, "%s <%s>", name, email);
  } else if (name && *name) {
    out = ny_strdup(name);
  } else if (email && *email) {
    out = ny_strdup(email);
  }
  free(name);
  free(email);
  return out;
}

static bool ny_pkg_name_ok(const char *name) {
  if (!name || !*name)
    return false;
  for (const char *p = name; *p; ++p) {
    if (!(isalnum((unsigned char)*p) || *p == '_' || *p == '-' || *p == '.'))
      return false;
  }
  return true;
}

static void ny_pkg_dep_free(ny_pkg_dep_t *dep) {
  if (!dep)
    return;
  free(dep->name);
  free(dep->source);
  free(dep->ref);
  dep->name = NULL;
  dep->source = NULL;
  dep->ref = NULL;
}

static void ny_pkg_manifest_free(ny_pkg_manifest_t *m) {
  if (!m)
    return;
  for (size_t i = 0; i < m->len; ++i)
    ny_pkg_dep_free(&m->items[i]);
  free(m->items);
  free(m->name);
  free(m->version);
  free(m->description);
  free(m->author);
  free(m->license);
  free(m->repository);
  memset(m, 0, sizeof(*m));
}

static void ny_pkg_manifest_set_owned(char **slot, char *value) {
  if (!slot)
    return;
  if (!value || !*value) {
    free(value);
    return;
  }
  free(*slot);
  *slot = value;
}

static void ny_pkg_manifest_set_dup(char **slot, const char *value) {
  if (slot && value && *value)
    ny_pkg_manifest_set_owned(slot, ny_strdup(value));
}

static void ny_pkg_manifest_set_meta(ny_pkg_manifest_t *m, const char *version,
                                     const char *description,
                                     const char *author, const char *license,
                                     const char *repository) {
  if (!m)
    return;
  ny_pkg_manifest_set_dup(&m->version, version);
  ny_pkg_manifest_set_dup(&m->description, description);
  ny_pkg_manifest_set_dup(&m->author, author);
  ny_pkg_manifest_set_dup(&m->license, license);
  ny_pkg_manifest_set_dup(&m->repository, repository);
}

static void ny_pkg_lock_free(ny_pkg_lock_t *lock) {
  if (!lock)
    return;
  for (size_t i = 0; i < lock->len; ++i) {
    ny_pkg_dep_free(&lock->items[i].dep);
    free(lock->items[i].path);
    free(lock->items[i].commit);
    free(lock->items[i].checksum);
  }
  for (size_t i = 0; i < lock->edge_len; ++i) {
    free(lock->edges[i].parent);
    free(lock->edges[i].child);
  }
  free(lock->items);
  free(lock->edges);
  memset(lock, 0, sizeof(*lock));
}

static void ny_pkg_search_entry_free(ny_pkg_search_entry_t *e) {
  if (!e)
    return;
  free(e->name);
  free(e->source);
  free(e->kind);
  free(e->repo);
  free(e->path);
  free(e->version);
  free(e->description);
  memset(e, 0, sizeof(*e));
}

static void ny_pkg_search_list_free(ny_pkg_search_list_t *list) {
  if (!list)
    return;
  for (size_t i = 0; i < list->len; ++i)
    ny_pkg_search_entry_free(&list->items[i]);
  free(list->items);
  memset(list, 0, sizeof(*list));
}

static bool ny_pkg_search_seen(const ny_pkg_search_list_t *list,
                               const char *name, const char *source) {
  if (!list || !name)
    return false;
  for (size_t i = 0; i < list->len; ++i) {
    const ny_pkg_search_entry_t *e = &list->items[i];
    if (strcmp(e->name ? e->name : "", name) == 0 &&
        strcmp(e->source ? e->source : "", source ? source : "") == 0)
      return true;
  }
  return false;
}

static void ny_pkg_search_push(ny_pkg_search_list_t *list, const char *name,
                               const char *source, const char *kind,
                               const char *repo, const char *path,
                               const char *version, const char *description) {
  if (!list || !name || !*name || ny_pkg_search_seen(list, name, source))
    return;
  if (list->len == list->cap) {
    size_t nc = list->cap ? list->cap * 2 : 32;
    ny_pkg_search_entry_t *n = (ny_pkg_search_entry_t *)realloc(
        list->items, nc * sizeof(ny_pkg_search_entry_t));
    if (!n)
      return;
    memset(n + list->cap, 0, (nc - list->cap) * sizeof(ny_pkg_search_entry_t));
    list->items = n;
    list->cap = nc;
  }
  ny_pkg_search_entry_t *e = &list->items[list->len++];
  e->name = ny_strdup(name);
  e->source = source && *source ? ny_strdup(source) : NULL;
  e->kind = kind && *kind ? ny_strdup(kind) : NULL;
  e->repo = repo && *repo ? ny_strdup(repo) : NULL;
  e->path = path && *path ? ny_strdup(path) : NULL;
  e->version = version && *version ? ny_strdup(version) : NULL;
  e->description = description && *description ? ny_strdup(description) : NULL;
  e->score = 1000000;
}

static void ny_pkg_manifest_push(ny_pkg_manifest_t *m, const char *name,
                                 const char *source, const char *ref) {
  if (!m || !name || !source)
    return;
  for (size_t i = 0; i < m->len; ++i) {
    if (strcmp(m->items[i].name, name) == 0) {
      free(m->items[i].source);
      free(m->items[i].ref);
      m->items[i].source = ny_strdup(source);
      m->items[i].ref = ref && *ref ? ny_strdup(ref) : NULL;
      return;
    }
  }
  if (m->len == m->cap) {
    size_t nc = m->cap ? m->cap * 2 : 8;
    ny_pkg_dep_t *n =
        (ny_pkg_dep_t *)realloc(m->items, nc * sizeof(ny_pkg_dep_t));
    if (!n)
      return;
    m->items = n;
    m->cap = nc;
  }
  m->items[m->len].name = ny_strdup(name);
  m->items[m->len].source = ny_strdup(source);
  m->items[m->len].ref = ref && *ref ? ny_strdup(ref) : NULL;
  m->len++;
}

static bool ny_pkg_manifest_remove(ny_pkg_manifest_t *m, const char *name) {
  if (!m || !name)
    return false;
  for (size_t i = 0; i < m->len; ++i) {
    if (strcmp(m->items[i].name, name) != 0)
      continue;
    ny_pkg_dep_free(&m->items[i]);
    for (size_t j = i + 1; j < m->len; ++j)
      m->items[j - 1] = m->items[j];
    m->len--;
    if (m->len < m->cap)
      memset(&m->items[m->len], 0, sizeof(m->items[m->len]));
    return true;
  }
  return false;
}

typedef enum {
  NY_PKG_LOCK_CONFLICT = -1,
  NY_PKG_LOCK_EXISTING = 0,
  NY_PKG_LOCK_ADDED = 1,
} ny_pkg_lock_result_t;

static bool ny_pkg_streq_nullable(const char *a, const char *b) {
  if (!a || !*a)
    return !b || !*b;
  return b && strcmp(a, b) == 0;
}

static bool ny_pkg_lock_add_edge(ny_pkg_lock_t *lock, const char *parent,
                                 const char *child) {
  if (!lock || !parent || !*parent || !child || !*child)
    return false;
  for (size_t i = 0; i < lock->edge_len; ++i)
    if (strcmp(lock->edges[i].parent, parent) == 0 &&
        strcmp(lock->edges[i].child, child) == 0)
      return true;
  if (lock->edge_len == lock->edge_cap) {
    size_t nc = lock->edge_cap ? lock->edge_cap * 2 : 16;
    ny_pkg_lock_edge_t *n = realloc(lock->edges, nc * sizeof(*n));
    if (!n)
      return false;
    lock->edges = n;
    lock->edge_cap = nc;
  }
  ny_pkg_lock_edge_t *edge = &lock->edges[lock->edge_len++];
  edge->parent = ny_strdup(parent);
  edge->child = ny_strdup(child);
  if (!edge->parent || !edge->child) {
    free(edge->parent);
    free(edge->child);
    lock->edge_len--;
    return false;
  }
  return true;
}

static ny_pkg_lock_result_t
ny_pkg_lock_push(ny_pkg_lock_t *lock, const ny_pkg_dep_t *dep, const char *path,
                 const char *commit, const char *checksum) {
  if (!lock || !dep || !dep->name || !dep->source)
    return NY_PKG_LOCK_CONFLICT;
  for (size_t i = 0; i < lock->len; ++i) {
    ny_pkg_lock_entry_t *e = &lock->items[i];
    if (strcmp(e->dep.name, dep->name) != 0)
      continue;
    if (strcmp(e->dep.source, dep->source) != 0 ||
        !ny_pkg_streq_nullable(e->dep.ref, dep->ref)) {
      nyt_err("ny pkg",
              "dependency conflict for '%s': '%s%s%s' conflicts with '%s%s%s'",
              dep->name, e->dep.source, e->dep.ref ? "#" : "",
              e->dep.ref ? e->dep.ref : "", dep->source, dep->ref ? "#" : "",
              dep->ref ? dep->ref : "");
      return NY_PKG_LOCK_CONFLICT;
    }
    return NY_PKG_LOCK_EXISTING;
  }
  if (lock->len == lock->cap) {
    size_t nc = lock->cap ? lock->cap * 2 : 16;
    ny_pkg_lock_entry_t *n = realloc(lock->items, nc * sizeof(*n));
    if (!n)
      return NY_PKG_LOCK_CONFLICT;
    lock->items = n;
    lock->cap = nc;
  }
  ny_pkg_lock_entry_t *e = &lock->items[lock->len];
  memset(e, 0, sizeof(*e));
  e->dep.name = ny_strdup(dep->name);
  e->dep.source = ny_strdup(dep->source);
  e->dep.ref = dep->ref ? ny_strdup(dep->ref) : NULL;
  e->path = path ? ny_strdup(path) : NULL;
  e->commit = commit ? ny_strdup(commit) : NULL;
  e->checksum = checksum ? ny_strdup(checksum) : NULL;
  if (!e->dep.name || !e->dep.source || (dep->ref && !e->dep.ref) ||
      (path && !e->path) || (commit && !e->commit) ||
      (checksum && !e->checksum)) {
    ny_pkg_dep_free(&e->dep);
    free(e->path);
    free(e->commit);
    free(e->checksum);
    memset(e, 0, sizeof(*e));
    return NY_PKG_LOCK_CONFLICT;
  }
  lock->len++;
  return NY_PKG_LOCK_ADDED;
}

static const char *ny_pkg_skip_ws(const char *p, const char *end) {
  while (p < end && isspace((unsigned char)*p))
    p++;
  return p;
}

static char *ny_pkg_parse_json_string(const char **pp, const char *end) {
  const char *p = ny_pkg_skip_ws(*pp, end);
  if (p >= end || *p != '"')
    return NULL;
  p++;
  char *out = (char *)malloc((size_t)(end - p) + 1);
  if (!out)
    return NULL;
  char *w = out;
  while (p < end && *p != '"') {
    if (*p == '\\' && p + 1 < end)
      p++;
    *w++ = *p++;
  }
  if (p < end && *p == '"')
    p++;
  *w = '\0';
  *pp = p;
  return out;
}

static const char *ny_pkg_find_matching_brace(const char *open,
                                              const char *end) {
  int depth = 0;
  bool quote = false;
  bool esc = false;
  for (const char *p = open; p < end; ++p) {
    if (quote) {
      if (esc)
        esc = false;
      else if (*p == '\\')
        esc = true;
      else if (*p == '"')
        quote = false;
      continue;
    }
    if (*p == '"') {
      quote = true;
    } else if (*p == '{') {
      depth++;
    } else if (*p == '}') {
      depth--;
      if (depth == 0)
        return p;
    }
  }
  return NULL;
}

static char *ny_pkg_json_object_string(const char *obj, const char *end,
                                       const char *key) {
  const char *raw = key ? key : "";
  size_t raw_len = strlen(raw);
  if (raw_len >= 2 && raw[0] == '"' && raw[raw_len - 1] == '"') {
    raw++;
    raw_len -= 2;
  }
  if (raw_len == 0 || raw_len > 240)
    return NULL;
  char pat[256];
  snprintf(pat, sizeof(pat), "\"%.*s\"", (int)raw_len, raw);
  size_t key_len = strlen(pat);
  const char *p = obj;
  while (p && p < end && (size_t)(end - p) >= key_len) {
    if (memcmp(p, pat, key_len) != 0) {
      p++;
      continue;
    }
    const char *q = ny_pkg_skip_ws(p + key_len, end);
    if (q < end && *q == ':') {
      q++;
      return ny_pkg_parse_json_string(&q, end);
    }
    p += key_len;
  }
  return NULL;
}

static void ny_pkg_split_source_ref(const char *source,
                                    const char *fallback_ref, char **out_source,
                                    char **out_ref) {
  const char *hash = source ? strchr(source, '#') : NULL;
  if (hash && hash[1]) {
    *out_source = ny_pkg_strndup(source, (size_t)(hash - source));
    *out_ref = ny_strdup(hash + 1);
  } else {
    *out_source = ny_strdup(source ? source : "");
    *out_ref = fallback_ref && *fallback_ref ? ny_strdup(fallback_ref) : NULL;
  }
}

static bool ny_pkg_apply_capability(ny_pkg_manifest_t *m, const char *tok) {
  if (!m || !tok || !*tok)
    return false;
  if (strcmp(tok, "ffi") == 0) {
    m->cap_ffi = true;
    return true;
  }
  if (strcmp(tok, "callback") == 0) {
    m->cap_callback = true;
    return true;
  }
  m->cap_invalid = true;
  nyt_err("ny pkg", "unknown capability '%s' (supported: ffi, callback)", tok);
  return false;
}

static void ny_pkg_parse_json_capabilities(ny_pkg_manifest_t *m,
                                           const char *txt, const char *end) {
  const char *key = strstr(txt, "\"capabilities\"");
  if (!key || key >= end)
    return;
  const char *p = key + strlen("\"capabilities\"");
  p = ny_pkg_skip_ws(p, end);
  if (p >= end || *p != ':')
    return;
  p++;
  p = ny_pkg_skip_ws(p, end);
  if (p >= end || *p != '[')
    return;
  m->has_capabilities = true;
  p++;
  while (p < end) {
    p = ny_pkg_skip_ws(p, end);
    if (p >= end)
      break;
    if (*p == ']')
      break;
    if (*p == ',') {
      p++;
      continue;
    }
    char *tok = ny_pkg_parse_json_string(&p, end);
    if (!tok) {
      m->cap_invalid = true;
      break;
    }
    (void)ny_pkg_apply_capability(m, tok);
    free(tok);
  }
}

static void ny_pkg_parse_json_manifest(ny_pkg_manifest_t *m, const char *txt,
                                       const char *end) {
  char *project = ny_pkg_json_object_string(txt, end, "name");
  if (project && *project) {
    free(m->name);
    m->name = project;
  } else {
    free(project);
  }
  ny_pkg_manifest_set_owned(&m->version,
                            ny_pkg_json_object_string(txt, end, "version"));
  ny_pkg_manifest_set_owned(&m->description,
                            ny_pkg_json_object_string(txt, end, "description"));
  ny_pkg_manifest_set_owned(&m->author,
                            ny_pkg_json_object_string(txt, end, "author"));
  ny_pkg_manifest_set_owned(&m->license,
                            ny_pkg_json_object_string(txt, end, "license"));
  ny_pkg_manifest_set_owned(&m->repository,
                            ny_pkg_json_object_string(txt, end, "repository"));
  ny_pkg_parse_json_capabilities(m, txt, end);

  const char *deps = strstr(txt, "\"dependencies\"");
  if (!deps || deps >= end)
    return;
  const char *open = strchr(deps, '{');
  if (!open || open >= end)
    return;
  const char *close = ny_pkg_find_matching_brace(open, end);
  if (!close)
    return;
  const char *p = open + 1;
  while (p < close) {
    p = ny_pkg_skip_ws(p, close);
    if (p >= close)
      break;
    if (*p == ',') {
      p++;
      continue;
    }
    char *name = ny_pkg_parse_json_string(&p, close);
    if (!name)
      break;
    p = ny_pkg_skip_ws(p, close);
    if (p >= close || *p != ':') {
      free(name);
      break;
    }
    p++;
    p = ny_pkg_skip_ws(p, close);
    char *source = NULL;
    char *ref = NULL;
    if (p < close && *p == '"') {
      source = ny_pkg_parse_json_string(&p, close);
    } else if (p < close && *p == '{') {
      const char *obj_end = ny_pkg_find_matching_brace(p, close);
      if (!obj_end) {
        free(name);
        break;
      }
      source = ny_pkg_json_object_string(p, obj_end, "source");
      if (!source)
        source = ny_pkg_json_object_string(p, obj_end, "git");
      if (!source)
        source = ny_pkg_json_object_string(p, obj_end, "path");
      ref = ny_pkg_json_object_string(p, obj_end, "ref");
      if (!ref)
        ref = ny_pkg_json_object_string(p, obj_end, "version");
      p = obj_end + 1;
    }
    if (source && *source && ny_pkg_name_ok(name)) {
      char *clean_source = NULL;
      char *clean_ref = NULL;
      ny_pkg_split_source_ref(source, ref, &clean_source, &clean_ref);
      ny_pkg_manifest_push(m, name, clean_source, clean_ref);
      free(clean_source);
      free(clean_ref);
    }
    free(name);
    free(source);
    free(ref);
  }
}

static bool ny_pkg_line_field(const char *s, const char *key, char **slot) {
  size_t k = strlen(key);
  if (strncmp(s, key, k) != 0)
    return false;
  const char *v = s + k;
  if (*v == '=') {
    v++;
  } else if (isspace((unsigned char)*v)) {
    while (isspace((unsigned char)*v))
      v++;
  } else {
    return false;
  }
  ny_pkg_manifest_set_owned(slot, ny_pkg_trim_dup(v, strlen(v)));
  return true;
}

static bool ny_pkg_parse_line_meta(ny_pkg_manifest_t *m, const char *s) {
  if (ny_pkg_line_field(s, "package", &m->name))
    return true;
  if (ny_pkg_line_field(s, "name", &m->name))
    return true;
  if (ny_pkg_line_field(s, "version", &m->version))
    return true;
  if (ny_pkg_line_field(s, "description", &m->description))
    return true;
  if (ny_pkg_line_field(s, "author", &m->author))
    return true;
  if (ny_pkg_line_field(s, "license", &m->license))
    return true;
  if (ny_pkg_line_field(s, "repository", &m->repository))
    return true;
  if (strncmp(s, "capabilities", 12) == 0 &&
      (s[12] == '=' || isspace((unsigned char)s[12]))) {
    const char *v = s + 12;
    if (*v == '=')
      v++;
    while (isspace((unsigned char)*v))
      v++;
    if (*v == '[')
      v++;
    m->has_capabilities = true;
    while (*v && *v != ']') {
      while (*v && (isspace((unsigned char)*v) || *v == ','))
        v++;
      if (!*v || *v == ']')
        break;
      const char *start = v;
      while (*v && !isspace((unsigned char)*v) && *v != ',' && *v != ']')
        v++;
      char *tok = ny_pkg_trim_dup(start, (size_t)(v - start));
      if (tok && *tok)
        (void)ny_pkg_apply_capability(m, tok);
      free(tok);
    }
    return true;
  }
  return false;
}

static void ny_pkg_parse_line_manifest(ny_pkg_manifest_t *m, const char *txt) {
  const char *p = txt;
  while (*p) {
    const char *line = p;
    while (*p && *p != '\n')
      p++;
    size_t n = (size_t)(p - line);
    if (*p == '\n')
      p++;
    char *tmp = ny_pkg_trim_dup(line, n);
    if (!tmp || !*tmp || tmp[0] == '#') {
      free(tmp);
      continue;
    }
    char *s = tmp;
    if (ny_pkg_parse_line_meta(m, s)) {
      free(tmp);
      continue;
    }
    if (strncmp(s, "dep ", 4) == 0)
      s += 4;
    char *eq = strchr(s, '=');
    char *sp = NULL;
    if (!eq) {
      for (char *q = s; *q; ++q) {
        if (isspace((unsigned char)*q)) {
          sp = q;
          break;
        }
      }
    }
    char *name = NULL;
    char *source = NULL;
    if (eq) {
      name = ny_pkg_trim_dup(s, (size_t)(eq - s));
      source = ny_pkg_trim_dup(eq + 1, strlen(eq + 1));
    } else if (sp) {
      name = ny_pkg_trim_dup(s, (size_t)(sp - s));
      source = ny_pkg_trim_dup(sp + 1, strlen(sp + 1));
    }
    if (name && source && *source && ny_pkg_name_ok(name)) {
      char *clean_source = NULL;
      char *clean_ref = NULL;
      ny_pkg_split_source_ref(source, NULL, &clean_source, &clean_ref);
      ny_pkg_manifest_push(m, name, clean_source, clean_ref);
      free(clean_source);
      free(clean_ref);
    }
    free(name);
    free(source);
    free(tmp);
  }
}

static void ny_pkg_manifest_default(char *out, size_t out_len) {
  if (ny_pkg_path_exists("ny.pkg.json"))
    snprintf(out, out_len, "%s", "ny.pkg.json");
  else if (ny_pkg_path_exists("nytrix.pkg.json"))
    snprintf(out, out_len, "%s", "nytrix.pkg.json");
  else if (ny_pkg_path_exists("ny.pkg"))
    snprintf(out, out_len, "%s", "ny.pkg");
  else
    snprintf(out, out_len, "%s", "ny.pkg.json");
}

static bool ny_pkg_read_manifest(const char *path, ny_pkg_manifest_t *m) {
  memset(m, 0, sizeof(*m));
  snprintf(m->path, sizeof(m->path), "%s",
           path && *path ? path : "ny.pkg.json");
  ny_dir_name(m->root, sizeof(m->root), m->path);
  char *txt = ny_read_file(m->path);
  if (!txt)
    return false;
  const char *end = txt + strlen(txt);
  ny_pkg_parse_json_manifest(m, txt, end);
  ny_pkg_parse_line_manifest(m, txt);
  free(txt);
  return true;
}

static void ny_pkg_json_str(FILE *f, const char *s) {
  fputc('"', f);
  for (const char *p = s ? s : ""; *p; ++p) {
    if (*p == '"' || *p == '\\')
      fputc('\\', f);
    if (*p == '\n') {
      fputs("\\n", f);
    } else {
      fputc(*p, f);
    }
  }
  fputc('"', f);
}

static void ny_pkg_write_json_field(FILE *f, const char *key,
                                    const char *value) {
  if (!value || !*value)
    return;
  fputs("  \"", f);
  fputs(key, f);
  fputs("\": ", f);
  ny_pkg_json_str(f, value);
  fputs(",\n", f);
}

/*
 * Publish only fully flushed files created exclusively beside the destination.
 */
static FILE *ny_pkg_temp_file(const char *path, char *tmp, size_t cap) {
  int n = snprintf(tmp, cap, "%s.XXXXXX", path);
  if (n <= 0 || (size_t)n >= cap) return NULL;
#ifdef _WIN32
  if (_mktemp_s(tmp, cap) != 0) return NULL;
  int fd = _open(tmp, _O_CREAT | _O_EXCL | _O_BINARY | _O_WRONLY,
                 _S_IREAD | _S_IWRITE);
  FILE *f = fd >= 0 ? _fdopen(fd, "wb") : NULL;
  if (!f && fd >= 0) { _close(fd); remove(tmp); }
#else
  int fd = mkstemp(tmp);
  FILE *f = fd >= 0 ? fdopen(fd, "wb") : NULL;
  if (!f && fd >= 0) { close(fd); remove(tmp); }
#endif
  return f;
}

static bool ny_pkg_flush_close(FILE *f) {
  bool ok = !ferror(f);
  if (fflush(f) != 0) ok = false;
  if (ok && fsync(fileno(f)) != 0) ok = false;
  if (fclose(f) != 0) ok = false;
  return ok;
}

static bool ny_pkg_publish_file(const char *tmp, const char *path) {
#ifdef _WIN32
  return MoveFileExA(tmp, path, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
#else
  return rename(tmp, path) == 0;
#endif
}

static int ny_pkg_prepare_manifest(const ny_pkg_manifest_t *m, char *temporary, size_t cap) {
  char parent[4096];
  ny_dir_name(parent, sizeof(parent), m->path);
  ny_ensure_dir_recursive(parent);
#ifndef _WIN32
  struct stat st;
  if (lstat(m->path, &st) == 0 && !S_ISREG(st.st_mode)) return 1;
#endif
  FILE *f = ny_pkg_temp_file(m->path, temporary, cap);
  if (!f) {
    nyt_err("ny pkg", "cannot write %s: %s", m->path, strerror(errno));
    return 1;
  }
  fputs("{\n  \"schema\": \"ny.pkg.v1\",\n  \"name\": ", f);
  ny_pkg_json_str(f, m->name && *m->name ? m->name : "app");
  fputs(",\n", f);
  ny_pkg_write_json_field(f, "version", m->version);
  ny_pkg_write_json_field(f, "description", m->description);
  ny_pkg_write_json_field(f, "author", m->author);
  ny_pkg_write_json_field(f, "license", m->license);
  ny_pkg_write_json_field(f, "repository", m->repository);
  if (m->has_capabilities) {
    fputs("  \"capabilities\": [", f);
    bool wrote = false;
    if (m->cap_ffi) {
      fputs("\"ffi\"", f);
      wrote = true;
    }
    if (m->cap_callback) {
      if (wrote)
        fputs(", ", f);
      fputs("\"callback\"", f);
    }
    fputs("],\n", f);
  }
  fputs("  \"dependencies\": {\n", f);
  for (size_t i = 0; i < m->len; ++i) {
    const ny_pkg_dep_t *d = &m->items[i];
    fputs("    ", f);
    ny_pkg_json_str(f, d->name);
    fputs(": {\"source\": ", f);
    ny_pkg_json_str(f, d->source);
    if (d->ref && *d->ref) {
      fputs(", \"ref\": ", f);
      ny_pkg_json_str(f, d->ref);
    }
    fputs("}", f);
    fputs(i + 1 == m->len ? "\n" : ",\n", f);
  }
  fputs("  }\n}\n", f);
  bool ok = ny_pkg_flush_close(f);
  if (!ok) {
    remove(temporary);
    nyt_err("ny pkg", "cannot publish manifest %s", m->path);
  }
  return ok ? 0 : 1;
}

static int ny_pkg_write_manifest(const ny_pkg_manifest_t *m) {
  char temporary[4120];
  if (ny_pkg_prepare_manifest(m, temporary, sizeof(temporary))) return 1;
  if (ny_pkg_publish_file(temporary, m->path)) return 0;
  remove(temporary);
  nyt_err("ny pkg", "cannot publish manifest %s", m->path);
  return 1;
}

static void ny_pkg_global_root(char *out, size_t out_len) {
  const char *env = getenv("NYTRIX_PKG_HOME");
  if (env && *env) {
    snprintf(out, out_len, "%s", env);
    return;
  }
  const char *home = getenv("HOME");
#ifdef _WIN32
  if (!home || !*home)
    home = getenv("USERPROFILE");
#endif
  if (!home || !*home)
    home = ny_get_temp_dir();
  snprintf(out, out_len, "%s/.nytrix/pkg", home);
}

static void ny_pkg_system_root(char *out, size_t out_len) {
  const char *env = getenv("NYTRIX_SYSTEM_PKG_HOME");
  snprintf(out, out_len, "%s",
           (env && *env) ? env : "/usr/local/share/nytrix/pkg");
}

static void ny_pkg_install_root(const ny_pkg_opts_t *opts,
                                const ny_pkg_manifest_t *m, char *out,
                                size_t out_len) {
  if (opts->install_root[0]) {
    snprintf(out, out_len, "%s", opts->install_root);
  } else if (opts->venv) {
    char venv_dir[4096];
    ny_pkg_join(venv_dir, sizeof(venv_dir), m && m->root[0] ? m->root : ".",
                ".nytrix/venv");
    ny_pkg_join(out, out_len, venv_dir, "lib");
  } else if (opts->vendor) {
    char vendor_dir[4096];
    ny_pkg_join(vendor_dir, sizeof(vendor_dir), m && m->root[0] ? m->root : ".",
                "vendor");
    ny_pkg_join(out, out_len, vendor_dir, "ny_modules");
  } else if (opts->system) {
    ny_pkg_system_root(out, out_len);
  } else if (opts->global) {
    ny_pkg_global_root(out, out_len);
  } else {
    ny_pkg_join(out, out_len, m && m->root[0] ? m->root : ".", "ny_modules");
  }
}

static bool ny_pkg_starts_with(const char *s, const char *prefix) {
  return s && prefix && strncmp(s, prefix, strlen(prefix)) == 0;
}

static bool ny_pkg_ends_with_ci(const char *s, const char *suffix) {
  if (!s || !suffix)
    return false;
  size_t n = strlen(s);
  size_t m = strlen(suffix);
  if (m > n)
    return false;
  s += n - m;
  for (size_t i = 0; i < m; ++i) {
    if (tolower((unsigned char)s[i]) != tolower((unsigned char)suffix[i]))
      return false;
  }
  return true;
}

static bool ny_pkg_source_is_url(const char *source) {
  return ny_pkg_starts_with(source, "http://") ||
         ny_pkg_starts_with(source, "https://");
}

static const char *ny_pkg_archive_source(const char *source) {
  return ny_pkg_starts_with(source, "archive+") ? source + 8 : source;
}

static bool ny_pkg_source_is_archive(const char *source) {
  if (!source || !*source)
    return false;
  source = ny_pkg_archive_source(source);
  return ny_pkg_ends_with_ci(source, ".tar") ||
         ny_pkg_ends_with_ci(source, ".tar.gz") ||
         ny_pkg_ends_with_ci(source, ".tgz") ||
         ny_pkg_ends_with_ci(source, ".tar.xz") ||
         ny_pkg_ends_with_ci(source, ".txz") ||
         ny_pkg_ends_with_ci(source, ".tar.bz2") ||
         ny_pkg_ends_with_ci(source, ".tbz") ||
         ny_pkg_ends_with_ci(source, ".zip");
}

static bool ny_pkg_source_is_git(const char *source) {
  if (!source || !*source)
    return false;
  size_t n = strlen(source);
  return ny_pkg_starts_with(source, "git+") ||
         ny_pkg_starts_with(source, "git@") ||
         ny_pkg_starts_with(source, "ssh://") ||
         (n > 4 && strcmp(source + n - 4, ".git") == 0);
}

static const char *ny_pkg_git_url(const char *source) {
  return source && strncmp(source, "git+", 4) == 0 ? source + 4 : source;
}

static bool ny_pkg_entry_exists(const char *path) {
#ifdef _WIN32
  return GetFileAttributesA(path) != INVALID_FILE_ATTRIBUTES;
#else
  struct stat st;
  return lstat(path, &st) == 0;
#endif
}

/*
 * Staging cleanup is native too; never descend into a symlink or junction.
 */
#ifndef _WIN32
static int ny_pkg_remove_at(int parent, const char *name) {
  struct stat st;
  if (fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) != 0)
    return errno == ENOENT ? 0 : 1;
  if (!S_ISDIR(st.st_mode)) return unlinkat(parent, name, 0) != 0;
  int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0) return 1;
  DIR *dir = fdopendir(fd);
  if (!dir) { close(fd); return 1; }
  int rc = 0;
  for (;;) {
    errno = 0;
    struct dirent *ent = readdir(dir);
    if (!ent) { if (errno) rc = 1; break; }
    if (!strcmp(ent->d_name, ".") || !strcmp(ent->d_name, "..")) continue;
    if (ny_pkg_remove_at(fd, ent->d_name)) rc = 1;
  }
  if (closedir(dir)) rc = 1;
  return rc || unlinkat(parent, name, AT_REMOVEDIR) != 0;
}
#else
static int ny_pkg_remove_win(const char *path) {
  DWORD attr = GetFileAttributesA(path);
  if (attr == INVALID_FILE_ATTRIBUTES) {
    DWORD err = GetLastError();
    return err != ERROR_FILE_NOT_FOUND && err != ERROR_PATH_NOT_FOUND;
  }
  if (!(attr & FILE_ATTRIBUTE_DIRECTORY)) return !DeleteFileA(path);
  if (attr & FILE_ATTRIBUTE_REPARSE_POINT) return !RemoveDirectoryA(path);
  char pattern[4096];
  int n = snprintf(pattern, sizeof(pattern), "%s/*", path);
  if (n < 0 || (size_t)n >= sizeof(pattern)) return 1;
  WIN32_FIND_DATAA entry;
  HANDLE find = FindFirstFileA(pattern, &entry);
  int rc = 0;
  if (find == INVALID_HANDLE_VALUE) {
    if (GetLastError() != ERROR_FILE_NOT_FOUND) return 1;
  } else {
    do {
      if (!strcmp(entry.cFileName, ".") || !strcmp(entry.cFileName, "..")) continue;
      char child[4096];
      n = snprintf(child, sizeof(child), "%s/%s", path, entry.cFileName);
      if (n < 0 || (size_t)n >= sizeof(child) || ny_pkg_remove_win(child)) rc = 1;
    } while (FindNextFileA(find, &entry));
    if (GetLastError() != ERROR_NO_MORE_FILES) rc = 1;
    FindClose(find);
  }
  return rc || !RemoveDirectoryA(path);
}
#endif
static int ny_pkg_remove_stage(const char *path, bool verbose) {
  (void)verbose;
  if (!path || !*path || !strcmp(path, "/") || !strcmp(path, ".") || !strcmp(path, "..")) return 1;
#ifdef _WIN32
  /*
   * Refuse drive roots as well.
   */
  if (strlen(path) <= 3 && path[1] == ':') return 1;
  return ny_pkg_remove_win(path);
#else
  return ny_pkg_remove_at(AT_FDCWD, path);
#endif
}

static int ny_pkg_remove_path(const char *path, bool verbose) {
  if (!ny_pkg_entry_exists(path)) return 0;
  const char *args[] = {"rm", "-rf", "--", path, NULL};
  return ny_pkg_run_argv(args, verbose);
}

static bool ny_pkg_stage(const char *dest, char *stage, size_t cap) {
  char parent[4096];
  ny_dir_name(parent, sizeof(parent), dest);
  ny_ensure_dir_recursive(parent);
  int n = snprintf(stage, cap, "%s/.ny-stage-XXXXXX", parent);
  if (n <= 0 || (size_t)n >= cap) return false;
#ifdef _WIN32
  return _mktemp_s(stage, cap) == 0 && _mkdir(stage) == 0;
#else
  return mkdtemp(stage) != NULL;
#endif
}

/*
 * Never delete the live installation to make room for its replacement.
 */
static int ny_pkg_publish_dir(const char *stage, const char *dest) {
  if (!ny_pkg_entry_exists(dest)) {
#if defined(__linux__) && defined(SYS_renameat2)
    return syscall(SYS_renameat2, AT_FDCWD, stage, AT_FDCWD, dest, 1u) == 0 ? 0 : 1;
#else
    return rename(stage, dest) == 0 ? 0 : 1;
#endif
  }
#if defined(__linux__) && defined(SYS_renameat2)
  if (syscall(SYS_renameat2, AT_FDCWD, stage, AT_FDCWD, dest, 2u) == 0) return 0;
#elif defined(__APPLE__) && defined(RENAME_SWAP)
  if (renamex_np(stage, dest, RENAME_SWAP) == 0) return 0;
#endif
  nyt_err("ny pkg", "atomic replacement unavailable for %s; old install preserved", dest);
  return 1;
}

static int ny_pkg_copy_local(const char *source, const char *dest, bool force,
                             bool verbose) {
  if (ny_pkg_entry_exists(dest) && !force) return 0;
  char stage[4096], payload[4096];
  if (!ny_pkg_stage(dest, stage, sizeof(stage))) return 1;
  ny_pkg_join(payload, sizeof(payload), stage, "payload");
  ny_ensure_dir_recursive(payload);
  int rc;
  if (ny_pkg_is_dir(source)) {
    char src[4096];
    int n = snprintf(src, sizeof(src), "%s/.", source);
    const char *args[] = {"cp", "-R", "--", src, payload, NULL};
    rc = n < 0 || (size_t)n >= sizeof(src) ? 1 : ny_pkg_run_argv(args, verbose);
  } else {
    char mod[4096];
    ny_pkg_join(mod, sizeof(mod), payload, "mod.ny");
    const char *args[] = {"cp", "--", source, mod, NULL};
    rc = ny_pkg_run_argv(args, verbose);
  }
  if (!rc) rc = ny_pkg_publish_dir(payload, dest);
  ny_pkg_remove_stage(stage, verbose);
  return rc;
}

static bool ny_pkg_archive_cache_path(const char *checksum, const char *source,
                                      char *out, size_t out_len) {
  if (!checksum || strncmp(checksum, "sha256:", 7) != 0 ||
      strlen(checksum + 7) != 64)
    return false;
  for (const char *p = checksum + 7; *p; ++p)
    if (!isxdigit((unsigned char)*p))
      return false;
  const char *suffix =
      ny_pkg_ends_with_ci(ny_pkg_archive_source(source), ".zip") ? ".zip"
                                                                 : ".tar";
  int n = snprintf(out, out_len, "%s/pkg/archives/%s%s",
                   ny_default_cache_root_dir(), checksum + 7, suffix);
  return n > 0 && (size_t)n < out_len;
}

static bool ny_pkg_copy_archive_to_cache(const char *source,
                                         const char *checksum,
                                         const char *source_name) {
  char cache[4096], parent[4096], tmp[4096];
  if (!ny_pkg_archive_cache_path(checksum, source_name, cache, sizeof(cache)))
    return false;
  if (ny_pkg_path_exists(cache)) {
    char actual[80];
    if (ny_sha256_file(cache, actual, sizeof(actual)) &&
        strcmp(actual, checksum) == 0)
      return true;
  }
  ny_dir_name(parent, sizeof(parent), cache);
  ny_ensure_dir_recursive(parent);
  FILE *in = fopen(source, "rb");
  FILE *out = in ? ny_pkg_temp_file(cache, tmp, sizeof(tmp)) : NULL;
  if (!out) { if (in) fclose(in); return false; }
  unsigned char buf[16384];
  size_t used;
  bool ok = true;
  while ((used = fread(buf, 1, sizeof(buf), in)) != 0)
    if (fwrite(buf, 1, used, out) != used) {
      ok = false;
      break;
    }
  if (ferror(in))
    ok = false;
  if (!ny_pkg_flush_close(out)) ok = false;
  if (fclose(in) != 0) ok = false;
  char actual[80];
  if (ok && (!ny_sha256_file(tmp, actual, sizeof(actual)) || strcmp(actual, checksum))) ok = false;
  if (ok && ny_pkg_publish_file(tmp, cache)) return true;
  remove(tmp);
  return false;
}

#include "archive.h"

/*
 * Local archives require neither cp nor a compressor on PATH.
 */
static int ny_pkg_stage_archive(const char *source, const char *dest) {
#ifdef _WIN32
  FILE *in = fopen(source, "rb");
  if (!in) return 1;
  struct stat st;
  bool ok = fstat(_fileno(in), &st) == 0;
#else
  int fd = open(source, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) return 1;
  struct stat st;
  bool ok = fstat(fd, &st) == 0;
  FILE *in = fdopen(fd, "rb");
  if (!in) { close(fd); return 1; }
#endif
  ok = ok && S_ISREG(st.st_mode) && st.st_size >= 0 && (uint64_t)st.st_size <= 0x7fffffffU;
  FILE *out = ok ? pa_create(dest, 0) : NULL;
  ok = out && pa_copy(in, out, (uint64_t)st.st_size) && fgetc(in) == EOF && !ferror(in);
  if (out && fclose(out)) ok = false;
  if (fclose(in)) ok = false;
  return ok ? 0 : 1;
}

static int ny_pkg_install_archive(const char *source, const char *dest,
                                  bool force, bool verbose,
                                  bool strip_single_root,
                                  const char *expected_checksum, char *checksum,
                                  size_t checksum_len) {
  source = ny_pkg_archive_source(source);
  if (checksum && checksum_len) checksum[0] = '\0';
  bool keep = ny_pkg_entry_exists(dest) && !force;
  if (keep && !checksum && !expected_checksum) return 0;
  char stage[4096], archive_path[4096], payload[4096], selected[4096];
  if (!ny_pkg_stage(dest, stage, sizeof(stage))) return 1;
  ny_pkg_join(archive_path, sizeof(archive_path), stage, "archive");
  ny_pkg_join(payload, sizeof(payload), stage, "payload");
  int rc;
  if (ny_pkg_source_is_url(source)) {
    const char *curl[] = {"curl", "-fsSL", "-o", archive_path, "--", source, NULL};
    rc = ny_pkg_run_argv(curl, verbose);
    if (rc) { const char *wget[] = {"wget", "-q", "-O", archive_path, "--", source, NULL}; rc = ny_pkg_run_argv(wget, verbose); }
  } else {
    rc = ny_pkg_stage_archive(source, archive_path);
  }
  char actual[80];
  if (!rc && (!ny_sha256_file(archive_path, actual, sizeof(actual)) ||
      (expected_checksum && strcmp(expected_checksum, actual)))) rc = 1;
  if (!rc && checksum && (checksum_len == 0 || strlen(actual) >= checksum_len)) rc = 1;
  if (!rc) {
    ny_ensure_dir_recursive(payload);
#ifndef _WIN32
    char *canonical = realpath(payload, NULL);
    rc = canonical ? ny_pkg_extract(archive_path, canonical) : 1;
    free(canonical);
#else
    rc = ny_pkg_extract(archive_path, payload);
#endif
  }
  if (!rc && !ny_pkg_copy_archive_to_cache(archive_path, actual, source)) rc = 1;
  snprintf(selected, sizeof(selected), "%s", payload);
#ifndef _WIN32
  if (!rc && strip_single_root) {
    DIR *d = opendir(payload);
    if (!d) rc = 1;
    else {
      struct dirent *ent; size_t count = 0;
      char child[4096] = {0};
      while ((ent = readdir(d))) {
        if (!strcmp(ent->d_name, ".") || !strcmp(ent->d_name, "..")) continue;
        if (++count == 1) ny_pkg_join(child, sizeof(child), payload, ent->d_name);
      }
      closedir(d);
      if (count == 1 && ny_pkg_is_dir(child)) snprintf(selected, sizeof(selected), "%s", child);
    }
  }
#else
  (void)strip_single_root;
#endif
  if (!rc && !keep) rc = ny_pkg_publish_dir(selected, dest);
  if (!rc && checksum) memcpy(checksum, actual, strlen(actual) + 1);
  ny_pkg_remove_stage(stage, verbose);
  return rc;
}

static int ny_pkg_install_git(const char *source, const char *ref,
                              const char *dest, bool force, bool verbose) {
  bool update = ny_pkg_entry_exists(dest) && !force;
  if (update) {
    char git_dir[4096]; ny_pkg_join(git_dir, sizeof(git_dir), dest, ".git");
    if (!ny_pkg_is_dir(git_dir)) return 1;
    const char *status[] = {"git", "-C", dest, "status", "--porcelain", NULL};
    char *dirty = NULL;
    bool clean = ny_process_capture(status, &dirty, true) == 0 && dirty && !*dirty;
    free(dirty);
    if (!clean) { nyt_err("ny pkg", "local changes in %s; use --force to replace", dest); return 1; }
  }
  char stage[4096], payload[4096];
  if (!ny_pkg_stage(dest, stage, sizeof(stage))) return 1;
  ny_pkg_join(payload, sizeof(payload), stage, "payload");
  const char *clone[] = {"git", "-c", "protocol.ext.allow=never", "clone", "--", ny_pkg_git_url(source), payload, NULL};
  int rc;
  if (update) {
    const char *copy[] = {"cp", "-R", "--", dest, payload, NULL};
    const char *remote[] = {"git", "-C", payload, "remote", "set-url", "origin", ny_pkg_git_url(source), NULL};
    const char *fetch[] = {"git", "-C", payload, "-c", "protocol.ext.allow=never", "fetch", "--all", "--tags", "--prune", NULL};
    rc = ny_pkg_run_argv(copy, verbose);
    if (!rc) rc = ny_pkg_run_argv(remote, verbose);
    if (!rc) rc = ny_pkg_run_argv(fetch, verbose);
    if (!rc && (!ref || !*ref)) {
      const char *pull[] = {"git", "-C", payload, "-c", "protocol.ext.allow=never", "pull", "--ff-only", NULL};
      rc = ny_pkg_run_argv(pull, verbose);
    }
  } else {
    rc = ny_pkg_run_argv(clone, verbose);
  }
  if (!rc && ref && *ref) {
    char spec[4096];
    int n = snprintf(spec, sizeof(spec), "%s^{commit}", ref);
    const char *resolve[] = {"git", "-C", payload, "rev-parse", "--verify", "--end-of-options", spec, NULL};
    char *commit = n > 0 && (size_t)n < sizeof(spec) ? ny_pkg_capture_argv(resolve) : NULL;
    if (!commit && n > 0 && (size_t)n < sizeof(spec)) {
      n = snprintf(spec, sizeof(spec), "refs/remotes/origin/%s^{commit}", ref);
      if (n > 0 && (size_t)n < sizeof(spec)) commit = ny_pkg_capture_argv(resolve);
    }
    bool pinned = (strlen(ref) == 40 || strlen(ref) == 64) && strspn(ref, "0123456789abcdefABCDEF") == strlen(ref);
    if (!commit || (pinned && strcmp(ref, commit))) rc = 1;
    else {
      const char *checkout[] = {"git", "-C", payload, "checkout", "--detach", commit, NULL};
      rc = ny_pkg_run_argv(checkout, verbose);
    }
    free(commit);
  }
  if (!rc) rc = ny_pkg_publish_dir(payload, dest);
  ny_pkg_remove_stage(stage, verbose);
  return rc;
}

static char *ny_pkg_git_commit(const char *dest) {
  char git_dir[4096];
  ny_pkg_join(git_dir, sizeof(git_dir), dest, ".git");
  if (!ny_pkg_is_dir(git_dir))
    return NULL;
  const char *argv[] = {"git", "-C", dest, "rev-parse", "HEAD", NULL};
  return ny_pkg_capture_argv(argv);
}

static void ny_pkg_config_home(char *out, size_t out_len) {
  const char *xdg = getenv("XDG_CONFIG_HOME");
  if (xdg && *xdg) {
    snprintf(out, out_len, "%s", xdg);
    return;
  }
#ifdef _WIN32
  const char *home = getenv("USERPROFILE");
  if (!home || !*home)
    home = getenv("APPDATA");
#else
  const char *home = getenv("HOME");
#endif
  if (home && *home)
    ny_pkg_join(out, out_len, home, ".config");
  else if (out_len > 0)
    out[0] = '\0';
}

static void ny_pkg_config_path(size_t idx, char *out, size_t out_len) {
  if (out_len == 0)
    return;
  out[0] = '\0';
  if (idx == 0) {
    const char *explicit_path = getenv("NYTRIX_CONFIG");
    if (!explicit_path || !*explicit_path)
      explicit_path = getenv("NY_CONFIG");
    snprintf(out, out_len, "%s",
             explicit_path && *explicit_path ? explicit_path : "");
    return;
  }
  if (idx == 1) {
    char dir[4096];
    ny_pkg_join(dir, sizeof(dir), ".nytrix", "config");
    snprintf(out, out_len, "%s", dir);
    return;
  }
  if (idx == 2) {
    snprintf(out, out_len, "%s", "nytrix.config");
    return;
  }
  char base[4096];
  ny_pkg_config_home(base, sizeof(base));
  if (!base[0])
    return;
  if (idx == 3) {
    char dir[4096];
    ny_pkg_join(dir, sizeof(dir), base, "nytrix");
    ny_pkg_join(out, out_len, dir, "config");
  } else if (idx == 4) {
    char dir[4096];
    ny_pkg_join(dir, sizeof(dir), base, "ny");
    ny_pkg_join(out, out_len, dir, "config");
  }
}

static size_t ny_pkg_registry_path_count(void) { return 9; }

static void ny_pkg_registry_path(size_t idx, char *out, size_t out_len) {
  if (idx == 0) {
    const char *env = getenv("NYTRIX_PKG_REGISTRY");
    snprintf(out, out_len, "%s", env && *env ? env : "");
    return;
  }
  if (idx == 1) {
    snprintf(out, out_len, "%s", ".ny.registry");
    return;
  }
  if (idx == 2) {
    snprintf(out, out_len, "%s", "ny.registry");
    return;
  }
  if (idx >= 3 && idx < 8) {
    ny_pkg_config_path(idx - 3, out, out_len);
    return;
  }
  char home_root[4096];
  ny_pkg_global_root(home_root, sizeof(home_root));
  ny_pkg_join(out, out_len, home_root, "registry");
}

static void ny_pkg_registry_write_path(const ny_pkg_opts_t *opts, char *out,
                                       size_t out_len) {
  if (opts && opts->system) {
    char root[4096];
    ny_pkg_system_root(root, sizeof(root));
    ny_pkg_join(out, out_len, root, "registry");
    return;
  }
  if (opts && opts->global) {
    char root[4096];
    ny_pkg_global_root(root, sizeof(root));
    ny_pkg_join(out, out_len, root, "registry");
    return;
  }
  char root[4096];
  ny_dir_name(root, sizeof(root),
              opts && opts->manifest[0] ? opts->manifest : "ny.pkg.json");
  ny_pkg_join(out, out_len, root, ".ny.registry");
}

static bool ny_pkg_parse_registry_pair(const char *line, const char *prefix,
                                       char **out_name, char **out_source) {
  *out_name = NULL;
  *out_source = NULL;
  char *tmp = ny_pkg_trim_dup(line, strlen(line));
  if (!tmp || !*tmp || tmp[0] == '#') {
    free(tmp);
    return false;
  }
  char *s = tmp;
  if (prefix && *prefix) {
    size_t n = strlen(prefix);
    if (strncmp(s, prefix, n) != 0 || !isspace((unsigned char)s[n])) {
      free(tmp);
      return false;
    }
    s += n;
    while (isspace((unsigned char)*s))
      s++;
  } else if (strncmp(s, "repo ", 5) == 0) {
    free(tmp);
    return false;
  }

  char *name_start = s;
  while (*s && !isspace((unsigned char)*s) && *s != '=')
    s++;
  if (s == name_start) {
    free(tmp);
    return false;
  }
  char *name = ny_pkg_trim_dup(name_start, (size_t)(s - name_start));
  while (isspace((unsigned char)*s))
    s++;
  if (*s == '=')
    s++;
  while (isspace((unsigned char)*s))
    s++;
  char *source = ny_pkg_trim_dup(s, strlen(s));
  if (!name || !*name || !source || !*source) {
    free(name);
    free(source);
    free(tmp);
    return false;
  }
  *out_name = name;
  *out_source = source;
  free(tmp);
  return true;
}

static char *ny_pkg_registry_direct_lookup(const char *name) {
  if (!name || !*name)
    return NULL;
  for (size_t idx = 0; idx < ny_pkg_registry_path_count(); ++idx) {
    char path[4096];
    ny_pkg_registry_path(idx, path, sizeof(path));
    if (!path[0])
      continue;
    char *txt = ny_read_file(path);
    if (!txt)
      continue;
    const char *p = txt;
    while (*p) {
      const char *line = p;
      while (*p && *p != '\n')
        p++;
      size_t n = (size_t)(p - line);
      if (*p == '\n')
        p++;
      char *tmp = ny_pkg_strndup(line, n);
      char *entry = NULL;
      char *source = NULL;
      bool ok = tmp && ny_pkg_parse_registry_pair(tmp, NULL, &entry, &source);
      free(tmp);
      if (ok && strcmp(entry, name) == 0) {
        free(entry);
        free(txt);
        return source;
      }
      free(entry);
      free(source);
    }
    free(txt);
  }
  return NULL;
}

static char *ny_pkg_registry_repo_lookup(const char *repo_name) {
  if (!repo_name || !*repo_name)
    return NULL;
  for (size_t idx = 0; idx < ny_pkg_registry_path_count(); ++idx) {
    char path[4096];
    ny_pkg_registry_path(idx, path, sizeof(path));
    if (!path[0])
      continue;
    char *txt = ny_read_file(path);
    if (!txt)
      continue;
    const char *p = txt;
    while (*p) {
      const char *line = p;
      while (*p && *p != '\n')
        p++;
      size_t n = (size_t)(p - line);
      if (*p == '\n')
        p++;
      char *tmp = ny_pkg_strndup(line, n);
      char *name = NULL;
      char *source = NULL;
      bool ok = tmp && ny_pkg_parse_registry_pair(tmp, "repo", &name, &source);
      free(tmp);
      if (ok && strcmp(name, repo_name) == 0) {
        free(name);
        free(txt);
        return source;
      }
      free(name);
      free(source);
    }
    free(txt);
  }
  return NULL;
}

static void ny_pkg_repo_cache_path(const char *repo_name, char *out,
                                   size_t out_len) {
  char root[4096];
  char repos[4096];
  ny_pkg_global_root(root, sizeof(root));
  ny_pkg_join(repos, sizeof(repos), root, "repos");
  ny_pkg_join(out, out_len, repos, repo_name);
}

static char *ny_pkg_repo_package_candidate(const char *repo_root,
                                           const char *pkg_name) {
  char path[4096];
  ny_pkg_join(path, sizeof(path), repo_root, pkg_name);
  if (ny_pkg_path_exists(path))
    return ny_strdup(path);
  char file[4096];
  snprintf(file, sizeof(file), "%s.ny", path);
  if (ny_pkg_path_exists(file))
    return ny_strdup(file);
  return NULL;
}

static bool ny_pkg_repo_entry_is_package(const char *path) {
  if (!path || !*path)
    return false;
  if (ny_pkg_is_dir(path)) {
    char child[4096];
    ny_pkg_join(child, sizeof(child), path, "mod.ny");
    if (ny_pkg_path_exists(child))
      return true;
    ny_pkg_join(child, sizeof(child), path, "ny.pkg.json");
    if (ny_pkg_path_exists(child))
      return true;
    ny_pkg_join(child, sizeof(child), path, "nytrix.pkg.json");
    if (ny_pkg_path_exists(child))
      return true;
    ny_pkg_join(child, sizeof(child), path, "ny.pkg");
    return ny_pkg_path_exists(child);
  }
  return ny_pkg_ends_with_ci(path, ".ny");
}

static void ny_pkg_repo_manifest_path(const char *pkg_path, char *out,
                                      size_t out_len) {
  if (!out || out_len == 0)
    return;
  out[0] = '\0';
  if (!ny_pkg_is_dir(pkg_path))
    return;
  static const char *names[] = {"ny.pkg.json", "nytrix.pkg.json", "ny.pkg"};
  for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
    char path[4096];
    ny_pkg_join(path, sizeof(path), pkg_path, names[i]);
    if (ny_pkg_path_exists(path)) {
      snprintf(out, out_len, "%s", path);
      return;
    }
  }
}

static char *ny_pkg_repo_materialize(const char *repo_name,
                                     const char *repo_source,
                                     const ny_pkg_opts_t *opts) {
  if (!repo_source || !*repo_source)
    return NULL;
  if (!ny_pkg_source_is_git(repo_source) &&
      !ny_pkg_source_is_archive(repo_source))
    return ny_strdup(repo_source);

  char cache[4096];
  ny_pkg_repo_cache_path(repo_name, cache, sizeof(cache));
  int rc = 0;
  if (ny_pkg_source_is_git(repo_source)) {
    rc = ny_pkg_install_git(repo_source, NULL, cache, opts && opts->force,
                            opts && opts->verbose);
  } else {
    rc = ny_pkg_install_archive(repo_source, cache, opts && opts->force,
                                opts && opts->verbose, false, NULL, NULL, 0);
  }
  return rc == 0 ? ny_strdup(cache) : NULL;
}

static char *ny_pkg_registry_repo_pkg_lookup(const char *pkg_name,
                                             const ny_pkg_opts_t *opts) {
  if (!pkg_name || !*pkg_name)
    return NULL;
  for (size_t idx = 0; idx < ny_pkg_registry_path_count(); ++idx) {
    char path[4096];
    ny_pkg_registry_path(idx, path, sizeof(path));
    if (!path[0])
      continue;
    char *txt = ny_read_file(path);
    if (!txt)
      continue;
    const char *p = txt;
    while (*p) {
      const char *line = p;
      while (*p && *p != '\n')
        p++;
      size_t n = (size_t)(p - line);
      if (*p == '\n')
        p++;
      char *tmp = ny_pkg_strndup(line, n);
      char *repo_name = NULL;
      char *repo_source = NULL;
      bool ok = tmp && ny_pkg_parse_registry_pair(tmp, "repo", &repo_name,
                                                  &repo_source);
      free(tmp);
      if (!ok) {
        free(repo_name);
        free(repo_source);
        continue;
      }
      char *repo_root = ny_pkg_repo_materialize(repo_name, repo_source, opts);
      char *candidate =
          repo_root ? ny_pkg_repo_package_candidate(repo_root, pkg_name) : NULL;
      free(repo_root);
      if (candidate) {
        size_t need = strlen(repo_name) + strlen(pkg_name) + 7;
        char *source = (char *)malloc(need);
        if (source)
          snprintf(source, need, "repo+%s/%s", repo_name, pkg_name);
        free(candidate);
        free(repo_name);
        free(repo_source);
        free(txt);
        return source;
      }
      free(repo_name);
      free(repo_source);
    }
    free(txt);
  }
  return NULL;
}

static char *ny_pkg_registry_lookup(const char *name,
                                    const ny_pkg_opts_t *opts) {
  char *source = ny_pkg_registry_direct_lookup(name);
  if (source)
    return source;
  return ny_pkg_registry_repo_pkg_lookup(name, opts);
}

static bool ny_pkg_source_is_repo(const char *source) {
  return ny_pkg_starts_with(source, "repo+") ||
         ny_pkg_starts_with(source, "repo:");
}

static char *ny_pkg_resolve_repo_source(const char *source,
                                        const ny_pkg_opts_t *opts) {
  if (!ny_pkg_source_is_repo(source))
    return NULL;
  const char *spec = source + 5;
  const char *slash = strchr(spec, '/');
  if (!slash || slash == spec || !slash[1])
    return NULL;
  char *repo_name = ny_pkg_strndup(spec, (size_t)(slash - spec));
  char *pkg_name = ny_strdup(slash + 1);
  char *repo_source = repo_name ? ny_pkg_registry_repo_lookup(repo_name) : NULL;
  char *repo_root = repo_source
                        ? ny_pkg_repo_materialize(repo_name, repo_source, opts)
                        : NULL;
  char *candidate =
      repo_root ? ny_pkg_repo_package_candidate(repo_root, pkg_name) : NULL;
  if (!candidate)
    nyt_err("ny pkg", "repo package not found: %s", source);
  free(repo_name);
  free(pkg_name);
  free(repo_source);
  free(repo_root);
  return candidate;
}

static bool ny_pkg_lock_entry_cache_path(const ny_pkg_lock_entry_t *e,
                                         char *out, size_t out_len) {
  if (!e || !e->dep.name || !*e->dep.name || !out || out_len == 0)
    return false;
  const char *identity = e->commit && *e->commit ? e->commit : e->checksum;
  if (!identity || !*identity)
    return false;
  uint64_t source_hash = ny_hash64_cstr(e->dep.source ? e->dep.source : "");
  char id[160];
  size_t w = 0;
  for (const char *p = identity; *p && w + 1 < sizeof(id); ++p) {
    unsigned char c = (unsigned char)*p;
    id[w++] = (char)(isalnum(c) ? c : '_');
  }
  id[w] = '\0';
  if (w == 0)
    return false;
  int n = snprintf(out, out_len, "%s/pkg/content/%s/%016llx-%s",
                   ny_default_cache_root_dir(), e->dep.name,
                   (unsigned long long)source_hash, id);
  return n > 0 && (size_t)n < out_len;
}

static int ny_pkg_cache_snapshot(const ny_pkg_lock_entry_t *e,
                                 const char *installed, bool verbose) {
  char cache[4096];
  if (!ny_pkg_lock_entry_cache_path(e, cache, sizeof(cache)))
    return 0; /* local/unversioned dependencies stay local-path backed */
  if (ny_pkg_path_exists(cache))
    return 0;
  return ny_pkg_copy_local(installed, cache, false, verbose);
}

static bool ny_pkg_read_lock(const char *manifest_path, ny_pkg_lock_t *lock) {
  if (!lock)
    return false;
  memset(lock, 0, sizeof(*lock));
  char lock_path[4096];
  snprintf(lock_path, sizeof(lock_path), "%s.lock",
           manifest_path && *manifest_path ? manifest_path : "ny.pkg.json");
  char *txt = ny_read_file(lock_path);
  if (!txt)
    return false;
  const char *end = txt + strlen(txt);
  const char *root_end = ny_pkg_find_matching_brace(txt, end);
  char *schema =
      root_end ? ny_pkg_json_object_string(txt, root_end, "schema") : NULL;
  bool valid_schema = schema && strcmp(schema, "ny.pkg.lock.v2") == 0;
  free(schema);
  if (!valid_schema) {
    free(txt);
    return false;
  }
  const char *packages = strstr(txt, "\"packages\"");
  const char *p = packages ? strchr(packages, '[') : NULL;
  if (!p || p >= end) {
    free(txt);
    return false;
  }
  ++p;
  while (p < end) {
    p = ny_pkg_skip_ws(p, end);
    if (p >= end || *p == ']')
      break;
    if (*p == ',') {
      ++p;
      continue;
    }
    if (*p != '{') {
      free(txt);
      ny_pkg_lock_free(lock);
      return false;
    }
    const char *obj_end = ny_pkg_find_matching_brace(p, end);
    if (!obj_end) {
      free(txt);
      ny_pkg_lock_free(lock);
      return false;
    }
    char *name = ny_pkg_json_object_string(p, obj_end, "name");
    char *source = ny_pkg_json_object_string(p, obj_end, "source");
    char *ref = ny_pkg_json_object_string(p, obj_end, "ref");
    char *path = ny_pkg_json_object_string(p, obj_end, "path");
    char *commit = ny_pkg_json_object_string(p, obj_end, "commit");
    char *checksum = ny_pkg_json_object_string(p, obj_end, "checksum");
    bool valid_checksum = true;
    if (checksum && *checksum) {
      valid_checksum =
          strncmp(checksum, "sha256:", 7) == 0 && strlen(checksum + 7) == 64;
      for (const char *q = checksum + 7; valid_checksum && *q; ++q)
        valid_checksum = isxdigit((unsigned char)*q) != 0;
    }
    bool valid_commit = true;
    if (commit && *commit) {
      size_t commit_len = strlen(commit);
      valid_commit = commit_len == 40 || commit_len == 64;
      for (const char *q = commit; valid_commit && *q; ++q)
        valid_commit = isxdigit((unsigned char)*q) != 0;
    }
    if (!name || !source || !ny_pkg_name_ok(name) || !valid_checksum ||
        !valid_commit) {
      free(name);
      free(source);
      free(ref);
      free(path);
      free(commit);
      free(checksum);
      free(txt);
      ny_pkg_lock_free(lock);
      return false;
    }
    ny_pkg_dep_t dep = {.name = name, .source = source, .ref = ref};
    ny_pkg_lock_result_t r =
        ny_pkg_lock_push(lock, &dep, path, commit, checksum);
    free(name);
    free(source);
    free(ref);
    free(path);
    free(commit);
    free(checksum);
    if (r != NY_PKG_LOCK_ADDED) {
      free(txt);
      ny_pkg_lock_free(lock);
      return false;
    }
    p = obj_end + 1;
  }
  const char *edges = strstr(p, "\"edges\"");
  p = edges ? strchr(edges, '[') : NULL;
  if (p && p < end) {
    ++p;
    while (p < end) {
      p = ny_pkg_skip_ws(p, end);
      if (p >= end || *p == ']')
        break;
      if (*p == ',') {
        ++p;
        continue;
      }
      if (*p != '{') {
        free(txt);
        ny_pkg_lock_free(lock);
        return false;
      }
      const char *obj_end = ny_pkg_find_matching_brace(p, end);
      if (!obj_end) {
        free(txt);
        ny_pkg_lock_free(lock);
        return false;
      }
      char *parent = ny_pkg_json_object_string(p, obj_end, "parent");
      char *child = ny_pkg_json_object_string(p, obj_end, "child");
      bool ok = parent && child && ny_pkg_lock_add_edge(lock, parent, child);
      free(parent);
      free(child);
      if (!ok) {
        free(txt);
        ny_pkg_lock_free(lock);
        return false;
      }
      p = obj_end + 1;
    }
  }
  free(txt);
  return lock->len > 0;
}

static const ny_pkg_lock_entry_t *ny_pkg_lock_find(const ny_pkg_lock_t *lock,
                                                   const char *name) {
  if (!lock || !name)
    return NULL;
  for (size_t i = 0; i < lock->len; ++i)
    if (strcmp(lock->items[i].dep.name, name) == 0)
      return &lock->items[i];
  return NULL;
}

static char *ny_pkg_resolve_declared_source(const char *source,
                                            const char *declaring_root);

static int ny_pkg_install_manifest_locked(ny_pkg_manifest_t *m,
                                          const ny_pkg_opts_t *opts,
                                          const char *only_name, bool offline) {
  ny_pkg_lock_t lock = {0};
  if (!ny_pkg_read_lock(m->path, &lock)) {
    nyt_err("ny pkg", "install requires a readable %s.lock", m->path);
    return 1;
  }
  for (size_t i = 0; i < m->len; ++i) {
    const ny_pkg_dep_t *dep = &m->items[i];
    if (only_name && *only_name && strcmp(dep->name, only_name) != 0)
      continue;
    const ny_pkg_lock_entry_t *e = ny_pkg_lock_find(&lock, dep->name);
    char *resolved = ny_pkg_resolve_declared_source(dep->source, m->root);
    bool matches = e && resolved && strcmp(e->dep.source, resolved) == 0 &&
                   ny_pkg_streq_nullable(e->dep.ref, dep->ref);
    free(resolved);
    if (!matches) {
      nyt_err("ny pkg", "lock does not match manifest dependency '%s'",
              dep->name);
      ny_pkg_lock_free(&lock);
      return 1;
    }
  }
  char root[4096];
  ny_pkg_install_root(opts, m, root, sizeof(root));
  ny_ensure_dir_recursive(root);
  bool *selected = calloc(lock.len, sizeof(*selected));
  if (!selected) {
    ny_pkg_lock_free(&lock);
    return 1;
  }
  if (only_name && *only_name) {
    for (size_t i = 0; i < lock.len; ++i)
      selected[i] = strcmp(lock.items[i].dep.name, only_name) == 0;
    bool changed;
    do {
      changed = false;
      for (size_t j = 0; j < lock.edge_len; ++j) {
        bool parent_selected = false;
        for (size_t i = 0; i < lock.len; ++i)
          if (selected[i] &&
              strcmp(lock.items[i].dep.name, lock.edges[j].parent) == 0)
            parent_selected = true;
        if (!parent_selected)
          continue;
        for (size_t i = 0; i < lock.len; ++i)
          if (!selected[i] &&
              strcmp(lock.items[i].dep.name, lock.edges[j].child) == 0) {
            selected[i] = true;
            changed = true;
          }
      }
    } while (changed);
  } else {
    for (size_t i = 0; i < lock.len; ++i)
      selected[i] = true;
  }
  for (size_t i = 0; i < lock.len; ++i) {
    const ny_pkg_lock_entry_t *e = &lock.items[i];
    if (!selected[i])
      continue;
    char dest[4096];
    ny_pkg_join(dest, sizeof(dest), root, e->dep.name);
    const char *source = e->dep.source;
    char cache[4096];
    char archive_cache[4096];
    char *repo_source = NULL;
    int rc = 0;
    if (e->checksum && *e->checksum) {
      if (!ny_pkg_archive_cache_path(e->checksum, source, archive_cache,
                                     sizeof(archive_cache))) {
        rc = 1;
      } else {
        char actual[80];
        bool cache_valid =
            ny_pkg_path_exists(archive_cache) &&
            ny_sha256_file(archive_cache, actual, sizeof(actual)) &&
            strcmp(actual, e->checksum) == 0;
        if (cache_valid) {
          source = archive_cache;
        } else if (offline) {
          rc = 1;
        } else {
          if (ny_pkg_path_exists(archive_cache))
            (void)remove(archive_cache);
          repo_source = ny_pkg_resolve_repo_source(source, opts);
          if (repo_source)
            source = repo_source;
        }
      }
      if (rc == 0)
        rc = ny_pkg_install_archive(source, dest, true, opts->verbose, true,
                                    e->checksum, NULL, 0);
    } else if (e->commit && *e->commit) {
      bool cached_git = false;
      if (ny_pkg_lock_entry_cache_path(e, cache, sizeof(cache)) &&
          ny_pkg_is_dir(cache)) {
        source = cache;
        cached_git = true;
      }
      if (cached_git) {
        rc = ny_pkg_install_git(source, e->commit, dest, true, opts->verbose);
      } else if (offline) {
        rc = 1;
      } else {
        repo_source = ny_pkg_resolve_repo_source(source, opts);
        if (repo_source)
          source = repo_source;
        rc = ny_pkg_install_git(source, e->commit, dest, true, opts->verbose);
      }
      if (rc == 0) {
        char *actual = ny_pkg_git_commit(dest);
        if (!actual || strcmp(actual, e->commit) != 0)
          rc = 1;
        free(actual);
      }
    } else if (ny_pkg_source_is_archive(source) ||
               ny_pkg_source_is_git(source) || ny_pkg_source_is_url(source) ||
               strncmp(source, "repo+", 5) == 0) {
      rc = 1; /* Remote packages need a recorded content identity. */
    } else if (ny_pkg_path_exists(source)) {
      rc = ny_pkg_copy_local(source, dest, true, opts->verbose);
    } else {
      rc = 1;
    }
    free(repo_source);
    if (rc != 0) {
      nyt_err("ny pkg", "%s install failed for locked package '%s'",
              offline ? "offline" : "locked", e->dep.name);
      free(selected);
      ny_pkg_lock_free(&lock);
      return 1;
    }
    nyt_msg("PKG", NYT_GREEN, "%s %s -> %s", offline ? "offline" : "locked",
            e->dep.name, dest);
  }
  free(selected);
  ny_pkg_lock_free(&lock);
  return 0;
}

static int ny_pkg_write_lock(const char *manifest_path,
                             const ny_pkg_lock_t *lock) {
  char lock_path[4096];
  int n =
      snprintf(lock_path, sizeof(lock_path), "%s.lock",
               manifest_path && *manifest_path ? manifest_path : "ny.pkg.json");
  if (n <= 0 || (size_t)n >= sizeof(lock_path))
    return 1;
  char temporary[4120];
  n = snprintf(temporary, sizeof(temporary), "%s.XXXXXX", lock_path);
  if (n <= 0 || (size_t)n >= sizeof(temporary))
    return 1;
#ifdef _WIN32
  if (_mktemp_s(temporary, sizeof(temporary)) != 0)
    return 1;
  int fd = _open(temporary, _O_CREAT | _O_EXCL | _O_BINARY | _O_WRONLY,
                 _S_IREAD | _S_IWRITE);
  FILE *f = fd >= 0 ? _fdopen(fd, "wb") : NULL;
#else
  int fd = mkstemp(temporary);
  FILE *f = fd >= 0 ? fdopen(fd, "wb") : NULL;
#endif
  if (!f) {
    if (fd >= 0) {
#ifdef _WIN32
      _close(fd);
#else
      close(fd);
#endif
      (void)remove(temporary);
    }
    nyt_err("ny pkg", "cannot write %s: %s", temporary, strerror(errno));
    return 1;
  }
  fputs("{\n  \"schema\": \"ny.pkg.lock.v2\",\n  \"packages\": [\n", f);
  for (size_t i = 0; i < lock->len; ++i) {
    const ny_pkg_lock_entry_t *e = &lock->items[i];
    fputs("    {\"name\": ", f);
    ny_pkg_json_str(f, e->dep.name);
    fputs(", \"source\": ", f);
    ny_pkg_json_str(f, e->dep.source);
    if (e->dep.ref && *e->dep.ref) {
      fputs(", \"ref\": ", f);
      ny_pkg_json_str(f, e->dep.ref);
    }
    fputs(", \"path\": ", f);
    ny_pkg_json_str(f, e->path);
    if (e->commit && *e->commit) {
      fputs(", \"commit\": ", f);
      ny_pkg_json_str(f, e->commit);
    }
    if (e->checksum && *e->checksum) {
      fputs(", \"checksum\": ", f);
      ny_pkg_json_str(f, e->checksum);
    }
    fputs("}", f);
    fputs(i + 1 == lock->len ? "\n" : ",\n", f);
  }
  fputs("  ],\n  \"edges\": [\n", f);
  for (size_t i = 0; i < lock->edge_len; ++i) {
    fputs("    {\"parent\": ", f);
    ny_pkg_json_str(f, lock->edges[i].parent);
    fputs(", \"child\": ", f);
    ny_pkg_json_str(f, lock->edges[i].child);
    fputs("}", f);
    fputs(i + 1 == lock->edge_len ? "\n" : ",\n", f);
  }
  fputs("  ]\n}\n", f);
  bool ok = ny_pkg_flush_close(f);
  if (ok) ok = ny_pkg_publish_file(temporary, lock_path);
  if (!ok) {
    nyt_err("ny pkg", "cannot publish %s: %s", lock_path, strerror(errno));
    (void)remove(temporary);
    return 1;
  }
  return 0;
}

static void ny_pkg_remove_lockfile(const char *manifest_path) {
  char lock_path[4096];
  snprintf(lock_path, sizeof(lock_path), "%s.lock",
           manifest_path && *manifest_path ? manifest_path : "ny.pkg.json");
  (void)remove(lock_path);
}

static int ny_pkg_install_dep(const ny_pkg_dep_t *dep,
                              const ny_pkg_opts_t *opts,
                              const ny_pkg_manifest_t *root_manifest,
                              const char *declaring_root,
                              const char *parent_name, ny_pkg_lock_t *lock,
                              int depth);

static bool ny_pkg_source_is_relative_local(const char *source) {
  if (!source || !*source || ny_pkg_source_is_url(source) ||
      ny_pkg_source_is_git(source) || strncmp(source, "repo+", 5) == 0)
    return false;
  if (strncmp(source, "archive+", 8) == 0)
    source += 8;
#ifdef _WIN32
  if ((isalpha((unsigned char)source[0]) && source[1] == ':') ||
      source[0] == '/' || source[0] == '\\')
    return false;
#else
  if (source[0] == '/')
    return false;
#endif
  return true;
}

static char *ny_pkg_resolve_declared_source(const char *source,
                                            const char *declaring_root) {
  if (!ny_pkg_source_is_relative_local(source) || !declaring_root ||
      !*declaring_root)
    return ny_strdup(source ? source : "");
  bool explicit_archive = strncmp(source, "archive+", 8) == 0;
  const char *local = explicit_archive ? source + 8 : source;
  char path[4096];
  ny_pkg_join(path, sizeof(path), declaring_root, local);
  if (!explicit_archive)
    return ny_strdup(path);
  size_t n = strlen(path) + 9;
  char *out = malloc(n);
  if (out)
    snprintf(out, n, "archive+%s", path);
  return out;
}

static bool ny_pkg_is_ident_char(unsigned char c) {
  return isalnum(c) || c == '_';
}

static void ny_pkg_scan_file_caps(const char *path, bool *found_ffi,
                                  bool *found_cb) {
  char *txt = ny_read_file(path);
  if (!txt)
    return;
  bool in_str = false;
  bool in_line_comment = false;
  int block_comment = 0; /* 1 for C-style block, 2 for Ny ;{ }; block */
  for (const char *p = txt; *p; ++p) {
    if (in_line_comment) {
      if (*p == '\n')
        in_line_comment = false;
      continue;
    }
    if (block_comment == 1) {
      if (p[0] == '*' && p[1] == '/') {
        block_comment = 0;
        ++p;
      }
      continue;
    }
    if (block_comment == 2) {
      if (p[0] == '}' && p[1] == ';') {
        block_comment = 0;
        ++p;
      }
      continue;
    }
    if (in_str) {
      if (*p == '\\' && p[1])
        ++p;
      else if (*p == '"')
        in_str = false;
      continue;
    }
    if (p[0] == ';' && p[1] == '{') {
      block_comment = 2;
      ++p;
      continue;
    }
    if (p[0] == ';') {
      in_line_comment = true;
      continue;
    }
    if (p[0] == '/' && p[1] == '/') {
      in_line_comment = true;
      ++p;
      continue;
    }
    if (p[0] == '/' && p[1] == '*') {
      block_comment = 1;
      ++p;
      continue;
    }
    if (*p == '"') {
      in_str = true;
      continue;
    }
    if (p[0] == '@' && strncmp(p, "@callback", 9) == 0 &&
        !ny_pkg_is_ident_char((unsigned char)p[9])) {
      *found_cb = true;
      continue;
    }
    bool at_word_start =
        (p == txt || !ny_pkg_is_ident_char((unsigned char)p[-1]));
    if (!at_word_start)
      continue;
    if (strncmp(p, "extern", 6) == 0 &&
        isspace((unsigned char)p[6])) {
      const char *q = p + 6;
      while (*q && isspace((unsigned char)*q))
        ++q;
      if (strncmp(q, "fn", 2) == 0 &&
          !ny_pkg_is_ident_char((unsigned char)q[2])) {
        *found_ffi = true;
      }
    } else if (strncmp(p, "link", 4) == 0 &&
               isspace((unsigned char)p[4])) {
      const char *q = p + 4;
      while (*q && isspace((unsigned char)*q))
        ++q;
      if (*q == '"')
        *found_ffi = true;
    } else if (strncmp(p, "ffi_", 4) == 0) {
      *found_ffi = true;
    }
  }
  free(txt);
}

static void ny_pkg_audit_dir_caps(const char *dir, int depth,
                                  size_t *files_seen, bool *found_ffi,
                                  bool *found_cb, char *ffi_path,
                                  size_t ffi_path_cap, char *cb_path,
                                  size_t cb_path_cap) {
  if (!dir || depth > 16 || *files_seen >= 2048 || (*found_ffi && *found_cb))
    return;
  DIR *d = opendir(dir);
  if (!d)
    return;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (*files_seen >= 2048 || (*found_ffi && *found_cb))
      break;
    const char *name = ent->d_name;
    if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0 ||
        strcmp(name, ".git") == 0 || strcmp(name, "ny_modules") == 0 ||
        strcmp(name, ".nytrix") == 0)
      continue;
    char child[4096];
    ny_pkg_join(child, sizeof(child), dir, name);
#ifndef _WIN32
    struct stat st;
    if (lstat(child, &st) != 0 || S_ISLNK(st.st_mode))
      continue;
    if (S_ISDIR(st.st_mode)) {
      ny_pkg_audit_dir_caps(child, depth + 1, files_seen, found_ffi, found_cb,
                            ffi_path, ffi_path_cap, cb_path, cb_path_cap);
      continue;
    }
    if (!S_ISREG(st.st_mode))
      continue;
#else
    struct stat st;
    if (stat(child, &st) != 0)
      continue;
    if (S_ISDIR(st.st_mode)) {
      ny_pkg_audit_dir_caps(child, depth + 1, files_seen, found_ffi, found_cb,
                            ffi_path, ffi_path_cap, cb_path, cb_path_cap);
      continue;
    }
#endif
    size_t nlen = strlen(name);
    if (nlen < 3 || strcmp(name + nlen - 3, ".ny") != 0)
      continue;
    (*files_seen)++;
    bool f_ffi = false, f_cb = false;
    ny_pkg_scan_file_caps(child, &f_ffi, &f_cb);
    if (f_ffi && !*found_ffi) {
      *found_ffi = true;
      snprintf(ffi_path, ffi_path_cap, "%s", child);
    }
    if (f_cb && !*found_cb) {
      *found_cb = true;
      snprintf(cb_path, cb_path_cap, "%s", child);
    }
  }
  closedir(d);
}

static bool ny_pkg_read_dir_manifest(const char *dir, ny_pkg_manifest_t *out) {
  const char *names[] = {"ny.pkg.json", "nytrix.pkg.json", "ny.pkg"};
  for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
    char path[4096];
    ny_pkg_join(path, sizeof(path), dir, names[i]);
    if (ny_pkg_read_manifest(path, out))
      return true;
  }
  return false;
}

static int ny_pkg_audit_capabilities(const char *pkg_dir,
                                     const ny_pkg_manifest_t *m,
                                     const char *pkg_name, bool strict) {
  if (m && m->cap_invalid) {
    nyt_err("ny pkg", "package '%s' declares invalid capabilities",
            pkg_name && *pkg_name ? pkg_name : pkg_dir);
    return 1;
  }
  if (!strict && !(m && m->has_capabilities))
    return 0;
  bool found_ffi = false, found_cb = false;
  char ffi_path[4096] = {0}, cb_path[4096] = {0};
  size_t files_seen = 0;
  ny_pkg_audit_dir_caps(pkg_dir, 0, &files_seen, &found_ffi, &found_cb,
                        ffi_path, sizeof(ffi_path), cb_path, sizeof(cb_path));
  int rc = 0;
  if (found_ffi && !(m && m->cap_ffi)) {
    nyt_err("ny pkg",
            "package '%s' uses host FFI (%s) without declaring capability \"ffi\"",
            pkg_name && *pkg_name ? pkg_name : pkg_dir, ffi_path);
    rc = 1;
  }
  if (found_cb && !(m && m->cap_callback)) {
    nyt_err("ny pkg",
            "package '%s' uses callbacks (%s) without declaring capability \"callback\"",
            pkg_name && *pkg_name ? pkg_name : pkg_dir, cb_path);
    rc = 1;
  }
  return rc;
}

static bool ny_pkg_strict_caps_active(const ny_pkg_opts_t *opts) {
  if (opts && opts->strict_caps)
    return true;
  const char *env = getenv("NYTRIX_PKG_STRICT_CAPS");
  return env && *env && strcmp(env, "0") != 0;
}

static int ny_pkg_cmd_audit(int argc, char **argv, const ny_pkg_opts_t *opts) {
  const char *dir = argc > 0 && argv[0] && *argv[0] ? argv[0] : ".";
  ny_pkg_manifest_t m;
  bool has_manifest = ny_pkg_read_dir_manifest(dir, &m);
  bool strict = ny_pkg_strict_caps_active(opts) || !has_manifest ||
                !m.has_capabilities;
  int rc = ny_pkg_audit_capabilities(
      dir, has_manifest ? &m : NULL,
      (has_manifest && m.name && *m.name) ? m.name : dir, strict);
  if (rc == 0)
    nyt_msg("PKG", NYT_GREEN, "capability audit ok: %s", dir);
  if (has_manifest)
    ny_pkg_manifest_free(&m);
  return rc;
}

static int ny_pkg_install_nested(const char *dest, const ny_pkg_opts_t *opts,
                                 const ny_pkg_manifest_t *root_manifest,
                                 const char *parent_name, ny_pkg_lock_t *lock,
                                 int depth) {
  if (depth >= 64) {
    nyt_err("ny pkg",
            "dependency graph exceeds the 64-level safety bound at '%s'",
            parent_name ? parent_name : "<root>");
    return 1;
  }
  const char *names[] = {"ny.pkg.json", "nytrix.pkg.json", "ny.pkg"};
  for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
    char path[4096];
    ny_pkg_join(path, sizeof(path), dest, names[i]);
    ny_pkg_manifest_t child;
    if (!ny_pkg_read_manifest(path, &child))
      continue;
    int rc = 0;
    for (size_t j = 0; j < child.len; ++j) {
      if (ny_pkg_install_dep(&child.items[j], opts, root_manifest, child.root,
                             parent_name, lock, depth + 1) != 0) {
        rc = 1;
        break;
      }
    }
    ny_pkg_manifest_free(&child);
    return rc;
  }
  return 0;
}

static int ny_pkg_install_dep(const ny_pkg_dep_t *dep,
                              const ny_pkg_opts_t *opts,
                              const ny_pkg_manifest_t *root_manifest,
                              const char *declaring_root,
                              const char *parent_name, ny_pkg_lock_t *lock,
                              int depth) {
  if (!dep || !ny_pkg_name_ok(dep->name) || !dep->source || !*dep->source)
    return 1;
  if (parent_name && *parent_name &&
      !ny_pkg_lock_add_edge(lock, parent_name, dep->name))
    return 1;

  char *declared_source =
      ny_pkg_resolve_declared_source(dep->source, declaring_root);
  if (!declared_source)
    return 1;
  ny_pkg_dep_t resolved_dep = *dep;
  resolved_dep.source = declared_source;
  ny_pkg_lock_result_t pre =
      ny_pkg_lock_push(lock, &resolved_dep, NULL, NULL, NULL);
  if (pre == NY_PKG_LOCK_CONFLICT) {
    free(declared_source);
    return 1;
  }
  if (pre == NY_PKG_LOCK_EXISTING) {
    free(declared_source);
    return 0;
  }
  ny_pkg_lock_entry_t *reserved = &lock->items[lock->len - 1];

  char root[4096];
  ny_pkg_install_root(opts, root_manifest, root, sizeof(root));
  ny_ensure_dir_recursive(root);
  char dest[4096];
  ny_pkg_join(dest, sizeof(dest), root, dep->name);

  char *repo_source = ny_pkg_resolve_repo_source(declared_source, opts);
  const char *source = repo_source ? repo_source : declared_source;
  int rc = 0;
  char checksum[80] = {0};
  if (ny_pkg_source_is_archive(source)) {
    rc = ny_pkg_install_archive(source, dest, true, opts->verbose, true, NULL,
                                checksum, sizeof(checksum));
  } else if (ny_pkg_source_is_git(source)) {
    rc = ny_pkg_install_git(source, dep->ref, dest, opts->force, opts->verbose);
  } else {
    rc = ny_pkg_copy_local(source, dest, opts->force, opts->verbose);
  }
  if (rc != 0) {
    free(repo_source);
    free(declared_source);
    return rc;
  }
  /*
   * An archive is identified by its raw checksum, never by embedded Git metadata.
   */
  char *commit = checksum[0] ? NULL : ny_pkg_git_commit(dest);
  free(reserved->path);
  free(reserved->commit);
  free(reserved->checksum);
  reserved->path = ny_strdup(dest);
  reserved->commit = commit ? ny_strdup(commit) : NULL;
  reserved->checksum = checksum[0] ? ny_strdup(checksum) : NULL;
  if (!reserved->path || (commit && !reserved->commit) ||
      (checksum[0] && !reserved->checksum))
    rc = 1;
  /*
   * Archive installs already cached the verified raw bytes for offline use.
   */
  if (rc == 0 && !checksum[0])
    rc = ny_pkg_cache_snapshot(reserved, dest, opts->verbose);
  if (rc == 0) {
    ny_pkg_manifest_t dep_manifest;
    bool has_dm = ny_pkg_read_dir_manifest(dest, &dep_manifest);
    rc = ny_pkg_audit_capabilities(dest, has_dm ? &dep_manifest : NULL,
                                   dep->name, ny_pkg_strict_caps_active(opts));
    if (has_dm)
      ny_pkg_manifest_free(&dep_manifest);
  }
  if (rc == 0)
    rc = ny_pkg_install_nested(dest, opts, root_manifest, dep->name, lock,
                               depth);
  free(commit);
  free(repo_source);
  free(declared_source);
  if (rc == 0)
    nyt_msg("PKG", NYT_GREEN, "installed %s -> %s", dep->name, dest);
  return rc;
}

static int ny_pkg_install_manifest(ny_pkg_manifest_t *m,
                                   const ny_pkg_opts_t *opts,
                                   const char *only_name, bool refresh) {
  if (opts && opts->offline)
    return ny_pkg_install_manifest_locked(m, opts, only_name, true);
  char lock_path[4096];
  int n = snprintf(lock_path, sizeof(lock_path), "%s.lock", m->path);
  if (n <= 0 || (size_t)n >= sizeof(lock_path))
    return 1;
  if (!refresh && ny_pkg_path_exists(lock_path))
    return ny_pkg_install_manifest_locked(m, opts, only_name, false);
  ny_pkg_lock_t lock = {0};
  int rc = 0;
  for (size_t i = 0; i < m->len; ++i) {
    if (only_name && *only_name && strcmp(m->items[i].name, only_name) != 0)
      continue;
    if (ny_pkg_install_dep(&m->items[i], opts, m, m->root,
                           m->name && *m->name ? m->name : "<root>", &lock,
                           0) != 0) {
      rc = 1;
      break;
    }
  }
  if (rc == 0)
    rc = ny_pkg_write_lock(m->path, &lock);
  ny_pkg_lock_free(&lock);
  return rc;
}

static int ny_pkg_install_added_dep(ny_pkg_manifest_t *m,
                                    const ny_pkg_opts_t *opts,
                                    const char *added_name) {
  if (!m || !added_name || !*added_name || (opts && opts->offline))
    return ny_pkg_install_manifest(m, opts, NULL, true);
  ny_pkg_lock_t previous = {0};
  if (!ny_pkg_read_lock(m->path, &previous))
    return ny_pkg_install_manifest(m, opts, NULL, true);
  const ny_pkg_lock_entry_t *added = ny_pkg_lock_find(&previous, added_name);
  if (added) {
    ny_pkg_lock_free(&previous);
    return ny_pkg_install_manifest(m, opts, NULL, true);
  }
  for (size_t i = 0; i < m->len; ++i) {
    const ny_pkg_dep_t *dep = &m->items[i];
    if (strcmp(dep->name, added_name) == 0)
      continue;
    const ny_pkg_lock_entry_t *old = ny_pkg_lock_find(&previous, dep->name);
    char *resolved = ny_pkg_resolve_declared_source(dep->source, m->root);
    bool matches = old && resolved && strcmp(old->dep.source, resolved) == 0 &&
                   ny_pkg_streq_nullable(old->dep.ref, dep->ref);
    free(resolved);
    if (!matches) {
      ny_pkg_lock_free(&previous);
      nyt_err("ny pkg",
              "existing lock does not match dependency '%s'; run "
              "'ny pkg update' to refresh it",
              dep->name);
      return 1;
    }
  }
  ny_pkg_lock_t next = {0};
  int rc = 0;
  for (size_t i = 0; i < previous.len && rc == 0; ++i) {
    const ny_pkg_lock_entry_t *e = &previous.items[i];
    ny_pkg_lock_result_t pushed =
        ny_pkg_lock_push(&next, &e->dep, e->path, e->commit, e->checksum);
    if (pushed != NY_PKG_LOCK_ADDED)
      rc = 1;
  }
  for (size_t i = 0; i < previous.edge_len && rc == 0; ++i)
    if (!ny_pkg_lock_add_edge(&next, previous.edges[i].parent,
                              previous.edges[i].child))
      rc = 1;
  const ny_pkg_dep_t *new_dep = NULL;
  for (size_t i = 0; i < m->len; ++i)
    if (strcmp(m->items[i].name, added_name) == 0)
      new_dep = &m->items[i];
  if (!new_dep)
    rc = 1;
  if (rc == 0)
    rc = ny_pkg_install_dep(new_dep, opts, m, m->root,
                            m->name && *m->name ? m->name : "<root>", &next, 0);
  if (rc == 0)
    rc = ny_pkg_write_lock(m->path, &next);
  ny_pkg_lock_free(&next);
  ny_pkg_lock_free(&previous);
  return rc;
}

static int ny_pkg_cmd_init(int argc, char **argv, ny_pkg_opts_t *opts) {
  const char *name = opts->init_name && *opts->init_name
                         ? opts->init_name
                         : (argc > 0 ? argv[0] : "app");
  if (!ny_pkg_name_ok(name)) {
    nyt_err("ny pkg", "invalid package name: %s", name ? name : "");
    return 2;
  }
  ny_pkg_manifest_t m = {0};
  snprintf(m.path, sizeof(m.path), "%s", opts->manifest);
  ny_dir_name(m.root, sizeof(m.root), m.path);
  m.name = ny_strdup(name && *name ? name : "app");
  char *guessed_author = NULL;
  if (!opts->init_author)
    guessed_author = ny_pkg_guess_author();
  ny_pkg_manifest_set_meta(
      &m, opts->init_version ? opts->init_version : "0.1.0",
      opts->init_description,
      opts->init_author ? opts->init_author : guessed_author,
      opts->init_license, opts->init_repository);
  if (ny_pkg_path_exists(m.path) && !opts->force) {
    nyt_err("ny pkg", "%s already exists (use --force)", m.path);
    free(guessed_author);
    ny_pkg_manifest_free(&m);
    return 1;
  }
  int rc = ny_pkg_write_manifest(&m);
  if (rc == 0)
    nyt_msg("PKG", NYT_GREEN, "created %s", m.path);
  free(guessed_author);
  ny_pkg_manifest_free(&m);
  return rc;
}

static int ny_pkg_cmd_add(int argc, char **argv, ny_pkg_opts_t *opts,
                          const char *default_ref) {
  if (argc < 1) {
    ny_pkg_usage();
    return 2;
  }
  char *name = NULL;
  char *source = NULL;
  const char *eq = strchr(argv[0], '=');
  if (eq) {
    name = ny_pkg_trim_dup(argv[0], (size_t)(eq - argv[0]));
    source = ny_pkg_trim_dup(eq + 1, strlen(eq + 1));
  } else {
    name = ny_strdup(argv[0]);
    source = argc > 1
                 ? ny_strdup(argv[1])
                 : (opts->offline ? NULL : ny_pkg_registry_lookup(name, opts));
  }
  if (!ny_pkg_name_ok(name) || !source || !*source) {
    nyt_err("ny pkg",
            "add needs <name> <source> or a registry entry for <name>");
    free(name);
    free(source);
    return 2;
  }
  char *clean_source = NULL;
  char *clean_ref = NULL;
  ny_pkg_split_source_ref(source, default_ref, &clean_source, &clean_ref);
  ny_pkg_manifest_t m;
  if (!ny_pkg_read_manifest(opts->manifest, &m)) {
    memset(&m, 0, sizeof(m));
    snprintf(m.path, sizeof(m.path), "%s", opts->manifest);
    ny_dir_name(m.root, sizeof(m.root), m.path);
    m.name = ny_strdup("app");
    ny_pkg_manifest_set_meta(&m,
                             opts->init_version ? opts->init_version : "0.1.0",
                             opts->init_description, opts->init_author,
                             opts->init_license, opts->init_repository);
  }
  ny_pkg_manifest_push(&m, name, clean_source, clean_ref);
  char temporary[4120];
  int rc = ny_pkg_prepare_manifest(&m, temporary, sizeof(temporary));
  if (rc == 0) {
    rc = ny_pkg_install_added_dep(&m, opts, name);
    if (rc == 0 && !ny_pkg_publish_file(temporary, m.path)) {
      nyt_err("ny pkg", "cannot publish manifest %s", m.path);
      rc = 1;
    }
    if (rc) remove(temporary);
  }
  free(name);
  free(source);
  free(clean_source);
  free(clean_ref);
  ny_pkg_manifest_free(&m);
  return rc;
}

static int ny_pkg_cmd_install(int argc, char **argv, ny_pkg_opts_t *opts,
                              const char *ref) {
  if (argc > 0)
    return ny_pkg_cmd_add(argc, argv, opts, ref);
  ny_pkg_manifest_t m;
  if (!ny_pkg_read_manifest(opts->manifest, &m)) {
    nyt_err("ny pkg", "manifest not found: %s", opts->manifest);
    return 1;
  }
  int rc = ny_pkg_install_manifest(&m, opts, NULL, false);
  ny_pkg_manifest_free(&m);
  return rc;
}

static int ny_pkg_cmd_list(ny_pkg_opts_t *opts) {
  ny_pkg_manifest_t m;
  if (!ny_pkg_read_manifest(opts->manifest, &m)) {
    nyt_err("ny pkg", "manifest not found: %s", opts->manifest);
    return 1;
  }
  for (size_t i = 0; i < m.len; ++i) {
    printf("%s %s", m.items[i].name, m.items[i].source);
    if (m.items[i].ref && *m.items[i].ref)
      printf("#%s", m.items[i].ref);
    putchar('\n');
  }
  ny_pkg_manifest_free(&m);
  return 0;
}

static int ny_pkg_cmd_uninstall(int argc, char **argv, ny_pkg_opts_t *opts) {
  if (argc < 1 || !ny_pkg_name_ok(argv[0])) {
    nyt_err("ny pkg", "uninstall needs a package name");
    return 2;
  }
  const char *name = argv[0];
  ny_pkg_manifest_t m;
  bool have = ny_pkg_read_manifest(opts->manifest, &m);
  if (!have) {
    memset(&m, 0, sizeof(m));
    snprintf(m.path, sizeof(m.path), "%s", opts->manifest);
    snprintf(m.root, sizeof(m.root), ".");
  }

  char root[4096];
  ny_pkg_install_root(opts, &m, root, sizeof(root));
  char dest[4096];
  ny_pkg_join(dest, sizeof(dest), root, name);
  int rc = ny_pkg_remove_path(dest, opts->verbose);
  bool changed = ny_pkg_manifest_remove(&m, name);
  if (rc == 0 && have && changed)
    rc = ny_pkg_write_manifest(&m);
  if (rc == 0) {
    ny_pkg_remove_lockfile(m.path);
    nyt_msg("PKG", NYT_GREEN, "removed %s -> %s", name, dest);
  }
  ny_pkg_manifest_free(&m);
  return rc;
}

static void ny_pkg_print_meta(const ny_pkg_manifest_t *m) {
  nyt_kv("name", "%s", m->name && *m->name ? m->name : "app");
  nyt_kv("version", "%s", m->version && *m->version ? m->version : "0.0.0");
  if (m->description && *m->description)
    nyt_kv("description", "%s", m->description);
  if (m->author && *m->author)
    nyt_kv("author", "%s", m->author);
  if (m->license && *m->license)
    nyt_kv("license", "%s", m->license);
  if (m->repository && *m->repository)
    nyt_kv("repository", "%s", m->repository);
  if (m->has_capabilities) {
    char caps[64];
    snprintf(caps, sizeof(caps), "%s%s%s",
             m->cap_ffi ? "ffi" : "",
             (m->cap_ffi && m->cap_callback) ? ", " : "",
             m->cap_callback ? "callback" : "");
    nyt_kv("capabilities", "%s", caps[0] ? caps : "(none)");
  }
}

static int ny_pkg_cmd_info(int argc, char **argv, ny_pkg_opts_t *opts) {
  ny_pkg_manifest_t m;
  if (!ny_pkg_read_manifest(opts->manifest, &m)) {
    nyt_err("ny pkg", "manifest not found: %s", opts->manifest);
    return 1;
  }
  char root[4096];
  ny_pkg_install_root(opts, &m, root, sizeof(root));

  if (argc > 0) {
    const char *name = argv[0];
    for (size_t i = 0; i < m.len; ++i) {
      const ny_pkg_dep_t *d = &m.items[i];
      if (strcmp(d->name, name) != 0)
        continue;
      char dest[4096];
      ny_pkg_join(dest, sizeof(dest), root, d->name);
      nyt_heading("Nytrix Package");
      nyt_kv("name", "%s", d->name);
      nyt_kv("source", "%s", d->source);
      if (d->ref && *d->ref)
        nyt_kv("ref", "%s", d->ref);
      nyt_kv("path", "%s", dest);
      nyt_kv("installed", "%s", ny_pkg_path_exists(dest) ? "yes" : "no");
      ny_pkg_manifest_free(&m);
      return 0;
    }
    ny_pkg_manifest_free(&m);
    nyt_err("ny pkg", "package not in manifest: %s", name);
    return 1;
  }

  nyt_heading("Nytrix Package");
  ny_pkg_print_meta(&m);
  nyt_kv("manifest", "%s", m.path);
  nyt_kv("root", "%s", root);
  nyt_subheading("Dependencies");
  if (m.len == 0) {
    printf("  none\n");
  } else {
    for (size_t i = 0; i < m.len; ++i) {
      printf("  %s%s%s %s", nyt_clr(NYT_CYAN), m.items[i].name,
             nyt_clr(NYT_RESET), m.items[i].source);
      if (m.items[i].ref && *m.items[i].ref)
        printf("#%s", m.items[i].ref);
      putchar('\n');
    }
  }
  ny_pkg_manifest_free(&m);
  return 0;
}

static int ny_pkg_cmd_path(int argc, char **argv, ny_pkg_opts_t *opts) {
  ny_pkg_manifest_t m;
  bool have = ny_pkg_read_manifest(opts->manifest, &m);
  if (!have) {
    memset(&m, 0, sizeof(m));
    snprintf(m.root, sizeof(m.root), ".");
  }
  char root[4096];
  ny_pkg_install_root(opts, &m, root, sizeof(root));
  if (argc <= 0) {
    printf("%s\n", root);
  } else {
    char dest[4096];
    ny_pkg_join(dest, sizeof(dest), root, argv[0]);
    printf("%s\n", dest);
  }
  ny_pkg_manifest_free(&m);
  return 0;
}

static int ny_pkg_registry_upsert_repo(const ny_pkg_opts_t *opts,
                                       const char *name, const char *source) {
  if (!ny_pkg_name_ok(name) || !source || !*source) {
    nyt_err("ny pkg", "repo add needs <name> <source>");
    return 2;
  }
  char path[4096];
  ny_pkg_registry_write_path(opts, path, sizeof(path));
  char parent[4096];
  ny_dir_name(parent, sizeof(parent), path);
  ny_ensure_dir_recursive(parent);
  char *txt = ny_read_file(path);
  FILE *f = fopen(path, "wb");
  if (!f) {
    nyt_err("ny pkg", "cannot write %s: %s", path, strerror(errno));
    free(txt);
    return 1;
  }
  if (txt) {
    const char *p = txt;
    while (*p) {
      const char *line = p;
      while (*p && *p != '\n')
        p++;
      size_t n = (size_t)(p - line);
      if (*p == '\n')
        p++;
      char *tmp = ny_pkg_strndup(line, n);
      char *repo_name = NULL;
      char *repo_source = NULL;
      bool is_repo = tmp && ny_pkg_parse_registry_pair(tmp, "repo", &repo_name,
                                                       &repo_source);
      if (!is_repo || strcmp(repo_name, name) != 0)
        fprintf(f, "%.*s\n", (int)n, line);
      free(tmp);
      free(repo_name);
      free(repo_source);
    }
  }
  fprintf(f, "repo %s = %s\n", name, source);
  fclose(f);
  free(txt);
  char cache[4096];
  ny_pkg_repo_cache_path(name, cache, sizeof(cache));
  (void)ny_pkg_remove_path(cache, opts && opts->verbose);
  nyt_msg("PKG", NYT_GREEN, "repo %s -> %s", name, source);
  return 0;
}

static int ny_pkg_registry_remove_repo(const ny_pkg_opts_t *opts,
                                       const char *name) {
  if (!ny_pkg_name_ok(name)) {
    nyt_err("ny pkg", "repo remove needs a repo name");
    return 2;
  }
  char path[4096];
  ny_pkg_registry_write_path(opts, path, sizeof(path));
  char *txt = ny_read_file(path);
  if (!txt)
    return 0;
  FILE *f = fopen(path, "wb");
  if (!f) {
    nyt_err("ny pkg", "cannot write %s: %s", path, strerror(errno));
    free(txt);
    return 1;
  }
  const char *p = txt;
  while (*p) {
    const char *line = p;
    while (*p && *p != '\n')
      p++;
    size_t n = (size_t)(p - line);
    if (*p == '\n')
      p++;
    char *tmp = ny_pkg_strndup(line, n);
    char *repo_name = NULL;
    char *repo_source = NULL;
    bool is_repo = tmp && ny_pkg_parse_registry_pair(tmp, "repo", &repo_name,
                                                     &repo_source);
    if (!is_repo || strcmp(repo_name, name) != 0)
      fprintf(f, "%.*s\n", (int)n, line);
    free(tmp);
    free(repo_name);
    free(repo_source);
  }
  fclose(f);
  free(txt);
  nyt_msg("PKG", NYT_GREEN, "removed repo %s", name);
  return 0;
}

static int ny_pkg_cmd_repo(int argc, char **argv, ny_pkg_opts_t *opts) {
  const char *cmd = argc > 0 ? argv[0] : "list";
  if (strcmp(cmd, "add") == 0) {
    if (argc < 3)
      return ny_pkg_registry_upsert_repo(opts, "", "");
    return ny_pkg_registry_upsert_repo(opts, argv[1], argv[2]);
  }
  if (strcmp(cmd, "remove") == 0 || strcmp(cmd, "rm") == 0) {
    if (argc < 2)
      return ny_pkg_registry_remove_repo(opts, "");
    return ny_pkg_registry_remove_repo(opts, argv[1]);
  }
  if (strcmp(cmd, "sync") == 0) {
    const char *only = argc > 1 ? argv[1] : NULL;
    int rc = 0;
    for (size_t idx = 0; idx < ny_pkg_registry_path_count(); ++idx) {
      char path[4096];
      ny_pkg_registry_path(idx, path, sizeof(path));
      char *txt = path[0] ? ny_read_file(path) : NULL;
      if (!txt)
        continue;
      const char *p = txt;
      while (*p) {
        const char *line = p;
        while (*p && *p != '\n')
          p++;
        size_t n = (size_t)(p - line);
        if (*p == '\n')
          p++;
        char *tmp = ny_pkg_strndup(line, n);
        char *repo_name = NULL;
        char *repo_source = NULL;
        bool is_repo = tmp && ny_pkg_parse_registry_pair(
                                  tmp, "repo", &repo_name, &repo_source);
        if (is_repo && (!only || strcmp(only, repo_name) == 0)) {
          char *root = ny_pkg_repo_materialize(repo_name, repo_source, opts);
          if (root) {
            nyt_msg("PKG", NYT_GREEN, "synced repo %s -> %s", repo_name, root);
          } else {
            rc = 1;
          }
          free(root);
        }
        free(tmp);
        free(repo_name);
        free(repo_source);
      }
      free(txt);
    }
    return rc;
  }
  if (strcmp(cmd, "path") == 0 && argc > 1) {
    char path[4096];
    ny_pkg_repo_cache_path(argv[1], path, sizeof(path));
    printf("%s\n", path);
    return 0;
  }
  if (strcmp(cmd, "list") != 0 && strcmp(cmd, "ls") != 0) {
    nyt_err("ny pkg", "unknown repo command '%s'", cmd);
    return 2;
  }
  printf("%-18s %-72s %s\n", "name", "source", "cache");
  for (size_t idx = 0; idx < ny_pkg_registry_path_count(); ++idx) {
    char path[4096];
    ny_pkg_registry_path(idx, path, sizeof(path));
    char *txt = path[0] ? ny_read_file(path) : NULL;
    if (!txt)
      continue;
    const char *p = txt;
    while (*p) {
      const char *line = p;
      while (*p && *p != '\n')
        p++;
      size_t n = (size_t)(p - line);
      if (*p == '\n')
        p++;
      char *tmp = ny_pkg_strndup(line, n);
      char *repo_name = NULL;
      char *repo_source = NULL;
      bool is_repo = tmp && ny_pkg_parse_registry_pair(tmp, "repo", &repo_name,
                                                       &repo_source);
      if (is_repo) {
        char cache[4096];
        ny_pkg_repo_cache_path(repo_name, cache, sizeof(cache));
        printf("%-18s %-72s %s\n", repo_name, repo_source, cache);
      }
      free(tmp);
      free(repo_name);
      free(repo_source);
    }
    free(txt);
  }
  return 0;
}

static int ny_pkg_cmd_registry(int argc, char **argv, ny_pkg_opts_t *opts) {
  if (argc > 0) {
    char *source = ny_pkg_registry_lookup(argv[0], opts);
    if (!source)
      return 1;
    printf("%s %s\n", argv[0], source);
    free(source);
    return 0;
  }
  for (size_t idx = 0; idx < ny_pkg_registry_path_count(); ++idx) {
    char path[4096];
    ny_pkg_registry_path(idx, path, sizeof(path));
    if (path[0] && ny_pkg_path_exists(path))
      printf("%s\n", path);
  }
  return 0;
}

static int ny_pkg_char_ci(int c) { return tolower((unsigned char)c); }

static int ny_pkg_fuzzy_score_text(const char *text, const char *needle) {
  if (!needle || !*needle)
    return 0;
  if (!text || !*text)
    return -1;
  size_t tn = strlen(text);
  size_t qn = strlen(needle);
  if (tn == qn) {
    bool exact = true;
    for (size_t i = 0; i < tn; ++i) {
      if (ny_pkg_char_ci(text[i]) != ny_pkg_char_ci(needle[i])) {
        exact = false;
        break;
      }
    }
    if (exact)
      return 0;
  }
  if (tn >= qn) {
    bool prefix = true;
    for (size_t i = 0; i < qn; ++i) {
      if (ny_pkg_char_ci(text[i]) != ny_pkg_char_ci(needle[i])) {
        prefix = false;
        break;
      }
    }
    if (prefix)
      return 8 + (int)(tn - qn);
  }
  for (size_t start = 0; start < tn; ++start) {
    size_t i = 0;
    while (i < qn && start + i < tn &&
           ny_pkg_char_ci(text[start + i]) == ny_pkg_char_ci(needle[i]))
      i++;
    if (i == qn)
      return 40 + (int)start + (int)(tn - qn);
  }

  size_t q = 0;
  int gap = 0;
  int last = -1;
  for (size_t i = 0; i < tn && q < qn; ++i) {
    if (ny_pkg_char_ci(text[i]) != ny_pkg_char_ci(needle[q]))
      continue;
    if (last >= 0)
      gap += (int)i - last - 1;
    last = (int)i;
    q++;
  }
  return q == qn ? 120 + gap * 3 + (int)tn : -1;
}

static int ny_pkg_search_term_score(const ny_pkg_search_entry_t *e,
                                    const char *term) {
  int best = ny_pkg_fuzzy_score_text(e->name, term);
  int s = ny_pkg_fuzzy_score_text(e->repo, term);
  if (s >= 0 && (best < 0 || s + 35 < best))
    best = s + 35;
  s = ny_pkg_fuzzy_score_text(e->description, term);
  if (s >= 0 && (best < 0 || s + 80 < best))
    best = s + 80;
  s = ny_pkg_fuzzy_score_text(e->source, term);
  if (s >= 0 && (best < 0 || s + 120 < best))
    best = s + 120;
  return best;
}

static int ny_pkg_search_score(const ny_pkg_search_entry_t *e,
                               const char *query) {
  if (!query || !*query)
    return 1000;
  char *tmp = ny_strdup(query);
  if (!tmp)
    return -1;
  int score = 0;
  char *p = tmp;
  while (*p) {
    while (*p && isspace((unsigned char)*p))
      p++;
    if (!*p)
      break;
    char *start = p;
    while (*p && !isspace((unsigned char)*p))
      p++;
    if (*p)
      *p++ = '\0';
    int term_score = ny_pkg_search_term_score(e, start);
    if (term_score < 0) {
      free(tmp);
      return -1;
    }
    score += term_score;
  }
  free(tmp);
  return score;
}

static int ny_pkg_search_cmp(const void *a, const void *b) {
  const ny_pkg_search_entry_t *ea = (const ny_pkg_search_entry_t *)a;
  const ny_pkg_search_entry_t *eb = (const ny_pkg_search_entry_t *)b;
  if (ea->score != eb->score)
    return ea->score < eb->score ? -1 : 1;
  return strcmp(ea->name ? ea->name : "", eb->name ? eb->name : "");
}

static void ny_pkg_search_collect_registry(ny_pkg_search_list_t *out) {
  for (size_t idx = 0; idx < ny_pkg_registry_path_count(); ++idx) {
    char path[4096];
    ny_pkg_registry_path(idx, path, sizeof(path));
    char *txt = path[0] ? ny_read_file(path) : NULL;
    if (!txt)
      continue;
    const char *p = txt;
    while (*p) {
      const char *line = p;
      while (*p && *p != '\n')
        p++;
      size_t n = (size_t)(p - line);
      if (*p == '\n')
        p++;
      char *tmp = ny_pkg_strndup(line, n);
      char *name = NULL;
      char *source = NULL;
      bool ok = tmp && ny_pkg_parse_registry_pair(tmp, NULL, &name, &source);
      if (ok)
        ny_pkg_search_push(out, name, source, "registry", NULL, path, NULL,
                           NULL);
      free(tmp);
      free(name);
      free(source);
    }
    free(txt);
  }
}

static void ny_pkg_search_collect_repo_packages(ny_pkg_search_list_t *out,
                                                const char *repo_name,
                                                const char *repo_root) {
  if (!out || !repo_name || !repo_root)
    return;
#ifdef _WIN32
  (void)out;
  (void)repo_name;
  (void)repo_root;
#else
  DIR *dir = opendir(repo_root);
  if (!dir)
    return;
  struct dirent *de;
  while ((de = readdir(dir)) != NULL) {
    const char *raw = de->d_name;
    if (!raw || raw[0] == '.')
      continue;
    char path[4096];
    ny_pkg_join(path, sizeof(path), repo_root, raw);
    if (!ny_pkg_repo_entry_is_package(path))
      continue;
    char name[512];
    snprintf(name, sizeof(name), "%s", raw);
    if (ny_pkg_ends_with_ci(name, ".ny")) {
      size_t n = strlen(name);
      name[n - 3] = '\0';
    }
    char source[1024];
    snprintf(source, sizeof(source), "repo+%s/%s", repo_name, name);
    char manifest_path[4096];
    ny_pkg_repo_manifest_path(path, manifest_path, sizeof(manifest_path));
    char *version = NULL;
    char *description = NULL;
    if (manifest_path[0]) {
      ny_pkg_manifest_t m;
      if (ny_pkg_read_manifest(manifest_path, &m)) {
        version = m.version ? ny_strdup(m.version) : NULL;
        description = m.description ? ny_strdup(m.description) : NULL;
        ny_pkg_manifest_free(&m);
      }
    }
    ny_pkg_search_push(out, name, source, "repo", repo_name, path, version,
                       description);
    free(version);
    free(description);
  }
  closedir(dir);
#endif
}

static void ny_pkg_search_collect_repos(ny_pkg_search_list_t *out,
                                        const ny_pkg_opts_t *opts) {
  for (size_t idx = 0; idx < ny_pkg_registry_path_count(); ++idx) {
    char path[4096];
    ny_pkg_registry_path(idx, path, sizeof(path));
    char *txt = path[0] ? ny_read_file(path) : NULL;
    if (!txt)
      continue;
    const char *p = txt;
    while (*p) {
      const char *line = p;
      while (*p && *p != '\n')
        p++;
      size_t n = (size_t)(p - line);
      if (*p == '\n')
        p++;
      char *tmp = ny_pkg_strndup(line, n);
      char *repo_name = NULL;
      char *repo_source = NULL;
      bool ok = tmp && ny_pkg_parse_registry_pair(tmp, "repo", &repo_name,
                                                  &repo_source);
      if (ok) {
        char *repo_root = ny_pkg_repo_materialize(repo_name, repo_source, opts);
        if (repo_root) {
          ny_pkg_search_push(out, repo_name, repo_source, "repository",
                             repo_name, repo_root, NULL, "package repository");
          ny_pkg_search_collect_repo_packages(out, repo_name, repo_root);
        }
        free(repo_root);
      }
      free(tmp);
      free(repo_name);
      free(repo_source);
    }
    free(txt);
  }
}

static void ny_pkg_search_filter(ny_pkg_search_list_t *list,
                                 const char *query) {
  size_t w = 0;
  for (size_t i = 0; i < list->len; ++i) {
    int score = ny_pkg_search_score(&list->items[i], query);
    if (score < 0) {
      ny_pkg_search_entry_free(&list->items[i]);
      continue;
    }
    list->items[i].score = score;
    if (w != i)
      list->items[w] = list->items[i];
    w++;
  }
  list->len = w;
  qsort(list->items, list->len, sizeof(list->items[0]), ny_pkg_search_cmp);
}

static void ny_pkg_search_print(const ny_pkg_search_list_t *list, int limit) {
  size_t shown = 0;
  size_t max = limit > 0 ? (size_t)limit : 60;
  printf("%s%-24s %-11s %-14s %-12s %s%s\n", nyt_clr(NYT_GRAY), "name", "kind",
         "version", "repo", "source", nyt_clr(NYT_RESET));
  for (size_t i = 0; i < list->len && shown < max; ++i, ++shown) {
    const ny_pkg_search_entry_t *e = &list->items[i];
    printf("%s%-24s%s %-11s %-14s %-12s %s\n", nyt_clr(NYT_CYAN),
           e->name ? e->name : "", nyt_clr(NYT_RESET), e->kind ? e->kind : "",
           e->version ? e->version : "", e->repo ? e->repo : "",
           e->source ? e->source : "");
    if (e->description && *e->description)
      printf("  %s%s%s\n", nyt_clr(NYT_GRAY), e->description,
             nyt_clr(NYT_RESET));
  }
  if (list->len > shown)
    printf("%s... %zu more%s\n", nyt_clr(NYT_GRAY), list->len - shown,
           nyt_clr(NYT_RESET));
}

static bool ny_pkg_search_can_interact(void) {
#ifdef _WIN32
  return false;
#else
  return isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0;
#endif
}

#ifndef _WIN32
static bool ny_pkg_read_byte_after(unsigned char *out, long usec) {
  fd_set fds;
  FD_ZERO(&fds);
  FD_SET(STDIN_FILENO, &fds);
  struct timeval tv;
  tv.tv_sec = 0;
  tv.tv_usec = usec;
  int ready = select(STDIN_FILENO + 1, &fds, NULL, NULL, &tv);
  return ready > 0 && read(STDIN_FILENO, out, 1) == 1;
}
#endif

static int ny_pkg_search_pick(const ny_pkg_search_list_t *list,
                              const char *initial_query) {
#ifdef _WIN32
  (void)initial_query;
  ny_pkg_search_print(list, 40);
  return 0;
#else
  if (!ny_pkg_search_can_interact()) {
    ny_pkg_search_print(list, 40);
    return 0;
  }
  struct termios oldt;
  if (tcgetattr(STDIN_FILENO, &oldt) != 0) {
    ny_pkg_search_print(list, 40);
    return 0;
  }
  struct termios raw = oldt;
  raw.c_lflag &= (tcflag_t) ~(ICANON | ECHO);
  raw.c_cc[VMIN] = 1;
  raw.c_cc[VTIME] = 0;
  if (tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw) != 0) {
    ny_pkg_search_print(list, 40);
    return 0;
  }

  char query[256];
  snprintf(query, sizeof(query), "%s", initial_query ? initial_query : "");
  size_t selected = 0;
  int rc = 1;
  for (;;) {
    int visible[16];
    size_t visible_len = 0;
    while (visible_len < sizeof(visible) / sizeof(visible[0])) {
      int best_idx = -1;
      int best_score = 0;
      for (size_t i = 0; i < list->len; ++i) {
        bool used = false;
        for (size_t j = 0; j < visible_len; ++j) {
          if (visible[j] == (int)i) {
            used = true;
            break;
          }
        }
        if (used)
          continue;
        int score = ny_pkg_search_score(&list->items[i], query);
        if (score < 0)
          continue;
        if (best_idx < 0 || score < best_score ||
            (score == best_score &&
             strcmp(list->items[i].name ? list->items[i].name : "",
                    list->items[best_idx].name ? list->items[best_idx].name
                                               : "") < 0)) {
          best_idx = (int)i;
          best_score = score;
        }
      }
      if (best_idx < 0)
        break;
      visible[visible_len++] = best_idx;
    }
    if (selected >= visible_len)
      selected = visible_len ? visible_len - 1 : 0;
    printf("\033[2J\033[H%s%sNytrix package search%s  %s%s%s\n",
           nyt_clr(NYT_BOLD), nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET),
           nyt_clr(NYT_GRAY), "enter selects, ctrl-c cancels",
           nyt_clr(NYT_RESET));
    printf("%s/%s %s\n\n", nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET), query);
    for (size_t row = 0; row < visible_len; ++row) {
      const ny_pkg_search_entry_t *e = &list->items[visible[row]];
      bool active = row == selected;
      printf("%s%s %-24s%s %-10s %s%s%s\n", active ? nyt_clr(NYT_BOLD) : "",
             active ? ">" : " ", e->name ? e->name : "", nyt_clr(NYT_RESET),
             e->kind ? e->kind : "", nyt_clr(NYT_GRAY),
             e->source ? e->source : "", nyt_clr(NYT_RESET));
      if (e->description && *e->description)
        printf("  %s%s%s\n", nyt_clr(NYT_GRAY), e->description,
               nyt_clr(NYT_RESET));
    }
    if (!visible_len)
      printf("%sno matches%s\n", nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET));
    fflush(stdout);

    unsigned char c = 0;
    if (read(STDIN_FILENO, &c, 1) != 1)
      break;
    if (c == 3) {
      rc = 130;
      break;
    }
    if (c == '\r' || c == '\n') {
      printf("\033[2J\033[H");
      if (visible_len) {
        const ny_pkg_search_entry_t *e = &list->items[visible[selected]];
        printf("%s %s\n", e->name ? e->name : "", e->source ? e->source : "");
        rc = 0;
      }
      break;
    }
    if (c == 127 || c == 8) {
      size_t n = strlen(query);
      if (n > 0)
        query[n - 1] = '\0';
      continue;
    }
    if (c == '\033') {
      unsigned char seq[2];
      if (!ny_pkg_read_byte_after(&seq[0], 35000)) {
        rc = 130;
        break;
      }
      if (ny_pkg_read_byte_after(&seq[1], 35000) && seq[0] == '[') {
        if (seq[1] == 'A' && selected > 0)
          selected--;
        if (seq[1] == 'B' && selected + 1 < visible_len)
          selected++;
      }
      continue;
    }
    if (isprint(c)) {
      size_t n = strlen(query);
      if (n + 1 < sizeof(query)) {
        query[n] = (char)c;
        query[n + 1] = '\0';
      }
    }
  }
  tcsetattr(STDIN_FILENO, TCSAFLUSH, &oldt);
  return rc;
#endif
}

static int ny_pkg_cmd_search(int argc, char **argv, ny_pkg_opts_t *opts) {
  char query[512] = "";
  for (int i = 0; i < argc; ++i) {
    if (i > 0)
      strncat(query, " ", sizeof(query) - strlen(query) - 1);
    strncat(query, argv[i], sizeof(query) - strlen(query) - 1);
  }
  ny_pkg_search_list_t results = {0};
  ny_pkg_search_collect_registry(&results);
  ny_pkg_search_collect_repos(&results, opts);
  bool live_picker = opts->interactive && ny_pkg_search_can_interact();
  ny_pkg_search_filter(&results, live_picker ? "" : query);
  if (results.len == 0) {
    nyt_warn("ny pkg", "no packages found%s%s", query[0] ? " for " : "",
             query[0] ? query : "");
    ny_pkg_search_list_free(&results);
    return 1;
  }
  int rc = opts->interactive ? ny_pkg_search_pick(&results, query) : 0;
  if (!opts->interactive)
    ny_pkg_search_print(&results, opts->limit);
  ny_pkg_search_list_free(&results);
  return rc;
}

static int ny_pkg_cmd_venv(ny_pkg_opts_t *opts) {
  ny_pkg_manifest_t m;
  bool have = ny_pkg_read_manifest(opts->manifest, &m);
  if (!have) {
    memset(&m, 0, sizeof(m));
    snprintf(m.root, sizeof(m.root), ".");
  }
  opts->venv = true;
  opts->global = false;
  opts->system = false;
  opts->vendor = false;
  char root[4096];
  ny_pkg_install_root(opts, &m, root, sizeof(root));
  ny_ensure_dir_recursive(root);
  printf("%s\n", root);
  ny_pkg_manifest_free(&m);
  return 0;
}

static void ny_pkg_parse_opts(int *argc, char **argv, ny_pkg_opts_t *opts,
                              const char **ref) {
  ny_pkg_manifest_default(opts->manifest, sizeof(opts->manifest));
  char cwd[4096];
  if (getcwd(cwd, sizeof(cwd)))
    snprintf(opts->root, sizeof(opts->root), "%s", cwd);
  int w = 1;
  for (int r = 1; r < *argc; ++r) {
    const char *a = argv[r];
    int color_mode = -2;
    int color_idx = r;
    char err[256];
    int color_rc = ny_arg_consume_color(&color_idx, *argc, argv, &color_mode,
                                        err, sizeof(err));
    if (color_rc < 0) {
      nyt_err("ny pkg", "%s", err);
    } else if (color_rc > 0) {
      ny_arg_apply_color_mode(color_mode);
      r = color_idx;
    } else if (strcmp(a, "--global") == 0 || strcmp(a, "--user") == 0 ||
               strcmp(a, "-g") == 0) {
      opts->global = true;
      opts->system = false;
      opts->venv = false;
      opts->vendor = false;
    } else if (strcmp(a, "--system") == 0 || strcmp(a, "--syswide") == 0) {
      opts->system = true;
      opts->global = false;
      opts->venv = false;
      opts->vendor = false;
    } else if (strcmp(a, "--venv") == 0) {
      opts->venv = true;
      opts->global = false;
      opts->system = false;
      opts->vendor = false;
    } else if (strcmp(a, "--vendor") == 0 || strcmp(a, "--vendored") == 0 ||
               strcmp(a, "--repo-local") == 0) {
      opts->vendor = true;
      opts->venv = false;
      opts->global = false;
      opts->system = false;
    } else if (strcmp(a, "--inplace") == 0 || strcmp(a, "--local") == 0) {
      opts->venv = false;
      opts->global = false;
      opts->system = false;
      opts->vendor = false;
    } else if (strcmp(a, "--force") == 0) {
      opts->force = true;
    } else if (strcmp(a, "--offline") == 0) {
      opts->offline = true;
    } else if (strcmp(a, "--strict-caps") == 0) {
      opts->strict_caps = true;
    } else if (strcmp(a, "--verbose") == 0 || strcmp(a, "-v") == 0) {
      opts->verbose = true;
    } else if (strcmp(a, "--interactive") == 0 || strcmp(a, "-i") == 0) {
      opts->interactive = true;
    } else if (strcmp(a, "--limit") == 0 && r + 1 < *argc) {
      ny_parse_int(argv[++r], &opts->limit);
    } else if (strncmp(a, "--limit=", 8) == 0) {
      ny_parse_int(a + 8, &opts->limit);
    } else if (strcmp(a, "--manifest") == 0 && r + 1 < *argc) {
      snprintf(opts->manifest, sizeof(opts->manifest), "%s", argv[++r]);
    } else if (strncmp(a, "--manifest=", 11) == 0) {
      snprintf(opts->manifest, sizeof(opts->manifest), "%s", a + 11);
    } else if (strcmp(a, "--root") == 0 && r + 1 < *argc) {
      snprintf(opts->install_root, sizeof(opts->install_root), "%s", argv[++r]);
    } else if (strncmp(a, "--root=", 7) == 0) {
      snprintf(opts->install_root, sizeof(opts->install_root), "%s", a + 7);
    } else if (strcmp(a, "--ref") == 0 && r + 1 < *argc) {
      *ref = argv[++r];
    } else if (strncmp(a, "--ref=", 6) == 0) {
      *ref = a + 6;
    } else if (strcmp(a, "--name") == 0 && r + 1 < *argc) {
      opts->init_name = argv[++r];
    } else if (strncmp(a, "--name=", 7) == 0) {
      opts->init_name = a + 7;
    } else if (strcmp(a, "--version") == 0 && r + 1 < *argc) {
      opts->init_version = argv[++r];
    } else if (strncmp(a, "--version=", 10) == 0) {
      opts->init_version = a + 10;
    } else if (strcmp(a, "--description") == 0 && r + 1 < *argc) {
      opts->init_description = argv[++r];
    } else if (strncmp(a, "--description=", 14) == 0) {
      opts->init_description = a + 14;
    } else if (strcmp(a, "--author") == 0 && r + 1 < *argc) {
      opts->init_author = argv[++r];
    } else if (strncmp(a, "--author=", 9) == 0) {
      opts->init_author = a + 9;
    } else if (strcmp(a, "--license") == 0 && r + 1 < *argc) {
      opts->init_license = argv[++r];
    } else if (strncmp(a, "--license=", 10) == 0) {
      opts->init_license = a + 10;
    } else if ((strcmp(a, "--repository") == 0 || strcmp(a, "--repo") == 0) &&
               r + 1 < *argc) {
      opts->init_repository = argv[++r];
    } else if (strncmp(a, "--repository=", 13) == 0) {
      opts->init_repository = a + 13;
    } else if (strncmp(a, "--repo=", 7) == 0) {
      opts->init_repository = a + 7;
    } else {
      argv[w++] = argv[r];
    }
  }
  *argc = w;
  argv[w] = NULL;
}

static void ny_new_usage(void) {
  static const ny_pkg_usage_entry_t options[] = {
      {"--name NAME        ", "package name when it differs from dir"},
      {"--author NAME      ", "author metadata"},
      {"--version VER      ", "version metadata (default 0.1.0)"},
      {"--license NAME     ", "license metadata"},
      {"--description TEXT ", "description metadata"},
      {"--repository URL   ", "repository metadata"},
      {"--force            ", "overwrite generated files"},
  };
  nyt_heading("Nytrix New");
  printf("%susage:%s %sny new%s %s[dir] [options]%s\n\n", nyt_clr(NYT_BOLD),
         nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET),
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  Creates a small app project with %sny.pkg.json%s, %ssrc/main.ny%s, "
         "README,\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET));
  printf("  and local package/cache ignores. Dependencies install with %sny "
         "pkg add%s.\n\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  ny_pkg_usage_section("options", options, sizeof(options) / sizeof(options[0]),
                       NYT_GREEN);
}

static const char *ny_pkg_basename(const char *path) {
  if (!path || !*path)
    return "app";
  const char *slash = strrchr(path, '/');
#ifdef _WIN32
  const char *bslash = strrchr(path, '\\');
  if (bslash && (!slash || bslash > slash))
    slash = bslash;
#endif
  return slash && slash[1] ? slash + 1 : path;
}

static char *ny_pkg_clean_name(const char *raw) {
  raw = raw && *raw ? raw : "app";
  size_t n = strlen(raw);
  char *out = (char *)malloc(n + 1);
  if (!out)
    return NULL;
  size_t w = 0;
  for (size_t i = 0; i < n; ++i) {
    unsigned char c = (unsigned char)raw[i];
    if (isalnum(c) || c == '_' || c == '-' || c == '.')
      out[w++] = (char)c;
    else if (w > 0 && out[w - 1] != '-')
      out[w++] = '-';
  }
  while (w > 0 && out[w - 1] == '-')
    w--;
  out[w] = '\0';
  if (w == 0) {
    free(out);
    return ny_strdup("app");
  }
  return out;
}

static int ny_pkg_write_text_file(const char *path, const char *text,
                                  bool force) {
  if (ny_pkg_path_exists(path) && !force) {
    nyt_err("ny new", "%s already exists (use --force)", path);
    return 1;
  }
  char parent[4096];
  ny_dir_name(parent, sizeof(parent), path);
  ny_ensure_dir_recursive(parent);
  FILE *f = fopen(path, "wb");
  if (!f) {
    nyt_err("ny new", "cannot write %s: %s", path, strerror(errno));
    return 1;
  }
  fputs(text ? text : "", f);
  fclose(f);
  return 0;
}

int ny_new_main(int argc, char **argv) {
  ny_pkg_opts_t opts;
  memset(&opts, 0, sizeof(opts));
  const char *ref = NULL;
  ny_pkg_parse_opts(&argc, argv, &opts, &ref);
  (void)ref;

  const char *arg = argc > 1 ? argv[1] : NULL;
  if (arg && (strcmp(arg, "help") == 0 || strcmp(arg, "-h") == 0 ||
              strcmp(arg, "--help") == 0)) {
    ny_new_usage();
    return 0;
  }

  const char *dir =
      arg && *arg
          ? arg
          : (opts.init_name && *opts.init_name ? opts.init_name : "app");
  char *name = ny_pkg_clean_name(opts.init_name && *opts.init_name
                                     ? opts.init_name
                                     : ny_pkg_basename(dir));
  if (!name)
    return 1;

  ny_ensure_dir_recursive(dir);
  char src_dir[4096];
  char main_path[4096];
  char readme_path[4096];
  char ignore_path[4096];
  ny_pkg_join(src_dir, sizeof(src_dir), dir, "src");
  ny_pkg_join(main_path, sizeof(main_path), src_dir, "main.ny");
  ny_pkg_join(readme_path, sizeof(readme_path), dir, "README.md");
  ny_pkg_join(ignore_path, sizeof(ignore_path), dir, ".gitignore");
  ny_ensure_dir_recursive(src_dir);

  char *guessed_author = NULL;
  if (!opts.init_author)
    guessed_author = ny_pkg_guess_author();

  ny_pkg_manifest_t m = {0};
  ny_pkg_join(m.path, sizeof(m.path), dir, "ny.pkg.json");
  ny_dir_name(m.root, sizeof(m.root), m.path);
  m.name = ny_strdup(name);
  ny_pkg_manifest_set_meta(&m, opts.init_version ? opts.init_version : "0.1.0",
                           opts.init_description ? opts.init_description
                                                 : "Nytrix app",
                           opts.init_author ? opts.init_author : guessed_author,
                           opts.init_license, opts.init_repository);

  int rc = 0;
  if (ny_pkg_path_exists(m.path) && !opts.force) {
    nyt_err("ny new", "%s already exists (use --force)", m.path);
    rc = 1;
  } else {
    rc = ny_pkg_write_manifest(&m);
  }

  char main_text[1024];
  snprintf(main_text, sizeof(main_text),
           "use core\n\n"
           "fn main() int {\n"
           "   print(\"hello from %s\")\n"
           "   print(\"argc=\" + to_str(argc()))\n"
           "   0\n"
           "}\n",
           name);
  if (rc == 0)
    rc = ny_pkg_write_text_file(main_path, main_text, opts.force);

  char readme_text[4096];
  snprintf(readme_text, sizeof(readme_text),
           "# %s\n\n"
           "Nytrix app created with `ny new`.\n\n"
           "## Quickstart\n\n"
           "```bash\n"
           "ny src/main.ny              # JIT/default run\n"
           "ny -run src/main.ny         # build and run native\n"
           "ny -emit-only -o app src/main.ny\n"
           "./app\n"
           "```\n\n"
           "## Tooling\n\n"
           "```bash\n"
           "ny fmt --fix            # format source\n"
           "ny fmt --check          # check formatting\n"
           "ny test                 # run tests\n"
           "ny doc search imports   # search docs and stdlib APIs\n"
           "```\n\n"
           "## Dependencies\n\n"
           "```bash\n"
           "ny pkg add foo ../foo\n"
           "ny pkg add bar git+https://example.com/bar.git#main\n"
           "ny pkg add arc ./arcfoo.tgz\n"
           "ny pkg list\n"
           "ny pkg uninstall foo\n"
           "```\n",
           name);
  if (rc == 0)
    rc = ny_pkg_write_text_file(readme_path, readme_text, opts.force);
  if (rc == 0)
    rc = ny_pkg_write_text_file(ignore_path, "ny_modules/\n.nytrix/\n*.out\n",
                                opts.force);

  if (rc == 0) {
    nyt_msg("NEW", NYT_GREEN, "created %s", dir);
    nyt_kv("run", "cd %s && ny src/main.ny", dir);
    nyt_kv("aot", "cd %s && ny -run src/main.ny", dir);
  }
  free(guessed_author);
  ny_pkg_manifest_free(&m);
  free(name);
  return rc;
}

int ny_pkg_main(int argc, char **argv) {
  ny_pkg_opts_t opts;
  memset(&opts, 0, sizeof(opts));
  const char *ref = NULL;
  ny_pkg_parse_opts(&argc, argv, &opts, &ref);
  const char *cmd = argc > 1 ? argv[1] : "help";
  char **args = argc > 2 ? argv + 2 : argv + argc;
  int nargs = argc > 2 ? argc - 2 : 0;
  if (strcmp(cmd, "pkg") == 0 && nargs > 0) {
    cmd = args[0];
    args++;
    nargs--;
  }
  if (strcmp(cmd, "help") == 0 || strcmp(cmd, "-h") == 0 ||
      strcmp(cmd, "--help") == 0) {
    ny_pkg_usage();
    return 0;
  }
  if (nargs > 0 &&
      (strcmp(args[0], "-h") == 0 || strcmp(args[0], "--help") == 0) &&
      (strcmp(cmd, "add") == 0 || strcmp(cmd, "get") == 0 ||
       strcmp(cmd, "install") == 0 || strcmp(cmd, "sync") == 0)) {
    printf("Usage: ny pkg %s\n\n", cmd);
    ny_pkg_usage();
    return 0;
  }
  if (strcmp(cmd, "init") == 0)
    return ny_pkg_cmd_init(nargs, args, &opts);
  if (strcmp(cmd, "new") == 0)
    return ny_new_main(nargs + 1, argv + 1);
  if (strcmp(cmd, "add") == 0 || strcmp(cmd, "get") == 0)
    return ny_pkg_cmd_add(nargs, args, &opts, ref);
  if (strcmp(cmd, "install") == 0 || strcmp(cmd, "sync") == 0)
    return ny_pkg_cmd_install(nargs, args, &opts, ref);
  if (strcmp(cmd, "uninstall") == 0 || strcmp(cmd, "remove") == 0 ||
      strcmp(cmd, "rm") == 0)
    return ny_pkg_cmd_uninstall(nargs, args, &opts);
  if (strcmp(cmd, "update") == 0) {
    opts.force = false;
    ny_pkg_manifest_t m;
    if (!ny_pkg_read_manifest(opts.manifest, &m)) {
      nyt_err("ny pkg", "manifest not found: %s", opts.manifest);
      return 1;
    }
    if (nargs > 0)
      nyt_msg("PKG", NYT_YELLOW,
              "updating the complete lock graph, including '%s'", args[0]);
    int rc = ny_pkg_install_manifest(&m, &opts, NULL, true);
    ny_pkg_manifest_free(&m);
    return rc;
  }
  if (strcmp(cmd, "list") == 0)
    return ny_pkg_cmd_list(&opts);
  if (strcmp(cmd, "info") == 0 || strcmp(cmd, "show") == 0)
    return ny_pkg_cmd_info(nargs, args, &opts);
  if (strcmp(cmd, "audit") == 0 || strcmp(cmd, "check") == 0)
    return ny_pkg_cmd_audit(nargs, args, &opts);
  if (strcmp(cmd, "path") == 0)
    return ny_pkg_cmd_path(nargs, args, &opts);
  if (strcmp(cmd, "venv") == 0)
    return ny_pkg_cmd_venv(&opts);
  if (strcmp(cmd, "repo") == 0 || strcmp(cmd, "repos") == 0)
    return ny_pkg_cmd_repo(nargs, args, &opts);
  if (strcmp(cmd, "search") == 0 || strcmp(cmd, "find") == 0)
    return ny_pkg_cmd_search(nargs, args, &opts);
  if (strcmp(cmd, "registry") == 0)
    return ny_pkg_cmd_registry(nargs, args, &opts);
  nyt_err("ny pkg", "unknown command '%s'", cmd);
  ny_pkg_usage();
  return 2;
}
