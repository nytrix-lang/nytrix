/*
 * Garbage collector: nursery/tenured generational GC with configurable
 * heap sizes, large-object handling, and optional validation passes.
 */
#include "code/backend/runtime/gc.h"
#include "base/common.h"
#include "code/backend/runtime/shared.h"

#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#include <windows.h>
#endif
#ifndef _WIN32
#include <sched.h>
#endif

nyGcState_t gNyGc = {0};
atomic_uint_fast64_t g_ny_gc_alloc_count = 0;
#define NYGC_TEMP_ROOT_MAX 256
static _Thread_local int64_t *gNyGcTempRoots[NYGC_TEMP_ROOT_MAX];
static _Thread_local size_t gNyGcTempRootCount;
static _Thread_local unsigned gNyGcPauseDepth;
static _Thread_local uint64_t gNyGcPauseStartNs;

static uint64_t nyGcNowNs(void) {
#ifdef _WIN32
  LARGE_INTEGER freq, counter;
  if (!QueryPerformanceFrequency(&freq) || !QueryPerformanceCounter(&counter) ||
      freq.QuadPart <= 0)
    return 0;
  uint64_t sec = (uint64_t)counter.QuadPart / (uint64_t)freq.QuadPart;
  uint64_t rem = (uint64_t)counter.QuadPart % (uint64_t)freq.QuadPart;
  return sec * UINT64_C(1000000000) +
         (rem * UINT64_C(1000000000)) / (uint64_t)freq.QuadPart;
#else
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
    return 0;
  return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
#endif
}

static void nyGcPauseBegin(void) {
  if (gNyGcPauseDepth++ == 0)
    gNyGcPauseStartNs = nyGcNowNs();
}

static void nyGcPauseEnd(void) {
  if (gNyGcPauseDepth == 0 || --gNyGcPauseDepth != 0)
    return;
  uint64_t end = nyGcNowNs();
  double ms = end >= gNyGcPauseStartNs
                  ? (double)(end - gNyGcPauseStartNs) / 1000000.0
                  : 0.0;
  gNyGc.stats.last_pause_ms = ms;
  gNyGc.stats.total_pause_ms += ms;
}

/*
 * Finalizer hash table
 */
typedef struct nyGcFinalizerEntry {
  int64_t obj;
  void (*fn)(int64_t);
} nyGcFinalizerEntry_t;

static nyGcFinalizerEntry_t *g_finalizer_table = NULL;
static size_t g_finalizer_count = 0;
static size_t g_finalizer_cap = 0;
static void nyGcFatal(const char *what);

static void nyGcFinalizerSet(int64_t obj, void (*fn)(int64_t)) {
  if (!g_finalizer_cap ||
      g_finalizer_count >= g_finalizer_cap - g_finalizer_cap / 3) {
    if (g_finalizer_cap > SIZE_MAX / 2)
      nyGcFatal("finalizer table capacity overflow");
    size_t new_cap = g_finalizer_cap ? g_finalizer_cap * 2 : 256;
    if (new_cap > SIZE_MAX / sizeof(nyGcFinalizerEntry_t))
      nyGcFatal("finalizer table capacity overflow");
    nyGcFinalizerEntry_t *new_table =
        calloc(new_cap, sizeof(nyGcFinalizerEntry_t));
    if (!new_table)
      nyGcFatal("finalizer table allocation failed");
    for (size_t i = 0; i < g_finalizer_cap; i++) {
      if (g_finalizer_table[i].obj) {
        size_t idx = (size_t)g_finalizer_table[i].obj % new_cap;
        while (new_table[idx].obj)
          idx = (idx + 1) % new_cap;
        new_table[idx] = g_finalizer_table[i];
      }
    }
    free(g_finalizer_table);
    g_finalizer_table = new_table;
    g_finalizer_cap = new_cap;
  }
  size_t idx = (size_t)obj % g_finalizer_cap;
  while (g_finalizer_table[idx].obj && g_finalizer_table[idx].obj != obj)
    idx = (idx + 1) % g_finalizer_cap;
  if (!g_finalizer_table[idx].obj)
    g_finalizer_count++;
  g_finalizer_table[idx].obj = obj;
  g_finalizer_table[idx].fn = fn;
}

static void nyGcFinalizerRemove(int64_t obj) {
  if (!g_finalizer_table || !g_finalizer_cap)
    return;
  size_t idx = (size_t)obj % g_finalizer_cap;
  while (g_finalizer_table[idx].obj) {
    if (g_finalizer_table[idx].obj == obj) {
      g_finalizer_table[idx].obj = 0;
      g_finalizer_table[idx].fn = NULL;
      g_finalizer_count--;
      size_t j = idx;
      while (1) {
        j = (j + 1) % g_finalizer_cap;
        if (!g_finalizer_table[j].obj)
          break;
        size_t k = (size_t)g_finalizer_table[j].obj % g_finalizer_cap;
        if (idx <= j ? (k <= idx || k > j) : (k <= idx && k > j)) {
          g_finalizer_table[idx] = g_finalizer_table[j];
          g_finalizer_table[j].obj = 0;
          g_finalizer_table[j].fn = NULL;
          idx = j;
        }
      }
      return;
    }
    idx = (idx + 1) % g_finalizer_cap;
  }
}

/*
 * Sorted interval index for large objects — enables O(log n) lookup instead of
 * O(n) linked list walk in nyGcHeaderForObject and nyGcWriteBarrier.
 */
typedef struct nyGcLargeInterval {
  uint8_t *start;
  uint8_t *end;
  nyGcLargeObject_t *node;
} nyGcLargeInterval_t;

static nyGcLargeInterval_t *g_large_index = NULL;
static size_t g_large_index_count = 0;
static size_t g_large_index_cap = 0;
static bool g_large_index_dirty = false;

static void nyGcLargeIndexMarkDirty(void) { g_large_index_dirty = true; }

static int gc_large_interval_cmp(const void *a, const void *b) {
  const nyGcLargeInterval_t *ia = (const nyGcLargeInterval_t *)a;
  const nyGcLargeInterval_t *ib = (const nyGcLargeInterval_t *)b;
  if (ia->start < ib->start)
    return -1;
  if (ia->start > ib->start)
    return 1;
  return 0;
}

/*
 * Rebuild the sorted large-object index from the linked list.
 * Called lazily before lookups when dirty.
 */
static void nyGcLargeIndexRebuild(void) {
  size_t count = gNyGc.large_count;
  if (count > g_large_index_cap) {
    size_t next = g_large_index_cap ? g_large_index_cap : 64;
    while (next < count) {
      if (next > SIZE_MAX / 2)
        return;
      next *= 2;
    }
    if (next > SIZE_MAX / sizeof(nyGcLargeInterval_t))
      return;
    nyGcLargeInterval_t *grown =
        (nyGcLargeInterval_t *)malloc(next * sizeof(nyGcLargeInterval_t));
    if (!grown)
      return;
    free(g_large_index);
    g_large_index = grown;
    g_large_index_cap = next;
  }
  size_t i = 0;
  for (nyGcLargeObject_t *n = gNyGc.large_objects; n && i < count;
       n = n->next, ++i) {
    g_large_index[i].start = (uint8_t *)n->header;
    g_large_index[i].end = (uint8_t *)n->header + n->total_size;
    g_large_index[i].node = n;
  }
  g_large_index_count = i;
  if (i > 1)
    qsort(g_large_index, i, sizeof(nyGcLargeInterval_t), gc_large_interval_cmp);
  g_large_index_dirty = false;
}

/*
 * Binary search: find which large object (if any) contains addr.
 */
static nyGcLargeObject_t *nyGcLargeIndexFind(uint8_t *addr) {
  if (g_large_index_dirty) {
    nyGcLargeIndexRebuild();
    if (g_large_index_dirty) {
      uintptr_t address = (uintptr_t)addr;
      for (nyGcLargeObject_t *n = gNyGc.large_objects; n; n = n->next) {
        uintptr_t start = (uintptr_t)n->header;
        if (address >= start && address - start < n->total_size)
          return n;
      }
      return NULL;
    }
  }
  if (!g_large_index || g_large_index_count == 0)
    return NULL;
  /*
   * Find the last interval where start <= addr
   */
  size_t lo = 0, hi = g_large_index_count;
  while (lo < hi) {
    size_t mid = lo + (hi - lo) / 2;
    if (g_large_index[mid].start <= addr)
      lo = mid + 1;
    else
      hi = mid;
  }
  if (lo == 0)
    return NULL;
  --lo;
  if (addr >= g_large_index[lo].end)
    return NULL;
  return g_large_index[lo].node;
}

typedef struct nyGcForward {
  int64_t from;
  int64_t to;
} nyGcForward_t;

typedef struct nyGcForwardMap {
  nyGcForward_t *data;
  size_t count;
  size_t cap;
} nyGcForwardMap_t;

static int gc_forward_cmp(const void *a, const void *b) {
  int64_t fa = ((const nyGcForward_t *)a)->from;
  int64_t fb = ((const nyGcForward_t *)b)->from;
  return (fa > fb) - (fa < fb);
}

static void nyGcForwardSort(nyGcForwardMap_t *map) {
  if (map && map->count > 1)
    qsort(map->data, map->count, sizeof(*map->data), gc_forward_cmp);
}

static atomic_flag gNyGcLock = ATOMIC_FLAG_INIT;
/*
 * Protected by gNyGcLock; callbacks may allocate but cannot compact the heap.
 */
static bool gNyGcFinalizing;

static void nyGcMinorCollectUnlocked(void);
static void nyGcMajorCollectUnlocked(void);
static void nyGcMark_from_roots(void);
static void nyGcPromoteSurvivors(void);
static void nyGcSweepTenured(void);
static void nyGcSweepLargeUnlocked(void);
static void nyGcClearLargeMarksUnlocked(void);
static void nyGcAddRememberedUnlocked(int64_t *slot);
static void nyGcMarkUnlocked(int64_t obj);
static void nyGcRebuildRememberedUnlocked(void);
static void nyGcValidateUnlocked(const char *phase);

static void nyGcLock(void) {
  unsigned int spins = 0;
  while (atomic_flag_test_and_set_explicit(&gNyGcLock, memory_order_acquire)) {
#if defined(__x86_64__) || defined(__i386__)
    unsigned int pauses = spins < 10 ? (1u << spins) : 1024u;
    for (unsigned int i = 0; i < pauses; ++i)
      __builtin_ia32_pause();
#elif defined(__aarch64__)
    unsigned int yields = spins < 10 ? (1u << spins) : 1024u;
    for (unsigned int i = 0; i < yields; ++i)
      __asm__ __volatile__("yield");
#elif defined(_WIN32)
    Sleep(0);
#else
    sched_yield();
#endif
    if (spins < 10)
      ++spins;
  }
}

static void nyGcUnlock(void) {
  atomic_flag_clear_explicit(&gNyGcLock, memory_order_release);
}

/*
 * Unrecoverable GC failure (allocation failure or a terminal invariant).
 *
 * Deliberately NOT routed through rt_panic: rt_panic builds its message with
 * rt_alloc_string, which allocates via this same GC (risking recursion while
 * already out of memory), and it longjmps to the nearest panic handler — which
 * could unwind out of the collector while gNyGcLock is still held and the heap
 * is mid-compaction. These conditions are terminal, so abort() yields a core
 * dump for post-mortem analysis. The separate abort() sites in the
 * NYTRIX_GC_VALIDATE path and the tenured-full guard stay as-is: those signal
 * heap corruption, not OOM, and abort() is the correct response there too.
 */
static void nyGcFatal(const char *what) {
  fprintf(stderr, "GC fatal: %s\n", what);
  abort();
}

static uint8_t *nyGcObjPtr(nyGcHeader_t *header) {
  return (uint8_t *)header + NYGC_OBJECT_DATA_OFFSET;
}

static bool nyGcHeaderCandidateValid(nyGcHeader_t *header, uint8_t *used_end) {
  if (!header || !used_end)
    return false;
  if ((uint8_t *)header + NYGC_OBJECT_DATA_OFFSET > used_end)
    return false;
  uint8_t *obj = nyGcObjPtr(header);
  uint8_t *prefix = obj - NYGC_RUNTIME_PREFIX_SIZE;
  if (*(uint64_t *)prefix != NY_MAGIC1)
    return false;
  uint64_t size_slot = *(uint64_t *)(prefix + 8);
  if (header->size > (size_t)-1 - 15u)
    return false;
  size_t body = nyGcBodySize(header->size);
  size_t total = NYGC_OBJECT_DATA_OFFSET + body;
  if (total < NYGC_OBJECT_DATA_OFFSET || (uint8_t *)header + total > used_end)
    return false;
  return (size_slot >> 1) >= header->size;
}

static bool nyGcHeaderInSpace(int64_t obj, uint8_t *start, uint8_t *used_end,
                              nyGcHeader_t **out) {
  if (!start || !used_end)
    return false;
  uint8_t *p = (uint8_t *)(uintptr_t)obj;
  if (p < start + NYGC_OBJECT_DATA_OFFSET ||
      p >= used_end + NYGC_OBJECT_DATA_OFFSET)
    return false;
  nyGcHeader_t *header = nyGcHeaderFromObject(obj);
  if ((uint8_t *)header < start || (uint8_t *)header >= used_end ||
      !nyGcHeaderCandidateValid(header, used_end))
    return false;
  if (out)
    *out = header;
  return true;
}

static bool nyGcHeaderForObject(int64_t obj, nyGcHeader_t **out) {
  if (!obj || !is_ptr(obj) || !gNyGc.initialized)
    return false;
  if (nyGcHeaderInSpace(obj, gNyGc.nursery_start, gNyGc.nursery_ptr, out))
    return true;
  if (nyGcHeaderInSpace(obj, gNyGc.tenured_start, gNyGc.tenured_free, out))
    return true;
  /*
   * Use sorted index for large objects — O(log n) instead of O(n) walk.
   */
  uint8_t *p = (uint8_t *)(uintptr_t)obj;
  nyGcLargeObject_t *large = nyGcLargeIndexFind(p);
  if (large && large->header) {
    uint8_t *obj_ptr = nyGcObjPtr(large->header);
    if (p == obj_ptr &&
        nyGcHeaderCandidateValid(large->header, (uint8_t *)large->header +
                                                    large->total_size)) {
      if (out)
        *out = large->header;
      return true;
    }
  }
  return false;
}

_Atomic int g_rt_gc_heap_used = 0;

__attribute__((noinline)) bool rt_gc_owns_pointer(uintptr_t value) {
  /*
   * No object yet: nothing to look up, and no lock to take on every
   * is_heap_ptr of a program that never uses this heap.
   */
  if (!value || !gNyGc.initialized ||
      !atomic_load_explicit(&g_rt_gc_heap_used, memory_order_acquire))
    return false;
  nyGcLock();
  bool found = nyGcHeaderForObject((int64_t)value, NULL);
  nyGcUnlock();
  return found;
}

static void nyGcInitObject(nyGcHeader_t *header, size_t size, uint32_t flags,
                           uint32_t age) {
  size_t total = nyGcAllocSize(size);
  if (!atomic_load_explicit(&g_rt_gc_heap_used, memory_order_relaxed))
    atomic_store_explicit(&g_rt_gc_heap_used, 1, memory_order_release);
  memset(header, 0, total);
  header->flags = flags;
  header->age = age;
  header->size = size;

  uint8_t *obj = nyGcObjPtr(header);
  uint8_t *prefix = obj - NYGC_RUNTIME_PREFIX_SIZE;
  *(uint64_t *)prefix = NY_MAGIC1;
  *(uint64_t *)(prefix + 8) = ((uint64_t)nyGcBodySize(size) << 1) | 1u;
}
static bool nyGcFits(uint8_t *cursor, uint8_t *limit, size_t total) {
  return cursor <= limit && total <= (size_t)(limit - cursor);
}

static int64_t nyGcAllocFastUnlocked(size_t size) {
  size_t total = nyGcAllocSize(size);
  if (total == 0)
    return 0;
  if (!nyGcFits(gNyGc.nursery_ptr, gNyGc.nursery_limit, total))
    return 0;
  nyGcHeader_t *header = (nyGcHeader_t *)gNyGc.nursery_ptr;
  nyGcInitObject(header, size, 0, 0);
  gNyGc.nursery_ptr += total;
  gNyGc.stats.nursery_allocated += total;
  return (int64_t)(uintptr_t)nyGcObjPtr(header);
}

static int64_t nyGcAllocTenuredUnlocked(size_t size) {
  size_t total = nyGcAllocSize(size);
  if (total == 0)
    return 0;
  if (!nyGcFits(gNyGc.tenured_free, gNyGc.tenured_limit, total))
    return 0;
  nyGcHeader_t *header = (nyGcHeader_t *)gNyGc.tenured_free;
  nyGcInitObject(header, size, NYGC_TENURED, NYGC_PROMOTION_AGE);
  gNyGc.tenured_free += total;
  gNyGc.stats.tenured_allocated += total;
  return (int64_t)(uintptr_t)nyGcObjPtr(header);
}

static int64_t nyGcAllocLargeUnlocked(size_t size) {
  size_t total = nyGcAllocSize(size);
  if (total == 0)
    return 0;
  nyGcLargeObject_t *node = (nyGcLargeObject_t *)malloc(sizeof(*node));
  nyGcHeader_t *header = (nyGcHeader_t *)malloc(total);
  if (!node || !header) {
    free(node);
    free(header);
    return 0;
  }
  nyGcInitObject(header, size, NYGC_TENURED | NYGC_LARGE, NYGC_PROMOTION_AGE);
  node->header = header;
  node->total_size = total;
  node->next = gNyGc.large_objects;
  gNyGc.large_objects = node;
  gNyGc.large_count++;
  nyGcLargeIndexMarkDirty();
  gNyGc.stats.large_allocated += total;
  return (int64_t)(uintptr_t)nyGcObjPtr(header);
}

static bool nyGcForwardPush(nyGcForwardMap_t *map, int64_t from, int64_t to) {
  if (!from || from == to)
    return true;
  if (map->count >= map->cap) {
    if (map->cap > SIZE_MAX / 2)
      return false;
    size_t next = map->cap ? map->cap * 2 : 256;
    if (next > SIZE_MAX / sizeof(*map->data))
      return false;
    nyGcForward_t *data =
        (nyGcForward_t *)realloc(map->data, next * sizeof(*data));
    if (!data)
      return false;
    map->data = data;
    map->cap = next;
  }
  map->data[map->count++] = (nyGcForward_t){from, to};
  return true;
}

static int64_t nyGcForwardFind(const nyGcForwardMap_t *map, int64_t value) {
  if (!map || !map->count || !value)
    return 0;
  nyGcForward_t key = {value, 0};
  nyGcForward_t *found = (nyGcForward_t *)bsearch(
      &key, map->data, map->count, sizeof(*map->data), gc_forward_cmp);
  return found ? found->to : 0;
}

static void nyGcForwardSlot(const nyGcForwardMap_t *map, int64_t *slot) {
  if (!slot || !*slot || !is_ptr(*slot))
    return;
  int64_t next = nyGcForwardFind(map, *slot);
  if (next)
    *slot = next;
}

static int64_t nyGcTaggedToInt(int64_t v) { return is_int(v) ? (v >> 1) : v; }

static void nyGcMarkSlot(int64_t value) {
  if (value && is_ptr(value))
    nyGcMarkUnlocked(value);
}

static void nyGcUpdateObjectRefs(nyGcHeader_t *header,
                                 const nyGcForwardMap_t *map) {
  int64_t obj = (int64_t)(uintptr_t)nyGcObjPtr(header);
  int64_t tag = *(int64_t *)((uint8_t *)(uintptr_t)obj - 8);

  if (tag == TAG_LIST || tag == TAG_TUPLE) {
    int64_t len = nyGcTaggedToInt(*(int64_t *)((uint8_t *)(uintptr_t)obj + 0));
    size_t max_items =
        header->size > 16 ? (header->size - 16) / sizeof(int64_t) : 0;
    if (len < 0)
      len = 0;
    if ((uint64_t)len > max_items)
      len = (int64_t)max_items;
    int64_t *items = (int64_t *)((uint8_t *)(uintptr_t)obj + 16);
    for (int64_t i = 0; i < len; i++)
      nyGcForwardSlot(map, &items[i]);
  } else if (tag == TAG_DICT) {
    if (header->size < 24)
      return;
    int64_t cap = nyGcTaggedToInt(*(int64_t *)((uint8_t *)(uintptr_t)obj + 8));
    int64_t *table_slot = (int64_t *)((uint8_t *)(uintptr_t)obj + 16);
    nyGcForwardSlot(map, table_slot);
    int64_t tbl = *table_slot;
    if (cap < 0)
      cap = 0;
    uint8_t *table = NULL;
    size_t max_slots = 0;
    nyGcHeader_t *table_header = NULL;
    if (nyGcHeaderForObject(tbl, &table_header)) {
      table = (uint8_t *)(uintptr_t)tbl;
      max_slots = table_header->size / 24;
    } else if (header->size > 16) {
      table = (uint8_t *)(uintptr_t)obj + 16;
      max_slots = (header->size - 16) / 24;
    }
    if ((uint64_t)cap > max_slots)
      cap = (int64_t)max_slots;
    for (int64_t i = 0; i < cap; i++) {
      uint8_t *slot = table + (size_t)i * 24;
      int64_t state = *(int64_t *)(slot + 16);
      if (state != 1 && state != rt_tag_v(1))
        continue;
      nyGcForwardSlot(map, (int64_t *)slot);
      nyGcForwardSlot(map, (int64_t *)(slot + 8));
    }
  } else if (tag == TAG_DICT_TBL) {
    size_t max_slots = header->size / 24;
    for (size_t i = 0; i < max_slots; i++) {
      uint8_t *slot = (uint8_t *)(uintptr_t)obj + (size_t)i * 24;
      int64_t state = *(int64_t *)(slot + 16);
      if (state != 1 && state != rt_tag_v(1))
        continue;
      nyGcForwardSlot(map, (int64_t *)slot);
      nyGcForwardSlot(map, (int64_t *)(slot + 8));
    }
  } else if (tag == TAG_OK || tag == TAG_ERR) {
    if (header->size >= 8)
      nyGcForwardSlot(map, (int64_t *)((uint8_t *)(uintptr_t)obj + 0));
    if (header->size >= 16)
      nyGcForwardSlot(map, (int64_t *)((uint8_t *)(uintptr_t)obj + 8));
  } else if (tag == TAG_CLOSURE) {
    if (header->size >= 16)
      nyGcForwardSlot(map, (int64_t *)((uint8_t *)(uintptr_t)obj + 8));
    if (header->size >= 24)
      nyGcForwardSlot(map, (int64_t *)((uint8_t *)(uintptr_t)obj + 16));
  }
}

static void nyGcRelocateWeakTableUnlocked(const nyGcForwardMap_t *map);
static void nyGcPruneWeakTableUnlocked(void);

static void nyGcApplyForwards(const nyGcForwardMap_t *map) {
  /*
   * Object movement changes hash keys; updating entries in place would
   * invalidate their probe chains. Reinsert every surviving registration.
   */
  if (g_finalizer_count) {
    nyGcFinalizerEntry_t *old = g_finalizer_table;
    size_t cap = g_finalizer_cap;
    g_finalizer_table = calloc(cap, sizeof(*g_finalizer_table));
    if (!g_finalizer_table)
      nyGcFatal("finalizer relocation table allocation failed");
    g_finalizer_count = 0;
    for (size_t i = 0; i < cap; ++i) {
      if (!old[i].obj)
        continue;
      nyGcForwardSlot(map, &old[i].obj);
      nyGcFinalizerSet(old[i].obj, old[i].fn);
    }
    free(old);
  }
  nyGcRelocateWeakTableUnlocked(map);
  for (size_t i = 0; i < gNyGc.root_count; i++)
    nyGcForwardSlot(map, gNyGc.roots[i]);
  for (size_t i = 0; i < gNyGc.remembered_count; i++)
    nyGcForwardSlot(map, gNyGc.remembered_set[i]);

  uint8_t *nptr = gNyGc.nursery_start;
  while (nptr < gNyGc.nursery_ptr) {
    nyGcHeader_t *header = (nyGcHeader_t *)nptr;
    nyGcUpdateObjectRefs(header, map);
    nptr += nyGcAllocSize(header->size);
  }

  uint8_t *ptr = gNyGc.tenured_start;
  while (ptr < gNyGc.tenured_free) {
    nyGcHeader_t *header = (nyGcHeader_t *)ptr;
    nyGcUpdateObjectRefs(header, map);
    ptr += nyGcAllocSize(header->size);
  }
  for (nyGcLargeObject_t *large = gNyGc.large_objects; large;
       large = large->next) {
    if (large->header)
      nyGcUpdateObjectRefs(large->header, map);
  }
}

static bool nyGcSlotPointsToNursery(int64_t value) {
  if (!value || !is_ptr(value) || !gNyGc.nursery_start)
    return false;
  uint8_t *p = (uint8_t *)(uintptr_t)value;
  return p >= gNyGc.nursery_start + NYGC_OBJECT_DATA_OFFSET &&
         p < gNyGc.nursery_ptr + NYGC_OBJECT_DATA_OFFSET;
}

static void nyGcRememberSlotIfNursery(int64_t *slot) {
  if (slot && nyGcSlotPointsToNursery(*slot))
    nyGcAddRememberedUnlocked(slot);
}

static void nyGcRememberObjectRefs(nyGcHeader_t *header) {
  int64_t obj = (int64_t)(uintptr_t)nyGcObjPtr(header);
  int64_t tag = *(int64_t *)((uint8_t *)(uintptr_t)obj - 8);

  if (tag == TAG_LIST || tag == TAG_TUPLE) {
    int64_t len = nyGcTaggedToInt(*(int64_t *)((uint8_t *)(uintptr_t)obj + 0));
    size_t max_items =
        header->size > 16 ? (header->size - 16) / sizeof(int64_t) : 0;
    if (len < 0)
      len = 0;
    if ((uint64_t)len > max_items)
      len = (int64_t)max_items;
    int64_t *items = (int64_t *)((uint8_t *)(uintptr_t)obj + 16);
    for (int64_t i = 0; i < len; i++)
      nyGcRememberSlotIfNursery(&items[i]);
  } else if (tag == TAG_DICT) {
    if (header->size < 24)
      return;
    int64_t cap = nyGcTaggedToInt(*(int64_t *)((uint8_t *)(uintptr_t)obj + 8));
    int64_t *table_slot = (int64_t *)((uint8_t *)(uintptr_t)obj + 16);
    nyGcRememberSlotIfNursery(table_slot);
    int64_t tbl = *table_slot;
    if (cap < 0)
      cap = 0;
    uint8_t *table = NULL;
    size_t max_slots = 0;
    nyGcHeader_t *table_header = NULL;
    if (nyGcHeaderForObject(tbl, &table_header)) {
      table = (uint8_t *)(uintptr_t)tbl;
      max_slots = table_header->size / 24;
    } else if (header->size > 16) {
      table = (uint8_t *)(uintptr_t)obj + 16;
      max_slots = (header->size - 16) / 24;
    }
    if ((uint64_t)cap > max_slots)
      cap = (int64_t)max_slots;
    for (int64_t i = 0; i < cap; i++) {
      uint8_t *slot = table + (size_t)i * 24;
      int64_t state = *(int64_t *)(slot + 16);
      if (state != 1 && state != rt_tag_v(1))
        continue;
      nyGcRememberSlotIfNursery((int64_t *)slot);
      nyGcRememberSlotIfNursery((int64_t *)(slot + 8));
    }
  } else if (tag == TAG_DICT_TBL) {
    size_t max_slots = header->size / 24;
    for (size_t i = 0; i < max_slots; i++) {
      uint8_t *slot = (uint8_t *)(uintptr_t)obj + (size_t)i * 24;
      int64_t state = *(int64_t *)(slot + 16);
      if (state != 1 && state != rt_tag_v(1))
        continue;
      nyGcRememberSlotIfNursery((int64_t *)slot);
      nyGcRememberSlotIfNursery((int64_t *)(slot + 8));
    }
  } else if (tag == TAG_OK || tag == TAG_ERR) {
    if (header->size >= 8)
      nyGcRememberSlotIfNursery((int64_t *)((uint8_t *)(uintptr_t)obj + 0));
    if (header->size >= 16)
      nyGcRememberSlotIfNursery((int64_t *)((uint8_t *)(uintptr_t)obj + 8));
  } else if (tag == TAG_CLOSURE) {
    if (header->size >= 16)
      nyGcRememberSlotIfNursery((int64_t *)((uint8_t *)(uintptr_t)obj + 8));
    if (header->size >= 24)
      nyGcRememberSlotIfNursery((int64_t *)((uint8_t *)(uintptr_t)obj + 16));
  }
}

static size_t nyGcRememberedHash(const int64_t *slot) {
  uintptr_t x = (uintptr_t)slot;
  x >>= 3;
#if UINTPTR_MAX > 0xffffffffu
  x ^= x >> 33;
  x *= UINT64_C(0xff51afd7ed558ccd);
  x ^= x >> 33;
#else
  x ^= x >> 16;
  x *= UINT32_C(0x7feb352d);
  x ^= x >> 15;
#endif
  return (size_t)x;
}

static bool nyGcRememberedIndexResizeUnlocked(size_t capacity) {
  if (capacity < 2048)
    capacity = 2048;
  size_t pow2 = 1;
  while (pow2 < capacity) {
    if (pow2 > SIZE_MAX / 2)
      return false;
    pow2 <<= 1;
  }
  int64_t **index = (int64_t **)calloc(pow2, sizeof(*index));
  if (!index)
    return false;
  for (size_t i = 0; i < gNyGc.remembered_count; ++i) {
    int64_t *slot = gNyGc.remembered_set[i];
    size_t mask = pow2 - 1;
    size_t at = nyGcRememberedHash(slot) & mask;
    while (index[at])
      at = (at + 1) & mask;
    index[at] = slot;
  }
  free(gNyGc.remembered_index);
  gNyGc.remembered_index = index;
  gNyGc.remembered_index_capacity = pow2;
  gNyGc.remembered_index_count = gNyGc.remembered_count;
  return true;
}

static void nyGcRememberedIndexClearUnlocked(void) {
  if (gNyGc.remembered_index && gNyGc.remembered_index_capacity)
    memset(gNyGc.remembered_index, 0,
           gNyGc.remembered_index_capacity * sizeof(*gNyGc.remembered_index));
  gNyGc.remembered_index_count = 0;
}

static bool nyGcRememberedIndexInsertUnlocked(int64_t *slot) {
  if (!slot)
    return false;
  if (!gNyGc.remembered_index_capacity ||
      (gNyGc.remembered_index_count + 1) * 10 >=
          gNyGc.remembered_index_capacity * 7) {
    size_t next = gNyGc.remembered_index_capacity
                      ? gNyGc.remembered_index_capacity * 2
                      : 2048;
    if (!nyGcRememberedIndexResizeUnlocked(next))
      nyGcFatal("remembered index allocation failed");
  }
  size_t mask = gNyGc.remembered_index_capacity - 1;
  size_t at = nyGcRememberedHash(slot) & mask;
  while (gNyGc.remembered_index[at]) {
    if (gNyGc.remembered_index[at] == slot)
      return false;
    at = (at + 1) & mask;
  }
  gNyGc.remembered_index[at] = slot;
  gNyGc.remembered_index_count++;
  return true;
}

static void nyGcRebuildRememberedUnlocked(void) {
  gNyGc.remembered_count = 0;
  nyGcRememberedIndexClearUnlocked();
  uint8_t *ptr = gNyGc.tenured_start;
  while (ptr < gNyGc.tenured_free) {
    nyGcHeader_t *header = (nyGcHeader_t *)ptr;
    nyGcRememberObjectRefs(header);
    ptr += nyGcAllocSize(header->size);
  }
  for (nyGcLargeObject_t *large = gNyGc.large_objects; large;
       large = large->next) {
    if (large->header)
      nyGcRememberObjectRefs(large->header);
  }
}

static void nyGcValidateSpace(const char *phase, const char *name,
                              uint8_t *start, uint8_t *ptr, uint8_t *limit) {
  if (!start || !ptr || !limit)
    return;
  if (ptr < start || ptr > limit) {
    fprintf(stderr, "GC validate failed (%s): %s pointer outside space\n",
            phase, name);
    abort();
  }
  uint8_t *p = start;
  while (p < ptr) {
    if (p + NYGC_OBJECT_DATA_OFFSET > ptr) {
      fprintf(stderr, "GC validate failed (%s): truncated %s object header\n",
              phase, name);
      abort();
    }
    nyGcHeader_t *header = (nyGcHeader_t *)p;
    size_t total = nyGcAllocSize(header->size);
    if (total < NYGC_OBJECT_DATA_OFFSET || p + total > ptr) {
      fprintf(stderr, "GC validate failed (%s): invalid %s object size %llu\n",
              phase, name, (unsigned long long)header->size);
      abort();
    }
    uint8_t *obj = nyGcObjPtr(header);
    uint64_t magic = *(uint64_t *)(obj - NYGC_RUNTIME_PREFIX_SIZE);
    uint64_t size_slot = *(uint64_t *)(obj - NYGC_RUNTIME_PREFIX_SIZE + 8);
    if (magic != NY_MAGIC1 || ((size_slot >> 1) < header->size)) {
      fprintf(
          stderr,
          "GC validate failed (%s): invalid %s runtime prefix header=%p obj=%p "
          "magic=0x%llx size_slot=0x%llx header_size=%llu\n",
          phase, name, (void *)header, (void *)obj, (unsigned long long)magic,
          (unsigned long long)size_slot, (unsigned long long)header->size);
      abort();
    }
    p += total;
  }
  if (p != ptr) {
    fprintf(stderr, "GC validate failed (%s): %s object walk mismatch\n", phase,
            name);
    abort();
  }
}

static void nyGcValidateUnlocked(const char *phase) {
  if (!gNyGc.initialized || !rt_env_enabled("NYTRIX_GC_VALIDATE"))
    return;
  nyGcValidateSpace(phase, "nursery", gNyGc.nursery_start, gNyGc.nursery_ptr,
                    gNyGc.nursery_limit);
  nyGcValidateSpace(phase, "tenured", gNyGc.tenured_start, gNyGc.tenured_free,
                    gNyGc.tenured_limit);
  for (size_t i = 0; i < gNyGc.root_count; i++) {
    if (!gNyGc.roots[i]) {
      fprintf(stderr, "GC validate failed (%s): null root slot\n", phase);
      abort();
    }
  }
  for (size_t i = 0; i < gNyGc.remembered_count; i++) {
    int64_t *slot = gNyGc.remembered_set[i];
    bool slot_in_large = false;
    for (nyGcLargeObject_t *large = gNyGc.large_objects; large;
         large = large->next) {
      uint8_t *start = (uint8_t *)large->header;
      uint8_t *end = start + large->total_size;
      if ((uint8_t *)slot >= start && (uint8_t *)slot < end) {
        slot_in_large = true;
        break;
      }
    }
    if (!slot || (!slot_in_large && ((uint8_t *)slot < gNyGc.tenured_start ||
                                     (uint8_t *)slot >= gNyGc.tenured_free))) {
      fprintf(stderr, "GC validate failed (%s): invalid remembered slot\n",
              phase);
      abort();
    }
  }
}

static size_t nyGcLargeThresholdFromEnv(void) {
  const char *raw = getenv("NYTRIX_GC_LOS_THRESHOLD");
  if (!raw || !*raw)
    return NYGC_DEFAULT_LOS_THRESHOLD;
  char *end = NULL;
  unsigned long long value = strtoull(raw, &end, 0);
  if (!end || *end != '\0' || value < NYGC_OBJECT_DATA_OFFSET)
    return NYGC_DEFAULT_LOS_THRESHOLD;
  return (size_t)value;
}

static size_t nyGcByteSizeFromEnv(const char *name, size_t fallback,
                                  size_t minimum) {
  const char *raw = getenv(name);
  if (!raw || !*raw)
    return fallback;

  errno = 0;
  char *end = NULL;
  unsigned long long value = strtoull(raw, &end, 0);
  if (end == raw || errno != 0)
    return fallback;

  while (*end && isspace((unsigned char)*end))
    end++;

  unsigned long long scale = 1;
  if (*end) {
    switch (tolower((unsigned char)*end)) {
    case 'k':
      scale = 1024ULL;
      end++;
      break;
    case 'm':
      scale = 1024ULL * 1024ULL;
      end++;
      break;
    case 'g':
      scale = 1024ULL * 1024ULL * 1024ULL;
      end++;
      break;
    default:
      return fallback;
    }
    if (*end == 'b' || *end == 'B')
      end++;
    while (*end && isspace((unsigned char)*end))
      end++;
    if (*end)
      return fallback;
  }

  if (value > (unsigned long long)(SIZE_MAX / scale))
    return fallback;
  size_t out = (size_t)(value * scale);
  return out < minimum ? minimum : out;
}

void nyGcInit(void) {
  nyGcLock();
  if (gNyGc.initialized) {
    nyGcUnlock();
    return;
  }

  memset(&gNyGc, 0, sizeof(gNyGc));
  gNyGc.enable_nursery = rt_env_enabled("NYTRIX_GC");
  gNyGc.large_threshold = nyGcLargeThresholdFromEnv();
  gNyGc.initialized = true;

  if (!gNyGc.enable_nursery) {
    nyGcUnlock();
    return;
  }

  gNyGc.nursery_capacity = nyGcByteSizeFromEnv("NYTRIX_GC_NURSERY_SIZE",
                                               NYGC_NURSERY_SIZE, 64u * 1024u);
  gNyGc.tenured_capacity = nyGcByteSizeFromEnv("NYTRIX_GC_TENURED_SIZE",
                                               NYGC_TENURED_SIZE, 256u * 1024u);

  gNyGc.nursery_start = (uint8_t *)malloc(gNyGc.nursery_capacity);
  if (!gNyGc.nursery_start) {
    memset(&gNyGc, 0, sizeof(gNyGc));
    nyGcUnlock();
    nyGcFatal("failed to allocate nursery");
  }
  gNyGc.nursery_ptr = gNyGc.nursery_start;
  gNyGc.nursery_limit = gNyGc.nursery_start + gNyGc.nursery_capacity;

  gNyGc.tenured_start = (uint8_t *)malloc(gNyGc.tenured_capacity);
  if (!gNyGc.tenured_start) {
    free(gNyGc.nursery_start);
    memset(&gNyGc, 0, sizeof(gNyGc));
    nyGcUnlock();
    nyGcFatal("failed to allocate tenured space");
  }
  gNyGc.tenured_free = gNyGc.tenured_start;
  gNyGc.tenured_limit = gNyGc.tenured_start + gNyGc.tenured_capacity;

  gNyGc.remembered_capacity = 1024;
  gNyGc.remembered_set =
      (int64_t **)malloc(gNyGc.remembered_capacity * sizeof(int64_t *));
  gNyGc.remembered_index_capacity = 2048;
  gNyGc.remembered_index =
      (int64_t **)calloc(gNyGc.remembered_index_capacity, sizeof(int64_t *));
  gNyGc.root_capacity = 256;
  gNyGc.roots = (int64_t **)malloc(gNyGc.root_capacity * sizeof(int64_t *));
  if (!gNyGc.remembered_set || !gNyGc.remembered_index || !gNyGc.roots) {
    free(gNyGc.nursery_start);
    free(gNyGc.tenured_start);
    free(gNyGc.remembered_set);
    free(gNyGc.remembered_index);
    free(gNyGc.roots);
    memset(&gNyGc, 0, sizeof(gNyGc));
    nyGcUnlock();
    nyGcFatal("failed to allocate metadata");
  }

  nyGcUnlock();
}

void nyGcDispose(void) {
  nyGcLock();
  if (!gNyGc.initialized) {
    nyGcUnlock();
    return;
  }
  if (gNyGcFinalizing)
    nyGcFatal("cannot dispose the heap while a finalizer is running");

  free(gNyGc.nursery_start);
  free(gNyGc.tenured_start);
  nyGcLargeObject_t *large = gNyGc.large_objects;
  while (large) {
    nyGcLargeObject_t *next = large->next;
    free(large->header);
    free(large);
    large = next;
  }
  free(gNyGc.remembered_set);
  free(gNyGc.remembered_index);
  free(gNyGc.roots);
  free(g_finalizer_table);
  g_finalizer_table = NULL;
  g_finalizer_count = g_finalizer_cap = 0;
  free(g_large_index);
  g_large_index = NULL;
  g_large_index_count = 0;
  g_large_index_cap = 0;

  memset(&gNyGc, 0, sizeof(gNyGc));
  nyGcUnlock();
}

void nyGcAddRoot(int64_t *slot) {
  if (!slot)
    return;
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery)
    return;
  nyGcLock();
  if (gNyGc.root_count >= gNyGc.root_capacity) {
    if (gNyGc.root_capacity > SIZE_MAX / (2 * sizeof(*gNyGc.roots)))
      nyGcFatal("root set capacity overflow");
    gNyGc.root_capacity *= 2;
    gNyGc.roots = (int64_t **)realloc(gNyGc.roots,
                                      gNyGc.root_capacity * sizeof(int64_t *));
    if (!gNyGc.roots) {
      nyGcUnlock();
      nyGcFatal("root set allocation failed");
    }
  }
  gNyGc.roots[gNyGc.root_count++] = slot;
  nyGcUnlock();
}

void nyGcRemoveRoot(int64_t *slot) {
  if (!gNyGc.initialized || !gNyGc.enable_nursery)
    return;
  nyGcLock();
  for (size_t i = 0; i < gNyGc.root_count; i++) {
    if (gNyGc.roots[i] == slot) {
      gNyGc.roots[i] = gNyGc.roots[--gNyGc.root_count];
      break;
    }
  }
  nyGcUnlock();
}

int64_t nyGcReadRoot(const int64_t *slot) {
  if (!slot)
    return 0;
  if (!gNyGc.initialized)
    nyGcInit();
  nyGcLock();
  int64_t value = *slot;
  nyGcUnlock();
  return value;
}

void nyGcPushTempRoot(int64_t *slot) {
  if (!slot)
    return;
  if (gNyGcTempRootCount >= NYGC_TEMP_ROOT_MAX)
    nyGcFatal("temporary GC root stack overflow");
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery)
    return;
  gNyGcTempRoots[gNyGcTempRootCount++] = slot;
  nyGcAddRoot(slot);
}

void nyGcPopTempRoot(void) {
  if (gNyGcTempRootCount == 0)
    return;
  int64_t *slot = gNyGcTempRoots[--gNyGcTempRootCount];
  gNyGcTempRoots[gNyGcTempRootCount] = NULL;
  nyGcRemoveRoot(slot);
}

void nyGcWriteBarrier(int64_t *slot, int64_t value) {
  if (!slot)
    return;
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery) {
    *slot = value;
    return;
  }

  /*
   * Integers/immediates cannot create an old -> young edge.  Keep the lock
   * around the actual slot store so a concurrent collector cannot compact the
   * containing object while the mutator writes through a stale slot address.
   */
  if (!value || !is_ptr(value)) {
    nyGcLock();
    *slot = value;
    nyGcUnlock();
    return;
  }

  nyGcLock();
  uint8_t *slot_addr = (uint8_t *)slot;
  bool value_in_nursery =
      nyGcHeaderInSpace(value, gNyGc.nursery_start, gNyGc.nursery_ptr, NULL);
  if (value_in_nursery) {
    bool slot_in_large = nyGcLargeIndexFind(slot_addr) != NULL;
    if ((slot_addr >= gNyGc.tenured_start && slot_addr < gNyGc.tenured_free) ||
        slot_in_large)
      nyGcAddRememberedUnlocked(slot);
  }
  *slot = value;
  nyGcUnlock();
}

static void nyGcAddRememberedUnlocked(int64_t *slot) {
  /*
   * Membership used to be an O(n) scan on every pointer write.
   */
  if (!nyGcRememberedIndexInsertUnlocked(slot))
    return;

  if (gNyGc.remembered_count >= gNyGc.remembered_capacity) {
    size_t next_capacity =
        gNyGc.remembered_capacity ? gNyGc.remembered_capacity * 2 : 1024;
    int64_t **next = (int64_t **)realloc(gNyGc.remembered_set,
                                         next_capacity * sizeof(int64_t *));
    if (!next)
      nyGcFatal("remembered set allocation failed");
    gNyGc.remembered_set = next;
    gNyGc.remembered_capacity = next_capacity;
  }
  gNyGc.remembered_set[gNyGc.remembered_count++] = slot;
}

static int64_t nyGcAllocFallback(size_t size, size_t total, bool log_oom) {
  nyGcLock();
  if (total >= gNyGc.large_threshold) {
    int64_t obj = nyGcAllocLargeUnlocked(size);
    nyGcUnlock();
    if (!obj && log_oom)
      fprintf(stderr, "GC: Out of memory (requested %zu bytes)\n", size);
    return obj;
  }
  if (total > gNyGc.nursery_capacity) {
    /*
     * A minor collection cannot make an object larger than the nursery fit.
     * Pretenure it directly instead of paying for a guaranteed-futile GC.
     */
    int64_t obj = nyGcAllocTenuredUnlocked(size);
    if (!obj) {
      nyGcMajorCollectUnlocked();
      obj = nyGcAllocTenuredUnlocked(size);
    }
    nyGcUnlock();
    if (!obj && log_oom)
      fprintf(stderr, "GC: Out of memory (requested %zu bytes)\n", size);
    return obj;
  }
  int64_t obj = nyGcAllocFastUnlocked(size);
  if (!obj) {
    nyGcMinorCollectUnlocked();
    obj = nyGcAllocFastUnlocked(size);
  }
  if (!obj) {
    obj = nyGcAllocTenuredUnlocked(size);
    if (!obj) {
      nyGcMajorCollectUnlocked();
      obj = nyGcAllocTenuredUnlocked(size);
    }
  }
  nyGcUnlock();
  if (!obj && log_oom)
    fprintf(stderr, "GC: Out of memory (requested %zu bytes)\n", size);
  return obj;
}

int64_t nyGcAllocFast(size_t size) {
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery) {
    return rt_malloc((int64_t)size);
  }
  atomic_fetch_add_explicit(&g_ny_gc_alloc_count, 1, memory_order_relaxed);
  size_t total = nyGcAllocSize(size);
  if (total == 0)
    return 0;
  if (total < gNyGc.large_threshold) {
    nyGcLock();
    if (nyGcFits(gNyGc.nursery_ptr, gNyGc.nursery_limit, total)) {
      int64_t obj = nyGcAllocFastUnlocked(size);
      nyGcUnlock();
      return obj;
    }
    nyGcUnlock();
  }
  return nyGcAllocFallback(size, total, false);
}

int64_t nyGcAlloc(size_t size) {
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery) {
    return rt_malloc((int64_t)size);
  }
  atomic_fetch_add_explicit(&g_ny_gc_alloc_count, 1, memory_order_relaxed);
  size_t total = nyGcAllocSize(size);
  if (total == 0)
    return 0;
  if (total < gNyGc.large_threshold) {
    nyGcLock();
    if (nyGcFits(gNyGc.nursery_ptr, gNyGc.nursery_limit, total)) {
      int64_t obj = nyGcAllocFastUnlocked(size);
      nyGcUnlock();
      return obj;
    }
    nyGcUnlock();
  }
  return nyGcAllocFallback(size, total, true);
}

int64_t nyGcAllocSlow(size_t size) {
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery) {
    return rt_malloc((int64_t)size);
  }
  atomic_fetch_add_explicit(&g_ny_gc_alloc_count, 1, memory_order_relaxed);
  nyGcLock();
  size_t total = nyGcAllocSize(size);
  if (total == 0) {
    nyGcUnlock();
    return 0;
  }
  if (total >= gNyGc.large_threshold) {
    int64_t obj = nyGcAllocLargeUnlocked(size);
    nyGcUnlock();
    if (!obj)
      fprintf(stderr, "GC: Out of memory (requested %zu bytes)\n", size);
    return obj;
  }
  if (total > gNyGc.nursery_capacity) {
    int64_t obj = nyGcAllocTenuredUnlocked(size);
    if (!obj) {
      nyGcMajorCollectUnlocked();
      obj = nyGcAllocTenuredUnlocked(size);
    }
    nyGcUnlock();
    if (!obj)
      fprintf(stderr, "GC: Out of memory (requested %zu bytes)\n", size);
    return obj;
  }
  nyGcMinorCollectUnlocked();
  int64_t obj = nyGcAllocFastUnlocked(size);
  if (!obj)
    obj = nyGcAllocTenuredUnlocked(size);
  if (!obj) {
    nyGcMajorCollectUnlocked();
    obj = nyGcAllocTenuredUnlocked(size);
  }
  nyGcUnlock();
  if (!obj)
    fprintf(stderr, "GC: Out of memory (requested %zu bytes)\n", size);
  return obj;
}

void nyGcTriggerMinor(void) {
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery)
    return;
  nyGcLock();
  nyGcMinorCollectUnlocked();
  nyGcUnlock();
}

void nyGcTriggerMajor(void) {
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery)
    return;
  nyGcLock();
  nyGcMajorCollectUnlocked();
  nyGcUnlock();
}

void nyGcCollect(void) {
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery)
    return;
  nyGcLock();
  nyGcMajorCollectUnlocked();
  nyGcUnlock();
}

/*
 * No sweep cursor or forwarding map may survive a user callback. Discover
 * unreachable finalizers before compaction, then restart marking because the
 * callback can change roots and allocate. Nested collection requests are
 * deferred until a subsequent collection; allocations still use normal homes.
 */
static void nyGcClearMarksUnlocked(void) {
  uint8_t *starts[] = {gNyGc.nursery_start, gNyGc.tenured_start};
  uint8_t *ends[] = {gNyGc.nursery_ptr, gNyGc.tenured_free};
  for (size_t r = 0; r < 2; ++r)
    for (uint8_t *p = starts[r]; p < ends[r];) {
      nyGcHeader_t *h = (nyGcHeader_t *)p;
      h->flags &= ~(NYGC_MARKED | NYGC_SCANNED);
      p += nyGcAllocSize(h->size);
    }
  nyGcClearLargeMarksUnlocked();
}

static void nyGcRunFinalizersUnlocked(void) {
  size_t count = 0;
  nyGcFinalizerEntry_t *pending =
      ny_malloc_array(g_finalizer_count, sizeof(*pending));
  if (!pending)
    nyGcFatal("pending finalizer allocation failed");
  nyGcClearMarksUnlocked();
  nyGcMark_from_roots();
  for (size_t i = 0; i < g_finalizer_cap; ++i) {
    nyGcHeader_t *header = NULL;
    if (g_finalizer_table[i].obj &&
        nyGcHeaderForObject(g_finalizer_table[i].obj, &header) &&
        !(header->flags & NYGC_MARKED))
      pending[count++] = g_finalizer_table[i];
  }
  gNyGcFinalizing = true;
  for (size_t i = 0; i < count; ++i) {
    /*
     * A preceding callback may resurrect this object or replace its finalizer.
     * Registrations created by callbacks belong to the next collection.
     */
    nyGcClearMarksUnlocked();
    nyGcMark_from_roots();
    nyGcHeader_t *header = NULL;
    if (!nyGcHeaderForObject(pending[i].obj, &header) ||
        (header->flags & NYGC_MARKED))
      continue;
    size_t slot = (size_t)pending[i].obj % g_finalizer_cap;
    while (g_finalizer_table[slot].obj &&
           g_finalizer_table[slot].obj != pending[i].obj)
      slot = (slot + 1) % g_finalizer_cap;
    if (!g_finalizer_table[slot].obj ||
        g_finalizer_table[slot].fn != pending[i].fn)
      continue;
    nyGcFinalizerRemove(pending[i].obj);
    header->flags &= ~NYGC_FINALIZER;
    nyGcUnlock();
    if (pending[i].fn)
      pending[i].fn(pending[i].obj);
    nyGcLock();
  }
  gNyGcFinalizing = false;
  free(pending);
}

static void nyGcMinorCollectUnlocked(void) {
  if (gNyGcFinalizing)
    return;
  if (g_finalizer_count)
    nyGcRunFinalizersUnlocked();
  nyGcPauseBegin();
  nyGcValidateUnlocked("minor-before");
  gNyGc.stats.nursery_collections++;
  nyGcClearMarksUnlocked();
  nyGcMark_from_roots();
  /*
   * Keep newly registered or resurrected finalizable objects until the next
   * callback pass, including their referenced children.
   */
  for (size_t i = 0; i < g_finalizer_cap; ++i)
    if (g_finalizer_table[i].obj)
      nyGcMarkUnlocked(g_finalizer_table[i].obj);
  nyGcPruneWeakTableUnlocked();
  nyGcPromoteSurvivors();
  nyGcRebuildRememberedUnlocked();
  nyGcValidateUnlocked("minor-after");
  nyGcPauseEnd();
}

static void nyGcMajorCollectUnlocked(void) {
  if (gNyGcFinalizing)
    return;
  nyGcPauseBegin();
  nyGcValidateUnlocked("major-before");
  gNyGc.stats.tenured_collections++;
  nyGcMinorCollectUnlocked();
  nyGcSweepTenured();
  nyGcSweepLargeUnlocked();
  nyGcRebuildRememberedUnlocked();
  nyGcValidateUnlocked("major-after");
  nyGcPauseEnd();
}

static void nyGcMark_from_roots(void) {
  for (size_t i = 0; i < gNyGc.root_count; i++) {
    int64_t root = *gNyGc.roots[i];
    if (root)
      nyGcMarkUnlocked(root);
  }

  for (size_t i = 0; i < gNyGc.remembered_count; i++) {
    int64_t ref = *gNyGc.remembered_set[i];
    if (ref)
      nyGcMarkUnlocked(ref);
  }
}

static void nyGcMarkUnlocked(int64_t obj) {
  nyGcHeader_t *header = NULL;
  if (!nyGcHeaderForObject(obj, &header))
    return;
  if (header->flags & NYGC_MARKED)
    return;

  header->flags |= NYGC_MARKED;
  int64_t tag = *(int64_t *)((uint8_t *)(uintptr_t)obj - 8);

  if (tag == TAG_LIST || tag == TAG_TUPLE) {
    int64_t len = nyGcTaggedToInt(*(int64_t *)((uint8_t *)(uintptr_t)obj + 0));
    size_t max_items =
        header->size > 16 ? (header->size - 16) / sizeof(int64_t) : 0;
    if (len < 0)
      len = 0;
    if ((uint64_t)len > max_items)
      len = (int64_t)max_items;
    int64_t *items = (int64_t *)((uint8_t *)(uintptr_t)obj + 16);
    for (int64_t i = 0; i < len; i++)
      nyGcMarkSlot(items[i]);
  } else if (tag == TAG_DICT) {
    if (header->size < 24)
      return;
    int64_t cap = nyGcTaggedToInt(*(int64_t *)((uint8_t *)(uintptr_t)obj + 8));
    int64_t tbl = *(int64_t *)((uint8_t *)(uintptr_t)obj + 16);
    nyGcMarkSlot(tbl);
    if (cap < 0)
      cap = 0;

    uint8_t *table = NULL;
    size_t max_slots = 0;
    nyGcHeader_t *table_header = NULL;
    if (nyGcHeaderForObject(tbl, &table_header)) {
      table = (uint8_t *)(uintptr_t)tbl;
      max_slots = table_header->size / 24;
    } else if (header->size > 16) {
      /*
       * Small dictionaries store their entries inline after the table word.
       */
      table = (uint8_t *)(uintptr_t)obj + 16;
      max_slots = (header->size - 16) / 24;
    }
    if ((uint64_t)cap > max_slots)
      cap = (int64_t)max_slots;
    for (int64_t i = 0; i < cap; i++) {
      uint8_t *slot = table + (size_t)i * 24;
      int64_t state = *(int64_t *)(slot + 16);
      if (state != 1 && state != rt_tag_v(1))
        continue;
      nyGcMarkSlot(*(int64_t *)slot);
      nyGcMarkSlot(*(int64_t *)(slot + 8));
    }
  } else if (tag == TAG_DICT_TBL) {
    size_t max_slots = header->size / 24;
    for (size_t i = 0; i < max_slots; i++) {
      uint8_t *slot = (uint8_t *)(uintptr_t)obj + (size_t)i * 24;
      int64_t state = *(int64_t *)(slot + 16);
      if (state != 1 && state != rt_tag_v(1))
        continue;
      nyGcMarkSlot(*(int64_t *)slot);
      nyGcMarkSlot(*(int64_t *)(slot + 8));
    }
  } else if (tag == TAG_OK || tag == TAG_ERR) {
    if (header->size >= 8)
      nyGcMarkSlot(*(int64_t *)((uint8_t *)(uintptr_t)obj + 0));
    if (header->size >= 16)
      nyGcMarkSlot(*(int64_t *)((uint8_t *)(uintptr_t)obj + 8));
  } else if (tag == TAG_CLOSURE) {
    if (header->size >= 16)
      nyGcMarkSlot(*(int64_t *)((uint8_t *)(uintptr_t)obj + 8));
    if (header->size >= 24)
      nyGcMarkSlot(*(int64_t *)((uint8_t *)(uintptr_t)obj + 16));
  }
}

void nyGcMark(int64_t obj) {
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery)
    return;
  nyGcLock();
  nyGcMarkUnlocked(obj);
  nyGcUnlock();
}

bool nyGcIsMarked(int64_t obj) {
  bool marked = false;
  if (!gNyGc.initialized || !gNyGc.enable_nursery)
    return false;
  nyGcLock();
  nyGcHeader_t *header = NULL;
  if (nyGcHeaderForObject(obj, &header))
    marked = (header->flags & NYGC_MARKED) != 0;
  nyGcUnlock();
  return marked;
}

static void nyGcPromoteSurvivors(void) {
  nyGcForwardMap_t forwards = {0};
  uint8_t *ptr = gNyGc.nursery_start;
  uint8_t *old_nursery_ptr = gNyGc.nursery_ptr;
  uint8_t *nursery_to = gNyGc.nursery_start;

  while (ptr < old_nursery_ptr) {
    nyGcHeader_t *header = (nyGcHeader_t *)ptr;
    size_t total = nyGcAllocSize(header->size);
    int64_t from_obj = (int64_t)(uintptr_t)nyGcObjPtr(header);
    if (header->flags & NYGC_MARKED) {
      uint32_t next_age =
          header->age < UINT32_MAX ? header->age + 1 : header->age;
      if (next_age < NYGC_PROMOTION_AGE) {
        nyGcHeader_t *dst = (nyGcHeader_t *)nursery_to;
        if ((uint8_t *)dst != ptr)
          memmove(dst, header, total);
        dst->flags &= ~(NYGC_MARKED | NYGC_TENURED | NYGC_SCANNED);
        dst->age = next_age;
        if (!nyGcForwardPush(&forwards, from_obj,
                             (int64_t)(uintptr_t)nyGcObjPtr(dst))) {
          free(forwards.data);
          nyGcFatal("nursery compaction map allocation failed");
        }
        nursery_to += total;
      } else if (gNyGc.tenured_free + total <= gNyGc.tenured_limit) {
        nyGcHeader_t *dst = (nyGcHeader_t *)gNyGc.tenured_free;
        memcpy(dst, header, total);
        dst->flags =
            (dst->flags | NYGC_TENURED | NYGC_MARKED) & ~NYGC_SCANNED;
        dst->age = NYGC_PROMOTION_AGE;
        gNyGc.tenured_free += total;
        gNyGc.stats.tenured_allocated += total;
        gNyGc.stats.objects_promoted++;
        if (!nyGcForwardPush(&forwards, from_obj,
                             (int64_t)(uintptr_t)nyGcObjPtr(dst))) {
          free(forwards.data);
          nyGcFatal("promotion map allocation failed");
        }
      } else {
        free(forwards.data);
        fprintf(stderr, "GC: FATAL: tenured full during promotion, heap would "
                        "be corrupted\n");
        abort();
      }
    } else {
      gNyGc.stats.objects_swept++;
      gNyGc.stats.bytes_freed += header->size;
    }
    ptr += total;
  }

  gNyGc.nursery_ptr = nursery_to;
  if (old_nursery_ptr > nursery_to)
    memset(nursery_to, 0, (size_t)(old_nursery_ptr - nursery_to));
  nyGcForwardSort(&forwards);
  if (forwards.count)
    nyGcApplyForwards(&forwards);
  free(forwards.data);
}

static void nyGcSweepTenured(void) {
  nyGcForwardMap_t forwards = {0};
  uint8_t *ptr = gNyGc.tenured_start;
  uint8_t *new_free = gNyGc.tenured_start;
  uint8_t *old_free = gNyGc.tenured_free;

  while (ptr < old_free) {
    nyGcHeader_t *header = (nyGcHeader_t *)ptr;
    size_t total = nyGcAllocSize(header->size);
    if (header->flags & NYGC_MARKED) {
      int64_t from = (int64_t)(uintptr_t)nyGcObjPtr(header);
      int64_t to = (int64_t)(uintptr_t)(new_free + NYGC_OBJECT_DATA_OFFSET);
      if (!nyGcForwardPush(&forwards, from, to)) {
        free(forwards.data);
        nyGcFatal("tenured compaction map allocation failed");
      }
      new_free += total;
    } else {
      gNyGc.stats.objects_swept++;
      gNyGc.stats.bytes_freed += header->size;
    }
    ptr += total;
  }

  nyGcForwardSort(&forwards);
  for (size_t i = 0; i < forwards.count; i++) {
    nyGcHeader_t *src = nyGcHeaderFromObject(forwards.data[i].from);
    nyGcHeader_t *dst = nyGcHeaderFromObject(forwards.data[i].to);
    size_t total = nyGcAllocSize(src->size);
    memmove(dst, src, total);
    dst->flags = (dst->flags | NYGC_TENURED) & ~NYGC_MARKED;
  }

  gNyGc.tenured_free = new_free;
  if (old_free > new_free)
    memset(new_free, 0, (size_t)(old_free - new_free));
  if (forwards.count)
    nyGcApplyForwards(&forwards);
  nyGcRebuildRememberedUnlocked();
  free(forwards.data);
}

static void nyGcClearLargeMarksUnlocked(void) {
  for (nyGcLargeObject_t *large = gNyGc.large_objects; large;
       large = large->next) {
    if (large->header)
      large->header->flags &= ~NYGC_MARKED;
  }
}

static void nyGcSweepLargeUnlocked(void) {
  nyGcLargeObject_t **link = &gNyGc.large_objects;
  while (*link) {
    nyGcLargeObject_t *large = *link;
    if (!large->header || !(large->header->flags & NYGC_MARKED)) {
      *link = large->next;
      if (large->header) {
        gNyGc.stats.objects_swept++;
        gNyGc.stats.bytes_freed += large->header->size;
        gNyGc.stats.large_freed += large->total_size;
      }
      if (gNyGc.large_count > 0)
        gNyGc.large_count--;
      free(large->header);
      free(large);
      continue;
    }
    large->header->flags &= ~NYGC_MARKED;
    link = &large->next;
  }
  nyGcLargeIndexMarkDirty();
}

void nyGcSetFinalizer(int64_t obj, void (*finalizer)(int64_t)) {
  if (!gNyGc.initialized)
    nyGcInit();
  if (!gNyGc.enable_nursery)
    return;
  nyGcLock();
  nyGcHeader_t *header = NULL;
  if (nyGcHeaderForObject(obj, &header)) {
    if (finalizer) {
      header->flags |= NYGC_FINALIZER;
      nyGcFinalizerSet(obj, finalizer);
    } else {
      header->flags &= ~NYGC_FINALIZER;
      nyGcFinalizerRemove(obj);
    }
  }
  nyGcUnlock();
}

typedef struct nyGcWeakEntry_t {
  int64_t weak_obj;
  int64_t target_obj;
} nyGcWeakEntry_t;

typedef struct nyGcWeakTable_t {
  nyGcWeakEntry_t *entries;
  size_t capacity;
  size_t count;
} nyGcWeakTable_t;

static nyGcWeakTable_t g_weak_table = {0};

static void nyGcPruneWeakTableUnlocked(void) {
  if (!g_weak_table.capacity || !g_weak_table.entries || !g_weak_table.count)
    return;
  size_t cap = g_weak_table.capacity;
  nyGcWeakEntry_t *fresh = calloc(cap, sizeof(*fresh));
  if (fresh) {
    size_t kept = 0;
    for (size_t i = 0; i < cap; ++i) {
      nyGcWeakEntry_t e = g_weak_table.entries[i];
      if (!e.weak_obj)
        continue;
      nyGcHeader_t *wh = NULL, *th = NULL;
      if (!nyGcHeaderForObject(e.weak_obj, &wh) || !(wh->flags & NYGC_MARKED) ||
          !nyGcHeaderForObject(e.target_obj, &th) || !(th->flags & NYGC_MARKED))
        continue;
      size_t idx = (uint64_t)e.weak_obj % cap;
      while (fresh[idx].weak_obj)
        idx = (idx + 1) % cap;
      fresh[idx] = e;
      ++kept;
    }
    free(g_weak_table.entries);
    g_weak_table.entries = fresh;
    g_weak_table.count = kept;
    return;
  }
  /*
   * OOM fallback: clear dead entries and backshift-rehash open-addressing chains.
   */
  for (size_t i = 0; i < cap; ++i) {
    nyGcWeakEntry_t e = g_weak_table.entries[i];
    if (!e.weak_obj)
      continue;
    nyGcHeader_t *wh = NULL, *th = NULL;
    if (!nyGcHeaderForObject(e.weak_obj, &wh) || !(wh->flags & NYGC_MARKED) ||
        !nyGcHeaderForObject(e.target_obj, &th) || !(th->flags & NYGC_MARKED)) {
      g_weak_table.entries[i].weak_obj = 0;
      g_weak_table.entries[i].target_obj = 0;
      if (g_weak_table.count)
        g_weak_table.count--;
    }
  }
  for (size_t i = 0; i < cap; ++i) {
    if (!g_weak_table.entries[i].weak_obj) {
      size_t hole = i;
      size_t j = (i + 1) % cap;
      while (g_weak_table.entries[j].weak_obj) {
        size_t home = (uint64_t)g_weak_table.entries[j].weak_obj % cap;
        bool move = (hole <= j) ? (home <= hole || home > j)
                                : (home <= hole && home > j);
        if (move) {
          g_weak_table.entries[hole] = g_weak_table.entries[j];
          g_weak_table.entries[j].weak_obj = 0;
          g_weak_table.entries[j].target_obj = 0;
          hole = j;
        }
        j = (j + 1) % cap;
      }
    }
  }
}

static void nyGcRelocateWeakTableUnlocked(const nyGcForwardMap_t *map) {
  if (!g_weak_table.capacity || !g_weak_table.entries || !g_weak_table.count ||
      !map || !map->count)
    return;
  size_t cap = g_weak_table.capacity;
  nyGcWeakEntry_t *old = g_weak_table.entries;
  nyGcWeakEntry_t *fresh = calloc(cap, sizeof(*fresh));
  if (!fresh)
    nyGcFatal("weak relocation table allocation failed");
  size_t kept = 0;
  for (size_t i = 0; i < cap; ++i) {
    if (!old[i].weak_obj)
      continue;
    nyGcForwardSlot(map, &old[i].weak_obj);
    nyGcForwardSlot(map, &old[i].target_obj);
    size_t idx = (uint64_t)old[i].weak_obj % cap;
    while (fresh[idx].weak_obj)
      idx = (idx + 1) % cap;
    fresh[idx] = old[i];
    ++kept;
  }
  free(old);
  g_weak_table.entries = fresh;
  g_weak_table.count = kept;
}

int64_t nyGcMakeWeak(int64_t target) {
  if (!target)
    return 0;
  int64_t protected_target = target;
  int64_t weak_obj = 0;
  NY_GC_PROTECT(protected_target) { weak_obj = nyGcAlloc(sizeof(int64_t)); }
  target = protected_target;
  if (!weak_obj)
    return 0;
  nyGcLock();
  nyGcHeader_t *header = NULL;
  if (nyGcHeaderForObject(weak_obj, &header))
    header->flags |= NYGC_WEAK;
  if (!g_weak_table.capacity ||
      g_weak_table.count >= g_weak_table.capacity / 2) {
    size_t old_cap = g_weak_table.capacity;
    size_t new_cap = 0;
    if (old_cap <= SIZE_MAX / 2)
      new_cap = old_cap ? old_cap * 2 : 64;
    nyGcWeakEntry_t *new_entries =
        new_cap && new_cap <= SIZE_MAX / sizeof(*new_entries)
            ? calloc(new_cap, sizeof(*new_entries))
            : NULL;
    if (new_entries) {
      for (size_t i = 0; i < old_cap; i++) {
        if (g_weak_table.entries[i].weak_obj) {
          size_t idx = (uint64_t)g_weak_table.entries[i].weak_obj % new_cap;
          while (new_entries[idx].weak_obj)
            idx = (idx + 1) % new_cap;
          new_entries[idx] = g_weak_table.entries[i];
        }
      }
      free(g_weak_table.entries);
      g_weak_table.entries = new_entries;
      g_weak_table.capacity = new_cap;
    }
  }
  /*
   * Keep one empty slot so failed growth cannot make lookups loop forever.
   */
  if (!g_weak_table.capacity ||
      g_weak_table.count >= g_weak_table.capacity - 1) {
    nyGcUnlock();
    return 0;
  }
  if (g_weak_table.capacity) {
    size_t idx = (uint64_t)weak_obj % g_weak_table.capacity;
    while (g_weak_table.entries[idx].weak_obj &&
           g_weak_table.entries[idx].weak_obj != weak_obj)
      idx = (idx + 1) % g_weak_table.capacity;
    if (!g_weak_table.entries[idx].weak_obj)
      g_weak_table.count++;
    g_weak_table.entries[idx].weak_obj = weak_obj;
    g_weak_table.entries[idx].target_obj = target;
  }
  nyGcUnlock();
  return weak_obj;
}

int64_t nyGcGetWeak(int64_t weak_obj) {
  if (!weak_obj)
    return 0;
  nyGcLock();
  int64_t target = 0;
  if (g_weak_table.capacity) {
    size_t idx = (uint64_t)weak_obj % g_weak_table.capacity;
    while (g_weak_table.entries[idx].weak_obj) {
      if (g_weak_table.entries[idx].weak_obj == weak_obj) {
        target = g_weak_table.entries[idx].target_obj;
        break;
      }
      idx = (idx + 1) % g_weak_table.capacity;
    }
  }
  nyGcUnlock();
  return target;
}

size_t nyGcGetHeapUsage(void) {
  size_t usage = 0;
  nyGcLock();
  if (gNyGc.initialized && gNyGc.enable_nursery)
    usage = (size_t)(gNyGc.nursery_ptr - gNyGc.nursery_start) +
            (size_t)(gNyGc.tenured_free - gNyGc.tenured_start);
  for (nyGcLargeObject_t *large = gNyGc.large_objects; large;
       large = large->next)
    usage += large->total_size;
  nyGcUnlock();
  return usage;
}

void nyGcDumpStats(FILE *out) {
  if (!out)
    out = stderr;

  nyGcLock();
  fprintf(out, "\n=== GC Statistics ===\n");
  fprintf(out, "Enabled:               %s\n",
          gNyGc.enable_nursery ? "yes" : "no");
  fprintf(out, "Nursery capacity:      %zu bytes\n", gNyGc.nursery_capacity);
  fprintf(out, "Tenured capacity:      %zu bytes\n", gNyGc.tenured_capacity);
  fprintf(out, "Nursery allocated:     %zu bytes\n",
          gNyGc.stats.nursery_allocated);
  fprintf(out, "Tenured allocated:     %zu bytes\n",
          gNyGc.stats.tenured_allocated);
  fprintf(out, "Large allocated:       %zu bytes\n",
          gNyGc.stats.large_allocated);
  fprintf(out, "Large freed:           %zu bytes\n", gNyGc.stats.large_freed);
  fprintf(out, "Large objects:         %zu\n", gNyGc.large_count);
  fprintf(out, "Large threshold:       %zu bytes\n", gNyGc.large_threshold);
  fprintf(out, "Minor collections:     %zu\n", gNyGc.stats.nursery_collections);
  fprintf(out, "Major collections:     %zu\n", gNyGc.stats.tenured_collections);
  fprintf(out, "Objects promoted:      %zu\n", gNyGc.stats.objects_promoted);
  fprintf(out, "Objects swept:         %zu\n", gNyGc.stats.objects_swept);
  fprintf(out, "Bytes freed:           %zu\n", gNyGc.stats.bytes_freed);
  fprintf(out, "Last pause:            %.3f ms\n", gNyGc.stats.last_pause_ms);
  fprintf(out, "Total pause:           %.3f ms\n", gNyGc.stats.total_pause_ms);
  size_t heap_usage =
      (gNyGc.initialized && gNyGc.enable_nursery)
          ? (size_t)(gNyGc.nursery_ptr - gNyGc.nursery_start) +
                (size_t)(gNyGc.tenured_free - gNyGc.tenured_start)
          : 0u;
  for (nyGcLargeObject_t *large = gNyGc.large_objects; large;
       large = large->next)
    heap_usage += large->total_size;
  fprintf(out, "Heap usage:            %zu bytes\n", heap_usage);
  fprintf(out, "======================\n\n");
  nyGcUnlock();
}

int64_t rt_gc_stat(int64_t metric_v) {
  int64_t metric = is_int(metric_v) ? rt_untag_v(metric_v) : metric_v;
  if (!gNyGc.initialized)
    nyGcInit();
  nyGcLock();
  uint64_t value = 0;
  switch (metric) {
  case 0: /* current managed heap bytes */
    if (gNyGc.enable_nursery)
      value = (uint64_t)(gNyGc.nursery_ptr - gNyGc.nursery_start) +
              (uint64_t)(gNyGc.tenured_free - gNyGc.tenured_start);
    for (nyGcLargeObject_t *n = gNyGc.large_objects; n; n = n->next)
      value += n->total_size;
    break;
  case 1:
    value = gNyGc.stats.nursery_allocated;
    break;
  case 2:
    value = gNyGc.stats.tenured_allocated;
    break;
  case 3:
    value = gNyGc.stats.large_allocated;
    break;
  case 4:
    value = gNyGc.stats.nursery_collections;
    break;
  case 5:
    value = gNyGc.stats.tenured_collections;
    break;
  case 6:
    value = gNyGc.stats.objects_promoted;
    break;
  case 7:
    value = gNyGc.stats.objects_swept;
    break;
  case 8:
    value = gNyGc.stats.bytes_freed;
    break;
  case 9:
    value = gNyGc.stats.total_pause_ms >= (double)UINT64_MAX / 1000000.0
                ? UINT64_MAX
                : (uint64_t)(gNyGc.stats.total_pause_ms * 1000000.0);
    break;
  case 10:
    value = gNyGc.stats.last_pause_ms >= (double)UINT64_MAX / 1000000.0
                ? UINT64_MAX
                : (uint64_t)(gNyGc.stats.last_pause_ms * 1000000.0);
    break;
  case 11: {
    extern atomic_uint_fast64_t g_ny_gc_alloc_count;
    value = atomic_load_explicit(&g_ny_gc_alloc_count, memory_order_relaxed);
    break;
  }
  default:
    break;
  }
  nyGcUnlock();
  return rt_tag_v((int64_t)(value > INT64_MAX ? INT64_MAX : value));
}

static uint64_t nyGcRegionTagBytes(uint8_t *ptr, uint8_t *end, int64_t tag) {
  uint64_t bytes = 0;
  while (ptr && end && ptr < end) {
    nyGcHeader_t *header = (nyGcHeader_t *)ptr;
    size_t step = nyGcAllocSize((size_t)header->size);
    if (!step || step > (size_t)(end - ptr))
      break;
    uint8_t *obj = nyGcObjPtr(header);
    if (header->size >= sizeof(int64_t) &&
        *(int64_t *)(obj - sizeof(int64_t)) == tag) {
      if (UINT64_MAX - bytes < header->size)
        return UINT64_MAX;
      bytes += header->size;
    }
    ptr += step;
  }
  return bytes;
}

int64_t rt_gc_tag_bytes(int64_t tag_v) {
  int64_t tag = is_int(tag_v) ? rt_untag_v(tag_v) : tag_v;
  if (!gNyGc.initialized)
    nyGcInit();
  nyGcLock();
  uint64_t bytes = 0;
  if (gNyGc.enable_nursery) {
    bytes = nyGcRegionTagBytes(gNyGc.nursery_start, gNyGc.nursery_ptr, tag);
    uint64_t tenured =
        nyGcRegionTagBytes(gNyGc.tenured_start, gNyGc.tenured_free, tag);
    bytes = UINT64_MAX - bytes < tenured ? UINT64_MAX : bytes + tenured;
  }
  for (nyGcLargeObject_t *n = gNyGc.large_objects; n; n = n->next) {
    uint8_t *obj = nyGcObjPtr(n->header);
    if (n->header->size >= sizeof(int64_t) &&
        *(int64_t *)(obj - sizeof(int64_t)) == tag) {
      bytes = UINT64_MAX - bytes < n->header->size ? UINT64_MAX
                                                   : bytes + n->header->size;
    }
  }
  nyGcUnlock();
  return rt_tag_v((int64_t)(bytes > INT64_MAX ? INT64_MAX : bytes));
}

int64_t rt_gc_stat_raw(int64_t metric) {
  int64_t value = rt_gc_stat(rt_tag_v(metric));
  return is_int(value) ? rt_untag_v(value) : value;
}

int64_t rt_gc_tag_bytes_raw(int64_t tag) {
  int64_t value = rt_gc_tag_bytes(rt_tag_v(tag));
  return is_int(value) ? rt_untag_v(value) : value;
}

void nyGcWriteTelemetry(FILE *out) {
  if (!out)
    return;
  if (!gNyGc.initialized)
    nyGcInit();
  static const struct {
    const char *name;
    int64_t tag;
  } tags[] = {{"list", TAG_LIST},        {"tuple", TAG_TUPLE},
              {"dict", TAG_DICT},        {"string", TAG_STR},
              {"closure", TAG_CLOSURE},  {"bigint", TAG_BIGINT},
              {"bigfloat", TAG_BIGFLOAT}};
  nyGcLock();
  uint64_t heap_bytes = 0;
  if (gNyGc.enable_nursery)
    heap_bytes = (uint64_t)(gNyGc.nursery_ptr - gNyGc.nursery_start) +
                 (uint64_t)(gNyGc.tenured_free - gNyGc.tenured_start);
  for (nyGcLargeObject_t *n = gNyGc.large_objects; n; n = n->next)
    heap_bytes += n->total_size;
  fprintf(out, "runtime.gc.enabled=%s\n",
          gNyGc.enable_nursery ? "true" : "false");
  fprintf(out, "runtime.gc.heap_bytes=%" PRIu64 "\n", heap_bytes);
  fprintf(out, "runtime.gc.nursery_allocated_bytes=%zu\n",
          gNyGc.stats.nursery_allocated);
  fprintf(out, "runtime.gc.tenured_allocated_bytes=%zu\n",
          gNyGc.stats.tenured_allocated);
  fprintf(out, "runtime.gc.large_allocated_bytes=%zu\n",
          gNyGc.stats.large_allocated);
  fprintf(out, "runtime.gc.minor_collections=%zu\n",
          gNyGc.stats.nursery_collections);
  fprintf(out, "runtime.gc.major_collections=%zu\n",
          gNyGc.stats.tenured_collections);
  fprintf(out, "runtime.gc.objects_promoted=%zu\n",
          gNyGc.stats.objects_promoted);
  fprintf(out, "runtime.gc.objects_swept=%zu\n", gNyGc.stats.objects_swept);
  fprintf(out, "runtime.gc.bytes_freed=%zu\n", gNyGc.stats.bytes_freed);
  fprintf(out, "runtime.gc.last_pause_ns=%.0f\n",
          gNyGc.stats.last_pause_ms * 1000000.0);
  fprintf(out, "runtime.gc.total_pause_ns=%.0f\n",
          gNyGc.stats.total_pause_ms * 1000000.0);
  for (size_t i = 0; i < sizeof(tags) / sizeof(tags[0]); ++i) {
    uint64_t bytes = 0;
    if (gNyGc.enable_nursery) {
      bytes = nyGcRegionTagBytes(gNyGc.nursery_start, gNyGc.nursery_ptr,
                                 tags[i].tag);
      uint64_t tenured = nyGcRegionTagBytes(gNyGc.tenured_start,
                                            gNyGc.tenured_free, tags[i].tag);
      bytes = UINT64_MAX - bytes < tenured ? UINT64_MAX : bytes + tenured;
    }
    for (nyGcLargeObject_t *n = gNyGc.large_objects; n; n = n->next) {
      uint8_t *obj = nyGcObjPtr(n->header);
      if (n->header->size >= sizeof(int64_t) &&
          *(int64_t *)(obj - sizeof(int64_t)) == tags[i].tag)
        bytes = UINT64_MAX - bytes < n->header->size ? UINT64_MAX
                                                     : bytes + n->header->size;
    }
    fprintf(out, "runtime.gc.tag.%s_bytes=%" PRIu64 "\n", tags[i].name, bytes);
  }
  nyGcUnlock();
}
