/* Shared compiler utilities for file I/O, strings, paths, and diagnostics. */
#ifndef NY_COMPILER_UTIL_H
#define NY_COMPILER_UTIL_H

#include "base/compat.h"
#include "base/env.h"
#include <ctype.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static inline char *ny_read_file_raw(const char *path, size_t *out_len) {
  if (!path)
    return NULL;
  FILE *f = fopen(path, "rb");
  if (!f)
    return NULL;
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return NULL;
  }
  long size = ftell(f);
  if (size < 0) {
    fclose(f);
    return NULL;
  }
  if (fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return NULL;
  }
  size_t file_size = (size_t)size;
  if (file_size == SIZE_MAX) {
    fclose(f);
    return NULL;
  }
  char *content = malloc(file_size + 1);
  if (!content) {
    fclose(f);
    return NULL;
  }
  size_t read = fread(content, 1, file_size, f);
  content[read] = '\0';
  fclose(f);
  if (out_len)
    *out_len = read;
  return content;
}
char *ny_read_file(const char *path);
char *ny_read_url(const char *url);
int ny_write_file(const char *path, const char *content, size_t len);
bool ny_write_if_changed(const char *path, const char *content, size_t len);
void ny_write_text_file(const char *path, const char *contents);
int ny_copy_file(const char *src, const char *dst);
bool ny_sha256_file_hex(const char *path, char out[65]);
/* Creates path and its parents; fails if a component cannot be a directory. */
bool ny_mkdir_p(const char *path);
/* Same operation with the POSIX mode used for newly created components. */
bool ny_mkdir_p_mode(const char *path, unsigned int mode);
static inline int ny_ensure_dir(const char *path) {
  struct stat st = {0};
  if (stat(path, &st) == -1) {
#ifdef _WIN32
    return _mkdir(path);
#else
    return mkdir(path, 0755);
#endif
  }
  return 0;
}

static inline void ny_ensure_dir_recursive(const char *path) {
  (void)ny_mkdir_p(path);
}

const char *ny_get_temp_dir(void);
static inline void ny_join_path(char *out, size_t out_len, const char *dir,
                                const char *name) {
  if (!out || out_len == 0)
    return;
  if (!dir || !*dir) {
    snprintf(out, out_len, "%s", name ? name : "");
    return;
  }
  size_t dlen = strlen(dir);
  int needs_sep =
      (dlen > 0 && dir[dlen - 1] != '/' && dir[dlen - 1] != '\\') ? 1 : 0;
  if (needs_sep)
    snprintf(out, out_len, "%s/%s", dir, name ? name : "");
  else
    snprintf(out, out_len, "%s%s", dir, name ? name : "");
}
bool ny_extract_line(const char *src, int line, const char **out_start,
                     size_t *out_len);

char *ny_strdup(const char *s);

/* If path names a project-local shared object with a sibling .c source,
 * build (or reuse) <tmpdir>/nytrix-shlib/<basename> and return that path
 * (malloc'd). Otherwise return a copy of path. Caller always frees. */
char *ny_ensure_shared_lib(const char *path);

static inline bool ny_env_is_truthy(const char *value) {
  return ny_env_value_truthy(value);
}
bool ny_env_enabled(const char *name);
bool ny_env_enabled_default_on(const char *name);
const char *ny_env_str(const char *name);
const char *ny_env_str_nonempty(const char *name);
int ny_env_int(const char *name, int fallback);
int ny_env_int_range(const char *name, int fallback, int minv, int maxv);
static inline bool ny_path_readable(const char *path) {
  return path && *path && ny_access(path, R_OK) == 0;
}
static inline bool ny_symbol_path_char(int c) {
  return isalnum((unsigned char)c) || c == '_' || c == '.';
}
bool ny_compiler_asserts_enabled(void);
void ny_compiler_assert_fail(const char *file, int line, const char *func,
                             const char *cond, const char *fmt, ...);
void ny_compiler_invariant_fail(const char *file, int line, const char *func,
                                const char *invariant_name,
                                const char *src_file, int src_line, int src_col,
                                const char *module_or_fn,
                                const char *state_detail, const char *fmt, ...);
bool ny_str_list_append(char ***list, size_t *len, size_t *cap,
                        const char *str);
void ny_str_list_free(char **list, size_t count);

#define NY_FNV1A64_OFFSET_BASIS UINT64_C(14695981039346656037)
#define NY_FNV1A64_PRIME UINT64_C(1099511628211)
#define NY_FNV1A32_OFFSET_BASIS UINT32_C(2166136261)
#define NY_FNV1A32_PRIME UINT32_C(16777619)

/* qsort comparator for doubles (ascending; NaN compares equal). */
static inline int ny_cmp_double(const void *a, const void *b) {
  double x = *(const double *)a;
  double y = *(const double *)b;
  return (x > y) - (x < y);
}

/* Trim ASCII whitespace in place; returns the first non-space byte. */
static inline char *ny_str_trim_inplace(char *text) {
  while (isspace((unsigned char)*text))
    ++text;
  size_t length = strlen(text);
  while (length && isspace((unsigned char)text[length - 1]))
    text[--length] = '\0';
  return text;
}

/* Looks like a path rather than a bare program name: has a separator or
 * a drive prefix. */
static inline int ny_path_like(const char *s) {
  if (!s || !*s)
    return 0;
  if (strchr(s, '\\') || strchr(s, '/'))
    return 1;
  return isalpha((unsigned char)s[0]) && s[1] == ':';
}

uint64_t ny_fnv1a64(const void *data, size_t len, uint64_t seed);
uint64_t ny_fnv1a64_cstr(const char *s, uint64_t seed);
uint64_t ny_hash64_fast(const void *data, size_t len);
uint64_t ny_hash64_fast_cstr(const char *s);
static inline uint64_t ny_hash64(const void *data, size_t len) {
  return ny_hash64_fast(data, len);
}
static inline uint64_t ny_hash64_cstr(const char *s) {
  return ny_hash64_fast_cstr(s);
}
/* Continue a 32-bit FNV-1a hash over the bytes of a NUL-terminated string.
 * Bytes are hashed unsigned. Chain calls to hash composite keys. */
static inline uint32_t ny_fnv1a32_str(uint32_t h, const char *s) {
  for (const unsigned char *p = (const unsigned char *)s; *p; ++p)
    h = (h ^ *p) * NY_FNV1A32_PRIME;
  return h;
}
static inline uint32_t ny_hash32_cstr(const char *s) {
  return ny_fnv1a32_str(NY_FNV1A32_OFFSET_BASIS, s ? s : "");
}
static inline uint64_t ny_hash64_u64(uint64_t seed, uint64_t v) {
  return ny_fnv1a64(&v, sizeof(v), seed ? seed : NY_FNV1A64_OFFSET_BASIS);
}

#define NY_COMPILER_ASSERT(cond, msg)                                    \
  do {                                                                   \
    if (ny_compiler_asserts_enabled() && !(cond))                        \
      ny_compiler_assert_fail(__FILE__, __LINE__, __func__, #cond, "%s", \
                              (msg));                                    \
  } while (0)

#define NY_COMPILER_ASSERTF(cond, fmt, ...)                        \
  do {                                                             \
    if (ny_compiler_asserts_enabled() && !(cond))                  \
      ny_compiler_assert_fail(__FILE__, __LINE__, __func__, #cond, \
                              (fmt), ##__VA_ARGS__);               \
  } while (0)

#define NY_INVARIANT_ASSERT(cond, inv_name, src_file, src_line, src_col,      \
                            mod_fn, state, fmt, ...)                          \
  do {                                                                        \
    if (ny_compiler_asserts_enabled() && !(cond)) {                           \
      ny_compiler_invariant_fail(__FILE__, __LINE__, __func__, (inv_name),    \
                                 (src_file), (int)(src_line), (int)(src_col), \
                                 (mod_fn), (state), (fmt), ##__VA_ARGS__);    \
    }                                                                         \
  } while (0)

static inline bool ny_add_range_ok(int64_t a, int64_t b, int64_t *out) {
  return !__builtin_add_overflow(a, b, out);
}
static inline bool ny_sub_range_ok(int64_t a, int64_t b, int64_t *out) {
  return !__builtin_sub_overflow(a, b, out);
}
static inline bool ny_mul_range_ok(int64_t a, int64_t b, int64_t *out) {
  return !__builtin_mul_overflow(a, b, out);
}

static inline bool ny_has_suffix(const char *str, const char *suffix) {
  size_t a = strlen(str), b = strlen(suffix);
  return a >= b && memcmp(str + a - b, suffix, b) == 0;
}

static inline const char *ny_base_name(const char *path) {
  if (!path || !*path)
    return ".";
  const char *s = strrchr(path, '/');
  return s ? s + 1 : path;
}

/* Returns heap-allocated joined path; caller must free. */
static inline char *ny_path_join_alloc(const char *dir, const char *name) {
  if (!dir || !*dir)
    return name && *name ? ny_strdup(name) : ny_strdup(".");
  size_t dlen = strlen(dir);
  int needs_sep = (dir[dlen - 1] != '/' && dir[dlen - 1] != '\\') ? 1 : 0;
  size_t nlen = name ? strlen(name) : 0;
  size_t out_len = 0;
  if (!ny_size_add_ok(dlen, (size_t)needs_sep, &out_len) ||
      !ny_size_add_ok(out_len, nlen, &out_len) ||
      !ny_size_add_ok(out_len, 1, &out_len))
    return NULL;
  char *out = (char *)malloc(out_len);
  if (!out)
    return NULL;
  memcpy(out, dir, dlen);
  if (needs_sep)
    out[dlen] = '/';
  memcpy(out + dlen + (size_t)needs_sep, name ? name : "", nlen + 1);
  return out;
}

/* Writes directory portion of path into out (modifies in-place if out==path).
 */
static inline void ny_dir_name(char *out, size_t out_len, const char *path) {
  if (!out || out_len == 0)
    return;
  if (!path || !*path) {
    snprintf(out, out_len, ".");
    return;
  }
  snprintf(out, out_len, "%s", path);
  char *slash = strrchr(out, '/');
#ifdef _WIN32
  char *bslash = strrchr(out, '\\');
  if (bslash && (!slash || bslash > slash))
    slash = bslash;
#endif
  if (slash) {
    /* Preserve trailing slash for root paths */
    if (slash == out) {
      out[1] = '\0';
    } else {
      *slash = '\0';
    }
  } else {
    snprintf(out, out_len, ".");
  }
}

static inline bool ny_is_ident_char(int c) {
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
         (c >= '0' && c <= '9') || c == '_';
}

static inline bool ny_name_tail_is(const char *name, const char *tail) {
  if (!name || !tail)
    return false;
  size_t nl = strlen(name);
  size_t tl = strlen(tail);
  if (tl > nl)
    return false;
  if (strcmp(name + nl - tl, tail) != 0)
    return false;
  return tl == nl || name[nl - tl - 1] == '.';
}
static inline const char *ny_name_leaf(const char *name) {
  if (!name)
    return NULL;
  const char *dot = strrchr(name, '.');
  return dot ? dot + 1 : name;
}
static inline const char *ny_generic_type_leaf(const char *name) {
  if (!name)
    return NULL;
  while (*name == '?' || *name == '*')
    name++;
  /*
   * Strip module qualification from the generic constructor, not from a
   * qualified type argument.  Looking for the last dot in the whole string
   * turns Result<Code<module.Type>, str> into Type>, str>, which breaks
   * generic-base matching and argument extraction.
   */
  const char *end = strchr(name, '<');
  if (!end)
    end = name + strlen(name);
  const char *dot = NULL;
  for (const char *p = name; p < end; ++p)
    if (*p == '.')
      dot = p;
  return dot ? dot + 1 : name;
}
static inline bool ny_generic_type_base_is(const char *name, const char *base) {
  const char *leaf = ny_generic_type_leaf(name);
  const char *base_leaf = ny_generic_type_leaf(base);
  if (!leaf || !base_leaf)
    return false;
  const char *lt = strchr(leaf, '<');
  size_t leaf_len = lt ? (size_t)(lt - leaf) : strlen(leaf);
  const char *base_lt = strchr(base_leaf, '<');
  size_t base_len = base_lt ? (size_t)(base_lt - base_leaf) : strlen(base_leaf);
  return leaf_len == base_len && strncmp(leaf, base_leaf, leaf_len) == 0;
}
static inline char *ny_generic_type_arg_owned(const char *name, size_t index) {
  const char *leaf = ny_generic_type_leaf(name);
  if (!leaf)
    return NULL;
  const char *lt = strchr(leaf, '<');
  const char *gt = strrchr(leaf, '>');
  if (!lt || !gt || gt <= lt)
    return NULL;
  const char *start = lt + 1;
  size_t current = 0;
  int depth = 0;
  for (const char *p = start; p <= gt; ++p) {
    bool at_end = p == gt;
    if (!at_end) {
      if (*p == '<') {
        depth++;
        continue;
      }
      if (*p == '>') {
        depth--;
        continue;
      }
      if (*p != ',' || depth != 0) {
        continue;
      }
    }
    if (current == index) {
      while (start < p && (*start == ' ' || *start == '\t'))
        start++;
      while (p > start && (p[-1] == ' ' || p[-1] == '\t'))
        p--;
      size_t n = (size_t)(p - start);
      size_t bytes = 0;
      if (!ny_size_add_ok(n, 1, &bytes))
        return NULL;
      char *out = malloc(bytes);
      if (!out)
        return NULL;
      memcpy(out, start, n);
      out[n] = '\0';
      return out;
    }
    current++;
    start = p + 1;
  }
  return NULL;
}

int ny_levenshtein(const char *s1, const char *s2);
bool ny_log_should_emit(const char *fmt);

void ny_complexity_note(const char *file, int line, const char *func,
                        const char *category, const char *detail);

#define NY_COMPLEXITY_NOTE(cat, detail)                             \
  ny_complexity_note(__FILE__, __LINE__, __func__, (cat), (detail))

const char *ny_src_root(void);
const char *ny_default_cache_root_dir(void);
/* Atomically publish a completed cache temporary in its managed directory.
 * Old published entries are evicted under a directory lock to keep at most
 * 4096 files and NYTRIX_CACHE_MAX_MB MiB (default 256) per directory.
 * A rejected publication leaves the temporary owned by the caller. */
bool ny_cache_publish_file(const char *temporary, const char *destination);
/* Keep a selected cache input and its sidecars alive until consumed. Zero
 * means unavailable; release a nonzero token before publishing to that dir. */
intptr_t ny_cache_read_lock(const char *path);
void ny_cache_read_unlock(intptr_t token);
const char *ny_get_executable_path(void);
char *ny_get_executable_dir(void);

char *ny_format_snippet(const char *src, int line, int col, int len,
                        const char *color, size_t *out_len);
void ny_print_snippet(const char *src, int line, int col, int len,
                      const char *color);

#include <errno.h>
#ifndef _WIN32
#include <unistd.h>
#endif
static inline bool ny_write_all(int fd, const void *buf, size_t len) {
  const char *p = (const char *)buf;
  while (len > 0) {
    ssize_t n = write(fd, p, len);
    if (n < 0) {
      if (errno == EINTR)
        continue;
      return false;
    }
    p += n;
    len -= (size_t)n;
  }
  return true;
}

static inline bool ny_parse_int(const char *s, int *out) {
  if (!s || !*s || !out)
    return false;
  char *end = NULL;
  errno = 0;
  long v = strtol(s, &end, 10);
  if (end == s || *end != '\0' || errno == ERANGE || v < -2147483647L - 1 ||
      v > 2147483647L)
    return false;
  *out = (int)v;
  return true;
}

static inline bool ny_parse_f64(const char *s, double *out) {
  if (!s || !*s || !out)
    return false;
  char *end = NULL;
  errno = 0;
  double v = strtod(s, &end);
  if (end == s || *end != '\0' || errno == ERANGE)
    return false;
  *out = v;
  return true;
}

/*
 * Advance a quote/escape scanner over one character.
 *
 * `quote` holds the active string-delimiter character, or 0 when scanning
 * outside a quoted run. Inside a run, escapes are consumed first and the
 * matching delimiter closes it, exactly as the cmd tooling scanners did
 * inline before sharing this helper. Returns true when the character was
 * part of an open quoted run; false when scanner state is inactive and the
 * caller should test its own delimiters or contexts.
 */
static inline bool ny_scan_ctx_step(int *quote, int *esc, char ch) {
  if (!quote || !esc || !*quote)
    return false;
  if (*esc)
    *esc = 0;
  else if (ch == '\\')
    *esc = 1;
  else if (ch == *quote)
    *quote = 0;
  return true;
}

#endif
