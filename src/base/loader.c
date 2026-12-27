/*
 * Source-loader and module resolver: reads files, resolves import paths,
 * manages stdlib discovery, and owns the compilation-unit lifecycle.
 */
#include "base/loader.h"
#include "base/common.h"
#include "base/debug.h"
#include "base/remote.h"
#include "base/trace.h"
#include "code/lang/ny/parser/ast.h"
#ifdef _WIN32
#include "base/compat.h"
#endif
#include "base/util.h"
#include "code/lang/ny/parser/parser.h"

#include <ctype.h>
#include <dirent.h>
#if defined(__AVX2__)
#include <immintrin.h>
#elif defined(__SSE2__)
#include <emmintrin.h>
#endif
#include <errno.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/stat.h>
#include <time.h>
#ifndef _WIN32
#include <fcntl.h>
#include <pthread.h>
#include <unistd.h>
#endif
#ifdef _WIN32
#include <io.h>
#include <stdlib.h>
#endif
#ifndef _WIN32
#include <sys/file.h>
#endif

typedef struct ny_std_mod {
  ny_module_id_t id;
  uint32_t features;
  char *name;
  char *path;
  char *package;
} ny_std_mod;

static ny_std_mod *ny_std_mods = NULL;
static size_t ny_std_mods_len = 0;
static size_t ny_std_mods_cap = 0;

typedef struct {
  const char *key;
  int idx;
} ny_mod_slot;

typedef struct {
  const char *key;
  bool used;
} ny_pkg_slot;

static ny_mod_slot *ny_std_mod_ht = NULL;
static size_t ny_std_mod_ht_cap = 0;
static ny_mod_slot *ny_std_prefix_ht = NULL;
static size_t ny_std_prefix_ht_cap = 0;
static ny_pkg_slot *ny_std_pkg_ht = NULL;
static size_t ny_std_pkg_ht_cap = 0;
static time_t ny_std_latest_src_mtime = 0;
static int ny_std_latest_src_mtime_known = 0;
static uint64_t ny_std_latest_src_fingerprint = 0;
static int ny_std_latest_src_fingerprint_known = 0;
static int ny_std_mods_init = 0;
static uint64_t ny_std_tree_meta_hash = 0;

#define NY_LOADER_LOOKUP_CACHE_CAP 4096
#define NY_STD_PUSH_HT_CAP 4096

static const char *ny_std_push_ht[NY_STD_PUSH_HT_CAP];

typedef struct {
  char *key;
  uint64_t hash;
  uint64_t value;
  uint8_t used;
} ny_loader_name_cache_slot;

static ny_loader_name_cache_slot ny_std_path_id_cache[NY_LOADER_LOOKUP_CACHE_CAP];
static size_t ny_std_path_id_cache_len = 0;
static ny_loader_name_cache_slot ny_std_name_idx_cache[NY_LOADER_LOOKUP_CACHE_CAP];
static size_t ny_std_name_idx_cache_len = 0;

static void ny_loader_lookup_cache_clear(ny_loader_name_cache_slot *cache,
                                         size_t *len) {
  for (size_t i = 0; i < NY_LOADER_LOOKUP_CACHE_CAP; ++i) {
    if (cache[i].used) {
      free(cache[i].key);
      cache[i].key = NULL;
      cache[i].used = 0;
    }
  }
  *len = 0;
}

static bool ny_loader_lookup_cache_get(ny_loader_name_cache_slot *cache,
                                       const char *key, uint64_t hash,
                                       uint64_t *value) {
  size_t pos = (size_t)(hash & (NY_LOADER_LOOKUP_CACHE_CAP - 1));
  for (size_t probe = 0; probe < NY_LOADER_LOOKUP_CACHE_CAP; ++probe) {
    ny_loader_name_cache_slot *slot = &cache[pos];
    if (!slot->used)
      return false;
    if (slot->hash == hash && slot->key && strcmp(slot->key, key) == 0) {
      *value = slot->value;
      return true;
    }
    pos = (pos + 1) & (NY_LOADER_LOOKUP_CACHE_CAP - 1);
  }
  return false;
}

static void ny_loader_lookup_cache_put(ny_loader_name_cache_slot *cache,
                                       size_t *len, const char *key,
                                       uint64_t hash, uint64_t value) {
  if (*len * 4 >= NY_LOADER_LOOKUP_CACHE_CAP * 3)
    return;
  size_t pos = (size_t)(hash & (NY_LOADER_LOOKUP_CACHE_CAP - 1));
  for (size_t probe = 0; probe < NY_LOADER_LOOKUP_CACHE_CAP; ++probe) {
    ny_loader_name_cache_slot *slot = &cache[pos];
    if (!slot->used) {
      slot->key = ny_strdup(key);
      if (!slot->key)
        return;
      slot->hash = hash;
      slot->value = value;
      slot->used = 1;
      (*len)++;
      return;
    }
    if (slot->hash == hash && strcmp(slot->key, key) == 0) {
      slot->value = value;
      return;
    }
    pos = (pos + 1) & (NY_LOADER_LOOKUP_CACHE_CAP - 1);
  }
}

static ny_module_id_t ny_loader_module_id(const char *name) {
  uint64_t hash = UINT64_C(1469598103934665603);
  for (const unsigned char *p = (const unsigned char *)name; p && *p; ++p) {
    hash ^= *p;
    hash *= UINT64_C(1099511628211);
  }
  /*
   * Reserve zero for source files that do not belong to a registered module.
   */
  return hash ? hash : UINT64_C(1);
}

ny_module_id_t ny_user_module_id(const char *name) {
  if (!name || !*name)
    return NY_MODULE_ID_UNKNOWN;
  /*
   * Keep declared user modules in a disjoint identity domain from stdlib
   * registry names, even when a user deliberately spells one `core.*`.
   */
  uint64_t hash = UINT64_C(1469598103934665603);
  static const unsigned char domain[] = {0xff, 'U', 'S', 'E', 'R', 0};
  for (size_t i = 0; i < sizeof(domain); ++i) {
    hash ^= domain[i];
    hash *= UINT64_C(1099511628211);
  }
  for (const unsigned char *p = (const unsigned char *)name; *p; ++p) {
    hash ^= *p;
    hash *= UINT64_C(1099511628211);
  }
  return hash ? hash : UINT64_C(1);
}

char *ny_read_declared_module_name(const char *path);

static void ny_loader_oom(void) {
  fprintf(stderr, "oom\n");
  exit(1);
}

static void *ny_loader_xmalloc(size_t n) {
  void *p = malloc(n);
  if (!p)
    ny_loader_oom();
  return p;
}

static void *ny_loader_xrealloc(void *p, size_t n) {
  void *q = realloc(p, n);
  if (!q)
    ny_loader_oom();
  return q;
}

static size_t ny_loader_growth_capacity(size_t current, size_t initial,
                                        size_t elem_size) {
  if (!elem_size)
    ny_loader_oom();
  size_t next = initial;
  if (current) {
    if (current > SIZE_MAX / 2)
      ny_loader_oom();
    next = current * 2;
  }
  if (next > SIZE_MAX / elem_size)
    ny_loader_oom();
  return next;
}

static char *ny_loader_xstrdup(const char *s) {
  char *d = ny_strdup(s);
  if (!d)
    ny_loader_oom();
  return d;
}

static int ny_std_trace_enabled(void) {
  static int cached = -1;
  if (cached >= 0)
    return cached;
  const char *env = getenv("NYTRIX_STD_TRACE");
  if (!env || !*env) {
    cached = 0;
    return cached;
  }
  if (strcmp(env, "0") == 0 || strcmp(env, "false") == 0) {
    cached = 0;
    return cached;
  }
  cached = 1;
  return cached;
}

static int ny_std_trace_chunks_enabled(void) {
  static int cached = -1;
  if (cached >= 0)
    return cached;
  const char *env = getenv("NYTRIX_STD_TRACE_CHUNKS");
  if (!env || !*env) {
    cached = 0;
    return cached;
  }
  if (strcmp(env, "0") == 0 || strcmp(env, "false") == 0) {
    cached = 0;
    return cached;
  }
  cached = 1;
  return cached;
}

static void std_push_mod(const char *name, const char *path,
                         const char *package) {
  if (!name || !path || !package)
    return;
  size_t push_mask = NY_STD_PUSH_HT_CAP - 1u;
  size_t push_pos = (size_t)(ny_hash64_cstr(name) & push_mask);
  for (size_t probe = 0; probe < NY_STD_PUSH_HT_CAP; ++probe) {
    const char *seen = ny_std_push_ht[push_pos];
    if (!seen)
      break;
    if (strcmp(seen, name) == 0)
      return;
    push_pos = (push_pos + 1u) & push_mask;
  }
  ny_module_id_t id = ny_loader_module_id(name);
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    if (ny_std_mods[i].id == id && strcmp(ny_std_mods[i].name, name) != 0) {
      fprintf(
          stderr,
          "module identity hash collision: '%s' and '%s' share ID 0x%016" PRIx64
          "\n",
          ny_std_mods[i].name, name, id);
      exit(1);
    }
  }
  if (ny_std_mods_len == ny_std_mods_cap) {
    size_t nc =
        ny_loader_growth_capacity(ny_std_mods_cap, 64, sizeof(*ny_std_mods));
    ny_std_mod *nm = ny_loader_xrealloc(ny_std_mods, nc * sizeof(*ny_std_mods));
    ny_std_mods = nm;
    ny_std_mods_cap = nc;
  }
  ny_std_mods[ny_std_mods_len++] = (ny_std_mod){
      .id = id,
      .features = NY_MODULE_FEATURE_STDLIB,
      .name = ny_loader_xstrdup(name),
      .path = ny_loader_xstrdup(path),
      .package = ny_loader_xstrdup(package),
  };
  ny_std_push_ht[push_pos] = ny_std_mods[ny_std_mods_len - 1u].name;
}

static void ny_std_path_cache_free(void);

void ny_std_free_modules(void) {
  ny_std_mods_init = 0;
  memset(ny_std_push_ht, 0, sizeof(ny_std_push_ht));
  ny_std_tree_meta_hash = 0;
  ny_std_path_cache_free();
  ny_loader_lookup_cache_clear(ny_std_path_id_cache,
                               &ny_std_path_id_cache_len);
  ny_loader_lookup_cache_clear(ny_std_name_idx_cache,
                               &ny_std_name_idx_cache_len);
  free(ny_std_mod_ht);
  ny_std_mod_ht = NULL;
  ny_std_mod_ht_cap = 0;
  if (ny_std_prefix_ht) {
    for (size_t i = 0; i < ny_std_prefix_ht_cap; ++i)
      free((void *)ny_std_prefix_ht[i].key);
    free(ny_std_prefix_ht);
    ny_std_prefix_ht = NULL;
    ny_std_prefix_ht_cap = 0;
  }
  free(ny_std_pkg_ht);
  ny_std_pkg_ht_cap = 0;
  ny_std_pkg_ht = NULL;
  ny_std_latest_src_mtime = 0;
  ny_std_latest_src_mtime_known = 0;
  ny_std_latest_src_fingerprint = 0;
  ny_std_latest_src_fingerprint_known = 0;
  if (!ny_std_mods)
    return;
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    free(ny_std_mods[i].name);
    free(ny_std_mods[i].path);
    free(ny_std_mods[i].package);
  }
  free(ny_std_mods);
  ny_std_mods = NULL;
  ny_std_mods_len = ny_std_mods_cap = 0;
}

static int is_ny_file(const char *name) {
  size_t n = strlen(name);
  return n > 3 && strcmp(name + n - 3, ".ny") == 0;
}

static void add_module_from_path(const char *root, const char *full_path,
                                 const char *fallback_prefix) {
  size_t rl = strlen(root);
  if (strncmp(full_path, root, rl) != 0)
    return;
  const char *rel = full_path + rl;
  if (*rel == '/')
    rel++;
  if (!is_ny_file(rel))
    return;
  char *name = ny_loader_xstrdup(rel);
  size_t n = strlen(name);
  name[n - 3] = '\0';
  n -= 3;
  if (n > 4 && strcmp(name + n - 4, "/mod") == 0) {
    name[n - 4] = '\0';
    n -= 4;
  }
  for (char *p = name; *p; ++p) {
    if (*p == '/')
      *p = '.';
  }
  char *lib_ptr = strstr(name, ".lib.");
  if (lib_ptr) {
    size_t rest_len = strlen(lib_ptr + 5);
    memmove(lib_ptr + 1, lib_ptr + 5, rest_len + 1);
  } else {
    size_t len = strlen(name);
    if (len > 4 && strcmp(name + len - 4, ".lib") == 0) {
      name[len - 4] = '\0';
    }
  }
  const char *final_name = name;
  if (strncmp(name, "src.core.", 9) == 0) {
    final_name = name + 9;
  } else if (strncmp(name, "src.lib.", 8) == 0) {
    final_name = name + 8;
  } else if (strncmp(name, "core.", 5) == 0) {
    final_name = name + 5;
  } else if (strncmp(name, "lib.", 4) == 0) {
    final_name = name + 4;
  }
  const char *prefix = fallback_prefix ? fallback_prefix : "";
  char *fallback_name =
      ny_loader_xmalloc(strlen(prefix) + strlen(final_name) + 1);
  size_t prefix_len = strlen(prefix);
  size_t final_len = strlen(final_name);
  memmove(fallback_name, prefix, prefix_len);
  memmove(fallback_name + prefix_len, final_name, final_len + 1);
  char *declared_name = ny_read_declared_module_name(full_path);
  const char *module_name =
      (declared_name && declared_name[0]) ? declared_name : fallback_name;
  const char *dot = strchr(module_name, '.');
  char *pkg = dot ? ny_strndup(module_name, (size_t)(dot - module_name))
                  : ny_loader_xstrdup(module_name);
  if (!pkg)
    ny_loader_oom();
  if (ny_access(full_path, R_OK) != 0)
    return;
  std_push_mod(module_name, full_path, pkg);
  free(declared_name);
  free(fallback_name);
  free(name);
  free(pkg);
}

enum { NY_LOADER_MAX_TREE_DEPTH = 32 };

static void scan_dir_recursive_depth(const char *root, const char *dir,
                                     const char *fallback_prefix, int depth);

static void scan_dir_recursive(const char *root, const char *dir,
                               const char *fallback_prefix) {
  scan_dir_recursive_depth(root, dir, fallback_prefix, 0);
}

static void scan_dir_recursive_depth(const char *root, const char *dir,
                                     const char *fallback_prefix, int depth) {
  if (depth > NY_LOADER_MAX_TREE_DEPTH) {
    if (ny_std_trace_enabled())
      fprintf(stderr, "STD_TRACE max recursion depth at: %s\n", dir);
    return;
  }
  if (ny_std_trace_enabled()) {
    fprintf(stderr, "STD_TRACE dir: %s\n", dir);
  }
  DIR *d = opendir(dir);
  if (!d) {
    return;
  }
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (ent->d_name[0] == '.' &&
        (ent->d_name[1] == '\0' ||
         (ent->d_name[1] == '.' && ent->d_name[2] == '\0')))
      continue;
    if (ent->d_name[0] == 't' && strcmp(ent->d_name, "test") == 0)
      continue;
    char *fp = ny_path_join_alloc(dir, ent->d_name);
    if (!fp)
      ny_loader_oom();
    bool handled = false;
#if defined(_DIRENT_HAVE_D_TYPE)
    if (ent->d_type == DT_DIR) {
      scan_dir_recursive_depth(root, fp, fallback_prefix, depth + 1);
      handled = true;
    } else if (ent->d_type == DT_REG) {
      if (is_ny_file(fp))
        add_module_from_path(root, fp, fallback_prefix);
      handled = true;
    } else if (ent->d_type == DT_LNK) {
      /*
       * Resolve symlinks: follow only if target is a regular file, to avoid
       * directory symlink cycles causing infinite recursion.
       */
      struct stat st;
      if (stat(fp, &st) == 0 && S_ISREG(st.st_mode) && is_ny_file(fp))
        add_module_from_path(root, fp, fallback_prefix);
      handled = true;
    }
#endif
    if (!handled) {
      struct stat st;
#ifdef _WIN32
      int stat_rc = stat(fp, &st);
#else
      int stat_rc = lstat(fp, &st);
      if (stat_rc == 0 && S_ISLNK(st.st_mode)) {
        /*
         * Unknown d_type must obey the same policy as DT_LNK.
         */
        if (stat(fp, &st) == 0 && S_ISREG(st.st_mode) && is_ny_file(fp))
          add_module_from_path(root, fp, fallback_prefix);
        stat_rc = -1;
      }
#endif
      if (stat_rc == 0) {
        if (S_ISDIR(st.st_mode)) {
          scan_dir_recursive_depth(root, fp, fallback_prefix, depth + 1);
        } else if (S_ISREG(st.st_mode) && is_ny_file(fp)) {
          add_module_from_path(root, fp, fallback_prefix);
        }
      }
    }
    free(fp);
  }
  closedir(d);
}

static void ny_std_init_modules(void);

static int mod_cmp(const void *a, const void *b) {
  const ny_std_mod *ma = (const ny_std_mod *)a;
  const ny_std_mod *mb = (const ny_std_mod *)b;
  return strcmp(ma->name, mb->name);
}

static size_t ny_next_pow2(size_t n) {
  size_t p = 1;
  while (p < n) {
    if (p > SIZE_MAX / 2)
      return 0;
    p <<= 1;
  }
  return p;
}

static void ny_std_build_mod_lookup(void) {
  free(ny_std_mod_ht);
  ny_std_mod_ht = NULL;
  ny_std_mod_ht_cap = 0;
  if (ny_std_prefix_ht) {
    for (size_t i = 0; i < ny_std_prefix_ht_cap; ++i)
      free((void *)ny_std_prefix_ht[i].key);
    free(ny_std_prefix_ht);
    ny_std_prefix_ht = NULL;
    ny_std_prefix_ht_cap = 0;
  }
  if (ny_std_mods_len == 0)
    return;
  if (ny_std_mods_len > (SIZE_MAX - 16) / 2)
    return;
  size_t cap = ny_next_pow2(ny_std_mods_len * 2 + 16);
  if (!cap || cap > SIZE_MAX / sizeof(ny_mod_slot))
    return;
  ny_std_mod_ht = (ny_mod_slot *)calloc(cap, sizeof(ny_mod_slot));
  if (!ny_std_mod_ht)
    return;
  ny_std_mod_ht_cap = cap;
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    const char *k = ny_std_mods[i].name;
    if (!k || !*k)
      continue;
    uint64_t h = ny_hash64_cstr(k);
    size_t pos = (size_t)(h & (uint64_t)(cap - 1));
    for (size_t probe = 0; probe < cap; ++probe) {
      if (!ny_std_mod_ht[pos].key) {
        ny_std_mod_ht[pos].key = k;
        ny_std_mod_ht[pos].idx = (int)i;
        goto next_mod;
      }
      if (strcmp(ny_std_mod_ht[pos].key, k) == 0) {
        ny_std_mod_ht[pos].idx = (int)i;
        goto next_mod;
      }
      pos = (pos + 1) & (cap - 1);
    }
  next_mod:
    (void)0;
  }
  size_t pcap = ny_next_pow2(ny_std_mods_len * 4 + 16);
  if (!pcap || pcap > SIZE_MAX / sizeof(ny_mod_slot))
    return;
  ny_std_prefix_ht = (ny_mod_slot *)calloc(pcap, sizeof(ny_mod_slot));
  if (!ny_std_prefix_ht)
    return;
  ny_std_prefix_ht_cap = pcap;
  size_t pmask = pcap - 1;
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    const char *k = ny_std_mods[i].name;
    if (!k || !*k)
      continue;
    const char *dot = strchr(k, '.');
    while (dot) {
      size_t plen = (size_t)(dot - k);
      char *prefix = (char *)malloc(plen + 1);
      if (!prefix)
        break;
      memcpy(prefix, k, plen);
      prefix[plen] = '\0';
      uint64_t h = ny_hash64_cstr(prefix);
      size_t pos = (size_t)(h & (uint64_t)pmask);
      for (size_t probe = 0; probe < pcap; ++probe) {
        if (!ny_std_prefix_ht[pos].key) {
          ny_std_prefix_ht[pos].key = prefix;
          prefix = NULL;
          break;
        }
        if (strcmp(ny_std_prefix_ht[pos].key, prefix) == 0)
          break;
        pos = (pos + 1) & pmask;
      }
      free(prefix);
      dot = strchr(dot + 1, '.');
    }
  }
}

static int ny_std_lookup_exact_fast(const char *name) {
  if (!name || !*name || !ny_std_mod_ht || ny_std_mod_ht_cap == 0)
    return -1;
  size_t mask = ny_std_mod_ht_cap - 1;
  size_t pos = (size_t)(ny_hash64_cstr(name) & (uint64_t)mask);
  for (size_t probe = 0; probe < ny_std_mod_ht_cap; ++probe) {
    const char *k = ny_std_mod_ht[pos].key;
    if (!k)
      return -1;
    if (strcmp(k, name) == 0)
      return ny_std_mod_ht[pos].idx;
    pos = (pos + 1) & mask;
  }
  return -1;
}

static bool ny_std_child_module_exists(const char *parent, const char *leaf,
                                       size_t leaf_len) {
  if (!parent || !leaf)
    return false;
  if (!(strncmp(parent, "core.", 5) == 0 || strncmp(parent, "lib.", 4) == 0))
    return true;
  size_t plen = strlen(parent);
  if (plen + 1 + leaf_len >= 512)
    return true;
  char buf[512];
  memcpy(buf, parent, plen);
  buf[plen] = '.';
  memcpy(buf + plen + 1, leaf, leaf_len);
  size_t base_len = plen + 1 + leaf_len;
  buf[base_len] = '\0';
  if (ny_std_lookup_exact_fast(buf) >= 0)
    return true;
  static const char *const suffixes[] = {".mod", ".core"};
  for (size_t s = 0; s < sizeof(suffixes) / sizeof(suffixes[0]); ++s) {
    size_t slen = strlen(suffixes[s]);
    if (base_len + slen < sizeof(buf)) {
      memcpy(buf + base_len, suffixes[s], slen + 1);
      if (ny_std_lookup_exact_fast(buf) >= 0)
        return true;
    }
  }
  if (!(leaf_len >= 4 && memcmp(leaf + leaf_len - 4, "_mod", 4) == 0) &&
      base_len + 4 < sizeof(buf)) {
    memcpy(buf + base_len, "_mod", 5);
    if (ny_std_lookup_exact_fast(buf) >= 0)
      return true;
  }
  return false;
}

static bool ny_scan_recursive_if_dir(const char *root, const char *dir,
                                     const char *fallback_prefix) {
  struct stat st;
  if (stat(dir, &st) == 0 && S_ISDIR(st.st_mode)) {
    scan_dir_recursive(root, dir, fallback_prefix);
    return true;
  }
  return false;
}

static bool ny_dir_exists(const char *dir) {
  struct stat st;
  return dir && *dir && stat(dir, &st) == 0 && S_ISDIR(st.st_mode);
}

static bool ny_resolve_std_or_lib_root(const char *src_root, const char *pkg,
                                       char *out, size_t out_len) {
  if (!src_root || !pkg || !out || out_len < 16)
    return false;
  if (snprintf(out, out_len, "%s/src/%s", src_root, pkg) < (int)out_len &&
      ny_dir_exists(out))
    return true;
  if (snprintf(out, out_len, "%s/%s", src_root, pkg) < (int)out_len &&
      ny_dir_exists(out))
    return true;
  if (snprintf(out, out_len, "src/%s", pkg) < (int)out_len &&
      ny_dir_exists(out))
    return true;
  if (snprintf(out, out_len, "%s", pkg) < (int)out_len && ny_dir_exists(out))
    return true;
  return false;
}

static void ny_scan_std_or_lib_roots(const char *src_root, const char *pkg) {
  char path_src[4096];
  char path_root[4096];
  char path_local_src[64];
  snprintf(path_src, sizeof(path_src), "%s/src/%s", src_root, pkg);
  const char *fallback_prefix = "core.";
  if (ny_scan_recursive_if_dir(path_src, path_src, fallback_prefix))
    return;
  snprintf(path_root, sizeof(path_root), "%s/%s", src_root, pkg);
  if (ny_scan_recursive_if_dir(path_root, path_root, fallback_prefix))
    return;
  snprintf(path_local_src, sizeof(path_local_src), "src/%s", pkg);
  if (ny_scan_recursive_if_dir(path_local_src, path_local_src, fallback_prefix))
    return;
  if (strcmp(pkg, "std") == 0) {
    scan_dir_recursive("std", "std", "core.");
    return;
  }
  (void)ny_scan_recursive_if_dir(pkg, pkg, fallback_prefix);
}

static void ny_scan_std_overlay_path_list(const char *paths) {
  if (!paths || !*paths)
    return;
  const char *p = paths;
  while (*p) {
    while (*p == ':' || *p == ';')
      p++;
    const char *start = p;
    while (*p && *p != ':' && *p != ';')
      p++;
    if (p > start && (size_t)(p - start) < 4096) {
      char root[4096];
      memmove(root, start, (size_t)(p - start));
      root[p - start] = '\0';
      (void)ny_scan_recursive_if_dir(root, root, "core.");
    }
  }
}

static void ny_scan_std_overlays(void) {
  ny_scan_std_overlay_path_list(getenv("NYTRIX_STD_OVERLAY"));
  static const char *const project_roots[] = {
      ".nytrix/std",
      ".nytrix/lib",
      "std_overrides",
      "lib_overrides",
  };
  for (size_t i = 0; i < sizeof(project_roots) / sizeof(project_roots[0]);
       ++i) {
    const char *prefix = i == 0 || i == 2 ? "core." : "lib.";
    (void)ny_scan_recursive_if_dir(project_roots[i], project_roots[i], prefix);
  }
}

static uint64_t ny_loader_stat_identity(const struct stat *st) {
  uint64_t h = NY_FNV1A64_OFFSET_BASIS;
  h = ny_hash64_u64(h, (uint64_t)st->st_dev);
  h = ny_hash64_u64(h, (uint64_t)st->st_ino);
  h = ny_hash64_u64(h, (uint64_t)st->st_size);
  h = ny_hash64_u64(h, (uint64_t)st->st_mode);
  h = ny_hash64_u64(h, (uint64_t)st->st_mtime);
  h = ny_hash64_u64(h, (uint64_t)st->st_ctime);
#ifndef _WIN32
#ifdef __APPLE__
  h = ny_hash64_u64(h, (uint64_t)st->st_mtimespec.tv_nsec);
  h = ny_hash64_u64(h, (uint64_t)st->st_ctimespec.tv_nsec);
#else
  h = ny_hash64_u64(h, (uint64_t)st->st_mtim.tv_nsec);
  h = ny_hash64_u64(h, (uint64_t)st->st_ctim.tv_nsec);
#endif
#endif
  return h;
}

static long long ny_get_dir_mtime(const char *path) {
  struct stat st;
  return stat(path, &st) == 0 ? (long long)ny_loader_stat_identity(&st) : 0;
}

static long long ny_get_tree_mtime_from_stat(const char *path,
                                             const struct stat *st, int depth) {
  uint64_t identity = ny_loader_stat_identity(st);
  if (!S_ISDIR(st->st_mode) || depth > NY_LOADER_MAX_TREE_DEPTH)
    return (long long)identity;
  DIR *d = opendir(path);
  if (!d)
    return (long long)identity;
  uint64_t entries = 0, count = 0;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0 ||
        strcmp(ent->d_name, "test") == 0)
      continue;
    struct stat child;
    char *fp = NULL;
#ifdef _WIN32
    fp = ny_path_join_alloc(path, ent->d_name);
    if (!fp)
      ny_loader_oom();
    int stat_rc = stat(fp, &child);
#else
    /*
     * Match module discovery: only follow links to regular module files.
     * Following directory aliases here would fingerprint a tree which the
     * module scanner never loads and can amplify recursive cycles.
     */
    int stat_rc = fstatat(dirfd(d), ent->d_name, &child, AT_SYMLINK_NOFOLLOW);
    if (stat_rc == 0 && S_ISLNK(child.st_mode)) {
      stat_rc = fstatat(dirfd(d), ent->d_name, &child, 0);
      if (stat_rc == 0 && !S_ISREG(child.st_mode))
        stat_rc = -1;
    }
#endif
    if (stat_rc == 0 && (S_ISDIR(child.st_mode) ||
                         (S_ISREG(child.st_mode) && is_ny_file(ent->d_name)))) {
      uint64_t value;
      if (S_ISDIR(child.st_mode)) {
        if (!fp)
          fp = ny_path_join_alloc(path, ent->d_name);
        if (!fp)
          ny_loader_oom();
        value = (uint64_t)ny_get_tree_mtime_from_stat(fp, &child, depth + 1);
      } else {
        value = ny_loader_stat_identity(&child);
      }
      value ^= ny_hash64_cstr(ent->d_name);
      entries += value;
      ++count;
    }
    free(fp);
  }
  closedir(d);
  identity = ny_hash64_u64(identity, entries);
  return (long long)ny_hash64_u64(identity, count);
}

static long long ny_get_tree_mtime(const char *path) {
  struct stat st;
  return stat(path, &st) == 0 ? ny_get_tree_mtime_from_stat(path, &st, 0) : 0;
}

static long long ny_std_overlay_mtime(void) {
  long long total = 0;
  const char *paths = getenv("NYTRIX_STD_OVERLAY");
  if (paths && *paths) {
    total ^= (long long)ny_hash64_cstr(paths);
    const char *p = paths;
    while (*p) {
      while (*p == ':' || *p == ';')
        p++;
      const char *start = p;
      while (*p && *p != ':' && *p != ';')
        p++;
      if (p > start && (size_t)(p - start) < 4096) {
        char root[4096];
        memmove(root, start, (size_t)(p - start));
        root[p - start] = '\0';
        total ^= ny_get_tree_mtime(root);
      }
    }
  }
  static const char *const project_roots[] = {
      ".nytrix/std",
      ".nytrix/lib",
      "std_overrides",
      "lib_overrides",
  };
  for (size_t i = 0; i < sizeof(project_roots) / sizeof(project_roots[0]);
       ++i) {
    total ^= ny_get_tree_mtime(project_roots[i]);
  }
  return total;
}

static time_t ny_std_compute_latest_source_mtime(void) {
  time_t latest = 0;
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    const char *p = ny_std_mods[i].path;
    struct stat st;
    time_t mt = 0;
    if (p && *p && stat(p, &st) == 0)
      mt = st.st_mtime;
    if (mt > latest)
      latest = mt;
  }
  return latest;
}

static char *ny_std_get_cache_path(void) {
  static char path[1024];
  const char *root = ny_default_cache_root_dir();
  if (!root || !*root)
    return NULL;
  snprintf(path, sizeof(path), "%s/loader.idx", root);
  return path;
}

static bool ny_std_load_cache(long long current_mtime) {
  char *cp = ny_std_get_cache_path();
  if (!cp || ny_access(cp, R_OK) != 0)
    return false;
  FILE *f = fopen(cp, "rb");
  if (!f)
    return false;
  uint32_t magic = 0;
  if (fread(&magic, 4, 1, f) != 1 || magic != 0xACE711DE) {
    fclose(f);
    return false;
  }
  long long cached_mtime = 0;
  if (fread(&cached_mtime, 8, 1, f) != 1 || cached_mtime != current_mtime) {
    fclose(f);
    return false;
  }
  ny_std_latest_src_mtime = 0;
  ny_std_latest_src_mtime_known = 0;
  if (magic == 0xACE711DE) {
    int64_t src_latest = 0;
    if (fread(&src_latest, sizeof(src_latest), 1, f) != 1) {
      fclose(f);
      return false;
    }
    ny_std_latest_src_mtime = (time_t)src_latest;
    ny_std_latest_src_mtime_known = 1;
  }
  uint32_t count = 0;
  if (fread(&count, 4, 1, f) != 1) {
    fclose(f);
    return false;
  }
  if (count > 100000) { fclose(f); return false; }
  uint64_t remaining = UINT64_C(64) * 1024 * 1024;
  char *name = NULL;
  char *path = NULL;
  char *pkg = NULL;
  size_t name_cap = 0;
  size_t path_cap = 0;
  size_t pkg_cap = 0;
  bool ok = true;
  for (uint32_t i = 0; i < count; i++) {
    uint32_t nl = 0, pl = 0, kl = 0;
    if (fread(&nl, 4, 1, f) != 1 || fread(&pl, 4, 1, f) != 1 ||
        fread(&kl, 4, 1, f) != 1) {
      ok = false;
      break;
    }
    if (nl > 65536 || pl > 65536 || kl > 65536 ||
        (uint64_t)nl + pl + kl > remaining) {
      ok = false;
      break;
    }
    remaining -= (uint64_t)nl + pl + kl;
    if ((size_t)nl + 1 > name_cap) {
      char *grown = realloc(name, (size_t)nl + 1);
      if (!grown) {
        ok = false;
        break;
      }
      name = grown;
      name_cap = (size_t)nl + 1;
    }
    if ((size_t)pl + 1 > path_cap) {
      char *grown = realloc(path, (size_t)pl + 1);
      if (!grown) {
        ok = false;
        break;
      }
      path = grown;
      path_cap = (size_t)pl + 1;
    }
    if ((size_t)kl + 1 > pkg_cap) {
      char *grown = realloc(pkg, (size_t)kl + 1);
      if (!grown) {
        ok = false;
        break;
      }
      pkg = grown;
      pkg_cap = (size_t)kl + 1;
    }
    if (!name || !path || !pkg) {
      ok = false;
      break;
    }
    if (fread(name, 1, nl, f) != nl || fread(path, 1, pl, f) != pl ||
        fread(pkg, 1, kl, f) != kl) {
      ok = false;
      break;
    }
    name[nl] = '\0';
    path[pl] = '\0';
    pkg[kl] = '\0';
    std_push_mod(name, path, pkg);
  }
  free(name);
  free(path);
  free(pkg);
  fclose(f);
  if (!ok) {
    ny_std_free_modules();
    return false;
  }
  return true;
}

static void ny_std_save_cache(long long current_mtime) {
  char *cp = ny_std_get_cache_path();
  if (!cp)
    return;
  char dir[1024];
  if (snprintf(dir, sizeof(dir), "%s", cp) >= (int)sizeof(dir)) {
    return;
  }
  char *slash = strrchr(dir, '/');
  if (slash) {
    *slash = '\0';
    ny_ensure_dir_recursive(dir);
  }
  char temporary[4096];
#ifndef _WIN32
  int n = snprintf(temporary, sizeof(temporary), "%s.XXXXXX", cp);
  if (n <= 0 || (size_t)n >= sizeof(temporary))
    return;
  int fd = mkstemp(temporary);
  if (fd < 0)
    return;
  FILE *f = fdopen(fd, "wb");
  if (!f) {
    close(fd);
    unlink(temporary);
    return;
  }
#else
  snprintf(temporary, sizeof(temporary), "%s.%ld.tmp", cp, (long)getpid());
  FILE *f = fopen(temporary, "wb");
  if (!f)
    return;
#endif
  uint32_t magic = 0xACE711DE;
  fwrite(&magic, 4, 1, f);
  fwrite(&current_mtime, 8, 1, f);
  int64_t latest_i64 = (int64_t)ny_std_latest_src_mtime;
  fwrite(&latest_i64, sizeof(latest_i64), 1, f);
  uint32_t count = (uint32_t)ny_std_mods_len;
  fwrite(&count, 4, 1, f);
  for (size_t i = 0; i < ny_std_mods_len; i++) {
    uint32_t nl = (uint32_t)strlen(ny_std_mods[i].name);
    uint32_t pl = (uint32_t)strlen(ny_std_mods[i].path);
    uint32_t kl = (uint32_t)strlen(ny_std_mods[i].package);
    fwrite(&nl, 4, 1, f);
    fwrite(&pl, 4, 1, f);
    fwrite(&kl, 4, 1, f);
    fwrite(ny_std_mods[i].name, 1, nl, f);
    fwrite(ny_std_mods[i].path, 1, pl, f);
    fwrite(ny_std_mods[i].package, 1, kl, f);
  }
  bool ok = !ferror(f);
  if (fclose(f) != 0)
    ok = false;
#ifdef _WIN32
  if (ok)
    remove(cp);
#endif
  if (!ok || rename(temporary, cp) != 0)
    remove(temporary);
}

static void ny_std_init_modules(void) {
  if (ny_std_mods_init)
    return;
  memset(ny_std_push_ht, 0, sizeof(ny_std_push_ht));

  const char *root = ny_src_root();
  long long m1 = ny_get_dir_mtime(root);
  char pstd[4096], plib[4096];
  if (!ny_resolve_std_or_lib_root(root, "std", pstd, sizeof(pstd)))
    snprintf(pstd, sizeof(pstd), "%s/std", root);
  if (!ny_resolve_std_or_lib_root(root, "core", plib, sizeof(plib)))
    snprintf(plib, sizeof(plib), "%s/core", root);
  long long m2 = ny_get_tree_mtime(pstd);
  long long m3 = ny_get_tree_mtime(plib);
  uint64_t root_ctx = ny_hash64_cstr(root);
#ifndef _WIN32
  root_ctx = ny_hash64_u64(root_ctx, (uint64_t)geteuid());
#endif
  long long total_mtime =
      m1 ^ m2 ^ m3 ^ ny_std_overlay_mtime() ^ (long long)root_ctx;

  if (ny_std_load_cache(total_mtime)) {
    if (!ny_std_latest_src_mtime_known) {
      ny_std_latest_src_mtime = ny_std_compute_latest_source_mtime();
      ny_std_latest_src_mtime_known = 1;
    }
    ny_std_build_mod_lookup();
    if (ny_std_trace_enabled())
      fprintf(stderr, "STD_TRACE: loaded module index from cache\n");
    ny_std_tree_meta_hash = (uint64_t)total_mtime;
    ny_std_mods_init = 1;
    return;
  }

  if (ny_std_trace_enabled()) {
    fprintf(stderr, "STD_TRACE init_modules\n");
  }
  ny_tick_t t0 = ny_ticks_now();
  ny_scan_std_overlays();
  ny_scan_std_or_lib_roots(root, "std");
  ny_scan_std_or_lib_roots(root, "core");
  if (ny_std_mods_len > 0) {
    qsort(ny_std_mods, ny_std_mods_len, sizeof(ny_std_mod), mod_cmp);
  }
  ny_std_latest_src_mtime = ny_std_compute_latest_source_mtime();
  ny_std_latest_src_mtime_known = 1;
  ny_std_build_mod_lookup();
  if (ny_std_trace_enabled()) {
    fprintf(stderr, "STD_TRACE: scanned %zu modules in %.4fs\n",
            ny_std_mods_len, ny_ticks_elapsed_sec(t0));
  }

  ny_std_save_cache(total_mtime);
  ny_std_tree_meta_hash = (uint64_t)total_mtime;
  ny_std_mods_init = 1;
}

static const char *ny_std_pkgs[64] = {0};
static size_t ny_std_pkgs_len = 0;
static int ny_std_pkgs_init = 0;

static int ny_cstr_ptr_cmp(const void *a, const void *b) {
  const char *aa = *(const char *const *)a;
  const char *bb = *(const char *const *)b;
  if (!aa && !bb)
    return 0;
  if (!aa)
    return -1;
  if (!bb)
    return 1;
  return strcmp(aa, bb);
}

static void ny_std_init_packages(void) {
  if (ny_std_pkgs_init)
    return;
  ny_std_pkgs_init = 1;
  ny_std_init_modules();
  const size_t pkg_cap = sizeof(ny_std_pkgs) / sizeof(ny_std_pkgs[0]);
  for (size_t i = 0; i < ny_std_mods_len && ny_std_pkgs_len < pkg_cap; ++i) {
    ny_std_pkgs[ny_std_pkgs_len++] = ny_std_mods[i].package;
  }
  if (ny_std_pkgs_len > 1) {
    qsort(ny_std_pkgs, ny_std_pkgs_len, sizeof(ny_std_pkgs[0]),
          ny_cstr_ptr_cmp);
    size_t out = 1;
    for (size_t i = 1; i < ny_std_pkgs_len; ++i) {
      if (strcmp(ny_std_pkgs[out - 1], ny_std_pkgs[i]) != 0)
        ny_std_pkgs[out++] = ny_std_pkgs[i];
    }
    ny_std_pkgs_len = out;
  }

  free(ny_std_pkg_ht);
  ny_std_pkg_ht = NULL;
  ny_std_pkg_ht_cap = 0;
  if (ny_std_pkgs_len > 0) {
    if (ny_std_pkgs_len > (SIZE_MAX - 16) / 2)
      return;
    size_t cap = ny_next_pow2(ny_std_pkgs_len * 2 + 16);
    if (!cap || cap > SIZE_MAX / sizeof(ny_pkg_slot))
      return;
    ny_std_pkg_ht = (ny_pkg_slot *)calloc(cap, sizeof(ny_pkg_slot));
    if (ny_std_pkg_ht) {
      ny_std_pkg_ht_cap = cap;
      for (size_t i = 0; i < ny_std_pkgs_len; ++i) {
        const char *k = ny_std_pkgs[i];
        if (!k || !*k)
          continue;
        size_t pos = (size_t)(ny_hash64_cstr(k) & (uint64_t)(cap - 1));
        while (ny_std_pkg_ht[pos].used && ny_std_pkg_ht[pos].key &&
               strcmp(ny_std_pkg_ht[pos].key, k) != 0) {
          pos = (pos + 1) & (cap - 1);
        }
        ny_std_pkg_ht[pos].used = true;
        ny_std_pkg_ht[pos].key = k;
      }
    }
  }
}

size_t ny_std_module_count(void) {
  ny_std_init_modules();
  return ny_std_mods_len;
}

ny_module_id_t ny_std_module_id(size_t idx) {
  if (idx >= ny_std_module_count())
    return NY_MODULE_ID_UNKNOWN;
  return ny_std_mods[idx].id;
}

uint32_t ny_std_module_features(size_t idx) {
  if (idx >= ny_std_module_count())
    return NY_MODULE_FEATURE_NONE;
  return ny_std_mods[idx].features;
}

const char *ny_std_module_name(size_t idx) {
  if (idx >= ny_std_module_count())
    return NULL;
  return ny_std_mods[idx].name;
}

const char *ny_std_module_path(size_t idx) {
  if (idx >= ny_std_module_count())
    return NULL;
  return ny_std_mods[idx].path;
}

const char *ny_std_module_path_by_id(ny_module_id_t id) {
  if (id == NY_MODULE_ID_UNKNOWN)
    return NULL;
  for (size_t i = 0; i < ny_std_module_count(); ++i)
    if (ny_std_mods[i].id == id)
      return ny_std_mods[i].path;
  return NULL;
}

uint32_t ny_std_module_features_by_id(ny_module_id_t id) {
  if (id == NY_MODULE_ID_UNKNOWN)
    return NY_MODULE_FEATURE_NONE;
  size_t count = ny_std_module_count();
  for (size_t i = 0; i < count; ++i)
    if (ny_std_mods[i].id == id)
      return ny_std_mods[i].features;
  return NY_MODULE_FEATURE_NONE;
}

static bool ny_loader_normalize_path(char *dst, size_t dst_len,
                                     const char *src) {
  if (!dst || dst_len == 0 || !src)
    return false;
  size_t len = strlen(src);
  if (len >= dst_len)
    return false;
  for (size_t i = 0; i < len; ++i)
    dst[i] = src[i] == '\\' ? '/' : src[i];
  dst[len] = '\0';
  return true;
}

static bool ny_loader_canonical_path(char *dst, size_t dst_len,
                                     const char *src) {
  char normalized[4096];
  char resolved[4096];
  if (!ny_loader_normalize_path(normalized, sizeof(normalized), src) ||
      !ny_realpath(normalized, resolved))
    return false;
  return ny_loader_normalize_path(dst, dst_len, resolved);
}

typedef struct {
  const char *key;
  ny_module_id_t id;
} ny_std_path_slot;

static char **ny_std_norm_paths = NULL;
static size_t ny_std_path_cache_count = 0;
static ny_std_path_slot *ny_std_norm_ht = NULL;
static size_t ny_std_norm_ht_cap = 0;

typedef struct {
  uint64_t dev;
  uint64_t ino;
  ny_module_id_t id;
} ny_std_inode_slot;

static ny_std_inode_slot *ny_std_inode_ht = NULL;
static size_t ny_std_inode_ht_cap = 0;
static bool ny_std_inode_ht_built = false;

static void ny_std_path_cache_free(void) {
  if (ny_std_norm_paths) {
    for (size_t i = 0; i < ny_std_path_cache_count; ++i)
      free(ny_std_norm_paths[i]);
    free(ny_std_norm_paths);
    ny_std_norm_paths = NULL;
  }
  free(ny_std_norm_ht);
  ny_std_norm_ht = NULL;
  ny_std_norm_ht_cap = 0;
  free(ny_std_inode_ht);
  ny_std_inode_ht = NULL;
  ny_std_inode_ht_cap = 0;
  ny_std_inode_ht_built = false;
  ny_std_path_cache_count = 0;
}

static void ny_std_path_ht_build(ny_std_path_slot **ht_out, size_t *cap_out,
                                 char **paths) {
  size_t cap = ny_next_pow2(ny_std_mods_len * 2u + 16u);
  if (!cap)
    return;
  ny_std_path_slot *ht = calloc(cap, sizeof(*ht));
  if (!ht)
    return;
  size_t mask = cap - 1u;
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    const char *key = paths[i];
    if (!key)
      continue;
    size_t pos = (size_t)(ny_hash64_cstr(key) & mask);
    while (ht[pos].key) {
      if (strcmp(ht[pos].key, key) == 0)
        goto next_path;
      pos = (pos + 1u) & mask;
    }
    ht[pos].key = key;
    ht[pos].id = ny_std_mods[i].id;
  next_path:;
  }
  *ht_out = ht;
  *cap_out = cap;
}

static void ny_std_norm_paths_build(void) {
  if (ny_std_norm_paths || ny_std_mods_len == 0)
    return;
  char **paths = calloc(ny_std_mods_len, sizeof(*paths));
  if (!paths)
    return;
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    char norm[4096];
    if (ny_loader_normalize_path(norm, sizeof(norm), ny_std_mods[i].path))
      paths[i] = ny_loader_xstrdup(norm);
  }
  ny_std_norm_paths = paths;
  ny_std_path_cache_count = ny_std_mods_len;
  ny_std_path_ht_build(&ny_std_norm_ht, &ny_std_norm_ht_cap, paths);
}

static uint64_t ny_std_inode_hash(uint64_t dev, uint64_t ino) {
  return ny_hash64_u64(ny_hash64_u64(1469598103934665603ULL, dev), ino);
}

static void ny_std_inode_paths_build(void) {
  if (ny_std_inode_ht_built)
    return;
  ny_std_inode_ht_built = true;
  size_t cap = ny_next_pow2(ny_std_mods_len * 2u + 16u);
  if (!cap)
    return;
  ny_std_inode_slot *ht = calloc(cap, sizeof(*ht));
  if (!ht)
    return;
  size_t mask = cap - 1u;
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    struct stat st;
    if (!ny_std_mods[i].path || stat(ny_std_mods[i].path, &st) != 0)
      continue;
    uint64_t dev = (uint64_t)st.st_dev;
    uint64_t ino = (uint64_t)st.st_ino;
    size_t pos = (size_t)(ny_std_inode_hash(dev, ino) & mask);
    while (ht[pos].ino || ht[pos].dev) {
      if (ht[pos].dev == dev && ht[pos].ino == ino)
        goto next_inode;
      pos = (pos + 1u) & mask;
    }
    ht[pos].dev = dev;
    ht[pos].ino = ino;
    ht[pos].id = ny_std_mods[i].id;
  next_inode:;
  }
  ny_std_inode_ht = ht;
  ny_std_inode_ht_cap = cap;
}

static ny_module_id_t ny_std_find_module_id_by_inode(const char *path) {
  struct stat st;
  if (!path || stat(path, &st) != 0)
    return NY_MODULE_ID_UNKNOWN;
  ny_std_inode_paths_build();
  if (!ny_std_inode_ht || !ny_std_inode_ht_cap)
    return NY_MODULE_ID_UNKNOWN;
  uint64_t dev = (uint64_t)st.st_dev;
  uint64_t ino = (uint64_t)st.st_ino;
  size_t mask = ny_std_inode_ht_cap - 1u;
  size_t pos = (size_t)(ny_std_inode_hash(dev, ino) & mask);
  for (size_t probe = 0; probe < ny_std_inode_ht_cap; ++probe) {
    ny_std_inode_slot *slot = &ny_std_inode_ht[pos];
    if (!slot->ino && !slot->dev)
      return NY_MODULE_ID_UNKNOWN;
    if (slot->dev == dev && slot->ino == ino)
      return slot->id;
    pos = (pos + 1u) & mask;
  }
  return NY_MODULE_ID_UNKNOWN;
}

static ny_module_id_t ny_std_path_ht_lookup(ny_std_path_slot *ht, size_t cap,
                                            const char *path) {
  if (!ht || cap == 0 || !path || !*path)
    return NY_MODULE_ID_UNKNOWN;
  size_t mask = cap - 1u;
  size_t pos = (size_t)(ny_hash64_cstr(path) & mask);
  for (size_t probe = 0; probe < cap; ++probe) {
    if (!ht[pos].key)
      return NY_MODULE_ID_UNKNOWN;
    if (strcmp(ht[pos].key, path) == 0)
      return ht[pos].id;
    pos = (pos + 1u) & mask;
  }
  return NY_MODULE_ID_UNKNOWN;
}

static bool ny_loader_path_equal(const char *a, const char *b) {
  if (!a || !b)
    return false;
#ifdef _WIN32
  return strcasecmp(a, b) == 0;
#else
  return strcmp(a, b) == 0;
#endif
}

static bool ny_loader_path_is_absolute(const char *path) {
  if (!path || !*path)
    return false;
  if (path[0] == '/')
    return true;
#ifdef _WIN32
  return isalpha((unsigned char)path[0]) && path[1] == ':' && path[2] == '/';
#else
  return false;
#endif
}

static ny_module_id_t ny_std_find_module_id_by_path_uncached(const char *path) {
  size_t count = ny_std_module_count();
  char normalized[4096];
  if (!ny_loader_normalize_path(normalized, sizeof(normalized), path))
    return NY_MODULE_ID_UNKNOWN;
  char rooted[4096];
  rooted[0] = '\0';
  const char *root = ny_src_root();
  if (root && *root && !ny_loader_path_is_absolute(normalized)) {
    int n = snprintf(rooted, sizeof(rooted), "%s/%s", root, normalized);
    if (n < 0 || (size_t)n >= sizeof(rooted))
      rooted[0] = '\0';
  }
  ny_std_norm_paths_build();
  if (ny_std_norm_ht) {
    ny_module_id_t id =
        ny_std_path_ht_lookup(ny_std_norm_ht, ny_std_norm_ht_cap, normalized);
    if (id != NY_MODULE_ID_UNKNOWN)
      return id;
    if (rooted[0]) {
      id = ny_std_path_ht_lookup(ny_std_norm_ht, ny_std_norm_ht_cap, rooted);
      if (id != NY_MODULE_ID_UNKNOWN)
        return id;
    }
  } else {
    for (size_t i = 0; i < count; ++i) {
      const char *registered =
          (ny_std_norm_paths && i < ny_std_path_cache_count)
              ? ny_std_norm_paths[i]
              : NULL;
      char registered_buf[4096];
      if (!registered) {
        if (!ny_loader_normalize_path(registered_buf, sizeof(registered_buf),
                                      ny_std_mods[i].path))
          continue;
        registered = registered_buf;
      }
      if (ny_loader_path_equal(registered, normalized) ||
          (rooted[0] && ny_loader_path_equal(registered, rooted)))
        return ny_std_mods[i].id;
    }
  }

  /*
   * Preserve module identity when the parser sees a lexical or symlink alias
   * for a registered source. Exact spelling above stays cheap for the normal
   * path; canonicalization is only needed on a miss.
   */
  char canonical[4096];
  char rooted_canonical[4096];
  rooted_canonical[0] = '\0';
  bool have_canonical =
      ny_loader_canonical_path(canonical, sizeof(canonical), normalized);
  bool have_rooted_canonical =
      rooted[0] &&
      ny_loader_canonical_path(rooted_canonical, sizeof(rooted_canonical),
                               rooted);
  if (!have_canonical && !have_rooted_canonical)
    return NY_MODULE_ID_UNKNOWN;
  /*
   * Registered stdlib paths come from the canonical source root, so an alias
   * that resolves to a registered module normally matches the normalized
   * path table directly. Only fall back to file identity when a symlinked
   * source root means the canonical spelling itself differs.
   */
  ny_std_norm_paths_build();
  if (ny_std_norm_ht) {
    if (have_canonical) {
      ny_module_id_t id =
          ny_std_path_ht_lookup(ny_std_norm_ht, ny_std_norm_ht_cap, canonical);
      if (id != NY_MODULE_ID_UNKNOWN)
        return id;
    }
    if (have_rooted_canonical) {
      ny_module_id_t id = ny_std_path_ht_lookup(ny_std_norm_ht,
                                               ny_std_norm_ht_cap,
                                               rooted_canonical);
      if (id != NY_MODULE_ID_UNKNOWN)
        return id;
    }
  }
  /*
   * A canonical path of a registered file shares its basename with the
   * registered spelling even when reached through a symlink. Use that cheap
   * filter to avoid stat()ing every registered module for ordinary user
   * paths (the common case for entry-source std-entry checks).
   */
  const char *qcanon = have_canonical ? canonical : rooted_canonical;
  const char *qbase = strrchr(qcanon, '/');
  qbase = qbase ? qbase + 1 : qcanon;
  bool basename_matches = false;
  for (size_t i = 0; ny_std_norm_paths && i < ny_std_path_cache_count;
       ++i) {
    const char *rp = ny_std_norm_paths[i];
    if (!rp)
      continue;
    const char *rb = strrchr(rp, '/');
    rb = rb ? rb + 1 : rp;
    if (strcmp(rb, qbase) == 0) {
      basename_matches = true;
      break;
    }
  }
  if (!basename_matches)
    return NY_MODULE_ID_UNKNOWN;
  ny_module_id_t id = ny_std_find_module_id_by_inode(qcanon);
  if (id != NY_MODULE_ID_UNKNOWN)
    return id;
  if (have_canonical && have_rooted_canonical && have_canonical != have_rooted_canonical) {
    id = ny_std_find_module_id_by_inode(rooted_canonical);
    if (id != NY_MODULE_ID_UNKNOWN)
      return id;
  }
  return NY_MODULE_ID_UNKNOWN;
}

ny_module_id_t ny_std_find_module_id_by_path(const char *path) {
  if (!path || !*path || path[0] == '<')
    return NY_MODULE_ID_UNKNOWN;
  if (!ny_std_mods_init)
    ny_std_init_modules();
  uint64_t hash = ny_hash64_cstr(path);
  uint64_t cached = 0;
  if (ny_loader_lookup_cache_get(ny_std_path_id_cache, path, hash, &cached))
    return (ny_module_id_t)cached;
  ny_module_id_t id = ny_std_find_module_id_by_path_uncached(path);
  ny_loader_lookup_cache_put(ny_std_path_id_cache, &ny_std_path_id_cache_len,
                             path, hash, (uint64_t)id);
  return id;
}

size_t ny_std_package_count(void) {
  ny_std_init_packages();
  return ny_std_pkgs_len;
}

const char *ny_std_package_name(size_t idx) {
  ny_std_init_packages();
  if (idx >= ny_std_pkgs_len)
    return NULL;
  return ny_std_pkgs[idx];
}

time_t ny_std_latest_source_mtime(void) {
  ny_std_init_modules();
  if (!ny_std_latest_src_mtime_known) {
    ny_std_latest_src_mtime = ny_std_compute_latest_source_mtime();
    ny_std_latest_src_mtime_known = 1;
  }
  return ny_std_latest_src_mtime;
}

static uint64_t ny_loader_hash_u64(uint64_t h, uint64_t v) {
  for (int i = 0; i < 8; ++i) {
    h ^= (v >> (i * 8)) & 0xffu;
    h *= 1099511628211ULL;
  }
  return h;
}

static uint64_t ny_loader_hash_cstr(uint64_t h, const char *s) {
  if (!s)
    return ny_loader_hash_u64(h, 0);
  while (*s) {
    h ^= (unsigned char)*s++;
    h *= 1099511628211ULL;
  }
  return h;
}

static uint64_t ny_loader_file_content_hash(const char *path) {
  uint64_t h = 1469598103934665603ULL;
  FILE *f = path ? fopen(path, "rb") : NULL;
  if (!f)
    return ny_loader_hash_u64(h, (uint64_t)(unsigned)(errno ? errno : ENOENT));
  unsigned char buf[16384];
  for (;;) {
    size_t n = fread(buf, 1, sizeof(buf), f);
    for (size_t i = 0; i < n; ++i) {
      h ^= buf[i];
      h *= 1099511628211ULL;
    }
    if (n < sizeof(buf)) {
      if (ferror(f))
        h = ny_loader_hash_u64(h, (uint64_t)(unsigned)(errno ? errno : EIO));
      break;
    }
  }
  fclose(f);
  return h ? h : 1;
}

static uint64_t ny_std_compute_source_fingerprint(void) {
  uint64_t h = 1469598103934665603ULL;
  h = ny_loader_hash_u64(h, (uint64_t)ny_std_mods_len);
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    const char *p = ny_std_mods[i].path;
    h = ny_loader_hash_cstr(h, ny_std_mods[i].name);
    h = ny_loader_hash_cstr(h, p);
    h = ny_loader_hash_u64(h, ny_loader_file_content_hash(p));
  }
  return h ? h : 1;
}

#ifndef _WIN32
/*
 * Reuse the content fingerprint only while every registered source retains
 * its identity, size, permissions, and nanosecond modification/change times.
 * ctime detects edits that deliberately restore mtime.
 */
static uint64_t ny_std_source_metadata_fingerprint(void) {
  if (ny_std_tree_meta_hash != 0) {
    /*
     * ny_std_init_modules() already hashed stat identity for every source
     * directory and .ny file in all scanned std/core/overlay roots plus
     * effective user identity, so avoid redundant per-file stat() calls.
     */
    uint64_t h =
        ny_loader_hash_cstr(1469598103934665603ULL, "ny.std.source-metadata.v2");
    h = ny_loader_hash_u64(h, ny_std_tree_meta_hash);
    h = ny_loader_hash_u64(h, ny_std_mods_len);
    for (size_t i = 0; i < ny_std_mods_len; ++i) {
      h = ny_loader_hash_cstr(h, ny_std_mods[i].name);
      h = ny_loader_hash_cstr(h, ny_std_mods[i].path);
    }
    return h;
  }
  uint64_t h =
      ny_loader_hash_cstr(1469598103934665603ULL, "ny.std.source-metadata.v1");
  h = ny_loader_hash_u64(h, ny_std_mods_len);
  for (size_t i = 0; i < ny_std_mods_len; ++i) {
    struct stat st;
    h = ny_loader_hash_cstr(h, ny_std_mods[i].name);
    h = ny_loader_hash_cstr(h, ny_std_mods[i].path);
    if (!ny_std_mods[i].path || stat(ny_std_mods[i].path, &st) != 0)
      return 0;
    h = ny_loader_hash_u64(h, st.st_dev);
    h = ny_loader_hash_u64(h, st.st_ino);
    h = ny_loader_hash_u64(h, st.st_size);
    h = ny_loader_hash_u64(h, st.st_mode);
    h = ny_loader_hash_u64(h, st.st_mtime);
    h = ny_loader_hash_u64(h, st.st_ctime);
#ifdef __APPLE__
    h = ny_loader_hash_u64(h, st.st_mtimespec.tv_nsec);
    h = ny_loader_hash_u64(h, st.st_ctimespec.tv_nsec);
#else
    h = ny_loader_hash_u64(h, st.st_mtim.tv_nsec);
    h = ny_loader_hash_u64(h, st.st_ctim.tv_nsec);
#endif
  }
  return h;
}

static uint64_t ny_std_cached_source_fingerprint(void) {
  if (!ny_env_enabled_default_on("NYTRIX_STD_CACHE") ||
      ny_env_enabled("NYTRIX_CACHE_STRICT_CONTENT"))
    return ny_std_compute_source_fingerprint();
  uint64_t metadata = ny_std_source_metadata_fingerprint();
  if (!metadata)
    return ny_std_compute_source_fingerprint();
  char dir[4096], path[4096], tmp[4096];
  int n = snprintf(dir, sizeof(dir), "%s/std-fingerprint",
                   ny_default_cache_root_dir());
  if (n <= 0 || (size_t)n >= sizeof(dir))
    return ny_std_compute_source_fingerprint();
  n = snprintf(path, sizeof(path), "%s/%016" PRIx64, dir, metadata);
  if (n <= 0 || (size_t)n >= sizeof(path))
    return ny_std_compute_source_fingerprint();
  FILE *f = fopen(path, "rb");
  if (f) {
    char schema[32];
    uint64_t key = 0, value = 0, check = 0;
    bool valid = fscanf(f, "%31s %16" SCNx64 " %16" SCNx64 " %16" SCNx64,
                        schema, &key, &value, &check) == 4 &&
                 strcmp(schema, "ny.std.fingerprint.v1") == 0 &&
                 key == metadata && value != 0 &&
                 check == ny_loader_hash_u64(metadata, value);
    fclose(f);
    if (valid) {
      if (ny_env_enabled("NYTRIX_TRACE_CACHE"))
        fprintf(stderr, "core source fingerprint cache hit\n");
      return value;
    }
  }
  uint64_t value = ny_std_compute_source_fingerprint();
  if (metadata != ny_std_source_metadata_fingerprint())
    return value;
  ny_ensure_dir_recursive(dir);
  n = snprintf(tmp, sizeof(tmp), "%s.XXXXXX", path);
  if (n <= 0 || (size_t)n >= sizeof(tmp))
    return value;
  int fd = mkstemp(tmp);
  if (fd < 0)
    return value;
  f = fdopen(fd, "wb");
  if (!f) {
    close(fd);
    unlink(tmp);
    return value;
  }
  bool ok = fprintf(f,
                    "ny.std.fingerprint.v1 %016" PRIx64 " %016" PRIx64
                    " %016" PRIx64 "\n",
                    metadata, value, ny_loader_hash_u64(metadata, value)) > 0;
  if (fclose(f) != 0)
    ok = false;
  if (!ok || rename(tmp, path) != 0)
    unlink(tmp);
  return value;
}
#endif

uint64_t ny_std_source_fingerprint(void) {
  ny_std_init_modules();
  if (!ny_std_latest_src_fingerprint_known) {
#ifndef _WIN32
    ny_std_latest_src_fingerprint = ny_std_cached_source_fingerprint();
#else
    ny_std_latest_src_fingerprint = ny_std_compute_source_fingerprint();
#endif
    ny_std_latest_src_fingerprint_known = 1;
  }
  return ny_std_latest_src_fingerprint;
}

static const char *strip_core_prefix(const char *name) {
  if (!name)
    return name;
  if (strncmp(name, "core.", 5) == 0)
    return name + 5;
  return name;
}

static int ny_find_module_exact_name(const char *name) {
  if (!name)
    return -1;
  if (ny_std_mod_ht && ny_std_mod_ht_cap)
    return ny_std_lookup_exact_fast(name);
  size_t lo = 0, hi = ny_std_mods_len;
  while (lo < hi) {
    size_t mid = lo + ((hi - lo) >> 1);
    int cmp = strcmp(name, ny_std_mods[mid].name);
    if (cmp == 0)
      return (int)mid;
    if (cmp < 0)
      hi = mid;
    else
      lo = mid + 1;
  }
  return -1;
}

static int ny_find_module_prefixed_name(const char *name) {
  if (!name)
    return -1;
  if (strncmp(name, "core.", 5) == 0 || strncmp(name, "lib.", 4) == 0)
    return -1;
  size_t name_len = strlen(name);
  char pbuf[512];
  if (name_len + 6u < sizeof(pbuf)) {
    memcpy(pbuf, "core.", 5);
    memcpy(pbuf + 5, name, name_len + 1u);
  } else {
    snprintf(pbuf, sizeof(pbuf), "core.%s", name);
  }
  int idx = ny_find_module_exact_name(pbuf);
  if (idx >= 0)
    return idx;
  if (name_len + 5u < sizeof(pbuf)) {
    memcpy(pbuf, "lib.", 4);
    memcpy(pbuf + 4, name, name_len + 1u);
  } else {
    snprintf(pbuf, sizeof(pbuf), "lib.%s", name);
  }
  return ny_find_module_exact_name(pbuf);
}

static int ny_std_find_module_by_name_uncached(const char *name) {
  int idx = ny_find_module_exact_name(name);
  if (idx >= 0)
    return idx;
  idx = ny_find_module_prefixed_name(name);
  if (idx >= 0)
    return idx;
  size_t name_len = strlen(name);
  char buf[256];
  static const char *const suffixes[] = {".mod", ".core"};
  for (size_t s = 0; s < sizeof(suffixes) / sizeof(suffixes[0]); ++s) {
    size_t slen = strlen(suffixes[s]);
    if (name_len + slen < sizeof(buf)) {
      memcpy(buf, name, name_len);
      memcpy(buf + name_len, suffixes[s], slen + 1u);
    } else {
      snprintf(buf, sizeof(buf), "%s%s", name, suffixes[s]);
    }
    idx = ny_find_module_exact_name(buf);
    if (idx >= 0)
      return idx;
    idx = ny_find_module_prefixed_name(buf);
    if (idx >= 0)
      return idx;
  }
  if (!(name_len >= 4 && strcmp(name + name_len - 4, "_mod") == 0)) {
    if (name_len + 4u < sizeof(buf)) {
      memcpy(buf, name, name_len);
      memcpy(buf + name_len, "_mod", 5);
    } else {
      snprintf(buf, sizeof(buf), "%s_mod", name);
    }
    idx = ny_find_module_exact_name(buf);
    if (idx >= 0)
      return idx;
    idx = ny_find_module_prefixed_name(buf);
    if (idx >= 0)
      return idx;
  }
  return -1;
}

int ny_std_find_module_by_name(const char *name) {
  if (!name || !*name)
    return -1;
  if (!ny_std_mods_init)
    ny_std_init_modules();
  uint64_t hash = ny_hash64_cstr(name);
  uint64_t cached = 0;
  if (ny_loader_lookup_cache_get(ny_std_name_idx_cache, name, hash, &cached))
    return (int)cached;
  int idx = ny_std_find_module_by_name_uncached(name);
  ny_loader_lookup_cache_put(ny_std_name_idx_cache, &ny_std_name_idx_cache_len,
                             name, hash, (uint64_t)idx);
  return idx;
}

static int find_module_index(const char *name) {
  return ny_std_find_module_by_name(name);
}

static bool is_package_name(const char *pkg) {
  if (!pkg)
    return false;
  ny_std_init_packages();
  if (ny_std_pkg_ht && ny_std_pkg_ht_cap > 0) {
    size_t mask = ny_std_pkg_ht_cap - 1;
    size_t pos = (size_t)(ny_hash64_cstr(pkg) & (uint64_t)mask);
    for (;;) {
      if (!ny_std_pkg_ht[pos].used)
        break;
      const char *k = ny_std_pkg_ht[pos].key;
      if (k && strcmp(pkg, k) == 0)
        return true;
      pos = (pos + 1) & mask;
    }
    return false;
  }
  size_t lo = 0, hi = ny_std_pkgs_len;
  while (lo < hi) {
    size_t mid = lo + ((hi - lo) >> 1);
    int cmp = strcmp(pkg, ny_std_pkgs[mid]);
    if (cmp == 0)
      return true;
    if (cmp < 0)
      hi = mid;
    else
      lo = mid + 1;
  }
  return false;
}

bool ny_std_has_module_or_package(const char *name) {
  if (!name || !*name)
    return false;
  ny_std_init_modules();
  if (ny_find_module_exact_name(name) >= 0)
    return true;
  return is_package_name(name);
}

static bool ny_mod_ident_start(char c) {
  unsigned char uc = (unsigned char)c;
  return isalpha(uc) || c == '_';
}

static bool ny_mod_ident_char(char c) {
  unsigned char uc = (unsigned char)c;
  return isalnum(uc) || c == '_' || c == '.';
}

char *ny_read_declared_module_name(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return NULL;

  char buf[4096];
  size_t n = fread(buf, 1, sizeof(buf) - 1, f);
  fclose(f);
  if (n <= 0)
    return NULL;
  buf[n] = '\0';
  const char *p = buf;
  while (*p) {
    while (*p && isspace((unsigned char)*p))
      p++;
    if (!*p)
      break;
    if (*p == ';' || *p == '#') {
      while (*p && *p != '\n')
        p++;
      continue;
    }
    if (strncmp(p, "use", 3) == 0 &&
        (isspace((unsigned char)p[3]) || p[3] == '\0')) {
      while (*p && *p != '\n')
        p++;
      continue;
    }
    if (strncmp(p, "module", 6) == 0 &&
        (isspace((unsigned char)p[6]) || p[6] == '\0')) {
      p += 6;
      while (*p && isspace((unsigned char)*p))
        p++;
      if (!ny_mod_ident_start(*p))
        break;
      const char *start = p++;
      while (*p && ny_mod_ident_char(*p))
        p++;
      size_t len = (size_t)(p - start);
      if (len > 0) {
        char *name = ny_loader_xmalloc(len + 1);
        memmove(name, start, len);
        name[len] = '\0';
        return name;
      }
      break;
    }
    break;
  }
  return NULL;
}

static void append_text(char **buf, size_t *len, size_t *cap, const char *txt) {
  if (!txt)
    return;
  size_t add = strlen(txt);
  if (add > SIZE_MAX - 2 || *len > SIZE_MAX - add - 2)
    ny_loader_oom();
  size_t need = *len + add + 2;
  if (need > *cap) {
    size_t new_cap = need > SIZE_MAX / 2 ? need : need * 2;
    char *nb = realloc(*buf, new_cap);
    if (!nb) {
      NY_LOG_ERR("oom\n");
      exit(1);
    }
    *buf = nb;
    *cap = new_cap;
  }
  memmove(*buf + *len, txt, add);
  *len += add;
  (*buf)[(*len)++] = '\n';
  (*buf)[*len] = '\0';
}

static const char *last_sep(const char *path) {
  const char *a = strrchr(path, '/');
  const char *b = strrchr(path, '\\');
  if (!a)
    return b;
  if (!b)
    return a;
  return (a > b) ? a : b;
}

static char *ny_modname_from_path(const char *path) {
  if (!path)
    return NULL;
  const char *last_slash = last_sep(path);
  const char *start = last_slash ? last_slash + 1 : path;
  char *name = ny_strdup(start);
  char *dot = strrchr(name, '.');
  if (dot && dot != name) {
    *dot = '\0';
  }
  return name;
}

static bool ny_module_name_is_path_like(const char *raw) {
  if (!raw || !*raw)
    return false;
  if (strchr(raw, '/') || strchr(raw, '\\'))
    return true;
  size_t len = strlen(raw);
  if (len >= 3 && strcmp(raw + len - 3, ".ny") == 0)
    return true;
  if (strncmp(raw, "./", 2) == 0 || strncmp(raw, "../", 3) == 0)
    return true;
  if (raw[0] == '/')
    return true;
  if (isalpha((unsigned char)raw[0]) && raw[1] == ':')
    return true;
  return false;
}

static char *ny_bundle_module_name(const char *raw, const char *path,
                                   bool is_std) {
  if (is_std)
    return (char *)raw;
  if (path && *path) {
    char *declared = ny_read_declared_module_name(path);
    if (declared && *declared)
      return declared;
    free(declared);
  }
  if (raw && *raw && !ny_module_name_is_path_like(raw))
    return ny_strdup(raw);
  return ny_modname_from_path(path);
}

static char *find_local_module_in_base(const char *name, const char *base_dir) {
  if (!name || !*name)
    return NULL;
  if (!base_dir || !*base_dir)
    base_dir = ".";
  size_t base_len = strlen(base_dir);
  size_t name_len = strlen(name);
  if (base_len + 1 + name_len + 8 >= 4096)
    return NULL;
  char path[4096];
  memmove(path, base_dir, base_len);
  path[base_len] = '/';
  memmove(path + base_len + 1, name, name_len + 1);
  bool is_abs = false;
  if (strncmp(name, "./", 2) == 0 || strncmp(name, "/", 1) == 0)
    is_abs = true;
  if (name[0] == '\\' && name[1] == '\\')
    is_abs = true;
  if (isalpha((unsigned char)name[0]) && name[1] == ':')
    is_abs = true;
  /*
   * Only a trailing `.ny` marks an explicit source filename.  A dotted
   * module name may legitimately contain `.ny` in an earlier component
   * (e.g. `alpha.ny.beta` maps to `alpha/ny/beta.ny`).
   */
  if (!is_abs && !is_ny_file(name) && strstr(name, "\\") == NULL) {
    for (char *p = path + base_len + 1; *p; ++p)
      if (*p == '.')
        *p = '/';
  }
  if (is_ny_file(path)) {
    path[strlen(path) - 3] = '\0';
  }
  size_t path_len = strlen(path);
  memmove(path + path_len, ".ny", 4);
  if (ny_access(path, R_OK) == 0)
    return ny_strdup(path);

  char path_mod[4096];
  memmove(path_mod, base_dir, base_len);
  path_mod[base_len] = '/';
  memmove(path_mod + base_len + 1, name, name_len + 1);
  if (!is_abs && strstr(name, "\\") == NULL) {
    for (char *p = path_mod + base_len + 1; *p; ++p)
      if (*p == '.')
        *p = '/';
  }
  size_t path_mod_len = strlen(path_mod);
  memmove(path_mod + path_mod_len, "/mod.ny", 8);
  if (ny_access(path_mod, R_OK) == 0)
    return ny_strdup(path_mod);

  if (!ny_module_name_is_path_like(name) && strchr(name, '.')) {
    const char *leaf = strrchr(name, '.');
    if (leaf && leaf[1]) {
      char sib[4096];
      int nw = snprintf(sib, sizeof(sib), "%s/%s.ny", base_dir, leaf + 1);
      if (nw > 0 && (size_t)nw < sizeof(sib) && ny_access(sib, R_OK) == 0)
        return ny_strdup(sib);

      char sib_mod[4096];
      nw = snprintf(sib_mod, sizeof(sib_mod), "%s/%s/mod.ny", base_dir,
                    leaf + 1);
      if (nw > 0 && (size_t)nw < sizeof(sib_mod) &&
          ny_access(sib_mod, R_OK) == 0)
        return ny_strdup(sib_mod);
    }
  }
  return NULL;
}

static char *find_module_in_project_package_roots(const char *name,
                                                  const char *cur) {
  const char *roots[] = {"ny_modules", "vendor/ny_modules", ".nytrix/venv/lib"};
  for (size_t i = 0; i < sizeof(roots) / sizeof(roots[0]); ++i) {
    char pkg_base[4096];
    int nw = snprintf(pkg_base, sizeof(pkg_base), "%s/%s",
                      cur && *cur ? cur : ".", roots[i]);
    if (nw <= 0 || (size_t)nw >= sizeof(pkg_base))
      continue;
    char *local = find_local_module_in_base(name, pkg_base);
    if (local)
      return local;
  }
  return NULL;
}

static char *find_module_in_package_path_list(const char *name,
                                              const char *paths) {
  if (!paths || !*paths)
    return NULL;
  const char *p = paths;
  while (*p) {
    while (*p == ':' || *p == ';')
      p++;
    const char *start = p;
    while (*p && *p != ':' && *p != ';')
      p++;
    if (p > start && (size_t)(p - start) < 4096) {
      char root[4096];
      memmove(root, start, (size_t)(p - start));
      root[p - start] = '\0';
      char *local = find_local_module_in_base(name, root);
      if (local)
        return local;
    }
  }
  return NULL;
}

static char *find_module_in_global_package_roots(const char *name) {
  char *local =
      find_module_in_package_path_list(name, getenv("NYTRIX_PKG_PATH"));
  if (local)
    return local;

  char root[4096];
  const char *home_pkg = getenv("NYTRIX_PKG_HOME");
  if (home_pkg && *home_pkg) {
    local = find_local_module_in_base(name, home_pkg);
    if (local)
      return local;
  }

  const char *home = getenv("HOME");
#ifdef _WIN32
  if (!home || !*home)
    home = getenv("USERPROFILE");
#endif
  if (home && *home) {
    snprintf(root, sizeof(root), "%s/.nytrix/pkg", home);
    local = find_local_module_in_base(name, root);
    if (local)
      return local;
  }

  const char *sys_pkg = getenv("NYTRIX_SYSTEM_PKG_HOME");
  if (sys_pkg && *sys_pkg) {
    local = find_local_module_in_base(name, sys_pkg);
    if (local)
      return local;
  }
#ifndef _WIN32
  const char *system_roots[] = {
      "/usr/local/share/nytrix/pkg", "/usr/share/nytrix/pkg",
      "/opt/homebrew/share/nytrix/pkg", "/opt/nytrix/share/pkg"};
  for (size_t i = 0; i < sizeof(system_roots) / sizeof(system_roots[0]); ++i) {
    local = find_local_module_in_base(name, system_roots[i]);
    if (local)
      return local;
  }
#endif
  return NULL;
}

static char *find_local_module(const char *name, const char *base_dir) {
  char *local = find_local_module_in_base(name, base_dir);
  if (local || ny_module_name_is_path_like(name))
    return local;

  char cur[4096];
  snprintf(cur, sizeof(cur), "%s", (base_dir && *base_dir) ? base_dir : ".");
  while (cur[0]) {
    local = find_module_in_project_package_roots(name, cur);
    if (local)
      return local;
    size_t n = strlen(cur);
    while (n > 1 && (cur[n - 1] == '/' || cur[n - 1] == '\\'))
      cur[--n] = '\0';
    char *slash = strrchr(cur, '/');
#ifdef _WIN32
    char *bslash = strrchr(cur, '\\');
    if (bslash && (!slash || bslash > slash))
      slash = bslash;
#endif
    if (!slash) {
      if (strcmp(cur, ".") != 0) {
        snprintf(cur, sizeof(cur), "%s", ".");
        continue;
      }
      break;
    }
    if (slash == cur) {
      if (slash == cur) {
        cur[1] = '\0';
        local = find_module_in_project_package_roots(name, cur);
        if (local)
          return local;
      }
      break;
    }
    *slash = '\0';
  }
  return find_module_in_global_package_roots(name);
}

static char *find_project_demo_module(const char *name, const char *base_dir) {
  if (!name || !*name)
    return NULL;
  const char *leaf = strrchr(name, '.');
  leaf = (leaf && leaf[1]) ? leaf + 1 : name;
  if (!leaf || !*leaf)
    return NULL;

  char cur[4096];
  snprintf(cur, sizeof(cur), "%s", (base_dir && *base_dir) ? base_dir : ".");
  while (cur[0]) {
    char path[4096];
    int nw = snprintf(path, sizeof(path), "%s/core/%s.ny", cur, leaf);
    if (nw > 0 && (size_t)nw < sizeof(path) && ny_access(path, R_OK) == 0)
      return ny_strdup(path);

    nw = snprintf(path, sizeof(path), "%s/core/%s/mod.ny", cur, leaf);
    if (nw > 0 && (size_t)nw < sizeof(path) && ny_access(path, R_OK) == 0)
      return ny_strdup(path);

    size_t n = strlen(cur);
    while (n > 1 && (cur[n - 1] == '/' || cur[n - 1] == '\\'))
      cur[--n] = '\0';
    char *slash = strrchr(cur, '/');
#ifdef _WIN32
    char *bslash = strrchr(cur, '\\');
    if (bslash && (!slash || bslash > slash))
      slash = bslash;
#endif
    if (!slash) {
      if (strcmp(cur, ".") != 0) {
        snprintf(cur, sizeof(cur), "%s", ".");
        continue;
      }
      break;
    }
    if (slash == cur) {
      cur[1] = '\0';
      continue;
    }
    *slash = '\0';
  }
  return NULL;
}

static char *resolve_module_path(const char *raw, const char *base_dir,
                                 bool prefer_local, bool *is_std_out) {
  if (!raw)
    return NULL;

  if (strncmp(raw, "http://", 7) == 0 || strncmp(raw, "https://", 8) == 0) {
    if (is_std_out)
      *is_std_out = false;
    return ny_resolve_remote_module(raw);
  }

  bool explicit_core =
      strcmp(raw, "core") == 0 || strncmp(raw, "core.", 5) == 0;
  bool explicit_lib = (strncmp(raw, "lib.", 4) == 0);
  bool explicit_pkg = explicit_core || explicit_lib;
  bool project_core =
      (strcmp(raw, "core.demo") == 0 || strncmp(raw, "core.demo.", 10) == 0);
  if (prefer_local && project_core) {
    char *local = find_project_demo_module(raw, base_dir);
    if (local) {
      if (is_std_out)
        *is_std_out = false;
      return local;
    }
  }
  if (prefer_local && explicit_lib) {
    char *local = find_local_module(raw, base_dir);
    if (local) {
      if (is_std_out)
        *is_std_out = false;
      return local;
    }
  }
  if (prefer_local && !explicit_pkg) {
    char *local = find_local_module(raw, base_dir);
    if (local) {
      if (is_std_out)
        *is_std_out = false;
      return local;
    }
  }
  int idx = find_module_index(raw);
  if (idx >= 0) {
    if (is_std_out)
      *is_std_out = true;
    return ny_strdup(ny_std_mods[idx].path);
  }
  if (!prefer_local || explicit_pkg)
    return NULL;
  char *local = find_local_module(raw, base_dir);
  if (local) {
    if (is_std_out)
      *is_std_out = false;
    return local;
  }
  return NULL;
}

static char *dir_from_path(const char *path) {
  if (!path || !*path)
    return ny_strdup(".");
  const char *slash = last_sep(path);
  if (!slash)
    return ny_strdup(".");
  size_t len = (size_t)(slash - path);
  if (len == 0)
    return ny_strdup("/");
  char *out = malloc(len + 1);
  if (!out) {
    fprintf(stderr, "oom\n");
    exit(1);
  }
  memmove(out, path, len);
  out[len] = '\0';
  return out;
}

typedef struct {
  size_t id;
  ny_module_id_t module_id;
  uint32_t features;
  char *path;
  char *canonical_path;
  char *name;
  bool processed;
  char *file_txt;
  char *bundle_txt;
  size_t bundle_len;
  bool skip_entry;
  int export_depth;
  size_t *deps;
  size_t deps_len;
  size_t deps_cap;
} mod_entry;

static bool ny_loader_scan_fast_enabled(void) {
  static _Atomic int cached = -1;
  return !ny_env_flag_cached(&cached, "NYTRIX_NO_LOADER_SCAN_FAST", false);
}

typedef struct {
  mod_entry *entries;
  size_t len;
  size_t cap;
  const char **path_ht;
  size_t *path_idx_ht;
  size_t path_ht_cap;
  size_t path_ht_len;
  bool skip_std;
} mod_list;

static size_t mod_list_pow2_cap(size_t n) {
  size_t cap = 16;
  while (cap < n)
    cap <<= 1u;
  return cap;
}

static size_t mod_list_hash_path(const char *path) {
  return (size_t)ny_hash64(path, strlen(path));
}

static void mod_list_path_ht_init(mod_list *list, size_t want_cap) {
  if (list->path_ht)
    return;
  list->path_ht_cap = mod_list_pow2_cap(want_cap ? want_cap : 16);
  list->path_ht =
      ny_loader_xmalloc(list->path_ht_cap * sizeof(list->path_ht[0]));
  list->path_idx_ht =
      ny_loader_xmalloc(list->path_ht_cap * sizeof(list->path_idx_ht[0]));
  memset((void *)list->path_ht, 0,
         list->path_ht_cap * sizeof(list->path_ht[0]));
  memset((void *)list->path_idx_ht, 0,
         list->path_ht_cap * sizeof(list->path_idx_ht[0]));
  list->path_ht_len = 0;
}

static void mod_list_path_ht_rebuild(mod_list *list, size_t want_cap) {
  const char **old_ht = list->path_ht;
  size_t *old_idx = list->path_idx_ht;
  size_t old_cap = list->path_ht_cap;

  list->path_ht = NULL;
  list->path_idx_ht = NULL;
  list->path_ht_cap = 0;
  list->path_ht_len = 0;
  mod_list_path_ht_init(list, want_cap);

  if (!old_ht)
    return;
  for (size_t i = 0; i < old_cap; ++i) {
    const char *k = old_ht[i];
    if (!k)
      continue;
    size_t mask = list->path_ht_cap - 1u;
    size_t pos = mod_list_hash_path(k) & mask;
    while (list->path_ht[pos])
      pos = (pos + 1u) & mask;
    list->path_ht[pos] = k;
    list->path_idx_ht[pos] = old_idx[i];
    list->path_ht_len++;
  }
  free((void *)old_ht);
  free(old_idx);
}

static bool mod_list_has_path(mod_list *list, const char *path) {
  mod_list_path_ht_init(list, list->cap ? list->cap * 2 : 16);
  if (!list->path_ht_cap)
    return false;
  size_t mask = list->path_ht_cap - 1u;
  size_t pos = mod_list_hash_path(path) & mask;
  for (size_t probe = 0; probe < list->path_ht_cap; ++probe) {
    const char *k = list->path_ht[pos];
    if (!k)
      return false;
    if (strcmp(k, path) == 0)
      return true;
    pos = (pos + 1u) & mask;
  }
  return false;
}

static void mod_list_put_path_idx(mod_list *list, const char *path,
                                  size_t entry_idx) {
  mod_list_path_ht_init(list, list->cap ? list->cap * 2 : 16);
  if ((list->path_ht_len + 1u) * 10u >= list->path_ht_cap * 7u)
    mod_list_path_ht_rebuild(list,
                             list->path_ht_cap ? list->path_ht_cap * 2u : 32u);
  size_t mask = list->path_ht_cap - 1u;
  size_t pos = mod_list_hash_path(path) & mask;
  for (size_t probe = 0; probe < list->path_ht_cap; ++probe) {
    if (!list->path_ht[pos])
      break;
    pos = (pos + 1u) & mask;
  }
  list->path_ht[pos] = path;
  list->path_idx_ht[pos] = entry_idx;
  list->path_ht_len++;
}

static long mod_list_find_index_by_path(mod_list *list, const char *path) {
  if (!list || !path || !list->path_ht)
    return -1;
  size_t mask = list->path_ht_cap - 1u;
  size_t pos = mod_list_hash_path(path) & mask;
  for (size_t probe = 0; probe < list->path_ht_cap; ++probe) {
    const char *k = list->path_ht[pos];
    if (!k)
      return -1;
    if (strcmp(k, path) == 0) {
      size_t idx = list->path_idx_ht[pos];
      return idx == (size_t)-1 ? -1 : (long)idx;
    }
    pos = (pos + 1u) & mask;
  }
  return -1;
}

static void mod_entry_add_dep(mod_entry *entry, size_t dep_id) {
  if (!entry || entry->id == dep_id)
    return;
  for (size_t i = 0; i < entry->deps_len; ++i) {
    if (entry->deps[i] == dep_id)
      return;
  }
  if (entry->deps_len == entry->deps_cap) {
    size_t nc =
        ny_loader_growth_capacity(entry->deps_cap, 4, sizeof(*entry->deps));
    entry->deps = ny_loader_xrealloc(entry->deps, nc * sizeof(size_t));
    entry->deps_cap = nc;
  }
  entry->deps[entry->deps_len++] = dep_id;
}

static void mod_list_visit_deps(mod_list *list, size_t idx,
                                unsigned char *state, size_t *stack,
                                size_t depth, size_t *order, size_t *order_len,
                                size_t *cycle_count) {
  if (!list || idx >= list->len || !state || !order || !order_len)
    return;
  if (state[idx] == 2)
    return;
  if (state[idx] == 1) {
    size_t report = cycle_count ? ++*cycle_count : 1;
    if (!ny_trace_enabled("NYTRIX_TRACE_IMPORTS") || report > 16)
      return;
    size_t begin = 0;
    while (begin < depth && stack[begin] != idx)
      ++begin;
    char detail[2048];
    int used =
        snprintf(detail, sizeof(detail), "IMPORT_CYCLE allowed=yes path=");
    for (size_t i = begin; i < depth; ++i)
      if (used >= 0 && (size_t)used < sizeof(detail))
        used += snprintf(detail + used, sizeof(detail) - (size_t)used, "%s%s",
                         i == begin ? "" : " -> ",
                         list->entries[stack[i]].name
                             ? list->entries[stack[i]].name
                             : list->entries[stack[i]].path);
    if (used >= 0 && (size_t)used < sizeof(detail))
      snprintf(detail + used, sizeof(detail) - (size_t)used, " -> %s",
               list->entries[idx].name ? list->entries[idx].name
                                       : list->entries[idx].path);
    ny_log_emit_unchecked(ny_ui_mark("hint"), NY_CLR_GRAY, "%s\n", detail);
    return;
  }
  state[idx] = 1;
  stack[depth++] = idx;
  mod_entry *entry = &list->entries[idx];
  for (size_t i = 0; i < entry->deps_len; ++i) {
    size_t dep_id = entry->deps[i];
    if (dep_id < list->len && dep_id != idx &&
        !list->entries[dep_id].skip_entry) {
      mod_list_visit_deps(list, dep_id, state, stack, depth, order, order_len,
                          cycle_count);
    }
  }
  state[idx] = 2;
  order[(*order_len)++] = idx;
}

static void mod_list_sort_for_bundle(mod_list *list) {
  if (!list || list->len < 2)
    return;
  size_t entries_bytes = 0;
  if (!ny_size_mul_ok(list->len, sizeof(size_t), &entries_bytes))
    return;
  unsigned char *state = calloc(list->len, sizeof(unsigned char));
  size_t *order = malloc(entries_bytes);
  size_t *stack = malloc(entries_bytes);
  if (!state || !order || !stack) {
    free(state);
    free(order);
    free(stack);
    return;
  }
  size_t order_len = 0;
  size_t cycle_count = 0;
  for (size_t i = 0; i < list->len; ++i)
    mod_list_visit_deps(list, i, state, stack, 0, order, &order_len,
                        &cycle_count);
  if (ny_trace_enabled("NYTRIX_TRACE_IMPORTS") && cycle_count > 16)
    ny_log_emit_unchecked(ny_ui_mark("hint"), NY_CLR_GRAY,
                          "IMPORT_CYCLES omitted=%zu limit=16\n",
                          cycle_count - 16);
  /*
   * Module initialization currently follows discovery order. The graph walk
   * validates cycles and dependencies, but must not reorder entries until
   * initialization edges are represented separately from import edges.
   */
  free(state);
  free(order);
  free(stack);
}

static long mod_list_find_path_index(mod_list *list, const char *path) {
  if (!list || !path)
    return -1;
  return mod_list_find_index_by_path(list, path);
}

static bool ny_export_depth_more_permissive(int next, int cur) {
  if (next < 0)
    return cur >= 0;
  if (cur < 0)
    return false;
  return next > cur;
}

static void mod_list_add_ex(mod_list *list, const char *path, const char *name,
                            bool is_std, int export_depth) {
  if (mod_list_has_path(list, path)) {
    long idx = mod_list_find_path_index(list, path);
    if (idx >= 0 && ny_export_depth_more_permissive(
                        export_depth, list->entries[idx].export_depth)) {
      list->entries[idx].export_depth = export_depth;
      list->entries[idx].processed = false;
    }
    return;
  }
  if (list->len == list->cap) {
    size_t new_cap =
        ny_loader_growth_capacity(list->cap, 16, sizeof(*list->entries));
    list->entries =
        ny_loader_xrealloc(list->entries, new_cap * sizeof(*list->entries));
    list->cap = new_cap;
  }
  char *path_dup = ny_loader_xstrdup(path);
  char canonical[4096];
  char *canonical_path = ny_realpath(path, canonical)
                             ? ny_loader_xstrdup(canonical)
                             : ny_loader_xstrdup(path);
  char *declared_name = is_std ? NULL : ny_read_declared_module_name(path);
  const char *identity_name =
      declared_name && *declared_name ? declared_name : name;
  ny_module_id_t module_id = is_std ? ny_loader_module_id(identity_name)
                                    : ny_user_module_id(identity_name);
  uint32_t features =
      is_std ? NY_MODULE_FEATURE_STDLIB : NY_MODULE_FEATURE_USER;
  free(declared_name);
  size_t entry_idx = list->len;
  list->entries[list->len++] = (mod_entry){.id = entry_idx,
                                           .module_id = module_id,
                                           .features = features,
                                           .path = path_dup,
                                           .canonical_path = canonical_path,
                                           .name = ny_loader_xstrdup(name),
                                           .processed = false,
                                           .bundle_txt = NULL,
                                           .bundle_len = 0,
                                           .skip_entry = false,
                                           .export_depth = export_depth};
  mod_list_put_path_idx(list, path_dup, entry_idx);
}

static void mod_list_add(mod_list *list, const char *path, const char *name,
                         bool is_std) {
  mod_list_add_ex(list, path, name, is_std, -1);
}

static void add_bare_core_modules(mod_list *list) {
  static const char *const k_core_default_modules[] = {
      "core",          "core.os.prim", "core.math", "core.math.nt",
      "core.math.bin", "core.os",      "core.str",
  };
  for (size_t i = 0;
       i < sizeof(k_core_default_modules) / sizeof(k_core_default_modules[0]);
       ++i) {
    int idx = ny_std_find_module_by_name(k_core_default_modules[i]);
    if (idx >= 0)
      mod_list_add(list, ny_std_mods[idx].path, ny_std_mods[idx].name, true);
  }
}

static void add_module_dependency_ex(mod_list *list, const char *raw,
                                     const char *base_dir, bool prefer_local,
                                     int export_depth) {
  if (!list || !raw || !*raw)
    return;
  bool is_std = false;
  char *path = resolve_module_path(raw, base_dir, prefer_local, &is_std);
  if (!path)
    return;
  if (!(list->skip_std && is_std)) {
    char *mname = ny_bundle_module_name(raw, path, is_std);
    mod_list_add_ex(list, path, mname, is_std, export_depth);
    if (!is_std)
      free(mname);
  }
  free(path);
}

static bool ny_std_module_has_descendant(const char *module_name) {
  if (!module_name || !*module_name || !ny_std_prefix_ht ||
      ny_std_prefix_ht_cap == 0)
    return false;
  size_t mask = ny_std_prefix_ht_cap - 1;
  size_t pos =
      (size_t)(ny_hash64_cstr(module_name) & (uint64_t)mask);
  for (size_t probe = 0; probe < ny_std_prefix_ht_cap; ++probe) {
    const char *k = ny_std_prefix_ht[pos].key;
    if (!k)
      return false;
    if (strcmp(k, module_name) == 0)
      return true;
    pos = (pos + 1) & mask;
  }
  return false;
}

static int module_export_child_depth(const char *module_name) {
  if (!module_name)
    return -1;

  int module_idx = ny_std_find_module_by_name(module_name);
  bool is_stdlib =
      module_idx >= 0 && (ny_std_module_features((size_t)module_idx) &
                          NY_MODULE_FEATURE_STDLIB) != 0;
  if (is_stdlib && ny_std_module_has_descendant(module_name))
    return 1;
  return -1;
}

static void
scan_module_export_dependencies(mod_list *list, const char *module_name,
                                lexer_t *lx, token_t *tok, const char *base_dir,
                                bool prefer_local, int child_export_depth) {
  if (!list || !module_name || !*module_name || !lx || !tok)
    return;
  token_t t = *tok;
  if (t.kind != NY_T_LPAREN)
    return;

  int paren_depth = 1;
  for (;;) {
    t = lexer_next(lx);
    if (t.kind == NY_T_EOF)
      break;
    if (t.kind == NY_T_LPAREN) {
      paren_depth++;
      continue;
    }
    if (t.kind == NY_T_RPAREN) {
      paren_depth--;
      if (paren_depth == 0) {
        *tok = lexer_next(lx);
        return;
      }
      continue;
    }
    if (paren_depth != 1 || t.kind != NY_T_IDENT)
      continue;
    if (!prefer_local && child_export_depth < 0)
      continue;
    if (child_export_depth == 1 &&
        !ny_std_child_module_exists(module_name, t.lexeme, t.len))
      continue;

    char *leaf = dup_token_lexeme(t);
    if (!leaf)
      continue;
    size_t full_len = strlen(module_name) + 1 + strlen(leaf);
    char *child = malloc(full_len + 1);
    if (child) {
      snprintf(child, full_len + 1, "%s.%s", module_name, leaf);
      add_module_dependency_ex(list, child, base_dir, prefer_local,
                               child_export_depth);
      free(child);
    }
    free(leaf);
  }
  *tok = t;
}

#ifndef _WIN32
static int ny_std_load_threads(size_t work_items) {
  const char *env = getenv("NYTRIX_STD_THREADS");
  if (env && *env) {
    int v = 0;
    if (ny_parse_int(env, &v) && v > 0)
      return v;
    return 1;
  }
  if (work_items < 4)
    return 1;
  long ncpu = ny_cpu_count();
  int cpu = (ncpu > 0) ? (int)ncpu : 1;
  int cap = cpu > 8 ? 8 : cpu;
  return cap < 1 ? 1 : cap;
}
#endif

static char *ny_build_module_chunk_from_src(const char *path, const char *name,
                                            char *txt, size_t *out_len,
                                            bool append_module_use) {
  if (!path || !name) {
    free(txt);
    return NULL;
  }
  if (ny_std_trace_enabled()) {
    fprintf(stderr, "STD_TRACE chunk: %s\n", path);
  }
  if (!txt)
    return NULL;
  size_t total = 0, cap = strlen(txt) + 256;
  char *bundle = malloc(cap);
  if (!bundle) {
    free(txt);
    return NULL;
  }
  bundle[0] = '\0';
  char line_buf[1024];
  snprintf(line_buf, sizeof(line_buf), "#line 1 \"%s\"", path);
  append_text(&bundle, &total, &cap, line_buf);
  bool has_decl = false;
  const char *p = txt;
  while (*p) {
    while (*p && isspace((unsigned char)*p))
      p++;
    if (!*p)
      break;
    if (*p == ';' || *p == '#') {
      while (*p && *p != '\n')
        p++;
      continue;
    }
    if (strncmp(p, "module", 6) == 0 &&
        (isspace((unsigned char)p[6]) || p[6] == '\0')) {
      has_decl = true;
      break;
    }
    if (strncmp(p, "use", 3) == 0 &&
        (isspace((unsigned char)p[3]) || p[3] == '\0')) {
      while (*p && *p != '\n')
        p++;
      continue;
    }
    break;
  }
  if (has_decl) {
    append_text(&bundle, &total, &cap, txt);
    append_text(&bundle, &total, &cap, "\n");
  } else {
    char header[512];
    snprintf(header, sizeof(header), "module %s * {", name);
    append_text(&bundle, &total, &cap, header);
    append_text(&bundle, &total, &cap, "\n");
    append_text(&bundle, &total, &cap, txt);
    append_text(&bundle, &total, &cap, "\n");
    append_text(&bundle, &total, &cap, "}\n");
  }
  if (append_module_use) {
    char use_stmt[512];
    snprintf(use_stmt, sizeof(use_stmt), "use %s", name);
    append_text(&bundle, &total, &cap, use_stmt);
    append_text(&bundle, &total, &cap, "\n");
  }
  free(txt);
  if (out_len)
    *out_len = total;
  if (ny_std_trace_chunks_enabled()) {
    fprintf(stderr, "STD_TRACE_CHUNK_BEGIN %s (%s)\n", name, path);
    fwrite(bundle, 1, total, stderr);
    if (total == 0 || bundle[total - 1] != '\n')
      fputc('\n', stderr);
    fprintf(stderr, "STD_TRACE_CHUNK_END %s\n", name);
  }
  if (ny_std_trace_enabled()) {
    fprintf(stderr, "STD_TRACE done: %s (%zu bytes)\n", path, total);
  }
  return bundle;
}

static char *ny_build_module_chunk(const char *path, const char *name,
                                   size_t *out_len, bool append_module_use) {
  if (!path || !name)
    return NULL;
  char *txt = ny_read_file(path);
  return ny_build_module_chunk_from_src(path, name, txt, out_len,
                                        append_module_use);
}

#ifndef _WIN32
typedef struct {
  mod_entry *entries;
  size_t count;
  size_t next;
  bool append_module_uses;
  pthread_mutex_t mu;
} bundle_ctx;

static void *ny_std_source_worker(void *arg) {
  bundle_ctx *ctx = (bundle_ctx *)arg;
  for (;;) {
    size_t idx;
    pthread_mutex_lock(&ctx->mu);
    idx = ctx->next++;
    pthread_mutex_unlock(&ctx->mu);
    if (idx >= ctx->count)
      break;
    mod_entry *e = &ctx->entries[idx];
    if (!e->path || e->bundle_txt)
      continue;
    if (e->skip_entry)
      continue;
    if (e->file_txt) {
      char *src = e->file_txt;
      e->file_txt = NULL;
      e->bundle_txt = ny_build_module_chunk_from_src(
          e->path, e->name, src, &e->bundle_len, ctx->append_module_uses);
    } else {
      e->bundle_txt = ny_build_module_chunk(e->path, e->name,
                                            &e->bundle_len,
                                            ctx->append_module_uses);
    }
  }
  return NULL;
}
#endif

static bool ny_scan_log_enabled(void) {
  static _Atomic int cached = -1;
  return ny_env_flag_cached(&cached, "NYTRIX_LOG_SCAN", false);
}

/*
 * Dependency scanning only inspects top-level `module` headers and `use`
 * statements. Once a top-level `{` opens a body, skip its balanced contents
 * byte-wise instead of constructing every token in the body.
 */
static void ny_lexer_skip_brace_body(lexer_t *lx) {
  if (!lx || !lx->src)
    return;
  const char *src = lx->src;
  size_t len = lx->len ? lx->len : strlen(src);
  size_t pos = lx->pos;
  int depth = 1;
  int lines = 0;
  size_t last_nl = SIZE_MAX;
  while (pos < len && depth > 0) {
    char c = src[pos];
    if (c == '\n') {
      lines++;
      last_nl = pos;
      pos++;
      continue;
    }
    if (c == ';') {
      if (pos + 1 < len && src[pos + 1] == '{') {
        pos += 2;
        while (pos + 1 < len &&
               !(src[pos] == '}' && src[pos + 1] == ';')) {
          if (src[pos] == '\n') {
            lines++;
            last_nl = pos;
          }
          pos++;
        }
        if (pos + 1 < len)
          pos += 2;
        continue;
      }
      while (pos < len && src[pos] != '\n')
        pos++;
      continue;
    }
    if (c == '"' || c == '\'') {
      char quote = c;
      if (pos + 2 < len && src[pos + 1] == quote && src[pos + 2] == quote) {
        pos += 3;
        while (pos + 2 < len &&
               !(src[pos] == quote && src[pos + 1] == quote &&
                 src[pos + 2] == quote)) {
          if (src[pos] == '\n') {
            lines++;
            last_nl = pos;
          }
          pos++;
        }
        if (pos + 2 < len)
          pos += 3;
        continue;
      }
      pos++;
      while (pos < len && src[pos] != quote) {
        if (src[pos] == '\\' && pos + 1 < len) {
          if (src[pos + 1] == '\n') {
            lines++;
            last_nl = pos + 1;
          }
          pos += 2;
          continue;
        }
        if (src[pos] == '\n') {
          lines++;
          last_nl = pos;
        }
        pos++;
      }
      if (pos < len)
        pos++;
      continue;
    }
    if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) {
        pos++;
        break;
      }
    }
    pos++;
  }
  size_t consumed = pos - lx->pos;
  lx->pos = pos;
  if (lines > 0) {
    lx->line += lines;
    lx->real_line += lines;
    lx->col = 1 + (int)(pos - (last_nl == SIZE_MAX ? pos : last_nl + 1));
    lx->skipped_newline = true;
  } else {
    lx->col += (int)consumed;
  }
}

typedef struct {
  const char *src;
  size_t len;
  size_t pos;
  int line;
} dep_scanner_t;

enum {
  DEP_TK_EOF = 0,
  DEP_TK_IDENT,
  DEP_TK_STRING,
  DEP_TK_NUMBER,
  DEP_TK_DOT,
  DEP_TK_STAR,
  DEP_TK_LPAREN,
  DEP_TK_RPAREN,
  DEP_TK_LBRACE,
  DEP_TK_RBRACE,
  DEP_TK_LBRACK,
  DEP_TK_RBRACK,
  DEP_TK_USE,
  DEP_TK_MODULE,
  DEP_TK_OTHER,
};

typedef struct {
  int kind;
  const char *lexeme;
  size_t len;
  size_t start;
  size_t end;
  int line;
} dep_tok_t;

typedef struct {
  const char *word;
  size_t len;
  int kind;
} dep_kw_t;

static const dep_kw_t dep_keywords[] = {
    {"as", 2, DEP_TK_OTHER},     {"fn", 2, DEP_TK_OTHER},
    {"if", 2, DEP_TK_OTHER},     {"in", 2, DEP_TK_OTHER},
    {"def", 3, DEP_TK_OTHER},    {"mut", 3, DEP_TK_OTHER},
    {"nil", 3, DEP_TK_OTHER},    {"use", 3, DEP_TK_USE},
    {"for", 3, DEP_TK_OTHER},    {"try", 3, DEP_TK_OTHER},
    {"del", 3, DEP_TK_OTHER},    {"asm", 3, DEP_TK_OTHER},
    {"else", 4, DEP_TK_OTHER},   {"elif", 4, DEP_TK_OTHER},
    {"enum", 4, DEP_TK_OTHER},   {"true", 4, DEP_TK_OTHER},
    {"none", 4, DEP_TK_OTHER},   {"goto", 4, DEP_TK_OTHER},
    {"break", 5, DEP_TK_OTHER},  {"catch", 5, DEP_TK_OTHER},
    {"defer", 5, DEP_TK_OTHER},  {"embed", 5, DEP_TK_OTHER},
    {"false", 5, DEP_TK_OTHER},  {"match", 5, DEP_TK_OTHER},
    {"while", 5, DEP_TK_OTHER},  {"extern", 6, DEP_TK_OTHER},
    {"layout", 6, DEP_TK_OTHER}, {"module", 6, DEP_TK_MODULE},
    {"return", 6, DEP_TK_OTHER}, {"sizeof", 6, DEP_TK_OTHER},
    {"struct", 6, DEP_TK_OTHER}, {"import", 6, DEP_TK_OTHER},
    {"pub", 3, DEP_TK_OTHER},    {"impl", 4, DEP_TK_OTHER},
    {"type", 4, DEP_TK_OTHER},   {"trait", 5, DEP_TK_OTHER},
    {"where", 5, DEP_TK_OTHER},  {"macro", 5, DEP_TK_OTHER},
    {"quote", 5, DEP_TK_OTHER},  {"operator", 8, DEP_TK_OTHER},
    {"comptime", 8, DEP_TK_OTHER}, {"yield", 5, DEP_TK_OTHER},
    {"switch", 6, DEP_TK_OTHER}, {"export", 6, DEP_TK_OTHER},
};

static bool dep_is_ident_start(char c) {
  unsigned char uc = (unsigned char)c;
  return isalpha(uc) || c == '_' || c == '$';
}

static bool dep_is_ident_char(char c) {
  unsigned char uc = (unsigned char)c;
  return isalnum(uc) || c == '_' || c == '$';
}

static int dep_ident_kind(const char *s, size_t len) {
  if (len < 2 || len > 8)
    return DEP_TK_IDENT;
  for (size_t i = 0; i < sizeof(dep_keywords) / sizeof(dep_keywords[0]); ++i) {
    if (dep_keywords[i].len == len && memcmp(dep_keywords[i].word, s, len) == 0)
      return dep_keywords[i].kind;
  }
  return DEP_TK_IDENT;
}

static void dep_scanner_skip_space(dep_scanner_t *s) {
  const char *src = s->src;
  size_t len = s->len;
  while (s->pos < len) {
    char c = src[s->pos];
    if (c == ' ' || c == '\t' || c == '\r') {
      s->pos++;
      continue;
    }
    if (c == '\n') {
      s->line++;
      s->pos++;
      continue;
    }
    if (c == ';') {
      s->pos++;
      if (s->pos < len && src[s->pos] == '{') {
        s->pos++;
        while (s->pos + 1 < len) {
          if (src[s->pos] == '\n')
            s->line++;
          if (src[s->pos] == '}' && src[s->pos + 1] == ';') {
            s->pos += 2;
            break;
          }
          s->pos++;
        }
      } else {
        while (s->pos < len && src[s->pos] != '\n')
          s->pos++;
      }
      continue;
    }
    if (c == '#') {
      while (s->pos < len && src[s->pos] != '\n')
        s->pos++;
      continue;
    }
    break;
  }
}

static void dep_scanner_skip_quoted(dep_scanner_t *s, char quote) {
  const char *src = s->src;
  size_t len = s->len;
  bool triple = s->pos + 2 < len && src[s->pos + 1] == quote &&
                src[s->pos + 2] == quote;
  s->pos += triple ? 3 : 1;
  while (s->pos < len) {
    char c = src[s->pos];
    if (c == '\n') {
      s->line++;
      s->pos++;
      continue;
    }
    if (triple) {
      if (c == quote && s->pos + 2 < len && src[s->pos + 1] == quote &&
          src[s->pos + 2] == quote) {
        s->pos += 3;
        return;
      }
      s->pos++;
      continue;
    }
    if (c == '\\' && s->pos + 1 < len) {
      if (src[s->pos + 1] == '\n')
        s->line++;
      s->pos += 2;
      continue;
    }
    if (c == quote) {
      s->pos++;
      return;
    }
    s->pos++;
  }
}

static void dep_scanner_next(dep_scanner_t *s, dep_tok_t *out) {
  dep_scanner_skip_space(s);
  out->start = s->pos;
  out->line = s->line;
  if (s->pos >= s->len) {
    out->kind = DEP_TK_EOF;
    out->lexeme = s->src + s->pos;
    out->len = 0;
    out->end = s->pos;
    return;
  }
  const char *src = s->src;
  size_t len = s->len;
  char c = src[s->pos];
  bool have_lexeme = true;
  if (c == '"' || c == '\'') {
    have_lexeme = false; /* Populate the complete quoted span below. */
    dep_scanner_skip_quoted(s, c);
    out->kind = DEP_TK_STRING;
  } else if (c == '.' || c == '*' || c == '(' || c == ')' || c == '{' ||
             c == '}' || c == '[' || c == ']') {
    have_lexeme = false;
    s->pos++;
    switch (c) {
    case '.': out->kind = DEP_TK_DOT; break;
    case '*': out->kind = DEP_TK_STAR; break;
    case '(': out->kind = DEP_TK_LPAREN; break;
    case ')': out->kind = DEP_TK_RPAREN; break;
    case '{': out->kind = DEP_TK_LBRACE; break;
    case '}': out->kind = DEP_TK_RBRACE; break;
    case '[': out->kind = DEP_TK_LBRACK; break;
    default: out->kind = DEP_TK_RBRACK; break;
    }
  } else if (dep_is_ident_start(c) || (unsigned char)c >= 0x80) {
    size_t start = s->pos;
    s->pos++;
    while (s->pos < len &&
           (dep_is_ident_char(src[s->pos]) ||
            (unsigned char)src[s->pos] >= 0x80))
      s->pos++;
    out->lexeme = src + start;
    out->len = s->pos - start;
    out->kind = dep_ident_kind(out->lexeme, out->len);
  } else if (c >= '0' && c <= '9') {
    size_t start = s->pos;
    s->pos++;
    while (s->pos < len &&
           (dep_is_ident_char(src[s->pos]) || src[s->pos] == '.'))
      s->pos++;
    out->lexeme = src + start;
    out->len = s->pos - start;
    out->kind = DEP_TK_NUMBER;
  } else {
    have_lexeme = false;
    s->pos++;
    out->kind = DEP_TK_OTHER;
  }
  if (!have_lexeme) {
    out->lexeme = src + out->start;
    out->len = s->pos - out->start;
  }
  out->end = s->pos;
}

static char *dep_parse_use_name(dep_scanner_t *s, const dep_tok_t *entry,
                                dep_tok_t *out_last) {
  dep_tok_t t = *entry;
  if (t.kind == DEP_TK_STRING) {
    size_t head = 1, tail = 1;
    if (t.len >= 6 && t.lexeme[0] == t.lexeme[1] &&
        t.lexeme[1] == t.lexeme[2]) {
      head = 3;
      tail = 3;
    }
    size_t n = t.len >= head + tail ? t.len - head - tail : 0;
    char *name = malloc(n + 1);
    if (name) {
      memcpy(name, t.lexeme + head, n);
      name[n] = '\0';
    }
    dep_scanner_next(s, out_last);
    return name;
  }
  if (t.kind != DEP_TK_IDENT && t.kind != DEP_TK_NUMBER) {
    *out_last = t;
    return NULL;
  }
  size_t cap = 64, n = t.len;
  char *buf = malloc(cap);
  if (!buf) {
    *out_last = t;
    return NULL;
  }
  if (n + 1 > cap) {
    cap = (n + 1) * 2;
    char *nb = realloc(buf, cap);
    if (!nb) {
      free(buf);
      *out_last = t;
      return NULL;
    }
    buf = nb;
  }
  memcpy(buf, t.lexeme, n);
  dep_tok_t next;
  for (;;) {
    dep_scanner_next(s, &next);
    if (next.kind != DEP_TK_IDENT || next.start != t.end)
      break;
    if (n + next.len + 1 > cap) {
      cap = (n + next.len + 1) * 2;
      char *nb = realloc(buf, cap);
      if (!nb) {
        free(buf);
        *out_last = next;
        return NULL;
      }
      buf = nb;
    }
    memcpy(buf + n, next.lexeme, next.len);
    n += next.len;
    t = next;
  }
  dep_tok_t tok = next;
  for (;;) {
    if (tok.kind == DEP_TK_DOT) {
      dep_tok_t id;
      dep_scanner_next(s, &id);
      if (id.kind != DEP_TK_IDENT && id.kind != DEP_TK_NUMBER) {
        free(buf);
        *out_last = id;
        return NULL;
      }
      if (n + 1 + id.len + 1 > cap) {
        cap = (n + 1 + id.len + 1) * 2;
        char *nb = realloc(buf, cap);
        if (!nb) {
          free(buf);
          *out_last = id;
          return NULL;
        }
        buf = nb;
      }
      buf[n++] = '.';
      memcpy(buf + n, id.lexeme, id.len);
      n += id.len;
      t = id;
      for (;;) {
        dep_scanner_next(s, &next);
        if (next.kind != DEP_TK_IDENT || next.start != t.end)
          break;
        if (n + next.len + 1 > cap) {
          cap = (n + next.len + 1) * 2;
          char *nb = realloc(buf, cap);
          if (!nb) {
            free(buf);
            *out_last = next;
            return NULL;
          }
          buf = nb;
        }
        memcpy(buf + n, next.lexeme, next.len);
        n += next.len;
        t = next;
      }
      tok = next;
    } else {
      *out_last = tok;
      break;
    }
  }
  buf[n] = '\0';
  return buf;
}

static const uint8_t dep_brace_class[256] = {
    ['\n'] = 1, [';'] = 2, ['"'] = 4, ['\''] = 4,
    ['{'] = 8,  ['}'] = 16,
};

static void dep_skip_brace_body(dep_scanner_t *s) {
  const char *src = s->src;
  size_t len = s->len;
  size_t pos = s->pos;
  int depth = 1;
#if defined(__AVX2__)
  const __m256i v256_nl = _mm256_set1_epi8('\n');
  const __m256i v256_semi = _mm256_set1_epi8(';');
  const __m256i v256_dq = _mm256_set1_epi8('"');
  const __m256i v256_sq = _mm256_set1_epi8('\'');
  const __m256i v256_lb = _mm256_set1_epi8('{');
  const __m256i v256_rb = _mm256_set1_epi8('}');
#endif
#if defined(__SSE2__)
  const __m128i v_nl = _mm_set1_epi8('\n');
  const __m128i v_semi = _mm_set1_epi8(';');
  const __m128i v_dq = _mm_set1_epi8('"');
  const __m128i v_sq = _mm_set1_epi8('\'');
  const __m128i v_lb = _mm_set1_epi8('{');
  const __m128i v_rb = _mm_set1_epi8('}');
#endif
  while (pos < len && depth > 0) {
    bool at_special = false;
#if defined(__AVX2__)
    while (pos + 32 <= len) {
      __m256i v = _mm256_loadu_si256((const __m256i *)(src + pos));
      __m256i m = _mm256_or_si256(
          _mm256_or_si256(_mm256_cmpeq_epi8(v, v256_semi),
                          _mm256_cmpeq_epi8(v, v256_dq)),
          _mm256_or_si256(
              _mm256_or_si256(_mm256_cmpeq_epi8(v, v256_sq),
                              _mm256_cmpeq_epi8(v, v256_lb)),
              _mm256_cmpeq_epi8(v, v256_rb)));
      unsigned mask = (unsigned)_mm256_movemask_epi8(m);
      unsigned nl_mask = (unsigned)_mm256_movemask_epi8(
          _mm256_cmpeq_epi8(v, v256_nl));
      if (mask) {
        unsigned offset = (unsigned)__builtin_ctz(mask);
        if (nl_mask && offset)
          s->line += __builtin_popcount(nl_mask & ((1u << offset) - 1u));
        pos += offset;
        at_special = true;
        break;
      }
      if (nl_mask)
        s->line += __builtin_popcount(nl_mask);
      pos += 32;
    }
#endif
#if defined(__SSE2__)
    if (!at_special) {
      while (pos + 16 <= len) {
        __m128i v = _mm_loadu_si128((const __m128i *)(src + pos));
        __m128i m = _mm_or_si128(
            _mm_or_si128(_mm_cmpeq_epi8(v, v_semi), _mm_cmpeq_epi8(v, v_dq)),
            _mm_or_si128(
                _mm_or_si128(_mm_cmpeq_epi8(v, v_sq), _mm_cmpeq_epi8(v, v_lb)),
                _mm_cmpeq_epi8(v, v_rb)));
        unsigned mask = (unsigned)_mm_movemask_epi8(m);
        unsigned nl_mask =
            (unsigned)_mm_movemask_epi8(_mm_cmpeq_epi8(v, v_nl));
        if (mask) {
          unsigned offset = (unsigned)__builtin_ctz(mask);
          if (nl_mask && offset)
            s->line += __builtin_popcount(nl_mask & ((1u << offset) - 1u));
          pos += offset;
          break;
        }
        if (nl_mask)
          s->line += __builtin_popcount(nl_mask);
        pos += 16;
      }
    }
#endif
    if (pos >= len)
      break;
    uint8_t kind = dep_brace_class[(unsigned char)src[pos]];
    if (!kind) {
      pos++;
      continue;
    }
    char c = src[pos];
    if (kind == 1) {
      s->line++;
      pos++;
      continue;
    }
    if (kind == 2) {
      if (pos + 1 < len && src[pos + 1] == '{') {
        pos += 2;
        while (pos + 1 < len && !(src[pos] == '}' && src[pos + 1] == ';')) {
          if (src[pos] == '\n')
            s->line++;
          pos++;
        }
        if (pos + 1 < len)
          pos += 2;
        continue;
      }
      const char *nl = memchr(src + pos, '\n', len - pos);
      pos = nl ? (size_t)(nl - src) : len;
      continue;
    }
    if (kind == 4) {
      char quote = c;
      if (pos + 2 < len && src[pos + 1] == quote && src[pos + 2] == quote) {
        pos += 3;
        while (pos + 2 < len &&
               !(src[pos] == quote && src[pos + 1] == quote &&
                 src[pos + 2] == quote)) {
          if (src[pos] == '\n')
            s->line++;
          pos++;
        }
        if (pos + 2 < len)
          pos += 3;
        continue;
      }
      pos++;
#if defined(__AVX2__)
      const __m256i v256_bs = _mm256_set1_epi8('\\');
      const __m256i v256_q = _mm256_set1_epi8(quote);
#endif
#if defined(__SSE2__)
      const __m128i v_bs = _mm_set1_epi8('\\');
      const __m128i v_q = _mm_set1_epi8(quote);
#endif
      while (pos < len) {
        bool str_special = false;
#if defined(__AVX2__)
        while (pos + 32 <= len) {
          __m256i v = _mm256_loadu_si256((const __m256i *)(src + pos));
          __m256i m = _mm256_or_si256(
              _mm256_cmpeq_epi8(v, v256_q),
              _mm256_or_si256(_mm256_cmpeq_epi8(v, v256_bs),
                              _mm256_cmpeq_epi8(v, v256_nl)));
          unsigned mask = (unsigned)_mm256_movemask_epi8(m);
          unsigned nl_mask = (unsigned)_mm256_movemask_epi8(
              _mm256_cmpeq_epi8(v, v256_nl));
          if (mask) {
            unsigned offset = (unsigned)__builtin_ctz(mask);
            if (nl_mask && offset)
              s->line +=
                  __builtin_popcount(nl_mask & ((1u << offset) - 1u));
            pos += offset;
            str_special = true;
            break;
          }
          if (nl_mask)
            s->line += __builtin_popcount(nl_mask);
          pos += 32;
        }
#endif
#if defined(__SSE2__)
        if (!str_special) {
          while (pos + 16 <= len) {
            __m128i v = _mm_loadu_si128((const __m128i *)(src + pos));
            __m128i m = _mm_or_si128(
                _mm_cmpeq_epi8(v, v_q),
                _mm_or_si128(_mm_cmpeq_epi8(v, v_bs),
                             _mm_cmpeq_epi8(v, v_nl)));
            unsigned mask = (unsigned)_mm_movemask_epi8(m);
            unsigned nl_mask =
                (unsigned)_mm_movemask_epi8(_mm_cmpeq_epi8(v, v_nl));
            if (mask) {
              unsigned offset = (unsigned)__builtin_ctz(mask);
              if (nl_mask && offset)
                s->line +=
                    __builtin_popcount(nl_mask & ((1u << offset) - 1u));
              pos += offset;
              break;
            }
            if (nl_mask)
              s->line += __builtin_popcount(nl_mask);
            pos += 16;
          }
        }
#endif
        if (pos >= len)
          break;
        char sc = src[pos];
        if (sc == quote) {
          pos++;
          break;
        }
        if (sc == '\\' && pos + 1 < len) {
          if (src[pos + 1] == '\n')
            s->line++;
          pos += 2;
          continue;
        }
        if (sc == '\n')
          s->line++;
        pos++;
      }
      continue;
    }
    if (c == '{') {
      depth++;
    } else {
      depth--;
      if (depth == 0) {
        pos++;
        break;
      }
    }
    pos++;
  }
  s->pos = pos;
}

/* A check must also diagnose missing imports in otherwise unused functions
 * and modules. Use the same path rules as source bundling. */
bool ny_check_relative_import(const char *file, const char *name) {
  if (!file || !name || (strncmp(name, "./", 2) && strncmp(name, "../", 3)))
    return true;
  char *base = dir_from_path(file);
  char *resolved = find_local_module_in_base(name, base);
  bool ok = resolved != NULL;
  if (!ok)
    NY_LOG_ERR("%s: module not found: %s\n", file, name);
  if (ok && !is_ny_file(name)) {
    char alt[4096];
    int n = snprintf(alt, sizeof(alt), "%s/%s/mod.ny", base ? base : ".", name);
    if (n > 0 && n < (int)sizeof(alt) && strcmp(resolved, alt) &&
        ny_access(alt, R_OK) == 0) {
      NY_LOG_ERR("%s: ambiguous import %s (%s and %s)\n", file, name, resolved, alt);
      ok = false;
    }
  }
  free(resolved);
  free(base);
  return ok;
}

static void scan_use_dependency(mod_list *list, size_t idx, const char *raw,
                                const char *base_dir, bool prefer_local) {
  bool dep_is_std = false;
  char *dep_path =
      resolve_module_path(raw, base_dir, prefer_local, &dep_is_std);
  if (!dep_path)
    return;
  if (!(list->skip_std && dep_is_std)) {
    char *mname = ny_bundle_module_name(raw, dep_path, dep_is_std);
    mod_list_add_ex(list, dep_path, mname, dep_is_std, -1);
    long dep_id = mod_list_find_index_by_path(list, dep_path);
    if (!dep_is_std)
      free(mname);
    if (dep_id >= 0)
      mod_entry_add_dep(&list->entries[idx], (size_t)dep_id);
  }
  free(dep_path);
}

static void dep_raw_skip_space(const char *src, size_t len, size_t *pos_ref,
                               int *line_ref) {
  size_t pos = *pos_ref;
  int line = *line_ref;
  while (pos < len) {
    char c = src[pos];
    if (c == ' ' || c == '\t' || c == '\r') {
      pos++;
      continue;
    }
    if (c == '\n') {
      line++;
      pos++;
      continue;
    }
    if (c == ';') {
      pos++;
      if (pos < len && src[pos] == '{') {
        pos++;
        while (pos + 1 < len) {
          if (src[pos] == '\n')
            line++;
          if (src[pos] == '}' && src[pos + 1] == ';') {
            pos += 2;
            break;
          }
          pos++;
        }
      } else {
        const char *nl = memchr(src + pos, '\n', len - pos);
        pos = nl ? (size_t)(nl - src) : len;
      }
      continue;
    }
    if (c == '#') {
      while (pos < len && src[pos] != '\n')
        pos++;
      continue;
    }
    break;
  }
  *pos_ref = pos;
  *line_ref = line;
}

static void dep_scan_directive(mod_list *list, size_t idx, dep_scanner_t *sp,
                               int kind, const char *base_dir, bool prefer_local,
                               dep_tok_t *out_tok, bool *has_out) {
  *has_out = false;
  if (kind == DEP_TK_MODULE) {
    dep_tok_t mod_tok;
    dep_scanner_next(sp, &mod_tok);
    char *module_name = NULL;
    dep_tok_t t = mod_tok;
    if (mod_tok.kind == DEP_TK_IDENT || mod_tok.kind == DEP_TK_NUMBER)
      module_name = dep_parse_use_name(sp, &mod_tok, &t);
    if (module_name && list->entries[idx].export_depth != 0) {
      int child_depth = list->entries[idx].export_depth > 0
                            ? list->entries[idx].export_depth - 1
                            : module_export_child_depth(module_name);
      if (t.kind == DEP_TK_LPAREN) {
        int paren_depth = 1;
        for (;;) {
          dep_scanner_next(sp, &t);
          if (t.kind == DEP_TK_EOF)
            break;
          if (t.kind == DEP_TK_LPAREN) {
            paren_depth++;
            continue;
          }
          if (t.kind == DEP_TK_RPAREN) {
            paren_depth--;
            if (paren_depth == 0) {
              dep_scanner_next(sp, &t);
              break;
            }
            continue;
          }
          if (paren_depth != 1 || t.kind != DEP_TK_IDENT)
            continue;
          if (!prefer_local && child_depth < 0)
            continue;
          if (child_depth == 1 &&
              !ny_std_child_module_exists(module_name, t.lexeme, t.len))
            continue;
          size_t mod_len = strlen(module_name);
          size_t leaf_len = t.len;
          size_t full_len = mod_len + 1 + leaf_len;
          char *child = malloc(full_len + 1);
          if (child) {
            memcpy(child, module_name, mod_len);
            child[mod_len] = '.';
            memcpy(child + mod_len + 1, t.lexeme, leaf_len);
            child[full_len] = '\0';
            add_module_dependency_ex(list, child, base_dir, prefer_local,
                                     child_depth);
            free(child);
          }
        }
      }
    }
    free(module_name);
    if (t.kind != DEP_TK_EOF) {
      *out_tok = t;
      *has_out = true;
    }
    return;
  }
  dep_tok_t mod_tok;
  dep_scanner_next(sp, &mod_tok);
  dep_tok_t t = mod_tok;
  if (mod_tok.kind == DEP_TK_IDENT || mod_tok.kind == DEP_TK_STRING) {
    dep_tok_t next_tok;
    char *raw = dep_parse_use_name(sp, &mod_tok, &next_tok);
    if (raw) {
      if (strcmp(raw, "core") == 0 && next_tok.kind == DEP_TK_IDENT &&
          next_tok.line == mod_tok.line) {
        dep_tok_t after_tail;
        char *tail = dep_parse_use_name(sp, &next_tok, &after_tail);
        if (tail && *tail) {
          size_t raw_len = strlen(raw);
          size_t full_len = raw_len + 1 + strlen(tail);
          char *full = malloc(full_len + 1);
          if (full) {
            memcpy(full, raw, raw_len);
            full[raw_len] = '.';
            memcpy(full + raw_len + 1, tail, strlen(tail) + 1);
            free(raw);
            raw = full;
            next_tok = after_tail;
          }
        }
        free(tail);
      }
      scan_use_dependency(list, idx, raw, base_dir, prefer_local);
      free(raw);
    }
    t = next_tok;
  }
  if (t.kind != DEP_TK_EOF) {
    *out_tok = t;
    *has_out = true;
  }
}

static void scan_dependencies_raw(mod_list *list, size_t idx, const char *txt,
                                  const char *base_dir, bool prefer_local) {
  dep_scanner_t s = {.src = txt, .len = strlen(txt), .pos = 0, .line = 1};
  const char *src = s.src;
  size_t len = s.len;
  size_t pos = 0;
  int line = 1;
  int paren_depth = 0;
  dep_tok_t pending;
  bool has_pending = false;
  while (has_pending || pos < len) {
    if (has_pending) {
      dep_tok_t t = pending;
      has_pending = false;
      if (t.kind == DEP_TK_EOF)
        break;
      if (t.kind == DEP_TK_LBRACE) {
        if (paren_depth == 0) {
          s.pos = pos;
          s.line = line;
          dep_skip_brace_body(&s);
          pos = s.pos;
          line = s.line;
        }
        continue;
      }
      if (t.kind == DEP_TK_LPAREN || t.kind == DEP_TK_LBRACK) {
        paren_depth++;
        continue;
      }
      if (t.kind == DEP_TK_RPAREN || t.kind == DEP_TK_RBRACK) {
        if (paren_depth > 0)
          paren_depth--;
        continue;
      }
      if (paren_depth == 0 &&
          (t.kind == DEP_TK_MODULE || t.kind == DEP_TK_USE)) {
        s.pos = pos;
        s.line = line;
        dep_scan_directive(list, idx, &s, t.kind, base_dir, prefer_local,
                           &pending, &has_pending);
        pos = s.pos;
        line = s.line;
      }
      continue;
    }
    dep_raw_skip_space(src, len, &pos, &line);
    if (pos >= len)
      break;
    char c = src[pos];
    if (c == '"' || c == '\'') {
      s.pos = pos;
      s.line = line;
      dep_scanner_skip_quoted(&s, c);
      pos = s.pos;
      line = s.line;
      continue;
    }
    if (c == '{') {
      if (paren_depth == 0) {
        s.pos = pos + 1;
        s.line = line;
        dep_skip_brace_body(&s);
        pos = s.pos;
        line = s.line;
      } else {
        pos++;
      }
      continue;
    }
    if (c == '(' || c == '[') {
      paren_depth++;
      pos++;
      continue;
    }
    if (c == ')' || c == ']') {
      if (paren_depth > 0)
        paren_depth--;
      pos++;
      continue;
    }
    if (paren_depth == 0 && (dep_is_ident_start(c) || (unsigned char)c >= 0x80)) {
      size_t start = pos;
      pos++;
      while (pos < len &&
             (dep_is_ident_char(src[pos]) ||
              (unsigned char)src[pos] >= 0x80))
        pos++;
      size_t wlen = pos - start;
      if ((wlen == 3 && memcmp(src + start, "use", 3) == 0) ||
          (wlen == 6 && memcmp(src + start, "module", 6) == 0)) {
        int kind = wlen == 3 ? DEP_TK_USE : DEP_TK_MODULE;
        s.pos = pos;
        s.line = line;
        dep_scan_directive(list, idx, &s, kind, base_dir, prefer_local,
                           &pending, &has_pending);
        pos = s.pos;
        line = s.line;
      }
      continue;
    }
    pos++;
  }
}

static void scan_dependencies(mod_list *list, size_t idx) {
  if (list->entries[idx].processed)
    return;
  bool fast_scan = ny_loader_scan_fast_enabled();
  if (ny_std_trace_enabled()) {
    fprintf(stderr, "STD_TRACE scan: %s\n", list->entries[idx].path);
  }
  /*
   * Compact: the Include-module flow below already names every module;
   * per-module scan lines doubled the report. Opt in via NYTRIX_LOG_SCAN.
   */
  if (ny_scan_log_enabled())
    NY_LOG_V2("Scanning dependencies for %s\n", list->entries[idx].path);
  list->entries[idx].processed = true;
  char *txt = fast_scan ? list->entries[idx].file_txt : NULL;
  if (!txt) {
    txt = ny_read_file(list->entries[idx].path);
    if (txt && fast_scan)
      list->entries[idx].file_txt = txt;
  }
  if (!txt) {
    NY_LOG_V2("Failed to read file: %s\n", list->entries[idx].path);
    return;
  }

  char *base_dir = dir_from_path(list->entries[idx].path);
  bool prefer_local =
      (list->entries[idx].features & NY_MODULE_FEATURE_STDLIB) == 0;

  if (fast_scan) {
    scan_dependencies_raw(list, idx, txt, base_dir, prefer_local);
    free(base_dir);
    return;
  }

  lexer_t lx;
  lexer_init(&lx, txt, list->entries[idx].path);
  lx.intern_identifiers = false;
  int depth = 0;
  for (;;) {
    token_t t = lexer_next(&lx);
    if (t.kind == NY_T_EOF)
      break;

  process_tok:
    if (t.kind == NY_T_LBRACE && depth == 0 && fast_scan) {
      ny_lexer_skip_brace_body(&lx);
      continue;
    }
    if (t.kind == NY_T_LBRACE || t.kind == NY_T_LPAREN ||
        t.kind == NY_T_LBRACK) {
      depth++;
    } else if (t.kind == NY_T_RBRACE || t.kind == NY_T_RPAREN ||
               t.kind == NY_T_RBRACK) {
      if (depth > 0)
        depth--;
    } else if (depth == 0) {
      if (t.kind == NY_T_MODULE) {
        token_t mod_tok = lexer_next(&lx);
        char *module_name = NULL;
        if (mod_tok.kind == NY_T_IDENT || mod_tok.kind == NY_T_NUMBER)
          module_name = parse_use_name(&lx, &mod_tok, &t);
        else
          t = mod_tok;
        if (module_name && list->entries[idx].export_depth != 0) {
          int child_export_depth = list->entries[idx].export_depth > 0
                                       ? list->entries[idx].export_depth - 1
                                       : module_export_child_depth(module_name);
          scan_module_export_dependencies(list, module_name, &lx, &t, base_dir,
                                          prefer_local, child_export_depth);
        }
        free(module_name);
        if (t.kind != NY_T_EOF)
          goto process_tok;
      } else if (t.kind == NY_T_USE) {
        token_t mod_tok = lexer_next(&lx);
        if (mod_tok.kind == NY_T_IDENT || mod_tok.kind == NY_T_STRING) {
          token_t next_tok;
          char *raw = parse_use_name(&lx, &mod_tok, &next_tok);
          if (raw) {
            if (strcmp(raw, "core") == 0 && next_tok.kind == NY_T_IDENT &&
                next_tok.line == mod_tok.line) {
              token_t after_tail = next_tok;
              char *tail = parse_use_name(&lx, &next_tok, &after_tail);
              if (tail && *tail) {
                size_t full_len = strlen(raw) + 1 + strlen(tail);
                char *full = malloc(full_len + 1);
                if (full) {
                  snprintf(full, full_len + 1, "%s.%s", raw, tail);
                  free(raw);
                  raw = full;
                  next_tok = after_tail;
                }
              }
              free(tail);
            }
            bool dep_is_std = false;
            char *dep_path =
                resolve_module_path(raw, base_dir, prefer_local, &dep_is_std);
            if (dep_path) {
              if (!(list->skip_std && dep_is_std)) {
                char *mname = ny_bundle_module_name(raw, dep_path, dep_is_std);
                mod_list_add_ex(list, dep_path, mname, dep_is_std, -1);
                long dep_id = mod_list_find_index_by_path(list, dep_path);
                if (!dep_is_std)
                  free(mname);
                if (dep_id >= 0)
                  mod_entry_add_dep(&list->entries[idx], (size_t)dep_id);
              }
              free(dep_path);
            }
            free(raw);
          }
          t = next_tok;
          if (t.kind != NY_T_EOF)
            goto process_tok;
        }
      }
    }
  }

  free(base_dir);
  if (!fast_scan)
    free(txt);
}

char *ny_build_std_source_ex(const char **modules, size_t module_count,
                             std_mode_t mode, int verbose,
                             const char *entry_path, bool append_module_uses) {
  static const char *const mode_names[] = {[STD_MODE_DEFAULT] = "default",
                                           [STD_MODE_NONE] = "none",
                                           [STD_MODE_FULL] = "full",
                                           [STD_MODE_MINIMAL] = "minimal",
                                           [STD_MODE_BC] = "bytecode"};
  const char *mode_name =
      (unsigned)mode < sizeof(mode_names) / sizeof(mode_names[0]) &&
              mode_names[mode]
          ? mode_names[mode]
          : "unknown";
  NY_LOG_V1("Standard library: mode=%s explicit_modules=%zu\n", mode_name,
            module_count);
  if (mode == STD_MODE_NONE && module_count == 0)
    return NULL;
  ny_std_init_modules();
  char *prebuilt_src = NULL;
  if (ny_std_find_module_by_name("core.mod") < 0) {
    const char *prebuilt = getenv("NYTRIX_STD_PREBUILT");
    if (prebuilt && ny_access(prebuilt, R_OK) == 0) {
      if (verbose)
        NY_LOG_V2("Using prebuilt standard library: %s\n", prebuilt);
      prebuilt_src = ny_read_file(prebuilt);
    }
  }
  mod_list mods = {0};
  mods.skip_std = (mode == STD_MODE_NONE);
  char *entry_dir = entry_path ? dir_from_path(entry_path) : NULL;
  const char **seed_modules = modules;
  size_t seed_count = module_count;
  if (mode == STD_MODE_FULL) {
    for (size_t i = 0; i < ny_std_mods_len; ++i) {
      mod_list_add(&mods, ny_std_mods[i].path, ny_std_mods[i].name, true);
    }
  } else {
    if (seed_count == 0 && mode != STD_MODE_NONE) {
      int core_idx = ny_std_find_module_by_name("core");
      if (core_idx >= 0) {
        mod_list_add(&mods, ny_std_mods[core_idx].path,
                     ny_std_mods[core_idx].name, true);
      } else {

        for (size_t j = 0; j < ny_std_mods_len; ++j) {
          mod_list_add(&mods, ny_std_mods[j].path, ny_std_mods[j].name, true);
        }
      }
    }
  }
  for (size_t i = 0; i < seed_count; ++i) {
    const char *raw = seed_modules[i];
    const char *name = strip_core_prefix(raw);
    if (strcmp(name, "core") == 0) {
      add_bare_core_modules(&mods);
      continue;
    }
    bool is_std = false;
    char *path =
        resolve_module_path(raw, entry_dir ? entry_dir : ".", true, &is_std);
    if (path) {
      char *mname = ny_bundle_module_name(raw, path, is_std);
      mod_list_add(&mods, path, mname, is_std);
      if (!is_std)
        free(mname);
      free(path);
      continue;
    }
    if (is_package_name(name)) {
      for (size_t k = 0; k < ny_std_mods_len; ++k) {
        if (strcmp(ny_std_mods[k].package, name) == 0) {
          mod_list_add(&mods, ny_std_mods[k].path, ny_std_mods[k].name, true);
        }
      }
      continue;
    }
    if (verbose)
      NY_LOG_ERR("Module not found: %s\n", raw);
  }
  bool changed = true;
  while (changed) {
    changed = false;
    size_t current_len = mods.len;
    for (size_t i = 0; i < current_len; ++i) {
      if (mods.entries[i].processed)
        continue;
      scan_dependencies(&mods, i);
      if (mods.len > current_len)
        changed = true;
    }
  }
  if (!ny_loader_scan_fast_enabled()) {
    for (size_t i = 0; i < mods.len; ++i) {
      if (mods.entries[i].processed)
        continue;
      scan_dependencies(&mods, i);
    }
  }
  mod_list_sort_for_bundle(&mods);
  if (entry_path) {
    char canonical[4096];
    const char *entry_canonical =
        ny_realpath(entry_path, canonical) ? canonical : entry_path;
    for (size_t i = 0; i < mods.len; ++i) {
      if (mods.entries[i].canonical_path &&
          strcmp(mods.entries[i].canonical_path, entry_canonical) == 0)
        mods.entries[i].skip_entry = true;
    }
  }
  if (mods.len == 0 && !prebuilt_src) {
    free(entry_dir);
    if (mods.path_ht)
      free((void *)mods.path_ht);
    if (mods.path_idx_ht)
      free((void *)mods.path_idx_ht);
    if (mods.entries)
      free(mods.entries);
    return NULL;
  }
#ifndef _WIN32
  if (mods.len > 0) {
    int threads = ny_std_load_threads(mods.len);
    if (threads > 1) {
      bundle_ctx ctx = {.entries = mods.entries,
                        .count = mods.len,
                        .next = 0,
                        .append_module_uses = append_module_uses};
      pthread_mutex_init(&ctx.mu, NULL);
      if ((size_t)threads > mods.len)
        threads = (int)mods.len;
      pthread_t *tids = ny_loader_xmalloc(sizeof(pthread_t) * (size_t)threads);
      int created = 0;
      for (int i = 0; i < threads; i++) {
        if (pthread_create(&tids[i], NULL, ny_std_source_worker, &ctx) == 0) {
          created++;
        } else {
          NY_LOG_WARN("Failed to spawn std bundler thread; falling back.\n");
          break;
        }
      }
      for (int i = 0; i < created; i++) {
        pthread_join(tids[i], NULL);
      }
      pthread_mutex_destroy(&ctx.mu);
      free(tids);
      if (created == 0) {
        for (size_t i = 0; i < mods.len; ++i) {
          if (mods.entries[i].skip_entry)
            continue;
          if (!mods.entries[i].bundle_txt) {
            mods.entries[i].bundle_txt = ny_build_module_chunk(
                mods.entries[i].path, mods.entries[i].name,
                &mods.entries[i].bundle_len, append_module_uses);
          }
        }
      }
    } else {
      for (size_t i = 0; i < mods.len; ++i) {
        if (mods.entries[i].skip_entry)
          continue;
        if (!mods.entries[i].bundle_txt) {
          mods.entries[i].bundle_txt = ny_build_module_chunk(
              mods.entries[i].path, mods.entries[i].name,
              &mods.entries[i].bundle_len, append_module_uses);
        }
      }
    }
  }
#else
  for (size_t i = 0; i < mods.len; ++i) {
    if (mods.entries[i].skip_entry)
      continue;
    if (!mods.entries[i].bundle_txt) {
      mods.entries[i].bundle_txt = ny_build_module_chunk(
          mods.entries[i].path, mods.entries[i].name,
          &mods.entries[i].bundle_len, append_module_uses);
    }
  }
#endif
  size_t total = 0, cap = 4096;
  if (prebuilt_src)
    cap += strlen(prebuilt_src);
  char *bundle = malloc(cap);
  if (!bundle)
    return NULL;
  bundle[0] = '\0';
  if (prebuilt_src) {
    total = strlen(prebuilt_src);
    memmove(bundle, prebuilt_src, total + 1);
    free(prebuilt_src);
  }
  size_t included_modules = 0;
  /*
   * Compact module flow: collect names and print one wrapped line instead
   * of one line per module (wide, not tall). Paths drop under NYTRIX_LOG_SCAN.
   */
  char *mod_flow = verbose ? malloc(1 << 15) : NULL;
  size_t mod_flow_len = 0;
  if (mod_flow)
    mod_flow[0] = '\0';
  for (size_t i = 0; i < mods.len; ++i) {
    if (mods.entries[i].skip_entry)
      continue;
    included_modules++;
    ny_dbg_register_module_prefix(mods.entries[i].name);
    if (verbose && mod_flow &&
        mod_flow_len + strlen(mods.entries[i].name) + 2 < (1 << 15)) {
      if (mod_flow_len)
        mod_flow[mod_flow_len++] = ' ';
      size_t nl = strlen(mods.entries[i].name);
      memcpy(mod_flow + mod_flow_len, mods.entries[i].name, nl);
      mod_flow_len += nl;
      mod_flow[mod_flow_len] = '\0';
    }
    char *chunk = mods.entries[i].bundle_txt;
    if (chunk) {
      append_text(&bundle, &total, &cap, chunk);
      free(chunk);
      mods.entries[i].bundle_txt = NULL;
    }
  }
  if (verbose && mod_flow) {
    if (mod_flow_len) {
      fprintf(stderr, "› Modules (%zu): ", included_modules);
      size_t off = 0, col = 16;
      while (off < mod_flow_len) {
        char *sp = strchr(mod_flow + off, ' ');
        size_t tok = sp ? (size_t)(sp - (mod_flow + off)) : mod_flow_len - off;
        if (col + tok + 1 > 98) {
          fprintf(stderr, "\n  ");
          col = 2;
        }
        fprintf(stderr, "%.*s ", (int)tok, mod_flow + off);
        col += tok + 1;
        off += tok + (sp ? 1 : 0);
      }
      fputc('\n', stderr);
    }
    free(mod_flow);
  }

  for (size_t i = 0; i < mods.len; ++i) {
    free(mods.entries[i].path);
    free(mods.entries[i].canonical_path);
    free(mods.entries[i].name);
    free(mods.entries[i].deps);
    free(mods.entries[i].file_txt);
    if (mods.entries[i].bundle_txt)
      free(mods.entries[i].bundle_txt);
  }
  if (mods.entries)
    free(mods.entries);
  if (mods.path_ht)
    free((void *)mods.path_ht);
  if (mods.path_idx_ht)
    free((void *)mods.path_idx_ht);
  NY_LOG_V1("Standard library ready: modules=%zu source_bytes=%zu\n",
            included_modules, total);
  free(entry_dir);
  return bundle;
}

char *ny_build_std_source(const char **modules, size_t module_count,
                          std_mode_t mode, int verbose,
                          const char *entry_path) {
  return ny_build_std_source_ex(modules, module_count, mode, verbose,
                                entry_path, true);
}

static const char *std_symbol_qname(arena_t *arena, const char *pkg,
                                    const char *name) {
  if (!pkg || !*pkg || !name || !*name)
    return name;
  size_t pkg_len = strlen(pkg);
  if (strncmp(name, pkg, pkg_len) == 0 && name[pkg_len] == '.')
    return name;
  size_t len = pkg_len + 1 + strlen(name) + 1;
  char *out = arena_alloc(arena, len);
  snprintf(out, len, "%s.%s", pkg, name);
  return out;
}

static void append_c_symbol(stmt_t *s, const char *pkg, char **hdr, size_t *len,
                            size_t *capv, arena_t *scratch) {
  if (!s)
    return;
  if (s->kind == NY_S_FUNC) {
    const char *name = s->as.fn.name;
    if (name[0] == '_' && name[1] != '_')
      return;
    const char *qname = std_symbol_qname(scratch, pkg, name);
    char buf[512];
    snprintf(buf, sizeof(buf), "    {\"%s\", \"%s\"},", qname, pkg);
    append_text(hdr, len, capv, buf);
    return;
  }
  if (s->kind == NY_S_VAR) {
    for (size_t i = 0; i < s->as.var.names.len; ++i) {
      const char *name = s->as.var.names.data[i];
      if (name[0] == '_' && name[1] != '_')
        continue;
      const char *qname = std_symbol_qname(scratch, pkg, name);
      char buf[512];
      snprintf(buf, sizeof(buf), "    {\"%s\", \"%s\"},", qname, pkg);
      append_text(hdr, len, capv, buf);
    }
    return;
  }
  if (s->kind == NY_S_MODULE) {
    const char *mod_pkg = s->as.module.name;
    for (size_t i = 0; i < s->as.module.body.len; ++i) {
      append_c_symbol(s->as.module.body.data[i], mod_pkg, hdr, len, capv,
                      scratch);
    }
  }
}

char *ny_std_generate_c_symbols_header(std_mode_t mode) {
  char *bundle = ny_build_std_source_ex(NULL, 0, mode, 0, NULL, false);
  if (!bundle)
    return NULL;
  parser_t parser;
  parser_init(&parser, bundle, "<std>");
  program_t prog = parse_program(&parser);
  size_t total = 0, cap = 8192;
  char *header = malloc(cap);
  if (!header) {
    free(bundle);
    return NULL;
  }
  header[0] = '\0';
  append_text(&header, &total, &cap, "#pragma once");
  append_text(&header, &total, &cap,
              "typedef struct { const char *sym; const char *mod; } "
              "nt_std_symbol;");
  append_text(&header, &total, &cap,
              "static const nt_std_symbol nt_std_symbols[] = {");
  for (size_t i = 0; i < prog.body.len; ++i) {
    append_c_symbol(prog.body.data[i], "core", &header, &total, &cap,
                    parser.arena);
  }
  append_text(&header, &total, &cap, "    {0, 0}");
  append_text(&header, &total, &cap, "};");

  program_free(&prog, parser.arena);
  free(bundle);
  return header;
}
