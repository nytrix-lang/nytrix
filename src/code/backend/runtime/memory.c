/*
 * Memory runtime: allocator, deallocator, realloc, zero-init, and
 * heap management primitives with ownership and GC integration hooks.
 */
#include "code/backend/runtime/shared.h"
void rt_str_forget_pointer(int64_t v);
extern _Thread_local bool rt_str_forget_not_interned;
#include <inttypes.h>
#include <math.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

extern int64_t rt_copy_mem(int64_t dst, int64_t src, int64_t n);

/*
 * The float wrapper is defined before the general indexed store below.
 */
int64_t rt_store32_idx(int64_t addr, int64_t idx, int64_t val);

int g_rt_zero_init = 1; /* default: always zero (current behavior) */
static int g_rt_zero_init_cached = 0;
static inline bool rt_zero_init_enabled(void) {
  if (g_rt_zero_init_cached)
    return g_rt_zero_init != 0;
  const char *env = getenv("NYTRIX_ZERO_INIT");
  g_rt_zero_init = !(env && (*env == '0' || strcmp(env, "false") == 0));
  g_rt_zero_init_cached = 1;
  return g_rt_zero_init != 0;
}

#ifdef _WIN32
#include <malloc.h>
#endif

static int g_mem_trace = -1;
static inline bool mem_trace_enabled(void) {
  if (g_mem_trace >= 0)
    return g_mem_trace != 0;
  const char *env = getenv("NYTRIX_MEM_TRACE");
  g_mem_trace = (env && (*env == '1' || strcmp(env, "true") == 0)) ? 1 : 0;
  return g_mem_trace != 0;
}

#ifndef NDEBUG
static uint64_t g_alloc = 0;
static uint64_t g_free = 0;
static uint64_t g_pool_hits = 0;

__attribute__((destructor)) static void rt_stats(void) {
  const char *env = getenv("NYTRIX_MEM_STATS");
  if (env && *env == '1') {
    fprintf(stderr, "\n━━━ Nytrix Runtime Stats ━━━\n");
    fprintf(stderr, "Allocated: %" PRIu64 " bytes\n", g_alloc);
    fprintf(stderr, "Freed:     %" PRIu64 " bytes\n", g_free);
    fprintf(stderr, "Leaked:    %" PRId64 " bytes\n",
            (int64_t)(g_alloc - g_free));
    fprintf(stderr, "Pool hits: %" PRIu64 " (%.1f%%)\n", g_pool_hits,
            g_alloc ? 100.0 * g_pool_hits / g_alloc : 0.0);
  }
}
#endif

atomic_uint_fast64_t g_ny_alloc_count = 0;
atomic_uint_fast64_t g_ny_realloc_count = 0;

static inline void *ny_aligned_alloc(size_t alignment, size_t size) {
#ifdef _WIN32
  return _aligned_malloc(size, alignment);
#else
  if (alignment <= _Alignof(max_align_t))
    return malloc(size);
  void *p = NULL;
  if (posix_memalign(&p, alignment, size) != 0)
    return NULL;
  return p;
#endif
}

static inline void ny_aligned_free(void *p) {
#ifdef _WIN32
  _aligned_free(p);
#else
  free(p);
#endif
}

/*
 * Finer segregated classes keep the 32-byte header while avoiding the former
 * power-of-two fragmentation cliff.  All entries retain 16-byte alignment.
 */
static const size_t g_pool_sizes[] = {32,   48,   64,   80,   96,   112,  128,
                                      160,  192,  224,  256,  320,  384,  448,
                                      512,  640,  768,  896,  1024, 1280, 1536,
                                      1792, 2048, 2560, 3072, 3584, 4096};
#define NUM_POOLS (sizeof(g_pool_sizes) / sizeof(g_pool_sizes[0]))
#define RT_BLOCK_CHUNK_BYTES ((size_t)1 << 20)
#define RT_BLOCK_CHUNK_MAX 2048u
typedef struct rt_block_chunk {
  uintptr_t start;
  uintptr_t end;
  _Atomic(uint8_t) *live;
} rt_block_chunk_t;
typedef struct mem_pool_node {
  struct mem_pool_node *next;
  const rt_block_chunk_t *chunk;
} mem_pool_node_t;
static rt_block_chunk_t g_rt_block_chunks[RT_BLOCK_CHUNK_MAX];
static _Atomic size_t g_rt_block_chunk_n;
static atomic_flag g_rt_block_chunk_lock = ATOMIC_FLAG_INIT;
_Atomic(uintptr_t) g_rt_chunk0_start = 0;
_Atomic(uintptr_t) g_rt_chunk0_end = 0;
_Atomic(uintptr_t) g_rt_chunk0_live = 0;
#define RAW_PTR_PAGE_CACHE_SIZE 16u
#define RAW_ALLOC_CACHE_MAX 512u
#define RAW_ALLOC_CACHE_MIN 16u
#define RAW_ALLOC_CACHE_CLASSES ((RAW_ALLOC_CACHE_MAX >> 4) + 1u)
#define RAW_ALLOC_CACHE_DEPTH 64u
#define RAW_PTR_SLOT_CACHED 0x8000u

typedef struct raw_ptr_page_cache_entry {
  uintptr_t page;
  uint16_t *sizes;
} raw_ptr_page_cache_entry_t;

typedef struct raw_alloc_cache_node {
  struct raw_alloc_cache_node *next;
  uint32_t size;
  uint32_t pad;
} raw_alloc_cache_node_t;

typedef struct raw_alloc_cache {
  raw_alloc_cache_node_t *head[RAW_ALLOC_CACHE_CLASSES];
  uint32_t depth[RAW_ALLOC_CACHE_CLASSES];
} raw_alloc_cache_t;

#define RT_RAW_CHUNK_BYTES ((size_t)1 << 20)
#define RT_RAW_CHUNK_MAX 2048u
#define RT_RAW_CHUNK_MAX_ALLOC 512u
#define RT_RAW_CHUNK_CLASSES ((RT_RAW_CHUNK_MAX_ALLOC >> 4) + 1u)

typedef struct rt_raw_chunk {
  uintptr_t start;
  uintptr_t end;
  _Atomic(uint16_t) *sizes;
} rt_raw_chunk_t;

typedef struct rt_raw_pool_node {
  struct rt_raw_pool_node *next;
  const rt_raw_chunk_t *chunk;
} rt_raw_pool_node_t;

static rt_raw_chunk_t g_rt_raw_chunks[RT_RAW_CHUNK_MAX];
static _Atomic size_t g_rt_raw_chunk_n;
static atomic_flag g_rt_raw_chunk_lock = ATOMIC_FLAG_INIT;

/*
 * Pack per-thread bump-allocator state and segregated pool heads into one TLS
 * block so PIC shared-library builds pay at most one TLS lookup per alloc.
 */
typedef struct rt_alloc_tls {
  unsigned char *block_bump;
  size_t block_left;
  const rt_block_chunk_t *block_cur_chunk;
  const rt_block_chunk_t *block_last_chunk;
  uint32_t block_chunks_made;
  mem_pool_node_t *pools[NUM_POOLS];
  unsigned char *raw_bump;
  size_t raw_left;
  const rt_raw_chunk_t *raw_cur_chunk;
  const rt_raw_chunk_t *raw_last_chunk;
  uint32_t raw_chunks_made;
  rt_raw_pool_node_t *raw_pools[RT_RAW_CHUNK_CLASSES];
  raw_alloc_cache_t raw_alloc_cache;
  raw_ptr_page_cache_entry_t raw_ptr_tls_cache[RAW_PTR_PAGE_CACHE_SIZE];
} rt_alloc_tls_t;
static _Thread_local rt_alloc_tls_t g_rt_alloc_tls;
#if defined(__linux__) && defined(__x86_64__) &&                               \
    (defined(__GNUC__) || defined(__clang__))
static rt_alloc_tls_t g_rt_main_alloc_tls;
static _Atomic(uintptr_t) g_rt_main_alloc_tp;

static __attribute__((noinline)) rt_alloc_tls_t *
rt_alloc_tls_slow(uintptr_t tp) {
  /*
   * Only an unclaimed owner can be taken. Every non-owner thread lands here
   * on each lookup, and a failing CAS still takes the line exclusive, so
   * worker threads decoding in parallel serialized on it. Read first.
   */
  uintptr_t expected = 0;
  if (tp &&
      atomic_load_explicit(&g_rt_main_alloc_tp, memory_order_relaxed) == 0 &&
      atomic_compare_exchange_strong_explicit(
          &g_rt_main_alloc_tp, &expected, tp, memory_order_acq_rel,
          memory_order_acquire))
    return &g_rt_main_alloc_tls;
  return &g_rt_alloc_tls;
}

static inline rt_alloc_tls_t *rt_alloc_tls_get(void) {
  uintptr_t tp = 0;
  __asm__("movq %%fs:0, %0" : "=r"(tp));
  uintptr_t owner =
      atomic_load_explicit(&g_rt_main_alloc_tp, memory_order_relaxed);
  if (__builtin_expect(tp == owner && tp != 0, 1))
    return &g_rt_main_alloc_tls;
  return rt_alloc_tls_slow(tp);
}

/*
 * Allocation counter for the thread that owns g_rt_main_alloc_tls. It has a
 * single writer, so a relaxed load/store pair replaces the lock-prefixed
 * increment, which had to drain the header stores just before it on every
 * allocation. Other threads keep counting in g_ny_alloc_count.
 */
static _Atomic uint64_t g_rt_owner_alloc_count;
static inline void rt_alloc_count_bump(const rt_alloc_tls_t *tls) {
  if (__builtin_expect(tls == &g_rt_main_alloc_tls, 1)) {
    atomic_store_explicit(
        &g_rt_owner_alloc_count,
        atomic_load_explicit(&g_rt_owner_alloc_count, memory_order_relaxed) + 1,
        memory_order_relaxed);
    return;
  }
  atomic_fetch_add_explicit(&g_ny_alloc_count, 1, memory_order_relaxed);
}
#define RT_OWNER_ALLOC_COUNT()                                                 \
  atomic_load_explicit(&g_rt_owner_alloc_count, memory_order_relaxed)
#else
static inline rt_alloc_tls_t *rt_alloc_tls_get(void) { return &g_rt_alloc_tls; }
static inline void rt_alloc_count_bump(const rt_alloc_tls_t *tls) {
  (void)tls;
  atomic_fetch_add_explicit(&g_ny_alloc_count, 1, memory_order_relaxed);
}
#define RT_OWNER_ALLOC_COUNT() ((uint64_t)0)
#endif

static inline bool rt_block_chunk_live_get(const rt_block_chunk_t *c,
                                           uintptr_t value) {
  return atomic_load_explicit(&c->live[(value - c->start) >> 4],
                              memory_order_acquire) != 0;
}

static inline void rt_block_chunk_live_set(const rt_block_chunk_t *c,
                                           uintptr_t value, uint8_t state) {
  atomic_store_explicit(&c->live[(value - c->start) >> 4], state,
                        memory_order_release);
}

/*
 * Exact provenance for objects returned by the managed allocator.  GC objects
 * are tracked by the collector's object descriptors; this table covers the
 * separate 32-byte-header allocator without reading user-controlled memory.
 */
#define RT_MANAGED_PTR_TABLE_BITS 22u
#define RT_MANAGED_PTR_TABLE_SIZE (1u << RT_MANAGED_PTR_TABLE_BITS)
#define RT_MANAGED_PTR_TABLE_MASK (RT_MANAGED_PTR_TABLE_SIZE - 1u)
#define RT_MANAGED_PTR_TOMBSTONE UINTPTR_MAX
#define RT_MANAGED_PTR_REUSE_WINDOW 16u
static _Atomic(uintptr_t) rt_managed_ptr_table[RT_MANAGED_PTR_TABLE_SIZE];
/*
 * Per-thread answers of rt_heap_ptr_registry_has, both "yes" and "no". Each
 * cache slot has a generation shared by all threads; registering or
 * unregistering a value advances the generation of the slot the value maps
 * to, so every thread drops answers about it (and only those). The classifiers
 * ask about the same few hundred words again and again in a UI frame; most
 * are not managed, and every such miss used to be a load from a random place
 * in the 32 MiB table. (The previous 8-entry cache held only hits and was
 * cleared on every free.)
 */
_Thread_local rt_managed_ptr_cache_entry_t
    rt_managed_ptr_cache[RT_MANAGED_PTR_CACHE_SIZE];
_Atomic(uint32_t) rt_managed_ptr_cache_gen[RT_MANAGED_PTR_CACHE_SIZE];
static _Atomic int g_rt_managed_ptr_cache_used = 0;

/*
 * Registry table writers hold rt_managed_ptr_lock, but chunk allocations,
 * frees and temporary recycling invalidate cache entries outside that lock.
 * These updates can collide in the same generation slot across threads.
 * Retain an atomic RMW here: load+release-store can lose increments and
 * accidentally validate a stale thread-local cached pointer answer.
 */
static inline void rt_managed_ptr_cache_invalidate(uintptr_t value) {
  if (__builtin_expect(
          !atomic_load_explicit(&g_rt_managed_ptr_cache_used,
                                memory_order_acquire),
          1))
    return;
  _Atomic(uint32_t) *gen =
      &rt_managed_ptr_cache_gen[rt_managed_ptr_cache_slot(value)];
  atomic_fetch_add_explicit(gen, 1u, memory_order_release);
}

static void rt_managed_ptr_cache_invalidate_all(void) {
  if (!atomic_load_explicit(&g_rt_managed_ptr_cache_used, memory_order_acquire))
    return;
  for (size_t i = 0; i < RT_MANAGED_PTR_CACHE_SIZE; ++i)
    atomic_fetch_add_explicit(&rt_managed_ptr_cache_gen[i], 1u,
                              memory_order_release);
}

static const rt_block_chunk_t *rt_block_chunk_find(uintptr_t p);

static size_t rt_managed_ptr_slot(uintptr_t value) {
  /*
   * Managed payloads are aligned and commonly adjacent. The 32-byte granules
   * of one 4 KiB page map to one 128-slot run (the smallest managed block is
   * 48 bytes, so neighbours get distinct slots and share the run's cache
   * lines); pages map to runs through a multiplicative hash, which also
   * moves thread arenas 64 MiB apart away from each other. Mapping every
   * granule to the next slot made densely packed payloads one probe chain,
   * and every miss (a classifier asking about a non-managed word) walked it.
   */
  uint64_t page = (uint64_t)value >> 12;
  uint64_t run = (page * UINT64_C(0x9E3779B97F4A7C15)) >>
                 (64u - (RT_MANAGED_PTR_TABLE_BITS - 7u));
  return (size_t)((run << 7) | (((uint64_t)value >> 5) & 127u)) &
         RT_MANAGED_PTR_TABLE_MASK;
}

/*
 * Writers (register, unregister) serialize on this lock; lookups stay
 * lock-free. With one writer at a time a released slot can be returned to
 * "empty" whenever the slot after it is empty, so tombstones do not pile up:
 * a program that allocates and frees strings every frame would otherwise
 * fill the table with them, and every miss would walk the whole table.
 */
static atomic_flag rt_managed_ptr_lock = ATOMIC_FLAG_INIT;

static inline void rt_managed_ptr_writer_lock(void) {
  while (atomic_flag_test_and_set_explicit(&rt_managed_ptr_lock,
                                           memory_order_acquire)) {
  }
}

static inline void rt_managed_ptr_writer_unlock(void) {
  atomic_flag_clear_explicit(&rt_managed_ptr_lock, memory_order_release);
}

/*
 * Lowest and highest address ever registered. Most values the classifiers
 * ask about are integers (tagged or raw) far below every heap address; they
 * are answered here instead of by a miss in the 32 MiB table, which is a
 * cache miss each time.
 */
_Atomic(uintptr_t) rt_managed_ptr_lo = UINTPTR_MAX;
_Atomic(uintptr_t) rt_managed_ptr_hi = 0;
/*
 * NYTRIX_MANAGED_PTR_TRACE=1: every 65536 registrations, print the table's
 * live entries, tombstones and the longest register probe since the last
 * line. Counters change under the writer lock only.
 */
static int rt_mp_trace = -1;
static size_t rt_mp_live, rt_mp_tomb, rt_mp_regs, rt_mp_probe_max;
static inline void rt_mp_note(size_t probe) {
  if (rt_mp_trace < 0) {
    const char *e = getenv("NYTRIX_MANAGED_PTR_TRACE");
    rt_mp_trace = e && e[0] && e[0] != '0';
  }
  if (!rt_mp_trace)
    return;
  if (probe > rt_mp_probe_max)
    rt_mp_probe_max = probe;
  if ((++rt_mp_regs & 65535u) == 0) {
    fprintf(stderr, "[managed-ptr] regs %zu live %zu tomb %zu probe_max %zu\n",
            rt_mp_regs, rt_mp_live, rt_mp_tomb, rt_mp_probe_max);
    rt_mp_probe_max = 0;
  }
}
static void rt_managed_ptr_register(uintptr_t value) {
  if (!value || value == RT_MANAGED_PTR_TOMBSTONE)
    return;
  size_t start = rt_managed_ptr_slot(value);
  size_t tombstone = SIZE_MAX;
  rt_managed_ptr_writer_lock();
  /*
   * Writers hold the lock, so plain read-modify-write is enough; widen the
   * bounds before the entry is published.
   */
  if (value < atomic_load_explicit(&rt_managed_ptr_lo, memory_order_relaxed))
    atomic_store_explicit(&rt_managed_ptr_lo, value, memory_order_release);
  if (value > atomic_load_explicit(&rt_managed_ptr_hi, memory_order_relaxed))
    atomic_store_explicit(&rt_managed_ptr_hi, value, memory_order_release);
  for (size_t probe = 0; probe < RT_MANAGED_PTR_TABLE_SIZE; ++probe) {
    size_t slot = (start + probe) & RT_MANAGED_PTR_TABLE_MASK;
    uintptr_t seen =
        atomic_load_explicit(&rt_managed_ptr_table[slot], memory_order_relaxed);
    if (seen == value) {
      rt_managed_ptr_writer_unlock();
      return;
    }
    if (seen == RT_MANAGED_PTR_TOMBSTONE && tombstone == SIZE_MAX)
      tombstone = slot;
    /*
     * The allocator hands out addresses that are not registered, so the
     * duplicate check only needs a short window. Scanning on to an empty slot
     * walked every tombstone left by earlier frees (97% of the time in a
     * defer-heavy loop).
     */
    if (!seen ||
        (tombstone != SIZE_MAX && probe >= RT_MANAGED_PTR_REUSE_WINDOW)) {
      size_t target = tombstone == SIZE_MAX ? slot : tombstone;
      atomic_store_explicit(&rt_managed_ptr_table[target], value,
                            memory_order_release);
      rt_managed_ptr_cache_invalidate(value);
      rt_mp_live++;
      if (tombstone != SIZE_MAX)
        rt_mp_tomb--;
      rt_mp_note(probe);
      rt_managed_ptr_writer_unlock();
      return;
    }
  }
  if (tombstone != SIZE_MAX) {
    atomic_store_explicit(&rt_managed_ptr_table[tombstone], value,
                          memory_order_release);
    rt_managed_ptr_cache_invalidate(value);
  }
  rt_managed_ptr_writer_unlock();
}

static const rt_block_chunk_t *rt_managed_ptr_unregister_chunk(uintptr_t value) {
  if (!value || value == RT_MANAGED_PTR_TOMBSTONE)
    return NULL;
  const rt_block_chunk_t *chunk = rt_block_chunk_find(value);
  if (chunk) {
    if ((value & 15u) == 0) {
      rt_block_chunk_live_set(chunk, value, 0u);
      rt_managed_ptr_cache_invalidate(value);
    }
    return chunk;
  }
  size_t start = rt_managed_ptr_slot(value);
  rt_managed_ptr_writer_lock();
  for (size_t probe = 0; probe < RT_MANAGED_PTR_TABLE_SIZE; ++probe) {
    size_t slot = (start + probe) & RT_MANAGED_PTR_TABLE_MASK;
    uintptr_t seen =
        atomic_load_explicit(&rt_managed_ptr_table[slot], memory_order_relaxed);
    if (!seen)
      break;
    if (seen != value)
      continue;
    size_t next = (slot + 1) & RT_MANAGED_PTR_TABLE_MASK;
    if (atomic_load_explicit(&rt_managed_ptr_table[next],
                             memory_order_relaxed) != 0) {
      atomic_store_explicit(&rt_managed_ptr_table[slot],
                            RT_MANAGED_PTR_TOMBSTONE, memory_order_release);
      rt_mp_tomb++;
    } else {
      /*
       * Nothing probes past an empty slot: this one, and any run of
       * tombstones before it, can be empty again.
       */
      atomic_store_explicit(&rt_managed_ptr_table[slot], 0,
                            memory_order_release);
      size_t prev = (slot - 1) & RT_MANAGED_PTR_TABLE_MASK;
      while (atomic_load_explicit(&rt_managed_ptr_table[prev],
                                  memory_order_relaxed) ==
             RT_MANAGED_PTR_TOMBSTONE) {
        atomic_store_explicit(&rt_managed_ptr_table[prev], 0,
                              memory_order_release);
        rt_mp_tomb--;
        prev = (prev - 1) & RT_MANAGED_PTR_TABLE_MASK;
      }
    }
    rt_managed_ptr_cache_invalidate(value);
    rt_mp_live--;
    break;
  }
  rt_managed_ptr_writer_unlock();
  return NULL;
}

static void rt_managed_ptr_unregister(uintptr_t value) {
  (void)rt_managed_ptr_unregister_chunk(value);
}

bool rt_heap_ptr_registry_has(uintptr_t value) {
  if (__builtin_expect(!value || value == RT_MANAGED_PTR_TOMBSTONE, 0))
    return false;
  if (value < atomic_load_explicit(&rt_managed_ptr_lo, memory_order_acquire) ||
      value > atomic_load_explicit(&rt_managed_ptr_hi, memory_order_acquire))
    return false;
  size_t cn = atomic_load_explicit(&g_rt_block_chunk_n, memory_order_acquire);
  if (__builtin_expect(cn > 0, 1)) {
    const rt_block_chunk_t *c = &g_rt_block_chunks[cn - 1];
    if (value - c->start < c->end - c->start)
      return ((value & 15u) == 0) && rt_block_chunk_live_get(c, value);
    if (cn > 1) {
      c = &g_rt_block_chunks[0];
      if (value - c->start < c->end - c->start)
        return ((value & 15u) == 0) && rt_block_chunk_live_get(c, value);
      if (cn > 2) {
        c = &g_rt_block_chunks[cn - 2];
        if (value - c->start < c->end - c->start)
          return ((value & 15u) == 0) && rt_block_chunk_live_get(c, value);
      }
    }
  }
  if (__builtin_expect(
          !atomic_load_explicit(&g_rt_managed_ptr_cache_used,
                                memory_order_relaxed),
          0))
    atomic_store_explicit(&g_rt_managed_ptr_cache_used, 1,
                          memory_order_seq_cst);
  size_t cache_slot = rt_managed_ptr_cache_slot(value);
  uint32_t gen = atomic_load_explicit(&rt_managed_ptr_cache_gen[cache_slot],
                                      memory_order_acquire);
  rt_managed_ptr_cache_entry_t *cached = &rt_managed_ptr_cache[cache_slot];
  if (__builtin_expect(cached->value == value && cached->gen == gen, 1))
    return cached->has != 0;
  bool has = false;
  const rt_block_chunk_t *chunk = rt_block_chunk_find(value);
  if (chunk) {
    has = ((value & 15u) == 0) && rt_block_chunk_live_get(chunk, value);
  } else {
    size_t idx = rt_managed_ptr_slot(value);
    for (size_t probe = 0; probe < RT_MANAGED_PTR_TABLE_SIZE; ++probe) {
      uintptr_t seen = atomic_load_explicit(&rt_managed_ptr_table[idx],
                                            memory_order_acquire);
      if (seen == value) {
        has = true;
        break;
      }
      if (!seen)
        break;
      idx = (idx + 1u) & RT_MANAGED_PTR_TABLE_MASK;
    }
  }
  /*
   * `gen` was read before the table: a change since then left a newer
   * generation, and this entry will not be used.
   */
  cached->value = value;
  cached->gen = gen;
  cached->has = has ? 1u : 0u;
  return has;
}

typedef struct ny_rc_entry {
  uintptr_t ptr;
  uint64_t count;
  struct ny_rc_entry *next;
} ny_rc_entry_t;

#define NY_RC_BUCKETS 4096u
static atomic_flag g_rc_lock = ATOMIC_FLAG_INIT;
static ny_rc_entry_t *g_rc_table[NY_RC_BUCKETS] = {0};
int g_rc_enabled = -1;

void rt_rc_set_enabled(int enabled) { g_rc_enabled = enabled != 0; }

static inline bool rt_rc_enabled(void) {
  if (g_rc_enabled >= 0)
    return g_rc_enabled != 0;
  const char *policy = getenv("NYTRIX_HEAP_POLICY");
  const char *rc = getenv("NYTRIX_RC_GC");
  g_rc_enabled = ((policy && strcmp(policy, "rc") == 0) ||
                  (rc && (*rc == '1' || strcmp(rc, "true") == 0)))
                     ? 1
                     : 0;
  return g_rc_enabled != 0;
}

static inline void rt_rc_lock(void) {
  while (atomic_flag_test_and_set_explicit(&g_rc_lock, memory_order_acquire)) {
  }
}

static inline void rt_rc_unlock(void) {
  atomic_flag_clear_explicit(&g_rc_lock, memory_order_release);
}

static inline size_t rt_rc_bucket(uintptr_t ptr) {
  return (ptr >> 4) & (NY_RC_BUCKETS - 1u);
}

static ny_rc_entry_t *rt_rc_find_locked(uintptr_t ptr,
                                        ny_rc_entry_t ***prev_next) {
  size_t b = rt_rc_bucket(ptr);
  ny_rc_entry_t **slot = &g_rc_table[b];
  while (*slot) {
    if ((*slot)->ptr == ptr) {
      if (prev_next)
        *prev_next = slot;
      return *slot;
    }
    slot = &(*slot)->next;
  }
  if (prev_next)
    *prev_next = slot;
  return NULL;
}

static void rt_rc_adopt_new(int64_t ptr) {
  if (!rt_rc_enabled() || !ptr)
    return;
  uintptr_t p = (uintptr_t)ptr;
  rt_rc_lock();
  ny_rc_entry_t **slot = NULL;
  ny_rc_entry_t *entry = rt_rc_find_locked(p, &slot);
  if (entry) {
    entry->count = 1;
  } else {
    entry = (ny_rc_entry_t *)calloc(1, sizeof(*entry));
    if (entry) {
      entry->ptr = p;
      entry->count = 1;
      entry->next = *slot;
      *slot = entry;
    }
  }
  rt_rc_unlock();
}

static void rt_rc_forget(int64_t ptr) {
  if (!ptr)
    return;
  uintptr_t p = (uintptr_t)ptr;
  rt_rc_lock();
  ny_rc_entry_t **slot = NULL;
  ny_rc_entry_t *entry = rt_rc_find_locked(p, &slot);
  if (entry) {
    *slot = entry->next;
    free(entry);
  }
  rt_rc_unlock();
}

static inline int ny_mem_pool_slot(size_t total) {
  /*
   * ASan needs each managed block to have its own redzones and lifetime.
   */
  if (NY_WITH_ASAN)
    return -1;
  if (__builtin_expect(total <= 128, 1))
    return total <= 32 ? 0 : (int)((total - 17) >> 4);
  for (int i = 7; i < (int)NUM_POOLS; i++) {
    if (total <= g_pool_sizes[i])
      return i;
  }
  return -1;
}

/*
 * Safe heap (`--heap=safe` / NYTRIX_SAFE_HEAP=1).
 *
 * A guard-page allocator for the allocations a user program makes itself
 * (`malloc`, `zalloc`, the raw heap). Each block lives in its own mapping and
 * ends at a PROT_NONE page after rounding to 16-byte alignment. Instrumented
 * byte accesses also check the requested size, including alignment padding.
 * `free` makes the whole mapping inaccessible instead of recycling
 * it and keeps it in a quarantine, so a later load or store faults too, and
 * its address space is not reused until the quarantine evicts it. A fault
 * handler classifies the address (use-after-free, overflow, double free) and
 * exits with a clear message; an exit hook reports user blocks never freed.
 * Runtime-internal objects keep the normal allocator, so the cost is paid only
 * by allocations the program owns.
 */
#include <errno.h>
#include <pthread.h>
#ifndef _WIN32
#include <signal.h>
#include <sys/mman.h>
#include <unistd.h>
#endif
#if defined(__linux__) && defined(__x86_64__)
#include <dlfcn.h>
#include <ucontext.h>
#endif

typedef struct {
  uintptr_t user;     /* payload address; 0 = empty slot, 1 = tombstone */
  uintptr_t map;      /* start of the mapping */
  size_t map_len;     /* bytes mapped: data + guard + padding page */
  size_t prot_len;    /* data + guard bytes (the part made inaccessible) */
  size_t size;        /* requested payload size */
  uint8_t freed;      /* 1 after free (quarantined) */
  uint8_t user_block; /* allocated through a user-facing entry point */
} sh_entry_t;

#define SH_QUARANTINE_MAX 8192u
#define SH_QUARANTINE_BYTES ((size_t)512 << 20)

static pthread_mutex_t g_sh_lock = PTHREAD_MUTEX_INITIALIZER;
static sh_entry_t *g_sh_tab;
size_t g_sh_cap;
static size_t g_sh_used;
static uintptr_t g_sh_quarantine[SH_QUARANTINE_MAX];
static size_t g_sh_q_head, g_sh_q_len, g_sh_q_bytes;
static size_t g_sh_live, g_sh_live_bytes;
static _Atomic int g_sh_state = -1; /* -1 unknown, 0 off, 1 on */
#ifdef _WIN32
static PVOID g_sh_handler;
#else
static int g_sh_handlers;
#endif

static inline bool sh_enabled(void) {
  int st = atomic_load_explicit(&g_sh_state, memory_order_relaxed);
  if (__builtin_expect(st >= 0, 1))
    return st == 1;
  const char *e = getenv("NYTRIX_SAFE_HEAP");
  int on = e && *e && strcmp(e, "0") != 0;
  atomic_store_explicit(&g_sh_state, on, memory_order_relaxed);
  return on;
}

/*
 * Allocation-failure injection for user allocators: with
 * NYTRIX_FAIL_ALLOC_AFTER=N, the (N+1)th and later `malloc`/`zalloc`/raw-heap
 * allocation requests, including raw reallocations, return 0, exactly as a
 * real out-of-memory would. Lets a program (and the test suite) prove its
 * `if !p` paths run.
 */
static _Atomic long g_oom_budget = -2; /* -2 unread, -1 off, >=0 remaining */

static inline bool rt_oom_inject(void) {
  long b = atomic_load_explicit(&g_oom_budget, memory_order_relaxed);
  if (__builtin_expect(b == -1, 1))
    return false;
  if (b == -2) {
    const char *e = getenv("NYTRIX_FAIL_ALLOC_AFTER");
    long v = e && *e ? strtol(e, NULL, 10) : -1;
    if (v < 0) {
      atomic_store_explicit(&g_oom_budget, -1, memory_order_relaxed);
      return false;
    }
    long expected = -2;
    atomic_compare_exchange_strong(&g_oom_budget, &expected, v);
    b = atomic_load_explicit(&g_oom_budget, memory_order_relaxed);
  }
  for (;;) {
    if (b <= 0)
      return true;
    if (atomic_compare_exchange_weak(&g_oom_budget, &b, b - 1))
      return false;
  }
}

bool rt_user_alloc_injected_failure(void) { return rt_oom_inject(); }

/*
 * Called from the lowered program's entry prologue under `--heap=safe`.
 */
#if defined(__GNUC__) || defined(__clang__)
#define RT_COLD_NOINLINE __attribute__((noinline, cold))
#else
#define RT_COLD_NOINLINE
#endif

static _Atomic uint32_t g_raw_alloc_fast_state = 0; /* 0 uninit, 1 ok, 2 slow */
static _Atomic uint32_t g_raw_free_fast_state = 0;  /* 0 uninit, 1 ok, 2 slow */

int64_t rt_safe_heap_arm(void) {
  atomic_store_explicit(&g_sh_state, 1, memory_order_relaxed);
  atomic_store_explicit(&g_raw_alloc_fast_state, 2u, memory_order_relaxed);
  atomic_store_explicit(&g_raw_free_fast_state, 2u, memory_order_relaxed);
  return 0;
}

static size_t sh_hash(uintptr_t p) {
  return (size_t)((p >> 4) * 0x9E3779B97F4A7C15ull);
}

static sh_entry_t *sh_find(uintptr_t user) {
  if (!g_sh_cap || user <= 1)
    return NULL;
  size_t i = sh_hash(user) & (g_sh_cap - 1);
  for (size_t n = 0; n < g_sh_cap; ++n, i = (i + 1) & (g_sh_cap - 1)) {
    sh_entry_t *e = &g_sh_tab[i];
    if (e->user == user)
      return e;
    if (e->user == 0)
      return NULL;
  }
  return NULL;
}

static bool sh_grow(void) {
  size_t cap = g_sh_cap ? g_sh_cap * 2 : 1024;
  sh_entry_t *tab = calloc(cap, sizeof(*tab));
  if (!tab)
    return false;
  size_t used = 0;
  for (size_t i = 0; i < g_sh_cap; ++i) {
    sh_entry_t *old = &g_sh_tab[i];
    if (old->user <= 1)
      continue;
    size_t j = sh_hash(old->user) & (cap - 1);
    while (tab[j].user)
      j = (j + 1) & (cap - 1);
    tab[j] = *old;
    ++used;
  }
  free(g_sh_tab);
  g_sh_tab = tab;
  g_sh_cap = cap;
  atomic_store_explicit(&g_raw_free_fast_state, 2u, memory_order_relaxed);
  g_sh_used = used;
  return true;
}

static sh_entry_t *sh_insert(uintptr_t user) {
  if ((g_sh_used + 1) * 2 > g_sh_cap && !sh_grow())
    return NULL;
  size_t i = sh_hash(user) & (g_sh_cap - 1);
  while (g_sh_tab[i].user > 1)
    i = (i + 1) & (g_sh_cap - 1);
  if (g_sh_tab[i].user == 0)
    ++g_sh_used;
  g_sh_tab[i].user = user;
  return &g_sh_tab[i];
}

static const sh_entry_t *sh_find_address(uintptr_t addr) {
  const sh_entry_t *exact = addr > 1 ? sh_find(addr) : NULL;
  if (exact && exact->user > 1)
    return exact;
  for (size_t i = 0; i < g_sh_cap; ++i) {
    const sh_entry_t *e = &g_sh_tab[i];
    if (e->user > 1 && addr >= e->map && addr - e->map < e->prot_len)
      return e;
  }
  return NULL;
}

static void sh_message(const char *kind, uintptr_t addr, const sh_entry_t *e) {
  char buf[320];
  int n;
  if (e)
    n = snprintf(buf, sizeof(buf),
                 "Nytrix safe-heap: %s at %p (block %p, %zu byte(s))\n", kind,
                 (void *)addr, (void *)e->user, e->size);
  else
    n = snprintf(buf, sizeof(buf), "Nytrix safe-heap: %s at %p\n", kind,
                 (void *)addr);
  if (n > 0) {
    ssize_t ignored = write(2, buf, (size_t)n);
    (void)ignored;
  }
}

static bool sh_report_fault(uintptr_t addr) {
  const sh_entry_t *hit = sh_find_address(addr);
  if (!hit)
    return false;
  if (hit->freed)
    sh_message("use-after-free", addr, hit);
  else if (addr >= hit->user + hit->size)
    sh_message("heap-buffer-overflow", addr, hit);
  else
    sh_message("invalid access", addr, hit);
  _exit(134);
}

#ifdef _WIN32
static LONG CALLBACK sh_fault(EXCEPTION_POINTERS *exception) {
  const EXCEPTION_RECORD *record = exception->ExceptionRecord;
  if (record->ExceptionCode == EXCEPTION_ACCESS_VIOLATION &&
      record->NumberParameters >= 2)
    sh_report_fault((uintptr_t)record->ExceptionInformation[1]);
  return EXCEPTION_CONTINUE_SEARCH;
}
#else
static void sh_fault(int sig, siginfo_t *info, void *ctx) {
#if defined(__linux__) && defined(__x86_64__)
  if (getenv("NYTRIX_SAFE_HEAP_TRACE")) {
    const ucontext_t *uc = ctx;
    void *pc = (void *)uc->uc_mcontext.gregs[REG_RIP];
    Dl_info di;
    if (dladdr(pc, &di) && di.dli_sname)
      fprintf(stderr, "Nytrix safe-heap: fault pc=%p in %s+%#lx\n", pc,
              di.dli_sname, (unsigned long)((char *)pc - (char *)di.dli_saddr));
    else
      fprintf(stderr, "Nytrix safe-heap: fault pc=%p\n", pc);
  }
#else
  (void)ctx;
#endif
  if (!sh_report_fault((uintptr_t)info->si_addr))
    signal(sig, SIG_DFL);
}
#endif

static bool sh_install(void) {
#ifdef _WIN32
  if (!g_sh_handler)
    g_sh_handler = AddVectoredExceptionHandler(1, sh_fault);
  return g_sh_handler != NULL;
#else
  if (g_sh_handlers)
    return true;
  static char altstack[64 * 1024];
  stack_t ss = {.ss_sp = altstack, .ss_size = sizeof(altstack), .ss_flags = 0};
  sigaltstack(&ss, NULL);
  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_sigaction = sh_fault;
  sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER;
  sigemptyset(&sa.sa_mask);
  sigaction(SIGSEGV, &sa, NULL);
  sigaction(SIGBUS, &sa, NULL);
  g_sh_handlers = 1;
  return true;
#endif
}

static void *sh_map(size_t size) {
#ifdef _WIN32
  return VirtualAlloc(NULL, size, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
#else
  void *m = mmap(NULL, size, PROT_READ | PROT_WRITE,
                 MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  return m == MAP_FAILED ? NULL : m;
#endif
}

static bool sh_protect(void *m, size_t size) {
#ifdef _WIN32
  DWORD old_protection;
  return VirtualProtect(m, size, PAGE_NOACCESS, &old_protection) != 0;
#else
  return mprotect(m, size, PROT_NONE) == 0;
#endif
}

static void sh_unmap(void *m, size_t size) {
#ifdef _WIN32
  (void)size;
  VirtualFree(m, 0, MEM_RELEASE);
#else
  munmap(m, size);
#endif
}

static void sh_leak_report(void) {
#ifdef _WIN32
  RemoveVectoredExceptionHandler(g_sh_handler);
#endif
  size_t blocks = 0, bytes = 0;
  pthread_mutex_lock(&g_sh_lock);
  for (size_t i = 0; i < g_sh_cap; ++i) {
    const sh_entry_t *e = &g_sh_tab[i];
    if (e->user > 1 && !e->freed && e->user_block) {
      ++blocks;
      bytes += e->size;
    }
  }
  pthread_mutex_unlock(&g_sh_lock);
  if (blocks) {
    char buf[200];
    int n = snprintf(buf, sizeof(buf),
                     "Nytrix safe-heap: leak: %zu allocation(s), %zu byte(s) "
                     "never freed\n",
                     blocks, bytes);
    if (n > 0) {
      ssize_t ignored = write(2, buf, (size_t)n);
      (void)ignored;
    }
  }
}

static void sh_evict_one(void) {
  uintptr_t user = g_sh_quarantine[g_sh_q_head];
  g_sh_q_head = (g_sh_q_head + 1) % SH_QUARANTINE_MAX;
  --g_sh_q_len;
  sh_entry_t *e = sh_find(user);
  if (!e)
    return;
  g_sh_q_bytes -= e->map_len;
  sh_unmap((void *)e->map, e->map_len);
  e->user = 1; /* tombstone */
}

/*
 * Allocate `size` bytes whose last byte abuts a guard page. `lead` extra
 * bytes are reserved before the payload (the managed-heap header).
 */
static void *sh_alloc(size_t size, size_t lead, bool user_block) {
  pthread_mutex_lock(&g_sh_lock);
  if (!sh_install()) {
    pthread_mutex_unlock(&g_sh_lock);
    return NULL;
  }
  static bool leak_hook;
  if (!leak_hook) {
    leak_hook = true;
    atexit(sh_leak_report);
  }
  size_t page = (size_t)ny_page_size();
  size_t body = (size + 15) & ~(size_t)15;
  size_t data = lead + body;
  size_t data_pages = (data + page - 1) / page;
  /*
   * [data pages][guard page][padding page]. The padding stays readable: the
   * runtime peeks a few bytes before arbitrary pointers (managed-string
   * detection), and another mapping placed right after this one must not
   * have that look-behind land in the guard.
   */
  size_t prot_len = (data_pages + 1) * page;
  size_t map_len = prot_len + page;
  void *m = sh_map(map_len);
  if (!m) {
    pthread_mutex_unlock(&g_sh_lock);
    return NULL;
  }
  uintptr_t guard = (uintptr_t)m + data_pages * page;
  if (!sh_protect((void *)guard, page)) {
    sh_unmap(m, map_len);
    pthread_mutex_unlock(&g_sh_lock);
    return NULL;
  }
  uintptr_t user = guard - body;
  sh_entry_t *e = sh_insert(user);
  if (!e) {
    sh_unmap(m, map_len);
    pthread_mutex_unlock(&g_sh_lock);
    return NULL;
  }
  e->map = (uintptr_t)m;
  e->map_len = map_len;
  e->prot_len = prot_len;
  e->size = size;
  e->freed = 0;
  e->user_block = user_block ? 1 : 0;
  ++g_sh_live;
  g_sh_live_bytes += size;
  pthread_mutex_unlock(&g_sh_lock);
  return (void *)user;
}

/*
 * `free(p)` passes the pointer through a variadic list, which stores it as a
 * tagged word (`p << 1 | 1`). Recover the real address when that decodes to a
 * safe-heap block; real blocks are 16-byte aligned, so an odd value is never
 * a safe-heap address itself.
 */
static int64_t sh_normalize(int64_t ptr) {
  if (!g_sh_cap || !(ptr & 1))
    return ptr;
  uintptr_t cand = (uintptr_t)ptr >> 1;
  pthread_mutex_lock(&g_sh_lock);
  bool known = sh_find(cand) != NULL;
  pthread_mutex_unlock(&g_sh_lock);
  return known ? (int64_t)cand : ptr;
}

static size_t sh_size_of(uintptr_t user) {
  pthread_mutex_lock(&g_sh_lock);
  sh_entry_t *e = sh_find(user);
  size_t n = e && !e->freed ? e->size : 0;
  pthread_mutex_unlock(&g_sh_lock);
  return n;
}

static bool sh_owns(uintptr_t user) {
  if (!g_sh_cap || user <= 1)
    return false;
  pthread_mutex_lock(&g_sh_lock);
  sh_entry_t *e = sh_find(user);
  bool owned = e && !e->freed;
  pthread_mutex_unlock(&g_sh_lock);
  return owned;
}

int64_t rt_safe_heap_byte_addr(int64_t base, int64_t offset) {
  uintptr_t address = (uintptr_t)base + (uintptr_t)offset;
  if (!sh_enabled())
    return (int64_t)address;
  pthread_mutex_lock(&g_sh_lock);
  const sh_entry_t *entry = sh_find_address((uintptr_t)base);
  if (!entry && address != (uintptr_t)base)
    entry = sh_find_address(address);
  bool invalid = entry && (entry->freed || address < entry->user ||
                           address - entry->user >= entry->size);
  if (!invalid) {
    pthread_mutex_unlock(&g_sh_lock);
    return (int64_t)address;
  }
  /*
   * Reporting must not retain a pointer into a table another thread can
   * resize once the mutex is released. No allocation on the failure path.
   */
  sh_entry_t failed = *entry;
  pthread_mutex_unlock(&g_sh_lock);
  sh_message(failed.freed ? "use-after-free" : "heap-buffer-overflow", address,
             &failed);
  _exit(134);
}

/*
 * 1 = released, 0 = not a safe-heap block. A double free exits.
 */
static int sh_release(uintptr_t user) {
  if (!g_sh_cap || user <= 1)
    return 0;
  pthread_mutex_lock(&g_sh_lock);
  sh_entry_t *e = sh_find(user);
  if (!e) {
    pthread_mutex_unlock(&g_sh_lock);
    return 0;
  }
  if (e->freed) {
    sh_message("double free", user, e);
    pthread_mutex_unlock(&g_sh_lock);
    _exit(134);
  }
  if (!sh_protect((void *)e->map, e->prot_len)) {
    sh_message("could not protect freed block", user, e);
    pthread_mutex_unlock(&g_sh_lock);
    _exit(134);
  }
  e->freed = 1;
  --g_sh_live;
  g_sh_live_bytes -= e->size;
  g_sh_q_bytes += e->map_len;
  g_sh_quarantine[(g_sh_q_head + g_sh_q_len) % SH_QUARANTINE_MAX] = user;
  ++g_sh_q_len;
  while (g_sh_q_len > SH_QUARANTINE_MAX - 1 ||
         g_sh_q_bytes > SH_QUARANTINE_BYTES)
    sh_evict_one();
  pthread_mutex_unlock(&g_sh_lock);
  return 1;
}

/*
 * A pointer given to free() that the safe heap already released.
 */
static void sh_check_double_free(uintptr_t user) {
  if (!g_sh_cap || user <= 1)
    return;
  pthread_mutex_lock(&g_sh_lock);
  const sh_entry_t *e = sh_find(user);
  bool freed = e && e->freed;
  if (freed)
    sh_message("double free", user, e);
  pthread_mutex_unlock(&g_sh_lock);
  if (freed)
    _exit(134);
}

/*
 * Managed-heap allocation (`__malloc`): 32-byte header, then the payload.
 */
static int64_t sh_traced_alloc(size_t body_in) {
  size_t body = (body_in + 15) & ~(size_t)15;
  char *user = sh_alloc(body_in, 32, true);
  if (!user)
    return 0;
  char *base = user - 32;
  *(uint64_t *)base = NY_MAGIC1;
  *(uint64_t *)(base + 8) = (uint64_t)((body << 1) | 1);
  *(uint64_t *)(base + 16) = 0;
  *(uint64_t *)(base + 24) = 0;
  int64_t res = (int64_t)(uintptr_t)user;
  atomic_fetch_add_explicit(&g_ny_alloc_count, 1, memory_order_relaxed);
  /*
   * Not registered in the map oracle: it probes page ends, which would touch
   * the guard page this block deliberately abuts.
   */
  rt_managed_ptr_register((uintptr_t)res);
  rt_rc_adopt_new(res);
  return res;
}

/*
 * Segregated free lists recycle blocks that a program releases, but a
 * workload that keeps every result live (builders, benchmark loops) would
 * otherwise enter the general-purpose allocator once per object. Carve such
 * blocks from per-thread 1 MiB chunks instead. Chunk ranges are registered so
 * pool teardown never hands an interior pointer to free(); each chunk is
 * registered with the map oracle once, covering every block it contains.
 */
static const rt_block_chunk_t *rt_block_chunk_find(uintptr_t p) {
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  const rt_block_chunk_t *last = tls->block_last_chunk;
  if (last && p >= last->start && p < last->end)
    return last;
  size_t n = atomic_load_explicit(&g_rt_block_chunk_n, memory_order_acquire);
  for (size_t i = n; i-- > 0;) {
    const rt_block_chunk_t *c = &g_rt_block_chunks[i];
    if (p >= c->start && p < c->end) {
      tls->block_last_chunk = c;
      return c;
    }
  }
  return NULL;
}

static const rt_block_chunk_t *
rt_block_chunk_register(uintptr_t start, size_t bytes, _Atomic(uint8_t) *live) {
  const rt_block_chunk_t *reg = NULL;
  while (atomic_flag_test_and_set_explicit(&g_rt_block_chunk_lock,
                                           memory_order_acquire)) {
  }
  size_t n = atomic_load_explicit(&g_rt_block_chunk_n, memory_order_relaxed);
  if (n < RT_BLOCK_CHUNK_MAX) {
    g_rt_block_chunks[n].start = start;
    g_rt_block_chunks[n].end = start + bytes;
    g_rt_block_chunks[n].live = live;
    if (n == 0) {
      atomic_store_explicit(&g_rt_chunk0_live, (uintptr_t)live,
                            memory_order_relaxed);
      atomic_store_explicit(&g_rt_chunk0_start, start, memory_order_relaxed);
      atomic_store_explicit(&g_rt_chunk0_end, start + bytes,
                            memory_order_release);
    }
    atomic_store_explicit(&g_rt_block_chunk_n, n + 1, memory_order_release);
    reg = &g_rt_block_chunks[n];
  }
  atomic_flag_clear_explicit(&g_rt_block_chunk_lock, memory_order_release);
  if (reg) {
    uintptr_t lo = start;
    uintptr_t hi = start + bytes;
    rt_managed_ptr_writer_lock();
    if (lo < atomic_load_explicit(&rt_managed_ptr_lo, memory_order_relaxed))
      atomic_store_explicit(&rt_managed_ptr_lo, lo, memory_order_release);
    if (hi > atomic_load_explicit(&rt_managed_ptr_hi, memory_order_relaxed))
      atomic_store_explicit(&rt_managed_ptr_hi, hi, memory_order_release);
    rt_managed_ptr_writer_unlock();
    rt_managed_ptr_cache_invalidate_all();
  }
  return reg;
}

static bool rt_block_chunk_owns(uintptr_t p) {
  return rt_block_chunk_find(p) != NULL;
}

static __attribute__((noinline)) void *
rt_block_bump_refill(rt_alloc_tls_t *tls, size_t bytes) {
  /*
   * Start each thread with a compact 256 KiB chunk so small programs keep
   * low RSS; once a thread allocates past that, step up to 4 MiB mmap chunks
   * so THP can back the interior with 2 MiB hugepages and cut page faults.
   */
  size_t chunk =
      tls->block_chunks_made >= 1u ? (RT_BLOCK_CHUNK_BYTES * 4u)
                                   : ((size_t)256 << 10);
  if (chunk < bytes) {
    if (bytes > SIZE_MAX - (RT_BLOCK_CHUNK_BYTES - 1))
      return NULL;
    chunk = (bytes + RT_BLOCK_CHUNK_BYTES - 1) & ~(RT_BLOCK_CHUNK_BYTES - 1);
  }
  size_t live_bytes = chunk >> 4;
  if (live_bytes > SIZE_MAX - chunk)
    return NULL;
  size_t total_map = live_bytes + chunk;
  unsigned char *raw = NULL;
  bool mapped = false;
#if !defined(_WIN32) && defined(MAP_ANONYMOUS)
  void *m = mmap(NULL, total_map, PROT_READ | PROT_WRITE,
                 MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (m != MAP_FAILED) {
    raw = (unsigned char *)m;
    mapped = true;
#if defined(MADV_HUGEPAGE)
    if (chunk >= ((size_t)2 << 20))
      (void)madvise(raw, total_map, MADV_HUGEPAGE);
#endif
  }
#endif
  if (!raw) {
    raw = (unsigned char *)ny_aligned_alloc(16, total_map);
    if (!raw)
      return NULL;
    memset(raw, 0, live_bytes);
  }
  unsigned char *fresh = raw + live_bytes;
  const rt_block_chunk_t *reg = rt_block_chunk_register(
      (uintptr_t)fresh, chunk, (_Atomic(uint8_t) *)raw);
  if (!reg) {
#if !defined(_WIN32) && defined(MAP_ANONYMOUS)
    if (mapped)
      munmap(raw, total_map);
    else
#endif
      ny_aligned_free(raw);
    return NULL;
  }
  rt_map_oracle_add((uintptr_t)fresh, chunk);
  tls->block_bump = fresh + bytes;
  tls->block_left = chunk - bytes;
  tls->block_cur_chunk = reg;
  tls->block_last_chunk = reg;
  if (tls->block_chunks_made < UINT32_MAX)
    tls->block_chunks_made++;
  return fresh;
}

static inline void *rt_block_bump_alloc_tls(rt_alloc_tls_t *tls, size_t bytes) {
  bytes = (bytes + 15u) & ~(size_t)15u;
  if (__builtin_expect(bytes == 0, 0))
    return NULL;
  if (__builtin_expect(tls->block_left < bytes, 0))
    return rt_block_bump_refill(tls, bytes);
  unsigned char *p = tls->block_bump;
  tls->block_bump = p + bytes;
  tls->block_left -= bytes;
  return p;
}

/*
 * Two independent heap systems, NOT interconvertible:
 *
 *   GC-traced heap: rt_malloc / rt_malloc_uninit / rt_free / rt_realloc.
 *     Each allocation carries a 32-byte header (NY_MAGIC1 + body size); the
 *     returned pointer is base+32.  rt_free inspects the header, recycles
 *     small allocations through per-size-class pools, and frees large ones.
 *
 *   Raw heap: rt_malloc_raw / rt_free_raw.
 *     A plain malloc/free with no header and no GC participation, used for
 *     unmanaged FFI/native buffers.
 *
 * Crossing the boundary is an error: free_raw on a traced pointer would free
 * the wrong address (base+32), and rt_free on a raw pointer is a silent no-op
 * (leak).  rt_free_raw detects and re-routes traced pointers; callers must
 * keep the two heaps separate.
 */
static int64_t rt_malloc_impl(int64_t size, int zero_fill) {
  int64_t n = is_int(size) ? (size >> 1) : size;
  if (__builtin_expect(n < 0, 0))
    return 0;
  size_t body = (size_t)n;
  body = (body + 15) & ~15ULL;
  size_t total = body + 32;

  int slot = ny_mem_pool_slot(total);
  size_t fill_size = (slot >= 0) ? g_pool_sizes[slot] : total;
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  void *p = NULL;
  bool bump = false;
  const rt_block_chunk_t *cached_chunk = NULL;
  if (slot >= 0 && tls->pools[slot]) {
    mem_pool_node_t *node = tls->pools[slot];
    p = node;
    cached_chunk = node->chunk;
    tls->pools[slot] = node->next;
  } else {
    if (__builtin_expect(
            atomic_load_explicit(&g_rt_fc_active, memory_order_relaxed), 0) &&
        slot >= 0)
      p = rt_fc_block_alloc(fill_size);
    if (!p && slot >= 0) {
      p = rt_block_bump_alloc_tls(tls, fill_size);
      bump = p != NULL;
    }
    if (__builtin_expect(!p, 0)) {
#if !defined(_WIN32) && defined(MADV_HUGEPAGE)
      if (fill_size >= ((size_t)2 << 20)) {
        const size_t huge = (size_t)2 << 20;
        p = ny_aligned_alloc(huge, fill_size);
        if (p)
          (void)madvise(p, fill_size, MADV_HUGEPAGE);
      } else
#endif
      {
        p = ny_aligned_alloc(16, fill_size);
      }
    }
  }

  if (__builtin_expect(!p, 0))
    return 0;

  if (zero_fill && rt_zero_init_enabled())
    memset(p, 0, fill_size);

  *(uint64_t *)p = NY_MAGIC1;
  *(uint64_t *)((char *)p + 8) = (uint64_t)((body << 1) | 1);
  /*
   * Object metadata must be initialized even when payload zeroing is off.
   * A recycled string header otherwise makes a fresh byte buffer look like
   * the previous string, including its old length.
   */
  *(uint64_t *)((char *)p + 16) = 0;
  *(uint64_t *)((char *)p + 24) = 0;

  int64_t res = (int64_t)(uintptr_t)((char *)p + 32);
  rt_alloc_count_bump(tls);
  if (__builtin_expect(bump, 1)) {
    rt_block_chunk_live_set(tls->block_cur_chunk, (uintptr_t)res, 1u);
    rt_managed_ptr_cache_invalidate((uintptr_t)res);
  } else if (__builtin_expect(cached_chunk != NULL, 1)) {
    rt_block_chunk_live_set(cached_chunk, (uintptr_t)res, 1u);
    rt_managed_ptr_cache_invalidate((uintptr_t)res);
  } else {
    const rt_block_chunk_t *chunk = rt_block_chunk_find((uintptr_t)res);
    if (chunk) {
      rt_block_chunk_live_set(chunk, (uintptr_t)res, 1u);
      rt_managed_ptr_cache_invalidate((uintptr_t)res);
    } else {
      rt_map_oracle_add((uintptr_t)p, (size_t)total);
      rt_managed_ptr_register((uintptr_t)res);
    }
  }
  if (__builtin_expect(g_rc_enabled != 0, 0))
    rt_rc_adopt_new(res);
  rt_fc_track((uintptr_t)res, RT_FC_KIND_MANAGED, total);
  if (__builtin_expect(total > 1024 * 1024 && mem_trace_enabled(), 0)) {
    fprintf(stderr, "[mem] large alloc %p (body=%zu, total=%zu)\n",
            (void *)(uintptr_t)res, body, total);
  }
  return res;
}

int64_t rt_malloc(int64_t size) { return rt_malloc_impl(size, 1); }

int64_t rt_malloc_uninit(int64_t size) { return rt_malloc_impl(size, 0); }

int64_t rt_malloc_i64(int64_t size) {
  if (__builtin_expect(size < 0, 0))
    return 0;
  if (__builtin_expect(rt_oom_inject(), 0))
    return 0;
  if (__builtin_expect(sh_enabled(), 0))
    return sh_traced_alloc((size_t)size);
  size_t body = (size_t)size;
  body = (body + 15) & ~15ULL;
  size_t total = body + 32;

  int slot = ny_mem_pool_slot(total);
  size_t fill_size = (slot >= 0) ? g_pool_sizes[slot] : total;
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  void *p = NULL;
  bool bump = false;
  const rt_block_chunk_t *cached_chunk = NULL;
  if (slot >= 0 && tls->pools[slot]) {
    mem_pool_node_t *node = tls->pools[slot];
    p = node;
    cached_chunk = node->chunk;
    tls->pools[slot] = node->next;
  } else {
    if (__builtin_expect(
            atomic_load_explicit(&g_rt_fc_active, memory_order_relaxed), 0) &&
        slot >= 0)
      p = rt_fc_block_alloc(fill_size);
    if (!p && slot >= 0) {
      p = rt_block_bump_alloc_tls(tls, fill_size);
      bump = p != NULL;
    }
    if (__builtin_expect(!p, 0)) {
#if !defined(_WIN32) && defined(MADV_HUGEPAGE)
      if (fill_size >= ((size_t)2 << 20)) {
        const size_t huge = (size_t)2 << 20;
        p = ny_aligned_alloc(huge, fill_size);
        if (p)
          (void)madvise(p, fill_size, MADV_HUGEPAGE);
      } else
#endif
      {
        p = ny_aligned_alloc(16, fill_size);
      }
    }
  }

  if (__builtin_expect(!p, 0))
    return 0;

  if (rt_zero_init_enabled())
    memset(p, 0, fill_size);

  *(uint64_t *)p = NY_MAGIC1;
  *(uint64_t *)((char *)p + 8) = (uint64_t)((body << 1) | 1);
  /*
   * Object metadata must be initialized even when payload zeroing is off.
   * A recycled string header otherwise makes a fresh byte buffer look like
   * the previous string, including its old length.
   */
  *(uint64_t *)((char *)p + 16) = 0;
  *(uint64_t *)((char *)p + 24) = 0;

  int64_t res = (int64_t)(uintptr_t)((char *)p + 32);
  rt_alloc_count_bump(tls);
  if (__builtin_expect(bump, 1)) {
    rt_block_chunk_live_set(tls->block_cur_chunk, (uintptr_t)res, 1u);
    rt_managed_ptr_cache_invalidate((uintptr_t)res);
  } else if (__builtin_expect(cached_chunk != NULL, 1)) {
    rt_block_chunk_live_set(cached_chunk, (uintptr_t)res, 1u);
    rt_managed_ptr_cache_invalidate((uintptr_t)res);
  } else {
    const rt_block_chunk_t *chunk = rt_block_chunk_find((uintptr_t)res);
    if (chunk) {
      rt_block_chunk_live_set(chunk, (uintptr_t)res, 1u);
      rt_managed_ptr_cache_invalidate((uintptr_t)res);
    } else {
      rt_map_oracle_add((uintptr_t)p, (size_t)total);
      rt_managed_ptr_register((uintptr_t)res);
    }
  }
  if (__builtin_expect(g_rc_enabled != 0, 0))
    rt_rc_adopt_new(res);
  if (__builtin_expect(total > 1024 * 1024 && mem_trace_enabled(), 0)) {
    fprintf(stderr, "[mem] large alloc %p (body=%zu, total=%zu)\n",
            (void *)(uintptr_t)res, body, total);
  }
  return res;
}

/*
 * The interpreter passes tagged integer offsets to runtime primitives.
 */
int64_t rt_ptr_add(int64_t ptr, int64_t offset) {
  return ptr + (is_int(offset) ? rt_untag_v(offset) : offset);
}

int64_t rt_ptr_sub(int64_t ptr, int64_t offset) {
  return ptr - (is_int(offset) ? rt_untag_v(offset) : offset);
}

/*
 * NYIR passes typed integer offsets unboxed, so it needs an explicit bridge.
 */
int64_t rt_ptr_add_i64(int64_t ptr, int64_t offset) { return ptr + offset; }
int64_t rt_ptr_sub_i64(int64_t ptr, int64_t offset) { return ptr - offset; }
/*
 * Raw pointer registry:
 *   Fast path (16-byte aligned allocations with 1 <= size <= 4096):
 *     3-level radix tree indexed by 4 KiB page number, mapping each active
 *     page to a 512-byte uint16_t[256] array (one exact byte-size slot per
 *     16-byte aligned address).  Slot writes are atomic and pages are never
 *     removed, so registration and release need no global lock once the page
 *     metadata exists.  Each thread keeps a small direct-mapped page cache in
 *     TLS; the shared radix nodes are published once under the cold lock.
 *     Adjacent malloc/calloc blocks hit the same cache line with zero hashing,
 *     zero probing, zero rehashing, and zero linked lists.
 *   Cold fallback (size == 0, size > 4096, unaligned, or >48-bit VA):
 *     Compact open-addressed hash table with backward-shift deletion.
 */
typedef struct raw_ptr_slot {
  uintptr_t ptr;
  size_t size;
} raw_ptr_slot_t;

#define RAW_PTR_FAST_MAX_SIZE 4096u
#define RAW_PTR_PAGE_SLOTS 256u
#define RAW_PTR_RADIX_BITS 12u
#define RAW_PTR_RADIX_SIZE (1u << RAW_PTR_RADIX_BITS)
#define RAW_PTR_RADIX_MASK (RAW_PTR_RADIX_SIZE - 1u)
#define RAW_PTR_PAGE_ARENA_BYTES ((size_t)2u << 20)
#define RAW_PTR_COLD_INITIAL_CAP 64u

typedef struct raw_ptr_l2 {
  _Atomic(uint16_t *) pages[RAW_PTR_RADIX_SIZE];
} raw_ptr_l2_t;

typedef struct raw_ptr_l1 {
  _Atomic(raw_ptr_l2_t *) l2[RAW_PTR_RADIX_SIZE];
} raw_ptr_l1_t;

static atomic_flag g_raw_ptr_lock = ATOMIC_FLAG_INIT;
static _Atomic(raw_ptr_l1_t *) g_raw_ptr_l0[RAW_PTR_RADIX_SIZE];
static unsigned char *g_raw_ptr_page_arena_cur = NULL;
static unsigned char *g_raw_ptr_page_arena_end = NULL;

static raw_ptr_slot_t *g_raw_cold_slots = NULL;
static size_t g_raw_cold_cap = 0;
static size_t g_raw_cold_count = 0;
static uint32_t g_raw_cold_shift = 0;
static uintptr_t g_raw_cold_range_min = UINTPTR_MAX;
static uintptr_t g_raw_cold_range_max = 0;

/*
 * Always lock: threads created outside rt_thread_start (the in-process JIT
 * compiler's workers, native library and FFI threads) also allocate, so a
 * "never multithreaded" flag cannot prove the registry is single-threaded.
 */
static inline bool raw_ptr_lock(void) {
  while (atomic_flag_test_and_set_explicit(&g_raw_ptr_lock,
                                           memory_order_acquire)) {
  }
  return true;
}

static inline void raw_ptr_unlock(bool locked) {
  if (locked)
    atomic_flag_clear_explicit(&g_raw_ptr_lock, memory_order_release);
}

static inline bool raw_ptr_fast_eligible(uintptr_t p, size_t size) {
  return (p & 15u) == 0 && size >= 1u && size <= RAW_PTR_FAST_MAX_SIZE &&
         ((p >> 12) >> (RAW_PTR_RADIX_BITS * 3u)) == 0;
}

static uint16_t *raw_ptr_page_alloc_sizes(void) {
  size_t bytes = RAW_PTR_PAGE_SLOTS * sizeof(uint16_t);
#if !defined(_WIN32) && defined(MAP_ANONYMOUS)
  if ((size_t)(g_raw_ptr_page_arena_end - g_raw_ptr_page_arena_cur) < bytes) {
    void *m = mmap(NULL, RAW_PTR_PAGE_ARENA_BYTES, PROT_READ | PROT_WRITE,
                   MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (m != MAP_FAILED) {
#if defined(MADV_HUGEPAGE)
      (void)madvise(m, RAW_PTR_PAGE_ARENA_BYTES, MADV_HUGEPAGE);
#endif
      g_raw_ptr_page_arena_cur = (unsigned char *)m;
      g_raw_ptr_page_arena_end = (unsigned char *)m + RAW_PTR_PAGE_ARENA_BYTES;
    }
  }
  if ((size_t)(g_raw_ptr_page_arena_end - g_raw_ptr_page_arena_cur) >= bytes) {
    uint16_t *res = (uint16_t *)(void *)g_raw_ptr_page_arena_cur;
    g_raw_ptr_page_arena_cur += bytes;
    return res;
  }
#endif
  return (uint16_t *)calloc(RAW_PTR_PAGE_SLOTS, sizeof(uint16_t));
}

static inline uint16_t *raw_ptr_page_walk(uintptr_t page) {
  size_t i0 = (size_t)((page >> (RAW_PTR_RADIX_BITS * 2u)) & RAW_PTR_RADIX_MASK);
  raw_ptr_l1_t *l1 =
      atomic_load_explicit(&g_raw_ptr_l0[i0], memory_order_acquire);
  if (!l1)
    return NULL;
  size_t i1 = (size_t)((page >> RAW_PTR_RADIX_BITS) & RAW_PTR_RADIX_MASK);
  raw_ptr_l2_t *l2 =
      atomic_load_explicit(&l1->l2[i1], memory_order_acquire);
  if (!l2)
    return NULL;
  return atomic_load_explicit(&l2->pages[(size_t)(page & RAW_PTR_RADIX_MASK)],
                              memory_order_acquire);
}

static inline uint16_t *raw_ptr_page_find(uintptr_t page) {
  if (__builtin_expect((page >> (RAW_PTR_RADIX_BITS * 3u)) != 0, 0))
    return NULL;
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  raw_ptr_page_cache_entry_t *ce =
      &tls->raw_ptr_tls_cache[page & (RAW_PTR_PAGE_CACHE_SIZE - 1u)];
  if (__builtin_expect(ce->page == page && ce->sizes != NULL, 1))
    return ce->sizes;
  uint16_t *sizes = raw_ptr_page_walk(page);
  if (sizes) {
    ce->page = page;
    ce->sizes = sizes;
  }
  return sizes;
}

static inline uint16_t *raw_ptr_page_get_or_alloc(uintptr_t page) {
  uint16_t *sizes = raw_ptr_page_find(page);
  if (sizes)
    return sizes;
  size_t i0 = (size_t)((page >> (RAW_PTR_RADIX_BITS * 2u)) & RAW_PTR_RADIX_MASK);
  raw_ptr_l1_t *l1 =
      atomic_load_explicit(&g_raw_ptr_l0[i0], memory_order_relaxed);
  if (__builtin_expect(!l1, 0)) {
    l1 = (raw_ptr_l1_t *)calloc(1, sizeof(*l1));
    if (!l1)
      return NULL;
    atomic_store_explicit(&g_raw_ptr_l0[i0], l1, memory_order_release);
  }
  size_t i1 = (size_t)((page >> RAW_PTR_RADIX_BITS) & RAW_PTR_RADIX_MASK);
  raw_ptr_l2_t *l2 = atomic_load_explicit(&l1->l2[i1], memory_order_relaxed);
  if (__builtin_expect(!l2, 0)) {
    l2 = (raw_ptr_l2_t *)calloc(1, sizeof(*l2));
    if (!l2)
      return NULL;
    atomic_store_explicit(&l1->l2[i1], l2, memory_order_release);
  }
  size_t i2 = (size_t)(page & RAW_PTR_RADIX_MASK);
  sizes = atomic_load_explicit(&l2->pages[i2], memory_order_relaxed);
  if (__builtin_expect(!sizes, 0)) {
    sizes = raw_ptr_page_alloc_sizes();
    if (!sizes)
      return NULL;
    atomic_store_explicit(&l2->pages[i2], sizes, memory_order_release);
  }
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  raw_ptr_page_cache_entry_t *ce =
      &tls->raw_ptr_tls_cache[page & (RAW_PTR_PAGE_CACHE_SIZE - 1u)];
  ce->page = page;
  ce->sizes = sizes;
  return sizes;
}

static inline size_t raw_cold_hash(uintptr_t p, uint32_t shift) {
  uint64_t h = (uint64_t)p;
  h ^= h >> 16;
  return (size_t)((h * UINT64_C(11400714819323198485)) >> shift);
}

static uint32_t raw_cold_shift_for_cap(size_t cap) {
  uint32_t bits = 0;
  while (((size_t)1u << bits) < cap)
    ++bits;
  return 64u - bits;
}

static bool raw_cold_grow(void) {
  size_t new_cap =
      g_raw_cold_cap ? (g_raw_cold_cap << 1) : RAW_PTR_COLD_INITIAL_CAP;
  if (new_cap < g_raw_cold_cap)
    return false;
  raw_ptr_slot_t *new_slots =
      (raw_ptr_slot_t *)calloc(new_cap, sizeof(raw_ptr_slot_t));
  if (!new_slots)
    return false;
  uint32_t new_shift = raw_cold_shift_for_cap(new_cap);
  size_t new_mask = new_cap - 1u;
  for (size_t i = 0; i < g_raw_cold_cap; ++i) {
    uintptr_t p = g_raw_cold_slots[i].ptr;
    if (!p)
      continue;
    size_t idx = raw_cold_hash(p, new_shift);
    while (new_slots[idx].ptr)
      idx = (idx + 1u) & new_mask;
    new_slots[idx] = g_raw_cold_slots[i];
  }
  free(g_raw_cold_slots);
  g_raw_cold_slots = new_slots;
  g_raw_cold_cap = new_cap;
  g_raw_cold_shift = new_shift;
  return true;
}

static inline void raw_cold_note_range(uintptr_t p, size_t size) {
  if (!size)
    return;
  if (p < g_raw_cold_range_min)
    g_raw_cold_range_min = p;
  uintptr_t end =
      (uintptr_t)size <= UINTPTR_MAX - p ? p + (uintptr_t)size : UINTPTR_MAX;
  if (end > g_raw_cold_range_max)
    g_raw_cold_range_max = end;
}

static bool raw_cold_remove(uintptr_t p, size_t *out_size) {
  raw_ptr_slot_t *slots = g_raw_cold_slots;
  if (!slots || g_raw_cold_count == 0)
    return false;
  size_t mask = g_raw_cold_cap - 1u;
  uint32_t shift = g_raw_cold_shift;
  size_t idx = raw_cold_hash(p, shift);
  for (;;) {
    uintptr_t cur = slots[idx].ptr;
    if (!cur)
      return false;
    if (cur == p)
      break;
    idx = (idx + 1u) & mask;
  }
  if (out_size)
    *out_size = slots[idx].size;
  size_t hole = idx;
  for (;;) {
    idx = (idx + 1u) & mask;
    uintptr_t next_p = slots[idx].ptr;
    if (!next_p) {
      slots[hole].ptr = 0;
      slots[hole].size = 0;
      break;
    }
    size_t home = raw_cold_hash(next_p, shift);
    if (((idx - home) & mask) >= ((idx - hole) & mask)) {
      slots[hole] = slots[idx];
      hole = idx;
    }
  }
  --g_raw_cold_count;
  return true;
}

static void raw_cold_upsert(uintptr_t p, size_t size, bool fresh) {
  if ((g_raw_cold_count + 1u) * 10u >= g_raw_cold_cap * 7u) {
    if (!raw_cold_grow())
      return;
  }
  raw_ptr_slot_t *slots = g_raw_cold_slots;
  size_t mask = g_raw_cold_cap - 1u;
  size_t idx = raw_cold_hash(p, g_raw_cold_shift);
  if (fresh) {
    while (slots[idx].ptr)
      idx = (idx + 1u) & mask;
    slots[idx].ptr = p;
    slots[idx].size = size;
    ++g_raw_cold_count;
    raw_cold_note_range(p, size);
    return;
  }
  for (;;) {
    uintptr_t cur = slots[idx].ptr;
    if (!cur) {
      slots[idx].ptr = p;
      slots[idx].size = size;
      ++g_raw_cold_count;
      raw_cold_note_range(p, size);
      return;
    }
    if (cur == p) {
      if (size > slots[idx].size) {
        slots[idx].size = size;
        raw_cold_note_range(p, size);
      }
      return;
    }
    idx = (idx + 1u) & mask;
  }
}

static void raw_ptr_register(uintptr_t p, size_t size, bool fresh) {
  if (!p)
    return;
  if (__builtin_expect(fresh && raw_ptr_fast_eligible(p, size), 1)) {
    size_t slot = (size_t)((p & 4095u) >> 4);
    uint16_t *sizes = raw_ptr_page_find(p >> 12);
    if (__builtin_expect(sizes != NULL, 1)) {
      uint16_t existing =
          __atomic_load_n(&sizes[slot], __ATOMIC_RELAXED);
      if (fresh || size > existing)
        __atomic_store_n(&sizes[slot], (uint16_t)size, __ATOMIC_RELAXED);
      return;
    }
    /*
     * The page metadata is immutable once published, so only its first use
     * needs the lock.  Re-check under the lock because another thread may
     * have installed it in the meantime.
     */
    raw_ptr_lock();
    sizes = raw_ptr_page_get_or_alloc(p >> 12);
    if (__builtin_expect(sizes != NULL, 1)) {
      __atomic_store_n(&sizes[slot], (uint16_t)size, __ATOMIC_RELAXED);
      raw_ptr_unlock(true);
      return;
    }
    raw_cold_upsert(p, size, true);
    raw_ptr_unlock(true);
    return;
  }
  bool locked = raw_ptr_lock();
  if (__builtin_expect(raw_ptr_fast_eligible(p, size), 1)) {
    if (!fresh && g_raw_cold_count > 0) {
      /*
       * Preserve larger existing cold-table range if already registered.
       */
      size_t mask = g_raw_cold_cap - 1u;
      size_t idx = raw_cold_hash(p, g_raw_cold_shift);
      for (;;) {
        uintptr_t cur = g_raw_cold_slots[idx].ptr;
        if (!cur)
          break;
        if (cur == p) {
          if (size > g_raw_cold_slots[idx].size) {
            g_raw_cold_slots[idx].size = size;
            raw_cold_note_range(p, size);
          }
          raw_ptr_unlock(locked);
          return;
        }
        idx = (idx + 1u) & mask;
      }
    }
    uint16_t *sizes = raw_ptr_page_get_or_alloc(p >> 12);
    if (__builtin_expect(sizes != NULL, 1)) {
      size_t slot = (size_t)((p & 4095u) >> 4);
      uint16_t existing = __atomic_load_n(&sizes[slot], __ATOMIC_RELAXED);
      if (fresh || size > existing)
        __atomic_store_n(&sizes[slot], (uint16_t)size, __ATOMIC_RELAXED);
      raw_ptr_unlock(locked);
      return;
    }
  }
  if (!fresh && (p & 15u) == 0) {
    uint16_t *sizes = raw_ptr_page_find(p >> 12);
    if (sizes) {
      size_t slot = (size_t)((p & 4095u) >> 4);
      uint16_t existing = __atomic_load_n(&sizes[slot], __ATOMIC_RELAXED);
      if (existing) {
        if (size <= existing) {
          raw_ptr_unlock(locked);
          return;
        }
        __atomic_store_n(&sizes[slot], (uint16_t)0, __ATOMIC_RELAXED);
      }
    }
  }
  raw_cold_upsert(p, size, fresh);
  raw_ptr_unlock(locked);
}

void rt_raw_ptr_register(int64_t ptr) {
  raw_ptr_register((uintptr_t)ptr, 0, false);
}

void rt_raw_ptr_register_range(int64_t ptr, size_t size) {
  raw_ptr_register((uintptr_t)ptr, size, false);
}

static bool raw_ptr_unregister_sized(uintptr_t p, size_t *out_size) {
  if (!p)
    return false;
  if (__builtin_expect((p & 15u) == 0, 1)) {
    uint16_t *sizes = raw_ptr_page_find(p >> 12);
    if (__builtin_expect(sizes != NULL, 1)) {
      uint16_t *slot = &sizes[(size_t)((p & 4095u) >> 4)];
      uint16_t cur = __atomic_load_n(slot, __ATOMIC_RELAXED);
      for (;;) {
        if (cur == 0)
          break;
        if (__builtin_expect((cur & RAW_PTR_SLOT_CACHED) != 0, 0)) {
          /*
           * The block sits in a thread-local free list.  Leave the cached
           * bit set so a second free cannot hand it out twice.
           */
          return false;
        }
        if (__atomic_compare_exchange_n(slot, &cur, (uint16_t)0, false,
                                        __ATOMIC_RELAXED,
                                        __ATOMIC_RELAXED)) {
          if (out_size)
            *out_size = cur;
          return true;
        }
      }
    }
  }
  bool locked = raw_ptr_lock();
  bool found = raw_cold_remove(p, out_size);
  raw_ptr_unlock(locked);
  return found;
}

static inline bool raw_ptr_unregister(uintptr_t p) {
  return raw_ptr_unregister_sized(p, NULL);
}

/*
 * Small raw allocations (<= RT_RAW_CHUNK_MAX_ALLOC) are carved from per-thread
 * OS-zeroed mmap chunks with an inline per-16B-granule size array and recycled
 * through per-thread segregated pools (`tls->raw_pools`).
 *
 * Invariant:
 *   - Every chunk range [start, end) is registered once in `g_rt_raw_chunks`
 *     and once in `rt_map_oracle_add`, and is never handed to libc free()/realloc().
 *   - `rt_raw_ptr_registered`, `rt_raw_ptr_is_allocation_base`, `rt_free_raw`,
 *     `rt_free_direct`, and `rt_realloc_raw` all inspect `g_rt_raw_chunks`
 *     before falling back to libc or the radix/cold registry, preserving full
 *     interior-pointer provenance, odd-size exactness, double-free detection,
 *     safe-heap (`--heap=safe`), and failure-injection (`NYTRIX_FAIL_ALLOC_AFTER`).
 *   - Gated by `NYTRIX_NO_RAW_CHUNK_ALLOC=1`.
 */
static _Atomic int g_raw_chunk_alloc_disabled = -1;

#if !NY_WITH_ASAN && defined(__GNUC__) && !defined(_WIN32)
/*
 * Present only when the program links the MemorySanitizer runtime
 * (`--sanitize=memory`).  The runtime itself is not instrumented.
 */
extern void __msan_poison(const volatile void *a, size_t size)
    __attribute__((weak));
#define RT_MSAN_LINKED() (&__msan_poison != NULL)
#else
#define RT_MSAN_LINKED() 0
#endif

static inline bool raw_chunk_alloc_enabled(void) {
#if NY_WITH_ASAN
  return false;
#else
  int v = atomic_load_explicit(&g_raw_chunk_alloc_disabled,
                               memory_order_relaxed);
  if (__builtin_expect(v >= 0, 1))
    return v == 0;
  const char *e = getenv("NYTRIX_NO_RAW_CHUNK_ALLOC");
  int dis = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
  /*
   * Pooled raw chunks bypass MSan's malloc interceptor, so their bytes
   * never become poisoned and an uninitialized `load8` after `malloc_raw`
   * went unreported.  Under MSan every raw allocation takes libc.
   */
  if (RT_MSAN_LINKED())
    dis = 1;
  atomic_store_explicit(&g_raw_chunk_alloc_disabled, dis,
                        memory_order_relaxed);
  return dis == 0;
#endif
}

static RT_COLD_NOINLINE bool rt_raw_alloc_fast_init(void) {
  if (!raw_chunk_alloc_enabled() || sh_enabled()) {
    atomic_store_explicit(&g_raw_alloc_fast_state, 2u, memory_order_relaxed);
    return false;
  }
  if (atomic_load_explicit(&g_oom_budget, memory_order_relaxed) == -2) {
    const char *e = getenv("NYTRIX_FAIL_ALLOC_AFTER");
    long v = e && *e ? strtol(e, NULL, 10) : -1;
    long expected = -2;
    atomic_compare_exchange_strong(&g_oom_budget, &expected, v < 0 ? -1 : v);
  }
  if (atomic_load_explicit(&g_oom_budget, memory_order_relaxed) != -1) {
    atomic_store_explicit(&g_raw_alloc_fast_state, 2u, memory_order_relaxed);
    return false;
  }
  atomic_store_explicit(&g_raw_alloc_fast_state, 1u, memory_order_relaxed);
  return true;
}

static inline bool rt_raw_alloc_fast_ready(void) {
  /*
   * Invariant: raw-chunk bump/TLS allocation is valid iff OOM injection, safe-heap, and chunk-opt-out are all disabled.
   */
  uint32_t st =
      atomic_load_explicit(&g_raw_alloc_fast_state, memory_order_relaxed);
  if (__builtin_expect(st == 1u, 1))
    return true;
  if (__builtin_expect(st == 2u, 0))
    return false;
  return rt_raw_alloc_fast_init();
}

static inline const rt_raw_chunk_t *rt_raw_chunk_find_tls(rt_alloc_tls_t *tls,
                                                          uintptr_t p) {
  const rt_raw_chunk_t *last = tls->raw_last_chunk;
  if (__builtin_expect(last != NULL && p >= last->start && p < last->end, 1))
    return last;
  size_t n = atomic_load_explicit(&g_rt_raw_chunk_n, memory_order_acquire);
  for (size_t i = n; i-- > 0;) {
    const rt_raw_chunk_t *c = &g_rt_raw_chunks[i];
    if (p >= c->start && p < c->end) {
      tls->raw_last_chunk = c;
      return c;
    }
  }
  return NULL;
}

static inline const rt_raw_chunk_t *rt_raw_chunk_find(uintptr_t p) {
  size_t n = atomic_load_explicit(&g_rt_raw_chunk_n, memory_order_acquire);
  if (__builtin_expect(n == 0, 1))
    return NULL;
  return rt_raw_chunk_find_tls(rt_alloc_tls_get(), p);
}

static const rt_raw_chunk_t *
rt_raw_chunk_register(uintptr_t start, size_t bytes, _Atomic(uint16_t) *sizes) {
  const rt_raw_chunk_t *reg = NULL;
  while (atomic_flag_test_and_set_explicit(&g_rt_raw_chunk_lock,
                                           memory_order_acquire)) {
  }
  size_t n = atomic_load_explicit(&g_rt_raw_chunk_n, memory_order_relaxed);
  if (n < RT_RAW_CHUNK_MAX) {
    g_rt_raw_chunks[n].start = start;
    g_rt_raw_chunks[n].end = start + bytes;
    g_rt_raw_chunks[n].sizes = sizes;
    atomic_store_explicit(&g_rt_raw_chunk_n, n + 1, memory_order_release);
    reg = &g_rt_raw_chunks[n];
  }
  atomic_flag_clear_explicit(&g_rt_raw_chunk_lock, memory_order_release);
  return reg;
}

static RT_COLD_NOINLINE void *
rt_raw_bump_refill(rt_alloc_tls_t *tls, size_t bytes) {
  size_t chunk =
      tls->raw_chunks_made >= 1u ? (RT_RAW_CHUNK_BYTES * 4u)
                                 : ((size_t)256 << 10);
  if (chunk < bytes) {
    if (bytes > SIZE_MAX - (RT_RAW_CHUNK_BYTES - 1))
      return NULL;
    chunk = (bytes + RT_RAW_CHUNK_BYTES - 1) & ~(RT_RAW_CHUNK_BYTES - 1);
  }
  size_t sizes_bytes = (chunk >> 4) * sizeof(_Atomic(uint16_t));
  if (sizes_bytes > SIZE_MAX - chunk)
    return NULL;
  size_t total_map = sizes_bytes + chunk;
  unsigned char *raw = NULL;
  bool mapped = false;
#if !defined(_WIN32) && defined(MAP_ANONYMOUS)
  void *m = mmap(NULL, total_map, PROT_READ | PROT_WRITE,
                 MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (m != MAP_FAILED) {
    raw = (unsigned char *)m;
    mapped = true;
#if defined(MADV_HUGEPAGE)
    if (chunk >= ((size_t)2 << 20))
      (void)madvise(raw, total_map, MADV_HUGEPAGE);
#endif
  }
#endif
  if (!raw) {
    raw = (unsigned char *)ny_aligned_alloc(16, total_map);
    if (!raw)
      return NULL;
    memset(raw, 0, total_map);
  }
  unsigned char *fresh = raw + sizes_bytes;
  const rt_raw_chunk_t *reg = rt_raw_chunk_register(
      (uintptr_t)fresh, chunk, (_Atomic(uint16_t) *)raw);
  if (!reg) {
#if !defined(_WIN32) && defined(MAP_ANONYMOUS)
    if (mapped)
      munmap(raw, total_map);
    else
#endif
      ny_aligned_free(raw);
    return NULL;
  }
  rt_map_oracle_add((uintptr_t)fresh, chunk);
  tls->raw_bump = fresh + bytes;
  tls->raw_left = chunk - bytes;
  tls->raw_cur_chunk = reg;
  tls->raw_last_chunk = reg;
  if (tls->raw_chunks_made < UINT32_MAX)
    tls->raw_chunks_made++;
  return fresh;
}

static inline void rt_zero_16_aligned(void *p, size_t aligned_bytes) {
#if defined(__GNUC__) || defined(__clang__)
  __extension__ typedef uint64_t ny_v2u64_t
      __attribute__((__vector_size__(16), __may_alias__));
  ny_v2u64_t *v16 = (ny_v2u64_t *)p;
  ny_v2u64_t z16 = {0, 0};
  size_t n16 = aligned_bytes >> 4;
  for (size_t i = 0; i < n16; ++i)
    v16[i] = z16;
#else
  uint64_t *w = (uint64_t *)p;
  size_t qwords = aligned_bytes >> 3;
  for (size_t i = 0; i < qwords; ++i)
    w[i] = 0;
#endif
}

static inline int raw_alloc_cache_class(size_t size) {
  if (size < RAW_ALLOC_CACHE_MIN || size > RAW_ALLOC_CACHE_MAX)
    return -1;
  return (int)((size + 15u) >> 4);
}

static void *raw_alloc_cache_pop(size_t size) {
  int cls = raw_alloc_cache_class(size);
  if (cls < 0)
    return NULL;
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  raw_alloc_cache_node_t **link = &tls->raw_alloc_cache.head[cls];
  while (*link) {
    raw_alloc_cache_node_t *node = *link;
    if (node->size >= size) {
      *link = node->next;
      if (tls->raw_alloc_cache.depth[cls] > 0)
        tls->raw_alloc_cache.depth[cls]--;
      uintptr_t p = (uintptr_t)node;
      uint16_t *sizes = raw_ptr_page_find(p >> 12);
      if (__builtin_expect(sizes != NULL, 1)) {
        size_t slot = (size_t)((p & 4095u) >> 4);
        __atomic_store_n(&sizes[slot], (uint16_t)node->size,
                         __ATOMIC_RELAXED);
      }
      memset(node, 0, size);
      return node;
    }
    link = &node->next;
  }
  return NULL;
}

static bool raw_alloc_cache_push(void *block, size_t size) {
  int cls = raw_alloc_cache_class(size);
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  if (cls < 0 || tls->raw_alloc_cache.depth[cls] >= RAW_ALLOC_CACHE_DEPTH)
    return false;
  raw_alloc_cache_node_t *node = (raw_alloc_cache_node_t *)block;
  node->size = (uint32_t)size;
  node->next = tls->raw_alloc_cache.head[cls];
  tls->raw_alloc_cache.head[cls] = node;
  tls->raw_alloc_cache.depth[cls]++;
  return true;
}

/*
 * Claim a live small block for the cache by setting the slot's cached bit.
 * Returns 1 when claimed, 0 when the normal release path should run, and -1
 * when the block was already released into a cache (double free).
 */
static int raw_ptr_claim_for_cache(uintptr_t p, size_t *out_size) {
#if NY_WITH_ASAN
  (void)p;
  (void)out_size;
  return 0;
#else
  if (__builtin_expect((p & 15u) != 0 || sh_enabled(), 0))
    return 0;
  uint16_t *sizes = raw_ptr_page_find(p >> 12);
  if (!sizes)
    return 0;
  uint16_t *slot = &sizes[(size_t)((p & 4095u) >> 4)];
  uint16_t cur = __atomic_load_n(slot, __ATOMIC_RELAXED);
  for (;;) {
    if (cur == 0)
      return 0;
    if (__builtin_expect((cur & RAW_PTR_SLOT_CACHED) != 0, 0))
      return -1;
    if (raw_alloc_cache_class(cur) < 0)
      return 0;
    uint16_t want = (uint16_t)(cur | RAW_PTR_SLOT_CACHED);
    if (__atomic_compare_exchange_n(slot, &cur, want, false,
                                    __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {
      *out_size = cur;
      return 1;
    }
  }
#endif
}

static void raw_ptr_uncache_slot(uintptr_t p, size_t size) {
  uint16_t *sizes = raw_ptr_page_find(p >> 12);
  if (sizes) {
    size_t slot = (size_t)((p & 4095u) >> 4);
    __atomic_store_n(&sizes[slot], (uint16_t)size, __ATOMIC_RELAXED);
  }
}

bool rt_raw_ptr_unregister(int64_t ptr) {
  return raw_ptr_unregister((uintptr_t)ptr);
}

static bool raw_ptr_page_contains_interior(uintptr_t page, uintptr_t p,
                                           size_t max_slot) {
  uint16_t *sizes = raw_ptr_page_find(page);
  if (!sizes)
    return false;
  uintptr_t page_base = page << 12;
  for (size_t i = max_slot + 1u; i-- > 0;) {
    uint16_t sz = __atomic_load_n(&sizes[i], __ATOMIC_RELAXED);
    if (!sz || (sz & RAW_PTR_SLOT_CACHED))
      continue;
    uintptr_t base = page_base + (i << 4);
    if (p >= base && p - base < (uintptr_t)sz)
      return true;
  }
  return false;
}

bool rt_raw_ptr_registered(int64_t ptr) {
  uintptr_t p = (uintptr_t)ptr;
  if (!p)
    return false;
  const rt_raw_chunk_t *rc = rt_raw_chunk_find(p);
  if (rc) {
    size_t slot = (size_t)((p - rc->start) >> 4);
    if ((p & 15u) == 0) {
      uint16_t sz =
          atomic_load_explicit(&rc->sizes[slot], memory_order_relaxed);
      if (sz && !(sz & RAW_PTR_SLOT_CACHED))
        return true;
    }
    size_t max_back = (RT_RAW_CHUNK_MAX_ALLOC >> 4) - 1u;
    size_t min_slot = slot > max_back ? slot - max_back : 0u;
    for (size_t i = slot + 1u; i-- > min_slot;) {
      uint16_t sz = atomic_load_explicit(&rc->sizes[i], memory_order_relaxed);
      if (!sz || (sz & RAW_PTR_SLOT_CACHED))
        continue;
      uintptr_t base = rc->start + (i << 4);
      if (p >= base && p - base < (uintptr_t)sz)
        return true;
    }
    return false;
  }
  uintptr_t page = p >> 12;
  size_t slot = (size_t)((p & 4095u) >> 4);
  if ((p & 15u) == 0) {
    uint16_t *sizes = raw_ptr_page_find(page);
    if (sizes) {
      uint16_t sz = __atomic_load_n(&sizes[slot], __ATOMIC_RELAXED);
      if (sz && !(sz & RAW_PTR_SLOT_CACHED))
        return true;
    }
  }
  if (raw_ptr_page_contains_interior(page, p, slot) ||
      (page > 0 && raw_ptr_page_contains_interior(page - 1u, p,
                                                  RAW_PTR_PAGE_SLOTS - 1u))) {
    return true;
  }
  bool locked = raw_ptr_lock();
  bool found = false;
  if (g_raw_cold_slots && g_raw_cold_count > 0) {
    size_t cap = g_raw_cold_cap;
    size_t mask = cap - 1u;
    size_t idx = raw_cold_hash(p, g_raw_cold_shift);
    for (;;) {
      uintptr_t cur = g_raw_cold_slots[idx].ptr;
      if (!cur)
        break;
      if (cur == p) {
        found = true;
        break;
      }
      idx = (idx + 1u) & mask;
    }
    if (!found && p >= g_raw_cold_range_min && p < g_raw_cold_range_max) {
      for (size_t i = 0; i < cap; ++i) {
        uintptr_t sp = g_raw_cold_slots[i].ptr;
        size_t sz = g_raw_cold_slots[i].size;
        if (sp && sz && p >= sp && p - sp < sz) {
          found = true;
          break;
        }
      }
    }
  }
  raw_ptr_unlock(locked);
  return found;
}

static bool rt_raw_ptr_is_allocation_base(int64_t ptr) {
  uintptr_t p = (uintptr_t)ptr;
  if (!p)
    return false;
  const rt_raw_chunk_t *rc = rt_raw_chunk_find(p);
  if (rc) {
    if ((p & 15u) != 0)
      return false;
    uint16_t sz = atomic_load_explicit(&rc->sizes[(p - rc->start) >> 4],
                                       memory_order_relaxed);
    return sz && !(sz & RAW_PTR_SLOT_CACHED);
  }
  if ((p & 15u) == 0) {
    uint16_t *sizes = raw_ptr_page_find(p >> 12);
    if (sizes) {
      uint16_t sz =
          __atomic_load_n(&sizes[(size_t)((p & 4095u) >> 4)],
                          __ATOMIC_RELAXED);
      if (sz && !(sz & RAW_PTR_SLOT_CACHED))
        return true;
    }
  }
  bool locked = raw_ptr_lock();
  bool found = false;
  if (g_raw_cold_slots && g_raw_cold_count > 0) {
    size_t mask = g_raw_cold_cap - 1u;
    size_t idx = raw_cold_hash(p, g_raw_cold_shift);
    for (;;) {
      uintptr_t cur = g_raw_cold_slots[idx].ptr;
      if (!cur)
        break;
      if (cur == p) {
        found = g_raw_cold_slots[idx].size != 0;
        break;
      }
      idx = (idx + 1u) & mask;
    }
  }
  raw_ptr_unlock(locked);
  return found;
}

/*
 * Shared hook for user allocators defined elsewhere (`zalloc`): returns the
 * finished allocation, 0 for an injected failure, or -1 when neither the safe
 * heap nor failure injection applies and the caller allocates as usual.
 */
int64_t rt_user_alloc_hook(int64_t size) {
  if (__builtin_expect(rt_oom_inject(), 0))
    return 0;
  if (!sh_enabled())
    return -1;
  size_t n = size <= 0 ? 1 : (size_t)size;
  void *sp = sh_alloc(n, 0, true);
  if (!sp)
    return 0;
  raw_ptr_register((uintptr_t)sp, n, true);
  return (int64_t)(uintptr_t)sp;
}

int64_t rt_malloc_raw(int64_t size) {
  int64_t n = is_int(size) ? (size >> 1) : size;
  return rt_malloc_raw_i64(n);
}

int64_t rt_calloc_raw(int64_t size) {
  int64_t n = is_int(size) ? (size >> 1) : size;
  return rt_calloc_raw_i64(n);
}

/*
 * Native NYIR passes unboxed integer arguments, so raw allocation sizes must
 * not be classified from their low bit: an odd byte count is still raw.
 */
static __attribute__((noinline)) int64_t rt_malloc_raw_slow(size_t n) {
  if (sh_enabled()) {
    void *sp = sh_alloc(n, 0, true);
    if (!sp)
      return 0;
    memset(sp, 0xA5, n); /* uninitialized-read canary */
    raw_ptr_register((uintptr_t)sp, n, true);
    return (int64_t)(uintptr_t)sp;
  }
  void *p = malloc(n);
  if (!p)
    return 0;
  rt_map_oracle_add_fast((uintptr_t)p, n);
  /*
   * malloc cannot return the base of any still-live allocation. Skip the
   * duplicate scan used by the public registration API; this path owns a
   * freshly allocated base.
   */
  raw_ptr_register((uintptr_t)p, n, true);
  return (int64_t)(uintptr_t)p;
}

int64_t rt_malloc_raw_i64(int64_t size) {
  int64_t n = size <= 0 ? 1 : size;
  if (__builtin_expect(rt_oom_inject(), 0))
    return 0;
  if (__builtin_expect(sh_enabled() || !raw_chunk_alloc_enabled() ||
                           (size_t)n > RT_RAW_CHUNK_MAX_ALLOC,
                       0))
    return rt_malloc_raw_slow((size_t)n);
  size_t un = (size_t)n;
  size_t cls = (un + 15u) >> 4;
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  rt_raw_pool_node_t *node = tls->raw_pools[cls];
  if (node != NULL) {
    tls->raw_pools[cls] = node->next;
    const rt_raw_chunk_t *c = node->chunk;
    size_t slot = ((uintptr_t)node - c->start) >> 4;
    atomic_store_explicit(&c->sizes[slot], (uint16_t)un, memory_order_release);
    return (int64_t)(uintptr_t)node;
  }
  size_t bytes = cls << 4;
  unsigned char *p = NULL;
  if (__builtin_expect(tls->raw_left >= bytes, 1)) {
    p = tls->raw_bump;
    tls->raw_bump = p + bytes;
    tls->raw_left -= bytes;
  } else {
    p = (unsigned char *)rt_raw_bump_refill(tls, bytes);
    if (__builtin_expect(!p, 0))
      return rt_malloc_raw_slow(un);
  }
  const rt_raw_chunk_t *c = tls->raw_cur_chunk;
  size_t slot = ((uintptr_t)p - c->start) >> 4;
  atomic_store_explicit(&c->sizes[slot], (uint16_t)un, memory_order_release);
  return (int64_t)(uintptr_t)p;
}

static RT_COLD_NOINLINE int64_t rt_calloc_raw_slow(size_t n) {
  if (sh_enabled()) {
    void *sp = sh_alloc(n, 0, true);
    if (!sp)
      return 0;
    raw_ptr_register((uintptr_t)sp, n, true);
    return (int64_t)(uintptr_t)sp;
  }
  void *cached = raw_alloc_cache_pop(n);
  if (__builtin_expect(cached != NULL, 1))
    return (int64_t)(uintptr_t)cached;
  void *p = calloc(1, n);
  if (!p)
    return 0;
  rt_map_oracle_add_fast((uintptr_t)p, n);
  raw_ptr_register((uintptr_t)p, n, true);
  return (int64_t)(uintptr_t)p;
}

int64_t rt_calloc_raw_i64(int64_t size) {
  int64_t n = size <= 0 ? 1 : size;
  if (__builtin_expect(!rt_raw_alloc_fast_ready() ||
                           (size_t)n > RT_RAW_CHUNK_MAX_ALLOC,
                       0)) {
    if (__builtin_expect(rt_oom_inject(), 0))
      return 0;
    if (__builtin_expect(sh_enabled() || !raw_chunk_alloc_enabled() ||
                             (size_t)n > RT_RAW_CHUNK_MAX_ALLOC,
                         0))
      return rt_calloc_raw_slow((size_t)n);
  }
  size_t un = (size_t)n;
  size_t cls = (un + 15u) >> 4;
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  rt_raw_pool_node_t *node = tls->raw_pools[cls];
  if (node != NULL) {
    tls->raw_pools[cls] = node->next;
    const rt_raw_chunk_t *c = node->chunk;
    size_t slot = ((uintptr_t)node - c->start) >> 4;
    atomic_store_explicit(&c->sizes[slot], (uint16_t)un, memory_order_release);
    rt_zero_16_aligned(node, cls << 4);
    return (int64_t)(uintptr_t)node;
  }
  size_t bytes = cls << 4;
  unsigned char *p = NULL;
  if (__builtin_expect(tls->raw_left >= bytes, 1)) {
    p = tls->raw_bump;
    tls->raw_bump = p + bytes;
    tls->raw_left -= bytes;
  } else {
    p = (unsigned char *)rt_raw_bump_refill(tls, bytes);
    if (__builtin_expect(!p, 0))
      return rt_calloc_raw_slow(un);
  }
  const rt_raw_chunk_t *c = tls->raw_cur_chunk;
  size_t slot = ((uintptr_t)p - c->start) >> 4;
  atomic_store_explicit(&c->sizes[slot], (uint16_t)un, memory_order_release);
  return (int64_t)(uintptr_t)p;
}

int64_t rt_ptr_key(int64_t ptr) {
  char buf[32];
  int n = snprintf(buf, sizeof(buf), "0x%016" PRIx64, (uint64_t)(uintptr_t)ptr);
  if (n <= 0)
    return rt_alloc_string("0x0000000000000000");
  if ((size_t)n >= sizeof(buf))
    n = (int)sizeof(buf) - 1;
  return rt_alloc_string_len(buf, (size_t)n);
}

int64_t rt_free_raw(int64_t ptr);

static int64_t rt_free_direct(int64_t ptr) {
  ptr = sh_normalize(ptr);
  if (g_sh_cap) {
    sh_check_double_free((uintptr_t)ptr);
    if (sh_owns((uintptr_t)ptr)) {
      if (is_heap_ptr(ptr))
        rt_managed_ptr_unregister((uintptr_t)ptr);
      else
        raw_ptr_unregister((uintptr_t)ptr);
      return sh_release((uintptr_t)ptr) > 0;
    }
  }
  /*
   * Invalidate interned-string entries before the pool can recycle this
   * address. Keep this in the common release path so rt_release_owned and
   * ordinary rt_free obey the same lifetime rule.
   */
  rt_str_forget_pointer(ptr);
  if (is_heap_ptr(ptr)) {
    if (__builtin_expect(
            atomic_load_explicit(&g_rt_gc_heap_used, memory_order_relaxed) != 0,
            0) &&
        !rt_block_chunk_find((uintptr_t)ptr) &&
        !rt_raw_chunk_find((uintptr_t)ptr) &&
        rt_gc_owns_pointer((uintptr_t)ptr))
      return 0; /* GC-owned object: the collector frees it, never the pool. */
    void *base = (char *)(uintptr_t)ptr - 32;
    if (*(int64_t *)((char *)base + 24) == TAG_BIGINT &&
        *(uint64_t *)((char *)base + 16) != 0)
      return 0;
    const rt_block_chunk_t *chunk =
        rt_managed_ptr_unregister_chunk((uintptr_t)ptr);
    if (mem_trace_enabled()) {
      size_t body = *(uint64_t *)((char *)base + 8);
      if (body & 1)
        body >>= 1;
      if (body > 1024 * 1024) {
        fprintf(stderr, "[mem] large free  %p (body=%zu)\n",
                (void *)(uintptr_t)ptr, body);
      }
    }
    size_t body = *(uint64_t *)((char *)base + 8);
    if (body & 1)
      body >>= 1;
    size_t total = ((body + 15) & ~15ULL) + 32;
    int slot = ny_mem_pool_slot(total);
    if (slot >= 0) {
      mem_pool_node_t *node = (mem_pool_node_t *)base;
      rt_alloc_tls_t *tls = rt_alloc_tls_get();
      node->chunk = chunk;
      node->next = tls->pools[slot];
      tls->pools[slot] = node;
      return 1;
    }
    if (rt_fc_hold_aligned(base))
      return 1;
#ifndef _WIN32
    rt_oracle_before_release(base);
#endif
    ny_aligned_free(base);
    return 1;
  } else if (rt_raw_chunk_find((uintptr_t)ptr) != NULL) {
    return rt_free_raw(ptr);
  } else if (raw_ptr_unregister((uintptr_t)ptr)) {
    rt_oracle_free((void *)(uintptr_t)ptr);
    return 1;
  } else if (is_v_flt(ptr)) {
    rt_flt_free(ptr);
    return 1;
  }
  return 0;
}

#ifdef __linux__
#include <fcntl.h>
/*
 * Writing a byte from `p` into a pipe makes the kernel read it the way the
 * program would: device memory mapped with VM_IO/VM_PFNMAP copies fine,
 * while an unmapped or PROT_NONE page fails with EFAULT. The byte is read
 * back at once; with several threads probing, any byte drains any other.
 */
int rt_addr_probe_copy(uintptr_t p) {
  static _Atomic int fds_state = 0; /* 0 = unopened, 1 = open, -1 = failed */
  static int fds[2] = {-1, -1};
  static pthread_mutex_t open_lock = PTHREAD_MUTEX_INITIALIZER;
  unsigned char vec = 0;
  /*
   * Unmapped is the common failure; answer it without the pipe.
   */
  if (mincore((void *)(p & ~(uintptr_t)4095u), 4096, &vec) != 0)
    return 0;
  int state = atomic_load_explicit(&fds_state, memory_order_acquire);
  if (state == 0) {
    pthread_mutex_lock(&open_lock);
    state = atomic_load_explicit(&fds_state, memory_order_relaxed);
    if (state == 0) {
      state = pipe2(fds, O_CLOEXEC | O_NONBLOCK) == 0 ? 1 : -1;
      atomic_store_explicit(&fds_state, state, memory_order_release);
    }
    pthread_mutex_unlock(&open_lock);
  }
  if (state < 0)
    return 0; /* keep the old, conservative answer */
  int saved_errno = errno;
  int ok = 0;
  for (int attempt = 0; attempt < 2; ++attempt) {
    ssize_t wrote = write(fds[1], (const void *)p, 1);
    if (wrote == 1) {
      ok = 1;
      break;
    }
    if (errno != EAGAIN)
      break;
    /*
     * Full from other threads' bytes: drain and try once more.
     */
    unsigned char sink[256];
    while (read(fds[0], sink, sizeof(sink)) > 0) {
    }
  }
  if (ok) {
    unsigned char back;
    (void)read(fds[0], &back, 1);
  }
  errno = saved_errno;
  return ok;
}

/*
 * Rare fallback for header reads. A private pipe keeps concurrent probes
 * isolated. A partial write, an unreadable page or an exhausted fd table
 * simply fails classification.
 */
int rt_probe_read_copy(uintptr_t p, void *out, size_t n) {
  if (!out || !n || n > sizeof(uint64_t))
    return 0;
  int saved_errno = errno;
  /*
   * Unmapped is the common failure; answer it without a pipe.
   */
  unsigned char vec[2];
  uintptr_t first = p & ~(uintptr_t)4095u;
  if (sysconf(_SC_PAGESIZE) == 4096 &&
      mincore((void *)first, ((p + n - 1) & ~(uintptr_t)4095u) - first + 4096,
              vec) != 0) {
    errno = saved_errno;
    return 0;
  }
  int fds[2];
  int ok = 0;
  if (pipe2(fds, O_CLOEXEC | O_NONBLOCK) == 0) {
    ok = write(fds[1], (const void *)p, n) == (ssize_t)n &&
         read(fds[0], out, n) == (ssize_t)n;
    close(fds[0]);
    close(fds[1]);
  }
  errno = saved_errno;
  return ok;
}

_Atomic pid_t g_rt_cached_pid = 0;

static void rt_reset_cached_pid(void) {
  atomic_store_explicit(&g_rt_cached_pid, 0, memory_order_relaxed);
}

pid_t rt_cached_pid_slow(void) {
  static _Atomic int atfork_registered = 0;
  if (atomic_exchange_explicit(&atfork_registered, 1, memory_order_relaxed) ==
      0) {
    (void)pthread_atfork(NULL, NULL, rt_reset_cached_pid);
  }
  pid_t p = getpid();
  atomic_store_explicit(&g_rt_cached_pid, p, memory_order_relaxed);
  return p;
}
#endif

/*
 * Bumped by every free when NYTRIX_MEM_FREE_EPOCH=1 is enabled; default skips
 * the global atomic RMW because no runtime cache currently consumes it.
 */
_Atomic uint64_t rt_mem_free_epoch = 0;
static int g_rt_mem_free_epoch_enabled = -1;

static inline bool rt_mem_free_epoch_enabled(void) {
  if (__builtin_expect(g_rt_mem_free_epoch_enabled < 0, 0)) {
    const char *e = getenv("NYTRIX_MEM_FREE_EPOCH");
    g_rt_mem_free_epoch_enabled = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
  }
  return g_rt_mem_free_epoch_enabled != 0;
}

int64_t rt_free(int64_t ptr) {
  rt_fc_site_note_free((uintptr_t)ptr);
  if (__builtin_expect(rt_mem_free_epoch_enabled(), 0))
    atomic_fetch_add_explicit(&rt_mem_free_epoch, 1, memory_order_release);
  ptr = sh_normalize(ptr);
  if (g_sh_cap)
    sh_check_double_free((uintptr_t)ptr);
  if (is_heap_ptr(ptr)) {
    int64_t closure = rt_untag_v(ptr);
    if (closure && *(int64_t *)((uintptr_t)closure - 8) == TAG_CLOSURE)
      rt_closure_abi_forget((uintptr_t)closure);
    rt_rc_forget(ptr);
  }
  return rt_free_direct(ptr);
}

bool rt_bigint_cache_allowed(void) {
  return !rt_rc_enabled() && g_sh_cap == 0 &&
         !atomic_load_explicit(&g_rt_fc_active, memory_order_relaxed);
}

/*
 * rt_free_local's string case: release a managed string the compiler proved
 * dead, only when it carries the concatenation mark (RT_STR_OWNED_SLACK):
 * interned strings, literals and small inline strings never do, so a name
 * that may also hold one of those is released only when it holds the
 * concatenation result.
 */
int64_t rt_free_long_str(int64_t ptr) {
  if (!ptr || (ptr & 7))
    return 0;
  if (__builtin_expect(rt_rc_enabled() || g_sh_cap != 0, 0))
    return 0;
  uintptr_t uptr = (uintptr_t)ptr;
  const rt_block_chunk_t *chunk = rt_block_chunk_find(uptr);
  if (chunk) {
    if ((uptr & 15u) != 0 || !rt_block_chunk_live_get(chunk, uptr))
      return 0;
  } else if (!rt_heap_ptr_registry_has_fast(uptr)) {
    return 0;
  }
  const char *base = (const char *)uptr - 32;
  if (*(const uint64_t *)base != NY_MAGIC1 ||
      *(const int64_t *)(base + 24) != TAG_STR)
    return 0;
  int64_t len_word = *(const int64_t *)(base + 16);
  uint64_t body_word = *(const uint64_t *)(base + 8);
  if (!(len_word & 1) || !(body_word & 1))
    return 0;
  uint64_t len = (uint64_t)(len_word >> 1), body = body_word >> 1;
  if (len <= RT_SSO_MAX || body < len + 1 + RT_STR_OWNED_SLACK)
    return 0;
  rt_str_forget_not_interned = true;
  rt_free(ptr);
  rt_str_forget_not_interned = false;
  return 1;
}

/*
 * rt_free_local's managed-object case: release a TAG_RANGE, TAG_BYTES,
 * TAG_OK, or TAG_ERR allocation that the compiler proved non-escaping and dead.
 */
int64_t rt_free_local_managed(int64_t ptr) {
  if (!ptr || (ptr & 7))
    return 0;
  if (__builtin_expect(rt_rc_enabled() || g_sh_cap != 0, 0))
    return 0;
  uintptr_t uptr = (uintptr_t)ptr;
  const rt_block_chunk_t *chunk = rt_block_chunk_find(uptr);
  if (chunk) {
    if ((uptr & 15u) != 0 || !rt_block_chunk_live_get(chunk, uptr))
      return 0;
  } else if (!rt_heap_ptr_registry_has_fast(uptr)) {
    return 0;
  }
  const char *base = (const char *)uptr - 32;
  if (*(const uint64_t *)base != NY_MAGIC1)
    return 0;
  int64_t tag = *(const int64_t *)(base + 24);
  if (tag != TAG_RANGE && tag != TAG_BYTES && tag != TAG_OK && tag != TAG_ERR)
    return 0;
  rt_fc_site_note_free(uptr);
  rt_free(ptr);
  return 1;
}

/*
 * Fast-path recycler emitted by nyr_temp_recycle for non-escaping BigInt and
 * BigFloat temporaries. Checks alignment, chunk/registry liveness, magic,
 * tag, and immortal singleton flag (header offset +16) before pushing directly
 * back onto the thread-local pool.
 */
int64_t rt_free_temp(int64_t ptr) {
  if (!ptr || (ptr & 7))
    return 0;
  if (__builtin_expect(rt_rc_enabled() || g_sh_cap != 0, 0))
    return 0;
  uintptr_t uptr = (uintptr_t)ptr;
  const rt_block_chunk_t *chunk = rt_block_chunk_find(uptr);
  if (__builtin_expect(chunk != NULL, 1)) {
    if (__builtin_expect((uptr & 15u) != 0 ||
                             !rt_block_chunk_live_get(chunk, uptr),
                         0))
      return 0;
  } else {
    if (!rt_heap_ptr_registry_has_fast(uptr))
      return 0;
  }
  void *base = (char *)uptr - 32;
  if (*(uint64_t *)base != NY_MAGIC1)
    return 0;
  int64_t tag = *(int64_t *)((char *)base + 24);
  if (tag != TAG_BIGINT && tag != TAG_BIGFLOAT)
    return 0;
  if (tag == TAG_BIGINT && *(uint64_t *)((char *)base + 16) != 0)
    return 0;
  if (__builtin_expect(chunk != NULL, 1)) {
    rt_block_chunk_live_set(chunk, uptr, 0u);
    rt_managed_ptr_cache_invalidate(uptr);
  } else {
    (void)rt_managed_ptr_unregister_chunk(uptr);
  }
  size_t body = *(uint64_t *)((char *)base + 8);
  if (body & 1)
    body >>= 1;
  size_t total = ((body + 15) & ~15ULL) + 32;
  int slot = ny_mem_pool_slot(total);
  if (slot >= 0) {
    mem_pool_node_t *node = (mem_pool_node_t *)base;
    rt_alloc_tls_t *tls = rt_alloc_tls_get();
    node->chunk = chunk;
    node->next = tls->pools[slot];
    tls->pools[slot] = node;
    return 1;
  }
#ifndef _WIN32
  rt_oracle_before_release(base);
#endif
  ny_aligned_free(base);
  return 1;
}

/*
 * Body bytes of `ptr` when rt_free_temp would recycle it as a `tag` object
 * (chunk-backed, live, magic, tag, not immortal), else 0. Nothing changes:
 * a caller that has proven `ptr` dead may overwrite its payload in place
 * instead of freeing it and allocating the next result.
 */
static size_t rt_temp_reuse_header(uintptr_t uptr, int64_t tag) {
  const char *base = (const char *)uptr - 32;
  if (*(const uint64_t *)base != NY_MAGIC1 ||
      *(const int64_t *)(base + 24) != tag ||
      *(const uint64_t *)(base + 16) != 0)
    return 0;
  size_t body = *(const uint64_t *)(base + 8);
  if (body & 1)
    body >>= 1;
  return body;
}

static __attribute__((noinline)) size_t rt_temp_reuse_bytes_slow(int64_t ptr,
                                                                 int64_t tag) {
  if (rt_rc_enabled() || g_sh_cap != 0)
    return 0;
  uintptr_t uptr = (uintptr_t)ptr;
  const rt_block_chunk_t *chunk = rt_block_chunk_find(uptr);
  if (!chunk || !rt_block_chunk_live_get(chunk, uptr))
    return 0;
  return rt_temp_reuse_header(uptr, tag);
}

size_t rt_temp_reuse_bytes(int64_t ptr, int64_t tag) {
  if (!ptr || (ptr & 15))
    return 0;
  uintptr_t uptr = (uintptr_t)ptr;
  uintptr_t c_end =
      atomic_load_explicit(&g_rt_chunk0_end, memory_order_acquire);
  uintptr_t c_start =
      atomic_load_explicit(&g_rt_chunk0_start, memory_order_relaxed);
  /*
   * First chunk with the policy flags already settled: no lookup.
   */
  if (__builtin_expect(uptr - c_start < c_end - c_start && g_rc_enabled == 0 &&
                           g_sh_cap == 0,
                       1)) {
    const _Atomic(uint8_t) *live =
        (const _Atomic(uint8_t) *)atomic_load_explicit(&g_rt_chunk0_live,
                                                       memory_order_relaxed);
    if (!atomic_load_explicit(&live[(uptr - c_start) >> 4],
                              memory_order_acquire))
      return 0;
    return rt_temp_reuse_header(uptr, tag);
  }
  return rt_temp_reuse_bytes_slow(ptr, tag);
}

int64_t rt_free_temp_guard1(int64_t ptr, int64_t g0) {
  if (!ptr || ptr == g0)
    return 0;
  return rt_free_temp(ptr);
}

int64_t rt_free_temp_guard2(int64_t ptr, int64_t g0, int64_t g1) {
  if (!ptr || ptr == g0 || ptr == g1)
    return 0;
  return rt_free_temp(ptr);
}

int64_t rt_free_temp_guard3(int64_t ptr, int64_t g0, int64_t g1, int64_t g2) {
  if (!ptr || ptr == g0 || ptr == g1 || ptr == g2)
    return 0;
  return rt_free_temp(ptr);
}

int64_t rt_free_temp_loop(int64_t old_v, int64_t init_v, int64_t next_v,
                           int64_t owned) {
  if (!owned || !old_v || old_v == init_v || old_v == next_v)
    return 0;
  return rt_free_temp(old_v);
}

static RT_COLD_NOINLINE int64_t rt_free_raw_slow(int64_t ptr) {
  if (g_sh_cap) {
    ptr = sh_normalize(ptr);
    if (!ptr)
      return 1;
    sh_check_double_free((uintptr_t)ptr);
    if (sh_owns((uintptr_t)ptr)) {
      if (is_heap_ptr(ptr))
        rt_managed_ptr_unregister((uintptr_t)ptr);
      else
        raw_ptr_unregister((uintptr_t)ptr);
      return sh_release((uintptr_t)ptr) > 0;
    }
  }
  size_t cache_size = 0;
  int cache_state = raw_ptr_claim_for_cache((uintptr_t)ptr, &cache_size);
  if (__builtin_expect(cache_state > 0, 1)) {
    if (__builtin_expect(raw_alloc_cache_push((void *)(uintptr_t)ptr,
                                              cache_size),
                         1))
      return 1;
    raw_ptr_uncache_slot((uintptr_t)ptr, cache_size);
    free((void *)(uintptr_t)ptr);
    return 1;
  }
  if (__builtin_expect(cache_state < 0, 0))
    return 0; /* already in a thread-local free list */
  size_t raw_size = 0;
  if (raw_ptr_unregister_sized((uintptr_t)ptr, &raw_size)) {
    if (raw_size > 0 && raw_size <= (RT_ORACLE_FORGET_MIN >> 1))
      free((void *)(uintptr_t)ptr);
    else
      rt_oracle_free((void *)(uintptr_t)ptr);
    return 1;
  }
  int tbuf_release = rt_tbuf_release_handle(ptr);
  if (tbuf_release > 0) {
    rt_oracle_free((void *)((uintptr_t)ptr - RT_NATIVE_TBUF_HEADER));
    return 1;
  }
  if (tbuf_release < 0) {
    fprintf(stderr,
            "[mem] free_raw ignored a statically registered typed buffer\n");
    return 0;
  }
  /*
   * Provenance comes from allocator registries; pointer contents are never
   * consulted to distinguish the two allocation families.
   */
  if (is_heap_ptr(ptr)) {
    fprintf(stderr,
            "[mem] cross-system free: GC-traced pointer passed to free_raw; "
            "rerouting to rt_free\n");
    return rt_free(ptr);
  }
  return 0;
}

static inline bool rt_raw_free_relaxed_disabled(void) {
  /*
   * Invariant: TLS raw-pool nodes are recycled on the owning thread; a release store of CACHED preserves double-free detection without a locked CAS.
   */
  static _Atomic int disabled = -1;
  int cached = atomic_load_explicit(&disabled, memory_order_relaxed);
  if (__builtin_expect(cached < 0, 0)) {
    const char *env = getenv("NYTRIX_NO_RAW_FREE_RELAXED");
    cached = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&disabled, cached, memory_order_relaxed);
  }
  return cached != 0;
}

static RT_COLD_NOINLINE bool rt_raw_free_fast_init(void) {
  if (rt_mem_free_epoch_enabled() || g_sh_cap != 0 ||
      !raw_chunk_alloc_enabled() || rt_raw_free_relaxed_disabled()) {
    atomic_store_explicit(&g_raw_free_fast_state, 2u, memory_order_relaxed);
    return false;
  }
  atomic_store_explicit(&g_raw_free_fast_state, 1u, memory_order_relaxed);
  return true;
}

static inline bool rt_raw_free_fast_ready(void) {
  /*
   * Invariant: raw-chunk TLS free fast path holds iff free-epoch, safe-heap, chunk-opt-out, and relaxed-free-opt-out are all inactive.
   */
  uint32_t st =
      atomic_load_explicit(&g_raw_free_fast_state, memory_order_relaxed);
  if (__builtin_expect(st == 1u, 1))
    return true;
  if (__builtin_expect(st == 2u, 0))
    return false;
  return rt_raw_free_fast_init();
}

int64_t rt_free_raw(int64_t ptr) {
  if (__builtin_expect(rt_raw_free_fast_ready(), 1)) {
    if (!ptr)
      return 1;
    if (__builtin_expect((ptr & 15) == 0, 1)) {
      rt_alloc_tls_t *tls = rt_alloc_tls_get();
      const rt_raw_chunk_t *c = rt_raw_chunk_find_tls(tls, (uintptr_t)ptr);
      if (__builtin_expect(c != NULL, 1)) {
        size_t slot = ((uintptr_t)ptr - c->start) >> 4;
        uint16_t cur =
            atomic_load_explicit(&c->sizes[slot], memory_order_relaxed);
        if (__builtin_expect(cur == 0 || (cur & RAW_PTR_SLOT_CACHED) != 0, 0))
          return 0;
        size_t cls = ((size_t)cur + 15u) >> 4;
        if (__builtin_expect(cls == 0 || cls >= RT_RAW_CHUNK_CLASSES, 0))
          return 0;
        atomic_store_explicit(&c->sizes[slot],
                              (uint16_t)(cur | RAW_PTR_SLOT_CACHED),
                              memory_order_release);
        rt_raw_pool_node_t *node = (rt_raw_pool_node_t *)(uintptr_t)ptr;
        node->next = tls->raw_pools[cls];
        node->chunk = c;
        tls->raw_pools[cls] = node;
        return 1;
      }
    }
    return rt_free_raw_slow(ptr);
  }
  if (__builtin_expect(rt_mem_free_epoch_enabled(), 0))
    atomic_fetch_add_explicit(&rt_mem_free_epoch, 1, memory_order_release);
  if (__builtin_expect(g_sh_cap != 0, 0))
    return rt_free_raw_slow(ptr);
  if (!ptr)
    return 1;
  if (__builtin_expect((ptr & 15) == 0 && raw_chunk_alloc_enabled(), 1)) {
    rt_alloc_tls_t *tls = rt_alloc_tls_get();
    const rt_raw_chunk_t *c = rt_raw_chunk_find_tls(tls, (uintptr_t)ptr);
    if (__builtin_expect(c != NULL, 1)) {
      size_t slot = ((uintptr_t)ptr - c->start) >> 4;
      uint16_t cur = atomic_load_explicit(&c->sizes[slot], memory_order_relaxed);
      if (__builtin_expect(cur == 0 || (cur & RAW_PTR_SLOT_CACHED) != 0, 0))
        return 0;
      uint16_t want = (uint16_t)(cur | RAW_PTR_SLOT_CACHED);
      if (!rt_raw_free_relaxed_disabled()) {
        atomic_store_explicit(&c->sizes[slot], want, memory_order_release);
      } else if (__builtin_expect(!atomic_compare_exchange_strong_explicit(
                                     &c->sizes[slot], &cur, want,
                                     memory_order_relaxed,
                                     memory_order_relaxed),
                                 0)) {
        return 0;
      }
      size_t cls = ((size_t)cur + 15u) >> 4;
      if (__builtin_expect(cls == 0 || cls >= RT_RAW_CHUNK_CLASSES, 0))
        return 0;
      rt_raw_pool_node_t *node = (rt_raw_pool_node_t *)(uintptr_t)ptr;
      node->next = tls->raw_pools[cls];
      node->chunk = c;
      tls->raw_pools[cls] = node;
      return 1;
    }
  }
  return rt_free_raw_slow(ptr);
}

int64_t rt_retain_owned(int64_t ptr) {
  if (!rt_rc_enabled() || !is_heap_ptr(ptr))
    return ptr;
  uintptr_t p = (uintptr_t)ptr;
  rt_rc_lock();
  ny_rc_entry_t **slot = NULL;
  ny_rc_entry_t *entry = rt_rc_find_locked(p, &slot);
  if (entry) {
    entry->count++;
  } else {
    entry = (ny_rc_entry_t *)calloc(1, sizeof(*entry));
    if (entry) {
      entry->ptr = p;
      entry->count = 1;
      entry->next = *slot;
      *slot = entry;
    }
  }
  rt_rc_unlock();
  return ptr;
}

int64_t rt_release_owned(int64_t ptr) {
  if (!rt_rc_enabled())
    return rt_free(ptr);
  if (!is_heap_ptr(ptr)) {
    if (is_v_flt(ptr))
      return rt_free(ptr);
    return 0;
  }
  uintptr_t p = (uintptr_t)ptr;
  bool should_free = false;
  rt_rc_lock();
  ny_rc_entry_t **slot = NULL;
  ny_rc_entry_t *entry = rt_rc_find_locked(p, &slot);
  if (!entry) {
    should_free = true;
  } else if (entry->count <= 1) {
    *slot = entry->next;
    free(entry);
    should_free = true;
  } else {
    entry->count--;
  }
  rt_rc_unlock();
  return should_free ? rt_free_direct(ptr) : 1;
}

int64_t rt_rc_count(int64_t ptr) {
  if (!rt_rc_enabled() || !is_heap_ptr(ptr))
    return 0;
  uint64_t count = 0;
  uintptr_t p = (uintptr_t)ptr;
  rt_rc_lock();
  ny_rc_entry_t *entry = rt_rc_find_locked(p, NULL);
  if (entry)
    count = entry->count;
  rt_rc_unlock();
  return (int64_t)((count << 1) | 1u);
}

int64_t rt_drop_owned(int64_t ptr) { return rt_release_owned(ptr); }

int64_t rt_drop_owned_slot(int64_t slot_ptr) {
  if (!is_ptr(slot_ptr))
    return 0;
  int64_t *slot = (int64_t *)(uintptr_t)slot_ptr;
  int64_t v = *slot;
  *slot = 0;
  return rt_drop_owned(v);
}

uint64_t rt_alloc_count_total(void) {
  return (uint64_t)atomic_load_explicit(&g_ny_alloc_count,
                                        memory_order_relaxed) +
         RT_OWNER_ALLOC_COUNT();
}

int64_t rt_pool_release(void) {
  int64_t freed_count = 0;
  rt_alloc_tls_t *tls = rt_alloc_tls_get();
  for (size_t i = 0; i < NUM_POOLS; i++) {
    mem_pool_node_t *node = tls->pools[i];
    tls->pools[i] = NULL;
    while (node) {
      mem_pool_node_t *next = node->next;
      if (rt_block_chunk_owns((uintptr_t)node))
        ; /* carved from a bump chunk; released with the chunk */
      else if (rt_fc_pool_owns(node))
        rt_fc_block_free(node, g_pool_sizes[i]);
      else
        ny_aligned_free(node);
      freed_count++;
      node = next;
    }
  }
  return rt_tag_v(freed_count);
}

/*
 * Native AOT entries can return directly to the host CRT. Report requested
 * counters at process exit as well as explicit runtime cleanup, once only.
 */
static atomic_bool g_ny_counter_reported = ATOMIC_VAR_INIT(false);
static void rt_report_runtime_counters(void) {
  const char *counter_report = getenv("NYTRIX_REPORT_RUNTIME_COUNTERS");
  if (counter_report && *counter_report && strcmp(counter_report, "0") != 0 &&
      strcmp(counter_report, "false") != 0 &&
      strcmp(counter_report, "off") != 0) {
    if (atomic_exchange_explicit(&g_ny_counter_reported, true,
                                 memory_order_relaxed))
      return;
    uint_fast64_t allocs = rt_alloc_count_total();
    uint_fast64_t reallocs =
        atomic_load_explicit(&g_ny_realloc_count, memory_order_relaxed);
    fprintf(stderr,
            "ny_runtime_counters alloc=%" PRIuFAST64 " realloc=%" PRIuFAST64
            "\n",
            allocs, reallocs);
  }
}
#if defined(__GNUC__) || defined(__clang__)
__attribute__((destructor)) static void
rt_report_runtime_counters_at_exit(void) {
  rt_report_runtime_counters();
}
#endif

int64_t rt_runtime_cleanup(void) {
  extern int64_t rt_print_flush(void);
  rt_print_flush();
  rt_async_cleanup();
  rt_report_runtime_counters();
  const char *emit_report = getenv("NYTRIX_EMIT_REPORT");
  if (emit_report && *emit_report) {
    FILE *out = fopen(emit_report, "ab");
    if (out) {
      extern atomic_uint_fast64_t g_ny_gc_alloc_count;
      uint_fast64_t allocs = rt_alloc_count_total();
      uint_fast64_t gc_allocs =
          atomic_load_explicit(&g_ny_gc_alloc_count, memory_order_relaxed);
      allocs = UINT_FAST64_MAX - allocs < gc_allocs ? UINT_FAST64_MAX
                                                    : allocs + gc_allocs;
      fprintf(out, "runtime.allocation_calls=%" PRIuFAST64 "\n", allocs);
      fprintf(out, "runtime.reallocation_calls=%" PRIuFAST64 "\n",
              atomic_load_explicit(&g_ny_realloc_count, memory_order_relaxed));
      rt_trace_profile_write(out);
      nyGcWriteTelemetry(out);
      fclose(out);
    } else {
      fprintf(stderr, "runtime report: cannot append %s: %s\n", emit_report,
              strerror(errno));
    }
  }
  const char *mem_stats = getenv("NYTRIX_MEM_STATS");
  if (mem_stats && *mem_stats && strcmp(mem_stats, "0") != 0 &&
      strcmp(mem_stats, "false") != 0 && strcmp(mem_stats, "off") != 0)
    nyGcWriteTelemetry(stderr);
  rt_cleanup_args();
  rt_cleanup_small_strings();
  rt_pool_release();
  return 0;
}

int64_t rt_realloc(int64_t p_val, int64_t newsz) {
  RT_UNTAG_INT(newsz);
  if (newsz < 0)
    newsz = 0;
  if (!is_heap_ptr(p_val))
    return rt_malloc(newsz << 1 | 1);
  size_t old_cap = *(uint64_t *)((char *)(uintptr_t)p_val - 24);
  if (old_cap & 1)
    old_cap >>= 1;
  if ((size_t)newsz <= old_cap)
    return p_val;

  /*
   * A safe-heap block has no pool class: grow by moving, so the old mapping
   * is released (quarantined) and a stale pointer to it faults.
   */
  if (g_sh_cap && sh_owns((uintptr_t)p_val)) {
    int64_t moved = sh_traced_alloc((size_t)newsz);
    if (!moved)
      return 0;
    memcpy((void *)(uintptr_t)moved, (void *)(uintptr_t)p_val, old_cap);
    *(int64_t *)((char *)(uintptr_t)moved - 16) =
        *(int64_t *)((char *)(uintptr_t)p_val - 16);
    *(int64_t *)((char *)(uintptr_t)moved - 8) =
        *(int64_t *)((char *)(uintptr_t)p_val - 8);
    atomic_fetch_add_explicit(&g_ny_realloc_count, 1, memory_order_relaxed);
    rt_free(p_val);
    return moved;
  }

  /*
   * A pooled allocation owns the whole size-class chunk, even though the
   * public heap-size header records only the requested body.  Growth that
   * remains in that same class is therefore genuinely in place: publish the
   * larger logical capacity and zero the newly exposed bytes when required.
   */
  bool gc_owned =
      __builtin_expect(
          atomic_load_explicit(&g_rt_gc_heap_used, memory_order_relaxed) != 0,
          0) &&
      !rt_block_chunk_find((uintptr_t)p_val) &&
      rt_gc_owns_pointer((uintptr_t)p_val);
  size_t old_total = ((old_cap + 15) & ~15ULL) + 32;
  size_t new_body = ((size_t)newsz + 15) & ~15ULL;
  size_t new_total = new_body + 32;
  int old_slot = ny_mem_pool_slot(old_total);
  int new_slot = ny_mem_pool_slot(new_total);
  if (!gc_owned && old_slot >= 0 && old_slot == new_slot) {
    if (rt_zero_init_enabled())
      memset((char *)(uintptr_t)p_val + old_cap, 0, (size_t)newsz - old_cap);
    *(uint64_t *)((char *)(uintptr_t)p_val - 24) =
        (uint64_t)((new_body << 1) | 1u);
    atomic_fetch_add_explicit(&g_ny_realloc_count, 1, memory_order_relaxed);
    return p_val;
  }

  int64_t res = rt_malloc(newsz << 1 | 1);
  if (!res)
    return 0;

  memcpy((void *)(uintptr_t)res, (void *)(uintptr_t)p_val, old_cap);

  *(int64_t *)((char *)(uintptr_t)res - 16) =
      *(int64_t *)((char *)(uintptr_t)p_val - 16);
  *(int64_t *)((char *)(uintptr_t)res - 8) =
      *(int64_t *)((char *)(uintptr_t)p_val - 8);

  atomic_fetch_add_explicit(&g_ny_realloc_count, 1, memory_order_relaxed);
  rt_free(p_val);
  return res;
}

int64_t rt_realloc_raw(int64_t p, int64_t size) {
  if (size <= 0) {
    if (is_heap_ptr(p))
      rt_free(p);
    else
      rt_free_raw(p);
    return 0;
  }
  /*
   * Explicit __malloc users retain managed allocation ownership.
   */
  if (is_heap_ptr(p))
    return rt_realloc(p, rt_tag_v(size < 0 ? 0 : size));
  if (g_sh_cap && sh_owns((uintptr_t)p)) {
    size_t old = sh_size_of((uintptr_t)p);
    int64_t moved = rt_malloc_raw_i64(size);
    if (!moved)
      return 0;
    memcpy((void *)(uintptr_t)moved, (void *)(uintptr_t)p,
           old < (size_t)size ? old : (size_t)size);
    rt_free_raw(p);
    return moved;
  }
  const rt_raw_chunk_t *rc = rt_raw_chunk_find((uintptr_t)p);
  if (rc && (p & 15) == 0) {
    uint16_t old = atomic_load_explicit(&rc->sizes[((uintptr_t)p - rc->start) >> 4],
                                        memory_order_relaxed);
    if (!old || (old & RAW_PTR_SLOT_CACHED) != 0)
      return 0;
    int64_t moved = rt_malloc_raw_i64(size);
    if (!moved)
      return 0;
    memcpy((void *)(uintptr_t)moved, (const void *)(uintptr_t)p,
           (size_t)old < (size_t)size ? (size_t)old : (size_t)size);
    rt_free_raw(p);
    return moved;
  }
  /*
   * Native malloc/free own ordinary C allocations, without the managed
   * heap prefix. Keep realloc in that same allocation family and preserve
   * the old bytes; rt_realloc would replace an untracked pointer with a
   * fresh managed allocation that rt_zfree_raw cannot release.
   */
  if (is_int(p) || (p && (p < 4096 || !rt_addr_readable((uintptr_t)p, 1))))
    return 0;
  if (__builtin_expect(rt_oom_inject(), 0))
    return 0;
  if (p && !rt_raw_ptr_is_allocation_base(p)) {
    /*
     * An addressable pointer outside both registries is an ordinary libc
     * allocation (e.g. the result of an `extern` calloc). libc realloc
     * accepts it directly; failing here made every realloc of an
     * extern-allocated buffer return NULL on every route
     * (alloc-provenance oracle).
     */
    void *foreign = realloc((void *)(uintptr_t)p, (size_t)size);
    if (foreign)
      rt_raw_ptr_register_range((int64_t)(uintptr_t)foreign, (size_t)size);
    return (int64_t)(uintptr_t)foreign;
  }
  void *grown = rt_oracle_realloc((void *)(uintptr_t)p, (size_t)size);
  if (grown) {
    if (p)
      raw_ptr_unregister((uintptr_t)p);
    rt_raw_ptr_register_range((int64_t)(uintptr_t)grown, (size_t)size);
  }
  return (int64_t)(uintptr_t)grown;
}

int64_t rt_memcpy(int64_t dst, int64_t src, int64_t n) {
  RT_UNTAG_INT(n);
  if (n <= 0)
    return dst;
  if (!rt_check_oob("memcpy_dst", dst, 0, (size_t)n))
    return dst;
  if (!rt_check_oob("memcpy_src", src, 0, (size_t)n))
    return dst;
  rt_copy_mem(dst, src, (n << 1) | 1);
  return dst;
}

int64_t rt_memset(int64_t dst, int64_t v, int64_t n) {
  RT_UNTAG_INT(v);
  RT_UNTAG_INT(n);
  if (n > 0) {
    if (!rt_check_oob("memset_dst", dst, 0, (size_t)n))
      return dst;
    unsigned char *p = (unsigned char *)(uintptr_t)dst;
    unsigned char c = (unsigned char)(v & 0xff);
    while (n-- > 0)
      *p++ = c;
  }
  return dst;
}

int64_t rt_memcmp(int64_t a, int64_t b, int64_t n) {
  RT_UNTAG_INT(n);
  if (n <= 0)
    return 0;
  int res = 0;
  const char *s1 = (const char *)(uintptr_t)a;
  const char *s2 = (const char *)(uintptr_t)b;
  for (size_t i = 0; i < (size_t)n; ++i) {
    if (s1[i] != s2[i]) {
      res = s1[i] - s2[i];
      break;
    }
  }
  /*
   * Keep the libc-compatible raw comparison result.  This primitive is used
   * as a byte-level predicate and its public contract is the conventional
   * negative/zero/positive result; tagging here makes equal buffers appear as
   * one to native callers while the legacy backend returns zero.
   */
  return (int64_t)res;
}

/*
 * Native NYIR passes scalar arguments unboxed. Keep that ABI explicit rather
 * than guessing whether an odd length is raw or tagged at runtime.
 */
int64_t rt_memcpy_raw(int64_t dst, int64_t src, int64_t n) {
  if (n <= 0)
    return dst;
  if (!rt_check_oob("memcpy_dst", dst, 0, (size_t)n) ||
      !rt_check_oob("memcpy_src", src, 0, (size_t)n))
    return dst;
  rt_copy_mem(dst, src, (n << 1) | 1);
  return dst;
}

int64_t rt_memset_raw(int64_t dst, int64_t v, int64_t n) {
  if (n <= 0)
    return dst;
  unsigned char *p = (unsigned char *)(uintptr_t)dst;
  unsigned char c = (unsigned char)(v & 0xff);
  while (n-- > 0)
    *p++ = c;
  return dst;
}

/*
 * Security-sensitive wipe: volatile stores prevent dead-store elimination.
 */
int64_t rt_secure_zero_raw(int64_t dst, int64_t n) {
  if (n <= 0)
    return dst;
  volatile unsigned char *p = (volatile unsigned char *)(uintptr_t)dst;
  while (n-- > 0)
    *p++ = 0;
  return dst;
}

/*
 * Strided 32-bit lane primitives for interleaved vertex/record buffers.
 * Each call validates the whole span once (heap objects against their
 * recorded size, foreign memory by readability), then runs a plain loop:
 * the per-element dynamic load/store bridges cost two registry lookups per
 * lane, which dominated glTF loading.
 *
 * A span of `count` records `stride` bytes apart, each `width` bytes wide,
 * covers [base, base + (count - 1) * stride + width).
 */
static bool rt_strided_span_ok(int64_t base, int64_t stride, int64_t count,
                               size_t width) {
  if (count <= 0)
    return true;
  if (base < 0x1000 || stride < 0)
    return false;
  size_t span = 0;
  if (__builtin_mul_overflow((size_t)(count - 1), (size_t)stride, &span) ||
      __builtin_add_overflow(span, width, &span) ||
      (uintptr_t)base > UINTPTR_MAX - span)
    return false;
  if (is_heap_ptr(base))
    return span <= rt_get_heap_size_known(base);
  return rt_addr_readable((uintptr_t)base, span) != 0;
}

int64_t rt_copy_strided32_raw(int64_t dst, int64_t dst_stride, int64_t src,
                              int64_t src_stride, int64_t count,
                              int64_t words) {
  if (count <= 0)
    return 1;
  if (words <= 0 || words > 64)
    return 0;
  size_t width = (size_t)words * 4u;
  if (!rt_strided_span_ok(dst, dst_stride, count, width) ||
      !rt_strided_span_ok(src, src_stride, count, width))
    return 0;
  unsigned char *d = (unsigned char *)(uintptr_t)dst;
  const unsigned char *s = (const unsigned char *)(uintptr_t)src;
  for (int64_t i = 0; i < count; ++i) {
    memcpy(d, s, width);
    d += dst_stride;
    s += src_stride;
  }
  return 1;
}

int64_t rt_fill_strided32_raw(int64_t dst, int64_t dst_stride, int64_t count,
                              int64_t bits) {
  if (count <= 0)
    return 1;
  if (!rt_strided_span_ok(dst, dst_stride, count, 4u))
    return 0;
  uint32_t v = (uint32_t)bits;
  unsigned char *d = (unsigned char *)(uintptr_t)dst;
  for (int64_t i = 0; i < count; ++i, d += dst_stride)
    memcpy(d, &v, 4u);
  return 1;
}

/*
 * Normalizes x, y, z f32 triples in place; near-zero vectors are kept.
 * The arithmetic matches the scalar Ny code it replaces bit for bit: squares
 * and their sum in f32, square root and division in f64, rounded to f32.
 * Contraction to FMA would change the rounding, so it is disabled here.
 *
 * IEEE square root without a libm call: libm is bound lazily (lazym.c) and
 * AOT -O0 links no -lm, so a plain sqrt() here left the symbol undefined.
 * sqrtsd and libm's sqrt are both correctly rounded: same bits.
 */
#if defined(__x86_64__) || defined(_M_X64)
#include <emmintrin.h>
static inline double rt_norm_sqrt(double x) {
  return _mm_cvtsd_f64(_mm_sqrt_sd(_mm_setzero_pd(), _mm_set_sd(x)));
}
#else
double rt_libm_sqrt(double x);
static inline double rt_norm_sqrt(double x) { return rt_libm_sqrt(x); }
#endif

#if defined(__GNUC__) && !defined(__clang__)
__attribute__((optimize("fp-contract=off")))
#endif
int64_t rt_normalize_strided3_f32_raw(int64_t dst, int64_t dst_stride,
                                      int64_t count) {
  if (count <= 0)
    return 1;
  if (!rt_strided_span_ok(dst, dst_stride, count, 12u))
    return 0;
  if (dst_stride == 12) {
    unsigned char *d = (unsigned char *)(uintptr_t)dst;
    for (int64_t i = 0; i < count; ++i, d += 12) {
      float v[3];
      memcpy(v, d, 12);
      float x = v[0], y = v[1], z = v[2];
      float sum = (x * x + y * y) + z * z;
      double len = rt_norm_sqrt((double)sum);
      if (len > 0.00001) {
        double inv = 1.0 / len;
        v[0] = (float)((double)x * inv);
        v[1] = (float)((double)y * inv);
        v[2] = (float)((double)z * inv);
        memcpy(d, v, 12);
      }
    }
    return 1;
  }
  unsigned char *d = (unsigned char *)(uintptr_t)dst;
  for (int64_t i = 0; i < count; ++i, d += dst_stride) {
    float v[3];
    memcpy(v, d, sizeof(v));
    float xx = v[0] * v[0];
    float yy = v[1] * v[1];
    float zz = v[2] * v[2];
    float sum = xx + yy;
    sum = sum + zz;
    double len = rt_norm_sqrt((double)sum);
    if (len > 0.00001) {
      double inv = 1.0 / len;
      v[0] = (float)((double)v[0] * inv);
      v[1] = (float)((double)v[1] * inv);
      v[2] = (float)((double)v[2] * inv);
      memcpy(d, v, sizeof(v));
    }
  }
  return 1;
}

/*
 * Computes axis-aligned bounds of `count` xyz f32 triples spaced `src_stride`
 * bytes apart and writes six f64 values (min_x, min_y, min_z, max_x, max_y,
 * max_z) into `out_f64_ptr`. Matches glTF's initial 1e9/-1e9 sentinel range.
 */
int64_t rt_bounds_strided3_f32_raw(int64_t src, int64_t src_stride,
                                   int64_t count, int64_t out_f64_ptr) {
  if (count <= 0 || !out_f64_ptr)
    return 0;
  if (!rt_strided_span_ok(src, src_stride, count, 12u))
    return 0;
  const unsigned char *s = (const unsigned char *)(uintptr_t)src;
  double min_x = 1e9, min_y = 1e9, min_z = 1e9;
  double max_x = -1e9, max_y = -1e9, max_z = -1e9;
  for (int64_t i = 0; i < count; ++i, s += src_stride) {
    float v[3];
    memcpy(v, s, sizeof(v));
    double x = (double)v[0];
    double y = (double)v[1];
    double z = (double)v[2];
    if (x < min_x)
      min_x = x;
    if (y < min_y)
      min_y = y;
    if (z < min_z)
      min_z = z;
    if (x > max_x)
      max_x = x;
    if (y > max_y)
      max_y = y;
    if (z > max_z)
      max_z = z;
  }
  double out[6] = {min_x, min_y, min_z, max_x, max_y, max_z};
  memcpy((void *)(uintptr_t)out_f64_ptr, out, sizeof(out));
  return 1;
}

/*
 * dst[i] += w * src[i] for the x, y, z f32 triple of each strided record,
 * with `w_bits` the f32 bit pattern of the weight. Applies one morph target
 * to a packed vertex stream; each sum is rounded to f32 once.
 */
int64_t rt_axpy_strided3_f32_raw(int64_t dst, int64_t dst_stride, int64_t src,
                                 int64_t src_stride, int64_t count,
                                 int64_t w_bits) {
  if (count <= 0)
    return 1;
  if (!rt_strided_span_ok(dst, dst_stride, count, 12u) ||
      !rt_strided_span_ok(src, src_stride, count, 12u))
    return 0;
  uint32_t wb = (uint32_t)w_bits;
  float wf;
  memcpy(&wf, &wb, sizeof(wf));
  double w = (double)wf;
  if (dst_stride == 12 && src_stride == 12) {
    unsigned char *d = (unsigned char *)(uintptr_t)dst;
    const unsigned char *s = (const unsigned char *)(uintptr_t)src;
    int64_t i = 0;
    for (; i + 1 < count; i += 2, d += 24, s += 24) {
      float a[6], b[6];
      memcpy(a, d, 24);
      memcpy(b, s, 24);
      a[0] = (float)((double)a[0] + (double)b[0] * w);
      a[1] = (float)((double)a[1] + (double)b[1] * w);
      a[2] = (float)((double)a[2] + (double)b[2] * w);
      a[3] = (float)((double)a[3] + (double)b[3] * w);
      a[4] = (float)((double)a[4] + (double)b[4] * w);
      a[5] = (float)((double)a[5] + (double)b[5] * w);
      memcpy(d, a, 24);
    }
    if (i < count) {
      float a[3], b[3];
      memcpy(a, d, 12);
      memcpy(b, s, 12);
      a[0] = (float)((double)a[0] + (double)b[0] * w);
      a[1] = (float)((double)a[1] + (double)b[1] * w);
      a[2] = (float)((double)a[2] + (double)b[2] * w);
      memcpy(d, a, 12);
    }
    return 1;
  }
  unsigned char *d = (unsigned char *)(uintptr_t)dst;
  const unsigned char *s = (const unsigned char *)(uintptr_t)src;
  for (int64_t i = 0; i < count; ++i, d += dst_stride, s += src_stride) {
    float a[3], b[3];
    memcpy(a, d, sizeof(a));
    memcpy(b, s, sizeof(b));
    a[0] = (float)((double)a[0] + (double)b[0] * w);
    a[1] = (float)((double)a[1] + (double)b[1] * w);
    a[2] = (float)((double)a[2] + (double)b[2] * w);
    memcpy(d, a, sizeof(a));
  }
  return 1;
}

/*
 * Converts `count` unsigned integers of `src_width` bytes (1, 2 or 4), read
 * `src_stride` bytes apart, into a contiguous array of `dst_width`-byte
 * unsigned integers (1, 2 or 4). Narrowing keeps the low bits, as the scalar
 * store16/store8 do. Used for glTF index buffers.
 */
static inline uint32_t rt_load_uint_le(const unsigned char *p, int64_t w) {
  if (w == 1)
    return p[0];
  if (w == 2)
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8);
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
         ((uint32_t)p[3] << 24);
}

int64_t rt_copy_uint_strided_raw(int64_t dst, int64_t dst_width, int64_t src,
                                 int64_t src_stride, int64_t src_width,
                                 int64_t count) {
  if (count <= 0)
    return 1;
  bool widths_ok = (dst_width == 1 || dst_width == 2 || dst_width == 4) &&
                   (src_width == 1 || src_width == 2 || src_width == 4);
  if (!widths_ok ||
      !rt_strided_span_ok(dst, dst_width, count, (size_t)dst_width) ||
      !rt_strided_span_ok(src, src_stride, count, (size_t)src_width))
    return 0;
  unsigned char *d = (unsigned char *)(uintptr_t)dst;
  const unsigned char *s = (const unsigned char *)(uintptr_t)src;
  for (int64_t i = 0; i < count; ++i, s += src_stride, d += dst_width) {
    uint32_t v = rt_load_uint_le(s, src_width);
    if (dst_width == 4) {
      memcpy(d, &v, 4u);
    } else if (dst_width == 2) {
      uint16_t h = (uint16_t)v;
      memcpy(d, &h, 2u);
    } else {
      d[0] = (unsigned char)v;
    }
  }
  return 1;
}

/*
 * Tagged-ABI entries for the dynamic (JIT/LLVM) dispatch table.
 */
int64_t rt_copy_strided32(int64_t dst, int64_t dst_stride, int64_t src,
                          int64_t src_stride, int64_t count, int64_t words) {
  RT_UNTAG_INT(dst_stride);
  RT_UNTAG_INT(src_stride);
  RT_UNTAG_INT(count);
  RT_UNTAG_INT(words);
  return rt_tag_v(rt_copy_strided32_raw(dst, dst_stride, src, src_stride,
                                        count, words));
}

int64_t rt_fill_strided32(int64_t dst, int64_t dst_stride, int64_t count,
                          int64_t bits) {
  RT_UNTAG_INT(dst_stride);
  RT_UNTAG_INT(count);
  RT_UNTAG_INT(bits);
  return rt_tag_v(rt_fill_strided32_raw(dst, dst_stride, count, bits));
}

int64_t rt_copy_uint_strided(int64_t dst, int64_t dst_width, int64_t src,
                             int64_t src_stride, int64_t src_width,
                             int64_t count) {
  RT_UNTAG_INT(dst_width);
  RT_UNTAG_INT(src_stride);
  RT_UNTAG_INT(src_width);
  RT_UNTAG_INT(count);
  return rt_tag_v(rt_copy_uint_strided_raw(dst, dst_width, src, src_stride,
                                           src_width, count));
}

int64_t rt_axpy_strided3_f32(int64_t dst, int64_t dst_stride, int64_t src,
                             int64_t src_stride, int64_t count,
                             int64_t w_bits) {
  RT_UNTAG_INT(dst_stride);
  RT_UNTAG_INT(src_stride);
  RT_UNTAG_INT(count);
  RT_UNTAG_INT(w_bits);
  return rt_tag_v(rt_axpy_strided3_f32_raw(dst, dst_stride, src, src_stride,
                                           count, w_bits));
}

int64_t rt_normalize_strided3_f32(int64_t dst, int64_t dst_stride,
                                  int64_t count) {
  RT_UNTAG_INT(dst_stride);
  RT_UNTAG_INT(count);
  return rt_tag_v(rt_normalize_strided3_f32_raw(dst, dst_stride, count));
}

int64_t rt_bounds_strided3_f32(int64_t src, int64_t src_stride, int64_t count,
                               int64_t out_f64_ptr) {
  RT_UNTAG_INT(src_stride);
  RT_UNTAG_INT(count);
  return rt_tag_v(rt_bounds_strided3_f32_raw(src, src_stride, count,
                                             out_f64_ptr));
}

int64_t rt_memcmp_raw(int64_t a, int64_t b, int64_t n) {
  if (n <= 0)
    return 0;
  const unsigned char *s1 = (const unsigned char *)(uintptr_t)a;
  const unsigned char *s2 = (const unsigned char *)(uintptr_t)b;
  for (size_t i = 0; i < (size_t)n; ++i) {
    if (s1[i] != s2[i])
      return (int64_t)s1[i] - (int64_t)s2[i];
  }
  return 0;
}

static inline int rt_try_load8_str(int64_t addr, int64_t idx, int64_t *out) {
  if (!out || idx < 0 || !is_v_str(addr))
    return 0;
  uintptr_t lp = (uintptr_t)addr - 16u;
  if (!rt_addr_readable(lp, sizeof(int64_t)))
    return 0;
  int64_t tagged_len = 0;
  memcpy(&tagged_len, (const void *)lp, sizeof(tagged_len));
  if (!is_int(tagged_len))
    return 0;
  size_t len = (size_t)(tagged_len >> 1);
  if ((size_t)idx >= len)
    return 0;
  *out =
      (((int64_t)*((const uint8_t *)(uintptr_t)addr + (size_t)idx)) << 1) | 1;
  return 1;
}

int64_t rt_load8_idx(int64_t addr, int64_t idx) {
  RT_UNTAG_INT(idx);
  int64_t str_val = 0;
  if (rt_try_load8_str(addr, idx, &str_val))
    return str_val;
  bool hdr = (idx < 0);
  bool heap = is_heap_ptr(addr);
  if (hdr) {
    if ((intptr_t)idx < -32)
      return 1;
  } else if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 1 > sz)
      return 1;
  }
  /*
   * A non-heap address with idx >= 0 always passes rt_check_oob (it only
   * bounds heap objects); rt_addr_access_ok below guards the access.
   */
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000)
    return 1;
  if (!hdr && !heap && !rt_addr_access_ok(p, 1))
    return 1;
  int64_t val = (((int64_t)*(uint8_t *)p) << 1) | 1;
  return val;
}

/*
 * Safe byte access for a dynamic string value. Native lowering passes the
 * string representation directly, while rt_any_to_cstr accepts both the
 * tagged VM representation and native string pointers.
 */
int64_t rt_str_byte(int64_t value, int64_t index) {
  if (index < 0)
    return 0;
  if (!is_v_str(value))
    return 0;
  const char *s = (const char *)(uintptr_t)value;
  size_t len = (size_t)rt_cstr_len(value);
  if ((size_t)index >= len)
    return 0;
  return (unsigned char)s[index];
}

int64_t rt_load16_idx(int64_t addr, int64_t idx) {
  RT_UNTAG_INT(idx);
  bool hdr = (idx < 0);
  bool heap = is_heap_ptr(addr);
  if (hdr) {
    if ((intptr_t)idx < -32)
      return 1;
  } else if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 2 > sz)
      return 1;
  }
  /*
   * A non-heap address with idx >= 0 always passes rt_check_oob (it only
   * bounds heap objects); rt_addr_access_ok below guards the access.
   */
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000)
    return 1;
  if (!hdr && !heap && !rt_addr_access_ok(p, 2))
    return 1;
  uint16_t v = 0;
  if ((p & (uintptr_t)1u) == 0) {
    v = *(const uint16_t *)p;
  } else {
    memcpy(&v, (const void *)p, sizeof(v));
  }
  return (((int64_t)v) << 1) | 1;
}

int64_t rt_load32_idx(int64_t addr, int64_t idx) {
  RT_UNTAG_INT(idx);
  bool hdr = (idx < 0);
  bool heap = is_heap_ptr(addr);
  if (hdr) {
    if ((intptr_t)idx < -32)
      return 1;
  } else if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 4 > sz)
      return 1;
  }
  /*
   * A non-heap address with idx >= 0 always passes rt_check_oob (it only
   * bounds heap objects); rt_addr_access_ok below guards the access.
   */
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000)
    return 1;
  if (!hdr && !heap && !rt_addr_access_ok(p, 4))
    return 1;
  uint32_t v = 0;
  if ((p & (uintptr_t)3u) == 0) {
    v = *(const uint32_t *)p;
  } else {
    memcpy(&v, (const void *)p, sizeof(v));
  }
  return (((int64_t)v) << 1) | 1;
}

double rt_load32_f64(int64_t addr, int64_t idx) {
  int64_t tagged = rt_load32_idx(addr, idx);
  uint32_t bits = (uint32_t)(rt_untag_v(tagged) & UINT32_MAX);
  float value;
  memcpy(&value, &bits, sizeof(value));
  return (double)value;
}

int64_t rt_store32_f64(int64_t addr, int64_t idx, double value) {
  float narrowed = (float)value;
  uint32_t bits = 0;
  memcpy(&bits, &narrowed, sizeof(bits));
  return rt_store32_idx(addr, idx, rt_tag_v((int64_t)bits));
}

int64_t rt_load64_idx(int64_t addr, int64_t idx) {
  if (is_int(idx) && is_heap_ptr(addr)) {
    intptr_t off = (intptr_t)(idx >> 1);
    if (off >= 0) {
      size_t sz = rt_get_heap_size_known(addr);
      if ((size_t)off + 8 > sz)
        return 0;
    } else if (off < -32) {
      return 0;
    }
    uintptr_t p = (uintptr_t)((intptr_t)addr + off);
    if (p < 0x1000)
      return 0;
    if ((p & (uintptr_t)7u) == 0) {
      return *(const int64_t *)p;
    }
    int64_t v = 0;
    memcpy(&v, (const void *)p, sizeof(v));
    return v;
  }
  RT_UNTAG_INT(idx);
  bool hdr = (idx < 0);
  bool heap = is_heap_ptr(addr);
  if (hdr) {
    if ((intptr_t)idx < -32)
      return 0;
  } else if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 8 > sz)
      return 0;
  }
  /*
   * A non-heap address with idx >= 0 always passes rt_check_oob (it only
   * bounds heap objects); rt_addr_access_ok below guards the access.
   */
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000)
    return 0;
  if (!hdr && !heap && !rt_addr_access_ok(p, 8))
    return 0;
  if ((p & (uintptr_t)7u) == 0) {
    return *(const int64_t *)p;
  }
  int64_t v = 0;
  memcpy(&v, (const void *)p, sizeof(v));
  return v;
}

int64_t rt_store8_idx(int64_t addr, int64_t idx, int64_t val) {
  RT_UNTAG_INT(idx);
  bool hdr = (idx < 0);
  bool heap = is_heap_ptr(addr);
  if (hdr) {
    if ((intptr_t)idx < -32)
      return val;
  } else if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 1 > sz)
      return val;
  }
  /*
   * A non-heap address with idx >= 0 always passes rt_check_oob (it only
   * bounds heap objects); rt_addr_access_ok below guards the access.
   */
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000)
    return val;
  if (!hdr && !heap && !rt_addr_access_ok(p, 1))
    return val;
  int64_t v = (val == NY_IMM_TRUE)    ? 1
              : (val == NY_IMM_FALSE) ? 0
              : (val & 1)             ? (val >> 1)
                                      : val;
  *(uint8_t *)p = (uint8_t)v;
  return val;
}

int64_t rt_store16_idx(int64_t addr, int64_t idx, int64_t val) {
  RT_UNTAG_INT(idx);
  bool hdr = (idx < 0);
  bool heap = is_heap_ptr(addr);
  if (hdr) {
    if ((intptr_t)idx < -32)
      return val;
  } else if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 2 > sz)
      return val;
  }
  /*
   * A non-heap address with idx >= 0 always passes rt_check_oob (it only
   * bounds heap objects); rt_addr_access_ok below guards the access.
   */
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000)
    return val;
  if (!hdr && !heap && !rt_addr_access_ok(p, 2))
    return val;
  int64_t v = (val == NY_IMM_TRUE)    ? 1
              : (val == NY_IMM_FALSE) ? 0
              : (val & 1)             ? (val >> 1)
                                      : val;
  uint16_t raw = (uint16_t)v;
  if ((p & (uintptr_t)1u) == 0) {
    *(uint16_t *)p = raw;
  } else {
    memcpy((void *)p, &raw, sizeof(raw));
  }
  return val;
}

/*
 * Pages that raw stores have found readable, per thread, for stores through
 * pointers into foreign memory. Vertex writes into a mapped GPU buffer pass
 * a different pointer for every vertex and walk the buffer page by page;
 * each store repeated the heap-registry lookup and a readability probe that
 * costs a syscall for memory mapped after the oracle's snapshot (one fifth
 * of a UI frame). A store may skip both when:
 *  - the pointer's page is not registered with the map oracle: every
 *    managed, list and dictionary allocation registers its pages, so no
 *    runtime object, and no bounds to check, can begin there (the safe heap
 *    and the GC heap do not register theirs; the shortcut is off while
 *    either is in use);
 *  - every page written was found readable by a full check on this thread
 *    recently. Entries are dropped after a bounded number of uses, as in the
 *    probe cache, so a page unmapped since is noticed.
 */
#define RT_RAW_STORE_PAGES 64u
#define RT_RAW_STORE_REVALIDATE 65536u
static __thread uintptr_t rt_raw_store_pages[RT_RAW_STORE_PAGES];
static __thread uint32_t rt_raw_store_uses;

static inline bool rt_raw_store_page_cached(uintptr_t page) {
  return rt_raw_store_pages[page & (RT_RAW_STORE_PAGES - 1u)] == page + 1u;
}

static inline bool rt_raw_store64_fast_disabled(void) {
  /*
   * Invariant: TLS raw-chunk and unregistered readable pages carry no managed object bounds and may store directly after page validation.
   */
  static _Atomic int disabled = -1;
  int cached = atomic_load_explicit(&disabled, memory_order_relaxed);
  if (__builtin_expect(cached < 0, 0)) {
    const char *env = getenv("NYTRIX_NO_RAW_STORE64_FAST");
    cached = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&disabled, cached, memory_order_relaxed);
  }
  return cached != 0;
}

static inline bool rt_raw_store_fast(int64_t addr, int64_t idx, size_t n) {
  uintptr_t a = (uintptr_t)addr;
  uintptr_t q = a + (uintptr_t)idx;
  if (idx < 0 || a < 0x1000 || q < a || q > UINTPTR_MAX - n)
    return false;
  if (__builtin_expect(++rt_raw_store_uses >= RT_RAW_STORE_REVALIDATE, 0)) {
    memset(rt_raw_store_pages, 0, sizeof(rt_raw_store_pages));
    rt_raw_store_uses = 0;
    return false;
  }
  uintptr_t first = q >> 12, last = (q + n - 1u) >> 12;
  if (!rt_raw_store_page_cached(first) ||
      (last != first && !rt_raw_store_page_cached(last)))
    return false;
  if (g_sh_cap ||
      atomic_load_explicit(&g_rt_gc_heap_used, memory_order_relaxed))
    return false;
  if (!rt_oracle_page_known(a >> 12))
    return true;
  if (!rt_raw_store64_fast_disabled()) {
    const rt_raw_chunk_t *c = rt_raw_chunk_find_tls(rt_alloc_tls_get(), a);
    if (c && q >= c->start && q <= c->end - n)
      return true;
  }
  return false;
}

/*
 * After a full check passed for a non-object pointer: remember the pages.
 */
static inline void rt_raw_store_note(uintptr_t q, size_t n) {
  uintptr_t first = q >> 12, last = (q + n - 1u) >> 12;
  for (uintptr_t pg = first; pg <= last; ++pg)
    rt_raw_store_pages[pg & (RT_RAW_STORE_PAGES - 1u)] = pg + 1u;
}

int64_t rt_store32_idx(int64_t addr, int64_t idx, int64_t val) {
  RT_UNTAG_INT(idx);
  if (rt_raw_store_fast(addr, idx, 4)) {
    int64_t v = (val == NY_IMM_TRUE)    ? 1
                : (val == NY_IMM_FALSE) ? 0
                : (val & 1)             ? (val >> 1)
                                        : val;
    uint32_t raw = (uint32_t)v;
    memcpy((void *)((uintptr_t)addr + (uintptr_t)idx), &raw, sizeof(raw));
    return val;
  }
  bool hdr = (idx < 0);
  bool heap = is_heap_ptr(addr);
  if (hdr) {
    if ((intptr_t)idx < -32)
      return val;
  } else if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 4 > sz)
      return val;
  }
  /*
   * A non-heap address with idx >= 0 always passes rt_check_oob (it only
   * bounds heap objects); rt_addr_access_ok below guards the access.
   */
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000)
    return val;
  if (!hdr && !heap && !rt_addr_access_ok(p, 4))
    return val;
  if (!hdr && !heap)
    rt_raw_store_note(p, 4);
  int64_t v = (val == NY_IMM_TRUE)    ? 1
              : (val == NY_IMM_FALSE) ? 0
              : (val & 1)             ? (val >> 1)
                                      : val;
  uint32_t raw = (uint32_t)v;
  if ((p & (uintptr_t)3u) == 0) {
    *(uint32_t *)p = raw;
  } else {
    memcpy((void *)p, &raw, sizeof(raw));
  }
  return val;
}

int64_t rt_store64_idx(int64_t addr, int64_t idx, int64_t val) {
  if (!rt_raw_store64_fast_disabled()) {
    int64_t off = is_int(idx) ? (idx >> 1) : idx;
    if (rt_raw_store_fast(addr, off, 8)) {
      uintptr_t p = (uintptr_t)addr + (uintptr_t)off;
      if ((p & (uintptr_t)7u) == 0) {
        *(int64_t *)p = val;
      } else {
        memcpy((void *)p, &val, sizeof(val));
      }
      return val;
    }
  }
  if (is_int(idx) && is_heap_ptr(addr)) {
    intptr_t off = (intptr_t)(idx >> 1);
    if (off >= 0) {
      size_t sz = rt_get_heap_size_known(addr);
      if ((size_t)off + 8 > sz)
        return val;
    } else if (off < -32) {
      return val;
    }
    uintptr_t p = (uintptr_t)((intptr_t)addr + off);
    if (p < 0x1000)
      return val;
    int64_t raw = val;
    if ((off == -8 || off == -16) &&
        *(const uint64_t *)((const char *)(uintptr_t)addr - 32) == NY_MAGIC1) {
      if (off == -8 && is_int(raw)) {
        int64_t u = raw >> 1;
        if (u >= 100 && u <= 255)
          raw = u;
      } else if (off == -16 && !is_int(raw)) {
        raw = rt_tag_v(raw);
      }
    }
    if ((p & (uintptr_t)7u) == 0) {
      *(int64_t *)p = raw;
    } else {
      memcpy((void *)p, &raw, sizeof(raw));
    }
    return val;
  }
  RT_UNTAG_INT(idx);
  bool hdr = (idx < 0);
  bool heap = is_heap_ptr(addr);
  if (hdr) {
    if ((intptr_t)idx < -32)
      return val;
  } else if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 8 > sz)
      return val;
  }
  /*
   * A non-heap address with idx >= 0 always passes rt_check_oob (it only
   * bounds heap objects); rt_addr_access_ok below guards the access.
   */
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000)
    return val;
  if (!hdr && !heap && !rt_addr_access_ok(p, 8))
    return val;
  if (!hdr && !heap && !rt_raw_store64_fast_disabled())
    rt_raw_store_note(p, 8);
  int64_t raw = val;
  if (heap && (idx == -8 || idx == -16) &&
      *(const uint64_t *)((const char *)(uintptr_t)addr - 32) == NY_MAGIC1) {
    if (idx == -8 && is_int(raw)) {
      int64_t u = raw >> 1;
      if (u >= 100 && u <= 255)
        raw = u;
    } else if (idx == -16 && !is_int(raw)) {
      raw = rt_tag_v(raw);
    }
  }
  if ((p & (uintptr_t)7u) == 0) {
    *(int64_t *)p = raw;
  } else {
    memcpy((void *)p, &raw, sizeof(raw));
  }
  return val;
}

int64_t rt_load64_h(int64_t p, int64_t i) {
  int64_t raw = rt_load64_idx(p, i);
  return rt_tag_v(raw);
}

int64_t rt_load32_h(int64_t p, int64_t i) { return rt_load32_idx(p, i); }

int64_t rt_store64_h(int64_t p, int64_t i, int64_t v) {
  int64_t raw = rt_untag_v(v);
  return rt_store64_idx(p, i, raw);
}

static _Atomic int64_t *rt_atomic_i64_slot(int64_t addr, int64_t idx) {
  RT_UNTAG_INT(idx);
  if ((intptr_t)idx < 0)
    return NULL;
  bool heap = is_heap_ptr(addr);
  if (heap) {
    size_t sz = rt_get_heap_size_known(addr);
    if ((size_t)idx + 8 > sz)
      return NULL;
  } else if (!rt_check_oob("atomic64", addr, idx, 8)) {
    return NULL;
  }
  uintptr_t p = (uintptr_t)((intptr_t)addr + (intptr_t)idx);
  if (p < 0x1000 || (p & (uintptr_t)7u) != 0)
    return NULL;
  if (!heap && !rt_addr_access_ok(p, 8))
    return NULL;
  return (_Atomic int64_t *)p;
}

static inline int64_t rt_atomic_i64_delta(int64_t value) {
  /*
   * Cells hold TAGGED language words: every other operation in this family
   * (constructor, __atomic_store64, exchange, CAS) passes language words
   * through unmodified, so a tagged integer cell of n is the word (2n+1).
   * A raw fetch_add of the untagged magnitude would clear the tag bit and
   * desynchronise the payload (cell(0)=1 +1 -> 2, which reads back as the
   * false immediate instead of 1). Adding the doubled magnitude preserves
   * the tag: (2n+1) + 2k == 2(n+k)+1.
   */
  return is_int(value) ? (int64_t)((uint64_t)rt_untag_v(value) << 1) : value;
}

int64_t rt_atomic_load64(int64_t addr, int64_t idx) {
  _Atomic int64_t *slot = rt_atomic_i64_slot(addr, idx);
  if (!slot)
    return 0;
  return atomic_load_explicit(slot, memory_order_seq_cst);
}

int64_t rt_atomic_store64(int64_t addr, int64_t idx, int64_t value) {
  _Atomic int64_t *slot = rt_atomic_i64_slot(addr, idx);
  if (!slot)
    return value;
  atomic_store_explicit(slot, value, memory_order_seq_cst);
  return value;
}

int64_t rt_atomic_add64(int64_t addr, int64_t idx, int64_t delta) {
  _Atomic int64_t *slot = rt_atomic_i64_slot(addr, idx);
  if (!slot)
    return 0;
  return atomic_fetch_add_explicit(slot, rt_atomic_i64_delta(delta),
                                   memory_order_seq_cst);
}

int64_t rt_atomic_sub64(int64_t addr, int64_t idx, int64_t delta) {
  _Atomic int64_t *slot = rt_atomic_i64_slot(addr, idx);
  if (!slot)
    return 0;
  return atomic_fetch_sub_explicit(slot, rt_atomic_i64_delta(delta),
                                   memory_order_seq_cst);
}

int64_t rt_atomic_exchange64(int64_t addr, int64_t idx, int64_t value) {
  _Atomic int64_t *slot = rt_atomic_i64_slot(addr, idx);
  if (!slot)
    return 0;
  return atomic_exchange_explicit(slot, value, memory_order_seq_cst);
}

int64_t rt_atomic_cas64(int64_t addr, int64_t idx, int64_t expected,
                        int64_t desired) {
  _Atomic int64_t *slot = rt_atomic_i64_slot(addr, idx);
  if (!slot)
    return NY_IMM_FALSE;
  int64_t exp = expected;
  return atomic_compare_exchange_strong_explicit(
             slot, &exp, desired, memory_order_seq_cst, memory_order_seq_cst)
             ? NY_IMM_TRUE
             : NY_IMM_FALSE;
}

/*
 * Heap collector.
 *
 * Lists, dictionaries and strings have no owner in the language: a function
 * returns a fresh list, the caller reads four numbers from it and drops it.
 * Without a collector every such temporary stays allocated, which is harmless
 * in a batch program and unbounded in a program that draws frames.
 *
 * The program calls rt_heap_collect at a point where its own stack is
 * shallow (the end of a frame). The first call starts recording the objects
 * the calling thread allocates ("young" objects). A later call frees every
 * young object that no memory refers to and forgets the rest ("old").
 *
 * Reachability is conservative: any aligned word that holds an address
 * inside a young object, directly or as a tagged integer, keeps it alive. No
 * compiler support is needed, so the collector is correct for code that keeps
 * objects in raw buffers, in C structures, or in registers.
 *
 * A collection does not read the whole process. Linux records which pages
 * were written since the last request (soft-dirty bits), and a reference to
 * a young object can only live on such a page: the object did not exist
 * when the others were last written. Young objects themselves are skipped
 * until something else reaches them. Every so often a full collection scans
 * all writable memory and also reconsiders the old objects.
 *
 * Other threads started by the runtime are parked with a signal for the
 * duration of the scan; their registers are on their stacks while parked.
 * Platforms without this machinery never start recording and behave as
 * before.
 */
_Atomic(int) g_rt_fc_active = 0;
__thread int g_rt_fc_tracking = 0;

#if defined(__linux__) && defined(__GLIBC__) && !NY_WITH_ASAN

#include <linux/fs.h>
#include <linux/userfaultfd.h>
#include <sys/syscall.h>
#if defined(PAGEMAP_SCAN) && defined(UFFD_FEATURE_WP_ASYNC) &&                 \
    defined(UFFD_USER_MODE_ONLY) && defined(SYS_userfaultfd)
#define FC_HAVE_WRITE_TRACKING 1
#else
#define FC_HAVE_WRITE_TRACKING 0
#endif
#include <malloc.h>
#include <pthread.h>
#include <sched.h>
#include <setjmp.h>
#include <signal.h>
#include <dirent.h>
#include <sys/ioctl.h>
#include <time.h>
#include <ucontext.h>
#include <dlfcn.h>
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
#include <immintrin.h>
#endif

typedef struct fc_obj {
  uintptr_t ptr;
  uint32_t kind;
  uint32_t mark;
} fc_obj_t;

typedef struct fc_range {
  uintptr_t start;
  uintptr_t end;
  uint32_t obj;
} fc_range_t;

/*
 * The memory one candidate owns: one block, or two for a dictionary.
 */
typedef struct fc_extent {
  uintptr_t r[4];
  uint32_t count;
} fc_extent_t;

typedef struct fc_buf {
  void *data;
  size_t bytes;
} fc_buf_t;

enum {
  FC_BUF_YOUNG,
  FC_BUF_OLD,
  FC_BUF_CAND,
  FC_BUF_RANGES,
  FC_BUF_STACK,
  FC_BUF_MAPS,
  FC_BUF_PAGE,
  FC_BUF_PAGEMAP,
  FC_BUF_EXTENTS,
  FC_BUF_SORT,
  FC_BUF_FILTER,
  FC_BUF_PENDING,
  FC_BUF_PAGEBITS,
  FC_BUF_WRITTEN,     /* pages written since the collector started */
  FC_BUF_WRITTEN_NEW, /* pages the current pass found written */
  FC_BUF_WRITTEN_TMP, /* merge scratch */
  FC_BUF_SYNC_PAGES,  /* synchronous fault tracker dirty pages */
  FC_BUF_SYNC_SORT,   /* synchronous fault tracker sort scratch */
  FC_BUF_SNAPSHOT,    /* young records a background cycle works on */
  FC_BUF_JOBS,        /* background cycle: address pieces */
  FC_BUF_BG_STACKS,   /* background cycle: per-helper mark stacks */
  FC_BUF_BG_SHARED,   /* background cycle: marked objects to share out */
  FC_BUF_CARRY,       /* pages the last background scan protected */
  FC_BUF_WEAK,        /* strings looked up again after they were condemned */
  FC_BUF_COUNT
};

#define FC_PAGE_BATCH 64u
#define FC_MAX_EXCLUDES 320u
#define FC_MAX_THREADS 256u
#define FC_LARGE_OBJECT ((size_t)8 << 20)

static fc_buf_t fc_bufs[FC_BUF_COUNT];
static size_t fc_young_n, fc_old_n, fc_old_after_major;
static size_t fc_pending_n, fc_pending_pos; /* unreachable, not yet freed */
static size_t fc_young_bytes, fc_promoted_bytes;
static size_t fc_minor_threshold = (size_t)2 << 20;
/*
 * Set by the user: do not scale the threshold with the heap.
 */
static bool fc_minor_fixed;
static size_t fc_major_threshold = (size_t)48 << 20;
static size_t fc_young_limit = (size_t)256 << 20;
static uint64_t fc_last_end_ns;
static uint64_t fc_kernel_ns; /* kernel time of the last collection */
static int fc_state;      /* 0 = not started, 1 = recording, -1 = disabled */
static int fc_soft_dirty; /* 0 = untested, 1 = usable, -1 = unavailable */
static int fc_in_collect;
static uint64_t fc_stat_collections, fc_stat_major, fc_stat_freed_objects,
    fc_stat_freed_bytes, fc_stat_last_ns, fc_stat_max_ns;
static __thread size_t fc_trace_pages, fc_trace_words;
static int fc_trace_level;
/*
 * Managed-heap high-water mark: young + promoted bytes the collector tracks.
 * Read through __heap_collect(17..21); costs one compare per allocation.
 */
static size_t fc_live_high_water;
/*
 * Tracked managed allocations since start (objects, bytes): __heap_collect(22,
 * 23). Differences between frames give per-frame allocation counts.
 */
static uint64_t fc_stat_track_n, fc_stat_track_bytes;
/*
 * Allocation-site sampling (diagnostic, off by default).
 * NYTRIX_HEAP_SITES=PATH counts every tracked allocation by its call chain:
 * up to FC_SITE_DEPTH return addresses read through frame pointers, inside
 * the recording thread's stack only. Runtime frames are chained only when the
 * runtime keeps frame pointers (NYTRIX_RUNTIME_FRAME_POINTERS=1). PATH gets
 * one line per chain at exit: "objects bytes module+0xoffset ...".
 */
#define FC_SITE_DEPTH 8u
#define FC_SITE_SLOTS 32768u
typedef struct fc_site {
  uintptr_t pc[FC_SITE_DEPTH];
  uint64_t n, bytes;
  /*
   * Released by the program (rt_free_local, rt_free, container frees).
   */
  uint64_t freed, freed_bytes;
} fc_site_t;
static fc_site_t *fc_sites;
/*
 * Live-object map for the site table: tracked pointer -> site slot + 1, and
 * its size. Lets `n - freed` per site show what would leak with the
 * collector off (run with NYTRIX_HEAP_SITES_NOCOLLECT=1). Diagnostic only.
 */
#define FC_SITE_MAP_BITS 23u
#define FC_SITE_MAP_TOMB ((uintptr_t)1)
typedef struct {
  uintptr_t key;
  uint32_t site;
  uint32_t bytes;
} fc_site_live_t;
static fc_site_live_t *fc_site_map;
static atomic_flag fc_site_map_lock = ATOMIC_FLAG_INIT;
static int fc_sites_nocollect;
static const char *fc_sites_path;
static uint64_t fc_sites_dropped, fc_sites_frames;
static uintptr_t fc_stack_high;
static uint64_t fc_trace_t[6];
static uintptr_t
    fc_stack_low; /* lowest address of the recording thread's stack */
static uintptr_t fc_excludes[FC_MAX_EXCLUDES][2];
static size_t fc_exclude_n;

static pthread_mutex_t fc_threads_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_t fc_threads[FC_MAX_THREADS];
static size_t fc_thread_n;
static int fc_thread_overflow;
static _Atomic int fc_parking;
static _Atomic int fc_parked;
static int fc_signal;

static bool fc_buf_reserve(int which, size_t bytes) {
  fc_buf_t *b = &fc_bufs[which];
  if (b->bytes >= bytes)
    return true;
  size_t want = b->bytes ? b->bytes : ((size_t)1 << 16);
  while (want < bytes) {
    if (want > SIZE_MAX / 2)
      return false;
    want *= 2;
  }
  void *fresh = mmap(NULL, want, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (fresh == MAP_FAILED)
    return false;
  if (b->data) {
    memcpy(fresh, b->data, b->bytes);
    munmap(b->data, b->bytes);
  }
  b->data = fresh;
  b->bytes = want;
  return true;
}

/*
 * Collector heap. Blocks for lists and dictionaries come from mapped chunks
 * that are never returned to the system, in fixed size classes with one free
 * list each. Three things follow that the C allocator cannot give:
 * a free block is all zero except one link word stored complemented, so
 * freed memory never looks like a reference; addresses are high, where no
 * small integer or text fragment collides with them; and the pages stay
 * mapped, so what the runtime's address oracle learned stays true.
 * Only the recording thread allocates; any thread may free.
 */
#define FC_CHUNK_BYTES ((size_t)4 << 20)
#define FC_INITIAL_SLAB_BYTES ((size_t)64 << 10)
#define FC_POOL_MAX ((size_t)64 << 10)
#define FC_POOL_CLASSES 112u
#define FC_MAX_CHUNKS 1024u
_Alignas(4096) static unsigned char fc_initial_slab[FC_INITIAL_SLAB_BYTES];
static _Atomic bool fc_initial_slab_used;
static uintptr_t fc_chunks[FC_MAX_CHUNKS];
static _Atomic size_t fc_chunk_n;
static uintptr_t fc_chunk_lo = UINTPTR_MAX, fc_chunk_hi;
static uintptr_t fc_bump, fc_bump_end;
static uintptr_t fc_pool_free[FC_POOL_CLASSES];
static _Atomic(uintptr_t) fc_foreign_free;
/*
 * While a background scan runs, a released block must not become another
 * object: the scan would take the new one for the one recorded there and
 * miss what it refers to. Such blocks wait here (linked through their first
 * word, complemented; the second holds the size class or FC_HOLD_LIBC).
 */
#define FC_HOLD_LIBC UINTPTR_MAX
#define FC_HOLD_ALIGNED (UINTPTR_MAX - 1u)
static _Atomic bool fc_hold;
static _Atomic(uintptr_t) fc_held;

static bool fc_hold_block(void *ptr, uintptr_t kind) {
  if (__builtin_expect(
          !atomic_load_explicit(&fc_hold, memory_order_acquire), 1))
    return false;
  uintptr_t *words = (uintptr_t *)ptr;
  words[1] = kind;
  uintptr_t head = atomic_load_explicit(&fc_held, memory_order_relaxed);
  do {
    words[0] = ~head;
  } while (!atomic_compare_exchange_weak_explicit(
      &fc_held, &head, (uintptr_t)ptr, memory_order_acq_rel,
      memory_order_acquire));
  return true;
}

/*
 * The cycle is over: hand the blocks out again. Recording thread only.
 */
static void fc_hold_end(void) {
  atomic_store_explicit(&fc_hold, false, memory_order_release);
  uintptr_t node = atomic_exchange_explicit(&fc_held, 0, memory_order_acq_rel);
  while (node) {
    uintptr_t *words = (uintptr_t *)node;
    uintptr_t next = ~words[0], kind = words[1];
    words[0] = words[1] = 0;
    if (kind == FC_HOLD_LIBC) {
      rt_oracle_free((void *)node);
    } else if (kind == FC_HOLD_ALIGNED) {
      rt_oracle_before_release((void *)node);
      ny_aligned_free((void *)node);
    } else {
      words[0] = ~fc_pool_free[kind];
      fc_pool_free[kind] = node;
    }
    node = next;
  }
}

/*
 * 16-byte steps to 1 KiB, then eight steps per doubling.
 */
static inline unsigned fc_pool_class(size_t bytes, size_t *rounded) {
  if (bytes <= 1024) {
    size_t r = (bytes + 15u) & ~(size_t)15u;
    if (r < 16)
      r = 16;
    *rounded = r;
    return (unsigned)(r / 16u) - 1u; /* 0..63 */
  }
  unsigned shift =
      63u - (unsigned)__builtin_clzll((unsigned long long)(bytes - 1u));
  size_t step = (size_t)1 << (shift - 3u);
  size_t r = (bytes + step - 1u) & ~(step - 1u);
  *rounded = r;
  size_t base = (size_t)1 << shift;
  unsigned idx = r == base * 2u ? 8u : (unsigned)((r - base) / step);
  return 64u + (shift - 10u) * 8u + idx - 1u;
}

static inline bool fc_pool_owns(uintptr_t p) {
  if (atomic_load_explicit(&fc_initial_slab_used, memory_order_acquire) &&
      p - (uintptr_t)fc_initial_slab < FC_INITIAL_SLAB_BYTES)
    return true;
  if (p < fc_chunk_lo || p >= fc_chunk_hi)
    return false;
  size_t n = atomic_load_explicit(&fc_chunk_n, memory_order_acquire);
  for (size_t i = 0; i < n; ++i)
    if (p - fc_chunks[i] < FC_CHUNK_BYTES)
      return true;
  return false;
}

/*
 * A large managed object: true when the block waits for the scan.
 */
bool rt_fc_hold_aligned(void *base) {
  return fc_hold_block(base, FC_HOLD_ALIGNED);
}

bool rt_fc_pool_owns(const void *ptr) { return fc_pool_owns((uintptr_t)ptr); }

static void fc_pool_drain_foreign(void) {
  uintptr_t node =
      atomic_exchange_explicit(&fc_foreign_free, 0, memory_order_acq_rel);
  while (node) {
    uintptr_t *words = (uintptr_t *)node;
    uintptr_t next = ~words[0];
    unsigned cls = (unsigned)words[1];
    words[1] = 0;
    words[0] = ~fc_pool_free[cls];
    fc_pool_free[cls] = node;
    node = next;
  }
}

void *rt_fc_block_alloc(size_t bytes) {
  if (!g_rt_fc_tracking || bytes == 0 || bytes > FC_POOL_MAX)
    return NULL;
  size_t rounded = 0;
  unsigned cls = fc_pool_class(bytes, &rounded);
  if (cls >= FC_POOL_CLASSES)
    return NULL;
  uintptr_t block = fc_pool_free[cls];
  if (block) {
    uintptr_t *words = (uintptr_t *)block;
    fc_pool_free[cls] = ~words[0];
    words[0] = 0;
    return (void *)block;
  }
  if (atomic_load_explicit(&fc_foreign_free, memory_order_relaxed) &&
      !atomic_load_explicit(&fc_hold, memory_order_relaxed)) {
    fc_pool_drain_foreign();
    block = fc_pool_free[cls];
    if (block) {
      uintptr_t *words = (uintptr_t *)block;
      fc_pool_free[cls] = ~words[0];
      words[0] = 0;
      return (void *)block;
    }
  }
  if (fc_bump_end - fc_bump < rounded) {
    if (fc_bump == 0 && rounded <= FC_INITIAL_SLAB_BYTES &&
        !atomic_load_explicit(&fc_initial_slab_used, memory_order_relaxed)) {
      rt_map_oracle_add((uintptr_t)fc_initial_slab, FC_INITIAL_SLAB_BYTES);
      atomic_store_explicit(&fc_initial_slab_used, true, memory_order_release);
      fc_bump = (uintptr_t)fc_initial_slab;
      fc_bump_end = fc_bump + FC_INITIAL_SLAB_BYTES;
    } else {
      size_t n = atomic_load_explicit(&fc_chunk_n, memory_order_relaxed);
      if (n >= FC_MAX_CHUNKS)
        return NULL;
      void *chunk = mmap(NULL, FC_CHUNK_BYTES, PROT_READ | PROT_WRITE,
                         MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
      if (chunk == MAP_FAILED)
        return NULL;
      rt_map_oracle_add((uintptr_t)chunk, FC_CHUNK_BYTES);
      fc_chunks[n] = (uintptr_t)chunk;
      if ((uintptr_t)chunk < fc_chunk_lo)
        fc_chunk_lo = (uintptr_t)chunk;
      if ((uintptr_t)chunk + FC_CHUNK_BYTES > fc_chunk_hi)
        fc_chunk_hi = (uintptr_t)chunk + FC_CHUNK_BYTES;
      atomic_store_explicit(&fc_chunk_n, n + 1, memory_order_release);
      fc_bump = (uintptr_t)chunk;
      fc_bump_end = fc_bump + FC_CHUNK_BYTES;
    }
  }
  block = fc_bump;
  fc_bump += rounded;
  return (void *)block;
}
void rt_fc_block_free(void *ptr, size_t bytes) {
  if (!ptr)
    return;
  if (!fc_pool_owns((uintptr_t)ptr)) {
    /*
     * From the C allocator. While the collector runs, do not leave
     * references behind in memory it will read as roots.
     */
    if (fc_state > 0 && bytes <= ((size_t)1 << 20))
      memset(ptr, 0, bytes);
    if (bytes >= 16 && fc_hold_block(ptr, FC_HOLD_LIBC))
      return;
    rt_oracle_free(ptr);
    return;
  }
  size_t rounded = 0;
  unsigned cls = fc_pool_class(bytes, &rounded);
  memset(ptr, 0, rounded);
  if (fc_hold_block(ptr, cls))
    return;
  uintptr_t *words = (uintptr_t *)ptr;
  if (g_rt_fc_tracking) {
    words[0] = ~fc_pool_free[cls];
    fc_pool_free[cls] = (uintptr_t)ptr;
    return;
  }
  /*
   * Another thread: hand the block to the owner.
   */
  words[1] = cls;
  uintptr_t head = atomic_load_explicit(&fc_foreign_free, memory_order_acquire);
  do {
    words[0] = ~head;
  } while (!atomic_compare_exchange_weak_explicit(
      &fc_foreign_free, &head, (uintptr_t)ptr, memory_order_acq_rel,
      memory_order_acquire));
}

static void fc_site_map_put(uintptr_t key, uint32_t site, size_t bytes) {
  if (!fc_site_map || key < 4096)
    return;
  size_t mask = ((size_t)1 << FC_SITE_MAP_BITS) - 1u;
  size_t h = (size_t)((key >> 3) * 0x9E3779B97F4A7C15ull) >> 20;
  while (atomic_flag_test_and_set_explicit(&fc_site_map_lock,
                                           memory_order_acquire)) {
  }
  for (size_t probe = 0; probe < 4096; ++probe) {
    fc_site_live_t *e = &fc_site_map[(h + probe) & mask];
    if (e->key == 0 || e->key == FC_SITE_MAP_TOMB || e->key == key) {
      e->key = key;
      e->site = site + 1u;
      e->bytes = (uint32_t)(bytes > UINT32_MAX ? UINT32_MAX : bytes);
      break;
    }
  }
  atomic_flag_clear_explicit(&fc_site_map_lock, memory_order_release);
}

/*
 * A tracked object was released by the program: credit its site.
 */
void rt_fc_site_note_free(uintptr_t key) {
  if (__builtin_expect(!fc_site_map, 1) || key < 4096)
    return;
  size_t mask = ((size_t)1 << FC_SITE_MAP_BITS) - 1u;
  size_t h = (size_t)((key >> 3) * 0x9E3779B97F4A7C15ull) >> 20;
  while (atomic_flag_test_and_set_explicit(&fc_site_map_lock,
                                           memory_order_acquire)) {
  }
  for (size_t probe = 0; probe < 4096; ++probe) {
    fc_site_live_t *e = &fc_site_map[(h + probe) & mask];
    if (e->key == 0)
      break;
    if (e->key == key) {
      fc_site_t *s = &fc_sites[e->site - 1u];
      ++s->freed;
      s->freed_bytes += e->bytes;
      e->key = FC_SITE_MAP_TOMB;
      break;
    }
  }
  atomic_flag_clear_explicit(&fc_site_map_lock, memory_order_release);
}

__attribute__((noinline)) static void fc_site_record(size_t bytes,
                                                     uintptr_t ptr) {
  uintptr_t pc[FC_SITE_DEPTH] = {0};
  uintptr_t *fp = (uintptr_t *)__builtin_frame_address(0);
  for (unsigned i = 0; i < FC_SITE_DEPTH; ++i) {
    uintptr_t at = (uintptr_t)fp;
    if (!fc_stack_high || at < fc_stack_low || at + 16 > fc_stack_high ||
        (at & 7u))
      break;
    pc[i] = fp[1];
    uintptr_t *next = (uintptr_t *)fp[0];
    if ((uintptr_t)next <= at)
      break;
    fp = next;
  }
  uint64_t h = 1469598103934665603ull;
  for (unsigned i = 0; i < FC_SITE_DEPTH; ++i)
    h = (h ^ pc[i]) * 1099511628211ull;
  for (unsigned probe = 0; probe < 64u; ++probe) {
    fc_site_t *s = &fc_sites[(h + probe) & (FC_SITE_SLOTS - 1u)];
    if (s->n == 0) {
      memcpy(s->pc, pc, sizeof pc);
    } else if (memcmp(s->pc, pc, sizeof pc) != 0) {
      continue;
    }
    ++s->n;
    s->bytes += bytes;
    fc_site_map_put(ptr, (uint32_t)(s - fc_sites), bytes);
    return;
  }
  ++fc_sites_dropped;
}

static void fc_sites_dump(void) {
  if (!fc_sites || !fc_sites_path)
    return;
  FILE *out = fopen(fc_sites_path, "w");
  if (!out)
    return;
  fprintf(out, "# v2 tracked=%" PRIu64 " bytes=%" PRIu64 " dropped=%" PRIu64 "\n",
          fc_stat_track_n, fc_stat_track_bytes, fc_sites_dropped);
  for (size_t i = 0; i < FC_SITE_SLOTS; ++i) {
    const fc_site_t *s = &fc_sites[i];
    if (!s->n)
      continue;
    fprintf(out, "%" PRIu64 " %" PRIu64 " %" PRIu64 " %" PRIu64, s->n,
            s->bytes, s->freed, s->freed_bytes);
    for (unsigned d = 0; d < FC_SITE_DEPTH && s->pc[d]; ++d) {
      Dl_info info;
      if (dladdr((void *)s->pc[d], &info) && info.dli_fname)
        fprintf(out, " %s+0x%" PRIxPTR, info.dli_fname,
                s->pc[d] - (uintptr_t)info.dli_fbase);
      else
        fprintf(out, " ?+0x%" PRIxPTR, s->pc[d]);
    }
    fputc('\n', out);
  }
  fclose(out);
}

void rt_fc_track_slow(uintptr_t ptr, uint32_t kind, size_t bytes) {
  if (fc_in_collect || !ptr)
    return;
  if (!fc_buf_reserve(FC_BUF_YOUNG, (fc_young_n + 1) * sizeof(fc_obj_t)))
    return;
  fc_obj_t *young = (fc_obj_t *)fc_bufs[FC_BUF_YOUNG].data;
  young[fc_young_n].ptr = ptr;
  young[fc_young_n].kind = kind;
  young[fc_young_n].mark = 0;
  ++fc_young_n;
  fc_young_bytes += bytes ? bytes : 96;
  if (fc_young_bytes + fc_promoted_bytes > fc_live_high_water)
    fc_live_high_water = fc_young_bytes + fc_promoted_bytes;
  ++fc_stat_track_n;
  fc_stat_track_bytes += bytes ? bytes : 96;
  if (__builtin_expect(fc_sites != NULL, 0))
    fc_site_record(bytes ? bytes : 96, ptr);
}

void rt_fc_thread_enter(void) {
  pthread_mutex_lock(&fc_threads_lock);
  if (fc_thread_n < FC_MAX_THREADS)
    fc_threads[fc_thread_n++] = pthread_self();
  else
    fc_thread_overflow = 1;
  pthread_mutex_unlock(&fc_threads_lock);
}

void rt_fc_thread_exit(void) {
  pthread_t self = pthread_self();
  pthread_mutex_lock(&fc_threads_lock);
  for (size_t i = 0; i < fc_thread_n; ++i) {
    if (pthread_equal(fc_threads[i], self)) {
      fc_threads[i] = fc_threads[--fc_thread_n];
      break;
    }
  }
  pthread_mutex_unlock(&fc_threads_lock);
}

static void fc_park_handler(int sig) {
  (void)sig;
  int saved = errno;
  atomic_fetch_add_explicit(&fc_parked, 1, memory_order_release);
  while (atomic_load_explicit(&fc_parking, memory_order_acquire)) {
    struct timespec ts = {0, 50000};
    nanosleep(&ts, NULL);
  }
  atomic_fetch_sub_explicit(&fc_parked, 1, memory_order_release);
  errno = saved;
}

static uint64_t fc_now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

/*
 * Parks every runtime thread but the caller. Returns false, with nothing
 * parked, when one of them does not answer. Holds fc_threads_lock on
 * success so no thread starts or ends while the world is stopped.
 */
static bool fc_stop_world(void) {
  pthread_mutex_lock(&fc_threads_lock);
  if (fc_thread_overflow) {
    pthread_mutex_unlock(&fc_threads_lock);
    return false;
  }
  if (!fc_signal) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = fc_park_handler;
    sa.sa_flags = SA_RESTART;
    sigemptyset(&sa.sa_mask);
    int sig = SIGRTMIN + 6;
    if (sig > SIGRTMAX || sigaction(sig, &sa, NULL) != 0) {
      pthread_mutex_unlock(&fc_threads_lock);
      return false;
    }
    fc_signal = sig;
  }
  /*
   * A handler from the previous collection may still be on its way out.
   */
  uint64_t deadline = fc_now_ns() + UINT64_C(200000000);
  while (atomic_load_explicit(&fc_parked, memory_order_acquire) != 0) {
    if (fc_now_ns() > deadline) {
      pthread_mutex_unlock(&fc_threads_lock);
      return false;
    }
    sched_yield();
  }
  atomic_store_explicit(&fc_parking, 1, memory_order_release);
  pthread_t self = pthread_self();
  int sent = 0;
  for (size_t i = 0; i < fc_thread_n; ++i) {
    if (pthread_equal(fc_threads[i], self))
      continue;
    if (pthread_kill(fc_threads[i], fc_signal) == 0)
      ++sent;
  }
  while (atomic_load_explicit(&fc_parked, memory_order_acquire) < sent) {
    if (fc_now_ns() > deadline) {
      atomic_store_explicit(&fc_parking, 0, memory_order_release);
      pthread_mutex_unlock(&fc_threads_lock);
      return false;
    }
    sched_yield();
  }
  return true;
}

static void fc_start_world(void) {
  atomic_store_explicit(&fc_parking, 0, memory_order_release);
  pthread_mutex_unlock(&fc_threads_lock);
}

/*
 * LSD radix sort by start address into `scratch` and back: four 11-bit
 * digits cover the 44 significant bits of a 16-byte-aligned user address.
 * Allocations from the same pool are often ordered or occupy a few digits;
 * an invariant digit cannot change the stable order. No allocation and no
 * recursion while the world is stopped.
 */
static void fc_sort_ranges(fc_range_t *v, fc_range_t *scratch, size_t n) {
  if (n < 2)
    return;
  uintptr_t first = v[0].start, previous = first;
  uint64_t varying = 0;
  bool ordered = true;
  for (size_t i = 1; i < n; ++i) {
    uintptr_t start = v[i].start;
    varying |= (uint64_t)(start ^ first);
    ordered &= previous <= start;
    previous = start;
  }
  if (ordered)
    return;
  fc_range_t *src = v, *dst = scratch;
  for (unsigned pass = 0; pass < 4; ++pass) {
    unsigned shift = 4u + pass * 11u;
    if (((varying >> shift) & 2047u) == 0)
      continue;
    size_t count[2048];
    memset(count, 0, sizeof(count));
    for (size_t i = 0; i < n; ++i)
      ++count[((uint64_t)src[i].start >> shift) & 2047u];
    size_t sum = 0;
    for (size_t d = 0; d < 2048; ++d) {
      size_t next = sum + count[d];
      count[d] = sum;
      sum = next;
    }
    for (size_t i = 0; i < n; ++i)
      dst[count[((uint64_t)src[i].start >> shift) & 2047u]++] = src[i];
    fc_range_t *t = src;
    src = dst;
    dst = t;
  }
  /*
   * Finish the bits a digit sort does not see (the low four, and anything
   * above bit 47). The result may be in scratch after an odd number of passes.
   */
  for (size_t i = 1; i < n; ++i) {
    fc_range_t key = src[i];
    size_t j = i;
    while (j > 0 && src[j - 1].start > key.start) {
      src[j] = src[j - 1];
      --j;
    }
    src[j] = key;
  }
  if (src != v)
    memcpy(v, src, n * sizeof(*v));
}

typedef struct fc_ctx {
  fc_obj_t *cand;
  size_t cand_n;
  fc_range_t *ranges;
  size_t range_n;
  uintptr_t lo, hi; /* [lo, hi) covers every candidate range */
  /*
   * The same, split: candidates in the collector heap and candidates in the
   * C heap sit far apart, and almost no stray word falls in either.
   */
  uintptr_t lo_a, span_a, lo_b, span_b;
  /*
   * One bit per 4 KiB page of each span: set where a candidate has memory.
   * Small enough to stay in cache, and it turns away the commonest stray
   * word, a pointer to something else in the same heap.
   */
  const uint64_t *pages_a, *pages_b;
  fc_extent_t *extents;
  /*
   * Hashed set of the 64-byte granules candidates occupy. Most words that
   * land in the span point at something else; this rejects them without a
   * search. A false positive only costs the search.
   */
  uint64_t *filter;
  uint32_t *stack;
  size_t stack_n;
  size_t marked;
  /*
   * Final pass of a background cycle: an object marked earlier was read
   * earlier, so its part of a page written since is read again.
   */
  bool rescan;
} fc_ctx_t;

/*
 * Index of the first range whose end is above `addr`.
 */
static size_t fc_range_lower(const fc_ctx_t *c, uintptr_t addr) {
  size_t lo = 0, hi = c->range_n;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (c->ranges[mid].end <= addr)
      lo = mid + 1;
    else
      hi = mid;
  }
  return lo;
}

#define FC_FILTER_BITS 23u
static inline uint64_t fc_filter_bit(uintptr_t addr) {
  return (((uint64_t)addr >> 6) * UINT64_C(0x9E3779B97F4A7C15)) >>
         (64u - FC_FILTER_BITS);
}

static __attribute__((noinline)) void fc_mark_addr(fc_ctx_t *c,
                                                   uintptr_t addr) {
  uint64_t bit = fc_filter_bit(addr);
  if (!((c->filter[bit >> 6] >> (bit & 63u)) & 1u))
    return;
  size_t i = fc_range_lower(c, addr);
  if (i >= c->range_n || c->ranges[i].start > addr)
    return;
  fc_obj_t *o = &c->cand[c->ranges[i].obj];
  if (__atomic_load_n(&o->mark, __ATOMIC_RELAXED))
    return;
  /*
   * Several helpers may find the object at once; one of them records it.
   */
  if (__atomic_exchange_n(&o->mark, 1u, __ATOMIC_RELAXED))
    return;
  ++c->marked;
  c->stack[c->stack_n++] = c->ranges[i].obj;
}

/*
 * A reference is the address itself, or the address carried as a tagged
 * integer ((p << 1) | 1, what an integer-typed slot holding a pointer turns
 * into at a dynamic boundary), or the native encoding.
 */
static inline bool fc_in_spans(const fc_ctx_t *c, uintptr_t w) {
  return w - c->lo_a < c->span_a || w - c->lo_b < c->span_b;
}

static inline bool fc_page_bit(const uint64_t *bits, uintptr_t offset) {
  uintptr_t page = offset >> 12;
  return bits && ((bits[page >> 6] >> (page & 63u)) & 1u);
}

/*
 * In a span and on a page that holds a candidate.
 */
static inline bool fc_candidate_page(const fc_ctx_t *c, uintptr_t w) {
  if (w - c->lo_a < c->span_a)
    return !c->pages_a || fc_page_bit(c->pages_a, w - c->lo_a);
  if (w - c->lo_b < c->span_b)
    return !c->pages_b || fc_page_bit(c->pages_b, w - c->lo_b);
  return false;
}

static inline void fc_scan_word(fc_ctx_t *c, uintptr_t w) {
  if (fc_in_spans(c, w)) {
    if (fc_candidate_page(c, w))
      fc_mark_addr(c, w);
    return;
  }
  if (w & 1u) {
    uintptr_t untagged = w >> 1;
    if (fc_candidate_page(c, untagged))
      fc_mark_addr(c, untagged);
    return;
  }
  if (NY_NATIVE_IS(w)) {
    uintptr_t decoded = (uintptr_t)NY_NATIVE_DECODE(w);
    if (fc_candidate_page(c, decoded))
      fc_mark_addr(c, decoded);
  }
}

/*
 * The hot loop. Root memory is mostly pixels, vertices and text, where
 * whether a word is odd is a coin toss, so the three forms a reference can
 * take are tested without branching and only a word that lands in a
 * candidate span leaves the loop body.
 */
static void fc_scan_words_scalar(fc_ctx_t *c, const uintptr_t *words,
                                 size_t n) {
  const uintptr_t lo_a = c->lo_a, span_a = c->span_a;
  const uintptr_t lo_b = c->lo_b, span_b = c->span_b;
  for (size_t i = 0; i < n; ++i) {
    uintptr_t w = words[i];
    uintptr_t untagged = w >> 1;
    uintptr_t decoded = (uintptr_t)NY_NATIVE_DECODE(w);
    unsigned hit = (unsigned)(w - lo_a < span_a) |
                   (unsigned)(w - lo_b < span_b) |
                   (unsigned)(untagged - lo_a < span_a) |
                   (unsigned)(untagged - lo_b < span_b) |
                   (unsigned)(decoded - lo_a < span_a) |
                   (unsigned)(decoded - lo_b < span_b);
    if (__builtin_expect(hit, 0))
      fc_scan_word(c, w);
  }
}

#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
/*
 * Apply the scalar span test to four words at once. XOR the sign bit before
 * the signed comparison to implement an unsigned subtraction/range test.
 * The vector filter admits exactly the same possible references as the
 * scalar filter; only fc_scan_word decides which encoding actually applies.
 */
static __attribute__((target("avx2"))) inline __m256i
fc_scan_span4(__m256i w, __m256i tagged, __m256i native, __m256i lo,
              __m256i limit, __m256i bias) {
  __m256i raw_hit = _mm256_cmpgt_epi64(
      limit, _mm256_xor_si256(_mm256_sub_epi64(w, lo), bias));
  __m256i tagged_hit = _mm256_cmpgt_epi64(
      limit, _mm256_xor_si256(_mm256_sub_epi64(tagged, lo), bias));
  __m256i native_hit = _mm256_cmpgt_epi64(
      limit, _mm256_xor_si256(_mm256_sub_epi64(native, lo), bias));
  return _mm256_or_si256(raw_hit, _mm256_or_si256(tagged_hit, native_hit));
}

static __attribute__((target("avx2"))) void
fc_scan_words_avx2(fc_ctx_t *c, const uintptr_t *words, size_t n) {
  const __m256i bias = _mm256_set1_epi64x(INT64_MIN);
  const __m256i lo_a = _mm256_set1_epi64x((int64_t)c->lo_a);
  const __m256i lo_b = _mm256_set1_epi64x((int64_t)c->lo_b);
  const __m256i limit_a = _mm256_xor_si256(
      _mm256_set1_epi64x((int64_t)c->span_a), bias);
  const __m256i limit_b = _mm256_xor_si256(
      _mm256_set1_epi64x((int64_t)c->span_b), bias);
  /*
   * Root memory can disappear while a foreign thread unmaps it. Align the
   * loads so no vector crosses a page boundary: a fault must not discard
   * live words on the preceding page when the fault guard resumes scanning.
   */
  while (n && ((uintptr_t)words & 31u)) {
    fc_scan_word(c, *words++);
    --n;
  }
  while (n >= 8) {
    __m256i w0 = _mm256_load_si256((const __m256i *)words);
    __m256i w1 = _mm256_load_si256((const __m256i *)(words + 4));
    __m256i t0 = _mm256_srli_epi64(w0, 1);
    __m256i t1 = _mm256_srli_epi64(w1, 1);
    __m256i d0 = _mm256_srli_epi64(w0, NY_NATIVE_SHIFT);
    __m256i d1 = _mm256_srli_epi64(w1, NY_NATIVE_SHIFT);
    __m256i h0 = fc_scan_span4(w0, t0, d0, lo_a, limit_a, bias);
    __m256i h1 = fc_scan_span4(w1, t1, d1, lo_a, limit_a, bias);
    if (c->span_b) {
      h0 = _mm256_or_si256(
          h0, fc_scan_span4(w0, t0, d0, lo_b, limit_b, bias));
      h1 = _mm256_or_si256(
          h1, fc_scan_span4(w1, t1, d1, lo_b, limit_b, bias));
    }
    unsigned m0 = (unsigned)_mm256_movemask_pd(_mm256_castsi256_pd(h0));
    unsigned m1 = (unsigned)_mm256_movemask_pd(_mm256_castsi256_pd(h1));
    if (__builtin_expect((m0 | m1) != 0, 0)) {
      if (m0) {
        uintptr_t lanes[4];
        _mm256_storeu_si256((__m256i *)lanes, w0);
        do {
          fc_scan_word(c, lanes[__builtin_ctz(m0)]);
          m0 &= m0 - 1u;
        } while (m0);
      }
      if (m1) {
        uintptr_t lanes[4];
        _mm256_storeu_si256((__m256i *)lanes, w1);
        do {
          fc_scan_word(c, lanes[__builtin_ctz(m1)]);
          m1 &= m1 - 1u;
        } while (m1);
      }
    }
    words += 8;
    n -= 8;
  }
  while (n >= 4) {
    __m256i w = _mm256_load_si256((const __m256i *)words);
    __m256i tagged = _mm256_srli_epi64(w, 1);
    __m256i native = _mm256_srli_epi64(w, NY_NATIVE_SHIFT);
    __m256i hits = fc_scan_span4(w, tagged, native, lo_a, limit_a, bias);
    if (c->span_b)
      hits = _mm256_or_si256(
          hits, fc_scan_span4(w, tagged, native, lo_b, limit_b, bias));
    unsigned mask = (unsigned)_mm256_movemask_pd(_mm256_castsi256_pd(hits));
    if (__builtin_expect(mask != 0, 0)) {
      uintptr_t lanes[4];
      _mm256_storeu_si256((__m256i *)lanes, w);
      do {
        fc_scan_word(c, lanes[__builtin_ctz(mask)]);
        mask &= mask - 1u;
      } while (mask);
    }
    words += 4;
    n -= 4;
  }
  while (n) {
    fc_scan_word(c, *words++);
    --n;
  }
}
#endif

static void fc_scan_words(fc_ctx_t *c, const uintptr_t *words, size_t n) {
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
  if (n >= 16
#if !defined(__AVX2__)
      && __builtin_cpu_supports("avx2")
#endif
  ) {
    fc_scan_words_avx2(c, words, n);
    return;
  }
#endif
  fc_scan_words_scalar(c, words, n);
}

/*
 * Scans live memory [s, e) that belongs to no candidate and no excluded
 * table. `copy` holds the bytes of [base, ...).
 */
static void fc_scan_root_piece(fc_ctx_t *c, uintptr_t base,
                               const unsigned char *copy, uintptr_t s,
                               uintptr_t e) {
  s = (s + 7u) & ~(uintptr_t)7u;
  e &= ~(uintptr_t)7u;
  if (s >= e)
    return;
  if (s >= c->hi || e <= c->lo) {
    fc_trace_words += (e - s) / sizeof(uintptr_t);
    fc_scan_words(c, (const uintptr_t *)(copy + (s - base)),
                  (e - s) / sizeof(uintptr_t));
    return;
  }
  /*
   * Walk the candidate ranges that overlap the piece once, in order.
   */
  size_t i = fc_range_lower(c, s);
  while (s < e) {
    uintptr_t stop = e;
    if (i < c->range_n) {
      if (c->ranges[i].start <= s) {
        uintptr_t after = (c->ranges[i].end + 7u) & ~(uintptr_t)7u;
        if (c->rescan &&
            __atomic_load_n(&c->cand[c->ranges[i].obj].mark,
                            __ATOMIC_RELAXED) == 1u) {
          uintptr_t upto = after < e ? after : e;
          if (upto > s)
            fc_scan_words(c, (const uintptr_t *)(copy + (s - base)),
                          (upto - s) / sizeof(uintptr_t));
        }
        ++i;
        if (after > s)
          s = after;
        continue;
      }
      if (c->ranges[i].start < stop)
        stop = c->ranges[i].start & ~(uintptr_t)7u;
    }
    if (stop > s) {
      fc_trace_words += (stop - s) / sizeof(uintptr_t);
      fc_scan_words(c, (const uintptr_t *)(copy + (s - base)),
                    (stop - s) / sizeof(uintptr_t));
      s = stop;
    } else {
      s += 8u;
    }
  }
}

/*
 * Root memory is read in place. A thread the collector does not control (a
 * driver's, the JIT's) can unmap a page between the page listing and the
 * read, so the scan runs under a fault guard: a fault skips to the next page
 * instead of ending the process.
 * volatile: the only reader is the signal handler, which the compiler
 * cannot see; without it the store before the scan loop is removed.
 */
static __thread sigjmp_buf *volatile fc_fault_jmp;
static __thread volatile uintptr_t fc_fault_addr;
static struct sigaction fc_old_segv, fc_old_bus;

static void fc_fault_handler(int sig, siginfo_t *info, void *uctx) {
  if (fc_fault_jmp) {
    fc_fault_addr = (uintptr_t)info->si_addr;
    siglongjmp(*fc_fault_jmp, 1);
  }
  const struct sigaction *old = sig == SIGBUS ? &fc_old_bus : &fc_old_segv;
  if (old->sa_flags & SA_SIGINFO) {
    if (old->sa_sigaction) {
      old->sa_sigaction(sig, info, uctx);
      return;
    }
  } else if (old->sa_handler != SIG_DFL && old->sa_handler != SIG_IGN) {
    old->sa_handler(sig);
    return;
  }
  /*
   * No earlier handler: restore the default and let the fault recur.
   */
  signal(sig, SIG_DFL);
}

static void fc_fault_guard_install(void) {
  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_sigaction = fc_fault_handler;
  sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER;
  sigemptyset(&sa.sa_mask);
  sigaction(SIGSEGV, &sa, &fc_old_segv);
  sigaction(SIGBUS, &sa, &fc_old_bus);
}

static void fc_fault_guard_remove(void) {
  sigaction(SIGSEGV, &fc_old_segv, NULL);
  sigaction(SIGBUS, &fc_old_bus, NULL);
}

static __attribute__((noinline)) void fc_scan_root_run(fc_ctx_t *c, uintptr_t s,
                                                       uintptr_t e) {
  volatile uintptr_t cursor = s;
  sigjmp_buf jmp;
  /*
   * The handler runs with SA_NODEFER and an empty mask: nothing to restore.
   */
  if (sigsetjmp(jmp, 0) != 0) {
    /*
     * The page at the fault is gone; continue after it.
     */
    uintptr_t at = fc_fault_addr;
    uintptr_t next =
        ((at >= cursor && at < e ? at : cursor) & ~(uintptr_t)4095u) + 4096u;
    cursor = next;
  }
  fc_fault_jmp = &jmp;
  while (cursor < e) {
    uintptr_t cur = cursor;
    /*
     * A few pages at a time, so a fault loses little.
     */
    uintptr_t piece_end = (cur & ~(uintptr_t)4095u) + 16u * 4096u;
    if (piece_end > e)
      piece_end = e;
    /*
     * fc_scan_root_span has already split the run at every exclusion.
     */
    fc_scan_root_piece(c, cur, (const unsigned char *)cur, cur, piece_end);
    cursor = piece_end;
  }
  fc_fault_jmp = NULL;
}

/*
 * First exclusion whose end is above `addr`. The table is sorted and merged
 * once per collection, so spans walk only the exclusions they overlap
 * instead of testing every runtime table for every span.
 */
static size_t fc_exclude_lower(uintptr_t addr) {
  size_t lo = 0, hi = fc_exclude_n;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (fc_excludes[mid][1] <= addr)
      lo = mid + 1;
    else
      hi = mid;
  }
  return lo;
}

static void fc_excludes_sort(void) {
  for (size_t i = 1; i < fc_exclude_n; ++i) {
    uintptr_t s = fc_excludes[i][0], e = fc_excludes[i][1];
    size_t j = i;
    while (j > 0 && (fc_excludes[j - 1][0] > s ||
                     (fc_excludes[j - 1][0] == s &&
                      fc_excludes[j - 1][1] > e))) {
      fc_excludes[j][0] = fc_excludes[j - 1][0];
      fc_excludes[j][1] = fc_excludes[j - 1][1];
      --j;
    }
    fc_excludes[j][0] = s;
    fc_excludes[j][1] = e;
  }
  size_t w = 0;
  for (size_t i = 0; i < fc_exclude_n; ++i) {
    if (w > 0 && fc_excludes[i][0] <= fc_excludes[w - 1][1]) {
      if (fc_excludes[i][1] > fc_excludes[w - 1][1])
        fc_excludes[w - 1][1] = fc_excludes[i][1];
      continue;
    }
    if (w != i) {
      fc_excludes[w][0] = fc_excludes[i][0];
      fc_excludes[w][1] = fc_excludes[i][1];
    }
    ++w;
  }
  fc_exclude_n = w;
}

/*
 * Scans the pages [rs, re) of root memory. Most written pages belong to the
 * runtime's own tables; those are stepped over here rather than inside the
 * guarded scan.
 */
static void fc_scan_root_span(fc_ctx_t *c, uintptr_t rs, uintptr_t re) {
  fc_trace_pages += (re - rs) >> 12;
  size_t x = fc_exclude_lower(rs);
  while (rs < re) {
    if (x < fc_exclude_n && fc_excludes[x][0] <= rs) {
      if (rs < fc_excludes[x][1])
        rs = fc_excludes[x][1];
      ++x;
      continue;
    }
    uintptr_t stop = re;
    if (x < fc_exclude_n && fc_excludes[x][0] < stop)
      stop = fc_excludes[x][0];
    if (stop > rs)
      fc_scan_root_run(c, rs, stop);
    rs = stop;
  }
}

static uintptr_t fc_parse_hex(const char **p) {
  uintptr_t v = 0;
  for (;; ++*p) {
    char ch = **p;
    unsigned d;
    if (ch >= '0' && ch <= '9')
      d = (unsigned)(ch - '0');
    else if (ch >= 'a' && ch <= 'f')
      d = (unsigned)(ch - 'a') + 10u;
    else
      break;
    v = (v << 4) | d;
  }
  return v;
}

#define FC_PM_SOFT_DIRTY (UINT64_C(1) << 55)
#define FC_PM_SWAPPED (UINT64_C(1) << 62)
#define FC_PM_PRESENT (UINT64_C(1) << 63)

/*
 * Reads /proc/self/maps into the maps buffer; returns its length or 0.
 */
static size_t fc_read_maps(void) {
  int maps_fd = open("/proc/self/maps", O_RDONLY | O_CLOEXEC);
  if (maps_fd < 0)
    return 0;
  char *maps = (char *)fc_bufs[FC_BUF_MAPS].data;
  size_t cap = fc_bufs[FC_BUF_MAPS].bytes;
  size_t len = 0;
  for (;;) {
    ssize_t got = read(maps_fd, maps + len, cap - 1 - len);
    if (got < 0 && errno == EINTR)
      continue;
    if (got <= 0)
      break;
    len += (size_t)got;
    if (len >= cap - 1) {
      close(maps_fd);
      return 0;
    }
  }
  close(maps_fd);
  maps[len] = '\0';
  return len;
}

#if FC_HAVE_WRITE_TRACKING
/*
 * Write tracking through userfaultfd (Linux 6.7 and later). Mappings are
 * registered for asynchronous write protection; one PAGEMAP_SCAN call then
 * returns the pages written since the previous call and protects them again,
 * atomically. Unlike the soft-dirty interface there is no separate pass over
 * every page of the process to clear bits and no per-page record to read,
 * which matters when the process is large (a program run in-process by the
 * JIT shares its address space with the compiler). Pages in mappings that
 * are not registered (created since the last registration, or of a kind
 * that cannot be) are always treated as written.
 */
static int fc_uffd = -1;
static int fc_pagemap_fd = -1;
static bool fc_register_due;
static unsigned fc_register_age;
static size_t fc_unregistered_pages;

static size_t fc_written_n, fc_written_new_n;
static bool fc_written_ok;
static long fc_tracked_pass(fc_ctx_t *c, bool scan);

static void fc_uffd_register_all(void) {
  size_t len = fc_read_maps();
  if (!len)
    return;
  const char *maps = (const char *)fc_bufs[FC_BUF_MAPS].data;
  const char *p = maps;
  while (*p) {
    const char *eol = strchr(p, '\n');
    if (!eol)
      eol = maps + len;
    uintptr_t start = fc_parse_hex(&p);
    if (*p == '-') {
      ++p;
      uintptr_t end = fc_parse_hex(&p);
      const char *perms = *p == ' ' ? p + 1 : p;
      if (perms[0] == 'r' && perms[1] == 'w' && perms[3] == 'p' &&
          end > start) {
        /*
         * Anonymous memory only: inode 0 and no path, or a bracketed name
         * such as [heap] and [stack].
         */
        const char *q = perms + 4;
        for (int field = 0; field < 3 && q < eol; ++field) {
          while (q < eol && *q == ' ')
            ++q;
          while (q < eol && *q != ' ')
            ++q;
        }
        while (q < eol && *q == ' ')
          ++q;
        if (q == eol || *q == '[') {
          struct uffdio_register reg;
          memset(&reg, 0, sizeof(reg));
          reg.range.start = start;
          reg.range.len = end - start;
          reg.mode = UFFDIO_REGISTER_MODE_WP;
          (void)ioctl(fc_uffd, UFFDIO_REGISTER, &reg);
        }
      }
    }
    p = *eol ? eol + 1 : eol;
  }
  fc_register_due = false;
}

static bool fc_uffd_start(void) {
  int fd = (int)syscall(SYS_userfaultfd, O_CLOEXEC | UFFD_USER_MODE_ONLY);
  if (fd < 0)
    return false;
  struct uffdio_api api;
  memset(&api, 0, sizeof(api));
  api.api = UFFD_API;
  api.features = UFFD_FEATURE_WP_ASYNC | UFFD_FEATURE_WP_UNPOPULATED;
  int pm = -1;
  if (ioctl(fd, UFFDIO_API, &api) != 0 ||
      !(api.features & UFFD_FEATURE_WP_ASYNC) ||
      (pm = open("/proc/self/pagemap", O_RDONLY | O_CLOEXEC)) < 0) {
    close(fd);
    return false;
  }
  /*
   * The scan interface must exist as well.
   */
  struct pm_scan_arg probe;
  memset(&probe, 0, sizeof(probe));
  probe.size = sizeof(probe);
  probe.start = (uintptr_t)&probe & ~(uintptr_t)4095u;
  probe.end = probe.start + 4096u;
  probe.category_mask = PAGE_IS_PRESENT;
  probe.return_mask = PAGE_IS_PRESENT;
  struct page_region one;
  probe.vec = (uintptr_t)&one;
  probe.vec_len = 1;
  if (ioctl(pm, PAGEMAP_SCAN, &probe) < 0) {
    close(pm);
    close(fd);
    return false;
  }
  fc_uffd = fd;
  fc_pagemap_fd = pm;
  if (!fc_buf_reserve(FC_BUF_MAPS, (size_t)8 << 20) ||
      !fc_buf_reserve(FC_BUF_PAGEMAP, (size_t)1 << 16)) {
    close(pm);
    close(fd);
    fc_uffd = fc_pagemap_fd = -1;
    return false;
  }
  fc_uffd_register_all();
  /*
   * Protect everything now, before the first object is recorded, so the
   * first collection reads only what the program wrote since and the
   * written set starts empty.
   */
  fc_written_ok = false;
  if (fc_tracked_pass(NULL, false) >= 0) {
    fc_written_ok = fc_buf_reserve(FC_BUF_WRITTEN_NEW, (size_t)1 << 16);
    fc_written_n = fc_written_new_n = 0;
  }
  return true;
}

/*
 * Pages written since the collector started, as sorted, disjoint
 * [start, end) pairs. Every recorded object was allocated after the start,
 * so a reference to one can only be in memory written since then, or in
 * memory that is not tracked. A full collection reads these pages instead
 * of every page of the process: a program run in-process by the JIT shares
 * the address space with gigabytes of compiler memory that it never writes.
 * `fc_written_ok` is false when the set could not be kept (out of memory,
 * or tracking did not start with everything protected); full collections
 * then read everything.
 */
static void fc_written_note(uintptr_t start, uintptr_t end) {
  if (!fc_written_ok)
    return;
  uintptr_t *v = (uintptr_t *)fc_bufs[FC_BUF_WRITTEN_NEW].data;
  if (fc_written_new_n > 0 && v[2 * fc_written_new_n - 1] == start) {
    v[2 * fc_written_new_n - 1] = end;
    return;
  }
  if (!fc_buf_reserve(FC_BUF_WRITTEN_NEW,
                      (fc_written_new_n + 1) * 2 * sizeof(uintptr_t))) {
    fc_written_ok = false;
    return;
  }
  v = (uintptr_t *)fc_bufs[FC_BUF_WRITTEN_NEW].data;
  v[2 * fc_written_new_n] = start;
  v[2 * fc_written_new_n + 1] = end;
  ++fc_written_new_n;
}

/*
 * Folds the pages of the last pass into the set. Both lists are sorted.
 */
static void fc_written_merge(void) {
  size_t a_n = fc_written_n, b_n = fc_written_new_n;
  fc_written_new_n = 0;
  if (!fc_written_ok || b_n == 0)
    return;
  if (!fc_buf_reserve(FC_BUF_WRITTEN_TMP,
                      (a_n + b_n) * 2 * sizeof(uintptr_t))) {
    fc_written_ok = false;
    return;
  }
  const uintptr_t *a = (const uintptr_t *)fc_bufs[FC_BUF_WRITTEN].data;
  const uintptr_t *b = (const uintptr_t *)fc_bufs[FC_BUF_WRITTEN_NEW].data;
  uintptr_t *out = (uintptr_t *)fc_bufs[FC_BUF_WRITTEN_TMP].data;
  size_t i = 0, j = 0, n = 0;
  while (i < a_n || j < b_n) {
    const uintptr_t *r;
    if (j >= b_n || (i < a_n && a[2 * i] <= b[2 * j]))
      r = &a[2 * i++];
    else
      r = &b[2 * j++];
    if (n > 0 && r[0] <= out[2 * n - 1]) {
      if (r[1] > out[2 * n - 1])
        out[2 * n - 1] = r[1];
    } else {
      out[2 * n] = r[0];
      out[2 * n + 1] = r[1];
      ++n;
    }
  }
  fc_buf_t swap = fc_bufs[FC_BUF_WRITTEN];
  fc_bufs[FC_BUF_WRITTEN] = fc_bufs[FC_BUF_WRITTEN_TMP];
  fc_bufs[FC_BUF_WRITTEN_TMP] = swap;
  fc_written_n = n;
}

/*
 * One PAGEMAP_SCAN pass over [from, to); every returned region is scanned
 * as root memory when `scan` is set and added to the written set when
 * `record` is. Returns pages seen, or -1.
 */
static long fc_pagemap_pass_range(fc_ctx_t *c, uint64_t from, uint64_t to,
                                  uint64_t flags, uint64_t mask, uint64_t anyof,
                                  uint64_t inverted, bool scan, bool record) {
  struct page_region *regions =
      (struct page_region *)fc_bufs[FC_BUF_PAGEMAP].data;
  size_t cap = fc_bufs[FC_BUF_PAGEMAP].bytes / sizeof(*regions);
  const uint64_t top = to;
  uint64_t at = from;
  long pages = 0;
  while (at < top) {
    struct pm_scan_arg arg;
    memset(&arg, 0, sizeof(arg));
    arg.size = sizeof(arg);
    arg.flags = flags;
    arg.start = at;
    arg.end = top;
    arg.vec = (uintptr_t)regions;
    arg.vec_len = cap;
    arg.category_mask = mask;
    arg.category_anyof_mask = anyof;
    arg.category_inverted = inverted;
    arg.return_mask = PAGE_IS_PRESENT;
    uint64_t t_io = fc_now_ns();
    long n = ioctl(fc_pagemap_fd, PAGEMAP_SCAN, &arg);
    fc_kernel_ns += fc_now_ns() - t_io;
    if (n < 0)
      return -1;
    for (long i = 0; i < n; ++i) {
      pages += (long)((regions[i].end - regions[i].start) >> 12);
      if (record)
        fc_written_note((uintptr_t)regions[i].start, (uintptr_t)regions[i].end);
      if (scan)
        fc_scan_root_span(c, (uintptr_t)regions[i].start,
                          (uintptr_t)regions[i].end);
    }
    if (arg.walk_end <= at || arg.walk_end >= top)
      break;
    at = arg.walk_end;
  }
  return pages;
}

static long fc_pagemap_pass(fc_ctx_t *c, uint64_t flags, uint64_t mask,
                            uint64_t anyof, uint64_t inverted, bool scan) {
  return fc_pagemap_pass_range(c, 4096, (UINT64_C(1) << 47) - 4096u, flags,
                               mask, anyof, inverted, scan, false);
}

/*
 * The tracked pass: pages of registered mappings written since the last
 * pass, which it protects again. Only populated pages: an untouched page
 * carries no reference, and once written it is populated without the
 * protection bit, so the next pass reports it. (Asking for unpopulated
 * pages as well makes the kernel report every hole of a sparse mapping,
 * such as the compiler's freed thread arenas, and reading those holes then
 * maps zero pages that every later pass has to walk.)
 */
static long fc_tracked_pass(fc_ctx_t *c, bool scan) {
  return fc_pagemap_pass_range(
      c, 4096, (UINT64_C(1) << 47) - 4096u, PM_SCAN_WP_MATCHING,
      PAGE_IS_WRITTEN | PAGE_IS_FILE | PAGE_IS_WPALLOWED,
      PAGE_IS_PRESENT | PAGE_IS_SWAPPED, PAGE_IS_FILE, scan, true);
}

/*
 * Synchronous write-protect fault tracker.
 *
 * The asynchronous PAGEMAP_SCAN interface above finds dirty pages by walking
 * the whole page-table range of the process on every minor collection.  In a
 * large process (compiler, assets, GPU buffers) that kernel walk is the
 * collection pause.  Here every registered page starts write-protected; a
 * write takes a userfaultfd WP fault, the handler thread records the page in
 * a lock-free ring and unprotects just that page.  A minor collection reads
 * and re-protects only the pages recorded since the previous collection: no
 * process-wide page-table walk and no separate clear pass.
 *
 * The handler thread shares no lock with the collector: the only memory it
 * touches is its own stack/TLS (excluded from protection) and the ring, which
 * is never registered.  That keeps a fault while the collector runs from
 * deadlocking on a mutex held by the faulting thread.
 *
 * Thread TLS/TCB blocks are never write-protected: the kernel writes rseq in
 * TLS while returning from a page fault, and a write-protected TLS page would
 * abort that thread instead of waking the userfault handler.  A thread's TLS
 * block occupies the top of its stack mapping (or, for the main thread, a
 * pair of adjacent mappings reached by the negative rseq offset from TP).
 * Those ranges are small and are scanned on every collection instead.
 */
#define FC_SYNC_RING_PAGES (1u << 18) /* 262144 dirty pages per cycle */
#define FC_SYNC_RING_MASK (FC_SYNC_RING_PAGES - 1u)
#define FC_SYNC_MAX_RANGES 4096u

extern const ptrdiff_t __rseq_offset;

typedef struct fc_sync_shared {
  _Atomic size_t tail;
  _Atomic size_t head;
  _Atomic int bad;
  _Atomic int ready;
  int fd;
  uintptr_t skip[8];
  size_t skip_n;
  uintptr_t pages[FC_SYNC_RING_PAGES];
} fc_sync_shared_t;

static bool fc_sync_mode;
static fc_sync_shared_t *fc_sync_ring;
static size_t fc_sync_ring_bytes;
static uintptr_t fc_sync_reg[FC_SYNC_MAX_RANGES][2];
static size_t fc_sync_reg_n;
static uintptr_t fc_sync_next[FC_SYNC_MAX_RANGES][2];
static uintptr_t fc_sync_gaps[FC_SYNC_MAX_RANGES][2];
static uintptr_t fc_sync_segments[FC_SYNC_MAX_RANGES][2];
static size_t fc_sync_segments_n;
static uintptr_t fc_sync_always[FC_SYNC_MAX_RANGES][2];
static size_t fc_sync_always_n;
static uintptr_t fc_sync_excl[FC_SYNC_MAX_RANGES][2];
static size_t fc_sync_excl_n;
static uintptr_t fc_sync_raw[FC_SYNC_MAX_RANGES][2];
static size_t fc_sync_raw_n;
static uintptr_t fc_sync_raw_prev[FC_SYNC_MAX_RANGES][2];
static size_t fc_sync_raw_prev_n;
static bool fc_sync_raw_valid;
static unsigned char fc_sync_raw_stack[FC_SYNC_MAX_RANGES];
static uintptr_t fc_sync_stack_lo, fc_sync_stack_hi;
static uintptr_t fc_sync_tcb_main;
static size_t fc_sync_tls_span;
static uint64_t fc_sync_task_hash_prev;
static bool fc_sync_task_valid;
static uintptr_t fc_sync_stack_maps[1024][2];
static size_t fc_sync_stack_maps_n;

static bool fc_sync_is_collector_buf(uintptr_t s, uintptr_t e) {
  for (int i = 0; i < FC_BUF_COUNT; ++i) {
    uintptr_t b = (uintptr_t)fc_bufs[i].data;
    if (b && s < b + fc_bufs[i].bytes && e > b)
      return true;
  }
  if (fc_sync_ring) {
    uintptr_t b = (uintptr_t)fc_sync_ring;
    if (s < b + fc_sync_ring_bytes && e > b)
      return true;
  }
  return false;
}

static bool fc_sync_range_skipped(uintptr_t s, uintptr_t e) {
  if (fc_sync_is_collector_buf(s, e))
    return true;
  if (fc_sync_ring) {
    for (size_t i = 0; i < fc_sync_ring->skip_n; ++i)
      if (s <= fc_sync_ring->skip[i] && fc_sync_ring->skip[i] < e)
        return true;
  }
  return false;
}

static void *fc_sync_handler_thread(void *arg) {
  fc_sync_shared_t *sh = (fc_sync_shared_t *)arg;
  uintptr_t skip[8];
  size_t nskip = 0;
  volatile char anchor = 0;
  skip[nskip++] = (uintptr_t)&anchor;
  skip[nskip++] = (uintptr_t)__errno_location();
  skip[nskip++] = (uintptr_t)pthread_self();
  pthread_attr_t attr;
  if (pthread_getattr_np(pthread_self(), &attr) == 0) {
    void *sa = NULL;
    size_t ss = 0;
    if (pthread_attr_getstack(&attr, &sa, &ss) == 0 && ss > 0) {
      skip[nskip++] = (uintptr_t)sa;
      skip[nskip++] = (uintptr_t)sa + ss - 1u;
    }
    pthread_attr_destroy(&attr);
  }
  for (size_t i = 0; i < nskip; ++i)
    sh->skip[i] = skip[i];
  sh->skip_n = nskip;
  atomic_store_explicit(&sh->ready, 1, memory_order_release);
  struct uffd_msg msg;
  for (;;) {
    ssize_t n = read(sh->fd, &msg, sizeof(msg));
    if (n != (ssize_t)sizeof(msg)) {
      if (n < 0)
        continue;
      continue;
    }
    if (msg.event != UFFD_EVENT_PAGEFAULT ||
        !(msg.arg.pagefault.flags & UFFD_PAGEFAULT_FLAG_WP))
      continue;
    uintptr_t page = msg.arg.pagefault.address & ~(uintptr_t)4095u;
    size_t t = atomic_load_explicit(&sh->tail, memory_order_relaxed);
    size_t h = atomic_load_explicit(&sh->head, memory_order_acquire);
    if (t - h < FC_SYNC_RING_PAGES) {
      sh->pages[t & FC_SYNC_RING_MASK] = page;
      atomic_store_explicit(&sh->tail, t + 1, memory_order_release);
    } else {
      atomic_store_explicit(&sh->bad, 1, memory_order_release);
    }
    struct uffdio_writeprotect wp;
    memset(&wp, 0, sizeof(wp));
    wp.range.start = page;
    wp.range.len = 4096u;
    wp.mode = 0;
    (void)ioctl(sh->fd, UFFDIO_WRITEPROTECT, &wp);
  }
  return NULL;
}

static void fc_sync_protect_range(uintptr_t s, uintptr_t e) {
  struct uffdio_writeprotect wp;
  memset(&wp, 0, sizeof(wp));
  wp.range.start = s;
  wp.range.len = e - s;
  wp.mode = UFFDIO_WRITEPROTECT_MODE_WP;
  (void)ioctl(fc_uffd, UFFDIO_WRITEPROTECT, &wp);
}

static void fc_sync_unprotect_range(uintptr_t s, uintptr_t e) {
  struct uffdio_writeprotect wp;
  memset(&wp, 0, sizeof(wp));
  wp.range.start = s;
  wp.range.len = e - s;
  wp.mode = 0;
  (void)ioctl(fc_uffd, UFFDIO_WRITEPROTECT, &wp);
}

/*
 * Scans the present pages of a range discovered after tracking started.
 */
static void fc_sync_scan_present(fc_ctx_t *c, uintptr_t s, uintptr_t e) {
  if (!c)
    return;
  int pm = fc_pagemap_fd;
  if (pm < 0) {
    fc_scan_root_span(c, s, e);
    return;
  }
  uint64_t buf[512];
  for (uintptr_t at = s; at < e;) {
    size_t pages = (e - at) >> 12;
    if (pages > sizeof(buf) / sizeof(buf[0]))
      pages = sizeof(buf) / sizeof(buf[0]);
    ssize_t got = pread(pm, buf, pages * sizeof(uint64_t),
                        (off_t)((at >> 12) * sizeof(uint64_t)));
    if (got <= 0)
      break;
    size_t have = (size_t)got / sizeof(uint64_t);
    size_t i = 0;
    while (i < have) {
      if (!(buf[i] & (FC_PM_PRESENT | FC_PM_SWAPPED))) {
        ++i;
        continue;
      }
      size_t j = i + 1;
      while (j < have && (buf[j] & (FC_PM_PRESENT | FC_PM_SWAPPED)))
        ++j;
      fc_scan_root_span(c, at + ((uintptr_t)i << 12),
                        at + ((uintptr_t)j << 12));
      i = j;
    }
    at += (uintptr_t)have << 12;
  }
}

static void fc_sync_written_add(uintptr_t s, uintptr_t e) {
  if (!fc_written_ok || e <= s)
    return;
  fc_written_new_n = 0;
  fc_written_note(s, e);
  fc_written_merge();
}

static void fc_sync_sort_uptr(uintptr_t *v, uintptr_t *scratch, size_t n) {
  if (n < 2)
    return;
  uintptr_t *src = v, *dst = scratch;
  for (unsigned pass = 0; pass < 4; ++pass) {
    unsigned shift = 12u + pass * 11u;
    size_t count[2048];
    memset(count, 0, sizeof(count));
    for (size_t i = 0; i < n; ++i)
      ++count[(src[i] >> shift) & 2047u];
    size_t sum = 0;
    for (size_t d = 0; d < 2048; ++d) {
      size_t next = sum + count[d];
      count[d] = sum;
      sum = next;
    }
    for (size_t i = 0; i < n; ++i)
      dst[count[(src[i] >> shift) & 2047u]++] = src[i];
    uintptr_t *t = src;
    src = dst;
    dst = t;
  }
  for (size_t i = 1; i < n; ++i) {
    uintptr_t key = v[i];
    size_t j = i;
    while (j > 0 && v[j - 1] > key) {
      v[j] = v[j - 1];
      --j;
    }
    v[j] = key;
  }
}

static void fc_sync_interval_add(uintptr_t (*arr)[2], size_t *n, uintptr_t s,
                                 uintptr_t e) {
  if (e <= s || *n >= FC_SYNC_MAX_RANGES)
    return;
  arr[*n][0] = s;
  arr[*n][1] = e;
  ++*n;
}

static void fc_sync_interval_merge(uintptr_t (*arr)[2], size_t *n) {
  for (size_t i = 1; i < *n; ++i) {
    uintptr_t s = arr[i][0], e = arr[i][1];
    size_t j = i;
    while (j > 0 && arr[j - 1][0] > s) {
      arr[j][0] = arr[j - 1][0];
      arr[j][1] = arr[j - 1][1];
      --j;
    }
    arr[j][0] = s;
    arr[j][1] = e;
  }
  size_t w = 0;
  for (size_t i = 0; i < *n; ++i) {
    if (w > 0 && arr[i][0] <= arr[w - 1][1]) {
      if (arr[i][1] > arr[w - 1][1])
        arr[w - 1][1] = arr[i][1];
    } else {
      arr[w][0] = arr[i][0];
      arr[w][1] = arr[i][1];
      ++w;
    }
  }
  *n = w;
}

static uintptr_t fc_sync_map_end(uintptr_t addr) {
  for (size_t i = 0; i < fc_sync_raw_n; ++i)
    if (fc_sync_raw[i][0] <= addr && addr < fc_sync_raw[i][1])
      return fc_sync_raw[i][1];
  return 0;
}

static uint64_t fc_sync_task_hash(void) {
  DIR *d = opendir("/proc/self/task");
  if (!d)
    return 0;
  uint64_t h = 1469598103934665603ull;
  size_t n = 0;
  struct dirent *de;
  while ((de = readdir(d)) != NULL) {
    if (de->d_name[0] < '0' || de->d_name[0] > '9')
      continue;
    uint64_t tid = strtoull(de->d_name, NULL, 10);
    h ^= tid;
    h *= 1099511628211ull;
    ++n;
  }
  closedir(d);
  h ^= (uint64_t)n * 11400714819323198485ull;
  return h ? h : 1;
}

static size_t fc_sync_task_sps(uintptr_t *out, size_t cap) {
  DIR *d = opendir("/proc/self/task");
  if (!d)
    return 0;
  size_t n = 0;
  struct dirent *de;
  while (n < cap && (de = readdir(d)) != NULL) {
    if (de->d_name[0] < '0' || de->d_name[0] > '9')
      continue;
    char path[80];
    /*
     * The kernel's start_stack field is available even while a thread is
     * running, unlike the syscall file, which only reports a user SP when
     * the task is blocked in a system call.
     */
    snprintf(path, sizeof(path), "/proc/self/task/%s/stat", de->d_name);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
      char buf[1024];
      ssize_t got = read(fd, buf, sizeof(buf) - 1);
      close(fd);
      if (got > 0) {
        buf[got] = 0;
        char *rp = strrchr(buf, ')');
        if (rp) {
          char *q = rp + 1;
          int field = 2; /* buf starts before field 1 (pid) */
          while (*q) {
            while (*q == ' ' || *q == '\n' || *q == '\t')
              ++q;
            if (!*q)
              break;
            ++field;
            char *tok = q;
            while (*q && *q != ' ' && *q != '\n' && *q != '\t')
              ++q;
            if (*q)
              *q++ = 0;
            if (field == 28) {
              uintptr_t v = (uintptr_t)strtoull(tok, NULL, 10);
              if (v)
                out[n++] = v;
              break;
            }
          }
        }
      }
    }
    snprintf(path, sizeof(path), "/proc/self/task/%s/syscall", de->d_name);
    fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
      char buf[256];
      ssize_t got = read(fd, buf, sizeof(buf) - 1);
      close(fd);
      if (got > 0) {
        buf[got] = 0;
        char *toks[12];
        int nt = 0;
        char *q = buf;
        while (*q && nt < 12) {
          while (*q == ' ' || *q == '\n' || *q == '\t')
            ++q;
          if (!*q)
            break;
          toks[nt++] = q;
          while (*q && *q != ' ' && *q != '\n' && *q != '\t')
            ++q;
          if (*q)
            *q++ = 0;
        }
        if (nt >= 2) {
          char *sp = toks[nt - 2];
          if (sp[0] == '0' && (sp[1] == 'x' || sp[1] == 'X')) {
            uintptr_t v = (uintptr_t)strtoull(sp + 2, NULL, 16);
            if (v && n < cap)
              out[n++] = v;
          }
        }
      }
    }
  }
  closedir(d);
  return n;
}

static void fc_sync_add_excl_aligned(uintptr_t s, uintptr_t e) {
  if (e <= s || (s & 4095u) || (e & 4095u))
    return;
  fc_sync_interval_add(fc_sync_excl, &fc_sync_excl_n, s, e);
}

static void fc_sync_add_tls(uintptr_t tcb) {
  if (!tcb)
    return;
  uintptr_t rseq = (uintptr_t)((char *)(uintptr_t)tcb + __rseq_offset);
  uintptr_t lo = rseq & ~(uintptr_t)4095u;
  uintptr_t hi = fc_sync_map_end(tcb);
  if (hi <= lo)
    return;
  size_t span = (size_t)(hi - lo);
  if (span > fc_sync_tls_span)
    fc_sync_tls_span = span;
  fc_sync_interval_add(fc_sync_excl, &fc_sync_excl_n, lo, hi);
  fc_sync_interval_add(fc_sync_always, &fc_sync_always_n, lo, hi);
}

/*
 * Registers and protects mappings created since the last call.  Returns the
 * number of newly discovered ranges; when `c` is non-NULL their present pages
 * are scanned now, because their writes happened before they were tracked.
 */
static size_t fc_sync_refresh(fc_ctx_t *c, bool dirty_only) {
  size_t len = fc_read_maps();
  if (!len)
    return 0;
  fc_sync_raw_n = 0;
  fc_sync_stack_lo = fc_sync_stack_hi = 0;
  const char *maps = (const char *)fc_bufs[FC_BUF_MAPS].data;
  const char *p = maps;
  while (*p && fc_sync_raw_n < FC_SYNC_MAX_RANGES) {
    const char *eol = strchr(p, '\n');
    if (!eol)
      eol = maps + len;
    uintptr_t start = fc_parse_hex(&p);
    if (*p != '-') {
      p = *eol ? eol + 1 : eol;
      continue;
    }
    ++p;
    uintptr_t end = fc_parse_hex(&p);
    const char *perms = *p == ' ' ? p + 1 : p;
    bool anon = false;
    bool main_stack = false;
    if (perms[0] == 'r' && perms[1] == 'w' && perms[3] == 'p' && end > start) {
      const char *q = perms + 4;
      for (int field = 0; field < 3 && q < eol; ++field) {
        while (q < eol && *q == ' ')
          ++q;
        while (q < eol && *q != ' ')
          ++q;
      }
      while (q < eol && *q == ' ')
        ++q;
      anon = (q == eol || *q == '[');
      main_stack = (eol - q >= 7 && memcmp(q, "[stack]", 7) == 0);
      if (main_stack) {
        fc_sync_stack_lo = start;
        fc_sync_stack_hi = end;
      }
    }
    p = *eol ? eol + 1 : eol;
    if (!anon || start >= end)
      continue;
    if (fc_sync_range_skipped(start, end))
      continue;
    size_t idx = fc_sync_raw_n++;
    fc_sync_raw[idx][0] = start;
    fc_sync_raw[idx][1] = end;
    fc_sync_raw_stack[idx] = main_stack ? 1 : 0;
  }
  if (fc_sync_raw_n == 0)
    return 0;
  if (fc_sync_raw_valid && fc_sync_raw_prev_n == fc_sync_raw_n &&
      memcmp(fc_sync_raw, fc_sync_raw_prev,
             fc_sync_raw_n * sizeof(fc_sync_raw[0])) == 0) {
    return 0;
  }
  memcpy(fc_sync_raw_prev, fc_sync_raw,
         fc_sync_raw_n * sizeof(fc_sync_raw[0]));
  fc_sync_raw_prev_n = fc_sync_raw_n;
  fc_sync_raw_valid = true;
  fc_sync_always_n = 0;
  fc_sync_excl_n = 0;
  fc_sync_segments_n = 0;
  uint64_t task_hash = fc_sync_task_hash();
  bool rescan_threads = !fc_sync_task_valid || task_hash != fc_sync_task_hash_prev;
  uintptr_t sps[512];
  size_t sp_n = 0;
  if (rescan_threads) {
    sp_n = fc_sync_task_sps(sps, 512);
    fc_sync_stack_maps_n = 0;
    fc_sync_task_hash_prev = task_hash;
    fc_sync_task_valid = true;
  }
  for (size_t i = 0; i < fc_sync_raw_n; ++i) {
    uintptr_t s = fc_sync_raw[i][0], e = fc_sync_raw[i][1];
    if (fc_sync_raw_stack[i]) { /* main [stack] has no TLS block inside it */
      fc_sync_raw_stack[i] = 1;
      continue;
    }
    bool is_stack = false;
    size_t sz = (size_t)(e - s);
    if (rescan_threads) {
      for (size_t k = 0; k < sp_n && !is_stack; ++k)
        if (s <= sps[k] && sps[k] < e)
          is_stack = true;
    } else {
      for (size_t k = 0; k < fc_sync_stack_maps_n && !is_stack; ++k)
        if (s <= fc_sync_stack_maps[k][0] &&
            fc_sync_stack_maps[k][1] <= e)
          is_stack = true;
    }
    if (!is_stack) {
      for (size_t k = 0; k < fc_thread_n; ++k) {
        uintptr_t tcb = (uintptr_t)fc_threads[k];
        if (s <= tcb && tcb < e && sz > ((size_t)1 << 20)) {
          is_stack = true;
          break;
        }
      }
    }
    fc_sync_raw_stack[i] = is_stack ? 2 : 0;
    if (is_stack && rescan_threads && fc_sync_stack_maps_n < 1024) {
      fc_sync_stack_maps[fc_sync_stack_maps_n][0] = s;
      fc_sync_stack_maps[fc_sync_stack_maps_n][1] = e;
      ++fc_sync_stack_maps_n;
    }
  }
  fc_sync_tls_span = 0;
  fc_sync_add_tls(fc_sync_tcb_main);
  for (size_t k = 0; k < fc_thread_n; ++k)
    fc_sync_add_tls((uintptr_t)fc_threads[k]);
  if (fc_sync_tls_span < 65536u)
    fc_sync_tls_span = 65536u;
  if (__rseq_offset < 0) {
    size_t need = (size_t)(-__rseq_offset) + 131072u;
    if (need > fc_sync_tls_span)
      fc_sync_tls_span = need;
  }
  fc_sync_tls_span = (fc_sync_tls_span + 4095u) & ~(size_t)4095u;
  stack_t sigst;
  if (sigaltstack(NULL, &sigst) == 0 && !(sigst.ss_flags & SS_DISABLE) &&
      sigst.ss_sp && sigst.ss_size) {
    uintptr_t as = (uintptr_t)sigst.ss_sp;
    uintptr_t ae = as + sigst.ss_size;
    as &= ~(uintptr_t)4095u;
    ae = (ae + 4095u) & ~(uintptr_t)4095u;
    fc_sync_interval_add(fc_sync_excl, &fc_sync_excl_n, as, ae);
    fc_sync_interval_add(fc_sync_always, &fc_sync_always_n, as, ae);
  }
  /*
   * Runtime tables excluded from root scanning never hold references, so
   * writes to them do not need to fault or be scanned.  Only page-aligned
   * tables are excluded: a shared page can still hold unrelated roots.
   */
#define FC_SYNC_EXCL_ARRAY(a)                                                  \
  fc_sync_add_excl_aligned((uintptr_t)(a), (uintptr_t)(a) + sizeof(a))
  FC_SYNC_EXCL_ARRAY(rt_managed_ptr_table);
  FC_SYNC_EXCL_ARRAY(rt_managed_ptr_cache);
  FC_SYNC_EXCL_ARRAY(g_rt_block_chunks);
  fc_sync_add_excl_aligned((uintptr_t)&g_rt_main_alloc_tls,
                           (uintptr_t)&g_rt_main_alloc_tls +
                               sizeof(g_rt_main_alloc_tls));
  {
    uintptr_t cs = 0, ce = 0;
    rt_fc_intern_table(&cs, &ce);
    fc_sync_add_excl_aligned(cs, ce);
    rt_fc_str_hash_cache(&cs, &ce);
    fc_sync_add_excl_aligned(cs, ce);
    rt_fc_int_str_cache(&cs, &ce);
    fc_sync_add_excl_aligned(cs, ce);
  }
  if (fc_sync_excl_n < FC_SYNC_MAX_RANGES) {
    size_t core_n = rt_fc_core_excludes(
        &fc_sync_excl[fc_sync_excl_n],
        FC_SYNC_MAX_RANGES - fc_sync_excl_n);
    for (size_t i = 0; i < core_n; ++i) {
      uintptr_t cs = fc_sync_excl[fc_sync_excl_n + i][0];
      uintptr_t ce = fc_sync_excl[fc_sync_excl_n + i][1];
      if (ce > cs && !(cs & 4095u) && !(ce & 4095u))
        fc_sync_excl_n++;
    }
  }
  if (fc_sync_excl_n < FC_SYNC_MAX_RANGES) {
    size_t math_n = rt_fc_math_excludes(
        &fc_sync_excl[fc_sync_excl_n],
        FC_SYNC_MAX_RANGES - fc_sync_excl_n);
    for (size_t i = 0; i < math_n; ++i) {
      uintptr_t cs = fc_sync_excl[fc_sync_excl_n + i][0];
      uintptr_t ce = fc_sync_excl[fc_sync_excl_n + i][1];
      if (ce > cs && !(cs & 4095u) && !(ce & 4095u))
        fc_sync_excl_n++;
    }
  }
#undef FC_SYNC_EXCL_ARRAY
  for (size_t i = 0; i < fc_sync_raw_n; ++i) {
    if (fc_sync_raw_stack[i] != 2)
      continue;
    uintptr_t s = fc_sync_raw[i][0], e = fc_sync_raw[i][1];
    uintptr_t top = e - s > fc_sync_tls_span ? e - fc_sync_tls_span : s;
    fc_sync_interval_add(fc_sync_excl, &fc_sync_excl_n, top, e);
  }
  fc_sync_interval_merge(fc_sync_excl, &fc_sync_excl_n);
  fc_sync_interval_merge(fc_sync_always, &fc_sync_always_n);
  for (size_t i = 0; i < fc_sync_raw_n; ++i) {
    uintptr_t ms = fc_sync_raw[i][0], me = fc_sync_raw[i][1];
    uintptr_t cur = ms;
    for (size_t k = 0; k < fc_sync_excl_n && cur < me; ++k) {
      uintptr_t es = fc_sync_excl[k][0], ee = fc_sync_excl[k][1];
      if (ee <= cur)
        continue;
      if (es >= me)
        break;
      if (es > cur) {
        uintptr_t gap_end = es < me ? es : me;
        if (gap_end > cur &&
            fc_sync_segments_n < FC_SYNC_MAX_RANGES) {
          fc_sync_segments[fc_sync_segments_n][0] = cur;
          fc_sync_segments[fc_sync_segments_n][1] = gap_end;
          ++fc_sync_segments_n;
        }
      }
      if (ee > cur)
        cur = ee;
    }
    if (cur < me && fc_sync_segments_n < FC_SYNC_MAX_RANGES) {
      fc_sync_segments[fc_sync_segments_n][0] = cur;
      fc_sync_segments[fc_sync_segments_n][1] = me;
      ++fc_sync_segments_n;
    }
  }
  for (size_t i = 1; i < fc_sync_reg_n; ++i) {
    uintptr_t s = fc_sync_reg[i][0], e = fc_sync_reg[i][1];
    size_t j = i;
    while (j > 0 && fc_sync_reg[j - 1][0] > s) {
      fc_sync_reg[j][0] = fc_sync_reg[j - 1][0];
      fc_sync_reg[j][1] = fc_sync_reg[j - 1][1];
      --j;
    }
    fc_sync_reg[j][0] = s;
    fc_sync_reg[j][1] = e;
  }
  uintptr_t (*next)[2] = fc_sync_next;
  size_t next_n = 0;
  uintptr_t (*gaps)[2] = fc_sync_gaps;
  size_t gap_n = 0;
  for (size_t mi = 0; mi < fc_sync_segments_n; ++mi) {
    uintptr_t start = fc_sync_segments[mi][0];
    uintptr_t end = fc_sync_segments[mi][1];
    if (end <= start)
      continue;
    uintptr_t cursor = start;
    for (size_t i = 0; i < fc_sync_reg_n; ++i) {
      uintptr_t os = fc_sync_reg[i][0], oe = fc_sync_reg[i][1];
      if (oe <= start)
        continue;
      if (os >= end)
        break;
      if (os < start)
        os = start;
      if (oe > end)
        oe = end;
      if (oe <= os)
        continue;
      if (os > cursor && gap_n < FC_SYNC_MAX_RANGES) {
        gaps[gap_n][0] = cursor;
        gaps[gap_n][1] = os;
        ++gap_n;
      }
      if (next_n < FC_SYNC_MAX_RANGES) {
        if (next_n > 0 && next[next_n - 1][1] >= os)
          next[next_n - 1][1] = oe;
        else {
          next[next_n][0] = os;
          next[next_n][1] = oe;
          ++next_n;
        }
      }
      if (oe > cursor)
        cursor = oe;
    }
    if (cursor < end && gap_n < FC_SYNC_MAX_RANGES) {
      gaps[gap_n][0] = cursor;
      gaps[gap_n][1] = end;
      ++gap_n;
    }
  }
  size_t new_n = 0;
  for (size_t i = 0; i < gap_n; ++i) {
    uintptr_t s = gaps[i][0] & ~(uintptr_t)4095u;
    uintptr_t e = (gaps[i][1] + 4095u) & ~(uintptr_t)4095u;
    if (e <= s)
      continue;
    struct uffdio_register reg;
    memset(&reg, 0, sizeof(reg));
    reg.range.start = s;
    reg.range.len = e - s;
    reg.mode = UFFDIO_REGISTER_MODE_WP;
    if (ioctl(fc_uffd, UFFDIO_REGISTER, &reg) != 0) {
      /*
       * Special VMAs that cannot be write-protected are scanned in full
       * on every collection instead.
       */
      if (fc_sync_always_n < FC_SYNC_MAX_RANGES) {
        fc_sync_always[fc_sync_always_n][0] = s;
        fc_sync_always[fc_sync_always_n][1] = e;
        ++fc_sync_always_n;
      } else {
        atomic_store_explicit(&fc_sync_ring->bad, 1, memory_order_release);
      }
      continue;
    }
    if (next_n < FC_SYNC_MAX_RANGES) {
      if (next_n > 0 && next[next_n - 1][1] >= s)
        next[next_n - 1][1] = e;
      else {
        next[next_n][0] = s;
        next[next_n][1] = e;
        ++next_n;
      }
    }
    fc_sync_protect_range(s, e);
    if (c) {
      if (dirty_only)
        fc_sync_scan_present(c, s, e);
      fc_sync_written_add(s, e);
    }
    ++new_n;
  }
  /*
   * Unprotect ranges that are no longer tracked (for example a mapping that
   * was discovered before it was identified as a thread stack).
   */
  size_t ni = 0;
  for (size_t oi = 0; oi < fc_sync_reg_n; ++oi) {
    uintptr_t os = fc_sync_reg[oi][0], oe = fc_sync_reg[oi][1];
    while (ni < next_n && next[ni][1] <= os)
      ++ni;
    uintptr_t cur = os;
    size_t nj = ni;
    while (nj < next_n && next[nj][0] < oe && cur < oe) {
      uintptr_t ns = next[nj][0], ne = next[nj][1];
      if (ns > cur) {
        uintptr_t stop = ns < oe ? ns : oe;
        if (stop > cur)
          fc_sync_unprotect_range(cur, stop);
      }
      if (ne > cur)
        cur = ne;
      if (cur >= oe)
        break;
      ++nj;
    }
    if (cur < oe)
      fc_sync_unprotect_range(cur, oe);
  }
  memcpy(fc_sync_reg, next, next_n * sizeof(next[0]));
  fc_sync_reg_n = next_n;
  return new_n;
}

static size_t fc_sync_take_pages(void) {
  fc_sync_shared_t *sh = fc_sync_ring;
  if (!sh)
    return 0;
  size_t h = atomic_load_explicit(&sh->head, memory_order_relaxed);
  size_t t = atomic_load_explicit(&sh->tail, memory_order_acquire);
  size_t total = t - h;
  if (total == 0)
    return 0;
  if (!fc_buf_reserve(FC_BUF_SYNC_PAGES, total * sizeof(uintptr_t)) ||
      !fc_buf_reserve(FC_BUF_SYNC_SORT, total * sizeof(uintptr_t))) {
    atomic_store_explicit(&sh->bad, 1, memory_order_release);
    return 0;
  }
  uintptr_t *out = (uintptr_t *)fc_bufs[FC_BUF_SYNC_PAGES].data;
  for (size_t i = 0; i < total; ++i)
    out[i] = sh->pages[(h + i) & FC_SYNC_RING_MASK];
  atomic_store_explicit(&sh->head, t, memory_order_release);
  return total;
}

static void fc_sync_reprotect_pages(const uintptr_t *pages, size_t n) {
  size_t i = 0;
  while (i < n) {
    uintptr_t start = pages[i], end = start + 4096u;
    ++i;
    while (i < n && pages[i] == end) {
      end += 4096u;
      ++i;
    }
    fc_sync_protect_range(start, end);
  }
}

static bool fc_scan_roots_sync(fc_ctx_t *c, bool dirty_only) {
  uint64_t t_a = fc_now_ns();
  size_t new_n = fc_sync_refresh(c, dirty_only);
  uint64_t t_b = fc_now_ns();
  size_t n = fc_sync_take_pages();
  if (atomic_load_explicit(&fc_sync_ring->bad, memory_order_acquire)) {
    fc_uffd = -1;
    return false;
  }
  uintptr_t *pages = (uintptr_t *)fc_bufs[FC_BUF_SYNC_PAGES].data;
  uintptr_t *scratch = (uintptr_t *)fc_bufs[FC_BUF_SYNC_SORT].data;
  size_t uniq = 0;
  if (n > 0) {
    fc_sync_sort_uptr(pages, scratch, n);
    for (size_t i = 0; i < n; ++i)
      if (uniq == 0 || pages[uniq - 1] != pages[i])
        pages[uniq++] = pages[i];
    size_t i = 0;
    while (i < uniq) {
      uintptr_t s = pages[i], e = s + 4096u;
      ++i;
      while (i < uniq && pages[i] == e) {
        e += 4096u;
        ++i;
      }
      fc_written_note(s, e);
    }
    fc_written_merge();
  }
  if (dirty_only) {
    size_t i = 0;
    while (i < uniq) {
      uintptr_t s = pages[i], e = s + 4096u;
      ++i;
      while (i < uniq && pages[i] == e) {
        e += 4096u;
        ++i;
      }
      fc_scan_root_span(c, s, e);
    }
  } else {
    const uintptr_t *w = (const uintptr_t *)fc_bufs[FC_BUF_WRITTEN].data;
    for (size_t i = 0; i < fc_written_n; ++i) {
      uintptr_t s = w[2 * i], e = w[2 * i + 1];
      (void)fc_pagemap_pass_range(c, s, e, 0, 0,
                                  PAGE_IS_PRESENT | PAGE_IS_SWAPPED, 0, true,
                                  false);
    }
  }
  /*
   * TLS/TCB blocks and stack tops are never write-protected.
   */
  for (size_t i = 0; i < fc_sync_always_n; ++i)
    fc_sync_scan_present(c, fc_sync_always[i][0], fc_sync_always[i][1]);
  uint64_t t_c = fc_now_ns();
  if (uniq > 0)
    fc_sync_reprotect_pages(pages, uniq);
  if (fc_trace_level > 1)
    fprintf(stderr,
            "[heap-collect]   sync pass %.2f ms, pages %zu + new %zu, scan "
            "%.2f ms, protect %.2f ms\n",
            (double)(t_b - t_a) / 1e6, uniq, new_n,
            (double)(t_c - t_b) / 1e6,
            (double)(fc_now_ns() - t_c) / 1e6);
  return true;
}

/*
 * Experimental synchronous tracker. Kept for development, but not selected
 * by fc_start until unregistered mappings and kernel-originated writes can
 * both be covered safely (UFFD_USER_MODE_ONLY faults on the latter).
 */
static __attribute__((unused)) bool fc_sync_start(void) {
  int fd = (int)syscall(SYS_userfaultfd, O_CLOEXEC | UFFD_USER_MODE_ONLY);
  if (fd < 0)
    return false;
  struct uffdio_api api;
  memset(&api, 0, sizeof(api));
  api.api = UFFD_API;
  api.features = UFFD_FEATURE_PAGEFAULT_FLAG_WP | UFFD_FEATURE_WP_UNPOPULATED;
  int pm = -1;
  const uint64_t need =
      UFFD_FEATURE_PAGEFAULT_FLAG_WP | UFFD_FEATURE_WP_UNPOPULATED;
  if (ioctl(fd, UFFDIO_API, &api) != 0 || (api.features & need) != need ||
      (pm = open("/proc/self/pagemap", O_RDONLY | O_CLOEXEC)) < 0) {
    if (pm >= 0)
      close(pm);
    close(fd);
    return false;
  }
  if (!fc_buf_reserve(FC_BUF_MAPS, (size_t)8 << 20) ||
      !fc_buf_reserve(FC_BUF_PAGEMAP, (size_t)1 << 16) ||
      !fc_buf_reserve(FC_BUF_SYNC_PAGES, (size_t)1 << 16) ||
      !fc_buf_reserve(FC_BUF_SYNC_SORT, (size_t)1 << 16)) {
    close(pm);
    close(fd);
    return false;
  }
  fc_sync_ring_bytes = sizeof(fc_sync_shared_t);
  void *ring = mmap(NULL, fc_sync_ring_bytes, PROT_READ | PROT_WRITE,
                    MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (ring == MAP_FAILED) {
    close(pm);
    close(fd);
    return false;
  }
  fc_sync_ring = (fc_sync_shared_t *)ring;
  fc_sync_ring->fd = fd;
  fc_uffd = fd;
  fc_pagemap_fd = pm;
  fc_sync_mode = true;
  pthread_t th;
  if (pthread_create(&th, NULL, fc_sync_handler_thread, fc_sync_ring) != 0) {
    munmap(ring, fc_sync_ring_bytes);
    fc_sync_ring = NULL;
    fc_sync_ring_bytes = 0;
    fc_uffd = fc_pagemap_fd = -1;
    fc_sync_mode = false;
    close(pm);
    close(fd);
    return false;
  }
  pthread_detach(th);
  while (!atomic_load_explicit(&fc_sync_ring->ready, memory_order_acquire))
    sched_yield();
  fc_written_ok = fc_buf_reserve(FC_BUF_WRITTEN_NEW, (size_t)1 << 16);
  fc_written_n = fc_written_new_n = 0;
  fc_sync_tcb_main = (uintptr_t)pthread_self();
  fc_sync_refresh(NULL, true);
  return true;
}

static bool fc_scan_roots_uffd(fc_ctx_t *c, bool dirty_only) {
  if (fc_sync_mode)
    return fc_scan_roots_sync(c, dirty_only);
  if (fc_register_due)
    fc_uffd_register_all();
  /*
   * Written pages of registered mappings; protects them again. A full
   * collection reads everything below, but still needs the protection
   * renewed so the next one starts from now.
   */
  uint64_t t_a = fc_now_ns();
  uint64_t kernel_start = fc_kernel_ns;
  long written = fc_tracked_pass(c, dirty_only);
  fc_written_merge();
  if (written < 0)
    return false;
  uint64_t t_b = fc_now_ns();
  uint64_t kernel_tracked = fc_kernel_ns - kernel_start;
  uint64_t kernel_since = 0;
  long other;
  if (!dirty_only && fc_written_ok) {
    /*
     * Full collection: every page written since the start that is still
     * populated, then everything in mappings that are not tracked.
     */
    const uintptr_t *w = (const uintptr_t *)fc_bufs[FC_BUF_WRITTEN].data;
    long since = 0;
    for (size_t i = 0; i < fc_written_n && since >= 0; ++i) {
      long got = fc_pagemap_pass_range(c, w[2 * i], w[2 * i + 1], 0, 0,
                                       PAGE_IS_PRESENT | PAGE_IS_SWAPPED, 0,
                                       true, false);
      since = got < 0 ? -1 : since + got;
    }
    if (since < 0)
      return false;
    kernel_since = fc_kernel_ns - kernel_start - kernel_tracked;
    other = fc_pagemap_pass(c, 0, PAGE_IS_WPALLOWED | PAGE_IS_FILE,
                            PAGE_IS_PRESENT | PAGE_IS_SWAPPED,
                            PAGE_IS_WPALLOWED | PAGE_IS_FILE, true);
    if (fc_trace_level > 1)
      fprintf(stderr,
              "[heap-collect]   full: %ld written-since-start pages in %zu "
              "ranges\n",
              since, fc_written_n);
  } else if (dirty_only) {
    /*
     * Everything present in mappings that are not tracked.
     */
    other = fc_pagemap_pass(c, 0, PAGE_IS_WPALLOWED | PAGE_IS_FILE,
                            PAGE_IS_PRESENT | PAGE_IS_SWAPPED,
                            PAGE_IS_WPALLOWED | PAGE_IS_FILE, true);
  } else {
    other =
        fc_pagemap_pass(c, 0, PAGE_IS_FILE, PAGE_IS_PRESENT | PAGE_IS_SWAPPED,
                        PAGE_IS_FILE, true);
  }
  /*
   * Scene loading can add hundreds of MiB between collections. Include
   * full passes in the observation and refresh before the next scan on
   * growth of at least 64 MiB. Persistent unregistrable mappings keep
   * the normal retry cadence. Every pass still scans untracked pages.
   */
  if (other >= 0) {
    size_t pages = (size_t)other;
    if (pages >= fc_unregistered_pages + 16384u ||
        (pages > 256 && ++fc_register_age >= 8)) {
      fc_register_due = true;
      fc_register_age = 0;
    }
    fc_unregistered_pages = pages;
  }
  if (fc_trace_level > 1)
    fprintf(stderr,
            "[heap-collect]   tracked pass %.2f ms (%ld pages), other pass "
            "%.2f ms (%ld pages), in the kernel %.2f ms "
            "(tracked %.2f, history %.2f, other %.2f ms)\n",
            (double)(t_b - t_a) / 1e6, written,
            (double)(fc_now_ns() - t_b) / 1e6, other,
            (double)(fc_kernel_ns - kernel_start) / 1e6,
            (double)kernel_tracked / 1e6, (double)kernel_since / 1e6,
            (double)(fc_kernel_ns - kernel_start - kernel_tracked -
                     kernel_since) / 1e6);
  return other >= 0;
}

#else
static int fc_uffd = -1;
static bool fc_uffd_start(void) { return false; }
static bool fc_scan_roots_uffd(fc_ctx_t *c, bool dirty_only) {
  (void)c;
  (void)dirty_only;
  return false;
}
#endif

/*
 * Scans every writable private mapping; with `dirty_only`, only the pages
 * written since the soft-dirty bits were last cleared.
 */
static bool fc_scan_roots_legacy(fc_ctx_t *c, bool dirty_only) {
  const bool trace = fc_trace_level > 1;
  uint64_t t_maps = trace ? fc_now_ns() : 0;
  size_t len = fc_read_maps();
  uint64_t maps_ns = trace ? fc_now_ns() - t_maps : 0;
  uint64_t pagemap_ns = 0;
  size_t pagemap_calls = 0, pagemap_entries = 0;
  if (!len)
    return false;
  char *maps = (char *)fc_bufs[FC_BUF_MAPS].data;
  int pm_fd = open("/proc/self/pagemap", O_RDONLY | O_CLOEXEC);
  if (pm_fd < 0)
    return false;
  uint64_t *pm = (uint64_t *)fc_bufs[FC_BUF_PAGEMAP].data;
  size_t pm_cap = fc_bufs[FC_BUF_PAGEMAP].bytes / sizeof(uint64_t);
  bool ok = true;
  const char *p = maps;
  while (*p && ok) {
    const char *line = p;
    const char *eol = strchr(p, '\n');
    if (!eol)
      eol = maps + len;
    uintptr_t start = fc_parse_hex(&p);
    if (*p != '-') {
      p = *eol ? eol + 1 : eol;
      continue;
    }
    ++p;
    uintptr_t end = fc_parse_hex(&p);
    const char *perms = *p == ' ' ? p + 1 : p;
    bool wanted = perms[0] == 'r' && perms[1] == 'w' && perms[3] == 'p';
    if (wanted) {
      /*
       * Device memory is not ordinary storage; never read it.
       */
      for (const char *q = line; q + 6 <= eol; ++q) {
        if (memcmp(q, " /dev/", 6) == 0) {
          wanted = false;
          break;
        }
      }
    }
    p = *eol ? eol + 1 : eol;
    if (!wanted || end <= start)
      continue;
    size_t marked_before = c->marked;
    size_t pages_before = fc_trace_pages, words_before = fc_trace_words;
    for (uintptr_t at = start; at < end && ok;) {
      size_t pages = (end - at) >> 12;
      if (pages > pm_cap)
        pages = pm_cap;
      uint64_t t_io = trace ? fc_now_ns() : 0;
      ssize_t got = pread(pm_fd, pm, pages * sizeof(uint64_t),
                          (off_t)((at >> 12) * sizeof(uint64_t)));
      if (trace) {
        pagemap_ns += fc_now_ns() - t_io;
        ++pagemap_calls;
      }
      if (got <= 0) {
        ok = false;
        break;
      }
      size_t have = (size_t)got / sizeof(uint64_t);
      if (trace)
        pagemap_entries += have;
      size_t i = 0;
      while (i < have) {
        uint64_t need = dirty_only ? FC_PM_SOFT_DIRTY : 0;
        if (!(pm[i] & (FC_PM_PRESENT | FC_PM_SWAPPED)) ||
            (pm[i] & need) != need) {
          ++i;
          continue;
        }
        size_t j = i + 1;
        while (j < have && (pm[j] & (FC_PM_PRESENT | FC_PM_SWAPPED)) &&
               (pm[j] & need) == need)
          ++j;
        fc_scan_root_span(c, at + ((uintptr_t)i << 12),
                          at + ((uintptr_t)j << 12));
        i = j;
      }
      at += (uintptr_t)have << 12;
    }
    if (fc_trace_level == 2 &&
        (c->marked > marked_before || fc_trace_pages - pages_before > 64))
      fprintf(stderr,
              "[heap-collect]   %zu marked, %zu pages, %zu words from %.*s\n",
              c->marked - marked_before, fc_trace_pages - pages_before,
              fc_trace_words - words_before, (int)(eol - line), line);
  }
  close(pm_fd);
  if (trace)
    fprintf(stderr,
            "[heap-collect]   legacy %s: maps %.2f ms, pagemap %.2f ms "
            "(%zu calls, %zu entries)\n",
            dirty_only ? "dirty" : "full", (double)maps_ns / 1e6,
            (double)pagemap_ns / 1e6, pagemap_calls, pagemap_entries);
  return ok;
}

static bool fc_scan_roots(fc_ctx_t *c, bool dirty_only) {
  if (fc_uffd >= 0)
    return fc_scan_roots_uffd(c, dirty_only);
  return fc_scan_roots_legacy(c, dirty_only);
}

static bool fc_clear_soft_dirty(void) {
  int fd = open("/proc/self/clear_refs", O_WRONLY | O_CLOEXEC);
  if (fd < 0)
    return false;
  ssize_t wrote = write(fd, "4", 1);
  close(fd);
  return wrote == 1;
}

/*
 * One-time check that the kernel really tracks soft-dirty pages.
 */
static bool fc_probe_soft_dirty(void) {
  volatile char *page = mmap(NULL, 8192, PROT_READ | PROT_WRITE,
                             MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (page == MAP_FAILED)
    return false;
  page[0] = 1;
  page[4096] = 1;
  bool ok = fc_clear_soft_dirty();
  int fd = ok ? open("/proc/self/pagemap", O_RDONLY | O_CLOEXEC) : -1;
  if (fd < 0)
    ok = false;
  if (ok) {
    page[4096] = 2;
    uint64_t bits[2] = {0, 0};
    if (pread(fd, bits, sizeof(bits),
              (off_t)(((uintptr_t)page >> 12) * sizeof(uint64_t))) !=
        (ssize_t)sizeof(bits))
      ok = false;
    else
      ok = (bits[0] & FC_PM_PRESENT) && !(bits[0] & FC_PM_SOFT_DIRTY) &&
           (bits[1] & FC_PM_SOFT_DIRTY);
  }
  if (fd >= 0)
    close(fd);
  munmap((void *)page, 8192);
  return ok;
}

#define FC_MAX_CACHE_REPORTERS 32u
static void (*fc_cache_reporters[FC_MAX_CACHE_REPORTERS])(
    void (*add)(uintptr_t, uintptr_t));
static size_t fc_cache_reporter_n;

void rt_fc_register_cache_reporter(void (*report)(void (*add)(uintptr_t,
                                                              uintptr_t))) {
  for (size_t i = 0; i < fc_cache_reporter_n; ++i)
    if (fc_cache_reporters[i] == report)
      return;
  if (fc_cache_reporter_n < FC_MAX_CACHE_REPORTERS)
    fc_cache_reporters[fc_cache_reporter_n++] = report;
}

static void fc_add_exclude(uintptr_t start, uintptr_t end) {
  if (fc_exclude_n < FC_MAX_EXCLUDES && end > start) {
    fc_excludes[fc_exclude_n][0] = start;
    fc_excludes[fc_exclude_n][1] = end;
    ++fc_exclude_n;
  }
}

static size_t fc_managed_total(uintptr_t ptr) {
  uint64_t body = *(const uint64_t *)(ptr - 24);
  if (body & 1u)
    body >>= 1;
  return (size_t)((body + 15u) & ~UINT64_C(15)) + 32u;
}

/*
 * Managed blocks that are language values. A block without one of these
 * tags is memory the program asked for with malloc and frees itself.
 */
static inline bool fc_managed_has_references(int64_t tag) {
  return tag == TAG_OK || tag == TAG_ERR || tag == TAG_CLOSURE ||
         tag == TAG_CLOSURE_ENV;
}

/*
 * A range is three raw integers. Leaving it out meant every range() a loop
 * built stayed registered forever: a ten-minute game session filled the
 * managed-pointer table (4.1M of 4.2M slots) and every lookup walked
 * probe chains thousands of slots long.
 */
static inline bool fc_managed_collectable(int64_t tag) {
  return tag == TAG_STR || tag == TAG_BYTES || tag == TAG_BIGINT ||
         tag == TAG_RANGE || fc_managed_has_references(tag);
}

static void fc_free_object(const fc_obj_t *o) {
  switch (o->kind) {
  case RT_FC_KIND_LIST:
    rt_fc_list_free(o->ptr);
    break;
  case RT_FC_KIND_DICT:
    rt_fc_dict_free(o->ptr);
    break;
  case RT_FC_KIND_MANAGED:
    rt_free((int64_t)o->ptr);
    break;
  case RT_FC_KIND_SSO:
    rt_fc_sso_free(o->ptr);
    break;
  case RT_FC_KIND_FLOAT:
    /*
     * Checks the box is still a live pool slot before linking it free.
     */
    rt_flt_free((int64_t)o->ptr);
    break;
  default:
    break;
  }
}

/*
 * The memory a recorded object owns now: one or two [start, end) pairs in
 * `r`. 0 when the record no longer names a collectable object.
 */
static size_t fc_object_extent(const fc_obj_t *o, bool old, uintptr_t r[4]) {
  uintptr_t ptr = o->ptr;
  if (o->kind == RT_FC_KIND_LIST)
    return rt_fc_list_range(ptr, &r[0], &r[1], old) ? 1 : 0;
  if (o->kind == RT_FC_KIND_DICT)
    return rt_fc_dict_ranges(ptr, r) ? 2 : 0;
  if (o->kind == RT_FC_KIND_SSO)
    return rt_fc_sso_range(ptr, &r[0], &r[1]) ? 1 : 0;
  if (o->kind == RT_FC_KIND_FLOAT) {
    /*
     * Pool chunks are never unmapped; a freed slot's first word is a link.
     */
    if (*(const int64_t *)(ptr - 8) != TAG_FLOAT)
      return 0;
    r[0] = ptr - 8;
    r[1] = ptr + 8;
    return 1;
  }
  if (o->kind == RT_FC_KIND_MANAGED && rt_heap_ptr_registry_has(ptr) &&
      fc_managed_collectable(*(const int64_t *)(ptr - 8)) &&
      !(*(const int64_t *)(ptr - 8) == TAG_BIGINT &&
        *(const uint64_t *)(ptr - 16) != 0)) {
    r[0] = ptr - 32;
    r[1] = r[0] + fc_managed_total(ptr);
    return 1;
  }
  return 0;
}

/*
 * Drops duplicate ranges from the sorted list and builds the filters the
 * scan tests words against. False when ranges overlap in a way the books
 * cannot explain; nothing may be freed then.
 */
static bool fc_index_candidates(fc_ctx_t *c) {
  /*
   * The same address recorded twice (released and reused) yields identical
   * ranges; keep one and mark the duplicate object so it is not freed
   * twice. Overlap of any other kind means the books are wrong: keep all.
   */
  bool sane = true;
  size_t w = 0;
  for (size_t i = 0; i < c->range_n; ++i) {
    if (w > 0 && c->ranges[i].start < c->ranges[w - 1].end) {
      if (c->ranges[i].start == c->ranges[w - 1].start &&
          c->ranges[i].end == c->ranges[w - 1].end &&
          c->cand[c->ranges[i].obj].ptr == c->cand[c->ranges[w - 1].obj].ptr &&
          c->cand[c->ranges[i].obj].kind == c->cand[c->ranges[w - 1].obj].kind) {
        c->cand[c->ranges[i].obj].mark = 2; /* duplicate record */
        continue;
      }
      sane = false;
      break;
    }
    c->ranges[w++] = c->ranges[i];
  }
  c->range_n = w;

  if (sane && c->range_n > 0) {
    c->filter = (uint64_t *)fc_bufs[FC_BUF_FILTER].data;
    memset(c->filter, 0, ((size_t)1 << FC_FILTER_BITS) / 8u);
    uintptr_t a_lo = UINTPTR_MAX, a_hi = 0, b_lo = UINTPTR_MAX, b_hi = 0;
    for (size_t i = 0; i < c->range_n; ++i) {
      if (c->ranges[i].start >= fc_chunk_lo && c->ranges[i].end <= fc_chunk_hi) {
        if (c->ranges[i].start < a_lo)
          a_lo = c->ranges[i].start;
        if (c->ranges[i].end > a_hi)
          a_hi = c->ranges[i].end;
      } else {
        if (c->ranges[i].start < b_lo)
          b_lo = c->ranges[i].start;
        if (c->ranges[i].end > b_hi)
          b_hi = c->ranges[i].end;
      }
    }
    c->lo_a = a_hi ? a_lo & ~(uintptr_t)4095u : 0;
    c->span_a = a_hi ? a_hi - c->lo_a : 0;
    c->lo_b = b_hi ? b_lo & ~(uintptr_t)4095u : 0;
    c->span_b = b_hi ? b_hi - c->lo_b : 0;
    /*
     * Page bitmaps for both spans (skipped for an absurdly wide span).
     */
    size_t words_a = ((c->span_a >> 12) + 64u) / 64u;
    size_t words_b = ((c->span_b >> 12) + 64u) / 64u;
    if (words_a + words_b <= ((size_t)64 << 20) / 8u &&
        fc_buf_reserve(FC_BUF_PAGEBITS, (words_a + words_b) * 8u)) {
      uint64_t *bits = (uint64_t *)fc_bufs[FC_BUF_PAGEBITS].data;
      memset(bits, 0, (words_a + words_b) * 8u);
      for (size_t i = 0; i < c->range_n; ++i) {
        bool in_a = c->span_a && c->ranges[i].start - c->lo_a < c->span_a;
        uint64_t *dst = in_a ? bits : bits + words_a;
        uintptr_t base = in_a ? c->lo_a : c->lo_b;
        for (uintptr_t pg = (c->ranges[i].start - base) >> 12;
             pg <= (c->ranges[i].end - 1u - base) >> 12; ++pg)
          dst[pg >> 6] |= UINT64_C(1) << (pg & 63u);
      }
      c->pages_a = bits;
      c->pages_b = bits + words_a;
    }
    for (size_t i = 0; i < c->range_n; ++i) {
      for (uintptr_t g = c->ranges[i].start >> 6;
           g <= (c->ranges[i].end - 1u) >> 6; ++g) {
        uint64_t bit = fc_filter_bit(g << 6);
        c->filter[bit >> 6] |= UINT64_C(1) << (bit & 63u);
      }
    }
  }
  return sane && c->range_n > 0;
}

/*
 * Runtime tables that hold addresses without referring to them.
 */
static void fc_common_excludes(void) {
    fc_add_exclude((uintptr_t)rt_managed_ptr_table,
                   (uintptr_t)rt_managed_ptr_table +
                       sizeof(rt_managed_ptr_table));
    fc_add_exclude((uintptr_t)rt_managed_ptr_cache,
                   (uintptr_t)rt_managed_ptr_cache +
                       sizeof(rt_managed_ptr_cache));
    fc_add_exclude((uintptr_t)g_rt_block_chunks,
                   (uintptr_t)g_rt_block_chunks + sizeof(g_rt_block_chunks));
#if defined(__linux__) && defined(__x86_64__) &&                               \
    (defined(__GNUC__) || defined(__clang__))
    fc_add_exclude((uintptr_t)&g_rt_main_alloc_tls,
                   (uintptr_t)&g_rt_main_alloc_tls +
                       sizeof(g_rt_main_alloc_tls));
#endif
    uintptr_t intern_start = 0, intern_end = 0;
    rt_fc_intern_table(&intern_start, &intern_end);
    fc_add_exclude(intern_start, intern_end);
    rt_fc_str_hash_cache(&intern_start, &intern_end);
    fc_add_exclude(intern_start, intern_end);
    rt_fc_int_str_cache(&intern_start, &intern_end);
    fc_add_exclude(intern_start, intern_end);
    /*
     * Per-thread classification caches: addresses, not references.
     */
#define FC_EXCLUDE_ARRAY(a)                                                    \
  fc_add_exclude((uintptr_t)(a), (uintptr_t)(a) + sizeof(a))
    for (size_t i = 0; i < fc_cache_reporter_n; ++i)
      fc_cache_reporters[i](fc_add_exclude);
    rt_fc_closure_tables(fc_add_exclude);
    FC_EXCLUDE_ARRAY(rt_float_cache_keys);
    FC_EXCLUDE_ARRAY(rt_non_float_cache_keys);
    FC_EXCLUDE_ARRAY(rt_const_str_cache_keys);
    FC_EXCLUDE_ARRAY(rt_non_str_cache_keys);
    FC_EXCLUDE_ARRAY(g_rt_sso_probe_cache);
    FC_EXCLUDE_ARRAY(g_rt_probe_cache);
#undef FC_EXCLUDE_ARRAY
    fc_exclude_n += rt_fc_core_excludes(&fc_excludes[fc_exclude_n],
                                        FC_MAX_EXCLUDES - fc_exclude_n);
    fc_exclude_n += rt_fc_math_excludes(&fc_excludes[fc_exclude_n],
                                        FC_MAX_EXCLUDES - fc_exclude_n);
}

/*
 * Content-indexed string caches (the intern table, the decimal strings) do
 * not keep a string alive, but they can hand it out again between the moment
 * it was found unreachable and the moment it is freed, some frames later.
 * While such a window is open the caches report every hit here, and the
 * sweep gives the string back to the program instead of freeing it.
 */
_Atomic(int) g_rt_fc_weak_window = 0;
static pthread_mutex_t fc_weak_lock = PTHREAD_MUTEX_INITIALIZER;
static size_t fc_weak_n, fc_weak_cap;

static inline size_t fc_weak_slot(uintptr_t v) {
  return (size_t)(((uint64_t)v >> 4) * UINT64_C(0x9E3779B97F4A7C15) >> 32) &
         (fc_weak_cap - 1u);
}

static bool fc_weak_has(uintptr_t v) {
  if (!fc_weak_n)
    return false;
  const uintptr_t *t = (const uintptr_t *)fc_bufs[FC_BUF_WEAK].data;
  for (size_t at = fc_weak_slot(v); t[at]; at = (at + 1u) & (fc_weak_cap - 1u))
    if (t[at] == v)
      return true;
  return false;
}

void rt_fc_weak_hit(int64_t v) {
  uintptr_t p = (uintptr_t)v;
  pthread_mutex_lock(&fc_weak_lock);
  if ((fc_weak_n + 1u) * 2u > fc_weak_cap) {
    size_t old_cap = fc_weak_cap, cap = old_cap ? old_cap * 2u : 8192u;
    uintptr_t *old = (uintptr_t *)fc_bufs[FC_BUF_WEAK].data;
    uintptr_t *fresh =
        (uintptr_t *)mmap(NULL, cap * sizeof(uintptr_t), PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (fresh == MAP_FAILED) {
      /*
       * Cannot remember it: free nothing more from this collection.
       */
      atomic_store_explicit(&g_rt_fc_weak_window, 2, memory_order_release);
      pthread_mutex_unlock(&fc_weak_lock);
      return;
    }
    fc_weak_cap = cap;
    for (size_t i = 0; i < old_cap; ++i) {
      if (!old[i])
        continue;
      size_t at = fc_weak_slot(old[i]);
      while (fresh[at])
        at = (at + 1u) & (cap - 1u);
      fresh[at] = old[i];
    }
    if (old)
      munmap(old, old_cap * sizeof(uintptr_t));
    fc_bufs[FC_BUF_WEAK].data = fresh;
    fc_bufs[FC_BUF_WEAK].bytes = cap * sizeof(uintptr_t);
  }
  if (!fc_weak_has(p)) {
    uintptr_t *t = (uintptr_t *)fc_bufs[FC_BUF_WEAK].data;
    size_t at = fc_weak_slot(p);
    while (t[at])
      at = (at + 1u) & (fc_weak_cap - 1u);
    t[at] = p;
    ++fc_weak_n;
  }
  pthread_mutex_unlock(&fc_weak_lock);
}

static void fc_weak_open(void) {
  atomic_store_explicit(&g_rt_fc_weak_window, 1, memory_order_release);
}

static void fc_weak_close(void) {
  if (!atomic_load_explicit(&g_rt_fc_weak_window, memory_order_relaxed))
    return;
  pthread_mutex_lock(&fc_weak_lock);
  atomic_store_explicit(&g_rt_fc_weak_window, 0, memory_order_release);
  if (fc_weak_n)
    memset(fc_bufs[FC_BUF_WEAK].data, 0, fc_weak_cap * sizeof(uintptr_t));
  fc_weak_n = 0;
  pthread_mutex_unlock(&fc_weak_lock);
}

static __attribute__((noinline)) int64_t fc_collect(bool major,
                                                    uintptr_t stack_mark) {
  uint64_t t0 = fc_now_ns();
  fc_obj_t *young = (fc_obj_t *)fc_bufs[FC_BUF_YOUNG].data;
  fc_obj_t *old = (fc_obj_t *)fc_bufs[FC_BUF_OLD].data;
  size_t total = fc_young_n + (major ? fc_old_n : 0);
  if (total == 0 || total > UINT32_MAX / 2)
    return 0;
  if (!fc_buf_reserve(FC_BUF_CAND, total * sizeof(fc_obj_t)) ||
      !fc_buf_reserve(FC_BUF_RANGES, total * 2 * sizeof(fc_range_t)) ||
      !fc_buf_reserve(FC_BUF_STACK, total * sizeof(uint32_t)) ||
      !fc_buf_reserve(FC_BUF_OLD, (fc_old_n + total) * sizeof(fc_obj_t)) ||
      !fc_buf_reserve(FC_BUF_MAPS, (size_t)8 << 20) ||
      !fc_buf_reserve(FC_BUF_PAGEMAP, (size_t)1 << 16) ||
      !fc_buf_reserve(FC_BUF_EXTENTS, total * sizeof(fc_extent_t)) ||
      !fc_buf_reserve(FC_BUF_SORT, total * 2 * sizeof(fc_range_t)) ||
      !fc_buf_reserve(FC_BUF_FILTER, ((size_t)1 << FC_FILTER_BITS) / 8u) ||
      !fc_buf_reserve(FC_BUF_PENDING, total * sizeof(fc_obj_t)))
    return 0;
  old = (fc_obj_t *)fc_bufs[FC_BUF_OLD].data;
  if (!fc_stop_world())
    return 0;
  fc_trace_pages = fc_trace_words = 0;
  fc_kernel_ns = 0;
  fc_trace_t[0] = fc_now_ns();

  fc_ctx_t c;
  memset(&c, 0, sizeof(c));
  c.cand = (fc_obj_t *)fc_bufs[FC_BUF_CAND].data;
  c.ranges = (fc_range_t *)fc_bufs[FC_BUF_RANGES].data;
  c.stack = (uint32_t *)fc_bufs[FC_BUF_STACK].data;
  c.extents = (fc_extent_t *)fc_bufs[FC_BUF_EXTENTS].data;
  c.lo = UINTPTR_MAX;

  /*
   * Candidates: every recorded object that is still what it was recorded
   * as. Anything else (released by the program, not a collectable kind,
   * too large) is dropped from the books and treated as plain memory.
   */
  for (int pass = 0; pass < (major ? 2 : 1); ++pass) {
    const fc_obj_t *src = pass == 0 ? young : old;
    size_t n = pass == 0 ? fc_young_n : fc_old_n;
    for (size_t i = 0; i < n; ++i) {
      uintptr_t r[4];
      size_t nr = fc_object_extent(&src[i], pass != 0, r);
      if (nr == 0)
        continue;
      bool large = false;
      for (size_t k = 0; k < nr; ++k)
        if (r[2 * k + 1] - r[2 * k] >= FC_LARGE_OBJECT)
          large = true;
      if (large)
        continue;
      uint32_t idx = (uint32_t)c.cand_n++;
      c.cand[idx] = src[i];
      c.cand[idx].mark = 0;
      c.extents[idx].count = (uint32_t)nr;
      memcpy(c.extents[idx].r, r, nr * 2 * sizeof(uintptr_t));
      for (size_t k = 0; k < nr; ++k) {
        fc_range_t *out = &c.ranges[c.range_n++];
        out->start = r[2 * k];
        out->end = r[2 * k + 1];
        out->obj = idx;
        if (out->start < c.lo)
          c.lo = out->start;
        if (out->end > c.hi)
          c.hi = out->end;
      }
    }
  }
  fc_trace_t[1] = fc_now_ns();
  fc_sort_ranges(c.ranges, (fc_range_t *)fc_bufs[FC_BUF_SORT].data, c.range_n);
  fc_trace_t[2] = fc_now_ns();
  int64_t freed_bytes = 0;
  bool scanned = false;
  bool sane = fc_index_candidates(&c);
  if (sane && c.range_n > 0) {
    fc_exclude_n = 0;
    for (int i = 0; i < FC_BUF_COUNT; ++i)
      if (fc_bufs[i].data)
        fc_add_exclude((uintptr_t)fc_bufs[i].data,
                       (uintptr_t)fc_bufs[i].data + fc_bufs[i].bytes);
    /*
     * Everything below the caller's frame on this stack is dead: frames
     * that already returned (full of stale references to this frame's
     * temporaries) and the collector's own.
     */
    if (fc_stack_low && fc_stack_low < stack_mark)
      fc_add_exclude(fc_stack_low, stack_mark);
    else
      fc_add_exclude(stack_mark - ((size_t)256 << 10), stack_mark);
    fc_common_excludes();
    fc_excludes_sort();
    bool dirty_only = !major && (fc_uffd >= 0 || fc_soft_dirty > 0);
    fc_fault_guard_install();
    scanned = fc_scan_roots(&c, dirty_only);
    fc_trace_t[3] = fc_now_ns();
    if (scanned) {
      while (c.stack_n > 0) {
        uint32_t idx = c.stack[--c.stack_n];
        /*
         * Strings, byte buffers and big integers hold no references.
         */
        if (c.cand[idx].kind == RT_FC_KIND_SSO ||
            c.cand[idx].kind == RT_FC_KIND_FLOAT)
          continue;
        if (c.cand[idx].kind == RT_FC_KIND_MANAGED &&
            !fc_managed_has_references(*(const int64_t *)(c.cand[idx].ptr - 8)))
          continue;
        if (c.cand[idx].kind == RT_FC_KIND_LIST) {
          /*
           * A forwarded list refers only to its current storage.
           */
          const uint64_t *hdr = (const uint64_t *)(c.cand[idx].ptr - 32);
          if (hdr[0] == UINT64_C(0x4e5954464f525744)) {
            uintptr_t target = rt_fc_list_forward_target(c.cand[idx].ptr);
            if (target) {
              if (fc_in_spans(&c, target))
                fc_mark_addr(&c, target);
              continue;
            }
          }
        }
        const fc_extent_t *x = &c.extents[idx];
        for (size_t k = 0; k < x->count; ++k) {
          uintptr_t s0 = (x->r[2 * k] + 7u) & ~(uintptr_t)7u;
          uintptr_t e0 = x->r[2 * k + 1] & ~(uintptr_t)7u;
          if (e0 > s0)
            fc_scan_words(&c, (const uintptr_t *)s0,
                          (e0 - s0) / sizeof(uintptr_t));
        }
      }
    }
    fc_fault_guard_remove();
  }
  fc_trace_t[4] = fc_now_ns();
  /*
   * Forget which pages were written. Nothing young exists from here until
   * the caller's thread allocates again, so no reference to a young object
   * can be written before the bits are clear.
   */
  if (scanned && fc_uffd < 0 && fc_soft_dirty > 0 && !fc_clear_soft_dirty())
    fc_soft_dirty = -1;
  fc_trace_t[5] = fc_now_ns();
  /*
   * Without the scan interface the kernel's share is not measured; the
   * clearing pass is about a quarter of it.
   */
  if (fc_uffd < 0)
    fc_kernel_ns = (fc_trace_t[5] - fc_trace_t[4]) * 4u;
  fc_weak_open();
  fc_start_world();

  size_t kept = major ? 0 : fc_old_n;
  size_t survivors_bytes = 0;
  fc_obj_t *pending = (fc_obj_t *)fc_bufs[FC_BUF_PENDING].data;
  fc_pending_n = fc_pending_pos = 0;
  if (scanned) {
    for (size_t i = 0; i < c.cand_n; ++i) {
      fc_obj_t *o = &c.cand[i];
      if (o->mark == 2)
        continue;
      size_t bytes = 0;
      for (size_t k = 0; k < c.extents[i].count; ++k)
        bytes += c.extents[i].r[2 * k + 1] - c.extents[i].r[2 * k];
      if (o->mark == 1) {
        old[kept] = *o;
        old[kept].mark = 0;
        ++kept;
        survivors_bytes += bytes;
        continue;
      }
      /*
       * Unreachable. Freed in slices by fc_sweep, not here: releasing tens
       * of thousands of objects is the longest part of a collection.
       */
      pending[fc_pending_n++] = *o;
      freed_bytes += (int64_t)bytes;
      ++fc_stat_freed_objects;
    }
  } else {
    /*
     * Nothing could be proved: keep every candidate.
     */
    for (size_t i = 0; i < c.cand_n; ++i) {
      if (c.cand[i].mark == 2)
        continue;
      old[kept] = c.cand[i];
      old[kept].mark = 0;
      ++kept;
    }
    survivors_bytes = fc_young_bytes;
  }
  fc_old_n = kept;
  fc_young_n = 0;
  fc_young_bytes = 0;
  fc_promoted_bytes = major ? 0 : fc_promoted_bytes + survivors_bytes;
  if (major)
    fc_old_after_major = fc_old_n;
  fc_stat_freed_bytes += (uint64_t)freed_bytes;
  ++fc_stat_collections;
  if (major)
    ++fc_stat_major;
  fc_last_end_ns = fc_now_ns();
  fc_stat_last_ns = fc_last_end_ns - t0;
  if (fc_stat_last_ns > fc_stat_max_ns)
    fc_stat_max_ns = fc_stat_last_ns;
  if (fc_trace_level > 0)
    fprintf(stderr,
            "[heap-collect] %s candidates=%zu marked=%zu freed=%lld bytes "
            "old=%zu scanned=%d %.2f ms (ranges %.2f sort %.2f roots %.2f "
            "mark %.2f clear %.2f queue %.2f; %zu pages, %zu words)\n",
            major ? "major" : "minor", c.cand_n, c.marked,
            (long long)freed_bytes, fc_old_n, (int)scanned,
            (double)fc_stat_last_ns / 1e6,
            (double)(fc_trace_t[1] - fc_trace_t[0]) / 1e6,
            (double)(fc_trace_t[2] - fc_trace_t[1]) / 1e6,
            (double)(fc_trace_t[3] - fc_trace_t[2]) / 1e6,
            (double)(fc_trace_t[4] - fc_trace_t[3]) / 1e6,
            (double)(fc_trace_t[5] - fc_trace_t[4]) / 1e6,
            (double)(fc_now_ns() - fc_trace_t[5]) / 1e6, fc_trace_pages,
            fc_trace_words);
  return freed_bytes;
}

/*
 * Frees queued unreachable objects: all of them, or as many as fit in
 * `budget_ns`. Returns true when the queue is empty.
 */
static bool fc_sweep(uint64_t budget_ns) {
  if (fc_pending_pos >= fc_pending_n) {
    fc_weak_close();
    return true;
  }
  const fc_obj_t *pending = (const fc_obj_t *)fc_bufs[FC_BUF_PENDING].data;
  uint64_t deadline = budget_ns ? fc_now_ns() + budget_ns : 0;
  fc_in_collect = 1;
  while (fc_pending_pos < fc_pending_n) {
    size_t stop = fc_pending_pos + 256;
    if (stop > fc_pending_n)
      stop = fc_pending_n;
    for (; fc_pending_pos < stop; ++fc_pending_pos) {
      const fc_obj_t *o = &pending[fc_pending_pos];
      if (o->kind == RT_FC_KIND_SSO || o->kind == RT_FC_KIND_MANAGED ||
          o->kind == RT_FC_KIND_FLOAT) {
        int window =
            atomic_load_explicit(&g_rt_fc_weak_window, memory_order_acquire);
        bool again = window == 2;
        if (window == 1) {
          pthread_mutex_lock(&fc_weak_lock);
          again = fc_weak_has(o->ptr);
          pthread_mutex_unlock(&fc_weak_lock);
        }
        if (again) {
          /*
           * In use again: record it as if it had just been allocated.
           */
          if (fc_buf_reserve(FC_BUF_YOUNG,
                             (fc_young_n + 1u) * sizeof(fc_obj_t))) {
            fc_obj_t *y =
                &((fc_obj_t *)fc_bufs[FC_BUF_YOUNG].data)[fc_young_n++];
            *y = *o;
            y->mark = 0;
          }
          continue;
        }
      }
      fc_free_object(o);
    }
    if (deadline && fc_now_ns() >= deadline)
      break;
  }
  fc_in_collect = 0;
  if (fc_pending_pos < fc_pending_n)
    return false;
  fc_pending_n = fc_pending_pos = 0;
  fc_weak_close();
  return true;
}

/*
 * Background collection.
 *
 * fc_collect stops the program for the whole of a collection: tens of
 * milliseconds for a minor one in a program with a gigabyte resident, half a
 * second for a full one, a visible freeze either way. Here the same work is
 * split so that only short parts stop it:
 *
 *   begin  (frame boundary)  the young records become the candidates and
 *                            their extents are read.
 *   scan   (program running) helper threads protect the written pages, read
 *                            them, and follow what they find.
 *   final  (frame boundary)  the world stops; pages written since the scan
 *                            began, thread stacks and memory that is not
 *                            tracked are read, marking is completed, and
 *                            every object about to be condemned is checked to
 *                            still be the one recorded.
 *   finish (program running) the survivor and free lists are built.
 *
 * Why this is safe: a reference that exists at the final stop is either in a
 * page not written since the scan protected it, and the scan read it, or in a
 * page read during the stop. An object marked by the scan was read by the
 * scan, so the final pass reads its part of a page again if the page was
 * written since (fc_ctx_t.rescan). Reading memory the program is changing can
 * only add stray marks: anything changed is read again.
 *
 * The final pass leaves the pages it read marked as written, so the next
 * scan reports them. That is required, not only cheaper: they may hold
 * references to objects allocated during this cycle.
 *
 * Objects freed and reallocated between begin and final are the subtle case.
 * The new object at an old address is found through references like any
 * other; its own record is in the new young list and is recognised as a
 * duplicate later. A candidate that is unmarked but no longer has the extent
 * it had at begin is not condemned.
 */
enum { FC_BG_IDLE, FC_BG_SCAN, FC_BG_SCANNED, FC_BG_FINISH, FC_BG_FINISHED };
static _Atomic int fc_bg_phase = FC_BG_IDLE;
/*
 * A scan protects a page and reads it, so the next one does not see it as
 * written. But the page may refer to an object allocated after the cycle
 * began, which is a candidate only in the next cycle. The pages a scan
 * protected are therefore read once more by the cycle after it.
 */
static size_t fc_bg_carry_n;
static bool fc_bg_carry_lost; /* not all could be recorded: read everything */
static uint64_t fc_bg_pace = 10; /* idle time per scan time between cycles */

#if FC_HAVE_WRITE_TRACKING

#define FC_BG_MAX_HELPERS 16u
#define FC_BG_STACK_BYTES ((size_t)8 << 20)
#define FC_BG_PIECES 256u
#define FC_BG_CUT_MAX 3072u /* most pieces fc_bg_cut_jobs makes */
#define FC_BG_CHUNK 4096u
#define FC_BG_SPILL 1024u

typedef struct fc_bg_helper {
  fc_ctx_t c;
  uintptr_t stack_lo;
  uint64_t kernel_ns;
  size_t pages, words;
  size_t t_pages, o_pages, p_pages;
  uint64_t t_ns, o_ns, p_ns;
  uintptr_t top_s[8], top_e[8];
  uint8_t top_k[8];
  size_t top_n;
  bool failed;
  fc_range_t *written; /* ranges this helper's pieces reported */
  size_t written_n, written_cap;
  struct page_region regions[512];
} fc_bg_helper_t;

/*
 * A piece of the address space and what to read in it.
 */
enum { FC_PIECE_TRACKED = 1, FC_PIECE_OTHER = 2, FC_PIECE_PRESENT = 4 };
typedef struct fc_bg_piece {
  uintptr_t from, to;
  uint32_t what;
} fc_bg_piece_t;

static unsigned fc_bg_n; /* participants, the caller included; 0 = untested */
static bool fc_bg_off;
static pid_t fc_bg_pid;
static fc_bg_helper_t *fc_bg_helpers;
static fc_ctx_t fc_bg_ctx;
static bool fc_bg_major, fc_bg_final, fc_bg_ok;
static size_t fc_bg_young_n, fc_bg_total, fc_bg_snapshot_bytes;
static uintptr_t fc_bg_cuts[FC_BG_PIECES + 1];
static size_t fc_bg_piece_n;
static uint64_t fc_bg_begin_ns, fc_bg_scan_ns, fc_bg_pause_ns, fc_bg_t0;
static size_t fc_bg_kept, fc_bg_condemned, fc_bg_survivor_bytes,
    fc_bg_freed_bytes;
static unsigned fc_bg_stop_failures;

/*
 * Parallel-for over the helpers. One caller at a time.
 */
static pthread_mutex_t fc_team_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fc_team_wake = PTHREAD_COND_INITIALIZER;
static void (*fc_team_fn)(size_t job, fc_bg_helper_t *h);
static size_t fc_team_jobs;
static unsigned fc_team_round;
static _Atomic size_t fc_team_next;
static _Atomic unsigned fc_team_busy;

/*
 * The coordinator: runs the parts that go on beside the program.
 */
static pthread_mutex_t fc_lead_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fc_lead_wake = PTHREAD_COND_INITIALIZER;
static int fc_lead_task; /* 0 none, 1 scan, 2 finish */

static inline void fc_bg_relax(unsigned *spins) {
  if (++*spins < 2000u) {
#if defined(__x86_64__)
    _mm_pause();
#endif
  } else {
    sched_yield();
  }
}

static void fc_team_work(fc_bg_helper_t *h) {
  for (;;) {
    size_t job = atomic_fetch_add_explicit(&fc_team_next, 1u,
                                           memory_order_relaxed);
    if (job >= fc_team_jobs)
      return;
    fc_team_fn(job, h);
  }
}

static void fc_bg_block_signals(void) {
  sigset_t all;
  sigfillset(&all);
  sigdelset(&all, SIGSEGV);
  sigdelset(&all, SIGBUS);
  pthread_sigmask(SIG_SETMASK, &all, NULL);
}

static void *fc_team_main(void *arg) {
  fc_bg_helper_t *h = (fc_bg_helper_t *)arg;
  unsigned seen = 0;
  for (;;) {
    pthread_mutex_lock(&fc_team_lock);
    while (fc_team_round == seen)
      pthread_cond_wait(&fc_team_wake, &fc_team_lock);
    seen = fc_team_round;
    pthread_mutex_unlock(&fc_team_lock);
    fc_team_work(h);
    atomic_fetch_sub_explicit(&fc_team_busy, 1u, memory_order_release);
  }
  return NULL;
}

/*
 * Every helper takes part in every round, so a round never sees a helper
 * still finishing the one before.
 */
static void fc_team_run(void (*fn)(size_t, fc_bg_helper_t *), size_t jobs) {
  if (jobs == 0)
    return;
  pthread_mutex_lock(&fc_team_lock);
  fc_team_fn = fn;
  fc_team_jobs = jobs;
  atomic_store_explicit(&fc_team_next, 0, memory_order_relaxed);
  atomic_store_explicit(&fc_team_busy, fc_bg_n - 1u, memory_order_relaxed);
  ++fc_team_round;
  pthread_cond_broadcast(&fc_team_wake);
  pthread_mutex_unlock(&fc_team_lock);
  fc_team_work(&fc_bg_helpers[0]);
  unsigned spins = 0;
  while (atomic_load_explicit(&fc_team_busy, memory_order_acquire))
    fc_bg_relax(&spins);
}

/*
 * begin: extents of the candidates. Slot i belongs to record i.
 */
static void fc_bg_job_extents(size_t job, fc_bg_helper_t *h) {
  (void)h;
  fc_ctx_t *c = &fc_bg_ctx;
  const fc_obj_t *young = (const fc_obj_t *)fc_bufs[FC_BUF_SNAPSHOT].data;
  const fc_obj_t *old = (const fc_obj_t *)fc_bufs[FC_BUF_OLD].data;
  size_t end = (job + 1u) * FC_BG_CHUNK;
  if (end > fc_bg_total)
    end = fc_bg_total;
  for (size_t i = job * FC_BG_CHUNK; i < end; ++i) {
    bool is_old = i >= fc_bg_young_n;
    const fc_obj_t *src = is_old ? &old[i - fc_bg_young_n] : &young[i];
    fc_obj_t *o = &c->cand[i];
    fc_extent_t *x = &c->extents[i];
    *o = *src;
    o->mark = 0;
    size_t nr = fc_object_extent(src, is_old, x->r);
    for (size_t k = 0; k < nr; ++k)
      if (x->r[2 * k + 1] <= x->r[2 * k] ||
          x->r[2 * k + 1] - x->r[2 * k] >= FC_LARGE_OBJECT) {
        nr = 0;
        break;
      }
    x->count = (uint32_t)nr;
    if (nr == 0)
      o->mark = 2; /* not collectable any more: forget the record */
  }
}

/*
 * final: is what is about to be condemned still what was recorded?
 */
static void fc_bg_job_verify(size_t job, fc_bg_helper_t *h) {
  (void)h;
  fc_ctx_t *c = &fc_bg_ctx;
  size_t end = (job + 1u) * FC_BG_CHUNK;
  if (end > fc_bg_total)
    end = fc_bg_total;
  for (size_t i = job * FC_BG_CHUNK; i < end; ++i) {
    fc_obj_t *o = &c->cand[i];
    if (o->mark)
      continue;
    uintptr_t r[4];
    size_t nr = fc_object_extent(o, i >= fc_bg_young_n, r);
    if (nr == 0)
      o->mark = 2; /* the program freed it */
    else if (nr != c->extents[i].count ||
             memcmp(r, c->extents[i].r, nr * 2u * sizeof(uintptr_t)) != 0)
      o->mark = 1; /* changed since: keep */
  }
}

/*
 * One PAGEMAP_SCAN over [from, to); see fc_pagemap_pass_range.
 */
static void fc_bg_pass(fc_bg_helper_t *h, uint64_t from, uint64_t to,
                       uint64_t flags, uint64_t mask, uint64_t inverted,
                       bool scan, bool record) {
  while (from < to) {
    struct pm_scan_arg arg;
    memset(&arg, 0, sizeof(arg));
    arg.size = sizeof(arg);
    arg.flags = flags;
    arg.start = from;
    arg.end = to;
    arg.vec = (uintptr_t)h->regions;
    arg.vec_len = sizeof(h->regions) / sizeof(h->regions[0]);
    arg.category_mask = mask;
    arg.category_anyof_mask = PAGE_IS_PRESENT | PAGE_IS_SWAPPED;
    arg.category_inverted = inverted;
    arg.return_mask = PAGE_IS_PRESENT;
    uint64_t t = fc_now_ns();
    long n = ioctl(fc_pagemap_fd, PAGEMAP_SCAN, &arg);
    h->kernel_ns += fc_now_ns() - t;
    if (n < 0) {
      h->failed = true;
      return;
    }
    for (long i = 0; i < n; ++i) {
      uintptr_t s = (uintptr_t)h->regions[i].start;
      uintptr_t e = (uintptr_t)h->regions[i].end;
      if (record) {
        if (h->written_n == h->written_cap) {
          size_t cap = h->written_cap ? h->written_cap * 2u : 4096u;
          void *fresh = mmap(NULL, cap * sizeof(fc_range_t),
                             PROT_READ | PROT_WRITE,
                             MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
          if (fresh == MAP_FAILED) {
            h->failed = true;
            return;
          }
          if (h->written) {
            memcpy(fresh, h->written, h->written_n * sizeof(fc_range_t));
            munmap(h->written, h->written_cap * sizeof(fc_range_t));
          }
          h->written = (fc_range_t *)fresh;
          h->written_cap = cap;
        }
        h->written[h->written_n].start = s;
        h->written[h->written_n].end = e;
        h->written[h->written_n++].obj = 0;
      }
      if (scan) {
        if (fc_trace_level >= 2 && h->top_n < 8 && (e - s) >= (16u << 12)) {
          h->top_s[h->top_n] = s;
          h->top_e[h->top_n] = e;
          h->top_k[h->top_n] = (uint8_t)(flags == 0 && mask == (PAGE_IS_WPALLOWED | PAGE_IS_FILE) ? 2 : 1);
          h->top_n++;
        }
        fc_scan_root_span(&h->c, s, e);
      }
    }
    if (arg.walk_end <= from || arg.walk_end >= to)
      return;
    from = arg.walk_end;
  }
}

static void fc_bg_job_piece(size_t job, fc_bg_helper_t *h) {
  const fc_bg_piece_t *p =
      &((const fc_bg_piece_t *)fc_bufs[FC_BUF_JOBS].data)[job];
  fc_trace_pages = fc_trace_words = 0;
  if (p->what & FC_PIECE_TRACKED) {
    size_t b = fc_trace_pages;
    uint64_t tb = fc_now_ns();
    fc_bg_pass(h, p->from, p->to, fc_bg_final ? 0 : PM_SCAN_WP_MATCHING,
               PAGE_IS_WRITTEN | PAGE_IS_FILE | PAGE_IS_WPALLOWED,
               PAGE_IS_FILE, fc_bg_final || !fc_bg_major, !fc_bg_final);
    h->t_pages += fc_trace_pages - b;
    h->t_ns += fc_now_ns() - tb;
  }
  if (p->what & FC_PIECE_OTHER) {
    size_t before = fc_trace_pages;
    uint64_t tb = fc_now_ns();
    fc_bg_pass(h, p->from, p->to, 0, PAGE_IS_WPALLOWED | PAGE_IS_FILE,
               PAGE_IS_WPALLOWED | PAGE_IS_FILE, true, false);
    size_t diff = fc_trace_pages - before;
    h->o_pages += diff;
    h->o_ns += fc_now_ns() - tb;
    __atomic_fetch_add(&fc_unregistered_pages, diff, __ATOMIC_RELAXED);
  }
  if (p->what & FC_PIECE_PRESENT) {
    size_t b = fc_trace_pages;
    uint64_t tb = fc_now_ns();
    fc_bg_pass(h, p->from, p->to, 0, PAGE_IS_FILE, PAGE_IS_FILE, true, false);
    h->p_pages += fc_trace_pages - b;
    h->p_ns += fc_now_ns() - tb;
  }
  h->pages += fc_trace_pages;
  h->words += fc_trace_words;
}

/*
 * Following references. Each helper works from its own stack and shares
 * the older half when others have run dry.
 */

static pthread_mutex_t fc_drain_lock = PTHREAD_MUTEX_INITIALIZER;
static _Atomic size_t fc_drain_shared;
static _Atomic unsigned fc_drain_idle;

static void fc_bg_trace_object(fc_ctx_t *c, uint32_t idx) {
  const fc_obj_t *o = &c->cand[idx];
  /*
   * During the final stop the memory may hold a newer object than the one
   * recorded, of another kind, so nothing is skipped then.
   */
  if (!fc_bg_final) {
    if (o->kind == RT_FC_KIND_SSO || o->kind == RT_FC_KIND_FLOAT)
      return;
    if (o->kind == RT_FC_KIND_MANAGED &&
        !fc_managed_has_references(*(const int64_t *)(o->ptr - 8)))
      return;
  }
  const fc_extent_t *x = &c->extents[idx];
  for (size_t k = 0; k < x->count; ++k) {
    uintptr_t s = (x->r[2 * k] + 7u) & ~(uintptr_t)7u;
    uintptr_t e = x->r[2 * k + 1] & ~(uintptr_t)7u;
    if (o->kind == RT_FC_KIND_LIST && k == 0 &&
        ((const uint64_t *)(o->ptr - 32))[0] == UINT64_C(0x4e5954464f525744)) {
      /*
       * A forwarded list refers only to its current storage: the second
       * header word. (Read only: the program owns the header.)
       */
      e = o->ptr - 32 + 16;
    }
    if (e > s)
      fc_scan_words(c, (const uintptr_t *)s, (e - s) / sizeof(uintptr_t));
  }
}

static void fc_bg_job_drain(size_t job, fc_bg_helper_t *h) {
  (void)job;
  fc_ctx_t *c = &h->c;
  uint32_t *shared = (uint32_t *)fc_bufs[FC_BUF_BG_SHARED].data;
  sigjmp_buf jmp;
  (void)sigsetjmp(jmp, 0); /* a freed block may be unmapped: go on */
  fc_fault_jmp = &jmp;
  for (;;) {
    while (c->stack_n) {
      if (c->stack_n >= FC_BG_SPILL &&
          atomic_load_explicit(&fc_drain_shared, memory_order_relaxed) == 0 &&
          atomic_load_explicit(&fc_drain_idle, memory_order_relaxed)) {
        size_t give = c->stack_n / 2u;
        pthread_mutex_lock(&fc_drain_lock);
        size_t n = atomic_load_explicit(&fc_drain_shared, memory_order_relaxed);
        memcpy(shared + n, c->stack, give * sizeof(uint32_t));
        atomic_store_explicit(&fc_drain_shared, n + give,
                              memory_order_release);
        pthread_mutex_unlock(&fc_drain_lock);
        c->stack_n -= give;
        memmove(c->stack, c->stack + give, c->stack_n * sizeof(uint32_t));
      }
      uint32_t idx = c->stack[--c->stack_n];
      fc_bg_trace_object(c, idx);
    }
    atomic_fetch_add_explicit(&fc_drain_idle, 1u, memory_order_acq_rel);
    unsigned spins = 0;
    bool got = false;
    while (!got) {
      if (atomic_load_explicit(&fc_drain_shared, memory_order_acquire)) {
        pthread_mutex_lock(&fc_drain_lock);
        size_t n = atomic_load_explicit(&fc_drain_shared, memory_order_relaxed);
        if (n) {
          size_t take = n / 4u + 1u;
          memcpy(c->stack, shared + n - take, take * sizeof(uint32_t));
          c->stack_n = take;
          atomic_fetch_sub_explicit(&fc_drain_idle, 1u, memory_order_acq_rel);
          atomic_store_explicit(&fc_drain_shared, n - take,
                                memory_order_release);
          got = true;
        }
        pthread_mutex_unlock(&fc_drain_lock);
      } else if (atomic_load_explicit(&fc_drain_idle, memory_order_acquire) ==
                 fc_bg_n) {
        /*
         * Taking work lowers the idle count before the shared count, so
         * "all idle" with nothing shared means there is none left.
         */
        if (atomic_load_explicit(&fc_drain_shared, memory_order_acquire) == 0)
          goto done;
      } else {
        fc_bg_relax(&spins);
      }
    }
  }
done:
  fc_fault_jmp = NULL;
}

static void fc_bg_drain(void) {
  atomic_store_explicit(&fc_drain_shared, 0, memory_order_relaxed);
  atomic_store_explicit(&fc_drain_idle, 0, memory_order_release);
  fc_team_run(fc_bg_job_drain, fc_bg_n);
}

static void fc_bg_excludes(uintptr_t main_from, uintptr_t main_to) {
  fc_exclude_n = 0;
  for (int i = 0; i < FC_BUF_COUNT; ++i)
    if (fc_bufs[i].data)
      fc_add_exclude((uintptr_t)fc_bufs[i].data,
                     (uintptr_t)fc_bufs[i].data + fc_bufs[i].bytes);
  fc_add_exclude((uintptr_t)fc_bg_helpers,
                 (uintptr_t)fc_bg_helpers + sizeof(*fc_bg_helpers) * fc_bg_n);
  for (unsigned i = 0; i < fc_bg_n; ++i) {
    fc_bg_helper_t *h = &fc_bg_helpers[i];
    fc_add_exclude(h->stack_lo, h->stack_lo + FC_BG_STACK_BYTES);
    if (h->written)
      fc_add_exclude((uintptr_t)h->written,
                     (uintptr_t)(h->written + h->written_cap));
  }
  fc_add_exclude((uintptr_t)&fc_bg_ctx, (uintptr_t)(&fc_bg_ctx + 1));
  fc_add_exclude(main_from, main_to);
  fc_common_excludes();
  fc_excludes_sort();
}

static void fc_bg_reset_helpers(void) {
  uint32_t *stacks = (uint32_t *)fc_bufs[FC_BUF_BG_STACKS].data;
  for (unsigned i = 0; i < fc_bg_n; ++i) {
    fc_bg_helper_t *h = &fc_bg_helpers[i];
    h->c = fc_bg_ctx;
    h->c.stack = stacks + (size_t)i * fc_bg_total;
    h->c.stack_n = 0;
    h->c.marked = 0;
    h->kernel_ns = 0;
    h->pages = h->words = 0;
    h->t_pages = h->o_pages = h->p_pages = 0;
    h->t_ns = h->o_ns = h->p_ns = 0;
    h->top_n = 0;
    h->failed = false;
    h->written_n = 0;
  }
}

static bool fc_bg_failed(void) {
  for (unsigned i = 0; i < fc_bg_n; ++i)
    if (fc_bg_helpers[i].failed)
      return true;
  return false;
}

/*
 * Cuts the address space into pieces of similar mapped size. The cuts only
 * balance the work: together the pieces always cover everything.
 */
static void fc_bg_make_cuts(void) {
  size_t len = fc_read_maps();
  const char *p = (const char *)fc_bufs[FC_BUF_MAPS].data;
  const uintptr_t top = ((uintptr_t)1 << 47) - 4096u;
  uint64_t total = 0;
  for (int pass = 0; pass < 2 && len; ++pass) {
    uint64_t step = total / FC_BG_PIECES + 1u, run = 0, next = step;
    if (pass) {
      fc_bg_cuts[0] = 4096;
      fc_bg_piece_n = 0;
    }
    const char *q = p;
    while (*q) {
      uintptr_t s = fc_parse_hex(&q), e = 0;
      if (*q == '-') {
        ++q;
        e = fc_parse_hex(&q);
        /*
         * A huge reservation holds little: count at most 4 GiB of it. Read-only
         * mappings are walked, not read. Every mapping has a cost of its own.
         */
        uint64_t size = e - s;
        if (q[0] == ' ' && e <= top && size) {
          bool data = q[1] == 'r' && q[2] == 'w';
          uint64_t weight = data ? size : size / 8u;
          if (weight > (UINT64_C(4) << 30))
            weight = UINT64_C(4) << 30;
          weight += (uint64_t)256 << 10;
          if (pass) {
            while (run + weight >= next && fc_bg_piece_n + 1u < FC_BG_PIECES) {
              uintptr_t at =
                  s + (uintptr_t)((double)(next - run) / (double)weight *
                                  (double)size);
              at &= ~(uintptr_t)4095u;
              if (at > fc_bg_cuts[fc_bg_piece_n] && at < top)
                fc_bg_cuts[++fc_bg_piece_n] = at;
              next += step;
            }
            run += weight;
          } else {
            total += weight;
          }
        }
      }
      const char *eol = strchr(q, '\n');
      if (!eol)
        break;
      q = eol + 1;
    }
  }
  if (!len) {
    fc_bg_cuts[0] = 4096;
    fc_bg_piece_n = 0;
  }
  fc_bg_cuts[++fc_bg_piece_n] = top;
}

static bool fc_rwp_cuts_enabled(void) {
  static int enabled = -1;
  if (enabled < 0) {
    const char *env = getenv("NYTRIX_NO_GC_RWP_CUTS");
    enabled = !(env && *env && strcmp(env, "0") != 0);
  }
  return enabled != 0;
}

static size_t fc_bg_cut_jobs(uint32_t what) {
  fc_bg_piece_t *out = (fc_bg_piece_t *)fc_bufs[FC_BUF_JOBS].data;
  size_t raw_cap = fc_bufs[FC_BUF_JOBS].bytes / sizeof(*out);
  if (raw_cap == 0)
    return 0;
  if (!fc_rwp_cuts_enabled() || !fc_read_maps()) {
    for (size_t i = 0; i < fc_bg_piece_n && i < raw_cap; ++i) {
      out[i].from = fc_bg_cuts[i];
      out[i].to = fc_bg_cuts[i + 1u];
      out[i].what = what;
    }
    return fc_bg_piece_n < raw_cap ? fc_bg_piece_n : raw_cap;
  }
  size_t cap = raw_cap > FC_BG_CUT_MAX ? FC_BG_CUT_MAX : (raw_cap > 1u ? raw_cap - 1u : 1u);
  const uintptr_t top = ((uintptr_t)1 << 47) - 4096u;
  const uintptr_t max_chunk = (uintptr_t)4 << 20;
  const char *p = (const char *)fc_bufs[FC_BUF_MAPS].data;
  size_t n = 0;
  while (*p) {
    const char *eol = strchr(p, '\n');
    uintptr_t s = fc_parse_hex(&p);
    if (*p == '-') {
      ++p;
      uintptr_t e = fc_parse_hex(&p);
      if (p[0] == ' ' && p[1] == 'r' && p[2] == 'w' && p[4] == 'p' &&
          e > s && e <= top) {
        uintptr_t cur = s;
        size_t x = fc_exclude_lower(cur);
        while (cur < e) {
          uintptr_t ex_s = 0, ex_e = 0;
          bool have_ex = false;
          while (x < fc_exclude_n) {
            /*
             * Only subtract full 4 KiB pages so partial pages stay scanned.
             */
            uintptr_t cs = (fc_excludes[x][0] + 4095u) & ~(uintptr_t)4095u;
            uintptr_t ce = fc_excludes[x][1] & ~(uintptr_t)4095u;
            if (ce <= cs || ce <= cur) {
              ++x;
              continue;
            }
            if (cs >= e)
              break;
            ex_s = cs;
            ex_e = ce;
            have_ex = true;
            break;
          }
          uintptr_t seg_end = (have_ex && ex_s < e) ? ex_s : e;
          if (have_ex && ex_s <= cur) {
            cur = ex_e > cur ? ex_e : cur + 4096u;
            ++x;
            continue;
          }
          for (uintptr_t at = cur; at < seg_end; ) {
            uintptr_t to = at + max_chunk;
            if (to > seg_end)
              to = seg_end;
            if (n > 0 && at == out[n - 1].to &&
                to - out[n - 1].from <= max_chunk) {
              out[n - 1].to = to;
            } else if (n < cap) {
              out[n].from = at;
              out[n].to = to;
              out[n++].what = what;
            } else {
              out[cap - 1].to = to;
            }
            at = to;
          }
          cur = have_ex ? ex_e : e;
          if (have_ex)
            ++x;
        }
      }
    }
    if (!eol)
      break;
    p = eol + 1;
  }
  return n;
}

/*
 * Merges what the helpers reported into the written-since-start set.
 */
static void fc_bg_note_written(void) {
  size_t n = 0;
  for (unsigned i = 0; i < fc_bg_n; ++i)
    n += fc_bg_helpers[i].written_n;
  if (!fc_written_ok || n == 0)
    return;
  if (!fc_buf_reserve(FC_BUF_SYNC_SORT, 2u * n * sizeof(fc_range_t))) {
    fc_written_ok = false;
    return;
  }
  fc_range_t *v = (fc_range_t *)fc_bufs[FC_BUF_SYNC_SORT].data;
  size_t w = 0;
  for (unsigned i = 0; i < fc_bg_n; ++i) {
    memcpy(v + w, fc_bg_helpers[i].written,
           fc_bg_helpers[i].written_n * sizeof(fc_range_t));
    w += fc_bg_helpers[i].written_n;
  }
  fc_sort_ranges(v, v + n, n);
  fc_written_new_n = 0;
  for (size_t i = 0; i < n; ++i)
    fc_written_note(v[i].start, v[i].end);
  fc_written_merge();
}

/*
 * Appends the pages carried over from the last scan as jobs from `n` on.
 */
static size_t fc_bg_carry_jobs(size_t n) {
  const fc_range_t *v = (const fc_range_t *)fc_bufs[FC_BUF_CARRY].data;
  fc_bg_piece_t *out = (fc_bg_piece_t *)fc_bufs[FC_BUF_JOBS].data;
  for (size_t i = 0; i < fc_bg_carry_n;) {
    /*
     * Neighbouring runs share a job; the kernel skips the gaps.
     */
    uintptr_t from = v[i].start, to = v[i].end;
    ++i;
    while (i < fc_bg_carry_n && v[i].start >= to &&
           v[i].end - from <= ((uintptr_t)1 << 20)) {
      to = v[i].end;
      ++i;
    }
    for (uintptr_t at = from; at < to; at += (uintptr_t)4 << 20) {
      uintptr_t end = at + ((uintptr_t)4 << 20);
      out[n].from = at;
      out[n].to = end < to ? end : to;
      out[n++].what = FC_PIECE_PRESENT;
    }
  }
  return n;
}

/*
 * Remembers what this scan protected, for the next cycle.
 */
static void fc_bg_carry_store(void) {
  size_t n = 0;
  for (unsigned i = 0; i < fc_bg_n; ++i)
    n += fc_bg_helpers[i].written_n;
  fc_bg_carry_n = 0;
  fc_bg_carry_lost = fc_bg_failed() ||
                     !fc_buf_reserve(FC_BUF_CARRY, (n + 1u) * sizeof(fc_range_t));
  if (fc_bg_carry_lost)
    return;
  fc_range_t *out = (fc_range_t *)fc_bufs[FC_BUF_CARRY].data;
  for (unsigned i = 0; i < fc_bg_n; ++i) {
    if (!fc_bg_helpers[i].written_n)
      continue;
    memcpy(out + fc_bg_carry_n, fc_bg_helpers[i].written,
           fc_bg_helpers[i].written_n * sizeof(fc_range_t));
    fc_bg_carry_n += fc_bg_helpers[i].written_n;
  }
}

/*
 * Sorted candidate ranges and the filters in front of them.
 */
static bool fc_bg_index(void) {
  fc_ctx_t *c = &fc_bg_ctx;
  c->range_n = 0;
  c->lo = UINTPTR_MAX;
  c->hi = 0;
  for (size_t i = 0; i < fc_bg_total; ++i) {
    if (c->cand[i].mark)
      continue;
    for (size_t k = 0; k < c->extents[i].count; ++k) {
      fc_range_t *out = &c->ranges[c->range_n++];
      out->start = c->extents[i].r[2 * k];
      out->end = c->extents[i].r[2 * k + 1];
      out->obj = (uint32_t)i;
      if (out->start < c->lo)
        c->lo = out->start;
      if (out->end > c->hi)
        c->hi = out->end;
    }
  }
  fc_sort_ranges(c->ranges, (fc_range_t *)fc_bufs[FC_BUF_SORT].data,
                 c->range_n);
  return fc_index_candidates(c);
}

static void fc_bg_scan(void) {
  fc_bg_ok = false;
  if (!fc_bg_index())
    return;
  /*
   * Memory mapped since the last cycle is not tracked, so the final stop
   * would have to read all of it. Registering costs nothing there.
   */
  fc_uffd_register_all();
  fc_bg_make_cuts();
  fc_bg_final = false;
  fc_bg_reset_helpers();
  fc_unregistered_pages = 0;
  if (!fc_bg_major) {
    const fc_range_t *v = (const fc_range_t *)fc_bufs[FC_BUF_CARRY].data;
    size_t need = fc_bg_piece_n + 4096u;
    for (size_t i = 0; i < fc_bg_carry_n; ++i)
      need += (v[i].end - v[i].start) / ((size_t)4 << 20) + 1u;
    if (!fc_buf_reserve(FC_BUF_JOBS, need * sizeof(fc_bg_piece_t)))
      return;
    size_t n = fc_bg_carry_jobs(
        fc_bg_cut_jobs(FC_PIECE_TRACKED | FC_PIECE_OTHER));
    fc_team_run(fc_bg_job_piece, n);
    fc_bg_carry_store();
    if (fc_bg_failed())
      return;
    fc_bg_note_written();
  } else {
    if (!fc_buf_reserve(FC_BUF_JOBS, (fc_bg_piece_n + 4096u) * sizeof(fc_bg_piece_t)))
      return;
    fc_team_run(fc_bg_job_piece, fc_bg_cut_jobs(FC_PIECE_TRACKED));
    fc_bg_carry_store();
    if (fc_bg_failed())
      return;
    fc_bg_note_written();
    size_t n;
    if (fc_written_ok) {
      /*
       * Everything written since the start, in pieces of at most 4 MiB, and
       * everything that is not tracked.
       */
      const uintptr_t *w = (const uintptr_t *)fc_bufs[FC_BUF_WRITTEN].data;
      /*
       * fc_bg_cut_jobs may cut up to FC_BG_CUT_MAX pieces, more than
       * fc_bg_piece_n. Reserving only for the latter let a large written
       * set run past the table into whatever was mapped behind it.
       */
      size_t need = FC_BG_CUT_MAX;
      for (size_t i = 0; i < fc_written_n; ++i)
        need += (w[2 * i + 1] - w[2 * i]) / ((size_t)4 << 20) + 1u;
      if (!fc_buf_reserve(FC_BUF_JOBS, need * sizeof(fc_bg_piece_t)))
        return;
      n = fc_bg_cut_jobs(FC_PIECE_OTHER);
      fc_bg_piece_t *out = (fc_bg_piece_t *)fc_bufs[FC_BUF_JOBS].data;
      for (size_t i = 0; i < fc_written_n; ++i)
        for (uintptr_t at = w[2 * i]; at < w[2 * i + 1];
             at += (uintptr_t)4 << 20) {
          uintptr_t to = at + ((uintptr_t)4 << 20);
          out[n].from = at;
          out[n].to = to < w[2 * i + 1] ? to : w[2 * i + 1];
          out[n++].what = FC_PIECE_PRESENT;
        }
    } else {
      n = fc_bg_cut_jobs(FC_PIECE_PRESENT);
    }
    fc_team_run(fc_bg_job_piece, n);
    if (fc_bg_failed())
      return;
  }
  fc_bg_drain();
  fc_bg_ok = true;
}

static void fc_bg_finish(void) {
  fc_ctx_t *c = &fc_bg_ctx;
  fc_obj_t *old = (fc_obj_t *)fc_bufs[FC_BUF_OLD].data;
  fc_obj_t *pending = (fc_obj_t *)fc_bufs[FC_BUF_PENDING].data;
  size_t kept = fc_bg_major ? 0 : fc_old_n, dead = 0, live_b = 0, dead_b = 0;
  for (size_t i = 0; i < fc_bg_total; ++i) {
    const fc_obj_t *o = &c->cand[i];
    if (o->mark == 2)
      continue;
    size_t bytes = 0;
    for (size_t k = 0; k < c->extents[i].count; ++k)
      bytes += c->extents[i].r[2 * k + 1] - c->extents[i].r[2 * k];
    if (o->mark == 1 || !fc_bg_ok) {
      old[kept] = *o;
      old[kept++].mark = 0;
      live_b += bytes;
    } else {
      pending[dead++] = *o;
      dead_b += bytes;
    }
  }
  fc_bg_kept = kept;
  fc_bg_condemned = dead;
  fc_bg_survivor_bytes = live_b;
  fc_bg_freed_bytes = dead_b;
}

static void *fc_lead_main(void *arg) {
  (void)arg;
  for (;;) {
    pthread_mutex_lock(&fc_lead_lock);
    while (!fc_lead_task)
      pthread_cond_wait(&fc_lead_wake, &fc_lead_lock);
    int task = fc_lead_task;
    fc_lead_task = 0;
    pthread_mutex_unlock(&fc_lead_lock);
    if (task == 1) {
      uint64_t t = fc_now_ns();
      fc_bg_scan();
      fc_bg_scan_ns = fc_now_ns() - t;
      atomic_store_explicit(&fc_bg_phase, FC_BG_SCANNED, memory_order_release);
    } else {
      fc_bg_finish();
      atomic_store_explicit(&fc_bg_phase, FC_BG_FINISHED,
                            memory_order_release);
    }
  }
  return NULL;
}

static void fc_lead_post(int task) {
  pthread_mutex_lock(&fc_lead_lock);
  fc_lead_task = task;
  pthread_cond_signal(&fc_lead_wake);
  pthread_mutex_unlock(&fc_lead_lock);
}

static bool fc_bg_thread(void *(*fn)(void *), void *arg, uintptr_t *stack_lo) {
  void *stack = mmap(NULL, FC_BG_STACK_BYTES, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (stack == MAP_FAILED)
    return false;
  pthread_attr_t attr;
  pthread_t tid;
  pthread_attr_init(&attr);
  pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
  bool ok = pthread_attr_setstack(&attr, stack, FC_BG_STACK_BYTES) == 0 &&
            pthread_create(&tid, &attr, fn, arg) == 0;
  pthread_attr_destroy(&attr);
  if (!ok) {
    munmap(stack, FC_BG_STACK_BYTES);
    return false;
  }
  *stack_lo = (uintptr_t)stack;
  return true;
}

static uintptr_t fc_lead_stack;

/*
 * NYTRIX_HEAP_COLLECT_THREADS=N sets the number of scanning threads (0 or 1:
 * collect with the program stopped, as before). By default a quarter of the
 * processors, two to twelve; a machine with fewer than four keeps the old way.
 */
static bool fc_bg_start(void) {
  if (fc_bg_off)
    return false;
  if (fc_bg_n)
    return true;
  fc_bg_off = true;
  if (fc_uffd < 0 || fc_sync_mode)
    return false;
  long cpus = sysconf(_SC_NPROCESSORS_ONLN);
  unsigned n = cpus < 4 ? 0 : (unsigned)(cpus / 4);
  if (n && n < 2)
    n = 2;
  if (n > 12)
    n = 12;
  const char *env = getenv("NYTRIX_HEAP_COLLECT_THREADS");
  if (env && *env)
    n = (unsigned)atoi(env);
  if (n > FC_BG_MAX_HELPERS)
    n = FC_BG_MAX_HELPERS;
  /*
   * 0 runs cycles back to back (tests).
   */
  const char *pace = getenv("NYTRIX_HEAP_COLLECT_PACE");
  if (pace && *pace)
    fc_bg_pace = (uint64_t)atoi(pace);
  if (n < 2)
    return false;
  void *mem = mmap(NULL, sizeof(fc_bg_helper_t) * FC_BG_MAX_HELPERS,
                   PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (mem == MAP_FAILED)
    return false;
  fc_bg_helpers = (fc_bg_helper_t *)mem;
  sigset_t keep;
  pthread_sigmask(SIG_SETMASK, NULL, &keep);
  fc_bg_block_signals(); /* the new threads inherit this */
  unsigned made = 1;     /* helper 0 is whoever calls fc_team_run */
  if (fc_bg_thread(fc_lead_main, NULL, &fc_lead_stack)) {
    /*
     * Helper 0's stack slot names the coordinator's stack.
     */
    fc_bg_helpers[0].stack_lo = fc_lead_stack;
    while (made < n && fc_bg_thread(fc_team_main, &fc_bg_helpers[made],
                                    &fc_bg_helpers[made].stack_lo))
      ++made;
  }
  pthread_sigmask(SIG_SETMASK, &keep, NULL);
  if (made < 2)
    return false;
  fc_bg_n = made;
  fc_bg_pid = getpid();
  fc_bg_off = false;
  return true;
}

/*
 * Starts a cycle; false when this collection must run the old way.
 */
static bool fc_bg_begin(bool major) {
  if (!fc_bg_start())
    return false;
  if (getpid() != fc_bg_pid) {
    /*
     * A forked child has no helpers.
     */
    fc_bg_off = true;
    return false;
  }
  if (fc_bg_carry_lost)
    major = true;
  uint64_t t0 = fc_now_ns();
  /*
   * The background part costs other cores: keep it under a tenth.
   */
  if (fc_young_bytes < fc_young_limit &&
      t0 - fc_last_end_ns < fc_bg_scan_ns * fc_bg_pace)
    return true;
  size_t total = fc_young_n + (major ? fc_old_n : 0);
  if (total == 0 || total > UINT32_MAX / 2)
    return false;
  if (!fc_buf_reserve(FC_BUF_CAND, total * sizeof(fc_obj_t)) ||
      !fc_buf_reserve(FC_BUF_EXTENTS, total * sizeof(fc_extent_t)) ||
      !fc_buf_reserve(FC_BUF_RANGES, total * 2 * sizeof(fc_range_t)) ||
      !fc_buf_reserve(FC_BUF_SORT, total * 2 * sizeof(fc_range_t)) ||
      !fc_buf_reserve(FC_BUF_BG_STACKS,
                      total * fc_bg_n * sizeof(uint32_t)) ||
      !fc_buf_reserve(FC_BUF_BG_SHARED, total * 2 * sizeof(uint32_t)) ||
      !fc_buf_reserve(FC_BUF_OLD, (fc_old_n + total) * sizeof(fc_obj_t)) ||
      !fc_buf_reserve(FC_BUF_PENDING, total * sizeof(fc_obj_t)) ||
      !fc_buf_reserve(FC_BUF_MAPS, (size_t)8 << 20) ||
      !fc_buf_reserve(FC_BUF_FILTER, ((size_t)1 << FC_FILTER_BITS) / 8u) ||
      !fc_buf_reserve(FC_BUF_JOBS, FC_BG_PIECES * 2u * sizeof(fc_bg_piece_t)))
    return false;
  fc_buf_t swap = fc_bufs[FC_BUF_SNAPSHOT];
  fc_bufs[FC_BUF_SNAPSHOT] = fc_bufs[FC_BUF_YOUNG];
  fc_bufs[FC_BUF_YOUNG] = swap;
  fc_bg_young_n = fc_young_n;
  fc_bg_snapshot_bytes = fc_young_bytes;
  fc_bg_total = total;
  fc_bg_major = major;
  fc_young_n = 0;
  fc_young_bytes = 0;
  memset(&fc_bg_ctx, 0, sizeof(fc_bg_ctx));
  fc_bg_ctx.cand = (fc_obj_t *)fc_bufs[FC_BUF_CAND].data;
  fc_bg_ctx.cand_n = total;
  fc_bg_ctx.ranges = (fc_range_t *)fc_bufs[FC_BUF_RANGES].data;
  fc_bg_ctx.extents = (fc_extent_t *)fc_bufs[FC_BUF_EXTENTS].data;
  /*
   * This thread's stack is read at the final stop, whole; what it holds in
   * between only comes and goes.
   */
  fc_bg_excludes(fc_stack_low, fc_stack_high);
  atomic_store_explicit(&fc_hold, true, memory_order_seq_cst);
  fc_team_run(fc_bg_job_extents, (total + FC_BG_CHUNK - 1u) / FC_BG_CHUNK);
  fc_fault_guard_install();
  fc_bg_t0 = t0;
  atomic_store_explicit(&fc_bg_phase, FC_BG_SCAN, memory_order_release);
  fc_lead_post(1);
  fc_bg_begin_ns = fc_now_ns() - t0;
  return true;
}

/*
 * The short stop. False when the other threads could not be stopped.
 */
static bool fc_bg_stop_and_finish(uintptr_t stack_mark) {
  uint64_t t0 = fc_now_ns(), t1 = t0, t2 = t0, t3 = t0;
  size_t early = 0, late = 0, pages = 0;
  if (fc_bg_ok) {
    if (!fc_stop_world()) {
      if (++fc_bg_stop_failures < 3)
        return false;
      fc_bg_ok = false; /* give up on this cycle: keep everything */
    } else {
      t1 = fc_now_ns();
      for (unsigned i = 0; i < fc_bg_n; ++i)
        early += fc_bg_helpers[i].c.marked;
      uintptr_t low = fc_stack_low && fc_stack_low < stack_mark
                          ? fc_stack_low
                          : stack_mark - ((size_t)256 << 10);
      fc_bg_excludes(low, stack_mark);
      fc_bg_final = true;
      fc_bg_reset_helpers();
      for (unsigned i = 0; i < fc_bg_n; ++i)
        fc_bg_helpers[i].c.rescan = true;
      size_t n = fc_bg_cut_jobs(FC_PIECE_TRACKED | FC_PIECE_OTHER);
      /*
       * This thread's live frames, written lately or not.
       */
      if (fc_stack_high > stack_mark) {
        fc_bg_piece_t *out = (fc_bg_piece_t *)fc_bufs[FC_BUF_JOBS].data;
        out[n].from = stack_mark & ~(uintptr_t)4095u;
        out[n].to = fc_stack_high;
        out[n++].what = FC_PIECE_PRESENT;
      }
      fc_team_run(fc_bg_job_piece, n);
      t2 = fc_now_ns();
      fc_bg_ok = !fc_bg_failed();
      if (fc_bg_ok) {
        fc_bg_drain();
        fc_team_run(fc_bg_job_verify,
                    (fc_bg_total + FC_BG_CHUNK - 1u) / FC_BG_CHUNK);
      }
      for (unsigned i = 0; i < fc_bg_n; ++i) {
        late += fc_bg_helpers[i].c.marked;
        pages += fc_bg_helpers[i].pages;
      }
      t3 = fc_now_ns();
      fc_weak_open();
      fc_start_world();
    }
  }
  fc_bg_stop_failures = 0;
  fc_fault_guard_remove();
  atomic_store_explicit(&fc_bg_phase, FC_BG_FINISH, memory_order_release);
  fc_lead_post(2);
  fc_bg_pause_ns = fc_now_ns() - t0;
  if (fc_trace_level > 0) {
    fprintf(stderr,
            "[heap-collect] background %s candidates=%zu marked=%zu+%zu "
            "scanned=%d begin %.2f ms, stop %.2f ms (park %.2f read %.2f "
            "mark %.2f; %zu pages), beside the program %.2f ms\n",
            fc_bg_major ? "major" : "minor", fc_bg_total, early, late,
            (int)fc_bg_ok, (double)fc_bg_begin_ns / 1e6,
            (double)fc_bg_pause_ns / 1e6, (double)(t1 - t0) / 1e6,
            (double)(t2 - t1) / 1e6, (double)(t3 - t2) / 1e6, pages,
            (double)fc_bg_scan_ns / 1e6);
    if (fc_trace_level >= 2) {
      size_t tp = 0, op = 0, pp = 0;
      uint64_t tn = 0, on = 0, pn = 0, kn = 0;
      for (unsigned i = 0; i < fc_bg_n; ++i) {
        tp += fc_bg_helpers[i].t_pages;
        op += fc_bg_helpers[i].o_pages;
        pp += fc_bg_helpers[i].p_pages;
        tn += fc_bg_helpers[i].t_ns;
        on += fc_bg_helpers[i].o_ns;
        pn += fc_bg_helpers[i].p_ns;
        kn += fc_bg_helpers[i].kernel_ns;
      }
      fprintf(stderr,
              "[heap-collect]   detail n=%u tracked=%zu(%.2fms) other=%zu(%.2fms) "
              "present=%zu(%.2fms) kernel_sum=%.2fms\n",
              fc_bg_n, tp, (double)tn / 1e6, op, (double)on / 1e6, pp,
              (double)pn / 1e6, (double)kn / 1e6);
      if (fc_trace_level >= 3) {
        for (unsigned i = 0; i < fc_bg_n; ++i)
          for (size_t k = 0; k < fc_bg_helpers[i].top_n; ++k)
            fprintf(stderr, "[heap-collect]   span kind=%u 0x%lx-0x%lx (%zu p)\n",
                    fc_bg_helpers[i].top_k[k],
                    (unsigned long)fc_bg_helpers[i].top_s[k],
                    (unsigned long)fc_bg_helpers[i].top_e[k],
                    (fc_bg_helpers[i].top_e[k] - fc_bg_helpers[i].top_s[k]) >> 12);
      }
    }
  }
  return true;
}

static void fc_bg_adopt(void) {
  fc_hold_end();
  fc_old_n = fc_bg_kept;
  fc_pending_n = fc_bg_condemned;
  fc_pending_pos = 0;
  fc_promoted_bytes =
      fc_bg_major ? 0 : fc_promoted_bytes + fc_bg_survivor_bytes;
  if (fc_bg_major)
    fc_old_after_major = fc_old_n;
  fc_stat_freed_objects += fc_bg_condemned;
  fc_stat_freed_bytes += fc_bg_freed_bytes;
  ++fc_stat_collections;
  if (fc_bg_major)
    ++fc_stat_major;
  fc_kernel_ns = fc_bg_pause_ns;
  fc_last_end_ns = fc_now_ns();
  fc_stat_last_ns =
      fc_bg_pause_ns > fc_bg_begin_ns ? fc_bg_pause_ns : fc_bg_begin_ns;
  if (fc_stat_last_ns > fc_stat_max_ns)
    fc_stat_max_ns = fc_stat_last_ns;
  atomic_store_explicit(&fc_bg_phase, FC_BG_IDLE, memory_order_release);
}

/*
 * Moves a running cycle along; with `wait`, to its end. True once idle.
 */
static bool fc_bg_step(bool wait, uintptr_t stack_mark) {
  if (getpid() != fc_bg_pid) {
    /*
     * Forked during a cycle: the child stops collecting.
     */
    fc_state = -1;
    fc_hold_end();
    return false;
  }
  for (;;) {
    int phase = atomic_load_explicit(&fc_bg_phase, memory_order_acquire);
    if (phase == FC_BG_IDLE)
      return true;
    if (phase == FC_BG_SCANNED) {
      fc_in_collect = 1;
      bool ok = fc_bg_stop_and_finish(stack_mark);
      fc_in_collect = 0;
      if (!wait || !ok) {
        if (!wait)
          return false;
      }
      continue;
    }
    if (phase == FC_BG_FINISHED) {
      fc_bg_adopt();
      return true;
    }
    if (!wait)
      return false;
    sched_yield();
  }
}

#else
static bool fc_bg_begin(bool major) {
  (void)major;
  return false;
}
static bool fc_bg_step(bool wait, uintptr_t stack_mark) {
  (void)wait;
  (void)stack_mark;
  return true;
}
#endif

static bool fc_env_truthy(const char *s) {
  if (!s || !*s)
    return false;
  return strcmp(s, "1") == 0 || strcmp(s, "on") == 0 ||
         strcmp(s, "true") == 0 || strcmp(s, "yes") == 0 ||
         strcmp(s, "experimental") == 0;
}

static bool fc_env_falsey(const char *s) {
  if (!s || !*s)
    return false;
  return strcmp(s, "0") == 0 || strcmp(s, "off") == 0 ||
         strcmp(s, "false") == 0 || strcmp(s, "no") == 0;
}

/*
 * Set by mode 4: the program itself asked for collection (see below).
 */
static bool fc_requested;

static bool fc_start(void) {
  /*
   * The frame collector is an opt-in experimental feature and stays off by
   * default across the language (no userfaultfd faults, no tracking overhead,
   * no stop-the-world pauses). Enable explicitly with NYTRIX_HEAP_COLLECT=1,
   * NYTRIX_GC=1 (-gc / --heap=gc), NYTRIX_HEAP_COLLECT_TRACE!=0, or
   * NYTRIX_HEAP_SITES=<path>.
   */
  const char *hc = getenv("NYTRIX_HEAP_COLLECT");
  const char *gc = getenv("NYTRIX_GC");
  const char *trace = getenv("NYTRIX_HEAP_COLLECT_TRACE");
  const char *sites = getenv("NYTRIX_HEAP_SITES");
  bool trace_on = trace && *trace && strcmp(trace, "0") != 0;
  bool sites_on = sites && *sites;
  bool opt_in = !fc_env_falsey(hc) &&
                (fc_requested || fc_env_truthy(hc) || fc_env_truthy(gc) ||
                 trace_on || sites_on);
  if (!opt_in) {
    fc_state = -1;
    return false;
  }
  fc_trace_level = trace ? atoi(trace) : 0;
  const char *minor = getenv("NYTRIX_HEAP_COLLECT_BYTES");
  if (minor && atoll(minor) > 0)
    fc_minor_threshold = (size_t)atoll(minor), fc_minor_fixed = true;
  const char *major = getenv("NYTRIX_HEAP_COLLECT_MAJOR_BYTES");
  if (major && atoll(major) > 0)
    fc_major_threshold = (size_t)atoll(major);
  /*
   * The runtime's address oracle remembers pages it has seen allocations
   * on. Keep freed memory mapped so those answers stay true.
   *
   * Finding written pages costs the kernel time for every resident page of
   * the process. A program started in-process by the JIT shares it with the
   * compiler, whose freed memory is still resident: hand that back first.
   */
  malloc_trim(0);
  mallopt(M_TRIM_THRESHOLD, 1 << 30);
  mallopt(M_MMAP_THRESHOLD, 32 << 20);
  const char *track = getenv("NYTRIX_HEAP_COLLECT_TRACK");
  /*
   * Synchronous userfaultfd tracking cannot prove root coverage: file-backed
   * private mappings, protection failures and replaced VMAs can escape its
   * ring, and kernel writes to protected memory can fail in user-mode-only
   * fault handling (including futex/TLS operations). Do not arm protection
   * in this mode. Keep collecting with the complete legacy root walk,
   * including mappings not tracked by any dirty-page mechanism.
   */
  bool sync_requested = track && strcmp(track, "sync") == 0;
  bool full_scan = sync_requested || (track && strcmp(track, "none") == 0);
  if (sync_requested && fc_trace_level > 0)
    fprintf(stderr,
            "[heap-collect] sync tracking unavailable safely; using full "
            "root scans (no write protection)\n");
  if (!full_scan && !(track && strcmp(track, "soft-dirty") == 0)) {
    (void)fc_uffd_start();
  }
  if (fc_uffd < 0 && !full_scan)
    fc_soft_dirty = fc_probe_soft_dirty() ? 1 : -1;
  else if (fc_uffd < 0)
    fc_soft_dirty = -1;
  if (fc_uffd < 0 && fc_soft_dirty < 0)
    fc_minor_threshold *= 8;
  pthread_attr_t attr;
  if (pthread_getattr_np(pthread_self(), &attr) == 0) {
    void *stack_addr = NULL;
    size_t stack_size = 0;
    if (pthread_attr_getstack(&attr, &stack_addr, &stack_size) == 0) {
      fc_stack_low = (uintptr_t)stack_addr;
      fc_stack_high = (uintptr_t)stack_addr + stack_size;
    }
    pthread_attr_destroy(&attr);
  }
  const char *sites_env = getenv("NYTRIX_HEAP_SITES");
  if (sites_env && *sites_env) {
    fc_sites = (fc_site_t *)calloc(FC_SITE_SLOTS, sizeof(fc_site_t));
    if (fc_sites) {
      fc_sites_path = sites_env;
      atexit(fc_sites_dump);
      fc_site_map = (fc_site_live_t *)calloc((size_t)1 << FC_SITE_MAP_BITS,
                                             sizeof(fc_site_live_t));
      const char *nc = getenv("NYTRIX_HEAP_SITES_NOCOLLECT");
      fc_sites_nocollect = nc && *nc && strcmp(nc, "0") != 0;
    }
  }
  fc_state = 1;
  atomic_store_explicit(&g_rt_fc_active, 1, memory_order_release);
  g_rt_fc_tracking = 1;
  return true;
}

/*
 * mode 0: frame boundary; starts recording on the first call and collects
 *         when enough young objects have accumulated.
 * mode 1: collect young objects now.  mode 2: full collection now.
 * mode 4: start recording although the environment did not ask for it (a long
 *         session under memory pressure); NYTRIX_HEAP_COLLECT=0 still wins.
 *         Objects made before this call are never collected. 1 when active.
 * mode 3: start a full collection in the background now (a loading screen:
 *         the work then runs beside the program instead of stopping it);
 *         a full collection now when the background path is unavailable.
 * mode 10..15: statistics (collections, full collections, objects freed,
 *         bytes freed, last pause in microseconds, recorded old objects).
 * Returns the bytes freed by this call, or the statistic.
 */
int64_t rt_heap_collect_raw(int64_t mode) {
  switch (mode) {
  case 10:
    return (int64_t)fc_stat_collections;
  case 11:
    return (int64_t)fc_stat_major;
  case 12:
    return (int64_t)fc_stat_freed_objects;
  case 13:
    return (int64_t)fc_stat_freed_bytes;
  case 14:
    return (int64_t)(fc_stat_last_ns / 1000u);
  case 15:
    return (int64_t)fc_old_n;
  case 16:
    return (int64_t)(fc_stat_max_ns / 1000u);
  case 17: /* managed bytes allocated since the last collection */
    return (int64_t)fc_young_bytes;
  case 18: /* managed bytes that survived and are not yet swept by a full pass */
    return (int64_t)fc_promoted_bytes;
  case 19: /* managed-heap high-water mark (young + promoted), bytes */
    return (int64_t)fc_live_high_water;
  case 20: { /* resident set size now, KiB (Linux; 0 elsewhere) */
    long pages = 0, rss = 0;
    FILE *f = fopen("/proc/self/statm", "r");
    if (!f)
      return 0;
    if (fscanf(f, "%ld %ld", &pages, &rss) != 2)
      rss = 0;
    fclose(f);
    return (int64_t)(rss * (sysconf(_SC_PAGESIZE) / 1024));
  }
  case 25: { /* shared resident KiB (file-backed and shmem pages, such as
                driver-mapped GPU buffers); part of case 20 */
    long pages = 0, rss = 0, shared = 0;
    FILE *f = fopen("/proc/self/statm", "r");
    if (!f)
      return 0;
    if (fscanf(f, "%ld %ld %ld", &pages, &rss, &shared) != 3)
      shared = 0;
    fclose(f);
    return (int64_t)(shared * (sysconf(_SC_PAGESIZE) / 1024));
  }
  case 21: /* 1 when the frame collector is active, 0 when disabled/unstarted */
    return fc_state > 0 ? 1 : 0;
  case 22: /* managed allocations tracked since start (objects) */
    return (int64_t)fc_stat_track_n;
  case 23: /* managed allocations tracked since start (bytes) */
    return (int64_t)fc_stat_track_bytes;
  case 24: /* write the NYTRIX_HEAP_SITES table now; 1 when written */
    fc_sites_dump();
    return fc_sites ? 1 : 0;
  case 4:
    if (fc_state <= 0) {
      fc_requested = true;
      (void)fc_start();
    }
    return fc_state > 0 ? 1 : 0;
  default:
    break;
  }
  if (mode < 0 || mode > 3 || fc_state < 0)
    return 0;
  if (fc_state == 0) {
    (void)fc_start();
    return 0;
  }
  if (!g_rt_fc_tracking || fc_in_collect)
    return 0; /* only the recording thread collects */
  /*
   * A background cycle already runs: frame calls finish it.
   */
  if (mode == 3 && fc_bg_phase != FC_BG_IDLE)
    return 0;
  if (fc_bg_phase != FC_BG_IDLE) {
    ucontext_t bg_regs;
    getcontext(&bg_regs);
    if (!fc_bg_step(mode != 0 || fc_young_bytes >= fc_young_limit,
                    (uintptr_t)&bg_regs) ||
        mode == 0)
      return 0;
  }
  /*
   * rt_exit uses _exit (no atexit): keep the site table current on disk.
   */
  if (__builtin_expect(fc_sites != NULL, 0) && mode == 0 &&
      (++fc_sites_frames & 255u) == 0)
    fc_sites_dump();
  /*
   * Keep tracking but never collect: live sites = collector-off leaks.
   */
  if (__builtin_expect(fc_sites_nocollect, 0) && mode == 0)
    return 0;
  /*
   * What the last collection found unreachable is freed a slice per frame.
   * Until that is done its memory still holds old references, so the next
   * collection waits for it.
   *
   * The slice grows with what was allocated meanwhile: a burst of garbage
   * must not outrun the sweep and make the next collection a large one.
   */
  uint64_t slice = UINT64_C(700000) + (uint64_t)fc_young_n * 12u;
  if (slice > UINT64_C(4000000))
    slice = UINT64_C(4000000);
  if (!fc_sweep(mode == 0 ? slice : 0))
    return 0;
  /*
   * A full collection when enough has been promoted, by bytes or by count:
   * objects that outlive one collection and die later are found only there.
   */
  bool major = mode >= 2 || fc_promoted_bytes >= fc_major_threshold ||
               fc_old_n >= fc_old_after_major * 2 + 8192;
  /*
   * A collection reads written pages, and a large program writes many of
   * them whatever it allocates. Let the young part grow with the old one
   * (48 bytes an object, the size of a short list), so a small program
   * stays small and a large one collects less often.
   */
  size_t minor = fc_minor_threshold;
  if (!fc_minor_fixed && fc_old_n * 48u > minor) {
    minor = fc_old_n * 48u;
    if (minor > (size_t)48 << 20)
      minor = (size_t)48 << 20;
  }
  if (mode == 0 && !major && fc_young_bytes < minor)
    return 0;
  /*
   * Asking the kernel which pages were written costs time for every
   * resident page of the process, whatever the amount of garbage: well
   * under a millisecond in a standalone program, tens of milliseconds next
   * to the JIT compiler's heap. Space collections out so that this fixed
   * part takes at most a fortieth of the time, unless young objects pile up
   * past the limit. (The rest of a collection grows with the young objects
   * themselves, so pacing on it would only make each collection larger.)
   */
  if (mode == 0 && fc_young_bytes < fc_young_limit && fc_bg_pace &&
      fc_now_ns() - fc_last_end_ns < fc_kernel_ns * 40u)
    return 0;
  if ((mode == 0 || mode == 3) && fc_bg_begin(major))
    return 0;
  if (fc_bg_carry_n || fc_bg_carry_lost) {
    /*
     * This collection does not read those pages; a full one does.
     */
    major = true;
    fc_bg_carry_n = 0;
    fc_bg_carry_lost = false;
  }
  /*
   * Spill callee-saved registers: a reference may live only there.
   */
  ucontext_t regs;
  getcontext(&regs);
  fc_in_collect = 1;
  int64_t freed = fc_collect(major, (uintptr_t)&regs);
  fc_in_collect = 0;
  if (mode != 0)
    (void)fc_sweep(0);
  return freed;
}

#else

void rt_fc_track_slow(uintptr_t ptr, uint32_t kind, size_t bytes) {
  (void)ptr;
  (void)kind;
  (void)bytes;
}
void rt_fc_site_note_free(uintptr_t key) { (void)key; }
void rt_fc_thread_enter(void) {}
void rt_fc_thread_exit(void) {}
void *rt_fc_block_alloc(size_t bytes) {
  (void)bytes;
  return NULL;
}
void rt_fc_block_free(void *ptr, size_t bytes) {
  (void)bytes;
  rt_oracle_free(ptr);
}
bool rt_fc_hold_aligned(void *base) {
  (void)base;
  return false;
}
bool rt_fc_pool_owns(const void *ptr) {
  (void)ptr;
  return false;
}
#if defined(__linux__) && defined(__GNUC__)
void rt_fc_register_cache_reporter(void (*report)(void (*add)(uintptr_t,
                                                              uintptr_t))) {
  (void)report;
}
#endif
int64_t rt_heap_collect_raw(int64_t mode) {
  (void)mode;
  return 0;
}

#endif

int64_t rt_heap_collect(int64_t mode) {
  return rt_tag_v(rt_heap_collect_raw(rt_any_to_i64(mode)));
}
