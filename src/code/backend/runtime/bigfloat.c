/*
 * BigFloat runtime: arbitrary-precision floating-point arithmetic
 * with tagged-value boxing, native operations, and NyValue interop.
 */
#include "base/common.h"
#include "code/backend/runtime/runtime.h"
#include "code/backend/runtime/shared.h"

#include <float.h>
#include <inttypes.h>
#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * Lazy libm bindings (libm_lazy.c): a direct ldexp/frexp call pins libm.so.6
 * into every AOT binary that links this member.
 */
double rt_big_ldexp(double x, int e);
double rt_big_frexp(double x, int *e);

typedef struct {
  int64_t sign;
  int64_t exp2;
  uint32_t precision;
  uint32_t words;
  uint64_t limb[];
} ny_bigfloat_t;

typedef struct {
  uint64_t *d;
  size_t n;
  size_t cap;
  /*
   * Default-precision arithmetic (including 256-bit sqrt radices) keeps its
   * temporary limbs on the stack. Magnitudes remain local and are never
   * transferred by structure copy.
   */
  uint64_t local[12];
} bf_mag_t;

static uint32_t bf_precision_clamp(int64_t p) {
  if (p < 32)
    p = 32;
  if (p > 1048576)
    p = 1048576;
  return (uint32_t)p;
}

static uint32_t bf_default_precision(void) {
  static _Atomic uint32_t cached = 0;
  uint32_t p = atomic_load_explicit(&cached, memory_order_relaxed);
  if (p)
    return p;
  const char *s = getenv("NYTRIX_BIGFLOAT_PRECISION");
  long v = 256;
  if (s && *s) {
    char *end = NULL;
    long x = strtol(s, &end, 10);
    if (end != s && !*end)
      v = x;
  }
  p = bf_precision_clamp(v);
  atomic_store_explicit(&cached, p, memory_order_relaxed);
  return p;
}

/*
 * Native wrappers receive raw scalar arguments, but stdlib calls may still
 * carry a tagged integer or an accidental dynamic pointer for the optional
 * precision argument.  Normalize that boundary before clamping.
 */
static int64_t bf_precision_arg(int64_t p) {
  /*
   * Native-call trampolines can accidentally pass a heap handle through this
   * scalar slot.  Check its magnitude before the tagged-int predicate: an odd
   * pointer can otherwise look like a tagged integer and decode to the
   * precision ceiling.  The maximum supported tagged precision is
   * (1048576 << 1) | 1.
   */
  if (p > 2097153 || p < -2097152)
    return (int64_t)bf_default_precision();
  if (is_int(p))
    return rt_untag_v(p);
  if (is_ptr(p) || p <= 0 || p > 1048576)
    return (int64_t)bf_default_precision();
  return p;
}

static _Atomic int g_bf_chunk0_fast_disabled = -1;

static __attribute__((noinline, cold)) bool rt_bf_chunk0_fast_init(void) {
  const char *env = getenv("NYTRIX_NO_BF_CHUNK0_FAST");
  int dis = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  atomic_store_explicit(&g_bf_chunk0_fast_disabled, dis, memory_order_relaxed);
  return dis != 0;
}

static inline __attribute__((always_inline)) bool
rt_bf_chunk0_fast_disabled(void) {
  /*
   * Invariant: chunk0 live bitmap entries with TAG_BIGFLOAT at -8 identify valid BigFloat objects without general registry lookup.
   */
  int cached = atomic_load_explicit(&g_bf_chunk0_fast_disabled,
                                    memory_order_relaxed);
  if (__builtin_expect(cached >= 0, 1))
    return cached != 0;
  return rt_bf_chunk0_fast_init();
}

static inline __attribute__((always_inline)) ny_bigfloat_t *bf_ptr(
    int64_t v) {
  if (!is_ptr(v))
    return NULL;
  if (!rt_bf_chunk0_fast_disabled()) {
    uintptr_t c_end =
        atomic_load_explicit(&g_rt_chunk0_end, memory_order_acquire);
    uintptr_t c_start =
        atomic_load_explicit(&g_rt_chunk0_start, memory_order_relaxed);
    uintptr_t p = (uintptr_t)v;
    if (__builtin_expect(p - c_start < c_end - c_start && !(p & 15u), 1)) {
      const _Atomic(uint8_t) *live = (const _Atomic(uint8_t) *)
          atomic_load_explicit(&g_rt_chunk0_live, memory_order_relaxed);
      if (atomic_load_explicit(&live[(p - c_start) >> 4],
                               memory_order_acquire) != 0) {
        return *(const int64_t *)(p - 8) == TAG_BIGFLOAT ? (ny_bigfloat_t *)p
                                                         : NULL;
      }
      return NULL;
    }
  }
  if (!is_heap_ptr(v))
    return NULL;
  if (*(const int64_t *)((const char *)(uintptr_t)v - 8) != TAG_BIGFLOAT)
    return NULL;
  return (ny_bigfloat_t *)(uintptr_t)v;
}

typedef struct {
  bool fast;
  uintptr_t start, span;
  const _Atomic(uint8_t) *live;
} bf_c0_t;

static inline __attribute__((always_inline)) void bf_c0_init(bf_c0_t *c) {
  c->fast = false;
  if (rt_bf_chunk0_fast_disabled())
    return;
  uintptr_t end =
      atomic_load_explicit(&g_rt_chunk0_end, memory_order_acquire);
  uintptr_t start =
      atomic_load_explicit(&g_rt_chunk0_start, memory_order_relaxed);
  if (end <= start)
    return;
  c->start = start;
  c->span = end - start;
  c->live = (const _Atomic(uint8_t) *)atomic_load_explicit(
      &g_rt_chunk0_live, memory_order_relaxed);
  c->fast = true;
}

static inline __attribute__((always_inline)) ny_bigfloat_t *
bf_ptr_ctx(int64_t v, const bf_c0_t *c) {
  if (!is_ptr(v))
    return NULL;
  if (c->fast) {
    uintptr_t p = (uintptr_t)v;
    if (__builtin_expect(p - c->start < c->span && !(p & 15u), 1)) {
      if (atomic_load_explicit(&c->live[(p - c->start) >> 4],
                               memory_order_acquire) != 0)
        return *(const int64_t *)(p - 8) == TAG_BIGFLOAT ? (ny_bigfloat_t *)p
                                                         : NULL;
      return NULL;
    }
  }
  return bf_ptr(v);
}

static inline __attribute__((always_inline)) size_t
bf_reuse_bytes_ctx(int64_t old, const bf_c0_t *c) {
  if (!old || (old & 15))
    return 0;
  if (c->fast) {
    uintptr_t p = (uintptr_t)old;
    if (__builtin_expect(p - c->start < c->span && g_rc_enabled == 0 &&
                             g_sh_cap == 0,
                         1)) {
      if (!atomic_load_explicit(&c->live[(p - c->start) >> 4],
                                memory_order_acquire))
        return 0;
      const char *base = (const char *)p - 32;
      if (*(const uint64_t *)base != NY_MAGIC1 ||
          *(const int64_t *)(base + 24) != TAG_BIGFLOAT ||
          *(const uint64_t *)(base + 16) != 0)
        return 0;
      size_t body = *(const uint64_t *)(base + 8);
      if (body & 1)
        body >>= 1;
      return body;
    }
  }
  return rt_temp_reuse_bytes_fast(old, TAG_BIGFLOAT);
}

static void mag_free(bf_mag_t *a) {
  if (!a)
    return;
  if (a->d != a->local)
    free(a->d);
  a->d = NULL;
  a->n = a->cap = 0;
}

static bool mag_reserve(bf_mag_t *a, size_t cap) {
  if (cap <= a->cap)
    return true;
  if (!a->d && cap <= sizeof(a->local) / sizeof(a->local[0])) {
    a->d = a->local;
    a->cap = sizeof(a->local) / sizeof(a->local[0]);
    return true;
  }
  size_t nc = a->cap ? a->cap : 4;
  while (nc < cap) {
    if (nc > SIZE_MAX / 2)
      return false;
    nc *= 2;
  }
  if (nc > SIZE_MAX / sizeof(*a->d))
    return false;
  uint64_t *p = a->d == a->local ? malloc(nc * sizeof(*p))
                                 : realloc(a->d, nc * sizeof(*p));
  if (!p)
    return false;
  if (a->d == a->local)
    memcpy(p, a->local, a->cap * sizeof(*p));
  memset(p + a->cap, 0, (nc - a->cap) * sizeof(*p));
  a->d = p;
  a->cap = nc;
  return true;
}

static void mag_trim(bf_mag_t *a) {
  while (a->n && a->d[a->n - 1] == 0)
    a->n--;
}

static unsigned bf_clz64(uint64_t x) {
#if defined(__GNUC__) || defined(__clang__)
  return x ? (unsigned)__builtin_clzll(x) : 64u;
#else
  unsigned n = 0;
  if (!x)
    return 64;
  while (!(x & (UINT64_C(1) << 63))) {
    x <<= 1;
    n++;
  }
  return n;
#endif
}

static size_t mag_bitlen(const bf_mag_t *a) {
  if (!a || !a->n)
    return 0;
  return (a->n - 1) * 64 + 64 - bf_clz64(a->d[a->n - 1]);
}

static bool mag_copy(bf_mag_t *dst, const uint64_t *src, size_t n) {
  if (!mag_reserve(dst, n + 2))
    return false;
  if (n)
    memcpy(dst->d, src, n * sizeof(*src));
  dst->n = n;
  mag_trim(dst);
  return true;
}

static int mag_cmp(const bf_mag_t *a, const bf_mag_t *b) {
  if (a->n != b->n)
    return a->n < b->n ? -1 : 1;
  for (size_t i = a->n; i-- > 0;) {
    if (a->d[i] != b->d[i])
      return a->d[i] < b->d[i] ? -1 : 1;
  }
  return 0;
}

static bool mag_get_bit(const bf_mag_t *a, size_t bit) {
  size_t w = bit >> 6;
  return w < a->n && ((a->d[w] >> (bit & 63)) & 1u);
}

static bool mag_any_low(const bf_mag_t *a, size_t bits) {
  if (!bits)
    return false;
  size_t whole = bits >> 6;
  size_t rem = bits & 63;
  size_t lim = whole < a->n ? whole : a->n;
  for (size_t i = 0; i < lim; ++i)
    if (a->d[i])
      return true;
  if (rem && whole < a->n) {
    uint64_t mask = rem == 64 ? UINT64_MAX : ((UINT64_C(1) << rem) - 1);
    if (a->d[whole] & mask)
      return true;
  }
  return false;
}

static bool mag_shl(bf_mag_t *a, size_t bits) {
  if (!a->n || !bits)
    return true;
  size_t ws = bits >> 6;
  unsigned bs = (unsigned)(bits & 63);
  size_t old = a->n;
  size_t need = old + ws + (bs ? 1 : 0);
  if (!mag_reserve(a, need + 1))
    return false;
  if (ws) {
    memmove(a->d + ws, a->d, old * sizeof(*a->d));
    memset(a->d, 0, ws * sizeof(*a->d));
  }
  a->n = old + ws;
  if (bs) {
    uint64_t carry = 0;
    for (size_t i = ws; i < a->n; ++i) {
      uint64_t x = a->d[i];
      a->d[i] = (x << bs) | carry;
      carry = x >> (64 - bs);
    }
    if (carry)
      a->d[a->n++] = carry;
  }
  return true;
}

static bool mag_shr_jam(bf_mag_t *a, size_t bits) {
  if (!a->n || !bits)
    return false;
  bool jam = mag_any_low(a, bits);
  size_t ws = bits >> 6;
  unsigned bs = (unsigned)(bits & 63);
  if (ws >= a->n) {
    a->n = jam ? 1 : 0;
    if (jam)
      a->d[0] = 1;
    return jam;
  }
  if (ws) {
    memmove(a->d, a->d + ws, (a->n - ws) * sizeof(*a->d));
    a->n -= ws;
  }
  if (bs) {
    uint64_t carry = 0;
    for (size_t i = a->n; i-- > 0;) {
      uint64_t x = a->d[i];
      a->d[i] = (x >> bs) | carry;
      carry = x << (64 - bs);
    }
  }
  mag_trim(a);
  if (jam) {
    if (!a->n) {
      a->n = 1;
      a->d[0] = 1;
    } else {
      a->d[0] |= 1;
    }
  }
  return jam;
}

static void mag_shr_plain(bf_mag_t *a, size_t bits) {
  if (!a->n || !bits)
    return;
  size_t ws = bits >> 6;
  unsigned bs = (unsigned)(bits & 63);
  if (ws >= a->n) {
    a->n = 0;
    return;
  }
  if (ws) {
    memmove(a->d, a->d + ws, (a->n - ws) * sizeof(*a->d));
    a->n -= ws;
  }
  if (bs) {
    uint64_t carry = 0;
    for (size_t i = a->n; i-- > 0;) {
      uint64_t x = a->d[i];
      a->d[i] = (x >> bs) | carry;
      carry = x << (64 - bs);
    }
  }
  mag_trim(a);
}

static bool mag_add_one(bf_mag_t *a) {
  if (!a->n) {
    if (!mag_reserve(a, 1))
      return false;
    a->d[0] = 1;
    a->n = 1;
    return true;
  }
  for (size_t i = 0; i < a->n; ++i) {
    if (++a->d[i])
      return true;
  }
  if (!mag_reserve(a, a->n + 1))
    return false;
  a->d[a->n++] = 1;
  return true;
}

static bool mag_add(bf_mag_t *out, const bf_mag_t *a, const bf_mag_t *b) {
  size_t n = a->n > b->n ? a->n : b->n;
  if (!mag_reserve(out, n + 1))
    return false;
  uint64_t carry = 0;
  for (size_t i = 0; i < n; ++i) {
    uint64_t av = i < a->n ? a->d[i] : 0;
    uint64_t bv = i < b->n ? b->d[i] : 0;
    uint64_t s = av + bv;
    uint64_t c1 = s < av;
    uint64_t t = s + carry;
    uint64_t c2 = t < s;
    out->d[i] = t;
    carry = c1 | c2;
  }
  out->n = n;
  if (carry)
    out->d[out->n++] = carry;
  return true;
}

static bool mag_sub(bf_mag_t *out, const bf_mag_t *a, const bf_mag_t *b) {
  if (mag_cmp(a, b) < 0)
    return false;
  if (!mag_reserve(out, a->n + 1))
    return false;
  uint64_t borrow = 0;
  for (size_t i = 0; i < a->n; ++i) {
    uint64_t av = a->d[i];
    uint64_t bv = i < b->n ? b->d[i] : 0;
    uint64_t t = av - bv;
    uint64_t b1 = av < bv;
    uint64_t r = t - borrow;
    uint64_t b2 = t < borrow;
    out->d[i] = r;
    borrow = b1 | b2;
  }
  out->n = a->n;
  mag_trim(out);
  return borrow == 0;
}

static bool mag_mul(bf_mag_t *out, const bf_mag_t *a, const bf_mag_t *b) {
  if (!a->n || !b->n) {
    out->n = 0;
    return true;
  }
  size_t n = a->n + b->n;
  if (!mag_reserve(out, n + 1))
    return false;
  memset(out->d, 0, (n + 1) * sizeof(*out->d));
#if defined(__SIZEOF_INT128__)
  for (size_t i = 0; i < a->n; ++i) {
    __uint128_t carry = 0;
    for (size_t j = 0; j < b->n; ++j) {
      __uint128_t z = (__uint128_t)a->d[i] * b->d[j] + out->d[i + j] + carry;
      out->d[i + j] = (uint64_t)z;
      carry = z >> 64;
    }
    size_t k = i + b->n;
    while (carry) {
      __uint128_t z = (__uint128_t)out->d[k] + carry;
      out->d[k++] = (uint64_t)z;
      carry = z >> 64;
    }
  }
#else
  for (size_t i = 0; i < a->n; ++i) {
    uint64_t carry = 0;
    for (size_t j = 0; j < b->n; ++j) {
      uint64_t a0 = (uint32_t)a->d[i], a1 = a->d[i] >> 32;
      uint64_t b0 = (uint32_t)b->d[j], b1 = b->d[j] >> 32;
      uint64_t p0 = a0 * b0;
      uint64_t p1 = a0 * b1;
      uint64_t p2 = a1 * b0;
      uint64_t p3 = a1 * b1;
      uint64_t mid = (p0 >> 32) + (uint32_t)p1 + (uint32_t)p2;
      uint64_t lo = (p0 & UINT32_MAX) | (mid << 32);
      uint64_t hi = p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32);
      uint64_t x = out->d[i + j];
      uint64_t y = lo + x;
      hi += y < lo;
      uint64_t z = y + carry;
      hi += z < y;
      out->d[i + j] = z;
      carry = hi;
    }
    out->d[i + b->n] += carry;
  }
#endif
  out->n = n + 1;
  mag_trim(out);
  return true;
}

#if defined(__SIZEOF_INT128__)
static inline uint64_t bf_div_u128_u64(uint64_t high, uint64_t low,
                                       uint64_t denominator,
                                       uint64_t *remainder) {
#if defined(__x86_64__) && !defined(_WIN32) &&                                 \
    (defined(__GNUC__) || defined(__clang__))
  uint64_t quotient = low;
  uint64_t rem = high;
  __asm__ volatile("divq %[denominator]"
                   : "+&a"(quotient), "+&d"(rem)
                   : [denominator] "r"(denominator)
                   : "cc");
  *remainder = rem;
  return quotient;
#else
  __uint128_t cur = ((__uint128_t)high << 64) | low;
  *remainder = (uint64_t)(cur % denominator);
  return (uint64_t)(cur / denominator);
#endif
}

/*
 * floor((2^128 - 1) / d) - 2^64 for a normalized d, cached per thread for the
 * last divisor: repeated division by one value skips the hardware divide
 * (d has its top bit set, so the zero initial key never matches).
 */
static inline uint64_t bf_reciprocal_cached(uint64_t d) {
  static _Thread_local uint64_t last_d, last_inv;
  if (d == last_d)
    return last_inv;
  uint64_t rem = 0;
  uint64_t inv = bf_div_u128_u64(~d, UINT64_MAX, d, &rem);
  last_d = d;
  last_inv = inv;
  return inv;
}

#else
static size_t mag_to_u32(const bf_mag_t *a, uint32_t *out) {
  size_t n = 0;
  for (size_t i = 0; i < a->n; ++i) {
    out[n++] = (uint32_t)a->d[i];
    out[n++] = (uint32_t)(a->d[i] >> 32);
  }
  while (n && out[n - 1] == 0)
    n--;
  return n;
}

static unsigned bf_clz32(uint32_t x) {
#if defined(__GNUC__) || defined(__clang__)
  return x ? (unsigned)__builtin_clz(x) : 32u;
#else
  unsigned n = 0;
  if (!x)
    return 32;
  while (!(x & UINT32_C(0x80000000))) {
    x <<= 1;
    n++;
  }
  return n;
#endif
}
#endif

/*
 * Rounding needs only whether the exact quotient had a remainder.
 */
static bool mag_div(bf_mag_t *q, bool *inexact, const bf_mag_t *u,
                    const bf_mag_t *v) {
  if (!v->n)
    return false;
  if (mag_cmp(u, v) < 0) {
    q->n = 0;
    *inexact = u->n != 0;
    return true;
  }
#if defined(__SIZEOF_INT128__)
  if (v->n == 1) {
    uint64_t divisor = v->d[0];
    if (!divisor || !mag_reserve(q, u->n))
      return false;
    uint64_t rem = 0;
    for (size_t i = u->n; i > 0; --i) {
      uint64_t limb = u->d[i - 1];
      if (rem == 0 && limb < divisor) {
        q->d[i - 1] = 0;
        rem = limb;
      } else {
        q->d[i - 1] = bf_div_u128_u64(rem, limb, divisor, &rem);
      }
    }
    q->n = u->n;
    mag_trim(q);
    *inexact = rem != 0;
    return true;
  }
  /*
   * Base-2^64 Knuth Algorithm D directly on uint64_t limbs. Keeps ordinary
   * precisions (up to 2048-bit) on the stack and uses hardware DIVQ on x86_64.
   */
  size_t n = v->n;
  size_t un_len = u->n;
  size_t m = un_len - n;
  if (!mag_reserve(q, m + 1))
    return false;
  enum { BF_DIV64_VN_LOCAL = 32, BF_DIV64_UN_LOCAL = 65 };
  uint64_t vn_local[BF_DIV64_VN_LOCAL];
  uint64_t un_local[BF_DIV64_UN_LOCAL];
  bool local_ws = n <= BF_DIV64_VN_LOCAL && un_len + 1 <= BF_DIV64_UN_LOCAL;
  uint64_t *vn = local_ws ? vn_local : malloc(n * sizeof(*vn));
  uint64_t *un = local_ws ? un_local : malloc((un_len + 1) * sizeof(*un));
  if (!vn || !un) {
    if (!local_ws) {
      free(vn);
      free(un);
    }
    return false;
  }
  unsigned s = bf_clz64(v->d[n - 1]);
  if (s == 0) {
    memcpy(vn, v->d, n * sizeof(*vn));
    memcpy(un, u->d, un_len * sizeof(*un));
    un[un_len] = 0;
  } else {
    uint64_t carry = 0;
    for (size_t i = 0; i < n; ++i) {
      uint64_t x = v->d[i];
      vn[i] = (x << s) | carry;
      carry = x >> (64u - s);
    }
    carry = 0;
    for (size_t i = 0; i < un_len; ++i) {
      uint64_t x = u->d[i];
      un[i] = (x << s) | carry;
      carry = x >> (64u - s);
    }
    un[un_len] = carry;
  }
  uint64_t divisor = vn[n - 1];
  bool use_preinv = m >= 2u;
  uint64_t inv = 0;
  if (use_preinv)
    inv = bf_reciprocal_cached(divisor);
  for (size_t jj = m + 1; jj-- > 0;) {
    size_t j = jj;
    uint64_t qhat, rhat;
    bool rhat_carried = false;
    if (un[j + n] == divisor) {
      qhat = UINT64_MAX;
      rhat = un[j + n - 1] + divisor;
      rhat_carried = rhat < divisor;
    } else if (use_preinv) {
      qhat = rt_mg_div2by1(un[j + n], un[j + n - 1], divisor, inv, &rhat);
    } else {
      qhat = bf_div_u128_u64(un[j + n], un[j + n - 1], divisor, &rhat);
    }
    if (!rhat_carried) {
      while ((__uint128_t)qhat * vn[n - 2] >
             ((__uint128_t)rhat << 64) + un[j + n - 2]) {
        --qhat;
        uint64_t old = rhat;
        rhat += divisor;
        if (rhat < old)
          break;
      }
    }
    if (qhat) {
      uint64_t borrow = 0;
      for (size_t i = 0; i < n; ++i) {
        __uint128_t prod = (__uint128_t)qhat * vn[i] + borrow;
        uint64_t low = (uint64_t)prod;
        uint64_t old = un[j + i];
        un[j + i] = old - low;
        borrow = (uint64_t)(prod >> 64) + (old < low);
      }
      bool neg = un[j + n] < borrow;
      un[j + n] -= borrow;
      if (neg) {
        --qhat;
        uint64_t carry = 0;
        for (size_t i = 0; i < n; ++i) {
          __uint128_t sum = (__uint128_t)un[j + i] + vn[i] + carry;
          un[j + i] = (uint64_t)sum;
          carry = (uint64_t)(sum >> 64);
        }
        un[j + n] += carry;
      }
    }
    q->d[j] = qhat;
  }
  q->n = m + 1;
  mag_trim(q);
  /*
   * Normalizing multiplies the remainder by 2^s; zero is unchanged.
   */
  uint64_t sticky = 0;
  for (size_t i = 0; i < n; ++i)
    sticky |= un[i];
  *inexact = sticky != 0;
  if (!local_ws) {
    free(vn);
    free(un);
  }
  return true;
#else
  /*
   * Portable base-2^32 fallback for targets without __uint128_t.
   */
  enum { BF_DIV_LOCAL_WORDS = 64 };
  uint32_t uu_local[BF_DIV_LOCAL_WORDS];
  uint32_t vv_local[BF_DIV_LOCAL_WORDS];
  uint32_t qq_local[BF_DIV_LOCAL_WORDS];
  uint32_t vnorm_local[BF_DIV_LOCAL_WORDS];
  uint32_t unorm_local[BF_DIV_LOCAL_WORDS];
  if (u->n > (SIZE_MAX - 4) / 2 || v->n > (SIZE_MAX - 3) / 2)
    return false;
  size_t un_cap = u->n * 2 + 2;
  size_t vn_cap = v->n * 2 + 2;
  if (un_cap + 2 > SIZE_MAX / sizeof(*uu_local) ||
      vn_cap + 1 > SIZE_MAX / sizeof(*vv_local))
    return false;
  bool local_workspace =
      un_cap + 2 <= BF_DIV_LOCAL_WORDS && vn_cap + 1 <= BF_DIV_LOCAL_WORDS &&
      u->n * 2 + 2 <= BF_DIV_LOCAL_WORDS && v->n * 2 <= BF_DIV_LOCAL_WORDS;
  uint32_t *uu = uu_local;
  uint32_t *vv = vv_local;
  uint32_t *qq = NULL;
  uint32_t *vnorm = NULL;
  uint32_t *unorm = NULL;
  if (!local_workspace) {
    uu = calloc(un_cap + 2, sizeof(*uu));
    vv = calloc(vn_cap + 1, sizeof(*vv));
  }
  if (!uu || !vv) {
    if (!local_workspace) {
      free(uu);
      free(vv);
      free(qq);
      free(vnorm);
      free(unorm);
    }
    return false;
  }
  size_t un = mag_to_u32(u, uu);
  size_t vn = mag_to_u32(v, vv);
  if (!vn) {
    if (!local_workspace) {
      free(uu);
      free(vv);
      free(qq);
      free(vnorm);
      free(unorm);
    }
    return false;
  }
  size_t qn = un - vn + 1;
  if (qn == SIZE_MAX || qn + 1 > SIZE_MAX / sizeof(*qq_local) ||
      vn > SIZE_MAX / sizeof(*vnorm_local) || un == SIZE_MAX ||
      un + 1 > SIZE_MAX / sizeof(*unorm_local))
    goto div_allocation_failed;
  if (local_workspace) {
    qq = qq_local;
    vnorm = vnorm_local;
    unorm = unorm_local;
  } else {
    qq = malloc(qn * sizeof(*qq));
    vnorm = malloc(vn * sizeof(*vnorm));
    unorm = malloc((un + 1) * sizeof(*unorm));
  }
  if (!qq || !vnorm || !unorm) {
    goto div_allocation_failed;
  }
  unsigned s = bf_clz32(vv[vn - 1]);
  uint32_t carry = 0;
  for (size_t i = 0; i < vn; ++i) {
    uint64_t x = ((uint64_t)vv[i] << s) | carry;
    vnorm[i] = (uint32_t)x;
    carry = (uint32_t)(x >> 32);
  }
  carry = 0;
  for (size_t i = 0; i < un; ++i) {
    uint64_t x = ((uint64_t)uu[i] << s) | carry;
    unorm[i] = (uint32_t)x;
    carry = (uint32_t)(x >> 32);
  }
  unorm[un] = carry;
  const uint64_t B = UINT64_C(1) << 32;
  for (size_t jj = qn; jj-- > 0;) {
    size_t j = jj;
    uint64_t num = ((uint64_t)unorm[j + vn] << 32) | unorm[j + vn - 1];
    uint64_t qhat = num / vnorm[vn - 1];
    uint64_t rhat = num % vnorm[vn - 1];
    if (qhat >= B) {
      qhat = B - 1;
      rhat += vnorm[vn - 1];
    }
    if (vn > 1) {
      while (rhat < B &&
             qhat * vnorm[vn - 2] > (rhat << 32) + unorm[j + vn - 2]) {
        qhat--;
        rhat += vnorm[vn - 1];
        if (rhat >= B)
          break;
      }
    }
    uint64_t k = 0;
    uint64_t borrow = 0;
    for (size_t i = 0; i < vn; ++i) {
      uint64_t p = qhat * vnorm[i] + k;
      k = p >> 32;
      uint64_t sub = (uint32_t)p + borrow;
      uint32_t old = unorm[j + i];
      unorm[j + i] = (uint32_t)(old - sub);
      borrow = old < sub;
    }
    uint64_t subtop = k + borrow;
    uint32_t oldtop = unorm[j + vn];
    unorm[j + vn] = (uint32_t)(oldtop - subtop);
    bool negative = oldtop < subtop;
    if (negative) {
      qhat--;
      uint64_t addcarry = 0;
      for (size_t i = 0; i < vn; ++i) {
        uint64_t z = (uint64_t)unorm[j + i] + vnorm[i] + addcarry;
        unorm[j + i] = (uint32_t)z;
        addcarry = z >> 32;
      }
      unorm[j + vn] = (uint32_t)(unorm[j + vn] + addcarry);
    }
    qq[j] = (uint32_t)qhat;
  }
  size_t qwords = (qn + 1) / 2;
  if (!mag_reserve(q, qwords + 1)) {
    goto div_allocation_failed;
  }
  for (size_t i = 0; i < qn / 2; ++i)
    q->d[i] = qq[2 * i] | ((uint64_t)qq[2 * i + 1] << 32);
  if (qn & 1)
    q->d[qwords - 1] = qq[qn - 1];
  q->n = qwords;
  mag_trim(q);
  /*
   * Normalizing multiplies the remainder by 2^s; zero is unchanged.
   */
  uint32_t sticky = 0;
  for (size_t i = 0; i < vn; ++i)
    sticky |= unorm[i];
  *inexact = sticky != 0;
  if (!local_workspace) {
    free(uu);
    free(vv);
    free(qq);
    free(vnorm);
    free(unorm);
  }
  return true;

div_allocation_failed:
  if (!local_workspace) {
    free(uu);
    free(vv);
    free(qq);
    free(vnorm);
    free(unorm);
  }
  return false;
#endif
}

/*
 * Result storage: `dst` when it is a dead BigFloat temporary with room (the
 * rt_bigfloat_*_into entries), else a fresh allocation.
 */
static inline __attribute__((always_inline)) int64_t
bf_out_alloc(size_t bytes, int64_t dst, size_t dst_bytes) {
  if (dst && bytes <= dst_bytes)
    return dst;
  return rt_malloc_uninit((int64_t)bytes);
}

static inline __attribute__((always_inline)) int64_t
bf_alloc_zero_dst(uint32_t precision, int64_t dst, size_t dst_bytes) {
  size_t bytes = sizeof(ny_bigfloat_t) + sizeof(uint64_t);
  int64_t p = bf_out_alloc(bytes, dst, dst_bytes);
  if (!p)
    return 0;
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_BIGFLOAT;
  ny_bigfloat_t *z = (ny_bigfloat_t *)(uintptr_t)p;
  z->sign = 0;
  z->exp2 = 0;
  z->precision = precision;
  z->words = 0;
  return p;
}

static bool bf_mag_round_norm(bf_mag_t *m, int64_t *exp2, uint32_t precision) {
  mag_trim(m);
  if (!m->n)
    return true;
  size_t bits = mag_bitlen(m);
  if (bits > precision) {
    size_t drop = bits - precision;
    bool guard = mag_get_bit(m, drop - 1);
    bool sticky = drop > 1 && mag_any_low(m, drop - 1);
    bool lsb = mag_get_bit(m, drop);
    mag_shr_plain(m, drop);
    *exp2 += (int64_t)drop;
    if (guard && (sticky || lsb)) {
      if (!mag_add_one(m))
        return false;
      if (mag_bitlen(m) > precision) {
        mag_shr_plain(m, 1);
        (*exp2)++;
      }
    }
  } else if (bits < precision) {
    size_t shift = precision - bits;
    if (!mag_shl(m, shift))
      return false;
    *exp2 -= (int64_t)shift;
  }
  mag_trim(m);
  return true;
}

static int64_t bf_alloc_from_mag_dst(int sign, int64_t exp2, bf_mag_t *m,
                                     uint32_t precision, int64_t dst,
                                     size_t dst_bytes) {
  mag_trim(m);
  if (!m->n || sign == 0)
    return bf_alloc_zero_dst(precision, dst, dst_bytes);
  if (!bf_mag_round_norm(m, &exp2, precision))
    return 0;
  size_t bytes = sizeof(ny_bigfloat_t) + m->n * sizeof(uint64_t);
  /*
   * All object fields and live limbs are written before publishing it.
   */
  int64_t p = bf_out_alloc(bytes, dst, dst_bytes);
  if (!p)
    return 0;
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_BIGFLOAT;
  ny_bigfloat_t *x = (ny_bigfloat_t *)(uintptr_t)p;
  x->sign = sign < 0 ? -1 : 1;
  x->exp2 = exp2;
  x->precision = precision;
  x->words = (uint32_t)m->n;
  memcpy(x->limb, m->d, m->n * sizeof(uint64_t));
  return p;
}

static int64_t bf_alloc_from_mag(int sign, int64_t exp2, bf_mag_t *m,
                                 uint32_t precision) {
  return bf_alloc_from_mag_dst(sign, exp2, m, precision, 0, 0);
}

static inline __attribute__((always_inline)) int64_t
bf_from_u64_raw_dst(uint64_t mag, int sign, int64_t exp2, uint32_t precision,
                    int64_t dst, size_t dst_bytes) {
  if (!mag || sign == 0)
    return bf_alloc_zero_dst(precision, dst, dst_bytes);

  unsigned lz = bf_clz64(mag);
  size_t bits = 64u - lz;
  if (precision >= bits) {
    /*
     * Normalize exact values directly into final storage.
     */
    size_t words = ((size_t)precision + 63u) / 64u;
    size_t shift = (size_t)precision - bits;
    size_t bytes = sizeof(ny_bigfloat_t) + words * sizeof(uint64_t);
    int64_t p = bf_out_alloc(bytes, dst, dst_bytes);
    if (!p)
      return 0;

    *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_BIGFLOAT;
    ny_bigfloat_t *x = (ny_bigfloat_t *)(uintptr_t)p;
    x->sign = sign < 0 ? -1 : 1;
    x->exp2 = exp2 - (int64_t)shift;
    x->precision = precision;
    x->words = (uint32_t)words;
    if (__builtin_expect(precision == 256u, 1)) {
      x->limb[0] = 0;
      x->limb[1] = 0;
      x->limb[2] = 0;
      x->limb[3] = mag << lz;
      return p;
    }
    size_t word_shift = shift / 64u;
    unsigned bit_shift = (unsigned)(shift % 64u);
    memset(x->limb, 0, words * sizeof(uint64_t));
    x->limb[word_shift] = mag << bit_shift;
    if (bit_shift && word_shift + 1 < words)
      x->limb[word_shift + 1] = mag >> (64u - bit_shift);
    return p;
  }

  bf_mag_t m = {0};
  if (!mag_reserve(&m, 2))
    return 0;
  m.d[0] = mag;
  m.n = 1;
  int64_t out = bf_alloc_from_mag_dst(sign, exp2, &m, precision, dst, dst_bytes);
  mag_free(&m);
  return out;
}

static int64_t bf_from_u64_raw(uint64_t mag, int sign, int64_t exp2,
                               uint32_t precision) {
  return bf_from_u64_raw_dst(mag, sign, exp2, precision, 0, 0);
}

static inline __attribute__((always_inline)) int64_t
bf_from_u64_256_dst(uint64_t mag, int sign, int64_t exp2, int64_t dst,
                    size_t dst_bytes) {
  if (!mag || sign == 0)
    return bf_alloc_zero_dst(256u, dst, dst_bytes);
  unsigned lz = bf_clz64(mag);
  size_t bytes = sizeof(ny_bigfloat_t) + 4u * sizeof(uint64_t);
  int64_t p = bf_out_alloc(bytes, dst, dst_bytes);
  if (!p)
    return 0;
  *(int64_t *)((char *)(uintptr_t)p - 8) = TAG_BIGFLOAT;
  ny_bigfloat_t *x = (ny_bigfloat_t *)(uintptr_t)p;
  x->sign = sign < 0 ? -1 : 1;
  x->exp2 = exp2 - (int64_t)(256u - (64u - lz));
  x->precision = 256u;
  x->words = 4u;
  x->limb[0] = 0;
  x->limb[1] = 0;
  x->limb[2] = 0;
  x->limb[3] = mag << lz;
  return p;
}

static __attribute__((noinline)) int64_t
bf_from_u64_generic_dst(uint64_t mag, int sign, int64_t exp2, uint32_t p,
                        int64_t dst, size_t dst_bytes) {
  return bf_from_u64_raw_dst(mag, sign, exp2, p, dst, dst_bytes);
}

static int64_t bf_clone_prec_shift_dst(const ny_bigfloat_t *x, uint32_t precision,
                                       int64_t exp2_shift, int64_t dst,
                                       size_t dst_bytes) {
  bf_mag_t m = {0};
  if (!mag_copy(&m, x->limb, x->words))
    return 0;
  int64_t out = bf_alloc_from_mag_dst((int)x->sign, x->exp2 + exp2_shift, &m,
                                      precision, dst, dst_bytes);
  mag_free(&m);
  return out;
}

static int64_t bf_clone_prec_shift(const ny_bigfloat_t *x, uint32_t precision,
                                   int64_t exp2_shift) {
  return bf_clone_prec_shift_dst(x, precision, exp2_shift, 0, 0);
}

static int64_t bf_clone_prec(const ny_bigfloat_t *x, uint32_t precision) {
  return bf_clone_prec_shift(x, precision, 0);
}

static int64_t bf_from_value_raw(int64_t v, uint32_t precision) {
  ny_bigfloat_t *bf = bf_ptr(v);
  if (bf)
    return bf_clone_prec(bf, precision);
  if (is_int(v)) {
    int64_t raw = rt_untag_v(v);
    uint64_t mag = raw < 0 ? (uint64_t)(-(raw + 1)) + 1 : (uint64_t)raw;
    return bf_from_u64_raw(mag, raw < 0 ? -1 : raw > 0, 0, precision);
  }
  if (is_v_flt(v)) {
    double d = rt_flt_unbox_double(v);
    if (!isfinite(d) || d == 0.0)
      return bf_from_u64_raw(0, 0, 0, precision);
    int e = 0;
    double f = rt_big_frexp(fabs(d), &e);
    uint64_t mant = (uint64_t)rt_big_ldexp(f, 53);
    return bf_from_u64_raw(mant, signbit(d) ? -1 : 1, e - 53, precision);
  }
  if (is_ptr(v) && is_heap_ptr(v) &&
      *(int64_t *)((char *)(uintptr_t)v - 8) == TAG_BIGINT) {
    int sign = (int)rt_untag_v(*(int64_t *)(uintptr_t)((char *)v + 0));
    int64_t words = rt_untag_v(*(int64_t *)(uintptr_t)((char *)v + 8));
    if (words < 0)
      return 0;
    bf_mag_t m = {0};
    if (!mag_copy(&m, (const uint64_t *)((char *)(uintptr_t)v + 16),
                  (size_t)words))
      return 0;
    int64_t out = bf_alloc_from_mag(sign, 0, &m, precision);
    mag_free(&m);
    return out;
  }
  return bf_from_u64_raw(0, 0, 0, precision);
}

static int bf_cmp_obj(const ny_bigfloat_t *a, const ny_bigfloat_t *b) {
  if (a->sign != b->sign)
    return a->sign < b->sign ? -1 : 1;
  if (!a->sign)
    return 0;
  int dir = a->sign < 0 ? -1 : 1;
  int64_t atop = a->exp2 + (int64_t)a->precision;
  int64_t btop = b->exp2 + (int64_t)b->precision;
  if (atop != btop)
    return (atop < btop ? -1 : 1) * dir;
  uint32_t p = a->precision > b->precision ? a->precision : b->precision;
  bf_mag_t am = {0}, bm = {0};
  if (!mag_copy(&am, a->limb, a->words) || !mag_copy(&bm, b->limb, b->words)) {
    mag_free(&am);
    mag_free(&bm);
    return 0;
  }
  if (p > a->precision)
    mag_shl(&am, p - a->precision);
  if (p > b->precision)
    mag_shl(&bm, p - b->precision);
  int c = mag_cmp(&am, &bm) * dir;
  mag_free(&am);
  mag_free(&bm);
  return c;
}

/*
 * Decode a BigFloat only when its represented value is an exact int64.  The
 * mantissa is stored normalized to `precision`, so integral inputs commonly
 * have many low zero bits that cancel a negative exp2.  This fast path lets
 * add/sub avoid copying and aligning full precision mantissas for small exact
 * integer operands while retaining the normal rounding/allocation path for
 * the result.
 */
static inline __attribute__((always_inline)) bool
bf_exact_i64(const ny_bigfloat_t *x, int64_t *out) {
  if (!x || !out)
    return false;
  if (x->sign == 0) {
    *out = 0;
    return true;
  }
  if ((x->sign != 1 && x->sign != -1) || x->words == 0)
    return false;
  uint64_t limit = x->sign < 0 ? (UINT64_C(1) << 63) : (uint64_t)INT64_MAX;
  /*
   * A default-precision value with one significant limb (every small
   * integer): the general scan below reduces to the top limb's shifts.
   */
  if (x->words == 4u && (x->limb[0] | x->limb[1] | x->limb[2]) == 0) {
    uint64_t t = x->limb[3];
    if (!t)
      return false;
    unsigned tz = (unsigned)__builtin_ctzll(t);
    int64_t trailing = 192 + (int64_t)tz;
    if (x->exp2 < -trailing || x->exp2 > INT64_MAX - trailing)
      return false;
    int64_t shift = x->exp2 + trailing;
    if (shift < 0 || shift >= 64)
      return false;
    uint64_t sig = t >> tz;
    if (sig > (limit >> (unsigned)shift))
      return false;
    uint64_t magnitude = sig << (unsigned)shift;
    *out = x->sign < 0 ? (magnitude == (UINT64_C(1) << 63)
                              ? INT64_MIN
                              : -(int64_t)magnitude)
                       : (int64_t)magnitude;
    return true;
  }

  uint64_t top = x->limb[x->words - 1];
  if (!top)
    return false;
  size_t bits = ((size_t)x->words - 1u) * 64u + 64u - bf_clz64(top);
  size_t whole = 0;
  if (x->words == 4u && (x->limb[0] | x->limb[1] | x->limb[2]) == 0) {
    whole = 3u;
  } else {
    while (whole < x->words && x->limb[whole] == 0)
      ++whole;
  }
  if (whole == x->words)
    return false;
  unsigned part = (unsigned)__builtin_ctzll(x->limb[whole]);
  size_t trailing = whole * 64u + part;
  if (trailing > (size_t)INT64_MAX)
    return false;
  int64_t trailing_i64 = (int64_t)trailing;
  if (x->exp2 < -trailing_i64 || x->exp2 > INT64_MAX - trailing_i64)
    return false;
  int64_t shift = x->exp2 + trailing_i64;
  size_t sig_bits = bits - trailing;
  if (sig_bits > 64u || shift < 0 || shift >= 64)
    return false;

  size_t word = trailing >> 6;
  unsigned bit = (unsigned)(trailing & 63u);
  uint64_t sig = x->limb[word] >> bit;
  if (bit && word + 1u < x->words)
    sig |= x->limb[word + 1u] << (64u - bit);

  if (sig > (limit >> (unsigned)shift))
    return false;
  uint64_t magnitude = sig << (unsigned)shift;
  if (x->sign < 0) {
    *out = magnitude == (UINT64_C(1) << 63) ? INT64_MIN : -(int64_t)magnitude;
  } else {
    *out = (int64_t)magnitude;
  }
  return true;
}

static __attribute__((noinline)) int64_t
bf_addsub_slow_dst(const ny_bigfloat_t *a, const ny_bigfloat_t *b, bool subtract,
                   int64_t exp2_shift, uint32_t p, int64_t dst,
                   size_t dst_bytes) {
  int bs = subtract ? -(int)b->sign : (int)b->sign;
  uint32_t qprec = p + 8;
  bf_mag_t am = {0}, bm = {0}, out = {0};
  if (!mag_copy(&am, a->limb, a->words) || !mag_copy(&bm, b->limb, b->words))
    goto fail;
  if (qprec > a->precision && !mag_shl(&am, qprec - a->precision))
    goto fail;
  if (qprec > b->precision && !mag_shl(&bm, qprec - b->precision))
    goto fail;
  int64_t ae = a->exp2 - (int64_t)(qprec - a->precision);
  int64_t be = b->exp2 - (int64_t)(qprec - b->precision);
  int64_t common = ae > be ? ae : be;
  if (common > ae)
    mag_shr_jam(&am, (size_t)(common - ae));
  if (common > be)
    mag_shr_jam(&bm, (size_t)(common - be));
  int sign = 0;
  if ((int)a->sign == bs) {
    if (!mag_add(&out, &am, &bm))
      goto fail;
    sign = (int)a->sign;
  } else {
    int c = mag_cmp(&am, &bm);
    if (!c) {
      mag_free(&am);
      mag_free(&bm);
      mag_free(&out);
      return bf_from_u64_raw_dst(0, 0, exp2_shift, p, dst, dst_bytes);
    }
    if (c > 0) {
      if (!mag_sub(&out, &am, &bm))
        goto fail;
      sign = (int)a->sign;
    } else {
      if (!mag_sub(&out, &bm, &am))
        goto fail;
      sign = bs;
    }
  }
  {
    int64_t result = bf_alloc_from_mag_dst(sign, common + exp2_shift, &out, p,
                                           dst, dst_bytes);
    mag_free(&am);
    mag_free(&bm);
    mag_free(&out);
    return result;
  }
fail:
  mag_free(&am);
  mag_free(&bm);
  mag_free(&out);
  return 0;
}

static __attribute__((noinline)) int64_t
bf_addsub_general_dst(const ny_bigfloat_t *a, const ny_bigfloat_t *b,
                      bool subtract, uint32_t p, int64_t dst,
                      size_t dst_bytes) {
  if (!a->sign)
    return bf_clone_prec_shift_dst(b, p, 0, dst, dst_bytes);
  if (!b->sign)
    return bf_clone_prec_shift_dst(a, p, 0, dst, dst_bytes);
  return bf_addsub_slow_dst(a, b, subtract, 0, p, dst, dst_bytes);
}

static inline __attribute__((always_inline)) int64_t
bf_addsub_obj_dst(const ny_bigfloat_t *a, const ny_bigfloat_t *b, bool subtract,
                  int64_t dst, size_t dst_bytes) {
  uint32_t p = a->precision > b->precision ? a->precision : b->precision;
  if (__builtin_expect(a->sign != 0 && b->sign != 0, 1)) {
    int64_t ai = 0, bi = 0, ri = 0;
    if (__builtin_expect(bf_exact_i64(a, &ai) && bf_exact_i64(b, &bi) &&
                             !(subtract ? __builtin_sub_overflow(ai, bi, &ri)
                                        : __builtin_add_overflow(ai, bi, &ri)),
                         1)) {
      uint64_t magnitude = ri < 0 ? (uint64_t)(-(ri + 1)) + 1u : (uint64_t)ri;
      if (__builtin_expect(p == 256u, 1))
        return bf_from_u64_256_dst(magnitude, ri < 0 ? -1 : ri > 0, 0, dst,
                                   dst_bytes);
      return bf_from_u64_generic_dst(magnitude, ri < 0 ? -1 : ri > 0, 0, p,
                                     dst, dst_bytes);
    }
  }
  return bf_addsub_general_dst(a, b, subtract, p, dst, dst_bytes);
}

static inline int64_t bf_addsub_obj(const ny_bigfloat_t *a,
                                    const ny_bigfloat_t *b, bool subtract) {
  return bf_addsub_obj_dst(a, b, subtract, 0, 0);
}

static inline __attribute__((always_inline)) int64_t
bf_mul_obj_dst(const ny_bigfloat_t *a, const ny_bigfloat_t *b, int64_t dst,
               size_t dst_bytes) {
  uint32_t p = a->precision > b->precision ? a->precision : b->precision;
  if (!a->sign || !b->sign)
    return bf_from_u64_raw_dst(0, 0, 0, p, dst, dst_bytes);
  /*
   * Normalization pads exact values with low zero limbs. Multiplication
   * reads its inputs, so borrow the significant limbs and carry the removed
   * powers of two in the exponent instead of multiplying the padding.
   */
  size_t az = 0, bz = 0;
  while (az < a->words && a->limb[az] == 0)
    ++az;
  while (bz < b->words && b->limb[bz] == 0)
    ++bz;
  size_t an = a->words - az;
  size_t bn = b->words - bz;
  int64_t exponent = a->exp2 + b->exp2 + (int64_t)(az + bz) * 64;
  int sign = (int)(a->sign * b->sign);
#if defined(__SIZEOF_INT128__)
  if (an == 1u && bn == 1u) {
    __uint128_t prod = (__uint128_t)a->limb[az] * b->limb[bz];
    uint64_t hi = (uint64_t)(prod >> 64);
    uint64_t lo = (uint64_t)prod;
    if (!hi)
      return bf_from_u64_raw_dst(lo, sign, exponent, p, dst, dst_bytes);
    if (__builtin_expect(p == 256u, 1)) {
      unsigned lz = bf_clz64(hi);
      size_t shift = 128u + lz;
      size_t bytes = sizeof(ny_bigfloat_t) + 4u * sizeof(uint64_t);
      int64_t out_p = bf_out_alloc(bytes, dst, dst_bytes);
      if (!out_p)
        return 0;
      *(int64_t *)((char *)(uintptr_t)out_p - 8) = TAG_BIGFLOAT;
      ny_bigfloat_t *x = (ny_bigfloat_t *)(uintptr_t)out_p;
      x->sign = sign < 0 ? -1 : 1;
      x->exp2 = exponent - (int64_t)shift;
      x->precision = 256u;
      x->words = 4u;
      x->limb[0] = 0;
      x->limb[1] = 0;
      x->limb[2] = lo << lz;
      x->limb[3] = (hi << lz) | (lz ? (lo >> (64u - lz)) : 0);
      return out_p;
    }
  }
#endif
  bf_mag_t am = {.d = (uint64_t *)(a->limb + az), .n = an};
  bf_mag_t bm = {.d = (uint64_t *)(b->limb + bz), .n = bn};
  bf_mag_t out = {0};
  if (!mag_mul(&out, &am, &bm)) {
    mag_free(&out);
    return 0;
  }
  int64_t result = bf_alloc_from_mag_dst(sign, exponent, &out, p, dst, dst_bytes);
  mag_free(&out);
  return result;
}

static int64_t bf_mul_obj(const ny_bigfloat_t *a, const ny_bigfloat_t *b) {
  return bf_mul_obj_dst(a, b, 0, 0);
}

static inline __attribute__((always_inline)) int64_t
bf_div_obj_dst(const ny_bigfloat_t *a, const ny_bigfloat_t *b, int64_t dst,
               size_t dst_bytes) {
  uint32_t p = a->precision > b->precision ? a->precision : b->precision;
  if (!b->sign)
    return bf_from_u64_raw_dst(0, 0, 0, p, dst, dst_bytes);
  if (!a->sign)
    return bf_from_u64_raw_dst(0, 0, 0, p, dst, dst_bytes);
  int sign = (int)(a->sign * b->sign) < 0 ? -1 : 1;
  size_t az = 0, bz = 0;
  while (az < a->words && a->limb[az] == 0)
    ++az;
  while (bz < b->words && b->limb[bz] == 0)
    ++bz;
  int64_t removed_exp = ((int64_t)az - (int64_t)bz) * 64;
#if defined(__SIZEOF_INT128__)
  if (a->words - az == 1u && b->words - bz == 1u && p == 256u) {
    uint64_t a_top = a->limb[az];
    uint64_t b_top = b->limb[bz];
    if ((a_top & (UINT64_C(1) << 63)) && (b_top & (UINT64_C(1) << 63))) {
      uint64_t inv = bf_reciprocal_cached(b_top);
      uint64_t rem = 0, q3 = 0, q2 = 0, q1 = 0, q0 = 0;
      int64_t out_exp = a->exp2 - b->exp2 + removed_exp;
      if (a_top >= b_top) {
        rem = a_top >> 1;
        q3 = rt_mg_div2by1(rem, a_top << 63, b_top, inv, &rem);
        out_exp -= 255;
      } else {
        rem = a_top;
        q3 = rt_mg_div2by1(rem, 0, b_top, inv, &rem);
        out_exp -= 256;
      }
      q2 = rt_mg_div2by1(rem, 0, b_top, inv, &rem);
      q1 = rt_mg_div2by1(rem, 0, b_top, inv, &rem);
      q0 = rt_mg_div2by1(rem, 0, b_top, inv, &rem);
      __uint128_t rem2 = (__uint128_t)rem << 1;
      if (rem2 > b_top || (rem2 == b_top && (q0 & 1u))) {
        if (++q0 == 0 && ++q1 == 0 && ++q2 == 0 && ++q3 == 0) {
          q3 = UINT64_C(1) << 63;
          out_exp++;
        }
      }
      size_t bytes = sizeof(ny_bigfloat_t) + 4u * sizeof(uint64_t);
      int64_t out_p = bf_out_alloc(bytes, dst, dst_bytes);
      if (!out_p)
        return 0;
      *(int64_t *)((char *)(uintptr_t)out_p - 8) = TAG_BIGFLOAT;
      ny_bigfloat_t *x = (ny_bigfloat_t *)(uintptr_t)out_p;
      x->sign = sign;
      x->exp2 = out_exp;
      x->precision = 256u;
      x->words = 4u;
      x->limb[0] = q0;
      x->limb[1] = q1;
      x->limb[2] = q2;
      x->limb[3] = q3;
      return out_p;
    }
  }
#endif
  bf_mag_t num = {0}, quo = {0};
  uint32_t extra = p + 10;
  /*
   * Preserve the original scaled quotient and its guard/sticky bits even
   * when only one input has padding. Merely changing the result exponent
   * would lose quotient precision in that case.
   */
  extra = (uint32_t)((int64_t)extra + removed_exp);
  bf_mag_t den = {.d = (uint64_t *)(b->limb + bz), .n = b->words - bz};
  bool inexact = false;
  if (!mag_copy(&num, a->limb + az, a->words - az) || !mag_shl(&num, extra) ||
      !mag_div(&quo, &inexact, &num, &den) ||
      (inexact && !quo.n && !mag_reserve(&quo, 1))) {
    mag_free(&num);
    mag_free(&quo);
    return 0;
  }
  if (inexact) {
    if (!quo.n) {
      quo.n = 1;
      quo.d[0] = 1;
    } else {
      quo.d[0] |= 1;
    }
  }
  int64_t exponent = a->exp2 - b->exp2 - extra + removed_exp;
  int64_t result =
      bf_alloc_from_mag_dst(sign, exponent, &quo, p, dst, dst_bytes);
  mag_free(&num);
  mag_free(&quo);
  return result;
}

static int64_t bf_div_obj(const ny_bigfloat_t *a, const ny_bigfloat_t *b) {
  return bf_div_obj_dst(a, b, 0, 0);
}

int64_t rt_bigfloat_from_value(int64_t v, int64_t precision_v) {
  int64_t p = is_int(precision_v) ? rt_untag_v(precision_v) : precision_v;
  return bf_from_value_raw(v,
                           bf_precision_clamp(p ? p : bf_default_precision()));
}

int64_t rt_bigfloat_from_value_raw(int64_t v, int64_t precision) {
  uint32_t p = bf_precision_clamp(bf_precision_arg(precision));
  if (is_int(v))
    v = rt_untag_v(v);
  if (bf_ptr(v) || (is_ptr(v) && is_heap_ptr(v) &&
                    *(int64_t *)((char *)(uintptr_t)v - 8) == TAG_BIGINT))
    return bf_from_value_raw(v, p);
  uint64_t mag = v < 0 ? (uint64_t)(-(v + 1)) + 1 : (uint64_t)v;
  return bf_from_u64_raw(mag, v < 0 ? -1 : v > 0, 0, p);
}

int64_t rt_bigfloat_from_f64_bits(int64_t bits, int64_t precision) {
  double d = 0.0;
  memcpy(&d, &bits, sizeof(d));
  uint32_t p = bf_precision_clamp(bf_precision_arg(precision));
  return bf_from_value_raw(rt_flt_box_double(d), p);
}

int64_t rt_bigfloat_from_f64(double value, int64_t precision) {
  uint32_t p = bf_precision_clamp(bf_precision_arg(precision));
  return bf_from_value_raw(rt_flt_box_double(value), p);
}

int64_t rt_bigfloat_zero(int64_t precision_v) {
  int64_t p = is_int(precision_v) ? rt_untag_v(precision_v) : precision_v;
  return bf_from_u64_raw(0, 0, 0,
                         bf_precision_clamp(p ? p : bf_default_precision()));
}

int64_t rt_bigfloat_one(int64_t precision_v) {
  int64_t p = is_int(precision_v) ? rt_untag_v(precision_v) : precision_v;
  return bf_from_u64_raw(1, 1, 0,
                         bf_precision_clamp(p ? p : bf_default_precision()));
}

int64_t rt_bigfloat_add(int64_t av, int64_t bv) {
  ny_bigfloat_t *a = bf_ptr(av), *b = bf_ptr(bv);
  if (!a || !b)
    return 0;
  return bf_addsub_obj(a, b, false);
}

int64_t rt_bigfloat_sub(int64_t av, int64_t bv) {
  ny_bigfloat_t *a = bf_ptr(av), *b = bf_ptr(bv);
  if (!a || !b)
    return 0;
  return bf_addsub_obj(a, b, true);
}

int64_t rt_bigfloat_mul(int64_t av, int64_t bv) {
  ny_bigfloat_t *a = bf_ptr(av), *b = bf_ptr(bv);
  if (!a || !b)
    return 0;
  return bf_mul_obj(a, b);
}

int64_t rt_bigfloat_div(int64_t av, int64_t bv) {
  ny_bigfloat_t *a = bf_ptr(av), *b = bf_ptr(bv);
  if (!a || !b)
    return 0;
  return bf_div_obj(a, b);
}

/*
 * `old` is the dead previous value of the variable the result overwrites
 * (nyr_temp_recycle's fusion). Exact and one-limb results are written into
 * its storage when it is a recyclable BigFloat temporary distinct from both
 * operands; every other result recycles `old` like
 * rt_free_temp_guard3(old, result, a, b), or for the loop form like
 * rt_free_temp_loop(old, init, result, owned).
 */
static inline __attribute__((always_inline)) int64_t
bf_addsub_into_core(int64_t old, int64_t av, int64_t bv, bool subtract) {
  bf_c0_t c;
  bf_c0_init(&c);
  ny_bigfloat_t *a = bf_ptr_ctx(av, &c);
  ny_bigfloat_t *b = bf_ptr_ctx(bv, &c);
  size_t dst_bytes = 0;
  if (a && b && old && old != av && old != bv)
    dst_bytes = bf_reuse_bytes_ctx(old, &c);
  int64_t dst = dst_bytes ? old : 0;
  int64_t r = 0;
  if (a && b)
    r = bf_addsub_obj_dst(a, b, subtract, dst, dst_bytes);
  if (r != old)
    (void)rt_free_temp_guard3(old, r, av, bv);
  return r;
}

static int64_t bf_addsub_into(int64_t old, int64_t av, int64_t bv,
                              bool subtract) {
  return bf_addsub_into_core(old, av, bv, subtract);
}

static int64_t bf_addsub_into_loop(int64_t old, int64_t owned, int64_t init,
                                   int64_t av, int64_t bv, bool subtract) {
  bf_c0_t c;
  bf_c0_init(&c);
  ny_bigfloat_t *a = bf_ptr_ctx(av, &c);
  ny_bigfloat_t *b = bf_ptr_ctx(bv, &c);
  size_t dst_bytes = 0;
  if (a && b && old && owned && old != init)
    dst_bytes = bf_reuse_bytes_ctx(old, &c);
  int64_t dst = dst_bytes ? old : 0;
  int64_t r = 0;
  if (a && b)
    r = bf_addsub_obj_dst(a, b, subtract, dst, dst_bytes);
  if (r != old)
    (void)rt_free_temp_loop(old, init, r, owned);
  return r;
}

static inline __attribute__((always_inline)) int64_t
bf_muldiv_into_core(int64_t old, int64_t av, int64_t bv, int op) {
  bf_c0_t c;
  bf_c0_init(&c);
  ny_bigfloat_t *a = bf_ptr_ctx(av, &c);
  ny_bigfloat_t *b = bf_ptr_ctx(bv, &c);
  size_t dst_bytes = 0;
  if (a && b && old && old != av && old != bv)
    dst_bytes = bf_reuse_bytes_ctx(old, &c);
  int64_t dst = dst_bytes ? old : 0;
  int64_t r = 0;
  if (a && b) {
    if (op == 2)
      r = bf_mul_obj_dst(a, b, dst, dst_bytes);
    else
      r = bf_div_obj_dst(a, b, dst, dst_bytes);
  }
  if (r != old)
    (void)rt_free_temp_guard3(old, r, av, bv);
  return r;
}

static int64_t bf_muldiv_into(int64_t old, int64_t av, int64_t bv, int op) {
  return bf_muldiv_into_core(old, av, bv, op);
}

static int64_t bf_muldiv_into_loop(int64_t old, int64_t owned, int64_t init,
                                   int64_t av, int64_t bv, int op) {
  bf_c0_t c;
  bf_c0_init(&c);
  ny_bigfloat_t *a = bf_ptr_ctx(av, &c);
  ny_bigfloat_t *b = bf_ptr_ctx(bv, &c);
  size_t dst_bytes = 0;
  if (a && b && old && owned && old != init)
    dst_bytes = bf_reuse_bytes_ctx(old, &c);
  int64_t dst = dst_bytes ? old : 0;
  int64_t r = 0;
  if (a && b) {
    if (op == 2)
      r = bf_mul_obj_dst(a, b, dst, dst_bytes);
    else
      r = bf_div_obj_dst(a, b, dst, dst_bytes);
  }
  if (r != old)
    (void)rt_free_temp_loop(old, init, r, owned);
  return r;
}

int64_t rt_bigfloat_add_into(int64_t old, int64_t a, int64_t b) {
  return bf_addsub_into(old, a, b, false);
}
int64_t rt_bigfloat_sub_into(int64_t old, int64_t a, int64_t b) {
  return bf_addsub_into(old, a, b, true);
}
int64_t rt_bigfloat_mul_into(int64_t old, int64_t a, int64_t b) {
  return bf_muldiv_into(old, a, b, 2);
}
int64_t rt_bigfloat_div_into(int64_t old, int64_t a, int64_t b) {
  return bf_muldiv_into(old, a, b, 3);
}
int64_t rt_bigfloat_add_into_loop(int64_t old, int64_t owned, int64_t init,
                                  int64_t a, int64_t b) {
  return bf_addsub_into_loop(old, owned, init, a, b, false);
}
int64_t rt_bigfloat_sub_into_loop(int64_t old, int64_t owned, int64_t init,
                                  int64_t a, int64_t b) {
  return bf_addsub_into_loop(old, owned, init, a, b, true);
}
int64_t rt_bigfloat_mul_into_loop(int64_t old, int64_t owned, int64_t init,
                                  int64_t a, int64_t b) {
  return bf_muldiv_into_loop(old, owned, init, a, b, 2);
}
int64_t rt_bigfloat_div_into_loop(int64_t old, int64_t owned, int64_t init,
                                  int64_t a, int64_t b) {
  return bf_muldiv_into_loop(old, owned, init, a, b, 3);
}

int64_t rt_bigfloat_neg(int64_t av) {
  ny_bigfloat_t *a = bf_ptr(av);
  if (!a)
    return 0;
  bf_mag_t m = {0};
  if (!mag_copy(&m, a->limb, a->words))
    return 0;
  int64_t out = bf_alloc_from_mag(-(int)a->sign, a->exp2, &m, a->precision);
  mag_free(&m);
  return out;
}

int64_t rt_bigfloat_abs(int64_t av) {
  ny_bigfloat_t *a = bf_ptr(av);
  if (!a)
    return 0;
  bf_mag_t m = {0};
  if (!mag_copy(&m, a->limb, a->words))
    return 0;
  int64_t out = bf_alloc_from_mag(a->sign ? 1 : 0, a->exp2, &m, a->precision);
  mag_free(&m);
  return out;
}

int64_t rt_bigfloat_cmp(int64_t av, int64_t bv) {
  ny_bigfloat_t *a = bf_ptr(av), *b = bf_ptr(bv);
  if (!a || !b)
    return rt_tag_v(0);
  return rt_tag_v(bf_cmp_obj(a, b));
}

int64_t rt_bigfloat_cmp_raw(int64_t a, int64_t b) {
  return rt_untag_v(rt_bigfloat_cmp(a, b));
}

int64_t rt_bigfloat_precision(int64_t av) {
  ny_bigfloat_t *a = bf_ptr(av);
  return rt_tag_v(a ? (int64_t)a->precision : 0);
}

int64_t rt_bigfloat_precision_raw(int64_t a) {
  return rt_untag_v(rt_bigfloat_precision(a));
}

static inline __attribute__((always_inline)) double bf_ldexp_fast(double x,
                                                                  int e) {
  if (x == 0.0)
    return x;
  uint64_t bits;
  memcpy(&bits, &x, sizeof(bits));
  int exp = (int)((bits >> 52) & 0x7ffu);
  if (__builtin_expect(exp == 0 || exp == 0x7ff, 0))
    return rt_big_ldexp(x, e);
  int ne = exp + e;
  if (__builtin_expect(ne <= 0 || ne >= 0x7ff, 0))
    return rt_big_ldexp(x, e);
  bits = (bits & ~(UINT64_C(0x7ff) << 52)) | ((uint64_t)ne << 52);
  memcpy(&x, &bits, sizeof(x));
  return x;
}

int64_t rt_bigfloat_to_f64(int64_t av) {
  ny_bigfloat_t *a = bf_ptr(av);
  double d = 0.0;
  if (a && a->sign && a->words) {
    size_t bits = a->precision;
    size_t take = bits > 63 ? 63 : bits;
    bf_mag_t m = {0};
    if (mag_copy(&m, a->limb, a->words)) {
      if (bits > take)
        mag_shr_jam(&m, bits - take);
      uint64_t top = m.n ? m.d[0] : 0;
      int64_t e = a->exp2 + (int64_t)(bits - take);
      if (e > INT_MAX)
        d = INFINITY;
      else if (e < INT_MIN)
        d = 0.0;
      else
        d = bf_ldexp_fast((double)top, (int)e);
      if (a->sign < 0)
        d = -d;
    }
    mag_free(&m);
  }
  return rt_flt_box_double(d);
}

double rt_bigfloat_to_f64_raw(int64_t av) {
  return rt_flt_unbox_double(rt_bigfloat_to_f64(av));
}

static inline double bf_sqrt_f64_hw(double x) {
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
  double out;
  __asm__("sqrtsd %1, %0" : "=x"(out) : "x"(x));
  return out;
#elif defined(__aarch64__) && (defined(__GNUC__) || defined(__clang__))
  double out;
  __asm__("fsqrt %d0, %d1" : "=w"(out) : "w"(x));
  return out;
#else
  if (x <= 0.0)
    return 0.0;
  double g = x;
  uint64_t bits = 0;
  memcpy(&bits, &x, sizeof(bits));
  bits = (bits >> 1) + UINT64_C(0x1ff8000000000000);
  memcpy(&g, &bits, sizeof(g));
  for (int i = 0; i < 6; ++i)
    g = 0.5 * (g + x / g);
  return g;
#endif
}

static uint64_t mag_extract_top_u64(const bf_mag_t *a, size_t drop) {
  size_t w = drop >> 6;
  unsigned b = (unsigned)(drop & 63u);
  if (w >= a->n)
    return 0;
  uint64_t v = a->d[w] >> b;
  if (b && w + 1u < a->n)
    v |= a->d[w + 1u] << (64u - b);
  return v;
}

static bool bf_sqrt_256_fast(const ny_bigfloat_t *a, size_t shift,
                             int64_t e_out, int64_t dst, size_t dst_bytes,
                             int64_t *out) {
  if (a->precision != 256u || a->words != 4u ||
      (a->limb[3] >> 63) == 0)
    return false;
  size_t sh2 = shift - 2u;
  uint64_t m0 = a->limb[0], m1 = a->limb[1];
  uint64_t m2 = a->limb[2], m3 = a->limb[3];
  uint64_t T[8];
  if (sh2 == 256u) {
    T[0] = T[1] = T[2] = T[3] = 0;
    T[4] = m0;
    T[5] = m1;
    T[6] = m2;
    T[7] = m3;
  } else if (sh2 == 255u) {
    T[0] = T[1] = T[2] = 0;
    T[3] = m0 << 63;
    T[4] = (m1 << 63) | (m0 >> 1);
    T[5] = (m2 << 63) | (m1 >> 1);
    T[6] = (m3 << 63) | (m2 >> 1);
    T[7] = m3 >> 1;
  } else {
    return false;
  }
  if (!T[7])
    return false;
  /*
   * T = S / 4 is exact (shift >= 2). Its integer square root r fits in four
   * limbs; floor(sqrt(S)) is 2r or 2r+1, and rounding sqrt(S) to a 256-bit
   * mantissa depends only on r, the odd bit, and whether T - r^2 is nonzero.
   */
  double d = bf_sqrt_f64_hw((double)T[7]);
  uint64_t sd = (uint64_t)(d * 1073741824.0) + 2048u;
  __uint128_t sv = (__uint128_t)sd << 2;
  uint64_t x[4];
  if (sv >> 64) {
    x[0] = x[1] = x[2] = x[3] = UINT64_MAX;
  } else {
    x[0] = x[1] = x[2] = 0;
    x[3] = (uint64_t)sv;
  }
  for (;;) {
    uint64_t q[8];
    (void)rt_bi_div_short_core_limbs(T, 8u, x, 4u, q);
    __uint128_t carry = 0;
    uint64_t sum[5];
    for (int i = 0; i < 4; ++i) {
      __uint128_t cur = (__uint128_t)x[i] + q[i] + carry;
      sum[i] = (uint64_t)cur;
      carry = cur >> 64;
    }
    sum[4] = q[4] + (uint64_t)carry;
    if (sum[4] >= 2u)
      break;
    uint64_t next[4];
    next[0] = (sum[1] << 63) | (sum[0] >> 1);
    next[1] = (sum[2] << 63) | (sum[1] >> 1);
    next[2] = (sum[3] << 63) | (sum[2] >> 1);
    next[3] = (sum[4] << 63) | (sum[3] >> 1);
    bool ge = true;
    for (int i = 3; i >= 0; --i) {
      if (next[i] != x[i]) {
        ge = next[i] > x[i];
        break;
      }
    }
    if (ge)
      break;
    x[0] = next[0];
    x[1] = next[1];
    x[2] = next[2];
    x[3] = next[3];
  }
  uint64_t sq[9] = {0};
  for (int i = 0; i < 4; ++i) {
    __uint128_t carry = 0;
    for (int j = 0; j < 4; ++j) {
      __uint128_t cur = (__uint128_t)x[i] * x[j] + sq[i + j] + carry;
      sq[i + j] = (uint64_t)cur;
      carry = cur >> 64;
    }
    size_t k = (size_t)i + 4u;
    while (carry) {
      __uint128_t cur = (__uint128_t)sq[k] + carry;
      sq[k] = (uint64_t)cur;
      carry = cur >> 64;
      ++k;
    }
  }
  uint64_t rem[8];
  uint64_t borrow = 0;
  for (int i = 0; i < 8; ++i) {
    uint64_t ti = T[i];
    uint64_t si = sq[i];
    uint64_t sub = si + borrow;
    rem[i] = ti - sub;
    borrow = (borrow && sub == 0) || ti < sub;
  }
  if (borrow)
    return false;
  uint64_t sticky = 0;
  for (int i = 0; i < 8; ++i)
    sticky |= rem[i];
  bool cmp4_gt_r = false;
  if (!(rem[4] | rem[5] | rem[6] | rem[7])) {
    for (int i = 3; i >= 0; --i) {
      if (rem[i] != x[i]) {
        cmp4_gt_r = rem[i] > x[i];
        break;
      }
    }
  } else {
    cmp4_gt_r = true;
  }
  bool odd = cmp4_gt_r;
  if (odd && (sticky != 0 || (x[0] & 1u))) {
    uint64_t carry = 1;
    for (int i = 0; i < 4 && carry; ++i) {
      uint64_t v = x[i] + carry;
      carry = v < x[i];
      x[i] = v;
    }
    if (carry) {
      x[0] = x[1] = x[2] = 0;
      x[3] = UINT64_C(1) << 63;
      if (e_out == INT64_MAX)
        return false;
      ++e_out;
    }
  }
  if (e_out == INT64_MAX)
    return false;
  int64_t exp2 = e_out + 1;
  size_t bytes = sizeof(ny_bigfloat_t) + 4u * sizeof(uint64_t);
  int64_t o = bf_out_alloc(bytes, dst, dst_bytes);
  if (!o) {
    *out = 0;
    return true;
  }
  *(int64_t *)((char *)(uintptr_t)o - 8) = TAG_BIGFLOAT;
  ny_bigfloat_t *z = (ny_bigfloat_t *)(uintptr_t)o;
  z->sign = 1;
  z->exp2 = exp2;
  z->precision = 256u;
  z->words = 4u;
  z->limb[0] = x[0];
  z->limb[1] = x[1];
  z->limb[2] = x[2];
  z->limb[3] = x[3];
  *out = o;
  return true;
}

static int64_t bf_sqrt_impl(int64_t av, int64_t dst, size_t dst_bytes) {
  ny_bigfloat_t *a = bf_ptr(av);
  if (!a || a->sign <= 0)
    return bf_from_u64_raw_dst(0, 0, 0, a ? a->precision : bf_default_precision(),
                               dst, dst_bytes);
  uint32_t p = a->precision;
  /*
   * Scale M by 2^shift so (exp2 - shift) is even and S = M << shift has
   * 2*(p+1)-1 or 2*(p+1) bits. Then R = isqrt(S) has exactly p+1 bits,
   * and (R << 1) | (S > R*R) gives exact round-to-nearest-even rounding.
   */
  size_t shift = (size_t)p + 1u;
  if (((uint64_t)a->exp2 ^ (uint64_t)shift) & 1u)
    shift += 1u;
  if (a->exp2 < INT64_MIN + (int64_t)shift + 2)
    return bf_from_u64_raw_dst(0, 0, 0, p, dst, dst_bytes);
  int64_t e_out = (a->exp2 - (int64_t)shift) / 2;
  if (p == 256u && a->words == 4u && (a->limb[3] >> 63) != 0) {
    int64_t fast_out = 0;
    if (bf_sqrt_256_fast(a, shift, e_out, dst, dst_bytes, &fast_out))
      return fast_out;
  }

  bf_mag_t s = {0}, x = {0}, q = {0}, next = {0};
  if (!mag_copy(&s, a->limb, a->words) || !mag_shl(&s, shift))
    goto sqrt_fail;
  size_t sbits = mag_bitlen(&s);
  if (sbits < 64u)
    goto sqrt_fail;

  /*
   * Seed x strictly above floor(sqrt(S)) using a hardware double sqrt of the
   * top 52-53 bits. Starting above the root guarantees integer Newton
   * converges monotonically and stops at next >= x iff x == floor(sqrt(S)).
   */
  size_t drop_pairs = (sbits - 52u) / 2u;
  uint64_t top_val = mag_extract_top_u64(&s, drop_pairs * 2u);
  double r_d = bf_sqrt_f64_hw((double)(top_val + 1u));
  uint64_t seed = 0;
  size_t seed_shift = 0;
  if (drop_pairs >= 26u) {
    seed = (uint64_t)(r_d * 67108864.0) + 4u;
    seed_shift = drop_pairs - 26u;
  } else {
    seed = (uint64_t)r_d + 2u;
    seed_shift = drop_pairs;
  }
  if (!mag_reserve(&x, (seed_shift >> 6) + 4u))
    goto sqrt_fail;
  x.d[0] = seed;
  x.n = 1;
  if (seed_shift && !mag_shl(&x, seed_shift))
    goto sqrt_fail;

  for (;;) {
    bool div_inexact = false;
    if (!mag_div(&q, &div_inexact, &s, &x) || !mag_add(&next, &x, &q))
      goto sqrt_fail;
    mag_shr_plain(&next, 1);
    if (mag_cmp(&next, &x) >= 0) {
      bool exact = (mag_cmp(&q, &x) == 0) && !div_inexact;
      if (!mag_shl(&x, 1))
        goto sqrt_fail;
      if (!exact)
        x.d[0] |= 1u;
      int64_t out = bf_alloc_from_mag_dst(1, e_out - 1, &x, p, dst, dst_bytes);
      mag_free(&s);
      mag_free(&x);
      mag_free(&q);
      mag_free(&next);
      return out;
    }
    if (!mag_copy(&x, next.d, next.n))
      goto sqrt_fail;
  }

sqrt_fail:
  mag_free(&s);
  mag_free(&x);
  mag_free(&q);
  mag_free(&next);
  return 0;
}

int64_t rt_bigfloat_sqrt(int64_t av) { return bf_sqrt_impl(av, 0, 0); }

int64_t rt_bigfloat_sqrt_into(int64_t old, int64_t av) {
  size_t dst_bytes = 0;
  if (old && old != av)
    dst_bytes = rt_temp_reuse_bytes_fast(old, TAG_BIGFLOAT);
  int64_t r = bf_sqrt_impl(av, dst_bytes ? old : 0, dst_bytes);
  if (r != old)
    (void)rt_free_temp_guard2(old, r, av);
  return r;
}

int64_t rt_bigfloat_sqrt_into_loop(int64_t old, int64_t owned, int64_t init,
                                   int64_t av) {
  size_t dst_bytes = 0;
  if (owned && old && old != init)
    dst_bytes = rt_temp_reuse_bytes_fast(old, TAG_BIGFLOAT);
  int64_t r = bf_sqrt_impl(av, dst_bytes ? old : 0, dst_bytes);
  if (r != old)
    (void)rt_free_temp_loop(old, init, r, owned);
  return r;
}

static int64_t bf_pow_int_impl(int64_t av, int64_t e, int64_t dst,
                               size_t dst_bytes) {
  ny_bigfloat_t *a = bf_ptr(av);
  if (!a)
    return 0;
  uint32_t p = a->precision;
  bool negative = e < 0;
  uint64_t n = negative ? (uint64_t)(-(e + 1)) + 1 : (uint64_t)e;
  if (n == 0)
    return bf_from_u64_raw_dst(1, 1, 0, p, dst, dst_bytes);
  if (!a->sign)
    return bf_from_u64_raw_dst(0, 0, 0, p, dst, dst_bytes);

  /*
   * Exact int64 fast path when |a|^|e| fits uint64_t without overflow.
   */
  int64_t ai = 0;
  if (!negative && bf_exact_i64(a, &ai)) {
    uint64_t b = ai < 0 ? (uint64_t)(-(ai + 1)) + 1u : (uint64_t)ai;
    uint64_t acc = 1u;
    uint64_t rem = n;
    bool overflow = false;
    while (rem) {
      if (rem & 1u) {
        if (__builtin_mul_overflow(acc, b, &acc)) {
          overflow = true;
          break;
        }
      }
      rem >>= 1;
      if (rem) {
        if (__builtin_mul_overflow(b, b, &b)) {
          overflow = true;
          break;
        }
      }
    }
    if (!overflow) {
      int res_sign = (ai < 0 && (n & 1u)) ? -1 : 1;
      return bf_from_u64_raw_dst(acc, res_sign, 0, p, dst, dst_bytes);
    }
  }

  /*
   * Stack-backed binary exponentiation: keeps all intermediate products off
   * the managed heap and performs one final allocation.
   */
  bf_mag_t res = {0}, base = {0}, tmp = {0};
  if (!mag_reserve(&res, 2) || !mag_copy(&base, a->limb, a->words))
    goto pow_fail;
  res.d[0] = 1;
  res.n = 1;
  int64_t res_exp = 0;
  int res_sign = 1;
  int64_t base_exp = a->exp2;
  int base_sign = (int)a->sign;
  if (!bf_mag_round_norm(&res, &res_exp, p) ||
      !bf_mag_round_norm(&base, &base_exp, p))
    goto pow_fail;
  while (n) {
    if (n & 1u) {
      size_t rz = 0, bz = 0;
      while (rz < res.n && res.d[rz] == 0)
        ++rz;
      while (bz < base.n && base.d[bz] == 0)
        ++bz;
      bf_mag_t rm = {.d = res.d + rz, .n = res.n - rz};
      bf_mag_t bm = {.d = base.d + bz, .n = base.n - bz};
      if (!mag_mul(&tmp, &rm, &bm))
        goto pow_fail;
      res_exp = res_exp + base_exp + (int64_t)(rz + bz) * 64;
      res_sign *= base_sign;
      if (!bf_mag_round_norm(&tmp, &res_exp, p) ||
          !mag_copy(&res, tmp.d, tmp.n))
        goto pow_fail;
    }
    n >>= 1;
    if (n) {
      size_t bz = 0;
      while (bz < base.n && base.d[bz] == 0)
        ++bz;
      bf_mag_t bm = {.d = base.d + bz, .n = base.n - bz};
      if (!mag_mul(&tmp, &bm, &bm))
        goto pow_fail;
      base_exp = base_exp * 2 + (int64_t)(bz * 2) * 64;
      base_sign *= base_sign;
      if (!bf_mag_round_norm(&tmp, &base_exp, p) ||
          !mag_copy(&base, tmp.d, tmp.n))
        goto pow_fail;
    }
  }
  if (!negative) {
    int64_t result =
        bf_alloc_from_mag_dst(res_sign, res_exp, &res, p, dst, dst_bytes);
    mag_free(&res);
    mag_free(&base);
    mag_free(&tmp);
    return result;
  }
  int64_t result = bf_alloc_from_mag(res_sign, res_exp, &res, p);
  mag_free(&res);
  mag_free(&base);
  mag_free(&tmp);
  if (!result)
    return 0;
  int64_t one = bf_from_u64_raw(1, 1, 0, p);
  if (!one)
    return 0;
  int64_t quot = bf_div_obj_dst(bf_ptr(one), bf_ptr(result), dst, dst_bytes);
  if (one != quot)
    (void)rt_free_temp(one);
  if (result != quot)
    (void)rt_free_temp(result);
  return quot;

pow_fail:
  mag_free(&res);
  mag_free(&base);
  mag_free(&tmp);
  return 0;
}

int64_t rt_bigfloat_pow_int(int64_t av, int64_t ev) {
  int64_t e = is_int(ev) ? rt_untag_v(ev) : ev;
  return bf_pow_int_impl(av, e, 0, 0);
}

int64_t rt_bigfloat_pow_int_raw(int64_t a, int64_t exponent) {
  return bf_pow_int_impl(a, exponent, 0, 0);
}

int64_t rt_bigfloat_pow_int_into(int64_t old, int64_t av, int64_t ev) {
  size_t dst_bytes = 0;
  if (old && old != av && old != ev)
    dst_bytes = rt_temp_reuse_bytes_fast(old, TAG_BIGFLOAT);
  int64_t e = is_int(ev) ? rt_untag_v(ev) : ev;
  int64_t r = bf_pow_int_impl(av, e, dst_bytes ? old : 0, dst_bytes);
  if (r != old)
    (void)rt_free_temp_guard3(old, r, av, ev);
  return r;
}

int64_t rt_bigfloat_pow_int_into_loop(int64_t old, int64_t owned, int64_t init,
                                      int64_t av, int64_t ev) {
  size_t dst_bytes = 0;
  if (owned && old && old != init)
    dst_bytes = rt_temp_reuse_bytes_fast(old, TAG_BIGFLOAT);
  int64_t e = is_int(ev) ? rt_untag_v(ev) : ev;
  int64_t r = bf_pow_int_impl(av, e, dst_bytes ? old : 0, dst_bytes);
  if (r != old)
    (void)rt_free_temp_loop(old, init, r, owned);
  return r;
}

int64_t rt_bigfloat_pow_int_raw_into(int64_t old, int64_t av, int64_t exponent) {
  size_t dst_bytes = 0;
  if (old && old != av && old != exponent)
    dst_bytes = rt_temp_reuse_bytes_fast(old, TAG_BIGFLOAT);
  int64_t r = bf_pow_int_impl(av, exponent, dst_bytes ? old : 0, dst_bytes);
  if (r != old)
    (void)rt_free_temp_guard3(old, r, av, exponent);
  return r;
}

int64_t rt_bigfloat_pow_int_raw_into_loop(int64_t old, int64_t owned,
                                          int64_t init, int64_t av,
                                          int64_t exponent) {
  size_t dst_bytes = 0;
  if (owned && old && old != init)
    dst_bytes = rt_temp_reuse_bytes_fast(old, TAG_BIGFLOAT);
  int64_t r = bf_pow_int_impl(av, exponent, dst_bytes ? old : 0, dst_bytes);
  if (r != old)
    (void)rt_free_temp_loop(old, init, r, owned);
  return r;
}

int64_t rt_bigfloat_to_str(int64_t av) {
  ny_bigfloat_t *a = bf_ptr(av);
  if (!a || !a->sign)
    return rt_alloc_string("0.0");
  int64_t fv = rt_bigfloat_to_f64(av);
  double d = rt_flt_unbox_double(fv);
  char buf[96];
  if (isfinite(d))
    snprintf(buf, sizeof(buf), "%.17g", d);
  else {
    int64_t top = a->exp2 + (int64_t)a->precision - 1;
    snprintf(buf, sizeof(buf), "%s0x1p%" PRId64, a->sign < 0 ? "-" : "", top);
  }
  return rt_alloc_string(buf);
}

int64_t rt_bigfloat_is(int64_t v) {
  return bf_ptr(v) ? NY_IMM_TRUE : NY_IMM_FALSE;
}
