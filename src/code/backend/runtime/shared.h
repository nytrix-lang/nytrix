/* Shared runtime state, object layouts, registries, and helper declarations. */
#ifndef RT_COMMON_H
#define RT_COMMON_H

#include "base/compat.h"
#include "base/util.h"
#include <nyr/layout.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__GNUC__) || defined(__clang__)
#define RT_ALWAYS_INLINE static inline __attribute__((always_inline))
#else
#define RT_ALWAYS_INLINE static inline
#endif
#if defined(_MSC_VER)
#define RT_TLS __declspec(thread)
#else
#define RT_TLS _Thread_local
#endif

/* Native sequence payloads follow magic, count, element size, capacity. */
enum { RT_NATIVE_TBUF_HEADER = 32 };
#define NY_SSO_STRING_MAGIC UINT64_C(0x4e5953534f535452)
#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define NY_WITH_ASAN 1
#endif
#endif
#if defined(__SANITIZE_ADDRESS__)
#define NY_WITH_ASAN 1
#endif
#ifndef NY_WITH_ASAN
#define NY_WITH_ASAN 0
#endif
#if NY_WITH_ASAN
#include <sanitizer/asan_interface.h>
#endif
#if defined(__has_feature)
#if __has_feature(undefined_behavior_sanitizer)
#define NY_WITH_UBSAN 1
#endif
#endif
#if defined(__SANITIZE_UNDEFINED__)
#define NY_WITH_UBSAN 1
#endif
#ifndef NY_WITH_UBSAN
#define NY_WITH_UBSAN 0
#endif
#ifndef _WIN32
#include <errno.h>
#include <fcntl.h>
#include <sys/mman.h>
#ifdef __linux__
#include <sys/uio.h>
/* Declared here: runtime units are not all built with _GNU_SOURCE. */
extern ssize_t process_vm_readv(pid_t pid, const struct iovec *local_iov,
                                unsigned long liovcnt,
                                const struct iovec *remote_iov,
                                unsigned long riovcnt, unsigned long flags);
#endif
#include <unistd.h>
#ifdef __APPLE__
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/vm_region.h>
#endif
#else
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN 1
#endif
#ifndef NOMINMAX
#define NOMINMAX 1
#endif
#include <windows.h>
#include <winsock2.h>
#include <ws2tcpip.h>
#endif

#ifndef _WIN32
extern char **environ;
#endif

#define NY_MAGIC1 0x545249584E5954ULL
#define NY_MAGIC2 0x4E59545249584EULL
#define NY_MAGIC3 0xDEADBEEFCAFEBABEULL

#define NY_VALUE_INT_TAG_BIT UINT64_C(1)
#define NY_VALUE_INT_SHIFT 1
#define NY_VALUE_PTR_TAG_MASK UINT64_C(7)
#define NY_VALUE_PTR_MIN_ADDR ((uintptr_t)0x1000)

#if UINTPTR_MAX == 0xffffffff
#define NY_NATIVE_TAG_MASK UINT64_C(3)
#define NY_NATIVE_TAG UINT64_C(2)
#define NY_NATIVE_SHIFT 2
#define NY_NATIVE_MARK (UINT64_C(1) << 63)
#define NY_NATIVE_IS(v)                                       \
  (((((uint64_t)(v) & NY_NATIVE_MARK) != 0ULL) &&             \
    (((uint64_t)(v) & NY_NATIVE_TAG_MASK) == NY_NATIVE_TAG)))
#else
#define NY_NATIVE_TAG_MASK NY_VALUE_PTR_TAG_MASK
#define NY_NATIVE_TAG UINT64_C(6)
#define NY_NATIVE_SHIFT 3
#define NY_NATIVE_IS(v)                                     \
  ((((uint64_t)(v)) & NY_NATIVE_TAG_MASK) == NY_NATIVE_TAG)
#endif

/* Dynamic callback values contain an opaque runtime-table ID, not shifted
 * code-address bits. The flags occupy dedicated value bits and cannot eat
 * address bits from a valid code pointer. */
#define NY_DYNAMIC_CALLABLE_TAG_MASK NY_VALUE_PTR_TAG_MASK
#define NY_DYNAMIC_CALLABLE_TAG UINT64_C(4)
#define NY_DYNAMIC_CALLABLE_MARK (UINT64_C(1) << 63)
/* The table ID sits in bits 3..57 but stays far below 2^29, so bits 32..57
 * are clear in every real handle. A raw negative integer such as -12
 * (0xfff...f4) also has bit 63 set and tag 4; requiring the clear ID bits
 * keeps it from being mistaken for a callable (list.get(i) returned it
 * unboxed, so such elements read back as nil). */
#define NY_DYNAMIC_CALLABLE_ID_HIGH UINT64_C(0x03FFFFFF00000000)
#define NY_DYNAMIC_CALLABLE_IS(v)                            \
  (((((uint64_t)(v)) & NY_DYNAMIC_CALLABLE_MARK) != 0ULL) && \
   (((uint64_t)(v) & NY_DYNAMIC_CALLABLE_TAG_MASK) ==        \
    NY_DYNAMIC_CALLABLE_TAG) &&                              \
   (((uint64_t)(v) & NY_DYNAMIC_CALLABLE_ID_HIGH) == 0ULL))
int64_t rt_dynamic_callable_encode(void *fn, uint64_t flags);
void *rt_dynamic_callable_decode(int64_t callable);
#define NY_DYNAMIC_CALLABLE_ENCODE(p) rt_dynamic_callable_encode((void *)(p), 0)
#define NY_DYNAMIC_CALLABLE_BOOL_ENCODE(p)                               \
  rt_dynamic_callable_encode((void *)(p), NY_DYNAMIC_CALLABLE_BOOL_MARK)
#define NY_DYNAMIC_CALLABLE_DECODE(v) rt_dynamic_callable_decode((int64_t)(v))

/* All callable encodings remain even. An odd callable tag would overlap
 * negative tagged integers, whose high bits are set by sign extension. */
#define NY_DYNAMIC_CALLABLE_BOOL_MARK (UINT64_C(1) << 62)
/* A bool-marked callable whose body consumes its parameters through the
 * dynamic (tagged) ABI must not have its integer arguments unboxed at the
 * dispatch.  The mark keeps the raw 0/1 result handling while opting out of
 * the raw-scalar argument untagging that plain bool marking implies. */
#define NY_DYNAMIC_CALLABLE_TAGGED_ARGS_MARK (UINT64_C(1) << 61)
/* The callback returns a raw signed integer i64. Argument representation is
 * selected independently by TAGGED_ARGS_MARK and WORD_ARGS_MARK. Every
 * result is integer-boxed, including words colliding with pointer, boolean,
 * nil, or tagged-integer encodings; canonical object results must not carry
 * this mark. */
#define NY_DYNAMIC_CALLABLE_RAW_RESULT_MARK (UINT64_C(1) << 60)
#define NY_DYNAMIC_CALLABLE_WORD_ARGS_MARK (UINT64_C(1) << 59)
#define NY_DYNAMIC_CALLABLE_F64_RESULT_MARK (UINT64_C(1) << 58)
#define NY_DYNAMIC_CALLABLE_MARKS                                             \
  (NY_DYNAMIC_CALLABLE_MARK | NY_DYNAMIC_CALLABLE_BOOL_MARK |                 \
   NY_DYNAMIC_CALLABLE_TAGGED_ARGS_MARK |                                     \
   NY_DYNAMIC_CALLABLE_RAW_RESULT_MARK | NY_DYNAMIC_CALLABLE_WORD_ARGS_MARK | \
   NY_DYNAMIC_CALLABLE_F64_RESULT_MARK)
#define NY_DYNAMIC_CALLABLE_BOOL_IS(v)                     \
  (NY_DYNAMIC_CALLABLE_IS(v) &&                            \
   (((uint64_t)(v) & NY_DYNAMIC_CALLABLE_BOOL_MARK) != 0))
#define NY_DYNAMIC_CALLABLE_TAGGED_ARGS_IS(v)                     \
  (NY_DYNAMIC_CALLABLE_IS(v) &&                                   \
   (((uint64_t)(v) & NY_DYNAMIC_CALLABLE_TAGGED_ARGS_MARK) != 0))
#define NY_DYNAMIC_CALLABLE_RAW_RESULT_IS(v)                     \
  (NY_DYNAMIC_CALLABLE_IS(v) &&                                  \
   (((uint64_t)(v) & NY_DYNAMIC_CALLABLE_RAW_RESULT_MARK) != 0))
#define NY_DYNAMIC_CALLABLE_WORD_ARGS_IS(v)                     \
  (NY_DYNAMIC_CALLABLE_IS(v) &&                                 \
   (((uint64_t)(v) & NY_DYNAMIC_CALLABLE_WORD_ARGS_MARK) != 0))

#define is_int(v) ((((uint64_t)(v)) & NY_VALUE_INT_TAG_BIT) != 0)
#define is_ptr(v)                                     \
  (!NY_DYNAMIC_CALLABLE_IS(v) &&                      \
   ((((uint64_t)(v)) & NY_VALUE_INT_TAG_BIT) == 0) && \
   (uintptr_t)(v) > NY_VALUE_PTR_MIN_ADDR)

#define memset_manual(p, v, n)                \
  do {                                        \
    unsigned char *_p = (unsigned char *)(p); \
    unsigned char _v = (unsigned char)(v);    \
    size_t _n = (n);                          \
    while (_n-- > 0)                          \
      *_p++ = _v;                             \
  } while (0)

#if defined(__SIZEOF_INT128__)
/*
 * Möller-Granlund Algorithm 4 (udiv_qrnnd_preinv): exact 2-by-1 limb division
 * for normalized d >= 2^63, u1 < d, and v = floor((2^128 - 1) / d) - 2^64.
 * Shared by bigint and bigfloat.
 */
static inline uint64_t rt_mg_div2by1(uint64_t u1, uint64_t u0, uint64_t d,
                                     uint64_t v, uint64_t *rem_out) {
  __uint128_t q = (__uint128_t)v * u1 + (((__uint128_t)u1 << 64) | u0);
  uint64_t q1 = (uint64_t)(q >> 64) + 1u;
  uint64_t q0 = (uint64_t)q;
  uint64_t r = u0 - q1 * d;
  if (r > q0) {
    --q1;
    r += d;
  }
  if (__builtin_expect(r >= d, 0)) {
    ++q1;
    r -= d;
  }
  *rem_out = r;
  return q1;
}
#endif

static inline bool rt_env_is_truthy(const char *v) {
  return ny_env_value_truthy(v);
}

static inline bool rt_env_enabled(const char *name) {
  return ny_env_flag(name, false);
}

static inline bool rt_env_enabled_default_on(const char *name) {
  return ny_env_flag(name, true);
}

/*
 * Known-address-space oracle.  A lazy snapshot of /proc/self/maps plus ranges
 * registered by every runtime allocation provides a syscall-free answer to
 * "is [p, p+n) mapped and readable?"  Genuine objects are always inside a
 * registered range, so a probe that lands nowhere near any known mapping can
 * only be an arbitrary integer masquerading as a pointer (the mincore storm in
 * `acc += a[i]` loops).  Rejecting those without a syscall is safe: their old
 * path failed mincore (unmapped) or failed the magic checks (garbage) and
 * converged on the same non-object classification.  Anything indecisive still
 * falls through to the real mincore probe for correctness.  Linux only.
 */
#define RT_ORACLE_SNAPSHOT_MAX 4096
#define RT_ORACLE_EXTRA_MAX 256
#define RT_ORACLE_DEDUP 8
#define RT_ORACLE_GAP_DEFAULT ((uintptr_t)1 << 30)
/* A program linked to load this low has nothing mapped beneath it: the kernel
 * places the heap above the image and everything else near the stack. */
#define RT_ORACLE_LOW_IMAGE ((uintptr_t)1u << 24)

typedef struct rt_oracle_range {
  uintptr_t start; /* inclusive */
  uintptr_t end;   /* exclusive */
} rt_oracle_range_t;

extern rt_oracle_range_t g_rt_oracle_snapshot[RT_ORACLE_SNAPSHOT_MAX];
/* Nonzero for a snapshot range that stays mapped for the life of the process
 * (a file mapping, the main stack, the vDSO). Anonymous memory (thread
 * stacks, C-heap arenas, JIT pages) can be unmapped after the snapshot, so a
 * span crossing pages of it is "unknown". The ranges still bound the gaps. */
extern uint8_t g_rt_oracle_snapshot_stable[RT_ORACLE_SNAPSHOT_MAX];
extern uint32_t g_rt_oracle_snapshot_count;
extern rt_oracle_range_t g_rt_oracle_extra[RT_ORACLE_EXTRA_MAX];
extern _Atomic uint32_t g_rt_oracle_extra_count;
extern _Atomic uintptr_t g_rt_oracle_lo;
extern _Atomic uintptr_t g_rt_oracle_hi;
extern _Atomic uint32_t g_rt_oracle_ready;
extern _Atomic uint32_t g_rt_oracle_pending;
/*
 * Reading /proc/self/maps costs 100-400us in a host process with many mapped
 * libraries (the JIT run phase), which dominated every short program. Programs
 * that only perform a handful of pointer probes keep using the real mincore
 * fallback; the snapshot is built once a probe loop makes it worthwhile.
 */
#define RT_ORACLE_LAZY_THRESHOLD 64u
/* Dynamic tracking is incomplete; registered address bounds remain current. */
extern _Atomic uint32_t g_rt_oracle_full;
extern const uintptr_t g_rt_oracle_gap;

void rt_map_oracle_init(void);
void rt_map_oracle_add(uintptr_t start, size_t size);
/* Drop a freed range: its pages may be unmapped by the C allocator (large
 * blocks are their own mappings) and later probes must not trust them. */
void rt_map_oracle_forget(uintptr_t start, size_t size);
/* Blocks at least this large may be returned to the kernel by free/realloc. */
#define RT_ORACLE_FORGET_MIN ((size_t)64u * 1024u)
#if defined(__GLIBC__)
#include <malloc.h>
#endif
/* Tell the map oracle before a C-heap block the runtime registered goes
 * back to the allocator, which may unmap it. */
static inline void rt_oracle_before_release(void *p) {
#if defined(__GLIBC__)
  if (p) {
    size_t n = malloc_usable_size(p);
    if (n >= RT_ORACLE_FORGET_MIN)
      rt_map_oracle_forget((uintptr_t)p, n);
  }
#else
  (void)p;
#endif
}
static inline void rt_oracle_free(void *p) {
  rt_oracle_before_release(p);
  free(p);
}
static inline void *rt_oracle_realloc(void *p, size_t n) {
  /* realloc may move a large block to a new mapping and unmap the old. */
  rt_oracle_before_release(p);
  return realloc(p, n);
}

/*
 * Every page of every registered runtime range, as a two-level bitmap: one
 * 32 KiB leaf per GiB of address space that the runtime has touched.  The
 * exact-range table above holds 256 entries; a long-running program fills
 * it, and from then on each check of a newer heap page scanned the table,
 * missed, and fell back to a mincore probe (20-24% of the samples in a UI
 * frame).  A bit, once set, stays set: like the table, this records ranges
 * the runtime owns for the life of the process.  Addresses above 47 bits are
 * not recorded and take the ordinary path.
 */
#define RT_ORACLE_PAGE_ROOT_BITS 17u
#define RT_ORACLE_PAGE_LEAF_BITS 18u
#define RT_ORACLE_PAGE_LEAF_WORDS ((1u << RT_ORACLE_PAGE_LEAF_BITS) / 64u)
extern _Atomic(_Atomic(uint64_t) *)
    g_rt_oracle_pages[1u << RT_ORACLE_PAGE_ROOT_BITS];

static inline int rt_oracle_page_known(uintptr_t page) {
  uintptr_t root = page >> RT_ORACLE_PAGE_LEAF_BITS;
  if (root >> RT_ORACLE_PAGE_ROOT_BITS)
    return 0;
  _Atomic(uint64_t) *leaf =
      atomic_load_explicit(&g_rt_oracle_pages[root], memory_order_acquire);
  if (!leaf)
    return 0;
  uintptr_t bit = page & ((1u << RT_ORACLE_PAGE_LEAF_BITS) - 1u);
  return (int)((atomic_load_explicit(&leaf[bit >> 6], memory_order_relaxed) >>
                (bit & 63u)) &
               1u);
}

/* True when every page of the inclusive byte range [p, e] is registered. */
static inline int rt_oracle_pages_contain(uintptr_t p, uintptr_t e) {
  uintptr_t first = p >> 12, last = e >> 12;
  if (last - first > 64u)
    return 0; /* large spans keep using the range tables */
  for (uintptr_t page = first; page <= last; ++page)
    if (!rt_oracle_page_known(page))
      return 0;
  return 1;
}

/*
 * Fast-path oracle registration for small single-page allocations whose page
 * bit is already set in the ground-truth bitmap (which guarantees bounds were
 * expanded before the bit was set). Falls back to rt_map_oracle_add on any
 * newly touched, forgotten, or multi-page range.
 */
static inline void rt_map_oracle_add_fast(uintptr_t start, size_t size) {
  if (__builtin_expect(size > 0 && size <= 4096u && start != 0 &&
                           size <= UINTPTR_MAX - start,
                       1)) {
    uintptr_t p0 = start >> 12;
    uintptr_t p1 = (start + size - 1u) >> 12;
    if (__builtin_expect(p0 == p1 && rt_oracle_page_known(p0), 1))
      return;
  }
  rt_map_oracle_add(start, size);
}

/*
 * Per-thread cache of recently confirmed pages, for raw load/store only.  Those
 * hit the same few pages repeatedly; without this each one rescans the oracle's
 * range table, and memory mapped after its snapshot (Vulkan buffers, foreign
 * allocations) costs a syscall per access.  Entries force a fresh probe after
 * RT_PROBE_CACHE_REVALIDATE hits.  Do not use it for heuristic probes such as
 * is_v_str: they test arbitrary words and need an exact answer about pages
 * that may have been unmapped since.
 */
#define RT_PROBE_CACHE_WAYS 8u
#define RT_PROBE_CACHE_REVALIDATE 4096u

typedef struct rt_probe_cache_entry {
  uintptr_t start; /* inclusive */
  uintptr_t end;   /* exclusive; 0 marks an empty entry */
  uint32_t hits;
} rt_probe_cache_entry_t;

extern __thread rt_probe_cache_entry_t g_rt_probe_cache[RT_PROBE_CACHE_WAYS];
extern __thread uint32_t g_rt_probe_cache_next;

static inline int rt_probe_cache_hit(uintptr_t p, size_t n) {
  uintptr_t last = p + n - 1;
  for (uint32_t i = 0; i < RT_PROBE_CACHE_WAYS; ++i) {
    rt_probe_cache_entry_t *entry = &g_rt_probe_cache[i];
    if (entry->end && p >= entry->start && last < entry->end) {
      if (++entry->hits >= RT_PROBE_CACHE_REVALIDATE) {
        entry->end = 0;
        return 0;
      }
      return 1;
    }
  }
  return 0;
}

static inline void rt_probe_cache_store(uintptr_t p, size_t n) {
  uintptr_t page = (uintptr_t)4096u;
  uintptr_t start = p & ~(page - 1);
  uintptr_t end = (p + n - 1 + page) & ~(page - 1);
  if (end <= start)
    return;
  rt_probe_cache_entry_t *entry =
      &g_rt_probe_cache[g_rt_probe_cache_next++ % RT_PROBE_CACHE_WAYS];
  entry->start = start;
  entry->end = end;
  entry->hits = 0;
}

/* Retain the legacy TLS type and symbol for runtime ABI compatibility.
 * Recycled ranges are checked under the range lock, not via stale hints. */
#define RT_ORACLE_EXTRA_HINTS 256u
typedef struct rt_oracle_extra_hint {
  uintptr_t page;
  uint32_t slot;
  uint32_t count;
} rt_oracle_extra_hint_t;

extern __thread rt_oracle_extra_hint_t
    g_rt_oracle_extra_hints[RT_ORACLE_EXTRA_HINTS];

int rt_oracle_extra_contains_large(uintptr_t p, uintptr_t e);

static inline int rt_oracle_extra_contains(uintptr_t p, uintptr_t e,
                                           uint32_t extra_n) {
  if ((e >> 12) - (p >> 12) <= 64u)
    return rt_oracle_pages_contain(p, e);
  return extra_n && rt_oracle_extra_contains_large(p, e);
}

/* 1 = mapped+readable (authoritative), -1 = not mapped (authoritative),
 * 0 = unknown, caller must verify with a real probe. */
extern RT_TLS uint32_t g_rt_oracle_recent_range[4];
int rt_map_oracle_check_slow(uintptr_t p, size_t n);

RT_ALWAYS_INLINE int rt_map_oracle_check(uintptr_t p, size_t n) {
  if (p < 0x1000 || n == 0)
    return 0;
  if (p > UINTPTR_MAX - n)
    return 0;
  uintptr_t e = p + n - 1;
  if (__builtin_expect(
          atomic_load_explicit(&g_rt_oracle_ready, memory_order_acquire), 1)) {
    uint32_t cnt = g_rt_oracle_snapshot_count;
    if (cnt) {
      for (uint32_t k = 0; k < 4u; ++k) {
        uint32_t idx = g_rt_oracle_recent_range[k];
        if (idx < cnt && p >= g_rt_oracle_snapshot[idx].start &&
            e < g_rt_oracle_snapshot[idx].end &&
            (g_rt_oracle_snapshot_stable[idx] || (p >> 12) == (e >> 12)))
          return 1;
      }
      if (rt_oracle_pages_contain(p, e))
        return 1;
      uintptr_t gap = g_rt_oracle_gap;
      uintptr_t lo =
          atomic_load_explicit(&g_rt_oracle_lo, memory_order_acquire);
      uintptr_t hi =
          atomic_load_explicit(&g_rt_oracle_hi, memory_order_acquire);
      if (e < lo && (lo - e > gap || lo <= RT_ORACLE_LOW_IMAGE))
        return -1;
      if (p > hi && p - hi > gap)
        return -1;
    }
  }
  return rt_map_oracle_check_slow(p, n);
}

static inline int rt_addr_probe_os(uintptr_t p, size_t n);
/* Whether the byte at `p` can be read, decided by having the kernel copy it
 * (works for device mappings that process_vm_readv refuses). Linux only. */
int rt_addr_probe_copy(uintptr_t p);
int rt_probe_read_copy(uintptr_t p, void *out, size_t n);
#ifdef __linux__
extern _Atomic pid_t g_rt_cached_pid;
pid_t rt_cached_pid_slow(void);
static inline pid_t rt_cached_pid(void) {
  pid_t p = atomic_load_explicit(&g_rt_cached_pid, memory_order_relaxed);
  return __builtin_expect(p > 0, 1) ? p : rt_cached_pid_slow();
}
#endif

static inline int rt_addr_mapped(uintptr_t p, size_t n) {
  if (p < 0x1000 || n == 0)
    return 0;
  if (p > UINTPTR_MAX - n)
    return 0;
#if !defined(_WIN32) && !defined(__APPLE__)
  int oracle = rt_map_oracle_check(p, n);
  if (oracle == 1)
    return 1;
  if (oracle == -1)
    return 0;
#endif
  if (rt_probe_cache_hit(p, n))
    return 1;
  if (!rt_addr_probe_os(p, n))
    return 0;
  rt_probe_cache_store(p, n);
  return 1;
}

static inline int rt_addr_probe_os(uintptr_t p, size_t n) {
#ifdef _WIN32
  MEMORY_BASIC_INFORMATION mbi = {0};
  if (!VirtualQuery((LPCVOID)p, &mbi, sizeof(mbi)))
    return 0;
  if (mbi.State != MEM_COMMIT || mbi.Protect == PAGE_NOACCESS ||
      (mbi.Protect & PAGE_GUARD))
    return 0;
  return 1;
#elif defined(__APPLE__)
  mach_vm_address_t region = (mach_vm_address_t)p;
  mach_vm_size_t region_size = 0;
  vm_region_basic_info_data_64_t info;
  mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
  mach_port_t object_name = MACH_PORT_NULL;
  kern_return_t kr = mach_vm_region(
      mach_task_self(), &region, &region_size, VM_REGION_BASIC_INFO_64,
      (vm_region_info_t)&info, &count, &object_name);
  if (object_name != MACH_PORT_NULL)
    mach_port_deallocate(mach_task_self(), object_name);
  if (kr != KERN_SUCCESS || region_size == 0)
    return 0;
  mach_vm_address_t begin = (mach_vm_address_t)p;
  mach_vm_address_t end = begin + (mach_vm_size_t)n;
  mach_vm_address_t region_end = region + region_size;
  if (end < begin || region_end < region || begin < region || end > region_end)
    return 0;
  return (info.protection & VM_PROT_READ) != 0;
#else
  static long ps = 0;
  if (ps == 0)
    ps = ny_page_size();
  if (ps <= 0)
    ps = 4096;
  uintptr_t mask = (uintptr_t)ps - 1;
  uintptr_t start = p & ~mask;
  uintptr_t end = (p + n - 1) & ~mask;
  unsigned char vec = 0;
#ifdef __linux__
  /*
   * mincore answers "is this page mapped", not "can it be read": a PROT_NONE
   * reservation (the unused tail of a glibc arena, a thread stack guard)
   * passes it, and the header load that follows faults.  Have the kernel
   * copy one byte per page instead; it reports EFAULT for anything that is
   * not readable.  Sandboxes that forbid the call use the pipe probe below.
   * process_vm_readv also reports EFAULT for device memory mapped with
   * VM_IO/VM_PFNMAP (a Vulkan buffer mapped from /dev/dri), which the
   * program reads and writes directly; rt_addr_probe_copy settles those.
   */
  static _Atomic int vm_read_unavailable = 0;
  if (!atomic_load_explicit(&vm_read_unavailable, memory_order_relaxed)) {
    int saved_errno = errno;
    pid_t self = rt_cached_pid();
    uintptr_t cur = p;
    for (;;) {
      struct iovec local = {&vec, 1};
      struct iovec remote = {(void *)cur, 1};
      if (process_vm_readv(self, &local, 1, &remote, 1, 0) != 1) {
        int err = errno;
        errno = saved_errno;
        if (err == EFAULT) {
          if (!rt_addr_probe_copy(cur))
            return 0;
          if ((cur & ~mask) == end)
            return 1;
          cur = (cur & ~mask) + (uintptr_t)ps;
          continue;
        }
        atomic_store_explicit(&vm_read_unavailable, 1, memory_order_relaxed);
        break;
      }
      if ((cur & ~mask) == end) {
        errno = saved_errno;
        return 1;
      }
      cur = (cur & ~mask) + (uintptr_t)ps;
    }
  }
#endif
  for (uintptr_t cur = start; cur <= end; cur += (uintptr_t)ps) {
#ifdef __linux__
    if (!rt_addr_probe_copy(cur))
      return 0;
#else
    if (mincore((void *)cur, (size_t)ps, (void *)&vec) != 0)
      return 0;
#endif
  }
  return 1;
#endif
}

#define RT_CONST_STR_CACHE_BITS 12
#define RT_CONST_STR_CACHE_SIZE (1 << RT_CONST_STR_CACHE_BITS)
#define RT_CONST_STR_CACHE_MASK (RT_CONST_STR_CACHE_SIZE - 1)

#define RT_NON_STR_CACHE_BITS 12
#define RT_NON_STR_CACHE_SIZE (1 << RT_NON_STR_CACHE_BITS)
#define RT_NON_STR_CACHE_MASK (RT_NON_STR_CACHE_SIZE - 1)

#define RT_FLOAT_CACHE_BITS 12
#define RT_FLOAT_CACHE_SIZE (1 << RT_FLOAT_CACHE_BITS)
#define RT_FLOAT_CACHE_MASK (RT_FLOAT_CACHE_SIZE - 1)

bool rt_heap_ptr_registry_has(uintptr_t value);
bool rt_gc_owns_pointer(uintptr_t value);
/* Set once the GC heap has made an object. Its pages are not registered with
 * the map oracle, so checks that rely on "every runtime object lies on a
 * registered page" must not be skipped after that. */
extern _Atomic int g_rt_gc_heap_used;
extern _Atomic(uintptr_t) g_rt_chunk0_start;
extern _Atomic(uintptr_t) g_rt_chunk0_end;
extern _Atomic(uintptr_t) g_rt_chunk0_live;

#define RT_MANAGED_PTR_CACHE_BITS 11u
#define RT_MANAGED_PTR_CACHE_SIZE (1u << RT_MANAGED_PTR_CACHE_BITS)
typedef struct rt_managed_ptr_cache_entry {
  uintptr_t value;
  uint32_t gen;
  uint32_t has;
} rt_managed_ptr_cache_entry_t;
extern _Thread_local rt_managed_ptr_cache_entry_t
    rt_managed_ptr_cache[RT_MANAGED_PTR_CACHE_SIZE];
extern _Atomic(uint32_t) rt_managed_ptr_cache_gen[RT_MANAGED_PTR_CACHE_SIZE];
extern _Atomic(uintptr_t) rt_managed_ptr_lo;
extern _Atomic(uintptr_t) rt_managed_ptr_hi;

static inline size_t rt_managed_ptr_cache_slot(uintptr_t value) {
  return (size_t)(((uint64_t)value * UINT64_C(0x9E3779B97F4A7C15)) >>
                  (64u - RT_MANAGED_PTR_CACHE_BITS));
}

RT_ALWAYS_INLINE bool rt_heap_ptr_registry_has_fast(uintptr_t value) {
  if (!value || value == UINTPTR_MAX)
    return false;
  uintptr_t c_end = atomic_load_explicit(&g_rt_chunk0_end, memory_order_acquire);
  if (__builtin_expect(c_end != 0, 1)) {
    uintptr_t c_start =
        atomic_load_explicit(&g_rt_chunk0_start, memory_order_relaxed);
    if (__builtin_expect(value >= c_start && value < c_end, 1)) {
      if (__builtin_expect((value & 15u) != 0, 0))
        return false;
      const _Atomic(uint8_t) *live = (const _Atomic(uint8_t) *)
          atomic_load_explicit(&g_rt_chunk0_live, memory_order_relaxed);
      return atomic_load_explicit(&live[(value - c_start) >> 4],
                                  memory_order_acquire) != 0;
    }
  }
  if (value < atomic_load_explicit(&rt_managed_ptr_lo, memory_order_acquire) ||
      value > atomic_load_explicit(&rt_managed_ptr_hi, memory_order_acquire))
    return false;
  size_t slot = rt_managed_ptr_cache_slot(value);
  uint32_t gen =
      atomic_load_explicit(&rt_managed_ptr_cache_gen[slot], memory_order_acquire);
  rt_managed_ptr_cache_entry_t *cached = &rt_managed_ptr_cache[slot];
  if (cached->value == value && cached->gen == gen)
    return cached->has != 0;
  return rt_heap_ptr_registry_has(value);
}

/*
 * Heap collector (memory.c). Lists, dictionaries and strings allocated by the
 * thread that drives the collector are recorded as "young"; a collection at
 * a frame boundary frees the ones nothing refers to any more.
 */
#define RT_FC_KIND_LIST 1u
#define RT_FC_KIND_DICT 2u
#define RT_FC_KIND_MANAGED 3u
#define RT_FC_KIND_SSO 4u
/* A 16-byte float box from math.c (header word, then the bits). */
#define RT_FC_KIND_FLOAT 5u
extern _Atomic(int) g_rt_fc_active;
extern __thread int g_rt_fc_tracking;
void rt_fc_track_slow(uintptr_t ptr, uint32_t kind, size_t bytes);
static inline void rt_fc_track(uintptr_t ptr, uint32_t kind, size_t bytes) {
  if (__builtin_expect(
          atomic_load_explicit(&g_rt_fc_active, memory_order_relaxed), 0) &&
      g_rt_fc_tracking)
    rt_fc_track_slow(ptr, kind, bytes);
}
bool rt_fc_hold_aligned(void *base);
/* Nonzero while strings found unreachable wait to be freed: a cache that
 * hands one out again must report it (rt_fc_weak_hit). */
#if defined(__linux__) && defined(__GLIBC__) && !NY_WITH_ASAN
extern _Atomic(int) g_rt_fc_weak_window;
void rt_fc_weak_hit(int64_t v);
static inline int64_t rt_fc_weak(int64_t v) {
  if (__builtin_expect(
          atomic_load_explicit(&g_rt_fc_weak_window, memory_order_relaxed), 0))
    rt_fc_weak_hit(v);
  return v;
}
#else
static inline int64_t rt_fc_weak(int64_t v) { return v; }
#endif
void rt_fc_thread_enter(void);
void rt_fc_thread_exit(void);
int rt_fc_list_range(uintptr_t data, uintptr_t *start, uintptr_t *end,
                     int check_registry);
void rt_fc_list_free(uintptr_t data);
uintptr_t rt_fc_list_forward_target(uintptr_t data);
int rt_fc_dict_ranges(uintptr_t payload, uintptr_t out[4]);
void rt_fc_dict_free(uintptr_t payload);
int rt_fc_sso_range(uintptr_t bytes, uintptr_t *start, uintptr_t *end);
void rt_fc_sso_free(uintptr_t bytes);
void rt_str_forget_pointer(int64_t v);
size_t rt_fc_core_excludes(uintptr_t (*out)[2], size_t cap);
size_t rt_fc_math_excludes(uintptr_t (*out)[2], size_t cap);
void rt_fc_intern_table(uintptr_t *start, uintptr_t *end);
void rt_fc_str_hash_cache(uintptr_t *start, uintptr_t *end);
void rt_fc_int_str_cache(uintptr_t *start, uintptr_t *end);
/*
 * Storage for collectable objects. Once the collector records, blocks come
 * from its own zeroed pools (NULL: use the C allocator). rt_fc_block_free
 * takes a block from either source.
 */
void *rt_fc_block_alloc(size_t bytes);
void rt_fc_block_free(void *ptr, size_t bytes);
bool rt_fc_pool_owns(const void *ptr);
int64_t rt_heap_collect(int64_t mode);
int64_t rt_heap_collect_raw(int64_t mode);
extern int64_t rt_cstr_to_str(int64_t p);
extern int64_t rt_cstr_to_str_len(int64_t p, int64_t n);
extern int64_t rt_magic_tbuf_elem_size(int64_t v);
typedef enum {
  RT_TBUF_OK = 0,
  RT_TBUF_INVALID_HANDLE,
  RT_TBUF_CORRUPT_HEADER,
} rt_tbuf_error_t;
rt_tbuf_error_t rt_tbuf_check(int64_t value, const int64_t **header_out);
/* Release a dynamically allocated registered handle. 1=removed/freeable,
 * -1=registered but static, 0=not registered. */
int rt_tbuf_release_handle(int64_t value);
int64_t rt_tbuf_register_static_handle(int64_t value);
/* One runtime-wide copy per thread, like the float caches below.  As
 * `static` arrays every translation unit including this header carried its
 * own 64 KiB pair: nine copies the loader zero-filled at every start, and a
 * string recorded by one unit stayed unknown (or stale) to the others. */
extern __thread uintptr_t rt_const_str_cache_keys[RT_CONST_STR_CACHE_SIZE];
extern __thread uintptr_t rt_non_str_cache_keys[RT_NON_STR_CACHE_SIZE];
/* Float values are boxed in math.c but classified from several runtime
 * translation units.  These caches are runtime-wide per-thread state; making
 * them `static` here gave each object file a private cache and made a boxed
 * float disappear when it crossed a generic value boundary. */
extern __thread uintptr_t rt_float_cache_keys[RT_FLOAT_CACHE_SIZE];
extern __thread uintptr_t rt_non_float_cache_keys[RT_FLOAT_CACHE_SIZE];
bool rt_float_registry_has(uintptr_t value);

static inline uintptr_t rt_const_str_cache_slot(uintptr_t p) {
  return ((p >> 4) ^ (p >> 12) ^ (p >> 21)) & RT_CONST_STR_CACHE_MASK;
}

static inline int rt_const_str_cache_hit(uintptr_t p) {
  return rt_const_str_cache_keys[rt_const_str_cache_slot(p)] == p;
}

static inline void rt_const_str_cache_store(uintptr_t p) {
  rt_const_str_cache_keys[rt_const_str_cache_slot(p)] = p;
  rt_non_str_cache_keys[((p >> 4) ^ (p >> 12) ^ (p >> 21)) &
                        RT_NON_STR_CACHE_MASK] = 0;
}

static inline uintptr_t rt_non_str_cache_slot(uintptr_t p) {
  return ((p >> 4) ^ (p >> 12) ^ (p >> 21)) & RT_NON_STR_CACHE_MASK;
}

static inline int rt_non_str_cache_hit(uintptr_t p) {
  return rt_non_str_cache_keys[rt_non_str_cache_slot(p)] == p;
}

static inline void rt_non_str_cache_store(uintptr_t p) {
  rt_non_str_cache_keys[rt_non_str_cache_slot(p)] = p;
}

static inline uintptr_t rt_float_cache_slot(uintptr_t p) {
  return ((p >> 4) ^ (p >> 12) ^ (p >> 21)) & RT_FLOAT_CACHE_MASK;
}

static inline int rt_float_cache_hit(uintptr_t p) {
  return rt_float_cache_keys[rt_float_cache_slot(p)] == p;
}

static inline int rt_non_float_cache_hit(uintptr_t p) {
  return rt_non_float_cache_keys[rt_float_cache_slot(p)] == p;
}

static inline void rt_float_cache_store(uintptr_t p) {
  uintptr_t slot = rt_float_cache_slot(p);
  rt_float_cache_keys[slot] = p;
  rt_non_float_cache_keys[slot] = 0;
}

static inline void rt_non_float_cache_store(uintptr_t p) {
  uintptr_t slot = rt_float_cache_slot(p);
  rt_non_float_cache_keys[slot] = p;
  rt_float_cache_keys[slot] = 0;
}

static inline void rt_float_cache_forget(uintptr_t p) {
  uintptr_t slot = rt_float_cache_slot(p);
  if (rt_float_cache_keys[slot] == p)
    rt_float_cache_keys[slot] = 0;
  if (rt_non_float_cache_keys[slot] == p)
    rt_non_float_cache_keys[slot] = 0;
}

static inline uintptr_t rt_page_base_4k(uintptr_t p) {
  return p & ~(uintptr_t)4095ULL;
}

static inline uintptr_t rt_page_cache_slot(uintptr_t pg, uintptr_t mask) {
  return ((pg >> 12) ^ (pg >> 21) ^ (pg >> 30)) & mask;
}

/*
 * The upper half of a 64-bit address space belongs to the kernel. A small
 * negative number read from a list lands there once a header offset is taken
 * off it, and asking the kernel about it cost six system calls a time.
 */
static inline int rt_addr_never_user(uintptr_t p) {
#if UINTPTR_MAX > 0xffffffffu
  return (intptr_t)p < 0;
#else
  (void)p;
  return 0;
#endif
}

/*
 * Classifier chains probe the same unmapped pages over and over: every
 * scalar-looking word that reaches a string/dict/heap probe touches the page
 * below the lowest mapping.  Distant invalid words are rejected by the map
 * oracle; uncertain addresses are checked against the live process map and
 * are never cached because JIT and allocator mappings can be removed/reused.
 */
static inline int rt_addr_readable(uintptr_t p, size_t n) {
  if (p < 0x1000 || n == 0 || rt_addr_never_user(p))
    return 0;
  if (p > UINTPTR_MAX - n)
    return 0;

#ifdef __APPLE__
  return rt_addr_mapped(p, n);
#elif defined(_WIN32)
  MEMORY_BASIC_INFORMATION mbi = {0};
  if (!VirtualQuery((LPCVOID)p, &mbi, sizeof(mbi)))
    return 0;
  if (mbi.State != MEM_COMMIT || mbi.Protect == PAGE_NOACCESS ||
      (mbi.Protect & PAGE_GUARD))
    return 0;
  return 1;
#else
  /*
   * Positive page-cache entries cannot survive mapping lifetimes: ORC JIT
   * modules and large allocator blocks can unmap and later reuse the same
   * address.  The old cache treated any prior mapping of a 4 KiB page as
   * permanently readable, so an ORC constant at the start of a newly mapped
   * page could make the preceding, unmapped page look readable and fault on
   * the subsequent header load.  The map snapshot may still answer stable
   * mappings or reject distant invalid words; uncertain addresses must be
   * checked against the current process map and must not be cached.
   *
   * A span that crosses into another page asks the kernel directly instead of
   * rt_addr_mapped, whose page cache can outlive a mapping: a header read
   * just below a block that starts a fresh mapping (the small-string check
   * reads p - 32) reached a neighbouring page that had been unmapped since it
   * was cached (a compiler worker thread's stack) and faulted. Within one
   * page the word itself is what the caller asks about, so the cache stays.
   */
  int oracle = rt_map_oracle_check(p, n);
  if (oracle != 0)
    return oracle > 0;
  if ((p >> 12) != ((p + n - 1) >> 12))
    return rt_addr_probe_os(p, n);
  return rt_addr_mapped(p, n);
#endif
}

static inline int rt_addr_access_ok(uintptr_t p, size_t n) {
  if (rt_probe_cache_hit(p, n))
    return 1;
  if (!rt_addr_readable(p, n))
    return 0;
  rt_probe_cache_store(p, n);
  return 1;
}

static inline int rt_addr_readable_safe(uintptr_t p, size_t n) {
  if (!rt_addr_readable(p, n))
    return 0;
#if NY_WITH_ASAN
  if (__asan_region_is_poisoned((void *)p, n))
    return 0;
#endif
  return 1;
}

/* Bounded C-string scan that checks each readable region before inspecting
 * its bytes. Unlike strnlen, it never reads across an unmapped/protected page
 * or an ASAN-poisoned allocation boundary. */
int rt_checked_cstr_len(const char *text, size_t max_bytes, size_t *out_len);

/*
 * Copy `n` bytes from an address that may be unmapped or be unmapped by
 * another thread at any moment.  Probing a page and then dereferencing it is
 * racy: a thread freeing a large buffer can unmap the page between the two.
 * On Linux the kernel does the copy and reports EFAULT instead of faulting.
 */
static inline int rt_safe_read_bytes(uintptr_t p, void *out, size_t n) {
  if (!out || n == 0 || rt_addr_never_user(p))
    return 0;
#if defined(__linux__)
  if (p < 0x1000 || p > UINTPTR_MAX - n)
    return 0;
#if NY_WITH_ASAN
  /* Header probes look in front of arbitrary pointers; under ASan that is
   * often a global or heap redzone, which the mapping check reports readable. */
  if (__asan_region_is_poisoned((void *)p, n))
    return 0;
#endif
  /* A header just before a page-aligned payload can lie in a different
   * mapping. A cached hit on that previous page may already be stale. */
  if ((p & 4095u) < 4096u - 32u) {
    int oracle = rt_map_oracle_check(p, n);
    if (oracle > 0) {
      memcpy(out, (const void *)p, n);
      return 1;
    }
    if (oracle < 0)
      return 0;
  }
  struct iovec local = {out, n};
  struct iovec remote = {(void *)p, n};
  int saved_errno = errno;
  ssize_t got = process_vm_readv(rt_cached_pid(), &local, 1, &remote, 1, 0);
  errno = saved_errno;
  if (got >= 0)
    return got == (ssize_t)n;
  /* Device memory and restricted kernels can refuse process_vm_readv.
   * Copy through the kernel even then. Never dereference a probed page. */
  return rt_probe_read_copy(p, out, n);
#else
  if (!rt_addr_readable_safe(p, n))
    return 0;
  memcpy(out, (const void *)p, n);
  return 1;
#endif
}

static inline int rt_try_read_i64(uintptr_t p, int64_t *out) {
  if (!out)
    return 0;
  return rt_safe_read_bytes(p, out, sizeof(int64_t));
}

static inline int rt_header_readable_cached(uintptr_t p, size_t n) {
  return rt_addr_readable_safe(p, n);
}

RT_ALWAYS_INLINE bool is_valid_heap_ptr(int64_t v) {
  if (!(v > 0x1000 && (v & 15) == 0))
    return false;
  uintptr_t p = (uintptr_t)v;
  if (__builtin_expect(rt_heap_ptr_registry_has_fast(p), 1))
    return true;
  return __builtin_expect(
             atomic_load_explicit(&g_rt_gc_heap_used, memory_order_acquire) !=
                 0,
             0) &&
         rt_gc_owns_pointer(p);
}

#define is_heap_ptr(v) is_valid_heap_ptr(v)
#define is_any_ptr(v)                                              \
  (((v) != 0 && ((((uint64_t)(v)) & NY_VALUE_INT_TAG_BIT) == 0) && \
    (uintptr_t)(v) > NY_VALUE_PTR_MIN_ADDR))

#define NY_IMM_NIL ((int64_t)0)
#define NY_IMM_FALSE ((int64_t)2)
#define NY_IMM_TRUE ((int64_t)8)
/* Descriptor metadata for a boolean immediate; raw integer provenance uses
 * 1/3, so the even bool values need an unambiguous code of their own. */
#define NY_TBUF_TAG_BOOL 2

static inline int64_t rt_tag_v(int64_t v) {
  return (int64_t)(((uint64_t)v << NY_VALUE_INT_SHIFT) | NY_VALUE_INT_TAG_BIT);
}
/*
 * Untag a word known to be a plain integer tag, leaving every other word
 * unchanged.  Statement form only; native and dynamic-encoded words must
 * continue through rt_untag_v, which decodes transports as well.
 */
#define RT_UNTAG_INT(x) ((x) = is_int(x) ? (x) >> NY_VALUE_INT_SHIFT : (x))

static inline int64_t rt_untag_v(int64_t v) {
  if (is_int(v))
    return (v >> NY_VALUE_INT_SHIFT);
  if (NY_DYNAMIC_CALLABLE_IS(v))
    return (int64_t)(uintptr_t)NY_DYNAMIC_CALLABLE_DECODE(v);
  if (NY_NATIVE_IS(v))
    return (int64_t)(((uint64_t)v) >> NY_NATIVE_SHIFT);
  return v;
}

static inline int rt_is_nil_imm(int64_t v) { return v == NY_IMM_NIL; }
static inline int rt_is_true_imm(int64_t v) { return v == NY_IMM_TRUE; }
static inline int rt_is_false_imm(int64_t v) { return v == NY_IMM_FALSE; }
static inline int rt_is_bool_imm(int64_t v) {
  return v == NY_IMM_TRUE || v == NY_IMM_FALSE;
}
static inline int rt_is_falsy(int64_t v) {
  return v == NY_IMM_NIL || v == NY_IMM_FALSE || v == rt_tag_v(0);
}
static inline int rt_is_truthy(int64_t v) { return !rt_is_falsy(v); }

#if UINTPTR_MAX == 0xffffffff
static inline int64_t rt_mask_ptr(int64_t v) { return (int64_t)(v & ~2ULL); }
#define NY_NATIVE_ENCODE(p)                                                    \
  ((int64_t)(NY_NATIVE_MARK | (((uint64_t)(uintptr_t)(p) << NY_NATIVE_SHIFT) | \
                               (uint64_t)NY_NATIVE_TAG)))
#define NY_NATIVE_DECODE(v)                                                     \
  ((void *)(uintptr_t)((((uint64_t)(v)) & ~NY_NATIVE_MARK) >> NY_NATIVE_SHIFT))
#else
static inline int64_t rt_mask_ptr(int64_t v) {
  return (int64_t)((uint64_t)v & ~NY_VALUE_PTR_TAG_MASK);
}
#define NY_NATIVE_ENCODE(p)                                  \
  ((int64_t)(((uint64_t)(uintptr_t)(p) << NY_NATIVE_SHIFT) | \
             (uint64_t)NY_NATIVE_TAG))
#define NY_NATIVE_DECODE(v)                                 \
  ((void *)(uintptr_t)(((uint64_t)(v)) >> NY_NATIVE_SHIFT))
#endif

#define TAG_LIST 100
#define TAG_DICT 101
#define TAG_SET 102
#define TAG_TUPLE 103
#define TAG_OK 104
#define TAG_ERR 105
#define TAG_RANGE 106
#define TAG_CLOSURE 107
#define TAG_DICT_TBL 108
#define TAG_CLOSURE_ENV 109
#define TAG_FLOAT 110
#define TAG_COMPLEX 111
#define TAG_STR 120
#define TAG_STR_CONST 121
#define TAG_BYTES 122
#define TAG_BIGINT 130
#define TAG_BIGFLOAT 131
#define TAG_KWARG 150

static inline int64_t rt_runtime_tag_raw_name(const char *s, size_t n) {
  if (!s)
    return 0;
  if (n == 3 && memcmp(s, "nil", 3) == 0)
    return 0;
  if (n == 3 && memcmp(s, "int", 3) == 0)
    return 1;
  if (n == 7 && memcmp(s, "ffi_ptr", 7) == 0)
    return 6;
  if (n == 4 && memcmp(s, "list", 4) == 0)
    return TAG_LIST;
  if (n == 4 && memcmp(s, "dict", 4) == 0)
    return TAG_DICT;
  if (n == 8 && memcmp(s, "dict_tbl", 8) == 0)
    return TAG_DICT_TBL;
  if (n == 3 && memcmp(s, "set", 3) == 0)
    return TAG_SET;
  if (n == 5 && memcmp(s, "tuple", 5) == 0)
    return TAG_TUPLE;
  if (n == 2 && memcmp(s, "ok", 2) == 0)
    return TAG_OK;
  if (n == 3 && memcmp(s, "err", 3) == 0)
    return TAG_ERR;
  if (n == 5 && memcmp(s, "range", 5) == 0)
    return TAG_RANGE;
  if (n == 7 && memcmp(s, "closure", 7) == 0)
    return TAG_CLOSURE;
  if (n == 3 && memcmp(s, "ptr", 3) == 0)
    return TAG_CLOSURE;
  if (n == 5 && memcmp(s, "float", 5) == 0)
    return TAG_FLOAT;
  if (n == 7 && memcmp(s, "complex", 7) == 0)
    return TAG_COMPLEX;
  if (n == 3 && memcmp(s, "str", 3) == 0)
    return TAG_STR;
  if (n == 9 && memcmp(s, "str_const", 9) == 0)
    return TAG_STR_CONST;
  if (n == 5 && memcmp(s, "bytes", 5) == 0)
    return TAG_BYTES;
  if (n == 6 && memcmp(s, "bigint", 6) == 0)
    return TAG_BIGINT;
  if (n == 8 && memcmp(s, "bigfloat", 8) == 0)
    return TAG_BIGFLOAT;
  if (n == 5 && memcmp(s, "kwarg", 5) == 0)
    return TAG_KWARG;
  return 0;
}

RT_ALWAYS_INLINE int64_t rt_heap_object_ptr(int64_t v) {
  if (v == 0 || NY_NATIVE_IS(v))
    return 0;
  if (is_ptr(v) && (((uint64_t)v) & NY_VALUE_PTR_TAG_MASK) == 0)
    return is_heap_ptr(v) ? v : 0;
  uintptr_t p = (uintptr_t)rt_mask_ptr(v);
  if (p <= NY_VALUE_PTR_MIN_ADDR)
    return 0;
  int64_t base = (int64_t)p;
  return is_heap_ptr(base) ? base : 0;
}

#ifndef NY_SMALL_INT_MIN
#define NY_SMALL_INT_MIN INT64_C(-4611686018427387904)
#endif
#ifndef NY_SMALL_INT_MAX
#define NY_SMALL_INT_MAX INT64_C(4611686018427387903)
#endif
static inline bool ny_small_int_fits_i64(int64_t raw) {
  return raw >= NY_SMALL_INT_MIN && raw <= NY_SMALL_INT_MAX;
}

RT_ALWAYS_INLINE int is_v_flt(int64_t v) {
  if (!is_ptr(v) || (v & 15) != 8)
    return 0;
  uintptr_t p = (uintptr_t)v;
  if (rt_float_registry_has(p))
    return 1;
  if (rt_float_cache_hit(p))
    return 1;
  /* Headerless C-string pointers can be aligned like boxed floats and the
   * preceding read-only word may coincidentally equal TAG_FLOAT.  A boxed
   * float is allocator-owned; reject foreign/static pointers before trusting
   * their preceding word as a runtime header. */
  if (!is_heap_ptr(v))
    return 0;
  if (rt_non_float_cache_hit(p))
    return 0;
  int64_t tag = 0;
  if (!rt_try_read_i64(p - 8, &tag)) {
    rt_non_float_cache_store(p);
    return 0;
  }
  int ok = (tag == TAG_FLOAT);
  if (ok)
    rt_float_cache_store(p);
  else
    rt_non_float_cache_store(p);
  return ok;
}

RT_ALWAYS_INLINE int is_v_flt_mapped(int64_t v) { return is_v_flt(v); }

static inline int is_ny_obj(int64_t v) {
  int64_t heap_v = rt_heap_object_ptr(v);
  if (heap_v) {
    uintptr_t p = (uintptr_t)heap_v;
    int64_t tag = 0;
    if (!rt_try_read_i64(p - 8, &tag))
      return 0;
    if (tag == TAG_STR_CONST)
      rt_const_str_cache_store(p);
    return (tag >= 100 && tag <= 255);
  }
  if (!is_ptr(v) || ((v) & 7) != 0)
    return 0;
  uintptr_t p = (uintptr_t)v;
  if (rt_const_str_cache_hit(p))
    return 1;
  if (rt_non_str_cache_hit(p))
    return 0;
  int64_t tag = 0;
  if (rt_try_read_i64(p - 8, &tag)) {
    if (tag == TAG_STR_CONST)
      rt_const_str_cache_store(p);
    else if (tag != TAG_STR)
      rt_non_str_cache_store(p);
    return (tag == TAG_STR || tag == TAG_STR_CONST);
  }
  return 0;
}

/*
 * SSO classification probes can fall through to an OS mapping query. The
 * runtime implementation caches exact-pointer answers and invalidates them
 * whenever any thread allocates or releases an SSO slot.
 */
#define RT_SSO_PROBE_CACHE_BITS 9
#define RT_SSO_PROBE_CACHE_SIZE (1u << RT_SSO_PROBE_CACHE_BITS)
#define RT_SSO_PROBE_CACHE_MASK (RT_SSO_PROBE_CACHE_SIZE - 1u)

typedef struct {
  uintptr_t pointer;
  uint64_t generation;
  uint32_t slot_gen;
  int result;
} rt_sso_probe_cache_entry_t;

extern _Atomic uint64_t g_rt_sso_generation;
extern _Atomic(uint32_t) g_rt_sso_slot_gen[RT_SSO_PROBE_CACHE_SIZE];
extern RT_TLS rt_sso_probe_cache_entry_t
    g_rt_sso_probe_cache[RT_SSO_PROBE_CACHE_SIZE];

RT_ALWAYS_INLINE int rt_is_sso_string(int64_t v) {
  if (!is_ptr(v) || (v & 7) != 0)
    return 0;
  uintptr_t p = (uintptr_t)v;
  if (p < 32)
    return 0;
  size_t slot = (p >> 3) & RT_SSO_PROBE_CACHE_MASK;
  uint64_t generation =
      atomic_load_explicit(&g_rt_sso_generation, memory_order_acquire);
  uint32_t slot_gen =
      atomic_load_explicit(&g_rt_sso_slot_gen[slot], memory_order_acquire);
  rt_sso_probe_cache_entry_t *entry = &g_rt_sso_probe_cache[slot];
  if (entry->pointer == p && entry->generation == generation &&
      entry->slot_gen == slot_gen)
    return entry->result;

  int result = 0;
  /*
   * Both words belong to the same SSO slot. Validate the whole header span
   * once; the cache prevents repeated mapping syscalls for unchanged
   * candidates. Reuse of one slot advances that slot's generation, while
   * arena teardown advances the global generation.
   */
  {
    uint64_t magic = 0;
    int64_t tag = 0;
    if (rt_safe_read_bytes(p - 32, &magic, sizeof(magic)) &&
        rt_safe_read_bytes(p - 8, &tag, sizeof(tag)))
      result = magic == NY_SSO_STRING_MAGIC && tag == TAG_STR;
  }
  entry->pointer = p;
  entry->result = result;
  entry->generation = generation;
  entry->slot_gen = slot_gen;
  return result;
}

/* is_v_str for a value whose managed object is `heap_v` (from
 * rt_heap_object_ptr, nonzero). */
RT_ALWAYS_INLINE int is_v_str_managed(int64_t heap_v) {
  uintptr_t p = (uintptr_t)heap_v;
  int64_t tag = 0;
  /* Allocator/GC provenance already guarantees the live object header.
   * Only foreign/static addresses need the mapping probe below.  A headerless
   * raw buffer that starts a page inside the heap range has its would-be
   * header in the previous (possibly unmapped) page, so probe that case. */
  if ((p & 4095u) < sizeof(tag)) {
    if (!rt_try_read_i64(p - 8, &tag))
      return 0;
  } else {
    memcpy(&tag, (const void *)(p - 8), sizeof(tag));
  }
  if (tag == TAG_STR_CONST)
    rt_const_str_cache_store(p);
  return (tag == TAG_STR || tag == TAG_STR_CONST);
}

/* is_v_str for a value rt_heap_object_ptr does not know: small strings and
 * strings outside the managed heap (constants). */
RT_ALWAYS_INLINE int is_v_str_unmanaged(int64_t v);

/* Whether `v` is a Ny string. Callers that already asked rt_heap_object_ptr
 * use the two halves above instead of asking the registry again. */
RT_ALWAYS_INLINE int is_v_str(int64_t v) {
  if (!is_int(v) && is_ptr(v) && (((uintptr_t)v & 7u) == 0) &&
      rt_const_str_cache_hit((uintptr_t)v))
    return 1;
  int64_t heap_v = rt_heap_object_ptr(v);
  if (heap_v)
    return is_v_str_managed(heap_v);
  return is_v_str_unmanaged(v);
}

RT_ALWAYS_INLINE int is_v_str_unmanaged(int64_t v) {
  if (!is_ptr(v) || ((v) & 7) != 0)
    return 0;
  uintptr_t p = (uintptr_t)v;
  if (rt_const_str_cache_hit(p))
    return 1;
  /*
   * Small-string payloads live outside the managed heap. Their slot can be
   * encountered by generic pointer probes before the string predicate, so
   * recognize the allocator-owned SSO header before consulting negative
   * classification caches.
   */
  if (rt_is_sso_string(v))
    return 1;
  if (rt_non_str_cache_hit(p))
    return 0;
  int64_t tag = 0;
  if (rt_try_read_i64(p - 8, &tag)) {
    if (tag == TAG_STR_CONST)
      rt_const_str_cache_store(p);
    else if (tag != TAG_STR)
      rt_non_str_cache_store(p);
    return (tag == TAG_STR || tag == TAG_STR_CONST);
  }
  return 0;
}

/* Return string length for a tagged Ny string-like object; 0 when unavailable.
 */
/* Length of `v` if it is a string, where `heap_v` = rt_heap_object_ptr(v)
 * (the caller asked already); -1 when `v` is not a string. */
static inline int64_t rt_tagged_str_len_known(int64_t v, int64_t heap_v) {
  if (!(heap_v ? is_v_str_managed(heap_v) : is_v_str_unmanaged(v)))
    return -1;
  uintptr_t lp = (uintptr_t)(heap_v ? heap_v : v) - 16;
  if (!heap_v && !rt_addr_readable(lp, sizeof(int64_t)))
    return 0;
  int64_t tagged_len = 0;
  memcpy(&tagged_len, (const void *)lp, sizeof(tagged_len));
  if (!is_int(tagged_len))
    return 0;
  return tagged_len >> 1;
}

RT_ALWAYS_INLINE int rt_str_info(int64_t v, size_t *out_len) {
  *out_len = 0;
  if (is_ptr(v) && (((uintptr_t)v & 7u) == 0) &&
      rt_const_str_cache_hit((uintptr_t)v)) {
    uintptr_t p = (uintptr_t)v;
    int64_t tagged_len = 0;
    if ((p & 4095u) < 16u) {
      if (!rt_try_read_i64(p - 16, &tagged_len))
        return 1;
    } else {
      memcpy(&tagged_len, (const void *)(p - 16), sizeof(tagged_len));
    }
    if (is_int(tagged_len))
      *out_len = (size_t)(tagged_len >> 1);
    return 1;
  }
  int64_t heap_v = rt_heap_object_ptr(v);
  if (heap_v) {
    if (!is_v_str_managed(heap_v))
      return 0;
    int64_t tagged_len = 0;
    memcpy(&tagged_len, (const void *)((uintptr_t)heap_v - 16),
           sizeof(tagged_len));
    if (is_int(tagged_len))
      *out_len = (size_t)(tagged_len >> 1);
    return 1;
  }
  if (!is_ptr(v) || ((uintptr_t)v & 7u) != 0)
    return 0;
  uintptr_t p = (uintptr_t)v;
  if (!rt_is_sso_string(v)) {
    if (rt_non_str_cache_hit(p))
      return 0;
    int64_t tag = 0;
    if (!rt_try_read_i64(p - 8, &tag))
      return 0;
    if (tag != TAG_STR && tag != TAG_STR_CONST) {
      rt_non_str_cache_store(p);
      return 0;
    }
    if (tag == TAG_STR_CONST)
      rt_const_str_cache_store(p);
  }
  int64_t tagged_len = 0;
  if ((p & 4095u) < 16u) {
    if (!rt_try_read_i64(p - 16, &tagged_len))
      return 1;
  } else {
    memcpy(&tagged_len, (const void *)(p - 16), sizeof(tagged_len));
  }
  if (is_int(tagged_len))
    *out_len = (size_t)(tagged_len >> 1);
  return 1;
}

RT_ALWAYS_INLINE size_t rt_tagged_str_len(int64_t v) {
  size_t len = 0;
  if (!rt_str_info(v, &len))
    return 0;
  return len;
}

static inline int is_v_ok(int64_t v) {
  int64_t heap_v = rt_heap_object_ptr(v);
  if (!heap_v)
    return 0;
  int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_v - 8);
  return tag == TAG_OK;
}

static inline int is_v_err(int64_t v) {
  int64_t heap_v = rt_heap_object_ptr(v);
  if (!heap_v)
    return 0;
  int64_t tag = *(int64_t *)((char *)(uintptr_t)heap_v - 8);
  return tag == TAG_ERR;
}

static inline int64_t _rt_flt_unbox_val(int64_t v) {
  if (v & 1) {
    double d = (double)(v >> 1);
    int64_t res;
    memcpy(&res, &d, 8);
    return res;
  }
  if (is_v_flt(v)) {
    int64_t bits;
    memcpy(&bits, (const void *)(uintptr_t)v, 8);
    return bits;
  }
  return 0;
}

static inline int64_t _rt_load_item_fast(int64_t lst, int64_t i_v) {
  if (!is_ptr(lst))
    return 0;
  return *(int64_t *)((char *)(uintptr_t)lst + 16 + i_v * 8);
}

static inline int64_t _rt_store_item_fast(int64_t lst, int64_t i_v,
                                          int64_t val) {
  if (!is_ptr(lst))
    return 0;
  *(int64_t *)((char *)(uintptr_t)lst + 16 + i_v * 8) = val;
  return val;
}

void rt_cleanup_args(void);
void rt_cleanup_small_strings(void);
int64_t rt_thread_release_string_storage(int64_t result);
int64_t rt_set_args(int64_t argc, int64_t argv, int64_t envp);
int64_t rt_set_args_raw(int argc, char **argv, char **envp);
int _ny_aot_set_args(int argc, char **argv, char **envp);
int64_t rt_env_get(int64_t key);
int64_t rt_argv_get(int64_t index);
int64_t rt_envc_raw(void);
int64_t rt_atoi(int64_t value);
double rt_atof(int64_t value);
int64_t rt_getlogin(void);
int64_t rt_gettimeofday(int64_t tv, int64_t tz);
int64_t rt_malloc(int64_t n);
int64_t rt_malloc_i64(int64_t n);
void rt_thread_stacks_release(void);
int64_t rt_thread_live_count(void);
int64_t rt_defer_len(void);
int rt_defer_pop_raw(int64_t *fn_out, int64_t *env_out);
bool rt_raw_ptr_registered(int64_t ptr);
void rt_raw_ptr_register(int64_t ptr);
void rt_raw_ptr_register_range(int64_t ptr, size_t size);
bool rt_raw_ptr_unregister(int64_t ptr);
int64_t rt_malloc_uninit(int64_t n);
int64_t rt_free(int64_t ptr);
bool rt_bigint_cache_allowed(void);
int64_t rt_free_temp(int64_t ptr);
int64_t rt_free_temp_guard1(int64_t ptr, int64_t g0);
int64_t rt_free_temp_guard2(int64_t ptr, int64_t g0, int64_t g1);
int64_t rt_free_temp_guard3(int64_t ptr, int64_t g0, int64_t g1, int64_t g2);
size_t rt_temp_reuse_bytes(int64_t ptr, int64_t tag);
extern int g_rc_enabled;
extern size_t g_sh_cap;
static inline size_t rt_temp_reuse_bytes_fast(int64_t ptr, int64_t tag) {
  if (!ptr || (ptr & 15))
    return 0;
  uintptr_t uptr = (uintptr_t)ptr;
  uintptr_t c_end =
      atomic_load_explicit(&g_rt_chunk0_end, memory_order_acquire);
  uintptr_t c_start =
      atomic_load_explicit(&g_rt_chunk0_start, memory_order_relaxed);
  if (__builtin_expect(uptr - c_start < c_end - c_start && g_rc_enabled == 0 &&
                           g_sh_cap == 0,
                       1)) {
    const _Atomic(uint8_t) *live =
        (const _Atomic(uint8_t) *)atomic_load_explicit(&g_rt_chunk0_live,
                                                       memory_order_relaxed);
    if (!atomic_load_explicit(&live[(uptr - c_start) >> 4],
                              memory_order_acquire))
      return 0;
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
  return rt_temp_reuse_bytes(ptr, tag);
}
uint64_t rt_alloc_count_total(void);
int64_t rt_bigint_add_into(int64_t old, int64_t a, int64_t b);
int64_t rt_bigint_sub_into(int64_t old, int64_t a, int64_t b);
int64_t rt_bigint_mul_into(int64_t old, int64_t a, int64_t b);
int64_t rt_bigint_div_into(int64_t old, int64_t a, int64_t b);
int64_t rt_bigint_add_into_loop(int64_t old, int64_t owned, int64_t init,
                                int64_t a, int64_t b);
int64_t rt_bigint_sub_into_loop(int64_t old, int64_t owned, int64_t init,
                                int64_t a, int64_t b);
int64_t rt_bigint_mul_into_loop(int64_t old, int64_t owned, int64_t init,
                                int64_t a, int64_t b);
int64_t rt_bigint_div_into_loop(int64_t old, int64_t owned, int64_t init,
                                int64_t a, int64_t b);
int64_t rt_bigint_mul_div_into(int64_t old, int64_t a, int64_t b, int64_t d);
int64_t rt_bigint_mul_div_into_loop(int64_t old, int64_t owned, int64_t init,
                                    int64_t a, int64_t b, int64_t d);
int64_t rt_bigint_newton_into_loop(int64_t old, int64_t owned, int64_t init,
                                   int64_t temp, int64_t r, int64_t d);
int64_t rt_bigint_newton2_into_loop(int64_t old, int64_t owned, int64_t init,
                                    int64_t temp, int64_t r);
size_t rt_bi_div_short_core_limbs(const uint64_t *al, size_t an,
                                  const uint64_t *bl, size_t n, uint64_t *qd);
int64_t rt_bigfloat_add_into(int64_t old, int64_t a, int64_t b);
int64_t rt_bigfloat_sub_into(int64_t old, int64_t a, int64_t b);
int64_t rt_bigfloat_mul_into(int64_t old, int64_t a, int64_t b);
int64_t rt_bigfloat_div_into(int64_t old, int64_t a, int64_t b);
int64_t rt_bigfloat_sqrt_into(int64_t old, int64_t a);
int64_t rt_bigfloat_pow_int_into(int64_t old, int64_t a, int64_t exponent);
int64_t rt_bigfloat_pow_int_raw_into(int64_t old, int64_t a, int64_t exponent);
int64_t rt_bigfloat_add_into_loop(int64_t old, int64_t owned, int64_t init,
                                  int64_t a, int64_t b);
int64_t rt_bigfloat_sub_into_loop(int64_t old, int64_t owned, int64_t init,
                                  int64_t a, int64_t b);
int64_t rt_bigfloat_mul_into_loop(int64_t old, int64_t owned, int64_t init,
                                  int64_t a, int64_t b);
int64_t rt_bigfloat_div_into_loop(int64_t old, int64_t owned, int64_t init,
                                  int64_t a, int64_t b);
int64_t rt_bigfloat_sqrt_into_loop(int64_t old, int64_t owned, int64_t init,
                                   int64_t a);
int64_t rt_bigfloat_pow_int_into_loop(int64_t old, int64_t owned, int64_t init,
                                      int64_t a, int64_t exponent);
int64_t rt_bigfloat_pow_int_raw_into_loop(int64_t old, int64_t owned,
                                          int64_t init, int64_t a,
                                          int64_t exponent);
int64_t rt_free_temp_loop(int64_t old_v, int64_t init_v, int64_t next_v,
                           int64_t owned);
int64_t rt_ptr_add(int64_t ptr, int64_t offset);
int64_t rt_ptr_sub(int64_t ptr, int64_t offset);
int64_t rt_ptr_add_i64(int64_t ptr, int64_t offset);
int64_t rt_ptr_sub_i64(int64_t ptr, int64_t offset);
int64_t rt_pool_release(void);
int64_t rt_ptr_key(int64_t ptr);
int64_t rt_atomic_load64(int64_t addr, int64_t idx);
int64_t rt_atomic_store64(int64_t addr, int64_t idx, int64_t value);
int64_t rt_atomic_add64(int64_t addr, int64_t idx, int64_t delta);
int64_t rt_atomic_sub64(int64_t addr, int64_t idx, int64_t delta);
int64_t rt_atomic_exchange64(int64_t addr, int64_t idx, int64_t value);
int64_t rt_atomic_cas64(int64_t addr, int64_t idx, int64_t expected,
                        int64_t desired);
int64_t rt_drop_owned(int64_t ptr);
int64_t rt_drop_owned_slot(int64_t slot_ptr);
int64_t rt_runtime_cleanup(void);
void rt_async_cleanup(void);
int64_t rt_fix_fn_ptr(int64_t fn);
int64_t rt_fix_fn_ptr_with_hint(int64_t fn, uintptr_t code_hint);
void rt_closure_abi_forget(uintptr_t closure);
void rt_fc_closure_tables(void (*add)(uintptr_t, uintptr_t));
int64_t rt_mark_dynamic_callable(int64_t fn);
int64_t rt_mark_dynamic_bool_callable(int64_t fn);
int64_t rt_mark_dynamic_bool_callable_tagged_args(int64_t fn);
int64_t rt_mark_dynamic_callable_tagged_args(int64_t fn);
int64_t rt_mark_dynamic_callable_raw_result(int64_t fn);
int64_t rt_mark_dynamic_callable_tagged_args_raw_result(int64_t fn);
int64_t rt_mark_dynamic_callable_word_args(int64_t fn);
int64_t rt_mark_dynamic_callable_word_args_raw_result(int64_t fn);
int64_t rt_mark_dynamic_callable_f64_result(int64_t fn);
int64_t rt_mark_dynamic_callable_word_args_f64_result(int64_t fn);
int64_t rt_mark_dynamic_callable_tagged_args_f64_result(int64_t fn);
int64_t rt_mark_dynamic_callable_tagged_word_args_f64_result(int64_t fn);
int64_t rt_mark_dynamic_callable_arg_mask(int64_t fn, int64_t arg_mask);
uint64_t rt_dynamic_callable_abi_flags(int64_t fn);
bool rt_dynamic_callable_has_arg_mask(int64_t fn);
bool rt_dynamic_callable_uses_any_abi(int64_t fn);
int64_t rt_call_any_mixed(int64_t fn, int64_t argc, int64_t argv_ptr);
int64_t rt_call_any0(int64_t fn);
int64_t rt_mark_dynamic_callable_tagged_word_args(int64_t fn);
int64_t rt_mark_dynamic_callable_tagged_word_args_raw_result(int64_t fn);
int64_t rt_mark_dynamic_bool_callable_word_args(int64_t fn);
int64_t rt_mark_dynamic_bool_callable_tagged_word_args(int64_t fn);
int64_t rt_flt_box_val(int64_t bits);
double rt_flt_unbox_double(int64_t v);
int64_t rt_flt_box_double(double d);
int64_t rt_str_concat(int64_t a, int64_t b);
int64_t rt_str_builder_new(int64_t cap_v);
int64_t rt_str_builder_append(int64_t builder_v, int64_t value);
int64_t rt_str_builder_append_byte(int64_t builder_v, int64_t byte);
int64_t rt_str_builder_to_str(int64_t builder_v);
int64_t rt_str_builder_free(int64_t builder_v);
int64_t rt_dict_reserve(int64_t d, int64_t additional);

int64_t rt_has_tag(int64_t v, int64_t tag_v);
int64_t rt_raw_truthy(int64_t v);
int64_t rt_store_item_fast(int64_t lst, int64_t i_v, int64_t val);
int64_t rt_store_item_fast_raw(int64_t lst, int64_t i, int64_t value);

int64_t rt_eq(int64_t a, int64_t b);
int64_t rt_trace_last_file(void);
int64_t rt_trace_last_line(void);
int64_t rt_trace_last_col(void);
int64_t rt_trace_last_func(void);
void rt_trace_refresh_env(void);
void print_trace_entry(int64_t file, int64_t line, int64_t col, int64_t func,
                       const char *prefix);

static inline size_t rt_get_heap_size_known(int64_t v) {
  int64_t raw = *(int64_t *)((char *)(uintptr_t)v - 24);
  if (raw & 1)
    raw >>= 1;
  return (size_t)raw;
}

static inline size_t rt_get_heap_size(int64_t v) {
  if (!is_heap_ptr(v))
    return (size_t)-1;
  return rt_get_heap_size_known(v);
}

static inline bool rt_heap_size_fast(int64_t v, size_t *out_size) {
  if (!out_size)
    return false;
  if (!is_heap_ptr(v))
    return false;
  *out_size = rt_get_heap_size_known(v);
  return true;
}

static inline int rt_check_oob(const char *op, int64_t addr, int64_t idx,
                               size_t access_sz) {
  (void)op;
  if ((intptr_t)idx < 0)
    return 0;
  size_t hsz = rt_get_heap_size(addr);
  if (hsz == (size_t)-1)
    return 1;
  if ((size_t)idx + access_sz > hsz)
    return 0;
  return 1;
}

int64_t rt_alloc_string(const char *s);
int64_t rt_alloc_string_len(const char *s, size_t len);
int64_t rt_alloc_small_string_len(const char *s, size_t len);
int64_t rt_alloc_string_len_ptr(const char *a, size_t a_len, const char *b,
                                size_t b_len);

/* Small-string optimization threshold and short-string interning. */
#define RT_SSO_MAX 23
/*
 * Concatenation results longer than RT_SSO_MAX get this many extra payload
 * bytes. No other string allocator over-allocates by that much (they round
 * len + 1 up to 16), so `body >= len + 1 + RT_STR_OWNED_SLACK` marks a string
 * made by concatenation: never interned, never a literal. rt_free_long_str
 * frees only marked strings.
 */
#define RT_STR_OWNED_SLACK 16
#define RT_INTERN_MAX_LEN 64
int64_t rt_str_intern_lookup(const char *s, size_t len);
/* Changes whenever a string that a literal cache may hold leaves an intern
 * table (freed or cleared), so those caches can tell that their entries may
 * be stale. A cache marks the strings it holds in g_rt_literal_str_bits. */
extern _Atomic uint64_t g_rt_str_forget_gen;
extern _Atomic uint64_t g_rt_literal_str_bits[1024];
static inline unsigned rt_literal_str_bit(int64_t str) {
  return (unsigned)(((uint64_t)str * UINT64_C(0x9E3779B97F4A7C15)) >> 48);
}
void rt_str_intern_insert(const char *s, size_t len, int64_t str);
size_t rt_utf8_valid_width(const unsigned char *s, size_t remaining);
void rt_str_intern_clear(void);
int64_t rt_str_hash(int64_t v);

int64_t rt_panic(int64_t msg_ptr);
/* Normalized failure (C5): kind strings from lib/error.ny (e.g.
 * "err.index"). Panic message becomes "<kind>: <message>" on every route. */
int64_t rt_fail(int64_t kind_ptr, int64_t msg_ptr);
int64_t rt_division_by_zero(void);
int64_t rt_modulo_by_zero(void);
int64_t rt_runtime_tag(int64_t name);
int64_t rt_init_str(int64_t p, int64_t n);
int64_t rt_init_str_raw(int64_t p, int64_t n);
int64_t rt_bytes_new(int64_t n);
int64_t rt_kwarg_new(int64_t key, int64_t value);
int64_t rt_range_new(int64_t start, int64_t stop, int64_t step);
int64_t rt_range_new_raw(int64_t start, int64_t stop, int64_t step);
int64_t rt_range_len_raw(int64_t range);
int64_t rt_range_values_raw(int64_t range);
int64_t rt_list_as_tuple(int64_t lst);
int64_t rt_varargs_new(int64_t capacity);
int64_t rt_list_new_raw(int64_t capacity);
int64_t rt_list_new_sized(int64_t n);
int64_t rt_list_new_sized_uninit(int64_t n);
int64_t rt_list_new_i64_range(int64_t n);
int64_t rt_list_reserve(int64_t lst, int64_t cap);
int64_t rt_list_sum_int_range(int64_t lst, int64_t start, int64_t stop);
int64_t rt_list_len(int64_t lst);
int64_t rt_list_set_len(int64_t lst, int64_t n);
int64_t rt_list_set_len_raw(int64_t lst, int64_t n);
int64_t rt_load_item(int64_t lst, int64_t i);
int64_t rt_load_item_fast(int64_t lst, int64_t i);
int64_t rt_load_item_any(int64_t lst, int64_t i);
int64_t rt_flt_unbox_val(int64_t v);
int64_t rt_complex_new_bits(int64_t re_bits, int64_t im_bits);
int64_t rt_complex_re_bits(int64_t z);
int64_t rt_complex_im_bits(int64_t z);
int64_t rt_complex_add(int64_t a, int64_t b);
int64_t rt_complex_sub(int64_t a, int64_t b);
int64_t rt_complex_div(int64_t a, int64_t b);
int64_t rt_complex_conj(int64_t z);
int64_t rt_complex_abs2(int64_t z);
int64_t rt_complex_real(int64_t z);
int64_t rt_complex_imag(int64_t z);
int64_t rt_complex_add(int64_t a, int64_t b);
int64_t rt_complex_sub(int64_t a, int64_t b);
int64_t rt_complex_mul(int64_t a, int64_t b);
int64_t rt_complex_div(int64_t a, int64_t b);
int64_t rt_complex_conj(int64_t z);
int64_t rt_complex_abs2(int64_t z);
int64_t rt_complex_eq(int64_t a, int64_t b);
double rt_complex_re_f64(int64_t z);
double rt_complex_im_f64(int64_t z);
void rt_flt_free(int64_t v);
int64_t rt_index_read_probe_enabled(void);
int64_t rt_index_read_probe(int64_t tag, int64_t idx, int64_t path);
int64_t rt_simmd_i32_sqlscan_sum_raw(int64_t region_raw, int64_t tier_raw,
                                     int64_t amount_raw, int64_t flags_raw,
                                     int64_t n_raw, int64_t rounds_raw);
int64_t rt_simmd_byte_class_reduce_raw(int64_t ptr_raw, int64_t len_raw,
                                       int64_t rounds_raw, int64_t class_lo_raw,
                                       int64_t class_hi_raw, int64_t hit_raw,
                                       int64_t miss_raw);

int64_t rt_bigint_to_str(int64_t a);
int64_t rt_bigfloat_to_str(int64_t a);
int64_t rt_to_str(int64_t value);
int64_t rt_bigint_add(int64_t a, int64_t b);
int64_t rt_is_bigint_raw(int64_t value);
int64_t rt_bigint_from_i64_raw(int64_t v);
int64_t rt_bigint_from_int(int64_t value);
int64_t rt_box_i64(int64_t raw);
int64_t rt_bigint_from_literal(int64_t s);
int64_t rt_bigint_to_i64_raw(int64_t a);
bool rt_bigint_to_i64_checked(int64_t value, int64_t *out);
int64_t rt_bigint_to_int(int64_t a);
int64_t rt_long(int64_t value);
int64_t rt_bigint_cmp_raw(int64_t a, int64_t b);
int64_t rt_bigint_bitlen_raw(int64_t a);
int64_t rt_native_has_tag(int64_t value, int64_t tag);
/* Canonical dynamic-value predicates.  The rt_native_* spellings below are
 * ABI compatibility exports for older generated modules only. */
int64_t rt_value_tag(int64_t value);
int64_t rt_ticks_ns(void);
int64_t rt_time_seconds(void);
int64_t rt_time_milliseconds(void);
int64_t rt_monotonic_ns_raw(void);
int64_t rt_is_str(int64_t value);
int64_t rt_is_bool_obj(int64_t value);
int64_t rt_async_is_handle(int64_t value);
extern int g_rt_async_active;
RT_ALWAYS_INLINE int rt_async_is_handle_fast(int64_t value) {
  return g_rt_async_active ? rt_async_is_handle(value) : 0;
}
int64_t rt_close_raw(int64_t fd);
int64_t rt_open_raw(int64_t path, int64_t flags, int64_t mode);
int64_t rt_read_fd_raw(int64_t fd, int64_t buf, int64_t len);
int64_t rt_read_off_raw(int64_t fd, int64_t buf, int64_t len, int64_t off);
int64_t rt_rename_raw(int64_t old_path, int64_t new_path);
int64_t rt_tag_or_raw_int(int64_t value);
int64_t rt_tag(int64_t value);
int64_t rt_raw_word_tag(int64_t value);
int64_t rt_result_unwrap_raw(int64_t value);
int64_t rt_result_unwrap_or_any(int64_t value, int64_t fallback);
int64_t rt_result_unwrap_or_raw(int64_t value, int64_t fallback);
int64_t rt_native_is_str(int64_t value);
int64_t rt_native_is_dict(int64_t value);
int64_t rt_native_is_int(int64_t value);
int64_t rt_bigfloat_from_value_raw(int64_t v, int64_t precision);
int64_t rt_bigfloat_from_f64_bits(int64_t bits, int64_t precision);
int64_t rt_bigfloat_from_f64(double value, int64_t precision);
double rt_bigfloat_to_f64_raw(int64_t a);
int64_t rt_bigfloat_cmp_raw(int64_t a, int64_t b);
int64_t rt_bigfloat_precision_raw(int64_t a);
int64_t rt_bigfloat_pow_int_raw(int64_t a, int64_t exponent);
int64_t rt_bigfloat_zero(int64_t precision_v);
int64_t rt_bigfloat_one(int64_t precision_v);
int64_t rt_bigfloat_add(int64_t av, int64_t bv);
int64_t rt_bigfloat_sub(int64_t av, int64_t bv);
int64_t rt_bigfloat_mul(int64_t av, int64_t bv);
int64_t rt_bigfloat_div(int64_t av, int64_t bv);
int64_t rt_bigfloat_neg(int64_t av);
int64_t rt_bigfloat_abs(int64_t av);
int64_t rt_bigfloat_sqrt(int64_t av);
int64_t rt_bigfloat_is(int64_t v);
int64_t rt_f64_to_i64(double v);
int64_t rt_f64_bits(double v);
double rt_f64_from_bits(int64_t bits);
int64_t rt_type_name(int64_t value);
int64_t rt_type_name_tagged(int64_t value, int64_t tag);
double rt_sin_f64(double value);
double rt_exp_f64(double value);
double rt_log_f64(double value);
double rt_cos_f64(double value);
double rt_f64_round(double value);
double rt_f64_pow(double base, double exponent);
double rt_f64_floor(double value);
double rt_f64_ceil(double value);
void rt_bounds_check(uint64_t offset, uint64_t len);
int64_t rt_byte_index_checked(int64_t index, int64_t length);
void rt_bounds_trap(void);
void rt_trap(void);
int64_t rt_print_i64_raw(int64_t v);
int64_t rt_print_f64_raw(double d);
/* Raw typed-buffer allocator used by the LLVM-free NYIR lowering. */
enum {
  RT_CALLBACK_RESULT_RAW_I64 = 0,
  RT_CALLBACK_RESULT_TAGGED = 1,
  RT_CALLBACK_RESULT_BOOL = 2,
};
int64_t rt_thread_spawn_raw(int64_t fn, int64_t arg);
int64_t rt_thread_spawn_call(int64_t fn, int64_t args);
int64_t rt_thread_launch_call(int64_t fn, int64_t args);
int64_t rt_thread_spawn_call_argv(int64_t fn, int64_t argc, int64_t argv_ptr);
int64_t rt_thread_launch_call_argv(int64_t fn, int64_t argc, int64_t argv_ptr);
int64_t rt_thread_spawn_call_abi(int64_t fn, int64_t argc, int64_t argv_ptr,
                                 int64_t raw_fn, int64_t tagged_result);
int64_t rt_thread_launch_call_abi(int64_t fn, int64_t argc, int64_t argv_ptr,
                                  int64_t raw_fn, int64_t tagged_result);
int64_t rt_async_task_new(int64_t fn, int64_t argc, int64_t argv_ptr);
int64_t rt_async_task_new_abi(int64_t fn, int64_t argc, int64_t argv_ptr,
                              int64_t raw_fn, int64_t tagged_result);
int64_t rt_zalloc_raw(int64_t size);
int64_t rt_zfree_raw(int64_t ptr);
int64_t rt_malloc_raw_i64(int64_t size);
int64_t rt_calloc_raw_i64(int64_t size);
int64_t rt_calloc_raw(int64_t size);
/* Raw native replacement for core.term.get_terminal_size(). */
int64_t rt_terminal_size_raw(void);
int64_t rt_tty_isatty_raw(int64_t fd);
int64_t rt_tty_pending_raw(void);
int64_t rt_tty_raw_raw(int64_t enable);
int64_t rt_color_raw(int64_t text, int64_t color);
int64_t rt_bytes_get_raw(int64_t buffer, int64_t index, int64_t fallback);
int64_t rt_bytes_set_raw(int64_t buffer, int64_t index, int64_t value);
int64_t rt_bytes_new_raw(int64_t length);
int64_t rt_realloc_raw(int64_t p, int64_t n);
int64_t rt_args_raw(void);
int64_t rt_canvas(int64_t width, int64_t height);
int64_t rt_canvas_clear(int64_t canvas);
int64_t rt_canvas_free(int64_t canvas);
int64_t rt_canvas_set(int64_t canvas, int64_t x, int64_t y, int64_t ch,
                      int64_t color, int64_t bold);
int64_t rt_canvas_print(int64_t canvas, int64_t x, int64_t y, int64_t text,
                        int64_t color, int64_t bold);
int64_t rt_canvas_refresh(int64_t canvas);
int64_t rt_sound_init(int64_t force_async);
int64_t rt_sound_shutdown(void);
int64_t rt_poll_key(void);
int64_t rt_file_exists(int64_t path);
const char *rt_os_path_text(int64_t path);
void rt_hot_child_guard(void);
int64_t rt_file_exists_raw(int64_t path);
int64_t rt_sound_backend_name(void);
int64_t rt_sound_web_play(int64_t path);
int64_t rt_web_fetch(int64_t url);
int64_t rt_web_present_rgba(int64_t pixels, int64_t width, int64_t height);
int64_t rt_web_test_report_touch(int64_t count, int64_t x, int64_t y);
int64_t rt_web_test_report_gamepad(int64_t count, int64_t button_a,
                                   int64_t left_x);
double rt_sqrt_f64(double value);
double rt_load32_f64(int64_t addr, int64_t idx);
int64_t rt_store32_f64(int64_t addr, int64_t idx, double value);
int64_t rt_simmd_rotl32_i64(int64_t v, int64_t k_v);
int64_t rt_simmd_rotr32_i64(int64_t v, int64_t k_v);
int64_t rt_simmd_rotl64_i64(int64_t v, int64_t k_v);
int64_t rt_simmd_rotr64_i64(int64_t v, int64_t k_v);
int64_t rt_simmd_popcnt64_i64(int64_t v);
int64_t rt_simmd_ctz64_i64(int64_t v);
int64_t rt_simmd_clz64_i64(int64_t v);
int64_t rt_simmd_bswap64_i64(int64_t v);
int64_t rt_simmd_popcnt32_i64(int64_t v);
int64_t rt_simmd_ctz32_i64(int64_t v);
int64_t rt_simmd_clz32_i64(int64_t v);
int64_t rt_simmd_bswap32_i64(int64_t v);
int64_t rt_tbuf_new_raw(int64_t count, int64_t elem_size);
int64_t rt_tbuf_new_typed_raw(int64_t count, int64_t elem_size);
int64_t rt_tbuf_concat_raw(int64_t left, int64_t right);
int64_t rt_tbuf_slice(int64_t buffer, int64_t start, int64_t stop);
int64_t rt_any_eq(int64_t left, int64_t right);
int64_t rt_dict_new_raw(int64_t capacity);
int64_t rt_dict_new_internal_raw(int64_t capacity);
int64_t rt_dict_word_frequency_raw(int64_t string);
int64_t rt_set_new(int64_t capacity);
int64_t rt_set_from_sequence(int64_t sequence);
int64_t rt_set_key_from_any(int64_t key);
int64_t rt_set_contains_raw(int64_t container, int64_t key);
int64_t rt_contains_tagged_key(int64_t container, int64_t key);
int64_t rt_contains_raw_int_key(int64_t container, int64_t key);
int64_t rt_free_local(int64_t value);
int64_t rt_free_local_str(int64_t value);
int64_t rt_free_local_managed(int64_t ptr);
int64_t rt_free_local_if_ne(int64_t value, int64_t keep);
int64_t rt_free_long_str(int64_t ptr);
int64_t rt_free_private_small_str(int64_t v);
int64_t rt_alloc_small_string_private(const char *s, size_t len);
int64_t rt_alloc_concat_result(const char *s, size_t len);
void rt_fc_site_note_free(uintptr_t key);
int64_t rt_set_add_raw(int64_t set, int64_t key);
int64_t rt_set_remove(int64_t set, int64_t key);
int64_t rt_set_remove_raw(int64_t set, int64_t key);
int64_t rt_dict_get_raw(int64_t dict, int64_t key, int64_t fallback);
int64_t rt_dict_get_i64_raw(int64_t dict, int64_t key, int64_t fallback);
int64_t rt_dict_set_raw(int64_t dict, int64_t key, int64_t value);
int64_t rt_dict_set_i64_raw(int64_t dict, int64_t key, int64_t value);
int64_t rt_native_dict_set_raw_i64(int64_t dict, int64_t key, int64_t key_len,
                                   int64_t key_tag, int64_t value,
                                   int64_t value_len, int64_t value_tag);
int64_t rt_native_dict_set_native_i64(int64_t dict, int64_t key, int64_t value);
int64_t rt_native_dict_set_fast_i64(int64_t dict, int64_t key, int64_t key_len,
                                    int64_t key_tag, int64_t value,
                                    int64_t value_len, int64_t value_tag);
int64_t rt_native_dict_set_nir_i64(int64_t dict, int64_t key, int64_t value);
int64_t rt_native_dict_set_nir_i64_raw_int(int64_t dict, int64_t key,
                                           int64_t value);
int64_t rt_native_dict_set_nir_i64_raw_int_key(int64_t dict, int64_t key,
                                               int64_t value);
int64_t rt_dict_get_str_raw(int64_t dict, int64_t key, int64_t fallback);
int64_t rt_dict_get_i64_str_raw(int64_t dict, int64_t key, int64_t fallback);
int64_t rt_dict_set_i64_str_raw(int64_t dict, int64_t key, int64_t value);
int64_t rt_value_get_tagged(int64_t value, int64_t key, int64_t fallback);
double rt_value_get_f64(int64_t value, int64_t key, int64_t fallback);
double rt_tbuf_index_any_f64(int64_t buffer, int64_t index);
/* Dynamic container lookup with an explicitly raw (unboxed) integer index. */
int64_t rt_value_get_index_raw(int64_t value, int64_t index, int64_t fallback);
/* Strict source-level indexing for dynamically typed containers. */
int64_t rt_value_index_read_raw(int64_t value, int64_t index, int64_t fallback);
int64_t rt_value_index_read_tagged(int64_t value, int64_t key,
                                   int64_t fallback);
int64_t rt_value_set_tagged(int64_t value, int64_t key, int64_t item);
int64_t rt_call_any1(int64_t fn, int64_t value);
int64_t rt_call_any2(int64_t fn, int64_t left, int64_t right);
int64_t rt_call_any3(int64_t fn, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call_any4(int64_t fn, int64_t a0, int64_t a1, int64_t a2,
                     int64_t a3);
int64_t rt_call_any5(int64_t fn, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                     int64_t a4);
int64_t rt_call_any6(int64_t fn, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                     int64_t a4, int64_t a5);
int64_t rt_call_any7(int64_t fn, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                     int64_t a4, int64_t a5, int64_t a6);
int64_t rt_call_any8(int64_t fn, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                     int64_t a4, int64_t a5, int64_t a6, int64_t a7);
int64_t rt_call_any9(int64_t fn, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                     int64_t a4, int64_t a5, int64_t a6, int64_t a7,
                     int64_t a8);
int64_t rt_call_any10(int64_t fn, int64_t a0, int64_t a1, int64_t a2,
                      int64_t a3, int64_t a4, int64_t a5, int64_t a6,
                      int64_t a7, int64_t a8, int64_t a9);
int64_t rt_call_any11(int64_t fn, int64_t a0, int64_t a1, int64_t a2,
                      int64_t a3, int64_t a4, int64_t a5, int64_t a6,
                      int64_t a7, int64_t a8, int64_t a9, int64_t a10);
int64_t rt_call_any12(int64_t fn, int64_t a0, int64_t a1, int64_t a2,
                      int64_t a3, int64_t a4, int64_t a5, int64_t a6,
                      int64_t a7, int64_t a8, int64_t a9, int64_t a10,
                      int64_t a11);
int64_t rt_call_any13(int64_t fn, int64_t a0, int64_t a1, int64_t a2,
                      int64_t a3, int64_t a4, int64_t a5, int64_t a6,
                      int64_t a7, int64_t a8, int64_t a9, int64_t a10,
                      int64_t a11, int64_t a12);
int64_t rt_call_any14(int64_t fn, int64_t a0, int64_t a1, int64_t a2,
                      int64_t a3, int64_t a4, int64_t a5, int64_t a6,
                      int64_t a7, int64_t a8, int64_t a9, int64_t a10,
                      int64_t a11, int64_t a12, int64_t a13);
int64_t rt_call_any15(int64_t fn, int64_t a0, int64_t a1, int64_t a2,
                      int64_t a3, int64_t a4, int64_t a5, int64_t a6,
                      int64_t a7, int64_t a8, int64_t a9, int64_t a10,
                      int64_t a11, int64_t a12, int64_t a13, int64_t a14);
int64_t rt_dynamic_callback_normalize_arg(int64_t value, bool raw_scalars);
int64_t rt_dynamic_callback_normalize_result(int64_t value, bool returns_bool,
                                             bool raw_scalars, bool raw_result);
int64_t rt_native_dict_set_str_compact(int64_t dict, int64_t key,
                                       int64_t value);
int64_t rt_dict_set_str_raw(int64_t dict, int64_t key, int64_t value);
int64_t rt_dict_has_str_raw(int64_t dict, int64_t key);
int64_t rt_dict_delete_str_raw(int64_t dict, int64_t key);
int64_t rt_dict_merge_raw(int64_t dict, int64_t other);
int64_t rt_dict_clone_raw(int64_t dict);
int64_t rt_dict_clear_raw(int64_t dict);
int64_t rt_dict_has_raw(int64_t dict, int64_t key);
int64_t rt_dict_len_raw(int64_t dict);
int64_t rt_set_len_raw(int64_t set);
int64_t rt_dict_delete_raw(int64_t dict, int64_t key);
int64_t rt_any_collection_remove_raw(int64_t value, int64_t key);
int64_t rt_assert_cstr(int64_t condition, int64_t message_ptr);
int64_t rt_print_cstr(int64_t p);
int64_t rt_print_i64_raw(int64_t val);
int64_t rt_print_f64_raw(double d);
int64_t rt_print_str_raw(int64_t v);
int64_t rt_print_value(int64_t v);
int64_t rt_print_int(int64_t v);
int64_t rt_print_newline(void);
int64_t rt_dict_keys_raw(int64_t dict);
int64_t rt_dict_values_raw(int64_t dict);
int64_t rt_dict_items_raw(int64_t dict);
int64_t rt_runtime_tag_raw_value(int64_t name);
int64_t rt_tbuf_append_raw(int64_t buffer, int64_t value, int64_t is_string);
int64_t rt_tbuf_append_tagged(int64_t buffer, int64_t value, int64_t is_string);
int64_t rt_tbuf_set_tagged(int64_t buffer, int64_t index, int64_t value);
int64_t rt_tbuf_set_i64_raw(int64_t buffer, int64_t index, int64_t value);
int64_t rt_tbuf_set_f64_bits(int64_t buffer, int64_t index, int64_t bits);
int64_t rt_tbuf_to_cstr(int64_t buffer);
int64_t rt_native_dict_to_cstr(int64_t value);
int64_t rt_shl_raw(int64_t a, int64_t b);
int64_t rt_bshr_raw(int64_t a, int64_t b);
int64_t rt_shr_raw(int64_t a, int64_t b);
int64_t rt_trace_func_raw(int64_t name);
int64_t rt_trace_loc_raw(int64_t file, int64_t line, int64_t col);
int64_t rt_trace_enter_raw(int64_t func, int64_t file, int64_t line);
int64_t rt_trace_arg_tagged(int64_t value);
int64_t rt_trace_arg_i64(int64_t value);
int64_t rt_trace_arg_f64_bits(int64_t bits);
int64_t rt_trace_arg_f64(double value);
int64_t rt_trace_count(int64_t func);
int64_t rt_trace_count_raw(int64_t func);
int64_t rt_trace_inclusive_ns(int64_t func);
int64_t rt_trace_inclusive_ns_raw(int64_t func);
int64_t rt_trace_exclusive_ns(int64_t func);
int64_t rt_trace_exclusive_ns_raw(int64_t func);
int64_t rt_trace_cpu_ns_raw(int64_t func);
int64_t rt_trace_exclusive_cpu_ns_raw(int64_t func);
int64_t rt_trace_sampled_rss_delta_raw(int64_t func);
int64_t rt_trace_sampled_rss_peak_raw(int64_t func);
int64_t rt_trace_allocations(int64_t func);
int64_t rt_trace_allocations_raw(int64_t func);
void rt_trace_profile_write(FILE *out);
int64_t rt_runtime_alloc_count(void);
int64_t rt_runtime_alloc_count_raw(void);
int64_t rt_runtime_realloc_count(void);
int64_t rt_runtime_realloc_count_raw(void);
int64_t rt_request_native_oracle(void);
int64_t rt_request_native_oracle_raw(void);
int64_t rt_request_tv_checks(int64_t trials);
int64_t rt_request_tv_checks_raw(int64_t trials);
int64_t rt_trace_reset(void);
int64_t rt_trace_reset_raw(void);
int64_t rt_print_flush_raw(void);
int64_t rt_write_buffered_raw(int64_t fd, int64_t buf, int64_t len);
int64_t rt_syscall_raw(int64_t n, int64_t a, int64_t b, int64_t c, int64_t d,
                       int64_t e, int64_t f);
int64_t rt_trace_ret_void_raw(void);
int64_t rt_trace_ret_i64_raw(int64_t value);
int64_t rt_trace_ret_u64_raw(int64_t value);
int64_t rt_trace_exit_raw(void);
int64_t rt_trace_dump_raw(int64_t count);
int64_t rt_tbuf_append_i64_raw(int64_t buffer, int64_t value);
int64_t rt_tbuf_repeat(int64_t buffer, int64_t repeat_count);
int64_t rt_tbuf_extend(int64_t buffer, int64_t other);
int64_t rt_tbuf_len_raw(int64_t buffer);
int64_t rt_tbuf_is_raw(int64_t buffer);
int64_t rt_handle_valid(int64_t handle);
int64_t rt_tbuf_reserve(int64_t buffer, int64_t capacity);
int64_t rt_tbuf_clear_raw(int64_t buffer);
int64_t rt_clear_raw(int64_t value);
int64_t rt_tbuf_eq_raw(int64_t left, int64_t right);
int64_t rt_tbuf_clone_raw(int64_t buffer);
int64_t rt_clone_raw(int64_t value);
int64_t rt_tbuf_swap(int64_t buffer, int64_t left, int64_t right);
int64_t rt_tbuf_get(int64_t buffer, int64_t index, int64_t fallback);
int64_t rt_tbuf_get_any(int64_t buffer, int64_t index, int64_t fallback);
int64_t rt_tbuf_dyn_elem(int64_t buffer, int64_t index, int64_t want_dynamic);
int64_t rt_tbuf_tag(int64_t buffer, int64_t index);
int64_t rt_tbuf_contains(int64_t buffer, int64_t item, int64_t is_string);
int64_t rt_contains_raw(int64_t container, int64_t item);
double rt_value_to_f64(int64_t value, int64_t tag);
int64_t rt_tbuf_pop_raw(int64_t buffer);
int64_t rt_load8_raw(int64_t addr, int64_t idx);
int64_t rt_str_byte(int64_t value, int64_t index);
int64_t rt_str_repeat(int64_t value, int64_t count);
int64_t rt_str_repeat_raw(int64_t value, int64_t count);
int64_t rt_str_chr(int64_t code);
int64_t rt_str_chr_raw(int64_t code);
int64_t rt_safe_heap_arm(void);
int64_t rt_safe_heap_byte_addr(int64_t base, int64_t offset);
int64_t rt_user_alloc_hook(int64_t size);
bool rt_user_alloc_injected_failure(void);
int64_t rt_store8_raw(int64_t addr, int64_t idx, int64_t value);
int64_t rt_cstr_len(int64_t value);
int64_t rt_len(int64_t value);
int64_t rt_len_strict(int64_t value);
int64_t rt_sequence_len_raw(int64_t value);
int64_t rt_sequence_len_safe(int64_t value);
int64_t rt_cstr_builder_new(int64_t initial);
int64_t rt_cstr_builder_append(int64_t builder, int64_t suffix);
int64_t rt_cstr_builder_append_known(int64_t builder, int64_t suffix,
                                     int64_t suffix_len);
int64_t rt_cstr_builder_repeat_known(int64_t builder, int64_t suffix,
                                     int64_t suffix_len, int64_t count);
void rt_str_repeat_copy(char *destination, const char *bytes, size_t source_len,
                        size_t total_len);
int64_t rt_cstr_builder_finalize(int64_t builder);
int64_t rt_cstr_replace(int64_t s, int64_t old_s, int64_t new_s);
int64_t rt_i64_min(int64_t a, int64_t b);
int64_t rt_i64_max(int64_t a, int64_t b);
int64_t rt_ubsan_add_i64(int64_t a, int64_t b);
int64_t rt_ubsan_sub_i64(int64_t a, int64_t b);
int64_t rt_ubsan_mul_i64(int64_t a, int64_t b);
int64_t rt_ubsan_div_i64(int64_t a, int64_t b);
int64_t rt_ubsan_mod_i64(int64_t a, int64_t b);
void rt_ubsan_check_address(int64_t address, int64_t store);
double rt_f64_min(double a, double b);
double rt_f64_max(double a, double b);
int64_t rt_bool_to_cstr(int64_t value);
int64_t rt_bool_not(int64_t value);
int64_t rt_i64_to_cstr_raw(int64_t v);
int64_t rt_f64_to_cstr_raw(double v);
int64_t rt_f64_to_json_str(int64_t v);
double rt_any_to_f64(int64_t v);
double rt_fmod_f64(double a, double b);
int64_t rt_contains_raw(int64_t collection, int64_t key);
int64_t rt_cstr_eq(int64_t a_ptr, int64_t b_ptr);
int64_t rt_cstr_cmp(int64_t a_ptr, int64_t b_ptr);
int64_t rt_cstr_concat(int64_t a_ptr, int64_t b_ptr);
int64_t rt_cstr_repeat(int64_t str_ptr, int64_t count);
int64_t rt_cstr_slice(int64_t str_ptr, int64_t start, int64_t stop);
int64_t rt_cstr_reverse(int64_t str_ptr);
int64_t rt_any_to_cstr(int64_t v);
int64_t rt_bigint_to_cstr_raw(int64_t v);
int64_t rt_any_add(int64_t left, int64_t right);
int64_t rt_raw_add(int64_t left, int64_t right);
int64_t rt_any_to_i64(int64_t value);
int64_t rt_int_value(int64_t value);
int64_t rt_bigint_neg_raw(int64_t value);
int64_t rt_tbuf_index_read_raw(int64_t buffer, int64_t index);
int64_t rt_tbuf_direct_elem8_ptr_raw(int64_t buffer);
double rt_tbuf_index_f64(int64_t buffer, int64_t index);
int64_t rt_long_list_raw(int64_t data, int64_t count);
int64_t rt_tbuf_index_any(int64_t buffer, int64_t index);
int64_t rt_tbuf_index_any_raw(int64_t buffer, int64_t index);
int64_t rt_index_key_error(void);
int64_t rt_bytes_index_read_raw(int64_t buffer, int64_t index);
int64_t rt_range_index_read_raw(int64_t range, int64_t index);
int64_t rt_cstr_index_read_raw(int64_t str_v, int64_t idx_v);
int64_t rt_value_is_ptr(int64_t v);
int64_t rt_native_is_ptr(int64_t v); /* compatibility alias */
double rt_vec_dot_raw(int64_t left, int64_t right);
int64_t rt_vec_add_raw(int64_t left, int64_t right);
int64_t rt_vec_sub_raw(int64_t left, int64_t right);
int64_t rt_vec_div_component_raw(int64_t left, int64_t right);
int64_t rt_vec_mul_scalar_raw(int64_t v, double s);
int64_t rt_vec_div_scalar_raw(int64_t v, double s);
int64_t rt_vec_mark(int64_t value, int64_t dimension);
int64_t rt_vec_mark_raw(int64_t value, int64_t dimension);
int64_t rt_sub(int64_t a, int64_t b);
int64_t rt_any_sub(int64_t left, int64_t right);
int64_t rt_any_mul(int64_t left, int64_t right);
int64_t rt_any_div(int64_t left, int64_t right);
int64_t rt_any_mod(int64_t left, int64_t right);
int64_t rt_any_lt(int64_t left, int64_t right);
int64_t rt_any_le(int64_t left, int64_t right);
int64_t rt_any_min(int64_t left, int64_t right);
int64_t rt_any_max(int64_t left, int64_t right);

/* GC and FFI gates. */
#include "code/backend/runtime/ffigates.h"
#include "code/backend/runtime/gc.h"

static inline size_t rt_gc_size_arg(int64_t size) {
  int64_t n = is_int(size) ? (size >> 1) : size;
  return n > 0 ? (size_t)n : 0u;
}

static inline int64_t rt_gc_alloc(int64_t size) {
  return nyGcAlloc(rt_gc_size_arg(size));
}

static inline int64_t rt_gc_alloc_fast(int64_t size) {
  return nyGcAllocFast(rt_gc_size_arg(size));
}

static inline int64_t rt_gc_alloc_slow(int64_t size) {
  return nyGcAllocSlow(rt_gc_size_arg(size));
}

static inline void rt_gc_collect(void) { nyGcCollect(); }

static inline void rt_gc_trigger_minor(void) { nyGcTriggerMinor(); }

static inline void rt_gc_trigger_major(void) { nyGcTriggerMajor(); }

static inline void rt_gc_write_barrier(int64_t *slot, int64_t value) {
  nyGcWriteBarrier(slot, value);
}

static inline int64_t rt_ffi_call(void *fn, int64_t *args, size_t argc) {
  return nyFfiCallGeneric(fn, args, argc);
}

static inline int64_t rt_ffi_call_fast_i_i(int64_t fn, int64_t a0) {
  return nyFfiFastII(fn, a0);
}

static inline int64_t rt_ffi_call_fast_i_ii(int64_t fn, int64_t a0,
                                            int64_t a1) {
  return nyFfiFastIIi(fn, a0, a1);
}

static inline int64_t rt_ffi_call_fast_i_iii(int64_t fn, int64_t a0, int64_t a1,
                                             int64_t a2) {
  return nyFfiFastIIii(fn, a0, a1, a2);
}

static inline int64_t rt_ffi_call_fast_i_pi(int64_t fn, int64_t ptr,
                                            int64_t idx) {
  return nyFfiFastPII(fn, ptr, idx);
}

/* FFI call dispatch forward declarations */
typedef enum {
  RT_FFI_CALLBACK_REPR_UNSPECIFIED,
  RT_FFI_CALLBACK_REPR_RAW_I64,
  RT_FFI_CALLBACK_REPR_RAW_POINTER,
  RT_FFI_CALLBACK_REPR_I32,
  RT_FFI_CALLBACK_REPR_U32,
  RT_FFI_CALLBACK_REPR_U64,
  RT_FFI_CALLBACK_REPR_F32,
  RT_FFI_CALLBACK_REPR_VOID,
  /* Dynamic scalar/managed-handle word normalized by the generic FFI bridge. */
  RT_FFI_CALLBACK_REPR_DYNAMIC_WORD,
} rt_ffi_callback_repr_t;

typedef enum {
  RT_FFI_CALLBACK_OWNERSHIP_UNSPECIFIED,
  RT_FFI_CALLBACK_OWNERSHIP_NONE,
  RT_FFI_CALLBACK_OWNERSHIP_BORROWED,
  /* The runtime returns the pointer unchanged; the caller defines its life. */
  RT_FFI_CALLBACK_OWNERSHIP_CALLER_DEFINED,
} rt_ffi_callback_ownership_t;

typedef struct {
  const char *symbol;
  uint8_t source_arity;
  uint8_t callable_repr;
  uint8_t arg_repr[15];
  uint8_t arg_ownership[15];
  uint8_t result_repr;
  uint8_t callable_ownership;
  uint8_t result_ownership;
} rt_ffi_callback_abi_decl_t;

const rt_ffi_callback_abi_decl_t *rt_ffi_callback_abi_decl(const char *symbol);

int64_t rt_call0(int64_t f);
int64_t rt_ffi_untag_ptr(int64_t v);
int64_t rt_ffi_call0(int64_t f);
int64_t rt_call0_ptr(int64_t f);
int64_t rt_call0_i32(int64_t f);
int64_t rt_call0_void(int64_t f);
int64_t rt_call1(int64_t f, int64_t a0);
int64_t rt_ffi_call1(int64_t f, int64_t a0);
int64_t rt_call1_f32_void(int64_t f, int64_t a0);
int64_t rt_call1_ptr(int64_t f, int64_t a0);
int64_t rt_call1_i64(int64_t f, int64_t a0);
int64_t rt_call1_u32(int64_t f, int64_t a0);
int64_t rt_call1_u32_void(int64_t f, int64_t a0);
int64_t rt_call1_void(int64_t f, int64_t a0);
int64_t rt_call2_void(int64_t f, int64_t a0, int64_t a1);
int64_t rt_call3_void(int64_t f, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call4_void(int64_t f, int64_t a0, int64_t a1, int64_t a2,
                      int64_t a3);
int64_t rt_call5_void(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                      int64_t a4);
int64_t rt_call6_void(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                      int64_t a4, int64_t a5);
int64_t rt_call7_void(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                      int64_t a4, int64_t a5, int64_t a6);
int64_t rt_call8_void(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                      int64_t a4, int64_t a5, int64_t a6, int64_t a7);
int64_t rt_call9_void(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                      int64_t a4, int64_t a5, int64_t a6, int64_t a7,
                      int64_t a8);
int64_t rt_call10_void(int64_t f, int64_t a0, int64_t a1, int64_t a2,
                       int64_t a3, int64_t a4, int64_t a5, int64_t a6,
                       int64_t a7, int64_t a8, int64_t a9);
int64_t rt_call2(int64_t f, int64_t a0, int64_t a1);
int64_t rt_call2_f32_void(int64_t f, int64_t a0, int64_t a1);
int64_t rt_call2_ptr(int64_t f, int64_t a0, int64_t a1);
int64_t rt_call2_ptr_u32(int64_t f, int64_t a0, int64_t a1);
int64_t rt_call3(int64_t f, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call3_f32_void(int64_t f, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call3_ptr(int64_t f, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call3_ptr_u64_ptr(int64_t f, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call3_ptr_u64_ptr_i32(int64_t f, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call3_ptr_u32_ptr(int64_t f, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call3_ptr_ptr_u32(int64_t f, int64_t a0, int64_t a1, int64_t a2);
int64_t rt_call4(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3);
int64_t rt_call4_f32_void(int64_t f, int64_t a0, int64_t a1, int64_t a2,
                          int64_t a3);
int64_t rt_call4_ptr(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3);
int64_t rt_call4_ptr_ptr_ptr_ptr_i32(int64_t f, int64_t a0, int64_t a1,
                                     int64_t a2, int64_t a3);
int64_t rt_call4_ptr_ptr_ptr_u64_i32(int64_t f, int64_t a0, int64_t a1,
                                     int64_t a2, int64_t a3);
int64_t rt_call4_ptr_u32_u64_ptr_i32(int64_t f, int64_t a0, int64_t a1,
                                     int64_t a2, int64_t a3);
int64_t rt_call4_ptr_u64_ptr_ptr_i32(int64_t f, int64_t a0, int64_t a1,
                                     int64_t a2, int64_t a3);
int64_t rt_call4_ptr_ptr_ptr_ptr_void(int64_t f, int64_t a0, int64_t a1,
                                      int64_t a2, int64_t a3);
int64_t rt_call5(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                 int64_t a4);
int64_t rt_call5_ptr(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                     int64_t a4);
int64_t rt_call5_ptr_ptr_ptr_u64_i32_i32(int64_t f, int64_t a0, int64_t a1,
                                         int64_t a2, int64_t a3, int64_t a4);
int64_t rt_call6(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                 int64_t a4, int64_t a5);
int64_t rt_call7(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                 int64_t a4, int64_t a5, int64_t a6);
int64_t rt_call8(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                 int64_t a4, int64_t a5, int64_t a6, int64_t a7);
int64_t rt_call9(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                 int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8);
int64_t rt_call10(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                  int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8,
                  int64_t a9);
int64_t rt_call11(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                  int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8,
                  int64_t a9, int64_t a10);
int64_t rt_call12(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                  int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8,
                  int64_t a9, int64_t a10, int64_t a11);
int64_t rt_call13(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                  int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8,
                  int64_t a9, int64_t a10, int64_t a11, int64_t a12);
int64_t rt_call14(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                  int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8,
                  int64_t a9, int64_t a10, int64_t a11, int64_t a12,
                  int64_t a13);
int64_t rt_call15(int64_t f, int64_t a0, int64_t a1, int64_t a2, int64_t a3,
                  int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8,
                  int64_t a9, int64_t a10, int64_t a11, int64_t a12,
                  int64_t a13, int64_t a14);

/* ny_value_* — the clean boundary between typed and dynamic worlds.
 *
 * TYPED WORLD (compiler, NYIR, native codegen, layout slots):
 *   i64 = raw 64-bit. No tagging. No shifting.
 *   Every register, stack slot, function parameter, layout field, and
 *   ABI slot holds the real value. Arithmetic is raw i64.
 *
 * DYNAMIC WORLD (heterogeneous containers, any boxes, runtime dispatch):
 *   NyValue representation with tag bits for type discrimination.
 *   Boxing: raw i64 -> tagged NyValue when entering any/dict/list.
 *   Unboxing: tagged NyValue -> raw i64 when leaving any.
 *
 * These are the ONLY boundary points where tag/untag happens.
 * All tag masks, shifts, and encoding details are private here.
 */

/* Value kind constants for ny_value_kind() */
#define NY_VALUE_KIND_NIL 0
#define NY_VALUE_KIND_FALSE 1
#define NY_VALUE_KIND_TRUE 2
#define NY_VALUE_KIND_INT 3
#define NY_VALUE_KIND_PTR 4
#define NY_VALUE_KIND_NATIVE 5

/* Typed world: raw i64 operations (NO tagging, NO allocation) */

/* Identity: raw i64 is already raw i64. The typed world never tags. */
static inline int64_t ny_value_from_i64_raw(int64_t raw) { return raw; }
static inline int64_t ny_value_to_i64_raw(int64_t v) { return v; }

/* Dynamic world: tagged NyValue operations */

/* Box a raw i64 into the tagged NyValue representation. */
static inline int64_t ny_value_from_i64(int64_t raw) {
  return ny_small_int_fits_i64(raw) ? rt_tag_v(raw)
                                    : rt_bigint_from_i64_raw(raw);
}

/* Unbox a tagged NyValue to raw i64. Caller must ensure is_int(v). */
static inline int64_t ny_value_to_i64(int64_t v) {
  return is_int(v) ? (v >> NY_VALUE_INT_SHIFT) : rt_bigint_to_i64_raw(v);
}

/* Try to unbox a tagged NyValue. Returns 1 and writes *out on success,
 * returns 0 if v is not a tagged integer. */
static inline int ny_value_try_i64(int64_t v, int64_t *out) {
  if (is_int(v)) {
    *out = v >> NY_VALUE_INT_SHIFT;
    return 1;
  }
  return 0;
}

/* Check if a raw i64 fits in the tagged representation (62-bit signed range).
 */
static inline int ny_value_is_small_int(int64_t raw) {
  return ny_small_int_fits_i64(raw);
}

/* Classify a NyValue without extracting it. */
static inline int ny_value_kind(int64_t v) {
  if (v == NY_IMM_NIL)
    return NY_VALUE_KIND_NIL;
  if (v == NY_IMM_FALSE)
    return NY_VALUE_KIND_FALSE;
  if (v == NY_IMM_TRUE)
    return NY_VALUE_KIND_TRUE;
  if (is_int(v))
    return NY_VALUE_KIND_INT;
  if (NY_NATIVE_IS(v))
    return NY_VALUE_KIND_NATIVE;
  if (is_ptr(v))
    return NY_VALUE_KIND_PTR;
  return NY_VALUE_KIND_NIL; /* fallback */
}

/* Check if a NyValue is a heap object (not immediate, not native). */
static inline int ny_value_is_heap_object(int64_t v) {
  return is_ptr(v) && !NY_NATIVE_IS(v) && rt_heap_object_ptr(v) != 0;
}

/* Get the heap tag of a NyValue (0 if not a heap object). */
static inline int64_t ny_value_heap_tag(int64_t v) {
  int64_t hp = rt_heap_object_ptr(v);
  if (!hp)
    return 0;
  return *(int64_t *)((char *)(uintptr_t)hp - 8);
}

int64_t rt_adt_alloc(int64_t nfields, int64_t tag);
int64_t rt_adt_tag(int64_t v);
int64_t rt_cstr_get_raw(int64_t str_v, int64_t idx_v);

/* Boundary operations (the only places tagging happens) */

/* Box a raw i64 into a dynamic context. Values outside the tagged range use
 * the existing explicit bigint heap representation until a dedicated boxed
 * i64 object is introduced. */
static inline int64_t ny_value_box_i64(int64_t raw) {
  return ny_value_from_i64(raw);
}

/* Unbox a dynamic integer to raw i64. Non-integer values retain the legacy
 * zero fallback through the bigint conversion helper. */
static inline int64_t ny_value_unbox_i64(int64_t v) {
  return ny_value_to_i64(v);
}

#endif
