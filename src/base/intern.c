/*
 * Global string interner: deduplicates short-lived C strings into
 * pointer-comparable, long-lived atoms used across parser and codegen.
 */
#include "base/intern.h"
#include "base/util.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define NY_INTERN_MAP_CAP_INIT 65536
#define NY_INTERN_PTR_CACHE_SLOTS 8192
#define NY_INTERN_PTR_MAP_CAP_INIT 65536
#define NY_INTERN_ARENA_BLOCK_SIZE (256u * 1024u)
#define NY_INTERN_MAP_HASH_MASK 0xffffffff00000000ULL

typedef struct {
  const char *str;
  size_t len;
  uint64_t hash;
} ny_intern_entry;

typedef struct ny_intern_arena_block {
  struct ny_intern_arena_block *next;
  size_t used;
  size_t cap;
  uint64_t data[];
} ny_intern_arena_block;

typedef struct {
  const char *str;
  ny_sym_id id;
  uint32_t len; /* UINT32_MAX means unknown/embedded-NUL/oversized */
} ny_intern_ptr_cache_entry;

static ny_intern_entry *g_intern_table = NULL;
static size_t g_intern_count = 0;
static size_t g_intern_cap = 0;

static uint64_t *g_intern_map = NULL;
static size_t g_intern_map_cap = 0;
static ny_intern_arena_block *g_intern_arena = NULL;
static uintptr_t g_intern_arena_min = UINTPTR_MAX;
static uintptr_t g_intern_arena_max = 0;
static ny_intern_ptr_cache_entry g_intern_ptr_cache[NY_INTERN_PTR_CACHE_SLOTS];
static const char **g_intern_ptr_map = NULL;
static size_t g_intern_ptr_map_cap = 0;
static size_t g_intern_ptr_map_len = 0;
/*
 * True while every interned pointer is present in g_intern_ptr_map.  Then a
 * map miss is a definitive "not interned"; the O(n) table scan in
 * ny_intern_contains_ptr is only needed after an index allocation failure.
 * (Without this flag every negative lookup scanned the whole table, which was
 * ~40% of a trivial compile.)
 */
static bool g_intern_ptr_map_complete = false;

static char *ny_intern_arena_alloc(size_t len) {
  size_t dup_bytes = 0;
  if (!ny_size_add_ok(len, 1, &dup_bytes))
    return NULL;
  size_t alloc_bytes = 0;
  if (!ny_size_add_ok(dup_bytes, 7u, &alloc_bytes))
    return NULL;
  alloc_bytes &= ~(size_t)7u;

  ny_intern_arena_block *head = g_intern_arena;
  if (head && head->cap - head->used >= alloc_bytes) {
    char *p = (char *)head->data + head->used;
    head->used += alloc_bytes;
    return p;
  }

  bool oversized = alloc_bytes > (NY_INTERN_ARENA_BLOCK_SIZE / 2u);
  size_t block_cap = oversized ? alloc_bytes : NY_INTERN_ARENA_BLOCK_SIZE;
  size_t total_bytes = 0;
  if (!ny_size_add_ok(sizeof(ny_intern_arena_block), block_cap, &total_bytes))
    return NULL;
  ny_intern_arena_block *blk = malloc(total_bytes);
  if (!blk)
    return NULL;
  blk->used = alloc_bytes;
  blk->cap = block_cap;
  if (oversized && head) {
    blk->next = head->next;
    head->next = blk;
  } else {
    blk->next = head;
    g_intern_arena = blk;
  }
  uintptr_t lo = (uintptr_t)blk->data;
  uintptr_t hi = lo + block_cap;
  if (lo < g_intern_arena_min)
    g_intern_arena_min = lo;
  if (hi > g_intern_arena_max)
    g_intern_arena_max = hi;
  return (char *)blk->data;
}

static size_t ny_intern_ptr_slot_hash(const char *ptr) {
  uintptr_t x = (uintptr_t)ptr;
  x >>= 3;
  x ^= x >> 33;
  x *= (uintptr_t)0xff51afd7ed558ccdULL;
  x ^= x >> 33;
  return (size_t)x;
}

static void ny_intern_ptr_map_resize(size_t new_cap) {
  if (new_cap == 0)
    return;
  size_t bytes = 0;
  if (!ny_size_mul_ok(new_cap, sizeof(const char *), &bytes))
    return;
  const char **old_map = g_intern_ptr_map;
  size_t old_cap = g_intern_ptr_map_cap;
  const char **new_map = calloc(1, bytes);
  if (!new_map)
    return;
  size_t mask = new_cap - 1;
  size_t new_len = 0;
  for (size_t i = 0; i < old_cap; ++i) {
    const char *ptr = old_map[i];
    if (!ptr)
      continue;
    size_t idx = ny_intern_ptr_slot_hash(ptr) & mask;
    while (new_map[idx])
      idx = (idx + 1) & mask;
    new_map[idx] = ptr;
    new_len++;
  }
  free(old_map);
  g_intern_ptr_map = new_map;
  g_intern_ptr_map_cap = new_cap;
  g_intern_ptr_map_len = new_len;
}

static void ny_intern_ptr_map_put(const char *ptr) {
  if (!ptr)
    return;
  if (__builtin_expect(!g_intern_ptr_map, 0)) {
    g_intern_ptr_map_cap = NY_INTERN_PTR_MAP_CAP_INIT;
    g_intern_ptr_map = calloc(g_intern_ptr_map_cap, sizeof(const char *));
    g_intern_ptr_map_len = 0;
    g_intern_ptr_map_complete = false;
    if (!g_intern_ptr_map) {
      g_intern_ptr_map_cap = 0;
      return;
    }
  } else {
    size_t threshold = (g_intern_ptr_map_cap >> 1) +
                       (g_intern_ptr_map_cap >> 3) +
                       (g_intern_ptr_map_cap >> 4);
    if (__builtin_expect(g_intern_ptr_map_len >= threshold, 0)) {
      if (g_intern_ptr_map_cap <= SIZE_MAX / 2)
        ny_intern_ptr_map_resize(g_intern_ptr_map_cap * 2);
    }
  }
  const char **map = g_intern_ptr_map;
  size_t cap = g_intern_ptr_map_cap;
  size_t mask = cap - 1;
  size_t idx = ny_intern_ptr_slot_hash(ptr) & mask;
  for (size_t probes = 0; probes < cap; ++probes) {
    const char *cur = map[idx];
    if (!cur) {
      map[idx] = ptr;
      g_intern_ptr_map_len++;
      return;
    }
    if (cur == ptr)
      return;
    idx = (idx + 1) & mask;
  }
  /*
   * The map is an index; exact membership remains recoverable by table scan.
   */
  g_intern_ptr_map_complete = false;
}

void ny_intern_init(void) {
  if (g_intern_table)
    return;
  const size_t initial_cap = 32768;
  ny_intern_entry *table = malloc(initial_cap * sizeof(*table));
  if (!table)
    return;
  uint64_t *map = calloc(NY_INTERN_MAP_CAP_INIT, sizeof(*map));
  if (!map) {
    free(table);
    return;
  }

  g_intern_cap = initial_cap;
  g_intern_table = table;
  g_intern_map_cap = NY_INTERN_MAP_CAP_INIT;
  g_intern_map = map;
  g_intern_table[0] = (ny_intern_entry){.str = "", .len = 0, .hash = 0};
  g_intern_count = 1;

  g_intern_ptr_map_cap = NY_INTERN_PTR_MAP_CAP_INIT;
  g_intern_ptr_map = calloc(g_intern_ptr_map_cap, sizeof(const char *));
  g_intern_ptr_map_len = 0;
  if (g_intern_ptr_map) {
    g_intern_ptr_map_complete = true;
    ny_intern_ptr_map_put(g_intern_table[0].str);
  } else {
    /*
     * The pointer index is optional; lookups fall back to the table scan.
     */
    g_intern_ptr_map_cap = 0;
  }
}

static inline bool ny_intern_bytes_eq(const char *a, const char *b,
                                      size_t len) {
  if (len < 4) {
    if (len == 0)
      return true;
    return a[0] == b[0] && a[len >> 1] == b[len >> 1] &&
           a[len - 1] == b[len - 1];
  }
  if (len < 8) {
    uint32_t a0, b0, a1, b1;
    memcpy(&a0, a, 4);
    memcpy(&b0, b, 4);
    memcpy(&a1, a + len - 4, 4);
    memcpy(&b1, b + len - 4, 4);
    return ((a0 ^ b0) | (a1 ^ b1)) == 0;
  }
  uint64_t a0, b0, a1, b1;
  memcpy(&a0, a, 8);
  memcpy(&b0, b, 8);
  memcpy(&a1, a + len - 8, 8);
  memcpy(&b1, b + len - 8, 8);
  if (((a0 ^ b0) | (a1 ^ b1)) != 0)
    return false;
  if (len <= 16)
    return true;
  size_t off = 8;
  size_t end = len - 8;
  while (off < end) {
    memcpy(&a0, a + off, 8);
    memcpy(&b0, b + off, 8);
    if (a0 != b0)
      return false;
    off += 8;
  }
  return true;
}

static __attribute__((noinline)) ny_sym_id
ny_intern_str_hashed_slow(const char *str, size_t len, uint64_t hash,
                          size_t idx) {
  if (g_intern_count >= g_intern_cap) {
    if (g_intern_cap > SIZE_MAX / 2)
      return 0;
    size_t new_cap = g_intern_cap * 2;
    size_t table_bytes = 0;
    if (!ny_size_mul_ok(new_cap, sizeof(ny_intern_entry), &table_bytes))
      return 0;
    ny_intern_entry *grown = realloc(g_intern_table, table_bytes);
    if (!grown)
      return 0;
    g_intern_table = grown;
    g_intern_cap = new_cap;
  }

  if (len == SIZE_MAX || g_intern_count > UINT32_MAX - 1)
    return 0;
  char *dup = ny_intern_arena_alloc(len);
  if (!dup)
    return 0;
  memcpy(dup, str, len);
  dup[len] = '\0';

  uint32_t new_id = (uint32_t)g_intern_count++;
  g_intern_table[new_id].str = dup;
  g_intern_table[new_id].len = len;
  g_intern_table[new_id].hash = hash;
  uint32_t cached_len =
      (len < UINT32_MAX && memchr(dup, '\0', len) == NULL) ? (uint32_t)len
                                                           : UINT32_MAX;
  g_intern_ptr_cache[(((uintptr_t)dup) >> 3) &
                     (NY_INTERN_PTR_CACHE_SLOTS - 1u)] =
      (ny_intern_ptr_cache_entry){.str = dup, .id = new_id, .len = cached_len};
  ny_intern_ptr_map_put(dup);

  g_intern_map[idx] = (hash & NY_INTERN_MAP_HASH_MASK) | (uint64_t)new_id;

  if (g_intern_count >= g_intern_map_cap / 2) {
    if (g_intern_map_cap > SIZE_MAX / 2)
      return new_id;
    size_t new_map_cap = g_intern_map_cap * 2;
    size_t map_bytes = 0;
    if (!ny_size_mul_ok(new_map_cap, sizeof(uint64_t), &map_bytes))
      return new_id;
    uint64_t *new_map = calloc(1, map_bytes);
    if (!new_map)
      return new_id;
    size_t new_mask = new_map_cap - 1;
    const ny_intern_entry *table = g_intern_table;
    size_t count = g_intern_count;
    for (size_t i = 1; i < count; ++i) {
      uint64_t h = table[i].hash;
      size_t ni = h & new_mask;
      while (new_map[ni] != 0) {
        ni = (ni + 1) & new_mask;
      }
      new_map[ni] = (h & NY_INTERN_MAP_HASH_MASK) | (uint64_t)i;
    }
    free(g_intern_map);
    g_intern_map = new_map;
    g_intern_map_cap = new_map_cap;
  }

  return new_id;
}

ny_sym_id ny_intern_str_hashed(const char *str, size_t len, uint64_t hash) {
  if (__builtin_expect(!str || len == 0, 0))
    return 0;
  ny_intern_entry *table = g_intern_table;
  if (__builtin_expect(!table, 0)) {
    ny_intern_init();
    table = g_intern_table;
    if (!table || !g_intern_map)
      return 0;
  }
  const uint64_t *map = g_intern_map;
  size_t mask = g_intern_map_cap - 1;
  uint64_t hash_hi = hash & NY_INTERN_MAP_HASH_MASK;
  size_t idx = hash & mask;
  for (;;) {
    uint64_t slot = map[idx];
    if (!slot)
      break;
    if ((slot & NY_INTERN_MAP_HASH_MASK) == hash_hi) {
      uint32_t entry_id = (uint32_t)slot;
      const ny_intern_entry *e = &table[entry_id];
      if (e->hash == hash && e->len == len &&
          (e->str == str || ny_intern_bytes_eq(e->str, str, len)))
        return entry_id;
    }
    idx = (idx + 1) & mask;
  }
  return ny_intern_str_hashed_slow(str, len, hash, idx);
}

ny_sym_id ny_intern_str(const char *str, size_t len) {
  if (__builtin_expect(!str || len == 0, 0))
    return 0;
  size_t slot = (((uintptr_t)str) >> 3) & (NY_INTERN_PTR_CACHE_SLOTS - 1u);
  const ny_intern_ptr_cache_entry *ce = &g_intern_ptr_cache[slot];
  if (ce->str == str && ce->id != 0 && ce->len != UINT32_MAX &&
      (size_t)ce->len == len)
    return ce->id;
  return ny_intern_str_hashed(str, len, ny_hash64(str, len));
}

ny_sym_id ny_intern_cstr(const char *str) {
  if (__builtin_expect(!str || !str[0], 0))
    return 0;
  size_t slot = (((uintptr_t)str) >> 3) & (NY_INTERN_PTR_CACHE_SLOTS - 1u);
  const ny_intern_ptr_cache_entry *ce = &g_intern_ptr_cache[slot];
  if (ce->str == str && ce->id != 0 && ce->len != UINT32_MAX)
    return ce->id;
  size_t len = strlen(str);
  ny_sym_id id = ny_intern_str_hashed(str, len, ny_hash64(str, len));
  if (id != 0 && g_intern_table && g_intern_table[id].str == str &&
      len < UINT32_MAX) {
    g_intern_ptr_cache[slot] =
        (ny_intern_ptr_cache_entry){.str = str, .id = id, .len = (uint32_t)len};
  }
  return id;
}

const char *ny_intern_get(ny_sym_id id) {
  if (id >= g_intern_count)
    return "";
  return g_intern_table[id].str;
}

bool ny_intern_contains_ptr(const char *str) {
  if (!str || !g_intern_table)
    return false;
  if (str == g_intern_table[0].str)
    return true;
  uintptr_t addr = (uintptr_t)str;
  if ((addr & 7u) != 0 || addr < g_intern_arena_min ||
      addr >= g_intern_arena_max)
    return false;
  size_t slot = (addr >> 3) & (NY_INTERN_PTR_CACHE_SLOTS - 1u);
  if (g_intern_ptr_cache[slot].str == str)
    return true;
  const char **map = g_intern_ptr_map;
  size_t cap = g_intern_ptr_map_cap;
  if (map && cap != 0) {
    size_t mask = cap - 1;
    size_t idx = ny_intern_ptr_slot_hash(str) & mask;
    for (size_t probes = 0; probes < cap; ++probes) {
      const char *cur = map[idx];
      if (!cur)
        break;
      if (cur == str) {
        g_intern_ptr_cache[slot] =
            (ny_intern_ptr_cache_entry){.str = str, .id = 0, .len = UINT32_MAX};
        return true;
      }
      idx = (idx + 1) & mask;
    }
  }
  if (g_intern_ptr_map_complete)
    return false;
  /*
   * Preserve exact answers if the optional pointer index could not grow.
   */
  const ny_intern_entry *table = g_intern_table;
  size_t count = g_intern_count;
  for (size_t i = 1; i < count; ++i) {
    if (table[i].str == str) {
      g_intern_ptr_cache[slot] = (ny_intern_ptr_cache_entry){
          .str = str, .id = (ny_sym_id)i, .len = UINT32_MAX};
      return true;
    }
  }
  return false;
}

void ny_intern_cleanup_full(void) {
  if (!g_intern_table)
    return;
  ny_intern_arena_block *blk = g_intern_arena;
  while (blk) {
    ny_intern_arena_block *next = blk->next;
    free(blk);
    blk = next;
  }
  g_intern_arena = NULL;
  g_intern_arena_min = UINTPTR_MAX;
  g_intern_arena_max = 0;

  free(g_intern_table);
  g_intern_table = NULL;

  free(g_intern_map);
  g_intern_map = NULL;
  free(g_intern_ptr_map);
  g_intern_ptr_map = NULL;
  g_intern_ptr_map_complete = false;
  memset(g_intern_ptr_cache, 0, sizeof(g_intern_ptr_cache));

  g_intern_count = 0;
  g_intern_cap = 0;
  g_intern_map_cap = 0;
  g_intern_ptr_map_cap = 0;
  g_intern_ptr_map_len = 0;
}

static bool g_intern_atexit_mode = false;

void ny_intern_set_atexit_mode(void) { g_intern_atexit_mode = true; }

void ny_intern_cleanup(void) {
  if (!g_intern_table)
    return;
  /*
   * When called from atexit(), heap metadata may already be corrupted by an
   * unrelated allocation bug.  Skip the cleanup entirely — the OS reclaims
   * all process memory on exit.  Only perform the full cleanup when called
   * explicitly during normal shutdown.
   */
  if (g_intern_atexit_mode)
    return;
  ny_intern_cleanup_full();
}
