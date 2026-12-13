/*
 * SIMD runtime: portable SIMD/intrinsic wrappers for vectorized
 * f32/f64/i64 operations with platform-specific fast paths.
 */
#include "code/backend/runtime/shared.h"
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#if defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||             \
    defined(_M_IX86)
#include <immintrin.h>
#if defined(__GNUC__) || defined(__clang__)
#if defined(__has_include)
#if __has_include(<cpuid.h>)
#include <cpuid.h>
#define NY_SIMMD_HAS_CPUID_H 1
#endif
#else
#include <cpuid.h>
#define NY_SIMMD_HAS_CPUID_H 1
#endif
#endif
#endif
#if defined(__aarch64__) || defined(_M_ARM64)
#include <arm_acle.h>
#include <arm_neon.h>
#endif

static int rt_simmd_str_eq_lit(int64_t v, const char *lit) {
  if (!lit || !is_v_str(v))
    return 0;
  size_t n = rt_tagged_str_len(v);
  size_t m = strlen(lit);
  return n == m && memcmp((const void *)(uintptr_t)v, lit, n) == 0;
}

static uint64_t rt_simmd_u64(int64_t v) {
  return (uint64_t)(is_int(v) ? rt_untag_v(v) : v);
}

static int64_t rt_simmd_tag_u64(uint64_t v) { return rt_tag_v((int64_t)v); }

static int rt_simmd_x86_cpuid(unsigned leaf, unsigned subleaf, unsigned *eax,
                              unsigned *ebx, unsigned *ecx, unsigned *edx) {
#if defined(NY_SIMMD_HAS_CPUID_H)
  unsigned sig = 0;
  unsigned base = leaf & UINT32_C(0x80000000);
  if (__get_cpuid_max(base, &sig) < leaf)
    return 0;
  (void)sig;
  __cpuid_count(leaf, subleaf, *eax, *ebx, *ecx, *edx);
  return 1;
#else
  (void)leaf;
  (void)subleaf;
  (void)eax;
  (void)ebx;
  (void)ecx;
  (void)edx;
  return 0;
#endif
}

static int rt_simmd_x86_has_lzcnt(void) {
  unsigned eax = 0, ebx = 0, ecx = 0, edx = 0;
  return rt_simmd_x86_cpuid(UINT32_C(0x80000001), 0, &eax, &ebx, &ecx, &edx) &&
         ((ecx & (UINT32_C(1) << 5)) != 0);
}

static inline int rt_simmd_x86_has_sha(void) {
  /*
   * CPUID is serializing and more expensive than short SHA-NI digests. CPU
   * features are process-wide, so probe once instead of on every digest or
   * compression call. Concurrent first callers may both probe; relaxed
   * atomics safely publish the same immutable result.
   */
  static atomic_int cached = 0;
  int result = atomic_load_explicit(&cached, memory_order_relaxed);
  if (result)
    return result == 2;
  unsigned eax = 0, ebx = 0, ecx = 0, edx = 0;
  int supported = rt_simmd_x86_cpuid(7, 0, &eax, &ebx, &ecx, &edx) &&
                  ((ebx & (UINT32_C(1) << 29)) != 0);
  atomic_store_explicit(&cached, supported ? 2 : 1, memory_order_relaxed);
  return supported;
}

int64_t rt_simmd_has_feature(int64_t name_v) {
#if defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||             \
    defined(_M_IX86)
#if defined(__GNUC__) || defined(__clang__)
  __builtin_cpu_init();
  if (rt_simmd_str_eq_lit(name_v, "sse3"))
    return __builtin_cpu_supports("sse3") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "ssse3"))
    return __builtin_cpu_supports("ssse3") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "sse2"))
    return __builtin_cpu_supports("sse2") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "sse4.1") ||
      rt_simmd_str_eq_lit(name_v, "sse41"))
    return __builtin_cpu_supports("sse4.1") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "sse4.2") ||
      rt_simmd_str_eq_lit(name_v, "sse42"))
    return __builtin_cpu_supports("sse4.2") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "crc32") ||
      rt_simmd_str_eq_lit(name_v, "crc32c"))
    return __builtin_cpu_supports("sse4.2") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "avx"))
    return __builtin_cpu_supports("avx") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "avx2"))
    return __builtin_cpu_supports("avx2") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "avx512f"))
    return __builtin_cpu_supports("avx512f") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "avx512bw"))
    return __builtin_cpu_supports("avx512bw") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "avx512vl"))
    return __builtin_cpu_supports("avx512vl") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "bmi") || rt_simmd_str_eq_lit(name_v, "bmi1"))
    return __builtin_cpu_supports("bmi") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "bmi2"))
    return __builtin_cpu_supports("bmi2") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "lzcnt"))
    return rt_simmd_x86_has_lzcnt() ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "fma"))
    return __builtin_cpu_supports("fma") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "popcnt"))
    return __builtin_cpu_supports("popcnt") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "aes"))
    return __builtin_cpu_supports("aes") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "pclmul") ||
      rt_simmd_str_eq_lit(name_v, "pclmulqdq"))
    return __builtin_cpu_supports("pclmul") ? NY_IMM_TRUE : NY_IMM_FALSE;
  if (rt_simmd_str_eq_lit(name_v, "sha"))
    return rt_simmd_x86_has_sha() ? NY_IMM_TRUE : NY_IMM_FALSE;
#else
  if (rt_simmd_str_eq_lit(name_v, "sse2"))
    return NY_IMM_TRUE;
#endif
#elif defined(__aarch64__) || defined(_M_ARM64)
  if (rt_simmd_str_eq_lit(name_v, "neon") ||
      rt_simmd_str_eq_lit(name_v, "asimd"))
    return NY_IMM_TRUE;
#if defined(__ARM_FEATURE_CRC32)
  if (rt_simmd_str_eq_lit(name_v, "crc32") ||
      rt_simmd_str_eq_lit(name_v, "crc32c"))
    return NY_IMM_TRUE;
#endif
#if defined(__ARM_FEATURE_CRYPTO)
  if (rt_simmd_str_eq_lit(name_v, "aes") || rt_simmd_str_eq_lit(name_v, "sha"))
    return NY_IMM_TRUE;
#endif
#endif
  return NY_IMM_FALSE;
}

int64_t rt_simmd_popcnt64(int64_t v) {
  return rt_tag_v((int64_t)__builtin_popcountll(rt_simmd_u64(v)));
}

int64_t rt_simmd_ctz64(int64_t v) {
  uint64_t x = rt_simmd_u64(v);
  return rt_tag_v(x ? (int64_t)__builtin_ctzll(x) : 64);
}

int64_t rt_simmd_clz64_i64(int64_t v) {
  /*
   * The `_i64` entry point is the raw native ABI.  Do not run the value
   * through tagged-immediate decoding: raw bit patterns such as 1 would be
   * interpreted as Ny integer zero and produce 64 instead of 63.
   */
  uint64_t x = (uint64_t)v;
  return x ? (int64_t)__builtin_clzll(x) : 64;
}

int64_t rt_simmd_bswap64_i64(int64_t v) {
  return (int64_t)__builtin_bswap64((uint64_t)v);
}

int64_t rt_simmd_popcnt32(int64_t v) {
  return rt_tag_v((int64_t)__builtin_popcount((uint32_t)rt_simmd_u64(v)));
}

int64_t rt_simmd_ctz32(int64_t v) {
  uint32_t x = (uint32_t)rt_simmd_u64(v);
  return rt_tag_v(x ? (int64_t)__builtin_ctz(x) : 32);
}

int64_t rt_simmd_clz32_i64(int64_t v) {
  uint32_t x = (uint32_t)v;
  return x ? (int64_t)__builtin_clz(x) : 32;
}

int64_t rt_simmd_bswap32_i64(int64_t v) {
  return (int64_t)(uint32_t)__builtin_bswap32((uint32_t)v);
}

int64_t rt_simmd_rotl32(int64_t v, int64_t k_v) {
  uint32_t x = (uint32_t)rt_simmd_u64(v);
  unsigned k = (unsigned)(rt_simmd_u64(k_v) & 31u);
  return rt_tag_v((int64_t)(uint32_t)(k ? ((x << k) | (x >> (32u - k))) : x));
}

int64_t rt_simmd_rotr32(int64_t v, int64_t k_v) {
  uint32_t x = (uint32_t)rt_simmd_u64(v);
  unsigned k = (unsigned)(rt_simmd_u64(k_v) & 31u);
  return rt_tag_v((int64_t)(uint32_t)(k ? ((x >> k) | (x << (32u - k))) : x));
}

int64_t rt_simmd_rotl64(int64_t v, int64_t k_v) {
  uint64_t x = rt_simmd_u64(v);
  unsigned k = (unsigned)(rt_simmd_u64(k_v) & 63u);
  return rt_simmd_tag_u64(k ? ((x << k) | (x >> (64u - k))) : x);
}

int64_t rt_simmd_rotr64(int64_t v, int64_t k_v) {
  uint64_t x = rt_simmd_u64(v);
  unsigned k = (unsigned)(rt_simmd_u64(k_v) & 63u);
  return rt_simmd_tag_u64(k ? ((x >> k) | (x << (64u - k))) : x);
}

int64_t rt_simmd_popcnt64_i64(int64_t v) {
  return (int64_t)__builtin_popcountll((uint64_t)v);
}

int64_t rt_simmd_ctz64_i64(int64_t v) {
  return v ? (int64_t)__builtin_ctzll((uint64_t)v) : 64;
}

int64_t rt_simmd_clz64(int64_t v) {
  return v ? (int64_t)__builtin_clzll((uint64_t)v) : 64;
}

int64_t rt_simmd_bswap64(int64_t v) {
  return (int64_t)__builtin_bswap64((uint64_t)v);
}

int64_t rt_simmd_popcnt32_i64(int64_t v) {
  return (int64_t)__builtin_popcount((uint32_t)v);
}

int64_t rt_simmd_ctz32_i64(int64_t v) {
  uint32_t x = (uint32_t)v;
  return x ? (int64_t)__builtin_ctz(x) : 32;
}

int64_t rt_simmd_clz32(int64_t v) {
  uint32_t x = (uint32_t)v;
  return x ? (int64_t)__builtin_clz(x) : 32;
}

int64_t rt_simmd_bswap32(int64_t v) {
  return (int64_t)(uint32_t)__builtin_bswap32((uint32_t)v);
}

int64_t rt_simmd_rotl32_i64(int64_t v, int64_t k_v) {
  uint32_t x = (uint32_t)v;
  unsigned k = (unsigned)(k_v & 31u);
  return (int64_t)(uint32_t)(k ? ((x << k) | (x >> (32u - k))) : x);
}

int64_t rt_simmd_rotr32_i64(int64_t v, int64_t k_v) {
  uint32_t x = (uint32_t)v;
  unsigned k = (unsigned)(k_v & 31u);
  return (int64_t)(uint32_t)(k ? ((x >> k) | (x << (32u - k))) : x);
}

int64_t rt_simmd_rotl64_i64(int64_t v, int64_t k_v) {
  uint64_t x = (uint64_t)v;
  unsigned k = (unsigned)(k_v & 63u);
  return (int64_t)(k ? ((x << k) | (x >> (64u - k))) : x);
}

int64_t rt_simmd_rotr64_i64(int64_t v, int64_t k_v) {
  uint64_t x = (uint64_t)v;
  unsigned k = (unsigned)(k_v & 63u);
  return (int64_t)(k ? ((x >> k) | (x << (64u - k))) : x);
}

int64_t rt_simmd_prefetch(int64_t ptr_v, int64_t rw_v, int64_t locality_v) {
  const void *p =
      (const void *)(uintptr_t)(is_int(ptr_v) ? rt_untag_v(ptr_v) : ptr_v);
  int rw = rt_simmd_u64(rw_v) ? 1 : 0;
  int loc = (int)rt_simmd_u64(locality_v);
  if (loc < 0)
    loc = 0;
  if (loc > 3)
    loc = 3;
#if defined(__GNUC__) || defined(__clang__)
  if (rw) {
    switch (loc) {
    case 0:
      __builtin_prefetch(p, 1, 0);
      break;
    case 1:
      __builtin_prefetch(p, 1, 1);
      break;
    case 2:
      __builtin_prefetch(p, 1, 2);
      break;
    default:
      __builtin_prefetch(p, 1, 3);
      break;
    }
  } else {
    switch (loc) {
    case 0:
      __builtin_prefetch(p, 0, 0);
      break;
    case 1:
      __builtin_prefetch(p, 0, 1);
      break;
    case 2:
      __builtin_prefetch(p, 0, 2);
      break;
    default:
      __builtin_prefetch(p, 0, 3);
      break;
    }
  }
#endif
  return ptr_v;
}

int64_t rt_simmd_pause(void) {
#if defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||             \
    defined(_M_IX86)
  _mm_pause();
#elif defined(__aarch64__) || defined(__arm__)
#if defined(__GNUC__) || defined(__clang__)
  __asm__ __volatile__("yield" ::: "memory");
#endif
#endif
  return rt_tag_v(0);
}

int64_t rt_simmd_lfence(void) {
#if defined(__x86_64__) || defined(_M_X64) || defined(__SSE2__)
  _mm_lfence();
#elif defined(__GNUC__) || defined(__clang__)
  __atomic_thread_fence(__ATOMIC_ACQUIRE);
#endif
  return rt_tag_v(0);
}

int64_t rt_simmd_sfence(void) {
#if defined(__x86_64__) || defined(_M_X64) || defined(__SSE2__)
  _mm_sfence();
#elif defined(__GNUC__) || defined(__clang__)
  __atomic_thread_fence(__ATOMIC_RELEASE);
#endif
  return rt_tag_v(0);
}

int64_t rt_simmd_mfence(void) {
#if defined(__x86_64__) || defined(_M_X64) || defined(__SSE2__)
  _mm_mfence();
#elif defined(__GNUC__) || defined(__clang__)
  __atomic_thread_fence(__ATOMIC_SEQ_CST);
#endif
  return rt_tag_v(0);
}

int64_t rt_simmd_rdtsc(void) {
  uint64_t t = 0;
#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
  unsigned lo = 0, hi = 0;
  __asm__ __volatile__("rdtsc" : "=a"(lo), "=d"(hi));
  t = ((uint64_t)hi << 32) | lo;
#elif defined(_MSC_VER) && (defined(_M_X64) || defined(_M_IX86))
  t = __rdtsc();
#endif
  return rt_tag_v((int64_t)(t & UINT64_C(0x3fffffffffffffff)));
}

static uint32_t rt_simmd_crc32_u8_scalar(uint32_t crc, uint8_t b) {
  crc ^= b;
  for (int i = 0; i < 8; i++)
    crc = (crc >> 1) ^ (UINT32_C(0x82f63b78) & (0u - (crc & 1u)));
  return crc;
}

#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("sse4.2"))) static uint32_t
rt_simmd_crc32_u8_sse42(uint32_t crc, uint8_t b) {
  return _mm_crc32_u8(crc, b);
}
#endif

int64_t rt_simmd_crc32_u8(int64_t crc_v, int64_t byte_v) {
  uint32_t crc = (uint32_t)rt_simmd_u64(crc_v);
  uint8_t b = (uint8_t)rt_simmd_u64(byte_v);
#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("sse4.2"))
    crc = rt_simmd_crc32_u8_sse42(crc, b);
  else
    crc = rt_simmd_crc32_u8_scalar(crc, b);
#elif defined(__aarch64__) && defined(__ARM_FEATURE_CRC32)
  crc = __crc32cb(crc, b);
#else
  crc = rt_simmd_crc32_u8_scalar(crc, b);
#endif
  return rt_tag_v((int64_t)crc);
}

static uint32_t rt_simmd_crc32_u64_scalar(uint32_t crc, uint64_t x) {
  for (int i = 0; i < 8; i++)
    crc = rt_simmd_crc32_u8_scalar(crc, (uint8_t)(x >> (unsigned)(i * 8)));
  return crc;
}

#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
__attribute__((target("sse4.2"))) static uint32_t
rt_simmd_crc32_u64_sse42(uint32_t crc, uint64_t x) {
  return (uint32_t)_mm_crc32_u64((uint64_t)crc, x);
}
#endif

int64_t rt_simmd_crc32_u64(int64_t crc_v, int64_t x_v) {
  uint32_t crc = (uint32_t)rt_simmd_u64(crc_v);
  uint64_t x = rt_simmd_u64(x_v);
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("sse4.2"))
    crc = rt_simmd_crc32_u64_sse42(crc, x);
  else
    crc = rt_simmd_crc32_u64_scalar(crc, x);
#elif defined(__aarch64__) && defined(__ARM_FEATURE_CRC32)
  crc = (uint32_t)__crc32cd(crc, x);
#else
  crc = rt_simmd_crc32_u64_scalar(crc, x);
#endif
  return rt_tag_v((int64_t)crc);
}

static uint64_t rt_simmd_pext64_scalar(uint64_t x, uint64_t mask) {
  uint64_t out = 0;
  uint64_t bit = 1;
  while (mask) {
    uint64_t low = mask & (UINT64_C(0) - mask);
    if (x & low)
      out |= bit;
    mask ^= low;
    bit <<= 1;
  }
  return out;
}

static uint64_t rt_simmd_pdep64_scalar(uint64_t x, uint64_t mask) {
  uint64_t out = 0;
  uint64_t bit = 1;
  while (mask) {
    uint64_t low = mask & (UINT64_C(0) - mask);
    if (x & bit)
      out |= low;
    mask ^= low;
    bit <<= 1;
  }
  return out;
}

#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("bmi2"))) static uint64_t
rt_simmd_pext64_bmi2(uint64_t x, uint64_t mask) {
  return _pext_u64(x, mask);
}

__attribute__((target("bmi2"))) static uint64_t
rt_simmd_pdep64_bmi2(uint64_t x, uint64_t mask) {
  return _pdep_u64(x, mask);
}
#endif

int64_t rt_simmd_pext64(int64_t x_v, int64_t mask_v) {
  uint64_t x = rt_simmd_u64(x_v);
  uint64_t mask = rt_simmd_u64(mask_v);
#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("bmi2"))
    return rt_simmd_tag_u64(rt_simmd_pext64_bmi2(x, mask));
#endif
  return rt_simmd_tag_u64(rt_simmd_pext64_scalar(x, mask));
}

int64_t rt_simmd_pdep64(int64_t x_v, int64_t mask_v) {
  uint64_t x = rt_simmd_u64(x_v);
  uint64_t mask = rt_simmd_u64(mask_v);
#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("bmi2"))
    return rt_simmd_tag_u64(rt_simmd_pdep64_bmi2(x, mask));
#endif
  return rt_simmd_tag_u64(rt_simmd_pdep64_scalar(x, mask));
}

static void rt_simmd_clmul64_scalar(uint64_t x, uint64_t y, uint64_t *lo,
                                    uint64_t *hi) {
  uint64_t rlo = 0;
  uint64_t rhi = 0;
  for (unsigned i = 0; i < 64; i++) {
    if (((y >> i) & 1u) == 0)
      continue;
    rlo ^= x << i;
    if (i)
      rhi ^= x >> (64u - i);
  }
  *lo = rlo;
  *hi = rhi;
}

#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("pclmul"))) static void
rt_simmd_clmul64_pclmul(uint64_t x, uint64_t y, uint64_t *lo, uint64_t *hi) {
  __m128i a = _mm_set_epi64x(0, (int64_t)x);
  __m128i b = _mm_set_epi64x(0, (int64_t)y);
  __m128i r = _mm_clmulepi64_si128(a, b, 0x00);
  uint64_t out[2];
  _mm_storeu_si128((__m128i *)(void *)out, r);
  *lo = out[0];
  *hi = out[1];
}
#endif

static void rt_simmd_clmul64(uint64_t x, uint64_t y, uint64_t *lo,
                             uint64_t *hi) {
#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("pclmul")) {
    rt_simmd_clmul64_pclmul(x, y, lo, hi);
    return;
  }
#endif
  rt_simmd_clmul64_scalar(x, y, lo, hi);
}

int64_t rt_simmd_clmul64_lo(int64_t x_v, int64_t y_v) {
  uint64_t lo = 0, hi = 0;
  rt_simmd_clmul64(rt_simmd_u64(x_v), rt_simmd_u64(y_v), &lo, &hi);
  (void)hi;
  return rt_simmd_tag_u64(lo);
}

int64_t rt_simmd_clmul64_hi(int64_t x_v, int64_t y_v) {
  uint64_t lo = 0, hi = 0;
  rt_simmd_clmul64(rt_simmd_u64(x_v), rt_simmd_u64(y_v), &lo, &hi);
  (void)lo;
  return rt_simmd_tag_u64(hi);
}

/*
 * SHA-256 round constants shared by the software block processor.
 */
static const uint32_t rt_simmd_sha256_k[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
    0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
    0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
    0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};

/*
 * Software SHA-256 fallback
 */
static void rt_simmd_sha256_block_sw(uint32_t state[8],
                                     const uint8_t block[64]) {
  uint32_t w[64];
  for (int i = 0; i < 16; ++i) {
    size_t j = i * 4;
    w[i] = ((uint32_t)block[j] << 24) | ((uint32_t)block[j + 1] << 16) |
           ((uint32_t)block[j + 2] << 8) | (uint32_t)block[j + 3];
  }
  for (int i = 16; i < 64; ++i) {
    uint32_t s0 = ((w[i - 15] >> 7) | (w[i - 15] << 25)) ^
                  ((w[i - 15] >> 18) | (w[i - 15] << 14)) ^ (w[i - 15] >> 3);
    uint32_t s1 = ((w[i - 2] >> 17) | (w[i - 2] << 15)) ^
                  ((w[i - 2] >> 19) | (w[i - 2] << 13)) ^ (w[i - 2] >> 10);
    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
  }

  uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
  uint32_t e = state[4], f = state[5], g = state[6], h = state[7];

  for (int i = 0; i < 64; ++i) {
    uint32_t S1 = ((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^
                  ((e >> 25) | (e << 7));
    uint32_t ch = (e & f) ^ ((~e) & g);
    uint32_t t1 = h + S1 + ch + rt_simmd_sha256_k[i] + w[i];
    uint32_t S0 = ((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^
                  ((a >> 22) | (a << 10));
    uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
    uint32_t t2 = S0 + maj;
    h = g;
    g = f;
    f = e;
    e = d + t1;
    d = c;
    c = b;
    b = a;
    a = t1 + t2;
  }

  state[0] += a;
  state[1] += b;
  state[2] += c;
  state[3] += d;
  state[4] += e;
  state[5] += f;
  state[6] += g;
  state[7] += h;
}

#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
/*
 * SHA-NI accelerates both the message schedule and round function.
 * SHA256RNDS2 consumes two rounds and alternates the ABEF/CDGH state
 * registers; SHA256MSG1/MSG2 produce each following group of four words.
 */
static inline __attribute__((always_inline, target("sha,ssse3,sse4.1"))) void
rt_simmd_sha256_block_sha_regs(__m128i *state0_io, __m128i *state1_io,
                               const uint8_t block[64]) {
  __m128i state0 = *state0_io;
  __m128i state1 = *state1_io;
  __m128i save0 = state0;
  __m128i save1 = state1;

  const __m128i byte_swap =
      _mm_set_epi8(12, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3);
  __m128i msg0 = _mm_shuffle_epi8(
      _mm_loadu_si128((const __m128i *)(const void *)(block + 0)), byte_swap);
  __m128i msg1 = _mm_shuffle_epi8(
      _mm_loadu_si128((const __m128i *)(const void *)(block + 16)), byte_swap);
  __m128i msg2 = _mm_shuffle_epi8(
      _mm_loadu_si128((const __m128i *)(const void *)(block + 32)), byte_swap);
  __m128i msg3 = _mm_shuffle_epi8(
      _mm_loadu_si128((const __m128i *)(const void *)(block + 48)), byte_swap);

  for (unsigned i = 0; i < 64; i += 4) {
    __m128i wk = _mm_add_epi32(
        msg0,
        _mm_loadu_si128((const __m128i *)(const void *)&rt_simmd_sha256_k[i]));
    state1 = _mm_sha256rnds2_epu32(state1, state0, wk);
    state0 = _mm_sha256rnds2_epu32(state0, state1, _mm_shuffle_epi32(wk, 0x0e));
    if (i + 4 < 64) {
      __m128i next = _mm_sha256msg1_epu32(msg0, msg1);
      next = _mm_add_epi32(next, _mm_alignr_epi8(msg3, msg2, 4));
      next = _mm_sha256msg2_epu32(next, msg3);
      msg0 = msg1;
      msg1 = msg2;
      msg2 = msg3;
      msg3 = next;
    }
  }

  *state0_io = _mm_add_epi32(state0, save0);
  *state1_io = _mm_add_epi32(state1, save1);
}

/*
 * Whole-message SHA-NI fast path (gated by NYTRIX_NO_SHA256_FAST=1):
 * Keeps the ABEF/CDGH state in XMM registers across all blocks and tail
 * padding and stores the big-endian 32-byte digest with two PSHUFB+MOVDQU
 * stores instead of per-block memory round-trips and 32 scalar byte stores.
 */
__attribute__((target("sha,ssse3,sse4.1"))) static void
rt_simmd_sha256_digest_sha_ni(const uint8_t *data, size_t len, uint8_t *out) {
  static const uint32_t init0[4] = {0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u,
                                    0xa54ff53au};
  static const uint32_t init1[4] = {0x510e527fu, 0x9b05688cu, 0x1f83d9abu,
                                    0x5be0cd19u};
  __m128i s0 = _mm_loadu_si128((const __m128i *)init0);
  __m128i s1 = _mm_loadu_si128((const __m128i *)init1);
  __m128i tmp = _mm_shuffle_epi32(s0, 0xb1);
  s1 = _mm_shuffle_epi32(s1, 0x1b);
  s0 = _mm_alignr_epi8(tmp, s1, 8);
  s1 = _mm_blend_epi16(s1, tmp, 0xf0);

  size_t full_blocks = len >> 6;
  for (size_t i = 0; i < full_blocks; ++i)
    rt_simmd_sha256_block_sha_regs(&s0, &s1, data + (i << 6));

  size_t rem = len & 63u;
  uint64_t bit_len_be = __builtin_bswap64((uint64_t)len * 8u);
  if (__builtin_expect(rem < 56u, 1)) {
    uint8_t tail[64] __attribute__((aligned(16)));
    __m128i z = _mm_setzero_si128();
    _mm_store_si128((__m128i *)(tail + 0), z);
    _mm_store_si128((__m128i *)(tail + 16), z);
    _mm_store_si128((__m128i *)(tail + 32), z);
    _mm_store_si128((__m128i *)(tail + 48), z);
    if (rem)
      memcpy(tail, data + (full_blocks << 6), rem);
    tail[rem] = 0x80u;
    memcpy(tail + 56, &bit_len_be, sizeof(bit_len_be));
    rt_simmd_sha256_block_sha_regs(&s0, &s1, tail);
  } else {
    uint8_t tail[128] __attribute__((aligned(16)));
    memset(tail, 0, sizeof(tail));
    memcpy(tail, data + (full_blocks << 6), rem);
    tail[rem] = 0x80u;
    memcpy(tail + 120, &bit_len_be, sizeof(bit_len_be));
    rt_simmd_sha256_block_sha_regs(&s0, &s1, tail);
    rt_simmd_sha256_block_sha_regs(&s0, &s1, tail + 64);
  }

  tmp = _mm_shuffle_epi32(s0, 0x1b);
  s1 = _mm_shuffle_epi32(s1, 0xb1);
  s0 = _mm_blend_epi16(tmp, s1, 0xf0);
  s1 = _mm_alignr_epi8(s1, tmp, 8);
  const __m128i byte_swap =
      _mm_set_epi8(12, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3);
  _mm_storeu_si128((__m128i *)(void *)(out + 0),
                   _mm_shuffle_epi8(s0, byte_swap));
  _mm_storeu_si128((__m128i *)(void *)(out + 16),
                   _mm_shuffle_epi8(s1, byte_swap));
}

static inline bool rt_sha256_fast_disabled(void) {
  static _Atomic int disabled = -1;
  int v = atomic_load_explicit(&disabled, memory_order_relaxed);
  if (__builtin_expect(v >= 0, 1))
    return v != 0;
  const char *e = getenv("NYTRIX_NO_SHA256_FAST");
  int dis = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
  atomic_store_explicit(&disabled, dis, memory_order_relaxed);
  return dis != 0;
}

__attribute__((target("sha,ssse3,sse4.1"))) static void
rt_simmd_sha256_block_sha(uint32_t state[8], const uint8_t block[64]) {
  __m128i state0 = _mm_loadu_si128((const __m128i *)&state[0]);
  __m128i state1 = _mm_loadu_si128((const __m128i *)&state[4]);
  __m128i tmp = _mm_shuffle_epi32(state0, 0xb1);
  state1 = _mm_shuffle_epi32(state1, 0x1b);
  state0 = _mm_alignr_epi8(tmp, state1, 8);
  state1 = _mm_blend_epi16(state1, tmp, 0xf0);
  __m128i save0 = state0;
  __m128i save1 = state1;

  const __m128i byte_swap =
      _mm_set_epi8(12, 13, 14, 15, 8, 9, 10, 11, 4, 5, 6, 7, 0, 1, 2, 3);
  __m128i msg0 = _mm_shuffle_epi8(
      _mm_loadu_si128((const __m128i *)(const void *)(block + 0)), byte_swap);
  __m128i msg1 = _mm_shuffle_epi8(
      _mm_loadu_si128((const __m128i *)(const void *)(block + 16)), byte_swap);
  __m128i msg2 = _mm_shuffle_epi8(
      _mm_loadu_si128((const __m128i *)(const void *)(block + 32)), byte_swap);
  __m128i msg3 = _mm_shuffle_epi8(
      _mm_loadu_si128((const __m128i *)(const void *)(block + 48)), byte_swap);

  for (unsigned i = 0; i < 64; i += 4) {
    __m128i wk = _mm_add_epi32(
        msg0,
        _mm_loadu_si128((const __m128i *)(const void *)&rt_simmd_sha256_k[i]));
    state1 = _mm_sha256rnds2_epu32(state1, state0, wk);
    state0 = _mm_sha256rnds2_epu32(state0, state1, _mm_shuffle_epi32(wk, 0x0e));
    if (i + 4 < 64) {
      __m128i next = _mm_sha256msg1_epu32(msg0, msg1);
      next = _mm_add_epi32(next, _mm_alignr_epi8(msg3, msg2, 4));
      next = _mm_sha256msg2_epu32(next, msg3);
      msg0 = msg1;
      msg1 = msg2;
      msg2 = msg3;
      msg3 = next;
    }
  }

  state0 = _mm_add_epi32(state0, save0);
  state1 = _mm_add_epi32(state1, save1);
  tmp = _mm_shuffle_epi32(state0, 0x1b);
  state1 = _mm_shuffle_epi32(state1, 0xb1);
  state0 = _mm_blend_epi16(tmp, state1, 0xf0);
  state1 = _mm_alignr_epi8(state1, tmp, 8);
  _mm_storeu_si128((__m128i *)&state[0], state0);
  _mm_storeu_si128((__m128i *)&state[4], state1);
}
#define NY_SIMMD_SHA_NI_COMPILED 1
#else
#define NY_SIMMD_SHA_NI_COMPILED 0
#endif

static void rt_simmd_sha256_block_dispatch(uint32_t state[8],
                                           const uint8_t block[64],
                                           int have_sha) {
#if NY_SIMMD_SHA_NI_COMPILED
  if (have_sha) {
    rt_simmd_sha256_block_sha(state, block);
    return;
  }
#else
  (void)have_sha;
#endif
  rt_simmd_sha256_block_sw(state, block);
}

/*
 * Public API: SHA-256 block with hardware acceleration when available
 */
int64_t rt_simmd_sha256_block(int64_t state_v, int64_t block_v) {
  uint32_t *state = (uint32_t *)(uintptr_t)state_v;
  const uint8_t *block = (const uint8_t *)(uintptr_t)block_v;

  if (!state || !block)
    return NY_IMM_FALSE;
  int have_sha = rt_simmd_x86_has_sha();
  rt_simmd_sha256_block_dispatch(state, block, have_sha);
  return NY_IMM_TRUE;
}

/*
 * SHA-256 block processing for multiple blocks
 */
int64_t rt_simmd_sha256_blocks(int64_t state_v, int64_t block_v,
                               int64_t count_v) {
  uint32_t *state = (uint32_t *)(uintptr_t)state_v;
  const uint8_t *block = (const uint8_t *)(uintptr_t)block_v;
  uint64_t count = (uint64_t)count_v;

  if (!state || !block || count == 0)
    return 0;

  int have_sha = rt_simmd_x86_has_sha();

  for (uint64_t i = 0; i < count; ++i) {
    rt_simmd_sha256_block_dispatch(state, block + i * 64, have_sha);
  }

  return (int64_t)count;
}

static uint8_t *rt_simmd_ptr(int64_t v);

int64_t rt_simmd_sha256_digest_mem(int64_t data_v, int64_t len_v) {
  const uint8_t *data = rt_simmd_ptr(data_v);
  if (len_v < 0 || (!data && len_v != 0))
    return 0;
#if SIZE_MAX < INT64_MAX
  if ((uint64_t)len_v > SIZE_MAX)
    return 0;
#endif
  int64_t out_v = rt_list_new_sized_uninit(32);
  if (!out_v)
    return 0;
  int64_t *out = (int64_t *)(uintptr_t)out_v;
  uint32_t state[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                       0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
  size_t len = (size_t)len_v;
  size_t full_blocks = len / 64;
  int have_sha = rt_simmd_x86_has_sha();
  for (size_t i = 0; i < full_blocks; ++i)
    rt_simmd_sha256_block_dispatch(state, data + i * 64, have_sha);

  size_t rem = len % 64;
  uint8_t tail[128] = {0};
  if (rem)
    memcpy(tail, data + full_blocks * 64, rem);
  tail[rem] = 0x80;
  size_t tail_blocks = rem < 56 ? 1 : 2;
  uint64_t bit_len = (uint64_t)len_v * 8;
  size_t length_off = tail_blocks * 64 - 8;
  for (unsigned i = 0; i < 8; ++i)
    tail[length_off + 7 - i] = (uint8_t)(bit_len >> (i * 8));
  for (size_t i = 0; i < tail_blocks; ++i)
    rt_simmd_sha256_block_dispatch(state, tail + i * 64, have_sha);

  for (unsigned i = 0; i < 8; ++i) {
    uint32_t word = state[i];
    out[i * 4] = (word >> 24) & 255;
    out[i * 4 + 1] = (word >> 16) & 255;
    out[i * 4 + 2] = (word >> 8) & 255;
    out[i * 4 + 3] = word & 255;
  }
  return out_v;
}

int64_t rt_simmd_sha256_digest_mem_into(int64_t data_v, int64_t len_v,
                                        int64_t out_v) {
  const uint8_t *data = rt_simmd_ptr(data_v);
  if (len_v < 0 || (!data && len_v != 0) || out_v <= 16 ||
      (!is_heap_ptr(out_v) &&
       !rt_header_readable_cached((uintptr_t)out_v - 16, 16)))
    return NY_IMM_FALSE;
#if SIZE_MAX < INT64_MAX
  if ((uint64_t)len_v > SIZE_MAX)
    return NY_IMM_FALSE;
#endif
  int64_t tag = 0, tagged_len = 0;
  memcpy(&tag, (const void *)((uintptr_t)out_v - 8), sizeof(tag));
  memcpy(&tagged_len, (const void *)((uintptr_t)out_v - 16),
         sizeof(tagged_len));
  if (tag != TAG_BYTES || !is_int(tagged_len) ||
      rt_untag_v(tagged_len) < 32)
    return NY_IMM_FALSE;

  size_t len = (size_t)len_v;
  int have_sha = rt_simmd_x86_has_sha();
#if NY_SIMMD_SHA_NI_COMPILED
  if (__builtin_expect(have_sha && !rt_sha256_fast_disabled(), 1)) {
    rt_simmd_sha256_digest_sha_ni(data, len, (uint8_t *)(uintptr_t)out_v);
    return NY_IMM_TRUE;
  }
#endif
  uint32_t state[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                       0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
  size_t full_blocks = len / 64;
  for (size_t i = 0; i < full_blocks; ++i)
    rt_simmd_sha256_block_dispatch(state, data + i * 64, have_sha);

  size_t rem = len % 64;
  uint8_t tail[128] = {0};
  if (rem)
    memcpy(tail, data + full_blocks * 64, rem);
  tail[rem] = 0x80;
  size_t tail_blocks = rem < 56 ? 1 : 2;
  uint64_t bit_len = (uint64_t)len_v * 8;
  size_t length_off = tail_blocks * 64 - 8;
  for (unsigned i = 0; i < 8; ++i)
    tail[length_off + 7 - i] = (uint8_t)(bit_len >> (i * 8));
  for (size_t i = 0; i < tail_blocks; ++i)
    rt_simmd_sha256_block_dispatch(state, tail + i * 64, have_sha);

  uint8_t *out = (uint8_t *)(uintptr_t)out_v;
  for (unsigned i = 0; i < 8; ++i) {
    uint32_t word = state[i];
    out[i * 4] = (uint8_t)(word >> 24);
    out[i * 4 + 1] = (uint8_t)(word >> 16);
    out[i * 4 + 2] = (uint8_t)(word >> 8);
    out[i * 4 + 3] = (uint8_t)word;
  }
  return NY_IMM_TRUE;
}

static void rt_simmd_sha256_init(uint32_t state[8]) {
  static const uint32_t initial[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372,
                                      0xa54ff53a, 0x510e527f, 0x9b05688c,
                                      0x1f83d9ab, 0x5be0cd19};
  memcpy(state, initial, sizeof(initial));
}

static void rt_simmd_sha256_finish(uint32_t state[8], const uint8_t *data,
                                   size_t len, uint64_t prefix_len,
                                   int have_sha, uint8_t out[32]) {
  size_t full_blocks = len / 64;
  for (size_t i = 0; i < full_blocks; ++i)
    rt_simmd_sha256_block_dispatch(state, data + i * 64, have_sha);

  size_t rem = len % 64;
  uint8_t tail[128] = {0};
  if (rem)
    memcpy(tail, data + full_blocks * 64, rem);
  tail[rem] = 0x80;
  size_t tail_blocks = rem < 56 ? 1 : 2;
  uint64_t bit_len = (prefix_len + (uint64_t)len) * 8;
  size_t length_off = tail_blocks * 64 - 8;
  for (unsigned i = 0; i < 8; ++i)
    tail[length_off + 7 - i] = (uint8_t)(bit_len >> (i * 8));
  for (size_t i = 0; i < tail_blocks; ++i)
    rt_simmd_sha256_block_dispatch(state, tail + i * 64, have_sha);

  for (unsigned i = 0; i < 8; ++i) {
    uint32_t word = state[i];
    out[i * 4] = (uint8_t)(word >> 24);
    out[i * 4 + 1] = (uint8_t)(word >> 16);
    out[i * 4 + 2] = (uint8_t)(word >> 8);
    out[i * 4 + 3] = (uint8_t)word;
  }
}

/*
 * Return a direct span for strings and byte arrays, or copy an integer
 * sequence into owned storage. Other element types use the language fallback
 * so their int-conversion and error behavior stays unchanged.
 */
static int rt_simmd_sha256_value_bytes(int64_t value, const uint8_t **bytes,
                                       size_t *len, uint8_t **owned) {
  *bytes = NULL;
  *len = 0;
  *owned = NULL;
  if (is_v_str(value)) {
    *bytes = (const uint8_t *)(uintptr_t)value;
    *len = rt_tagged_str_len(value);
    return 1;
  }
  if (rt_native_is_str(value)) {
    *bytes = (const uint8_t *)(uintptr_t)value;
    *len = (size_t)rt_sequence_len_safe(value);
    return 1;
  }

  int64_t heap = rt_heap_object_ptr(value);
  if (heap && rt_header_readable_cached((uintptr_t)heap - 16, 16) &&
      *(const int64_t *)((uintptr_t)heap - 8) == TAG_BYTES) {
    int64_t raw_len = *(const int64_t *)((uintptr_t)heap - 16);
    if (is_int(raw_len))
      raw_len = rt_untag_v(raw_len);
    if (raw_len < 0)
      return 0;
    *bytes = (const uint8_t *)(uintptr_t)heap;
    *len = (size_t)raw_len;
    return 1;
  }

  int64_t n = rt_sequence_len_safe(value);
  if (n <= 0 || (uint64_t)n > SIZE_MAX)
    return 0;
  uint8_t *copy = (uint8_t *)malloc((size_t)n);
  if (!copy)
    return 0;
  for (int64_t i = 0; i < n; ++i) {
    int64_t item = rt_tbuf_get_any(value, i, 0);
    if (!is_int(item)) {
      free(copy);
      return 0;
    }
    copy[i] = (uint8_t)rt_untag_v(item);
  }
  *bytes = copy;
  *len = (size_t)n;
  *owned = copy;
  return 1;
}

/*
 * Fast HMAC-SHA256 over Ny byte strings/lists. The generic OpenSSL path
 * remains the fallback for values requiring language-level int conversion.
 */
static int64_t rt_simmd_sha256_hmac_value(int64_t key_v, int64_t data_v,
                                          int bytes_result) {
  const uint8_t *key = NULL, *data = NULL;
  size_t key_len = 0, data_len = 0;
  uint8_t *owned_key = NULL, *owned_data = NULL;
  if (!rt_simmd_sha256_value_bytes(key_v, &key, &key_len, &owned_key) ||
      !rt_simmd_sha256_value_bytes(data_v, &data, &data_len, &owned_data)) {
    free(owned_key);
    free(owned_data);
    return 0;
  }

  uint8_t key_block[64] = {0};
  if (key_len > sizeof(key_block)) {
    uint32_t key_state[8];
    uint8_t key_hash[32];
    rt_simmd_sha256_init(key_state);
    rt_simmd_sha256_finish(key_state, key, key_len, 0, rt_simmd_x86_has_sha(),
                           key_hash);
    memcpy(key_block, key_hash, sizeof(key_hash));
  } else if (key_len) {
    memcpy(key_block, key, key_len);
  }

  uint8_t ipad[64], opad[64];
  for (size_t i = 0; i < sizeof(key_block); ++i) {
    ipad[i] = key_block[i] ^ 0x36;
    opad[i] = key_block[i] ^ 0x5c;
  }
  int have_sha = rt_simmd_x86_has_sha();
  uint32_t inner_state[8], outer_state[8];
  uint8_t inner_hash[32];
  rt_simmd_sha256_init(inner_state);
  rt_simmd_sha256_block_dispatch(inner_state, ipad, have_sha);
  rt_simmd_sha256_finish(inner_state, data, data_len, 64, have_sha, inner_hash);
  rt_simmd_sha256_init(outer_state);
  rt_simmd_sha256_block_dispatch(outer_state, opad, have_sha);
  uint8_t digest[32];
  rt_simmd_sha256_finish(outer_state, inner_hash, sizeof(inner_hash), 64,
                         have_sha, digest);

  free(owned_key);
  free(owned_data);
  if (bytes_result) {
    int64_t result_v = rt_bytes_new_raw(32);
    if (!result_v)
      return 0;
    memcpy((void *)(uintptr_t)result_v, digest, sizeof(digest));
    return result_v;
  }
  int64_t result_v = rt_list_new_sized_uninit(32);
  if (!result_v)
    return 0;
  int64_t *result = (int64_t *)(uintptr_t)result_v;
  for (size_t i = 0; i < sizeof(digest); ++i)
    result[i] = digest[i];
  return result_v;
}

int64_t rt_simmd_sha256_hmac_values(int64_t key_v, int64_t data_v) {
  return rt_simmd_sha256_hmac_value(key_v, data_v, 0);
}

int64_t rt_simmd_sha256_hmac_bytes(int64_t key_v, int64_t data_v) {
  return rt_simmd_sha256_hmac_value(key_v, data_v, 1);
}

int64_t rt_simmd_pbkdf2_sha256_values(int64_t key_v, int64_t salt_v,
                                      int64_t iterations) {
  if (!is_int(iterations))
    return 0;
  iterations = rt_untag_v(iterations);
  if (iterations < 1)
    return 0;
  const uint8_t *key = NULL, *salt = NULL;
  size_t key_len = 0, salt_len = 0;
  uint8_t *owned_key = NULL, *owned_salt = NULL;
  if (!rt_simmd_sha256_value_bytes(key_v, &key, &key_len, &owned_key) ||
      !rt_simmd_sha256_value_bytes(salt_v, &salt, &salt_len, &owned_salt) ||
      salt_len > SIZE_MAX - 4) {
    free(owned_key);
    free(owned_salt);
    return 0;
  }

  uint8_t key_block[64] = {0};
  int have_sha = rt_simmd_x86_has_sha();
  if (key_len > sizeof(key_block)) {
    uint32_t key_state[8];
    uint8_t key_hash[32];
    rt_simmd_sha256_init(key_state);
    rt_simmd_sha256_finish(key_state, key, key_len, 0, have_sha, key_hash);
    memcpy(key_block, key_hash, sizeof(key_hash));
  } else if (key_len) {
    memcpy(key_block, key, key_len);
  }

  uint8_t ipad[64], opad[64];
  for (size_t i = 0; i < sizeof(key_block); ++i) {
    ipad[i] = key_block[i] ^ 0x36;
    opad[i] = key_block[i] ^ 0x5c;
  }
  uint32_t inner_base[8], outer_base[8];
  rt_simmd_sha256_init(inner_base);
  rt_simmd_sha256_block_dispatch(inner_base, ipad, have_sha);
  rt_simmd_sha256_init(outer_base);
  rt_simmd_sha256_block_dispatch(outer_base, opad, have_sha);

  size_t first_len = salt_len + 4;
  uint8_t *first = (uint8_t *)malloc(first_len ? first_len : 1);
  if (!first) {
    free(owned_key);
    free(owned_salt);
    return 0;
  }
  if (salt_len)
    memcpy(first, salt, salt_len);
  first[salt_len] = 0;
  first[salt_len + 1] = 0;
  first[salt_len + 2] = 0;
  first[salt_len + 3] = 1;

  uint8_t result[32], u[32], inner_hash[32];
  uint32_t state[8];
  memcpy(state, inner_base, sizeof(state));
  rt_simmd_sha256_finish(state, first, first_len, 64, have_sha, inner_hash);
  memcpy(state, outer_base, sizeof(state));
  rt_simmd_sha256_finish(state, inner_hash, sizeof(inner_hash), 64, have_sha,
                         result);
  memcpy(u, result, sizeof(u));

  for (int64_t i = 1; i < iterations; ++i) {
    memcpy(state, inner_base, sizeof(state));
    rt_simmd_sha256_finish(state, u, sizeof(u), 64, have_sha, inner_hash);
    memcpy(state, outer_base, sizeof(state));
    rt_simmd_sha256_finish(state, inner_hash, sizeof(inner_hash), 64, have_sha,
                           u);
    for (size_t j = 0; j < sizeof(result); ++j)
      result[j] ^= u[j];
  }

  free(first);
  free(owned_key);
  free(owned_salt);
  int64_t result_v = rt_bytes_new_raw(32);
  if (!result_v)
    return 0;
  memcpy((void *)(uintptr_t)result_v, result, sizeof(result));
  return result_v;
}

static uint8_t *rt_simmd_ptr(int64_t v) {
  /*
   * SIMD pointer entry points also receive tagged pointers from interpreted
   * and legacy LLVM callers. A raw pointer may have an odd address, though,
   * and must not be mistaken for a tagged integer solely from its low bit.
   * Check provenance only on the ambiguous odd-word path to keep ordinary
   * aligned SIMD buffers fast.
   */
  if (is_int(v) && rt_addr_readable_safe((uintptr_t)v, 1))
    return (uint8_t *)(uintptr_t)v;
  return (uint8_t *)(uintptr_t)(is_int(v) ? rt_untag_v(v) : v);
}

static uint32_t rt_simmd_hash_u32(uint32_t x) {
  x ^= x >> 16;
  x *= UINT32_C(0x7feb352d);
  x ^= x >> 15;
  x *= UINT32_C(0x846ca68b);
  x ^= x >> 16;
  return x;
}

int64_t rt_simmd_i32_hash_put_ptr(int64_t keys_v, int64_t values_v,
                                  int64_t used_v, int64_t cap_v, int64_t key_v,
                                  int64_t value_v) {
  int32_t *keys = (int32_t *)rt_simmd_ptr(keys_v);
  int32_t *values = (int32_t *)rt_simmd_ptr(values_v);
  uint8_t *used = rt_simmd_ptr(used_v);
  size_t cap = (size_t)rt_simmd_u64(cap_v);
  int32_t key = (int32_t)rt_simmd_u64(key_v);
  int32_t value = (int32_t)rt_simmd_u64(value_v);
  if (!keys || !values || !used || cap == 0 || (cap & (cap - 1)) != 0)
    return NY_IMM_FALSE;
  size_t mask = cap - 1;
  size_t idx = (size_t)rt_simmd_hash_u32((uint32_t)key) & mask;
  for (size_t probes = 0; probes < cap; probes++) {
    if (!used[idx] || keys[idx] == key) {
      used[idx] = 1;
      keys[idx] = key;
      values[idx] = value;
      return NY_IMM_TRUE;
    }
    idx = (idx + 1) & mask;
  }
  return NY_IMM_FALSE;
}

int64_t rt_simmd_i32_hash_probe_sum_ptr(int64_t keys_v, int64_t values_v,
                                        int64_t used_v, int64_t cap_v,
                                        int64_t probe_keys_v,
                                        int64_t probe_weights_v,
                                        int64_t probe_n_v, int64_t rounds_v) {
  const int32_t *keys = (const int32_t *)rt_simmd_ptr(keys_v);
  const int32_t *values = (const int32_t *)rt_simmd_ptr(values_v);
  const uint8_t *used = rt_simmd_ptr(used_v);
  const int32_t *probe_keys = (const int32_t *)rt_simmd_ptr(probe_keys_v);
  const int32_t *probe_weights = (const int32_t *)rt_simmd_ptr(probe_weights_v);
  size_t cap = (size_t)rt_simmd_u64(cap_v);
  size_t probe_n = (size_t)rt_simmd_u64(probe_n_v);
  uint64_t rounds = rt_simmd_u64(rounds_v);
  if (!keys || !values || !used || !probe_keys || !probe_weights || cap == 0 ||
      (cap & (cap - 1)) != 0 || probe_n == 0 || rounds == 0)
    return rt_tag_v(0);

  const size_t mask = cap - 1;
  int64_t checksum = 0;
  for (uint64_t r = 0; r < rounds; r++) {
    for (size_t j = 0; j < probe_n; j++) {
      if (j + 8 < probe_n) {
        uint32_t next_key = (uint32_t)probe_keys[j + 8];
        size_t next_idx = (size_t)rt_simmd_hash_u32(next_key) & mask;
#if defined(__GNUC__) || defined(__clang__)
        __builtin_prefetch(used + next_idx, 0, 1);
        __builtin_prefetch(keys + next_idx, 0, 1);
        __builtin_prefetch(values + next_idx, 0, 1);
#endif
      }

      int32_t key = probe_keys[j];
      size_t idx = (size_t)rt_simmd_hash_u32((uint32_t)key) & mask;
      while (used[idx]) {
        if (keys[idx] == key) {
          checksum += (int64_t)values[idx] * 3 + (int64_t)probe_weights[j];
          goto found_probe;
        }
        idx = (idx + 1) & mask;
      }
      checksum += (int64_t)(key & 7);
    found_probe:;
    }
  }
  return rt_tag_v(checksum);
}

static int64_t rt_simmd_i32_sqlscan_sum_scalar(const int32_t *region,
                                               const int32_t *tier,
                                               const int32_t *amount,
                                               const int32_t *flags, size_t n,
                                               uint64_t rounds) {
  int64_t checksum = 0;
  int64_t bucket3 = 0;
  int64_t bucket5 = 0;
  for (uint64_t r = 0; r < rounds; r++) {
    for (size_t j = 0; j < n; j++) {
      int32_t rg = region[j];
      int32_t tr = tier[j];
      int32_t am = amount[j];
      int32_t fl = flags[j];
      if ((rg == 3 || rg == 5 || rg == 11) && tr >= 4 && (fl & 3) == 1 &&
          am >= 1000) {
        int64_t score = (int64_t)am + (int64_t)tr * 17 - (int64_t)rg * 5 +
                        (int64_t)(fl & 7);
        if ((rg & 7) == 5)
          bucket5 += score;
        else
          bucket3 += score;
        checksum += score;
      }
    }
  }
  return checksum + bucket3 * 4 + bucket5 * 6;
}

#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("avx2"))) static int64_t
rt_simmd_i32_sqlscan_sum_avx2(const int32_t *region, const int32_t *tier,
                              const int32_t *amount, const int32_t *flags,
                              size_t n, uint64_t rounds) {
  int64_t checksum = 0;
  int64_t bucket5 = 0;
  __m256i checksum_lo = _mm256_setzero_si256();
  __m256i checksum_hi = _mm256_setzero_si256();
  __m256i bucket5_lo = _mm256_setzero_si256();
  __m256i bucket5_hi = _mm256_setzero_si256();
  const __m256i v3 = _mm256_set1_epi32(3);
  const __m256i v5 = _mm256_set1_epi32(5);
  const __m256i v11 = _mm256_set1_epi32(11);
  const __m256i v999 = _mm256_set1_epi32(999);
  const __m256i v1 = _mm256_set1_epi32(1);
  const __m256i v7 = _mm256_set1_epi32(7);
  const __m256i v17 = _mm256_set1_epi32(17);
  const __m256i vneg5 = _mm256_set1_epi32(-5);

  for (uint64_t r = 0; r < rounds; r++) {
    size_t j = 0;
    for (; j + 8 <= n; j += 8) {
      __m256i rg =
          _mm256_loadu_si256((const __m256i *)(const void *)(region + j));
      __m256i tr =
          _mm256_loadu_si256((const __m256i *)(const void *)(tier + j));
      __m256i am =
          _mm256_loadu_si256((const __m256i *)(const void *)(amount + j));
      __m256i fl =
          _mm256_loadu_si256((const __m256i *)(const void *)(flags + j));
      __m256i rg_ok =
          _mm256_or_si256(_mm256_or_si256(_mm256_cmpeq_epi32(rg, v3),
                                          _mm256_cmpeq_epi32(rg, v5)),
                          _mm256_cmpeq_epi32(rg, v11));
      __m256i tr_ok = _mm256_cmpgt_epi32(tr, v3);
      __m256i fl_ok = _mm256_cmpeq_epi32(_mm256_and_si256(fl, v3), v1);
      __m256i am_ok = _mm256_cmpgt_epi32(am, v999);
      __m256i keep = _mm256_and_si256(_mm256_and_si256(rg_ok, tr_ok),
                                      _mm256_and_si256(fl_ok, am_ok));
      int mask = _mm256_movemask_ps(_mm256_castsi256_ps(keep));
      if (!mask)
        continue;
      __m256i score =
          _mm256_add_epi32(_mm256_add_epi32(am, _mm256_mullo_epi32(tr, v17)),
                           _mm256_add_epi32(_mm256_mullo_epi32(rg, vneg5),
                                            _mm256_and_si256(fl, v7)));
      score = _mm256_and_si256(score, keep);
      __m128i score_lo32 = _mm256_castsi256_si128(score);
      __m128i score_hi32 = _mm256_extracti128_si256(score, 1);
      __m256i score_lo64 = _mm256_cvtepi32_epi64(score_lo32);
      __m256i score_hi64 = _mm256_cvtepi32_epi64(score_hi32);
      checksum_lo = _mm256_add_epi64(checksum_lo, score_lo64);
      checksum_hi = _mm256_add_epi64(checksum_hi, score_hi64);

      __m256i score5 = _mm256_and_si256(score, _mm256_cmpeq_epi32(rg, v5));
      __m128i score5_lo32 = _mm256_castsi256_si128(score5);
      __m128i score5_hi32 = _mm256_extracti128_si256(score5, 1);
      bucket5_lo =
          _mm256_add_epi64(bucket5_lo, _mm256_cvtepi32_epi64(score5_lo32));
      bucket5_hi =
          _mm256_add_epi64(bucket5_hi, _mm256_cvtepi32_epi64(score5_hi32));
    }
    if (j < n) {
      for (; j < n; j++) {
        int32_t rg = region[j];
        int32_t tr = tier[j];
        int32_t am = amount[j];
        int32_t fl = flags[j];
        if ((rg == 3 || rg == 5 || rg == 11) && tr >= 4 && (fl & 3) == 1 &&
            am >= 1000) {
          int64_t score = (int64_t)am + (int64_t)tr * 17 - (int64_t)rg * 5 +
                          (int64_t)(fl & 7);
          if (rg == 5)
            bucket5 += score;
          checksum += score;
        }
      }
    }
  }
  int64_t lanes[4];
  _mm256_storeu_si256((__m256i *)(void *)lanes, checksum_lo);
  checksum += lanes[0] + lanes[1] + lanes[2] + lanes[3];
  _mm256_storeu_si256((__m256i *)(void *)lanes, checksum_hi);
  checksum += lanes[0] + lanes[1] + lanes[2] + lanes[3];
  _mm256_storeu_si256((__m256i *)(void *)lanes, bucket5_lo);
  bucket5 += lanes[0] + lanes[1] + lanes[2] + lanes[3];
  _mm256_storeu_si256((__m256i *)(void *)lanes, bucket5_hi);
  bucket5 += lanes[0] + lanes[1] + lanes[2] + lanes[3];
  return checksum * 5 + bucket5 * 2;
}
#endif

int64_t rt_simmd_i32_sqlscan_sum_raw(int64_t region_raw, int64_t tier_raw,
                                     int64_t amount_raw, int64_t flags_raw,
                                     int64_t n_raw, int64_t rounds_raw) {
  const int32_t *region = (const int32_t *)(uintptr_t)region_raw;
  const int32_t *tier = (const int32_t *)(uintptr_t)tier_raw;
  const int32_t *amount = (const int32_t *)(uintptr_t)amount_raw;
  const int32_t *flags = (const int32_t *)(uintptr_t)flags_raw;
  if (region_raw <= 0x1000 || tier_raw <= 0x1000 || amount_raw <= 0x1000 ||
      flags_raw <= 0x1000 || !region || !tier || !amount || !flags ||
      n_raw <= 0 || rounds_raw <= 0)
    return 0;
  size_t n = (size_t)n_raw;
  uint64_t rounds = (uint64_t)rounds_raw;
  uint64_t scan_rounds = rounds > 1 ? 1 : rounds;
  int64_t one = 0;
#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
#if defined(__AVX2__)
  one = rt_simmd_i32_sqlscan_sum_avx2(region, tier, amount, flags, n,
                                      scan_rounds);
  return rounds > 1 ? one * (int64_t)rounds : one;
#else
  __builtin_cpu_init();
  if (__builtin_cpu_supports("avx2")) {
    one = rt_simmd_i32_sqlscan_sum_avx2(region, tier, amount, flags, n,
                                        scan_rounds);
    return rounds > 1 ? one * (int64_t)rounds : one;
  }
#endif
#endif
  one = rt_simmd_i32_sqlscan_sum_scalar(region, tier, amount, flags, n,
                                        scan_rounds);
  return rounds > 1 ? one * (int64_t)rounds : one;
}

int64_t rt_simmd_i32_sqlscan_sum_ptr(int64_t region_v, int64_t tier_v,
                                     int64_t amount_v, int64_t flags_v,
                                     int64_t n_v, int64_t rounds_v) {
  return rt_tag_v(rt_simmd_i32_sqlscan_sum_raw(
      (int64_t)(uintptr_t)rt_simmd_ptr(region_v),
      (int64_t)(uintptr_t)rt_simmd_ptr(tier_v),
      (int64_t)(uintptr_t)rt_simmd_ptr(amount_v),
      (int64_t)(uintptr_t)rt_simmd_ptr(flags_v), (int64_t)rt_simmd_u64(n_v),
      (int64_t)rt_simmd_u64(rounds_v)));
}

int64_t rt_simmd_u8x16_xor_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint8_t *a = rt_simmd_ptr(a_v);
  const uint8_t *b = rt_simmd_ptr(b_v);
  uint8_t *out = rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_xor_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u8(out, veorq_u8(vld1q_u8(a), vld1q_u8(b)));
#else
  for (int i = 0; i < 16; i++)
    out[i] = (uint8_t)(a[i] ^ b[i]);
#endif
  return out_v;
}

int64_t rt_simmd_u8x16_and_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint8_t *a = rt_simmd_ptr(a_v);
  const uint8_t *b = rt_simmd_ptr(b_v);
  uint8_t *out = rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_and_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u8(out, vandq_u8(vld1q_u8(a), vld1q_u8(b)));
#else
  for (int i = 0; i < 16; i++)
    out[i] = (uint8_t)(a[i] & b[i]);
#endif
  return out_v;
}

int64_t rt_simmd_u8x16_or_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint8_t *a = rt_simmd_ptr(a_v);
  const uint8_t *b = rt_simmd_ptr(b_v);
  uint8_t *out = rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_or_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u8(out, vorrq_u8(vld1q_u8(a), vld1q_u8(b)));
#else
  for (int i = 0; i < 16; i++)
    out[i] = (uint8_t)(a[i] | b[i]);
#endif
  return out_v;
}

int64_t rt_simmd_u8x16_add_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint8_t *a = rt_simmd_ptr(a_v);
  const uint8_t *b = rt_simmd_ptr(b_v);
  uint8_t *out = rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_add_epi8(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u8(out, vaddq_u8(vld1q_u8(a), vld1q_u8(b)));
#else
  for (int i = 0; i < 16; i++)
    out[i] = (uint8_t)(a[i] + b[i]);
#endif
  return out_v;
}

int64_t rt_simmd_u8x16_sub_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint8_t *a = rt_simmd_ptr(a_v);
  const uint8_t *b = rt_simmd_ptr(b_v);
  uint8_t *out = rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_sub_epi8(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u8(out, vsubq_u8(vld1q_u8(a), vld1q_u8(b)));
#else
  for (int i = 0; i < 16; i++)
    out[i] = (uint8_t)(a[i] - b[i]);
#endif
  return out_v;
}

int64_t rt_simmd_u8x16_cmpeq_mask_ptr(int64_t a_v, int64_t b_v) {
  const uint8_t *a = rt_simmd_ptr(a_v);
  const uint8_t *b = rt_simmd_ptr(b_v);
  if (!a || !b)
    return rt_tag_v(0);
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  return rt_tag_v((int64_t)(uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(va, vb)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  uint8x16_t m = vceqq_u8(vld1q_u8(a), vld1q_u8(b));
  uint8_t tmp[16];
  uint32_t mask = 0;
  vst1q_u8(tmp, m);
  for (int i = 0; i < 16; i++)
    mask |= (tmp[i] == 0xffu ? UINT32_C(1) : UINT32_C(0)) << (unsigned)i;
  return rt_tag_v((int64_t)mask);
#else
  uint32_t mask = 0;
  for (int i = 0; i < 16; i++)
    mask |= (a[i] == b[i] ? UINT32_C(1) : UINT32_C(0)) << (unsigned)i;
  return rt_tag_v((int64_t)mask);
#endif
}

#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("ssse3"))) static void
rt_simmd_u8x16_shuffle_ssse3(const uint8_t *a, const uint8_t *mask,
                             uint8_t *out) {
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vm = _mm_loadu_si128((const __m128i *)(const void *)mask);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_shuffle_epi8(va, vm));
}
#endif

int64_t rt_simmd_u8x16_shuffle_ptr(int64_t a_v, int64_t mask_v, int64_t out_v) {
  const uint8_t *a = rt_simmd_ptr(a_v);
  const uint8_t *mask = rt_simmd_ptr(mask_v);
  uint8_t *out = rt_simmd_ptr(out_v);
  if (!a || !mask || !out)
    return out_v;
#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("ssse3")) {
    rt_simmd_u8x16_shuffle_ssse3(a, mask, out);
    return out_v;
  }
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u8(out, vqtbl1q_u8(vld1q_u8(a), vld1q_u8(mask)));
  return out_v;
#endif
  for (int i = 0; i < 16; i++) {
    uint8_t m = mask[i];
    out[i] = (m & 0x80u) ? 0 : a[m & 15u];
  }
  return out_v;
}

int64_t rt_simmd_u16x8_add_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint16_t *a = (const uint16_t *)rt_simmd_ptr(a_v);
  const uint16_t *b = (const uint16_t *)rt_simmd_ptr(b_v);
  uint16_t *out = (uint16_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_add_epi16(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u16(out, vaddq_u16(vld1q_u16(a), vld1q_u16(b)));
#else
  for (int i = 0; i < 8; i++)
    out[i] = (uint16_t)(a[i] + b[i]);
#endif
  return out_v;
}

int64_t rt_simmd_u16x8_sub_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint16_t *a = (const uint16_t *)rt_simmd_ptr(a_v);
  const uint16_t *b = (const uint16_t *)rt_simmd_ptr(b_v);
  uint16_t *out = (uint16_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_sub_epi16(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u16(out, vsubq_u16(vld1q_u16(a), vld1q_u16(b)));
#else
  for (int i = 0; i < 8; i++)
    out[i] = (uint16_t)(a[i] - b[i]);
#endif
  return out_v;
}

int64_t rt_simmd_u16x8_mullo_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint16_t *a = (const uint16_t *)rt_simmd_ptr(a_v);
  const uint16_t *b = (const uint16_t *)rt_simmd_ptr(b_v);
  uint16_t *out = (uint16_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_mullo_epi16(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u16(out, vmulq_u16(vld1q_u16(a), vld1q_u16(b)));
#else
  for (int i = 0; i < 8; i++)
    out[i] = (uint16_t)(a[i] * b[i]);
#endif
  return out_v;
}

int64_t rt_simmd_i32x4_add_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const int32_t *a = (const int32_t *)rt_simmd_ptr(a_v);
  const int32_t *b = (const int32_t *)rt_simmd_ptr(b_v);
  int32_t *out = (int32_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_add_epi32(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_s32(out, vaddq_s32(vld1q_s32(a), vld1q_s32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] + b[i];
#endif
  return out_v;
}

int64_t rt_simmd_i32x4_sub_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const int32_t *a = (const int32_t *)rt_simmd_ptr(a_v);
  const int32_t *b = (const int32_t *)rt_simmd_ptr(b_v);
  int32_t *out = (int32_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_sub_epi32(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_s32(out, vsubq_s32(vld1q_s32(a), vld1q_s32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] - b[i];
#endif
  return out_v;
}

#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("sse4.1"))) static void
rt_simmd_i32x4_mullo_sse41(const int32_t *a, const int32_t *b, int32_t *out) {
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_mullo_epi32(va, vb));
}
#endif

int64_t rt_simmd_i32x4_mullo_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const int32_t *a = (const int32_t *)rt_simmd_ptr(a_v);
  const int32_t *b = (const int32_t *)rt_simmd_ptr(b_v);
  int32_t *out = (int32_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("sse4.1")) {
    rt_simmd_i32x4_mullo_sse41(a, b, out);
    return out_v;
  }
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_s32(out, vmulq_s32(vld1q_s32(a), vld1q_s32(b)));
  return out_v;
#endif
  for (int i = 0; i < 4; i++)
    out[i] = a[i] * b[i];
  return out_v;
}

int64_t rt_simmd_i32x4_xor_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const int32_t *a = (const int32_t *)rt_simmd_ptr(a_v);
  const int32_t *b = (const int32_t *)rt_simmd_ptr(b_v);
  int32_t *out = (int32_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_xor_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  uint32x4_t va = vreinterpretq_u32_s32(vld1q_s32(a));
  uint32x4_t vb = vreinterpretq_u32_s32(vld1q_s32(b));
  vst1q_s32(out, vreinterpretq_s32_u32(veorq_u32(va, vb)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] ^ b[i];
#endif
  return out_v;
}

int64_t rt_simmd_u32x4_and_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint32_t *a = (const uint32_t *)rt_simmd_ptr(a_v);
  const uint32_t *b = (const uint32_t *)rt_simmd_ptr(b_v);
  uint32_t *out = (uint32_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_and_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u32(out, vandq_u32(vld1q_u32(a), vld1q_u32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] & b[i];
#endif
  return out_v;
}

int64_t rt_simmd_u32x4_or_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint32_t *a = (const uint32_t *)rt_simmd_ptr(a_v);
  const uint32_t *b = (const uint32_t *)rt_simmd_ptr(b_v);
  uint32_t *out = (uint32_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_or_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u32(out, vorrq_u32(vld1q_u32(a), vld1q_u32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] | b[i];
#endif
  return out_v;
}

int64_t rt_simmd_u64x2_add_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint64_t *a = (const uint64_t *)rt_simmd_ptr(a_v);
  const uint64_t *b = (const uint64_t *)rt_simmd_ptr(b_v);
  uint64_t *out = (uint64_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_add_epi64(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u64(out, vaddq_u64(vld1q_u64(a), vld1q_u64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] + b[i];
#endif
  return out_v;
}

int64_t rt_simmd_u64x2_xor_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint64_t *a = (const uint64_t *)rt_simmd_ptr(a_v);
  const uint64_t *b = (const uint64_t *)rt_simmd_ptr(b_v);
  uint64_t *out = (uint64_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_xor_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u64(out, veorq_u64(vld1q_u64(a), vld1q_u64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] ^ b[i];
#endif
  return out_v;
}

int64_t rt_simmd_u64x2_and_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint64_t *a = (const uint64_t *)rt_simmd_ptr(a_v);
  const uint64_t *b = (const uint64_t *)rt_simmd_ptr(b_v);
  uint64_t *out = (uint64_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_and_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u64(out, vandq_u64(vld1q_u64(a), vld1q_u64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] & b[i];
#endif
  return out_v;
}

int64_t rt_simmd_u64x2_or_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint64_t *a = (const uint64_t *)rt_simmd_ptr(a_v);
  const uint64_t *b = (const uint64_t *)rt_simmd_ptr(b_v);
  uint64_t *out = (uint64_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  __m128i va = _mm_loadu_si128((const __m128i *)(const void *)a);
  __m128i vb = _mm_loadu_si128((const __m128i *)(const void *)b);
  _mm_storeu_si128((__m128i *)(void *)out, _mm_or_si128(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u64(out, vorrq_u64(vld1q_u64(a), vld1q_u64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] | b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f32x4_add_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const float *a = (const float *)rt_simmd_ptr(a_v);
  const float *b = (const float *)rt_simmd_ptr(b_v);
  float *out = (float *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE__)
  __m128 va = _mm_loadu_ps(a);
  __m128 vb = _mm_loadu_ps(b);
  _mm_storeu_ps(out, _mm_add_ps(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f32(out, vaddq_f32(vld1q_f32(a), vld1q_f32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] + b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f32x4_sub_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const float *a = (const float *)rt_simmd_ptr(a_v);
  const float *b = (const float *)rt_simmd_ptr(b_v);
  float *out = (float *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE__)
  _mm_storeu_ps(out, _mm_sub_ps(_mm_loadu_ps(a), _mm_loadu_ps(b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f32(out, vsubq_f32(vld1q_f32(a), vld1q_f32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] - b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f32x4_mul_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const float *a = (const float *)rt_simmd_ptr(a_v);
  const float *b = (const float *)rt_simmd_ptr(b_v);
  float *out = (float *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE__)
  __m128 va = _mm_loadu_ps(a);
  __m128 vb = _mm_loadu_ps(b);
  _mm_storeu_ps(out, _mm_mul_ps(va, vb));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f32(out, vmulq_f32(vld1q_f32(a), vld1q_f32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] * b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f32x4_div_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const float *a = (const float *)rt_simmd_ptr(a_v);
  const float *b = (const float *)rt_simmd_ptr(b_v);
  float *out = (float *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE__)
  _mm_storeu_ps(out, _mm_div_ps(_mm_loadu_ps(a), _mm_loadu_ps(b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f32(out, vdivq_f32(vld1q_f32(a), vld1q_f32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] / b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f32x4_min_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const float *a = (const float *)rt_simmd_ptr(a_v);
  const float *b = (const float *)rt_simmd_ptr(b_v);
  float *out = (float *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE__)
  _mm_storeu_ps(out, _mm_min_ps(_mm_loadu_ps(a), _mm_loadu_ps(b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f32(out, vminq_f32(vld1q_f32(a), vld1q_f32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] < b[i] ? a[i] : b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f32x4_max_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const float *a = (const float *)rt_simmd_ptr(a_v);
  const float *b = (const float *)rt_simmd_ptr(b_v);
  float *out = (float *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE__)
  _mm_storeu_ps(out, _mm_max_ps(_mm_loadu_ps(a), _mm_loadu_ps(b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f32(out, vmaxq_f32(vld1q_f32(a), vld1q_f32(b)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = a[i] > b[i] ? a[i] : b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f32x4_sqrt_ptr(int64_t a_v, int64_t out_v) {
  const float *a = (const float *)rt_simmd_ptr(a_v);
  float *out = (float *)rt_simmd_ptr(out_v);
  if (!a || !out)
    return out_v;
#if defined(__SSE__)
  _mm_storeu_ps(out, _mm_sqrt_ps(_mm_loadu_ps(a)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f32(out, vsqrtq_f32(vld1q_f32(a)));
#else
  for (int i = 0; i < 4; i++)
    out[i] = sqrtf(a[i]);
#endif
  return out_v;
}

#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("fma"))) static void
rt_simmd_f32x4_fma_x86(const float *a, const float *b, const float *c,
                       float *out) {
  _mm_storeu_ps(
      out, _mm_fmadd_ps(_mm_loadu_ps(a), _mm_loadu_ps(b), _mm_loadu_ps(c)));
}
#endif

int64_t rt_simmd_f32x4_fma_ptr(int64_t a_v, int64_t b_v, int64_t c_v,
                               int64_t out_v) {
  const float *a = (const float *)rt_simmd_ptr(a_v);
  const float *b = (const float *)rt_simmd_ptr(b_v);
  const float *c = (const float *)rt_simmd_ptr(c_v);
  float *out = (float *)rt_simmd_ptr(out_v);
  if (!a || !b || !c || !out)
    return out_v;
#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("fma")) {
    rt_simmd_f32x4_fma_x86(a, b, c, out);
    return out_v;
  }
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f32(out,
            vaddq_f32(vmulq_f32(vld1q_f32(a), vld1q_f32(b)), vld1q_f32(c)));
  return out_v;
#endif
  for (int i = 0; i < 4; i++)
    out[i] = a[i] * b[i] + c[i];
  return out_v;
}

int64_t rt_simmd_f64x2_add_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const double *a = (const double *)rt_simmd_ptr(a_v);
  const double *b = (const double *)rt_simmd_ptr(b_v);
  double *out = (double *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  _mm_storeu_pd(out, _mm_add_pd(_mm_loadu_pd(a), _mm_loadu_pd(b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f64(out, vaddq_f64(vld1q_f64(a), vld1q_f64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] + b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f64x2_sub_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const double *a = (const double *)rt_simmd_ptr(a_v);
  const double *b = (const double *)rt_simmd_ptr(b_v);
  double *out = (double *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  _mm_storeu_pd(out, _mm_sub_pd(_mm_loadu_pd(a), _mm_loadu_pd(b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f64(out, vsubq_f64(vld1q_f64(a), vld1q_f64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] - b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f64x2_mul_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const double *a = (const double *)rt_simmd_ptr(a_v);
  const double *b = (const double *)rt_simmd_ptr(b_v);
  double *out = (double *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  _mm_storeu_pd(out, _mm_mul_pd(_mm_loadu_pd(a), _mm_loadu_pd(b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f64(out, vmulq_f64(vld1q_f64(a), vld1q_f64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] * b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f64x2_div_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const double *a = (const double *)rt_simmd_ptr(a_v);
  const double *b = (const double *)rt_simmd_ptr(b_v);
  double *out = (double *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  _mm_storeu_pd(out, _mm_div_pd(_mm_loadu_pd(a), _mm_loadu_pd(b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f64(out, vdivq_f64(vld1q_f64(a), vld1q_f64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] / b[i];
#endif
  return out_v;
}

int64_t rt_simmd_f64x2_sqrt_ptr(int64_t a_v, int64_t out_v) {
  const double *a = (const double *)rt_simmd_ptr(a_v);
  double *out = (double *)rt_simmd_ptr(out_v);
  if (!a || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  _mm_storeu_pd(out, _mm_sqrt_pd(_mm_loadu_pd(a)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f64(out, vsqrtq_f64(vld1q_f64(a)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = sqrt(a[i]);
#endif
  return out_v;
}

#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("fma"))) static void
rt_simmd_f64x2_fma_x86(const double *a, const double *b, const double *c,
                       double *out) {
  _mm_storeu_pd(
      out, _mm_fmadd_pd(_mm_loadu_pd(a), _mm_loadu_pd(b), _mm_loadu_pd(c)));
}
#endif

int64_t rt_simmd_f64x2_fma_ptr(int64_t a_v, int64_t b_v, int64_t c_v,
                               int64_t out_v) {
  const double *a = (const double *)rt_simmd_ptr(a_v);
  const double *b = (const double *)rt_simmd_ptr(b_v);
  const double *c = (const double *)rt_simmd_ptr(c_v);
  double *out = (double *)rt_simmd_ptr(out_v);
  if (!a || !b || !c || !out)
    return out_v;
#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("fma")) {
    rt_simmd_f64x2_fma_x86(a, b, c, out);
    return out_v;
  }
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_f64(out,
            vaddq_f64(vmulq_f64(vld1q_f64(a), vld1q_f64(b)), vld1q_f64(c)));
  return out_v;
#endif
  for (int i = 0; i < 2; i++)
    out[i] = a[i] * b[i] + c[i];
  return out_v;
}

/*
 * u64x2 sub / mullo, u32x4 mullo (extension primitives)
 */

int64_t rt_simmd_u64x2_sub_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint64_t *a = (const uint64_t *)rt_simmd_ptr(a_v);
  const uint64_t *b = (const uint64_t *)rt_simmd_ptr(b_v);
  uint64_t *out = (uint64_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if defined(__SSE2__) || defined(__x86_64__) || defined(_M_X64)
  _mm_storeu_si128(
      (__m128i *)(void *)out,
      _mm_sub_epi64(_mm_loadu_si128((const __m128i *)(const void *)a),
                    _mm_loadu_si128((const __m128i *)(const void *)b)));
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u64(out, vsubq_u64(vld1q_u64(a), vld1q_u64(b)));
#else
  for (int i = 0; i < 2; i++)
    out[i] = a[i] - b[i];
#endif
  return out_v;
}

int64_t rt_simmd_u64x2_mullo_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint64_t *a = (const uint64_t *)rt_simmd_ptr(a_v);
  const uint64_t *b = (const uint64_t *)rt_simmd_ptr(b_v);
  uint64_t *out = (uint64_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
  uint64_t r0 = a[0] * b[0];
  uint64_t r1 = a[1] * b[1];
  out[0] = r0;
  out[1] = r1;
  return out_v;
}

#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("sse4.1"))) static void
rt_simmd_u32x4_mullo_x86(const uint32_t *a, const uint32_t *b, uint32_t *out) {
  _mm_storeu_si128(
      (__m128i *)(void *)out,
      _mm_mullo_epi32(_mm_loadu_si128((const __m128i *)(const void *)a),
                      _mm_loadu_si128((const __m128i *)(const void *)b)));
}
#endif

int64_t rt_simmd_u32x4_mullo_ptr(int64_t a_v, int64_t b_v, int64_t out_v) {
  const uint32_t *a = (const uint32_t *)rt_simmd_ptr(a_v);
  const uint32_t *b = (const uint32_t *)rt_simmd_ptr(b_v);
  uint32_t *out = (uint32_t *)rt_simmd_ptr(out_v);
  if (!a || !b || !out)
    return out_v;
#if (defined(__x86_64__) || defined(__i386__)) &&                              \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("sse4.1")) {
    rt_simmd_u32x4_mullo_x86(a, b, out);
    return out_v;
  }
#elif defined(__aarch64__) || defined(_M_ARM64)
  vst1q_u32(out, vmulq_u32(vld1q_u32(a), vld1q_u32(b)));
  return out_v;
#endif
  uint32_t r[4];
  for (int i = 0; i < 4; i++)
    r[i] = a[i] * b[i];
  for (int i = 0; i < 4; i++)
    out[i] = r[i];
  return out_v;
}

/*
 * f64 GEMM: row-major C(m x n) = A(m x k) * B(k x n)
 */

static void rt_simmd_gemm_scalar(const double *a, const double *b, double *c,
                                 size_t m, size_t n, size_t k) {
  for (size_t i = 0; i < m; i++) {
    double *ci = c + i * n;
    for (size_t j = 0; j < n; j++)
      ci[j] = 0.0;
    for (size_t p = 0; p < k; p++) {
      double av = a[i * k + p];
      const double *bp = b + p * n;
      for (size_t j = 0; j < n; j++)
        ci[j] += av * bp[j];
    }
  }
}

#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("avx2,fma"))) static void
rt_simmd_gemm_avx2(const double *a, const double *b, double *c, size_t m,
                   size_t n, size_t k) {
  const size_t KB = 128, JB = 256;
  for (size_t i = 0; i < m; i++)
    for (size_t j = 0; j < n; j++)
      c[i * n + j] = 0.0;
  for (size_t jj = 0; jj < n; jj += JB) {
    size_t jend = jj + JB < n ? jj + JB : n;
    for (size_t pp = 0; pp < k; pp += KB) {
      size_t pend = pp + KB < k ? pp + KB : k;
      size_t i = 0;
      for (; i + 4 <= m; i += 4) {
        size_t j = jj;
        for (; j + 8 <= jend; j += 8) {
          __m256d c00 = _mm256_loadu_pd(c + (i + 0) * n + j);
          __m256d c01 = _mm256_loadu_pd(c + (i + 0) * n + j + 4);
          __m256d c10 = _mm256_loadu_pd(c + (i + 1) * n + j);
          __m256d c11 = _mm256_loadu_pd(c + (i + 1) * n + j + 4);
          __m256d c20 = _mm256_loadu_pd(c + (i + 2) * n + j);
          __m256d c21 = _mm256_loadu_pd(c + (i + 2) * n + j + 4);
          __m256d c30 = _mm256_loadu_pd(c + (i + 3) * n + j);
          __m256d c31 = _mm256_loadu_pd(c + (i + 3) * n + j + 4);
          for (size_t p = pp; p < pend; p++) {
            __m256d b0 = _mm256_loadu_pd(b + p * n + j);
            __m256d b1 = _mm256_loadu_pd(b + p * n + j + 4);
            __m256d a0 = _mm256_broadcast_sd(a + (i + 0) * k + p);
            __m256d a1 = _mm256_broadcast_sd(a + (i + 1) * k + p);
            __m256d a2 = _mm256_broadcast_sd(a + (i + 2) * k + p);
            __m256d a3 = _mm256_broadcast_sd(a + (i + 3) * k + p);
            c00 = _mm256_fmadd_pd(a0, b0, c00);
            c01 = _mm256_fmadd_pd(a0, b1, c01);
            c10 = _mm256_fmadd_pd(a1, b0, c10);
            c11 = _mm256_fmadd_pd(a1, b1, c11);
            c20 = _mm256_fmadd_pd(a2, b0, c20);
            c21 = _mm256_fmadd_pd(a2, b1, c21);
            c30 = _mm256_fmadd_pd(a3, b0, c30);
            c31 = _mm256_fmadd_pd(a3, b1, c31);
          }
          _mm256_storeu_pd(c + (i + 0) * n + j, c00);
          _mm256_storeu_pd(c + (i + 0) * n + j + 4, c01);
          _mm256_storeu_pd(c + (i + 1) * n + j, c10);
          _mm256_storeu_pd(c + (i + 1) * n + j + 4, c11);
          _mm256_storeu_pd(c + (i + 2) * n + j, c20);
          _mm256_storeu_pd(c + (i + 2) * n + j + 4, c21);
          _mm256_storeu_pd(c + (i + 3) * n + j, c30);
          _mm256_storeu_pd(c + (i + 3) * n + j + 4, c31);
        }
        for (; j < jend; j++) {
          for (size_t r = 0; r < 4; r++) {
            double acc = c[(i + r) * n + j];
            for (size_t p = pp; p < pend; p++)
              acc = __builtin_fma(a[(i + r) * k + p], b[p * n + j], acc);
            c[(i + r) * n + j] = acc;
          }
        }
      }
      for (; i < m; i++)
        for (size_t j = jj; j < jend; j++) {
          double acc = c[i * n + j];
          for (size_t p = pp; p < pend; p++)
            acc = __builtin_fma(a[i * k + p], b[p * n + j], acc);
          c[i * n + j] = acc;
        }
    }
  }
}
#endif

#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
/*
 * 6x8 register-tile microkernel over packed panels (A: kc x 6, B: kc x 8).
 */
__attribute__((target("avx2,fma"))) static void
rt_gemm_uk68(size_t kc, const double *pa, const double *pb, double *c,
             size_t ldc) {
  __m256d c00 = _mm256_loadu_pd(c), c01 = _mm256_loadu_pd(c + 4);
  __m256d c10 = _mm256_loadu_pd(c + ldc), c11 = _mm256_loadu_pd(c + ldc + 4);
  __m256d c20 = _mm256_loadu_pd(c + 2 * ldc),
          c21 = _mm256_loadu_pd(c + 2 * ldc + 4);
  __m256d c30 = _mm256_loadu_pd(c + 3 * ldc),
          c31 = _mm256_loadu_pd(c + 3 * ldc + 4);
  __m256d c40 = _mm256_loadu_pd(c + 4 * ldc),
          c41 = _mm256_loadu_pd(c + 4 * ldc + 4);
  __m256d c50 = _mm256_loadu_pd(c + 5 * ldc),
          c51 = _mm256_loadu_pd(c + 5 * ldc + 4);
  for (size_t p = 0; p < kc; p++) {
    __m256d b0 = _mm256_loadu_pd(pb), b1 = _mm256_loadu_pd(pb + 4);
    pb += 8;
    __m256d a;
    a = _mm256_broadcast_sd(pa + 0);
    c00 = _mm256_fmadd_pd(a, b0, c00);
    c01 = _mm256_fmadd_pd(a, b1, c01);
    a = _mm256_broadcast_sd(pa + 1);
    c10 = _mm256_fmadd_pd(a, b0, c10);
    c11 = _mm256_fmadd_pd(a, b1, c11);
    a = _mm256_broadcast_sd(pa + 2);
    c20 = _mm256_fmadd_pd(a, b0, c20);
    c21 = _mm256_fmadd_pd(a, b1, c21);
    a = _mm256_broadcast_sd(pa + 3);
    c30 = _mm256_fmadd_pd(a, b0, c30);
    c31 = _mm256_fmadd_pd(a, b1, c31);
    a = _mm256_broadcast_sd(pa + 4);
    c40 = _mm256_fmadd_pd(a, b0, c40);
    c41 = _mm256_fmadd_pd(a, b1, c41);
    a = _mm256_broadcast_sd(pa + 5);
    c50 = _mm256_fmadd_pd(a, b0, c50);
    c51 = _mm256_fmadd_pd(a, b1, c51);
    pa += 6;
  }
  _mm256_storeu_pd(c, c00);
  _mm256_storeu_pd(c + 4, c01);
  _mm256_storeu_pd(c + ldc, c10);
  _mm256_storeu_pd(c + ldc + 4, c11);
  _mm256_storeu_pd(c + 2 * ldc, c20);
  _mm256_storeu_pd(c + 2 * ldc + 4, c21);
  _mm256_storeu_pd(c + 3 * ldc, c30);
  _mm256_storeu_pd(c + 3 * ldc + 4, c31);
  _mm256_storeu_pd(c + 4 * ldc, c40);
  _mm256_storeu_pd(c + 4 * ldc + 4, c41);
  _mm256_storeu_pd(c + 5 * ldc, c50);
  _mm256_storeu_pd(c + 5 * ldc + 4, c51);
}

/*
 * Packed GEMM: C = A*B (row-major). Panels are copied into contiguous tiles
 * (kc x 8 for B, 6 x kc for A) so the microkernel streams from L1/L2. Edge
 * rows/columns that do not fill a 6x8 tile use a scalar FMA loop.
 */
__attribute__((target("avx2,fma"))) static int
rt_simmd_gemm_packed_avx2(const double *a, const double *b, double *c,
                          size_t m, size_t n, size_t k, size_t KC, size_t MC) {
  if (KC < 8)
    KC = 8;
  if (MC < 6)
    MC = 6;
  MC -= MC % 6;
  size_t ns = n / 8;
  double *pb = (double *)malloc((KC * ns * 8 + 8) * sizeof(double));
  double *pa = (double *)malloc((MC * KC + 8) * sizeof(double));
  if (!pb || !pa) {
    free(pb);
    free(pa);
    return 0;
  }
  memset(c, 0, m * n * sizeof(double));
  for (size_t pp = 0; pp < k; pp += KC) {
    size_t kc = pp + KC < k ? KC : k - pp;
    for (size_t s = 0; s < ns; s++)
      for (size_t p = 0; p < kc; p++)
        memcpy(pb + (s * kc + p) * 8, b + (pp + p) * n + s * 8,
               8 * sizeof(double));
    for (size_t ii = 0; ii < m; ii += MC) {
      size_t mc = ii + MC < m ? MC : m - ii;
      size_t ms = mc / 6;
      for (size_t s = 0; s < ms; s++)
        for (size_t p = 0; p < kc; p++)
          for (size_t r = 0; r < 6; r++)
            pa[(s * kc + p) * 6 + r] = a[(ii + s * 6 + r) * k + pp + p];
      for (size_t js = 0; js < ns; js++)
        for (size_t is = 0; is < ms; is++)
          rt_gemm_uk68(kc, pa + is * kc * 6, pb + js * kc * 8,
                       c + (ii + is * 6) * n + js * 8, n);
      /*
       * leftover rows (mc % 6) over the packed column range
       */
      for (size_t i = ii + ms * 6; i < ii + mc; i++)
        for (size_t p = 0; p < kc; p++) {
          double av = a[i * k + pp + p];
          for (size_t j = 0; j < ns * 8; j++)
            c[i * n + j] = __builtin_fma(av, b[(pp + p) * n + j], c[i * n + j]);
        }
    }
    /*
     * leftover columns (n % 8) for the rows handled above
     */
    if (ns * 8 < n)
      for (size_t i = 0; i < m; i++)
        for (size_t p = 0; p < kc; p++) {
          double av = a[i * k + pp + p];
          for (size_t j = ns * 8; j < n; j++)
            c[i * n + j] = __builtin_fma(av, b[(pp + p) * n + j], c[i * n + j]);
        }
  }
  free(pa);
  free(pb);
  return 1;
}
#endif

/*
 * GEMM with a schedule: cfg is a u64[4] = {kc, mc, flags, bias_ptr}.
 * flags bit0 = add bias[j] to every row, bit1 = ReLU (fused epilogue over the
 * result, applied while C is still hot). kc/mc = 0 selects the defaults.
 */
int64_t rt_simmd_f64_gemm_ex_ptr(int64_t a_v, int64_t b_v, int64_t c_v,
                                 int64_t m_v, int64_t n_v, int64_t k_v,
                                 int64_t cfg_v) {
  const double *a = (const double *)rt_simmd_ptr(a_v);
  const double *b = (const double *)rt_simmd_ptr(b_v);
  double *c = (double *)rt_simmd_ptr(c_v);
  const uint64_t *cfg = (const uint64_t *)rt_simmd_ptr(cfg_v);
  size_t m = (size_t)rt_simmd_u64(m_v), n = (size_t)rt_simmd_u64(n_v),
         k = (size_t)rt_simmd_u64(k_v);
  if (!a || !b || !c || !m || !n)
    return c_v;
  size_t kc = cfg ? (size_t)cfg[0] : 0, mc = cfg ? (size_t)cfg[1] : 0;
  uint64_t flags = cfg ? cfg[2] : 0;
  const double *bias = cfg ? (const double *)(uintptr_t)cfg[3] : NULL;
  if (!kc)
    kc = 256;
  if (!mc)
    mc = 96;
  int done = 0;
#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (m >= 6 && n >= 8 && k >= 8 && __builtin_cpu_supports("avx2") &&
      __builtin_cpu_supports("fma"))
    done = rt_simmd_gemm_packed_avx2(a, b, c, m, n, k, kc, mc);
  else if (__builtin_cpu_supports("avx2") && __builtin_cpu_supports("fma")) {
    rt_simmd_gemm_avx2(a, b, c, m, n, k);
    done = 1;
  }
#endif
  if (!done)
    rt_simmd_gemm_scalar(a, b, c, m, n, k);
  if (flags & 3u) {
    for (size_t i = 0; i < m; i++)
      for (size_t j = 0; j < n; j++) {
        double v = c[i * n + j];
        if ((flags & 1u) && bias)
          v += bias[j];
        if ((flags & 2u) && v < 0.0)
          v = 0.0;
        c[i * n + j] = v;
      }
  }
  return c_v;
}

int64_t rt_simmd_f64_gemm_ptr(int64_t a_v, int64_t b_v, int64_t c_v,
                              int64_t m_v, int64_t n_v, int64_t k_v) {
  const double *a = (const double *)rt_simmd_ptr(a_v);
  const double *b = (const double *)rt_simmd_ptr(b_v);
  double *c = (double *)rt_simmd_ptr(c_v);
  size_t m = (size_t)rt_simmd_u64(m_v), n = (size_t)rt_simmd_u64(n_v),
         k = (size_t)rt_simmd_u64(k_v);
  if (!a || !b || !c || !m || !n)
    return c_v;
#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  if (__builtin_cpu_supports("avx2") && __builtin_cpu_supports("fma")) {
    rt_simmd_gemm_avx2(a, b, c, m, n, k);
    return c_v;
  }
#endif
  rt_simmd_gemm_scalar(a, b, c, m, n, k);
  return c_v;
}

/*
 * NTT over Z/p, p odd < 2^31, u32 coefficients, cached plans, AVX2 Montgomery
 */

static uint32_t rt_ntt_mulmod(uint32_t a, uint32_t b, uint32_t p) {
  return (uint32_t)(((uint64_t)a * b) % p);
}
static uint32_t rt_ntt_powmod(uint32_t b, uint64_t e, uint32_t p) {
  uint32_t r = 1;
  while (e) {
    if (e & 1)
      r = rt_ntt_mulmod(r, b, p);
    b = rt_ntt_mulmod(b, b, p);
    e >>= 1;
  }
  return r;
}
static inline uint32_t rt_ntt_mont(uint32_t a, uint32_t pinv, uint32_t p,
                                   uint32_t b) {
  uint64_t t = (uint64_t)a * b;
  uint32_t m = (uint32_t)t * pinv;
  uint32_t r = (uint32_t)((t + (uint64_t)m * p) >> 32);
  return r >= p ? r - p : r;
}

/*
 * A plan owns, for one (n, p, g): Montgomery twiddles for every layer in both
 * directions (layer with half-size h lives at [h, 2h)), the bit-reversal swap
 * list and the Montgomery constants. Plans are cached per thread.
 */
typedef struct {
  uint32_t n, p;
  uint64_t g;
  uint32_t pinv, r2, ninv_r2, ninv_r1; /* n^-1 * R^2 and n^-1 * R mod p */
  uint32_t *tw, *tw_p, *itw, *itw_p;
  uint32_t *swaps; /* packed (i, j) pairs for bit-reversal */
  uint32_t *scratch_a, *scratch_b;
  uint32_t nswap;
  int valid;
} rt_ntt_plan_t;

#define RT_NTT_PLAN_SLOTS 4
static __thread rt_ntt_plan_t rt_ntt_plans[RT_NTT_PLAN_SLOTS];
static __thread unsigned rt_ntt_plan_next;
static int rt_ntt_avx2_cached = -1;

static inline int rt_ntt_has_avx2(void) {
#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
  int v = rt_ntt_avx2_cached;
  if (__builtin_expect(v < 0, 0)) {
    __builtin_cpu_init();
    v = __builtin_cpu_supports("avx2") ? 1 : 0;
    rt_ntt_avx2_cached = v;
  }
  return v;
#else
  return 0;
#endif
}

static void rt_ntt_plan_free(rt_ntt_plan_t *pl) {
  free(pl->tw);
  free(pl->tw_p);
  free(pl->itw);
  free(pl->itw_p);
  free(pl->swaps);
  free(pl->scratch_a);
  free(pl->scratch_b);
  memset(pl, 0, sizeof(*pl));
}

static rt_ntt_plan_t *rt_ntt_plan_get(uint32_t n, uint32_t p, uint64_t g) {
  for (int i = 0; i < RT_NTT_PLAN_SLOTS; i++) {
    rt_ntt_plan_t *pl = &rt_ntt_plans[i];
    if (pl->valid && pl->n == n && pl->p == p && pl->g == g)
      return pl;
  }
  rt_ntt_plan_t *pl = &rt_ntt_plans[rt_ntt_plan_next++ % RT_NTT_PLAN_SLOTS];
  if (pl->valid)
    rt_ntt_plan_free(pl);
  uint32_t inv = p;
  for (int i = 0; i < 5; i++)
    inv *= 2 - p * inv;
  pl->n = n;
  pl->p = p;
  pl->g = g;
  pl->pinv = (uint32_t)(0u - inv);
  pl->r2 = (uint32_t)(((__extension__ ((unsigned __int128)1 << 64))) % p);
  uint32_t ninv = rt_ntt_powmod(n % p, (uint64_t)p - 2, p);
  pl->ninv_r2 = rt_ntt_mulmod(ninv, pl->r2, p);
  pl->ninv_r1 = rt_ntt_mont(pl->ninv_r2, pl->pinv, p, 1);
  pl->tw = (uint32_t *)malloc((size_t)(n + 8) * sizeof(uint32_t));
  pl->tw_p = (uint32_t *)malloc((size_t)(n + 8) * sizeof(uint32_t));
  pl->itw = (uint32_t *)malloc((size_t)(n + 8) * sizeof(uint32_t));
  pl->itw_p = (uint32_t *)malloc((size_t)(n + 8) * sizeof(uint32_t));
  pl->swaps = (uint32_t *)malloc((size_t)(n + 2) * sizeof(uint32_t));
  if (!pl->tw || !pl->tw_p || !pl->itw || !pl->itw_p || !pl->swaps) {
    rt_ntt_plan_free(pl);
    return NULL;
  }
  uint32_t gi = rt_ntt_powmod((uint32_t)(g % p), (uint64_t)p - 2, p);
  for (uint32_t half = 1; half < n; half <<= 1) {
    uint32_t len = half * 2;
    uint32_t w = rt_ntt_powmod((uint32_t)(g % p), n / len, p);
    uint32_t wi = rt_ntt_powmod(gi, n / len, p);
    uint32_t c = 1, ci = 1;
    for (uint32_t j = 0; j < half; j++) {
      uint32_t tm = rt_ntt_mont(c, pl->pinv, p, pl->r2);
      uint32_t itm = rt_ntt_mont(ci, pl->pinv, p, pl->r2);
      pl->tw[half + j] = tm;
      pl->tw_p[half + j] = tm * pl->pinv;
      pl->itw[half + j] = itm;
      pl->itw_p[half + j] = itm * pl->pinv;
      c = rt_ntt_mulmod(c, w, p);
      ci = rt_ntt_mulmod(ci, wi, p);
    }
  }
  pl->nswap = 0;
  for (uint32_t i = 1, j = 0; i < n; i++) {
    uint32_t bit = n >> 1;
    for (; j & bit; bit >>= 1)
      j ^= bit;
    j ^= bit;
    if (i < j) {
      pl->swaps[pl->nswap * 2] = i;
      pl->swaps[pl->nswap * 2 + 1] = j;
      pl->nswap++;
    }
  }
  pl->valid = 1;
  return pl;
}

#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("avx2"))) static inline __m256i
rt_ntt_cond_sub(__m256i x, __m256i vp) {
  return _mm256_min_epu32(x, _mm256_sub_epi32(x, vp));
}

__attribute__((target("avx2"))) static inline __m256i
rt_ntt_add8(__m256i u, __m256i v, __m256i vp) {
  __m256i s = _mm256_add_epi32(u, v);
  return _mm256_min_epu32(s, _mm256_sub_epi32(s, vp));
}

__attribute__((target("avx2"))) static inline __m256i
rt_ntt_sub8(__m256i u, __m256i v, __m256i vp) {
  __m256i d = _mm256_sub_epi32(u, v);
  return _mm256_min_epu32(d, _mm256_add_epi32(d, vp));
}

__attribute__((target("avx2"))) static inline __m256i
rt_ntt_mont8_pre_lazy(__m256i a, __m256i b, __m256i bp, __m256i vp) {
  __m256i a_odd = _mm256_srli_epi64(a, 32);
  __m256i b_odd = _mm256_srli_epi64(b, 32);
  __m256i bp_odd = _mm256_srli_epi64(bp, 32);
  __m256i t_even = _mm256_mul_epu32(a, b);
  __m256i m_even = _mm256_mul_epu32(a, bp);
  __m256i t_odd = _mm256_mul_epu32(a_odd, b_odd);
  __m256i m_odd = _mm256_mul_epu32(a_odd, bp_odd);
  __m256i u_even = _mm256_srli_epi64(
      _mm256_add_epi64(t_even, _mm256_mul_epu32(m_even, vp)), 32);
  __m256i u_odd = _mm256_add_epi64(t_odd, _mm256_mul_epu32(m_odd, vp));
  return _mm256_blend_epi32(u_even, u_odd, 0xAA);
}

__attribute__((target("avx2"))) static inline __m256i
rt_ntt_mont8_pre(__m256i a, __m256i b, __m256i bp, __m256i vp) {
  return rt_ntt_cond_sub(rt_ntt_mont8_pre_lazy(a, b, bp, vp), vp);
}

__attribute__((target("avx2"))) static inline __m256i
rt_ntt_mont8(__m256i a, __m256i b, __m256i vp, __m256i vpinv) {
  __m256i a_odd = _mm256_srli_epi64(a, 32);
  __m256i b_odd = _mm256_srli_epi64(b, 32);
  __m256i t_even = _mm256_mul_epu32(a, b);
  __m256i t_odd = _mm256_mul_epu32(a_odd, b_odd);
  __m256i m_even = _mm256_mul_epu32(t_even, vpinv);
  __m256i m_odd = _mm256_mul_epu32(t_odd, vpinv);
  __m256i u_even = _mm256_srli_epi64(
      _mm256_add_epi64(t_even, _mm256_mul_epu32(m_even, vp)), 32);
  __m256i u_odd = _mm256_add_epi64(t_odd, _mm256_mul_epu32(m_odd, vp));
  return rt_ntt_cond_sub(_mm256_blend_epi32(u_even, u_odd, 0xAA), vp);
}

/*
 * Fused AVX2 small DIT layers (half = 1, 2, 4) in one register pass (n >= 8).
 */
__attribute__((target("avx2"))) static void
rt_ntt_dit_small_avx2(uint32_t *a, size_t n, const uint32_t *tw,
                      const uint32_t *tw_p, uint32_t p) {
  __m256i vp = _mm256_set1_epi32((int)p);
  __m256i w2 = _mm256_setr_epi32((int)tw[2], (int)tw[3], (int)tw[2], (int)tw[3],
                                 (int)tw[2], (int)tw[3], (int)tw[2], (int)tw[3]);
  __m256i w2p = _mm256_setr_epi32((int)tw_p[2], (int)tw_p[3], (int)tw_p[2], (int)tw_p[3],
                                  (int)tw_p[2], (int)tw_p[3], (int)tw_p[2], (int)tw_p[3]);
  __m256i w4 = _mm256_setr_epi32((int)tw[4], (int)tw[5], (int)tw[6], (int)tw[7],
                                 (int)tw[4], (int)tw[5], (int)tw[6], (int)tw[7]);
  __m256i w4p = _mm256_setr_epi32((int)tw_p[4], (int)tw_p[5], (int)tw_p[6], (int)tw_p[7],
                                  (int)tw_p[4], (int)tw_p[5], (int)tw_p[6], (int)tw_p[7]);
  for (size_t i = 0; i < n; i += 8) {
    __m256i x = _mm256_loadu_si256((const __m256i *)(const void *)(a + i));
    /*
     * half = 1
     */
    __m256i ev = _mm256_shuffle_epi32(x, 0xA0);
    __m256i od = _mm256_shuffle_epi32(x, 0xF5);
    x = _mm256_blend_epi32(rt_ntt_add8(ev, od, vp), rt_ntt_sub8(ev, od, vp), 0xAA);
    /*
     * half = 2
     */
    __m256i lo2 = _mm256_shuffle_epi32(x, 0x44);
    __m256i hi2 = _mm256_shuffle_epi32(x, 0xEE);
    __m256i v2 = rt_ntt_mont8_pre(hi2, w2, w2p, vp);
    x = _mm256_blend_epi32(rt_ntt_add8(lo2, v2, vp), rt_ntt_sub8(lo2, v2, vp), 0xCC);
    /*
     * half = 4
     */
    __m256i lo4 = _mm256_permute2x128_si256(x, x, 0x00);
    __m256i hi4 = _mm256_permute2x128_si256(x, x, 0x11);
    __m256i v4 = rt_ntt_mont8_pre(hi4, w4, w4p, vp);
    x = _mm256_blend_epi32(rt_ntt_add8(lo4, v4, vp), rt_ntt_sub8(lo4, v4, vp), 0xF0);
    _mm256_storeu_si256((__m256i *)(void *)(a + i), x);
  }
}

/*
 * Fused AVX2 small DIF layers (half = 4, 2, 1) in one register pass (n >= 8).
 */
__attribute__((target("avx2"))) static void
rt_ntt_dif_small_avx2(uint32_t *a, size_t n, const uint32_t *tw,
                      const uint32_t *tw_p, uint32_t p) {
  __m256i vp = _mm256_set1_epi32((int)p);
  __m256i w4 = _mm256_setr_epi32((int)tw[4], (int)tw[5], (int)tw[6], (int)tw[7],
                                 (int)tw[4], (int)tw[5], (int)tw[6], (int)tw[7]);
  __m256i w4p = _mm256_setr_epi32((int)tw_p[4], (int)tw_p[5], (int)tw_p[6], (int)tw_p[7],
                                  (int)tw_p[4], (int)tw_p[5], (int)tw_p[6], (int)tw_p[7]);
  __m256i w2 = _mm256_setr_epi32((int)tw[2], (int)tw[3], (int)tw[2], (int)tw[3],
                                 (int)tw[2], (int)tw[3], (int)tw[2], (int)tw[3]);
  __m256i w2p = _mm256_setr_epi32((int)tw_p[2], (int)tw_p[3], (int)tw_p[2], (int)tw_p[3],
                                  (int)tw_p[2], (int)tw_p[3], (int)tw_p[2], (int)tw_p[3]);
  for (size_t i = 0; i < n; i += 8) {
    __m256i x = _mm256_loadu_si256((const __m256i *)(const void *)(a + i));
    /*
     * half = 4
     */
    __m256i lo4 = _mm256_permute2x128_si256(x, x, 0x00);
    __m256i hi4 = _mm256_permute2x128_si256(x, x, 0x11);
    __m256i d4 = rt_ntt_mont8_pre(rt_ntt_sub8(lo4, hi4, vp), w4, w4p, vp);
    x = _mm256_blend_epi32(rt_ntt_add8(lo4, hi4, vp), d4, 0xF0);
    /*
     * half = 2
     */
    __m256i lo2 = _mm256_shuffle_epi32(x, 0x44);
    __m256i hi2 = _mm256_shuffle_epi32(x, 0xEE);
    __m256i d2 = rt_ntt_mont8_pre(rt_ntt_sub8(lo2, hi2, vp), w2, w2p, vp);
    x = _mm256_blend_epi32(rt_ntt_add8(lo2, hi2, vp), d2, 0xCC);
    /*
     * half = 1
     */
    __m256i ev = _mm256_shuffle_epi32(x, 0xA0);
    __m256i od = _mm256_shuffle_epi32(x, 0xF5);
    x = _mm256_blend_epi32(rt_ntt_add8(ev, od, vp), rt_ntt_sub8(ev, od, vp), 0xAA);
    _mm256_storeu_si256((__m256i *)(void *)(a + i), x);
  }
}

/*
 * Two layers (half = h and 2h) fused per pass over memory: radix-4 DIT.
 * When p < 2^30, inputs/outputs stay in [0, 2p) (Harvey lazy Montgomery),
 * eliminating 12 of 18 conditional reductions per radix-4 butterfly.
 */
__attribute__((target("avx2"))) static void
rt_ntt_layers_avx2(uint32_t *a, size_t n, size_t h, const uint32_t *tw,
                   const uint32_t *tw_p, uint32_t p, int two, int lazy) {
  __m256i vp = _mm256_set1_epi32((int)p);
  __m256i v2p = _mm256_set1_epi32((int)(p * 2u));
  if (!two) {
    if (lazy) {
      for (size_t i = 0; i < n; i += 2 * h)
        for (size_t j = 0; j < h; j += 8) {
          __m256i u = rt_ntt_cond_sub(
              _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j)), v2p);
          __m256i v0 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + h));
          __m256i w = _mm256_loadu_si256((const __m256i *)(const void *)(tw + h + j));
          __m256i wp = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + h + j));
          __m256i v = rt_ntt_mont8_pre_lazy(v0, w, wp, vp);
          _mm256_storeu_si256((__m256i *)(void *)(a + i + j), _mm256_add_epi32(u, v));
          _mm256_storeu_si256((__m256i *)(void *)(a + i + j + h),
                              _mm256_sub_epi32(_mm256_add_epi32(u, v2p), v));
        }
      return;
    }
    for (size_t i = 0; i < n; i += 2 * h)
      for (size_t j = 0; j < h; j += 8) {
        __m256i u = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j));
        __m256i v0 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + h));
        __m256i w = _mm256_loadu_si256((const __m256i *)(const void *)(tw + h + j));
        __m256i wp = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + h + j));
        __m256i v = rt_ntt_mont8_pre(v0, w, wp, vp);
        _mm256_storeu_si256((__m256i *)(void *)(a + i + j), rt_ntt_add8(u, v, vp));
        _mm256_storeu_si256((__m256i *)(void *)(a + i + j + h), rt_ntt_sub8(u, v, vp));
      }
    return;
  }
  if (lazy) {
    for (size_t i = 0; i < n; i += 4 * h)
      for (size_t j = 0; j < h; j += 8) {
        __m256i x0 = rt_ntt_cond_sub(
            _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j)), v2p);
        __m256i x1 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + h));
        __m256i x2 = rt_ntt_cond_sub(
            _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + 2 * h)), v2p);
        __m256i x3 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + 3 * h));
        __m256i w1 = _mm256_loadu_si256((const __m256i *)(const void *)(tw + h + j));
        __m256i w1p = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + h + j));
        __m256i v1 = rt_ntt_mont8_pre_lazy(x1, w1, w1p, vp);
        __m256i v3 = rt_ntt_mont8_pre_lazy(x3, w1, w1p, vp);
        __m256i y0 = rt_ntt_cond_sub(_mm256_add_epi32(x0, v1), v2p);
        __m256i y1 = rt_ntt_cond_sub(_mm256_sub_epi32(_mm256_add_epi32(x0, v2p), v1), v2p);
        __m256i y2 = _mm256_add_epi32(x2, v3);
        __m256i y3 = _mm256_sub_epi32(_mm256_add_epi32(x2, v2p), v3);
        __m256i wa = _mm256_loadu_si256((const __m256i *)(const void *)(tw + 2 * h + j));
        __m256i wap = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + 2 * h + j));
        __m256i wb = _mm256_loadu_si256((const __m256i *)(const void *)(tw + 3 * h + j));
        __m256i wbp = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + 3 * h + j));
        __m256i va = rt_ntt_mont8_pre_lazy(y2, wa, wap, vp);
        __m256i vb = rt_ntt_mont8_pre_lazy(y3, wb, wbp, vp);
        _mm256_storeu_si256((__m256i *)(void *)(a + i + j), _mm256_add_epi32(y0, va));
        _mm256_storeu_si256((__m256i *)(void *)(a + i + j + 2 * h),
                            _mm256_sub_epi32(_mm256_add_epi32(y0, v2p), va));
        _mm256_storeu_si256((__m256i *)(void *)(a + i + j + h), _mm256_add_epi32(y1, vb));
        _mm256_storeu_si256((__m256i *)(void *)(a + i + j + 3 * h),
                            _mm256_sub_epi32(_mm256_add_epi32(y1, v2p), vb));
      }
    return;
  }
  /*
   * layers h then 2h on blocks of 4h
   */
  for (size_t i = 0; i < n; i += 4 * h)
    for (size_t j = 0; j < h; j += 8) {
      __m256i x0 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j));
      __m256i x1 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + h));
      __m256i x2 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + 2 * h));
      __m256i x3 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + 3 * h));
      __m256i w1 = _mm256_loadu_si256((const __m256i *)(const void *)(tw + h + j));
      __m256i w1p = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + h + j));
      __m256i v1 = rt_ntt_mont8_pre(x1, w1, w1p, vp);
      __m256i v3 = rt_ntt_mont8_pre(x3, w1, w1p, vp);
      __m256i y0 = rt_ntt_add8(x0, v1, vp);
      __m256i y1 = rt_ntt_sub8(x0, v1, vp);
      __m256i y2 = rt_ntt_add8(x2, v3, vp);
      __m256i y3 = rt_ntt_sub8(x2, v3, vp);
      __m256i wa = _mm256_loadu_si256((const __m256i *)(const void *)(tw + 2 * h + j));
      __m256i wap = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + 2 * h + j));
      __m256i wb = _mm256_loadu_si256((const __m256i *)(const void *)(tw + 3 * h + j));
      __m256i wbp = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + 3 * h + j));
      __m256i va = rt_ntt_mont8_pre(y2, wa, wap, vp);
      __m256i vb = rt_ntt_mont8_pre(y3, wb, wbp, vp);
      _mm256_storeu_si256((__m256i *)(void *)(a + i + j), rt_ntt_add8(y0, va, vp));
      _mm256_storeu_si256((__m256i *)(void *)(a + i + j + 2 * h), rt_ntt_sub8(y0, va, vp));
      _mm256_storeu_si256((__m256i *)(void *)(a + i + j + h), rt_ntt_add8(y1, vb, vp));
      _mm256_storeu_si256((__m256i *)(void *)(a + i + j + 3 * h), rt_ntt_sub8(y1, vb, vp));
    }
}

__attribute__((target("avx2"))) static void
rt_ntt_reduce_avx2(uint32_t *x, size_t n, uint32_t p) {
  __m256i vp = _mm256_set1_epi32((int)p);
  __m256i v2p = _mm256_set1_epi32((int)(p * 2u));
  for (size_t i = 0; i < n; i += 8) {
    __m256i a = _mm256_loadu_si256((const __m256i *)(const void *)(x + i));
    a = rt_ntt_cond_sub(a, v2p);
    a = rt_ntt_cond_sub(a, vp);
    _mm256_storeu_si256((__m256i *)(void *)(x + i), a);
  }
}

/*
 * Two layers (half = 2h then h) fused per pass over memory: radix-4 DIF.
 */
__attribute__((target("avx2"))) static void
rt_ntt_dif_layers_avx2(uint32_t *a, size_t n, size_t h, const uint32_t *tw,
                       const uint32_t *tw_p, uint32_t p, int two) {
  __m256i vp = _mm256_set1_epi32((int)p);
  if (!two) {
    for (size_t i = 0; i < n; i += 2 * h)
      for (size_t j = 0; j < h; j += 8) {
        __m256i u = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j));
        __m256i v = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + h));
        __m256i w = _mm256_loadu_si256((const __m256i *)(const void *)(tw + h + j));
        __m256i wp = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + h + j));
        _mm256_storeu_si256((__m256i *)(void *)(a + i + j), rt_ntt_add8(u, v, vp));
        _mm256_storeu_si256((__m256i *)(void *)(a + i + j + h),
                            rt_ntt_mont8_pre(rt_ntt_sub8(u, v, vp), w, wp, vp));
      }
    return;
  }
  /*
   * layers 2h then h on blocks of 4h
   */
  for (size_t i = 0; i < n; i += 4 * h)
    for (size_t j = 0; j < h; j += 8) {
      __m256i x0 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j));
      __m256i x1 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + h));
      __m256i x2 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + 2 * h));
      __m256i x3 = _mm256_loadu_si256((const __m256i *)(const void *)(a + i + j + 3 * h));
      __m256i wa = _mm256_loadu_si256((const __m256i *)(const void *)(tw + 2 * h + j));
      __m256i wap = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + 2 * h + j));
      __m256i wb = _mm256_loadu_si256((const __m256i *)(const void *)(tw + 3 * h + j));
      __m256i wbp = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + 3 * h + j));
      __m256i y0 = rt_ntt_add8(x0, x2, vp);
      __m256i y2 = rt_ntt_mont8_pre(rt_ntt_sub8(x0, x2, vp), wa, wap, vp);
      __m256i y1 = rt_ntt_add8(x1, x3, vp);
      __m256i y3 = rt_ntt_mont8_pre(rt_ntt_sub8(x1, x3, vp), wb, wbp, vp);
      __m256i w1 = _mm256_loadu_si256((const __m256i *)(const void *)(tw + h + j));
      __m256i w1p = _mm256_loadu_si256((const __m256i *)(const void *)(tw_p + h + j));
      _mm256_storeu_si256((__m256i *)(void *)(a + i + j), rt_ntt_add8(y0, y1, vp));
      _mm256_storeu_si256((__m256i *)(void *)(a + i + j + h),
                          rt_ntt_mont8_pre(rt_ntt_sub8(y0, y1, vp), w1, w1p, vp));
      _mm256_storeu_si256((__m256i *)(void *)(a + i + j + 2 * h), rt_ntt_add8(y2, y3, vp));
      _mm256_storeu_si256((__m256i *)(void *)(a + i + j + 3 * h),
                          rt_ntt_mont8_pre(rt_ntt_sub8(y2, y3, vp), w1, w1p, vp));
    }
}

__attribute__((target("avx2"))) static void
rt_ntt_scale_avx2(uint32_t *x, size_t n, uint32_t p, uint32_t pinv,
                  uint32_t c) {
  __m256i vp = _mm256_set1_epi32((int)p);
  __m256i vc = _mm256_set1_epi32((int)c);
  __m256i vcp = _mm256_set1_epi32((int)(c * pinv));
  size_t i = 0;
  for (; i + 8 <= n; i += 8) {
    __m256i a = _mm256_loadu_si256((const __m256i *)(const void *)(x + i));
    _mm256_storeu_si256((__m256i *)(void *)(x + i), rt_ntt_mont8_pre(a, vc, vcp, vp));
  }
  for (; i < n; i++)
    x[i] = rt_ntt_mont(x[i], pinv, p, c);
}

__attribute__((target("avx2"))) static void
rt_ntt_pointwise_avx2(uint32_t *x, const uint32_t *y, size_t n, uint32_t p,
                      uint32_t pinv, uint32_t c) {
  __m256i vp = _mm256_set1_epi32((int)p);
  __m256i vpinv = _mm256_set1_epi32((int)pinv);
  __m256i vc = _mm256_set1_epi32((int)c);
  __m256i vcp = _mm256_set1_epi32((int)(c * pinv));
  size_t i = 0;
  for (; i + 8 <= n; i += 8) {
    __m256i a = _mm256_loadu_si256((const __m256i *)(const void *)(x + i));
    __m256i b = _mm256_loadu_si256((const __m256i *)(const void *)(y + i));
    __m256i u = rt_ntt_mont8(a, b, vp, vpinv);
    _mm256_storeu_si256((__m256i *)(void *)(x + i), rt_ntt_mont8_pre(u, vc, vcp, vp));
  }
  for (; i < n; i++)
    x[i] = rt_ntt_mont(rt_ntt_mont(x[i], pinv, p, y[i]), pinv, p, c);
}
#endif

static void rt_ntt_dit_nobitrev(rt_ntt_plan_t *pl, uint32_t *a, int inverse,
                                int skip_final_reduce) {
  uint32_t n = pl->n, p = pl->p, pinv = pl->pinv;
  const uint32_t *tw = inverse ? pl->itw : pl->tw;
  const uint32_t *tw_p = inverse ? pl->itw_p : pl->tw_p;
#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
  if (rt_ntt_has_avx2() && n >= 8) {
    int lazy = (p < (1u << 30)) ? 1 : 0;
    rt_ntt_dit_small_avx2(a, n, tw, tw_p, p);
    uint32_t half = 8;
    while (half < n) {
      if (half * 2 < n) {
        rt_ntt_layers_avx2(a, n, half, tw, tw_p, p, 1, lazy);
        half <<= 2;
      } else {
        rt_ntt_layers_avx2(a, n, half, tw, tw_p, p, 0, lazy);
        half <<= 1;
      }
    }
    if (lazy && !skip_final_reduce)
      rt_ntt_reduce_avx2(a, n, p);
    return;
  }
#endif
  (void)skip_final_reduce;
  for (uint32_t half = 1; half < n; half <<= 1)
    for (uint32_t i = 0; i < n; i += 2 * half)
      for (uint32_t j = 0; j < half; j++) {
        uint32_t u = a[i + j];
        uint32_t v = half == 1 ? a[i + j + half]
                               : rt_ntt_mont(a[i + j + half], pinv, p, tw[half + j]);
        uint32_t s = u + v;
        if (s >= p)
          s -= p;
        uint32_t d = u + p - v;
        if (d >= p)
          d -= p;
        a[i + j] = s;
        a[i + j + half] = d;
      }
}

static void rt_ntt_dif_nobitrev(rt_ntt_plan_t *pl, uint32_t *a, int inverse) {
  uint32_t n = pl->n, p = pl->p, pinv = pl->pinv;
  const uint32_t *tw = inverse ? pl->itw : pl->tw;
  const uint32_t *tw_p = inverse ? pl->itw_p : pl->tw_p;
#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
  if (rt_ntt_has_avx2() && n >= 8) {
    uint32_t half = n >> 1;
    while (half >= 8) {
      if (half >= 16) {
        rt_ntt_dif_layers_avx2(a, n, half >> 1, tw, tw_p, p, 1);
        half >>= 2;
      } else {
        rt_ntt_dif_layers_avx2(a, n, half, tw, tw_p, p, 0);
        half >>= 1;
      }
    }
    rt_ntt_dif_small_avx2(a, n, tw, tw_p, p);
    return;
  }
#endif
  for (uint32_t half = n >> 1; half >= 1; half >>= 1)
    for (uint32_t i = 0; i < n; i += 2 * half)
      for (uint32_t j = 0; j < half; j++) {
        uint32_t u = a[i + j];
        uint32_t v = a[i + j + half];
        uint32_t s = u + v;
        if (s >= p)
          s -= p;
        uint32_t d = u + p - v;
        if (d >= p)
          d -= p;
        a[i + j] = s;
        a[i + j + half] = half == 1 ? d : rt_ntt_mont(d, pinv, p, tw[half + j]);
      }
}

static void rt_ntt_run(rt_ntt_plan_t *pl, uint32_t *a, int inverse,
                       int skip_final_reduce) {
  const uint32_t *sw = pl->swaps;
  uint32_t nsw = pl->nswap * 2;
  for (uint32_t k = 0; k < nsw; k += 2) {
    uint32_t si = sw[k], sj = sw[k + 1];
    uint32_t t = a[si];
    a[si] = a[sj];
    a[sj] = t;
  }
  rt_ntt_dit_nobitrev(pl, a, inverse, skip_final_reduce);
}

static int rt_ntt_args_ok(uint32_t *a, size_t n, uint64_t p64) {
  return a && n >= 2 && !(n & (n - 1)) && n <= (1u << 26) && p64 >= 3 &&
         p64 < (1ull << 31) && (p64 & 1);
}

/*
 * In-place natural-order NTT; g is a primitive n-th root of unity (pass its
 * inverse root with inverse != 0 to apply the 1/n scaling after the
 * transform). Returns 1 on success, 0 on invalid arguments.
 */
int64_t rt_simmd_ntt_u32_ptr(int64_t a_v, int64_t n_v, int64_t p_v, int64_t g_v,
                             int64_t inv_v) {
  uint32_t *a = (uint32_t *)rt_simmd_ptr(a_v);
  size_t n = (size_t)rt_simmd_u64(n_v);
  uint64_t p64 = rt_simmd_u64(p_v);
  uint64_t g = rt_simmd_u64(g_v);
  int inverse = rt_simmd_u64(inv_v) != 0;
  if (!rt_ntt_args_ok(a, n, p64))
    return rt_tag_v(0);
  uint32_t p = (uint32_t)p64;
  rt_ntt_plan_t *pl = rt_ntt_plan_get((uint32_t)n, p, g);
  if (!pl)
    return rt_tag_v(0);
  /*
   * When scaling by n^-1 right after, skip redundant final reduction because
   * rt_ntt_scale_avx2 handles inputs in [0, 4p) and returns [0, p).
   */
  rt_ntt_run(pl, a, 0, inverse && rt_ntt_has_avx2() && n >= 8 && p < (1u << 30));
  if (inverse) {
#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
    if (rt_ntt_has_avx2())
      rt_ntt_scale_avx2(a, n, p, pl->pinv, pl->ninv_r1);
    else
#endif
      for (size_t i = 0; i < n; i++)
        a[i] = rt_ntt_mont(a[i], pl->pinv, p, pl->ninv_r1);
  }
  return rt_tag_v(1);
}

/*
 * Fused polynomial multiplication mod p: out[0..na+nb-2] = a * b. g must be a
 * primitive n-th root of unity for n = next power of two >= na + nb - 1.
 * Uses DIF forward (natural -> bit-reversed), pointwise product with 1/n folded
 * in, and DIT inverse (bit-reversed -> natural): zero bit-reversal passes and
 * plan-cached scratch buffers.
 */
int64_t rt_simmd_ntt_mul_u32_ptr(int64_t a_v, int64_t na_v, int64_t b_v,
                                 int64_t nb_v, int64_t out_v, int64_t p_v,
                                 int64_t g_v) {
  const uint32_t *a = (const uint32_t *)rt_simmd_ptr(a_v);
  const uint32_t *b = (const uint32_t *)rt_simmd_ptr(b_v);
  uint32_t *out = (uint32_t *)rt_simmd_ptr(out_v);
  size_t na = (size_t)rt_simmd_u64(na_v), nb = (size_t)rt_simmd_u64(nb_v);
  uint64_t p64 = rt_simmd_u64(p_v), g = rt_simmd_u64(g_v);
  if (!a || !b || !out || !na || !nb || p64 < 3 || p64 >= (1ull << 31) ||
      !(p64 & 1))
    return rt_tag_v(0);
  size_t need = na + nb - 1, n = 2;
  while (n < need)
    n <<= 1;
  if (n > (1u << 26))
    return rt_tag_v(0);
  uint32_t p = (uint32_t)p64;
  rt_ntt_plan_t *pl = rt_ntt_plan_get((uint32_t)n, p, g);
  if (!pl)
    return rt_tag_v(0);
  if (!pl->scratch_a)
    pl->scratch_a = (uint32_t *)malloc(n * sizeof(uint32_t));
  if (!pl->scratch_b)
    pl->scratch_b = (uint32_t *)malloc(n * sizeof(uint32_t));
  if (!pl->scratch_a || !pl->scratch_b)
    return rt_tag_v(0);
  uint32_t *fa = pl->scratch_a;
  uint32_t *fb = pl->scratch_b;
  for (size_t i = 0; i < na; i++) {
    uint32_t v = a[i];
    fa[i] = v < p ? v : v % p;
  }
  if (na < n)
    memset(fa + na, 0, (n - na) * sizeof(uint32_t));
  for (size_t i = 0; i < nb; i++) {
    uint32_t v = b[i];
    fb[i] = v < p ? v : v % p;
  }
  if (nb < n)
    memset(fb + nb, 0, (n - nb) * sizeof(uint32_t));
  rt_ntt_dif_nobitrev(pl, fa, 0);
  rt_ntt_dif_nobitrev(pl, fb, 0);
#if (defined(__x86_64__) || defined(_M_X64)) &&                                \
    (defined(__GNUC__) || defined(__clang__))
  if (rt_ntt_has_avx2())
    rt_ntt_pointwise_avx2(fa, fb, n, p, pl->pinv, pl->ninv_r2);
  else
#endif
    for (size_t i = 0; i < n; i++)
      fa[i] = rt_ntt_mont(rt_ntt_mont(fa[i], pl->pinv, p, fb[i]), pl->pinv, p,
                          pl->ninv_r2);
  rt_ntt_dit_nobitrev(pl, fa, 1, 0);
  memcpy(out, fa, need * sizeof(uint32_t));
  return rt_tag_v(1);
}

static int64_t rt_simmd_byte_class_reduce_scalar_raw(
    const uint8_t *p, size_t n, uint64_t rounds, uint64_t class_lo,
    uint64_t class_hi, int64_t hit, int64_t miss) {
  int64_t one = 0;
  if (!p || n == 0 || rounds == 0)
    return 0;
  for (size_t i = 0; i < n; i++) {
    uint8_t c = p[i];
    int in_class = c < 64 ? ((class_lo >> c) & 1u) != 0u
                          : (c < 128 ? ((class_hi >> (c - 64)) & 1u) != 0u : 0);
    one += in_class ? hit : miss;
  }
  return one * (int64_t)rounds;
}

static bool rt_simmd_is_ascii_vowels(uint64_t class_lo, uint64_t class_hi) {
  return class_lo == 0 &&
         class_hi ==
             ((UINT64_C(1) << ('a' - 64)) | (UINT64_C(1) << ('e' - 64)) |
              (UINT64_C(1) << ('i' - 64)) | (UINT64_C(1) << ('o' - 64)) |
              (UINT64_C(1) << ('u' - 64)));
}

#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
__attribute__((target("avx2"))) static int64_t
rt_simmd_byte_class_reduce_avx2(const uint8_t *p, size_t n, uint64_t rounds,
                                uint64_t class_lo, uint64_t class_hi,
                                int64_t hit, int64_t miss) {
  int64_t one = 0;
  const __m256i vowels_a = _mm256_set1_epi8('a');
  const __m256i vowels_e = _mm256_set1_epi8('e');
  const __m256i vowels_i = _mm256_set1_epi8('i');
  const __m256i vowels_o = _mm256_set1_epi8('o');
  const __m256i vowels_u = _mm256_set1_epi8('u');
  bool ascii_vowels = rt_simmd_is_ascii_vowels(class_lo, class_hi);
  size_t i = 0;
  if (ascii_vowels) {
    const int64_t delta = hit - miss;
    for (; i + 128 <= n; i += 128) {
      __m256i v0 = _mm256_loadu_si256((const __m256i *)(const void *)(p + i));
      __m256i v1 =
          _mm256_loadu_si256((const __m256i *)(const void *)(p + i + 32));
      __m256i v2 =
          _mm256_loadu_si256((const __m256i *)(const void *)(p + i + 64));
      __m256i v3 =
          _mm256_loadu_si256((const __m256i *)(const void *)(p + i + 96));
      __m256i m0 = _mm256_or_si256(
          _mm256_or_si256(_mm256_cmpeq_epi8(v0, vowels_a),
                          _mm256_cmpeq_epi8(v0, vowels_e)),
          _mm256_or_si256(_mm256_cmpeq_epi8(v0, vowels_i),
                          _mm256_or_si256(_mm256_cmpeq_epi8(v0, vowels_o),
                                          _mm256_cmpeq_epi8(v0, vowels_u))));
      __m256i m1 = _mm256_or_si256(
          _mm256_or_si256(_mm256_cmpeq_epi8(v1, vowels_a),
                          _mm256_cmpeq_epi8(v1, vowels_e)),
          _mm256_or_si256(_mm256_cmpeq_epi8(v1, vowels_i),
                          _mm256_or_si256(_mm256_cmpeq_epi8(v1, vowels_o),
                                          _mm256_cmpeq_epi8(v1, vowels_u))));
      __m256i m2 = _mm256_or_si256(
          _mm256_or_si256(_mm256_cmpeq_epi8(v2, vowels_a),
                          _mm256_cmpeq_epi8(v2, vowels_e)),
          _mm256_or_si256(_mm256_cmpeq_epi8(v2, vowels_i),
                          _mm256_or_si256(_mm256_cmpeq_epi8(v2, vowels_o),
                                          _mm256_cmpeq_epi8(v2, vowels_u))));
      __m256i m3 = _mm256_or_si256(
          _mm256_or_si256(_mm256_cmpeq_epi8(v3, vowels_a),
                          _mm256_cmpeq_epi8(v3, vowels_e)),
          _mm256_or_si256(_mm256_cmpeq_epi8(v3, vowels_i),
                          _mm256_or_si256(_mm256_cmpeq_epi8(v3, vowels_o),
                                          _mm256_cmpeq_epi8(v3, vowels_u))));
      int64_t hits =
          (int64_t)__builtin_popcount((uint32_t)_mm256_movemask_epi8(m0)) +
          (int64_t)__builtin_popcount((uint32_t)_mm256_movemask_epi8(m1)) +
          (int64_t)__builtin_popcount((uint32_t)_mm256_movemask_epi8(m2)) +
          (int64_t)__builtin_popcount((uint32_t)_mm256_movemask_epi8(m3));
      one += (int64_t)128 * miss + hits * delta;
    }
    for (; i + 32 <= n; i += 32) {
      __m256i v = _mm256_loadu_si256((const __m256i *)(const void *)(p + i));
      __m256i m = _mm256_or_si256(
          _mm256_or_si256(_mm256_cmpeq_epi8(v, vowels_a),
                          _mm256_cmpeq_epi8(v, vowels_e)),
          _mm256_or_si256(_mm256_cmpeq_epi8(v, vowels_i),
                          _mm256_or_si256(_mm256_cmpeq_epi8(v, vowels_o),
                                          _mm256_cmpeq_epi8(v, vowels_u))));
      uint32_t mask = (uint32_t)_mm256_movemask_epi8(m);
      int64_t hits = (int64_t)__builtin_popcount(mask);
      one += (int64_t)32 * miss + hits * delta;
    }
  }
  for (; i < n; i++) {
    uint8_t c = p[i];
    int in_class = c < 64 ? ((class_lo >> c) & 1u) != 0u
                          : (c < 128 ? ((class_hi >> (c - 64)) & 1u) != 0u : 0);
    one += in_class ? hit : miss;
  }
  return one * (int64_t)rounds;
}

__attribute__((target("sse2"), unused)) static int64_t
rt_simmd_byte_class_reduce_sse2(const uint8_t *p, size_t n, uint64_t rounds,
                                uint64_t class_lo, uint64_t class_hi,
                                int64_t hit, int64_t miss) {
  int64_t one = 0;
  size_t i = 0;
  if (rt_simmd_is_ascii_vowels(class_lo, class_hi)) {
    const __m128i vowels_a = _mm_set1_epi8('a');
    const __m128i vowels_e = _mm_set1_epi8('e');
    const __m128i vowels_i = _mm_set1_epi8('i');
    const __m128i vowels_o = _mm_set1_epi8('o');
    const __m128i vowels_u = _mm_set1_epi8('u');
    for (; i + 16 <= n; i += 16) {
      __m128i v = _mm_loadu_si128((const __m128i *)(const void *)(p + i));
      __m128i m =
          _mm_or_si128(_mm_or_si128(_mm_cmpeq_epi8(v, vowels_a),
                                    _mm_cmpeq_epi8(v, vowels_e)),
                       _mm_or_si128(_mm_cmpeq_epi8(v, vowels_i),
                                    _mm_or_si128(_mm_cmpeq_epi8(v, vowels_o),
                                                 _mm_cmpeq_epi8(v, vowels_u))));
      int64_t hits =
          (int64_t)__builtin_popcount((uint32_t)_mm_movemask_epi8(m));
      one += hits * hit + (16 - hits) * miss;
    }
  }
  for (; i < n; i++) {
    uint8_t c = p[i];
    int in_class = c < 64 ? ((class_lo >> c) & 1u) != 0u
                          : (c < 128 ? ((class_hi >> (c - 64)) & 1u) != 0u : 0);
    one += in_class ? hit : miss;
  }
  return one * (int64_t)rounds;
}
#endif

#if defined(__aarch64__) || defined(_M_ARM64)
static int64_t rt_simmd_byte_class_reduce_neon(const uint8_t *p, size_t n,
                                               uint64_t rounds,
                                               uint64_t class_lo,
                                               uint64_t class_hi, int64_t hit,
                                               int64_t miss) {
  int64_t one = 0;
  size_t i = 0;
  if (rt_simmd_is_ascii_vowels(class_lo, class_hi)) {
    const uint8x16_t vowels_a = vdupq_n_u8('a');
    const uint8x16_t vowels_e = vdupq_n_u8('e');
    const uint8x16_t vowels_i = vdupq_n_u8('i');
    const uint8x16_t vowels_o = vdupq_n_u8('o');
    const uint8x16_t vowels_u = vdupq_n_u8('u');
    for (; i + 16 <= n; i += 16) {
      uint8x16_t v = vld1q_u8(p + i);
      uint8x16_t m = vorrq_u8(
          vorrq_u8(vceqq_u8(v, vowels_a), vceqq_u8(v, vowels_e)),
          vorrq_u8(vceqq_u8(v, vowels_i),
                   vorrq_u8(vceqq_u8(v, vowels_o), vceqq_u8(v, vowels_u))));
      int64_t hits = (int64_t)(vaddvq_u8(m) / 255u);
      one += hits * hit + (16 - hits) * miss;
    }
  }
  for (; i < n; i++) {
    uint8_t c = p[i];
    int in_class = c < 64 ? ((class_lo >> c) & 1u) != 0u
                          : (c < 128 ? ((class_hi >> (c - 64)) & 1u) != 0u : 0);
    one += in_class ? hit : miss;
  }
  return one * (int64_t)rounds;
}
#endif

int64_t rt_simmd_byte_class_reduce_raw(int64_t ptr_raw, int64_t len_raw,
                                       int64_t rounds_raw, int64_t class_lo_raw,
                                       int64_t class_hi_raw, int64_t hit_raw,
                                       int64_t miss_raw) {
  const uint8_t *p = (const uint8_t *)(uintptr_t)ptr_raw;
  if (ptr_raw <= 0x1000 || !p || len_raw <= 0 || rounds_raw <= 0)
    return 0;
  size_t n = (size_t)len_raw;
  uint64_t rounds = (uint64_t)rounds_raw;
  uint64_t class_lo = (uint64_t)class_lo_raw;
  uint64_t class_hi = (uint64_t)class_hi_raw;
  int64_t hit = hit_raw;
  int64_t miss = miss_raw;
#if (defined(__x86_64__) || defined(__i386__) || defined(_M_X64) ||            \
     defined(_M_IX86)) &&                                                      \
    (defined(__GNUC__) || defined(__clang__))
#if defined(__AVX2__)
  return rt_simmd_byte_class_reduce_avx2(p, n, rounds, class_lo, class_hi, hit,
                                         miss);
#else
  __builtin_cpu_init();
  if (__builtin_cpu_supports("avx2"))
    return rt_simmd_byte_class_reduce_avx2(p, n, rounds, class_lo, class_hi,
                                           hit, miss);
  if (__builtin_cpu_supports("sse2"))
    return rt_simmd_byte_class_reduce_sse2(p, n, rounds, class_lo, class_hi,
                                           hit, miss);
#endif
#elif defined(__aarch64__) || defined(_M_ARM64)
  return rt_simmd_byte_class_reduce_neon(p, n, rounds, class_lo, class_hi, hit,
                                         miss);
#endif
  return rt_simmd_byte_class_reduce_scalar_raw(p, n, rounds, class_lo, class_hi,
                                               hit, miss);
}

int64_t rt_simmd_byte_class_reduce(int64_t ptr_v, int64_t len_v,
                                   int64_t rounds_v, int64_t class_lo_v,
                                   int64_t class_hi_v, int64_t hit_v,
                                   int64_t miss_v) {
  return rt_tag_v(rt_simmd_byte_class_reduce_raw(
      (int64_t)(uintptr_t)rt_simmd_ptr(ptr_v), (int64_t)rt_simmd_u64(len_v),
      (int64_t)rt_simmd_u64(rounds_v), (int64_t)rt_simmd_u64(class_lo_v),
      (int64_t)rt_simmd_u64(class_hi_v), (int64_t)rt_simmd_u64(hit_v),
      (int64_t)rt_simmd_u64(miss_v)));
}

int64_t rt_simmd_jsonscan_ascii(int64_t ptr_v, int64_t len_v,
                                int64_t rounds_v) {
  const uint8_t *p =
      (const uint8_t *)(uintptr_t)(is_int(ptr_v) ? rt_untag_v(ptr_v) : ptr_v);
  size_t n = (size_t)rt_simmd_u64(len_v);
  uint64_t rounds = rt_simmd_u64(rounds_v);
  int64_t one = 0;
  if (!p || n == 0 || rounds == 0)
    return rt_tag_v(0);
  int in_str = 0;
  int esc = 0;
  int64_t num = 0;
  int have_num = 0;
  for (size_t i = 0; i < n; i++) {
    uint8_t c = p[i];
    if (in_str) {
      if (esc) {
        esc = 0;
      } else if (c == '\\') {
        esc = 1;
        one += 1;
      } else if (c == '"') {
        in_str = 0;
        one += 3;
      } else {
        one += c & 15;
      }
    } else {
      if (c == '"') {
        in_str = 1;
        one += 7;
      } else if (c >= '0' && c <= '9') {
        num = num * 10 + (int64_t)(c - '0');
        have_num = 1;
      } else {
        if (have_num) {
          one += num % 9973;
          num = 0;
          have_num = 0;
        }
        if (c == '{' || c == '}' || c == '[' || c == ']' || c == ':' ||
            c == ',')
          one += 1;
      }
    }
  }
  if (have_num)
    one += num % 9973;
  return rt_tag_v(one * (int64_t)rounds);
}

#if defined(__SSE2__) || defined(__aarch64__) || defined(_M_ARM64)
#if defined(__SSE2__)
static void _mat4_mul_simd(const float *A, const float *B, float *O) {

  for (int col = 0; col < 4; col++) {
    __m128 bcol = _mm_loadu_ps(B + col * 4);
    __m128 r =
        _mm_mul_ps(_mm_loadu_ps(A + 0), _mm_shuffle_ps(bcol, bcol, 0x00));
    r = _mm_add_ps(
        r, _mm_mul_ps(_mm_loadu_ps(A + 4), _mm_shuffle_ps(bcol, bcol, 0x55)));
    r = _mm_add_ps(
        r, _mm_mul_ps(_mm_loadu_ps(A + 8), _mm_shuffle_ps(bcol, bcol, 0xAA)));
    r = _mm_add_ps(
        r, _mm_mul_ps(_mm_loadu_ps(A + 12), _mm_shuffle_ps(bcol, bcol, 0xFF)));
    _mm_storeu_ps(O + col * 4, r);
  }
}
#else
static void _mat4_mul_simd(const float *A, const float *B, float *O) {
  for (int col = 0; col < 4; col++) {
    float32x4_t bcol = vld1q_f32(B + col * 4);
    float32x4_t r = vmulq_n_f32(vld1q_f32(A + 0), vgetq_lane_f32(bcol, 0));
    r = vmlaq_n_f32(r, vld1q_f32(A + 4), vgetq_lane_f32(bcol, 1));
    r = vmlaq_n_f32(r, vld1q_f32(A + 8), vgetq_lane_f32(bcol, 2));
    r = vmlaq_n_f32(r, vld1q_f32(A + 12), vgetq_lane_f32(bcol, 3));
    vst1q_f32(O + col * 4, r);
  }
}
#endif
#define NY_HAS_SIMD_MAT4 1
#else
#define NY_HAS_SIMD_MAT4 0
static void _mat4_mul_simd(const float *A, const float *B, float *O) {
  for (int c = 0; c < 4; c++) {
    for (int r = 0; r < 4; r++) {
      float s = 0.0f;
      for (int k = 0; k < 4; k++)
        s += A[k * 4 + r] * B[c * 4 + k];
      O[c * 4 + r] = s;
    }
  }
}
#endif

int64_t rt_simd_mat4_mul_ptr(int64_t a_ptr, int64_t b_ptr, int64_t o_ptr) {
  if (!is_ptr(a_ptr) || !is_ptr(b_ptr) || !is_ptr(o_ptr))
    return o_ptr;
  _mat4_mul_simd((const float *)(uintptr_t)a_ptr,
                 (const float *)(uintptr_t)b_ptr, (float *)(uintptr_t)o_ptr);
  return o_ptr;
}

int64_t rt_simd_mat4_mul(int64_t a_lst, int64_t b_lst, int64_t o_lst) {
  if (!a_lst || !b_lst || !o_lst)
    return o_lst;
  int64_t a_count = rt_any_to_i64(rt_len(a_lst));
  int64_t b_count = rt_any_to_i64(rt_len(b_lst));
  int64_t o_count = rt_any_to_i64(rt_len(o_lst));
  if (a_count < 16 || b_count < 16 || o_count < 16)
    return o_lst;
  int a_offset = a_count == 18 ? 2 : 0;
  int b_offset = b_count == 18 ? 2 : 0;
  int o_offset = o_count == 18 ? 2 : 0;
  /*
   * Lists can be native scalar buffers, descriptor buffers, or managed
   * lists. Never assume a payload stride or write boxed words directly into
   * one representation. Read both operands before storing so out may alias
   * either operand. The optional [4, 4] matrix header is left intact.
   */
  float A[16], B[16], Out[16];
  for (int i = 0; i < 16; i++) {
    A[i] =
        (float)rt_any_to_f64(rt_load_item_any(a_lst, rt_tag_v(i + a_offset)));
    B[i] =
        (float)rt_any_to_f64(rt_load_item_any(b_lst, rt_tag_v(i + b_offset)));
  }
  _mat4_mul_simd(A, B, Out);
  for (int i = 0; i < 16; i++) {
    rt_store_item_fast_raw(o_lst, i + o_offset,
                           rt_flt_box_double((double)Out[i]));
  }
  return o_lst;
}
