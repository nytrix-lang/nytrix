/*
 * Math runtime: f32/f64 arithmetic, trig, exp/log, rounding, and
 * numeric conversion primitives with tagged-value dispatch.
 */
#include "base/common.h"
#include "code/backend/runtime/runtime.h"
#include "code/backend/runtime/shared.h"
#include <inttypes.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <fcntl.h>
#include <time.h>
#include <unistd.h>
#endif

/*
 * Lazy libm bindings (libm_lazy.c). Calling these symbols directly puts
 * libm.so.6 in DT_NEEDED of every AOT binary, including integer-only ones
 * that never evaluate an f64 expression.
 */
double rt_libm_sqrt(double x);
double rt_libm_pow(double a, double b);
double rt_libm_exp(double x);
double rt_libm_log(double x);
double rt_libm_log2(double x);
double rt_libm_log10(double x);
double rt_libm_floor(double x);
double rt_libm_ceil(double x);
double rt_libm_fmod(double a, double b);
double rt_libm_atan2(double a, double b);
double rt_libm_asin(double x);
double rt_libm_acos(double x);
double rt_libm_atan(double x);
double rt_libm_sin(double x);
double rt_libm_cos(double x);
double rt_libm_tan(double x);
long long rt_libm_llround(double x);

/*
 * Emitted signed-scalar operations call these only in the UBSan lane. The
 * runtime is compiled with -fsanitize=undefined, so its C frontend supplies
 * the real overflow/division handlers and platform sanitizer ABI.
 */
int64_t rt_ubsan_add_i64(int64_t a, int64_t b) { return a + b; }
int64_t rt_ubsan_sub_i64(int64_t a, int64_t b) { return a - b; }
int64_t rt_ubsan_mul_i64(int64_t a, int64_t b) { return a * b; }
int64_t rt_ubsan_div_i64(int64_t a, int64_t b) { return a / b; }
int64_t rt_ubsan_mod_i64(int64_t a, int64_t b) { return a % b; }

void rt_ubsan_check_address(int64_t address, int64_t store) {
  if (!address) {
    unsigned char *p = (unsigned char *)(uintptr_t)address;
    if (store)
      *p = 0;
    else {
      unsigned char value = *p;
      (void)value;
    }
  }
}

int64_t rt_division_by_zero(void) {
  rt_fail(rt_alloc_string("err.div_zero"), rt_alloc_string("division by zero"));
  return 0;
}

int64_t rt_modulo_by_zero(void) {
  rt_fail(rt_alloc_string("err.div_zero"), rt_alloc_string("modulo by zero"));
  return 0;
}

int64_t rt_flt_box_double(double d);

double rt_flt_unbox_double(int64_t v) {
  if (v & 1)
    return (double)(v >> 1);
  if (v == 0)
    return 0.0;

  if (is_v_flt(v)) {
    double d;
    memcpy(&d, (const void *)(uintptr_t)v, 8);
    return d;
  }

  if (!is_ptr(v)) {
    double d;
    memcpy(&d, &v, 8);
    if (isfinite(d))
      return d;
  }

  return 0.0;
}

static inline int rt_is_complex_raw(int64_t v) {
  return is_ptr(v) && is_heap_ptr(v) &&
         *(int64_t *)((char *)(uintptr_t)v - 8) == TAG_COMPLEX;
}

static inline double rt_complex_re_raw(int64_t v) {
  if (rt_is_complex_raw(v)) {
    double d = 0.0;
    memcpy(&d, (const void *)(uintptr_t)v, 8);
    return d;
  }
  return rt_flt_unbox_double(v);
}

static inline double rt_complex_im_raw(int64_t v) {
  if (rt_is_complex_raw(v)) {
    double d = 0.0;
    memcpy(&d, (const void *)((uintptr_t)v + 8), 8);
    return d;
  }
  return 0.0;
}

static int64_t rt_complex_box_double(double re, double im) {
  int64_t p = rt_malloc((int64_t)((16u << 1) | 1u));
  if (!p)
    return 0;
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_COMPLEX;
  memcpy((void *)(uintptr_t)p, &re, 8);
  memcpy((void *)((uintptr_t)p + 8), &im, 8);
  return p;
}

int64_t rt_is_complex_obj(int64_t v) {
  return rt_is_complex_raw(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
}

int64_t rt_complex_new(int64_t re, int64_t im) {
  return rt_complex_box_double(rt_flt_unbox_double(re),
                               rt_flt_unbox_double(im));
}

int64_t rt_complex_new_bits(int64_t re_bits, int64_t im_bits) {
  double re = 0.0, im = 0.0;
  memcpy(&re, &re_bits, 8);
  memcpy(&im, &im_bits, 8);
  return rt_complex_box_double(re, im);
}

int64_t rt_complex_real(int64_t z) {
  return rt_flt_box_double(rt_complex_re_raw(z));
}

int64_t rt_complex_imag(int64_t z) {
  return rt_flt_box_double(rt_complex_im_raw(z));
}

/*
 * Native floating-return ABI.  The tagged public accessors above are for
 * NyValue callers; NYIR callers returning f64 must enter a C function whose
 * prototype also returns double.  Returning integer bit patterns from a
 * function declared as double makes the result backend/ABI dependent.
 */
double rt_complex_re_f64(int64_t z) { return rt_complex_re_raw(z); }

double rt_complex_im_f64(int64_t z) { return rt_complex_im_raw(z); }

int64_t rt_complex_re_bits(int64_t z) {
  double d = rt_complex_re_raw(z);
  int64_t bits = 0;
  memcpy(&bits, &d, 8);
  return bits;
}

int64_t rt_complex_im_bits(int64_t z) {
  double d = rt_complex_im_raw(z);
  int64_t bits = 0;
  memcpy(&bits, &d, 8);
  return bits;
}

extern int64_t rt_bigint_add(int64_t a, int64_t b);
extern int64_t rt_bigint_sub(int64_t a, int64_t b);
extern int64_t rt_bigint_mul(int64_t a, int64_t b);
extern int64_t rt_bigint_div(int64_t a, int64_t b);
extern int64_t rt_bigint_mod(int64_t a, int64_t b);
extern int64_t rt_bigint_cmp(int64_t a, int64_t b);
extern int64_t rt_bigint_and(int64_t a, int64_t b);
extern int64_t rt_bigint_or(int64_t a, int64_t b);
extern int64_t rt_bigint_xor(int64_t a, int64_t b);
extern int64_t rt_bigint_not(int64_t a);
extern int64_t rt_bigint_shl(int64_t a, int64_t b);
extern int64_t rt_bigint_shr(int64_t a, int64_t b);
extern int64_t rt_bigint_to_i64_raw(int64_t a);
extern int64_t rt_list_new(int64_t n);

static inline int rt_is_bigint_obj(int64_t v) {
  if (!is_ptr(v) || !is_heap_ptr(v))
    return 0;
  return *(int64_t *)((char *)(uintptr_t)v - 8) == TAG_BIGINT;
}

int64_t rt_is_bigint_raw(int64_t v) {
  return rt_is_bigint_obj(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
}

static inline bool rt_heap_tag_raw(int64_t v, int64_t *tag) {
  if (!is_ptr(v) || !is_heap_ptr(v))
    return false;
  *tag = *(int64_t *)((char *)(uintptr_t)v - 8);
  return true;
}

static inline bool rt_is_list_tuple_tag(int64_t tag) {
  return tag == TAG_LIST || tag == TAG_TUPLE;
}

static inline int64_t rt_seq_len_raw(int64_t v) {
  int64_t n = *(int64_t *)((char *)(uintptr_t)v + 0);
  return is_int(n) ? (n >> 1) : n;
}

static inline int64_t rt_seq_item_raw(int64_t v, int64_t i) {
  return *(int64_t *)((char *)(uintptr_t)v + 16 + i * 8);
}

static inline int64_t rt_range_field_raw(int64_t v, int64_t off) {
  int64_t raw = *(int64_t *)((char *)(uintptr_t)v + off);
  return is_int(raw) ? (raw >> 1) : raw;
}

static inline bool rt_is_range_obj(int64_t v, int64_t tag) {
  if (tag != TAG_RANGE)
    return false;
  size_t hsz = rt_get_heap_size(v);
  return hsz >= 24 && hsz <= 32;
}

static inline int64_t rt_math_range_len_raw(int64_t v) {
  int64_t start = rt_range_field_raw(v, 0);
  int64_t stop = rt_range_field_raw(v, 8);
  int64_t step = rt_range_field_raw(v, 16);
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

static inline int64_t rt_range_item_raw(int64_t v, int64_t i) {
  int64_t start = rt_range_field_raw(v, 0);
  int64_t step = rt_range_field_raw(v, 16);
  return rt_tag_v(start + i * step);
}

static inline bool rt_is_seq_or_range(int64_t v, int64_t tag) {
  return rt_is_list_tuple_tag(tag) || rt_is_range_obj(v, tag);
}

static inline int64_t rt_seq_or_range_len_raw(int64_t v, int64_t tag) {
  return rt_is_range_obj(v, tag) ? rt_math_range_len_raw(v) : rt_seq_len_raw(v);
}

static inline int64_t rt_seq_or_range_item_raw(int64_t v, int64_t tag,
                                               int64_t i) {
  return rt_is_range_obj(v, tag) ? rt_range_item_raw(v, i)
                                 : rt_seq_item_raw(v, i);
}

static int64_t rt_seq_concat(int64_t a, int64_t b, int64_t a_tag,
                             int64_t b_tag) {
  int64_t na = rt_seq_len_raw(a);
  int64_t nb = rt_seq_len_raw(b);
  if (na < 0 || nb < 0 || na > (INT64_MAX - nb))
    return 0;
  int64_t total = na + nb;
  int64_t out = rt_list_new(rt_tag_v(total));
  if (!out)
    return 0;
  if (a_tag == TAG_TUPLE && b_tag == TAG_TUPLE)
    *(int64_t *)((char *)(uintptr_t)out - 8) = TAG_TUPLE;
  if (na > 0)
    memcpy((char *)(uintptr_t)out + 16, (char *)(uintptr_t)a + 16,
           (size_t)na * sizeof(int64_t));
  if (nb > 0)
    memcpy((char *)(uintptr_t)out + 16 + (size_t)na * sizeof(int64_t),
           (char *)(uintptr_t)b + 16, (size_t)nb * sizeof(int64_t));
  *(int64_t *)((char *)(uintptr_t)out + 0) = rt_tag_v(total);
  return out;
}

#ifndef NDEBUG
typedef struct {
  uint64_t add_int_fast;
  uint64_t add_bigint;
  uint64_t add_float;
  uint64_t add_ptr_int;
  uint64_t add_str;
  uint64_t add_other;
  uint64_t sub_int_fast;
  uint64_t sub_bigint;
  uint64_t sub_float;
  uint64_t sub_ptr_int;
  uint64_t sub_other;
  uint64_t mul_int_fast;
  uint64_t mul_bigint;
  uint64_t mul_float;
  uint64_t mul_str_repeat;
  uint64_t mul_list_repeat;
  uint64_t mul_other;
  uint64_t div_int_fast;
  uint64_t div_bigint;
  uint64_t div_float;
  uint64_t div_zero;
  uint64_t div_other;
  uint64_t mod_int_fast;
  uint64_t mod_bigint;
  uint64_t mod_zero;
  uint64_t mod_other;
  uint64_t eq_same;
  uint64_t eq_bigint;
  uint64_t eq_int_mixed;
  uint64_t eq_float;
  uint64_t eq_str;
  uint64_t eq_ptr;
  uint64_t eq_other;
  uint64_t cmp_int_fast;
  uint64_t cmp_bigint;
  uint64_t cmp_float;
  uint64_t cmp_str;
  uint64_t cmp_ptr;
  uint64_t cmp_other;
  uint64_t bigint_promotions_add;
  uint64_t bigint_promotions_sub;
  uint64_t bigint_promotions_mul;
} ny_math_stats_t;

static ny_math_stats_t g_math_stats = {0};
static int g_math_stats_enabled = -1;

static inline bool math_stats_enabled(void) {
  if (g_math_stats_enabled >= 0)
    return g_math_stats_enabled != 0;
  const char *env = getenv("NYTRIX_MATH_STATS");
  g_math_stats_enabled =
      (env && (*env == '1' || strcmp(env, "true") == 0)) ? 1 : 0;
  return g_math_stats_enabled != 0;
}

#define MATH_STAT_INC(field)                                  \
  do {                                                        \
    if (__builtin_expect(g_math_stats_enabled == 1, 0))       \
      g_math_stats.field++;                                   \
    else if (__builtin_expect(g_math_stats_enabled < 0, 0) && \
             math_stats_enabled())                            \
      g_math_stats.field++;                                   \
  } while (0)

__attribute__((destructor)) static void rt_math_stats_dump(void) {
  if (!math_stats_enabled())
    return;
  fprintf(stderr, "\nNytrix math stats\n");
  fprintf(stderr,
          "  add: int=%" PRIu64 " bigint=%" PRIu64 " float=%" PRIu64
          " ptr_int=%" PRIu64 " str=%" PRIu64 " other=%" PRIu64 "\n",
          g_math_stats.add_int_fast, g_math_stats.add_bigint,
          g_math_stats.add_float, g_math_stats.add_ptr_int,
          g_math_stats.add_str, g_math_stats.add_other);
  fprintf(stderr,
          "  sub: int=%" PRIu64 " bigint=%" PRIu64 " float=%" PRIu64
          " ptr_int=%" PRIu64 " other=%" PRIu64 "\n",
          g_math_stats.sub_int_fast, g_math_stats.sub_bigint,
          g_math_stats.sub_float, g_math_stats.sub_ptr_int,
          g_math_stats.sub_other);
  fprintf(stderr,
          "  mul: int=%" PRIu64 " bigint=%" PRIu64 " float=%" PRIu64
          " str=%" PRIu64 " list=%" PRIu64 " other=%" PRIu64 "\n",
          g_math_stats.mul_int_fast, g_math_stats.mul_bigint,
          g_math_stats.mul_float, g_math_stats.mul_str_repeat,
          g_math_stats.mul_list_repeat, g_math_stats.mul_other);
  fprintf(stderr,
          "  div: int=%" PRIu64 " bigint=%" PRIu64 " float=%" PRIu64
          " zero=%" PRIu64 " other=%" PRIu64 "\n",
          g_math_stats.div_int_fast, g_math_stats.div_bigint,
          g_math_stats.div_float, g_math_stats.div_zero,
          g_math_stats.div_other);
  fprintf(stderr,
          "  mod: int=%" PRIu64 " bigint=%" PRIu64 " zero=%" PRIu64
          " other=%" PRIu64 "\n",
          g_math_stats.mod_int_fast, g_math_stats.mod_bigint,
          g_math_stats.mod_zero, g_math_stats.mod_other);
  fprintf(stderr,
          "  eq: same=%" PRIu64 " bigint=%" PRIu64 " int_mixed=%" PRIu64
          " float=%" PRIu64 " str=%" PRIu64 " ptr=%" PRIu64 " other=%" PRIu64
          "\n",
          g_math_stats.eq_same, g_math_stats.eq_bigint,
          g_math_stats.eq_int_mixed, g_math_stats.eq_float, g_math_stats.eq_str,
          g_math_stats.eq_ptr, g_math_stats.eq_other);
  fprintf(stderr,
          "  cmp: int=%" PRIu64 " bigint=%" PRIu64 " float=%" PRIu64
          " str=%" PRIu64 " ptr=%" PRIu64 " other=%" PRIu64 "\n",
          g_math_stats.cmp_int_fast, g_math_stats.cmp_bigint,
          g_math_stats.cmp_float, g_math_stats.cmp_str, g_math_stats.cmp_ptr,
          g_math_stats.cmp_other);
  fprintf(
      stderr,
      "  bigint promotions: add=%" PRIu64 " sub=%" PRIu64 " mul=%" PRIu64 "\n",
      g_math_stats.bigint_promotions_add, g_math_stats.bigint_promotions_sub,
      g_math_stats.bigint_promotions_mul);
}
#else
#define MATH_STAT_INC(field) ((void)0)
#endif

static uint64_t rt_rng_state = 0;
static int rt_rng_seeded = 0;
static int rt_rng_forced_prng = 0;

/*
 * The fallback PRNG must not start from a compile-time constant: on targets
 * without RDRAND (or where the CPU masks it) that made rand() reproducible
 * across processes. Seed it once from the OS CSPRNG when it is first needed.
 * rt_srand() keeps the explicit, deterministic stream that callers ask for.
 */
static uint64_t rt_rng_os_seed(void) {
  uint64_t seed = 0;
#if defined(_WIN32)
  seed = (uint64_t)GetTickCount64() ^ ((uint64_t)GetCurrentProcessId() << 32) ^
         (uint64_t)(uintptr_t)&seed;
#else
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd >= 0) {
    ssize_t got = read(fd, &seed, sizeof seed);
    close(fd);
    if (got == (ssize_t)sizeof seed && seed != 0)
      return seed;
  }
  seed = (uint64_t)time(NULL) ^ ((uint64_t)getpid() << 32) ^
         (uint64_t)(uintptr_t)&seed;
#endif
  return seed ? seed : 0x9e3779b97f4a7c15ULL;
}

int64_t rt_srand(int64_t i) {
  rt_rng_state = (uint64_t)(i >> 1);
  rt_rng_seeded = 1;
  rt_rng_forced_prng = 1;
  return i;
}

int64_t rt_rand64(void) {
  uint64_t val = 0;
  int ok = 0;
#if defined(__x86_64__) || defined(rt_x86_64__)
  if (!rt_rng_forced_prng) {
    __asm__ volatile("rdrand %0; setc %b1" : "=r"(val), "=q"(ok));
  }
#endif
  if (!ok) {
    if (!rt_rng_seeded) {
      rt_rng_state = rt_rng_os_seed();
      rt_rng_seeded = 1;
    }
    rt_rng_state += 0x9e3779b97f4a7c15ULL;
    uint64_t z = rt_rng_state;
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    val = z ^ (z >> 31);
  }
  uint64_t res = ((uint64_t)(val & 0x3FFFFFFFFFFFFFFFULL) << 1) | 1ULL;
  return (int64_t)res;
}

static __thread void *g_flt_cache = NULL;

/*
 * Boxed floats are interior pointers into pooled allocations, so the normal
 * heap-pointer test cannot identify them.  Provenance is kept per pool chunk
 * rather than per box: a box is a 16-byte slot of a registered chunk whose
 * header word is TAG_FLOAT (a slot on a free list holds its link there
 * instead).  The earlier per-box hash set took an insertion for every boxed
 * float and rehashed all of them whenever it doubled, which showed up as
 * single 50-140 ms frames in a running UI.  The small TLS cache remains only
 * as a fast path in front of this table.
 */
#define RT_FLT_CHUNK_BYTES 4096u
typedef struct {
  _Atomic(uintptr_t) page; /* address >> 12 of one page the chunk touches, 0 = empty */
  uintptr_t base;          /* first byte of the chunk */
} rt_float_chunk_entry_t;
typedef struct rt_float_chunk_table {
  rt_float_chunk_entry_t *entries;
  size_t capacity;
  struct rt_float_chunk_table *retired_next;
} rt_float_chunk_table_t;
static _Atomic(rt_float_chunk_table_t *) rt_float_chunk_table = NULL;
static rt_float_chunk_table_t *rt_float_chunk_retired = NULL;
static size_t rt_float_chunk_used;
static atomic_flag rt_float_registry_lock = ATOMIC_FLAG_INIT;

static void rt_float_registry_acquire(void) {
  while (atomic_flag_test_and_set_explicit(&rt_float_registry_lock,
                                           memory_order_acquire)) {
  }
}

static void rt_float_registry_release(void) {
  atomic_flag_clear_explicit(&rt_float_registry_lock, memory_order_release);
}

static inline size_t rt_float_chunk_slot(uintptr_t page, size_t mask) {
  uint64_t x = (uint64_t)page;
  x ^= x >> 33;
  x *= UINT64_C(0xff51afd7ed558ccd);
  x ^= x >> 33;
  return (size_t)x & mask;
}

/*
 * Called with the registry locked.
 * Stores base before release-storing page so lock-free readers observing a
 * non-zero page always see the matching base.
 */
static void rt_float_chunk_insert(rt_float_chunk_entry_t *entries, size_t mask,
                                  uintptr_t page, uintptr_t base) {
  size_t slot = rt_float_chunk_slot(page, mask);
  while (atomic_load_explicit(&entries[slot].page, memory_order_relaxed))
    slot = (slot + 1) & mask;
  entries[slot].base = base;
  atomic_store_explicit(&entries[slot].page, page, memory_order_release);
}

/*
 * A chunk is not page aligned, so it is entered under each page it covers.
 */
static void rt_float_chunk_register(uintptr_t base) {
  uintptr_t first = base >> 12;
  uintptr_t last = (base + RT_FLT_CHUNK_BYTES - 1) >> 12;
  rt_float_registry_acquire();
  rt_float_chunk_table_t *cur =
      atomic_load_explicit(&rt_float_chunk_table, memory_order_relaxed);
  size_t cur_cap = cur ? cur->capacity : 0;
  if (!cur || rt_float_chunk_used + 2 >= cur_cap / 2) {
    size_t capacity = cur_cap ? cur_cap * 2 : 256;
    rt_float_chunk_table_t *next = malloc(sizeof(*next));
    rt_float_chunk_entry_t *entries = calloc(capacity, sizeof(*entries));
    if (!next || !entries)
      abort();
    if (cur) {
      for (size_t i = 0; i < cur_cap; ++i) {
        uintptr_t p =
            atomic_load_explicit(&cur->entries[i].page, memory_order_relaxed);
        if (p)
          rt_float_chunk_insert(entries, capacity - 1, p, cur->entries[i].base);
      }
      cur->retired_next = rt_float_chunk_retired;
      rt_float_chunk_retired = cur;
    }
    next->entries = entries;
    next->capacity = capacity;
    next->retired_next = NULL;
    for (uintptr_t page = first; page <= last; ++page) {
      rt_float_chunk_insert(entries, capacity - 1, page, base);
      ++rt_float_chunk_used;
    }
    atomic_store_explicit(&rt_float_chunk_table, next, memory_order_release);
    rt_float_registry_release();
    return;
  }
  for (uintptr_t page = first; page <= last; ++page) {
    rt_float_chunk_insert(cur->entries, cur_cap - 1, page, base);
    ++rt_float_chunk_used;
  }
  rt_float_registry_release();
}

static bool rt_flt_interned(uintptr_t v);
static bool rt_flt_interned_live(uintptr_t v);

bool rt_float_registry_has(uintptr_t value) {
  if (!value || (value & 15) != 8)
    return false;
  if (rt_flt_interned(value))
    return rt_flt_interned_live(value);
  uintptr_t header = value - 8;
  /*
   * Pool chunks live for the process. Cache the bounds, never the tag:
   * a freed slot must immediately stop testing as a float.
   */
  static __thread uintptr_t last_chunk;
  uintptr_t base_hint = last_chunk;
  if (!base_hint || header - base_hint >= RT_FLT_CHUNK_BYTES) {
    uintptr_t page = header >> 12;
    bool in_chunk = false;
    rt_float_chunk_table_t *tbl =
        atomic_load_explicit(&rt_float_chunk_table, memory_order_acquire);
    if (__builtin_expect(tbl != NULL, 1)) {
      size_t mask = tbl->capacity - 1;
      rt_float_chunk_entry_t *entries = tbl->entries;
      size_t slot = rt_float_chunk_slot(page, mask);
      for (;;) {
        uintptr_t ep =
            atomic_load_explicit(&entries[slot].page, memory_order_acquire);
        if (!ep)
          break;
        uintptr_t base = entries[slot].base;
        if (ep == page && header >= base &&
            header - base < RT_FLT_CHUNK_BYTES && ((header - base) & 15) == 0) {
          last_chunk = base;
          in_chunk = true;
          break;
        }
        slot = (slot + 1) & mask;
      }
    }
    if (!in_chunk)
      return false;
  }
  int64_t tag = 0;
  memcpy(&tag, (const void *)header, sizeof(tag));
  return tag == TAG_FLOAT;
}

static void *rt_flt_alloc_slot(void) {
  if (g_flt_cache) {
    void *p = g_flt_cache;
    g_flt_cache = *(void **)p;
    return p;
  }
  size_t chunk_size = RT_FLT_CHUNK_BYTES;
  char *chunk = (char *)rt_malloc((int64_t)((chunk_size << 1) | 1));
  if (!chunk)
    return NULL;
  size_t slot_count = chunk_size / 16;
  for (size_t i = 0; i < slot_count - 1; i++) {
    void *curr = chunk + (i * 16);
    void *next = chunk + ((i + 1) * 16);
    *(void **)curr = next;
  }
  *(void **)(chunk + ((slot_count - 1) * 16)) = NULL;
  /*
   * Registered only once every slot holds a free-list link, so no stale
   * word in the fresh chunk can pass for a float header.
   */
  rt_float_chunk_register((uintptr_t)chunk);
  g_flt_cache = (void *)chunk;
  void *p = g_flt_cache;
  g_flt_cache = *(void **)p;
  return p;
}

/*
 * Boxed floats are immutable values, and the default heap policy never frees
 * them, so every `m.get(i, 0.0)` in a render loop leaked a fresh 16-byte box
 * (the engine grew about 1.5 MB per frame). The first value boxed into each
 * slot of this table is interned for the rest of the process; later boxes of
 * the same bits reuse it. A value whose probe run is full falls back to a
 * fresh box, and interned boxes live in static storage that rt_flt_free never
 * releases.
 */
#define RT_FLT_INTERN_SLOTS (1u << 16)
#define RT_FLT_INTERN_FILL_LIMIT ((RT_FLT_INTERN_SLOTS * 3u) / 4u)
static _Alignas(4096) unsigned char g_flt_intern_store[RT_FLT_INTERN_SLOTS * 16];
static _Alignas(4096) _Atomic(uint8_t) g_flt_intern_claim[RT_FLT_INTERN_SLOTS];
static _Alignas(4096) _Atomic(uintptr_t) g_flt_intern_box[RT_FLT_INTERN_SLOTS];
static _Atomic(uint32_t) g_flt_intern_used = 0;

size_t rt_fc_math_excludes(uintptr_t (*out)[2], size_t cap) {
  size_t n = 0;
  if (n < cap) {
    out[n][0] = (uintptr_t)g_flt_intern_store;
    out[n][1] = out[n][0] + sizeof(g_flt_intern_store);
    ++n;
  }
  if (n < cap) {
    out[n][0] = (uintptr_t)g_flt_intern_claim;
    out[n][1] = out[n][0] + sizeof(g_flt_intern_claim);
    ++n;
  }
  if (n < cap) {
    out[n][0] = (uintptr_t)g_flt_intern_box;
    out[n][1] = out[n][0] + sizeof(g_flt_intern_box);
    ++n;
  }
  rt_float_chunk_table_t *tbl =
      atomic_load_explicit(&rt_float_chunk_table, memory_order_acquire);
  if (n < cap && tbl && tbl->entries && tbl->capacity) {
    out[n][0] = (uintptr_t)tbl->entries;
    out[n][1] = out[n][0] + tbl->capacity * sizeof(rt_float_chunk_entry_t);
    ++n;
  }
  return n;
}

static bool rt_flt_interned(uintptr_t v) {
  uintptr_t lo = (uintptr_t)g_flt_intern_store;
  return v >= lo && v < lo + sizeof(g_flt_intern_store);
}

/*
 * An interned slot is live once its box address has been published.
 */
static bool rt_flt_interned_live(uintptr_t v) {
  uintptr_t off = v - (uintptr_t)g_flt_intern_store;
  if ((off & 15) != 8)
    return false;
  return atomic_load_explicit(&g_flt_intern_box[off >> 4],
                              memory_order_acquire) == v;
}

static size_t rt_flt_intern_slot(int64_t bits) {
  uint64_t x = (uint64_t)bits;
  x ^= x >> 31;
  x *= UINT64_C(0x9E3779B97F4A7C15);
  x ^= x >> 29;
  return (size_t)(x & (RT_FLT_INTERN_SLOTS - 1u));
}

/*
 * A short probe run keeps interning effective as the table fills: with one
 * slot per value, every value hashing onto an occupied slot was boxed afresh
 * on each use.
 */
#define RT_FLT_INTERN_PROBES 4u

static int64_t rt_flt_intern(int64_t bits) {
  size_t home = rt_flt_intern_slot(bits);
  for (size_t probe = 0; probe < RT_FLT_INTERN_PROBES; ++probe) {
    size_t i = (home + probe) & (RT_FLT_INTERN_SLOTS - 1u);
    uintptr_t box =
        atomic_load_explicit(&g_flt_intern_box[i], memory_order_acquire);
    if (box) {
      int64_t have;
      memcpy(&have, (const void *)box, 8);
      if (have == bits)
        return (int64_t)box;
      continue;
    }
    if (atomic_load_explicit(&g_flt_intern_used, memory_order_relaxed) >=
        RT_FLT_INTERN_FILL_LIMIT)
      return 0;
    uint8_t unclaimed = 0;
    if (!atomic_compare_exchange_strong_explicit(
            &g_flt_intern_claim[i], &unclaimed, 1, memory_order_acq_rel,
            memory_order_relaxed))
      return 0; /* another thread is filling this slot right now */
    atomic_fetch_add_explicit(&g_flt_intern_used, 1u, memory_order_relaxed);
    unsigned char *slot = g_flt_intern_store + i * 16;
    *(int64_t *)slot = TAG_FLOAT;
    memcpy(slot + 8, &bits, 8);
    uintptr_t out = (uintptr_t)(slot + 8);
    atomic_store_explicit(&g_flt_intern_box[i], out, memory_order_release);
    rt_float_cache_store(out);
    return (int64_t)out;
  }
  return 0;
}

void rt_flt_free(int64_t v) {
  if (!v || rt_flt_interned((uintptr_t)v))
    return;
  /*
   * Only a live box returns to the pool; freeing one twice would link the
   * slot into the free list twice.
   */
  if (!rt_float_registry_has((uintptr_t)v))
    return;
  rt_float_cache_forget((uintptr_t)v);
  void *slot = (void *)((char *)(uintptr_t)v - 8);
  *(void **)slot = g_flt_cache;
  g_flt_cache = slot;
}

/*
 * Fresh (not interned) boxes are recorded with the frame collector, which
 * frees the unreachable ones through rt_flt_free. Without it, every value
 * that misses the intern table stayed allocated for good: skinned
 * animation boxes about 1,500 new values a frame, which grew the engine by
 * about 1.2 MB/s. NYTRIX_FLT_COLLECT=0 turns the recording off.
 */
static int g_flt_collect = -1;
static inline int rt_flt_collect_on(void) {
  int on = g_flt_collect;
  if (__builtin_expect(on < 0, 0)) {
    const char *e = getenv("NYTRIX_FLT_COLLECT");
    on = !(e && (*e == '0' || strcmp(e, "off") == 0));
    g_flt_collect = on;
  }
  return on;
}

#define RT_FLT_BOX_CACHE_BITS 12u
#define RT_FLT_BOX_CACHE_SIZE (1u << RT_FLT_BOX_CACHE_BITS)
#define RT_FLT_BOX_CACHE_MASK (RT_FLT_BOX_CACHE_SIZE - 1u)
typedef struct {
  int64_t bits;
  uintptr_t box;
  uint8_t interned;
} rt_flt_box_cache_entry_t;
static _Thread_local rt_flt_box_cache_entry_t
    rt_flt_box_cache[RT_FLT_BOX_CACHE_SIZE];

int64_t rt_flt_box_val(int64_t bits) {
  uint64_t x = (uint64_t)bits;
  x ^= x >> 31;
  x *= UINT64_C(0x9E3779B97F4A7C15);
  size_t slot_idx = (size_t)(x >> (64u - RT_FLT_BOX_CACHE_BITS));
  rt_flt_box_cache_entry_t *cache = &rt_flt_box_cache[slot_idx];
  uintptr_t box = cache->box;
  if (__builtin_expect(cache->bits == bits && box != 0, 1)) {
    if (__builtin_expect(cache->interned != 0, 1))
      return (int64_t)box;
    int64_t tag = 0;
    memcpy(&tag, (const void *)(box - 8), 8);
    if (__builtin_expect(tag == TAG_FLOAT, 1)) {
      int64_t have = 0;
      memcpy(&have, (const void *)box, 8);
      if (__builtin_expect(have == bits, 1))
        /*
         * Handing out a box a running collection may have found dead.
         */
        return rt_flt_collect_on() ? rt_fc_weak((int64_t)box) : (int64_t)box;
    }
  }
  int64_t interned = rt_flt_intern(bits);
  if (interned) {
    cache->bits = bits;
    cache->box = (uintptr_t)interned;
    cache->interned = 1;
    return interned;
  }
  void *slot = rt_flt_alloc_slot();
  if (!slot)
    return 0;
  *(int64_t *)slot = TAG_FLOAT;
  memcpy((char *)slot + 8, &bits, 8);
  int64_t out = (int64_t)(uintptr_t)((char *)slot + 8);
  rt_float_cache_store((uintptr_t)out);
  cache->bits = bits;
  cache->box = (uintptr_t)out;
  cache->interned = 0;
  if (rt_flt_collect_on())
    rt_fc_track((uintptr_t)out, RT_FC_KIND_FLOAT, 16);
  return out;
}

int64_t rt_flt_box_double(double d) {
  int64_t bits;
  memcpy(&bits, &d, 8);
  return rt_flt_box_val(bits);
}

int64_t rt_flt_box_val32(int64_t bits32) {
  uint32_t raw = (uint32_t)rt_untag_v(bits32);
  float f;
  memcpy(&f, &raw, 4);
  return rt_flt_box_double((double)f);
}

int64_t rt_flt_unbox_val32(int64_t v) {
  double d = rt_flt_unbox_double(v);
  float f = (float)d;
  uint32_t b;
  memcpy(&b, &f, 4);
  return rt_tag_v((int64_t)b);
}

int64_t rt_flt_from_int(int64_t v) {
  if (v & 1) {
    double d = (double)(v >> 1);
    int64_t bits;
    memcpy(&bits, &d, 8);
    return bits;
  }
  return 0;
}

int64_t rt_flt_to_int(int64_t v) {
  double d = rt_flt_unbox_double(v);
  return rt_tag_v((int64_t)d);
}

int64_t rt_flt_trunc(int64_t v) { return rt_flt_to_int(v); }

int64_t rt_f64_to_i64(double v) { return (int64_t)v; }

int64_t rt_f64_bits(double v) {
  int64_t bits = 0;
  memcpy(&bits, &v, sizeof(bits));
  return bits;
}

double rt_f64_from_bits(int64_t bits) {
  double value = 0.0;
  memcpy(&value, &bits, sizeof(value));
  return value;
}

int64_t rt_complex_add(int64_t a, int64_t b) {
  return rt_complex_box_double(rt_complex_re_raw(a) + rt_complex_re_raw(b),
                               rt_complex_im_raw(a) + rt_complex_im_raw(b));
}

int64_t rt_complex_sub(int64_t a, int64_t b) {
  return rt_complex_box_double(rt_complex_re_raw(a) - rt_complex_re_raw(b),
                               rt_complex_im_raw(a) - rt_complex_im_raw(b));
}

int64_t rt_complex_mul(int64_t a, int64_t b) {
  double ar = rt_complex_re_raw(a), ai = rt_complex_im_raw(a);
  double br = rt_complex_re_raw(b), bi = rt_complex_im_raw(b);
  return rt_complex_box_double(ar * br - ai * bi, ar * bi + ai * br);
}

int64_t rt_complex_div(int64_t a, int64_t b) {
  double ar = rt_complex_re_raw(a), ai = rt_complex_im_raw(a);
  double br = rt_complex_re_raw(b), bi = rt_complex_im_raw(b);
  double den = br * br + bi * bi;
  if (den == 0.0)
    return rt_division_by_zero();
  return rt_complex_box_double((ar * br + ai * bi) / den,
                               (ai * br - ar * bi) / den);
}

int64_t rt_complex_conj(int64_t z) {
  return rt_complex_box_double(rt_complex_re_raw(z), -rt_complex_im_raw(z));
}

int64_t rt_complex_abs2(int64_t z) {
  double re = rt_complex_re_raw(z), im = rt_complex_im_raw(z);
  return rt_flt_box_double(re * re + im * im);
}

int64_t rt_complex_eq(int64_t a, int64_t b) {
  return (rt_complex_re_raw(a) == rt_complex_re_raw(b) &&
          rt_complex_im_raw(a) == rt_complex_im_raw(b))
             ? NY_IMM_TRUE
             : NY_IMM_FALSE;
}

#define FLT_OP(name, op)                        \
  int64_t rt_flt_##name(int64_t a, int64_t b) { \
    double da = rt_flt_unbox_double(a);         \
    double db = rt_flt_unbox_double(b);         \
    double r = da op db;                        \
    return rt_flt_box_double(r);                \
  }

FLT_OP(add, +)
FLT_OP(sub, -)
FLT_OP(mul, *)

int64_t rt_flt_div(int64_t a, int64_t b) {
  double da = rt_flt_unbox_double(a);
  double db = rt_flt_unbox_double(b);
  if (db == 0.0)
    return rt_division_by_zero();
  return rt_flt_box_double(da / db);
}

#define FLT_CMP(name, op)                           \
  int64_t rt_flt_##name(int64_t a, int64_t b) {     \
    double da = rt_flt_unbox_double(a);             \
    double db = rt_flt_unbox_double(b);             \
    return (da op db) ? NY_IMM_TRUE : NY_IMM_FALSE; \
  }

FLT_CMP(lt, <)
FLT_CMP(gt, >)
FLT_CMP(le, <=)
FLT_CMP(ge, >=)
FLT_CMP(eq, ==)

int64_t rt_flt_is_nan(int64_t v) {
  double d = rt_flt_unbox_double(v);
  return isnan(d) ? NY_IMM_TRUE : NY_IMM_FALSE;
}

int64_t rt_flt_is_inf(int64_t v) {
  double d = rt_flt_unbox_double(v);
  return isinf(d) ? NY_IMM_TRUE : NY_IMM_FALSE;
}

int64_t rt_flt_nan(void) { return rt_flt_box_double(NAN); }

int64_t rt_flt_inf(void) { return rt_flt_box_double(INFINITY); }

int64_t rt_flt_hash(int64_t v) {
  double d = rt_flt_unbox_double(v);
  uint64_t bits = 0;
  memcpy(&bits, &d, 8);
  if (bits == 0x8000000000000000ULL)
    bits = 0;
  if (isnan(d))
    bits = 0x7ff8000000000000ULL;
  uint64_t h = bits ^ (bits >> 33);
  h *= 0xff51afd7ed558ccdULL;
  h ^= h >> 33;
  h *= 0xc4ceb9fe1a85ec53ULL;
  h ^= h >> 33;
  return rt_tag_v((int64_t)(h & 0x7fffffffULL));
}

int64_t rt_flt_sin(int64_t v) {
  return rt_flt_box_double(rt_libm_sin(rt_flt_unbox_double(v)));
}
int64_t rt_flt_cos(int64_t v) {
  return rt_flt_box_double(rt_libm_cos(rt_flt_unbox_double(v)));
}
int64_t rt_flt_tan(int64_t v) {
  return rt_flt_box_double(rt_libm_tan(rt_flt_unbox_double(v)));
}
int64_t rt_flt_asin(int64_t v) {
  return rt_flt_box_double(rt_libm_asin(rt_flt_unbox_double(v)));
}
int64_t rt_flt_acos(int64_t v) {
  return rt_flt_box_double(rt_libm_acos(rt_flt_unbox_double(v)));
}
int64_t rt_flt_atan(int64_t v) {
  return rt_flt_box_double(rt_libm_atan(rt_flt_unbox_double(v)));
}
int64_t rt_flt_atan2(int64_t y, int64_t x) {
  return rt_flt_box_double(
      rt_libm_atan2(rt_flt_unbox_double(y), rt_flt_unbox_double(x)));
}
int64_t rt_flt_sqrt(int64_t v) {
  return rt_flt_box_double(rt_libm_sqrt(rt_flt_unbox_double(v)));
}

double rt_sqrt_f64(double value) { return rt_libm_sqrt(value); }
double rt_sin_f64(double value) { return rt_libm_sin(value); }
double rt_cos_f64(double value) { return rt_libm_cos(value); }
/*
 * Raw-double forms: the boxed rt_flt_exp/rt_flt_log allocate a float box
 * for the argument and another for the result on every call.
 */
double rt_exp_f64(double value) { return rt_libm_exp(value); }
double rt_log_f64(double value) { return rt_libm_log(value); }
double rt_f64_round(double value) { return (double)rt_libm_llround(value); }
double rt_f64_pow(double base, double exponent) {
  return rt_libm_pow(base, exponent);
}
double rt_f64_floor(double value) { return rt_libm_floor(value); }
double rt_f64_ceil(double value) { return rt_libm_ceil(value); }
__attribute__((noinline)) double rt_fmod_f64(double left, double right) {
  return rt_libm_fmod(left, right);
}
int64_t rt_flt_exp(int64_t v) {
  return rt_flt_box_double(rt_libm_exp(rt_flt_unbox_double(v)));
}
int64_t rt_flt_log(int64_t v) {
  return rt_flt_box_double(rt_libm_log(rt_flt_unbox_double(v)));
}
int64_t rt_flt_log2(int64_t v) {
  return rt_flt_box_double(rt_libm_log2(rt_flt_unbox_double(v)));
}
int64_t rt_flt_log10(int64_t v) {
  return rt_flt_box_double(rt_libm_log10(rt_flt_unbox_double(v)));
}
int64_t rt_flt_floor(int64_t v) {
  return rt_tag_v((int64_t)rt_libm_floor(rt_flt_unbox_double(v)));
}
int64_t rt_flt_ceil(int64_t v) {
  return rt_tag_v((int64_t)rt_libm_ceil(rt_flt_unbox_double(v)));
}
int64_t rt_flt_round(int64_t v) {
  return rt_tag_v((int64_t)rt_libm_llround(rt_flt_unbox_double(v)));
}
int64_t rt_flt_fmod(int64_t a, int64_t b) {
  /*
   * Callers read this `f64` builtin from xmm0, and GCC inlines fmod through
   * x87 without setting it, so go through the out-of-line helper.
   */
  return rt_flt_box_double(
      rt_fmod_f64(rt_flt_unbox_double(a), rt_flt_unbox_double(b)));
}
int64_t rt_flt_pow(int64_t a, int64_t b) {
  return rt_flt_box_double(
      rt_libm_pow(rt_flt_unbox_double(a), rt_flt_unbox_double(b)));
}
void rt_trap(void) {
#if defined(__x86_64__) || defined(_M_X64)
  __builtin_trap();
#elif defined(__aarch64__) || defined(__arm64__)
  __builtin_trap();
#else
  abort();
#endif
}
void rt_bounds_check(uint64_t offset, uint64_t len) {
  if (offset >= len) {
    rt_fail(rt_alloc_string("err.index"),
            rt_alloc_string("index_read out of range"));
  }
}

int64_t rt_byte_index_checked(int64_t index, int64_t length) {
  if (length != -1 && (length < 0 || index < 0 || index >= length))
    rt_fail(rt_alloc_string("err.index"),
            rt_alloc_string("byte access out of range"));
  return index;
}

/*
 * Machine-form trap-block entry: the shared bounds-trap block cannot know
 * which check failed, but the message is constant, so the block calls this
 * no-argument helper to produce the same panic as rt_bounds_check on every
 * backend instead of raising SIGILL from a bare ud2.
 */
void rt_bounds_trap(void) {
  rt_fail(rt_alloc_string("err.index"),
          rt_alloc_string("index_read out of range"));
}

int64_t rt_add(int64_t a, int64_t b) {
  /*
   * Float handles are pointer-shaped values and may have the integer tag bit
   * set.  Test the semantic float representation before the low-bit integer
   * fast path, otherwise boxed f64 operands are shifted as integers.
   */
  if (is_v_flt(a) || is_v_flt(b)) {
    MATH_STAT_INC(add_float);
    return rt_flt_add(a, b);
  }
  /*
   * Managed string pointers can have the low bit set, just like tagged
   * integers. Recognize them before the immediate-integer fast path so a
   * dynamic string addition cannot be reduced to pointer payload addition.
   */
  if (is_v_str(a) && is_v_str(b)) {
    MATH_STAT_INC(add_str);
    return rt_str_concat(a, b);
  }
  if ((a & 1) && (b & 1)) {
    int64_t av = a >> 1;
    int64_t bv = b >> 1;
    int64_t raw = 0;
    if (__builtin_add_overflow(av, bv, &raw) || !ny_small_int_fits_i64(raw)) {
      MATH_STAT_INC(bigint_promotions_add);
      MATH_STAT_INC(add_bigint);
      return rt_bigint_add(a, b);
    }
    MATH_STAT_INC(add_int_fast);
    return rt_tag_v(raw);
  }
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    MATH_STAT_INC(add_bigint);
    return rt_bigint_add(a, b);
  }

  if (is_any_ptr(a) && (b & 1)) {
    MATH_STAT_INC(add_ptr_int);
    if (is_v_flt_mapped(a))
      return rt_flt_add(a, b);
    return a + (b >> 1);
  }
  if ((a & 1) && is_any_ptr(b)) {
    MATH_STAT_INC(add_ptr_int);
    if (is_v_flt_mapped(b))
      return rt_flt_add(a, b);
    return b + (a >> 1);
  }
  int64_t a_tag = 0, b_tag = 0;
  if (rt_heap_tag_raw(a, &a_tag) && rt_heap_tag_raw(b, &b_tag) &&
      rt_is_list_tuple_tag(a_tag) && rt_is_list_tuple_tag(b_tag)) {
    return rt_seq_concat(a, b, a_tag, b_tag);
  }
  MATH_STAT_INC(add_other);
  return 1;
}

int64_t rt_sub(int64_t a, int64_t b) {
  if ((a & 1) && (b & 1)) {
    int64_t av = a >> 1;
    int64_t bv = b >> 1;
    int64_t raw = 0;
    if (__builtin_sub_overflow(av, bv, &raw) || !ny_small_int_fits_i64(raw)) {
      MATH_STAT_INC(bigint_promotions_sub);
      MATH_STAT_INC(sub_bigint);
      return rt_bigint_sub(a, b);
    }
    MATH_STAT_INC(sub_int_fast);
    return rt_tag_v(raw);
  }
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    MATH_STAT_INC(sub_bigint);
    return rt_bigint_sub(a, b);
  }
  if (is_any_ptr(a) && (b & 1)) {
    MATH_STAT_INC(sub_ptr_int);
    if (is_v_flt_mapped(a))
      return rt_flt_sub(a, b);
    return a - (b >> 1);
  }
  if (is_v_flt(a) || is_v_flt(b)) {
    MATH_STAT_INC(sub_float);
    return rt_flt_sub(a, b);
  }
  MATH_STAT_INC(sub_other);
  return 1;
}

int64_t rt_mul(int64_t a, int64_t b) {
  if ((a & 1) && (b & 1)) {
    int64_t av = a >> 1;
    int64_t bv = b >> 1;
    int64_t raw = 0;
    if (__builtin_mul_overflow(av, bv, &raw) || !ny_small_int_fits_i64(raw)) {
      MATH_STAT_INC(bigint_promotions_mul);
      MATH_STAT_INC(mul_bigint);
      return rt_bigint_mul(a, b);
    }
    MATH_STAT_INC(mul_int_fast);
    return rt_tag_v(raw);
  }
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    MATH_STAT_INC(mul_bigint);
    return rt_bigint_mul(a, b);
  }
  if (is_v_flt(a) || is_v_flt(b)) {
    MATH_STAT_INC(mul_float);
    return rt_flt_mul(a, b);
  }

  if (is_v_str(a) && (b & 1)) {
    MATH_STAT_INC(mul_str_repeat);
    int64_t count = b >> 1;
    if (count <= 0)
      return rt_alloc_string_len("", 0);
    const char *s_str = (const char *)(uintptr_t)a;
    int64_t s_len = (*(int64_t *)((char *)s_str - 16)) >> 1;
    if (s_len <= 0)
      return a;
    int64_t total_len = 0;
    if (__builtin_mul_overflow(s_len, count, &total_len) ||
        total_len > (INT64_MAX - 3) / 2)
      return 0;
    int64_t res = rt_malloc(((total_len + 1) << 1) | 1);
    if (!res)
      return 0;
    *(int64_t *)(uintptr_t)((char *)res - 8) = TAG_STR;
    *(int64_t *)(uintptr_t)((char *)res - 16) = (int64_t)((total_len << 1) | 1);
    char *res_str = (char *)(uintptr_t)res;
    for (int64_t i = 0; i < count; i++)
      memcpy(res_str + i * s_len, s_str, s_len);
    res_str[total_len] = '\0';
    return res;
  }
  if ((a & 1) && is_v_str(b)) {
    return rt_mul(b, a);
  }

  if (is_ptr(a) && (b & 1) && is_heap_ptr(a) &&
      *(int64_t *)((char *)(uintptr_t)a - 8) == TAG_LIST) {
    MATH_STAT_INC(mul_list_repeat);
    int64_t count = b >> 1;
    if (count <= 0)
      return rt_list_new(1);
    int64_t len_v = *(int64_t *)((char *)(uintptr_t)a + 0);
    int64_t l_len = is_int(len_v) ? (len_v >> 1) : len_v;
    if (l_len <= 0)
      return rt_list_new(1);
    int64_t total_len = 0;
    if (__builtin_mul_overflow(l_len, count, &total_len) ||
        total_len > (INT64_MAX - 64) / 8)
      return 0;
    int64_t res = rt_list_new((total_len << 1) | 1);
    if (!res)
      return 0;
    *(int64_t *)((char *)(uintptr_t)res + 0) = (total_len << 1) | 1;
    for (int64_t i = 0; i < count; i++) {
      memcpy((char *)(uintptr_t)res + 16 + i * l_len * 8,
             (char *)(uintptr_t)a + 16, l_len * 8);
    }
    return res;
  }
  if ((a & 1) && is_ptr(b) && is_heap_ptr(b) &&
      *(int64_t *)((char *)(uintptr_t)b - 8) == TAG_LIST) {
    return rt_mul(b, a);
  }

  MATH_STAT_INC(mul_other);
  return 1;
}

int64_t rt_div(int64_t a, int64_t b) {
  if ((a & 1) && (b & 1)) {
    int64_t bv = b >> 1;
    if (bv == 0) {
      MATH_STAT_INC(div_zero);
      return rt_division_by_zero();
    }
    MATH_STAT_INC(div_int_fast);
    return rt_tag_v((a >> 1) / bv);
  }
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    MATH_STAT_INC(div_bigint);
    return rt_bigint_div(a, b);
  }
  if (is_v_flt(a) || is_v_flt(b)) {
    MATH_STAT_INC(div_float);
    return rt_flt_div(a, b);
  }
  MATH_STAT_INC(div_other);
  return 1;
}

int64_t rt_mod(int64_t a, int64_t b) {
  if ((a & 1) && (b & 1)) {
    int64_t bv = b >> 1;
    if (bv == 0) {
      MATH_STAT_INC(mod_zero);
      return rt_modulo_by_zero();
    }
    MATH_STAT_INC(mod_int_fast);
    return rt_tag_v((a >> 1) % bv);
  }
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    MATH_STAT_INC(mod_bigint);
    return rt_bigint_mod(a, b);
  }
  MATH_STAT_INC(mod_other);
  return 1;
}

int64_t rt_eq(int64_t a, int64_t b) {
  if (a == b) {
    MATH_STAT_INC(eq_same);
    return NY_IMM_TRUE;
  }
  /*
   * Native typed buffers are ordinary sequence values, but their aligned
   * handles do not carry the managed pointer tag used by the legacy equality
   * path. Resolve them before scalar parity/pointer checks so every equality
   * entry point has the same structural semantics.
   */
  if (rt_magic_tbuf_elem_size(a) > 0 || rt_magic_tbuf_elem_size(b) > 0)
    return rt_any_eq(a, b);
  bool a_big = rt_is_bigint_obj(a);
  bool b_big = rt_is_bigint_obj(b);
  if (a_big || b_big) {
    if ((!a_big && !is_int(a)) || (!b_big && !is_int(b)))
      return NY_IMM_FALSE;
    MATH_STAT_INC(eq_bigint);
    return rt_bigint_cmp(a, b) == rt_tag_v(0) ? NY_IMM_TRUE : NY_IMM_FALSE;
  }
  if (is_v_flt(a) || is_v_flt(b)) {
    MATH_STAT_INC(eq_float);
    return rt_flt_eq(a, b);
  }
  if ((a & 1) != (b & 1)) {
    MATH_STAT_INC(eq_int_mixed);
    return NY_IMM_FALSE;
  }
  if (is_ptr(a) && is_ptr(b)) {
    if (a <= NY_IMM_FALSE || b <= NY_IMM_FALSE) {
      MATH_STAT_INC(eq_ptr);
      return NY_IMM_FALSE;
    }
    if (rt_is_complex_raw(a) || rt_is_complex_raw(b)) {
      MATH_STAT_INC(eq_float);
      return rt_complex_eq(a, b);
    }
    if (is_v_str(a) && is_v_str(b)) {
      MATH_STAT_INC(eq_str);
      uintptr_t la_p = (uintptr_t)a - 16;
      uintptr_t lb_p = (uintptr_t)b - 16;
      int64_t la_tagged = *(int64_t *)la_p;
      int64_t lb_tagged = *(int64_t *)lb_p;
      if (la_tagged != lb_tagged)
        return NY_IMM_FALSE;
      size_t la = (size_t)(la_tagged >> 1);
      if (la == 0)
        return NY_IMM_TRUE;
      return memcmp((const void *)(uintptr_t)a, (const void *)(uintptr_t)b,
                    la) == 0
                 ? NY_IMM_TRUE
                 : NY_IMM_FALSE;
    }
    int64_t a_tag = 0, b_tag = 0;
    if (rt_heap_tag_raw(a, &a_tag) && rt_heap_tag_raw(b, &b_tag) &&
        rt_is_seq_or_range(a, a_tag) && rt_is_seq_or_range(b, b_tag)) {
      int64_t la = rt_seq_or_range_len_raw(a, a_tag);
      int64_t lb = rt_seq_or_range_len_raw(b, b_tag);
      if (la != lb)
        return NY_IMM_FALSE;
      for (int64_t i = 0; i < la; i++) {
        if (rt_eq(rt_seq_or_range_item_raw(a, a_tag, i),
                  rt_seq_or_range_item_raw(b, b_tag, i)) != NY_IMM_TRUE)
          return NY_IMM_FALSE;
      }
      return NY_IMM_TRUE;
    }
    MATH_STAT_INC(eq_ptr);
  }
  MATH_STAT_INC(eq_other);
  return NY_IMM_FALSE;
}

static inline int rt_str_cmp3(int64_t a, int64_t b) {
  const char *sa = (const char *)(uintptr_t)a;
  const char *sb = (const char *)(uintptr_t)b;
  size_t la = (size_t)(*(int64_t *)((char *)sa - 16) >> 1);
  size_t lb = (size_t)(*(int64_t *)((char *)sb - 16) >> 1);
  size_t n = la < lb ? la : lb;
  if (n) {
    int cmp = memcmp(sa, sb, n);
    if (cmp != 0)
      return cmp;
  }
  if (la < lb)
    return -1;
  if (la > lb)
    return 1;
  return 0;
}

static inline int64_t rt_cmp3(int64_t a, int64_t b) {
  if ((a & 1) && (b & 1)) {
    MATH_STAT_INC(cmp_int_fast);
    int64_t da = a >> 1, db = b >> 1;
    return da < db ? -1 : da > db ? 1 : 0;
  }
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    MATH_STAT_INC(cmp_bigint);
    return rt_bigint_cmp(a, b) >> 1;
  }
  if (is_v_flt(a) || is_v_flt(b)) {
    MATH_STAT_INC(cmp_float);
    double da = rt_flt_unbox_double(a), db = rt_flt_unbox_double(b);
    return da < db ? -1 : da > db ? 1 : 0;
  }
  if (is_v_str(a) && is_v_str(b)) {
    MATH_STAT_INC(cmp_str);
    return rt_str_cmp3(a, b);
  }
  if (is_ptr(a) && is_ptr(b)) {
    MATH_STAT_INC(cmp_ptr);
    return a < b ? -1 : a > b ? 1 : 0;
  }
  MATH_STAT_INC(cmp_other);
  return 0;
}
int64_t rt_lt(int64_t a, int64_t b) {
  return rt_cmp3(a, b) < 0 ? NY_IMM_TRUE : NY_IMM_FALSE;
}
int64_t rt_le(int64_t a, int64_t b) {
  return rt_cmp3(a, b) <= 0 ? NY_IMM_TRUE : NY_IMM_FALSE;
}
int64_t rt_gt(int64_t a, int64_t b) {
  return rt_cmp3(a, b) > 0 ? NY_IMM_TRUE : NY_IMM_FALSE;
}
int64_t rt_ge(int64_t a, int64_t b) {
  return rt_cmp3(a, b) >= 0 ? NY_IMM_TRUE : NY_IMM_FALSE;
}

static int64_t rt_bitwise(int64_t a, int64_t b, unsigned op) {
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    if (op == 0)
      return rt_bigint_and(a, b);
    if (op == 1)
      return rt_bigint_or(a, b);
    return rt_bigint_xor(a, b);
  }
  int64_t av = is_int(a) ? rt_untag_v(a) : a;
  int64_t bv = is_int(b) ? rt_untag_v(b) : b;
  uint64_t bits = op == 0   ? (uint64_t)av & (uint64_t)bv
                  : op == 1 ? (uint64_t)av | (uint64_t)bv
                            : (uint64_t)av ^ (uint64_t)bv;
  int64_t raw;
  memcpy(&raw, &bits, sizeof(raw));
  if (ny_small_int_fits_i64(raw))
    return rt_tag_v(raw);
  int64_t aa = rt_bigint_from_i64_raw(av);
  int64_t bb = rt_bigint_from_i64_raw(bv);
  if (op == 0)
    return rt_bigint_and(aa, bb);
  if (op == 1)
    return rt_bigint_or(aa, bb);
  return rt_bigint_xor(aa, bb);
}
int64_t rt_and(int64_t a, int64_t b) { return rt_bitwise(a, b, 0); }
int64_t rt_or(int64_t a, int64_t b) { return rt_bitwise(a, b, 1); }
int64_t rt_xor(int64_t a, int64_t b) { return rt_bitwise(a, b, 2); }
int64_t rt_shl(int64_t a, int64_t b) {
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    int64_t shift = b;
    if (!rt_is_bigint_obj(a))
      a = rt_bigint_from_i64_raw(is_int(a) ? rt_untag_v(a) : a);
    return rt_bigint_shl(a, shift);
  }
  if ((a & 1) && (b & 1)) {
    int64_t av = a >> 1;
    int64_t bv = b >> 1;
    if (bv < 0)
      return a;
    if (bv < 64) {
      /*
       * Test the mathematical result before narrowing it.  The old unsigned
       * comparison accepted overflowing positive shifts (and could then
       * reinterpret the wrapped value as a tagged integer), which corrupted
       * both the high-bit and negative-boundary cases.
       */
      ny_i128 shifted = (ny_i128)av * ((ny_i128)1 << (unsigned)bv);
      if (shifted >= (ny_i128)NY_SMALL_INT_MIN &&
          shifted <= (ny_i128)NY_SMALL_INT_MAX)
        return rt_tag_v((int64_t)shifted);
    }
  }
  return rt_bigint_shl(a, b);
}

/*
 * Native NYIR passes typed shift operands as raw i64 values.  The public
 * `__shl` helper above is the tagged interpreter ABI, so keep this adapter at
 * the raw/dynamic boundary and promote only when the mathematical result no
 * longer fits the small-integer representation.
 */
int64_t rt_shl_raw(int64_t a, int64_t b) {
  /*
   * Native arithmetic uses raw scalar shifts, but a typed bigint operand is
   * still a heap handle.  Passing that handle through the raw shift path
   * shifts its address and loses the value (the 2^62 boundary exposed this).
   */
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    /*
     * The bigint shift entry point consumes the tagged dynamic shift ABI.
     */
    int64_t shift = rt_is_bigint_obj(b) ? b : rt_tag_v(b);
    return rt_bigint_shl(a, shift);
  }
  if (b < 0) {
    /*
     * A negative shift count leaves the value unchanged, and this raw NYIR
     * entry point must return the RAW scalar: boxing here handed callers
     * tagged 3 where the program compared against raw 1
     * ("negative shift count leaves value unchanged").
     */
    return a;
  }
  if (b < 64) {
    ny_i128 shifted = (ny_i128)a * ((ny_i128)1 << (unsigned)b);
    if (shifted >= (ny_i128)NY_SMALL_INT_MIN &&
        shifted <= (ny_i128)NY_SMALL_INT_MAX)
      return (int64_t)shifted;
  }
  return rt_bigint_shl(rt_bigint_from_i64_raw(a), rt_tag_v(b));
}

/*
 * Native scalar counterpart of the tagged __shr primitive.  NYIR carries
 * unboxed integers, so the tagged runtime entry cannot be used directly:
 * odd shift counts would be interpreted as tagged immediates.
 */
int64_t rt_bshr_raw(int64_t a, int64_t b) {
  if (b < 0)
    return a;
  if (b >= 64)
    return 0;
  return (int64_t)((uint64_t)a >> (unsigned)b);
}

/*
 * Raw NYIR counterpart of `>>`: arithmetic right shift using the low six
 * count bits, including for negative counts. Keep this aligned with the
 * NYIR folder and the machine SAR encoding.
 */
int64_t rt_shr_raw(int64_t a, int64_t b) {
  bool a_big = rt_is_bigint_obj(a);
  bool b_big = rt_is_bigint_obj(b);
  if (a_big || b_big) {
    int64_t lhs = a_big ? a : rt_bigint_from_i64_raw(a);
    int64_t rhs = b_big ? b : rt_bigint_from_i64_raw(b);
    return rt_bigint_shr(lhs, rhs);
  }
  unsigned count = ((unsigned)b) & 63u;
  uint64_t shifted = (uint64_t)a >> count;
  if (a < 0 && count > 0)
    shifted |= UINT64_MAX << (64u - count);
  int64_t result;
  memcpy(&result, &shifted, sizeof(result));
  return result;
}

int64_t rt_shr(int64_t a, int64_t b) {
  if (rt_is_bigint_obj(a) || rt_is_bigint_obj(b)) {
    /*
     * rt_bigint_shr consumes tagged integer counts (or a BigInt count). Keep
     * that ABI intact here; passing the untagged count turns 1 into zero.
     */
    int64_t shift = rt_is_bigint_obj(b) ? b : is_int(b) ? b : rt_tag_v(b);
    if (!rt_is_bigint_obj(a))
      a = rt_bigint_from_i64_raw(is_int(a) ? rt_untag_v(a) : a);
    return rt_bigint_shr(a, shift);
  }
  int64_t value = is_int(a) ? rt_untag_v(a) : a;
  int64_t shift = is_int(b) ? rt_untag_v(b) : b;
  if (shift < 0)
    return is_int(a) ? a : rt_tag_v(value);
  uint64_t shifted = shift >= 64 ? (value < 0 ? UINT64_MAX : 0)
                                 : (uint64_t)value >> (unsigned)shift;
  if (value < 0 && shift > 0 && shift < 64)
    shifted |= UINT64_MAX << (64 - (unsigned)shift);
  int64_t result;
  memcpy(&result, &shifted, sizeof(result));
  if (ny_small_int_fits_i64(result))
    return rt_tag_v(result);
  return rt_bigint_shr(rt_bigint_from_i64_raw(value), rt_tag_v(shift));
}
int64_t rt_not(int64_t a) {
  if (rt_is_bigint_obj(a))
    return rt_bigint_not(a);
  int64_t raw = is_int(a) ? rt_untag_v(a) : a;
  uint64_t bits = ~(uint64_t)raw;
  int64_t result;
  memcpy(&result, &bits, sizeof(result));
  if (ny_small_int_fits_i64(result))
    return rt_tag_v(result);
  return rt_bigint_not(rt_bigint_from_i64_raw(raw));
}

int64_t rt_flt_unbox_val(int64_t v) { return _rt_flt_unbox_val(v); }
