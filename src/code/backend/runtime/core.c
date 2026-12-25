/*
 * Runtime core: NyValue constructors, tagged-value ops, type checks,
 * comparison, hashing, printing, and the shared runtime dispatch table.
 */
#include "base/common.h"
#include "code/backend/runtime/shared.h"
#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <setjmp.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifndef _WIN32
#include <unistd.h>
#endif
#if defined(__linux__)
#include <sys/mman.h>
#endif
#ifdef _WIN32
#include <io.h>
#endif
#if defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||             \
    defined(_M_IX86)
#include <immintrin.h>
#define NY_DICT_USE_SSE2 1
#endif

__thread uintptr_t rt_float_cache_keys[RT_FLOAT_CACHE_SIZE] = {0};
__thread uintptr_t rt_non_float_cache_keys[RT_FLOAT_CACHE_SIZE] = {0};
__thread uintptr_t rt_const_str_cache_keys[RT_CONST_STR_CACHE_SIZE];
__thread uintptr_t rt_non_str_cache_keys[RT_NON_STR_CACHE_SIZE];

extern int64_t rt_lt(int64_t a, int64_t b);
extern int64_t rt_bigint_add(int64_t a, int64_t b);
extern int64_t rt_bigint_sub(int64_t a, int64_t b);
extern int64_t rt_bigint_mul(int64_t a, int64_t b);
extern int64_t rt_bigint_div(int64_t a, int64_t b);
extern int64_t rt_bigint_mod(int64_t a, int64_t b);
extern int64_t rt_bigint_from_i64_raw(int64_t value);
extern int64_t rt_magic_tbuf_elem_size(int64_t v);
static bool rt_word_is_plain_scalar(int64_t value);
static int64_t rt_cstr_scalar_len(int64_t str_v);
static int64_t rt_cstr_scalar_at(int64_t str_v, int64_t idx_v, bool checked);

/*
 * Raw typed buffers have no managed-heap header, so probing arbitrary dynamic
 * pointers for the 32-byte tbuf header is unsafe. Keep provenance for the
 * handles created by the raw allocator and only decode headers for registered
 * data pointers. A tbuf released through free_raw is removed from this bounded
 * registry; tombstones preserve open-addressing probe chains.
 * The registry covers transient compiler-generated buffers as well as
 * long-lived containers.
 *
 * It is a chain of fixed-size open-addressing segments.  A single 2^22-slot
 * table used to be the whole registry: a program that keeps its lists alive
 * (the default heap policy never reclaims them) filled it after about four
 * million allocations, registration then failed silently, and every list
 * created afterwards was read as a plain integer.  A segment stops taking
 * fresh slots at three quarters full, so probes stay short, and the next
 * segment is allocated on demand.
 */
#define RT_TBUF_HANDLE_LIMIT (1u << 22)
#define RT_TBUF_HANDLE_SEGMENTS 256u
#define RT_TBUF_HANDLE_SEGMENT_FILL ((RT_TBUF_HANDLE_LIMIT / 4u) * 3u)
static _Atomic(uintptr_t) rt_tbuf_handles_first[RT_TBUF_HANDLE_LIMIT];
static _Atomic(_Atomic(uintptr_t) *) rt_tbuf_segments[RT_TBUF_HANDLE_SEGMENTS];
static _Atomic(uint32_t) rt_tbuf_segment_used[RT_TBUF_HANDLE_SEGMENTS];
static _Atomic(uint32_t) rt_tbuf_segment_count = 1;
#define RT_TBUF_HANDLE_FLAG_MASK ((uintptr_t)0x07u)
#define RT_TBUF_HANDLE_FREEABLE ((uintptr_t)0x01u)
#define RT_TBUF_HANDLE_STATIC ((uintptr_t)0x02u)
#define RT_TBUF_HANDLE_TOMBSTONE ((uintptr_t)0x03u)

/*
 * Direct-mapped read cache for the registry; rt_tbuf_check remains the sole
 * magic-header authority. This keeps the O(N) atomic probe (up to 2^22
 * slots) out of typed element access. Each cache slot has a generation
 * shared by all threads: releasing a tbuf advances the generation of the
 * slot its address maps to, so every thread drops that entry (and only that
 * one) before using it. A single global epoch used to wipe all 4096 entries
 * of every thread on each release; a UI frame frees lists all the time, so
 * the cache was nearly always empty.
 */
#define RT_TBUF_HANDLE_CACHE_BITS 12
#define RT_TBUF_HANDLE_CACHE_SIZE (1u << RT_TBUF_HANDLE_CACHE_BITS)
#define RT_TBUF_HANDLE_CACHE_MASK (RT_TBUF_HANDLE_CACHE_SIZE - 1u)
static __thread uintptr_t rt_tbuf_handle_cache[RT_TBUF_HANDLE_CACHE_SIZE];
static __thread uint32_t rt_tbuf_handle_cache_gen[RT_TBUF_HANDLE_CACHE_SIZE];
static __thread uintptr_t rt_tbuf_neg_cache[RT_TBUF_HANDLE_CACHE_SIZE];
static __thread uint32_t rt_tbuf_neg_cache_gen[RT_TBUF_HANDLE_CACHE_SIZE];
static _Atomic uint32_t rt_tbuf_handle_slot_gen[RT_TBUF_HANDLE_CACHE_SIZE];
/*
 * Repeated typed indexing commonly uses one buffer for an entire hot loop.
 */
static __thread uintptr_t rt_tbuf_last_fast_handle;
static __thread uint32_t rt_tbuf_last_fast_gen;

rt_oracle_range_t g_rt_oracle_snapshot[RT_ORACLE_SNAPSHOT_MAX] = {{0, 0}};
uint8_t g_rt_oracle_snapshot_stable[RT_ORACLE_SNAPSHOT_MAX];
uint32_t g_rt_oracle_snapshot_count = 0;
rt_oracle_range_t g_rt_oracle_extra[RT_ORACLE_EXTRA_MAX] = {{0, 0}};
_Atomic uint32_t g_rt_oracle_extra_count = 0;
_Atomic uintptr_t g_rt_oracle_lo = UINTPTR_MAX;
_Atomic uintptr_t g_rt_oracle_hi = 0;
_Atomic uint32_t g_rt_oracle_ready = 0;
_Atomic uint32_t g_rt_oracle_pending = 0;
_Atomic uint32_t g_rt_oracle_full = 0;
static atomic_flag g_rt_oracle_extra_lock = ATOMIC_FLAG_INIT;
static atomic_flag g_rt_oracle_init_lock = ATOMIC_FLAG_INIT;
const uintptr_t g_rt_oracle_gap = RT_ORACLE_GAP_DEFAULT;
RT_TLS uint32_t g_rt_oracle_recent_range[4];

int rt_map_oracle_check_slow(uintptr_t p, size_t n) {
  if (p < 0x1000 || n == 0)
    return 0;
  if (p > UINTPTR_MAX - n)
    return 0;
  uintptr_t e = p + n - 1;
  if (!atomic_load_explicit(&g_rt_oracle_ready, memory_order_acquire)) {
    uint32_t pre_n =
        atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_acquire);
    if (rt_oracle_extra_contains(p, e, pre_n))
      return 1;
    if (atomic_fetch_add_explicit(&g_rt_oracle_pending, 1,
                                  memory_order_relaxed) <
        RT_ORACLE_LAZY_THRESHOLD)
      return 0;
    rt_map_oracle_init();
  }
  uint32_t cnt = g_rt_oracle_snapshot_count;
  if (cnt) {
    for (uint32_t k = 0; k < 4u; ++k) {
      uint32_t idx = g_rt_oracle_recent_range[k];
      if (idx < cnt && p >= g_rt_oracle_snapshot[idx].start &&
          e < g_rt_oracle_snapshot[idx].end &&
          (g_rt_oracle_snapshot_stable[idx] || (p >> 12) == (e >> 12)))
        return 1;
    }
  }
  uintptr_t gap = g_rt_oracle_gap;
  uintptr_t lo = atomic_load_explicit(&g_rt_oracle_lo, memory_order_acquire);
  uintptr_t hi = atomic_load_explicit(&g_rt_oracle_hi, memory_order_acquire);
  if (cnt && e < lo && lo - e > gap)
    return -1;
  if (cnt && p > hi && p - hi > gap)
    return -1;
  uint32_t extra_n =
      atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_acquire);
  if (rt_oracle_extra_contains(p, e, extra_n))
    return 1;
  if (cnt == 0)
    return 0;
  uint32_t lo2 = 0, hi2 = cnt;
  while (lo2 < hi2) {
    uint32_t mid = lo2 + (hi2 - lo2) / 2;
    if (g_rt_oracle_snapshot[mid].start <= p)
      lo2 = mid + 1;
    else
      hi2 = mid;
  }
  if (lo2 > 0) {
    const rt_oracle_range_t *r = &g_rt_oracle_snapshot[lo2 - 1];
    if (e < r->end) {
      if (!g_rt_oracle_snapshot_stable[lo2 - 1] && (p >> 12) != (e >> 12))
        return 0;
      g_rt_oracle_recent_range[3] = g_rt_oracle_recent_range[2];
      g_rt_oracle_recent_range[2] = g_rt_oracle_recent_range[1];
      g_rt_oracle_recent_range[1] = g_rt_oracle_recent_range[0];
      g_rt_oracle_recent_range[0] = lo2 - 1;
      return 1;
    }
    if (lo2 >= cnt || p <= r->end || e >= g_rt_oracle_snapshot[lo2].start)
      return 0;
    return 0;
  }
  return 0;
}

#ifdef __linux__
static bool rt_map_parse_hex(const char **cursor, uintptr_t *value) {
  const char *p = *cursor;
  uintptr_t result = 0;
  bool seen = false;
  for (;;) {
    unsigned char c = (unsigned char)*p;
    unsigned digit;
    if (c >= '0' && c <= '9')
      digit = c - '0';
    else if (c >= 'a' && c <= 'f')
      digit = c - 'a' + 10;
    else if (c >= 'A' && c <= 'F')
      digit = c - 'A' + 10;
    else
      break;
    if (result > (UINTPTR_MAX >> 4))
      return false;
    result = (result << 4) | digit;
    seen = true;
    ++p;
  }
  if (!seen)
    return false;
  *cursor = p;
  *value = result;
  return true;
}

/*
 * Only the address range and readable permission are needed from maps.
 */
static bool rt_map_parse_readable_line(const char *line,
                                       rt_oracle_range_t *range) {
  const char *p = line;
  uintptr_t start, end;
  if (!rt_map_parse_hex(&p, &start) || *p++ != '-' ||
      !rt_map_parse_hex(&p, &end) || (*p != ' ' && *p != '\t'))
    return false;
  while (*p == ' ' || *p == '\t')
    ++p;
  if (*p != 'r' || end <= start)
    return false;
  range->start = start;
  range->end = end;
  return true;
}

/*
 * Whether a /proc/self/maps line names a mapping that is never unmapped
 * while the process runs: a file mapping, the main stack or the vDSO.
 */
static bool rt_map_line_stable(const char *line) {
  /*
   * Fields: range perms offset dev inode [path].
   */
  const char *p = line;
  for (int field = 0; field < 5; ++field) {
    while (*p && *p != ' ' && *p != '\t')
      ++p;
    while (*p == ' ' || *p == '\t')
      ++p;
  }
  if (*p == '\0' || *p == '\n')
    return false; /* anonymous */
  if (*p == '/')
    return true;
  return strncmp(p, "[stack]", 7) == 0 || strncmp(p, "[vdso]", 6) == 0 ||
         strncmp(p, "[vvar]", 6) == 0;
}
#endif

static void rt_map_oracle_expand_bounds(uintptr_t start, uintptr_t end);

void rt_map_oracle_init(void) {
  if (atomic_load_explicit(&g_rt_oracle_ready, memory_order_acquire))
    return;
  while (atomic_flag_test_and_set_explicit(&g_rt_oracle_init_lock,
                                           memory_order_acquire)) {
  }
  if (atomic_load_explicit(&g_rt_oracle_ready, memory_order_relaxed)) {
    atomic_flag_clear_explicit(&g_rt_oracle_init_lock, memory_order_release);
    return;
  }
#ifdef __linux__
  FILE *f = fopen("/proc/self/maps", "r");
  if (f) {
    char line[512];
    uint32_t n = 0;
    while (n < RT_ORACLE_SNAPSHOT_MAX && fgets(line, sizeof line, f)) {
      rt_oracle_range_t range;
      if (rt_map_parse_readable_line(line, &range)) {
        g_rt_oracle_snapshot_stable[n] = rt_map_line_stable(line) ? 1 : 0;
        g_rt_oracle_snapshot[n++] = range;
      }
    }
    /*
     * A truncated or failed snapshot cannot prove gaps or outer bounds.
     */
    if (ferror(f) || n == RT_ORACLE_SNAPSHOT_MAX)
      n = 0;
    fclose(f);
    for (uint32_t i = 1; i < n; ++i) {
      rt_oracle_range_t t = g_rt_oracle_snapshot[i];
      uint8_t t_stable = g_rt_oracle_snapshot_stable[i];
      uint32_t j = i;
      while (j > 0 && g_rt_oracle_snapshot[j - 1].start > t.start) {
        g_rt_oracle_snapshot[j] = g_rt_oracle_snapshot[j - 1];
        g_rt_oracle_snapshot_stable[j] = g_rt_oracle_snapshot_stable[j - 1];
        j--;
      }
      g_rt_oracle_snapshot[j] = t;
      g_rt_oracle_snapshot_stable[j] = t_stable;
    }
    /*
     * Merge touching ranges of the same kind only, so a stable range never
     * absorbs anonymous memory next to it.
     */
    uint32_t m = 0;
    for (uint32_t i = 0; i < n; ++i) {
      if (m > 0 &&
          g_rt_oracle_snapshot[i].start <= g_rt_oracle_snapshot[m - 1].end &&
          g_rt_oracle_snapshot_stable[i] ==
              g_rt_oracle_snapshot_stable[m - 1]) {
        if (g_rt_oracle_snapshot[i].end > g_rt_oracle_snapshot[m - 1].end)
          g_rt_oracle_snapshot[m - 1].end = g_rt_oracle_snapshot[i].end;
      } else {
        g_rt_oracle_snapshot_stable[m] = g_rt_oracle_snapshot_stable[i];
        g_rt_oracle_snapshot[m++] = g_rt_oracle_snapshot[i];
      }
    }
    g_rt_oracle_snapshot_count = m;
    if (m) {
      rt_map_oracle_expand_bounds(g_rt_oracle_snapshot[0].start,
                                  g_rt_oracle_snapshot[m - 1].end);
    }
  }
#endif
  atomic_store_explicit(&g_rt_oracle_ready, 1, memory_order_release);
  atomic_flag_clear_explicit(&g_rt_oracle_init_lock, memory_order_release);
}

__thread rt_probe_cache_entry_t g_rt_probe_cache[RT_PROBE_CACHE_WAYS];
__thread uint32_t g_rt_probe_cache_next;
__thread rt_oracle_extra_hint_t g_rt_oracle_extra_hints[RT_ORACLE_EXTRA_HINTS];

static void rt_map_oracle_expand_bounds(uintptr_t start, uintptr_t end) {
  uintptr_t cur = atomic_load_explicit(&g_rt_oracle_hi, memory_order_relaxed);
  while (end > cur) {
    if (atomic_compare_exchange_weak_explicit(&g_rt_oracle_hi, &cur, end,
                                              memory_order_release,
                                              memory_order_relaxed))
      break;
  }
  cur = atomic_load_explicit(&g_rt_oracle_lo, memory_order_relaxed);
  while (start < cur) {
    if (atomic_compare_exchange_weak_explicit(&g_rt_oracle_lo, &cur, start,
                                              memory_order_release,
                                              memory_order_relaxed))
      break;
  }
}

_Atomic(_Atomic(uint64_t) *) g_rt_oracle_pages[1u << RT_ORACLE_PAGE_ROOT_BITS];

/*
 * Set the bit of every page in [s, e); both are page aligned.
 */
static __thread uintptr_t rt_oracle_mark_last_s = 0, rt_oracle_mark_last_e = 0;
#define last_s rt_oracle_mark_last_s
#define last_e rt_oracle_mark_last_e
static bool rt_map_oracle_mark_pages(uintptr_t s, uintptr_t e) {
  if (s >= last_s && e <= last_e)
    return true;
  uintptr_t page = s >> 12, end = e >> 12;
  while (page < end) {
    uintptr_t root = page >> RT_ORACLE_PAGE_LEAF_BITS;
    if (root >> RT_ORACLE_PAGE_ROOT_BITS)
      return false;
    _Atomic(uint64_t) *leaf =
        atomic_load_explicit(&g_rt_oracle_pages[root], memory_order_acquire);
    if (!leaf) {
      _Atomic(uint64_t) *fresh =
          calloc(RT_ORACLE_PAGE_LEAF_WORDS, sizeof(*fresh));
      if (!fresh)
        return false;
      _Atomic(uint64_t) *expected = NULL;
      /*
       * Failure consumes the winner's published leaf through `expected`, so
       * acquire failure ordering requires an acq_rel success ordering.
       */
      if (atomic_compare_exchange_strong_explicit(
              &g_rt_oracle_pages[root], &expected, fresh, memory_order_acq_rel,
              memory_order_acquire)) {
        leaf = fresh;
      } else {
        free(fresh);
        leaf = expected;
      }
    }
    uintptr_t leaf_end = (root + 1u) << RT_ORACLE_PAGE_LEAF_BITS;
    uintptr_t stop = end < leaf_end ? end : leaf_end;
    while (page < stop) {
      uintptr_t bit = page & ((1u << RT_ORACLE_PAGE_LEAF_BITS) - 1u);
      uintptr_t room = 64u - (bit & 63u);
      uintptr_t take = stop - page < room ? stop - page : room;
      uint64_t mask = take == 64u ? ~UINT64_C(0)
                                  : ((UINT64_C(1) << take) - 1u) << (bit & 63u);
      if ((atomic_load_explicit(&leaf[bit >> 6], memory_order_relaxed) &
           mask) != mask)
        atomic_fetch_or_explicit(&leaf[bit >> 6], mask, memory_order_relaxed);
      page += take;
    }
  }
  last_s = s;
  last_e = e;
  return true;
}
#undef last_s
#undef last_e

static __thread uintptr_t rt_oracle_dedup_s[RT_ORACLE_DEDUP];
static __thread uintptr_t rt_oracle_dedup_e[RT_ORACLE_DEDUP];
static __thread uint32_t rt_oracle_dedup_idx;
static _Atomic uint64_t g_rt_oracle_forget_gen = 0;
static __thread uint64_t rt_oracle_dedup_gen = 0;

static _Atomic int g_oracle_dedup_first_disabled = -1;
static inline bool rt_oracle_dedup_first_enabled(void) {
  if (__builtin_expect(g_oracle_dedup_first_disabled < 0, 0)) {
    const char *e = getenv("NYTRIX_NO_ORACLE_DEDUP_FIRST");
    g_oracle_dedup_first_disabled = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
  }
  return g_oracle_dedup_first_disabled == 0;
}

/*
 * Both range endpoints are protected by this lock. In particular, a reader
 * must not combine a recycled slot's old start with its new end. Small probes
 * use the atomic page bitmap and never take the lock.
 */
static void rt_oracle_extra_lock(void) {
  while (atomic_flag_test_and_set_explicit(&g_rt_oracle_extra_lock,
                                           memory_order_acquire)) {
  }
}

static void rt_oracle_extra_unlock(void) {
  atomic_flag_clear_explicit(&g_rt_oracle_extra_lock, memory_order_release);
}

int rt_oracle_extra_contains_large(uintptr_t p, uintptr_t e) {
  int found = 0;
  rt_oracle_extra_lock();
  uint32_t cnt =
      atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_relaxed);
  for (uint32_t i = 0; i < cnt; ++i) {
    const rt_oracle_range_t *r = &g_rt_oracle_extra[i];
    if (r->end && p >= r->start && e < r->end) {
      found = 1;
      break;
    }
  }
  rt_oracle_extra_unlock();
  return found;
}

static bool rt_oracle_page_range(uintptr_t start, size_t size,
                                 uintptr_t *s, uintptr_t *e) {
  if (!start || !size || (uintptr_t)size > UINTPTR_MAX - start ||
      start + (uintptr_t)size > UINTPTR_MAX - 4095u)
    return false;
  *s = start & ~(uintptr_t)4095u;
  *e = (start + (uintptr_t)size + 4095u) & ~(uintptr_t)4095u;
  return *e > *s;
}

void rt_map_oracle_add(uintptr_t start, size_t size) {
  uintptr_t s, e;
  if (!rt_oracle_page_range(start, size, &s, &e))
    return;
  uintptr_t *dedup_s = rt_oracle_dedup_s, *dedup_e = rt_oracle_dedup_e;
#define dedup_idx rt_oracle_dedup_idx
  bool dedup_first = rt_oracle_dedup_first_enabled();
  uint64_t fg = atomic_load_explicit(&g_rt_oracle_forget_gen,
                                     memory_order_acquire);
  if (__builtin_expect(rt_oracle_dedup_gen != fg, 0)) {
    for (uint32_t i = 0; i < RT_ORACLE_DEDUP; ++i)
      dedup_s[i] = dedup_e[i] = 0;
    rt_oracle_mark_last_s = rt_oracle_mark_last_e = 0;
    rt_oracle_dedup_gen = fg;
  }
  if (dedup_first) {
    uint32_t recent = (dedup_idx - 1u) % RT_ORACLE_DEDUP;
    if (dedup_e[recent] && s >= dedup_s[recent] && e <= dedup_e[recent])
      return;
    for (uint32_t i = 0; i < RT_ORACLE_DEDUP; ++i)
      if (dedup_e[i] && s >= dedup_s[i] && e <= dedup_e[i])
        return;
  }
  rt_map_oracle_expand_bounds(s, e);
  bool marked = rt_map_oracle_mark_pages(s, e);
  if (!marked)
    atomic_store_explicit(&g_rt_oracle_full, 1, memory_order_release);
  uint32_t recent = (dedup_idx - 1u) % RT_ORACLE_DEDUP;
  if (!dedup_first && dedup_e[recent] && s >= dedup_s[recent] &&
      e <= dedup_e[recent])
    return;
  for (uint32_t i = 0; i < RT_ORACLE_DEDUP; ++i) {
    if (!dedup_first && dedup_e[i] && s >= dedup_s[i] && e <= dedup_e[i])
      return;
    if (dedup_s[i] >= s && dedup_e[i] && dedup_e[i] <= e)
      dedup_s[i] = dedup_e[i] = 0;
  }
  /*
   * Do not memoize a failed bitmap registration.
   */
  if (marked) {
    uint32_t slot = dedup_idx++ % RT_ORACLE_DEDUP;
    dedup_s[slot] = s;
    dedup_e[slot] = e;
  }
  /*
   * Ordinary spans use the bitmap exclusively. Spending one global range
   * slot per small allocation exhausted the table after 256 distinct pages.
   */
  if (e - s <= (uintptr_t)65u * 4096u)
    return;

  rt_oracle_extra_lock();
  uint32_t cnt =
      atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_relaxed);
  uint32_t available = cnt;
  for (uint32_t i = 0; i < cnt; ++i) {
    const rt_oracle_range_t *r = &g_rt_oracle_extra[i];
    if (!r->end) {
      if (available == cnt)
        available = i;
    } else if (s >= r->start && e <= r->end) {
      rt_oracle_extra_unlock();
      return;
    }
  }
  if (available < RT_ORACLE_EXTRA_MAX) {
    g_rt_oracle_extra[available] = (rt_oracle_range_t){s, e};
    if (available == cnt)
      atomic_store_explicit(&g_rt_oracle_extra_count, cnt + 1,
                            memory_order_release);
  } else {
    atomic_store_explicit(&g_rt_oracle_full, 1, memory_order_release);
  }
  rt_oracle_extra_unlock();
}
#undef dedup_idx

/*
 * The table and the page bitmap only ever grew, so a freed block kept
 * answering "mapped" after the C allocator returned it to the kernel (large
 * blocks are mappings of their own). A probe of the word just before a live
 * block that starts a fresh mapping then read the unmapped page before it:
 * rt_is_sso_string checks p - 32, which crashed for such blocks.
 */
void rt_map_oracle_forget(uintptr_t start, size_t size) {
  uintptr_t s, e;
  if (!rt_oracle_page_range(start, size, &s, &e))
    return;
  /*
   * Clearing shared pages can remove coverage of a still-live neighbour.
   * Disable gap-based negative answers rather than claim it is unmapped.
   */
  atomic_store_explicit(&g_rt_oracle_full, 1, memory_order_release);
  /*
   * Pages shared with a live neighbour lose their bit too; probes of those
   * then take the exact path, which is slower but correct.
   */
  for (uintptr_t page = s >> 12; page < (e >> 12);) {
    uintptr_t root = page >> RT_ORACLE_PAGE_LEAF_BITS;
    uintptr_t leaf_end = (root + 1u) << RT_ORACLE_PAGE_LEAF_BITS;
    uintptr_t stop = (e >> 12) < leaf_end ? (e >> 12) : leaf_end;
    _Atomic(uint64_t) *leaf =
        root < (1u << RT_ORACLE_PAGE_ROOT_BITS)
            ? atomic_load_explicit(&g_rt_oracle_pages[root],
                                   memory_order_acquire)
            : NULL;
    if (!leaf) {
      page = stop;
      continue;
    }
    while (page < stop) {
      uintptr_t bit = page & ((1u << RT_ORACLE_PAGE_LEAF_BITS) - 1u);
      uintptr_t room = 64u - (bit & 63u);
      uintptr_t take = stop - page < room ? stop - page : room;
      uint64_t mask = take == 64u ? ~UINT64_C(0)
                                  : ((UINT64_C(1) << take) - 1u) << (bit & 63u);
      atomic_fetch_and_explicit(&leaf[bit >> 6], ~mask, memory_order_release);
      page += take;
    }
  }
  /*
   * This thread's memos would skip re-registering the range.
   */
  if (rt_oracle_mark_last_e > s && rt_oracle_mark_last_s < e)
    rt_oracle_mark_last_s = rt_oracle_mark_last_e = 0;
  for (uint32_t i = 0; i < RT_ORACLE_DEDUP; ++i)
    if (rt_oracle_dedup_e[i] > s && rt_oracle_dedup_s[i] < e)
      rt_oracle_dedup_s[i] = rt_oracle_dedup_e[i] = 0;
  /*
   * Any overlap invalidates a positive range proof, not just complete
   * containment. Recycle the now-empty slot under the reader/writer lock.
   */
  rt_oracle_extra_lock();
  uint32_t cnt =
      atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_relaxed);
  for (uint32_t i = 0; i < cnt; ++i)
    if (g_rt_oracle_extra[i].end > s && g_rt_oracle_extra[i].start < e)
      g_rt_oracle_extra[i].end = 0;
  rt_oracle_extra_unlock();
  atomic_fetch_add_explicit(&g_rt_oracle_forget_gen, 1, memory_order_release);
}

static _Atomic(uintptr_t) *rt_tbuf_segment(uint32_t index) {
  if (index == 0)
    return rt_tbuf_handles_first;
  if (index >= RT_TBUF_HANDLE_SEGMENTS)
    return NULL;
  return atomic_load_explicit(&rt_tbuf_segments[index], memory_order_acquire);
}

/*
 * Returns segment `index`, allocating it when it is the next one in the chain.
 * Zeroed pages are committed lazily, so an untouched segment costs no memory.
 */
static _Atomic(uintptr_t) *rt_tbuf_segment_ensure(uint32_t index) {
  _Atomic(uintptr_t) *seg = rt_tbuf_segment(index);
  if (seg || index == 0 || index >= RT_TBUF_HANDLE_SEGMENTS)
    return seg;
  _Atomic(uintptr_t) *fresh =
      (_Atomic(uintptr_t) *)calloc(RT_TBUF_HANDLE_LIMIT, sizeof(uintptr_t));
  if (!fresh)
    return NULL;
  _Atomic(uintptr_t) *expected = NULL;
  if (!atomic_compare_exchange_strong_explicit(
          &rt_tbuf_segments[index], &expected, fresh, memory_order_acq_rel,
          memory_order_acquire)) {
    free(fresh);
    fresh = expected;
  }
  uint32_t count =
      atomic_load_explicit(&rt_tbuf_segment_count, memory_order_acquire);
  while (count < index + 1u &&
         !atomic_compare_exchange_weak_explicit(
             &rt_tbuf_segment_count, &count, index + 1u, memory_order_acq_rel,
             memory_order_acquire)) {
  }
  return fresh;
}

static size_t rt_tbuf_handle_slot(uintptr_t data) {
  /*
   * Lists allocated together sit together in memory; keep them near each
   * other in the table, but not in one run. The 64-byte granules of a 4 KiB
   * page map to one 64-slot run (a list block is at least 96 bytes, so
   * neighbours get distinct slots and share the run's cache lines), and
   * pages map to runs through a multiplicative hash. Mapping every granule
   * to the next slot made densely packed lists one probe chain as long as
   * all of them, and each insert or miss walked it to the end. A scattering
   * hash instead put every list on its own page of the 32 MiB table.
   */
  uint64_t page = (uint64_t)data >> 12;
  uint64_t run = (page * UINT64_C(0x9E3779B97F4A7C15)) >> (64u - 16u);
  return (size_t)((run << 6) | (((uint64_t)data >> 6) & 63u)) &
         (RT_TBUF_HANDLE_LIMIT - 1u);
}

static size_t rt_tbuf_handle_cache_slot(uintptr_t data) {
  return ((data >> 4) ^ (data >> 12) ^ (data >> 21)) &
         RT_TBUF_HANDLE_CACHE_MASK;
}

static void rt_tbuf_cache_handle(uintptr_t data) {
  size_t slot = rt_tbuf_handle_cache_slot(data);
  uint32_t gen =
      atomic_fetch_add_explicit(&rt_tbuf_handle_slot_gen[slot], 1u,
                                memory_order_acq_rel) +
      1u;
  rt_tbuf_handle_cache_gen[slot] = gen;
  rt_tbuf_handle_cache[slot] = data;
  rt_tbuf_neg_cache[slot] = 0;
  rt_tbuf_last_fast_handle = data;
  rt_tbuf_last_fast_gen = gen;
}

static inline bool rt_tbuf_neg_cache_hit(uintptr_t data) {
  size_t slot = rt_tbuf_handle_cache_slot(data);
  return rt_tbuf_neg_cache[slot] == data &&
         rt_tbuf_neg_cache_gen[slot] ==
             atomic_load_explicit(&rt_tbuf_handle_slot_gen[slot],
                                  memory_order_acquire);
}

/*
 * 1 = cached handle, 0 = cached non-handle, -1 = not cached.
 */
static inline int rt_tbuf_probe_cache(uintptr_t data) {
  size_t slot = rt_tbuf_handle_cache_slot(data);
  uint32_t gen =
      atomic_load_explicit(&rt_tbuf_handle_slot_gen[slot], memory_order_acquire);
  if (rt_tbuf_last_fast_handle == data && rt_tbuf_last_fast_gen == gen)
    return 1;
  if (rt_tbuf_handle_cache[slot] == data && rt_tbuf_handle_cache_gen[slot] == gen)
    return 1;
  if (rt_tbuf_neg_cache[slot] == data && rt_tbuf_neg_cache_gen[slot] == gen)
    return 0;
  return -1;
}

static inline void rt_tbuf_neg_cache_store(uintptr_t data) {
  size_t slot = rt_tbuf_handle_cache_slot(data);
  rt_tbuf_neg_cache_gen[slot] = atomic_load_explicit(
      &rt_tbuf_handle_slot_gen[slot], memory_order_acquire);
  rt_tbuf_neg_cache[slot] = data;
}

/*
 * Whether `data` is in this thread's cache and has not been released since
 * it was put there.
 */
static inline bool rt_tbuf_cache_hit(uintptr_t data) {
  size_t slot = rt_tbuf_handle_cache_slot(data);
  uint32_t gen =
      atomic_load_explicit(&rt_tbuf_handle_slot_gen[slot], memory_order_acquire);
  if (rt_tbuf_last_fast_handle == data && rt_tbuf_last_fast_gen == gen)
    return true;
  if (rt_tbuf_handle_cache[slot] != data ||
      rt_tbuf_handle_cache_gen[slot] != gen)
    return false;
  rt_tbuf_last_fast_handle = data;
  rt_tbuf_last_fast_gen = gen;
  return true;
}

static bool rt_tbuf_header_valid(const int64_t *header);

/*
 * Finds `data` in one segment. Returns its slot, or SIZE_MAX when the probe
 * chain ends at an empty slot first.
 */
static size_t rt_tbuf_segment_find(_Atomic(uintptr_t) *seg, uintptr_t data) {
  size_t start = rt_tbuf_handle_slot(data);
  for (size_t probe = 0; probe < RT_TBUF_HANDLE_LIMIT; ++probe) {
    size_t i = (start + probe) & (RT_TBUF_HANDLE_LIMIT - 1u);
    uintptr_t seen = atomic_load_explicit(&seg[i], memory_order_acquire);
    if (!seen)
      return SIZE_MAX;
    if ((seen & ~RT_TBUF_HANDLE_FLAG_MASK) == data &&
        (seen & RT_TBUF_HANDLE_FLAG_MASK) != 0)
      return i;
  }
  return SIZE_MAX;
}

/*
 * Tries to store `value` in one segment: a tombstone on the probe chain is
 * reused, a fresh slot is taken only while the segment is under its fill
 * limit (`force` lifts that limit for the last resort).
 */
static bool rt_tbuf_segment_insert(uint32_t index, _Atomic(uintptr_t) *seg,
                                   uintptr_t data, uintptr_t value,
                                   bool force) {
  size_t start = rt_tbuf_handle_slot(data);
  size_t first_tombstone = SIZE_MAX;
  for (size_t probe = 0; probe < RT_TBUF_HANDLE_LIMIT; ++probe) {
    size_t i = (start + probe) & (RT_TBUF_HANDLE_LIMIT - 1u);
    uintptr_t seen = atomic_load_explicit(&seg[i], memory_order_acquire);
    if (seen == RT_TBUF_HANDLE_TOMBSTONE && first_tombstone == SIZE_MAX)
      first_tombstone = i;
    if (seen != 0)
      continue;
    if (first_tombstone == SIZE_MAX && !force &&
        atomic_load_explicit(&rt_tbuf_segment_used[index],
                             memory_order_relaxed) >=
            RT_TBUF_HANDLE_SEGMENT_FILL)
      return false;
    size_t insert_at = first_tombstone == SIZE_MAX ? i : first_tombstone;
    uintptr_t expected =
        first_tombstone == SIZE_MAX ? 0 : RT_TBUF_HANDLE_TOMBSTONE;
    if (atomic_compare_exchange_strong_explicit(&seg[insert_at], &expected,
                                                value, memory_order_acq_rel,
                                                memory_order_acquire)) {
      if (first_tombstone == SIZE_MAX)
        atomic_fetch_add_explicit(&rt_tbuf_segment_used[index], 1,
                                  memory_order_relaxed);
      return true;
    }
    /*
     * A concurrent insertion/removal changed the probe chain; restart.
     */
    probe = (size_t)-1;
    first_tombstone = SIZE_MAX;
  }
  if (first_tombstone != SIZE_MAX) {
    uintptr_t expected = RT_TBUF_HANDLE_TOMBSTONE;
    return atomic_compare_exchange_strong_explicit(
        &seg[first_tombstone], &expected, value, memory_order_acq_rel,
        memory_order_acquire);
  }
  return false;
}

/*
 * Pages that ever held a registered typed-buffer payload, as a two-level
 * bitmap (one 32 KiB leaf per GiB touched). Lookups of other words (strings,
 * floats, dictionaries) are by far the common case in a UI frame, and each
 * used to probe every registry segment before answering no. A clear bit is a
 * definite no; bits are never cleared, so a set bit only means "search".
 */
#define RT_TBUF_PAGE_ROOT_BITS 17u
#define RT_TBUF_PAGE_LEAF_BITS 18u
static _Atomic(_Atomic(uint64_t) *) rt_tbuf_pages[1u << RT_TBUF_PAGE_ROOT_BITS];

static void rt_tbuf_mark_page(uintptr_t data) {
  uintptr_t page = data >> 12;
  uintptr_t root = page >> RT_TBUF_PAGE_LEAF_BITS;
  if (root >> RT_TBUF_PAGE_ROOT_BITS)
    return;
  _Atomic(uint64_t) *leaf =
      atomic_load_explicit(&rt_tbuf_pages[root], memory_order_acquire);
  if (!leaf) {
    _Atomic(uint64_t) *fresh =
        calloc((1u << RT_TBUF_PAGE_LEAF_BITS) / 64u, sizeof(*fresh));
    if (!fresh)
      return;
    _Atomic(uint64_t) *expected = NULL;
    if (atomic_compare_exchange_strong_explicit(&rt_tbuf_pages[root], &expected,
                                                fresh, memory_order_acq_rel,
                                                memory_order_acquire)) {
      leaf = fresh;
    } else {
      free(fresh);
      leaf = expected;
    }
  }
  uintptr_t bit = page & ((1u << RT_TBUF_PAGE_LEAF_BITS) - 1u);
  _Atomic(uint64_t) *word = &leaf[bit >> 6];
  uint64_t mask = UINT64_C(1) << (bit & 63u);
  if (!(atomic_load_explicit(word, memory_order_relaxed) & mask))
    atomic_fetch_or_explicit(word, mask, memory_order_release);
}

/*
 * False when no typed buffer was ever registered on `data`'s page. Addresses
 * outside the bitmap's range answer true so the registry decides.
 */
static inline bool rt_tbuf_page_possible(uintptr_t data) {
  uintptr_t page = data >> 12;
  uintptr_t root = page >> RT_TBUF_PAGE_LEAF_BITS;
  if (root >> RT_TBUF_PAGE_ROOT_BITS)
    return true;
  _Atomic(uint64_t) *leaf =
      atomic_load_explicit(&rt_tbuf_pages[root], memory_order_acquire);
  if (!leaf)
    return false;
  uintptr_t bit = page & ((1u << RT_TBUF_PAGE_LEAF_BITS) - 1u);
  return (atomic_load_explicit(&leaf[bit >> 6], memory_order_acquire) >>
          (bit & 63u)) &
         1u;
}

/*
 * Registry writers (register, release) serialize on this lock; lookups stay
 * lock-free. One writer at a time lets a released slot go back to "empty"
 * when the slot after it is empty, so a program that creates and frees lists
 * every frame does not fill a 32 MiB segment with tombstones and move on to
 * the next one.
 */
static atomic_flag rt_tbuf_registry_lock = ATOMIC_FLAG_INIT;

static void rt_tbuf_register_handle_locked(uintptr_t data, bool freeable);

static void rt_tbuf_register_handle(uintptr_t data, bool freeable) {
  if (!data || (data & RT_TBUF_HANDLE_FLAG_MASK) != 0)
    return;
  if (freeable)
    rt_fc_track(data, RT_FC_KIND_LIST, 0);
  if (rt_tbuf_cache_hit(data))
    return;
  rt_tbuf_mark_page(data);
  while (atomic_flag_test_and_set_explicit(&rt_tbuf_registry_lock,
                                           memory_order_acquire)) {
  }
  rt_tbuf_register_handle_locked(data, freeable);
  atomic_flag_clear_explicit(&rt_tbuf_registry_lock, memory_order_release);
}

static void rt_tbuf_register_handle_locked(uintptr_t data, bool freeable) {
  uintptr_t value =
      data | (freeable ? RT_TBUF_HANDLE_FREEABLE : RT_TBUF_HANDLE_STATIC);
  uint32_t count =
      atomic_load_explicit(&rt_tbuf_segment_count, memory_order_acquire);
  for (uint32_t s = 0; s < count; ++s) {
    _Atomic(uintptr_t) *seg = rt_tbuf_segment(s);
    if (seg && rt_tbuf_segment_find(seg, data) != SIZE_MAX) {
      rt_tbuf_cache_handle(data);
      return;
    }
  }
  if (count > 0) {
    uint32_t last = count - 1;
    _Atomic(uintptr_t) *seg = rt_tbuf_segment(last);
    if (seg && rt_tbuf_segment_insert(last, seg, data, value, false)) {
      rt_tbuf_cache_handle(data);
      return;
    }
    for (uint32_t s = 0; s < last; ++s) {
      seg = rt_tbuf_segment_ensure(s);
      if (!seg)
        break;
      if (rt_tbuf_segment_insert(s, seg, data, value, false)) {
        rt_tbuf_cache_handle(data);
        return;
      }
    }
  }
  for (uint32_t s = count; s < RT_TBUF_HANDLE_SEGMENTS; ++s) {
    _Atomic(uintptr_t) *seg = rt_tbuf_segment_ensure(s);
    if (!seg)
      break;
    if (rt_tbuf_segment_insert(s, seg, data, value, false)) {
      rt_tbuf_cache_handle(data);
      return;
    }
  }
  /*
   * Every segment is at its fill limit or a new one could not be allocated.
   * Overfill the last one rather than drop the handle.
   */
  count = atomic_load_explicit(&rt_tbuf_segment_count, memory_order_acquire);
  for (uint32_t s = count; s-- > 0;) {
    _Atomic(uintptr_t) *seg = rt_tbuf_segment(s);
    if (seg && rt_tbuf_segment_insert(s, seg, data, value, true)) {
      rt_tbuf_cache_handle(data);
      return;
    }
  }
}

static bool rt_tbuf_registered_handle_slow(uintptr_t data) {
  if (!rt_tbuf_page_possible(data)) {
    rt_tbuf_neg_cache_store(data);
    return false;
  }
  uint32_t count =
      atomic_load_explicit(&rt_tbuf_segment_count, memory_order_acquire);
  for (uint32_t s = 0; s < count; ++s) {
    _Atomic(uintptr_t) *seg = rt_tbuf_segment(s);
    if (seg && rt_tbuf_segment_find(seg, data) != SIZE_MAX) {
      rt_tbuf_cache_handle(data);
      return true;
    }
  }
  rt_tbuf_neg_cache_store(data);
  return false;
}

static bool rt_tbuf_registered_handle(uintptr_t data) {
  if (!data || (data & RT_TBUF_HANDLE_FLAG_MASK) != 0)
    return false;
  if (rt_tbuf_cache_hit(data))
    return true;
  if (rt_tbuf_neg_cache_hit(data))
    return false;
  return rt_tbuf_registered_handle_slow(data);
}

/*
 * Store hot paths may skip the registry lookup on a current cache hit, but
 * must not consume stale entries or change the refresh semantics of other
 * readers such as rt_len.
 */
static bool rt_tbuf_cached_handle_fast(uintptr_t data) {
  if (!data)
    return false;
  size_t slot = rt_tbuf_handle_cache_slot(data);
  uint32_t gen = atomic_load_explicit(&rt_tbuf_handle_slot_gen[slot],
                                      memory_order_acquire);
  if (rt_tbuf_last_fast_handle == data && rt_tbuf_last_fast_gen == gen)
    return true;
  if (rt_tbuf_handle_cache[slot] != data ||
      rt_tbuf_handle_cache_gen[slot] != gen)
    return false;
  rt_tbuf_last_fast_handle = data;
  rt_tbuf_last_fast_gen = gen;
  return true;
}

/*
 * Remove a dynamically allocated tbuf before its storage is released.
 */
int rt_tbuf_release_handle(int64_t value) {
  uintptr_t data = (uintptr_t)value;
  if (!data || (data & RT_TBUF_HANDLE_FLAG_MASK) != 0)
    return 0;
  if (rt_tbuf_probe_cache(data) == 0)
    return 0;
  uint32_t count =
      atomic_load_explicit(&rt_tbuf_segment_count, memory_order_acquire);
  for (uint32_t s = count; s-- > 0;) {
    _Atomic(uintptr_t) *seg = rt_tbuf_segment(s);
    if (!seg)
      continue;
    size_t i = rt_tbuf_segment_find(seg, data);
    if (i == SIZE_MAX)
      continue;
    uintptr_t seen = atomic_load_explicit(&seg[i], memory_order_acquire);
    if ((seen & ~RT_TBUF_HANDLE_FLAG_MASK) != data)
      return 0;
    bool freeable =
        (seen & RT_TBUF_HANDLE_FLAG_MASK) == RT_TBUF_HANDLE_FREEABLE;
    while (atomic_flag_test_and_set_explicit(&rt_tbuf_registry_lock,
                                             memory_order_acquire)) {
    }
    if (atomic_load_explicit(&seg[i], memory_order_relaxed) != seen) {
      atomic_flag_clear_explicit(&rt_tbuf_registry_lock, memory_order_release);
      return 0;
    }
    size_t mask = RT_TBUF_HANDLE_LIMIT - 1u;
    if (atomic_load_explicit(&seg[(i + 1) & mask], memory_order_relaxed) != 0) {
      atomic_store_explicit(&seg[i], RT_TBUF_HANDLE_TOMBSTONE,
                            memory_order_release);
    } else {
      /*
       * Nothing probes past an empty slot: this one, and any run of
       * tombstones before it, can be empty again.
       */
      uint32_t cleared = 1;
      atomic_store_explicit(&seg[i], 0, memory_order_release);
      size_t prev = (i - 1) & mask;
      while (atomic_load_explicit(&seg[prev], memory_order_relaxed) ==
             RT_TBUF_HANDLE_TOMBSTONE) {
        atomic_store_explicit(&seg[prev], 0, memory_order_release);
        prev = (prev - 1) & mask;
        ++cleared;
      }
      atomic_fetch_sub_explicit(&rt_tbuf_segment_used[s], cleared,
                                memory_order_relaxed);
    }
    atomic_flag_clear_explicit(&rt_tbuf_registry_lock, memory_order_release);
    atomic_fetch_add_explicit(
        &rt_tbuf_handle_slot_gen[rt_tbuf_handle_cache_slot(data)], 1,
        memory_order_acq_rel);
    return freeable ? 1 : -1;
  }
  return 0;
}

/*
 * Native list values are passed as data pointers for the typed fast path, but
 * dynamic mutation may grow or widen the backing storage. Keep the old value
 * as a forwarding header so aliases observe the replacement instead of a
 * stale length/payload. This gives raw buffers reference semantics without
 * teaching individual library functions about particular callers.
 */
static int64_t rt_tbuf_resolve_handle(int64_t buffer) {
  const int64_t *header = NULL;
  if (rt_tbuf_check(buffer, &header) == RT_TBUF_OK)
    return (int64_t)((uintptr_t)header + RT_NATIVE_TBUF_HEADER);
  return buffer;
}

/*
 * Growth leaves the old block as a forwarder to the new one. These links go
 * the other way (new -> old) so that rt_free_local, which has proven every
 * version of a list dead, can release the whole chain instead of leaving the
 * forwarders to the collector. Entries are dropped whenever a version is
 * released (rt_fc_list_free), by whichever path releases it.
 */
#define RT_TBUF_PREV_BITS 16u
typedef struct {
  uintptr_t key, prev;
} rt_tbuf_prev_t;
static rt_tbuf_prev_t *rt_tbuf_prev_table;
static size_t rt_tbuf_prev_count;
static atomic_flag rt_tbuf_prev_lock = ATOMIC_FLAG_INIT;
#define RT_TBUF_PREV_TOMB ((uintptr_t)1)

static size_t rt_tbuf_prev_hash(uintptr_t key) {
  return (size_t)((key >> 4) * 0x9E3779B97F4A7C15ull) >>
         (64u - RT_TBUF_PREV_BITS);
}

static void rt_tbuf_prev_lock_acquire(void) {
  while (atomic_flag_test_and_set_explicit(&rt_tbuf_prev_lock,
                                           memory_order_acquire)) {
  }
}

static void rt_tbuf_prev_put(uintptr_t key, uintptr_t prev) {
  rt_tbuf_prev_lock_acquire();
  if (!rt_tbuf_prev_table)
    rt_tbuf_prev_table = (rt_tbuf_prev_t *)calloc(
        (size_t)1 << RT_TBUF_PREV_BITS, sizeof(rt_tbuf_prev_t));
  size_t mask = ((size_t)1 << RT_TBUF_PREV_BITS) - 1u;
  /*
   * Full table: the link is only an optimization, the collector still
   * releases forwarders. Keep it under 3/4 load.
   */
  if (rt_tbuf_prev_table &&
      rt_tbuf_prev_count < (((size_t)1 << RT_TBUF_PREV_BITS) / 4u) * 3u) {
    size_t h = rt_tbuf_prev_hash(key);
    for (size_t probe = 0; probe <= mask; ++probe) {
      rt_tbuf_prev_t *e = &rt_tbuf_prev_table[(h + probe) & mask];
      if (e->key == key) {
        e->prev = prev;
        break;
      }
      if (e->key == 0 || e->key == RT_TBUF_PREV_TOMB) {
        e->key = key;
        e->prev = prev;
        ++rt_tbuf_prev_count;
        break;
      }
    }
  }
  atomic_flag_clear_explicit(&rt_tbuf_prev_lock, memory_order_release);
}

/*
 * Removes key's link; returns its predecessor (0 when none).
 */
static uintptr_t rt_tbuf_prev_take(uintptr_t key) {
  if (!rt_tbuf_prev_count)
    return 0;
  uintptr_t prev = 0;
  rt_tbuf_prev_lock_acquire();
  if (rt_tbuf_prev_table) {
    size_t mask = ((size_t)1 << RT_TBUF_PREV_BITS) - 1u;
    size_t h = rt_tbuf_prev_hash(key);
    for (size_t probe = 0; probe <= mask; ++probe) {
      rt_tbuf_prev_t *e = &rt_tbuf_prev_table[(h + probe) & mask];
      if (e->key == 0)
        break;
      if (e->key == key) {
        prev = e->prev;
        e->key = RT_TBUF_PREV_TOMB;
        e->prev = 0;
        --rt_tbuf_prev_count;
        break;
      }
    }
  }
  atomic_flag_clear_explicit(&rt_tbuf_prev_lock, memory_order_release);
  return prev;
}

static void rt_tbuf_replace_handle(uintptr_t old_data, uintptr_t new_data) {
  if (old_data && new_data && old_data != new_data)
    rt_tbuf_prev_put(new_data, old_data);
  if (old_data && new_data && old_data != new_data) {
    uintptr_t header = old_data - RT_NATIVE_TBUF_HEADER;
    if (rt_header_readable_cached(header, RT_NATIVE_TBUF_HEADER)) {
      int64_t *hdr = (int64_t *)header;
      if (rt_tbuf_header_valid(hdr)) {
        hdr[0] = (int64_t)NY_NATIVE_TBUF_FORWARD_MAGIC;
        hdr[1] = (int64_t)new_data;
      }
    }
  }
  rt_tbuf_register_handle(new_data, true);
}

/*
 * The fourth native-buffer header word is capacity.  Reserve its sign bit
 * for the sequence's outer tag; capacities are bounded to the positive
 * half-range by rt_tbuf_capacity_fits.  This keeps list and tuple values
 * distinguishable after they cross the raw native-buffer ABI without a
 * side-table or source-specific lowering rule.
 */
#define RT_TBUF_TUPLE_FLAG INT64_MIN
static int64_t rt_tbuf_capacity_word(int64_t word) { return word & INT64_MAX; }
static bool rt_tbuf_word_is_tuple(int64_t word) {
  return (word & RT_TBUF_TUPLE_FLAG) != 0;
}

RT_ALWAYS_INLINE rt_tbuf_error_t
rt_tbuf_check_fast_lookup(int64_t v, const int64_t **header_out) {
  if (NY_NATIVE_IS(v))
    return rt_tbuf_check(v, header_out);
  if (v < 4096 || (((uintptr_t)v & 7u) != 0)) {
    if (header_out)
      *header_out = NULL;
    return RT_TBUF_INVALID_HANDLE;
  }
  uintptr_t data = (uintptr_t)v;
  int state = rt_tbuf_probe_cache(data);
  if (state == 0) {
    if (header_out)
      *header_out = NULL;
    return RT_TBUF_INVALID_HANDLE;
  }
  if (state == 1) {
    const int64_t *hdr =
        (const int64_t *)(data - RT_NATIVE_TBUF_HEADER);
    if (hdr[0] == NY_NATIVE_TBUF_MAGIC) {
      int64_t len = hdr[1];
      if (len < 0 || hdr[2] <= 0 || rt_tbuf_capacity_word(hdr[3]) < len) {
        if (header_out)
          *header_out = NULL;
        return RT_TBUF_CORRUPT_HEADER;
      }
      if (header_out)
        *header_out = hdr;
      return RT_TBUF_OK;
    }
  }
  if (header_out)
    *header_out = NULL;
  return rt_tbuf_check(v, header_out);
}

static int64_t rt_sequence_tag(int64_t v);
static int64_t rt_list_copy_with_tag(int64_t src, int64_t tag);
typedef struct ny_native_dict_t ny_native_dict_t;
static ny_native_dict_t *ny_native_dict_ptr(int64_t value);
static bool rt_set_layout(int64_t value);

static bool rt_tbuf_known_handle(uintptr_t data) {
  return rt_tbuf_registered_handle(data);
}

int64_t rt_tbuf_register_static_handle(int64_t value) {
  if (value > 0)
    rt_tbuf_register_handle((uintptr_t)value, false);
  return value;
}

/*
 * BigInt entry points consume Ny's tagged scalar/object representation.  The
 * native backend intentionally keeps inferred integer locals raw, so a raw
 * zero/even value must be materialized before it is paired with a BigInt.
 * Managed objects are left untouched; this helper is only used on a path that
 * has already established that at least one operand is a BigInt.
 */
static int64_t rt_bigint_operand(int64_t value) {
  if (is_int(value) || rt_value_tag(value) == TAG_BIGINT)
    return value;
  if (is_v_flt(value) || is_v_str(value) ||
      (is_ptr(value) && is_heap_ptr(value)) ||
      rt_magic_tbuf_elem_size(value) > 0 || rt_value_tag(value) >= 100)
    return value;
  return rt_bigint_from_i64_raw(value);
}

int color_mode __attribute__((weak)) = 0;
int debug_enabled __attribute__((weak)) = 0;

int64_t rt_globals_ptr = 0;
static int ny_vec_dim_impl(int64_t v);

/*
 * Typed-buffer offsets are formed with pointer differences throughout the
 * runtime.  Keeping every capacity below PTRDIFF_MAX / element-size makes
 * those offsets representable before an allocation or an index calculation
 * can wrap, independently of the platform's (possibly larger) SIZE_MAX.
 */
static bool rt_tbuf_capacity_fits(int64_t capacity, int64_t elem_size) {
  return capacity >= 0 && elem_size > 0 &&
         (uint64_t)capacity <= (uint64_t)PTRDIFF_MAX / (uint64_t)elem_size &&
         (uint64_t)capacity <=
             (SIZE_MAX - RT_NATIVE_TBUF_HEADER) / (uint64_t)elem_size;
}

/*
 * LLVM-free native lowering uses this raw typed-buffer allocator directly.
 * The public core.tbuf API returns the data pointer. Its 32-byte header
 * is magic, count, element size, and capacity, in that order.
 */

int64_t rt_zalloc_raw(int64_t size) {
  int64_t hooked = rt_user_alloc_hook(size);
  if (hooked != -1)
    return hooked;
  if (size <= 0)
    size = 1;
  void *p = calloc(1, (size_t)size);
  if (!p)
    return 0;
  /*
   * Native raw allocations must not be mistaken for a traced-heap header.
   */
  rt_map_oracle_add((uintptr_t)p, (size_t)size);
  rt_raw_ptr_register_range((int64_t)(uintptr_t)p, (size_t)size);
  return (int64_t)(uintptr_t)p;
}

/*
 * Companion for rt_zalloc_raw: both arguments and result use the raw
 * native ABI, unlike rt_free which manages the tagged/traced heap.
 */
int64_t rt_zfree_raw(int64_t ptr) {
  if (ptr) {
    rt_raw_ptr_unregister(ptr);
    rt_oracle_free((void *)(uintptr_t)ptr);
  }
  return 0;
}

static int rt_tbuf_hugepage_enabled(void) {
  static int tbuf_hugepage = -1;
  if (tbuf_hugepage < 0) {
    const char *v = getenv("NYTRIX_NO_TBUF_HUGEPAGE");
    tbuf_hugepage = (v && v[0] == '1' && !v[1]) ? 0 : 1;
  }
  return tbuf_hugepage;
}

/*
 * Large typed buffers start on a 2 MiB boundary so transparent huge pages
 * cover the whole buffer. calloc returns mmap regions at an arbitrary 4 KiB
 * offset, which left up to 2 MiB at each end on 4 KiB pages (records: about
 * 1,300 page faults for 57 MiB of buffers). MADV_DONTNEED zeroes private
 * anonymous memory without writing it (pages refault as zero), so reused heap
 * memory is cleared at the cost of a calloc, and the result is still an
 * ordinary malloc block for free() and realloc(). Linux only; elsewhere and
 * with NYTRIX_NO_TBUF_HUGEPAGE=1 the caller falls back to calloc.
 */
static unsigned char *rt_tbuf_alloc_large_zeroed(size_t bytes,
                                                 bool zero_elements) {
#if defined(__linux__) && defined(MADV_HUGEPAGE) && defined(MADV_DONTNEED)
  const size_t huge = (size_t)2 << 20;
  const size_t page = 4096u;
  if (!zero_elements || bytes < huge || !rt_tbuf_hugepage_enabled())
    return NULL;
  size_t rounded = (bytes + page - 1u) & ~(page - 1u);
  if (rounded < bytes)
    return NULL;
  unsigned char *base = (unsigned char *)aligned_alloc(huge, rounded);
  if (!base)
    return NULL;
  (void)madvise(base, rounded, MADV_HUGEPAGE);
  if (madvise(base, rounded, MADV_DONTNEED) != 0) {
    free(base);
    return NULL;
  }
  return base;
#else
  (void)bytes;
  (void)zero_elements;
  return NULL;
#endif
}

static int64_t rt_tbuf_new_impl(int64_t count, int64_t elem_size, int tracked,
                                bool zero_elements) {
  if (count < 0)
    count = 0;
  if (elem_size <= 0)
    elem_size = 1;
  int64_t capacity = count < 8 ? 8 : count;
  if (!rt_tbuf_capacity_fits(capacity, elem_size))
    return 0;
  size_t bytes = RT_NATIVE_TBUF_HEADER + (size_t)capacity * (size_t)elem_size;
  unsigned char *base =
      tracked ? (unsigned char *)rt_fc_block_alloc(bytes) : NULL;
  bool from_fc_pool = (base != NULL);
  if (!base)
    base = rt_tbuf_alloc_large_zeroed(bytes, zero_elements);
  if (!base)
    base = zero_elements ? calloc(1, bytes) : (unsigned char *)malloc(bytes);
  if (!base)
    return 0;
#if !defined(_WIN32) && defined(MADV_HUGEPAGE)
  if (bytes >= ((size_t)2 << 20)) {
    if (rt_tbuf_hugepage_enabled()) {
      uintptr_t start = ((uintptr_t)base + 4095u) & ~(uintptr_t)4095u;
      uintptr_t end = ((uintptr_t)base + bytes) & ~(uintptr_t)4095u;
      if (end > start)
        (void)madvise((void *)start, (size_t)(end - start), MADV_HUGEPAGE);
    }
  }
#endif
  int64_t *hdr = (int64_t *)base;
  hdr[0] = (int64_t)NY_NATIVE_TBUF_MAGIC;
  hdr[1] = count;
  hdr[2] = elem_size;
  hdr[3] = capacity;
  if (tracked) {
    if (!from_fc_pool)
      rt_map_oracle_add((uintptr_t)base, bytes);
    rt_tbuf_register_handle((uintptr_t)(base + RT_NATIVE_TBUF_HEADER), true);
  }
  return (int64_t)(uintptr_t)(base + RT_NATIVE_TBUF_HEADER);
}

int64_t rt_tbuf_new_raw(int64_t count, int64_t elem_size) {
  return rt_tbuf_new_impl(count, elem_size, 1, true);
}

/*
 * Typed buffers have a statically-known ptr ABI and are addressed directly by
 * load/store lowering.  They still carry the normal tbuf header (so tbuf_len
 * and tbuf_ptr remain valid), but do not need registration in the dynamic
 * handle oracle.  Avoiding those global tracking structures matters for
 * allocation-heavy numeric kernels such as HMAC/PBKDF2.
 *
 * Small typed buffers are compiler-facing raw workspaces.  They are not
 * registered with the dynamic handle oracle and the public tbuf API has no
 * per-buffer destructor, so their existing lifetime is already the lifetime
 * of the process/thread arena.  Serving the common small allocations from a
 * zero-filled TLS slab avoids repeated calloc metadata/locking in numeric
 * kernels (PBKDF2/HMAC is particularly allocation dense) without changing the
 * tracked/dynamic tbuf allocator or its realloc semantics.
 *
 * The slab is append-only: bytes are never recycled, which preserves the
 * previous allocation identity/lifetime.  Oversized or overflow-prone
 * requests continue through the ordinary calloc path.
 */
#define RT_TYPED_TBUF_SLAB_INIT_BYTES (128u * 1024u)
#define RT_TYPED_TBUF_SLAB_BYTES (1024u * 1024u)
#define RT_TYPED_TBUF_SLAB_MAX_ALLOC (64u * 1024u)

typedef struct rt_typed_tbuf_slab_chunk {
  struct rt_typed_tbuf_slab_chunk *next;
  size_t used;
  size_t capacity;
  size_t block_cap;
  unsigned char data[];
} rt_typed_tbuf_slab_chunk_t;

static _Thread_local rt_typed_tbuf_slab_chunk_t *rt_typed_tbuf_slab;

static void *rt_typed_tbuf_slab_alloc(size_t bytes) {
  /*
   * Keep every returned buffer pointer 32-byte aligned for AVX2 loops
   * (RT_NATIVE_TBUF_HEADER is 32 bytes, so aligning base to 32 aligns
   * base + RT_NATIVE_TBUF_HEADER to 32 as well).
   */
  const size_t align = 32u;
  if (bytes == 0 || bytes > RT_TYPED_TBUF_SLAB_MAX_ALLOC)
    return NULL;
  if (bytes > SIZE_MAX - (align - 1u))
    return NULL;
  bytes = (bytes + align - 1u) & ~(align - 1u);
  rt_typed_tbuf_slab_chunk_t *chunk = rt_typed_tbuf_slab;
  if (!chunk || chunk->capacity - chunk->used < bytes) {
    size_t capacity = chunk ? chunk->block_cap * 2u
                            : RT_TYPED_TBUF_SLAB_INIT_BYTES;
    if (capacity > RT_TYPED_TBUF_SLAB_BYTES)
      capacity = RT_TYPED_TBUF_SLAB_BYTES;
    if (capacity < bytes)
      capacity = bytes;
    if (capacity > SIZE_MAX - sizeof(*chunk) - align)
      return NULL;
    /*
     * calloc is intentional: every newly exposed typed-buffer byte must be
     * zero, matching i64buf_new/f64buf_new's public contract.
     */
    size_t alloc_bytes = sizeof(*chunk) + capacity + align;
    chunk = (rt_typed_tbuf_slab_chunk_t *)calloc(1, alloc_bytes);
    if (!chunk)
      return NULL;
    rt_map_oracle_add((uintptr_t)chunk, alloc_bytes);
    size_t pad = (align - ((uintptr_t)chunk->data & (align - 1u))) &
                 (align - 1u);
    chunk->used = pad;
    chunk->block_cap = capacity;
    chunk->capacity = pad + capacity;
    chunk->next = rt_typed_tbuf_slab;
    rt_typed_tbuf_slab = chunk;
  }
  void *out = chunk->data + chunk->used;
  chunk->used += bytes;
  return out;
}

int64_t rt_tbuf_new_typed_raw(int64_t count, int64_t elem_size) {
  if (count < 0)
    count = 0;
  if (elem_size <= 0)
    elem_size = 1;
  int64_t capacity = count < 8 ? 8 : count;
  if (!rt_tbuf_capacity_fits(capacity, elem_size))
    return 0;
  size_t bytes = RT_NATIVE_TBUF_HEADER + (size_t)capacity * (size_t)elem_size;
  unsigned char *base = (unsigned char *)rt_typed_tbuf_slab_alloc(bytes);
  if (!base)
    return rt_tbuf_new_impl(count, elem_size, 0, true);
  int64_t *hdr = (int64_t *)base;
  hdr[0] = (int64_t)NY_NATIVE_TBUF_MAGIC;
  hdr[1] = count;
  hdr[2] = elem_size;
  hdr[3] = capacity;
  return (int64_t)(uintptr_t)(base + RT_NATIVE_TBUF_HEADER);
}

int64_t rt_tbuf_append_raw(int64_t buffer, int64_t value, int64_t is_string) {
  const int64_t *checked_hdr = NULL;
  int64_t *base = NULL;
  if (buffer >= 4096 && ((uintptr_t)buffer & 7u) == 0 &&
      rt_tbuf_check_fast_lookup(buffer, &checked_hdr) == RT_TBUF_OK) {
    base = (int64_t *)(uintptr_t)checked_hdr;
    buffer = (int64_t)((uintptr_t)base + RT_NATIVE_TBUF_HEADER);
  } else {
    buffer = rt_tbuf_resolve_handle(buffer);
    if (is_int(buffer)) {
      rt_fail(rt_alloc_string("err.type"),
              rt_alloc_string("invalid typed-buffer handle"));
      return 0;
    }
    if (!buffer)
      return 0;
    base = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (!rt_tbuf_header_valid(base)) {
      rt_fail(rt_alloc_string("err.type"),
              rt_alloc_string("invalid typed-buffer handle"));
      return 0;
    }
  }
  /*
   * Raw append is also used by older lowered member calls.  Recover string
   * provenance here before the elem-8 fast path, otherwise a string inserted
   * through that ABI is stored as an untyped machine word and later dynamic
   * indexing cannot distinguish it from an integer.
   */
  if (!is_string && is_v_str(value))
    is_string = 1;
  int64_t count = base[1];
  int64_t elem_size = base[2];
  int64_t capacity = rt_tbuf_capacity_word(base[3]);
  /*
   * A string is a dynamic value even when the caller selected the raw
   * append entry point.  An elem-8 buffer has no per-slot provenance, so
   * keeping the compact representation would make later typed/dynamic reads
   * guess whether the word is a string, float, or scalar.  Promote through
   * the canonical tagged path at this representation boundary.
   */
  if (elem_size == 8 && is_string)
    return rt_tbuf_append_tagged(buffer, value, 1);
  if (count >= 0 && count < capacity && elem_size == 8 && !is_string) {
    base[1] = count + 1;
    ((int64_t *)(uintptr_t)buffer)[count] = value;
    return buffer;
  }
  unsigned char *data = (unsigned char *)(uintptr_t)buffer;
  unsigned char *raw_base = data - RT_NATIVE_TBUF_HEADER;
  if (count < 0 || elem_size <= 0 || capacity < count ||
      (uint64_t)count >=
          (SIZE_MAX - RT_NATIVE_TBUF_HEADER) / (uint64_t)elem_size)
    return 0;
  int64_t new_count = count + 1;
  if (new_count > capacity) {
    int64_t new_capacity = capacity < 8 ? 8 : capacity;
    if (new_capacity > INT64_MAX / 2)
      new_capacity = INT64_MAX;
    else
      new_capacity *= 2;
    if (new_capacity < new_count ||
        !rt_tbuf_capacity_fits(new_capacity, elem_size))
      return 0;
    size_t old_bytes =
        RT_NATIVE_TBUF_HEADER + (size_t)capacity * (size_t)elem_size;
    size_t new_bytes =
        RT_NATIVE_TBUF_HEADER + (size_t)new_capacity * (size_t)elem_size;
    uintptr_t old_data = (uintptr_t)data;
    bool keep_alias = rt_tbuf_known_handle(old_data);
    unsigned char *grown = NULL;
    if (keep_alias) {
      grown = (unsigned char *)rt_fc_block_alloc(new_bytes);
      if (!grown)
        grown = malloc(new_bytes);
      if (grown)
        memcpy(grown, raw_base, old_bytes);
    } else if (is_heap_ptr((int64_t)(uintptr_t)raw_base)) {
      grown = rt_oracle_realloc(raw_base, new_bytes);
    } else {
      grown = malloc(new_bytes);
      if (grown)
        memcpy(grown, raw_base, old_bytes);
    }
    if (!grown)
      return 0;
    if (!rt_fc_pool_owns(grown))
      rt_map_oracle_add((uintptr_t)grown, new_bytes);
    memset(grown + old_bytes, 0, new_bytes - old_bytes);
    raw_base = grown;
    base = (int64_t *)grown;
    data = raw_base + RT_NATIVE_TBUF_HEADER;
    capacity = new_capacity;
    base[0] = (int64_t)NY_NATIVE_TBUF_MAGIC;
    base[3] = (base[3] & RT_TBUF_TUPLE_FLAG) | capacity;
    if (keep_alias)
      rt_tbuf_replace_handle(old_data,
                             (uintptr_t)(raw_base + RT_NATIVE_TBUF_HEADER));
    else
      rt_tbuf_register_handle((uintptr_t)(raw_base + RT_NATIVE_TBUF_HEADER),
                              true);
  }
  unsigned char *slot = data + (size_t)count * (size_t)elem_size;
  if (elem_size == 8 && !is_string) {
    base[1] = new_count;
    ((int64_t *)(uintptr_t)data)[count] = value;
    return (int64_t)(uintptr_t)data;
  }
  base[1] = new_count;
  if (elem_size >= 24) {
    bool val_is_str = is_string || rt_native_is_str(value);
    int64_t len = (val_is_str && (uintptr_t)value >= 4096)
                      ? (int64_t)strlen((const char *)(uintptr_t)value)
                      : 0;
    int64_t tag = val_is_str ? 121 : rt_raw_word_tag(value);
    /*
     * A boxed float arrives as its heap-slot pointer; the descriptor payload
     * must hold the IEEE bits, exactly like rt_tbuf_set_tagged's TAG_FLOAT
     * branch.  Storing the pointer with a TAG_FLOAT stamp made every
     * dynamic append of an `any`-held float read back as
     * FromBits(pointer) (the it.chain corruption).
     */
    int64_t payload =
        (tag == TAG_FLOAT) ? rt_f64_bits(rt_flt_unbox_double(value)) : value;
    memcpy(slot, &payload, sizeof(payload));
    memcpy(slot + 8, &len, sizeof(len));
    memcpy(slot + 16, &tag, sizeof(tag));
    if (elem_size > 24)
      memset(slot + 24, 0, (size_t)elem_size - 24);
  } else {
    /*
     * elem_size may be smaller than sizeof(value) (1-, 2-, and 4-byte element
     * buffers are first-class); copy only what the slot holds so appends at
     * the final slot cannot spill past the allocation. Little-endian low
     * bytes match store8/store32-style truncation.
     */
    size_t copy =
        (size_t)elem_size < sizeof(value) ? (size_t)elem_size : sizeof(value);
    memcpy(slot, &value, copy);
    if ((size_t)elem_size > copy)
      memset(slot + copy, 0, (size_t)elem_size - copy);
  }
  return (int64_t)(uintptr_t)data;
}

/*
 * Dynamic `any` values use the tagged scalar ABI at the call boundary, while
 * native list slots store scalar integers raw.  Keep this conversion explicit
 * so an odd raw integer passed to the typed append path is never mistaken for
 * a tagged value.
 */
int64_t rt_tbuf_append_tagged(int64_t buffer, int64_t value,
                              int64_t is_string) {
  if (NY_NATIVE_IS(value) && NY_NATIVE_DECODE(value) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    if (is_v_str(decoded)) {
      value = decoded;
      is_string = 1;
    }
  }
  buffer = rt_tbuf_resolve_handle(buffer);
  if (NY_NATIVE_IS(value) && NY_NATIVE_DECODE(value) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    if (rt_magic_tbuf_elem_size(decoded) > 0)
      value = decoded;
  }
  int64_t original = value;
  bool untagged_int = false;
  if (!is_string && is_int(value) && rt_word_is_plain_scalar(value)) {
    value = rt_untag_v(value);
    untagged_int = true;
  }
  /*
   * A dynamic append upgrades an elem-8 buffer to descriptor storage before
   * the first value loses its provenance. This is the only representation
   * that can safely carry raw integers, nil/bools, floats, and pointers in
   * one sequence.  Validate and read the buffer header once for both the
   * elem-8 promotion and the descriptor append below; the historical shape
   * re-probed the same header between the two branches.
   */
  if (buffer &&
      (rt_tbuf_known_handle((uintptr_t)buffer) ||
       rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                 RT_NATIVE_TBUF_HEADER))) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr) && hdr[2] == 8 && !untagged_int) {
      int64_t count = hdr[1];
      int64_t out = rt_tbuf_new_raw(count, 24);
      if (!out)
        return 0;
      for (int64_t i = 0; i < count; ++i) {
        int64_t raw = ((int64_t *)(uintptr_t)buffer)[i];
        unsigned char *slot = (unsigned char *)(uintptr_t)out + (size_t)i * 24;
        /*
         * An elem-8 list reached through append_i64_raw contains raw native
         * integers by construction.  Do not infer the descriptor tag from
         * the payload's low bit: raw 1/3/5 are data, not tagged 0/1/2.
         */
        int64_t tag =
            is_v_str(raw) ? TAG_STR_CONST : 3;
        memcpy(slot, &raw, sizeof(raw));
        memcpy(slot + 16, &tag, sizeof(tag));
      }
      rt_tbuf_replace_handle((uintptr_t)buffer, (uintptr_t)out);
      buffer = out;
      if (!rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                     RT_NATIVE_TBUF_HEADER))
        return rt_tbuf_append_raw(buffer, value, is_string);
      hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    }
    if (rt_tbuf_header_valid(hdr) && hdr[2] >= 24) {
      /*
       * Dynamic integer appends to a descriptor buffer have already passed
       * the handle/header checks above and carry a raw payload here. Keep the
       * common in-capacity case local: routing through append_raw and then
       * re-reading the header to stamp the descriptor tag repeated validation
       * and dispatch for every element.
       */
      int64_t count = hdr[1];
      int64_t elem_size = hdr[2];
      int64_t capacity = rt_tbuf_capacity_word(hdr[3]);
      if (untagged_int && !rt_is_bool_imm(original) && count >= 0 &&
          count < capacity) {
        unsigned char *slot = (unsigned char *)(uintptr_t)buffer +
                              (size_t)count * (size_t)elem_size;
        int64_t len = 0;
        int64_t tag = 1;
        memset(slot, 0, (size_t)elem_size);
        memcpy(slot, &value, sizeof(value));
        memcpy(slot + 8, &len, sizeof(len));
        memcpy(slot + 16, &tag, sizeof(tag));
        hdr[1] = count + 1;
        return buffer;
      }
      int64_t out = rt_tbuf_append_raw(buffer, value, is_string);
      /*
       * append_raw stamps tag 1 ("untagged raw integer from a tagged int")
       * so index reads re-tag the payload.  A dynamic append of a
       * non-integer value (a list, dict, or string handle) must keep its
       * identity instead: re-tagging the handle doubled it and mapped[i]
       * returned raw addresses as decimals.
       */
      if (out && !untagged_int &&
          rt_header_readable_cached((uintptr_t)out - RT_NATIVE_TBUF_HEADER,
                                    RT_NATIVE_TBUF_HEADER)) {
        int64_t *ohdr = (int64_t *)((uintptr_t)out - RT_NATIVE_TBUF_HEADER);
        if (rt_tbuf_header_valid(ohdr) && ohdr[2] >= 24 && ohdr[1] > 0) {
          unsigned char *slot = (unsigned char *)(uintptr_t)out +
                                (size_t)(ohdr[1] - 1) * (size_t)ohdr[2];
          int64_t tag =
              is_string ? TAG_STR_CONST
                        : (rt_is_bool_imm(original) ? NY_TBUF_TAG_BOOL
                                                    : rt_value_tag(original));
          if (tag == 1)
            tag = rt_value_tag(value);
          /*
           * append_raw stored `value` verbatim; a boxed float's word is its
           * heap-slot pointer, so a TAG_FLOAT stamp without converting the
           * payload read back as FromBits(pointer) (the it.chain float
           * corruption).  Mirror rt_tbuf_set_tagged: TAG_FLOAT slots hold
           * the IEEE bits.
           */
          if (tag == TAG_FLOAT) {
            int64_t bits = rt_f64_bits(rt_flt_unbox_double(original));
            memcpy(slot, &bits, sizeof(bits));
          }
          memcpy(slot + 16, &tag, sizeof(tag));
        }
      }
      return out;
    }
  }
  return rt_tbuf_append_raw(buffer, value, is_string);
}

/*
 * Compact lists are sufficient while every element is a raw scalar, but an
 * `any` list must retain provenance for values such as booleans and floats.
 * Promote the existing allocation once at that representation boundary so
 * later dynamic reads do not guess from the payload bits.
 */
static int64_t rt_tbuf_promote_descriptor(int64_t buffer) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer || !rt_tbuf_known_handle((uintptr_t)buffer) ||
      !rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                 RT_NATIVE_TBUF_HEADER))
    return buffer;
  int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
  if (!rt_tbuf_header_valid(hdr) || hdr[2] != 8)
    return buffer;
  int64_t count = hdr[1];
  int64_t capacity = rt_tbuf_capacity_word(hdr[3]);
  if (count < 0 || capacity < count || !rt_tbuf_capacity_fits(capacity, 24))
    return buffer;
  int64_t out = rt_tbuf_new_raw(capacity, 24);
  if (!out)
    return buffer;
  int64_t *out_hdr = (int64_t *)((uintptr_t)out - RT_NATIVE_TBUF_HEADER);
  out_hdr[1] = count;
  out_hdr[3] = capacity | (hdr[3] & RT_TBUF_TUPLE_FLAG);
  for (int64_t i = 0; i < count; ++i) {
    int64_t raw = ((int64_t *)(uintptr_t)buffer)[i];
    unsigned char *slot = (unsigned char *)(uintptr_t)out + (size_t)i * 24;
    int64_t tag = is_v_str(raw)
                      ? TAG_STR_CONST
                      : rt_raw_word_tag(raw);
    int64_t len =
        is_v_str(raw) ? rt_cstr_len(raw) : 0;
    memcpy(slot, &raw, sizeof(raw));
    memcpy(slot + 8, &len, sizeof(len));
    memcpy(slot + 16, &tag, sizeof(tag));
  }
  rt_tbuf_replace_handle((uintptr_t)buffer, (uintptr_t)out);
  return out;
}

int64_t rt_tbuf_append_i64_raw(int64_t buffer, int64_t value) {
  /*
   * Resolve forwarding aliases and retain the validated header from the same
   * check. Calling rt_tbuf_header_valid(base) after rt_tbuf_resolve_handle()
   * repeated the registry probe and full forwarding walk on every append.
   */
  int64_t *base = NULL;
  uintptr_t data_addr = (uintptr_t)buffer;
  if (data_addr > RT_NATIVE_TBUF_HEADER &&
      rt_tbuf_cached_handle_fast(data_addr)) {
    int64_t *cached = (int64_t *)(data_addr - RT_NATIVE_TBUF_HEADER);
    bool readable = true;
#if NY_WITH_ASAN
    readable = !__asan_region_is_poisoned(cached, RT_NATIVE_TBUF_HEADER);
#endif
    if (readable && (uint64_t)cached[0] == NY_NATIVE_TBUF_MAGIC &&
        cached[1] >= 0 && cached[2] > 0 &&
        rt_tbuf_capacity_word(cached[3]) >= cached[1])
      base = cached;
  }
  if (!base) {
    const int64_t *checked = NULL;
    if (rt_tbuf_check_fast_lookup(buffer, &checked) != RT_TBUF_OK || !checked)
      return 0;
    base = (int64_t *)checked;
    buffer = (int64_t)((uintptr_t)checked + RT_NATIVE_TBUF_HEADER);
  }
  int64_t count = base[1];
  int64_t elem_size = base[2];
  int64_t capacity = rt_tbuf_capacity_word(base[3]);
  if (count < 0 || elem_size <= 0 || capacity < count)
    return 0;
  /*
   * An empty descriptor buffer is the representation used for an untyped
   * `[]`.  When its first append is the raw i64 operation, no dynamic
   * provenance is present yet; compact it to the scalar stride so hot loops
   * (such as fannkuch) avoid paying descriptor width and tag decoding for
   * every element.  append_any upgrades it back to descriptors if a later
   * heterogeneous value requires that representation.
   */
  if (count == 0 && elem_size == 24) {
    /*
     * Keep the block's byte size: the same storage holds three times as
     * many scalar elements, and whoever releases it derives the size it was
     * allocated with from these two words.
     */
    base[2] = elem_size = 8;
    capacity *= 3;
    base[3] = (base[3] & RT_TBUF_TUPLE_FLAG) | capacity;
  }
  /*
   * An i64 fills an elem-8 slot completely. Avoid routing each hot append
   * through memset + memcpy when the direct store is the exact same write.
   */
  if (count < capacity && elem_size == (int64_t)sizeof(value)) {
    base[1] = count + 1;
    ((int64_t *)(uintptr_t)buffer)[count] = value;
    return buffer;
  }
  if (count >= 0 && count < capacity) {
    base[1] = count + 1;
    unsigned char *slot =
        (unsigned char *)(uintptr_t)buffer + (size_t)count * (size_t)elem_size;
    size_t copy =
        (size_t)elem_size < sizeof(value) ? (size_t)elem_size : sizeof(value);
    memset(slot, 0, (size_t)elem_size);
    memcpy(slot, &value, copy);
    /*
     * append_i64 carries an untagged native integer even when the buffer is
     * descriptor-sized.  Record that provenance explicitly: tag zero means
     * nil to the dynamic decoder, so raw integer zero must still be tagged as
     * an integer.
     */
    if (elem_size >= 24) {
      int64_t tag = 3;
      memcpy(slot + 16, &tag, sizeof(tag));
    }
    return buffer;
  }
  unsigned char *data = (unsigned char *)(uintptr_t)buffer;
  unsigned char *raw_base = data - RT_NATIVE_TBUF_HEADER;
  if ((uint64_t)count >=
      (SIZE_MAX - RT_NATIVE_TBUF_HEADER) / (uint64_t)elem_size)
    return 0;
  int64_t new_count = count + 1;
  int64_t new_capacity = capacity < 8 ? 8 : capacity;
  if (new_capacity > INT64_MAX / 2)
    new_capacity = INT64_MAX;
  else
    new_capacity *= 2;
  if (new_capacity < new_count ||
      !rt_tbuf_capacity_fits(new_capacity, elem_size))
    return 0;
  size_t old_bytes =
      RT_NATIVE_TBUF_HEADER + (size_t)capacity * (size_t)elem_size;
  size_t new_bytes =
      RT_NATIVE_TBUF_HEADER + (size_t)new_capacity * (size_t)elem_size;
  bool keep_alias = rt_tbuf_known_handle((uintptr_t)buffer);
  unsigned char *grown = NULL;
  if (keep_alias) {
    grown = (unsigned char *)rt_fc_block_alloc(new_bytes);
    if (!grown)
      grown = malloc(new_bytes);
    if (grown)
      memcpy(grown, raw_base, old_bytes);
  } else if (is_heap_ptr((int64_t)(uintptr_t)raw_base)) {
    grown = rt_oracle_realloc(raw_base, new_bytes);
  } else {
    grown = malloc(new_bytes);
    if (grown)
      memcpy(grown, raw_base, old_bytes);
  }
  if (!grown)
    return 0;
  if (!rt_fc_pool_owns(grown))
    rt_map_oracle_add((uintptr_t)grown, new_bytes);
  memset(grown + old_bytes, 0, new_bytes - old_bytes);
  base = (int64_t *)grown;
  data = grown + RT_NATIVE_TBUF_HEADER;
  base[0] = (int64_t)NY_NATIVE_TBUF_MAGIC;
  base[1] = new_count;
  base[2] = elem_size;
  base[3] = (base[3] & RT_TBUF_TUPLE_FLAG) | new_capacity;
  unsigned char *slot = data + (size_t)count * (size_t)elem_size;
  size_t copy =
      (size_t)elem_size < sizeof(value) ? (size_t)elem_size : sizeof(value);
  memset(slot, 0, (size_t)elem_size);
  memcpy(slot, &value, copy);
  if (elem_size >= 24) {
    int64_t tag = 3;
    memcpy(slot + 16, &tag, sizeof(tag));
  }
  /*
   * realloc may move the buffer.  Every other growth site re-registers the
   * new data pointer; skipping it here left grown buffers unknown to
   * rt_tbuf_known_handle, so the next mapped[i]-style read missed the tbuf
   * path and panicked with "index_read out of range".
   */
  if (keep_alias)
    rt_tbuf_replace_handle((uintptr_t)buffer, (uintptr_t)data);
  else
    rt_tbuf_register_handle((uintptr_t)data, true);
  return (int64_t)(uintptr_t)data;
}

int64_t rt_tbuf_repeat(int64_t buffer, int64_t repeat_count) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer)
    return 0;
  int64_t *base = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
  if (!rt_tbuf_header_valid(base))
    return 0;
  int64_t count = base[1];
  int64_t elem_size = base[2];
  int64_t capacity = rt_tbuf_capacity_word(base[3]);
  if (count < 0 || elem_size <= 0 || capacity < count)
    return 0;
  if (repeat_count <= 0 || count == 0)
    return rt_tbuf_new_raw(0, elem_size);
  if (count > INT64_MAX / repeat_count)
    return 0;
  int64_t total_count = count * repeat_count;
  if (!rt_tbuf_capacity_fits(total_count, elem_size))
    return 0;
  /*
   * Repetition is also used by pattern matching and other dynamic consumers.
   * Promote raw scalar buffers to descriptor storage so the repeated result
   * retains per-element runtime kind information instead of exposing an
   * untyped elem-8 payload.
   */
  int64_t out_elem_size = elem_size == 8 ? 24 : elem_size;
  int64_t out = rt_tbuf_new_raw(total_count, out_elem_size);
  if (!out)
    return 0;
  if (out_elem_size != elem_size) {
    ((int64_t *)((uintptr_t)out - RT_NATIVE_TBUF_HEADER))[1] = 0;
    int64_t out_count = 0;
    for (int64_t r = 0; r < repeat_count; ++r) {
      for (int64_t i = 0; i < count; ++i) {
        int64_t value = rt_tbuf_get(buffer, i, 0);
        if (!rt_tbuf_append_raw(out, value, rt_native_is_str(value)))
          return 0;
        out_count++;
      }
    }
    (void)out_count;
    return out;
  }
  size_t chunk = (size_t)count * (size_t)elem_size;
  unsigned char *src = (unsigned char *)(uintptr_t)buffer;
  unsigned char *dst = (unsigned char *)(uintptr_t)out;
  memcpy(dst, src, chunk);
  size_t filled = chunk;
  size_t total = (size_t)total_count * (size_t)elem_size;
  while (filled < total) {
    size_t copy = filled < total - filled ? filled : total - filled;
    memcpy(dst + filled, dst, copy);
    filled += copy;
  }
  return out;
}
int64_t rt_tbuf_extend(int64_t buffer, int64_t other) {
  buffer = rt_tbuf_resolve_handle(buffer);
  other = rt_tbuf_resolve_handle(other);
  if (!buffer || !other)
    return buffer;
  int64_t count = rt_tbuf_len_raw(other);
  int64_t *other_hdr = NULL;
  if (rt_tbuf_known_handle((uintptr_t)other) &&
      rt_header_readable_cached((uintptr_t)other - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *candidate = (int64_t *)((uintptr_t)other - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(candidate))
      other_hdr = candidate;
  }
  for (int64_t i = 0; i < count; ++i) {
    if (other_hdr && other_hdr[2] == 8) {
      /*
       * Compact tbuf slots are raw scalars, not boxed `any` values. Keep
       * their integer payload intact while carrying native string identity.
       */
      int64_t item = rt_tbuf_get(other, i, 0);
      bool is_string = is_v_str(item);
      buffer = rt_tbuf_append_raw(buffer, item, is_string);
    } else {
      int64_t item = rt_tbuf_get_any(other, i, 0);
      buffer = rt_tbuf_append_tagged(buffer, item, 0);
    }
    if (!buffer)
      return 0;
  }
  return buffer;
}

int64_t rt_tbuf_concat_raw(int64_t left, int64_t right) {
  left = rt_tbuf_resolve_handle(left);
  right = rt_tbuf_resolve_handle(right);
  if (!left && !right)
    return 0;
  if (!left)
    return rt_tbuf_clone_raw(right);
  if (!right)
    return rt_tbuf_clone_raw(left);
  int64_t count_l = rt_tbuf_len_raw(left);
  int64_t count_r = rt_tbuf_len_raw(right);
  int64_t *base_l = (uintptr_t)left >= 4096
                        ? (int64_t *)((uintptr_t)left - RT_NATIVE_TBUF_HEADER)
                        : NULL;
  int64_t *base_r = (uintptr_t)right >= 4096
                        ? (int64_t *)((uintptr_t)right - RT_NATIVE_TBUF_HEADER)
                        : NULL;
  int64_t elem_size_l =
      (base_l && rt_tbuf_header_valid(base_l)) ? base_l[2] : 24;
  int64_t elem_size_r =
      (base_r && rt_tbuf_header_valid(base_r)) ? base_r[2] : 24;
  int64_t elem_size =
      (elem_size_l == 24 || elem_size_r == 24) ? 24 : elem_size_l;
  int64_t out = rt_tbuf_new_raw(0, elem_size);
  if (!out)
    return 0;
  for (int64_t i = 0; i < count_l; ++i) {
    int64_t val = rt_tbuf_get(left, i, 0);
    out = rt_tbuf_append_raw(out, val, rt_native_is_str(val));
  }
  for (int64_t i = 0; i < count_r; ++i) {
    int64_t val = rt_tbuf_get(right, i, 0);
    out = rt_tbuf_append_raw(out, val, rt_native_is_str(val));
  }
  return out;
}

static void rt_container_oom(const char *message) {
  /*
   * Failure reporting itself must not require another heap allocation.
   * rt_panic runs active cleanup and transfers to a handler or exits.
   */
  fputs(message, stderr);
  rt_panic(0);
  abort();
}

int64_t rt_set_key_from_any(int64_t key) {
  return is_int(key) && !is_v_flt(key) ? rt_any_to_i64(key) : key;
}

static bool ny_set_key_equal(int64_t a, int64_t b) {
  if (a == b)
    return true;
  if (is_v_flt(a) && is_v_flt(b))
    return rt_f64_bits(rt_flt_unbox_double(a)) ==
           rt_f64_bits(rt_flt_unbox_double(b));
  if (is_v_str(a) && is_v_str(b))
    return rt_cstr_eq(a, b);
  return false;
}

static int64_t rt_set_add_in_place(int64_t set_value, int64_t key) {
  int64_t heap = rt_heap_object_ptr(set_value);
  int64_t tag = 0;
  if (!heap || !rt_try_read_i64((uintptr_t)heap - 8, &tag) || tag != TAG_SET)
    return 0;
  set_value = heap;
  int64_t cap = *(int64_t *)((char *)(uintptr_t)set_value + 8);
  RT_UNTAG_INT(cap);
  if (cap <= 0 || (cap & (cap - 1)) != 0)
    return set_value;
  int64_t count = *(int64_t *)((char *)(uintptr_t)set_value + 0);
  if (count * 10 >= cap * 7) {
    if (cap >= (INT64_C(1) << 27))
      rt_container_oom("container capacity overflow\n");
    if (cap > ((INT64_MAX - 16) / 24) / 2 || rt_user_alloc_injected_failure())
      rt_container_oom("out of memory growing set\n");
    int64_t newcap = cap * 2;
    int64_t ns = rt_malloc(rt_tag_v(16 + newcap * 24));
    if (!ns)
      rt_container_oom("out of memory growing set\n");
    *(int64_t *)((char *)(uintptr_t)ns - 8) = TAG_SET;
    *(int64_t *)((char *)(uintptr_t)ns + 0) = 0;
    *(int64_t *)((char *)(uintptr_t)ns + 8) = newcap;
    memset((char *)(uintptr_t)ns + 16, 0, (size_t)newcap * 24);
    for (int64_t i = 0; i < cap; ++i) {
      int64_t off = 16 + i * 24;
      if (*(int64_t *)((char *)(uintptr_t)set_value + off + 16) == 1)
        rt_set_add_in_place(ns,
                            *(int64_t *)((char *)(uintptr_t)set_value + off));
    }
    rt_free(set_value);
    return rt_set_add_in_place(ns, key);
  }
  uint64_t hash = (uint64_t)key;
  bool key_is_string = is_v_str(key);
  if (key_is_string) {
    hash = 2166136261u;
    int64_t n = rt_cstr_len(key);
    const unsigned char *s = (const unsigned char *)(uintptr_t)key;
    for (int64_t i = 0; i < n; ++i)
      hash = ((hash ^ s[i]) * 16777619u) & 0x7fffffffu;
  } else if (is_v_flt(key)) {
    hash = (uint64_t)rt_f64_bits(rt_flt_unbox_double(key));
  }
  int64_t idx = (int64_t)(hash & (uint64_t)(cap - 1));
  for (int64_t probes = 0; probes < cap; ++probes) {
    int64_t off = 16 + idx * 24;
    int64_t state = *(int64_t *)((char *)(uintptr_t)set_value + off + 16);
    int64_t old = *(int64_t *)((char *)(uintptr_t)set_value + off);
    if (state == 1 && ny_set_key_equal(old, key))
      return set_value;
    if (state == 0 || state == 2) {
      *(int64_t *)((char *)(uintptr_t)set_value + off) = key;
      *(int64_t *)((char *)(uintptr_t)set_value + off + 8) = 1;
      *(int64_t *)((char *)(uintptr_t)set_value + off + 16) = 1;
      (*(int64_t *)((char *)(uintptr_t)set_value + 0))++;
      return set_value;
    }
    idx = (idx + 1) & (cap - 1);
  }
  return set_value;
}

/*
 * Public native boundary for the typed set method.  Keeping insertion,
 * resizing, hashing, and string equality in one runtime implementation makes
 * attached-method lowering use the same representation contract as `+` and
 * set constructors.
 */
int64_t rt_set_add_raw(int64_t set_value, int64_t key) {
  /*
   * A generic `set` local can arrive tagged even though its payload is a
   * managed set pointer.  The in-place helper mutates the decoded object but
   * returns its original argument; returning that tagged word under the
   * native typed-buffer ABI makes subsequent `.len` read the wrong value.
   */
  int64_t heap = rt_heap_object_ptr(set_value);
  int64_t result = heap ? rt_set_add_in_place(heap, key) : 0;
  return result;
}

static int64_t rt_add_raw_impl(int64_t left, int64_t right) {
  int64_t set_result = rt_set_add_in_place(left, right);
  if (set_result)
    return set_result;
  int dim_l = ny_vec_dim_impl(left);
  int dim_r = ny_vec_dim_impl(right);
  if (dim_l > 0 && dim_r > 0)
    return rt_vec_add_raw(left, right);
  /*
   * Dynamic sequence parameters arrive as managed strings after the native
   * call boundary has materialized their length/tag metadata.  Keep those
   * values on the managed string path: treating their addresses as raw
   * integers silently turns `+` into pointer arithmetic.  The string helper
   * also handles mixed managed/raw values through the common formatter.
   */
  if (is_v_str(left) || is_v_str(right))
    return rt_str_concat(left, right);
  if (rt_native_is_str(left) || rt_native_is_str(right)) {
    return rt_cstr_concat(rt_native_is_str(left) ? left : rt_any_to_cstr(left),
                          rt_native_is_str(right) ? right
                                                  : rt_any_to_cstr(right));
  }
  if (left || right) {
    bool is_tbuf_l = rt_tbuf_check_fast_lookup(left, NULL) == RT_TBUF_OK;
    bool is_tbuf_r = rt_tbuf_check_fast_lookup(right, NULL) == RT_TBUF_OK;
    if (is_tbuf_l && !is_tbuf_r)
      return rt_tbuf_append_raw(left, right, rt_native_is_str(right));
    if ((is_tbuf_l && is_tbuf_r) || (!left && is_tbuf_r) ||
        (!right && is_tbuf_l)) {
      return rt_tbuf_concat_raw(left, right);
    }
  }
  return left + right;
}

/*
 * Typed native NYIR values are raw i64s; keep their arithmetic separate from
 * the tagged dynamic ABI used by any-valued LLVM/JIT calls.  Sharing the old
 * helper made tagged values 1 and 2 add as 3 rather than producing the boxed
 * value for integer 3.
 */
int64_t rt_raw_add(int64_t left, int64_t right) {
  /*
   * A value produced by a dynamic operation may promote to BigInt before the
   * surrounding expression is reclassified as raw.  Keep this mixed case on
   * the BigInt path instead of pointer arithmetic in the raw helper.
   */
  if (rt_value_tag(left) == TAG_BIGINT || rt_value_tag(right) == TAG_BIGINT)
    return rt_bigint_add(rt_bigint_operand(left), rt_bigint_operand(right));
  return rt_add_raw_impl(left, right);
}

int64_t rt_any_to_i64(int64_t value) {
  if (is_int(value) && !NY_NATIVE_IS(value))
    return rt_untag_v(value);
  if (is_v_flt(value))
    return (int64_t)rt_flt_unbox_double(value);
  if (NY_NATIVE_IS(value) && NY_NATIVE_DECODE(value) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    if (rt_tbuf_check_fast_lookup(decoded, NULL) == RT_TBUF_OK)
      return decoded;
  }
  /*
   * Even words other than boxed floats and native handles (handled above)
   * convert only when they are a heap BigInt; strings, containers and raw
   * addresses all come back unchanged. Skip the string and object probes,
   * which cost two registry lookups per call in raw-buffer loops (glTF
   * vertex packing did four per vertex).
   */
  if ((value & 1) == 0) {
    /*
     * A managed object's tag is its header word (what rt_value_tag reads
     * first for heap objects); the generic classifier's foreign-buffer
     * probes are not needed to recognize a BigInt.
     */
    if ((value & 15) == 0 && is_heap_ptr(value) &&
        *(const int64_t *)((const char *)(uintptr_t)value - 8) == TAG_BIGINT)
      return rt_bigint_to_i64_raw(value);
    return value;
  }
  /*
   * Headerless JIT string constants may have an odd address. Check both
   * string representations before the low-bit integer test, otherwise a raw
   * C-string pointer is shifted as though it were tagged integer data.
   */
  int64_t heap_v = rt_heap_object_ptr(value);
  if (heap_v ? is_v_str_managed(heap_v) : is_v_str_unmanaged(value))
    return value;
  /*
   * Aligned pointer-shaped words already have the raw-i64 representation this
   * helper promises. Check heap BigInts first because they are the one managed
   * heap pointer that must be converted to a scalar. Native typed-buffer
   * handles are also even pointers, so validating their buffer header here is
   * unnecessary; keep the explicit validation below for odd handles, which
   * overlap the tagged-integer bit and cannot use the generic pointer test.
   * (is_heap_ptr(value) holds exactly when the managed object is the value
   * itself, 16-byte aligned.)
   */
  if (heap_v == value && (value & 15) == 0 &&
      rt_value_tag(value) == TAG_BIGINT)
    return rt_bigint_to_i64_raw(value);
  if (is_any_ptr(value))
    return value;
  /*
   * Odd dynamic container handles overlap the tagged-integer bit. Check these
   * native buffer/header forms before the low-bit tagged-integer test;
   * otherwise a form/list returned by a callback is mistaken for an integer
   * and shifted.
   */
  if (rt_tbuf_check_fast_lookup(value, NULL) == RT_TBUF_OK)
    return value;
  return value;
}

/*
 * `int(x)` for a dynamic x. Same as rt_any_to_i64, except that a string
 * parses as decimal text, as `int(text)` does when the argument is statically
 * a str; rt_any_to_i64 passes strings through, so `int(os.env("N") ?? "5")`
 * used to return the string's address. Only words rt_any_to_i64 left
 * unchanged pay the string test.
 */
int64_t rt_int_value(int64_t value) {
  int64_t r = rt_any_to_i64(value);
  if (r == value && rt_is_str(value))
    return rt_atoi(value);
  return r;
}

/*
 * Truthiness for a raw element-8 native sequence slot.  Raw zero is nil/zero,
 * while raw one is the integer 1 (not tagged zero); the ordinary dynamic
 * predicate cannot distinguish those representations after the slot load.
 */
int64_t rt_raw_truthy(int64_t value) {
  if (value == 0)
    return 0;
  if (is_v_str(value))
    return rt_cstr_len(value) > 0 ? 1 : 0;
  if (rt_magic_tbuf_elem_size(value) > 0)
    return 1;
  if (is_heap_ptr(value)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)value - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE)
      return *(int64_t *)((char *)(uintptr_t)value) != rt_tag_v(0) ? 1 : 0;
  }
  return 1;
}

int64_t rt_any_add(int64_t left, int64_t right) {
  /*
   * Tagged integers are odd; every boxed object is even.  Skip the probes.
   */
  if (is_int(left) && is_int(right)) {
    int64_t sum = 0;
    if (!__builtin_add_overflow(rt_untag_v(left), rt_untag_v(right), &sum) &&
        ny_small_int_fits_i64(sum))
      return rt_tag_v(sum);
  }
  int64_t set = rt_heap_object_ptr(left);
  if (set && rt_set_layout(set))
    return rt_set_add_raw(set, rt_set_key_from_any(right));
  if (!is_int(left) && rt_value_tag(left) == TAG_FLOAT)
    return rt_flt_box_double(rt_any_to_f64(left) + rt_any_to_f64(right));
  if (!is_int(right) && rt_value_tag(right) == TAG_FLOAT)
    return rt_flt_box_double(rt_any_to_f64(left) + rt_any_to_f64(right));
  if (rt_value_tag(left) == TAG_BIGINT || rt_value_tag(right) == TAG_BIGINT)
    return rt_bigint_add(rt_bigint_operand(left), rt_bigint_operand(right));
  /*
   * Boxed floats can be pointer-shaped values with the low bit set.  They
   * must reach the float implementation before the tagged-integer test.
   */
  if (is_v_flt(left) || is_v_flt(right))
    return rt_add_raw_impl(left, right);
  bool left_raw_ptr =
      is_any_ptr(left) && !is_v_str(left) &&
      rt_magic_tbuf_elem_size(left) <= 0 && !NY_DYNAMIC_CALLABLE_IS(left) &&
      !NY_NATIVE_IS(left) &&
      (rt_value_tag(left) == 0 || rt_value_tag(left) == TAG_CLOSURE);
  bool right_raw_ptr =
      is_any_ptr(right) && !is_v_str(right) &&
      rt_magic_tbuf_elem_size(right) <= 0 && !NY_DYNAMIC_CALLABLE_IS(right) &&
      !NY_NATIVE_IS(right) &&
      (rt_value_tag(right) == 0 || rt_value_tag(right) == TAG_CLOSURE);
  if (left_raw_ptr && is_int(right))
    return rt_tag_v(left + rt_untag_v(right));
  if (is_int(left) && right_raw_ptr)
    return rt_tag_v(right + rt_untag_v(left));
  if (is_int(left) && is_int(right)) {
    int64_t l = rt_untag_v(left);
    int64_t r = rt_untag_v(right);
    int64_t sum = 0;
    if (!__builtin_add_overflow(l, r, &sum) && ny_small_int_fits_i64(sum)) {
      return rt_tag_v(sum);
    }
    return rt_bigint_add(left, right);
  }
  return rt_add_raw_impl(left, right);
}

int64_t rt_bigint_neg_raw(int64_t value) {
  /*
   * Native literal lowering passes out-of-range integer literals as raw
   * signed values, while ordinary runtime values use Nytrix's tagged format.
   * Normalize that boundary before asking the BigInt helpers to negate it.
   */
  if (!is_int(value) && rt_value_tag(value) != TAG_BIGINT)
    value = rt_bigint_from_i64_raw(value);
  return rt_bigint_sub(rt_bigint_from_i64_raw(0), value);
}

int64_t rt_tbuf_slice(int64_t buffer, int64_t start, int64_t stop) {
  buffer = rt_tbuf_resolve_handle(buffer);
  const int64_t step = 1;
  int64_t count = rt_tbuf_len_raw(buffer);
  if (step == 0)
    return rt_tbuf_new_raw(0, 24);
  if (start < 0)
    start += count;
  if (stop < 0)
    stop += count;
  if (step > 0) {
    if (start < 0)
      start = 0;
    if (start > count)
      start = count;
    if (stop < 0)
      stop = 0;
    if (stop > count)
      stop = count;
  } else {
    if (start >= count)
      start = count - 1;
    if (start < -1)
      start = -1;
    if (stop >= count)
      stop = count - 1;
    if (stop < -1)
      stop = -1;
  }
  int64_t out = rt_tbuf_new_raw(0, 24);
  if (!out)
    return 0;
  for (int64_t i = start; step > 0 ? i < stop : i > stop; i += step) {
    int64_t value = rt_tbuf_get(buffer, i, 0);
    out = rt_tbuf_append_raw(out, value, rt_native_is_str(value));
    if (!out)
      return 0;
  }
  return out;
}

int64_t rt_tbuf_len_raw(int64_t buffer) {
  if (!buffer)
    return 0;
  /*
   * A current handle-cache entry proves allocator provenance for this
   * canonical payload. Avoid repeated forwarding/registry checks for length
   * queries in typed-list loops, retaining the full resolver for other
   * representations and malformed headers.
   */
  uintptr_t data_addr = (uintptr_t)buffer;
  if (data_addr >= 4096 && (data_addr & 7u) == 0 &&
      rt_tbuf_cached_handle_fast(data_addr)) {
    const int64_t *hdr = (const int64_t *)(data_addr - RT_NATIVE_TBUF_HEADER);
    bool readable = true;
#if NY_WITH_ASAN
    readable = !__asan_region_is_poisoned((void *)hdr, RT_NATIVE_TBUF_HEADER);
#endif
    if (readable && (uint64_t)hdr[0] == NY_NATIVE_TBUF_MAGIC && hdr[1] >= 0 &&
        hdr[2] > 0 && rt_tbuf_capacity_word(hdr[3]) >= hdr[1])
      return hdr[1];
  }
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer)
    return 0;
  /*
   * Static literal buffers are compiler-emitted tbufs too, but they are not
   * entered in the dynamic handle registry.  The readable-header check is
   * the safe provenance gate for both forms.
   */
  if (rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      return hdr[1];
    }
  }
  if (is_ptr(buffer) && is_heap_ptr(buffer)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)buffer - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)buffer + 0);
      return is_int(len_v) ? (len_v >> 1) : len_v;
    }
    if (tag == TAG_RANGE) {
      int64_t start = *(int64_t *)((char *)(uintptr_t)buffer + 0);
      int64_t stop = *(int64_t *)((char *)(uintptr_t)buffer + 8);
      int64_t step = *(int64_t *)((char *)(uintptr_t)buffer + 16);
      if (step > 0 && start < stop)
        return (stop - start + step - 1) / step;
      if (step < 0 && start > stop)
        return (start - stop - step - 1) / (-step);
      return 0;
    }
  }
  /*
   * Dynamic `any` strings share the `.len` surface with list values.
   */
  if (rt_native_is_str(buffer))
    return rt_cstr_len(buffer);
  if (rt_sequence_tag(buffer) == TAG_BYTES)
    return rt_len(buffer);
  return 0;
}

int64_t rt_tbuf_is_raw(int64_t buffer) {
  buffer = rt_tbuf_resolve_handle(buffer);
  return buffer && rt_tbuf_check_fast_lookup(buffer, NULL) == RT_TBUF_OK;
}
int64_t rt_tbuf_reserve(int64_t buffer, int64_t capacity) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer || capacity < 0 ||
      !rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                 RT_NATIVE_TBUF_HEADER))
    return buffer;
  int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
  if (!rt_tbuf_header_valid(hdr))
    return buffer;
  int64_t count = hdr[1], elem_size = hdr[2];

  int64_t old_capacity = rt_tbuf_capacity_word(hdr[3]);
  int64_t outer_flag = hdr[3] & RT_TBUF_TUPLE_FLAG;
  if (count < 0 || elem_size <= 0 || old_capacity < count ||
      capacity <= old_capacity || !rt_tbuf_capacity_fits(capacity, elem_size))
    return buffer;
  size_t old_bytes =
      RT_NATIVE_TBUF_HEADER + (size_t)old_capacity * (size_t)elem_size;
  size_t new_bytes =
      RT_NATIVE_TBUF_HEADER + (size_t)capacity * (size_t)elem_size;
  bool keep_alias = rt_tbuf_known_handle((uintptr_t)buffer);
  unsigned char *grown = NULL;
  if (keep_alias) {
    grown = (unsigned char *)rt_fc_block_alloc(new_bytes);
    if (!grown)
      grown = malloc(new_bytes);
    if (grown)
      memcpy(grown, (unsigned char *)hdr, old_bytes);
  } else if (is_heap_ptr((int64_t)(uintptr_t)hdr)) {
    grown = rt_oracle_realloc((unsigned char *)hdr, new_bytes);
  } else {
    grown = malloc(new_bytes);
    if (grown)
      memcpy(grown, (unsigned char *)hdr, old_bytes);
  }
  if (!grown)
    return buffer;
  if (!rt_fc_pool_owns(grown))
    rt_map_oracle_add((uintptr_t)grown, new_bytes);
  memset(grown + old_bytes, 0, new_bytes - old_bytes);
  int64_t *new_hdr = (int64_t *)grown;
  new_hdr[0] = (int64_t)NY_NATIVE_TBUF_MAGIC;
  new_hdr[3] = outer_flag | capacity;
  if (keep_alias)
    rt_tbuf_replace_handle((uintptr_t)buffer,
                           (uintptr_t)(grown + RT_NATIVE_TBUF_HEADER));
  else
    rt_tbuf_register_handle((uintptr_t)(grown + RT_NATIVE_TBUF_HEADER), true);
  return (int64_t)(uintptr_t)(grown + RT_NATIVE_TBUF_HEADER);
}
int64_t rt_tbuf_clear_raw(int64_t buffer) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer)
    return buffer;
  if (rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      hdr[1] = 0;
      return buffer;
    }
  }
  if (is_ptr(buffer) && is_heap_ptr(buffer)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)buffer - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      *(int64_t *)((char *)(uintptr_t)buffer + 0) = 0;
      return buffer;
    }
  }
  return buffer;
}

/*
 * Clear the dynamic container surface without relying on which attached
 * overload the frontend selected.  In particular, tuples are immutable in
 * the language and therefore produce a fresh empty tuple rather than being
 * treated as mutable lists.
 */
int64_t rt_clear_raw(int64_t value) {
  int64_t tag = rt_sequence_tag(value);
  if (tag == TAG_TUPLE) {
    int64_t elem = rt_magic_tbuf_elem_size(value);
    int64_t out = rt_tbuf_new_raw(0, elem > 0 ? elem : 24);
    return out ? rt_list_as_tuple(out) : value;
  }
  if (tag == TAG_LIST)
    return rt_magic_tbuf_elem_size(value) > 0 ? rt_tbuf_clear_raw(value)
                                              : value;
  if (ny_native_dict_ptr(value))
    return rt_dict_clear_raw(value);
  if (rt_set_layout(value)) {
    int64_t cap = *(int64_t *)((uintptr_t)value + 8);
    if (is_int(cap))
      cap = rt_untag_v(cap);
    if (cap > 0 && (uint64_t)cap <= (SIZE_MAX - 16u) / 24u)
      memset((unsigned char *)(uintptr_t)value + 16, 0, (size_t)cap * 24u);
    *(int64_t *)(uintptr_t)value = 0;
    return value;
  }
  if (is_v_str(value))
    return rt_alloc_string_len("", 0);
  return value;
}
int64_t rt_tbuf_eq_raw(int64_t left, int64_t right) {
  left = rt_tbuf_resolve_handle(left);
  right = rt_tbuf_resolve_handle(right);
  if (left == right)
    return NY_IMM_TRUE;
  if (!left || !right)
    return NY_IMM_FALSE;
  bool left_str = is_v_str(left), right_str = is_v_str(right);
  if (left_str || right_str) {
    if (left_str && right_str)
      return rt_cstr_eq(left, right) ? NY_IMM_TRUE : NY_IMM_FALSE;
    return NY_IMM_FALSE;
  }
  if (rt_value_tag(left) == TAG_RANGE)
    left = rt_range_values_raw(left);
  if (rt_value_tag(right) == TAG_RANGE)
    right = rt_range_values_raw(right);
  int64_t len_l = rt_tbuf_len_raw(left);
  int64_t len_r = rt_tbuf_len_raw(right);
  int64_t elem_l = rt_magic_tbuf_elem_size(left);
  int64_t elem_r = rt_magic_tbuf_elem_size(right);
  if (len_l != len_r)
    return NY_IMM_FALSE;
  for (int64_t i = 0; i < len_l; ++i) {
    int64_t vl = rt_tbuf_get(left, i, 0);
    int64_t vr = rt_tbuf_get(right, i, 0);
    int64_t tag_l = 0, tag_r = 0;
    if (elem_l >= 24)
      memcpy(&tag_l,
             (unsigned char *)(uintptr_t)left + (size_t)i * (size_t)elem_l + 16,
             sizeof(tag_l));
    if (elem_r >= 24)
      memcpy(&tag_r,
             (unsigned char *)(uintptr_t)right + (size_t)i * (size_t)elem_r +
                 16,
             sizeof(tag_r));
    /*
     * Descriptor lists record the scalar payload and its raw tag separately;
     * elem-8 lists carry an untagged payload. Compare the payload domain
     * explicitly before the generic dynamic comparator, which cannot infer
     * whether an odd integer came from either layout.
     */
    if (tag_l == 1 && tag_r == 1) {
      if (elem_l >= 24 && elem_r >= 24 && vl == vr)
        continue;
      if (elem_l == 8 && elem_r >= 24 && rt_untag_v(vl) == vr)
        continue;
      if (elem_l >= 24 && elem_r == 8 && vl == rt_untag_v(vr))
        continue;
    }
    /*
     * A typed buffer can itself be an element of an elem-8 buffer.  Those
     * slots contain raw handles, so scalar normalization below must not turn
     * a nested sequence into an integer-like dynamic value.  Compare nested
     * buffers structurally here; this also keeps equality recursive for
     * chunk/window/enumerate results.
     */
    if (rt_magic_tbuf_elem_size(vl) > 0 && rt_magic_tbuf_elem_size(vr) > 0) {
      int64_t nested = rt_tbuf_eq_raw(vl, vr);
      if (nested != NY_IMM_TRUE)
        return NY_IMM_FALSE;
      continue;
    }
    /*
     * Mixed list producers may leave one elem-8 slot in raw form while the
     * other carries the public tagged integer.  Resolve that ambiguity before
     * the normalisation below (which otherwise tags an already-tagged odd
     * word a second time).
     */
    if (is_int(vl) && is_int(vr) &&
        (vl == rt_untag_v(vr) || vr == rt_untag_v(vl)))
      continue;
    /*
     * Elem-8 buffers carry raw scalar payloads, whereas descriptor buffers
     * return canonical dynamic values. Normalize only the unambiguous scalar
     * side before comparing mixed representations.
     */
    if (elem_l == 8 && !is_ptr(vl) && !rt_native_is_str(vl) && !is_v_flt(vl))
      vl = rt_tag_v(vl);
    if (elem_r == 8 && !is_ptr(vr) && !rt_native_is_str(vr) && !is_v_flt(vr))
      vr = rt_tag_v(vr);
    /*
     * A raw elem-8 integer zero and canonical tagged zero are the same
     * sequence element; outside sequence comparison zero remains nil.
     */
    if ((vl == 0 && vr == rt_tag_v(0)) || (vr == 0 && vl == rt_tag_v(0)) ||
        (is_int(vl) && is_int(vr) &&
         (rt_untag_v(vl) == vr || rt_untag_v(vr) == vl)) ||
        (!is_int(vl) && is_int(vr) && vl == rt_untag_v(vr)) ||
        (is_int(vl) && !is_int(vr) && rt_untag_v(vl) == vr))
      continue;
    int64_t item_eq = rt_any_eq(vl, vr);
    if (item_eq != NY_IMM_TRUE)
      return NY_IMM_FALSE;
  }
  return NY_IMM_TRUE;
}
int64_t rt_tbuf_clone_raw(int64_t buffer) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer)
    return 0;
  if (!rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                 RT_NATIVE_TBUF_HEADER))
    return 0;
  int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
  if (!rt_tbuf_header_valid(hdr))
    return 0;
  int64_t count = hdr[1], elem_size = hdr[2];
  if (count < 0 || elem_size <= 0 ||
      (uint64_t)count > SIZE_MAX / (uint64_t)elem_size)
    return 0;
  int64_t out = rt_tbuf_new_raw(count, elem_size);
  if (out && count)
    memcpy((void *)(uintptr_t)out, (void *)(uintptr_t)buffer,
           (size_t)count * (size_t)elem_size);
  if (out) {
    int64_t *out_hdr = (int64_t *)((uintptr_t)out - RT_NATIVE_TBUF_HEADER);
    out_hdr[3] =
        (hdr[3] & RT_TBUF_TUPLE_FLAG) | rt_tbuf_capacity_word(out_hdr[3]);
  }
  return out;
}

/*
 * Clone at the dynamic sequence/object boundary.  The interpreter and native
 * backends both expose clone(any), so the operation must inspect the value's
 * representation rather than selecting one container ABI from a source-level
 * overload.
 */
int64_t rt_clone_raw(int64_t value) {
  int64_t seq_tag = rt_sequence_tag(value);
  if (seq_tag == TAG_LIST || seq_tag == TAG_TUPLE) {
    if (rt_magic_tbuf_elem_size(value) > 0) {
      int64_t copy = rt_tbuf_clone_raw(value);
      if (copy && seq_tag == TAG_TUPLE) {
        int64_t *hdr = (int64_t *)((uintptr_t)copy - RT_NATIVE_TBUF_HEADER);
        hdr[3] &= ~RT_TBUF_TUPLE_FLAG;
      }
      return copy;
    }
    /*
     * The public clone surface returns an ordinary list for tuples.
     */
    return rt_list_copy_with_tag(value, TAG_LIST);
  }
  if (ny_native_dict_ptr(value))
    return rt_dict_clone_raw(value);
  /*
   * bytes are mutable: returning the same buffer made every write to the
   * "copy" change the original. Strings stay shared (immutable).
   */
  if (is_heap_ptr(value) && rt_value_tag(value) == TAG_BYTES) {
    int64_t n = rt_untag_v(*(int64_t *)((char *)(uintptr_t)value - 16));
    if (n < 0)
      return 0;
    int64_t copy = rt_bytes_new_raw(n);
    if (copy && n > 0)
      memcpy((void *)(uintptr_t)copy, (void *)(uintptr_t)value, (size_t)n);
    return copy;
  }
  return value;
}
int64_t rt_tbuf_swap(int64_t buffer, int64_t left, int64_t right) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer)
    return buffer;
  if (rt_tbuf_known_handle((uintptr_t)buffer) &&
      rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t count = hdr[1], elem_size = hdr[2];
      if (count < 0 || elem_size <= 0 ||
          (uint64_t)count > SIZE_MAX / (uint64_t)elem_size)
        return buffer;
      if (left < 0)
        left += count;
      if (right < 0)
        right += count;
      if (left < 0 || left >= count || right < 0 || right >= count ||
          left == right || (uint64_t)left > SIZE_MAX / (uint64_t)elem_size ||
          (uint64_t)right > SIZE_MAX / (uint64_t)elem_size)
        return buffer;
      unsigned char *data = (unsigned char *)(uintptr_t)buffer;
      size_t width = (size_t)elem_size;
      unsigned char *a = data + (size_t)left * width;
      unsigned char *b = data + (size_t)right * width;
      for (size_t i = 0; i < width; ++i) {
        unsigned char tmp = a[i];
        a[i] = b[i];
        b[i] = tmp;
      }
      return buffer;
    }
  }
  /*
   * Keep the bridge useful for legacy heap lists when it is called through
   * an embedding or mixed-ABI path.
   */
  if (is_ptr(buffer) && is_heap_ptr(buffer)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)buffer - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)buffer + 0);
      int64_t count = is_int(len_v) ? rt_untag_v(len_v) : len_v;
      if (left < 0)
        left += count;
      if (right < 0)
        right += count;
      if (left >= 0 && left < count && right >= 0 && right < count &&
          left != right) {
        int64_t *items = (int64_t *)((char *)(uintptr_t)buffer + 16);
        int64_t tmp = items[left];
        items[left] = items[right];
        items[right] = tmp;
      }
    }
  }
  return buffer;
}

int64_t rt_tbuf_set_i64_raw(int64_t buffer, int64_t index, int64_t value) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (NY_NATIVE_IS(buffer) && NY_NATIVE_DECODE(buffer) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(buffer);
    if (rt_tbuf_check_fast_lookup(decoded, NULL) == RT_TBUF_OK)
      buffer = decoded;
  }
  if (!buffer)
    return 0;
  /*
   * Indexed stores dominate typed-list loops. A successful cache probe is
   * allocator provenance for this exact, canonical payload pointer, so check
   * the compact header in place and avoid three registry/cache probes through
   * rt_tbuf_known_handle + rt_tbuf_header_valid. Forwarding/stale or malformed
   * entries continue through the full resolver below.
   */
  uintptr_t data_addr = (uintptr_t)buffer;
  if (data_addr > RT_NATIVE_TBUF_HEADER &&
      rt_tbuf_cached_handle_fast(data_addr)) {
    int64_t *hdr = (int64_t *)(data_addr - RT_NATIVE_TBUF_HEADER);
    bool header_readable = true;
#if NY_WITH_ASAN
    header_readable = !__asan_region_is_poisoned(hdr, RT_NATIVE_TBUF_HEADER);
#endif
    if (header_readable && (uint64_t)hdr[0] == NY_NATIVE_TBUF_MAGIC &&
        hdr[1] >= 0 && hdr[2] > 0 && rt_tbuf_capacity_word(hdr[3]) >= hdr[1]) {
      int64_t count = hdr[1], elem_size = hdr[2];
      int64_t capacity = rt_tbuf_capacity_word(hdr[3]);
      if (index < 0)
        index += count;
      if (index >= 0 && index < count && elem_size == 8) {
        ((int64_t *)data_addr)[index] = value;
        return buffer;
      }
      if (index >= 0 && index < capacity && elem_size >= 8 &&
          (uint64_t)index <= SIZE_MAX / (uint64_t)elem_size) {
        unsigned char *data = (unsigned char *)data_addr;
        unsigned char *slot = data + (size_t)index * (size_t)elem_size;
        if (index >= count) {
          size_t gap = (size_t)(index - count) * (size_t)elem_size;
          memset(data + (size_t)count * (size_t)elem_size, 0, gap);
          hdr[1] = index + 1;
        }
        memcpy(slot, &value, sizeof(value));
        if (elem_size >= 24) {
          int64_t len = rt_native_is_str(value) ? rt_cstr_len(value) : 0;
          int64_t tag = rt_value_tag(value);
          memcpy(slot + 8, &len, sizeof(len));
          memcpy(slot + 16, &tag, sizeof(tag));
        }
        return buffer;
      }
    }
  }
  if (rt_tbuf_known_handle((uintptr_t)buffer)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t count = hdr[1], elem_size = hdr[2];
      int64_t capacity = rt_tbuf_capacity_word(hdr[3]);
      if (index < 0)
        index += count;
      if (index >= 0 && index < count && elem_size == 8) {
        ((int64_t *)(uintptr_t)buffer)[index] = value;
        return buffer;
      }
      /*
       * Indexed assignment is allowed to materialize an element inside the
       * list's reserved capacity.  `list(n)` is intentionally empty, but
       * set_idx(list(n), 0, value) is the useful preallocated-list spelling;
       * append remains the operation that grows a list past its capacity.
       */
      if (index >= 0 && index < capacity && elem_size >= 8 &&
          (uint64_t)index <= SIZE_MAX / (uint64_t)elem_size) {
        unsigned char *data = (unsigned char *)(uintptr_t)buffer;
        unsigned char *slot = data + (size_t)index * (size_t)elem_size;
        if (index >= count) {
          size_t gap = (size_t)(index - count) * (size_t)elem_size;
          memset(data + (size_t)count * (size_t)elem_size, 0, gap);
          hdr[1] = index + 1;
        }
        memcpy(slot, &value, sizeof(value));
        if (elem_size >= 24) {
          int64_t len = rt_native_is_str(value) ? rt_cstr_len(value) : 0;
          int64_t tag = rt_value_tag(value);
          memcpy(slot + 8, &len, sizeof(len));
          memcpy(slot + 16, &tag, sizeof(tag));
        }
      } else {
        char msg[128];
        snprintf(msg, sizeof(msg),
                 "set index out of range: index=%" PRId64 ", size=%" PRId64,
                 index, count);
        rt_fail(rt_alloc_string("err.index"), rt_alloc_string(msg));
      }
      return buffer;
    }
  }
  if (is_ptr(buffer) && is_heap_ptr(buffer)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)buffer - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)buffer + 0);
      int64_t n = is_int(len_v) ? (len_v >> 1) : len_v;
      if (index < 0)
        index += n;
      if (index >= 0 && index < n)
        *(int64_t *)((char *)(uintptr_t)buffer + 16 + (size_t)index * 8) =
            value;
      else {
        char msg[128];
        snprintf(msg, sizeof(msg),
                 "set index out of range: index=%" PRId64 ", size=%" PRId64,
                 index, n);
        rt_fail(rt_alloc_string("err.index"), rt_alloc_string(msg));
      }
      return buffer;
    }
  }
  /*
   * This raw entry returns a native buffer handle, so failure is raw null.
   */
  return 0;
}

/*
 * Store an explicitly-typed float in a descriptor tbuf.
 */
int64_t rt_tbuf_set_f64_bits(int64_t buffer, int64_t index, int64_t bits) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (NY_NATIVE_IS(buffer) && NY_NATIVE_DECODE(buffer) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(buffer);
    if (rt_tbuf_check_fast_lookup(decoded, NULL) == RT_TBUF_OK)
      buffer = decoded;
  }
  if (!buffer)
    return 0;
  if (rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      /*
       * A compact word buffer has no per-element type metadata.  Widen it
       * before writing f64 bits so dynamic reads can distinguish a float
       * from an integer with the same payload.
       */
      if (hdr[2] == 8) {
        buffer = rt_tbuf_promote_descriptor(buffer);
        hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
      }
      int64_t count = hdr[1], elem_size = hdr[2];
      int64_t capacity = rt_tbuf_capacity_word(hdr[3]);
      if (index < 0)
        index += count;
      if (index >= 0 && index < capacity && elem_size >= 8 &&
          (uint64_t)index <= SIZE_MAX / (uint64_t)elem_size) {
        unsigned char *data = (unsigned char *)(uintptr_t)buffer;
        unsigned char *slot = data + (size_t)index * (size_t)elem_size;
        if (index >= count) {
          size_t gap = (size_t)(index - count) * (size_t)elem_size;
          memset(data + (size_t)count * (size_t)elem_size, 0, gap);
          hdr[1] = index + 1;
        }
        memcpy(slot, &bits, sizeof(bits));
        if (elem_size >= 24) {
          int64_t len = 0, tag = TAG_FLOAT;
          memcpy(slot + 8, &len, sizeof(len));
          memcpy(slot + 16, &tag, sizeof(tag));
        }
        return buffer;
      }
      char msg[128];
      snprintf(msg, sizeof(msg),
               "set float index out of range: index=%" PRId64 ", size=%" PRId64,
               index, count);
      rt_fail(rt_alloc_string("err.index"), rt_alloc_string(msg));
      return buffer;
    }
  }
  /*
   * The legacy managed-list bridge stores language values, not raw f64
   * payloads.  Preserve its tagged-value contract.
   */
  return rt_store_item_fast(buffer, rt_tag_v(index), rt_flt_box_val(bits));
}
/*
 * Store a dynamically tagged value into a descriptor buffer.  The NYIR
 * boundary supplies a raw index; keeping index and value contracts separate
 * is required because odd raw indices are valid positions.
 * NY_DBG_STORE traces float stores into descriptor lists. Read it once:
 * a getenv on every store was a visible share of UI frame time.
 */
static bool rt_dbg_store_enabled(void) {
  static _Atomic int enabled = -1;
  int v = atomic_load_explicit(&enabled, memory_order_relaxed);
  if (__builtin_expect(v >= 0, 1))
    return v != 0;
  const char *e = getenv("NY_DBG_STORE");
  int on = e && *e ? 1 : 0;
  atomic_store_explicit(&enabled, on, memory_order_relaxed);
  return on != 0;
}

int64_t rt_tbuf_set_tagged(int64_t buffer, int64_t index, int64_t value) {
  /*
   * Native NYIR callers pass a raw machine index.  Only the value is
   * dynamically tagged here; untagging an odd raw index turns 1 into 0 and
   * aliases adjacent descriptor slots.
   */
  int64_t raw_index = index;
  buffer = rt_tbuf_resolve_handle(buffer);
  /*
   * Native lowering may transport a pointer-like dynamic value in the
   * compact NY_NATIVE form. Descriptor slots store language values and need
   * the pointed-to string/container identity, not the transport word.
   */
  if (NY_NATIVE_IS(value) && NY_NATIVE_DECODE(value) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    if (rt_native_is_str(decoded) && !is_v_str(decoded))
      value = rt_cstr_to_str(decoded);
    else if (rt_magic_tbuf_elem_size(decoded) > 0 ||
             rt_heap_object_ptr(decoded) || is_v_str(decoded))
      value = decoded;
  }
  if (buffer &&
      (rt_tbuf_known_handle((uintptr_t)buffer) ||
       rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                 RT_NATIVE_TBUF_HEADER))) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr) && hdr[2] == 8) {
      if (is_int(value) && value != NY_IMM_TRUE && value != NY_IMM_FALSE)
        return rt_tbuf_set_i64_raw(buffer, raw_index, rt_untag_v(value));
      int64_t promoted = rt_tbuf_promote_descriptor(buffer);
      if (promoted != buffer || !rt_header_readable_cached(
                                    (uintptr_t)promoted - RT_NATIVE_TBUF_HEADER,
                                    RT_NATIVE_TBUF_HEADER))
        return rt_tbuf_set_tagged(promoted, raw_index, value);
      int64_t *promoted_hdr =
          (int64_t *)((uintptr_t)promoted - RT_NATIVE_TBUF_HEADER);
      if (rt_tbuf_header_valid(promoted_hdr) && promoted_hdr[2] >= 24)
        return rt_tbuf_set_tagged(promoted, raw_index, value);
    }
    if (rt_tbuf_header_valid(hdr) && hdr[2] >= 24) {
      int64_t count = hdr[1], elem_size = hdr[2];
      int64_t capacity = rt_tbuf_capacity_word(hdr[3]);
      if (raw_index < 0)
        raw_index += count;
      if (raw_index < 0 || raw_index >= capacity) {
        char msg[128];
        snprintf(msg, sizeof(msg),
                 "set index out of range: index=%" PRId64 ", size=%" PRId64,
                 raw_index, count);
        rt_fail(rt_alloc_string("err.index"), rt_alloc_string(msg));
        return 0;
      }
      unsigned char *slot = (unsigned char *)(uintptr_t)buffer +
                            (size_t)raw_index * (size_t)elem_size;
      int64_t tag =
          rt_is_bool_imm(value) ? NY_TBUF_TAG_BOOL : rt_value_tag(value);
      int64_t payload = value;
      /*
       * Descriptor slots carry a raw payload plus explicit metadata.  Keep
       * booleans as their immediate payloads; ordinary tagged integers are
       * untagged exactly once at this boundary.  Dynamic float boxes are
       * unboxed to their raw IEEE bits inline.
       */
      if (tag == TAG_FLOAT) {
        payload = rt_f64_bits(rt_flt_unbox_double(value));
        if (rt_dbg_store_enabled())
          fprintf(stderr, "[set_tagged f] val=%llx is_v_flt=%d payload=%llx\n",
                  (unsigned long long)value, (int)is_v_flt(value),
                  (unsigned long long)payload);
      } else if (tag == 1 && is_int(value) && value != NY_IMM_TRUE &&
                 value != NY_IMM_FALSE)
        payload = rt_untag_v(value);
      if (tag == 0)
        payload = 0;
      int64_t len = (tag == TAG_STR || tag == TAG_STR_CONST) && value >= 4096
                        ? rt_cstr_len(value)
                        : 0;
      if (raw_index >= count) {
        size_t gap = (size_t)(raw_index - count) * (size_t)elem_size;
        memset((unsigned char *)(uintptr_t)buffer +
                   (size_t)count * (size_t)elem_size,
               0, gap);
        hdr[1] = raw_index + 1;
      }
      memcpy(slot, &payload, sizeof(payload));
      memcpy(slot + 8, &len, sizeof(len));
      memcpy(slot + 16, &tag, sizeof(tag));
      return buffer;
    }
  }
  int64_t result = rt_tbuf_set_i64_raw(buffer, raw_index, value);
  return result ? result : rt_tag_v(0);
}
/*
 * rt_tbuf_get for a buffer rt_tbuf_check accepted: `buffer` is the payload
 * of `hdr`.
 */
static int64_t rt_tbuf_get_checked(int64_t buffer, const int64_t *hdr,
                                   int64_t index, int64_t fallback) {
  int64_t count = hdr[1], elem_size = hdr[2];
  if (index < 0)
    index += count;
  if (index >= 0 && index < count && elem_size == 8)
    return ((const int64_t *)(uintptr_t)buffer)[index];
  if (index >= 0 && index < count && elem_size >= 8 &&
      (uint64_t)index <= SIZE_MAX / (uint64_t)elem_size) {
    unsigned char *data = (unsigned char *)(uintptr_t)buffer;
    int64_t value = 0;
    int64_t tag = 0;
    memcpy(&value, data + (size_t)index * (size_t)elem_size, sizeof(value));
    /*
     * Dynamic descriptor lists keep f64 payload bits in slot 0 and the
     * runtime tag in slot 2.  Re-box float values at this ABI boundary;
     * callers of `any` APIs must receive a normal Ny float object, while
     * scalar 8-byte f64 buffers continue to return raw bits.
     */
    if (elem_size >= 24) {
      memcpy(&tag, data + (size_t)index * (size_t)elem_size + 16, sizeof(tag));
      /*
       * Descriptor slots store raw payloads; the dynamic decoders
       * (dynamic tbuf reads) apply
       * tags for `any` consumers.  Boxing integer tags here would make
       * this accessor disagree with elem-8 reads and with
       * `rt_tbuf_index_read_raw` for the same element.
       */
      if (tag == TAG_FLOAT && !is_v_flt(value))
        return rt_flt_box_val(value);
    }
    return value;
  }
  return fallback;
}

int64_t rt_tbuf_get(int64_t buffer, int64_t index, int64_t fallback) {
  const int64_t *checked_hdr = NULL;
  if (rt_tbuf_check_fast_lookup(buffer, &checked_hdr) == RT_TBUF_OK)
    return rt_tbuf_get_checked(
        (int64_t)((uintptr_t)checked_hdr + RT_NATIVE_TBUF_HEADER), checked_hdr,
        index, fallback);
  if (is_int(buffer)) {
    rt_fail(rt_alloc_string("err.type"),
            rt_alloc_string("get expects a string, bytes, list, tuple, dict, "
                            "range, or vector, got int"));
    return fallback;
  }
  if (!buffer)
    return fallback;
  if (is_ptr(buffer) && is_heap_ptr(buffer)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)buffer - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)buffer + 0);
      int64_t n = is_int(len_v) ? (len_v >> 1) : len_v;
      if (index < 0)
        index += n;
      if (index < 0 || index >= n)
        return fallback;
      return *(int64_t *)((char *)(uintptr_t)buffer + 16 + (size_t)index * 8);
    }
    if (tag == TAG_RANGE) {
      int64_t start = *(int64_t *)((char *)(uintptr_t)buffer + 0);
      int64_t stop = *(int64_t *)((char *)(uintptr_t)buffer + 8);
      int64_t step = *(int64_t *)((char *)(uintptr_t)buffer + 16);
      int64_t n = 0;
      if (step > 0 && start < stop)
        n = (stop - start + step - 1) / step;
      else if (step < 0 && start > stop)
        n = (start - stop - step - 1) / (-step);
      if (index < 0 && n >= 0 && index >= -n)
        index += n;
      if (index < 0 || index >= n)
        return fallback;
      return start + index * step;
    }
  }
  return fallback;
}

int64_t rt_value_get_tagged(int64_t value, int64_t key, int64_t fallback);

/*
 * Dynamic receiver reads must decode raw elem-8 scalar slots before they
 * enter callback/any arithmetic.  Keep the typed accessor above raw and make
 * this boundary explicit, including the ordinary fallback contract.
 */
static int64_t ny_native_box_tbuf_any(int64_t value);
static int64_t rt_sequence_tag(int64_t v);

/*
 * Dynamic-ABI element read for thread/async argument packing: elem-8
 * lists hold raw machine words, so scalar ints are tagged exactly once;
 * 24-byte descriptor slots already carry the tagged payload and are
 * returned as-is.
 */
int64_t rt_tbuf_dyn_elem(int64_t buffer, int64_t index, int64_t want_dynamic) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer)
    return 0;
  if (rt_tbuf_known_handle((uintptr_t)buffer) &&
      rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t count = hdr[1], elem_size = hdr[2];
      if (index < 0)
        index += count;
      if (index < 0 || index >= count)
        return 0;
      int64_t value = 0;
      memcpy(&value,
             (void *)((uintptr_t)buffer + (size_t)index * (size_t)elem_size),
             sizeof(value));
      if (elem_size >= 24) {
        int64_t tag = 0;
        memcpy(&tag,
               (void *)((uintptr_t)buffer + (size_t)index * (size_t)elem_size +
                        16),
               sizeof(tag));
        if (tag == 0) {
          /*
           * A descriptor with an unknown tag can still contain a concrete
           * raw payload.  Native literal construction uses that state for
           * scalar and nested-list elements; only a zero payload is the
           * canonical nil value.
           */
          if (value == 0)
            return 0;
          if (rt_magic_tbuf_elem_size(value) > 0 || is_v_str(value) ||
              rt_heap_object_ptr(value))
            return value;
          return ny_native_box_tbuf_any(value);
        }
        if (tag == TAG_FLOAT)
          return is_v_flt(value) ? value : rt_flt_box_val(value);
        if (tag == TAG_STR || tag == TAG_STR_CONST)
          return rt_cstr_to_str(value);
        if ((tag == 1 || tag == 3) && want_dynamic)
          return rt_tag_v(value);
        return value;
      }
      if (is_v_str(value) ||
          rt_heap_object_ptr(value))
        return value;
      if (want_dynamic)
        return rt_tag_v(value);
      return value;
    }
  }
  return 0;
}
int64_t rt_tbuf_get_any(int64_t buffer, int64_t index, int64_t fallback) {
  if (!buffer)
    return ny_native_box_tbuf_any(fallback);
  /*
   * One rt_tbuf_check settles the buffer: it follows forwarding headers,
   * decodes compact native handles (tag 6) whose payload is registered, and
   * validates the private header. (This used to resolve, decode, look the
   * handle up, probe the header's mapping and re-check it, and rt_tbuf_get
   * repeated all of it: six registry lookups per element read.)
   */
  const int64_t *checked_hdr = NULL;
  if (rt_tbuf_check_fast_lookup(buffer, &checked_hdr) == RT_TBUF_OK)
    buffer = (int64_t)((uintptr_t)checked_hdr + RT_NATIVE_TBUF_HEADER);
  if (checked_hdr) {
    const int64_t *hdr = checked_hdr;
    int64_t count = hdr[1], elem_size = hdr[2];
    if (index < 0)
      index += count;
    if (index < 0 || index >= count)
      return ny_native_box_tbuf_any(fallback);
    if (elem_size == 8) {
      int64_t value = ((const int64_t *)(uintptr_t)buffer)[index];
      /*
       * Raw magic-tbuf handles are not managed heap pointers, so `is_ptr`
       * intentionally rejects them.  They are nevertheless dynamic
       * container values and must cross an `any` read unchanged; tagging the
       * address turns it into a bogus integer and breaks nested lists.
       */
      return ny_native_box_tbuf_any(value);
    }
    if (elem_size >= 24) {
      const unsigned char *slot = (const unsigned char *)(uintptr_t)buffer +
                                  (size_t)index * (size_t)elem_size;
      int64_t value = 0;
      int64_t tag = 0;
      memcpy(&value, slot, sizeof(value));
      memcpy(&tag, slot + 16, sizeof(tag));
      if (tag == 0) {
        if (value == 0)
          return 0;
        if (rt_magic_tbuf_elem_size(value) > 0 || is_v_str(value) ||
            rt_heap_object_ptr(value))
          return value;
        return ny_native_box_tbuf_any(value);
      }
      if (tag == TAG_FLOAT) {
        int64_t out = is_v_flt(value) ? value : rt_flt_box_val(value);
        return out;
      }
      if (tag == NY_TBUF_TAG_BOOL)
        return value == NY_IMM_TRUE || value == 1 ? NY_IMM_TRUE
                                                  : NY_IMM_FALSE;
      if (tag == 121)
        return rt_cstr_to_str(value);
      if (tag == 1 || tag == 3)
        return rt_tag_v(value);
      return value;
    }
    int64_t value = rt_tbuf_get_checked(buffer, hdr, index, fallback);
    return ny_native_box_tbuf_any(value);
  }
  int64_t seq_tag = rt_sequence_tag(buffer);
  if (seq_tag == TAG_LIST || seq_tag == TAG_TUPLE) {
    int64_t raw = rt_load_item_fast(buffer, index);
    return ny_native_box_tbuf_any(raw);
  }
  if (seq_tag == TAG_RANGE)
    return rt_tag_v(rt_range_index_read_raw(buffer, index));
  /*
   * Unknown `any` receivers can still be dictionaries, strings, ranges, or
   * managed sequences. Delegate those cases to the generic accessor.
   */
  int64_t result = rt_value_get_tagged(buffer, index, fallback);
  /*
   * Unknown receivers are a miss, but the public any accessor still returns
   * the fallback in dynamic representation.  Normalize only the miss so
   * valid pointer/string/container results are left untouched.
   */
  return result == fallback ? ny_native_box_tbuf_any(result) : result;
}

int64_t rt_range_index_read_raw(int64_t range, int64_t index);

/*
 * Shared out-of-range rail for element index reads: report the failure and
 * return the neutral integer result callers hand back on a bad index.
 */
static inline int64_t rt_index_oob(void) {
  rt_fail(rt_alloc_string("err.index"),
          rt_alloc_string("index_read out of range"));
  return 0;
}

/*
 * Same rail for functions whose ABI returns a raw C string result.
 */
static inline int64_t rt_index_oob_cstr(void) {
  rt_fail(rt_alloc_string("err.index"),
          rt_alloc_string("index_read out of range"));
  return (int64_t)(uintptr_t)"";
}

int64_t rt_tbuf_index_read_raw(int64_t buffer, int64_t index) {
  /*
   * Typed integer indexing dominates hot loops.  A current cache hit proves
   * this is a canonical registered payload, so a checked i64 header can avoid
   * resolving the handle and probing the registry on every element read.
   */
  uintptr_t data_addr = (uintptr_t)buffer;
  if (data_addr > RT_NATIVE_TBUF_HEADER &&
      rt_tbuf_cached_handle_fast(data_addr)) {
    int64_t *hdr = (int64_t *)(data_addr - RT_NATIVE_TBUF_HEADER);
    bool header_readable = true;
#if NY_WITH_ASAN
    header_readable = !__asan_region_is_poisoned(hdr, RT_NATIVE_TBUF_HEADER);
#endif
    if (header_readable && (uint64_t)hdr[0] == NY_NATIVE_TBUF_MAGIC &&
        hdr[1] >= 0 && hdr[2] == 8 && rt_tbuf_capacity_word(hdr[3]) >= hdr[1]) {
      int64_t count = hdr[1];
      if (index < 0 && index >= -count)
        index += count;
      if (index >= 0 && index < count)
        return ((const int64_t *)data_addr)[index];
      return rt_index_oob();
    }
  }
  /*
   * Resolve forwarding and native transport handles before probing payloads.
   */
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer) {
    return rt_index_oob();
  }
  if (NY_NATIVE_IS(buffer) && NY_NATIVE_DECODE(buffer) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(buffer);
    if (rt_tbuf_check_fast_lookup(decoded, NULL) == RT_TBUF_OK)
      buffer = decoded;
  }
  if (rt_tbuf_known_handle((uintptr_t)buffer)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t count = hdr[1], elem_size = hdr[2];
      if (index < 0 && count >= 0 && index >= -count)
        index += count;
      if (index >= 0 && index < count) {
        if (elem_size == 8) {
          return ((const int64_t *)(uintptr_t)buffer)[index];
        }
        unsigned char *data = (unsigned char *)(uintptr_t)buffer;
        int64_t value = 0;
        int64_t tag = 0;
        memcpy(&value, data + (size_t)index * (size_t)elem_size,
               (size_t)elem_size < sizeof(value) ? (size_t)elem_size
                                                 : sizeof(value));
        if (elem_size == 24) {
          memcpy(&tag, data + (size_t)index * (size_t)elem_size + 16,
                 sizeof(tag));
          if (tag == NY_TBUF_TAG_BOOL)
            return value == NY_IMM_TRUE || value == 1 ? 1 : 0;
          if (tag == TAG_FLOAT && !is_v_flt(value))
            return rt_flt_box_val(value);
          if (tag == TAG_STR || tag == TAG_STR_CONST || tag == 121)
            return rt_cstr_to_str(value);
        }
        return value;
      }
      return rt_index_oob();
    }
  }
  if (is_v_str(buffer)) {
    return rt_cstr_index_read_raw(buffer, index);
  }
  if (is_ptr(buffer) && is_heap_ptr(buffer)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)buffer - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)buffer + 0);
      int64_t n = is_int(len_v) ? (len_v >> 1) : len_v;
      if (index < 0 && n >= 0 && index >= -n)
        index += n;
      if (index >= 0 && index < n)
        return *(int64_t *)((char *)(uintptr_t)buffer + 16 + (size_t)index * 8);
      return rt_index_oob();
    }
    if (tag == TAG_RANGE) {
      return rt_range_index_read_raw(buffer, index);
    }
    if (tag == TAG_BYTES) {
      return rt_bytes_index_read_raw(buffer, index);
    }
  }
  if (rt_sequence_tag(buffer) == TAG_RANGE) {
    return rt_tag_v(rt_range_index_read_raw(buffer, index));
  }
  return rt_index_oob();
}

/*
 * Read a homogeneous f64 sequence without passing its IEEE payload through
 * the tagged-value ABI.  Eight-byte typed buffers store the bits directly;
 * descriptor-backed dynamic buffers use the ordinary boxed representation.
 * Keeping this distinction in the runtime makes every compiler frontend and
 * backend agree on the same sequence contract.
 */
double rt_tbuf_index_f64(int64_t buffer, int64_t index) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (rt_tbuf_known_handle((uintptr_t)buffer)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t count = hdr[1], elem_size = hdr[2];
      if (index < 0 && count >= 0 && index >= -count)
        index += count;
      if (index < 0 || index >= count)
        return 0.0;
      if (elem_size == 8) {
        int64_t bits = 0;
        memcpy(&bits,
               (const unsigned char *)(uintptr_t)buffer + (size_t)index * 8,
               sizeof(bits));
        double out = 0.0;
        memcpy(&out, &bits, sizeof(out));
        return out;
      }
      return rt_any_to_f64(rt_tbuf_index_read_raw(buffer, index));
    }
  }
  return rt_any_to_f64(rt_tbuf_get(buffer, index, 0));
}

/*
 * Dynamic callback/index boundary. Typed native reads return raw payloads;
 * this companion preserves the strict index error contract while using the
 * tbuf element width/tag metadata to produce a canonical any value.
 */
static int64_t rt_tbuf_index_any_impl(int64_t buffer, int64_t index) {
  const int64_t *checked_hdr = NULL;
  if (!buffer)
    return rt_index_oob();
  /*
   * Only a validated native tbuf takes the header path. Strings, bytes and
   * managed lists/tuples/ranges are valid `any` receivers and are handled by
   * the generic cases after this block.
   */
  if (rt_tbuf_check_fast_lookup(buffer, &checked_hdr) != RT_TBUF_OK)
    checked_hdr = NULL;
  if (checked_hdr) {
    buffer = (int64_t)((uintptr_t)checked_hdr + RT_NATIVE_TBUF_HEADER);
    const int64_t *hdr = checked_hdr;
    {
      int64_t count = hdr[1], elem_size = hdr[2];
      if (index < 0 && count >= 0 && index >= -count)
        index += count;
      if (index < 0 || index >= count || elem_size < 8) {
        return rt_index_oob();
      }
      unsigned char *slot = (unsigned char *)(uintptr_t)buffer +
                            (size_t)index * (size_t)elem_size;
      int64_t value = 0;
      memcpy(&value, slot,
             (size_t)elem_size < sizeof(value) ? (size_t)elem_size
                                               : sizeof(value));
      if (elem_size >= 24) {
        int64_t tag = 0;
        memcpy(&tag, slot + 16, sizeof(tag));
        if (tag == 0) {
          if (value == 0)
            return 0;
          if (rt_magic_tbuf_elem_size(value) > 0 || is_v_str(value) ||
              rt_heap_object_ptr(value))
            return value;
          return ny_native_box_tbuf_any(value);
        }
        if (tag == TAG_FLOAT)
          return is_v_flt(value) ? value : rt_flt_box_val(value);
        if (tag == TAG_STR || tag == TAG_STR_CONST)
          return rt_cstr_to_str(value);
        if (tag == NY_TBUF_TAG_BOOL)
          return value == NY_IMM_TRUE || value == 1 ? NY_IMM_TRUE
                                                    : NY_IMM_FALSE;
        if (tag == 1 || tag == 3)
          return rt_tag_v(value);
        return value;
      }
      /*
       * Element-8 buffers contain raw machine words.  Do not use the
       * value-tag classifier here: odd raw integers intentionally satisfy
       * the tagged-integer bit test and can otherwise be mistaken for a
       * managed value.  Only values with independently verifiable pointer
       * provenance may cross unchanged; scalar words are boxed exactly once.
       * Classify the word in a single pass: the historical tail ran the
       * full string/float/heap gauntlet once inline and then again inside
       * ny_native_box_tbuf_any, doubling the probe cost of every read.
       */
      if (rt_word_is_plain_scalar(value))
        return rt_tag_v(value);
      if (NY_NATIVE_IS(value) && NY_NATIVE_DECODE(value) != NULL) {
        int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
        if (rt_magic_tbuf_elem_size(decoded) > 0)
          return decoded;
      }
      if (rt_magic_tbuf_elem_size(value) > 0)
        return value;
      if (is_v_flt(value))
        return value;
      if (is_v_str(value))
        return value;
      if (rt_native_is_str(value))
        return rt_cstr_to_str(value);
      if (rt_heap_object_ptr(value))
        return value;
      return rt_tag_v(value);
    }
  }
  /*
   * Strings are valid sequence members at an `any` indexing boundary.  Their
   * bytes are already represented as canonical character values; route them
   * through the checked string accessor instead of treating the pointer as an
   * unknown heap object.
   */
  if (is_v_str(buffer))
    return rt_cstr_to_str(rt_cstr_index_read_raw(buffer, index));
  if (rt_sequence_tag(buffer) == TAG_BYTES)
    return rt_tag_v(rt_bytes_index_read_raw(buffer, index));
  if (is_ptr(buffer) && is_heap_ptr(buffer)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)buffer - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      /*
       * Managed lists/tuples do not have the native-tbuf header, so the
       * historical fast load below cannot validate the subscript.  Enforce
       * the same strict checked-index contract as native tbufs before touching
       * the payload; otherwise an out-of-range read silently observes adjacent
       * heap memory (often zero) instead of raising a catchable panic.
       */
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)buffer + 0);
      int64_t count = is_int(len_v) ? rt_untag_v(len_v) : len_v;
      if (index < 0 && count >= 0 && index >= -count)
        index += count;
      if (index < 0 || index >= count) {
        return rt_index_oob();
      }
      /*
       * Managed sequence slots use the raw legacy payload layout. Convert
       * through the single any decoder so raw integers are tagged exactly
       * once, while pointers/bools/nil remain unchanged.
       */
      return ny_native_box_tbuf_any(rt_load_item_fast(buffer, index));
    }
    if (tag == TAG_RANGE)
      return rt_tag_v(rt_range_index_read_raw(buffer, index));
  }
  return rt_index_oob();
}

int64_t rt_tbuf_index_any(int64_t buffer, int64_t index) {
  return rt_tbuf_index_any_impl(buffer,
                                is_int(index) ? rt_untag_v(index) : index);
}

int64_t rt_tbuf_index_any_raw(int64_t buffer, int64_t index) {
  return rt_tbuf_index_any_impl(buffer, index);
}

int64_t rt_index_key_error(void) {
  rt_fail(rt_alloc_string("err.type"),
          rt_alloc_string("index_read expects an integer index"));
  return 0;
}
int64_t rt_tbuf_tag(int64_t buffer, int64_t index) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer || index < 0)
    return 0;
  if (!rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                 RT_NATIVE_TBUF_HEADER))
    return 0;
  int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
  if (!rt_tbuf_header_valid(hdr))
    return 0;
  int64_t count = hdr[1], elem_size = hdr[2];
  if (index >= count)
    return 0;
  if (elem_size == 24) {
    unsigned char *data = (unsigned char *)(uintptr_t)buffer;
    int64_t tag = 0;
    memcpy(&tag, data + (size_t)index * 24u + 16u, sizeof(tag));
    return tag;
  }
  return 3;
}

int64_t rt_tbuf_contains(int64_t buffer, int64_t item, int64_t is_string) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer)
    return 0;
  if (rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t count = hdr[1];
      for (int64_t i = 0; i < count; ++i) {
        int64_t v = rt_tbuf_get(buffer, i, 0);
        bool item_is_string =
            is_string || is_v_str(item);
        bool value_is_string = is_v_str(v);
        if (item_is_string && value_is_string) {
          if (rt_cstr_eq(v, item))
            return 1;
        } else if (v == item) {
          return 1;
        }
      }
      return 0;
    }
  }
  return 0;
}

double rt_value_to_f64(int64_t value, int64_t tag) {
  if (tag == TAG_FLOAT) {
    double result = 0.0;
    memcpy(&result, &value, sizeof(result));
    return result;
  }
  return tag == 3 ? (double)value : 0.0;
}
int64_t rt_tbuf_pop_raw(int64_t buffer) {
  buffer = rt_tbuf_resolve_handle(buffer);
  if (!buffer)
    return 0;
  if (!rt_header_readable_cached((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER,
                                 RT_NATIVE_TBUF_HEADER))
    return 0;
  int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
  if (!rt_tbuf_header_valid(hdr))
    return 0;
  int64_t count = hdr[1], elem_size = hdr[2];
  if (count <= 0 || elem_size <= 0)
    return 0;
  unsigned char *data = (unsigned char *)(uintptr_t)buffer;
  unsigned char *slot = data + (size_t)(count - 1) * (size_t)elem_size;
  int64_t value = 0;
  size_t copy =
      (size_t)elem_size < sizeof(value) ? (size_t)elem_size : sizeof(value);
  memcpy(&value, slot, copy);
  hdr[1] = count - 1;
  memset(slot, 0, (size_t)elem_size);
  return value;
}

/*
 * `pop(any)` must preserve the dynamic element representation.  The raw pop
 * entry point is for typed callers and cannot distinguish an integer payload
 * from a tagged value; read through the dynamic accessor before removing the
 * slot so descriptor tags and compact scalar boxing follow the same rules as
 * indexed reads.
 */
int64_t rt_tbuf_pop_any(int64_t buffer) {
  buffer = rt_tbuf_resolve_handle(buffer);
  int64_t count = rt_tbuf_len_raw(buffer);
  if (count <= 0)
    return 0;
  int64_t value = rt_tbuf_get_any(buffer, count - 1, 0);
  (void)rt_tbuf_pop_raw(buffer);
  return value;
}

static _Thread_local int rt_tbuf_to_cstr_depth;

int64_t rt_tbuf_to_cstr(int64_t buffer) {
  buffer = rt_tbuf_resolve_handle(buffer);
  int64_t count = rt_tbuf_len_raw(buffer);
  if (count < 0 || count > (INT64_MAX - 3) / 4)
    return 0;
  /*
   * Descriptor lists (elem_size 24) carry a per-slot runtime tag at +16.
   * Descriptor payloads are raw words. Tag 1 records a dynamic integer
   * origin and tag 3 a typed/raw integer; neither changes the number stored.
   */
  int64_t elem_size = 8;
  int is_tuple = 0;
  {
    int64_t *hdr = (int64_t *)((uintptr_t)buffer - RT_NATIVE_TBUF_HEADER);
    if (buffer && rt_tbuf_header_valid(hdr)) {
      elem_size = hdr[2];
      is_tuple = rt_tbuf_word_is_tuple(hdr[3]);
    }
  }
  /*
   * Worst-case item width is a float (%g renders up to ~24 bytes) plus
   * separator/quotes; the old count*4+3 estimate bailed to "" (empty
   * string) on ordinary float lists once a 19-digit fallback or a %g
   * rendering exceeded it.  Size for floats up front; the per-item
   * overflow checks below stay as a backstop.
   */
  size_t cap = (size_t)count * 32 + 3;
  char *out = (char *)malloc(cap);
  if (!out)
    return 0;
  size_t used = 0;
  out[used++] = is_tuple ? '(' : '[';
  for (int64_t i = 0; i < count; ++i) {
    if (i)
      out[used++] = ',';
    if (i)
      out[used++] = ' ';
    int64_t value = rt_tbuf_get(buffer, i, 0);
    int64_t slot_tag = 0;
    int is_string_slot = 0;
    if (elem_size >= 24) {
      memcpy(&slot_tag,
             (void *)((uintptr_t)buffer + (size_t)i * (size_t)elem_size + 16),
             sizeof(slot_tag));
      value = *(int64_t *)((uintptr_t)buffer + (size_t)i * (size_t)elem_size);
      if (slot_tag == 121 || is_v_str(value))
        is_string_slot = 1;
      else if (slot_tag == TAG_FLOAT)
        value = rt_flt_box_val(value);
    }
    char item[64];
    int n;
    if (elem_size >= 24 && slot_tag == 0 && value == 0) {
      /*
       * Descriptor ints carry tag 1 or 3; a tag-0 zero word is nil.
       */
      if (used + 4 >= cap) {
        free(out);
        return 0;
      }
      memcpy(out + used, "nil", 3);
      used += 3;
    } else if (slot_tag == NY_TBUF_TAG_BOOL) {
      const char *word = value == NY_IMM_TRUE || value == 1 ? "true" : "false";
      size_t len = value == NY_IMM_TRUE || value == 1 ? 4 : 5;
      if (used + len + 1 >= cap) {
        free(out);
        return 0;
      }
      memcpy(out + used, word, len);
      used += len;
    } else if (is_string_slot || is_v_str(value)) {
      const char *s = (const char *)(uintptr_t)rt_any_to_cstr(value);
      size_t len = s ? strnlen(s, 4096) : 0;
      if (used + len + 3 >= cap) {
        size_t next = cap;
        while (used + len + 3 >= next)
          next *= 2;
        char *grown = (char *)realloc(out, next);
        if (!grown) {
          free(out);
          return 0;
        }
        out = grown;
        cap = next;
      }
      out[used++] = '"';
      memcpy(out + used, s, len);
      used += len;
      out[used++] = '"';
    } else if (is_v_flt(value)) {
      /*
       * Float handles print with %g regardless of the slot flavor that
       * carried them: descriptor lists (elem_size >= 24) box TAG_FLOAT
       * payloads above, and 8-byte scalar buffers may also surface
       * handles.  The old elem_size < 24 gate pushed descriptor floats
       * into the %lld branch, which then bailed to "" on overflow.
       */
      n = snprintf(item, sizeof(item), "%g", rt_flt_unbox_double(value));
      if (n < 0 || used + (size_t)n + 1 >= cap) {
        free(out);
        return 0;
      }
      memcpy(out + used, item, (size_t)n);
      used += (size_t)n;
    } else if (value && rt_tbuf_check_fast_lookup(value, NULL) == RT_TBUF_OK) {
      /*
       * Nested sequences render structurally, capped at the same depth as
       * core.reflect.to_str; printing the payload address as an integer
       * made every list of lists unreadable.
       */
      const char *s = NULL;
      size_t len = 0;
      int64_t nested = 0;
      if (rt_tbuf_to_cstr_depth >= 3) {
        s = rt_tbuf_word_is_tuple(((int64_t *)((uintptr_t)value -
                                                RT_NATIVE_TBUF_HEADER))[3])
                ? "(...)"
                : "[...]";
        len = 5;
      } else {
        ++rt_tbuf_to_cstr_depth;
        nested = rt_tbuf_to_cstr(value);
        --rt_tbuf_to_cstr_depth;
        s = nested ? (const char *)(uintptr_t)rt_any_to_cstr(nested) : "[]";
        len = s ? strlen(s) : 0;
      }
      if (used + len + 3 >= cap) {
        size_t next = cap;
        while (used + len + 3 >= next)
          next *= 2;
        char *grown = (char *)realloc(out, next);
        if (!grown) {
          free(out);
          return 0;
        }
        out = grown;
        cap = next;
      }
      memcpy(out + used, s, len);
      used += len;
    } else {
      /*
       * Heap objects other than strings, floats and sequences (BigInts,
       * native dicts) printed as their address. Only registry-validated
       * words take this path, so a raw integer payload is never dereferenced.
       */
      const char *obj = NULL;
      if (value && rt_heap_object_ptr(value) &&
          rt_value_tag(value) == TAG_BIGINT)
        obj = (const char *)(uintptr_t)rt_bigint_to_cstr_raw(value);
      if (!obj && value) {
        int64_t dict_s = rt_native_dict_to_cstr(value);
        if (dict_s)
          obj = (const char *)(uintptr_t)dict_s;
      }
      if (obj) {
        size_t len = strnlen(obj, 1u << 20);
        if (used + len + 3 >= cap) {
          size_t next = cap;
          while (used + len + 3 >= next)
            next *= 2;
          char *grown = (char *)realloc(out, next);
          if (!grown) {
            free(out);
            return 0;
          }
          out = grown;
          cap = next;
        }
        memcpy(out + used, obj, len);
        used += len;
        continue;
      }
      n = snprintf(item, sizeof(item), "%lld", (long long)value);
      if (n < 0 || used + (size_t)n + 1 >= cap) {
        free(out);
        return 0;
      }
      memcpy(out + used, item, (size_t)n);
      used += (size_t)n;
    }
  }
  out[used++] = is_tuple ? ')' : ']';
  out[used] = '\0';
  int64_t result = rt_alloc_string_len(out, used);
  free(out);
  return result;
}
int64_t rt_load8_raw(int64_t addr, int64_t idx) {
  if (addr == 0 || idx < 0 || (uint64_t)idx > UINTPTR_MAX - (uintptr_t)addr)
    return 0;
  return *(const uint8_t *)((uintptr_t)addr + (uintptr_t)idx);
}

int64_t rt_bytes_get_raw(int64_t buffer, int64_t index, int64_t fallback) {
  if (!buffer || !rt_header_readable_cached((uintptr_t)buffer - 16, 16))
    return fallback;
  int64_t tag = *(int64_t *)((uintptr_t)buffer - 8);
  int64_t length = *(int64_t *)((uintptr_t)buffer - 16);
  length = is_int(length) ? length >> 1 : length;
  if (index < 0 && length >= 0 && index >= -length)
    index += length;
  if (tag != TAG_BYTES || length < 0 || index >= length)
    return fallback;
  return *(const uint8_t *)((uintptr_t)buffer + (uintptr_t)index);
}

int64_t rt_bytes_index_read_raw(int64_t buffer, int64_t index) {
  if (!buffer || (!is_heap_ptr(buffer) &&
                  !rt_header_readable_cached((uintptr_t)buffer - 16, 16))) {
    return rt_index_oob();
  }
  int64_t tag = *(int64_t *)((uintptr_t)buffer - 8);
  int64_t length = *(int64_t *)((uintptr_t)buffer - 16);
  length = is_int(length) ? length >> 1 : length;
  if (index < 0 && length >= 0 && index >= -length)
    index += length;
  if (tag != TAG_BYTES || length < 0 || index < 0 || index >= length) {
    return rt_index_oob();
  }
  return *(const uint8_t *)((uintptr_t)buffer + (uintptr_t)index);
}

int64_t rt_range_index_read_raw(int64_t range, int64_t index) {
  int64_t heap =
      rt_sequence_tag(range) == TAG_RANGE ? range : rt_heap_object_ptr(range);
  if (!heap || *(int64_t *)((char *)(uintptr_t)heap - 8) != TAG_RANGE) {
    return rt_index_oob();
  }
  int64_t start = *(int64_t *)(uintptr_t)heap;
  int64_t step = *(int64_t *)((char *)(uintptr_t)heap + 16);
  int64_t count = rt_range_len_raw(range);
  if (index < 0 && count >= 0 && index >= -count)
    index += count;
  if (index < 0 || index >= count) {
    return rt_index_oob();
  }
  return start + index * step;
}

int64_t rt_range_len_raw(int64_t range) {
  int64_t heap =
      rt_sequence_tag(range) == TAG_RANGE ? range : rt_heap_object_ptr(range);
  if (!heap || *(int64_t *)((char *)(uintptr_t)heap - 8) != TAG_RANGE)
    return 0;
  int64_t start = *(int64_t *)(uintptr_t)heap;
  int64_t stop = *(int64_t *)((char *)(uintptr_t)heap + 8);
  int64_t step = *(int64_t *)((char *)(uintptr_t)heap + 16);
  if (step > 0) {
    if (start >= stop)
      return 0;
    return ((stop - start - 1) / step) + 1;
  }
  if (step < 0) {
    if (start <= stop)
      return 0;
    return ((start - stop - 1) / -step) + 1;
  }
  return 0;
}

int64_t rt_store8_raw(int64_t addr, int64_t idx, int64_t value) {
  if (addr == 0 || idx < 0 || (uint64_t)idx > UINTPTR_MAX - (uintptr_t)addr)
    return value;
  *(uint8_t *)((uintptr_t)addr + (uintptr_t)idx) = (uint8_t)value;
  return value;
}

int64_t rt_bytes_set_raw(int64_t buffer, int64_t index, int64_t value) {
  if (!buffer || index < 0 ||
      !rt_header_readable_cached((uintptr_t)buffer - 16, 16))
    return buffer;
  int64_t tag = *(int64_t *)((uintptr_t)buffer - 8);
  int64_t length = *(int64_t *)((uintptr_t)buffer - 16);
  length = is_int(length) ? length >> 1 : length;
  if (tag == TAG_BYTES && length >= 0 && index < length)
    *(uint8_t *)((uintptr_t)buffer + (uintptr_t)index) = (uint8_t)value;
  return buffer;
}

int64_t rt_cstr_len(int64_t value) {
  if (!value)
    return 0;
  uintptr_t raw = (uintptr_t)value;
  if (!NY_NATIVE_IS(value) && ((raw & 7u) != 0))
    return (int64_t)strlen((const char *)raw);
  /*
   * Raw pointers to LLVM's static C-string literals are readable too, and
   * their preceding bytes can accidentally look like a Ny string header.
   * Only trust the tagged-string predicate after allocator/SSO provenance has
   * established that this word is a runtime string value.
   */
  if (is_ptr(value) && ((raw & 7u) == 0) && rt_const_str_cache_hit(raw)) {
    int64_t tagged_len = 0;
    if ((raw & 4095u) < 16u) {
      if (!rt_try_read_i64(raw - 16, &tagged_len))
        return 0;
    } else {
      memcpy(&tagged_len, (const int64_t *)(raw - 16), sizeof(tagged_len));
    }
    if (!is_int(tagged_len))
      return 0;
    return tagged_len >> 1;
  }
  int64_t heap_v = rt_heap_object_ptr(value);
  if (heap_v) {
    if (is_v_str_managed(heap_v)) {
      int64_t tagged_len = 0;
      memcpy(&tagged_len, (const void *)((uintptr_t)heap_v - 16),
             sizeof(tagged_len));
      if (!is_int(tagged_len))
        return 0;
      return tagged_len >> 1;
    }
  } else if (rt_is_sso_string(value)) {
    int64_t tagged_len = 0;
    memcpy(&tagged_len, (const void *)(raw - 16), sizeof(tagged_len));
    if (!is_int(tagged_len))
      return 0;
    return tagged_len >> 1;
  }
  if (NY_NATIVE_IS(value) && !rt_addr_readable_safe(raw, 1)) {
    uintptr_t decoded = (uintptr_t)NY_NATIVE_DECODE(value);
    if (!rt_addr_readable_safe(decoded, 1))
      return 0;
    raw = decoded;
  }
  return (int64_t)strlen((const char *)raw);
}

/*
 * Fill every output byte before publishing the string header. Reuse a
 * cache-sized pattern so short sources do not require one memcpy per copy.
 */
static bool rt_repeat_tuning_disabled(void) {
  static _Atomic int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_REPEAT_TUNING");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  return disabled != 0;
}

void rt_str_repeat_copy(char *destination, const char *bytes, size_t source_len,
                        size_t total_len) {
  if (source_len == 1) {
    memset(destination, (unsigned char)bytes[0], total_len);
    return;
  }
#if defined(__AVX2__)
  if (total_len >= 128 && (source_len == 2 || source_len == 4 ||
                           source_len == 8 || source_len == 16 ||
                           source_len == 32)) {
    unsigned char tile[64] __attribute__((aligned(32)));
    for (size_t off = 0; off < 32; off += source_len)
      memcpy(tile + off, bytes, source_len);
    memcpy(tile + 32, tile, 32);
    size_t lead = (32u - ((uintptr_t)destination & 31u)) & 31u;
    if (lead > 0)
      memcpy(destination, tile, lead);
    char *cur = destination + lead;
    size_t rem = total_len - lead;
    __m256i v = _mm256_loadu_si256((const __m256i *)(tile + lead));
    if (total_len >= (2u << 20)) {
      while (rem >= 128) {
        _mm256_stream_si256((__m256i *)cur, v);
        _mm256_stream_si256((__m256i *)(cur + 32), v);
        _mm256_stream_si256((__m256i *)(cur + 64), v);
        _mm256_stream_si256((__m256i *)(cur + 96), v);
        cur += 128;
        rem -= 128;
      }
      while (rem >= 32) {
        _mm256_stream_si256((__m256i *)cur, v);
        cur += 32;
        rem -= 32;
      }
      _mm_sfence();
    } else {
      while (rem >= 128) {
        _mm256_store_si256((__m256i *)cur, v);
        _mm256_store_si256((__m256i *)(cur + 32), v);
        _mm256_store_si256((__m256i *)(cur + 64), v);
        _mm256_store_si256((__m256i *)(cur + 96), v);
        cur += 128;
        rem -= 128;
      }
      while (rem >= 32) {
        _mm256_store_si256((__m256i *)cur, v);
        cur += 32;
        rem -= 32;
      }
    }
    if (rem > 0)
      memcpy(cur, tile + lead, rem);
    return;
  }
  if (total_len >= 192 && (source_len == 3 || source_len == 6 ||
                           source_len == 12 || source_len == 24)) {
    unsigned char tile[128] __attribute__((aligned(32)));
    for (size_t i = 0; i < sizeof(tile); ++i)
      tile[i] = (unsigned char)bytes[i % source_len];
    size_t lead = (32u - ((uintptr_t)destination & 31u)) & 31u;
    if (lead > 0)
      memcpy(destination, tile, lead);
    char *cur = destination + lead;
    size_t rem = total_len - lead;
    const unsigned char *p = tile + (lead % source_len);
    __m256i v0 = _mm256_loadu_si256((const __m256i *)p);
    __m256i v1 = _mm256_loadu_si256((const __m256i *)(p + 32));
    __m256i v2 = _mm256_loadu_si256((const __m256i *)(p + 64));
    if (total_len >= (2u << 20)) {
      while (rem >= 192) {
        _mm256_stream_si256((__m256i *)cur, v0);
        _mm256_stream_si256((__m256i *)(cur + 32), v1);
        _mm256_stream_si256((__m256i *)(cur + 64), v2);
        _mm256_stream_si256((__m256i *)(cur + 96), v0);
        _mm256_stream_si256((__m256i *)(cur + 128), v1);
        _mm256_stream_si256((__m256i *)(cur + 160), v2);
        cur += 192;
        rem -= 192;
      }
      if (rem >= 96) {
        _mm256_stream_si256((__m256i *)cur, v0);
        _mm256_stream_si256((__m256i *)(cur + 32), v1);
        _mm256_stream_si256((__m256i *)(cur + 64), v2);
        cur += 96;
        rem -= 96;
      }
      _mm_sfence();
    } else {
      while (rem >= 192) {
        _mm256_store_si256((__m256i *)cur, v0);
        _mm256_store_si256((__m256i *)(cur + 32), v1);
        _mm256_store_si256((__m256i *)(cur + 64), v2);
        _mm256_store_si256((__m256i *)(cur + 96), v0);
        _mm256_store_si256((__m256i *)(cur + 128), v1);
        _mm256_store_si256((__m256i *)(cur + 160), v2);
        cur += 192;
        rem -= 192;
      }
      if (rem >= 96) {
        _mm256_store_si256((__m256i *)cur, v0);
        _mm256_store_si256((__m256i *)(cur + 32), v1);
        _mm256_store_si256((__m256i *)(cur + 64), v2);
        cur += 96;
        rem -= 96;
      }
    }
    if (rem > 0)
      memcpy(cur, p, rem);
    return;
  }
#endif
  /*
   * Leave room in a 32 KiB L1D for destination write-allocate lines.
   */
  size_t pattern_capacity = rt_repeat_tuning_disabled() ? 32768u : 16384u;
  if (source_len <= pattern_capacity && total_len > pattern_capacity) {
    char pattern[pattern_capacity] __attribute__((aligned(32)));
    memcpy(pattern, bytes, source_len);
    size_t pattern_size = (sizeof(pattern) / source_len) * source_len;
    size_t pattern_len = source_len;
    while (pattern_len < pattern_size) {
      size_t chunk = pattern_len < pattern_size - pattern_len
                         ? pattern_len
                         : pattern_size - pattern_len;
      memcpy(pattern + pattern_len, pattern, chunk);
      pattern_len += chunk;
    }
    size_t copied = 0;
    while (total_len - copied >= pattern_size) {
      memcpy(destination + copied, pattern, pattern_size);
      copied += pattern_size;
    }
    if (copied < total_len)
      memcpy(destination + copied, pattern, total_len - copied);
  } else {
    /*
     * Small results need no scratch pattern; copy directly into the output.
     */
    memcpy(destination, bytes, source_len);
    size_t copied = source_len;
    while (copied < total_len) {
      size_t chunk = copied < total_len - copied ? copied : total_len - copied;
      memcpy(destination + copied, destination, chunk);
      copied += chunk;
    }
  }
}

int64_t rt_str_repeat(int64_t value, int64_t count) {
  RT_UNTAG_INT(count);
  /*
   * A proven managed string is already in the counted-string ABI.
   */
  int64_t source = !rt_repeat_tuning_disabled() && is_heap_ptr(value) &&
                           is_v_str_managed(value)
                       ? value
                       : rt_cstr_to_str(value);
  if (count <= 0 || !is_v_str(source))
    return rt_alloc_string_len("", 0);

  size_t source_len = rt_tagged_str_len(source);
  if (source_len == 0)
    return rt_alloc_string_len("", 0);
  if ((uint64_t)count > (SIZE_MAX - 1) / source_len ||
      source_len * (size_t)count > INT64_MAX - 1)
    return rt_alloc_string_len("", 0);

  size_t total_len = source_len * (size_t)count;
  /*
   * The payload is completely overwritten below. Avoid zeroing it first;
   * the uninitialized allocator still sets up ownership and GC metadata.
   * Its tagged-size ABI requires the fallback for oversized raw lengths.
   */
  int64_t result = total_len < (size_t)(INT64_MAX >> 1)
                       ? rt_malloc_uninit(rt_tag_v((int64_t)total_len + 1))
                       : rt_malloc_i64((int64_t)total_len + 1);
  if (!result)
    return rt_alloc_string_len("", 0);
  char *destination = (char *)(uintptr_t)result;
  const char *bytes = (const char *)(uintptr_t)source;
  rt_str_repeat_copy(destination, bytes, source_len, total_len);
  destination[total_len] = '\0';
  return rt_init_str_raw(result, (int64_t)total_len);
}

int64_t rt_str_repeat_raw(int64_t value, int64_t count) {
  if (count <= 0 || count > (INT64_MAX >> 1))
    return rt_str_repeat(value, 1);
  return rt_str_repeat(value, (count << 1) | 1);
}

/*
 * Raw-code twin of rt_str_chr for typed callers (`fn chr(int code)`): those
 * pass an untagged i64, and the tagged entry's RT_UNTAG_INT halves every odd
 * raw code point (chr(83) became ')'). Mirrors rt_str_repeat_raw.
 */
int64_t rt_str_chr_raw(int64_t code) {
  if (code < 0 || code > 0x10ffff)
    return rt_str_chr(-1);
  return rt_str_chr((code << 1) | 1);
}

int64_t rt_str_chr(int64_t code) {
  RT_UNTAG_INT(code);
  if (code < 0 || code > 0x10ffff)
    return rt_alloc_string_len("", 0);

  char utf8[4];
  size_t len;
  if (code <= 0x7f) {
    utf8[0] = (char)code;
    len = 1;
  } else if (code <= 0x7ff) {
    utf8[0] = (char)(0xc0 | (code >> 6));
    utf8[1] = (char)(0x80 | (code & 0x3f));
    len = 2;
  } else if (code <= 0xffff) {
    utf8[0] = (char)(0xe0 | (code >> 12));
    utf8[1] = (char)(0x80 | ((code >> 6) & 0x3f));
    utf8[2] = (char)(0x80 | (code & 0x3f));
    len = 3;
  } else {
    utf8[0] = (char)(0xf0 | (code >> 18));
    utf8[1] = (char)(0x80 | ((code >> 12) & 0x3f));
    utf8[2] = (char)(0x80 | ((code >> 6) & 0x3f));
    utf8[3] = (char)(0x80 | (code & 0x3f));
    len = 4;
  }
  return rt_alloc_string_len(utf8, len);
}

int64_t rt_bool_to_cstr(int64_t value) {
  /*
   * Native predicates use raw 0/1, while runtime/container predicates
   * return Ny's canonical boolean immediates (2=false, 8=true).  Accept both
   * representations at this formatting boundary instead of treating the
   * false immediate as truthy.
   */
  bool truth = value == 1 || value == NY_IMM_TRUE;
  return (int64_t)(uintptr_t)(truth ? "true" : "false");
}

int64_t rt_bool_not(int64_t value) {
  /*
   * Declared bools normally use raw 0/1, but a value loaded across a dynamic
   * boundary can still be one of Ny's canonical tagged bool immediates.
   */
  return value == 0 || value == NY_IMM_FALSE ? 1 : 0;
}

typedef struct {
  int64_t key;
  int64_t value;
  uint32_t hash;
  /*
   * 0=int, 1=string, 2=nil. Nil is distinct from the integer key 0.
   */
  uint8_t key_is_string;
  /*
   * Set when `value` is an unboxed integer word that the dynamic getter must box.
   */
  uint8_t value_raw_int;
} ny_native_dict_slot_t;

/*
 * SwissTable-style control bytes: 0 is empty, 1 is a tombstone, and occupied
 * slots carry a 7-bit H2 fingerprint with the high bit set. Keeping H2 in
 * the slot's existing padding avoids a second metadata allocation.
 */
#define NY_NATIVE_DICT_EMPTY 0u
#define NY_NATIVE_DICT_TOMBSTONE 1u
#define NY_NATIVE_DICT_H2(hash) ((uint8_t)(0x80u | (((hash) >> 25) & 0x7fu)))

typedef struct ny_native_dict_t {
  uint64_t magic;
  int64_t tag;
  int64_t length;
  int64_t capacity;
  int64_t resize_at;
  ny_native_dict_slot_t *slots;
  uint8_t *ctrl;
  int64_t vector_dim;
  bool user_allocation;
} ny_native_dict_t;

static inline uint8_t ny_native_dict_raw_int_flag(int64_t value) {
  return (value != 0 && !NY_DYNAMIC_CALLABLE_IS(value) && !is_int(value) &&
          rt_native_is_int(value) && !rt_is_bool_imm(value))
             ? 1u
             : 0u;
}

static inline void ny_native_dict_set_ctrl(ny_native_dict_t *dict, size_t idx,
                                           uint8_t val) {
  dict->ctrl[idx] = val;
  if (idx < 16) {
    dict->ctrl[(size_t)dict->capacity + idx] = val;
    if (dict->capacity < 16 &&
        (size_t)dict->capacity * 2 + idx < (size_t)dict->capacity + 16) {
      dict->ctrl[(size_t)dict->capacity * 2 + idx] = val;
    }
  }
}

#define NY_NATIVE_DICT_MAGIC UINT64_C(0x4e59444943544d47)

/*
 * Runtime-created native dictionaries remain allocated for the process
 * lifetime. Remember their public payload handles so common typed dict
 * operations can validate provenance without a `mincore` probe on every
 * lookup/set. Unknown words still take the full checked-pointer path below.
 */
#define NY_NATIVE_DICT_REGISTRY_BITS 16u
#define NY_NATIVE_DICT_REGISTRY_SIZE (1u << NY_NATIVE_DICT_REGISTRY_BITS)
/*
 * The table doubles while live entries exceed a quarter of it, so a miss
 * (every non-dict word that reaches a classifier) ends after a few probes.
 * A fixed 64 Ki table filled up in a glTF scene with more dictionaries than
 * slots: each miss then walked the full probe budget and every unregistered
 * dictionary fell through to the checked header path.
 */
#define NY_NATIVE_DICT_REGISTRY_MAX_BITS 24u
#define NY_NATIVE_DICT_REGISTRY_MAX_PROBES 64u
typedef struct ny_native_dict_registry_table {
  size_t mask;
  _Atomic(uintptr_t) *slots;
} ny_native_dict_registry_table_t;
static _Atomic(uintptr_t)
    ny_native_dict_registry_initial[NY_NATIVE_DICT_REGISTRY_SIZE];
static ny_native_dict_registry_table_t ny_native_dict_registry_initial_table = {
    NY_NATIVE_DICT_REGISTRY_SIZE - 1u, ny_native_dict_registry_initial};
/*
 * Lookups load the current table without a lock. A replaced table is zeroed,
 * not freed, so a lookup still probing it ends at an empty slot and takes the
 * checked path, which is always correct.
 */
static _Atomic(ny_native_dict_registry_table_t *) ny_native_dict_registry =
    &ny_native_dict_registry_initial_table;
/*
 * Writers (add, remove, grow) serialize on this lock.
 */
static atomic_flag ny_native_dict_registry_lock = ATOMIC_FLAG_INIT;
static size_t ny_native_dict_registry_live;
static size_t ny_native_dict_registry_occupied; /* live + tombstones */
static _Thread_local uintptr_t ny_native_dict_last_address;
static _Thread_local ny_native_dict_t *ny_native_dict_last;
#define NY_NATIVE_DICT_CACHE_BITS 10u
#define NY_NATIVE_DICT_CACHE_SIZE (1u << NY_NATIVE_DICT_CACHE_BITS)
#define NY_NATIVE_DICT_CACHE_MASK (NY_NATIVE_DICT_CACHE_SIZE - 1u)
typedef struct {
  uintptr_t address;
  uint32_t gen;
  ny_native_dict_t *dict;
} ny_native_dict_cache_entry_t;
static _Thread_local ny_native_dict_cache_entry_t
    ny_native_dict_cache[NY_NATIVE_DICT_CACHE_SIZE];
static _Atomic(uint32_t)
    ny_native_dict_ptr_cache_gen[NY_NATIVE_DICT_CACHE_SIZE];
/*
 * The heap collector releases dictionaries. A released entry becomes a
 * tombstone that a later insertion reuses. A per-slot generation advances
 * whenever a dictionary is registered or released at an address mapping to
 * the slot, so only entries that could name that address are dropped and
 * negative answers about unrelated words stay cached.
 */
#define NY_NATIVE_DICT_REGISTRY_TOMBSTONE ((uintptr_t)1)
static inline size_t ny_native_dict_cache_slot_for(uintptr_t address) {
  return ((address >> 4) ^ (address >> 13)) & NY_NATIVE_DICT_CACHE_MASK;
}
static inline void ny_native_dict_cache_invalidate(uintptr_t address) {
  if (address < 4096)
    return;
  atomic_fetch_add_explicit(
      &ny_native_dict_ptr_cache_gen[ny_native_dict_cache_slot_for(address)],
      1, memory_order_release);
}

static inline size_t ny_native_dict_registry_slot(uintptr_t value) {
  uint64_t x = (uint64_t)value;
  x ^= x >> 30;
  x *= UINT64_C(0xbf58476d1ce4e5b9);
  x ^= x >> 27;
  x *= UINT64_C(0x94d049bb133111eb);
  x ^= x >> 31;
  return (size_t)x;
}

static ny_native_dict_t *ny_native_dict_registry_find(uintptr_t value) {
  if (!value)
    return NULL;
  ny_native_dict_registry_table_t *table =
      atomic_load_explicit(&ny_native_dict_registry, memory_order_acquire);
  size_t mask = table->mask;
  size_t start = ny_native_dict_registry_slot(value);
  for (size_t probe = 0; probe < NY_NATIVE_DICT_REGISTRY_MAX_PROBES; ++probe) {
    uintptr_t seen = atomic_load_explicit(&table->slots[(start + probe) & mask],
                                          memory_order_acquire);
    if (seen == value)
      return (ny_native_dict_t *)(value - 16);
    if (!seen)
      return NULL;
  }
  return NULL;
}

static void ny_native_dict_registry_lock_acquire(void) {
  while (atomic_flag_test_and_set_explicit(&ny_native_dict_registry_lock,
                                           memory_order_acquire)) {
  }
}

static void ny_native_dict_registry_lock_release(void) {
  atomic_flag_clear_explicit(&ny_native_dict_registry_lock,
                             memory_order_release);
}

/*
 * Inserts into a table no reader can see yet; no probe limit applies.
 */
static void ny_native_dict_registry_put_fresh(ny_native_dict_registry_table_t *t,
                                              uintptr_t value) {
  size_t i = ny_native_dict_registry_slot(value) & t->mask;
  while (atomic_load_explicit(&t->slots[i], memory_order_relaxed))
    i = (i + 1) & t->mask;
  atomic_store_explicit(&t->slots[i], value, memory_order_relaxed);
}

/*
 * Rebuilds the table without tombstones, doubling it when live entries need
 * it. Called with the writer lock held. Returns false when no larger table
 * could be made; the registry then stays as it is (it is only a cache).
 */
static bool ny_native_dict_registry_grow_locked(void) {
  ny_native_dict_registry_table_t *old =
      atomic_load_explicit(&ny_native_dict_registry, memory_order_relaxed);
  size_t cap = old->mask + 1u;
  size_t want = cap;
  while (want < ((size_t)1 << NY_NATIVE_DICT_REGISTRY_MAX_BITS) &&
         (ny_native_dict_registry_live + 1u) * 4u > want)
    want <<= 1;
  if ((ny_native_dict_registry_live + 1u) * 2u > want)
    return false;
  /*
   * At the size limit, rebuild only to drop a sizeable share of tombstones.
   */
  if (want == cap &&
      ny_native_dict_registry_occupied - ny_native_dict_registry_live < cap / 4u)
    return false;
  ny_native_dict_registry_table_t *fresh = malloc(sizeof(*fresh));
  _Atomic(uintptr_t) *slots =
      fresh ? calloc(want, sizeof(_Atomic(uintptr_t))) : NULL;
  if (!slots) {
    free(fresh);
    return false;
  }
  fresh->mask = want - 1u;
  fresh->slots = slots;
  size_t live = 0;
  for (size_t i = 0; i < cap; ++i) {
    uintptr_t seen = atomic_load_explicit(&old->slots[i], memory_order_relaxed);
    if (seen > NY_NATIVE_DICT_REGISTRY_TOMBSTONE) {
      ny_native_dict_registry_put_fresh(fresh, seen);
      ++live;
    }
  }
  atomic_store_explicit(&ny_native_dict_registry, fresh, memory_order_release);
  ny_native_dict_registry_live = live;
  ny_native_dict_registry_occupied = live;
  for (size_t i = 0; i < cap; ++i)
    atomic_store_explicit(&old->slots[i], 0, memory_order_release);
  return true;
}

static void ny_native_dict_registry_add(uintptr_t value) {
  if (value <= NY_NATIVE_DICT_REGISTRY_TOMBSTONE)
    return;
  ny_native_dict_cache_invalidate(value);
  ny_native_dict_registry_lock_acquire();
  for (int attempt = 0; attempt < 2; ++attempt) {
    ny_native_dict_registry_table_t *t =
        atomic_load_explicit(&ny_native_dict_registry, memory_order_relaxed);
    if ((ny_native_dict_registry_occupied + 1u) * 2u > t->mask + 1u &&
        ny_native_dict_registry_grow_locked())
      t = atomic_load_explicit(&ny_native_dict_registry, memory_order_relaxed);
    size_t start = ny_native_dict_registry_slot(value);
    _Atomic(uintptr_t) *reusable = NULL;
    _Atomic(uintptr_t) *empty = NULL;
    for (size_t probe = 0; probe < NY_NATIVE_DICT_REGISTRY_MAX_PROBES;
         ++probe) {
      _Atomic(uintptr_t) *slot = &t->slots[(start + probe) & t->mask];
      uintptr_t seen = atomic_load_explicit(slot, memory_order_relaxed);
      if (seen == value) {
        ny_native_dict_registry_lock_release();
        return;
      }
      if (seen == NY_NATIVE_DICT_REGISTRY_TOMBSTONE) {
        if (!reusable)
          reusable = slot;
        continue;
      }
      if (!seen) {
        empty = slot;
        break;
      }
    }
    if (reusable || empty) {
      atomic_store_explicit(reusable ? reusable : empty, value,
                            memory_order_release);
      ++ny_native_dict_registry_live;
      if (!reusable)
        ++ny_native_dict_registry_occupied;
      ny_native_dict_registry_lock_release();
      return;
    }
    /*
     * The probe budget ran out: rebuild once and retry.
     */
    if (!ny_native_dict_registry_grow_locked())
      break;
  }
  ny_native_dict_registry_lock_release();
}

static void ny_native_dict_registry_remove(uintptr_t value) {
  if (value <= NY_NATIVE_DICT_REGISTRY_TOMBSTONE)
    return;
  ny_native_dict_registry_lock_acquire();
  ny_native_dict_registry_table_t *t =
      atomic_load_explicit(&ny_native_dict_registry, memory_order_relaxed);
  size_t start = ny_native_dict_registry_slot(value);
  for (size_t probe = 0; probe < NY_NATIVE_DICT_REGISTRY_MAX_PROBES; ++probe) {
    _Atomic(uintptr_t) *slot = &t->slots[(start + probe) & t->mask];
    uintptr_t seen = atomic_load_explicit(slot, memory_order_relaxed);
    if (!seen)
      break;
    if (seen == value) {
      atomic_store_explicit(slot, NY_NATIVE_DICT_REGISTRY_TOMBSTONE,
                            memory_order_release);
      --ny_native_dict_registry_live;
      break;
    }
  }
  ny_native_dict_registry_lock_release();
  ny_native_dict_cache_invalidate(value);
}

static bool rt_set_layout(int64_t value) {
  uintptr_t p = (uintptr_t)value;
  if (p < 4096 || p > UINTPTR_MAX - 16 || !is_heap_ptr(value))
    return false;
  int64_t tag = 0, count = 0, capacity = 0;
  if (!rt_try_read_i64(p - 8, &tag) || tag != TAG_SET ||
      !rt_try_read_i64(p, &count) || !rt_try_read_i64(p + 8, &capacity))
    return false;
  if (count < 0 || capacity < 8 || capacity > (1LL << 30) ||
      (capacity & (capacity - 1)) != 0 || count > capacity)
    return false;
  if ((uint64_t)capacity > (SIZE_MAX - 24u) / 24u)
    return false;
  return rt_addr_readable_safe(p + 16, (size_t)capacity * 24u) != 0;
}

static ny_native_dict_t *ny_native_dict_ptr(int64_t value) {
  uintptr_t address = (uintptr_t)value;
  if (address < 4096 || address >= UINT64_C(0x0000800000000000) ||
      (address & 7u) != 0)
    return NULL;
  if (address == ny_native_dict_last_address && ny_native_dict_last)
    return ny_native_dict_last;
  size_t cache_slot = ny_native_dict_cache_slot_for(address);
  uint32_t gen = atomic_load_explicit(&ny_native_dict_ptr_cache_gen[cache_slot],
                                      memory_order_acquire);
  ny_native_dict_cache_entry_t *cached = &ny_native_dict_cache[cache_slot];
  if (cached->address == address && cached->gen == gen) {
    if (cached->dict) {
      ny_native_dict_last = cached->dict;
      ny_native_dict_last_address = address;
    }
    return cached->dict;
  }
  if (rt_tbuf_probe_cache(address) == 1) {
    cached->address = address;
    cached->gen = gen;
    cached->dict = NULL;
    return NULL;
  }
  ny_native_dict_t *dict = ny_native_dict_registry_find(address);
  if (dict) {
    ny_native_dict_last_address = 0;
    ny_native_dict_last = dict;
    ny_native_dict_last_address = address;
    cached->address = address;
    cached->gen = gen;
    cached->dict = dict;
    return dict;
  }
  if (!rt_header_readable_cached(address - 16, sizeof(ny_native_dict_t))) {
    cached->address = address;
    cached->gen = gen;
    cached->dict = NULL;
    return NULL;
  }
  dict = (ny_native_dict_t *)(uintptr_t)(address - 16);
  bool valid = false;
  if (dict->magic == NY_NATIVE_DICT_MAGIC) {
    int64_t capacity = dict->capacity;
    int64_t length = dict->length;
    int64_t resize_at = dict->resize_at;
    valid = capacity >= 8 && capacity <= (1LL << 30) &&
            (capacity & (capacity - 1)) == 0 && length >= 0 &&
            resize_at >= 0 && resize_at < capacity;
  }
  cached->address = address;
  cached->gen = gen;
  cached->dict = valid ? dict : NULL;
  return valid ? dict : NULL;
}

/*
 * Native dictionary formatter used by generic native interpolation. Keep the
 * format in step with core.reflect.to_str: insertion order is the runtime's
 * table iteration order, string keys are bare, and values use the regular
 * dynamic formatter (which recursively handles lists and nested dictionaries).
 */
int64_t rt_native_dict_to_cstr(int64_t value) {
  static _Thread_local unsigned depth;
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (!dict || !dict->slots || !dict->ctrl)
    return 0;
  if (depth >= 8)
    return rt_cstr_to_str((int64_t)(uintptr_t)"{...}");
  ++depth;
  int64_t out = rt_cstr_to_str((int64_t)(uintptr_t)"{");
  bool first = true;
  for (int64_t i = 0; out && i < dict->capacity; ++i) {
    ny_native_dict_slot_t *slot = &dict->slots[i];
    if (dict->ctrl[i] < 0x80u)
      continue;
    int64_t key = slot->key_is_string == 1 ? slot->key
                  : slot->key_is_string == 2
                      ? rt_cstr_to_str((int64_t)(uintptr_t)"nil")
                      : rt_any_to_cstr(rt_tag_v(slot->key));
    int64_t item = rt_any_to_cstr(slot->value);
    if (!first)
      out = rt_cstr_concat(out, (int64_t)(uintptr_t)", ");
    if (out)
      out = rt_cstr_concat(out, key);
    if (out)
      out = rt_cstr_concat(out, (int64_t)(uintptr_t)": ");
    if (out)
      out = rt_cstr_concat(out, item);
    first = false;
  }
  if (out)
    out = rt_cstr_concat(out, (int64_t)(uintptr_t)"}");
  --depth;
  return out;
}

/*
 * Keep the repeat-store cache check in the hot setter's caller. A miss still
 * takes the complete provenance-checked lookup above.
 */
static inline ny_native_dict_t *ny_native_dict_cached_ptr(int64_t value) {
  uintptr_t address = (uintptr_t)value;
  if (address == ny_native_dict_last_address && ny_native_dict_last)
    return ny_native_dict_last;
  return ny_native_dict_ptr(value);
}

int64_t rt_handle_valid(int64_t handle) {
  /*
   * Dynamic integer zero arrives as the tagged word 1. Treat it as the same
   * null sentinel as the raw zero used by native pointer callers.
   */
  if (!handle || (is_int(handle) && rt_untag_v(handle) == 0))
    return 0;
  if (rt_tbuf_known_handle((uintptr_t)handle))
    return 1;
  if (ny_native_dict_ptr(handle) != NULL)
    return 1;
  if (is_ptr(handle) && is_heap_ptr(handle)) {
    if (rt_header_readable_cached((uintptr_t)handle - 8, 8))
      return 1;
  }
  return 0;
}

static uint32_t ny_native_dict_hash(int64_t key, uint8_t key_kind) {
  if (key_kind == 2)
    return (uint32_t)UINT64_C(0x9e3779b97f4a7c15);
  if (key_kind == 1 && key != 0) {
    const unsigned char *s = (const unsigned char *)(uintptr_t)key;
    /*
     * String keys are commonly short (identifiers and decimalized indices).
     * The 33x recurrence compiles to a shift/add sequence on common targets.
     */
    uint64_t h = UINT64_C(5381);
    for (size_t i = 0; i < 4096 && s[i]; ++i)
      h = h * UINT64_C(33) + s[i];
    return (uint32_t)h;
  }
  /*
   * Fibonacci hashing gives power-of-two tables a permutation of the low
   * key bits while spreading sequential keys across the table.  Taking the
   * high product word also distributes those keys' H2 fingerprints.  This
   * replaces the two-multiply avalanche path in the typed integer setter;
   * key equality still uses the original full-width value.
   */
  uint64_t mixed = (uint64_t)key * UINT64_C(11400714819323198485);
  return (uint32_t)(mixed >> 32);
}

/*
 * Zeroed table storage. Hashing scatters even sequential keys across the
 * table, so a large table is TLB-bound. On Linux, back tables of at least
 * 2 MiB with 2 MiB-aligned memory and request transparent huge pages: with
 * the common `defrag=madvise` policy the kernel otherwise grants huge pages
 * only opportunistically, which made insertion time vary by about 1.5x
 * between identical runs. The result is always released with free().
 */
static void *ny_native_dict_table_alloc(size_t bytes) {
  void *pooled = rt_fc_block_alloc(bytes);
  if (pooled)
    return pooled;
#if defined(__linux__) && defined(MADV_HUGEPAGE)
  const size_t huge = (size_t)2 << 20;
  if (bytes >= huge) {
    void *buf = NULL;
    size_t rounded = (bytes + huge - 1) & ~(huge - 1);
    if (posix_memalign(&buf, huge, rounded) == 0 && buf) {
      (void)madvise(buf, rounded, MADV_HUGEPAGE);
      memset(buf, 0, bytes);
      rt_map_oracle_add((uintptr_t)buf, rounded);
      return buf;
    }
  }
#endif
  void *buf = calloc(1, bytes);
  if (buf)
    rt_map_oracle_add_fast((uintptr_t)buf, bytes);
  return buf;
}

static bool ny_native_dict_resize(ny_native_dict_t *dict, int64_t capacity) {
  if (!dict || capacity < 8 || (capacity & (capacity - 1)) != 0 ||
      capacity > (INT64_MAX - 9) / 7 ||
      (uint64_t)capacity >
          (SIZE_MAX - 16) / (sizeof(ny_native_dict_slot_t) + 1))
    return false;
  if (dict->user_allocation && rt_user_alloc_injected_failure())
    return false;
  size_t slot_bytes = (size_t)capacity * sizeof(ny_native_dict_slot_t);
  size_t ctrl_bytes = (size_t)capacity + 16;
  char *buf = (char *)ny_native_dict_table_alloc(slot_bytes + ctrl_bytes);
  if (!buf)
    return false;
  ny_native_dict_slot_t *slots = (ny_native_dict_slot_t *)buf;
  uint8_t *ctrl = (uint8_t *)(buf + slot_bytes);
  ny_native_dict_slot_t *old_slots = dict->slots;
  uint8_t *old_ctrl = dict->ctrl;
  int64_t old_cap = dict->capacity;
  int64_t old_length = dict->length;
  dict->slots = slots;
  dict->ctrl = ctrl;
  dict->capacity = capacity;
  /*
   * Keep the existing integer load-factor rule exact while avoiding its
   * multiply/compare sequence on every insertion.
   */
  dict->resize_at = (capacity * 7 + 9) / 10 - 1;
  dict->length = 0;
  if (old_slots) {
    uint64_t mask = (uint64_t)capacity - 1;
    for (int64_t i = 0; i < old_cap; ++i) {
      uint8_t old_control = old_ctrl[i];
      if (old_control < 0x80u)
        continue;
      uint64_t pos = old_slots[i].hash & mask;
      while (ctrl[pos] >= 0x80u)
        pos = (pos + 1) & mask;
      slots[pos] = old_slots[i];
      ctrl[pos] = old_control;
    }
    /*
     * The SIMD probe reads up to 16 bytes from the starting control index.
     * Mirror the prefix once instead of branching on every rehashed slot.
     */
    size_t mirror_len = capacity < 16 ? (size_t)capacity : 16;
    for (size_t i = 0; i < mirror_len; ++i)
      ctrl[(size_t)capacity + i] = ctrl[i];
    /*
     * Rehash preserves the number of live entries. Avoid a memory increment
     * for every copied slot; the old length already accounts for tombstones.
     */
    dict->length = old_length;
    rt_fc_block_free(old_slots,
                     (size_t)old_cap * sizeof(ny_native_dict_slot_t) +
                         (size_t)old_cap + 16);
  }
  return true;
}

static void ny_native_dict_grow(ny_native_dict_t *dict) {
  if (dict->capacity >= (INT64_C(1) << 27))
    rt_container_oom("container capacity overflow\n");
  if (dict->capacity <= INT64_MAX / 2 &&
      ny_native_dict_resize(dict, dict->capacity * 2))
    return;
  rt_container_oom("out of memory growing dict\n");
}

static int64_t ny_native_dict_create(int64_t capacity, bool user_allocation) {
  if (capacity > (INT64_C(1) << 27))
    rt_container_oom("container capacity overflow\n");
  if (capacity < 8)
    capacity = 8;
  int64_t actual = 8;
  while (actual < capacity && actual <= INT64_MAX / 2)
    actual *= 2;
  ny_native_dict_t *dict = (ny_native_dict_t *)rt_fc_block_alloc(sizeof(*dict));
  if (!dict) {
    dict = (ny_native_dict_t *)calloc(1, sizeof(*dict));
    if (dict)
      rt_map_oracle_add_fast((uintptr_t)dict, sizeof(*dict));
  }
  if (dict)
    dict->user_allocation = user_allocation;
  if (!dict || !ny_native_dict_resize(dict, actual)) {
    if (dict)
      rt_fc_block_free(dict, sizeof(*dict));
    rt_container_oom("out of memory creating dict\n");
  }
  dict->magic = NY_NATIVE_DICT_MAGIC;
  /*
   * Keep a managed-compatible tag at d-8 and expose length at d[0].
   */
  dict->tag = TAG_DICT;
  uintptr_t payload = (uintptr_t)((char *)dict + 16);
  ny_native_dict_registry_add(payload);
  rt_fc_track(payload, RT_FC_KIND_DICT,
              sizeof(*dict) + (size_t)actual * (sizeof(ny_native_dict_slot_t) + 1));
  return (int64_t)payload;
}

int64_t rt_dict_new_raw(int64_t capacity) {
  return ny_native_dict_create(capacity, true);
}

int64_t rt_dict_new_internal_raw(int64_t capacity) {
  return ny_native_dict_create(capacity, false);
}

int64_t rt_vec_mark(int64_t value, int64_t dimension) {
  int64_t handle =
      NY_NATIVE_IS(value) ? (int64_t)(uintptr_t)NY_NATIVE_DECODE(value) : value;
  ny_native_dict_t *dict = ny_native_dict_ptr(handle);
  if (!dict) {
    handle = rt_untag_v(value);
    dict = ny_native_dict_ptr(handle);
  }
  int64_t dim = rt_any_to_i64(dimension);
  if (dict && dim >= 2 && dim <= 4)
    dict->vector_dim = dim;
  return rt_tag_v(0);
}

int64_t rt_vec_mark_raw(int64_t value, int64_t dimension) {
  int64_t handle =
      NY_NATIVE_IS(value) ? (int64_t)(uintptr_t)NY_NATIVE_DECODE(value) : value;
  ny_native_dict_t *dict = ny_native_dict_ptr(handle);
  if (!dict) {
    handle = rt_untag_v(value);
    dict = ny_native_dict_ptr(handle);
  }
  if (dict && dimension >= 2 && dimension <= 4)
    dict->vector_dim = dimension;
  return 0;
}

/*
 * Native set layout matches core.set: the returned payload points at
 * count/capacity/24-byte slots and the runtime tag lives at payload - 8.
 */
int64_t rt_set_new(int64_t capacity) {
  if (capacity > (INT64_C(1) << 27))
    rt_container_oom("container capacity overflow\n");
  if (capacity < 8)
    capacity = 8;
  int64_t actual = 8;
  while (actual < capacity && actual <= INT64_MAX / 2)
    actual *= 2;
  if (actual > (INT64_MAX - 16) / 24 ||
      (uint64_t)actual > (SIZE_MAX - 24u) / 24u ||
      rt_user_alloc_injected_failure())
    rt_container_oom("out of memory creating set\n");
  int64_t body = 16 + actual * 24;
  int64_t payload = rt_malloc(rt_tag_v(body));
  if (!payload)
    rt_container_oom("out of memory creating set\n");
  memset((void *)(uintptr_t)payload, 0, (size_t)body);
  ((int64_t *)(uintptr_t)payload)[-1] = TAG_SET;
  ((int64_t *)(uintptr_t)payload)[0] = 0;
  ((int64_t *)(uintptr_t)payload)[1] = actual;
  return payload;
}

/*
 * Construct a set from any sequence representation understood by the native
 * runtime. Native tbufs and legacy managed list/tuple values both enter this
 * boundary as one sequence handle; the runtime normalizes their element ABI
 * before inserting each key into the canonical set layout.
 */
int64_t rt_set_from_sequence(int64_t sequence) {
  if (rt_set_layout(sequence))
    return sequence;
  int64_t count = rt_tbuf_len_raw(sequence);
  if (count < 0)
    return 0;
  int64_t capacity = count > (INT64_MAX - 8) / 2 ? 8 : count * 2 + 8;
  int64_t set = rt_set_new(capacity);
  if (!set)
    return 0;
  int64_t elem_size = rt_magic_tbuf_elem_size(sequence);
  for (int64_t i = 0; i < count; ++i) {
    /*
     * Compact scalar buffers already store raw machine integers.  Reading
     * them through the dynamic accessor makes odd values look like tagged
     * integers (1 becomes 0, 3 becomes 1), collapsing distinct set keys.
     * Descriptor and legacy sequences do carry dynamic values and therefore
     * still require the normal unboxing boundary.
     */
    int64_t value = elem_size == 8 ? rt_tbuf_get(sequence, i, 0)
                                   : rt_value_get_index_raw(sequence, i, 0);
    if (elem_size != 8)
      value = rt_any_to_i64(value);
    set = rt_set_add_in_place(set, value);
    if (!set)
      return 0;
  }
  return set;
}

int64_t rt_set_remove(int64_t value, int64_t key) {
  if (!value || (uint64_t)value < 4096 ||
      !rt_header_readable_cached((uintptr_t)value - 8, 8) ||
      *(int64_t *)((char *)(uintptr_t)value - 8) != TAG_SET)
    return value;
  int64_t count = *(int64_t *)((char *)(uintptr_t)value + 0);
  int64_t cap = *(int64_t *)((char *)(uintptr_t)value + 8);
  if (cap <= 0 || cap > (1LL << 30))
    return value;
  for (int64_t i = 0; i < cap; ++i) {
    char *slot = (char *)(uintptr_t)value + 16 + i * 24;
    int64_t state = *(int64_t *)(slot + 16);
    if (state != 1)
      continue;
    int64_t stored = *(int64_t *)slot;
    if (stored == key ||
        (is_v_str(stored) &&
         is_v_str(key) && rt_cstr_eq(stored, key))) {
      *(int64_t *)slot = 0;
      *(int64_t *)(slot + 8) = 0;
      *(int64_t *)(slot + 16) = 2;
      *(int64_t *)((char *)(uintptr_t)value + 0) = count > 0 ? count - 1 : 0;
      return value;
    }
  }
  return value;
}

/*
 * Native NYIR carries managed set handles as raw pointers or tagged generic
 * values depending on their source. Normalize both at this native boundary,
 * then return the canonical set pointer for subsequent typed operations.
 */
int64_t rt_set_remove_raw(int64_t value, int64_t key) {
  int64_t heap = rt_heap_object_ptr(value);
  return heap ? rt_set_remove(heap, key) : 0;
}

static bool ny_native_dict_key_equal(int64_t a, uint8_t a_kind, int64_t b,
                                     uint8_t b_kind) {
  if (a_kind != b_kind)
    return false;
  if (a == b)
    return true;
  if (!a || !b)
    return false;
  return a_kind == 1 &&
         strcmp((const char *)(uintptr_t)a, (const char *)(uintptr_t)b) == 0;
}

#define NY_NATIVE_DICT_LOOKUP_CACHE_BITS 10u
#define NY_NATIVE_DICT_LOOKUP_CACHE_SIZE (1u << NY_NATIVE_DICT_LOOKUP_CACHE_BITS)
#define NY_NATIVE_DICT_LOOKUP_CACHE_MASK (NY_NATIVE_DICT_LOOKUP_CACHE_SIZE - 1u)
typedef struct {
  ny_native_dict_t *dict;
  ny_native_dict_slot_t *slots;
  int64_t capacity;
  int64_t key;
  uint64_t hash;
  uint32_t slot_idx;
  uint8_t key_kind;
} ny_native_dict_lookup_entry_t;
static _Thread_local ny_native_dict_lookup_entry_t
    ny_native_dict_lookup_cache[NY_NATIVE_DICT_LOOKUP_CACHE_SIZE];

static inline size_t ny_native_dict_lookup_slot(ny_native_dict_t *dict,
                                                int64_t key, uint8_t kind) {
  uint64_t x = (uint64_t)(uintptr_t)dict;
  x ^= (uint64_t)key * UINT64_C(0x9e3779b97f4a7c15);
  x ^= (uint64_t)kind * UINT64_C(0xbf58476d1ce4e5b9);
  x ^= x >> 29;
  return (size_t)x & NY_NATIVE_DICT_LOOKUP_CACHE_MASK;
}

static inline ny_native_dict_slot_t *
ny_native_dict_lookup_cached(ny_native_dict_t *dict, int64_t key,
                             uint8_t key_is_string) {
  if (!dict || !dict->slots || dict->capacity <= 0)
    return NULL;
  ny_native_dict_lookup_entry_t *e =
      &ny_native_dict_lookup_cache[ny_native_dict_lookup_slot(
          dict, key, key_is_string)];
  if (e->dict != dict || e->slots != dict->slots ||
      e->capacity != dict->capacity || e->key != key ||
      e->key_kind != key_is_string || e->slot_idx >= (uint32_t)e->capacity)
    return NULL;
  ny_native_dict_slot_t *slot = &dict->slots[e->slot_idx];
  if (!(dict->ctrl[e->slot_idx] & 0x80u) || slot->hash != e->hash ||
      slot->key_is_string != key_is_string ||
      !ny_native_dict_key_equal(slot->key, key_is_string, key, key_is_string))
    return NULL;
  return slot;
}

static inline void ny_native_dict_cache_found_slot(ny_native_dict_t *dict,
                                                   int64_t key,
                                                   uint8_t key_is_string,
                                                   ny_native_dict_slot_t *slot) {
  if (!dict || !dict->slots || dict->capacity <= 0 || !slot)
    return;
  size_t idx = (size_t)(slot - dict->slots);
  if (idx >= (size_t)dict->capacity)
    return;
  ny_native_dict_lookup_entry_t *e =
      &ny_native_dict_lookup_cache[ny_native_dict_lookup_slot(
          dict, key, key_is_string)];
  e->dict = dict;
  e->slots = dict->slots;
  e->capacity = dict->capacity;
  e->key = key;
  e->hash = slot->hash;
  e->slot_idx = (uint32_t)idx;
  e->key_kind = key_is_string;
}

static ny_native_dict_slot_t *
ny_native_dict_find(ny_native_dict_t *dict, int64_t key, uint8_t key_is_string,
                    bool *found, uint64_t *hash_out) {
  if (found)
    *found = false;
  if (!dict || !dict->slots || !dict->ctrl || dict->capacity <= 0)
    return NULL;
  int64_t capacity = dict->capacity;
  ny_native_dict_slot_t *slots = dict->slots;
  uint64_t mask = (uint64_t)capacity - 1;
  uint64_t hash = ny_native_dict_hash(key, key_is_string);
  if (hash_out)
    *hash_out = hash;
  uint8_t h2 = NY_NATIVE_DICT_H2(hash);
  uint64_t pos = hash & mask;
  ny_native_dict_slot_t *first_tomb = NULL;

#if defined(NY_DICT_USE_SSE2)
  __m128i target = _mm_set1_epi8((char)h2);
  __m128i empty_vec = _mm_setzero_si128();

  for (int64_t step = 0; step < capacity; step += 16) {
    __m128i ctrl16 = _mm_loadu_si128((const __m128i *)(dict->ctrl + pos));

    __m128i match_vec = _mm_cmpeq_epi8(ctrl16, target);
    uint32_t match_mask = (uint32_t)_mm_movemask_epi8(match_vec);
    while (match_mask != 0) {
      int offset = __builtin_ctz(match_mask);
      uint64_t slot_idx = (pos + (uint64_t)offset) & mask;
      ny_native_dict_slot_t *slot = &slots[slot_idx];
      if (slot->hash == hash &&
          ((slot->key_is_string == key_is_string && slot->key == key) ||
           ny_native_dict_key_equal(slot->key, slot->key_is_string, key,
                                    key_is_string))) {
        if (found)
          *found = true;
        return slot;
      }
      match_mask &= match_mask - 1;
    }

    __m128i empty_match = _mm_cmpeq_epi8(ctrl16, empty_vec);
    uint32_t empty_mask = (uint32_t)_mm_movemask_epi8(empty_match);
    if (empty_mask != 0) {
      if (first_tomb)
        return first_tomb;
      int offset = __builtin_ctz(empty_mask);
      uint64_t slot_idx = (pos + (uint64_t)offset) & mask;
      return &slots[slot_idx];
    }

    if (!first_tomb) {
      __m128i tomb_vec = _mm_set1_epi8((char)NY_NATIVE_DICT_TOMBSTONE);
      __m128i tomb_match = _mm_cmpeq_epi8(ctrl16, tomb_vec);
      uint32_t tomb_mask = (uint32_t)_mm_movemask_epi8(tomb_match);
      if (tomb_mask != 0) {
        int offset = __builtin_ctz(tomb_mask);
        first_tomb = &slots[(pos + (uint64_t)offset) & mask];
      }
    }

    pos = (pos + 16) & mask;
  }
#else
  uint64_t rep_h2 = 0x0101010101010101ULL * (uint64_t)h2;

  for (int64_t step = 0; step < capacity; step += 8) {
    uint64_t ctrl8 = *(const uint64_t *)(dict->ctrl + pos);

    uint64_t x_match = ctrl8 ^ rep_h2;
    uint64_t m_match =
        (x_match - 0x0101010101010101ULL) & ~x_match & 0x8080808080808080ULL;
    while (m_match != 0) {
      int bit = __builtin_ctzll(m_match);
      int offset = bit >> 3;
      uint64_t slot_idx = (pos + (uint64_t)offset) & mask;
      ny_native_dict_slot_t *slot = &slots[slot_idx];
      if (slot->hash == hash &&
          ((slot->key_is_string == key_is_string && slot->key == key) ||
           ny_native_dict_key_equal(slot->key, slot->key_is_string, key,
                                    key_is_string))) {
        if (found)
          *found = true;
        return slot;
      }
      /*
       * ctzll already returns the set high-bit position, not a byte offset.
       */
      m_match &= m_match - 1;
    }

    uint64_t m_empty =
        (ctrl8 - 0x0101010101010101ULL) & ~ctrl8 & 0x8080808080808080ULL;
    if (m_empty != 0) {
      if (first_tomb)
        return first_tomb;
      int offset = __builtin_ctzll(m_empty) >> 3;
      return &slots[(pos + (uint64_t)offset) & mask];
    }

    if (!first_tomb) {
      uint64_t rep_tomb =
          0x0101010101010101ULL * (uint64_t)NY_NATIVE_DICT_TOMBSTONE;
      uint64_t x_tomb = ctrl8 ^ rep_tomb;
      uint64_t m_tomb =
          (x_tomb - 0x0101010101010101ULL) & ~x_tomb & 0x8080808080808080ULL;
      if (m_tomb != 0) {
        int offset = __builtin_ctzll(m_tomb) >> 3;
        first_tomb = &slots[(pos + (uint64_t)offset) & mask];
      }
    }

    pos = (pos + 8) & mask;
  }
#endif

  return first_tomb;
}

static ny_native_dict_slot_t *
ny_native_dict_find_existing(ny_native_dict_t *dict, int64_t key,
                             uint8_t key_is_string) {
  if (!dict || !dict->slots || !dict->ctrl || dict->capacity <= 0)
    return NULL;
  int64_t capacity = dict->capacity;
  ny_native_dict_slot_t *slots = dict->slots;
  uint64_t mask = (uint64_t)capacity - 1;
  uint64_t hash = ny_native_dict_hash(key, key_is_string);
  uint8_t h2 = NY_NATIVE_DICT_H2(hash);
  uint64_t pos = hash & mask;

#if defined(NY_DICT_USE_SSE2)
  __m128i target = _mm_set1_epi8((char)h2);
  __m128i empty_vec = _mm_setzero_si128();

  for (int64_t step = 0; step < capacity; step += 16) {
    __m128i ctrl16 = _mm_loadu_si128((const __m128i *)(dict->ctrl + pos));

    __m128i match_vec = _mm_cmpeq_epi8(ctrl16, target);
    uint32_t match_mask = (uint32_t)_mm_movemask_epi8(match_vec);
    while (match_mask != 0) {
      int offset = __builtin_ctz(match_mask);
      uint64_t slot_idx = (pos + (uint64_t)offset) & mask;
      ny_native_dict_slot_t *slot = &slots[slot_idx];
      if (slot->hash == hash &&
          ((slot->key_is_string == key_is_string && slot->key == key) ||
           ny_native_dict_key_equal(slot->key, slot->key_is_string, key,
                                    key_is_string)))
        return slot;
      match_mask &= match_mask - 1;
    }

    __m128i empty_match = _mm_cmpeq_epi8(ctrl16, empty_vec);
    if (_mm_movemask_epi8(empty_match) != 0)
      return NULL;

    pos = (pos + 16) & mask;
  }
#else
  uint64_t rep_h2 = 0x0101010101010101ULL * (uint64_t)h2;

  for (int64_t step = 0; step < capacity; step += 8) {
    uint64_t ctrl8 = *(const uint64_t *)(dict->ctrl + pos);

    uint64_t x_match = ctrl8 ^ rep_h2;
    uint64_t m_match =
        (x_match - 0x0101010101010101ULL) & ~x_match & 0x8080808080808080ULL;
    while (m_match != 0) {
      int offset = __builtin_ctzll(m_match) >> 3;
      uint64_t slot_idx = (pos + (uint64_t)offset) & mask;
      ny_native_dict_slot_t *slot = &slots[slot_idx];
      if (slot->hash == hash &&
          ((slot->key_is_string == key_is_string && slot->key == key) ||
           ny_native_dict_key_equal(slot->key, slot->key_is_string, key,
                                    key_is_string)))
        return slot;
      m_match &= m_match - 1;
    }

    uint64_t m_empty =
        (ctrl8 - 0x0101010101010101ULL) & ~ctrl8 & 0x8080808080808080ULL;
    if (m_empty != 0)
      return NULL;

    pos = (pos + 8) & mask;
  }
#endif

  return NULL;
}

static bool ny_native_dict_slice_key_equal(const unsigned char *stored,
                                           const unsigned char *slice,
                                           size_t len) {
  for (size_t i = 0; i < len; ++i) {
    if (stored[i] != slice[i])
      return false;
    if (stored[i] == 0)
      return true;
  }
  return stored[len] == 0;
}

static ny_native_dict_slot_t *
ny_native_dict_find_str_slice(ny_native_dict_t *dict,
                              const unsigned char *slice, size_t len,
                              uint32_t hash, bool *found) {
  if (found)
    *found = false;
  if (!dict || !dict->slots || !dict->ctrl || dict->capacity <= 0)
    return NULL;

  uint64_t mask = (uint64_t)dict->capacity - 1;
  uint8_t h2 = NY_NATIVE_DICT_H2(hash);
  uint64_t pos = hash & mask;
  ny_native_dict_slot_t *first_tomb = NULL;

  for (int64_t step = 0; step < dict->capacity; step += 8) {
    for (uint64_t offset = 0; offset < 8; ++offset) {
      uint64_t slot_idx = (pos + offset) & mask;
      uint8_t control = dict->ctrl[slot_idx];
      ny_native_dict_slot_t *slot = &dict->slots[slot_idx];
      if (control == h2 && slot->hash == hash && slot->key_is_string == 1 &&
          ny_native_dict_slice_key_equal(
              (const unsigned char *)(uintptr_t)slot->key, slice, len)) {
        if (found)
          *found = true;
        return slot;
      }
      if (control == 0)
        return first_tomb ? first_tomb : slot;
      if (control == NY_NATIVE_DICT_TOMBSTONE && !first_tomb)
        first_tomb = slot;
    }
    pos = (pos + 8) & mask;
  }
  return first_tomb;
}

/*
 * Integer-only SwissTable probe used by statically typed dictionary stores.
 */
static int64_t ny_native_dict_find_i64(ny_native_dict_t *dict, int64_t key,
                                       uint64_t hash, bool *found) {
  if (found)
    *found = false;
  if (!dict || !dict->slots || !dict->ctrl || dict->capacity <= 0)
    return -1;
  uint64_t mask = (uint64_t)dict->capacity - 1;
  uint8_t h2 = NY_NATIVE_DICT_H2(hash);
  uint64_t pos = hash & mask;
  int64_t first_tomb = -1;
#if defined(NY_DICT_USE_SSE2)
  __m128i target = _mm_set1_epi8((char)h2);
  __m128i empty_vec = _mm_setzero_si128();
  __m128i tomb_vec = _mm_set1_epi8((char)NY_NATIVE_DICT_TOMBSTONE);
  for (int64_t step = 0; step < dict->capacity; step += 16) {
    __m128i ctrl16 = _mm_loadu_si128((const __m128i *)(dict->ctrl + pos));
    uint32_t matches =
        (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(ctrl16, target));
    while (matches) {
      unsigned offset = (unsigned)__builtin_ctz(matches);
      size_t idx = (size_t)((pos + offset) & mask);
      ny_native_dict_slot_t *slot = &dict->slots[idx];
      if (slot->hash == hash && slot->key_is_string == 0 && slot->key == key) {
        if (found)
          *found = true;
        return (int64_t)idx;
      }
      matches &= matches - 1;
    }
    uint32_t empty =
        (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(ctrl16, empty_vec));
    if (empty) {
      if (first_tomb >= 0)
        return first_tomb;
      unsigned offset = (unsigned)__builtin_ctz(empty);
      return (int64_t)((pos + offset) & mask);
    }
    if (first_tomb < 0) {
      uint32_t tombs =
          (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(ctrl16, tomb_vec));
      if (tombs) {
        unsigned offset = (unsigned)__builtin_ctz(tombs);
        first_tomb = (int64_t)((pos + offset) & mask);
      }
    }
    pos = (pos + 16) & mask;
  }
#else
  for (int64_t step = 0; step < dict->capacity; ++step) {
    uint8_t control = dict->ctrl[pos];
    ny_native_dict_slot_t *slot = &dict->slots[pos];
    if (control == NY_NATIVE_DICT_EMPTY)
      return first_tomb >= 0 ? first_tomb : (int64_t)pos;
    if (control == NY_NATIVE_DICT_TOMBSTONE) {
      if (first_tomb < 0)
        first_tomb = (int64_t)pos;
    } else if (control == h2 && slot->hash == hash &&
               slot->key_is_string == 0 && slot->key == key) {
      if (found)
        *found = true;
      return (int64_t)pos;
    }
    pos = (pos + 1) & mask;
  }
#endif
  return first_tomb;
}

static int64_t ny_native_dict_set_i64_impl(ny_native_dict_t *dict,
                                           int64_t value, int64_t key,
                                           int64_t item) {
  if (!dict)
    return value;
  if (dict->length >= dict->resize_at)
    ny_native_dict_grow(dict);
  uint64_t hash = ny_native_dict_hash(key, 0);
  uint64_t mask = (uint64_t)dict->capacity - 1;
  size_t pos = (size_t)(hash & mask);
  uint8_t h2 = NY_NATIVE_DICT_H2(hash);
  uint8_t control = dict->ctrl[pos];
  ny_native_dict_slot_t *slot = &dict->slots[pos];
  /*
   * Sequential integer-key tables commonly hit their first probe directly.
   * Avoid the grouped probe and its match/empty masks for that dominant
   * insertion case, while preserving the full search for collisions.
   */
  if (control == NY_NATIVE_DICT_EMPTY) {
    slot->key = key;
    slot->key_is_string = 0;
    slot->value_raw_int = 0;
    slot->hash = hash;
    slot->value = item;
    ny_native_dict_set_ctrl(dict, pos, h2);
    dict->length++;
    return value;
  }
  if (control == h2 && slot->hash == hash && slot->key_is_string == 0 &&
      slot->key == key) {
    slot->value = item;
    slot->value_raw_int = 0;
    return value;
  }
  bool found = false;
  int64_t slot_idx = ny_native_dict_find_i64(dict, key, hash, &found);
  if (slot_idx < 0)
    return value;
  slot = &dict->slots[slot_idx];
  if (!found) {
    slot->key = key;
    slot->key_is_string = 0;
    slot->value_raw_int = 0;
    slot->hash = hash;
    ny_native_dict_set_ctrl(dict, (size_t)slot_idx, NY_NATIVE_DICT_H2(hash));
    dict->length++;
  }
  slot->value = item;
  slot->value_raw_int = 0;
  return value;
}

static int64_t rt_dict_find_off_table(int64_t t, int64_t cap, int64_t key,
                                      bool tagged);
static int64_t ny_native_managed_dict_delete(int64_t value, int64_t key);

static bool ny_native_managed_dict_ptr(int64_t v) {
  /*
   * Managed dicts are always allocator/GC-owned, and rt_heap_object_ptr(v)
   * already handles both tagged handles and raw payload pointers. Native dicts
   * live in ny_native_dict_registry and are matched by ny_native_dict_ptr().
   * Probing arbitrary non-heap words (ints, float32 bits, raw pointers) falls
   * through to process_vm_readv + mincore syscalls.
   */
  int64_t heap = rt_heap_object_ptr(v);
  if (!heap)
    return false;
  uintptr_t p = (uintptr_t)heap;
  int64_t tag = 0;
  if ((p & 4095u) >= sizeof(tag)) {
    memcpy(&tag, (const void *)(p - 8), sizeof(tag));
    return tag == TAG_DICT;
  }
  return rt_try_read_i64(p - 8, &tag) && tag == TAG_DICT;
}

static bool ny_native_managed_dict_layout(int64_t v, int64_t *count_out,
                                          int64_t *cap_out,
                                          int64_t *table_out,
                                          bool *tagged_out) {
  if (!ny_native_managed_dict_ptr(v))
    return false;
  int64_t cap_word = *(int64_t *)((char *)(uintptr_t)v + 8);
  bool tagged = is_int(cap_word);
  int64_t count_word = *(int64_t *)((char *)(uintptr_t)v + 0);
  int64_t table_word = *(int64_t *)((char *)(uintptr_t)v + 16);
  int64_t count = tagged && is_int(count_word) ? (count_word >> 1) : count_word;
  int64_t cap = tagged ? (cap_word >> 1) : cap_word;
  int64_t table = is_int(table_word) ? (table_word >> 1) : table_word;
  if (count_out)
    *count_out = count;
  if (cap_out)
    *cap_out = cap;
  if (table_out)
    *table_out = table;
  if (tagged_out)
    *tagged_out = tagged;
  return true;
}

/*
 * String-key native bridges receive raw C-string pointers.  Legacy managed
 * dictionaries store keys as tagged Ny strings, so materialize the lookup
 * key only at this compatibility boundary before using the managed table.
 */
static int64_t ny_native_managed_string_key(int64_t key) {
  if (is_v_str(key))
    return key;
  if (!key || !rt_addr_readable_safe((uintptr_t)key, 1))
    return 0;
  return rt_alloc_string((const char *)(uintptr_t)key);
}

/*
 * Raw integer-key bridges use an unboxed i64 for compact native dictionaries.
 * Managed dictionaries use canonical Ny values for keys, including BigInt
 * boxing outside the immediate range.
 */
static int64_t ny_native_managed_i64_key(int64_t key) {
  return ny_value_box_i64(key);
}

static int64_t ny_native_managed_dict_get(int64_t d, int64_t key,
                                          int64_t fallback) {
  int64_t cap_raw = *(int64_t *)((char *)(uintptr_t)d + 8);
  cap_raw = is_int(cap_raw) ? (cap_raw >> 1) : cap_raw;
  int64_t t = *(int64_t *)((char *)(uintptr_t)d + 16);
  t = is_int(t) ? (t >> 1) : t;
  if (cap_raw <= 0 || (uint64_t)t < 4096)
    return fallback;
  int64_t off = rt_dict_find_off_table(
      t, cap_raw, key, is_int(*(int64_t *)((char *)(uintptr_t)d + 8)));
  if (off < 0 || *(int64_t *)((char *)(uintptr_t)t + off + 16) !=
                     (is_int(*(int64_t *)((char *)(uintptr_t)d + 8)) ? 3 : 1))
    return fallback;
  return *(int64_t *)((char *)(uintptr_t)t + off + 8);
}

static int64_t ny_native_managed_dict_has(int64_t d, int64_t key) {
  int64_t cap_raw = *(int64_t *)((char *)(uintptr_t)d + 8);
  cap_raw = is_int(cap_raw) ? (cap_raw >> 1) : cap_raw;
  int64_t t = *(int64_t *)((char *)(uintptr_t)d + 16);
  t = is_int(t) ? (t >> 1) : t;
  if (cap_raw <= 0 || (uint64_t)t < 4096)
    return 0;
  int64_t off = rt_dict_find_off_table(
      t, cap_raw, key, is_int(*(int64_t *)((char *)(uintptr_t)d + 8)));
  return off >= 0 &&
         *(int64_t *)((char *)(uintptr_t)t + off + 16) ==
             (is_int(*(int64_t *)((char *)(uintptr_t)d + 8)) ? 3 : 1);
}

static int64_t ny_native_managed_dict_set(int64_t d, int64_t key,
                                          int64_t item) {
  bool tagged = is_int(*(int64_t *)((char *)(uintptr_t)d + 8));
  int64_t count_raw = *(int64_t *)((char *)(uintptr_t)d + 0);
  int64_t count =
      tagged && is_int(count_raw) ? (count_raw >> 1) : count_raw;
  int64_t cap_raw = tagged ? (*(int64_t *)((char *)(uintptr_t)d + 8) >> 1)
                           : *(int64_t *)((char *)(uintptr_t)d + 8);
  int64_t t = is_int(*(int64_t *)((char *)(uintptr_t)d + 16))
                  ? (*(int64_t *)((char *)(uintptr_t)d + 16) >> 1)
                  : *(int64_t *)((char *)(uintptr_t)d + 16);
  if (cap_raw <= 0 || (uint64_t)t < 4096)
    return d;
  int64_t off = rt_dict_find_off_table(
      t, cap_raw, key, is_int(*(int64_t *)((char *)(uintptr_t)d + 8)));
  if (off < 0)
    return d;
  int64_t state = *(int64_t *)((char *)(uintptr_t)t + off + 16);
  *(int64_t *)((char *)(uintptr_t)t + off) = key;
  *(int64_t *)((char *)(uintptr_t)t + off + 8) = item;
  int64_t occupied = tagged ? rt_tag_v(1) : 1;
  *(int64_t *)((char *)(uintptr_t)t + off + 16) = occupied;
  if (state != occupied)
    *(int64_t *)((char *)(uintptr_t)d + 0) =
        tagged ? rt_tag_v(count + 1) : count + 1;
  return d;
}

typedef enum {
  NY_DICT_KEY_DYNAMIC_VALUE,
  NY_DICT_KEY_RAW_I64,
  NY_DICT_KEY_RAW_CSTR,
  NY_DICT_KEY_NIR_VALUE,
} ny_dict_key_rep_t;

/*
 * Normalize dictionary bridge keys once at the managed/native boundary.
 * Dynamic keys are already Ny values; raw integers need boxing only for a
 * managed dictionary; explicitly typed raw C strings need materializing only
 * for a managed dictionary; NIR keys preserve the raw-i64 fast path.
 */
static int64_t ny_native_dict_bridge_key_mode(int64_t dict, int64_t key,
                                              ny_dict_key_rep_t rep,
                                              uint8_t *key_is_string,
                                              int managed_hint) {
  int managed = managed_hint;
  uint8_t string_key = 0;
  switch (rep) {
  case NY_DICT_KEY_DYNAMIC_VALUE: {
    if (key == NY_IMM_NIL) {
      string_key = 2;
    } else if ((is_int(key) && !NY_NATIVE_IS(key)) || (uint64_t)key < 4096) {
      string_key = 0;
    } else {
      int64_t payload = rt_heap_object_ptr(key);
      string_key = (payload ? is_v_str_managed(payload)
                            : is_v_str_unmanaged(key))
                       ? 1
                       : 0;
      /*
       * Mirror the RAW_CSTR normalization: setter bridges store heap-string
       * keys as payload pointers for native dictionaries, so a dynamic getter
       * must probe the same form or it hashes the boxed object's header bytes
       * into a different bucket than the stored key's content hash.
       */
      if (string_key == 1 && payload) {
        if (managed < 0)
          managed = !ny_native_dict_ptr(dict) && ny_native_managed_dict_ptr(dict);
        if (!managed)
          key = payload;
      }
    }
    break;
  }
  case NY_DICT_KEY_RAW_I64:
    if (managed < 0)
      managed = !ny_native_dict_ptr(dict) && ny_native_managed_dict_ptr(dict);
    if (managed)
      key = ny_native_managed_i64_key(key);
    break;
  case NY_DICT_KEY_RAW_CSTR: {
    if (key != 0) {
      string_key = 1;
      if (managed < 0)
        managed = !ny_native_dict_ptr(dict) && ny_native_managed_dict_ptr(dict);
      int64_t key_heap =
          (is_int(key) && !NY_NATIVE_IS(key)) ? 0 : rt_heap_object_ptr(key);
      if (!managed) {
        /*
         * Native dictionary string slots store raw C-string pointers.  The
         * typed lowering path can feed a boxed Ny string to the raw-C-string
         * lookup bridge (for example the second `.set` in a chained dict
         * expression).  Normalize it to the string payload before hashing;
         * static/unmanaged C strings already need no further check.
         */
        if (key_heap && is_v_str_managed(key_heap))
          key = key_heap;
      } else if (!(key_heap ? is_v_str_managed(key_heap)
                            : is_v_str_unmanaged(key))) {
        key = ny_native_managed_string_key(key);
      }
    }
    break;
  }
  case NY_DICT_KEY_NIR_VALUE:
    if (key == NY_IMM_NIL) {
      string_key = 2;
    } else if (is_int(key) && !NY_NATIVE_IS(key)) {
      string_key = 0;
    } else {
      string_key = is_v_str(key) ? 1 : 0;
      /*
       * NIR lowering already tags immediate integer keys so zero remains
       * distinct from nil. Only box an untagged raw integer at this boundary;
       * boxing a tagged key again makes set and get use different key values.
       */
      if (string_key == 0 && !is_int(key) && !is_v_flt(key)) {
        if (managed < 0)
          managed = !ny_native_dict_ptr(dict) && ny_native_managed_dict_ptr(dict);
        if (managed)
          key = ny_native_managed_i64_key(key);
      }
    }
    break;
  }
  if (key_is_string)
    *key_is_string = string_key;
  return key;
}

static int64_t ny_native_dict_bridge_key(int64_t dict, int64_t key,
                                         ny_dict_key_rep_t rep,
                                         uint8_t *key_is_string) {
  return ny_native_dict_bridge_key_mode(dict, key, rep, key_is_string, -1);
}

static int64_t ny_native_dict_bridge_key_native(int64_t key,
                                                ny_dict_key_rep_t rep,
                                                uint8_t *key_is_string) {
  return ny_native_dict_bridge_key_mode(0, key, rep, key_is_string, 0);
}

static int64_t ny_native_dict_bridge_key_with_native(int64_t dict, int64_t key,
                                                     ny_dict_key_rep_t rep,
                                                     uint8_t *key_is_string,
                                                     bool is_native) {
  return ny_native_dict_bridge_key_mode(dict, key, rep, key_is_string,
                                        is_native ? 0 : -1);
}

typedef enum {
  NY_GET_IC_NONE = 0,
  NY_GET_IC_DICT,
  NY_GET_IC_TBUF,
  NY_GET_IC_LIST,
} ny_get_ic_kind_t;

typedef struct {
  uintptr_t caller;
  uint8_t kind;
  uint8_t key_is_string;
  uint16_t slot_idx;
  int64_t capacity;
  int64_t cached_key;
  uint64_t cached_hash;
} ny_get_ic_entry_t;

#define NY_GET_IC_SIZE 2048
static _Thread_local ny_get_ic_entry_t g_get_ic_table[NY_GET_IC_SIZE];

static int64_t ny_native_dict_get_impl_ex(int64_t value, int64_t key,
                                          int64_t fallback,
                                          uint8_t key_is_string,
                                          uintptr_t caller,
                                          ny_native_dict_t *known_dict) {
  size_t ic_idx = ((caller ^ (caller >> 4)) & (NY_GET_IC_SIZE - 1));
  ny_get_ic_entry_t *ic = &g_get_ic_table[ic_idx];

  /*
   * Monomorphic receiver layout cache fast path: bypass hashing and probing
   */
  if (ic->caller == caller && ic->kind == NY_GET_IC_DICT &&
      ic->key_is_string == (uint8_t)key_is_string) {
    ny_native_dict_t *dict = known_dict;
    if (!dict && (uint64_t)value >= 4096 && (((uintptr_t)value & 7) == 0)) {
      ny_native_dict_t *cand = (ny_native_dict_t *)(uintptr_t)(value - 16);
      if (cand->magic == NY_NATIVE_DICT_MAGIC)
        dict = cand;
    }
    if (dict && dict->capacity == ic->capacity &&
        (size_t)ic->slot_idx < (size_t)dict->capacity) {
      ny_native_dict_slot_t *slot = &dict->slots[ic->slot_idx];
      if ((dict->ctrl[ic->slot_idx] & 0x80) &&
          slot->key_is_string == key_is_string &&
          (slot->key == key ||
           (key_is_string == 1 && slot->hash == ic->cached_hash &&
            ny_native_dict_key_equal(slot->key, 1, key, 1)))) {
        if (slot->value_raw_int)
          return rt_tag_v(slot->value);
        return slot->value;
      }
    }
  }

  ny_native_dict_t *dict = known_dict ? known_dict : ny_native_dict_ptr(value);
  if (!dict) {
    if (ny_native_managed_dict_ptr(value)) {
      if (key_is_string == 1)
        key = ny_native_managed_string_key(key);
      return (key || key_is_string == 2)
                 ? ny_native_managed_dict_get(value, key, fallback)
                 : fallback;
    }
    if (key_is_string == 0 && (uint64_t)value >= 4096) {
      /*
       * Typed-buffer fast path: the header and the addressed element must both
       * be readable before treating the word as a descriptor; elsewhere this
       * file routes such probes through the cached readability helpers.
       */
      if (!rt_header_readable_cached((uintptr_t)value - 24, 24))
        return fallback;
      uint64_t *hdr = (uint64_t *)((uintptr_t)value - 24);
      int64_t count = (int64_t)hdr[0];
      int64_t stride = (int64_t)hdr[1];
      if ((stride == 8 || stride == 24) && key >= 0 && key < count &&
          rt_addr_readable_safe((uintptr_t)value + (size_t)key * (size_t)stride,
                                (size_t)stride)) {
        if (stride == 8) {
          int64_t *elems = (int64_t *)(uintptr_t)value;
          return elems[key];
        } else {
          int64_t *elems = (int64_t *)(uintptr_t)value;
          return elems[key * 3];
        }
      }
    }
    return fallback;
  }

  ny_native_dict_slot_t *slot =
      ny_native_dict_lookup_cached(dict, key, key_is_string);
  if (!slot) {
    slot = ny_native_dict_find_existing(dict, key, key_is_string);
    if (slot)
      ny_native_dict_cache_found_slot(dict, key, key_is_string, slot);
  }
  if (!slot)
    return fallback;

  /*
   * Record stable layout/slot offset in monomorphic inline cache
   */
  if (dict->capacity > 0) {
    size_t slot_idx = (size_t)(slot - dict->slots);
    if (slot_idx <= 0xffffu) {
      ic->caller = caller;
      ic->kind = NY_GET_IC_DICT;
      ic->key_is_string = (uint8_t)key_is_string;
      ic->slot_idx = (uint16_t)slot_idx;
      ic->capacity = dict->capacity;
      ic->cached_key = key;
      ic->cached_hash = slot->hash;
    }
  }

  /*
   * Native lowering keeps typed integer results raw in the slot, while the
   * public dictionary API returns dynamic values.  Box only scalar integers
   * here; pointers, strings, floats, and container handles already carry
   * their own representation.  Raw 0 is excluded because the dynamic ABI
   * reserves it for nil: a stored nil must never re-emerge as tagged int 0.
   */
  if (slot->value_raw_int)
    return rt_tag_v(slot->value);
  return slot->value;
}

static int64_t ny_native_dict_set_native_impl(ny_native_dict_t *dict,
                                              int64_t value, int64_t key,
                                              int64_t item,
                                              uint8_t key_is_string) {
  if (!dict)
    return value;
  if (dict->length >= dict->resize_at)
    ny_native_dict_grow(dict);
  bool found = false;
  uint64_t hash = 0;
  ny_native_dict_slot_t *slot =
      ny_native_dict_lookup_cached(dict, key, key_is_string);
  if (slot) {
    found = true;
  } else {
    slot = ny_native_dict_find(dict, key, key_is_string, &found, &hash);
  }
  if (!slot)
    return value;
  if (!found) {
    slot->key = key;
    slot->key_is_string = key_is_string;
    slot->hash = hash;
    slot->value_raw_int = 0;
    ny_native_dict_set_ctrl(dict, (size_t)(slot - dict->slots),
                            NY_NATIVE_DICT_H2(hash));
    dict->length++;
  }
  slot->value = item;
  slot->value_raw_int = ny_native_dict_raw_int_flag(item);
  ny_native_dict_cache_found_slot(dict, key, key_is_string, slot);
  return value;
}

static int64_t ny_native_dict_set_impl(int64_t value, int64_t key, int64_t item,
                                       uint8_t key_is_string) {
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (dict)
    return ny_native_dict_set_native_impl(dict, value, key, item,
                                          key_is_string);
  if (ny_native_managed_dict_ptr(value)) {
    if (key_is_string == 1)
      key = ny_native_managed_string_key(key);
    if (key || key_is_string == 2)
      ny_native_managed_dict_set(value, key, item);
  }
  return value;
}

static bool ny_native_word_is_space(unsigned char c) {
  return c == 32 || (c >= 9 && c <= 13);
}

static inline bool ny_word_slice_eq_fast(const unsigned char *a,
                                         const unsigned char *b, size_t len) {
  if (len <= 8) {
    if (len >= 4) {
      uint32_t a0, b0, a1, b1;
      memcpy(&a0, a, 4);
      memcpy(&b0, b, 4);
      memcpy(&a1, a + len - 4, 4);
      memcpy(&b1, b + len - 4, 4);
      return a0 == b0 && a1 == b1;
    }
    if (len == 0)
      return true;
    if (a[0] != b[0])
      return false;
    if (len >= 2 && a[1] != b[1])
      return false;
    if (len >= 3 && a[2] != b[2])
      return false;
    return true;
  }
  return memcmp(a, b, len) == 0;
}

static bool rt_word_freq_fast_disabled(void) {
  static _Atomic int disabled = -1;
  int v = atomic_load_explicit(&disabled, memory_order_relaxed);
  if (__builtin_expect(v >= 0, 1))
    return v != 0;
  const char *env = getenv("NYTRIX_NO_WORD_FREQ_FAST");
  int dis = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  atomic_store_explicit(&disabled, dis, memory_order_relaxed);
  return dis != 0;
}

int64_t rt_dict_word_frequency_raw(int64_t value) {
  int64_t result = rt_dict_new_raw(8);
  if (!result || !rt_is_str(value))
    return result;

  ny_native_dict_t *dict = ny_native_dict_ptr(result);
  const unsigned char *text = (const unsigned char *)(uintptr_t)value;
  int64_t byte_len = rt_cstr_len(value);
  if (!dict || byte_len <= 0)
    return result;
  size_t len = (size_t)byte_len;
  size_t start = 0;
  size_t end = len;
  while (start < end && ny_native_word_is_space(text[start]))
    ++start;
  while (end > start && ny_native_word_is_space(text[end - 1]))
    --end;

  /*
   * Single-pass ASCII fast path (gated by NYTRIX_NO_WORD_FREQ_FAST=1):
   * Bytes > 32 are guaranteed neither literal spaces (32), edge whitespace
   * (9..13), nor NUL (0), so token scanning and DJB2 hashing execute in one
   * loop without per-token trimming. Any token hitting <= 31 or >= 4096 bytes
   * falls back to the exact space-split + edge-trim + NUL-bounded path.
   * All keys in `dict` are allocated here via rt_malloc_i64 + rt_init_str_raw,
   * so slot->key[-2] holds rt_tag_v(stored_len) for O(1) length + memcmp.
   */
  bool fast_path = !rt_word_freq_fast_disabled();
  size_t scan = start;
  while (scan < end) {
    while (scan < end && text[scan] == 32)
      ++scan;
    if (scan == end)
      break;

    size_t token_start = scan;
    size_t token_end = scan;
    uint32_t hash = 5381;
    bool slow_token = !fast_path;

    if (fast_path) {
      unsigned char c = 0;
      while (scan < end && (c = text[scan]) > 32) {
        hash = hash * 33u + c;
        ++scan;
      }
      token_end = scan;
      if (__builtin_expect((scan < end && c != 32) ||
                               (token_end - token_start) >= 4096u,
                           0)) {
        scan = token_start;
        slow_token = true;
      }
    }

    if (slow_token) {
      while (scan < end && text[scan] != 32)
        ++scan;
      token_end = scan;
      while (token_start < token_end &&
             ny_native_word_is_space(text[token_start]))
        ++token_start;
      while (token_end > token_start &&
             ny_native_word_is_space(text[token_end - 1]))
        --token_end;
      if (token_start == token_end)
        continue;
      const unsigned char *tok = text + token_start;
      size_t tlen = token_end - token_start;
      hash = 5381;
      for (size_t i = 0; i < tlen && i < 4096 && tok[i]; ++i)
        hash = hash * 33u + tok[i];
    }

    const unsigned char *token = text + token_start;
    size_t token_len = token_end - token_start;

    if (__builtin_expect(!slow_token, 1)) {
      uint64_t mask = (uint64_t)dict->capacity - 1;
      uint64_t base = (uint64_t)hash & mask;
      uint8_t h2 = NY_NATIVE_DICT_H2(hash);
      int64_t tagged_tlen = rt_tag_v((int64_t)token_len);
      bool hit = false;
      for (uint64_t probe = 0; probe < 4; ++probe) {
        uint64_t pos = (base + probe) & mask;
        uint8_t ctrl = dict->ctrl[pos];
        if (ctrl == 0)
          break;
        if (ctrl == h2) {
          ny_native_dict_slot_t *home = &dict->slots[pos];
          if (home->hash == hash && home->key_is_string == 1 &&
              ((const int64_t *)(uintptr_t)home->key)[-2] == tagged_tlen &&
              ny_word_slice_eq_fast((const unsigned char *)(uintptr_t)home->key,
                                    token, token_len)) {
            home->value += 2;
            hit = true;
            break;
          }
        }
      }
      if (hit)
        continue;
    }

    if (dict->length >= dict->resize_at &&
        !ny_native_dict_resize(dict, dict->capacity * 2))
      return 0;
    bool found = false;
    ny_native_dict_slot_t *slot =
        ny_native_dict_find_str_slice(dict, token, token_len, hash, &found);
    if (!slot)
      return 0;
    if (found) {
      slot->value = rt_tag_v(rt_untag_v(slot->value) + 1);
      slot->value_raw_int = 0;
      continue;
    }
    if (token_len >= (size_t)INT64_MAX)
      return 0;
    int64_t key = rt_malloc_i64((int64_t)token_len + 1);
    if (!key)
      return 0;
    memcpy((void *)(uintptr_t)key, token, token_len);
    ((char *)(uintptr_t)key)[token_len] = '\0';
    rt_init_str_raw(key, (int64_t)token_len);
    slot->key = key;
    slot->key_is_string = 1;
    slot->hash = hash;
    slot->value = rt_tag_v(1);
    slot->value_raw_int = 0;
    ny_native_dict_set_ctrl(dict, (size_t)(slot - dict->slots),
                            NY_NATIVE_DICT_H2(hash));
    ++dict->length;
  }
  return result;
}

static int64_t ny_native_unbox_tbuf_fallback(int64_t value);

int64_t rt_dict_get_raw(int64_t value, int64_t key, int64_t fallback) {
  /*
   * Frontend method resolution can conservatively spell `any.get` as the
   * dictionary bridge.  Preserve the raw return contract for compact native
   * lists instead of probing their header as a hash table.
   */
  ny_native_dict_t *native = ny_native_dict_ptr(value);
  if (!native && rt_tbuf_known_handle((uintptr_t)value) &&
      rt_header_readable_cached((uintptr_t)value - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)value - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t idx = is_int(key) ? rt_untag_v(key) : key;
      return rt_tbuf_get_any(value, idx,
                             ny_native_unbox_tbuf_fallback(fallback));
    }
  }
  /*
   * `any.get` can be conservatively lowered through the dictionary bridge.
   * Legacy heap lists/tuples are not dictionaries, but they still implement
   * the same public get surface; route them through the generic sequence
   * accessor instead of returning the dictionary fallback.
   */
  int64_t heap_value = rt_heap_object_ptr(value);
  if (heap_value) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_value - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)heap_value + 0);
      int64_t count = is_int(len_v) ? rt_untag_v(len_v) : len_v;
      int64_t idx = is_int(key) ? rt_untag_v(key) : key;
      if (idx < 0)
        idx += count;
      if (idx < 0 || idx >= count)
        return fallback;
      return rt_load_item_any(value, rt_tag_v(idx));
    }
  }
  uint8_t key_is_string = 0;
  key = ny_native_dict_bridge_key_with_native(
      value, key, NY_DICT_KEY_DYNAMIC_VALUE, &key_is_string, native != NULL);
  return ny_native_dict_get_impl_ex(value, key, fallback, key_is_string,
                                    (uintptr_t)__builtin_return_address(0),
                                    native);
}
int64_t rt_dict_get_i64_raw(int64_t value, int64_t key, int64_t fallback) {
  ny_native_dict_t *native = ny_native_dict_ptr(value);
  key = ny_native_dict_bridge_key_with_native(
      value, key, NY_DICT_KEY_RAW_I64, NULL, native != NULL);
  return ny_native_dict_get_impl_ex(value, key, fallback, false,
                                    (uintptr_t)__builtin_return_address(0),
                                    native);
}
int64_t rt_dict_get_str_raw(int64_t value, int64_t key, int64_t fallback) {
  ny_native_dict_t *native = ny_native_dict_ptr(value);
  uint8_t key_is_string = 0;
  key = ny_native_dict_bridge_key_with_native(
      value, key, NY_DICT_KEY_RAW_CSTR, &key_is_string, native != NULL);
  return ny_native_dict_get_impl_ex(value, key, fallback, key_is_string,
                                    (uintptr_t)__builtin_return_address(0),
                                    native);
}

static char *ny_native_i64_decimal_key(int64_t value, char out[22]) {
  bool negative = value < 0;
  uint64_t magnitude = negative ? 0 - (uint64_t)value : (uint64_t)value;
  char *end = out + 22;
  *--end = '\0';
  do {
    *--end = (char)('0' + magnitude % 10);
    magnitude /= 10;
  } while (magnitude != 0);
  if (negative)
    *--end = '-';
  return end;
}

int64_t rt_dict_get_i64_str_raw(int64_t value, int64_t key, int64_t fallback) {
  ny_native_dict_t *native = ny_native_dict_ptr(value);
  int64_t key_heap = rt_heap_object_ptr(key);
  bool bigint_key =
      key_heap &&
      *(const int64_t *)((uintptr_t)key_heap - sizeof(int64_t)) == TAG_BIGINT;
  if (native && !bigint_key) {
    /*
     * The key only needs to stay alive for this lookup. Formatting it into a
     * stack buffer avoids allocating a managed string for every integer-key
     * probe; stored dictionary keys retain their owned strings from insertion.
     */
    char key_buf[22];
    char *decimal = ny_native_i64_decimal_key(key, key_buf);
    return ny_native_dict_get_impl_ex(
        value, (int64_t)(uintptr_t)decimal, fallback, 1,
        (uintptr_t)__builtin_return_address(0), native);
  }
  int64_t string = rt_i64_to_cstr_raw(key);
  if (!string)
    return fallback;
  if (native) {
    /*
     * rt_i64_to_cstr_raw returns a managed string object. Native dictionary
     * string slots store its C-string payload, so avoid the generic tagged
     * string classification at this known conversion boundary.
     */
    int64_t payload = rt_heap_object_ptr(string);
    if (payload)
      string = payload;
    return ny_native_dict_get_impl_ex(
        value, string, fallback, 1,
        (uintptr_t)__builtin_return_address(0), native);
  }
  return rt_dict_get_str_raw(value, string, fallback);
}
int64_t rt_dict_set_i64_str_raw(int64_t value, int64_t key, int64_t item) {
  int64_t string = rt_i64_to_cstr_raw(key);
  if (!string)
    return value;
  if (ny_native_dict_ptr(value)) {
    int64_t payload = rt_heap_object_ptr(string);
    if (payload)
      string = payload;
    return ny_native_dict_set_impl(value, string, item, 1);
  }
  return rt_native_dict_set_str_compact(value, string, item);
}

static int64_t ny_native_box_tbuf_any(int64_t value) {
  /*
   * Callable handles passed through an `any` fallback are already wrapped
   * with their dynamic-call ABI metadata. Preserve that wrapper instead of
   * treating its encoded word as an integer payload.
   */
  if (NY_DYNAMIC_CALLABLE_IS(value))
    return value;
  /*
   * Raw JIT string pointers may have an odd address and therefore satisfy the
   * low-bit integer test. Preserve them before applying dynamic scalar
   * boxing to native tbuf reads.
   */
  if (NY_NATIVE_IS(value) && NY_NATIVE_DECODE(value) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    if (rt_magic_tbuf_elem_size(decoded) > 0)
      return decoded;
  }
  if (rt_word_is_plain_scalar(value))
    return rt_tag_v(value);
  /*
   * A native buffer stored in an elem-8 sequence is already a raw handle.
   * Preserve it as a container when it crosses the dynamic boundary; treating
   * the aligned address as an integer corrupts nested sequence reads.
   */
  if (rt_magic_tbuf_elem_size(value) > 0)
    return value;
  /*
   * Legacy managed lists store canonical boxed floats directly in their
   * slots.  Unlike compact native tbufs, they carry no side metadata, so
   * preserve the float handle before treating the word as a raw integer.
   */
  if (is_v_flt(value))
    return value;
  if (is_v_str(value))
    return value;
  /*
   * Element-8 sequence slots are raw scalar payloads at this boundary.  The
   * low bit is not provenance: a perfectly valid raw value such as 19999 is
   * odd and would otherwise be decoded as the tagged integer 9999 by the
   * next any consumer. Pointer-like values were filtered above, so every
   * remaining word must be boxed exactly once, regardless of magnitude.
   */
  return rt_tag_v(value);
}

/*
 * `rt_value_get_tagged` receives an already dynamic fallback, while
 * `rt_tbuf_get_any` expects a raw scalar fallback and boxes misses itself.
 * Convert only tagged integers at that boundary; booleans are immediates.
 */
static int64_t ny_native_unbox_tbuf_fallback(int64_t value) {
  return !rt_is_bool_imm(value) && is_int(value) ? rt_untag_v(value) : value;
}

/*
 * Fused plain-scalar memo for the elem-8 dynamic boundary.  Boxed reads and
 * dynamic appends classify the same machine words through the string, float,
 * tbuf, and heap classifiers on every element; for words that answer "plain
 * scalar" the full gauntlet reduces to one direct-mapped lookup.  Only the
 * negative answer is cached, and it carries exactly the stability assumption
 * the existing per-address negative caches (rt_non_str_cache,
 * rt_non_float_cache) already make: a word classified
 * as a non-pointer keeps that answer until the same address is reclassified
 * by a fresh probe through those caches.  Container/pointer answers are never
 * cached here, so forwarding and reallocation stay authoritative.
 *
 * Elem-8 slot reads classify every word through this memo.  Loop workloads
 * walk tens of thousands of distinct raw integers (indices, checksums,
 * LCG states); an 8k direct-mapped table thrashed on exactly that range
 * (values 0..40000 collided ~4x per slot), re-running the full
 * string/heap/header probe gauntlet on most reads.  64k entries keep the
 * whole sub-65536 integer range resident at 512 KiB per thread, in line
 * with the other runtime memo tables.
 */
#define RT_PLAIN_SCALAR_BITS 16
#define RT_PLAIN_SCALAR_SIZE (1u << RT_PLAIN_SCALAR_BITS)
#define RT_PLAIN_SCALAR_MASK (RT_PLAIN_SCALAR_SIZE - 1u)
static __thread uintptr_t rt_plain_scalar_keys[RT_PLAIN_SCALAR_SIZE];

static inline size_t rt_plain_scalar_slot(uintptr_t w) {
  uint64_t x = (uint64_t)w;
  x ^= x >> 33;
  x *= UINT64_C(0xff51afd7ed558ccd);
  x ^= x >> 33;
  return (size_t)x & RT_PLAIN_SCALAR_MASK;
}

static inline void rt_plain_scalar_store(uintptr_t w) {
  if (w >= 4096)
    rt_plain_scalar_keys[rt_plain_scalar_slot(w)] = w;
}

/*
 * Single classification pass for a machine word at a dynamic boundary:
 * true when the word carries no pointer/float/string provenance and must be
 * boxed as a raw scalar.  Callers that already established `is_int` may skip
 * the float branch implicitly (tagged ints are odd, boxed floats are not).
 */
static bool rt_word_is_plain_scalar(int64_t value) {
  if ((uint64_t)value < 4096)
    return true;

  if (NY_NATIVE_IS(value))
    return false;
  if (rt_magic_tbuf_elem_size(value) > 0)
    return false;
  if (is_v_flt(value))
    return false;
  if (is_v_str(value))
    return false;
  if (rt_heap_object_ptr(value))
    return false;
  /*
   * A block from the raw allocator (zalloc/malloc) is a pointer, not a
   * number. Tagging it at a dynamic boundary turned a buffer kept in a
   * dictionary (the gamepad module's per-pad state) into an odd integer that
   * the next load8 used as an address.
   */
  if (rt_raw_ptr_registered(value))
    return false;
  rt_plain_scalar_store((uintptr_t)value);
  return true;
}

/*
 * Generic `any.get()` returns a tagged value. Native dictionaries can also be
 * populated by typed callers that store a plain raw scalar, so box those
 * results at this dynamic boundary while preserving already-tagged values,
 * booleans, pointers, and the caller's fallback.
 */
static int64_t ny_native_dict_dynamic_result(int64_t value, int64_t fallback) {
  if (value == fallback || value == 0 || rt_is_bool_imm(value) ||
      NY_DYNAMIC_CALLABLE_IS(value))
    return value;
  /*
   * Native string pointers may be odd, so test their provenance before the
   * low-bit tagged-integer predicate.
   */
  if (NY_NATIVE_IS(value) || is_v_str(value) ||
      is_v_flt(value) || rt_magic_tbuf_elem_size(value) > 0 ||
      rt_heap_object_ptr(value) || ny_native_dict_ptr(value))
    return value;
  if (is_int(value))
    return value;
  return rt_word_is_plain_scalar(value) ? rt_tag_v(value) : value;
}

int64_t rt_value_get_index_raw(int64_t value, int64_t index, int64_t fallback) {
  /*
   * Lists first: a registered typed buffer is never a string (see rt_is_str),
   * and this is what the generic getter below does with one after probing
   * the receiver as a dictionary, a string and a byte string.
   */
  const int64_t *tbuf_header = NULL;
  if (rt_tbuf_check_fast_lookup(value, &tbuf_header) == RT_TBUF_OK)
    return rt_tbuf_get_any(
        (int64_t)((uintptr_t)tbuf_header + RT_NATIVE_TBUF_HEADER), index,
        ny_native_unbox_tbuf_fallback(fallback));
  /*
   * The result is a dynamic value even though the index is raw.
   * A string is a sequence at the source level, but its pointer payload can
   * happen to resemble a native-buffer header.  Classify it before the
   * header probe so `s[2]` reads one UTF-8 character instead of treating the
   * suffix `s[2:]` as a buffer slice.
   */
  if (is_v_str(value)) {
    int64_t length = rt_cstr_len(value);
    if (index < 0)
      index += length;
    if (index < 0 || index >= length)
      return fallback;
    return rt_cstr_to_str(rt_cstr_index_read_raw(value, index));
  }
  if (rt_sequence_tag(value) == TAG_BYTES) {
    if (!rt_header_readable_cached((uintptr_t)value - 16, 16))
      return fallback;
    int64_t length = *(int64_t *)((uintptr_t)value - 16);
    length = is_int(length) ? rt_untag_v(length) : length;
    if (index < 0)
      index += length;
    if (index < 0 || index >= length)
      return fallback;
    int64_t item = rt_bytes_index_read_raw(value, index);
    return rt_tag_v(item);
  }
  return rt_value_get_tagged(value, rt_tag_v(index), fallback);
}

int64_t rt_value_index_read_raw(int64_t value, int64_t index,
                                int64_t fallback) {
  value = rt_tbuf_resolve_handle(value);
  bool strict_sequence = rt_tbuf_known_handle((uintptr_t)value) ||
                         is_v_str(value) ||
                         rt_sequence_tag(value) == TAG_BYTES;
  int64_t heap_value = rt_heap_object_ptr(value);
  if (heap_value) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_value - 8);
    strict_sequence = strict_sequence || tag == TAG_LIST || tag == TAG_TUPLE ||
                      tag == TAG_RANGE;
  }
  if (strict_sequence)
    return rt_tbuf_index_any_raw(value, index);
  return rt_value_get_index_raw(value, index, fallback);
}

int64_t rt_value_index_read_tagged(int64_t value, int64_t key,
                                   int64_t fallback) {
  value = rt_tbuf_resolve_handle(value);
  /*
   * Ranges are tbuf-backed, not tagged heap objects: match them by sequence
   * tag so a boolean key raises the integer-index error instead of falling
   * through to the lenient getter.
   */
  int64_t value_seq_tag = rt_sequence_tag(value);
  bool strict_sequence = rt_tbuf_known_handle((uintptr_t)value) ||
                         is_v_str(value) ||
                         value_seq_tag == TAG_BYTES ||
                         value_seq_tag == TAG_RANGE;
  int64_t heap_value = rt_heap_object_ptr(value);
  if (heap_value) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_value - 8);
    strict_sequence = strict_sequence || tag == TAG_LIST || tag == TAG_TUPLE ||
                      tag == TAG_RANGE;
  }
  if (!strict_sequence)
    return rt_value_get_tagged(value, key, fallback);
  /*
   * Boolean immediates share the tagged-integer low bit; reject them.
   */
  if (!is_int(key) || rt_is_bool_imm(key))
    return rt_index_key_error();
  return rt_tbuf_index_any_raw(value, rt_untag_v(key));
}

static inline __attribute__((always_inline)) int64_t
rt_value_get_tagged_at(int64_t value, int64_t key, int64_t fallback,
                       uintptr_t caller);

int64_t rt_value_get_tagged(int64_t value, int64_t key, int64_t fallback) {
  return rt_value_get_tagged_at(value, key, fallback,
                                (uintptr_t)__builtin_return_address(0));
}

/*
 * Read a descriptor-slot float without boxing it.  Element-24 lists keep f64
 * payloads as raw bits beside TAG_FLOAT, so the dynamic readers box a fresh
 * float on every access; `float(rect.get(i, 0.0))` in a frame loop leaked one
 * box per read under the default heap.  Anything other than an in-range float
 * slot returns false and takes the ordinary dynamic path.
 */
static bool rt_tbuf_try_read_f64(int64_t buffer, int64_t index, double *out) {
  const int64_t *hdr = NULL;
  if (!buffer || rt_tbuf_check_fast_lookup(buffer, &hdr) != RT_TBUF_OK || !hdr)
    return false;
  buffer = (int64_t)((uintptr_t)hdr + RT_NATIVE_TBUF_HEADER);
  int64_t count = hdr[1], elem_size = hdr[2];
  if (elem_size < 24)
    return false;
  if (index < 0)
    index += count;
  if (index < 0 || index >= count)
    return false;
  const unsigned char *slot = (const unsigned char *)(uintptr_t)buffer +
                              (size_t)index * (size_t)elem_size;
  int64_t value = 0, tag = 0;
  memcpy(&value, slot, sizeof(value));
  memcpy(&tag, slot + 16, sizeof(tag));
  if (tag != TAG_FLOAT)
    return false;
  if (is_v_flt(value)) {
    *out = rt_flt_unbox_double(value);
  } else {
    memcpy(out, &value, sizeof(*out));
  }
  return true;
}

/*
 * Fused `float(x.get(key, fallback))`: same contract, no float box.
 */
double rt_value_get_f64(int64_t value, int64_t key, int64_t fallback) {
  if (is_int(key) && !rt_is_bool_imm(key)) {
    double out = 0.0;
    if (rt_tbuf_try_read_f64(value, rt_untag_v(key), &out))
      return out;
  }
  return rt_any_to_f64(rt_value_get_tagged_at(
      value, key, fallback, (uintptr_t)__builtin_return_address(0)));
}

/*
 * Fused `float(x[index])` for a dynamic receiver and raw index.
 */
double rt_tbuf_index_any_f64(int64_t buffer, int64_t index) {
  double out = 0.0;
  if (rt_tbuf_try_read_f64(buffer, index, &out))
    return out;
  return rt_any_to_f64(rt_tbuf_index_any_impl(buffer, index));
}

static inline __attribute__((always_inline)) int64_t
rt_value_get_tagged_at(int64_t value, int64_t key, int64_t fallback,
                       uintptr_t caller) {
  size_t ic_idx = ((caller ^ (caller >> 4)) & (NY_GET_IC_SIZE - 1));
  ny_get_ic_entry_t *ic = &g_get_ic_table[ic_idx];

  /*
   * Monomorphic receiver layout cache fast path
   */
  if (ic->caller == caller) {
    if (ic->kind == NY_GET_IC_DICT) {
      if (value && (uint64_t)value >= 4096 && (((uintptr_t)value & 7) == 0)) {
        ny_native_dict_t *dict = (ny_native_dict_t *)(uintptr_t)(value - 16);
        if (dict->magic == NY_NATIVE_DICT_MAGIC &&
            dict->capacity == ic->capacity &&
            (size_t)ic->slot_idx < (size_t)dict->capacity) {
          ny_native_dict_slot_t *slot = &dict->slots[ic->slot_idx];
          if ((dict->ctrl[ic->slot_idx] & 0x80) &&
              ((slot->key_is_string == 2 && key == 0 &&
                ic->key_is_string == 2) ||
               (slot->key_is_string == ic->key_is_string && slot->key == key) ||
               (ic->key_is_string == 1 && slot->key_is_string == 1 &&
                slot->hash == ic->cached_hash &&
                ny_native_dict_key_equal(slot->key, 1, key, 1)))) {
            if (slot->value_raw_int)
              return rt_tag_v(slot->value);
            return ny_native_dict_dynamic_result(slot->value, fallback);
          }
        }
      }
    } else if (ic->kind == NY_GET_IC_TBUF) {
      if (value && (uint64_t)value >= 4096 &&
          rt_magic_tbuf_elem_size(value) > 0) {
        int64_t idx = is_int(key) ? rt_untag_v(key) : key;
        return rt_tbuf_get_any(value, idx,
                               ny_native_unbox_tbuf_fallback(fallback));
      }
    }
  }

  /*
   * Fast path: monomorphic native dictionary receiver bypasses multi-type probe
   * ladder
   */
  if (value && (uint64_t)value >= 4096 && (((uintptr_t)value & 7) == 0)) {
    ny_native_dict_t *nd = ny_native_dict_ptr(value);
    if (nd) {
      uint8_t is_s =
          key == NY_IMM_NIL
              ? 2
              : (is_v_str(key) ? 1 : 0);
      /*
       * Dynamic indexing carries integer keys in tagged-value form, while
       * the native SwissTable stores canonical raw i64 keys. Normalize the
       * key before entering the raw dictionary lookup (the explicit dict
       * bridges perform this conversion themselves).
       */
      key = ny_native_dict_bridge_key_native(key, NY_DICT_KEY_DYNAMIC_VALUE,
                                             &is_s);
      int64_t got =
          (key || is_s == 2)
              ? ny_native_dict_dynamic_result(
                    ny_native_dict_get_impl_ex(value, key, fallback, is_s,
                                               caller, nd),
                    fallback)
              : fallback;
      return got;
    }
  }

  /*
   * Native tbuf handles may have an odd address and therefore look like a
   * tagged integer to the legacy predicate.  Resolve their representation
   * before rejecting an integer receiver.
   */
  if (NY_NATIVE_IS(value) && NY_NATIVE_DECODE(value) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    if (rt_tbuf_check_fast_lookup(decoded, NULL) == RT_TBUF_OK)
      value = decoded;
  }
  if (rt_magic_tbuf_elem_size(value) > 0) {
    ic->caller = caller;
    ic->kind = NY_GET_IC_TBUF;
    int64_t idx = is_int(key) ? rt_untag_v(key) : key;
    return rt_tbuf_get_any(value, idx, ny_native_unbox_tbuf_fallback(fallback));
  }
  /*
   * Legacy managed list/tuple handles can also be odd pointers.  Validate
   * the heap object before the low-bit integer test, otherwise a nested list
   * read through `any.get` is rejected as an integer receiver.
   */
  int64_t heap_value = rt_heap_object_ptr(value);
  if (heap_value) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_value - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)heap_value + 0);
      int64_t count = is_int(len_v) ? rt_untag_v(len_v) : len_v;
      int64_t idx = is_int(key) ? rt_untag_v(key) : key;
      if (idx < 0)
        idx += count;
      if (idx < 0 || idx >= count)
        return fallback;
      return rt_load_item_any(value, rt_tag_v(idx));
    }
    /*
     * Handle managed ranges before the low-bit integer test below: the
     * generic managed-value pointer spelling is not guaranteed to be even.
     */
    if (tag == TAG_RANGE) {
      int64_t start = *(int64_t *)((char *)(uintptr_t)heap_value + 0);
      int64_t stop = *(int64_t *)((char *)(uintptr_t)heap_value + 8);
      int64_t step = *(int64_t *)((char *)(uintptr_t)heap_value + 16);
      int64_t idx = is_int(key) ? rt_untag_v(key) : key;
      int64_t count = 0;
      if (step > 0 && start < stop)
        count = (stop - start + step - 1) / step;
      else if (step < 0 && start > stop)
        count = (start - stop - step - 1) / (-step);
      if (idx < 0)
        idx += count;
      if (idx < 0 || idx >= count)
        return fallback;
      return rt_tag_v(start + idx * step);
    }
  }
  /*
   * Registered malloc handles are opaque storage, even when their first
   * bytes happen to form a readable C string. Check provenance before the
   * low-bit integer and heuristic string tests.
   */
  if (rt_raw_ptr_registered(value))
    return fallback;
  if (is_int(value)) {
    rt_fail(rt_alloc_string("err.type"),
            rt_alloc_string("get expects a string, bytes, list, tuple, dict, "
                            "range, or vector, got int"));
    return fallback;
  }
  if (!value)
    return fallback;
  /*
   * A raw malloc pointer is not a sequence just because bytes before it
   * happen to resemble a tbuf header. Reject it before heuristic length
   * probing and preserve the dynamic fallback ABI.
   */
  if ((is_ptr(value) || ((uint64_t)value > NY_VALUE_PTR_MIN_ADDR &&
                         ((uint64_t)value & NY_VALUE_PTR_TAG_MASK) == 0)) &&
      !rt_heap_object_ptr(value) && !rt_native_is_str(value) &&
      !ny_native_dict_ptr(value) && !rt_tbuf_known_handle((uintptr_t)value))
    return fallback;
  /*
   * Some foreign/opaque pointers arrive with a non-canonical low-bit
   * spelling.  They are still never valid Ny sequences; the dynamic get
   * contract must treat them as a miss when a fallback was supplied.
   */
  if ((uint64_t)value > NY_VALUE_PTR_MIN_ADDR && is_int(value) &&
      !rt_heap_object_ptr(value) && !rt_native_is_str(value) &&
      !ny_native_dict_ptr(value) && !rt_tbuf_known_handle((uintptr_t)value))
    return fallback;
  /*
   * Prefer an authoritative native-buffer header over the heuristic string
   * classifier.  Descriptor/list payloads can begin with readable bytes that
   * otherwise look like a C string to the raw-pointer compatibility path.
   */
  if (rt_tbuf_known_handle((uintptr_t)value) &&
      rt_header_readable_cached((uintptr_t)value - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)value - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t idx = is_int(key) ? rt_untag_v(key) : key;
      int64_t raw_fallback = ny_native_unbox_tbuf_fallback(fallback);
      int64_t got = rt_tbuf_get(value, idx, raw_fallback);
      /*
       * Typed native list calls can pass an unboxed odd index.  If the
       * tagged interpretation misses but the raw spelling is in range,
       * retry it explicitly; this avoids guessing from low-bit parity alone
       * at the dynamic `.get` boundary.
       */
      if (got == raw_fallback && is_int(key) && key >= 0 && key < hdr[1] &&
          key != idx)
        got = rt_tbuf_get(value, key, raw_fallback);
      return hdr[2] == 8 ? ny_native_box_tbuf_any(got) : got;
    }
  }
  if (rt_native_is_str(value)) {
    int64_t idx = is_int(key) ? rt_untag_v(key) : key;
    int64_t len = rt_cstr_scalar_len(value);
    if (idx < 0)
      idx += len;
    if (idx < 0 || idx >= len)
      return fallback;
    return rt_cstr_get_raw(value, idx);
  }
  /*
   * Check managed dictionaries before the native-table probe.  Their payload
   * can contain words matching the native magic, which otherwise diverts
   * dynamic `any.get` calls into an incompatible layout.
   */
  if (ny_native_managed_dict_ptr(value)) {
    return rt_dict_get_raw(value, key, fallback);
  }
  if (ny_native_dict_ptr(value))
    return rt_dict_get_raw(value, key, fallback);
  if (rt_has_tag(value, rt_tag_v(TAG_LIST)) == NY_IMM_TRUE ||
      rt_tbuf_len_raw(value) > 0) {
    int64_t idx = is_int(key) ? rt_untag_v(key) : key;
    /*
     * Managed lists store scalar payloads in their legacy slots.  Cross
     * the dynamic boundary through the canonical decoder exactly once;
     * returning rt_tbuf_get directly would expose raw 99 as tagged 49.
     */
    if (rt_sequence_tag(value) == TAG_LIST ||
        rt_sequence_tag(value) == TAG_TUPLE)
      return rt_load_item_any(value, idx);
    return rt_tbuf_get(value, idx, fallback);
  }
  int64_t heap_v = rt_heap_object_ptr(value);
  if (heap_v) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_v - 8);
    if (tag == TAG_BYTES) {
      int64_t len = *(int64_t *)((char *)(uintptr_t)heap_v - 16);
      len = is_int(len) ? (len >> 1) : len;
      if (key < 0)
        key += len;
      if (key >= 0 && key < len)
        return (uint8_t)*(char *)((uintptr_t)heap_v + key);
      return fallback;
    }
    if (tag == TAG_RANGE) {
      int64_t start = *(int64_t *)((char *)(uintptr_t)heap_v + 0);
      int64_t stop = *(int64_t *)((char *)(uintptr_t)heap_v + 8);
      int64_t step = *(int64_t *)((char *)(uintptr_t)heap_v + 16);
      /*
       * rt_value_get_tagged receives its key in the dynamic ABI.
       */
      if (is_int(key))
        key = rt_untag_v(key);
      int64_t len = 0;
      if (step > 0 && start < stop)
        len = (stop - start + step - 1) / step;
      else if (step < 0 && start > stop)
        len = (start - stop - step - 1) / (-step);
      if (key < 0)
        key += len;
      if (key >= 0 && key < len)
        return rt_tag_v(start + key * step);
      return fallback;
    }
  }
  /*
   * Unknown/raw pointer receivers use the same miss ABI as the dynamic
   * caller.  The native lowering has already normalized literal defaults at
   * this boundary, so preserve that representation instead of tagging it a
   * second time.
   */
  return fallback;
}

int64_t rt_dict_set_raw(int64_t value, int64_t key, int64_t item) {
  uint8_t key_is_string = 0;
  key = ny_native_dict_bridge_key(value, key, NY_DICT_KEY_DYNAMIC_VALUE,
                                  &key_is_string);
  return ny_native_dict_set_impl(value, key, item, key_is_string);
}
int64_t rt_dict_set_i64_raw(int64_t value, int64_t key, int64_t item) {
  key = ny_native_dict_bridge_key(value, key, NY_DICT_KEY_RAW_I64, NULL);
  return ny_native_dict_set_impl(value, key, item, false);
}
int64_t rt_native_dict_set_raw_i64(int64_t value, int64_t key, int64_t key_len,
                                   int64_t key_tag, int64_t item,
                                   int64_t value_len, int64_t value_tag) {
  (void)key_len;
  (void)key_tag;
  (void)value_len;
  (void)value_tag;
  return ny_native_dict_set_impl(value, key, item, false);
}
int64_t rt_native_dict_set_fast_i64(int64_t value, int64_t key, int64_t key_len,
                                    int64_t key_tag, int64_t item,
                                    int64_t value_len, int64_t value_tag) {
  (void)key_len;
  (void)value_len;
  (void)value_tag;
  uint8_t string_key = key_tag == 121 || rt_native_is_str(key) ? 1 : 0;
  return ny_native_dict_set_impl(value, key, item, string_key);
}
int64_t rt_native_dict_set_native_i64(int64_t value, int64_t key,
                                      int64_t item) {
  return ny_native_dict_set_impl(value, key, item, false);
}
int64_t rt_native_dict_set_nir_i64(int64_t value, int64_t key, int64_t item) {
  /*
   * Native-only lowering represents transient to_str()/literal keys as raw
   * NUL-terminated pointers.  Classify them in the same string hash domain
   * as rt_dict_get_raw; otherwise inserts hash the pointer address while
   * lookups hash the bytes and only accidental/final entries can be found.
   */
  ny_native_dict_t *native = ny_native_dict_ptr(value);
  if (native) {
    uint8_t string_key =
        key == NY_IMM_NIL
            ? 2
            : (is_v_str(key) ? 1 : 0);
    if (string_key == 1) {
      int64_t key_heap =
          (is_int(key) && !NY_NATIVE_IS(key)) ? 0 : rt_heap_object_ptr(key);
      if (key_heap && is_v_str_managed(key_heap))
        key = key_heap;
    }
    return ny_native_dict_set_native_impl(native, value, key, item, string_key);
  }
  uint8_t string_key = 0;
  key =
      ny_native_dict_bridge_key(value, key, NY_DICT_KEY_NIR_VALUE, &string_key);
  /*
   * Managed dictionary slots contain dynamic values. Native NIR producers
   * keep inferred integer locals unboxed, so normalize scalar values only
   * when this bridge targets a managed dictionary.
   */
  if (ny_native_managed_dict_ptr(value) && item != 0 &&
      !NY_DYNAMIC_CALLABLE_IS(item) && !is_int(item) &&
      rt_native_is_int(item) && !rt_is_bool_imm(item))
    item = rt_tag_v(item);
  return ny_native_dict_set_impl(value, key, item, string_key);
}

/*
 * Native lowering uses this entry only when semantic analysis proves the
 * stored value is an unboxed integer. Keep boxing inside the runtime call so
 * hot dictionary update loops do not emit a separate rt_tag call per item.
 */
int64_t rt_native_dict_set_nir_i64_raw_int(int64_t value, int64_t key,
                                           int64_t item) {
  ny_native_dict_t *native = ny_native_dict_ptr(value);
  item = rt_tag_v(item);
  if (native) {
    uint8_t string_key =
        key == NY_IMM_NIL
            ? 2
            : (is_v_str(key) ? 1 : 0);
    return ny_native_dict_set_native_impl(native, value, key, item, string_key);
  }
  uint8_t string_key = 0;
  key =
      ny_native_dict_bridge_key(value, key, NY_DICT_KEY_NIR_VALUE, &string_key);
  return ny_native_dict_set_impl(value, key, item, string_key);
}

/*
 * Lowering selects this bridge only when both the key and value are proven
 * raw integers. Skip dynamic key classification on the native dictionary
 * hot path; preserve the checked bridge for other dictionary layouts.
 * Keep the checked compatibility path out of the native integer setter's hot
 * block. Native dictionaries are the common case after NYIR lowers a literal
 * dictionary, while this fallback must retain managed-dictionary key boxing.
 */
#if defined(__GNUC__) || defined(__clang__)
__attribute__((cold, noinline))
#endif
static int64_t ny_native_dict_set_nir_i64_raw_int_key_fallback(int64_t value,
                                                               int64_t key,
                                                               int64_t item) {
  key = ny_native_dict_bridge_key(value, key, NY_DICT_KEY_NIR_VALUE, NULL);
  return ny_native_dict_set_impl(value, key, rt_tag_v(item), false);
}

int64_t rt_native_dict_set_nir_i64_raw_int_key(int64_t value, int64_t key,
                                               int64_t item) {
  ny_native_dict_t *native = ny_native_dict_cached_ptr(value);
  if (native)
    return ny_native_dict_set_i64_impl(native, value, key, rt_tag_v(item));
  return ny_native_dict_set_nir_i64_raw_int_key_fallback(value, key, item);
}

int64_t rt_value_set_tagged(int64_t value, int64_t key, int64_t item) {
  /*
   * Dynamic nil is the zero word.  It is not a tbuf handle and must fail
   * before the compatibility setter probes storage adjacent to `value`.
   */
  if (value == 0)
    return rt_tag_v(0);
  /*
   * Untyped native calls may carry a typed-buffer handle through the compact
   * native pointer encoding.  Decode only after validating the private tbuf
   * header; arbitrary tagged values must continue through the normal paths.
   */
  if (NY_NATIVE_IS(value)) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    if (rt_header_readable_cached((uintptr_t)decoded - RT_NATIVE_TBUF_HEADER,
                                  RT_NATIVE_TBUF_HEADER)) {
      int64_t *hdr = (int64_t *)((uintptr_t)decoded - RT_NATIVE_TBUF_HEADER);
      if (rt_tbuf_header_valid(hdr))
        value = decoded;
    }
  }
  int64_t heap = rt_heap_object_ptr(value);
  /*
   * This entry takes tagged scalars; the bytes setter takes raw words.
   */
  if (heap && *(int64_t *)((char *)(uintptr_t)heap - 8) == TAG_BYTES)
    return rt_bytes_set_raw(heap, is_int(key) ? rt_untag_v(key) : key,
                            is_int(item) ? rt_untag_v(item) : item);
  /*
   * Native dictionaries also carry the language dict tag.  Dispatch them
   * first: the managed bridge has a different payload layout and silently
   * drops writes when it is selected for a native dict.
   */
  if (ny_native_dict_ptr(value)) {
    int64_t out = is_v_str(key)
                      ? rt_native_dict_set_str_compact(value, key, item)
                      : rt_native_dict_set_native_i64(value, key, item);
    return out;
  }
  if (ny_native_managed_dict_ptr(value)) {
    /*
     * Legacy LLVM emits literal dictionary keys as raw C-string addresses;
     * those addresses are not always recognizable by the tagged-string
     * probe.  A managed heap object is a real Ny key, while a non-tagged,
     * headerless readable pointer is the compatibility C-string case.
     */
    if (rt_native_is_str(key) ||
        (!is_int(key) && !NY_NATIVE_IS(key) && !rt_heap_object_ptr(key)))
      key = ny_native_managed_string_key(key);
    if (key)
      ny_native_managed_dict_set(value, key, item);
    return value;
  }
  /*
   * Generic `any` callers use the tagged scalar ABI for their key/value
   * arguments, while compact tbuf storage is raw.  Normalize only at this
   * concrete container boundary.
   */
  value = rt_tbuf_resolve_handle(value);
  if (rt_header_readable_cached((uintptr_t)value - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)value - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t result =
          rt_tbuf_set_tagged(value, is_int(key) ? rt_untag_v(key) : key, item);
      return result ? result : rt_tag_v(0);
    }
  }
  int64_t result = rt_tbuf_set_i64_raw(value, key, item);
  return result ? result : rt_tag_v(0);
}
int64_t rt_native_dict_set_str_compact(int64_t value, int64_t key,
                                       int64_t item) {
  if (ny_native_dict_ptr(value) && is_v_str(key)) {
    int64_t payload = rt_heap_object_ptr(key);
    if (payload)
      key = payload;
  }
  if (key == 0)
    return ny_native_dict_set_impl(value, key, item, false);
  /*
   * Managed dictionaries are exposed through the dynamic ABI.  Values that
   * arrive from typed/native producers are raw integers and must be boxed at
   * this boundary (notably process file descriptors); preserve bool
   * immediates, which are already canonical dynamic values.  Raw 0 stays
   * untouched: the dynamic ABI reserves it for nil, and a raw-int producer
   * that needs to store an unambiguous scalar 0 must box it before the call.
   *
   * Test the cheap properties of `item` first: the managed-dictionary probe
   * can fall back to a mincore syscall, and most stores need no boxing.
   */
  if (item != 0 && !NY_DYNAMIC_CALLABLE_IS(item) && !is_int(item) &&
      rt_native_is_int(item) && !rt_is_bool_imm(item) &&
      ny_native_managed_dict_ptr(value))
    item = rt_tag_v(item);
  return ny_native_dict_set_impl(value, key, item, true);
}

int64_t rt_dict_set_str_raw(int64_t value, int64_t key, int64_t item) {
  return rt_native_dict_set_str_compact(value, key, item);
}

static void ny_native_dict_copy_entry(int64_t dst, int64_t key, int64_t item,
                                      uint8_t key_is_string) {
  if (ny_native_dict_ptr(dst)) {
    if (key_is_string == 1 && is_v_str(key)) {
      int64_t payload = rt_heap_object_ptr(key);
      if (payload)
        key = payload;
    } else if (key_is_string == 0 && is_int(key) &&
               !rt_is_bool_imm(key) && !is_v_flt(key)) {
      key = rt_untag_v(key);
    }
    ny_native_dict_set_impl(dst, key, item, key_is_string);
    return;
  }
  if (ny_native_managed_dict_ptr(dst)) {
    if (key_is_string == 1 && !is_v_str(key))
      key = ny_native_managed_string_key(key);
    if (key)
      ny_native_managed_dict_set(dst, key, item);
  }
}

int64_t rt_dict_merge_raw(int64_t value, int64_t other_value) {
  ny_native_dict_t *other = ny_native_dict_ptr(other_value);
  if (other && other->slots) {
    const bool native_dst = ny_native_dict_ptr(value) != NULL;
    for (int64_t i = 0; i < other->capacity; ++i) {
      ny_native_dict_slot_t *slot = &other->slots[i];
      if (other->ctrl[i] < 0x80u)
        continue;
      /* Native slots already hold the stored key form (raw integer or
       * string payload): copy it as is. copy_entry decodes tagged keys, and
       * a raw odd integer would read as tagged and be halved (7 -> 3). */
      if (native_dst)
        ny_native_dict_set_impl(value, slot->key, slot->value,
                                slot->key_is_string);
      else
        ny_native_dict_copy_entry(value, slot->key, slot->value,
                                  slot->key_is_string);
    }
    return value;
  }
  int64_t count = 0, cap = 0, table = 0;
  bool tagged = false;
  if (!ny_native_managed_dict_layout(other_value, &count, &cap, &table,
                                     &tagged) ||
      count <= 0 || cap <= 0 || (uint64_t)table < 4096 ||
      !rt_addr_readable_safe((uintptr_t)table, (size_t)cap * 24u))
    return value;
  for (int64_t i = 0; i < cap; ++i) {
    int64_t off = i * 24;
    int64_t state = *(int64_t *)((char *)(uintptr_t)table + off + 16);
    if (tagged && state)
      state = rt_untag_v(state);
    if (state != 1)
      continue;
    int64_t key = *(int64_t *)((char *)(uintptr_t)table + off);
    int64_t item = *(int64_t *)((char *)(uintptr_t)table + off + 8);
    ny_native_dict_copy_entry(value, key, item, is_v_str(key) ? 1 : 0);
  }
  return value;
}

int64_t rt_dict_clone_raw(int64_t value) {
  ny_native_dict_t *src = ny_native_dict_ptr(value);
  if (!src) {
    int64_t count = 0, cap = 0, table = 0;
    bool tagged = false;
    if (!ny_native_managed_dict_layout(value, &count, &cap, &table, &tagged))
      return value;
    int64_t dst_val = rt_dict_new_raw(cap > 0 ? cap : 8);
    if (count <= 0 || cap <= 0 || (uint64_t)table < 4096 ||
        !rt_addr_readable_safe((uintptr_t)table, (size_t)cap * 24u))
      return dst_val;
    for (int64_t i = 0; i < cap; ++i) {
      int64_t off = i * 24;
      int64_t state = *(int64_t *)((char *)(uintptr_t)table + off + 16);
      if (tagged && state)
        state = rt_untag_v(state);
      if (state != 1)
        continue;
      int64_t key = *(int64_t *)((char *)(uintptr_t)table + off);
      int64_t item = *(int64_t *)((char *)(uintptr_t)table + off + 8);
      ny_native_dict_copy_entry(dst_val, key, item, is_v_str(key) ? 1 : 0);
    }
    return dst_val;
  }
  int64_t dst_val = rt_dict_new_raw(src->capacity);
  ny_native_dict_t *dst = ny_native_dict_ptr(dst_val);
  if (!dst || !dst->slots || !src->slots)
    return dst_val;
  memcpy(dst->slots, src->slots,
         (size_t)src->capacity * sizeof(ny_native_dict_slot_t));
  if (dst->ctrl && src->ctrl)
    memcpy(dst->ctrl, src->ctrl, (size_t)src->capacity + 16);
  dst->length = src->length;
  dst->vector_dim = src->vector_dim;
  return dst_val;
}

static int ny_vec_dim_impl(int64_t v) {
  if (!v || is_int(v) || is_v_flt(v))
    return 0;
  int64_t handle =
      NY_NATIVE_IS(v) ? (int64_t)(uintptr_t)NY_NATIVE_DECODE(v) : v;
  ny_native_dict_t *dict = ny_native_dict_ptr(handle);
  if (!dict) {
    handle = rt_untag_v(v);
    dict = ny_native_dict_ptr(handle);
  }
  return dict && dict->vector_dim >= 2 && dict->vector_dim <= 4
             ? (int)dict->vector_dim
             : 0;
}

static double ny_vec_get_coord(int64_t v, const char *coord) {
  int64_t val = rt_dict_get_str_raw(v, (int64_t)(uintptr_t)coord, 0);
  return rt_any_to_f64(val);
}

static int64_t ny_vec_new_from_coords(int dim, double x, double y, double z,
                                      double w) {
  const char *tname = dim == 2 ? "vec2" : (dim == 3 ? "vec3" : "vec4");
  int64_t d = rt_dict_new_raw(8);
  ny_native_dict_t *dict = ny_native_dict_ptr(d);
  if (dict)
    dict->vector_dim = dim;
  rt_native_dict_set_str_compact(d, (int64_t)(uintptr_t)"__type",
                                 (int64_t)(uintptr_t)tname);
  rt_native_dict_set_str_compact(d, (int64_t)(uintptr_t)"x",
                                 rt_flt_box_double(x));
  rt_native_dict_set_str_compact(d, (int64_t)(uintptr_t)"y",
                                 rt_flt_box_double(y));
  if (dim >= 3)
    rt_native_dict_set_str_compact(d, (int64_t)(uintptr_t)"z",
                                   rt_flt_box_double(z));
  if (dim >= 4)
    rt_native_dict_set_str_compact(d, (int64_t)(uintptr_t)"w",
                                   rt_flt_box_double(w));
  return d;
}

double rt_vec_dot_raw(int64_t left, int64_t right) {
  int dim_l = ny_vec_dim_impl(left);
  int dim_r = ny_vec_dim_impl(right);
  int dim = dim_l < dim_r ? dim_l : dim_r;
  if (dim <= 0)
    return 0.0;
  double dot = ny_vec_get_coord(left, "x") * ny_vec_get_coord(right, "x") +
               ny_vec_get_coord(left, "y") * ny_vec_get_coord(right, "y");
  if (dim >= 3)
    dot += ny_vec_get_coord(left, "z") * ny_vec_get_coord(right, "z");
  if (dim >= 4)
    dot += ny_vec_get_coord(left, "w") * ny_vec_get_coord(right, "w");
  return dot;
}

int64_t rt_vec_mul_scalar_raw(int64_t v, double s) {
  int dim = ny_vec_dim_impl(v);
  if (dim <= 0)
    return v;
  double x = ny_vec_get_coord(v, "x") * s;
  double y = ny_vec_get_coord(v, "y") * s;
  double z = dim >= 3 ? ny_vec_get_coord(v, "z") * s : 0.0;
  double w = dim >= 4 ? ny_vec_get_coord(v, "w") * s : 0.0;
  return ny_vec_new_from_coords(dim, x, y, z, w);
}

int64_t rt_vec_div_scalar_raw(int64_t v, double s) {
  int dim = ny_vec_dim_impl(v);
  if (dim <= 0 || s == 0.0)
    return v;
  double inv = 1.0 / s;
  double x = ny_vec_get_coord(v, "x") * inv;
  double y = ny_vec_get_coord(v, "y") * inv;
  double z = dim >= 3 ? ny_vec_get_coord(v, "z") * inv : 0.0;
  double w = dim >= 4 ? ny_vec_get_coord(v, "w") * inv : 0.0;
  return ny_vec_new_from_coords(dim, x, y, z, w);
}

int64_t rt_vec_add_raw(int64_t left, int64_t right) {
  int dim_l = ny_vec_dim_impl(left);
  int dim_r = ny_vec_dim_impl(right);
  int dim = dim_l > dim_r ? dim_l : dim_r;
  if (dim <= 0)
    return left;
  double x = ny_vec_get_coord(left, "x") + ny_vec_get_coord(right, "x");
  double y = ny_vec_get_coord(left, "y") + ny_vec_get_coord(right, "y");
  double z = dim >= 3
                 ? ny_vec_get_coord(left, "z") + ny_vec_get_coord(right, "z")
                 : 0.0;
  double w = dim >= 4
                 ? ny_vec_get_coord(left, "w") + ny_vec_get_coord(right, "w")
                 : 0.0;
  return ny_vec_new_from_coords(dim, x, y, z, w);
}

int64_t rt_vec_sub_raw(int64_t left, int64_t right) {
  int dim_l = ny_vec_dim_impl(left);
  int dim_r = ny_vec_dim_impl(right);
  int dim = dim_l > dim_r ? dim_l : dim_r;
  if (dim <= 0)
    return left;
  double x = ny_vec_get_coord(left, "x") - ny_vec_get_coord(right, "x");
  double y = ny_vec_get_coord(left, "y") - ny_vec_get_coord(right, "y");
  double z = dim >= 3
                 ? ny_vec_get_coord(left, "z") - ny_vec_get_coord(right, "z")
                 : 0.0;
  double w = dim >= 4
                 ? ny_vec_get_coord(left, "w") - ny_vec_get_coord(right, "w")
                 : 0.0;
  return ny_vec_new_from_coords(dim, x, y, z, w);
}

int64_t rt_vec_div_component_raw(int64_t left, int64_t right) {
  int dim_l = ny_vec_dim_impl(left);
  int dim_r = ny_vec_dim_impl(right);
  int dim = dim_l > dim_r ? dim_l : dim_r;
  if (dim <= 0)
    return left;
  double rx = ny_vec_get_coord(right, "x");
  double ry = ny_vec_get_coord(right, "y");
  double rz = ny_vec_get_coord(right, "z");
  double rw = ny_vec_get_coord(right, "w");
  double x = rx != 0.0 ? ny_vec_get_coord(left, "x") / rx : 0.0;
  double y = ry != 0.0 ? ny_vec_get_coord(left, "y") / ry : 0.0;
  double z = dim >= 3 && rz != 0.0 ? ny_vec_get_coord(left, "z") / rz : 0.0;
  double w = dim >= 4 && rw != 0.0 ? ny_vec_get_coord(left, "w") / rw : 0.0;
  return ny_vec_new_from_coords(dim, x, y, z, w);
}

/*
 * Ordered comparison of two dynamic values (an untyped list element on at
 * least one side): integers compare as integers, any float compares both
 * sides as doubles (NaN orders false), BigInts by value, and everything else
 * keeps the integer decode the compiler used before these helpers. Raw 0/1;
 * `>` and `>=` call these with the operands swapped.
 */
static int rt_any_order_kind(int64_t left, int64_t right) {
  if (is_int(left) && is_int(right))
    return 0;
  if ((!is_int(left) && rt_value_tag(left) == TAG_FLOAT) ||
      (!is_int(right) && rt_value_tag(right) == TAG_FLOAT))
    return 1;
  if ((!is_int(left) && rt_value_tag(left) == TAG_BIGINT) ||
      (!is_int(right) && rt_value_tag(right) == TAG_BIGINT))
    return 2;
  return 3;
}

int64_t rt_any_lt(int64_t left, int64_t right) {
  switch (rt_any_order_kind(left, right)) {
  case 0:
    return rt_untag_v(left) < rt_untag_v(right);
  case 1:
    return rt_any_to_f64(left) < rt_any_to_f64(right);
  case 2:
    return rt_bigint_cmp_raw(rt_bigint_operand(left),
                             rt_bigint_operand(right)) < 0;
  default:
    return rt_any_to_i64(left) < rt_any_to_i64(right);
  }
}

int64_t rt_any_le(int64_t left, int64_t right) {
  switch (rt_any_order_kind(left, right)) {
  case 0:
    return rt_untag_v(left) <= rt_untag_v(right);
  case 1:
    return rt_any_to_f64(left) <= rt_any_to_f64(right);
  case 2:
    return rt_bigint_cmp_raw(rt_bigint_operand(left),
                             rt_bigint_operand(right)) <= 0;
  default:
    return rt_any_to_i64(left) <= rt_any_to_i64(right);
  }
}

int64_t rt_any_sub(int64_t left, int64_t right) {
  if (is_int(left) && is_int(right)) {
    int64_t difference = 0;
    if (!__builtin_sub_overflow(rt_untag_v(left), rt_untag_v(right),
                                &difference) &&
        ny_small_int_fits_i64(difference))
      return rt_tag_v(difference);
  }
  if (!is_int(left) && rt_value_tag(left) == TAG_FLOAT)
    return rt_flt_box_double(rt_any_to_f64(left) - rt_any_to_f64(right));
  if (!is_int(right) && rt_value_tag(right) == TAG_FLOAT)
    return rt_flt_box_double(rt_any_to_f64(left) - rt_any_to_f64(right));
  if (rt_value_tag(left) == TAG_BIGINT || rt_value_tag(right) == TAG_BIGINT)
    return rt_bigint_sub(rt_bigint_operand(left), rt_bigint_operand(right));
  return rt_sub(left, right);
}

int64_t rt_any_mul(int64_t left, int64_t right) {
  if (is_int(left) && is_int(right)) {
    int64_t product = 0;
    if (!__builtin_mul_overflow(rt_untag_v(left), rt_untag_v(right),
                                &product) &&
        ny_small_int_fits_i64(product))
      return rt_tag_v(product);
  }
  if (!is_int(left) && rt_value_tag(left) == TAG_FLOAT)
    return rt_flt_box_double(rt_any_to_f64(left) * rt_any_to_f64(right));
  if (!is_int(right) && rt_value_tag(right) == TAG_FLOAT)
    return rt_flt_box_double(rt_any_to_f64(left) * rt_any_to_f64(right));
  if (rt_value_tag(left) == TAG_BIGINT || rt_value_tag(right) == TAG_BIGINT)
    return rt_bigint_mul(rt_bigint_operand(left), rt_bigint_operand(right));
  int dim_l = ny_vec_dim_impl(left);
  int dim_r = ny_vec_dim_impl(right);
  if (dim_l > 0 && dim_r > 0) {
    double dot = rt_vec_dot_raw(left, right);
    return rt_flt_box_double(dot);
  }
  if (dim_l > 0) {
    double s = rt_any_to_f64(right);
    return rt_vec_mul_scalar_raw(left, s);
  }
  if (dim_r > 0) {
    double s = rt_any_to_f64(left);
    return rt_vec_mul_scalar_raw(right, s);
  }
  if (is_int(left) && is_int(right)) {
    int64_t l = rt_untag_v(left);
    int64_t r = rt_untag_v(right);
    int64_t prod = 0;
    if (!__builtin_mul_overflow(l, r, &prod) && ny_small_int_fits_i64(prod))
      return rt_tag_v(prod);
    return rt_bigint_mul(left, right);
  }
  return 0;
}

int64_t rt_any_div(int64_t left, int64_t right) {
  if (!is_int(left) && rt_value_tag(left) == TAG_FLOAT)
    return rt_flt_box_double(rt_any_to_f64(left) / rt_any_to_f64(right));
  if (!is_int(right) && rt_value_tag(right) == TAG_FLOAT)
    return rt_flt_box_double(rt_any_to_f64(left) / rt_any_to_f64(right));
  if (rt_value_tag(left) == TAG_BIGINT || rt_value_tag(right) == TAG_BIGINT)
    return rt_bigint_div(rt_bigint_operand(left), rt_bigint_operand(right));
  int dim_l = ny_vec_dim_impl(left);
  int dim_r = ny_vec_dim_impl(right);
  if (dim_l > 0 && dim_r > 0)
    return rt_vec_div_component_raw(left, right);
  if (dim_l > 0) {
    double s = rt_any_to_f64(right);
    return rt_vec_div_scalar_raw(left, s);
  }
  if (is_int(left) && is_int(right)) {
    int64_t r = rt_untag_v(right);
    if (r == 0) {
      rt_fail(rt_alloc_string("err.div_zero"),
              rt_alloc_string("division by zero"));
      return 0;
    }
    return rt_tag_v(rt_untag_v(left) / r);
  }
  return 0;
}

int64_t rt_any_mod(int64_t left, int64_t right) {
  if (rt_value_tag(left) == TAG_BIGINT || rt_value_tag(right) == TAG_BIGINT)
    return rt_bigint_mod(rt_bigint_operand(left), rt_bigint_operand(right));
  if (is_int(left) && is_int(right)) {
    int64_t r = rt_untag_v(right);
    if (r == 0) {
      rt_fail(rt_alloc_string("err.div_zero"),
              rt_alloc_string("modulo by zero"));
      return 0;
    }
    return rt_tag_v(rt_untag_v(left) % r);
  }
  /*
   * A float on either side (an untyped list element reaches here from
   * `xs[i] % y`) uses the same remainder as the typed f64 operator.
   */
  if ((!is_int(left) && rt_value_tag(left) == TAG_FLOAT) ||
      (!is_int(right) && rt_value_tag(right) == TAG_FLOAT))
    return rt_flt_box_double(
        rt_fmod_f64(rt_any_to_f64(left), rt_any_to_f64(right)));
  return 0;
}

/*
 * The native representation keeps sequence values as raw magic-tbuf handles,
 * while any-return boundaries may box the same data as a legacy heap
 * TAG_LIST/TAG_TUPLE object (elements at +16, tagged length at +0).  The two
 * forms compare element-wise so an `any` list equals the identical raw list
 * (and vice versa), mirroring the cross-form string handling above.  Returns
 * -2 when either operand is not a recognizable sequence form.
 */
static int64_t rt_legacy_seq_count(int64_t v) {
  if (!is_ptr(v) || !is_heap_ptr(v))
    return -1;
  int64_t tag = *(int64_t *)((char *)(uintptr_t)v - 8);
  if (tag != TAG_LIST && tag != TAG_TUPLE)
    return -1;
  int64_t len_v = *(int64_t *)((char *)(uintptr_t)v + 0);
  int64_t n = is_int(len_v) ? (len_v >> 1) : len_v;
  return n >= 0 ? n : -1;
}

rt_tbuf_error_t rt_tbuf_check(int64_t v, const int64_t **header_out) {
  if (header_out)
    *header_out = NULL;
  /*
   * Encoded native values are decoded only when the resulting handle has
   * allocator provenance; no memory contents participate in that decision.
   */
  bool decoded_verified = false;
  if (NY_NATIVE_IS(v)) {
    uintptr_t decoded = (uintptr_t)NY_NATIVE_DECODE(v);
    if (decoded != 0 && rt_tbuf_registered_handle(decoded)) {
      v = (int64_t)decoded;
      decoded_verified = true;
    }
  }
  if (v < 4096 || ((uintptr_t)v & 7u) != 0)
    return RT_TBUF_INVALID_HANDLE;
  uintptr_t fast_data = (uintptr_t)v;
  int fast_state = decoded_verified ? 1 : rt_tbuf_probe_cache(fast_data);
  if (fast_state == 0)
    return RT_TBUF_INVALID_HANDLE;
  if (fast_state == 1) {
    const int64_t *fast_hdr =
        (const int64_t *)(fast_data - RT_NATIVE_TBUF_HEADER);
    if (fast_hdr[0] == NY_NATIVE_TBUF_MAGIC) {
      if (fast_hdr[1] < 0 || fast_hdr[2] <= 0 ||
          rt_tbuf_capacity_word(fast_hdr[3]) < fast_hdr[1])
        return RT_TBUF_CORRUPT_HEADER;
      if (header_out)
        *header_out = fast_hdr;
      return RT_TBUF_OK;
    }
  }
  /*
   * Aliases may survive many capacity doublings when callers retain an old
   * list handle.  The maximum legal capacity is bounded by PTRDIFF_MAX, so
   * sixty-four forwarding hops covers every representable growth sequence
   * while still rejecting cycles and corrupted chains.
   */
  int64_t *first_forward = NULL;
  bool fast_miss = fast_state < 0;
  bool v_verified = (fast_state == 1);
  for (unsigned depth = 0; depth < 64; ++depth) {
    /*
     * Registration is the allocation-provenance check: only runtime-created
     * tbuf payloads are registered, and release removes that entry before
     * freeing the allocation. Re-probing the mapped pages here used mincore
     * on every list append and dominated dynamic-list workloads. Keep the
     * sanitizer poison check in instrumented builds, where allocator
     * redzones need separate validation.
     */
    if (!v_verified) {
      if (fast_miss) {
        fast_miss = false;
        if (!rt_tbuf_registered_handle_slow((uintptr_t)v))
          return RT_TBUF_INVALID_HANDLE;
      } else if (!rt_tbuf_registered_handle((uintptr_t)v)) {
        return RT_TBUF_INVALID_HANDLE;
      }
    }
    v_verified = false;
    uintptr_t header_addr = (uintptr_t)v - RT_NATIVE_TBUF_HEADER;
#if NY_WITH_ASAN
    if (__asan_region_is_poisoned((void *)header_addr, RT_NATIVE_TBUF_HEADER))
      return RT_TBUF_INVALID_HANDLE;
#endif
    int64_t *hdr = (int64_t *)header_addr;
    uint64_t magic = (uint64_t)hdr[0];
    if (magic == NY_NATIVE_TBUF_FORWARD_MAGIC) {
      int64_t next = hdr[1];
      if (next < 4096 || next == v ||
          !rt_tbuf_registered_handle((uintptr_t)next))
        return RT_TBUF_CORRUPT_HEADER;
      if (!first_forward)
        first_forward = hdr;
      v = next;
      v_verified = true;
      continue;
    }
    if (magic != NY_NATIVE_TBUF_MAGIC)
      return RT_TBUF_INVALID_HANDLE;
    if (hdr[1] < 0 || hdr[2] <= 0 || rt_tbuf_capacity_word(hdr[3]) < hdr[1])
      return RT_TBUF_CORRUPT_HEADER;
    /*
     * A list that is replaced again and again leaves a chain of forwarding
     * headers behind the handle an alias kept. Point that handle straight at
     * the current storage: the walk stays one hop, and the links in between
     * stop being reachable through it.
     */
    if (depth > 1 && first_forward)
      first_forward[1] = v;
    if (header_out)
      *header_out = hdr;
    return RT_TBUF_OK;
  }
  return RT_TBUF_CORRUPT_HEADER;
}
int64_t rt_tbuf_direct_elem8_ptr_raw(int64_t buffer) {
  /*
   * The compiler uses this accessor in the proven elem-8 indexing path.  A
   * current handle-cache entry establishes allocator provenance for the
   * canonical payload, so validate its compact header directly instead of
   * running the general forwarding/registry walk on every array access.
   */
  uintptr_t data_addr = (uintptr_t)buffer;
  if (data_addr > RT_NATIVE_TBUF_HEADER &&
      rt_tbuf_cached_handle_fast(data_addr)) {
    const int64_t *fast_header =
        (const int64_t *)(data_addr - RT_NATIVE_TBUF_HEADER);
    bool readable = true;
#if NY_WITH_ASAN
    readable = !__asan_region_is_poisoned((void *)fast_header, RT_NATIVE_TBUF_HEADER);
#endif
    if (readable && (uint64_t)fast_header[0] == NY_NATIVE_TBUF_MAGIC &&
        fast_header[1] >= 0 && fast_header[2] == 8 &&
        rt_tbuf_capacity_word(fast_header[3]) >= fast_header[1]) {
      return buffer;
    }
  }
  const int64_t *header = NULL;
  if (rt_tbuf_check_fast_lookup(buffer, &header) != RT_TBUF_OK || header[2] != 8)
    return 0;
  uintptr_t data = (uintptr_t)header + RT_NATIVE_TBUF_HEADER;
  /*
   * Direct loads are valid only for the canonical payload pointer. A native
   * transport word or a stale forwarding pointer must use the checked read
   * accessor instead.
   */
  if ((uintptr_t)buffer != data)
    return 0;
  return (int64_t)data;
}

static bool rt_tbuf_header_valid(const int64_t *header) {
  uintptr_t address = (uintptr_t)header;
  if (!header || address > UINTPTR_MAX - RT_NATIVE_TBUF_HEADER)
    return false;
  const int64_t *checked = NULL;
  return rt_tbuf_check_fast_lookup((int64_t)(address + RT_NATIVE_TBUF_HEADER), &checked) ==
             RT_TBUF_OK &&
         checked == header;
}

int64_t rt_magic_tbuf_elem_size(int64_t v) {
  const int64_t *header = NULL;
  return rt_tbuf_check_fast_lookup(v, &header) == RT_TBUF_OK ? header[2] : -1;
}

static int64_t rt_seq_value_eq(int64_t left, int64_t right) {
  int64_t lelem = rt_magic_tbuf_elem_size(left);
  int64_t relem = rt_magic_tbuf_elem_size(right);
  bool left_magic = lelem > 0;
  bool right_magic = relem > 0;
  int64_t lcount =
      left_magic ? *((int64_t *)((uintptr_t)left - RT_NATIVE_TBUF_HEADER) + 1)
                 : rt_legacy_seq_count(left);
  int64_t rcount =
      right_magic ? *((int64_t *)((uintptr_t)right - RT_NATIVE_TBUF_HEADER) + 1)
                  : rt_legacy_seq_count(right);
  if (lcount < 0 || rcount < 0)
    return -2;
  if (lcount != rcount)
    return NY_IMM_FALSE;
  for (int64_t i = 0; i < lcount; ++i) {
    int64_t vl = 0, vr = 0;
    int64_t tag_l = 0, tag_r = 0;
    if (left_magic) {
      unsigned char *d = (unsigned char *)(uintptr_t)left;
      size_t w = (size_t)lelem < sizeof(vl) ? (size_t)lelem : sizeof(vl);
      memcpy(&vl, d + (size_t)i * (size_t)lelem, w);
      if (lelem >= 24) {
        memcpy(&tag_l, d + (size_t)i * 24u + 16u, sizeof(tag_l));
        if (tag_l == TAG_FLOAT && !is_v_flt(vl))
          vl = rt_flt_box_val(vl);
      }
    } else {
      vl = *(int64_t *)((char *)(uintptr_t)left + 16 + (size_t)i * 8);
    }
    if (right_magic) {
      unsigned char *d = (unsigned char *)(uintptr_t)right;
      size_t w = (size_t)relem < sizeof(vr) ? (size_t)relem : sizeof(vr);
      memcpy(&vr, d + (size_t)i * (size_t)relem, w);
      if (relem >= 24) {
        memcpy(&tag_r, d + (size_t)i * 24u + 16u, sizeof(tag_r));
        if (tag_r == TAG_FLOAT && !is_v_flt(vr))
          vr = rt_flt_box_val(vr);
      }
    } else {
      vr = *(int64_t *)((char *)(uintptr_t)right + 16 + (size_t)i * 8);
    }
    bool l_str = tag_l == TAG_STR || tag_l == TAG_STR_CONST || tag_l == 121 ||
                 is_v_str(vl);
    bool r_str = tag_r == TAG_STR || tag_r == TAG_STR_CONST || tag_r == 121 ||
                 is_v_str(vr);
    if (l_str && r_str) {
      if (!rt_cstr_eq(vl, vr))
        return NY_IMM_FALSE;
      continue;
    }
    if (rt_any_eq(vl, vr) != NY_IMM_TRUE)
      return NY_IMM_FALSE;
  }
  return NY_IMM_TRUE;
}

int64_t rt_any_eq(int64_t left, int64_t right) {
  if (left == right)
    return NY_IMM_TRUE;
  if (!left || !right)
    return NY_IMM_FALSE;
  /*
   * Structural equality must compare the payloads of compact native handles,
   * not their tagged pointer spellings.
   */
  if (NY_NATIVE_IS(left) && NY_NATIVE_DECODE(left) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(left);
    if (rt_tbuf_check_fast_lookup(decoded, NULL) == RT_TBUF_OK)
      left = decoded;
  }
  if (NY_NATIVE_IS(right) && NY_NATIVE_DECODE(right) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(right);
    if (rt_tbuf_check_fast_lookup(decoded, NULL) == RT_TBUF_OK)
      right = decoded;
  }
  if (rt_value_tag(left) == TAG_BIGINT || rt_value_tag(right) == TAG_BIGINT)
    return rt_bigint_cmp_raw(rt_bigint_operand(left),
                             rt_bigint_operand(right)) == 0
               ? NY_IMM_TRUE
               : NY_IMM_FALSE;
  /*
   * Magic tbuf handles are raw, aligned addresses.  In particular they are
   * even, so the scalar predicate below can mistake them for native integers
   * before the generic pointer/sequence path gets a chance to inspect them.
   * Give container identity structural semantics first.
   */
  int64_t left_tbuf_elem = rt_magic_tbuf_elem_size(left);
  int64_t right_tbuf_elem = rt_magic_tbuf_elem_size(right);
  if (left_tbuf_elem > 0 && right_tbuf_elem > 0)
    return rt_tbuf_eq_raw(left, right);
  /*
   * Dynamic equality recognizes only explicitly represented Ny strings.
   * Typed C-string operands use rt_cstr_eq directly at their call edge.
   */
  bool left_string = is_v_str(left);
  bool right_string = is_v_str(right);
  if (left_string && right_string) {
    return rt_cstr_eq(left, right) ? NY_IMM_TRUE : NY_IMM_FALSE;
  }
  if (is_v_flt(left) || is_v_flt(right)) {
    if (!is_v_flt(left) || !is_v_flt(right))
      return NY_IMM_FALSE;
    return rt_flt_unbox_double(left) == rt_flt_unbox_double(right)
               ? NY_IMM_TRUE
               : NY_IMM_FALSE;
  }
  if (rt_native_is_int(left) && rt_native_is_int(right)) {
    int64_t l = is_int(left) ? rt_untag_v(left) : left;
    int64_t r = is_int(right) ? rt_untag_v(right) : right;
    if (l == r)
      return NY_IMM_TRUE;
    /*
     * Native scalar returns can cross an `any` comparison without a boxing
     * instruction.  When one operand is raw and the other is tagged, compare
     * the raw spelling against the other's decoded payload as a compatibility
     * bridge; preserve ordinary tagged-vs-tagged inequality.
     */
    if ((!is_int(left) && is_int(right) && left == r) ||
        (is_int(left) && !is_int(right) && right == l))
      return NY_IMM_TRUE;
    return NY_IMM_FALSE;
  }
  /*
   * A range is a sequence value, not its backing object.  Native lowering
   * materializes ranges for iteration, so equality must use the same value
   * semantics as the interpreter when the other operand is a list/buffer.
   * Heap ranges use the ordinary object tag; rt_value_tag is deliberately
   * conservative for dynamic native values and can return zero here.
   */
  if (rt_sequence_tag(left) == TAG_RANGE) {
    int64_t values = rt_range_values_raw(left);
    return rt_any_eq(values, right);
  }
  if (rt_sequence_tag(right) == TAG_RANGE) {
    int64_t values = rt_range_values_raw(right);
    return rt_any_eq(left, values);
  }
  if ((uintptr_t)left >= 4096 && (uintptr_t)right >= 4096) {
    uintptr_t hdr_addr_l = (uintptr_t)left - RT_NATIVE_TBUF_HEADER;
    uintptr_t hdr_addr_r = (uintptr_t)right - RT_NATIVE_TBUF_HEADER;
    bool readable_l =
        rt_header_readable_cached(hdr_addr_l, RT_NATIVE_TBUF_HEADER);
    bool readable_r =
        rt_header_readable_cached(hdr_addr_r, RT_NATIVE_TBUF_HEADER);
    int64_t *hdr_l = readable_l ? (int64_t *)hdr_addr_l : NULL;
    int64_t *hdr_r = readable_r ? (int64_t *)hdr_addr_r : NULL;
    if (readable_l && readable_r && rt_tbuf_header_valid(hdr_l) &&
        rt_tbuf_header_valid(hdr_r))
      return rt_tbuf_eq_raw(left, right);
    ny_native_dict_t *dict_l = ny_native_dict_ptr(left);
    ny_native_dict_t *dict_r = ny_native_dict_ptr(right);
    if (dict_l && dict_r) {
      if (dict_l->length != dict_r->length)
        return NY_IMM_FALSE;
      for (int64_t i = 0; i < dict_l->capacity; ++i) {
        if (dict_l->ctrl[i] >= 0x80u) {
          bool found = false;
          ny_native_dict_slot_t *s_r =
              ny_native_dict_find(dict_r, dict_l->slots[i].key,
                                  dict_l->slots[i].key_is_string, &found, NULL);
          if (!found || !s_r ||
              rt_any_eq(dict_l->slots[i].value, s_r->value) != NY_IMM_TRUE)
            return NY_IMM_FALSE;
        }
      }
      return NY_IMM_TRUE;
    }
    /*
     * A boxed any list (legacy TAG_LIST/TAG_TUPLE) can be compared with a raw
     * native tbuf (or another boxed list) built from identical data; neither
     * operand is a magic tbuf here, so fall back to the cross-form sequence
     * comparison.  `-2` means no side is a recognizable sequence form, in
     * which case the comparison is not a list comparison.
     */
    int64_t seq_eq = rt_seq_value_eq(left, right);
    if (seq_eq != -2)
      return seq_eq;
  }
  return NY_IMM_FALSE;
}

static int64_t ny_native_dict_has_impl(int64_t value, int64_t key,
                                       uint8_t key_is_string) {
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (!dict && ny_native_managed_dict_ptr(value)) {
    if (key_is_string == 1)
      key = ny_native_managed_string_key(key);
    if (!key)
      return 0;
    return ny_native_managed_dict_has(value, key) ? 1 : 0;
  }
  if (dict && key_is_string == 0) {
    bool found = false;
    (void)ny_native_dict_find(dict, key, false, &found, NULL);
    if (!found && is_int(key)) {
      int64_t decoded = rt_untag_v(key);
      (void)ny_native_dict_find(dict, decoded, false, &found, NULL);
    }
    return found ? 1 : 0;
  }
  bool found = false;
  (void)ny_native_dict_find(dict, key, key_is_string, &found, NULL);
  return found ? 1 : 0;
}
int64_t rt_dict_has_raw(int64_t value, int64_t key) {
  /*
   * This is the generic dictionary `has` bridge selected for both raw
   * integer and dynamic keys.  The frontend can route `d.contains("x")`
   * here after method lowering, even though the source-level key is a
   * tagged string.  Keep the integer fast path, but classify string objects
   * before normalizing integer representations so lookup uses the same hash
   * domain as insertion and `get`.
   */
  if (!ny_native_dict_ptr(value)) {
    int64_t raw_value = rt_any_to_i64(value);
    if (ny_native_dict_ptr(raw_value) || ny_native_managed_dict_ptr(raw_value))
      value = raw_value;
  }
  uint8_t key_is_string =
      key == NY_IMM_NIL ? 2
                        : (is_v_str(key) ? 1 : 0);
  if (key_is_string == 1 && ny_native_dict_ptr(value)) {
    int64_t key_heap =
        (is_int(key) && !NY_NATIVE_IS(key)) ? 0 : rt_heap_object_ptr(key);
    if (key_heap && is_v_str_managed(key_heap))
      key = key_heap;
  }
  if (key_is_string == 0 && !ny_native_dict_ptr(value) &&
      ny_native_managed_dict_ptr(value)) {
    /*
     * Lowered integer keys may already cross this bridge in tagged form
     * (for example a literal key passed to dict_exists). Probe that exact
     * representation first, then accept a raw scalar key for C callers.
     */
    if (ny_native_managed_dict_has(value, key))
      return 1;
    if (is_int(key)) {
      int64_t decoded = rt_untag_v(key);
      if (ny_native_managed_dict_has(value, decoded))
        return 1;
      key = ny_native_managed_i64_key(decoded);
    } else {
      key = ny_native_managed_i64_key(key);
    }
  }
  return ny_native_dict_has_impl(value, key, key_is_string);
}
int64_t rt_dict_has_str_raw(int64_t value, int64_t key) {
  /*
   * Match the normalization used by rt_dict_get_str_raw and string-key
   * insertion.  A tagged Ny string and a raw C-string literal can refer to
   * the same logical key, but hashing the tagged object pointer as bytes
   * probes a different bucket and incorrectly reports the key absent.
   */
  uint8_t key_is_string = 0;
  key = ny_native_dict_bridge_key(value, key, NY_DICT_KEY_RAW_CSTR,
                                  &key_is_string);
  return ny_native_dict_has_impl(value, key, key_is_string);
}

int64_t rt_dict_len_raw(int64_t value) {
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (dict)
    return dict->length;
  if (ny_native_managed_dict_ptr(value)) {
    int64_t count = *(int64_t *)(uintptr_t)value;
    int64_t capacity = *(int64_t *)((uintptr_t)value + 8);
    if (is_int(capacity))
      return is_int(count) ? rt_untag_v(count) : count;
    return count;
  }
  return 0;
}

int64_t rt_set_len_raw(int64_t value) {
  if (!rt_set_layout(value))
    return 0;
  return *(int64_t *)(uintptr_t)value;
}

/*
 * Length of a native dictionary. The standard vector type names override the
 * key count; anything else reports its SwissTable count.
 */
static int64_t rt_len_native_dict(int64_t value) {
  int64_t vector_type =
      rt_dict_get_str_raw(value, (int64_t)(uintptr_t)"__type", 0);
  if (vector_type) {
    if (rt_cstr_eq(vector_type, (int64_t)(uintptr_t)"vec2") ||
        rt_cstr_eq(vector_type, (int64_t)(uintptr_t)"Vector2"))
      return 2;
    if (rt_cstr_eq(vector_type, (int64_t)(uintptr_t)"vec3") ||
        rt_cstr_eq(vector_type, (int64_t)(uintptr_t)"Vector3"))
      return 3;
    if (rt_cstr_eq(vector_type, (int64_t)(uintptr_t)"vec4") ||
        rt_cstr_eq(vector_type, (int64_t)(uintptr_t)"Vector4"))
      return 4;
  }
  return rt_dict_len_raw(value);
}

static inline bool rt_len_fast_disabled(void) {
  static _Atomic int disabled = -1;
  int v = atomic_load_explicit(&disabled, memory_order_relaxed);
  if (__builtin_expect(v >= 0, 1))
    return v != 0;
  const char *e = getenv("NYTRIX_NO_LEN_FAST");
  int dis = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
  atomic_store_explicit(&disabled, dis, memory_order_relaxed);
  return dis != 0;
}

static inline int64_t rt_len_managed_value(int64_t managed) {
  int64_t tag = *(int64_t *)((char *)(uintptr_t)managed - 8);
  switch (tag) {
  case TAG_LIST:
  case TAG_TUPLE:
  case TAG_DICT: {
    int64_t count = *(int64_t *)(uintptr_t)managed;
    return is_int(count) ? rt_untag_v(count) : count;
  }
  case TAG_BYTES:
    if (!rt_len_fast_disabled()) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)managed - 16);
      return is_int(len_v) ? (len_v >> 1) : len_v;
    }
    break;
  case TAG_STR:
  case TAG_STR_CONST:
    if (!rt_len_fast_disabled()) {
      int64_t tagged_len = 0;
      memcpy(&tagged_len, (const void *)((uintptr_t)managed - 16),
             sizeof(tagged_len));
      return is_int(tagged_len) ? (tagged_len >> 1) : 0;
    }
    break;
  case TAG_RANGE:
    if (!rt_len_fast_disabled()) {
      int64_t rstart = *(int64_t *)((char *)(uintptr_t)managed + 0);
      int64_t stop = *(int64_t *)((char *)(uintptr_t)managed + 8);
      int64_t step = *(int64_t *)((char *)(uintptr_t)managed + 16);
      if (step == 0)
        return 0;
      if (step > 0)
        return stop <= rstart ? 0 : (stop - rstart + step - 1) / step;
      return stop >= rstart ? 0 : (rstart - stop - step - 1) / (-step);
    }
    break;
  case TAG_SET:
    /*
     * Set counts are stored raw (see rt_set_len_raw); an odd count such as 1
     * must not be mistaken for a tagged integer and untagged to 0.
     */
    return *(int64_t *)(uintptr_t)managed;
  default:
    return 0;
  }
  return -1;
}

int64_t rt_len(int64_t value) {
  if (!value)
    return 0;
  int64_t managed = rt_heap_object_ptr(value);
  if (managed) {
    int64_t fast = rt_len_managed_value(managed);
    if (fast >= 0)
      return fast;
    int64_t str_len = rt_tagged_str_len_known(value, managed);
    if (str_len >= 0)
      return str_len;
  } else {
    const int64_t *tbuf_hdr = NULL;
    if (rt_tbuf_check_fast_lookup(value, &tbuf_hdr) == RT_TBUF_OK && tbuf_hdr)
      return tbuf_hdr[1];
    int64_t str_len = rt_tagged_str_len_known(value, 0);
    if (str_len >= 0)
      return str_len;
    if (ny_native_dict_ptr(value) != NULL)
      return rt_len_native_dict(value);
  }
  int vector_dim = ny_vec_dim_impl(value);
  if (vector_dim)
    return vector_dim;
  if (managed && ny_native_dict_ptr(value) != NULL)
    return rt_len_native_dict(value);
  if (ny_native_managed_dict_ptr(value)) {
    int64_t count = *(int64_t *)(uintptr_t)value;
    return is_int(count) ? rt_untag_v(count) : count;
  }
  return rt_dict_len_raw(value);
}

int64_t rt_len_strict(int64_t value) {
  if (value == 0)
    return 0;
  int64_t managed = rt_heap_object_ptr(value);
  if (managed) {
    int64_t fast = rt_len_managed_value(managed);
    if (fast >= 0)
      return fast;
    return rt_len(value);
  }
  const int64_t *tbuf_hdr = NULL;
  if (rt_tbuf_check_fast_lookup(value, &tbuf_hdr) == RT_TBUF_OK && tbuf_hdr)
    return tbuf_hdr[1];
  if (ny_native_dict_ptr(value))
    return rt_len(value);
  if (rt_set_layout(value))
    return rt_len(value);
  if (ny_native_managed_dict_ptr(value)) {
    int64_t count = *(int64_t *)(uintptr_t)value;
    return is_int(count) ? rt_untag_v(count) : count;
  }
  if (is_int(value) && !is_v_str(value)) {
    rt_fail(rt_alloc_string("err.type"),
            rt_alloc_string("len expects a sequence, got int"));
    return 0;
  }
  return rt_len(value);
}

int64_t rt_sequence_len_safe(int64_t value) {
  if (!value || is_int(value) || is_v_flt(value))
    return 0;
  /*
   * Any-call metadata must see the canonical sequence length after growth.
   * Retained aliases point at forwarding headers, so reading their old
   * header (or treating the alias as an unknown sequence) reports stale
   * bounds to the dynamic callback ABI.
   */
  const int64_t *tbuf_header = NULL;
  if (rt_tbuf_check_fast_lookup(value, &tbuf_header) == RT_TBUF_OK)
    return tbuf_header[1];
  if (ny_native_dict_ptr(value) != NULL) {
    return rt_len(value);
  }
  int64_t heap = rt_heap_object_ptr(value);
  if (heap) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)heap - 8);
    if (tag == TAG_BYTES || tag == TAG_RANGE || tag == TAG_DICT ||
        tag == TAG_SET || tag == TAG_STR || tag == TAG_STR_CONST ||
        tag == TAG_LIST || tag == TAG_TUPLE) {
      return rt_len(value);
    }
    if ((value & 1) && rt_addr_readable_safe((uintptr_t)value, 1))
      return (int64_t)strlen((const char *)(uintptr_t)value);
  }
  if (rt_native_is_str(value))
    return (int64_t)strlen((const char *)(uintptr_t)value);
  return 0;
}

int64_t rt_sequence_len_raw(int64_t value) {
  if (is_int(value)) {
    rt_fail(rt_alloc_string("err.runtime"),
            rt_alloc_string("len expects sequence or collection, got int"));
    return 0;
  }
  if (!value) {
    rt_fail(rt_alloc_string("err.runtime"),
            rt_alloc_string("len expects sequence or collection, got nil"));
    return 0;
  }
  /*
   * Empty typed buffers have a valid zero length.  The generic safe-length
   * path uses zero for both "empty" and "not a sequence", so check the
   * authoritative typed-buffer header before interpreting that result.
   */
  const int64_t *tbuf_header = NULL;
  if (rt_tbuf_check_fast_lookup(value, &tbuf_header) == RT_TBUF_OK)
    return tbuf_header[1];
  /*
   * Sets are collection values with a count/capacity header rather than a
   * sequence buffer.  Dynamic `.len` must expose that count instead of
   * falling through to the zero-length dictionary/string compatibility path.
   */
  if (rt_set_layout(value)) {
    int64_t count = *(int64_t *)((uintptr_t)value);
    return count;
  }
  int64_t len = rt_sequence_len_safe(value);
  if (len > 0)
    return len;
  if (rt_header_readable_cached((uintptr_t)value - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)value - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr))
      return hdr[1];
  }
  if (ny_native_dict_ptr(value) != NULL || rt_native_is_str(value))
    return 0;
  rt_fail(rt_alloc_string("err.runtime"),
          rt_alloc_string("len expects sequence or collection"));
  return 0;
}

static int64_t ny_native_dict_delete_impl(int64_t value, int64_t key,
                                          uint8_t key_is_string) {
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  bool found = false;
  ny_native_dict_slot_t *slot =
      ny_native_dict_find(dict, key, key_is_string, &found, NULL);
  if (found && slot) {
    slot->key = 0;
    slot->value = 0;
    slot->key_is_string = 0;
    slot->value_raw_int = 0;
    ny_native_dict_set_ctrl(dict, (size_t)(slot - dict->slots),
                            NY_NATIVE_DICT_TOMBSTONE);
    dict->length--;
  }
  return value;
}
int64_t rt_dict_delete_raw(int64_t value, int64_t key) {
  /*
   * Native table insertion and this raw-key bridge share the unboxed key
   * domain. Tagging here changes odd keys and makes deletion miss.  Probes
   * must still use the same key representation as lookup: a lowered string
   * key arrives as a managed string object, and hashing that object's
   * address instead of its bytes removed nothing.
   */
  uint8_t key_is_string = 0;
  key = ny_native_dict_bridge_key(value, key, NY_DICT_KEY_DYNAMIC_VALUE,
                                  &key_is_string);
  if (ny_native_dict_ptr(value))
    return ny_native_dict_delete_impl(value, key, key_is_string);
  if (ny_native_managed_dict_ptr(value)) {
    if (key_is_string == 1)
      key = ny_native_managed_string_key(key);
    else if (key_is_string == 0 && key && !is_int(key))
      key = ny_native_managed_i64_key(key);
    return ny_native_managed_dict_delete(value, key);
  }
  return value;
}
int64_t rt_dict_delete_str_raw(int64_t value, int64_t key) {
  uint8_t key_is_string = 0;
  key = ny_native_dict_bridge_key(value, key, NY_DICT_KEY_RAW_CSTR,
                                  &key_is_string);
  if (ny_native_dict_ptr(value))
    return ny_native_dict_delete_impl(value, key, key_is_string);
  if (ny_native_managed_dict_ptr(value)) {
    if (key_is_string == 1)
      key = ny_native_managed_string_key(key);
    return ny_native_managed_dict_delete(value, key);
  }
  return value;
}

/*
 * Generic delete/remove boundary used when native lowering cannot prove
 * whether an `any` receiver is a set or dictionary. Preserve the runtime
 * layout check here instead of treating every unknown object as a dict.
 */
static int64_t ny_native_managed_dict_delete(int64_t value, int64_t key) {
  if (!ny_native_managed_dict_ptr(value) ||
      !rt_addr_readable_safe((uintptr_t)value, 24))
    return value;
  int64_t cap_word = *(int64_t *)((char *)(uintptr_t)value + 8);
  bool tagged = is_int(cap_word);
  int64_t cap = tagged ? cap_word >> 1 : cap_word;
  int64_t table_word = *(int64_t *)((char *)(uintptr_t)value + 16);
  int64_t table = is_int(table_word) ? table_word >> 1 : table_word;
  if (cap <= 0 || cap > (int64_t)((SIZE_MAX - 24u) / 24u) ||
      (uint64_t)table < 4096 ||
      !rt_addr_readable_safe((uintptr_t)table, (size_t)cap * 24u))
    return value;
  int64_t off = rt_dict_find_off_table(table, cap, key, tagged);
  if (off < 0)
    return value;
  int64_t *state_slot = (int64_t *)((char *)(uintptr_t)table + off + 16);
  int64_t state = *state_slot;
  if (tagged && state)
    state = rt_untag_v(state);
  if (state != 1)
    return value;
  *(int64_t *)((char *)(uintptr_t)table + off) = 0;
  *(int64_t *)((char *)(uintptr_t)table + off + 8) = 0;
  *state_slot = tagged ? rt_tag_v(2) : 2;
  int64_t count_word = *(int64_t *)((char *)(uintptr_t)value);
  int64_t count = tagged && is_int(count_word) ? count_word >> 1 : count_word;
  *(int64_t *)((char *)(uintptr_t)value) =
      tagged ? rt_tag_v(count > 0 ? count - 1 : 0)
             : (count > 0 ? count - 1 : 0);
  return value;
}

int64_t rt_any_collection_remove_raw(int64_t value, int64_t key) {
  int64_t heap = rt_heap_object_ptr(value);
  int64_t container = heap ? heap : value;
  if (rt_set_layout(container))
    return rt_set_remove_raw(container, rt_set_key_from_any(key));

  uint8_t key_is_string = 0;
  key = ny_native_dict_bridge_key(container, key, NY_DICT_KEY_DYNAMIC_VALUE,
                                  &key_is_string);
  if (ny_native_dict_ptr(container))
    return ny_native_dict_delete_impl(container, key, key_is_string);
  if (ny_native_managed_dict_ptr(container))
    return ny_native_managed_dict_delete(container, key);
  return value;
}

int64_t rt_dict_clear_raw(int64_t value) {
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (!dict || !dict->slots)
    return value;
  memset(dict->slots, 0, (size_t)dict->capacity * sizeof(*dict->slots));
  if (dict->ctrl)
    memset(dict->ctrl, 0, (size_t)dict->capacity + 16);
  dict->length = 0;
  return value;
}

int64_t rt_dict_keys_raw(int64_t value) {
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (!dict && ny_native_managed_dict_ptr(value)) {
    int64_t n = 0, cap = 0, table = 0;
    bool tagged = false;
    (void)ny_native_managed_dict_layout(value, &n, &cap, &table, &tagged);
    int64_t out = rt_tbuf_new_raw(n, 24);
    if (!out || n <= 0 || cap <= 0 || (uint64_t)table < 4096 ||
        !rt_addr_readable_safe((uintptr_t)table, (size_t)cap * 24u))
      return out;
    int64_t pos = 0;
    for (int64_t i = 0; i < cap && pos < n; ++i) {
      int64_t off = i * 24;
      int64_t state = *(int64_t *)((char *)(uintptr_t)table + off + 16);
      if (tagged && state)
        state = rt_untag_v(state);
      if (state == 1) {
        int64_t key = *(int64_t *)((char *)(uintptr_t)table + off);
        bool is_s = is_v_str(key);
        int64_t tag =
            is_s ? 121
                 : (rt_is_bool_imm(key) ? NY_TBUF_TAG_BOOL : rt_value_tag(key));
        if (!is_s && is_int(key) && !rt_is_bool_imm(key)) {
          key = rt_untag_v(key);
          tag = 1;
        }
        char *elem = (char *)(uintptr_t)out + pos * 24;
        *(int64_t *)elem = key;
        *(int64_t *)(elem + 8) = is_s ? rt_cstr_len(key) : 0;
        *(int64_t *)(elem + 16) = tag;
        ++pos;
      }
    }
    return out;
  }
  int64_t len = dict ? dict->length : 0;
  int64_t list_val = rt_tbuf_new_raw(len, 24);
  if (!dict || len <= 0 || !list_val)
    return list_val;
  int64_t pos = 0;
  for (int64_t i = 0; i < dict->capacity && pos < len; ++i) {
    if (dict->ctrl[i] >= 0x80u) {
      int64_t k = dict->slots[i].key;
      bool is_s = dict->slots[i].key_is_string;
      int64_t tag =
          is_s ? 121 : (rt_is_bool_imm(k) ? NY_TBUF_TAG_BOOL : rt_value_tag(k));
      if (!is_s && is_int(k) && !rt_is_bool_imm(k)) {
        k = rt_untag_v(k);
        tag = 1;
      }
      int64_t k_len = is_s ? rt_cstr_len(k) : 0;
      char *elem = (char *)(uintptr_t)list_val + pos * 24;
      *(int64_t *)elem = k;
      *(int64_t *)(elem + 8) = k_len;
      *(int64_t *)(elem + 16) = tag;
      pos++;
    }
  }
  return list_val;
}

int64_t rt_dict_values_raw(int64_t value) {
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (!dict && ny_native_managed_dict_ptr(value)) {
    int64_t n = 0, cap = 0, table = 0;
    bool tagged = false;
    (void)ny_native_managed_dict_layout(value, &n, &cap, &table, &tagged);
    int64_t out = rt_tbuf_new_raw(n, 24);
    if (!out || n <= 0 || cap <= 0 || (uint64_t)table < 4096 ||
        !rt_addr_readable_safe((uintptr_t)table, (size_t)cap * 24u))
      return out;
    int64_t pos = 0;
    for (int64_t i = 0; i < cap && pos < n; ++i) {
      int64_t off = i * 24;
      int64_t state = *(int64_t *)((char *)(uintptr_t)table + off + 16);
      if (tagged && state)
        state = rt_untag_v(state);
      if (state != 1)
        continue;
      int64_t v = *(int64_t *)((char *)(uintptr_t)table + off + 8);
      bool is_s = is_v_str(v);
      int64_t tag =
          is_s ? 121
               : (rt_is_bool_imm(v) ? NY_TBUF_TAG_BOOL : rt_value_tag(v));
      if (!is_s && is_int(v) && !rt_is_bool_imm(v)) {
        v = rt_untag_v(v);
        tag = 1;
      }
      char *elem = (char *)(uintptr_t)out + pos * 24;
      *(int64_t *)elem = v;
      *(int64_t *)(elem + 8) = is_s ? rt_cstr_len(v) : 0;
      *(int64_t *)(elem + 16) = tag;
      ++pos;
    }
    return out;
  }
  int64_t len = dict ? dict->length : 0;
  int64_t list_val = rt_tbuf_new_raw(len, 24);
  if (!dict || len <= 0 || !list_val)
    return list_val;
  int64_t pos = 0;
  for (int64_t i = 0; i < dict->capacity && pos < len; ++i) {
    if (dict->ctrl[i] >= 0x80u) {
      int64_t v = dict->slots[i].value;
      bool is_s = rt_native_is_str(v);
      int64_t tag =
          is_s ? 121 : (rt_is_bool_imm(v) ? NY_TBUF_TAG_BOOL : rt_value_tag(v));
      /*
       * Dictionary slots use the public tagged scalar ABI, while descriptor
       * tbufs store a raw payload plus an explicit tag.  Decode exactly once
       * at this boundary; copying `21` for integer `10` makes enumeration
       * expose the encoding instead of the value.
       */
      if (!is_s && is_int(v) && !rt_is_bool_imm(v)) {
        v = rt_untag_v(v);
        tag = 1;
      }
      int64_t v_len = is_v_str(v) ? rt_cstr_len(v) : 0;
      char *elem = (char *)(uintptr_t)list_val + pos * 24;
      *(int64_t *)elem = v;
      *(int64_t *)(elem + 8) = v_len;
      *(int64_t *)(elem + 16) = tag;
      pos++;
    }
  }
  return list_val;
}

int64_t rt_dict_items_raw(int64_t value) {
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (!dict && ny_native_managed_dict_ptr(value)) {
    int64_t n = 0, cap = 0, table = 0;
    bool tagged = false;
    (void)ny_native_managed_dict_layout(value, &n, &cap, &table, &tagged);
    int64_t out = rt_tbuf_new_raw(n, 8);
    if (!out || n <= 0 || cap <= 0 || (uint64_t)table < 4096 ||
        !rt_addr_readable_safe((uintptr_t)table, (size_t)cap * 24u))
      return out;
    int64_t pos = 0;
    for (int64_t i = 0; i < cap && pos < n; ++i) {
      int64_t off = i * 24;
      int64_t state = *(int64_t *)((char *)(uintptr_t)table + off + 16);
      if (tagged && state)
        state = rt_untag_v(state);
      if (state != 1)
        continue;
      int64_t pair = rt_tbuf_new_raw(2, 24);
      if (!pair)
        return out;
      int64_t key = *(int64_t *)((char *)(uintptr_t)table + off);
      int64_t val = *(int64_t *)((char *)(uintptr_t)table + off + 8);
      bool key_s = is_v_str(key);
      int64_t key_tag =
          key_s ? 121
                : (rt_is_bool_imm(key) ? NY_TBUF_TAG_BOOL : rt_value_tag(key));
      if (!key_s && is_int(key) && !rt_is_bool_imm(key)) {
        key = rt_untag_v(key);
        key_tag = 1;
      }
      char *elem0 = (char *)(uintptr_t)pair;
      *(int64_t *)elem0 = key;
      *(int64_t *)(elem0 + 8) = key_s ? rt_cstr_len(key) : 0;
      *(int64_t *)(elem0 + 16) = key_tag;
      bool val_s = is_v_str(val);
      int64_t val_tag =
          val_s ? 121
                : (rt_is_bool_imm(val) ? NY_TBUF_TAG_BOOL : rt_value_tag(val));
      if (!val_s && is_int(val) && !rt_is_bool_imm(val)) {
        val = rt_untag_v(val);
        val_tag = 1;
      }
      char *elem1 = (char *)(uintptr_t)pair + 24;
      *(int64_t *)elem1 = val;
      *(int64_t *)(elem1 + 8) = val_s ? rt_cstr_len(val) : 0;
      *(int64_t *)(elem1 + 16) = val_tag;
      ((int64_t *)(uintptr_t)out)[pos++] = pair;
    }
    return out;
  }
  int64_t len = dict ? dict->length : 0;
  int64_t out = rt_tbuf_new_raw(len, 8);
  if (!dict || len <= 0 || !out)
    return out;
  int64_t pos = 0;
  for (int64_t i = 0; i < dict->capacity && pos < len; ++i) {
    ny_native_dict_slot_t *slot = &dict->slots[i];
    if (dict->ctrl[i] < 0x80u)
      continue;
    int64_t pair = rt_tbuf_new_raw(2, 24);
    if (!pair)
      return out;
    int64_t k = slot->key;
    bool is_s = slot->key_is_string;
    int64_t k_tag =
        is_s ? 121 : (rt_is_bool_imm(k) ? NY_TBUF_TAG_BOOL : rt_value_tag(k));
    if (!is_s && is_int(k) && !rt_is_bool_imm(k)) {
      k = rt_untag_v(k);
      k_tag = 1;
    }
    int64_t k_len = is_s ? rt_cstr_len(k) : 0;
    char *elem0 = (char *)(uintptr_t)pair;
    *(int64_t *)elem0 = k;
    *(int64_t *)(elem0 + 8) = k_len;
    *(int64_t *)(elem0 + 16) = k_tag;

    int64_t v = slot->value;
    bool v_is_s = rt_native_is_str(v);
    int64_t v_tag =
        v_is_s ? 121 : (rt_is_bool_imm(v) ? NY_TBUF_TAG_BOOL : rt_value_tag(v));
    if (!v_is_s && is_int(v) && !rt_is_bool_imm(v)) {
      v = rt_untag_v(v);
      v_tag = 1;
    }
    int64_t v_len = (v_is_s || is_v_str(v)) ? rt_cstr_len(v) : 0;
    char *elem1 = (char *)(uintptr_t)pair + 24;
    *(int64_t *)elem1 = v;
    *(int64_t *)(elem1 + 8) = v_len;
    *(int64_t *)(elem1 + 16) = v_tag;

    ((int64_t *)(uintptr_t)out)[pos++] = pair;
  }
  return out;
}

int64_t rt_contains_raw(int64_t container, int64_t item) {
  if (is_int(container)) {
    rt_fail(rt_alloc_string("err.type"),
            rt_alloc_string("contains expects a string, list, tuple, dict, "
                            "set, range, or vector, got int"));
    return NY_IMM_FALSE;
  }
  if (!container)
    return NY_IMM_FALSE;
  if (is_v_str(container) &&
      is_v_str(item))
    return strstr((const char *)(uintptr_t)container,
                  (const char *)(uintptr_t)item)
               ? NY_IMM_TRUE
               : NY_IMM_FALSE;
  if ((rt_value_tag(container) == TAG_STR ||
       rt_value_tag(container) == TAG_STR_CONST) &&
      (rt_value_tag(item) == TAG_STR || rt_value_tag(item) == TAG_STR_CONST))
    return strstr((const char *)(uintptr_t)container,
                  (const char *)(uintptr_t)item)
               ? NY_IMM_TRUE
               : NY_IMM_FALSE;
  if (ny_native_dict_ptr(container) != NULL) {
    return rt_dict_has_raw(container, item) ? NY_IMM_TRUE : NY_IMM_FALSE;
  }
  /*
   * Prefer the managed set header over a speculative tbuf-header probe.
   */
  int64_t managed_v = rt_heap_object_ptr(container);
  int64_t managed_tag =
      managed_v ? *(int64_t *)((char *)(uintptr_t)managed_v - 8) : 0;
  if (managed_v && managed_tag == TAG_SET) {
    int64_t cap_raw = *(int64_t *)((char *)(uintptr_t)managed_v + 8);
    int64_t cap = is_int(cap_raw) ? (cap_raw >> 1) : cap_raw;
    for (int64_t i = 0; i < cap; ++i) {
      int64_t off = 16 + i * 24;
      int64_t st = *(int64_t *)((char *)(uintptr_t)managed_v + off + 16);
      if (st == 1 || st == 3) {
        int64_t k = *(int64_t *)((char *)(uintptr_t)managed_v + off);
        if (ny_set_key_equal(k, item))
          return NY_IMM_TRUE;
      }
    }
    return NY_IMM_FALSE;
  }
  if (rt_header_readable_cached((uintptr_t)container - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)container - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      return rt_tbuf_contains(container, item, rt_native_is_str(item))
                 ? NY_IMM_TRUE
                 : NY_IMM_FALSE;
    }
  }
  int64_t heap_v = rt_heap_object_ptr(container);
  if (heap_v) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_v - 8);
    if (tag == TAG_SET) {
      int64_t cap_raw = *(int64_t *)((char *)(uintptr_t)heap_v + 8);
      int64_t cap = is_int(cap_raw) ? (cap_raw >> 1) : cap_raw;
      for (int64_t i = 0; i < cap; ++i) {
        int64_t off = 16 + i * 24;
        int64_t st = *(int64_t *)((char *)(uintptr_t)heap_v + off + 16);
        if (st == 1 || st == 3) {
          int64_t k = *(int64_t *)((char *)(uintptr_t)heap_v + off);
          if (ny_set_key_equal(k, item))
            return NY_IMM_TRUE;
        }
      }
      return NY_IMM_FALSE;
    }
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)heap_v + 0);
      int64_t n = is_int(len_v) ? (len_v >> 1) : len_v;
      for (int64_t i = 0; i < n; ++i) {
        int64_t elem = *(int64_t *)((char *)(uintptr_t)heap_v + 16 + i * 8);
        bool elem_is_string = is_v_str(elem);
        bool item_is_string = is_v_str(item);
        if (elem == item ||
            (elem_is_string && item_is_string && rt_cstr_eq(elem, item)))
          return NY_IMM_TRUE;
      }
      return NY_IMM_FALSE;
    }
    if (tag == TAG_RANGE) {
      int64_t start = *(int64_t *)((char *)(uintptr_t)heap_v + 0);
      int64_t stop = *(int64_t *)((char *)(uintptr_t)heap_v + 8);
      int64_t step = *(int64_t *)((char *)(uintptr_t)heap_v + 16);
      int64_t val = is_int(item) ? (item >> 1) : item;
      if (step > 0 && val >= start && val < stop && ((val - start) % step) == 0)
        return NY_IMM_TRUE;
      if (step < 0 && val <= start && val > stop &&
          ((start - val) % (-step)) == 0)
        return NY_IMM_TRUE;
      return NY_IMM_FALSE;
    }
  }
  return NY_IMM_FALSE;
}

/*
 * The source set-specific helper returns false for non-set receivers.
 */
int64_t rt_set_contains_raw(int64_t container, int64_t key) {
  int64_t heap = rt_heap_object_ptr(container);
  return heap && rt_set_layout(heap) ? rt_contains_raw(heap, key)
                                    : NY_IMM_FALSE;
}

/*
 * Only this entry accepts a tagged key. Other collection ABIs keep their
 * existing behavior; native sets compare against raw integer keys.
 */
int64_t rt_contains_tagged_key(int64_t container, int64_t key) {
  int64_t heap = rt_heap_object_ptr(container);
  if (heap && rt_set_layout(heap))
    return rt_contains_raw(heap, rt_set_key_from_any(key));
  return rt_contains_raw(container, key);
}

/*
 * `c.contains(k)` with a raw (untagged) integer key and a receiver of unknown
 * type. A dictionary stores integer keys tagged (the store path tags them),
 * so the key is tagged for a dictionary; every other receiver keeps the raw
 * key, exactly as rt_contains_raw treated it before. Without this a computed
 * int key such as `a * 65536 + b` was found by `d[k] = v` but never by
 * `d.contains(k)`.
 */
int64_t rt_contains_raw_int_key(int64_t container, int64_t key) {
  if (container && !is_int(container) &&
      ny_native_dict_ptr(container) != NULL)
    return rt_contains_raw(container, rt_tag_v(key));
  return rt_contains_raw(container, key);
}

int g_trace_requested = 0;
int g_trace_suspended = 0;
static int g_trace_env_ready = 0;
static bool g_trace_env_trace = false;
static bool g_trace_env_calls = false;
static bool g_trace_env_values = false;
static bool g_trace_env_verbose = false;
static bool g_trace_env_index_read = false;
static size_t g_trace_repeat_threshold = 1;
static char g_trace_env_filter_buf[256] = {0};
static const char *g_trace_env_filter = NULL;

#ifndef _WIN32
#define NY_JMP_BUF jmp_buf
#define NY_SETJMP(env) _setjmp(env)
#define NY_LONGJMP(env, val) _longjmp(env, val)
#else
#define NY_JMP_BUF jmp_buf

#define NY_SETJMP(env) setjmp(env)
#define NY_LONGJMP(env, val) longjmp(env, val)
#endif

typedef struct {
  int64_t fn;
  int64_t env;
  int64_t owned; /* env is a heap block this entry frees after running */
} defer_t;

typedef VEC(defer_t) defer_vec;
/*
 * Per thread: defers and panic targets are scoped to one call stack. A single
 * shared vector let workers reallocate it concurrently (glibc abort "double
 * free or corruption") and run or longjmp into another thread's frames.
 */
__thread defer_vec g_defer_stack = {0};

typedef struct {
  NY_JMP_BUF *env;
  size_t defer_base;
} panic_env_t;

typedef VEC(panic_env_t) panic_env_vec;
__thread panic_env_vec g_panic_env_stack = {0};
__thread int64_t g_panic_value = 0;
#ifdef _MSC_VER
#define NY_TLS __declspec(thread)
#else
#define NY_TLS _Thread_local
#endif
static NY_TLS int64_t g_trace_file = 0;
static NY_TLS int64_t g_trace_line = 1;
static NY_TLS int64_t g_trace_col = 1;
static NY_TLS int64_t g_trace_func = 0;
#define TRACE_RING 32
static NY_TLS int64_t g_trace_files[TRACE_RING] = {0};
static NY_TLS int64_t g_trace_lines[TRACE_RING] = {0};
static NY_TLS int64_t g_trace_cols[TRACE_RING] = {0};
static NY_TLS int64_t g_trace_funcs[TRACE_RING] = {0};
static NY_TLS size_t g_trace_len = 0;
static NY_TLS size_t g_trace_idx = 0;
static int g_index_read_probe_mode = -1;

#define RT_SSO_SLOTS_PER_BLOCK 1024

typedef struct rt_sso_slot {
  uint64_t fake_magic;
  uint64_t fake_size;
  uint64_t len_tag;
  uint64_t tag;
  char bytes[RT_SSO_MAX + 1];
} rt_sso_slot_t;

typedef struct rt_sso_block {
  struct rt_sso_block *next;
  size_t used;
  rt_sso_slot_t slots[RT_SSO_SLOTS_PER_BLOCK];
} rt_sso_block_t;

static NY_TLS rt_sso_block_t *g_sso_strings = NULL;
/*
 * Slots the heap collector released, linked through fake_size (stored
 * complemented so a free slot never looks like a reference).
 */
static NY_TLS rt_sso_slot_t *g_sso_free = NULL;
/*
 * Small-string arena blocks retired by exited worker threads. Kept alive until
 * rt_cleanup_small_strings() so SSO strings stored in shared dicts, lists, or
 * caches by a worker thread remain valid after the worker exits.
 */
static _Atomic(rt_sso_block_t *) g_retired_sso_strings = NULL;
_Atomic uint64_t g_rt_sso_generation = 1;
_Atomic(uint32_t) g_rt_sso_slot_gen[RT_SSO_PROBE_CACHE_SIZE];
RT_TLS rt_sso_probe_cache_entry_t g_rt_sso_probe_cache[RT_SSO_PROBE_CACHE_SIZE];

/*
 * A small string made by concatenation that no table refers to: fake_size
 * (unused while a slot is live) is RT_SSO_PRIVATE instead of 0, which lets
 * rt_free_local release it. Interned and literal strings keep 0.
 */
#define RT_SSO_PRIVATE 2u
extern _Thread_local bool rt_str_forget_not_interned;

int64_t rt_alloc_small_string_private(const char *s, size_t len) {
  int64_t v = rt_alloc_small_string_len(s, len);
  if (v) {
    rt_sso_slot_t *slot =
        (rt_sso_slot_t *)((uintptr_t)v - offsetof(rt_sso_slot_t, bytes));
    slot->fake_size = RT_SSO_PRIVATE;
  }
  return v;
}

/*
 * rt_free_local's small-string case.
 */
int64_t rt_free_private_small_str(int64_t v) {
  if (!rt_is_sso_string(v))
    return 0;
  rt_sso_slot_t *slot =
      (rt_sso_slot_t *)((uintptr_t)v - offsetof(rt_sso_slot_t, bytes));
  if (slot->fake_magic != NY_SSO_STRING_MAGIC || slot->tag != TAG_STR ||
      slot->fake_size != RT_SSO_PRIVATE)
    return 0;
  rt_str_forget_not_interned = true;
  rt_fc_sso_free((uintptr_t)v);
  rt_str_forget_not_interned = false;
  return 1;
}

int64_t rt_alloc_small_string_len(const char *s, size_t len) {
  if (len > RT_SSO_MAX)
    return 0;
  rt_sso_slot_t *slot = g_sso_free;
  if (slot) {
    g_sso_free = (rt_sso_slot_t *)~(uintptr_t)slot->fake_size;
    goto fill;
  }
  if (!g_sso_strings || g_sso_strings->used >= RT_SSO_SLOTS_PER_BLOCK) {
    /*
     * From the collector heap when it runs: in a non-PIE executable the C
     * heap sits below 4 GiB, where ordinary integers look like addresses of
     * these slots and would keep them alive.
     */
    rt_sso_block_t *block = (rt_sso_block_t *)rt_fc_block_alloc(sizeof(*block));
    if (!block)
      block = (rt_sso_block_t *)calloc(1, sizeof(*block));
    if (!block)
      return 0;
    rt_map_oracle_add((uintptr_t)block, sizeof(*block));
    block->next = g_sso_strings;
    g_sso_strings = block;
  }
  slot = &g_sso_strings->slots[g_sso_strings->used++];
fill:
  rt_fc_track((uintptr_t)slot->bytes, RT_FC_KIND_SSO, sizeof(*slot));
  slot->fake_magic = NY_SSO_STRING_MAGIC;
  slot->fake_size = 0;
  slot->len_tag = ((uint64_t)len << 1) | 1u;
  slot->tag = TAG_STR;
  memcpy(slot->bytes, s, len);
  slot->bytes[len] = '\0';
  {
    uintptr_t bytes_addr = (uintptr_t)slot->bytes;
    atomic_fetch_add_explicit(
        &g_rt_sso_slot_gen[(bytes_addr >> 3) & RT_SSO_PROBE_CACHE_MASK], 1,
        memory_order_release);
  }
  return (int64_t)(uintptr_t)slot->bytes;
}

void rt_cleanup_small_strings(void) {
  rt_sso_block_t *block = g_sso_strings;
  g_sso_strings = NULL;
  g_sso_free = NULL;
  atomic_fetch_add_explicit(&g_rt_sso_generation, 1, memory_order_release);
  /*
   * Clear the intern table and hash cache before freeing the SSO blocks
   * they point into, so no stale pointer can survive the free.
   */
  rt_str_intern_clear();
  while (block) {
    rt_sso_block_t *next = block->next;
    rt_fc_block_free(block, sizeof(*block));
    block = next;
  }
  rt_sso_block_t *retired =
      atomic_exchange_explicit(&g_retired_sso_strings, NULL,
                               memory_order_acq_rel);
  while (retired) {
    rt_sso_block_t *next = retired->next;
    rt_fc_block_free(retired, sizeof(*retired));
    retired = next;
  }
  atomic_fetch_add_explicit(&g_rt_sso_generation, 1, memory_order_release);
}

/*
 * Worker threads own a thread-local small-string arena plus intern table.
 * Strings allocated on a worker frequently escape into shared dicts, lists,
 * or caches (not only the direct return value), so freeing the arena on
 * worker exit would leave dangling SSO pointers. Release the thread-local
 * intern table immediately and retire the arena blocks onto the global list
 * freed by rt_cleanup_small_strings() at runtime shutdown.
 */
int64_t rt_thread_release_string_storage(int64_t result) {
  rt_str_intern_clear();
  rt_sso_block_t *block = g_sso_strings;
  g_sso_strings = NULL;
  g_sso_free = NULL;
  if (block) {
    rt_sso_block_t *tail = block;
    while (tail->next)
      tail = tail->next;
    rt_sso_block_t *head =
        atomic_load_explicit(&g_retired_sso_strings, memory_order_relaxed);
    do {
      tail->next = head;
    } while (!atomic_compare_exchange_weak_explicit(
        &g_retired_sso_strings, &head, block, memory_order_release,
        memory_order_relaxed));
  }
  return result;
}

#define CALL_STACK_MAX 512
static NY_TLS int64_t g_cs_files[CALL_STACK_MAX];
static NY_TLS int64_t g_cs_lines[CALL_STACK_MAX];
static NY_TLS int64_t g_cs_funcs[CALL_STACK_MAX];
static NY_TLS size_t g_trace_arg_counts[CALL_STACK_MAX];
static NY_TLS size_t g_trace_profile_index[CALL_STACK_MAX];
static NY_TLS uint64_t g_trace_profile_start[CALL_STACK_MAX];
static NY_TLS uint64_t g_trace_profile_cpu_start[CALL_STACK_MAX];
static NY_TLS uint64_t g_trace_profile_rss_start[CALL_STACK_MAX];
static NY_TLS uint64_t g_trace_profile_rss_sample_counter;
static NY_TLS uint64_t g_trace_profile_child_ns[CALL_STACK_MAX];
static NY_TLS uint64_t g_trace_profile_child_cpu_ns[CALL_STACK_MAX];
static NY_TLS uint64_t g_trace_profile_alloc_start[CALL_STACK_MAX];
static NY_TLS uint64_t g_trace_profile_gc_alloc_start[CALL_STACK_MAX];
static NY_TLS size_t g_cs_depth = 0;

int64_t rt_trace_dump(int64_t count);

void print_trace_entry(int64_t file, int64_t line, int64_t col, int64_t func,
                       const char *prefix) {
  if (!is_v_str(file))
    return;
  const char *fname = (const char *)(uintptr_t)file;
  size_t flen = rt_tagged_str_len(file);
  int64_t l = is_int(line) ? rt_untag_v(line) : line;
  int64_t c = is_int(col) ? rt_untag_v(col) : col;

  const char *pre = prefix ? prefix : "";
  const char *c1 = color_mode ? clr(NY_CLR_CYAN) : "";
  const char *c2 = color_mode ? clr(NY_CLR_GRAY) : "";
  const char *rs = color_mode ? clr(NY_CLR_RESET) : "";

  fprintf(stderr, "%s%s%.*s:%s%ld:%ld%s", pre, c1, (int)flen, fname, c2,
          (long)l, (long)c, rs);
  if (is_v_str(func)) {
    const char *fn = (const char *)(uintptr_t)func;
    size_t fnlen = rt_tagged_str_len(func);
    const char *fnc = color_mode ? clr(NY_CLR_YELLOW) : "";
    fprintf(stderr, " (%sfn %.*s%s)", fnc, (int)fnlen, fn, rs);
  }
  fputc('\n', stderr);
}

static bool trace_func_matches(int64_t func, const char *prefix) {
  if (!prefix || !*prefix || !is_v_str(func))
    return false;
  const char *fn = (const char *)(uintptr_t)func;
  size_t fnlen = rt_tagged_str_len(func);
  size_t plen = strlen(prefix);
  return fnlen >= plen && strncmp(fn, prefix, plen) == 0;
}

static bool trace_is_internal_helper(int64_t func) {
  if (!is_v_str(func))
    return false;
  return trace_func_matches(func, "core.reflect._") ||
         trace_func_matches(func, "core.reflect.repr") ||
         trace_func_matches(func, "core.reflect.to_str") ||
         trace_func_matches(func, "core.reflect.type") ||
         trace_func_matches(func, "core.len") ||
         trace_func_matches(func, "core.get") ||
         trace_func_matches(func, "core.put") ||
         trace_func_matches(func, "core.append") ||
         trace_func_matches(func, "core.pop") ||
         trace_func_matches(func, "core.extend") ||
         trace_func_matches(func, "core.contains") ||
         trace_func_matches(func, "core.slice") ||
         trace_func_matches(func, "core.error.panic");
}

#define RT_PRINT_BUF_SIZE 8192
static char rt_print_buf[RT_PRINT_BUF_SIZE];
static uint32_t rt_print_pos = 0;
static int rt_stdout_is_tty = -1;

#ifdef _WIN32
extern int64_t rt_write_stdout_console(const char *ptr, size_t len);
#endif

int64_t rt_print_flush(void) {
  if (rt_print_pos > 0) {
#ifdef _WIN32
    if (rt_write_stdout_console(rt_print_buf, (size_t)rt_print_pos) >= 0) {
      rt_print_pos = 0;
      fflush(stdout);
      return rt_tag_v(1);
    }
#endif
    fwrite(rt_print_buf, 1, (size_t)rt_print_pos, stdout);
    rt_print_pos = 0;
  }
  fflush(stdout);
  return rt_tag_v(1);
}

static inline void rt_maybe_flush_line(void) {
#ifdef _WIN32
  if (rt_stdout_is_tty < 0)
    rt_stdout_is_tty = _isatty(_fileno(stdout));
#else
  if (rt_stdout_is_tty < 0)
    rt_stdout_is_tty = isatty(fileno(stdout));
#endif
  (void)rt_stdout_is_tty;
  rt_print_flush();
}

static inline void rt_print_put(const char *s, size_t len) {
  if (rt_print_pos + len > RT_PRINT_BUF_SIZE) {
    rt_print_flush();
    if (len > RT_PRINT_BUF_SIZE) {
#ifdef _WIN32
      if (rt_write_stdout_console(s, len) >= 0) {
        fflush(stdout);
        return;
      }
#endif
      fwrite(s, 1, len, stdout);
      fflush(stdout);
      return;
    }
  }
  memcpy(rt_print_buf + rt_print_pos, s, len);
  rt_print_pos += (uint32_t)len;
}

int64_t rt_write_buffered(int64_t fd, int64_t buf, int64_t len) {
  intptr_t rfd = (intptr_t)rt_untag_v(fd);
  intptr_t rlen = (intptr_t)rt_untag_v(len);
  if (rfd != 1) {
    extern int64_t rt_write_off(int64_t fd, int64_t buf, int64_t len,
                                int64_t off);
    return rt_write_off(fd, buf, len, 0);
  }
  if (rlen < 0)
    return rt_tag_v(-1);
  if (rlen == 0)
    return len;
  uintptr_t raw_buf = (uintptr_t)buf;
  if (!rt_addr_readable_safe(raw_buf, (size_t)rlen)) {
    if (NY_NATIVE_IS(buf))
      raw_buf = (uintptr_t)NY_NATIVE_DECODE(buf);
    else if (is_int(buf))
      raw_buf = (uintptr_t)rt_untag_v(buf);
  }
  if (!rt_check_oob("sys_write", (int64_t)raw_buf, 0, (size_t)rlen))
    return rt_tag_v(-1);
  char *ptr = (char *)raw_buf;
  rt_print_put(ptr, (size_t)rlen);
  return len;
}

/*
 * NYIR calls typed scalar arguments unboxed. Give it a distinct raw entry so
 * odd raw descriptors and lengths are never inferred from their low bits.
 */
int64_t rt_write_buffered_raw(int64_t fd, int64_t buf, int64_t len) {
  if (fd < 0 || len < 0)
    return -1;
  if (len == 0)
    return 0;
  if (fd != 1) {
    extern int64_t rt_write_off_raw(int64_t fd, int64_t buf, int64_t len,
                                    int64_t off);
    return rt_write_off_raw(fd, buf, len, 0);
  }
  if (!rt_check_oob("sys_write", buf, 0, (size_t)len))
    return -1;
  rt_print_put((const char *)(uintptr_t)buf, (size_t)len);
  return len;
}

int64_t rt_print_str_raw(int64_t v) {
  if (!v)
    return 0;
  const char *s = (const char *)(uintptr_t)v;
  uintptr_t lp = (uintptr_t)v - 16;
  int64_t tagged_len = 0;
  memcpy(&tagged_len, (const void *)lp, sizeof(tagged_len));
  int64_t len = tagged_len >> 1;
  rt_print_put(s, (size_t)len);
  return v;
}

/*
 * Pure-native path: null-terminated C string pointer (no Nytrix string
 * header).
 */
int64_t rt_print_cstr(int64_t p) {
  if (!p)
    return 0;
  const char *s = (const char *)(uintptr_t)p;
  size_t len = 0;
  while (s[len])
    ++len;
  rt_print_put(s, len);
  return p;
}

static const char rt_digit_pairs[] = "00010203040506070809"
                                     "10111213141516171819"
                                     "20212223242526272829"
                                     "30313233343536373839"
                                     "40414243444546474849"
                                     "50515253545556575859"
                                     "60616263646566676869"
                                     "70717273747576777879"
                                     "80818283848586878889"
                                     "90919293949596979899";

int64_t rt_print_i64_raw(int64_t val) {
  if (rt_print_pos + 24 >= RT_PRINT_BUF_SIZE)
    rt_print_flush();

  if (val == 0) {
    rt_print_buf[rt_print_pos++] = '0';
    return val;
  }
  char *start = rt_print_buf + rt_print_pos;
  uint64_t abs_v;
  if (val < 0) {
    *start++ = '-';
    abs_v = 0 - (uint64_t)val;
  } else {
    abs_v = (uint64_t)val;
  }
  char tmp[24];
  char *p = tmp + sizeof(tmp);
  while (abs_v >= 100) {
    unsigned r = (unsigned)(abs_v % 100);
    abs_v /= 100;
    *--p = rt_digit_pairs[r * 2 + 1];
    *--p = rt_digit_pairs[r * 2];
  }
  if (abs_v >= 10) {
    *--p = rt_digit_pairs[abs_v * 2 + 1];
    *--p = rt_digit_pairs[abs_v * 2];
  } else {
    *--p = (char)('0' + abs_v);
  }
  size_t len = (size_t)(tmp + sizeof(tmp) - p);
  memcpy(start, p, len);
  rt_print_pos = (uint32_t)(start - rt_print_buf + len);
  return val;
}

int64_t rt_print_f64_raw(double d) {
  char buf[64];
  int n = snprintf(buf, sizeof(buf), "%g", d);
  if (n < 0)
    return 0;
  if ((size_t)n >= sizeof(buf))
    n = (int)sizeof(buf) - 1;
  rt_print_put(buf, (size_t)n);
  return 0;
}

int64_t rt_print_int(int64_t v) {
  rt_print_i64_raw((int64_t)(v >> 1));
  return v;
}

/*
 * Type-dispatched print: handles every Nytrix value correctly.
 * Used by the native backend and any path where the static type is
 * unknown.
 */
int64_t rt_print_value(int64_t v) {
  /*
   * nil
   */
  if (rt_is_nil_imm(v)) {
    rt_print_put("nil", 3);
    return v;
  }
  /*
   * booleans
   */
  if (rt_is_true_imm(v)) {
    rt_print_put("true", 4);
    return v;
  }
  if (rt_is_false_imm(v)) {
    rt_print_put("false", 5);
    return v;
  }
  /*
   * tagged integer — fast inline path
   */
  if (is_int(v)) {
    return rt_print_int(v);
  }
  /*
   * string
   */
  if (is_v_str(v)) {
    return rt_print_str_raw(v);
  }
  /*
   * pointer-tagged objects
   */
  if (is_ptr(v)) {
    if (is_v_flt(v)) {
      double d;
      memcpy(&d, (const void *)(uintptr_t)v, 8);
      char buf[64];
      int n = snprintf(buf, sizeof(buf), "%g", d);
      rt_print_put(buf, (size_t)n);
      return v;
    }
    if (is_heap_ptr(v)) {
      int64_t tag = *(int64_t *)((char *)(uintptr_t)v - 8);
      if (tag == TAG_COMPLEX) {
        double re = 0.0, im = 0.0;
        memcpy(&re, (const void *)(uintptr_t)v, 8);
        memcpy(&im, (const void *)((uintptr_t)v + 8), 8);
        char buf[128];
        int n = snprintf(buf, sizeof(buf), "%g%+gi", re, im);
        rt_print_put(buf, (size_t)n);
        return v;
      }
      if (tag == TAG_BIGINT) {
        extern int64_t rt_bigint_to_str(int64_t);
        int64_t s = rt_bigint_to_str(v);
        if (s)
          rt_print_str_raw(s);
        return v;
      }
      if (tag == TAG_BIGFLOAT) {
        extern int64_t rt_bigfloat_to_str(int64_t);
        int64_t s = rt_bigfloat_to_str(v);
        if (s)
          rt_print_str_raw(s);
        return v;
      }
      char buf[80];
      int n = snprintf(buf, sizeof(buf), "<ptr 0x%lx tag=%ld>",
                       (unsigned long)v, (long)tag);
      rt_print_put(buf, (size_t)n);
      return v;
    }
    /*
     * native/ffi pointer
     */
    if (NY_NATIVE_IS(v)) {
      char buf[64];
      int n = snprintf(buf, sizeof(buf), "<ffi_ptr 0x%lx>",
                       (unsigned long)(uintptr_t)NY_NATIVE_DECODE(v));
      rt_print_put(buf, (size_t)n);
      return v;
    }
    /*
     * function pointer
     */
    if ((v & 3) == 2) {
      char buf[64];
      int n =
          snprintf(buf, sizeof(buf), "<fn 0x%lx>", (unsigned long)(v & ~3ULL));
      rt_print_put(buf, (size_t)n);
      return v;
    }
  }
  /*
   * fallback
   */
  rt_print_put("nil", 3);
  return v;
}

int64_t rt_print_newline(void) {
  if (rt_print_pos >= RT_PRINT_BUF_SIZE)
    rt_print_flush();
  rt_print_buf[rt_print_pos++] = '\n';
  rt_maybe_flush_line();
  return 1;
}

int64_t rt_alloc_string_len(const char *s, size_t len) {
  if (!s)
    return 0;
  /*
   * Interning long strings hashes every byte and keeps each intermediate
   * result reachable from the table.
   */
  bool intern = len <= RT_INTERN_MAX_LEN;
  int64_t existing = intern ? rt_str_intern_lookup(s, len) : 0;
  if (existing)
    return existing;
  if (len <= RT_SSO_MAX) {
    int64_t small = rt_alloc_small_string_len(s, len);
    if (small) {
      rt_str_intern_insert(s, len, small);
      return small;
    }
  }
  int64_t p = rt_malloc((int64_t)((len + 1) * sizeof(char) << 1) | 1);
  if (!p)
    return 0;
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_STR;
  *(int64_t *)((char *)(uintptr_t)p - 16) = ((int64_t)len << 1) | 1;
  memcpy((void *)(uintptr_t)p, s, len);
  ((char *)(uintptr_t)p)[len] = '\0';
  if (intern)
    rt_str_intern_insert(s, len, p);
  return p;
}

/*
 * Two-part rt_alloc_string_len: joins a and b into one managed string
 * without a scratch copy. Either part may be NULL/empty.
 */
int64_t rt_alloc_string_len_ptr(const char *a, size_t a_len, const char *b,
                                size_t b_len) {
  if (!a)
    a = "";
  if (!b)
    b = "";
  if (a_len == 0)
    return rt_alloc_string_len(b, b_len);
  if (b_len == 0)
    return rt_alloc_string_len(a, a_len);
  if (a_len > SIZE_MAX - b_len - 1 - RT_STR_OWNED_SLACK)
    return 0;
  size_t total = a_len + b_len;
  char small[RT_INTERN_MAX_LEN + 1];
  if (total <= RT_INTERN_MAX_LEN) {
    memcpy(small, a, a_len);
    memcpy(small + a_len, b, b_len);
    small[total] = '\0';
    return rt_alloc_concat_result(small, total);
  }
  /*
   * Never interned: build the marked result in place (no scratch copy).
   */
  int64_t p = rt_malloc((int64_t)((total + 1 + RT_STR_OWNED_SLACK) << 1) | 1);
  if (!p)
    return 0;
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_STR;
  *(int64_t *)((char *)(uintptr_t)p - 16) = ((int64_t)total << 1) | 1;
  memcpy((void *)(uintptr_t)p, a, a_len);
  memcpy((char *)(uintptr_t)p + a_len, b, b_len);
  ((char *)(uintptr_t)p)[total] = '\0';
  return p;
}

/*
 * A concatenation result: for small ones an equal interned string when one
 * exists, else a private string the table does not keep (computed strings would otherwise
 * fill the intern table for the life of the thread). Private ones carry a
 * mark that rt_free_local checks.
 * Computed small strings a thread may add to its intern table: shared
 * repeats stay cheap, while unique ones (`"frame=" + n`) cannot grow the
 * table without bound when no collector runs.
 */
#define RT_INTERN_COMPUTED_BUDGET 4096u
static NY_TLS uint32_t rt_intern_computed;

int64_t rt_alloc_concat_result(const char *s, size_t len) {
  if (len <= RT_SSO_MAX) {
    int64_t existing = rt_str_intern_lookup(s, len);
    if (existing)
      return existing;
    if (rt_intern_computed < RT_INTERN_COMPUTED_BUDGET) {
      ++rt_intern_computed;
      return rt_alloc_string_len(s, len);
    }
    int64_t small = rt_alloc_small_string_private(s, len);
    if (small)
      return small;
    return rt_alloc_string_len(s, len);
  }
  int64_t p = rt_malloc((int64_t)((len + 1 + RT_STR_OWNED_SLACK) << 1) | 1);
  if (!p)
    return 0;
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_STR;
  *(int64_t *)((char *)(uintptr_t)p - 16) = ((int64_t)len << 1) | 1;
  memcpy((void *)(uintptr_t)p, s, len);
  ((char *)(uintptr_t)p)[len] = '\0';
  return p;
}

int64_t rt_alloc_string(const char *s) {
  if (!s)
    return 0;
  return rt_alloc_string_len(s, strlen(s));
}

int rt_checked_cstr_len(const char *text, size_t max_bytes, size_t *out_len) {
  if (!text || !out_len || max_bytes == 0)
    return 0;
  uintptr_t base = (uintptr_t)text;
  if (base < 0x1000 || base > UINTPTR_MAX - max_bytes)
    return 0;

  size_t scanned = 0;
  while (scanned < max_bytes) {
    uintptr_t current = base + scanned;
    size_t page_left = 4096u - (current & 4095u);
    size_t chunk = max_bytes - scanned;
    if (chunk > page_left)
      chunk = page_left;
    if (chunk > 256u)
      chunk = 256u;

    if (rt_addr_readable_safe(current, chunk)) {
      const char *nul = memchr((const void *)current, '\0', chunk);
      if (nul) {
        *out_len = (size_t)(nul - text);
        return 1;
      }
      scanned += chunk;
      continue;
    }

    /*
     * The range may be inside a mapped page but outside an ASAN allocation.
     * Narrow to byte reads so a short, valid string before the poisoned tail
     * remains accepted without touching the inaccessible byte.
     */
    size_t i = 0;
    for (; i < chunk; ++i) {
      uintptr_t byte = current + i;
      if (!rt_addr_readable_safe(byte, 1))
        return 0;
      if (*(const char *)byte == '\0') {
        *out_len = scanned + i;
        return 1;
      }
    }
    scanned += i;
    if (i != chunk)
      return 0;
  }
  return 0;
}

/*
 * String literals of a native executable are globals in its image (ny_str_N:
 * a TAG_STR_CONST header, then the bytes). Generated code converts one with
 * rt_cstr_to_str at every use (dictionary keys, labels), which validated the
 * address, measured the string, hashed it and found the interned copy each
 * time. Remember literal -> interned string per thread until some string
 * leaves an intern table (g_rt_str_forget_gen); a hit still compares the
 * bytes, so a literal that was written to is converted again. The image is
 * mapped for the life of the process; JIT literals live in memory that can
 * be unmapped and reused, so only the program's own segments are cached.
 */
#define RT_LITERAL_CACHE 2048u
typedef struct {
  uintptr_t raw;
  int64_t str;
  uint64_t gen;
  size_t len;
} rt_literal_cache_entry_t;
static _Thread_local rt_literal_cache_entry_t rt_literal_cache[RT_LITERAL_CACHE];
#if defined(__linux__)
#include <link.h>
extern char __executable_start[] __attribute__((weak));
extern char _edata[] __attribute__((weak));
static uintptr_t rt_image_seg_lo[128], rt_image_seg_hi[128];
static _Atomic int rt_image_seg_state; /* 0 unknown, 1 busy, 2 ready */
static int rt_image_seg_n;
static bool rt_literal_object_stable(const char *name) {
  if (!name || !*name)
    return true;
  return strstr(name, "/jit/") != NULL;
}
static int rt_image_seg_collect(struct dl_phdr_info *info, size_t size,
                               void *data) {
  (void)size;
  (void)data;
  if (!rt_literal_object_stable(info->dlpi_name))
    return 0;
  for (int i = 0; i < info->dlpi_phnum && rt_image_seg_n < 128; ++i) {
    const ElfW(Phdr) *ph = &info->dlpi_phdr[i];
    if (ph->p_type != PT_LOAD || ph->p_memsz == 0)
      continue;
    uintptr_t lo = (uintptr_t)(info->dlpi_addr + ph->p_vaddr);
    rt_image_seg_lo[rt_image_seg_n] = lo;
    rt_image_seg_hi[rt_image_seg_n] = lo + (uintptr_t)ph->p_memsz;
    ++rt_image_seg_n;
  }
  return 0;
}
static void rt_image_seg_refresh(void) {
  int expected = 0;
  if (!atomic_compare_exchange_strong(&rt_image_seg_state, &expected, 1))
    return;
  rt_image_seg_n = 0;
  dl_iterate_phdr(rt_image_seg_collect, NULL);
  atomic_store_explicit(&rt_image_seg_state, 2, memory_order_release);
}
#endif

void rt_literal_cache_note_loaded(void) {
#if defined(__linux__)
  atomic_store_explicit(&rt_image_seg_state, 0, memory_order_release);
#endif
}

static bool rt_image_seg_contains(uintptr_t p) {
#if defined(__linux__)
  if (__executable_start && _edata && p >= (uintptr_t)__executable_start &&
      p < (uintptr_t)_edata)
    return true;
  if (atomic_load_explicit(&rt_image_seg_state, memory_order_acquire) != 2)
    rt_image_seg_refresh();
  if (atomic_load_explicit(&rt_image_seg_state, memory_order_acquire) != 2)
    return false;
  for (int i = 0; i < rt_image_seg_n; ++i)
    if (p >= rt_image_seg_lo[i] && p < rt_image_seg_hi[i])
      return true;
  return false;
#else
  (void)p;
  return false;
#endif
}

static int64_t rt_cstr_to_str_uncached(int64_t p_v);

static inline bool rt_literal_bytes_eq(const void *a, const void *b,
                                       size_t n) {
  const unsigned char *x = (const unsigned char *)a;
  const unsigned char *y = (const unsigned char *)b;
  while (n >= 8) {
    uint64_t xa, ya;
    memcpy(&xa, x, 8);
    memcpy(&ya, y, 8);
    if (xa != ya)
      return false;
    x += 8;
    y += 8;
    n -= 8;
  }
  if (n >= 4) {
    uint32_t xa, ya;
    memcpy(&xa, x, 4);
    memcpy(&ya, y, 4);
    if (xa != ya)
      return false;
    x += 4;
    y += 4;
    n -= 4;
  }
  if (n >= 2) {
    uint16_t xa, ya;
    memcpy(&xa, x, 2);
    memcpy(&ya, y, 2);
    if (xa != ya)
      return false;
    x += 2;
    y += 2;
    n -= 2;
  }
  if (n != 0 && *x != *y)
    return false;
  return true;
}

static int64_t rt_cstr_to_str_raw(int64_t raw) {
  /*
   * JIT string constants are not required to be word-aligned: LLVM may pass
   * the address of a byte string whose low bit is set.  Test readable-pointer
   * provenance before interpreting the low bit as Ny's integer tag.
   */
  bool readable = false;
  if (is_int(raw)) {
    if ((uintptr_t)raw <= NY_VALUE_PTR_MIN_ADDR ||
        !(readable = rt_addr_readable_safe((uintptr_t)raw, 1)))
      raw = rt_untag_v(raw);
  }
  if (!raw || (uintptr_t)raw <= NY_VALUE_PTR_MIN_ADDR)
    return NY_IMM_NIL;
  /*
   * C-string conversion is an ABI boundary: callers may pass a raw pointer
   * from an untyped value.  Validate the first byte and require a bounded NUL
   * terminator before handing it to the managed string allocator.
   */
  if (!readable && !rt_addr_readable_safe((uintptr_t)raw, 1))
    return NY_IMM_NIL;
  size_t n = 0;
  if (!rt_checked_cstr_len((const char *)(uintptr_t)raw, 1u << 20, &n))
    return NY_IMM_NIL;
  return rt_alloc_string_len((const char *)(uintptr_t)raw, n);
}

int64_t rt_cstr_to_str(int64_t p_v) {
  if (p_v == NY_IMM_NIL || p_v == 0)
    return NY_IMM_NIL;
  uintptr_t raw = (uintptr_t)p_v;
  rt_literal_cache_entry_t *e =
      &rt_literal_cache[(raw ^ (raw >> 9)) & (RT_LITERAL_CACHE - 1u)];
  if (e->raw == raw) {
    uint64_t gen =
        atomic_load_explicit(&g_rt_str_forget_gen, memory_order_acquire);
    if (e->gen == gen && ((const char *)raw)[e->len] == '\0' &&
        rt_literal_bytes_eq((const void *)raw, (const void *)(uintptr_t)e->str,
                            e->len))
      return e->str;
  }
  bool is_native = NY_NATIVE_IS(p_v);
  int64_t out;
  if (!is_native) {
    int64_t heap_v = rt_heap_object_ptr(p_v);
    if (heap_v) {
      if (is_v_str_managed(heap_v))
        return p_v;
    } else if (rt_is_sso_string(p_v)) {
      return p_v;
    }
    out = rt_cstr_to_str_raw(p_v);
  } else {
    out = rt_cstr_to_str_uncached(p_v);
  }
  /*
   * Only a literal whose result is its interned copy: then every call would
   * have returned this same string until it leaves the intern table.
   */
  if (out && out != p_v && !is_native && rt_image_seg_contains(raw)) {
    size_t n = rt_tagged_str_len(out);
    if (n <= RT_INTERN_MAX_LEN && ((const char *)raw)[n] == '\0' &&
        rt_literal_bytes_eq((const void *)raw, (const void *)(uintptr_t)out,
                            n)) {
      /*
       * Mark before checking that `out` is still interned: a removal after
       * this point advances the generation this entry is stored under.
       */
      uint64_t gen =
          atomic_load_explicit(&g_rt_str_forget_gen, memory_order_acquire);
      unsigned bit = rt_literal_str_bit(out);
      atomic_fetch_or_explicit(&g_rt_literal_str_bits[bit >> 6],
                               UINT64_C(1) << (bit & 63),
                               memory_order_acq_rel);
      if (rt_str_intern_lookup((const char *)raw, n) == out) {
        e->raw = raw;
        e->str = out;
        e->gen = gen;
        e->len = n;
      }
    }
  }
  return out;
}

/*
 * Counted variant for string literals that contain NUL bytes: strlen-based
 * rt_cstr_to_str stopped at the first NUL, so "\x00ab" had length 0.
 */
int64_t rt_cstr_to_str_len(int64_t p_v, int64_t n) {
  if (p_v == 0 || n < 0)
    return NY_IMM_NIL;
  return rt_alloc_string_len((const char *)(uintptr_t)p_v, (size_t)n);
}

static int64_t rt_cstr_to_str_uncached(int64_t p_v) {
  int64_t raw = p_v;
  bool native_candidate = NY_NATIVE_IS(p_v);
  /*
   * Raw pointers can share the native-handle marker bits, so prefer a
   * directly readable address.  FFI pointer results use the shifted native
   * representation; decode those only when the original word is not itself
   * readable.  The explicit cstr_to_str call authorizes reading the decoded
   * address, and the bounded terminator check below validates the contents.
   */
  if (native_candidate) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(p_v);
    if (!rt_addr_readable_safe((uintptr_t)p_v, 1) &&
        rt_addr_readable_safe((uintptr_t)decoded, 1))
      raw = decoded;
  }
  /*
   * C-string conversion is also used at statically-known `str` ABI
   * boundaries. A managed string can have marker bits that also match the
   * native-handle encoding, so after resolving any unreadable native handle,
   * validate the resulting pointer as a counted string before falling back
   * to NUL-terminated C-string handling.
   * `p_v` is also used for raw pointers to static LLVM string constants.
   * Header probing such a pointer can mistake adjacent constant data for a
   * tagged-string header. Managed strings and SSO values have explicit
   * runtime provenance; other readable addresses go through the C-string
   * conversion below.
   */
  {
    int64_t heap_v = rt_heap_object_ptr(raw);
    if (heap_v) {
      if (is_v_str_managed(heap_v))
        return raw;
    } else if (rt_is_sso_string(raw)) {
      return raw;
    }
  }
  return rt_cstr_to_str_raw(raw);
}

static void trace_print_loc(void) {
  print_trace_entry(g_trace_file, g_trace_line, g_trace_col, g_trace_func,
                    "[trace] ");
}

static void trace_record(int64_t file, int64_t line, int64_t col,
                         int64_t func) {
  g_trace_files[g_trace_idx] = file;
  g_trace_lines[g_trace_idx] = line;
  g_trace_cols[g_trace_idx] = col;
  g_trace_funcs[g_trace_idx] = func;
  g_trace_idx = (g_trace_idx + 1) % TRACE_RING;
  if (g_trace_len < TRACE_RING)
    g_trace_len++;
}

static size_t trace_repeat_threshold_from_env(void) {
  const char *raw = getenv("NYTRIX_TRACE_REPEAT_THRESHOLD");
  if (!raw || !*raw)
    return 1;
  char *end = NULL;
  unsigned long long value = strtoull(raw, &end, 10);
  if (end == raw || *end != '\0' || value == 0)
    return 1;
  if (value > SIZE_MAX)
    return SIZE_MAX;
  return (size_t)value;
}

void rt_trace_refresh_env(void) {
  g_trace_env_trace = ny_env_flag("NYTRIX_TRACE", false);
  g_trace_env_calls = ny_env_flag("NYTRIX_TRACE_CALLS", false);
  g_trace_env_values = ny_env_flag("NYTRIX_TRACE_VALUES", false);
  g_trace_env_verbose = ny_env_flag("NYTRIX_TRACE_VERBOSE", false);
  g_trace_env_index_read =
      ny_env_flag("NYTRIX_INDEX_READ_PARITY", false);
  g_trace_repeat_threshold = trace_repeat_threshold_from_env();
  const char *filter = getenv("NYTRIX_TRACE_FILTER");
  if (filter && *filter) {
    snprintf(g_trace_env_filter_buf, sizeof(g_trace_env_filter_buf), "%s",
             filter);
    g_trace_env_filter = g_trace_env_filter_buf;
  } else {
    g_trace_env_filter_buf[0] = '\0';
    g_trace_env_filter = NULL;
  }
  g_trace_env_ready = 1;
  g_index_read_probe_mode = g_trace_env_index_read ? 1 : 0;
}

static void trace_env_ensure(void) {
  if (!g_trace_env_ready)
    rt_trace_refresh_env();
}

static bool trace_env_enabled(const char *name) {
  trace_env_ensure();
  if (strcmp(name, "NYTRIX_TRACE") == 0)
    return g_trace_env_trace;
  if (strcmp(name, "NYTRIX_TRACE_CALLS") == 0)
    return g_trace_env_calls;
  if (strcmp(name, "NYTRIX_TRACE_VALUES") == 0)
    return g_trace_env_values;
  if (strcmp(name, "NYTRIX_TRACE_VERBOSE") == 0)
    return g_trace_env_verbose;
  if (strcmp(name, "NYTRIX_INDEX_READ_PARITY") == 0)
    return g_trace_env_index_read;
  return ny_env_flag(name, false);
}

static bool index_read_probe_enabled_raw(void) {
  if (g_index_read_probe_mode >= 0)
    return g_index_read_probe_mode != 0;
  g_index_read_probe_mode =
      trace_env_enabled("NYTRIX_INDEX_READ_PARITY") ? 1 : 0;
  return g_index_read_probe_mode != 0;
}

int64_t rt_index_read_probe_enabled(void) {
  return index_read_probe_enabled_raw() ? NY_IMM_TRUE : NY_IMM_FALSE;
}

int64_t rt_index_read_probe(int64_t tag, int64_t idx, int64_t path) {
  if (!index_read_probe_enabled_raw())
    return 0;
  int64_t raw_tag = is_int(tag) ? rt_untag_v(tag) : tag;
  int64_t raw_idx = is_int(idx) ? rt_untag_v(idx) : idx;
  int64_t raw_path = is_int(path) ? rt_untag_v(path) : path;
  const char *path_name = (raw_path == 1) ? "fast" : "slow";
  fprintf(stderr, "[parity:index] tag=%" PRId64 " index=%" PRId64 " path=%s\n",
          raw_tag, raw_idx, path_name);
  return 0;
}

static bool trace_locations_enabled(void) {
  return trace_env_enabled("NYTRIX_TRACE_VERBOSE");
}

static bool trace_values_enabled(void) {
  return trace_env_enabled("NYTRIX_TRACE_VALUES");
}

static bool trace_calls_enabled(void) {
  return trace_env_enabled("NYTRIX_TRACE_CALLS") || trace_values_enabled() ||
         trace_locations_enabled();
}

static bool trace_filter_matches_token(const char *func, size_t fnlen,
                                       const char *tok, size_t toklen) {
  if (!func || !tok || toklen == 0)
    return false;
  if (toklen == 1 && tok[0] == '*')
    return true;
  if (toklen > 1 && tok[toklen - 1] == '*') {
    toklen--;
    return fnlen >= toklen && strncmp(func, tok, toklen) == 0;
  }
  for (size_t i = 0; i + toklen <= fnlen; ++i) {
    if (memcmp(func + i, tok, toklen) == 0)
      return true;
  }
  return false;
}

static bool trace_filter_allows(int64_t func) {
  trace_env_ensure();
  const char *filter = g_trace_env_filter;
  if (!filter || !*filter)
    return true;
  if (!is_v_str(func))
    return false;
  const char *fn = (const char *)(uintptr_t)func;
  size_t fnlen = rt_tagged_str_len(func);
  const char *p = filter;
  while (*p) {
    while (*p && (isspace((unsigned char)*p) || *p == ','))
      p++;
    const char *start = p;
    while (*p && !isspace((unsigned char)*p) && *p != ',')
      p++;
    size_t toklen = (size_t)(p - start);
    if (trace_filter_matches_token(fn, fnlen, start, toklen))
      return true;
  }
  return false;
}

static bool trace_should_print_func(int64_t func) {
  if (g_trace_suspended)
    return false;
  if (!trace_env_enabled("NYTRIX_TRACE") && !g_trace_requested)
    return false;
  if (trace_is_internal_helper(func))
    return false;
  return trace_filter_allows(func);
}

static void trace_print_indent(size_t depth) {
  size_t spaces = depth * 2;
  if (spaces > 40)
    spaces = 40;
  for (size_t i = 0; i < spaces; ++i)
    fputc(' ', stderr);
}

/*
 * Runtime call tracing can visit the same helper thousands of times in a
 * tight loop or a deep recursion, and the unwinding return records repeat
 * the same way.  Keep the first record of a run, collapse immediately
 * adjacent identical records (calls keyed on function and location, returns
 * also on the rendered value), and flush the total count before a different
 * record so call nesting stays readable.  A run that spans several stack
 * depths is a recursion, which is reported with its depth range instead of
 * one line per level.
 */

typedef struct {
  char *data;
  size_t len, cap;
} trace_str_t;

static void trace_str_addf(trace_str_t *s, const char *fmt, ...) {
  if (!s)
    return;
  va_list ap;
  va_start(ap, fmt);
  va_list copy;
  va_copy(copy, ap);
  int need = vsnprintf(NULL, 0, fmt, copy);
  va_end(copy);
  if (need < 0) {
    va_end(ap);
    return;
  }
  if (s->len + (size_t)need + 1 > s->cap) {
    size_t cap = s->cap ? s->cap : 128;
    while (cap < s->len + (size_t)need + 1)
      cap *= 2;
    char *grown = realloc(s->data, cap);
    if (!grown) {
      va_end(ap);
      return;
    }
    s->data = grown;
    s->cap = cap;
  }
  vsnprintf(s->data + s->len, (size_t)need + 1, fmt, ap);
  s->len += (size_t)need;
  va_end(ap);
}

static trace_str_t g_trace_pending; /* record under construction */
static bool g_trace_pending_open;
static int g_trace_pending_kind; /* 0 = call, 1 = return */
static size_t g_trace_pending_depth;

static trace_str_t g_trace_run_msg; /* last committed record message */
static int g_trace_run_kind;
static size_t g_trace_run_min_depth;
static size_t g_trace_run_max_depth;
static size_t g_trace_run_repeats;
static bool g_trace_run_valid;
static bool g_trace_run_flush_registered;

static const char *trace_run_kind_word(int kind) {
  return kind == 0 ? "call" : "return";
}

static void trace_flush_run(void) {
  if (!g_trace_run_valid) {
    g_trace_run_repeats = 0;
    return;
  }
  if (g_trace_run_repeats) {
    size_t total = g_trace_run_repeats + 1;
    if (total < g_trace_repeat_threshold) {
      for (size_t i = 0; i < g_trace_run_repeats; ++i) {
        trace_print_indent(g_trace_run_max_depth);
        fprintf(stderr, "%s\n", g_trace_run_msg.data);
      }
      g_trace_run_repeats = 0;
      g_trace_run_valid = false;
      return;
    }
    trace_print_indent(g_trace_run_max_depth);
    if (g_trace_run_max_depth != g_trace_run_min_depth)
      fprintf(stderr,
              "[trace] ... previous %s repeated x%zu (recursive, "
              "depth %zu..%zu)\n",
              trace_run_kind_word(g_trace_run_kind), total,
              g_trace_run_min_depth, g_trace_run_max_depth);
    else
      fprintf(stderr, "[trace] ... previous %s repeated x%zu\n",
              trace_run_kind_word(g_trace_run_kind), total);
  }
  g_trace_run_repeats = 0;
  g_trace_run_valid = false;
}

static void trace_commit_pending(void) {
  if (!g_trace_pending_open)
    return;
  g_trace_pending_open = false;
  bool same = g_trace_run_valid && g_trace_run_kind == g_trace_pending_kind &&
              g_trace_run_msg.len == g_trace_pending.len &&
              (g_trace_pending.len == 0 ||
               memcmp(g_trace_run_msg.data, g_trace_pending.data,
                      g_trace_pending.len) == 0);
  if (same) {
    ++g_trace_run_repeats;
    if (g_trace_pending_depth < g_trace_run_min_depth)
      g_trace_run_min_depth = g_trace_pending_depth;
    if (g_trace_pending_depth > g_trace_run_max_depth)
      g_trace_run_max_depth = g_trace_pending_depth;
    g_trace_pending.len = 0;
    return;
  }
  trace_flush_run();
  trace_print_indent(g_trace_pending_depth);
  if (g_trace_pending.len)
    fwrite(g_trace_pending.data, 1, g_trace_pending.len, stderr);
  fputc('\n', stderr);
  trace_str_t tmp = {0};
  trace_str_addf(&tmp, "%.*s", (int)g_trace_pending.len, g_trace_pending.data);
  free(g_trace_run_msg.data);
  g_trace_run_msg = tmp;
  g_trace_run_kind = g_trace_pending_kind;
  g_trace_run_min_depth = g_trace_pending_depth;
  g_trace_run_max_depth = g_trace_pending_depth;
  g_trace_run_repeats = 0;
  g_trace_run_valid = true;
  g_trace_pending.len = 0;
}

/*
 * Per-function call counts for the end-of-run "top calls" summary.
 */
#define NY_TRACE_TOP_MAX 256
typedef struct {
  char name[96];
  size_t count;
  uint64_t inclusive_ns;
  uint64_t exclusive_ns;
  uint64_t cpu_ns;
  uint64_t exclusive_cpu_ns;
  uint64_t sampled_rss_delta_bytes;
  uint64_t sampled_rss_peak_bytes;
  uint64_t allocations;
} ny_trace_top_t;
static ny_trace_top_t g_trace_tops[NY_TRACE_TOP_MAX];
static size_t g_trace_top_len;
static atomic_flag g_trace_profile_lock = ATOMIC_FLAG_INIT;
static atomic_int g_trace_profile_active = -1;

static bool ny_trace_profile_enabled(void) {
  int active =
      atomic_load_explicit(&g_trace_profile_active, memory_order_relaxed);
  if (active < 0) {
    const char *env = getenv("NYTRIX_PROFILER");
    int initial = env && *env && strcmp(env, "0") != 0 ? 1 : 0;
    int expected = -1;
    atomic_compare_exchange_strong_explicit(&g_trace_profile_active, &expected,
                                            initial, memory_order_relaxed,
                                            memory_order_relaxed);
    active =
        atomic_load_explicit(&g_trace_profile_active, memory_order_relaxed);
  }
  return active != 0;
}

static void ny_trace_profile_lock(void) {
  while (atomic_flag_test_and_set_explicit(&g_trace_profile_lock,
                                           memory_order_acquire)) {
  }
}

static void ny_trace_profile_unlock(void) {
  atomic_flag_clear_explicit(&g_trace_profile_lock, memory_order_release);
}

static uint64_t ny_trace_profile_now(void) {
  extern int64_t rt_ticks_ns(void);
  int64_t now = rt_ticks_ns();
  if (is_int(now))
    now = rt_untag_v(now);
  return now > 0 ? (uint64_t)now : 0;
}

static uint64_t ny_trace_profile_rss_bytes(void) {
#ifdef __linux__
  FILE *statm = fopen("/proc/self/statm", "r");
  unsigned long total_pages = 0, resident_pages = 0;
  if (statm) {
    int ok = fscanf(statm, "%lu %lu", &total_pages, &resident_pages);
    fclose(statm);
    if (ok == 2) {
      long page_size = sysconf(_SC_PAGESIZE);
      if (page_size > 0)
        return (uint64_t)resident_pages * (uint64_t)page_size;
    }
  }
#else
  (void)0;
#endif
  return 0;
}

static uint64_t ny_trace_profile_cpu_now(void) {
#if defined(CLOCK_THREAD_CPUTIME_ID)
  struct timespec ts;
  if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0)
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
#endif
  return (uint64_t)((double)clock() * (1000000000.0 / CLOCKS_PER_SEC));
}

static int ny_trace_top_cmp(const void *pa, const void *pb) {
  const ny_trace_top_t *a = pa, *b = pb;
  const char *mode = getenv("NYTRIX_PROFILE_MODE");
  if (mode && strcmp(mode, "verbose") == 0) {
    if (a->count != b->count)
      return a->count > b->count ? -1 : 1;
  } else {
    if (a->exclusive_cpu_ns != b->exclusive_cpu_ns)
      return a->exclusive_cpu_ns > b->exclusive_cpu_ns ? -1 : 1;
  }
  return strcmp(a->name, b->name);
}

/*
 * Trace names cross the same tagged/native string boundary as ordinary
 * callable arguments.  Keep that representation normalization in one place
 * so counters and human-readable trace output cannot disagree.
 */
static bool ny_trace_string_view(int64_t value, const char **out,
                                 size_t *out_len) {
  if (!out || !out_len || !value)
    return false;
  if (is_v_str(value)) {
    *out = (const char *)(uintptr_t)value;
    *out_len = rt_tagged_str_len(value);
    return true;
  }
  if (NY_NATIVE_IS(value) && NY_NATIVE_DECODE(value) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    if (rt_native_is_str(decoded))
      value = decoded;
  }
  if (!rt_native_is_str(value))
    return false;
  *out = (const char *)(uintptr_t)value;
  *out_len = (size_t)rt_cstr_len(value);
  return true;
}

static void ny_trace_top_summary(void) {
  ny_trace_profile_lock();
  if (!g_trace_top_len) {
    ny_trace_profile_unlock();
    return;
  }
  qsort(g_trace_tops, g_trace_top_len, sizeof(*g_trace_tops), ny_trace_top_cmp);
  fprintf(stderr, "[trace] hottest frames (top %zu of %zu): ",
          g_trace_top_len < 10 ? g_trace_top_len : (size_t)10, g_trace_top_len);
  size_t n = g_trace_top_len < 10 ? g_trace_top_len : (size_t)10;
  for (size_t i = 0; i < n; ++i)
    fprintf(stderr, "%s%s=%zu%s", i ? ", " : "", g_trace_tops[i].name,
            g_trace_tops[i].count, i + 1 < n ? "" : "\n");
  for (size_t i = n; i < g_trace_top_len; ++i) {
    if (g_trace_tops[i].count != g_trace_tops[n - 1].count)
      break;
    fprintf(stderr, ", %s=%zu", g_trace_tops[i].name, g_trace_tops[i].count);
  }
  if (n)
    fputc('\n', stderr);
  if (getenv("NYTRIX_PROFILER")) {
    const char *mode = getenv("NYTRIX_PROFILE_MODE");
    size_t limit = mode && strcmp(mode, "verbose") == 0   ? g_trace_top_len
                   : mode && strcmp(mode, "compact") == 0 ? 5
                                                          : 12;
    if (limit > g_trace_top_len)
      limit = g_trace_top_len;
    fprintf(stderr,
            "[profile] mode=%s sort=%s function calls wall_inclusive_ns "
            "wall_exclusive_ns thread_cpu_ns thread_cpu_exclusive_ns "
            "allocator_calls sampled_rss_delta_bytes sampled_rss_peak_bytes\n",
            mode ? mode : "smart",
            mode && strcmp(mode, "verbose") == 0 ? "calls" : "exclusive_cpu");
    for (size_t i = 0; i < limit; ++i)
      fprintf(stderr,
              "[profile] %s %zu %" PRIu64 " %" PRIu64 " %" PRIu64 " %" PRIu64
              " %" PRIu64 " %" PRIu64 " %" PRIu64 "\n",
              g_trace_tops[i].name, g_trace_tops[i].count,
              g_trace_tops[i].inclusive_ns, g_trace_tops[i].exclusive_ns,
              g_trace_tops[i].cpu_ns, g_trace_tops[i].exclusive_cpu_ns,
              g_trace_tops[i].allocations,
              g_trace_tops[i].sampled_rss_delta_bytes,
              g_trace_tops[i].sampled_rss_peak_bytes);
  }
  ny_trace_profile_unlock();
}

static size_t ny_trace_top_record(int64_t func) {
  const char *fn = NULL;
  size_t fnlen = 0;
  if (!ny_trace_string_view(func, &fn, &fnlen))
    return SIZE_MAX;
  if (fnlen >= sizeof(g_trace_tops[0].name))
    fnlen = sizeof(g_trace_tops[0].name) - 1;
  for (size_t i = 0; i < g_trace_top_len; ++i) {
    if (strncmp(g_trace_tops[i].name, fn, fnlen) == 0 &&
        g_trace_tops[i].name[fnlen] == '\0') {
      ++g_trace_tops[i].count;
      return i;
    }
  }
  if (g_trace_top_len < NY_TRACE_TOP_MAX) {
    ny_trace_top_t *e = &g_trace_tops[g_trace_top_len++];
    memcpy(e->name, fn, fnlen);
    e->name[fnlen] = '\0';
    e->count = 1;
    return g_trace_top_len - 1;
  }
  return SIZE_MAX;
}

int64_t rt_trace_count(int64_t func) {
  const char *name = NULL;
  size_t name_len = 0;
  if (!ny_trace_string_view(func, &name, &name_len))
    return rt_tag_v(0);
  ny_trace_profile_lock();
  for (size_t i = 0; i < g_trace_top_len; ++i) {
    if (strlen(g_trace_tops[i].name) == name_len &&
        memcmp(g_trace_tops[i].name, name, name_len) == 0) {
      int64_t result = rt_tag_v((int64_t)g_trace_tops[i].count);
      ny_trace_profile_unlock();
      return result;
    }
  }
  ny_trace_profile_unlock();
  return rt_tag_v(0);
}

static int64_t rt_trace_profile_metric(int64_t func, unsigned metric) {
  const char *name = NULL;
  size_t name_len = 0;
  if (!ny_trace_string_view(func, &name, &name_len))
    return rt_tag_v(0);
  int64_t result = 0;
  ny_trace_profile_lock();
  for (size_t i = 0; i < g_trace_top_len; ++i) {
    ny_trace_top_t *entry = &g_trace_tops[i];
    if (strlen(entry->name) != name_len ||
        memcmp(entry->name, name, name_len) != 0)
      continue;
    uint64_t value = metric == 0   ? entry->inclusive_ns
                     : metric == 1 ? entry->exclusive_ns
                     : metric == 3 ? entry->cpu_ns
                     : metric == 4 ? entry->exclusive_cpu_ns
                     : metric == 5 ? entry->sampled_rss_delta_bytes
                     : metric == 6 ? entry->sampled_rss_peak_bytes
                                   : entry->allocations;
    result = rt_tag_v((int64_t)(value > INT64_MAX ? INT64_MAX : value));
    break;
  }
  ny_trace_profile_unlock();
  return result;
}

int64_t rt_trace_inclusive_ns(int64_t func) {
  return rt_trace_profile_metric(func, 0);
}
int64_t rt_trace_exclusive_ns(int64_t func) {
  return rt_trace_profile_metric(func, 1);
}
int64_t rt_trace_cpu_ns(int64_t func) {
  return rt_trace_profile_metric(func, 3);
}
int64_t rt_trace_exclusive_cpu_ns(int64_t func) {
  return rt_trace_profile_metric(func, 4);
}
int64_t rt_trace_sampled_rss_delta(int64_t func) {
  return rt_trace_profile_metric(func, 5);
}
int64_t rt_trace_sampled_rss_peak(int64_t func) {
  return rt_trace_profile_metric(func, 6);
}
int64_t rt_trace_allocations(int64_t func) {
  return rt_trace_profile_metric(func, 2);
}

int64_t rt_trace_inclusive_ns_raw(int64_t func) {
  int64_t value = rt_trace_inclusive_ns(func);
  return is_int(value) ? rt_untag_v(value) : value;
}
int64_t rt_trace_exclusive_ns_raw(int64_t func) {
  int64_t value = rt_trace_exclusive_ns(func);
  return is_int(value) ? rt_untag_v(value) : value;
}
int64_t rt_trace_cpu_ns_raw(int64_t func) {
  int64_t value = rt_trace_cpu_ns(func);
  return is_int(value) ? rt_untag_v(value) : value;
}
int64_t rt_trace_exclusive_cpu_ns_raw(int64_t func) {
  int64_t value = rt_trace_exclusive_cpu_ns(func);
  return is_int(value) ? rt_untag_v(value) : value;
}
int64_t rt_trace_sampled_rss_delta_raw(int64_t func) {
  int64_t value = rt_trace_sampled_rss_delta(func);
  return is_int(value) ? rt_untag_v(value) : value;
}
int64_t rt_trace_sampled_rss_peak_raw(int64_t func) {
  int64_t value = rt_trace_sampled_rss_peak(func);
  return is_int(value) ? rt_untag_v(value) : value;
}
int64_t rt_trace_allocations_raw(int64_t func) {
  int64_t value = rt_trace_allocations(func);
  return is_int(value) ? rt_untag_v(value) : value;
}

void rt_trace_profile_write(FILE *out) {
  if (!out)
    return;
  ny_trace_profile_lock();
  fprintf(out, "runtime.profile.format=nytrix-function-v2\n");
  for (size_t i = 0; i < g_trace_top_len; ++i)
    fprintf(
        out,
        "runtime.profile function=%s calls=%zu inclusive_ns=%" PRIu64
        " exclusive_ns=%" PRIu64 " cpu_ns=%" PRIu64 " exclusive_cpu_ns=%" PRIu64
        " allocations=%" PRIu64 " sampled_rss_delta_bytes=%" PRIu64
        " sampled_rss_peak_bytes=%" PRIu64 "\n",
        g_trace_tops[i].name, g_trace_tops[i].count,
        g_trace_tops[i].inclusive_ns, g_trace_tops[i].exclusive_ns,
        g_trace_tops[i].cpu_ns, g_trace_tops[i].exclusive_cpu_ns,
        g_trace_tops[i].allocations, g_trace_tops[i].sampled_rss_delta_bytes,
        g_trace_tops[i].sampled_rss_peak_bytes);
  ny_trace_profile_unlock();
}

int64_t rt_trace_count_raw(int64_t func) {
  int64_t value = rt_trace_count(func);
  return is_int(value) ? rt_untag_v(value) : value;
}

int64_t rt_trace_reset(void) {
  atomic_store_explicit(&g_trace_profile_active, 1, memory_order_relaxed);
  ny_trace_profile_lock();
  memset(g_trace_tops, 0, sizeof(g_trace_tops));
  g_trace_top_len = 0;
  for (size_t i = 0; i < g_cs_depth; ++i) {
    g_trace_profile_index[i] = SIZE_MAX;
    g_trace_profile_child_ns[i] = 0;
  }
  ny_trace_profile_unlock();
  return rt_tag_v(0);
}

int64_t rt_trace_reset_raw(void) { return rt_untag_v(rt_trace_reset()); }

static void trace_print_call(int64_t file, int64_t line, int64_t func,
                             size_t depth) {
  if (!g_trace_run_flush_registered) {
    atexit(trace_flush_run);
    atexit(ny_trace_top_summary);
    g_trace_run_flush_registered = true;
  }
  const char *c1 = color_mode ? clr(NY_CLR_CYAN) : "";
  const char *c2 = color_mode ? clr(NY_CLR_GRAY) : "";
  const char *fnc = color_mode ? clr(NY_CLR_YELLOW) : "";
  const char *rs = color_mode ? clr(NY_CLR_RESET) : "";
  g_trace_pending_kind = 0;
  g_trace_pending_depth = depth;
  g_trace_pending.len = 0;
  g_trace_pending_open = true;
  trace_str_addf(&g_trace_pending, "%s[trace]%s -> ", c1, rs);
  const char *fn = NULL;
  size_t fnlen = 0;
  if (ny_trace_string_view(func, &fn, &fnlen)) {
    trace_str_addf(&g_trace_pending, "%s%.*s%s", fnc, (int)fnlen, fn, rs);
  } else {
    trace_str_addf(&g_trace_pending, "<anon>");
  }
  const char *fname = NULL;
  size_t flen = 0;
  if (ny_trace_string_view(file, &fname, &flen)) {
    long l = (long)(is_int(line) ? rt_untag_v(line) : line);
    trace_str_addf(&g_trace_pending, " %s@ %.*s:%ld%s", c2, (int)flen, fname, l,
                   rs);
  }
  trace_commit_pending();
}

static void trace_print_return_prefix(int64_t func, size_t depth) {
  const char *c1 = color_mode ? clr(NY_CLR_CYAN) : "";
  const char *fnc = color_mode ? clr(NY_CLR_YELLOW) : "";
  const char *rs = color_mode ? clr(NY_CLR_RESET) : "";
  g_trace_pending_kind = 1;
  g_trace_pending_depth = depth;
  g_trace_pending.len = 0;
  g_trace_pending_open = true;
  trace_str_addf(&g_trace_pending, "%s[trace]%s <- ", c1, rs);
  const char *fn = NULL;
  size_t fnlen = 0;
  if (ny_trace_string_view(func, &fn, &fnlen)) {
    trace_str_addf(&g_trace_pending, "%s%.*s%s", fnc, (int)fnlen, fn, rs);
  } else {
    trace_str_addf(&g_trace_pending, "<anon>");
  }
}

static void trace_print_return_raw_suffix(const char *value, size_t len) {
  if (value && len > 0)
    trace_str_addf(&g_trace_pending, " = %.*s", (int)len, value);
  trace_commit_pending();
}

static void trace_print_return_tagged_value(int64_t v) {
  extern int64_t rt_to_str(int64_t v);
  int64_t s_obj = rt_to_str(v);
  if (!is_v_str(s_obj)) {
    trace_print_return_raw_suffix("<value>", 7);
    return;
  }
  const char *s = (const char *)(uintptr_t)s_obj;
  size_t len = rt_tagged_str_len(s_obj);
  trace_print_return_raw_suffix(s, len);
}

static void trace_print_return_i64_value(int64_t v, bool is_unsigned) {
  char buf[64];
  int len = is_unsigned ? snprintf(buf, sizeof(buf), "%" PRIu64, (uint64_t)v)
                        : snprintf(buf, sizeof(buf), "%" PRId64, v);
  if (len < 0)
    len = 0;
  trace_print_return_raw_suffix(buf, (size_t)len);
}

static void trace_print_return_bool_value(int64_t v) {
  trace_print_return_raw_suffix(v ? "true" : "false", v ? 4 : 5);
}

static void trace_print_return_ptr_value(int64_t v) {
  char buf[64];
  int len = snprintf(buf, sizeof(buf), "0x%" PRIx64, (uint64_t)v);
  if (len < 0)
    len = 0;
  trace_print_return_raw_suffix(buf, (size_t)len);
}

static void trace_print_return_f64_bits_value(int64_t bits) {
  char buf[96];
  double d = 0.0;
  uint64_t u = (uint64_t)bits;
  memcpy(&d, &u, sizeof(d));
  int len = snprintf(buf, sizeof(buf), "%g", d);
  if (len < 0)
    len = 0;
  trace_print_return_raw_suffix(buf, (size_t)len);
}

int64_t rt_globals_get(void) {
  if (!ny_native_dict_ptr(rt_globals_ptr))
    rt_globals_ptr = ny_native_dict_create(16, false);
  return rt_globals_ptr;
}
int64_t rt_globals_set(int64_t p) {
  rt_globals_ptr = p;
  return p;
}

int64_t rt_fix_fn_ptr_with_hint(int64_t fn, uintptr_t code_hint) {
  if (!fn || !is_ptr(fn))
    return fn;
#if UINTPTR_MAX > 0xffffffff
  uint64_t raw = (uint64_t)fn;
  uint64_t hi = raw >> 32;
  if (hi == 0ULL || hi == 0xffffffffULL) {
    uint64_t hint_hi = ((uint64_t)code_hint) >> 32;
    if (hint_hi != 0ULL && hint_hi != 0xffffffffULL) {
      uint64_t fixed = (hint_hi << 32) | (raw & 0xffffffffULL);
      if (fixed != raw && rt_addr_readable((uintptr_t)fixed, 1))
        return (int64_t)fixed;
    }
  }
#endif
  return fn;
}

int64_t rt_fix_fn_ptr(int64_t fn) {
  return rt_fix_fn_ptr_with_hint(fn, (uintptr_t)__builtin_return_address(0));
}

void rt_thread_stacks_release(void) {
  free(g_defer_stack.data);
  g_defer_stack = (defer_vec){0};
  free(g_panic_env_stack.data);
  g_panic_env_stack = (panic_env_vec){0};
}

int64_t rt_push_defer(int64_t fn, int64_t env) {
  /*
   * Defer callbacks arrive as raw machine-code addresses.  Function symbols
   * are not guaranteed to have the low tag bit clear, so the language-value
   * `is_ptr` predicate can silently discard valid callbacks at odd addresses.
   * Validate this API's raw function-pointer contract directly.
   */
  fn = (uintptr_t)fn > NY_VALUE_PTR_MIN_ADDR && !NY_DYNAMIC_CALLABLE_IS(fn)
           ? rt_fix_fn_ptr(fn)
           : 0;
  vec_push(&g_defer_stack, ((defer_t){fn, env, 0}));
  return 0;
}

/*
 * Like rt_push_defer, for an environment built for this registration only
 * (native lowering of a capturing `defer`): it is freed once the body has
 * run. The NYIR VM pops through rt_defer_pop_raw and keeps it.
 */
int64_t rt_push_defer_owned(int64_t fn, int64_t env) {
  rt_push_defer(fn, env);
  if (env && g_defer_stack.len > 0)
    g_defer_stack.data[g_defer_stack.len - 1].owned = 1;
  return 0;
}

static inline void rt_defer_run(defer_t d) {
  int64_t (*f)(int64_t) = (int64_t (*)(int64_t))d.fn;
  if (f)
    f(d.env);
  if (d.owned)
    rt_free(d.env);
}

int64_t rt_pop_run_defer(void) {
  if (g_defer_stack.len > 0)
    rt_defer_run(g_defer_stack.data[--g_defer_stack.len]);
  return 0;
}

int64_t rt_run_defers_to(int64_t target_len_v) {
  size_t target_len =
      (size_t)(is_int(target_len_v) ? (target_len_v >> 1) : target_len_v);
  while (g_defer_stack.len > target_len)
    rt_defer_run(g_defer_stack.data[--g_defer_stack.len]);
  return 0;
}

int64_t rt_defer_len(void) { return (int64_t)g_defer_stack.len; }

int rt_defer_pop_raw(int64_t *fn_out, int64_t *env_out) {
  if (g_defer_stack.len == 0)
    return 0;
  defer_t d = g_defer_stack.data[--g_defer_stack.len];
  if (fn_out)
    *fn_out = d.fn;
  if (env_out)
    *env_out = d.env;
  return 1;
}

int64_t rt_set_panic_env(void *env_ptr) {
  panic_env_t pe = {(NY_JMP_BUF *)env_ptr, g_defer_stack.len};
  vec_push(&g_panic_env_stack, pe);
  return 0;
}

int64_t rt_clear_panic_env(void) {
  if (g_panic_env_stack.len > 0) {
    g_panic_env_stack.len--;
  }
  return 0;
}

int64_t rt_jmpbuf_size(void) { return rt_tag_v((int64_t)sizeof(NY_JMP_BUF)); }
int64_t rt_jmpbuf_align(void) {
  return rt_tag_v((int64_t)_Alignof(NY_JMP_BUF));
}
int64_t rt_get_panic_val(void) { return g_panic_value; }

/*
 * The NYIR VM's language-panic protocol records the payload of a compiled
 * rt_panic raise without executing the runtime's longjmp (the interpreter
 * unwinds to the enclosing try instead).
 */
void rt_set_panic_val(int64_t value) { g_panic_value = value; }

int rt_current_panic_defer_target(int64_t *target) {
  if (g_panic_env_stack.len == 0)
    return 0;
  panic_env_t pe = g_panic_env_stack.data[g_panic_env_stack.len - 1];
  if (target)
    *target = (int64_t)((pe.defer_base << 1) | 1);
  return 1;
}

int64_t rt_trace_loc(int64_t file, int64_t line, int64_t col) {
  g_trace_file = file;
  g_trace_line = line;
  g_trace_col = col;
  if (g_trace_suspended)
    return rt_tag_v(0);
  trace_record(file, line, col, g_trace_func);
  if (trace_locations_enabled() && is_v_str(g_trace_func) &&
      trace_should_print_func(g_trace_func))
    trace_print_loc();
  return rt_tag_v(0);
}

int64_t rt_trace_func(int64_t name) {
  g_trace_func = name;
  return rt_tag_v(0);
}

/*
 * Raw NYIR adapters for the diagnostics builtins.  The native path compares
 * their results against plain integers ("__trace_func(...) == 0"), while the
 * VM consumes the tagged variants above; untagging keeps both ABIs honest.
 */
int64_t rt_trace_func_raw(int64_t name) {
  return rt_untag_v(rt_trace_func(name));
}

int64_t rt_trace_loc_raw(int64_t file, int64_t line, int64_t col) {
  return rt_untag_v(rt_trace_loc(file, line, col));
}

int64_t rt_trace_enter(int64_t func, int64_t file, int64_t line);

int64_t rt_trace_enter_raw(int64_t func, int64_t file, int64_t line) {
  return rt_untag_v(rt_trace_enter(func, file, line));
}

int64_t rt_print_flush_raw(void) { return rt_untag_v(rt_print_flush()); }

int64_t rt_trace_last_file(void) { return g_trace_file; }
int64_t rt_trace_last_line(void) { return g_trace_line; }
int64_t rt_trace_last_col(void) { return g_trace_col; }
int64_t rt_trace_last_func(void) { return g_trace_func; }

static void print_rt_snippet(int64_t file_ptr, int64_t line_ptr,
                             int64_t col_ptr) {
  if (!is_v_str(file_ptr))
    return;
  const char *file = (const char *)(uintptr_t)file_ptr;
  int64_t line = is_int(line_ptr) ? rt_untag_v(line_ptr) : line_ptr;
  int64_t col = is_int(col_ptr) ? rt_untag_v(col_ptr) : col_ptr;
  if (line <= 0)
    return;

  FILE *f = fopen(file, "r");
  if (!f)
    return;

  char buf[1024];
  int curr = 1;
  while (curr < line && fgets(buf, sizeof(buf), f)) {
    curr++;
  }

  if (curr == line && fgets(buf, sizeof(buf), f)) {
    size_t blen = strlen(buf);
    while (blen > 0 && (buf[blen - 1] == '\n' || buf[blen - 1] == '\r' ||
                        buf[blen - 1] == ' ')) {
      buf[--blen] = '\0';
    }

    const char *gray = color_mode ? clr(NY_CLR_GRAY) : "";
    const char *red = color_mode ? clr(NY_CLR_RED) : "";
    const char *rs = color_mode ? clr(NY_CLR_RESET) : "";

    fprintf(stderr, "%s%4d | %s%s\n", gray, (int)line, rs, buf);
    fprintf(stderr, "%s     | %s", gray, rs);
    for (int i = 1; i < col; i++) {
      if (i <= (int)blen && buf[i - 1] == '\t')
        fputc('\t', stderr);
      else
        fputc(' ', stderr);
    }
    fprintf(stderr, "%s^%s\n", red, rs);
  }
  fclose(f);
}

int64_t rt_trace_dump(int64_t count) {
  if (g_trace_len == 0)
    return rt_tag_v(0);
  size_t want = (size_t)(is_int(count) ? rt_untag_v(count) : count);
  if (want == 0 || want > g_trace_len)
    want = g_trace_len;

  for (size_t i = 0; i < want; i++) {
    size_t idx = (g_trace_idx + TRACE_RING - 1 - i) % TRACE_RING;
    print_trace_entry(g_trace_files[idx], g_trace_lines[idx], g_trace_cols[idx],
                      g_trace_funcs[idx], "  at ");
  }
  return rt_tag_v(0);
}

int64_t rt_trace_get_frames(int64_t *f, int64_t *l, int64_t *c, int64_t *fn,
                            int count) {
  if (g_trace_len == 0)
    return 0;
  int want = count;
  if (want > (int)g_trace_len)
    want = (int)g_trace_len;
  for (int i = 0; i < want; i++) {
    int idx = (int)((g_trace_idx + TRACE_RING - 1 - i) % TRACE_RING);
    f[i] = g_trace_files[idx];
    l[i] = g_trace_lines[idx];
    c[i] = g_trace_cols[idx];
    fn[i] = g_trace_funcs[idx];
  }
  return (int64_t)want;
}

int64_t rt_trace_enter(int64_t func, int64_t file, int64_t line) {
  g_trace_func = func;
  g_trace_file = file;
  g_trace_line = line;
  g_trace_col = 1;
  if (g_trace_suspended)
    return rt_tag_v(0);
  /*
   * Counters are an observability primitive, not a rendering side effect:
   * record every entered frame even when call-line output is disabled or
   * filtered.
   */
  size_t profile_index = SIZE_MAX;
  ny_trace_profile_lock();
  profile_index = ny_trace_top_record(func);
  ny_trace_profile_unlock();
  trace_record(file, line, 1, func);

  if (g_cs_depth < CALL_STACK_MAX) {
    g_cs_files[g_cs_depth] = file;
    g_cs_lines[g_cs_depth] = line;
    g_cs_funcs[g_cs_depth] = func;
    g_trace_arg_counts[g_cs_depth] = 0;
    bool profile_enabled = ny_trace_profile_enabled();
    g_trace_profile_index[g_cs_depth] =
        profile_enabled ? profile_index : SIZE_MAX;
    g_trace_profile_start[g_cs_depth] =
        profile_enabled ? ny_trace_profile_now() : 0;
    g_trace_profile_cpu_start[g_cs_depth] =
        profile_enabled ? ny_trace_profile_cpu_now() : 0;
    g_trace_profile_rss_start[g_cs_depth] =
        profile_enabled && (++g_trace_profile_rss_sample_counter % 256) == 0
            ? ny_trace_profile_rss_bytes()
            : 0;
    g_trace_profile_child_ns[g_cs_depth] = 0;
    g_trace_profile_child_cpu_ns[g_cs_depth] = 0;
    if (profile_enabled) {
      extern atomic_uint_fast64_t g_ny_gc_alloc_count;
      g_trace_profile_alloc_start[g_cs_depth] = rt_alloc_count_total();
      g_trace_profile_gc_alloc_start[g_cs_depth] =
          atomic_load_explicit(&g_ny_gc_alloc_count, memory_order_relaxed);
    }
    g_cs_depth++;
  }
  if (trace_calls_enabled() && trace_should_print_func(func)) {
    size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
    trace_print_call(file, line, func, depth);
  }
  return rt_tag_v(0);
}

int64_t rt_trace_exit(void) {
  if (g_trace_suspended)
    return rt_tag_v(0);
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (g_cs_depth > 0 && g_trace_profile_index[g_cs_depth - 1] != SIZE_MAX) {
    size_t frame = g_cs_depth - 1;
    uint64_t end = ny_trace_profile_now();
    uint64_t cpu_end = ny_trace_profile_cpu_now();
    uint64_t rss_end =
        g_trace_profile_rss_start[frame] ? ny_trace_profile_rss_bytes() : 0;
    uint64_t start = g_trace_profile_start[frame];
    uint64_t elapsed = end >= start ? end - start : 0;
    uint64_t child = g_trace_profile_child_ns[frame];
    uint64_t exclusive = elapsed >= child ? elapsed - child : 0;
    uint64_t cpu_start = g_trace_profile_cpu_start[frame];
    uint64_t cpu_elapsed = cpu_end >= cpu_start ? cpu_end - cpu_start : 0;
    uint64_t cpu_child = g_trace_profile_child_cpu_ns[frame];
    uint64_t cpu_exclusive =
        cpu_elapsed >= cpu_child ? cpu_elapsed - cpu_child : 0;
    extern atomic_uint_fast64_t g_ny_gc_alloc_count;
    uint64_t alloc_end = rt_alloc_count_total();
    uint64_t gc_alloc_end =
        atomic_load_explicit(&g_ny_gc_alloc_count, memory_order_relaxed);
    uint64_t alloc_start = g_trace_profile_alloc_start[frame];
    uint64_t gc_alloc_start = g_trace_profile_gc_alloc_start[frame];
    size_t index = g_trace_profile_index[frame];
    if (index < NY_TRACE_TOP_MAX) {
      ny_trace_profile_lock();
      if (index < g_trace_top_len) {
        g_trace_tops[index].inclusive_ns += elapsed;
        g_trace_tops[index].exclusive_ns += exclusive;
        g_trace_tops[index].cpu_ns += cpu_elapsed;
        g_trace_tops[index].exclusive_cpu_ns += cpu_exclusive;
        uint64_t rss_start = g_trace_profile_rss_start[frame];
        uint64_t rss_delta = rss_end > rss_start ? rss_end - rss_start : 0;
        g_trace_tops[index].sampled_rss_delta_bytes += rss_delta;
        if (rss_delta > g_trace_tops[index].sampled_rss_peak_bytes)
          g_trace_tops[index].sampled_rss_peak_bytes = rss_delta;
        g_trace_tops[index].allocations +=
            (alloc_end >= alloc_start ? alloc_end - alloc_start : 0) +
            (gc_alloc_end >= gc_alloc_start ? gc_alloc_end - gc_alloc_start
                                            : 0);
      }
      ny_trace_profile_unlock();
    }
    if (frame > 0) {
      g_trace_profile_child_ns[frame - 1] += elapsed;
      g_trace_profile_child_cpu_ns[frame - 1] += cpu_elapsed;
    }
  }
  /*
   * A repeated call record must be closed at the matching return even
   * when value tracing suppresses the ordinary return line.  Otherwise
   * the held repeat is printed after a later, unrelated call and the
   * trace nesting is misleading.
   */
  if (trace_calls_enabled())
    trace_flush_run();
  if (trace_calls_enabled() && !trace_values_enabled() &&
      trace_should_print_func(func)) {
    trace_print_return_prefix(func, depth);
    trace_commit_pending();
  }
  if (g_cs_depth > 0) {
    g_cs_depth--;
    if (g_cs_depth > 0) {
      g_trace_func = g_cs_funcs[g_cs_depth - 1];
    } else {
      g_trace_func = 0;
    }
  }
  return rt_tag_v(0);
}

int64_t rt_trace_ret_void(void) {
  if (g_trace_suspended)
    return rt_tag_v(0);
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return rt_tag_v(0);
  trace_print_return_prefix(func, depth);
  trace_commit_pending();
  return rt_tag_v(0);
}

/*
 * Raw NYIR adapters for the zero-argument trace diagnostics: the native
 * path compares their results against plain integers while the VM consumes
 * the tagged variants above.
 */
int64_t rt_trace_ret_void_raw(void) {
  (void)rt_trace_ret_void();
  return 0;
}

int64_t rt_trace_exit_raw(void) { return rt_untag_v(rt_trace_exit()); }

int64_t rt_trace_dump_raw(int64_t count) {
  return rt_untag_v(rt_trace_dump(count));
}

int64_t rt_trace_ret_tagged(int64_t v) {
  if (g_trace_suspended)
    return v;
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return v;
  trace_print_return_prefix(func, depth);
  trace_print_return_tagged_value(v);
  return v;
}

int64_t rt_trace_ret_i64(int64_t v) {
  /*
   * The builtin signature is untyped, so the native call boundary delivers
   * the tagged scalar; decode once so identity returns the plain value.
   */
  if (is_int(v))
    v = rt_untag_v(v);
  if (g_trace_suspended)
    return v;
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return v;
  trace_print_return_prefix(func, depth);
  trace_print_return_i64_value(v, false);
  return v;
}

int64_t rt_trace_ret_u64(int64_t v) {
  if (is_int(v))
    v = rt_untag_v(v);
  if (g_trace_suspended)
    return v;
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return v;
  trace_print_return_prefix(func, depth);
  trace_print_return_i64_value(v, true);
  return v;
}

/*
 * Native NYIR scalar arguments are already raw i64 words. Keep raw entry
 * points separate from the interpreter-facing tagged helpers above so odd
 * values are never mistaken for tagged immediates and shifted a second time.
 */
int64_t rt_trace_ret_i64_raw(int64_t v) {
  if (g_trace_suspended)
    return v;
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return v;
  trace_print_return_prefix(func, depth);
  trace_print_return_i64_value(v, false);
  return v;
}

int64_t rt_trace_ret_u64_raw(int64_t v) {
  if (g_trace_suspended)
    return v;
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return v;
  trace_print_return_prefix(func, depth);
  trace_print_return_i64_value(v, true);
  return v;
}

int64_t rt_trace_ret_bool(int64_t v) {
  if (g_trace_suspended)
    return v;
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return v;
  trace_print_return_prefix(func, depth);
  trace_print_return_bool_value(v);
  return v;
}

int64_t rt_trace_ret_ptr(int64_t v) {
  /*
   * Untyped builtin signature: the native boundary tags scalar literals, so
   * decode once (a boxed integer zero would read as 1, not NULL).
   */
  if (is_int(v))
    v = rt_untag_v(v);
  if (g_trace_suspended)
    return v;
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return v;
  trace_print_return_prefix(func, depth);
  trace_print_return_ptr_value(v);
  return v;
}

int64_t rt_trace_ret_f64_bits(int64_t bits) {
  if (is_int(bits))
    bits = rt_untag_v(bits);
  if (g_trace_suspended)
    return bits;
  int64_t func = g_cs_depth > 0 ? g_cs_funcs[g_cs_depth - 1] : g_trace_func;
  size_t depth = g_cs_depth > 0 ? g_cs_depth - 1 : 0;
  if (!trace_values_enabled() || !trace_should_print_func(func))
    return bits;
  trace_print_return_prefix(func, depth);
  trace_print_return_f64_bits_value(bits);
  return bits;
}

static bool trace_arg_enabled(size_t *index, size_t *depth) {
  if (g_trace_suspended || !trace_values_enabled() || g_cs_depth == 0)
    return false;
  int64_t func = g_cs_funcs[g_cs_depth - 1];
  if (!trace_should_print_func(func))
    return false;
  if (index)
    *index = g_trace_arg_counts[g_cs_depth - 1]++;
  if (depth)
    *depth = g_cs_depth - 1;
  return true;
}

static void trace_print_arg_prefix(size_t depth, size_t index) {
  const char *c1 = color_mode ? clr(NY_CLR_CYAN) : "";
  const char *c2 = color_mode ? clr(NY_CLR_GRAY) : "";
  const char *rs = color_mode ? clr(NY_CLR_RESET) : "";
  trace_print_indent(depth);
  fprintf(stderr, "%s[trace]%s arg[%zu]%s = ", c1, rs, index, c2);
}

static void trace_print_arg_tagged_value(int64_t value) {
  extern int64_t rt_to_str(int64_t v);
  if (is_v_str(value)) {
    const char *p = (const char *)(uintptr_t)value;
    fprintf(stderr, "%.*s", (int)rt_tagged_str_len(value), p);
    fputc('\n', stderr);
    return;
  }
  if (rt_native_is_str(value)) {
    const char *p = (const char *)(uintptr_t)value;
    fprintf(stderr, "%.*s", (int)rt_cstr_len(value), p);
    fputc('\n', stderr);
    return;
  }
  int64_t str = rt_to_str(value);
  if (is_v_str(str)) {
    const char *p = (const char *)(uintptr_t)str;
    fprintf(stderr, "%.*s", (int)rt_tagged_str_len(str), p);
  } else
    fputs("<value>", stderr);
  fputc('\n', stderr);
}

int64_t rt_trace_arg_tagged(int64_t value) {
  size_t index = 0, depth = 0;
  if (trace_arg_enabled(&index, &depth)) {
    trace_print_arg_prefix(depth, index);
    trace_print_arg_tagged_value(value);
  }
  return value;
}

int64_t rt_trace_arg_i64(int64_t value) {
  size_t index = 0, depth = 0;
  if (trace_arg_enabled(&index, &depth)) {
    trace_print_arg_prefix(depth, index);
    fprintf(stderr, "%" PRId64 "\n", value);
  }
  return value;
}

int64_t rt_trace_arg_f64_bits(int64_t bits) {
  size_t index = 0, depth = 0;
  if (trace_arg_enabled(&index, &depth)) {
    double value = 0.0;
    memcpy(&value, &bits, sizeof(value));
    trace_print_arg_prefix(depth, index);
    fprintf(stderr, "%.17g\n", value);
  }
  return bits;
}

int64_t rt_trace_arg_f64(double value) {
  int64_t bits = 0;
  memcpy(&bits, &value, sizeof(bits));
  return rt_trace_arg_f64_bits(bits);
}

int64_t rt_trace_get_call_stack(int64_t *funcs, int64_t *files, int64_t *lines,
                                int max_count) {
  if (g_trace_len == 0)
    return 0;
  int want = max_count;
  if (want > (int)g_trace_len)
    want = (int)g_trace_len;
  for (int i = 0; i < want; i++) {
    int idx = (int)((g_trace_idx + TRACE_RING - 1 - i) % TRACE_RING);
    if (files)
      files[i] = g_trace_files[idx];
    if (lines)
      lines[i] = g_trace_lines[idx];
    if (funcs)
      funcs[i] = g_trace_funcs[idx];
  }
  return (int64_t)want;
}

int64_t rt_argc_val = 1;
int64_t rt_envc_val = 1;
int64_t *rt_argv_ptr = NULL;
int64_t *rt_envp_ptr = NULL;
static int rt_process_argc = 0;
static char **rt_process_argv = NULL;
static char **rt_process_envp = NULL;

static atomic_flag g_env_snapshot_lock = ATOMIC_FLAG_INIT;

static inline void rt_env_snapshot_lock(void) {
  while (atomic_flag_test_and_set_explicit(&g_env_snapshot_lock,
                                           memory_order_acquire)) {
  }
}

static inline void rt_env_snapshot_unlock(void) {
  atomic_flag_clear_explicit(&g_env_snapshot_lock, memory_order_release);
}

static void rt_free_env_snapshot_unlocked(void) {
  if (!rt_envp_ptr)
    return;
  int envc = (rt_envc_val >> 1);
  for (int i = 0; i < envc; i++) {
    if (rt_envp_ptr[i])
      rt_free(rt_envp_ptr[i]);
  }
  rt_free((int64_t)(uintptr_t)rt_envp_ptr);
  rt_envp_ptr = NULL;
  rt_envc_val = 1;
}

static int rt_build_env_snapshot_unlocked(char **src_envp) {
  int env_count = 0;
  if (src_envp) {
    while (src_envp[env_count])
      env_count++;
  }
  int64_t *next = (int64_t *)(uintptr_t)rt_malloc(
      ((int64_t)(env_count + 1) * sizeof(int64_t) << 1) | 1);
  if (!next)
    return -1;
  memset_manual(next, 0, (env_count + 1) * sizeof(int64_t));
  for (int i = 0; i < env_count; i++) {
    next[i] = rt_alloc_string(src_envp[i]);
  }
  rt_free_env_snapshot_unlocked();
  rt_envc_val = (env_count << 1) | 1;
  rt_envp_ptr = next;
  return 0;
}

static void rt_ensure_env_snapshot(void) {
  if (rt_envp_ptr)
    return;
  char **live_envp = NULL;
#ifdef _WIN32
  live_envp = _environ;
#else
  live_envp = rt_process_envp ? rt_process_envp : environ;
#endif
  rt_env_snapshot_lock();
  if (!rt_envp_ptr)
    (void)rt_build_env_snapshot_unlocked(live_envp);
  rt_env_snapshot_unlock();
}

static int rt_build_argv_snapshot(char **src_argv, int argc) {
  if (argc < 0)
    argc = 0;
  int64_t *next = (int64_t *)(uintptr_t)rt_malloc(
      ((int64_t)(argc + 1) * sizeof(int64_t) << 1) | 1);
  if (!next)
    return -1;
  memset_manual(next, 0, (argc + 1) * sizeof(int64_t));
  for (int i = 0; i < argc; i++)
    next[i] = (src_argv && src_argv[i]) ? rt_alloc_string(src_argv[i]) : 0;
  rt_argv_ptr = next;
  return 0;
}

static void rt_ensure_argv_snapshot(void) {
  if (rt_argv_ptr)
    return;
  (void)rt_build_argv_snapshot(rt_process_argv, rt_process_argc);
}

#if defined(__linux__) && defined(__GLIBC__)
#include <dlfcn.h>
#include <execinfo.h>
#include <ucontext.h>
/*
 * Opt-in fatal-signal report (NYTRIX_CRASH_BACKTRACE=1): prints the signal,
 * the faulting address and each frame as module+offset, which `nm -n` or
 * `addr2line -e MODULE` resolve even for stripped AOT binaries. The signal
 * is re-raised with its default action so exit codes are unchanged.
 */
static void rt_crash_put(const char *s) {
  size_t n = strlen(s);
  while (n) {
    ssize_t w = write(2, s, n);
    if (w <= 0)
      return;
    s += w;
    n -= (size_t)w;
  }
}

static void rt_crash_report(int sig, siginfo_t *info, void *ctx) {
  char line[512];
  snprintf(line, sizeof(line), "NYTRIX-CRASH signal=%d addr=%p\n", sig,
           info ? info->si_addr : NULL);
  rt_crash_put(line);
#if defined(__x86_64__) && defined(REG_RIP)
  if (ctx) {
    const ucontext_t *uc = ctx;
    void *pc = (void *)uc->uc_mcontext.gregs[REG_RIP];
    Dl_info di;
    if (dladdr(pc, &di) && di.dli_fname)
      snprintf(line, sizeof(line), "NYTRIX-CRASH pc %s+%#lx rbp=%#llx rsp=%#llx\n",
               di.dli_fname, (unsigned long)((char *)pc - (char *)di.dli_fbase),
               (unsigned long long)uc->uc_mcontext.gregs[REG_RBP],
               (unsigned long long)uc->uc_mcontext.gregs[REG_RSP]);
    else
      snprintf(line, sizeof(line), "NYTRIX-CRASH pc %p\n", pc);
    rt_crash_put(line);
  }
#endif
  void *frames[64];
  int n = backtrace(frames, 64);
  for (int i = 0; i < n; ++i) {
    Dl_info di;
    if (dladdr(frames[i], &di) && di.dli_fname) {
      snprintf(line, sizeof(line), "NYTRIX-CRASH #%d %s+%#lx %s\n", i,
               di.dli_fname,
               (unsigned long)((char *)frames[i] - (char *)di.dli_fbase),
               di.dli_sname ? di.dli_sname : "?");
    } else {
      snprintf(line, sizeof(line), "NYTRIX-CRASH #%d %p\n", i, frames[i]);
    }
    rt_crash_put(line);
  }
  signal(sig, SIG_DFL);
  raise(sig);
}

static void rt_install_crash_report(void) {
  static bool installed = false;
  const char *env = getenv("NYTRIX_CRASH_BACKTRACE");
  if (installed || !env || !*env || strcmp(env, "0") == 0)
    return;
  installed = true;
  static char altstack[64 * 1024];
  stack_t ss = {.ss_sp = altstack, .ss_size = sizeof(altstack), .ss_flags = 0};
  sigaltstack(&ss, NULL);
  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_sigaction = rt_crash_report;
  sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_RESETHAND;
  sigemptyset(&sa.sa_mask);
  int sigs[] = {SIGSEGV, SIGBUS, SIGILL, SIGFPE};
  for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); ++i)
    sigaction(sigs[i], &sa, NULL);
}
#else
static void rt_install_crash_report(void) {}
#endif

int64_t rt_set_args_raw(int argc, char **argv_ptr, char **envp_ptr) {
  rt_install_crash_report();
  rt_cleanup_args();
  rt_argc_val = ((int64_t)argc << 1) | 1;
  rt_process_argc = argc;
  rt_process_argv = argv_ptr;
  rt_process_envp = envp_ptr;
  if (rt_build_argv_snapshot(rt_process_argv, rt_process_argc) != 0)
    return -1;
  char **old_envp = rt_process_envp;
#ifndef _WIN32
  if (!old_envp)
    old_envp = environ;
#endif
  rt_env_snapshot_lock();
  int env_ok = rt_build_env_snapshot_unlocked(old_envp);
  rt_env_snapshot_unlock();
  if (env_ok != 0)
    return -1;
  return 0;
}

int64_t rt_set_args(int64_t argc_v, int64_t argv_ptr_v, int64_t envp_ptr_v) {
  rt_hot_child_guard();
  int64_t argc = is_int(argc_v) ? rt_untag_v(argc_v) : argc_v;
  int64_t argv_ptr = (is_int(argv_ptr_v) || NY_NATIVE_IS(argv_ptr_v))
                         ? rt_untag_v(argv_ptr_v)
                         : argv_ptr_v;
  int64_t envp_ptr = (is_int(envp_ptr_v) || NY_NATIVE_IS(envp_ptr_v))
                         ? rt_untag_v(envp_ptr_v)
                         : envp_ptr_v;
  if (argc < 0 || argc > INT_MAX)
    return -1;
  if ((argv_ptr && (uintptr_t)argv_ptr <= NY_VALUE_PTR_MIN_ADDR) ||
      (envp_ptr && (uintptr_t)envp_ptr <= NY_VALUE_PTR_MIN_ADDR))
    return -1;
  return rt_set_args_raw((int)argc, (char **)(uintptr_t)argv_ptr,
                         (char **)(uintptr_t)envp_ptr);
}

int _ny_aot_set_args(int argc, char **argv_ptr, char **envp_ptr) {
  rt_install_crash_report();
  if (rt_argv_ptr || rt_envp_ptr)
    rt_cleanup_args();
  rt_argc_val = ((int64_t)argc << 1) | 1;
  rt_process_argc = argc;
  rt_process_argv = argv_ptr;
  rt_process_envp = envp_ptr;
  return 0;
}

void rt_cleanup_args(void) {
  if (!rt_argv_ptr && !rt_envp_ptr) {
    rt_argc_val = 1;
    rt_process_argc = 0;
    rt_process_argv = NULL;
    rt_process_envp = NULL;
    return;
  }
  if (rt_argv_ptr) {
    int argc = (rt_argc_val >> 1);
    for (int i = 0; i < argc; i++) {
      if (rt_argv_ptr[i])
        rt_free(rt_argv_ptr[i]);
    }
    rt_free((int64_t)(uintptr_t)rt_argv_ptr);
    rt_argv_ptr = NULL;
  }
  rt_env_snapshot_lock();
  rt_free_env_snapshot_unlocked();
  rt_env_snapshot_unlock();
  rt_argc_val = 1;
  rt_process_argc = 0;
  rt_process_argv = NULL;
  rt_process_envp = NULL;
}

int64_t rt_argc(void) { return rt_argc_val; }
int64_t rt_envc(void) {
  rt_ensure_env_snapshot();
  return rt_envc_val;
}
int64_t rt_envp(void) {
  rt_ensure_env_snapshot();
  return (int64_t)rt_envp_ptr;
}

/*
 * Native code uses raw C-string pointers, while the interpreter may
 * pass a tagged/heap string value.  Keep environment lookup at this
 * boundary so native callers never have to walk a runtime-owned pointer
 * table.
 */
int64_t rt_env_get(int64_t key) {
  if (!key)
    return 0;
  uintptr_t kp = (uintptr_t)key;
  if (NY_NATIVE_IS(key))
    kp = (uintptr_t)NY_NATIVE_DECODE(key);
  else if (is_int(key))
    kp = (uintptr_t)rt_untag_v(key);
  else {
    int64_t hp = rt_heap_object_ptr(key);
    if (hp)
      kp = (uintptr_t)hp;
  }
  if (kp <= NY_VALUE_PTR_MIN_ADDR)
    return 0;
  size_t len = rt_cstr_len((int64_t)kp);
  if (len == 0 || len > 4096)
    return 0;
  char name[4097];
  memcpy(name, (const void *)kp, len);
  name[len] = '\0';
  const char *value = getenv(name);
  return value ? rt_alloc_string(value) : 0;
}
int64_t rt_argvp(void) {
  rt_ensure_argv_snapshot();
  return (int64_t)rt_argv_ptr;
}

int64_t rt_argv_get(int64_t index) {
  rt_ensure_argv_snapshot();
  if (index < 0 || index >= (rt_argc_val >> 1) || !rt_argv_ptr)
    return rt_alloc_string("");
  int64_t raw = rt_argv_ptr[index];
  return raw ? rt_alloc_string((const char *)(uintptr_t)raw)
             : rt_alloc_string("");
}

int64_t rt_args_raw(void) {
  rt_ensure_argv_snapshot();
  int64_t count = rt_argc_val >> 1;
  int64_t out = rt_tbuf_new_raw(count, 24);
  if (!out)
    return 0;
  for (int64_t i = 0; i < count; ++i)
    rt_tbuf_set_i64_raw(out, i, rt_argv_get(i));
  return out;
}

int64_t rt_envc_raw(void) {
  rt_ensure_env_snapshot();
  return rt_envc_val >> 1;
}

int64_t rt_atoi(int64_t value) {
  if (!value)
    return 0;
  uintptr_t p = (uintptr_t)value;
  /*
   * LLVM/JIT string constants are raw pointers and may happen to end in
   * the native tag bits because their global alignment is only one
   * byte.  Test the pointer representation before decoding tagged
   * native values.
   */
  if (rt_native_is_str(value)) {
    p = (uintptr_t)value;
  } else if (NY_NATIVE_IS(value))
    p = (uintptr_t)NY_NATIVE_DECODE(value);
  else {
    int64_t hp = rt_heap_object_ptr(value);
    if (hp)
      p = (uintptr_t)hp;
  }
  if (p <= NY_VALUE_PTR_MIN_ADDR)
    return 0;
  const char *s = (const char *)p;
  char *end = NULL;
  long long parsed = strtoll(s, &end, 10);
  return end == s ? 0 : (int64_t)parsed;
}

double rt_atof(int64_t value) {
  if (!value)
    return 0.0;
  uintptr_t p = (uintptr_t)value;
  /*
   * See rt_atoi: raw C-string pointers must win over low-bit tag
   * heuristics when LLVM places a constant at an address ending in 0x6.
   */
  if (rt_native_is_str(value))
    p = (uintptr_t)value;
  else if (NY_NATIVE_IS(value))
    p = (uintptr_t)NY_NATIVE_DECODE(value);
  else {
    int64_t hp = rt_heap_object_ptr(value);
    if (hp)
      p = (uintptr_t)hp;
  }
  if (p <= NY_VALUE_PTR_MIN_ADDR)
    return 0.0;
  const char *s = (const char *)p;
  char *end = NULL;
  double parsed = strtod(s, &end);
  return end == s ? 0.0 : parsed;
}

int64_t rt_argv(int64_t i) {
  if (!is_int(i))
    return rt_alloc_string("");
  rt_ensure_argv_snapshot();
  int idx = (int)(i >> 1);
  if (idx < 0 || idx >= (rt_argc_val >> 1) || !rt_argv_ptr)
    return rt_alloc_string("");
  int64_t raw = rt_argv_ptr[idx];
  if (!raw)
    return rt_alloc_string("");
  return rt_alloc_string((const char *)(uintptr_t)raw);
}

int64_t rt_tag(int64_t v) { return rt_tag_v(v); }
int64_t rt_untag(int64_t v) { return rt_untag_v(v); }
int64_t rt_box_i64(int64_t raw) { return ny_value_box_i64(raw); }
int64_t rt_is_nil(int64_t v) {
  return rt_is_nil_imm(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
}
int64_t rt_is_int(int64_t v) { return is_int(v) ? NY_IMM_TRUE : NY_IMM_FALSE; }
int64_t rt_is_ptr(int64_t v) { return is_ptr(v) ? NY_IMM_TRUE : NY_IMM_FALSE; }
int64_t rt_native_is_int(int64_t v) {
  if (is_int(v))
    return 1;
  if ((uint64_t)v <= 4096)
    return 1;
  if (is_v_flt(v))
    return 0;
  if (rt_tbuf_check_fast_lookup(v, NULL) == RT_TBUF_OK)
    return 0;
  if (ny_native_dict_ptr(v) != NULL)
    return 0;
  if (is_heap_ptr(v))
    return 0;
  if (is_v_str_unmanaged(v))
    return 0;
  /*
   * A block from the raw allocator (zalloc/malloc) is a pointer.
   */
  if (rt_raw_ptr_registered(v))
    return 0;
  return 1;
}
int64_t rt_is_ny_obj(int64_t v) {
  /*
   * Native dictionaries and native tbuf-backed sequences are first-class
   * Nytrix values even though they do not use the legacy traced-heap header.
   * Reflection/printing gates structural formatting on __is_ny_obj; treating
   * these handles as foreign pointers sends them to __to_str as if they were
   * C strings, which can scan arbitrary container payload memory indefinitely.
   */
  if (ny_native_dict_ptr(v) != NULL)
    return NY_IMM_TRUE;
  if (v && rt_header_readable_cached((uintptr_t)v - RT_NATIVE_TBUF_HEADER,
                                     RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)v - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr))
      return NY_IMM_TRUE;
  }
  return is_ny_obj(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
}
int64_t rt_is_bool_obj(int64_t v) {
  return rt_is_bool_imm(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
}

int64_t rt_is_str_obj(int64_t v) {
  if (!v)
    return NY_IMM_FALSE;
  if (is_v_str(v))
    return NY_IMM_TRUE;
  /*
   * Native panic/error paths may expose an owned C-string pointer
   * rather than a tagged string immediate.  It is still a valid string
   * object at the public dynamic boundary and must be accepted by
   * `is_str`, `type`, and string predicates.
   */
  if (rt_native_is_str(v))
    return NY_IMM_TRUE;
  if (is_int(v))
    return NY_IMM_FALSE;
  /*
   * rt_native_is_str() already performs the guarded headerless-C-string
   * probe after excluding native tbufs, dicts, floats, and heap objects.
   * Treating every remaining non-heap pointer as a string misclassified
   * native list handles as strings in the REPL/JIT path.
   */
  return NY_IMM_FALSE;
}
int64_t rt_is_float_obj(int64_t v) {
  return is_v_flt(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
}
static int64_t rt_runtime_tag_raw(const char *s, size_t n) {
  return rt_runtime_tag_raw_name(s, n);
}

int64_t rt_runtime_tag(int64_t name) {
  if (!is_v_str(name))
    return rt_tag_v(0);
  const char *s = (const char *)(uintptr_t)name;
  size_t n = rt_tagged_str_len(name);
  return rt_tag_v(rt_runtime_tag_raw(s, n));
}

int64_t rt_runtime_tag_raw_value(int64_t name) {
  /*
   * JIT string constants are byte-addressed and can have an odd
   * address, so low-bit integer tagging is not a valid rejection test
   * at this boundary.
   * The public primitive is also used through the generated untyped wrapper
   * `runtime_tag_raw(x)`.  In that form a literal arrives as a canonical
   * tagged Ny string rather than the raw C-string pointer used by the direct
   * intrinsic.  Decode both representations at this ABI boundary.
   */
  if (is_v_str(name))
    return rt_runtime_tag_raw((const char *)(uintptr_t)name,
                              rt_tagged_str_len(name));
  if (rt_native_is_str(name))
    return rt_runtime_tag_raw((const char *)(uintptr_t)name, rt_cstr_len(name));
  if (!name || !rt_addr_mapped((uintptr_t)name, 1))
    return 0;
  const char *s = (const char *)(uintptr_t)name;
  size_t n = 0;
  /*
   * Native lowering normally passes an interned C string.  Keep this
   * ABI boundary defensive: generated code may pass an unknown value
   * while probing a dynamic type, and strlen must never walk arbitrary
   * memory.
   */
  while (n < 256) {
    if (!rt_addr_mapped((uintptr_t)s + n, 1))
      return 0;
    if (s[n] == '\0')
      break;
    ++n;
  }
  if (n == 256)
    return 0;
  return rt_runtime_tag_raw(s, n);
}

int64_t rt_has_tag(int64_t v, int64_t tag_v) {
  /*
   * Typed native containers may cross a dynamic return/global boundary in
   * their compact native-handle encoding. Resolve only validated tbuf handles
   * before classifying immediates or managed heap tags.
   */
  int64_t want = is_int(tag_v) ? (tag_v >> 1) : tag_v;
  if (!NY_NATIVE_IS(v)) {
    if (is_int(v))
      return (want == 1) ? NY_IMM_TRUE : NY_IMM_FALSE;
    if ((uint64_t)v < 4096)
      return (want == 0) ? NY_IMM_TRUE : NY_IMM_FALSE;
    if (want == 1 || want == 0)
      return NY_IMM_FALSE;
  }
  /*
   * One check resolves, decodes and validates a typed buffer.
   */
  const int64_t *tbuf_hdr = NULL;
  if (rt_tbuf_check_fast_lookup(v, &tbuf_hdr) == RT_TBUF_OK) {
    v = (int64_t)((uintptr_t)tbuf_hdr + RT_NATIVE_TBUF_HEADER);
    if (want == TAG_FLOAT)
      return is_v_flt(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
    int64_t actual = rt_tbuf_word_is_tuple(tbuf_hdr[3]) ? TAG_TUPLE : TAG_LIST;
    return (want == actual) ? NY_IMM_TRUE : NY_IMM_FALSE;
  }
  if (is_int(v))
    return (want == 1) ? NY_IMM_TRUE : NY_IMM_FALSE;
  if ((uint64_t)v < 4096)
    return (want == 0) ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (want == TAG_FLOAT)
    return is_v_flt(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (want == TAG_DICT || want == TAG_SET) {
    ny_native_dict_t *dict = ny_native_dict_ptr(v);
    if (dict)
      return want == TAG_DICT ? NY_IMM_TRUE : NY_IMM_FALSE;
    if (want == TAG_SET && rt_set_layout(v))
      return NY_IMM_TRUE;
  }
  if (want == TAG_STR_CONST && is_ptr(v) && (((uintptr_t)v & 7u) == 0) &&
      rt_const_str_cache_hit((uintptr_t)v))
    return NY_IMM_TRUE;
  int64_t heap_v = rt_heap_object_ptr(v);
  if (heap_v) {
    uintptr_t p = (uintptr_t)heap_v;
    int64_t tag = *(int64_t *)((char *)p - 8);
    if (tag == TAG_STR_CONST)
      rt_const_str_cache_store(p);
    return (tag >= 100 && tag <= 255 && tag == want) ? NY_IMM_TRUE
                                                     : NY_IMM_FALSE;
  }
  if (!is_ptr(v) || ((v) & 7) != 0)
    return NY_IMM_FALSE;
  if (want != TAG_STR && want != TAG_STR_CONST)
    return NY_IMM_FALSE;
  if (rt_non_str_cache_hit((uintptr_t)v))
    return NY_IMM_FALSE;
  if (rt_header_readable_cached((uintptr_t)v - 8, 8)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)v - 8);
    if (tag != TAG_STR && tag != TAG_STR_CONST)
      rt_non_str_cache_store((uintptr_t)v);
    return ((tag == TAG_STR || tag == TAG_STR_CONST) && tag == want)
               ? NY_IMM_TRUE
               : NY_IMM_FALSE;
  }
  return NY_IMM_FALSE;
}

int64_t rt_native_has_tag(int64_t v, int64_t tag) {
  /*
   * Native dynamic values may arrive in compact encoded-handle form.  Decode
   * only handles whose private header is actually a tbuf; otherwise retain
   * the original value for the ordinary scalar/object checks below.
   */
  if (NY_NATIVE_IS(v) && NY_NATIVE_DECODE(v) != NULL) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(v);
    if (rt_magic_tbuf_elem_size(decoded) > 0)
      v = decoded;
  }
  /*
   * `__has_tag` is a language predicate, so both native and interpreter
   * lowering must return the canonical tagged Ny boolean.  The shared
   * predicate already accepts raw and boxed tag arguments and knows about
   * managed objects, native buffers, and native dictionaries.
   * Runtime object tags occupy the declared 100..150 range.  Preserve a raw
   * tag in that range; only the boxed form (for example 203 for tag 101) is
   * unboxed here.  Testing `is_int` alone is insufficient because raw odd
   * tags deliberately share the integer low-bit pattern.
   */
  if ((tag < TAG_LIST || tag > TAG_KWARG) && is_int(tag))
    tag = rt_untag_v(tag);
  /*
   * A typed list can reach a dynamic predicate as its raw payload pointer:
   * an inlined `any` formal drops the expanded tag lane, and a direct call
   * result keeps the typed-buffer ABI.  `is_list` must still hold for it
   * (simmd.mat4_mul otherwise allocated a fresh output and the caller's
   * matrix was never written).  The checked validator rejects other words.
   */
  if (tag == TAG_LIST && !is_int(v) && v != 0 &&
      rt_magic_tbuf_elem_size(v) > 0)
    return rt_sequence_tag(v) == TAG_LIST ? NY_IMM_TRUE : NY_IMM_FALSE;
  return rt_has_tag(v, rt_tag_v(tag));
}

int64_t rt_value_tag(int64_t v) {
  if (v == 0)
    return 0;
  /*
   * Dynamic callable IDs are valid language values stored in descriptor
   * buffers. Classify them as closure-like so indexed reads preserve the ID
   * instead of treating the opaque word as scalar tag 3 and tagging it as an
   * integer on the way back out.
   */
  if (NY_DYNAMIC_CALLABLE_IS(v))
    return TAG_CLOSURE;
  /*
   * Native 64-bit handles never overlap the odd tagged-integer bit, and an
   * odd word cannot be a managed object or a native handle.
   */
  if (is_int(v) && !NY_NATIVE_IS(v))
    return 1;
  if ((uint64_t)v < 4096)
    return 3;
  /*
   * Live managed-object provenance is stronger than the foreign header
   * probes used for native buffers, dictionaries, and static strings. It is
   * also the common case for runtime values, and the async-handle lookup
   * below walks a hash table, so resolve the managed tag first.
   */
  int64_t heap_v = rt_heap_object_ptr(v);
  if (heap_v) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_v - 8);
    if (tag >= 100 && tag <= 255)
      return tag == TAG_STR_CONST ? TAG_STR : tag;
  }
  /*
   * Async tasks are opaque runtime handles, not strings or scalar immediates.
   * Their addresses can satisfy both heuristic predicates.
   */
  if (rt_async_is_handle_fast(v))
    return TAG_CLOSURE;
  if (is_v_flt(v))
    return TAG_FLOAT;
  /*
   * One tbuf check resolves encoded native handles and validates the header;
   * the same answer serves the container, string, scalar and dictionary
   * probes below.
   */
  const int64_t *tbuf_header = NULL;
  if (rt_tbuf_check_fast_lookup(v, &tbuf_header) == RT_TBUF_OK && tbuf_header)
    return rt_tbuf_word_is_tuple(tbuf_header[3]) ? TAG_TUPLE : TAG_LIST;
  /*
   * rt_is_str(v), reusing heap_v: a managed object reached here has a tag
   * outside 100..255, so it is not a string; async handles and registered
   * typed buffers were classified above.
   */
  if (!heap_v && (uint64_t)v > 4096 &&
      (uint64_t)v < UINT64_C(0x0000800000000000) && !NY_NATIVE_IS(v) &&
      is_v_str_unmanaged(v))
    return TAG_STR;
  if (is_int(v))
    return 1;
  if (ny_native_dict_ptr(v) != NULL)
    return TAG_DICT;
  if (rt_set_layout(v))
    return TAG_SET;
  if ((heap_v == v && (v & 15) == 0) || rt_value_is_ptr(v))
    return TAG_CLOSURE;
  return 3;
}
int64_t rt_tag_or_raw_int(int64_t value) {
  int64_t tag = rt_value_tag(value);
  return tag == 0 ? 1 : tag;
}

/*
 * Classify a raw machine word for a descriptor slot whose payload was
 * already unboxed (rt_any_to_i64) at the store.  rt_value_tag cannot be
 * reused here: an odd raw integer satisfies the tagged-int probe and gets
 * tag 1 ("payload is tagged"), so a later raw consumer untapped the value
 * (1 -> 0, 17 -> 8) and mapcat-style flattening lost scalar leaves.
 */
int64_t rt_raw_word_tag(int64_t value) {
  if (value == 0)
    return 0;
  if (NY_DYNAMIC_CALLABLE_IS(value))
    return TAG_CLOSURE;
  if (is_v_str(value))
    return TAG_STR;
  if (rt_magic_tbuf_elem_size(value) > 0) {
    int64_t *hdr = (int64_t *)((uintptr_t)value - RT_NATIVE_TBUF_HEADER);
    return rt_tbuf_word_is_tuple(hdr[3]) ? TAG_TUPLE : TAG_LIST;
  }
  /*
   * Native dictionaries are calloc-allocated registry payloads, not rt_malloc
   * heap objects, so the header/heap probes below cannot classify them.
   */
  if (ny_native_dict_ptr(value) != NULL)
    return TAG_DICT;
  if (is_ptr(value) && is_heap_ptr(value)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)value - 8);
    if (tag >= 100 && tag <= 255)
      return tag;
  }
  if (is_heap_ptr(value) || rt_value_is_ptr(value))
    return TAG_CLOSURE;
  return 3;
}

int64_t rt_type_name(int64_t value) {
  const char *name = "unknown";
  if (rt_is_bool_imm(value))
    return (int64_t)(uintptr_t)"bool";
  switch (rt_value_tag(value)) {
  case 0:
    name = "nil";
    break;
  /*
   * `rt_value_tag` and the public runtime-tag table use 1 for the integer
   * kind.  Native raw scalar slots may also contain 3, but that is the
   * tagged value for integer zero and is classified by `is_int` above.
   */
  case 1:
    name = "int";
    break;
  case TAG_FLOAT:
    name = "float";
    break;
  case TAG_STR:
  case TAG_STR_CONST:
    name = "str";
    break;
  case TAG_LIST:
    name = "list";
    break;
  case TAG_DICT:
    name = "dict";
    break;
  case TAG_SET:
    name = "set";
    break;
  case TAG_TUPLE:
    name = "tuple";
    break;
  case TAG_RANGE:
    name = "range";
    break;
  case TAG_BYTES:
    name = "bytes";
    break;
  case TAG_BIGINT:
    name = "bigint";
    break;
  case TAG_BIGFLOAT:
    name = "bigfloat";
    break;
  case TAG_COMPLEX:
    name = "complex";
    break;
  case TAG_CLOSURE:
    name = "ptr";
    break;
  default:
    break;
  }
  return (int64_t)(uintptr_t)name;
}

int64_t rt_type_name_tagged(int64_t value, int64_t tag) {
  if (tag == NY_IMM_TRUE || tag == NY_IMM_FALSE)
    return (int64_t)(uintptr_t)"bool";
  return rt_type_name(value);
}
int64_t rt_is_str(int64_t v) {
  if (rt_async_is_handle_fast(v))
    return 0;
  if (v == 0 || (uint64_t)v <= 4096 ||
      (uint64_t)v >= UINT64_C(0x0000800000000000))
    return 0;
  /*
   * A registered typed-buffer handle is never a string.  Check the exact
   * handle before generic pointer classification can inspect its payload.
   */
  if (rt_tbuf_known_handle((uintptr_t)v))
    return 0;
  if (NY_NATIVE_IS(v))
    /*
     * Encoded native handles carry typed buffers, never strings; the shifted
     * payload would otherwise be probed as a stray C-string address below.
     */
    return 0;
  if (is_v_flt(v))
    return 0;
  /*
   * is_v_str reads the runtime tag of allocator-owned objects itself; raw
   * pointers require an explicit conversion at a typed FFI/string edge.
   */
  return is_v_str(v) ? 1 : 0;
}

/*
 * Kept for already-emitted native modules.  New lowering emits rt_is_str.
 */
int64_t rt_native_is_str(int64_t v) { return rt_is_str(v); }

int64_t rt_native_is_dict(int64_t v) {
  return ny_native_dict_ptr(v) != NULL ? NY_IMM_TRUE : NY_IMM_FALSE;
}

int64_t rt_value_is_ptr(int64_t v) {
  if (v == 0 || (uint64_t)v <= 4096 ||
      (uint64_t)v >= UINT64_C(0x0000800000000000))
    return 0;
  if (is_v_flt(v))
    return 0;
  if (is_int(v))
    return 0;
  return 1;
}

int64_t rt_native_is_ptr(int64_t v) { return rt_value_is_ptr(v); }
int64_t rt_tagof(int64_t v) {
  if (v == 0)
    return 0;
  if (ny_native_dict_ptr(v) != NULL)
    return rt_tag_v(TAG_DICT);
  if (rt_set_layout(v))
    return rt_tag_v(TAG_SET);
  if (rt_header_readable_cached((uintptr_t)v - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)v - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      return rt_tag_v(TAG_LIST);
    }
  }
  int64_t heap_v = rt_heap_object_ptr(v);
  if (heap_v) {
    uintptr_t p = (uintptr_t)heap_v;
    int64_t tag = *(int64_t *)((char *)p - 8);
    if (tag == TAG_STR_CONST)
      rt_const_str_cache_store(p);
    return rt_tag_v(tag);
  }
  if (is_int(v))
    return rt_tag_v(1);
  if ((v & 7) == 6)
    return rt_tag_v(6);
  if (is_v_flt(v))
    return rt_tag_v(TAG_FLOAT);
  if (!is_ptr(v))
    return 0;
  uintptr_t p = (uintptr_t)v;
  if (rt_const_str_cache_hit(p))
    return rt_tag_v(TAG_STR_CONST);
  if (rt_non_str_cache_hit(p))
    return 0;
  if (!rt_header_readable_cached(p - 8, 8))
    return 0;
  int64_t tag = *(int64_t *)((char *)p - 8);
  if (tag == TAG_STR_CONST)
    rt_const_str_cache_store(p);
  if (tag == TAG_STR || tag == TAG_STR_CONST)
    return rt_tag_v(tag);
  rt_non_str_cache_store(p);
  return 0;
}

int64_t rt_init_str(int64_t p, int64_t n) {
  if (!p)
    return 0;
  if (is_int(p))
    p = rt_untag_v(p);
  RT_UNTAG_INT(n);
  if (n < 0)
    n = 0;
  if (is_ptr(p) && is_heap_ptr(p)) {
    *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_STR;
    *(int64_t *)((char *)(uintptr_t)p - 16) = rt_tag_v(n);
  }
  return p;
}

/*
 * The primitive exported by core.primitives has an explicitly raw
 * machine ABI.  Its length is unboxed at the native boundary; odd raw
 * lengths must never be guessed to be tagged values.
 */
int64_t rt_init_str_raw(int64_t p, int64_t n) {
  if (NY_NATIVE_IS(p))
    p = (int64_t)(uintptr_t)NY_NATIVE_DECODE(p);
  if (!p || n < 0)
    return p;
  if (is_ptr(p) && is_heap_ptr(p)) {
    *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_STR;
    *(int64_t *)((char *)(uintptr_t)p - 16) = rt_tag_v(n);
  }
  return p;
}

int64_t rt_bytes_new(int64_t n) {
  RT_UNTAG_INT(n);
  if (n < 0)
    n = 0;
  int64_t p = rt_malloc(rt_tag_v(n));
  if (!p)
    return 0;
  memset((void *)(uintptr_t)p, 0, (size_t)n);
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_BYTES;
  *(int64_t *)((char *)(uintptr_t)p - 16) = rt_tag_v(n);
  return p;
}

/*
 * NYIR passes scalar lengths untagged.  Keep the public rt_bytes_new
 * entry compatible with the language ABI and expose a raw-length
 * companion for unified native lowering and its LLVM emitter.
 */
int64_t rt_bytes_new_raw(int64_t length) {
  if (length < 0)
    length = 0;
  return rt_bytes_new(rt_tag_v(length));
}

int64_t rt_kwarg_new(int64_t key, int64_t value) {
  int64_t p = rt_malloc(rt_tag_v(16));
  if (!p)
    return 0;
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_KWARG;
  *(int64_t *)((char *)(uintptr_t)p + 0) = key;
  *(int64_t *)((char *)(uintptr_t)p + 8) = value;
  return p;
}

int64_t rt_errno_val = 1;
int64_t rt_errno(void) { return (int64_t)((errno << 1) | 1); }

/*
 * The historical `__copy_mem` entry receives a tagged dynamic length from the
 * interpreter ABI.  Raw native/stdlib wrappers need an explicit companion:
 * odd raw lengths are indistinguishable from tagged integers if a callee
 * guesses from the low bit.  Keep the two boundaries separate so a 141-byte
 * PNG chunk cannot be mistaken for the tagged value 70.
 */
int64_t rt_copy_mem_raw(int64_t dst, int64_t src, int64_t n) {
  if (n <= 0)
    return dst;
  memcpy((void *)(uintptr_t)dst, (const void *)(uintptr_t)src, (size_t)n);
  return dst;
}

int64_t rt_copy_mem(int64_t dst, int64_t src, int64_t n) {
  RT_UNTAG_INT(n);
  return rt_copy_mem_raw(dst, src, n);
}

extern atomic_uint_fast64_t g_ny_alloc_count;
extern atomic_uint_fast64_t g_ny_realloc_count;
atomic_uint_fast64_t g_ny_dict_probe_count = 0;

int64_t rt_inc_ny_counter(int64_t idx_v) {
  int64_t idx = rt_untag_v(idx_v);
  if (idx == 0)
    atomic_fetch_add_explicit(&g_ny_alloc_count, 1, memory_order_relaxed);
  else if (idx == 1)
    atomic_fetch_add_explicit(&g_ny_realloc_count, 1, memory_order_relaxed);
  else if (idx == 2)
    atomic_fetch_add_explicit(&g_ny_dict_probe_count, 1, memory_order_relaxed);
  return idx_v;
}

int64_t rt_get_ny_counter(int64_t idx_v) {
  int64_t idx = rt_untag_v(idx_v);
  uint64_t val = 0;
  if (idx == 0)
    val = rt_alloc_count_total();
  else if (idx == 1)
    val = atomic_load_explicit(&g_ny_realloc_count, memory_order_relaxed);
  else if (idx == 2)
    val = atomic_load_explicit(&g_ny_dict_probe_count, memory_order_relaxed);
  return rt_tag_v((int64_t)val);
}

int64_t rt_runtime_alloc_count(void) {
  extern atomic_uint_fast64_t g_ny_gc_alloc_count;
  uint64_t count = rt_alloc_count_total();
  uint64_t gc_count =
      atomic_load_explicit(&g_ny_gc_alloc_count, memory_order_relaxed);
  count = UINT64_MAX - count < gc_count ? UINT64_MAX : count + gc_count;
  return rt_tag_v((int64_t)(count > INT64_MAX ? INT64_MAX : count));
}

int64_t rt_runtime_alloc_count_raw(void) {
  return rt_untag_v(rt_runtime_alloc_count());
}

int64_t rt_runtime_realloc_count(void) {
  extern atomic_uint_fast64_t g_ny_realloc_count;
  return rt_tag_v(
      (int64_t)atomic_load_explicit(&g_ny_realloc_count, memory_order_relaxed));
}

int64_t rt_runtime_realloc_count_raw(void) {
  return rt_untag_v(rt_runtime_realloc_count());
}

int64_t rt_request_native_oracle(void) { return rt_tag_v(0); }
int64_t rt_request_native_oracle_raw(void) { return 0; }
int64_t rt_request_tv_checks(int64_t trials) {
  (void)trials;
  return rt_tag_v(0);
}
int64_t rt_request_tv_checks_raw(int64_t trials) {
  (void)trials;
  return 0;
}

int64_t rt_mat4_to_buffer(int64_t m_lst, int64_t buf_ptr) {
  if (!is_ptr(m_lst) || !is_ptr(buf_ptr))
    return buf_ptr;
  float *buf = (float *)(uintptr_t)buf_ptr;
  for (int i = 0; i < 16; i++) {
    int64_t v = *(int64_t *)((char *)(uintptr_t)m_lst + 16 + (i + 2) * 8);
    double dv;
    if (is_int(v)) {
      dv = (double)(v >> 1);
    } else if (is_v_flt(v)) {
      memcpy(&dv, (void *)(uintptr_t)v, 8);
    } else {
      dv = 0.0;
    }
    buf[i] = (float)dv;
  }
  return buf_ptr;
}

int64_t rt_mat4_from_buffer(int64_t m_lst, int64_t buf_ptr) {
  if (!is_ptr(m_lst) || !is_ptr(buf_ptr))
    return m_lst;
  const float *buf = (const float *)(uintptr_t)buf_ptr;
  for (int i = 0; i < 16; i++) {
    double dv = (double)buf[i];
    int64_t bits;
    memcpy(&bits, &dv, 8);
    int64_t boxed = rt_flt_box_val(bits);
    *(int64_t *)((char *)(uintptr_t)m_lst + 16 + (i + 2) * 8) = boxed;
  }
  return m_lst;
}

int64_t rt_result_alloc(int64_t tag, int64_t v) {
  int64_t sz = (int64_t)sizeof(int64_t);
  int64_t res = rt_malloc(((int64_t)sz << 1) | 1);
  if (!res)
    return 0;
  *(int64_t *)((char *)(uintptr_t)res - 8) = tag;
  *(int64_t *)((char *)(uintptr_t)res - 16) = (sz << 1) | 1;
  *(int64_t *)(uintptr_t)res = v;
  return res;
}

int64_t rt_result_ok(int64_t v) { return rt_result_alloc(TAG_OK, v); }

int64_t rt_result_err(int64_t e) { return rt_result_alloc(TAG_ERR, e); }

int64_t rt_is_ok(int64_t v) { return is_v_ok(v) ? NY_IMM_TRUE : NY_IMM_FALSE; }
int64_t rt_is_err(int64_t v) {
  return is_v_err(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
}
int64_t rt_unwrap(int64_t v) {
  if (is_v_ok(v) || is_v_err(v)) {
    return *(int64_t *)(uintptr_t)v;
  }
  return v;
}

/*
 * Result payloads retain the language-value ABI, while NYIR scalar
 * slots are raw. Decode a tagged scalar before returning it to
 * generated native code.
 */
int64_t rt_result_unwrap_raw(int64_t v) { return rt_any_to_i64(rt_unwrap(v)); }
int64_t rt_result_unwrap_or_any(int64_t v, int64_t fallback) {
  return is_v_ok(v) ? rt_unwrap(v) : fallback;
}
int64_t rt_result_unwrap_or_raw(int64_t v, int64_t fallback) {
  if (is_v_ok(v)) {
    return rt_any_to_i64(rt_unwrap(v));
  }
  return fallback;
}
int64_t rt_varargs_new(int64_t n_v) {
  int64_t n = is_int(n_v) ? (n_v >> 1) : n_v;
  if (n < 0)
    n = 0;
  if (n > (INT64_MAX - 16) / 8)
    return 0;
  int64_t out = rt_malloc(rt_tag_v(16 + n * 8));
  if (!out)
    return 0;
  *(int64_t *)((char *)(uintptr_t)out - 8) = TAG_LIST;
  *(int64_t *)((char *)(uintptr_t)out + 0) = rt_tag_v(0);
  memset((char *)(uintptr_t)out + 8, 0, (size_t)n * 8 + 8);
  return out;
}

int64_t rt_list_new(int64_t n_v) {
  int64_t n = is_int(n_v) ? (n_v >> 1) : n_v;
  if (n < 0)
    n = 0;

  /*
   * `list(n)` allocates an EMPTY list with capacity n.  Use the native
   * tbuf layout (the same shape `[]` and append-able lists carry) so
   * that append / get / len / contains all work; the previous managed
   * heap layout (tag at payload - 8, odd-encoded length) was rejected
   * by rt_tbuf_append_raw, which clamped any `list(n)` list to
   * length zero.
   */
  int64_t out = rt_tbuf_new_raw(n, 8);
  if (!out)
    return 0;
  /*
   * tbuf_new seeds the length with the requested count; list() is
   * empty.
   */
  int64_t *hdr = (int64_t *)((uintptr_t)out - RT_NATIVE_TBUF_HEADER);
  hdr[1] = 0;
  return out;
}

int64_t rt_list_new_raw(int64_t capacity) {
  if (capacity < 0)
    capacity = 0;
  int64_t out = rt_tbuf_new_raw(capacity, 8);
  if (!out)
    return 0;
  int64_t *hdr = (int64_t *)((uintptr_t)out - RT_NATIVE_TBUF_HEADER);
  hdr[1] = 0;
  return out;
}

/*
 * Pre-sized list for typed `list<int>` declarations.  Unlike
 * `rt_list_new`, which allocates an empty (length=0) list suitable for
 * append-only use, this variant keeps the length at `n` so that indexed
 * writes and reads at positions 0..n-1 are valid immediately.  Both use
 * the same tbuf layout; the difference is whether `hdr[1]` is zeroed.
 */
int64_t rt_list_new_sized(int64_t n) {
  if (n < 0)
    n = 0;
  return rt_tbuf_new_raw(n, 8);
}

/*
 * Compiler-only allocation for counted-fill loops. Those loops write every
 * element through raw i64 stores before the list can be observed, so clearing
 * the payload is unnecessary. Keep ordinary sized lists zero-initialized.
 */
int64_t rt_list_new_sized_uninit(int64_t n) {
  if (n < 0)
    n = 0;
  return rt_tbuf_new_impl(n, 8, 1, false);
}

/*
 * Compiler-only constructor for the canonical counted fill `0 .. n`. The
 * caller proves that the source loop has no observable work besides writing
 * its index to each consecutive list slot.
 */
int64_t rt_list_new_i64_range(int64_t n) {
  int64_t list = rt_list_new_sized_uninit(n);
  if (!list)
    return 0;
  int64_t count = n > 0 ? n : 0;
  int64_t *data = (int64_t *)(uintptr_t)list;
  for (int64_t i = 0; i < count; ++i)
    data[i] = i;
  return list;
}

int64_t rt_list_as_tuple(int64_t lst) {
  lst = rt_tbuf_resolve_handle(lst);
  if (rt_tbuf_known_handle((uintptr_t)lst) &&
      rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      hdr[3] = rt_tbuf_capacity_word(hdr[3]) | RT_TBUF_TUPLE_FLAG;
      return lst;
    }
  }
  if (!is_ptr(lst) || !is_heap_ptr(lst))
    return lst;
  int64_t tag = *(int64_t *)((char *)(uintptr_t)lst - 8);
  if (tag == TAG_LIST || tag == TAG_TUPLE)
    *(int64_t *)((char *)(uintptr_t)lst - 8) = TAG_TUPLE;
  return lst;
}

int64_t rt_append(int64_t lst, int64_t val) {
  lst = rt_tbuf_resolve_handle(lst);
  if (rt_tbuf_known_handle((uintptr_t)lst) &&
      rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *base = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(base)) {
      /*
       * `__append` is the dynamic/any append boundary.  Its scalar payload
       * arrives in the tagged VM representation, even when the destination
       * still has the compact elem-8 layout.  Route every native buffer
       * through the tagged adapter so the adapter can decode that payload
       * once and upgrade elem-8 storage to descriptors when necessary.
       * Typed/raw append callers use the explicit tbuf raw entry points.
       */
      return rt_tbuf_append_tagged(lst, val,
                                   is_v_str(val));
    }
  }
  int64_t managed_lst = rt_heap_object_ptr(lst);
  if (!managed_lst ||
      *(int64_t *)((char *)(uintptr_t)managed_lst - 8) != TAG_LIST) {
    rt_fail(rt_alloc_string("err.type"),
            rt_alloc_string(is_int(lst) ? "append expects list, got int"
                                        : "append expects list"));
    return lst;
  }
  lst = managed_lst;
  int64_t len_v = *(int64_t *)((char *)(uintptr_t)lst + 0);
  int64_t n = is_int(len_v) ? (len_v >> 1) : len_v;
  int64_t cap_v = *(int64_t *)((char *)(uintptr_t)lst + 8);
  int64_t cap = is_int(cap_v) ? (cap_v >> 1) : cap_v;
  if (n >= cap) {
    static _Atomic int legacy_growth = -1;
    if (legacy_growth < 0) {
      const char *env = getenv("NYTRIX_NO_APPEND_GROWTH");
      legacy_growth = env && *env && strcmp(env, "0") != 0;
    }
    /*
     * Bound payload, alignment and allocation header before multiplying;
     * the allocator also stores its rounded body size as a tagged int.
     */
    const uint64_t max_bytes = (uint64_t)PTRDIFF_MAX < (uint64_t)(INT64_MAX >> 1)
                                   ? (uint64_t)PTRDIFF_MAX
                                   : (uint64_t)(INT64_MAX >> 1);
    const int64_t max_cap = (int64_t)((max_bytes - 47u - 16u) / 8u);
    if (cap < 0 || n != cap || cap >= max_cap)
      return lst;
    int64_t increment = cap <= max_cap / 2 && (!legacy_growth || cap < 1024)
                            ? cap
                            : cap >> 1;
    int64_t new_cap = cap == 0 ? 16 : cap + (increment > 0 ?
        (increment <= max_cap - cap ? increment : max_cap - cap) : 1);
    int64_t new_p = rt_malloc_uninit(16 + new_cap * 8);
    if (!new_p)
      return lst;
    *(int64_t *)((char *)(uintptr_t)new_p - 8) = TAG_LIST;
    *(int64_t *)((char *)(uintptr_t)new_p + 0) = len_v;
    *(int64_t *)((char *)(uintptr_t)new_p + 8) = (new_cap << 1) | 1;
    if (n > 0)
      memcpy((char *)(uintptr_t)new_p + 16, (char *)(uintptr_t)lst + 16,
             (size_t)n * 8);
    lst = new_p;
  }

  *(int64_t *)((char *)(uintptr_t)lst + 16 + n * 8) = val;
  *(int64_t *)((char *)(uintptr_t)lst + 0) = ((n + 1) << 1) | 1;
  return lst;
}

int64_t rt_list_reserve(int64_t lst, int64_t cap_v) {
  int64_t requested = is_int(cap_v) ? (cap_v >> 1) : cap_v;
  if (requested >= 0 &&
      rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr))
      return rt_tbuf_reserve(lst, requested);
  }
  if (!is_ptr(lst))
    return lst;
  if (rt_tagof(lst) != ((TAG_LIST << 1) | 1))
    return lst;
  int64_t want = is_int(cap_v) ? (cap_v >> 1) : cap_v;
  if (want <= 0)
    return lst;
  int64_t len_v = *(int64_t *)((char *)(uintptr_t)lst + 0);
  int64_t n = is_int(len_v) ? (len_v >> 1) : len_v;
  int64_t cap_v0 = *(int64_t *)((char *)(uintptr_t)lst + 8);
  int64_t cap = is_int(cap_v0) ? (cap_v0 >> 1) : cap_v0;
  if (cap >= want)
    return lst;
  int64_t new_p = rt_malloc_uninit(16 + want * 8);
  if (!new_p)
    return lst;
  *(int64_t *)((char *)(uintptr_t)new_p - 8) = TAG_LIST;
  *(int64_t *)((char *)(uintptr_t)new_p + 0) = len_v;
  *(int64_t *)((char *)(uintptr_t)new_p + 8) = rt_tag_v(want);
  if (n > 0)
    memcpy((char *)(uintptr_t)new_p + 16, (char *)(uintptr_t)lst + 16,
           (size_t)n * 8);
  return new_p;
}

int64_t rt_list_sum_int_range(int64_t lst, int64_t start_v, int64_t stop_v) {
  if (lst && rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                       RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t len = hdr[1];
      /*
       * Native tbuf calls use unboxed i64 indices.  The boxed list path
       * below is the interpreter/legacy ABI and deliberately keeps
       * tagged indices.
       */
      int64_t start = start_v;
      int64_t stop = stop_v;
      if (start < 0)
        start = 0;
      if (stop > len)
        stop = len;
      int64_t sum = 0;
      for (int64_t i = start; i < stop; ++i) {
        int64_t item = rt_tbuf_get(lst, i, 0);
        sum += item;
      }
      return rt_tag_v(sum);
    }
  }
  if (!is_ptr(lst) || !is_heap_ptr(lst))
    return rt_tag_v(0);
  int64_t tag = *(int64_t *)((char *)(uintptr_t)lst - 8);
  if (tag != TAG_LIST && tag != TAG_TUPLE)
    return rt_tag_v(0);

  int64_t len_v = *(int64_t *)((char *)(uintptr_t)lst + 0);
  int64_t len = rt_untag_v(len_v);
  int64_t start = rt_untag_v(start_v);
  int64_t stop = rt_untag_v(stop_v);
  if (start < 0)
    start = 0;
  if (stop > len)
    stop = len;
  if (stop <= start)
    return rt_tag_v(0);

  int64_t sum = 0;
  int64_t *items = (int64_t *)((char *)(uintptr_t)lst + 16);
  for (int64_t i = start; i < stop; ++i) {
    int64_t v = items[i];
    if (is_int(v)) {
      sum += v >> NY_VALUE_INT_SHIFT;
    } else if (is_v_flt(v)) {
      extern int64_t rt_flt_to_int(int64_t v);
      sum += rt_untag_v(rt_flt_to_int(v));
    } else if (is_ptr(v) && is_heap_ptr(v) &&
               *(int64_t *)((char *)(uintptr_t)v - 8) == TAG_BIGINT) {
      extern int64_t rt_bigint_to_int(int64_t v);
      sum += rt_untag_v(rt_bigint_to_int(v));
    } else if (NY_NATIVE_IS(v)) {
      sum += rt_untag_v(v);
    }
  }
  return rt_tag_v(sum);
}

static inline int64_t rt_dict_raw_i64(int64_t v) {
  return is_int(v) ? (v >> 1) : v;
}

static inline uint64_t rt_dict_hash_mix64(uint64_t bits) {
  bits ^= bits >> 33;
  bits *= 0xff51afd7ed558ccdULL;
  bits ^= bits >> 33;
  bits *= 0xc4ceb9fe1a85ec53ULL;
  bits ^= bits >> 33;
  return bits & 2147483647u;
}

static uint64_t rt_dict_hash_raw(int64_t key) {
  if (is_int(key))
    return (uint64_t)(key >> 1);
  /*
   * Raw i64 keys crossing into a managed dictionary use the BigInt
   * representation when they exceed the immediate range. Keep their hash in
   * the same numeric domain as tagged small integers; rt_eq performs the
   * corresponding value comparison during probing.
   */
  if (rt_value_tag(key) == TAG_BIGINT)
    return (uint64_t)rt_bigint_to_i64_raw(key);
  if (rt_is_nil_imm(key))
    return 0x4e494cULL;
  if (key == NY_IMM_FALSE)
    return 0x46414c5345ULL;
  if (is_v_str(key))
    return rt_untag_v(rt_str_hash(key));
  if (is_v_flt(key)) {
    uint64_t bits = (uint64_t)_rt_flt_unbox_val(key);
    if (bits == 0x8000000000000000ULL)
      bits = 0;
    if ((bits & 0x7ff0000000000000ULL) == 0x7ff0000000000000ULL &&
        (bits & 0x000fffffffffffffULL) != 0)
      bits = 0x7ff8000000000000ULL;
    return rt_dict_hash_mix64(bits);
  }
  if (is_ptr(key))
    return (((uint64_t)key) >> 3) & 2147483647u;
  return 0;
}

static inline int rt_dict_key_eq_fast(int64_t a, int64_t b) {
  return a == b || rt_eq(a, b) == NY_IMM_TRUE;
}

static inline int64_t rt_dict_table_base(int64_t d) {
  return *(int64_t *)((char *)(uintptr_t)d + 16);
}

static int64_t rt_dict_find_off_table(int64_t t, int64_t cap, int64_t key,
                                      bool tagged) {
  if (cap <= 0 || !t)
    return -1;
  uint64_t mask = (uint64_t)(cap - 1);
  uint64_t idx = rt_dict_hash_raw(key) & mask;
  int64_t first_tomb = -1;
  for (int64_t i = 0; i < cap; i++) {
    int64_t off = (int64_t)idx * 24;
    int64_t state = *(int64_t *)((char *)(uintptr_t)t + off + 16);
    if (tagged && state)
      state = rt_untag_v(state);
    if (!state)
      return first_tomb >= 0 ? first_tomb : off;
    if (state == 1) {
      int64_t slot_key = *(int64_t *)((char *)(uintptr_t)t + off);
      if (rt_dict_key_eq_fast(slot_key, key))
        return off;
    } else if (state == 2 && first_tomb < 0) {
      first_tomb = off;
    }
    idx = (idx + 1) & mask;
  }
  return first_tomb;
}

static void rt_dict_insert_raw_table(int64_t t, int64_t cap, int64_t key,
                                     int64_t value) {
  int64_t off = rt_dict_find_off_table(t, cap, key, false);
  if (off < 0)
    return;
  *(int64_t *)((char *)(uintptr_t)t + off) = key;
  *(int64_t *)((char *)(uintptr_t)t + off + 8) = value;
  *(int64_t *)((char *)(uintptr_t)t + off + 16) = 1;
}

int64_t rt_dict_reserve(int64_t d, int64_t additional_v) {
  ny_native_dict_t *native = ny_native_dict_ptr(d);
  if (native) {
    int64_t additional =
        is_int(additional_v) ? (additional_v >> 1) : additional_v;
    if (additional <= 0)
      return d;
    if (additional > INT64_MAX / 2 - native->length)
      rt_container_oom("out of memory reserving dict\n");
    int64_t want = native->length + additional;
    int64_t cap = native->capacity;
    int64_t need = cap < 8 ? 8 : cap;
    while (need < want * 2 && need <= INT64_MAX / 2)
      need *= 2;
    if (need > cap && !ny_native_dict_resize(native, need))
      rt_container_oom("out of memory reserving dict\n");
    return d;
  }
  if (!is_ptr(d) || !is_heap_ptr(d))
    return d;
  if (*(int64_t *)((char *)(uintptr_t)d - 8) != TAG_DICT)
    return d;
  int64_t additional =
      is_int(additional_v) ? (additional_v >> 1) : additional_v;
  if (additional <= 0)
    return d;
  int64_t count = rt_dict_raw_i64(*(int64_t *)((char *)(uintptr_t)d + 0));
  int64_t cap = rt_dict_raw_i64(*(int64_t *)((char *)(uintptr_t)d + 8));
  if (additional > INT64_MAX - count)
    rt_container_oom("out of memory reserving dict\n");
  int64_t want_count = count + additional;
  int64_t min_cap = want_count > (INT64_MAX / 2) ? INT64_MAX : want_count * 2;
  int64_t want_cap = 8;
  while (want_cap > 0 && want_cap < min_cap && want_cap <= (INT64_MAX / 2))
    want_cap *= 2;
  if (want_cap <= 0 || cap >= want_cap)
    return d;
  if (want_cap > (INT64_MAX - 16) / 24)
    rt_container_oom("out of memory reserving dict\n");
  int64_t t = rt_dict_table_base(d);
  int64_t nt = rt_malloc(16 + want_cap * 24);
  if (!nt)
    rt_container_oom("out of memory reserving dict\n");
  *(int64_t *)((char *)(uintptr_t)nt - 8) = TAG_DICT_TBL;
  for (int64_t i = 0; i < cap; i++) {
    int64_t off = (int64_t)i * 24;
    int64_t state = *(int64_t *)((char *)(uintptr_t)t + off + 16);
    if (state == 1) {
      int64_t key = *(int64_t *)((char *)(uintptr_t)t + off);
      int64_t value = *(int64_t *)((char *)(uintptr_t)t + off + 8);
      rt_dict_insert_raw_table(nt, want_cap, key, value);
    }
  }
  *(int64_t *)((char *)(uintptr_t)d + 8) = want_cap;
  *(int64_t *)((char *)(uintptr_t)d + 16) = nt;
  rt_free(t);
  return d;
}

int64_t rt_load_item(int64_t lst, int64_t i_v) {
  return rt_load_item_fast(lst, i_v);
}

int64_t rt_load_item_any(int64_t lst, int64_t i_v) {
  /*
   * Dynamic callers may carry a native tbuf in its compact handle form.
   * Resolve that representation before selecting the sequence ABI; checking
   * the encoded word directly falls through to the legacy list path and
   * loses nested values only when the handle crosses an `any` boundary.
   */
  lst = rt_tbuf_resolve_handle(lst);
  int64_t index = is_int(i_v) ? rt_untag_v(i_v) : i_v;
  if (!lst)
    return 0;
  if (rt_tbuf_known_handle((uintptr_t)lst))
    return rt_tbuf_index_any_raw(lst, index);
  int64_t raw = rt_load_item_fast(lst, index);
  /*
   * Managed list slots contain canonical tagged values.  Raw scalar slots
   * produced by the legacy LLVM list builder are boxed at this one explicit
   * dynamic boundary; pointers, strings, booleans, and nil pass unchanged.
   */
  if (is_int(raw) || rt_is_bool_imm(raw) || rt_native_is_str(raw) ||
      is_v_str(raw) || is_ptr(raw) || !raw)
    return raw;
  return rt_tag_v(raw);
}

int64_t rt_store_item(int64_t lst, int64_t i_v, int64_t val) {
  return rt_store_item_fast(lst, i_v, val);
}

int64_t rt_load_item_fast(int64_t lst, int64_t i_v) {
  if (!lst)
    return 0;
  if (rt_sequence_tag(lst) == TAG_RANGE ||
      (rt_heap_object_ptr(lst) &&
       *(int64_t *)((char *)(uintptr_t)rt_heap_object_ptr(lst) - 8) ==
           TAG_RANGE))
    return rt_range_index_read_raw(lst, i_v);
  if (rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr))
      return rt_tbuf_get(lst, i_v, 0);
  }
  return _rt_load_item_fast(lst, i_v);
}

/*
 * Whether a stored machine word is a dynamic language value rather than a raw
 * scalar.  Native dictionaries are calloc-allocated registry payloads and
 * magic-tbuf lists carry their header inline, so neither is covered by the
 * managed-heap probes; both would otherwise be pre-tagged as integers.
 */
static bool rt_store_word_is_dynamic(int64_t value) {
  return rt_is_bool_imm(value) || is_v_str(value) ||
         is_v_flt(value) || rt_heap_object_ptr(value) != 0 ||
         ny_native_dict_ptr(value) != NULL ||
         rt_magic_tbuf_elem_size(value) > 0 || NY_NATIVE_IS(value);
}

int64_t rt_store_item_fast(int64_t lst, int64_t i_v, int64_t val) {
  if (!lst)
    return 0;
  /*
   * A previous dynamic store may have widened this list and left a
   * forwarding header at the original handle. Resolve it before inspecting
   * the element width or writing the next literal slot.
   */
  lst = rt_tbuf_resolve_handle(lst);
  /*
   * This public helper is the language-value ABI used by the interpreter and
   * legacy LLVM path: its index is a tagged Ny integer.  Native lowering uses
   * the explicit *_raw entry point below, where odd raw positions remain
   * valid indices.
   */
  int64_t raw_i = is_int(i_v) ? rt_untag_v(i_v) : i_v;
  int64_t raw_val = is_int(val) ? rt_untag_v(val) : val;
  int64_t tagged_val = (is_int(val) || rt_store_word_is_dynamic(val) ||
                        !ny_small_int_fits_i64(val))
                           ? val
                           : rt_tag_v(val);
  if (rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    /*
     * Legacy LLVM builds list literals through this language-value entry
     * point.  An elem-8 list has no per-slot type metadata, so a pointer-like
     * value (especially a string passed through an `any` parameter) cannot
     * safely share that representation with its neighboring raw integers.
     * Promote before storing the first dynamic value; the descriptor setter
     * records its runtime tag and the promotion reclassifies prior scalars.
     */
    bool dynamic_element = rt_store_word_is_dynamic(val);
    if (rt_tbuf_header_valid(hdr) && hdr[2] == 8 && dynamic_element) {
      lst = rt_tbuf_promote_descriptor(lst);
      hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    }
    if (rt_tbuf_header_valid(hdr) && hdr[2] >= 24)
      return rt_tbuf_set_tagged(lst, raw_i, val) ? tagged_val : 0;
    if (rt_tbuf_header_valid(hdr))
      return rt_tbuf_set_i64_raw(lst, raw_i, raw_val) ? tagged_val : 0;
  }
  return _rt_store_item_fast(lst, raw_i, tagged_val);
}

/*
 * The private `__store_item_fast` primitive has a raw NYIR contract: its
 * index and scalar payload are already unboxed.  Keep that contract separate
 * from the public/dynamic store above; testing `is_int` cannot distinguish a
 * raw odd payload such as 1 from tagged language integer zero.
 */
int64_t rt_store_item_fast_raw(int64_t lst, int64_t index, int64_t value) {
  if (!lst)
    return 0;
  lst = rt_tbuf_resolve_handle(lst);
  if (rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      bool dynamic_element = rt_store_word_is_dynamic(value);
      if (is_v_flt(value)) {
        int64_t bits = rt_f64_bits(rt_flt_unbox_double(value));
        return rt_tbuf_set_f64_bits(lst, index, bits) ? value : 0;
      }
      if (hdr[2] == 8 && dynamic_element) {
        lst = rt_tbuf_promote_descriptor(lst);
        hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
      }
      if (hdr[2] >= 24) {
        int64_t tagged =
            rt_store_word_is_dynamic(value) ? value : rt_tag_v(value);
        return rt_tbuf_set_tagged(lst, index, tagged) ? value : 0;
      }
      return rt_tbuf_set_i64_raw(lst, index, value) ? value : 0;
    }
  }
  return _rt_store_item_fast(lst, index, value);
}

static int rt_sort_list_cmp(const void *ap, const void *bp) {
  int64_t a = *(const int64_t *)ap;
  int64_t b = *(const int64_t *)bp;
  if (rt_native_is_str(a) && rt_native_is_str(b))
    return (int)rt_cstr_cmp(a, b);
  if (is_v_str(a) && is_v_str(b)) {
    if (rt_lt(a, b) == NY_IMM_TRUE)
      return -1;
    if (rt_lt(b, a) == NY_IMM_TRUE)
      return 1;
    return 0;
  }
  if (rt_lt(a, b) == NY_IMM_TRUE)
    return -1;
  if (rt_lt(b, a) == NY_IMM_TRUE)
    return 1;
  return 0;
}

static int rt_sort_raw_i64_cmp(const void *ap, const void *bp) {
  int64_t a = *(const int64_t *)ap;
  int64_t b = *(const int64_t *)bp;
  return (a > b) - (a < b);
}

static int rt_sort_raw_string_cmp(const void *ap, const void *bp) {
  int64_t a = *(const int64_t *)ap;
  int64_t b = *(const int64_t *)bp;
  if (rt_native_is_str(a) && rt_native_is_str(b))
    return (int)rt_cstr_cmp(a, b);
  /*
   * Tagged Ny strings are also valid sequence elements.  rt_lt owns their
   * counted-string comparison path, unlike the raw-word pointer comparator.
   */
  if (is_v_str(a) && is_v_str(b)) {
    if (rt_lt(a, b) == NY_IMM_TRUE)
      return -1;
    if (rt_lt(b, a) == NY_IMM_TRUE)
      return 1;
    return 0;
  }
  return rt_sort_raw_i64_cmp(ap, bp);
}

int64_t rt_sort_list(int64_t lst) {
  lst = rt_tbuf_resolve_handle(lst);
  if (!is_ptr(lst))
    return lst;
  if (rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      int64_t n = hdr[1];
      if (n > 1 && hdr[2] == (int64_t)sizeof(int64_t)) {
        int64_t first = *(int64_t *)(uintptr_t)lst;
        int (*cmp)(const void *, const void *) =
            is_v_str(first)
                ? rt_sort_raw_string_cmp
                : rt_sort_raw_i64_cmp;
        qsort((void *)(uintptr_t)lst, (size_t)n, sizeof(int64_t), cmp);
      } else if (n > 1 && hdr[2] >= 24) {
        /*
         * Descriptor buffers keep each dynamic element in a tagged slot
         * record, so qsort cannot move their raw words independently. Sort
         * through the typed accessors to preserve value tags and ownership.
         */
        for (int64_t i = 1; i < n; i++) {
          int64_t j = i;
          while (j > 0) {
            int64_t left = rt_tbuf_index_any_raw(lst, j - 1);
            int64_t right = rt_tbuf_index_any_raw(lst, j);
            if (rt_lt(right, left) != NY_IMM_TRUE)
              break;
            rt_tbuf_set_tagged(lst, j - 1, right);
            rt_tbuf_set_tagged(lst, j, left);
            j--;
          }
        }
      }
      return lst;
    }
  }
  if (!is_heap_ptr(lst))
    return lst;
  int64_t tag = *(int64_t *)((char *)(uintptr_t)lst - 8);
  if (tag != TAG_LIST && tag != TAG_TUPLE)
    return lst;
  int64_t tagged_len = *(int64_t *)((char *)(uintptr_t)lst + 0);
  int64_t n = is_int(tagged_len) ? (tagged_len >> 1) : tagged_len;
  if (n > 1)
    qsort((void *)((char *)(uintptr_t)lst + 16), (size_t)n, sizeof(int64_t),
          rt_sort_list_cmp);
  return lst;
}

static int rt_sort_char_cmp(const void *ap, const void *bp) {
  unsigned char a = *(const unsigned char *)ap;
  unsigned char b = *(const unsigned char *)bp;
  return (a > b) - (a < b);
}

static int64_t rt_sequence_tag(int64_t v) {
  if (rt_magic_tbuf_elem_size(v) > 0) {
    int64_t *hdr = (int64_t *)((uintptr_t)v - RT_NATIVE_TBUF_HEADER);
    return rt_tbuf_word_is_tuple(hdr[3]) ? TAG_TUPLE : TAG_LIST;
  }
  if (!is_ptr(v) || !is_heap_ptr(v))
    return 0;
  return *(int64_t *)((char *)(uintptr_t)v - 8);
}

static int64_t rt_tagged_raw_i64(int64_t v) { return is_int(v) ? (v >> 1) : v; }

static int64_t rt_range_new_impl(int64_t start, int64_t stop, int64_t step) {
  if (step == 0)
    step = 1;
  int64_t obj = rt_malloc(rt_tag_v(24));
  if (!obj)
    return 0;
  *(int64_t *)((char *)(uintptr_t)obj - 8) = TAG_RANGE;
  *(int64_t *)((char *)(uintptr_t)obj + 0) = start;
  *(int64_t *)((char *)(uintptr_t)obj + 8) = stop;
  *(int64_t *)((char *)(uintptr_t)obj + 16) = step;
  return obj;
}

int64_t rt_range_new(int64_t start_v, int64_t stop_v, int64_t step_v) {
  /*
   * This entry is the language-value ABI: decode each operand independently.
   * Native callers use rt_range_new_raw, so representation cannot be guessed
   * from the parity of an unrelated operand.
   */
  int64_t start = is_int(start_v) ? rt_untag_v(start_v) : start_v;
  int64_t stop = is_int(stop_v) ? rt_untag_v(stop_v) : stop_v;
  int64_t step = is_int(step_v) ? rt_untag_v(step_v) : step_v;
  return rt_range_new_impl(start, stop, step);
}

int64_t rt_range_new_raw(int64_t start, int64_t stop, int64_t step) {
  return rt_range_new_impl(start, stop, step);
}

int64_t rt_range_values_raw(int64_t range) {
  /*
   * rt_range_new returns the payload pointer directly.  Do not require
   * the managed-value unboxing helper here: native calls receive that
   * raw handle and the helper may intentionally reject it as a tagged
   * value.
   */
  int64_t heap =
      rt_sequence_tag(range) == TAG_RANGE ? range : rt_heap_object_ptr(range);
  if (!heap || *(int64_t *)((char *)(uintptr_t)heap - 8) != TAG_RANGE)
    return rt_tbuf_new_raw(0, 8);
  int64_t start = *(int64_t *)(uintptr_t)heap;
  int64_t stop = *(int64_t *)((char *)(uintptr_t)heap + 8);
  int64_t step = *(int64_t *)((char *)(uintptr_t)heap + 16);
  int64_t count = 0;
  if (step > 0 && start < stop)
    count = (stop - start + step - 1) / step;
  else if (step < 0 && start > stop)
    count = (start - stop - step - 1) / (-step);
  int64_t out = rt_tbuf_new_raw(count, 8);
  if (!out)
    return 0;
  /*
   * Eight-byte native tbufs are raw scalar slots.  Tagging these
   * integers makes 1 indistinguishable from raw zero at the dynamic
   * comparison ABI.
   */
  for (int64_t i = 0, value = start; i < count; ++i, value += step)
    ((int64_t *)(uintptr_t)out)[i] = value;
  return out;
}

static int64_t rt_list_copy_with_tag(int64_t src, int64_t tag) {
  const int64_t *tbuf_header = NULL;
  if (rt_tbuf_check_fast_lookup(src, &tbuf_header) == RT_TBUF_OK) {
    int64_t out = rt_tbuf_clone_raw(src);
    if (!out)
      return 0;
    int64_t *out_header = (int64_t *)((uintptr_t)out - RT_NATIVE_TBUF_HEADER);
    if (tag == TAG_LIST)
      out_header[3] &= ~RT_TBUF_TUPLE_FLAG;
    else if (tag == TAG_TUPLE)
      out_header[3] |= RT_TBUF_TUPLE_FLAG;
    return out;
  }
  int64_t n = rt_tagged_raw_i64(*(int64_t *)((char *)(uintptr_t)src + 0));
  if (n < 0)
    n = 0;
  int64_t out = rt_list_new(rt_tag_v(n));
  if (!out)
    return 0;
  *(int64_t *)((char *)(uintptr_t)out + 0) = rt_tag_v(n);
  if (n > 0)
    memcpy((char *)(uintptr_t)out + 16, (char *)(uintptr_t)src + 16,
           (size_t)n * sizeof(int64_t));
  *(int64_t *)((char *)(uintptr_t)out - 8) = tag;
  return out;
}

int64_t rt_adt_alloc(int64_t nfields, int64_t tag) {
  int64_t n = is_int(nfields) ? rt_untag_v(nfields) : nfields;
  int64_t t = is_int(tag) ? rt_untag_v(tag) : tag;
  if (n < 0)
    n = 0;
  /*
   * The allocator size is encoded as a shifted byte count.  Reject
   * hostile field counts before either the multiplication or the
   * encoding can wrap.
   */
  if (n > INT64_MAX / (int64_t)sizeof(int64_t))
    return 0;
  int64_t bytes = n * sizeof(int64_t);
  if ((uint64_t)bytes > (UINT64_MAX >> 1))
    return 0;
  int64_t p = rt_malloc(((uint64_t)bytes << 1) | 1u);
  if (p) {
    *(int64_t *)((char *)(uintptr_t)p - 8) = t;
  }
  return p;
}

int64_t rt_adt_tag(int64_t v) { return ny_value_heap_tag(v); }

static char g_single_char_table[256][2];
static bool g_single_char_table_inited = false;

static void init_single_char_table(void) {
  if (!g_single_char_table_inited) {
    for (int i = 0; i < 256; i++) {
      g_single_char_table[i][0] = (char)i;
      g_single_char_table[i][1] = '\0';
    }
    g_single_char_table_inited = true;
  }
}

int64_t rt_cstr_get_raw(int64_t str_v, int64_t idx_v) {
  return rt_cstr_scalar_at(str_v, idx_v, false);
}

int64_t rt_cstr_index_read_raw(int64_t str_v, int64_t idx_v) {
  return rt_cstr_scalar_at(str_v, idx_v, true);
}

size_t rt_utf8_valid_width(const unsigned char *s, size_t remaining) {
  if (!s || remaining == 0)
    return 0;
  unsigned char a = s[0];
  if (a <= 0x7f)
    return 1;
  if (a >= 0xc2 && a <= 0xdf)
    return remaining >= 2 && (s[1] & 0xc0) == 0x80 ? 2 : 0;
  if (remaining >= 3 && a == 0xe0)
    return s[1] >= 0xa0 && s[1] <= 0xbf && (s[2] & 0xc0) == 0x80 ? 3 : 0;
  if (remaining >= 3 && ((a >= 0xe1 && a <= 0xec) || (a >= 0xee && a <= 0xef)))
    return (s[1] & 0xc0) == 0x80 && (s[2] & 0xc0) == 0x80 ? 3 : 0;
  if (remaining >= 3 && a == 0xed)
    return s[1] >= 0x80 && s[1] <= 0x9f && (s[2] & 0xc0) == 0x80 ? 3 : 0;
  if (remaining >= 4 && a == 0xf0)
    return s[1] >= 0x90 && s[1] <= 0xbf && (s[2] & 0xc0) == 0x80 &&
                   (s[3] & 0xc0) == 0x80
               ? 4
               : 0;
  if (remaining >= 4 && a >= 0xf1 && a <= 0xf3)
    return (s[1] & 0xc0) == 0x80 && (s[2] & 0xc0) == 0x80 &&
                   (s[3] & 0xc0) == 0x80
               ? 4
               : 0;
  if (remaining >= 4 && a == 0xf4)
    return s[1] >= 0x80 && s[1] <= 0x8f && (s[2] & 0xc0) == 0x80 &&
                   (s[3] & 0xc0) == 0x80
               ? 4
               : 0;
  return 0;
}

/*
 * String slicing treats an invalid byte as one replacement-width character,
 * matching core.str.utf8_len's recovery policy.
 */
static size_t rt_utf8_width(const unsigned char *s, size_t remaining) {
  size_t width = rt_utf8_valid_width(s, remaining);
  return width ? width : 1;
}

static int64_t rt_cstr_scalar_len(int64_t str_v) {
  if (!str_v)
    return 0;
  const char *src = (const char *)(uintptr_t)str_v;
  size_t bytes = is_v_str(str_v) ? rt_tagged_str_len(str_v) : strlen(src);
  const unsigned char *raw = (const unsigned char *)src;
  int64_t count = 0;
  for (size_t pos = 0; pos < bytes;) {
    size_t width = rt_utf8_width(raw + pos, bytes - pos);
    pos += width <= bytes - pos ? width : 1;
    count++;
  }
  return count;
}

static int64_t rt_cstr_scalar_at(int64_t str_v, int64_t idx_v, bool checked) {
  if (!str_v)
    return checked ? rt_index_oob_cstr() : (int64_t)(uintptr_t)"";
  const char *src = (const char *)(uintptr_t)str_v;
  size_t bytes = is_v_str(str_v) ? rt_tagged_str_len(str_v) : strlen(src);
  const unsigned char *raw = (const unsigned char *)src;
  int64_t index = idx_v;
  int64_t count = rt_cstr_scalar_len(str_v);
  if (index < 0)
    index += count;
  if (index < 0 || index >= count)
    return checked ? rt_index_oob_cstr() : (int64_t)(uintptr_t)"";
  size_t pos = 0;
  for (int64_t i = 0; i < index; ++i) {
    size_t width = rt_utf8_width(raw + pos, bytes - pos);
    pos += width <= bytes - pos ? width : 1;
  }
  size_t width = rt_utf8_width(raw + pos, bytes - pos);
  if (width > bytes - pos)
    width = 1;
  if (width == 1) {
    init_single_char_table();
    return (int64_t)(uintptr_t)g_single_char_table[raw[pos]];
  }
  return rt_alloc_string_len(src + pos, width);
}

int64_t rt_cstr_slice(int64_t str_ptr, int64_t start, int64_t stop) {
  if (!str_ptr)
    return rt_alloc_string_len("", 0);
  const char *src = (const char *)(uintptr_t)str_ptr;
  size_t bytes = is_v_str(str_ptr) ? rt_tagged_str_len(str_ptr) : strlen(src);
  const unsigned char *raw = (const unsigned char *)src;
  int64_t count = 0;
  for (size_t pos = 0; pos < bytes;) {
    size_t width = rt_utf8_width(raw + pos, bytes - pos);
    pos += width <= bytes - pos ? width : 1;
    count++;
  }
  if (start < 0)
    start += count;
  if (stop < 0)
    stop += count;
  if (start < 0)
    start = 0;
  if (stop < 0)
    stop = 0;
  if (start > count)
    start = count;
  if (stop > count)
    stop = count;
  if (start >= stop)
    return rt_alloc_string_len("", 0);

  size_t begin_byte = 0, end_byte = 0;
  int64_t cp = 0;
  for (size_t pos = 0; pos < bytes && cp < stop;) {
    if (cp == start)
      begin_byte = pos;
    size_t width = rt_utf8_width(raw + pos, bytes - pos);
    pos += width <= bytes - pos ? width : 1;
    cp++;
    if (cp == stop)
      end_byte = pos;
  }
  if (end_byte < begin_byte)
    return rt_alloc_string_len("", 0);
  return rt_alloc_string_len(src + begin_byte, end_byte - begin_byte);
}

int64_t rt_cstr_reverse(int64_t str_ptr) {
  if (!str_ptr)
    return rt_alloc_string_len("", 0);
  const char *src = (const char *)(uintptr_t)str_ptr;
  size_t bytes = is_v_str(str_ptr) ? rt_tagged_str_len(str_ptr) : strlen(src);
  const unsigned char *raw = (const unsigned char *)src;
  size_t count = 0;
  for (size_t pos = 0; pos < bytes;) {
    size_t width = rt_utf8_width(raw + pos, bytes - pos);
    pos += width <= bytes - pos ? width : 1;
    count++;
  }
  if (count > SIZE_MAX / sizeof(size_t) - 1)
    return 0;
  size_t *offsets = malloc((count + 1) * sizeof(*offsets));
  char *out = malloc(bytes ? bytes : 1);
  if (!offsets || !out) {
    free(offsets);
    free(out);
    return 0;
  }
  size_t pos = 0;
  for (size_t i = 0; i < count; ++i) {
    offsets[i] = pos;
    size_t width = rt_utf8_width(raw + pos, bytes - pos);
    pos += width <= bytes - pos ? width : 1;
  }
  offsets[count] = bytes;
  size_t written = 0;
  while (count > 0) {
    size_t begin = offsets[count - 1];
    size_t width = offsets[count] - begin;
    memcpy(out + written, src + begin, width);
    written += width;
    count--;
  }
  free(offsets);
  int64_t result = rt_alloc_string_len(out, written);
  free(out);
  return result;
}

int64_t rt_cstr_repeat(int64_t str_ptr, int64_t count) {
  if (!str_ptr || count <= 0)
    return rt_alloc_string_len("", 0);
  const char *src = (const char *)(uintptr_t)str_ptr;
  size_t length = is_v_str(str_ptr) ? rt_tagged_str_len(str_ptr) : strlen(src);
  if (length == 0)
    return str_ptr;
  if ((uint64_t)count > SIZE_MAX / length ||
      length * (size_t)count > SIZE_MAX - 1)
    return 0;
  size_t total = length * (size_t)count;
  /*
   * Large strings are never interned. Fill their final managed allocation
   * directly instead of constructing a second, unmanaged copy first. Every
   * byte (including the terminator) is initialized before publication, as
   * in rt_str_repeat. Keep the short string interning/SSO path unchanged.
   */
  if (total > RT_INTERN_MAX_LEN && total < (size_t)(INT64_MAX >> 1)) {
    int64_t result = rt_malloc_uninit(rt_tag_v((int64_t)total + 1));
    if (!result)
      return 0;
    char *destination = (char *)(uintptr_t)result;
    rt_str_repeat_copy(destination, src, length, total);
    destination[total] = '\0';
    return rt_init_str_raw(result, (int64_t)total);
  }
  char *out = malloc(total + 1);
  if (!out)
    return 0;
  rt_str_repeat_copy(out, src, length, total);
  out[total] = '\0';
  int64_t value = rt_alloc_string_len(out, total);
  free(out);
  return value;
}

static int64_t rt_range_count_raw(int64_t start, int64_t stop, int64_t step) {
  if (step == 0)
    return 0;
  if (step > 0) {
    if (start >= stop)
      return 0;
    return ((stop - start - 1) / step) + 1;
  }
  if (start <= stop)
    return 0;
  return ((start - stop - 1) / -step) + 1;
}

static int64_t rt_range_to_list(int64_t rng) {
  size_t hsz = rt_get_heap_size(rng);
  if (hsz < 24 || hsz > 32)
    return 0;
  int64_t start = rt_tagged_raw_i64(*(int64_t *)((char *)(uintptr_t)rng + 0));
  int64_t stop = rt_tagged_raw_i64(*(int64_t *)((char *)(uintptr_t)rng + 8));
  int64_t step = rt_tagged_raw_i64(*(int64_t *)((char *)(uintptr_t)rng + 16));
  int64_t n = rt_range_count_raw(start, stop, step);
  if (n < 0)
    n = 0;
  int64_t out = rt_list_new(rt_tag_v(n));
  if (!out)
    return 0;
  *(int64_t *)((char *)(uintptr_t)out + 0) = rt_tag_v(n);
  int64_t cur = start;
  for (int64_t i = 0; i < n; i++) {
    *(int64_t *)((char *)(uintptr_t)out + 16 + i * 8) = rt_tag_v(cur);
    cur += step;
  }
  return out;
}

static int64_t rt_sorted_string_copy(int64_t s) {
  bool native_cstr = !is_v_str(s) && rt_native_is_str(s);
  size_t len = native_cstr ? (size_t)rt_cstr_len(s) : rt_tagged_str_len(s);
  if (len <= 1)
    return native_cstr ? rt_alloc_string_len((const char *)(uintptr_t)s, len)
                       : s;
  char *buf = (char *)malloc(len);
  if (!buf)
    return s;
  memcpy(buf, (const void *)(uintptr_t)s, len);
  qsort(buf, len, sizeof(char), rt_sort_char_cmp);
  int64_t out = rt_alloc_string_len(buf, len);
  free(buf);
  return out ? out : s;
}

int64_t rt_sort_any(int64_t xs) {
  if (is_v_str(xs))
    return rt_sorted_string_copy(xs);
  int64_t tag = rt_sequence_tag(xs);
  if (tag == TAG_LIST)
    return rt_sort_list(xs);
  if (tag == TAG_TUPLE) {
    int64_t out = rt_list_copy_with_tag(xs, TAG_TUPLE);
    return out ? rt_sort_list(out) : xs;
  }
  if (tag == TAG_RANGE) {
    int64_t out = rt_range_to_list(xs);
    if (!out)
      return xs;
    return rt_sort_list(out);
  }
  return xs;
}

int64_t rt_sorted_any(int64_t xs) {
  if (is_v_str(xs))
    return rt_sorted_string_copy(xs);
  int64_t tag = rt_sequence_tag(xs);
  if (tag == TAG_LIST || tag == TAG_TUPLE) {
    int64_t out = rt_list_copy_with_tag(xs, TAG_LIST);
    return out ? rt_sort_list(out) : xs;
  }
  if (tag == TAG_RANGE) {
    int64_t out = rt_range_to_list(xs);
    if (!out)
      return xs;
    return rt_sort_list(out);
  }
  return rt_sort_any(xs);
}

int64_t rt_list_len(int64_t lst) {
  /*
   * Keep list predicates, length reads, and indexed reads consistent for
   * encoded typed-list values returned through a dynamic boundary.
   */
  lst = rt_tbuf_resolve_handle(lst);
  if (lst && rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                       RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr))
      return rt_tag_v(hdr[1]);
  }
  if (!is_ptr(lst))
    return 0;
  if (is_heap_ptr(lst)) {
    int64_t tag = *(int64_t *)((char *)(uintptr_t)lst - 8);
    if (tag == TAG_LIST || tag == TAG_TUPLE) {
      int64_t len_v = *(int64_t *)((char *)(uintptr_t)lst + 0);
      return is_int(len_v) ? len_v : rt_tag_v(len_v);
    }
  }
  int64_t tagged = *(int64_t *)((char *)(uintptr_t)lst + 0);
  return (tagged & 1) ? tagged : rt_tag_v(tagged);
}

int64_t rt_list_set_len_raw(int64_t lst, int64_t n) {
  if (!lst)
    return 0;
  /*
   * Typed-buffer values use the raw pointer ABI and need not carry the
   * managed-value pointer tag. Resolve and validate them through the handle
   * registry before applying the managed-list pointer check below.
   */
  lst = rt_tbuf_resolve_handle(lst);
  const int64_t *tbuf_header = NULL;
  if (rt_tbuf_check_fast_lookup(lst, &tbuf_header) == RT_TBUF_OK) {
    ((int64_t *)tbuf_header)[1] = n < 0 ? 0 : n;
    return lst;
  }
  if (!is_ptr(lst))
    return 0;
  /*
   * Legacy managed lists store a tagged length.
   */
  *(int64_t *)((char *)(uintptr_t)lst + 0) = rt_tag_v(n < 0 ? 0 : n);
  return lst;
}

int64_t rt_list_set_len(int64_t lst, int64_t n) {
  lst = rt_tbuf_resolve_handle(lst);
  if (lst && rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                       RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      hdr[1] = is_int(n) ? rt_untag_v(n) : n;
      return lst;
    }
  }
  if (!is_ptr(lst))
    return 0;
  if (rt_header_readable_cached((uintptr_t)lst - RT_NATIVE_TBUF_HEADER,
                                RT_NATIVE_TBUF_HEADER)) {
    int64_t *hdr = (int64_t *)((uintptr_t)lst - RT_NATIVE_TBUF_HEADER);
    if (rt_tbuf_header_valid(hdr)) {
      /*
       * The public helper receives a language integer, while the native
       * tbuf header deliberately stores its count as a raw machine value.
       * Keeping the conversion at this ABI boundary prevents list.len from
       * tagging an already-tagged count a second time.
       */
      hdr[1] = is_int(n) ? rt_untag_v(n) : n;
      return lst;
    }
  }
  /*
   * Managed lists store their length in the language integer ABI.  Calls from
   * generated Nytrix code already pass a tagged integer, while a few native
   * callers may pass a raw count.  Preserve an existing tag instead of
   * tagging it a second time.
   */
  int64_t tagged = is_int(n) ? n : rt_tag_v(n);
  *(int64_t *)((char *)(uintptr_t)lst + 0) = tagged;
  return tagged;
}

static bool rt_msg_in(const char *msg, size_t msg_len, const char *const *items,
                      size_t count) {
  for (size_t i = 0; i < count; ++i) {
    size_t want_len = strlen(items[i]);
    if (msg_len == want_len && memcmp(msg, items[i], want_len) == 0)
      return true;
  }
  return false;
}

static void print_panic_msg(int64_t msg_ptr) {
  const char *red = color_mode ? clr(NY_CLR_RED) : "";
  const char *rs = color_mode ? clr(NY_CLR_RESET) : "";
  const char *file =
      is_v_str(g_trace_file) ? (const char *)(uintptr_t)g_trace_file : NULL;
  int64_t line = g_trace_line;
  int64_t col = g_trace_col;
  const char *loc_fmt = "";
  char loc_buf[256];
  if (file && line > 0) {
    int n = snprintf(loc_buf, sizeof(loc_buf), " at %s:%" PRId64 ":%" PRId64,
                     file, line, col);
    if (n > 0 && (size_t)n < sizeof(loc_buf))
      loc_fmt = loc_buf;
  }

  if (is_int(msg_ptr)) {
    fprintf(stderr, "%sPanicError:%s %" PRId64 "%s\n", red, rs,
            (int64_t)rt_untag_v(msg_ptr), loc_fmt);
  } else if (is_v_str(msg_ptr)) {
    const char *msg = (const char *)(uintptr_t)msg_ptr;
    size_t msg_len = rt_tagged_str_len(msg_ptr);
    const char *kind = "PanicError";
    static const char *const zero_division_msgs[] = {
        "division by zero", "bigint division by zero", "modulo by zero",
        "bigint modulo by zero"};
    if (rt_msg_in(msg, msg_len, zero_division_msgs,
                  sizeof(zero_division_msgs) / sizeof(zero_division_msgs[0]))) {
      kind = "ZeroDivisionError";
    }
    fprintf(stderr, "%s%s:%s %.*s%s\n", red, kind, rs, (int)msg_len, msg,
            loc_fmt);
  } else if (rt_native_is_str(msg_ptr)) {
    const char *msg = (const char *)(uintptr_t)msg_ptr;
    size_t msg_len = strlen(msg);
    const char *kind = "PanicError";
    fprintf(stderr, "%s%s:%s %.*s%s\n", red, kind, rs, (int)msg_len, msg,
            loc_fmt);
  } else if (is_v_err(msg_ptr)) {
    int64_t err = rt_unwrap(msg_ptr);
    fprintf(stderr, "%sNytrixError:%s ", red, rs);
    print_panic_msg(err);
  } else {
    fprintf(stderr, "%sPanicError:%s 0x%" PRIx64 "%s\n", red, rs,
            (uint64_t)msg_ptr, loc_fmt);
  }
}

static void print_runtime_debug_help(void) {
  const char *gray = color_mode ? clr(NY_CLR_GRAY) : "";
  const char *rs = color_mode ? clr(NY_CLR_RESET) : "";
  fprintf(stderr,
          "%s\nDebug help:%s rerun with -trace, or set NYTRIX_TRACE=1 "
          "NYTRIX_TRACE_CALLS=1 NYTRIX_TRACE_VALUES=1 "
          "NYTRIX_TRACE_VERBOSE=1.\n",
          gray, rs);
  fprintf(stderr,
          "%sDebug filter:%s set "
          "NYTRIX_TRACE_FILTER=module_or_function_tail to "
          "limit very noisy traces.\n",
          gray, rs);
  fprintf(stderr,
          "%sImport/debug help:%s set NYTRIX_DIAG_UNDEF=1 for unresolved "
          "symbols, "
          "NYTRIX_TRACE_IMPORTS=1 for import loading, NYTRIX_STD_CACHE=0 "
          "to "
          "bypass "
          "std cache.\n",
          gray, rs);
}

static void print_ny_trace_frame(int64_t file, int64_t line, int64_t col,
                                 int64_t func) {
  if (!is_v_str(file))
    return;
  const char *fname = (const char *)(uintptr_t)file;
  size_t flen = rt_tagged_str_len(file);
  long l = (long)(is_int(line) ? rt_untag_v(line) : line);
  fprintf(stderr, "  at %.*s:%ld", (int)flen, fname, l);
  if (is_int(col))
    fprintf(stderr, ":%ld", (long)rt_untag_v(col));
  if (is_v_str(func)) {
    const char *fn = (const char *)(uintptr_t)func;
    size_t fnlen = rt_tagged_str_len(func);
    fprintf(stderr, " in %.*s", (int)fnlen, fn);
  }
  fputc('\n', stderr);
}

static void print_ny_trace_repeat(size_t count) {
  if (count == 0)
    return;
  const char *gray = color_mode ? clr(NY_CLR_GRAY) : "";
  const char *rs = color_mode ? clr(NY_CLR_RESET) : "";
  fprintf(stderr, "%s  ... previous frame repeated %zu more time%s%s\n", gray,
          count, count == 1 ? "" : "s", rs);
}

int64_t rt_get_backtrace(int64_t count_v) {
  if (g_cs_depth == 0)
    return rt_list_new(0);
  size_t want = (size_t)(is_int(count_v) ? rt_untag_v(count_v) : count_v);
  if (want == 0 || want > g_cs_depth)
    want = g_cs_depth;
  int64_t lst =
      rt_list_new(is_int(want) ? (int64_t)want : rt_tag((int64_t)want));
  for (size_t i = 0; i < want; i++) {
    size_t idx = g_cs_depth - 1 - i;
    int64_t frame = rt_list_new(rt_tag(3));
    rt_append(frame, g_cs_files[idx]);
    rt_append(frame, g_cs_lines[idx]);
    rt_append(frame, g_cs_funcs[idx]);
    rt_append(lst, frame);
  }
  return lst;
}

/*
 * Normalized failure entry (C5): kind strings mirror lib/error.ny's
 * ERR_* vocabulary ("err.index", "err.div_zero", …) so every backend emits
 * the same kind + message. The panic message becomes "<kind>: <message>",
 * which is exactly what error_message(exception(kind, msg)) produces, so
 * catch sites see one shape across interpreter, JIT, and native routes.
 */
int64_t rt_fail(int64_t kind_ptr, int64_t msg_ptr) {
  const char *k = NULL, *m = NULL;
  if (is_v_str(kind_ptr))
    k = (const char *)(uintptr_t)kind_ptr;
  if (is_v_str(msg_ptr))
    m = (const char *)(uintptr_t)msg_ptr;
  char buf[512];
  size_t kl = k ? strlen(k) : 0;
  size_t ml = m ? strlen(m) : 0;
  if (kl > 200)
    kl = 200;
  if (ml > 280)
    ml = 280;
  size_t used = 0;
  if (kl) {
    memcpy(buf, k, kl);
    used = kl;
  }
  buf[used++] = ':';
  if (ml) {
    buf[used++] = ' ';
    memcpy(buf + used, m, ml);
    used += ml;
  }
  buf[used] = '\0';
  rt_panic(rt_alloc_string(buf));
  return 0;
}

int64_t rt_panic(int64_t msg_ptr) {
  rt_print_flush();
  int64_t defer_target = 0;
  if (rt_current_panic_defer_target(&defer_target)) {
    g_panic_value = msg_ptr;
    panic_env_t pe = g_panic_env_stack.data[g_panic_env_stack.len - 1];
    rt_run_defers_to(defer_target);
    rt_print_flush();
    NY_LONGJMP(*pe.env, 1);
  }
  /*
   * An uncaught panic still exits every active resource scope.
   */
  rt_run_defers_to(0);
  rt_print_flush();
  fputc('\n', stderr);
  fprintf(stderr, "Nytrix trace (most recent call last):\n");
  bool printed = false;
  if (g_cs_depth > 0) {
    size_t limit = g_cs_depth < 64 ? g_cs_depth : 64;
    size_t start = g_cs_depth > limit ? g_cs_depth - limit : 0;
    int64_t last_file = 0, last_line = 0, last_func = 0;
    size_t repeats = 0;
    bool have_last = false;
    for (size_t idx = start; idx < g_cs_depth; idx++) {
      if (trace_is_internal_helper(g_cs_funcs[idx]))
        continue;
      if (have_last && g_cs_files[idx] == last_file &&
          g_cs_lines[idx] == last_line && g_cs_funcs[idx] == last_func) {
        repeats++;
        continue;
      }
      print_ny_trace_repeat(repeats);
      repeats = 0;
      print_ny_trace_frame(g_cs_files[idx], g_cs_lines[idx], 1,
                           g_cs_funcs[idx]);
      last_file = g_cs_files[idx];
      last_line = g_cs_lines[idx];
      last_func = g_cs_funcs[idx];
      have_last = true;
      printed = true;
    }
    print_ny_trace_repeat(repeats);
  } else if (g_trace_requested && g_trace_len > 0) {
    size_t avail = g_trace_len < TRACE_RING ? g_trace_len : TRACE_RING;
    size_t want = avail < 10 ? avail : 10;
    size_t start = avail > want ? avail - want : 0;
    int64_t last_file = 0, last_line = 0, last_func = 0;
    size_t repeats = 0;
    bool have_last = false;
    for (size_t i = 0; i < want; i++) {
      size_t idx = (g_trace_idx + TRACE_RING - avail + start + i) % TRACE_RING;
      if (trace_is_internal_helper(g_trace_funcs[idx]))
        continue;
      if (have_last && g_trace_files[idx] == last_file &&
          g_trace_lines[idx] == last_line && g_trace_funcs[idx] == last_func) {
        repeats++;
        continue;
      }
      print_ny_trace_repeat(repeats);
      repeats = 0;
      print_ny_trace_frame(g_trace_files[idx], g_trace_lines[idx],
                           g_trace_cols[idx], g_trace_funcs[idx]);
      last_file = g_trace_files[idx];
      last_line = g_trace_lines[idx];
      last_func = g_trace_funcs[idx];
      have_last = true;
      printed = true;
    }
    print_ny_trace_repeat(repeats);
  }
  if (!printed && is_v_str(g_trace_file)) {
    print_ny_trace_frame(g_trace_file, g_trace_line, g_trace_col, g_trace_func);
  }
  if (is_v_str(g_trace_file)) {
    print_rt_snippet(g_trace_file, g_trace_line, g_trace_col);
  }
  print_panic_msg(msg_ptr);
  print_runtime_debug_help();
  fprintf(stderr, "\n");
  exit(1);
}

int64_t rt_breakpoint(void) {
#if defined(__x86_64__) || defined(__i386__)
  __asm__ volatile("int3");
#elif defined(__aarch64__)
  __asm__ volatile("brk #0");
#elif defined(__arm__)
  __asm__ volatile("bkpt #0");
#else
  raise(SIGTRAP);
#endif
  return 0;
}

/*
 * Heap collector hooks for the object kinds this file owns. The collector
 * (memory.c) calls the range functions with every other runtime thread
 * parked, so they read object headers without taking locks or allocating.
 */
int rt_fc_list_range(uintptr_t data, uintptr_t *start, uintptr_t *end,
                     int check_registry) {
  /*
   * A list recorded since the last collection is still registered: only the
   * collector releases lists. Older records are checked.
   */
  if (check_registry && !rt_tbuf_registered_handle(data))
    return 0;
  const int64_t *hdr = (const int64_t *)(data - RT_NATIVE_TBUF_HEADER);
  int64_t capacity = rt_tbuf_capacity_word(hdr[3]);
  int64_t elem_size = hdr[2];
  if ((uint64_t)hdr[0] != (uint64_t)NY_NATIVE_TBUF_MAGIC &&
      (uint64_t)hdr[0] != (uint64_t)NY_NATIVE_TBUF_FORWARD_MAGIC)
    return 0;
  if (capacity < 0 || elem_size <= 0 || elem_size > 4096 ||
      !rt_tbuf_capacity_fits(capacity, elem_size))
    return 0;
  *start = (uintptr_t)hdr;
  *end = data + (uintptr_t)capacity * (uintptr_t)elem_size;
  return 1;
}

void rt_fc_list_free(uintptr_t data) {
  rt_fc_site_note_free(data);
  /*
   * Drop growth links that name this block, as key or as predecessor.
   */
  if (rt_tbuf_prev_count) {
    (void)rt_tbuf_prev_take(data);
    const int64_t *fh = (const int64_t *)(data - RT_NATIVE_TBUF_HEADER);
    if ((uint64_t)fh[0] == (uint64_t)NY_NATIVE_TBUF_FORWARD_MAGIC) {
      uintptr_t next = (uintptr_t)fh[1];
      if (next) {
        uintptr_t p = rt_tbuf_prev_take(next);
        if (p && p != data)
          rt_tbuf_prev_put(next, p);
      }
    }
  }
  if (rt_tbuf_release_handle((int64_t)data) != 1)
    return;
  int64_t *hdr = (int64_t *)(data - RT_NATIVE_TBUF_HEADER);
  /*
   * Erase the contents, not only the magic. The allocator hands the same
   * addresses out again within a frame, so a reference left in freed memory
   * soon names an unrelated new object and would keep it alive.
   */
  int64_t capacity = rt_tbuf_capacity_word(hdr[3]);
  int64_t elem_size = hdr[2];
  if (capacity > 0 && elem_size > 0 && elem_size <= 4096 &&
      rt_tbuf_capacity_fits(capacity, elem_size)) {
    rt_fc_block_free(hdr, RT_NATIVE_TBUF_HEADER +
                              (size_t)capacity * (size_t)elem_size);
    return;
  }
  hdr[0] = 0;
  rt_fc_block_free(hdr, RT_NATIVE_TBUF_HEADER);
}

/*
 * True only for a list allocated at run time (not a static literal handle)
 * that is still registered. Read-only: unlike rt_tbuf_release_handle it never
 * unregisters, so a static list passed here stays intact.
 */
static bool rt_tbuf_handle_freeable(uintptr_t data) {
  if (!data || (data & RT_TBUF_HANDLE_FLAG_MASK) != 0)
    return false;
  if (!rt_tbuf_registered_handle(data))
    return false;
  uint32_t count =
      atomic_load_explicit(&rt_tbuf_segment_count, memory_order_acquire);
  for (uint32_t s = count; s-- > 0;) {
    _Atomic(uintptr_t) *seg = rt_tbuf_segment(s);
    if (!seg)
      continue;
    size_t i = rt_tbuf_segment_find(seg, data);
    if (i == SIZE_MAX)
      continue;
    uintptr_t seen = atomic_load_explicit(&seg[i], memory_order_acquire);
    return (seen & ~RT_TBUF_HANDLE_FLAG_MASK) == data &&
           (seen & RT_TBUF_HANDLE_FLAG_MASK) == RT_TBUF_HANDLE_FREEABLE;
  }
  return false;
}

/*
 * Releases a list or dictionary the compiler proved dead
 * (passes/mem/local_free.c): it was made in the calling function, or
 * returned fresh by a callee, and no use remains. Anything else (ints, nil,
 * strings, static or already released lists) is left alone, so a merged
 * value that is not a container is safe to pass. Linux only, like the
 * collector whose release path this shares; elsewhere the value is left to
 * the collector. NYTRIX_LOCAL_FREE_STATS=1 prints call/free counts at
 * powers of two. Returns 1 when something was released.
 *
 * rt_free_local for a string web (passes/mem/local_free.c): the value is a
 * concatenation result, a literal or a constant, so only the private-string
 * cases apply. Each checks its own mark.
 */
int64_t rt_free_local_str(int64_t value) {
#if defined(__linux__)
  if (!value || is_int(value) || ((uintptr_t)value & 7u))
    return 0;
  return rt_free_long_str(value) || rt_free_private_small_str(value);
#else
  (void)value;
  return 0;
#endif
}

int64_t rt_free_local(int64_t value) {
#if defined(__linux__)
  uintptr_t data = (uintptr_t)value;
  static _Atomic uint64_t calls, freed;
  static int stats = -1;
  if (__builtin_expect(stats < 0, 0)) {
    const char *e = getenv("NYTRIX_LOCAL_FREE_STATS");
    stats = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
  }
  if (__builtin_expect(stats, 0)) {
    uint64_t c = atomic_fetch_add_explicit(&calls, 1, memory_order_relaxed);
    if ((c & (c - 1)) == 0 && c >= 1024)
      fprintf(stderr, "[local-free] calls=%llu freed=%llu\n",
              (unsigned long long)c,
              (unsigned long long)atomic_load_explicit(&freed,
                                                       memory_order_relaxed));
  }
  if (!data || is_int(value) || (data & 7u))
    return 0;
  ny_native_dict_t *dict = ny_native_dict_ptr(value);
  if (dict) {
    if ((uintptr_t)dict + 16u != data)
      return 0;
    rt_fc_dict_free(data);
  } else if (rt_tbuf_handle_freeable(data)) {
    /*
     * Every version of the list is dead: newer ones (through forwarders)
     * and older ones (through growth links).
     */
    uintptr_t newest = data;
    for (unsigned depth = 0; depth < 64; ++depth) {
      const int64_t *h = (const int64_t *)(newest - RT_NATIVE_TBUF_HEADER);
      if ((uint64_t)h[0] != (uint64_t)NY_NATIVE_TBUF_FORWARD_MAGIC)
        break;
      uintptr_t next = (uintptr_t)h[1];
      if (!next || next == newest || !rt_tbuf_handle_freeable(next))
        break;
      newest = next;
    }
    uintptr_t cur = newest;
    for (unsigned depth = 0; cur && depth < 64; ++depth) {
      uintptr_t prev = rt_tbuf_prev_take(cur);
      if (rt_tbuf_handle_freeable(cur))
        rt_fc_list_free(cur);
      if (!prev || prev == cur)
        break;
      cur = prev;
    }
  } else if (rt_free_long_str(value) || rt_free_private_small_str(value) ||
             rt_free_local_managed(value)) {
    /*
     * A private concatenation result (checked by its mark) or a
     * non-escaping TAG_RANGE/TAG_BYTES/TAG_OK/TAG_ERR allocation.
     */
  } else {
    return 0;
  }
  if (__builtin_expect(stats, 0))
    atomic_fetch_add_explicit(&freed, 1, memory_order_relaxed);
  return 1;
#else
  (void)value;
  return 0;
#endif
}

int64_t rt_free_local_if_ne(int64_t value, int64_t keep) {
  if (!value || value == keep)
    return 0;
  return rt_free_local(value);
}

int rt_fc_dict_ranges(uintptr_t payload, uintptr_t out[4]) {
  ny_native_dict_t *dict = (ny_native_dict_t *)(payload - 16);
  if (dict->magic != NY_NATIVE_DICT_MAGIC || dict->capacity < 8 ||
      dict->capacity > (INT64_C(1) << 27) || !dict->slots)
    return 0;
  out[0] = (uintptr_t)dict;
  out[1] = (uintptr_t)dict + sizeof(*dict);
  out[2] = (uintptr_t)dict->slots;
  out[3] = out[2] +
           (uintptr_t)dict->capacity * sizeof(ny_native_dict_slot_t) +
           (uintptr_t)dict->capacity + 16u;
  return 1;
}

void rt_fc_dict_free(uintptr_t payload) {
  rt_fc_site_note_free(payload);
  ny_native_dict_t *dict = (ny_native_dict_t *)(payload - 16);
  ny_native_dict_registry_remove(payload);
  if (ny_native_dict_last_address == payload)
    ny_native_dict_last_address = 0;
  if (dict->slots && dict->capacity >= 8 &&
      dict->capacity <= (INT64_C(1) << 27))
    rt_fc_block_free(dict->slots,
                     (size_t)dict->capacity * sizeof(ny_native_dict_slot_t) +
                         (size_t)dict->capacity + 16);
  else
    free(dict->slots);
  rt_fc_block_free(dict, sizeof(*dict));
}

/*
 * Runtime tables that index objects by address; they are not references.
 */
size_t rt_fc_core_excludes(uintptr_t (*out)[2], size_t cap) {
  size_t n = 0;
  if (n < cap) {
    out[n][0] = (uintptr_t)ny_native_dict_registry_initial;
    out[n][1] = out[n][0] + sizeof(ny_native_dict_registry_initial);
    ++n;
  }
  ny_native_dict_registry_table_t *dict_table =
      atomic_load_explicit(&ny_native_dict_registry, memory_order_acquire);
  if (n < cap && dict_table != &ny_native_dict_registry_initial_table) {
    out[n][0] = (uintptr_t)dict_table->slots;
    out[n][1] = out[n][0] + (dict_table->mask + 1u) * sizeof(uintptr_t);
    ++n;
  }
  uint32_t count =
      atomic_load_explicit(&rt_tbuf_segment_count, memory_order_acquire);
  for (uint32_t i = 0; i < count && n < cap; ++i) {
    _Atomic(uintptr_t) *seg = rt_tbuf_segment(i);
    if (!seg)
      continue;
    out[n][0] = (uintptr_t)seg;
    out[n][1] = out[n][0] + (size_t)RT_TBUF_HANDLE_LIMIT * sizeof(uintptr_t);
    ++n;
  }
  if (n < cap) {
    out[n][0] = (uintptr_t)rt_tbuf_handle_cache;
    out[n][1] = out[n][0] + sizeof(rt_tbuf_handle_cache);
    ++n;
  }
  return n;
}

/*
 * For a forwarding header: the storage it finally leads to (0 when the chain
 * is broken). The header is rewritten to point there directly; what the
 * block held before it was forwarded is dead and refers to nothing.
 */
uintptr_t rt_fc_list_forward_target(uintptr_t data) {
  int64_t *first = (int64_t *)(data - RT_NATIVE_TBUF_HEADER);
  if ((uint64_t)first[0] != (uint64_t)NY_NATIVE_TBUF_FORWARD_MAGIC)
    return 0;
  uintptr_t v = (uintptr_t)first[1];
  for (unsigned depth = 0; depth < (1u << 20); ++depth) {
    if (v < 4096 || !rt_tbuf_registered_handle(v))
      return 0;
    const int64_t *hdr = (const int64_t *)(v - RT_NATIVE_TBUF_HEADER);
    if ((uint64_t)hdr[0] != (uint64_t)NY_NATIVE_TBUF_FORWARD_MAGIC) {
      first[1] = (int64_t)v;
      return v;
    }
    if ((uintptr_t)hdr[1] == v)
      return 0;
    v = (uintptr_t)hdr[1];
  }
  return 0;
}

/*
 * Small strings: one fixed slot each in the calling thread's arena.
 */
int rt_fc_sso_range(uintptr_t bytes, uintptr_t *start, uintptr_t *end) {
  const rt_sso_slot_t *slot =
      (const rt_sso_slot_t *)(bytes - offsetof(rt_sso_slot_t, bytes));
  if (slot->fake_magic != NY_SSO_STRING_MAGIC || slot->tag != TAG_STR)
    return 0;
  *start = (uintptr_t)slot;
  *end = *start + sizeof(*slot);
  return 1;
}

void rt_fc_sso_free(uintptr_t bytes) {
  rt_fc_site_note_free(bytes);
  rt_sso_slot_t *slot =
      (rt_sso_slot_t *)(bytes - offsetof(rt_sso_slot_t, bytes));
  if (slot->fake_magic != NY_SSO_STRING_MAGIC || slot->tag != TAG_STR)
    return;
  /*
   * Drop the intern and hash-cache entries while the bytes are still there.
   */
  rt_str_forget_pointer((int64_t)bytes);
  memset(slot, 0, sizeof(*slot));
  slot->fake_size = ~(uint64_t)(uintptr_t)g_sso_free;
  g_sso_free = slot;
  atomic_fetch_add_explicit(
      &g_rt_sso_slot_gen[(bytes >> 3) & RT_SSO_PROBE_CACHE_MASK], 1,
      memory_order_release);
}
