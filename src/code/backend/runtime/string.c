/*
 * String runtime: UTF-8 string operations, formatting, parsing,
 * concatenation, slicing, and StringBuilder-backed construction.
 */
#include "code/backend/runtime/shared.h"
#include <float.h>
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#ifndef _WIN32
#include <sys/mman.h>
#endif

/*
 * Native typed-buffer check for the generic value formatter.
 */
static int rt_value_is_tbuf(int64_t v) {
  return rt_tbuf_check(v, NULL) == RT_TBUF_OK;
}

static void rt_val_to_str_info(int64_t v, char *buf, size_t bsize,
                               const char **out_s, int *out_len) {
  if (is_v_str(v)) {
    *out_s = (const char *)(uintptr_t)v;
    *out_len = (int)rt_tagged_str_len(v);
  } else if (rt_is_nil_imm(v)) {
    *out_s = "nil";
    *out_len = 3;
  } else if (rt_is_true_imm(v)) {
    *out_s = "true";
    *out_len = 4;
  } else if (rt_is_false_imm(v)) {
    *out_s = "false";
    *out_len = 5;
  } else if (is_int(v)) {
    int64_t val = (int64_t)(v >> 1);
    char *p = buf + bsize - 1;
    *p = '\0';
    int len = 0;
    uint64_t abs_v = (val < 0) ? (uint64_t)-val : (uint64_t)val;
    do {
      *--p = (char)('0' + (abs_v % 10));
      abs_v /= 10;
      len++;
    } while (abs_v);
    if (val < 0) {
      *--p = '-';
      len++;
    }
    *out_len = len;
    *out_s = p;
  } else if (is_ptr(v)) {
    /*
     * BigInt and BigFloat objects have authoritative heap tags, but are not
     * members of the boxed-float registry.  Keep their formatting ahead of
     * the float test so generic `to_str(any)` renders their numeric value
     * instead of falling through to the opaque pointer formatter.
     */
    int64_t value_tag = rt_value_tag(v);
    if (value_tag == TAG_BIGINT) {
      int64_t s_obj = rt_bigint_to_str(v);
      *out_s = (const char *)(uintptr_t)s_obj;
      *out_len = (int)rt_tagged_str_len(s_obj);
      return;
    }
    if (value_tag == TAG_BIGFLOAT) {
      int64_t s_obj = rt_bigfloat_to_str(v);
      *out_s = (const char *)(uintptr_t)s_obj;
      *out_len = (int)rt_tagged_str_len(s_obj);
      return;
    }
    if (rt_native_is_dict(v) == NY_IMM_TRUE) {
      int64_t s_obj = rt_native_dict_to_cstr(v);
      if (s_obj) {
        *out_s = (const char *)(uintptr_t)s_obj;
        *out_len = (int)rt_tagged_str_len(s_obj);
        return;
      }
    }
    if (rt_value_is_tbuf(v)) {
      /*
       * Native typed buffers reach the generic formatter when a list value
       * flows through an `any`-typed binding (notably collection results
       * such as `map` output).  Format them as lists instead of pointers.
       */
      int64_t s_obj = rt_tbuf_to_cstr(v);
      if (s_obj) {
        *out_s = (const char *)(uintptr_t)s_obj;
        *out_len = (int)rt_tagged_str_len(s_obj);
        return;
      }
    }
    if (is_v_flt(v)) {
      int64_t tag = *(int64_t *)((char *)(uintptr_t)v - 8);
      if (tag == TAG_FLOAT) {
        double d = 0.0;
        memcpy(&d, (const void *)(uintptr_t)v, 8);
        *out_len = snprintf(buf, bsize, "%g", d);
        *out_s = buf;
        return;
      }
      if (tag == TAG_COMPLEX) {
        double re = 0.0, im = 0.0;
        memcpy(&re, (const void *)(uintptr_t)v, 8);
        memcpy(&im, (const void *)((uintptr_t)v + 8), 8);
        *out_len = snprintf(buf, bsize, "%g%+gi", re, im);
        *out_s = buf;
        return;
      }
      *out_len = snprintf(buf, bsize, "<ptr 0x%lx tag=%ld>", (unsigned long)v,
                          (long)tag);
      *out_s = buf;
    } else if ((v & 3) == 2) {
      *out_len = snprintf(buf, bsize, "<fn 0x%lx>", (unsigned long)(v & ~3ULL));
      *out_s = buf;
    } else {
      *out_len = snprintf(buf, bsize, "<ptr 0x%lx>", (unsigned long)v);
      *out_s = buf;
    }
  } else {
    *out_s = "nil";
    *out_len = 3;
  }
}

/*
 * Raw C-string helpers used by the NYIR native-only path.  Native literals are
 * emitted directly into the object, so this path deliberately keeps them as
 * NUL-terminated pointers instead of constructing tagged runtime strings.
 */
int64_t rt_cstr_concat(int64_t a_ptr, int64_t b_ptr) {
  /*
   * Native string concatenation returns a managed Ny string so language
   * operations such as len() and dynamic addition can consume the result.
   * Nested native concatenations can therefore feed that managed value back
   * into this C-string entry point. Skip conversion for operands already known
   * to be managed strings: conversion would just return the same pointer,
   * after probing its metadata and the literal cache again. Raw operands
   * still need the checked C-string conversion before rt_str_concat.
   */
  bool a_managed =
      (is_heap_ptr(a_ptr) && is_v_str(a_ptr)) || rt_is_sso_string(a_ptr);
  bool b_managed =
      (is_heap_ptr(b_ptr) && is_v_str(b_ptr)) || rt_is_sso_string(b_ptr);
  if (a_managed || b_managed) {
    int64_t a = a_managed ? a_ptr : rt_cstr_to_str(a_ptr);
    int64_t b = b_managed ? b_ptr : rt_cstr_to_str(b_ptr);
    if (!a || !b)
      return 0;
    return rt_str_concat(a, b);
  }
  const char *a = (const char *)(uintptr_t)a_ptr;
  const char *b = (const char *)(uintptr_t)b_ptr;
  if (!a)
    a = "";
  if (!b)
    b = "";
  size_t a_len = strlen(a), b_len = strlen(b);
  if (a_len > SIZE_MAX - b_len - 1)
    return 0;
  /*
   * Return a managed Ny string, not a bare malloc C buffer: the payload
   * stays NUL-terminated for raw-C consumers, while `len()`, `rt_is_str`,
   * and the classifiers see a real string word. A bare malloc result made
   * `len(str + str)` fall through every recognizer to 0.
   */
  return rt_alloc_string_len_ptr(a, a_len, b, b_len);
}
typedef struct rt_string_builder_t {
  char *buf;
  size_t len;
  size_t cap;
} rt_string_builder_t;

static int rt_str_builder_reserve(rt_string_builder_t *b, size_t need);

/*
 * Native NYIR owns these builders exclusively until finalize.  Finalize
 * transfers the backing C string and frees only the builder wrapper.
 */
int64_t rt_cstr_builder_new(int64_t initial_ptr) {
  const char *initial = (const char *)(uintptr_t)initial_ptr;
  if (!initial)
    initial = "";
  size_t len = strlen(initial);
  if (len == SIZE_MAX)
    return 0;
  rt_string_builder_t *b = calloc(1, sizeof(*b));
  if (!b)
    return 0;
  b->cap = len > 63 ? len : 64;
  b->buf = malloc(b->cap + 1);
  if (!b->buf) {
    free(b);
    return 0;
  }
  memcpy(b->buf, initial, len + 1);
  b->len = len;
  return (int64_t)(uintptr_t)b;
}

int64_t rt_cstr_builder_append(int64_t builder_ptr, int64_t suffix_ptr) {
  rt_string_builder_t *b = (rt_string_builder_t *)(uintptr_t)builder_ptr;
  const char *suffix = (const char *)(uintptr_t)suffix_ptr;
  /*
   * Native call lowering may represent a literal zero as Ny's tagged-zero
   * immediate.  It is not a valid raw builder address; reject it before
   * dereferencing the opaque pointer.
   */
  if (!b || (uintptr_t)builder_ptr <= 4096 || !suffix)
    return 0;
  size_t suffix_len = strlen(suffix);
  if (suffix_len > SIZE_MAX - b->len)
    return 0;
  size_t suffix_offset = 0;
  uintptr_t suffix_addr = (uintptr_t)suffix;
  uintptr_t buf_addr = (uintptr_t)b->buf;
  bool suffix_in_buf =
      suffix_addr >= buf_addr && suffix_addr - buf_addr <= b->len;
  if (suffix_in_buf)
    suffix_offset = (size_t)(suffix_addr - buf_addr);
  size_t need = b->len + suffix_len;
  if (!rt_str_builder_reserve(b, need))
    return 0;
  if (suffix_in_buf)
    suffix = b->buf + suffix_offset;
  memmove(b->buf + b->len, suffix, suffix_len);
  b->len = need;
  b->buf[b->len] = '\0';
  return builder_ptr;
}

/*
 * The native loop-carried builder path uses this only when lowering has
 * proven the suffix is an immutable string literal.  That proof makes
 * overlap impossible and lets the loop avoid a repeated strlen plus the
 * general memmove/alias checks in rt_cstr_builder_append.
 */
int64_t rt_cstr_builder_append_known(int64_t builder_ptr, int64_t suffix_ptr,
                                     int64_t suffix_len) {
  rt_string_builder_t *b = (rt_string_builder_t *)(uintptr_t)builder_ptr;
  const char *suffix = (const char *)(uintptr_t)suffix_ptr;
  if (!b || (uintptr_t)builder_ptr <= 4096 || !suffix || suffix_len < 0)
    return 0;
  size_t len = (size_t)suffix_len;
  if (len > SIZE_MAX - b->len)
    return 0;
  size_t need = b->len + len;
  if (!rt_str_builder_reserve(b, need))
    return 0;
  memcpy(b->buf + b->len, suffix, len);
  b->len = need;
  b->buf[need] = '\0';
  return builder_ptr;
}

static int64_t rt_cstr_builder_repeat_known_slow(int64_t builder_ptr,
                                                 int64_t suffix_ptr,
                                                 int64_t suffix_len,
                                                 int64_t count) {
  for (int64_t i = 0; i < count; ++i)
    (void)rt_cstr_builder_append_known(builder_ptr, suffix_ptr, suffix_len);
  return builder_ptr;
}

/*
 * Fast path for a statically proven loop that appends the same immutable
 * literal each iteration. Reserve once, seed one copy, then double the
 * initialized prefix until the repeated pattern is complete.
 */
int64_t rt_cstr_builder_repeat_known(int64_t builder_ptr, int64_t suffix_ptr,
                                     int64_t suffix_len, int64_t count) {
  rt_string_builder_t *b = (rt_string_builder_t *)(uintptr_t)builder_ptr;
  const char *suffix = (const char *)(uintptr_t)suffix_ptr;
  if (!b || (uintptr_t)builder_ptr <= 4096 || !suffix || suffix_len < 0 ||
      count < 0)
    return 0;
  if ((uint64_t)suffix_len > (uint64_t)SIZE_MAX)
    return builder_ptr;
  size_t len = (size_t)suffix_len;
  if ((uint64_t)count > (uint64_t)SIZE_MAX)
    return rt_cstr_builder_repeat_known_slow(builder_ptr, suffix_ptr,
                                             suffix_len, count);
  size_t reps = (size_t)count;
  if (reps && len > SIZE_MAX / reps)
    return rt_cstr_builder_repeat_known_slow(builder_ptr, suffix_ptr,
                                             suffix_len, count);
  size_t total = len * reps;
  if (total > SIZE_MAX - b->len)
    return rt_cstr_builder_repeat_known_slow(builder_ptr, suffix_ptr,
                                             suffix_len, count);
  size_t need = b->len + total;
  if (!rt_str_builder_reserve(b, need))
    return rt_cstr_builder_repeat_known_slow(builder_ptr, suffix_ptr,
                                             suffix_len, count);
  if (total) {
    rt_str_repeat_copy(b->buf + b->len, suffix, len, total);
    b->len = need;
    b->buf[need] = '\0';
  }
  return builder_ptr;
}

int64_t rt_cstr_builder_finalize(int64_t builder_ptr) {
  rt_string_builder_t *b = (rt_string_builder_t *)(uintptr_t)builder_ptr;
  if (!b)
    return 0;
  char *buf = b->buf;
  free(b);
  return (int64_t)(uintptr_t)buf;
}

int64_t rt_cstr_replace(int64_t s_ptr, int64_t old_ptr, int64_t new_ptr) {
  const char *s = (const char *)(uintptr_t)s_ptr;
  const char *old = (const char *)(uintptr_t)old_ptr;
  const char *new_s = (const char *)(uintptr_t)new_ptr;
  if (!s)
    s = "";
  if (!old)
    old = "";
  if (!new_s)
    new_s = "";
  size_t s_len = strlen(s), old_len = strlen(old), new_len = strlen(new_s);
  if (old_len == 0) {
    int64_t copy = rt_malloc((int64_t)(((uint64_t)s_len + 1u) * 2u + 1u));
    if (!copy)
      return 0;
    memcpy((char *)(uintptr_t)copy, s, s_len + 1);
    *(int64_t *)((char *)(uintptr_t)copy - 8) = TAG_STR;
    *(int64_t *)((char *)(uintptr_t)copy - 16) = (int64_t)(s_len * 2u + 1u);
    return copy;
  }
  size_t matches = 0;
  for (const char *p = s; (p = strstr(p, old)) != NULL; p += old_len)
    matches++;
  size_t out_len = s_len;
  if (matches > 0 && new_len > old_len) {
    size_t growth = new_len - old_len;
    if (matches > (SIZE_MAX - s_len - 1) / growth)
      return 0;
    out_len = s_len + matches * growth;
  } else if (matches > 0) {
    out_len = s_len - matches * (old_len - new_len);
  }
  int64_t out = rt_malloc((int64_t)(((uint64_t)out_len + 1u) * 2u + 1u));
  if (!out)
    return 0;
  char *dst = (char *)(uintptr_t)out;
  const char *cur = s;
  const char *hit = NULL;
  while ((hit = strstr(cur, old)) != NULL) {
    size_t prefix = (size_t)(hit - cur);
    memcpy(dst, cur, prefix);
    dst += prefix;
    memcpy(dst, new_s, new_len);
    dst += new_len;
    cur = hit + old_len;
  }
  memcpy(dst, cur, strlen(cur) + 1);
  *(int64_t *)((char *)(uintptr_t)out - 8) = TAG_STR;
  *(int64_t *)((char *)(uintptr_t)out - 16) = (int64_t)(out_len * 2u + 1u);
  return out;
}

int64_t rt_i64_min(int64_t a, int64_t b) { return a < b ? a : b; }
int64_t rt_i64_max(int64_t a, int64_t b) { return a > b ? a : b; }
double rt_f64_min(double a, double b) { return a < b ? a : b; }
double rt_f64_max(double a, double b) { return a > b ? a : b; }

#define NY_INT_STR_CACHE_SIZE 65536
static int64_t s_cached_int_strs[NY_INT_STR_CACHE_SIZE];

/*
 * Format a raw signed 64-bit integer as a managed NUL-terminated string.
 * Used by the native-only path for f-string interpolation of integer
 * expressions (mirrors rt_print_i64_raw's formatting but returns a string).
 */
int64_t rt_i64_to_cstr_raw(int64_t v) {
  if (v >= 0 && v < NY_INT_STR_CACHE_SIZE) {
    int64_t cached = s_cached_int_strs[v];
    if (cached)
      return rt_fc_weak(cached);
    char buf[32];
    int n = snprintf(buf, sizeof(buf), "%lld", (long long)v);
    if (n < 0 || (size_t)n >= sizeof(buf))
      return 0;
    int64_t s = rt_alloc_string_len(buf, (size_t)n);
    s_cached_int_strs[v] = s;
    return s;
  }
  if (rt_value_tag(v) == TAG_BIGINT)
    return rt_bigint_to_cstr_raw(v);
  char buf[32];
  int n = snprintf(buf, sizeof(buf), "%lld", (long long)v);
  if (n < 0 || (size_t)n >= sizeof(buf))
    return 0;
  return rt_alloc_string_len(buf, (size_t)n);
}

int64_t rt_bigint_to_cstr_raw(int64_t v) { return rt_bigint_to_str(v); }

/*
 * Format a raw f64 as a managed C string (mirrors the runtime's
 * %g formatting so to_str(f) agrees with print(f) and the JIT path).
 */
int64_t rt_f64_to_cstr_raw(double v) {
  char buf[64];
  int n = snprintf(buf, sizeof(buf), "%g", v);
  if (n < 0 || (size_t)n >= sizeof(buf))
    return 0;
  return rt_alloc_string_len(buf, (size_t)n);
}

/*
 * Format a finite f64 as a JSON number while preserving its exact binary value.
 * Display formatting intentionally remains `%g`; JSON needs enough decimal
 * digits to round-trip every IEEE-754 double, and integral-valued floats retain
 * a decimal marker so decoding does not change their numeric category.
 */
int64_t rt_f64_to_json_str(int64_t fv) {
  double v = rt_flt_unbox_double(fv);
  if (!isfinite(v))
    return rt_alloc_string("null");
  char buf[64];
  int n = snprintf(buf, sizeof(buf), "%.*g", DBL_DECIMAL_DIG, v);
  if (n < 0 || (size_t)n >= sizeof(buf))
    return 0;
  for (int i = 0; i < n; ++i) {
    if (buf[i] == ',')
      buf[i] = '.';
    if (buf[i] == '.' || buf[i] == 'e' || buf[i] == 'E')
      return rt_alloc_string(buf);
  }
  if ((size_t)n + 2 >= sizeof(buf))
    return 0;
  buf[n++] = '.';
  buf[n++] = '0';
  buf[n] = '\0';
  return rt_alloc_string(buf);
}

/*
 * Convert a tagged Nytrix value to an owned raw C string for native-only
 * interpolation.  This preserves the runtime's bool, nil, integer, float,
 * string, bigint, and pointer formatting instead of treating the tagged word
 * as an unboxed integer.
 */
int64_t rt_any_to_cstr(int64_t v) {
  if (v == 0)
    return (int64_t)(uintptr_t)"nil";
  int64_t native_dict = rt_native_dict_to_cstr(v);
  if (native_dict)
    return native_dict;
  /*
   * Native NYIR passes boxed strings as tagged values and native string
   * expressions as raw C pointers. Resolve string provenance before inspecting
   * tag bits: an unboxed string pointer can share the BigInt tag bits.
   */
  if (is_v_str(v))
    return v;
  /*
   * Native string pointers can share the encoded-native low tag bits.  In
   * that case the raw C pointer is readable while its shifted decode is not;
   * encoded native handles have the inverse shape and must be decoded only
   * when the raw word is not a readable address.
   */
  if (NY_NATIVE_IS(v)) {
    uintptr_t raw = (uintptr_t)v;
    uintptr_t decoded = (uintptr_t)NY_NATIVE_DECODE(v);
    if (rt_addr_readable_safe(raw, 1))
      return v;
    if (rt_addr_readable_safe(decoded, 1) &&
        is_v_str((int64_t)decoded))
      return (int64_t)decoded;
  }
  if (rt_value_tag(v) == TAG_BIGINT)
    return rt_bigint_to_cstr_raw(v);
  char buf[128];
  const char *s = NULL;
  int len = 0;
  rt_val_to_str_info(v, buf, sizeof(buf), &s, &len);
  if (!s || len < 0 || (size_t)len > SIZE_MAX - 1)
    return 0;
  return rt_alloc_string_len(s, (size_t)len);
}

/*
 * Unbox a tagged dynamic value for a native NYIR f64 operation.
 */
double rt_any_to_f64(int64_t v) {
  if (is_int(v))
    return (double)(v >> 1);
  if (is_v_flt(v))
    return rt_flt_unbox_double(v);
  /*
   * An arbitrary native word is not an f64 value.  Reinterpreting pointers,
   * tags, or stale handles as IEEE bits turns an ABI mismatch into plausible
   * garbage and makes the fault nondeterministic.  Raw f64 transport must use
   * the explicit bits bridge before reaching this dynamic decoder.
   */
  return 0.0;
}

int64_t rt_cstr_eq(int64_t a_ptr, int64_t b_ptr) {
  if (a_ptr == b_ptr)
    return 1;
  if (!a_ptr || !b_ptr)
    return 0;
  /*
   * This API is the explicit C-string comparison contract. Callers that hold
   * dynamic Ny values must establish the string class before entering it;
   * C-string literals and declared C `char *` values need no address-based
   * global classifier.
   */
  size_t a_tagged_len = 0, b_tagged_len = 0;
  bool a_tagged = rt_str_info(a_ptr, &a_tagged_len);
  if (!a_tagged && !rt_addr_readable_safe((uintptr_t)a_ptr, 1))
    return 0;
  bool b_tagged = rt_str_info(b_ptr, &b_tagged_len);
  if (!b_tagged && !rt_addr_readable_safe((uintptr_t)b_ptr, 1))
    return 0;
  const char *a = (const char *)(uintptr_t)a_ptr;
  const char *b = (const char *)(uintptr_t)b_ptr;
  if (a_tagged && b_tagged) {
    if (a_tagged_len != b_tagged_len)
      return 0;
    if (a_tagged_len == 0)
      return 1;
    if (a[0] != b[0])
      return 0;
    return a_tagged_len == 1 || memcmp(a + 1, b + 1, a_tagged_len - 1) == 0;
  }
  if (a_tagged) {
    if (a_tagged_len == 0)
      return b[0] == '\0';
    if (b[0] == '\0' || a[0] != b[0])
      return 0;
    if (a_tagged_len == 1)
      return b[1] == '\0';
    return strlen(b + 1) == a_tagged_len - 1 &&
           memcmp(a + 1, b + 1, a_tagged_len - 1) == 0;
  }
  if (b_tagged) {
    if (b_tagged_len == 0)
      return a[0] == '\0';
    if (a[0] == '\0' || a[0] != b[0])
      return 0;
    if (b_tagged_len == 1)
      return a[1] == '\0';
    return strlen(a + 1) == b_tagged_len - 1 &&
           memcmp(a + 1, b + 1, b_tagged_len - 1) == 0;
  }
  if (a[0] != b[0])
    return 0;
  if (a[0] == '\0')
    return 1;
  return strcmp(a + 1, b + 1) == 0;
}int64_t rt_cstr_cmp(int64_t a_ptr, int64_t b_ptr) {
  const char *a = (const char *)(uintptr_t)a_ptr;
  const char *b = (const char *)(uintptr_t)b_ptr;
  if (!a || !b)
    return a == b ? 0 : (a ? 1 : -1);
  return strcmp(a, b);
}

int64_t rt_assert_cstr(int64_t condition, int64_t message_ptr) {
  if (condition) {
    if (getenv("NYTRIX_DEBUG_ASSERTS"))
      fprintf(stderr, "[ASSERT OK]\n");
    return 0;
  }
  const char *msg = NULL;
  char buf[256] = {0};
  if (message_ptr) {
    const char *sa = NULL;
    int la = 0;
    rt_val_to_str_info(message_ptr, buf, sizeof(buf), &sa, &la);
    if (sa && la > 0) {
      int n = la < (int)sizeof(buf) - 1 ? la : (int)sizeof(buf) - 1;
      memcpy(buf, sa, n);
      buf[n] = '\0';
      msg = buf;
    }
  }
  fprintf(stderr, "Nytrix assertion failed%s%s\n", (msg && *msg) ? ": " : "",
          msg ? msg : "");
  abort();
}

int64_t rt_str_concat(int64_t a, int64_t b) {
  char buf_a[128], buf_b[128];
  const char *sa, *sb;
  int la, lb;

  rt_val_to_str_info(a, buf_a, sizeof(buf_a), &sa, &la);
  rt_val_to_str_info(b, buf_b, sizeof(buf_b), &sb, &lb);

  if (!sa || !sb)
    return 0;

  if (la > (int)sizeof(buf_a) && sa == buf_a)
    la = sizeof(buf_a);
  if (lb > (int)sizeof(buf_b) && sb == buf_b)
    lb = sizeof(buf_b);

  if (la + lb <= RT_INTERN_MAX_LEN) {
    char small[RT_INTERN_MAX_LEN + 1];
    memcpy(small, sa, la);
    memcpy(small + la, sb, lb);
    small[la + lb] = '\0';
    return rt_alloc_concat_result(small, (size_t)(la + lb));
  }

  /*
   * RT_STR_OWNED_SLACK extra bytes mark a private concatenation result
   * (rt_free_long_str); every other string allocator stays below it.
   */
  int64_t res =
      rt_malloc((int64_t)((la + lb + 1 + RT_STR_OWNED_SLACK) << 1 | 1));
  if (!res)
    return 0;
  *(int64_t *)(uintptr_t)((char *)res - 8) = TAG_STR;
  *(int64_t *)(uintptr_t)((char *)res - 16) = (int64_t)(((la + lb) << 1) | 1);
  char *s = (char *)(uintptr_t)res;
  memcpy(s, sa, la);
  memcpy(s + la, sb, lb);
  s[la + lb] = '\0';
  return res;
}

int64_t rt_str_builder_new(int64_t cap_v) {
  int64_t cap_i = is_int(cap_v) ? (cap_v >> 1) : cap_v;
  if (cap_i < 64)
    cap_i = 64;
  rt_string_builder_t *b = (rt_string_builder_t *)calloc(1, sizeof(*b));
  if (!b)
    return 0;
  b->buf = (char *)malloc((size_t)cap_i + 1);
  if (!b->buf) {
    free(b);
    return 0;
  }
  /*
   * Builders are opaque raw pointers, not managed Ny objects.
   */
  b->cap = (size_t)cap_i;
  b->buf[0] = '\0';
  return (int64_t)(uintptr_t)b;
}

/*
 * Native lowering calls these through the raw two/one-argument ABI. The
 * public runtime definitions use the expanded dynamic ABI when reached from
 * the interpreter, so keep a narrow bridge for NYIR calls.
 */
int64_t rt_str_builder_append(int64_t builder, int64_t value);
int64_t rt_str_builder_to_str(int64_t builder);
int64_t rt_str_builder_free(int64_t builder);
static int rt_str_builder_reserve(rt_string_builder_t *b, size_t need) {
  if (!b || need == SIZE_MAX)
    return 0;
  if (need <= b->cap)
    return 1;
  size_t next;
  if (b->len == 0 && need >= 65536u) {
    next = need <= SIZE_MAX - 64u ? ((need + 63u) & ~(size_t)63u) : need;
  } else {
    next = b->cap ? b->cap : 64;
    while (next < need) {
      if (next > (SIZE_MAX - 1) / 2) {
        next = need;
        break;
      }
      next *= 2;
    }
  }
  char *nbuf = NULL;
#if !defined(_WIN32) && defined(MADV_HUGEPAGE)
  if (next >= ((size_t)2 << 20) && b->len <= 4096) {
    void *aligned = NULL;
    if (posix_memalign(&aligned, (size_t)2 << 20, next + 1) == 0 && aligned) {
      (void)madvise(aligned, next + 1, MADV_HUGEPAGE);
      nbuf = (char *)aligned;
      if (b->buf && b->len > 0)
        memcpy(nbuf, b->buf, b->len);
      nbuf[b->len] = '\0';
      free(b->buf);
    }
  }
#endif
  if (!nbuf)
    nbuf = (char *)realloc(b->buf, next + 1);
  if (!nbuf)
    return 0;
  b->buf = nbuf;
  b->cap = next;
  return 1;
}

int64_t rt_str_builder_append(int64_t builder_v, int64_t value) {
  if (!is_ptr(builder_v))
    return builder_v;
  rt_string_builder_t *b = (rt_string_builder_t *)(uintptr_t)builder_v;
  if (!b)
    return 0;
  char tmp[128];
  const char *s = NULL;
  int len = 0;
  rt_val_to_str_info(value, tmp, sizeof(tmp), &s, &len);
  if (!s || len <= 0)
    return builder_v;
  size_t slen = (size_t)len;
  size_t need = b->len + slen;
  if (!rt_str_builder_reserve(b, need))
    return builder_v;
  memcpy(b->buf + b->len, s, slen);
  b->len = need;
  b->buf[b->len] = '\0';
  return builder_v;
}

int64_t rt_str_builder_append_byte(int64_t builder_v, int64_t byte) {
  if (!is_ptr(builder_v))
    return builder_v;
  rt_string_builder_t *b = (rt_string_builder_t *)(uintptr_t)builder_v;
  if (!b || b->len == SIZE_MAX)
    return builder_v;
  size_t need = b->len + 1;
  if (!rt_str_builder_reserve(b, need))
    return builder_v;
  b->buf[b->len] = (char)((uint64_t)byte & 0xff);
  b->len = need;
  b->buf[b->len] = '\0';
  return builder_v;
}

int64_t rt_str_builder_to_str(int64_t builder_v) {
  if (!is_ptr(builder_v))
    return rt_alloc_string_len("", 0);
  rt_string_builder_t *b = (rt_string_builder_t *)(uintptr_t)builder_v;
  if (!b || !b->buf || b->len == 0)
    return rt_alloc_string_len("", 0);
  return rt_alloc_string_len(b->buf, b->len);
}

int64_t rt_str_builder_free(int64_t builder_v) {
  if (!is_ptr(builder_v))
    return 0;
  rt_string_builder_t *b = (rt_string_builder_t *)(uintptr_t)builder_v;
  if (!b)
    return 0;
  free(b->buf);
  free(b);
  return 0;
}

/*
 * Thread-local string interning.  The table owns only canonical pointers; the
 * strings retain their normal runtime lifetime.  It grows at 70% occupancy so
 * repeated long strings get the same pointer just like SSO strings, while
 * lookup remains bounded and equality can use the a == b fast path.
 */
typedef struct {
  uint64_t hash;
  int64_t ptr;
  size_t len;
} rt_intern_slot_t;

static _Thread_local rt_intern_slot_t *g_intern = NULL;
static _Thread_local size_t g_intern_cap = 0;
static _Thread_local size_t g_intern_count = 0;
static _Thread_local size_t g_intern_tombstones = 0;

/*
 * Deletion leaves a tombstone so later keys in the same probe cluster remain
 * reachable.
 */
#define RT_INTERN_TOMBSTONE ((int64_t)1)

static uint64_t rt_intern_fnv(const unsigned char *s, size_t n) {
  uint64_t h = UINT64_C(1469598103934665603);
  for (size_t i = 0; i < n; i++) {
    h ^= s[i];
    h *= UINT64_C(1099511628211);
  }
  return h ? h : 1;
}

static bool rt_str_intern_resize(size_t cap) {
  rt_intern_slot_t *next = calloc(cap, sizeof(*next));
  if (!next)
    return false;
  for (size_t i = 0; i < g_intern_cap; ++i) {
    if (g_intern[i].ptr <= RT_INTERN_TOMBSTONE)
      continue;
    size_t at = (size_t)g_intern[i].hash & (cap - 1);
    while (next[at].ptr)
      at = (at + 1) & (cap - 1);
    next[at] = g_intern[i];
  }
  free(g_intern);
  g_intern = next;
  g_intern_cap = cap;
  g_intern_tombstones = 0;
  return true;
}

int64_t rt_str_intern_lookup(const char *s, size_t len) {
  if (!s || !g_intern_cap)
    return 0;
  uint64_t h = rt_intern_fnv((const unsigned char *)s, len);
  size_t idx = (size_t)h & (g_intern_cap - 1);
  for (size_t i = 0; i < g_intern_cap; ++i) {
    rt_intern_slot_t *slot = &g_intern[idx];
    if (!slot->ptr)
      return 0;
    if (slot->ptr == RT_INTERN_TOMBSTONE) {
      idx = (idx + 1) & (g_intern_cap - 1);
      continue;
    }
    if (slot->hash == h && slot->len == len &&
        memcmp((const char *)(uintptr_t)slot->ptr, s, len) == 0)
      return rt_fc_weak(slot->ptr);
    idx = (idx + 1) & (g_intern_cap - 1);
  }
  return 0;
}

void rt_str_intern_insert(const char *s, size_t len, int64_t str) {
  if (!s || !str)
    return;
  if (!g_intern_cap && !rt_str_intern_resize(256))
    return;
  if ((g_intern_count + g_intern_tombstones + 1) * 10 >= g_intern_cap * 7) {
    size_t cap = g_intern_cap;
    if ((g_intern_count + 1) * 10 >= g_intern_cap * 7) {
      if (g_intern_cap > SIZE_MAX / 2)
        return;
      cap *= 2;
    }
    if (!rt_str_intern_resize(cap))
      return;
  }
  uint64_t h = rt_intern_fnv((const unsigned char *)s, len);
  size_t idx = (size_t)h & (g_intern_cap - 1);
  size_t tombstone = SIZE_MAX;
  for (size_t probes = 0; probes < g_intern_cap; ++probes) {
    if (!g_intern[idx].ptr)
      break;
    if (g_intern[idx].ptr == RT_INTERN_TOMBSTONE) {
      if (tombstone == SIZE_MAX)
        tombstone = idx;
    } else if (g_intern[idx].hash == h && g_intern[idx].len == len &&
               memcmp((const char *)(uintptr_t)g_intern[idx].ptr, s, len) ==
                   0) {
      return;
    }
    idx = (idx + 1) & (g_intern_cap - 1);
  }
  if (tombstone != SIZE_MAX) {
    idx = tombstone;
    --g_intern_tombstones;
  }
  g_intern[idx] = (rt_intern_slot_t){.hash = h, .ptr = str, .len = len};
  ++g_intern_count;
}

/*
 * Pointer-keyed cache of the 31-bit FNV hash rt_str_hash returns.  Only SSO
 * strings (len <= RT_SSO_MAX) are cached: they are never freed or reused until
 * thread cleanup, so a stale entry can never alias a different live string.
 */
#define RT_STR_HASH_CACHE_BITS 16
#define RT_STR_HASH_CACHE (1u << RT_STR_HASH_CACHE_BITS)

typedef struct {
  int64_t ptr;
  uint64_t hash;
} rt_str_hash_cache_t;

/*
 * The table is 1 MiB per thread.  As a static TLS array the loader zero-filled
 * it for the main thread on every start (~256 page faults, most of a trivial
 * program's runtime); map it on the first cacheable hash instead, so untouched
 * pages are never faulted in.  rt_str_intern_clear releases it.
 */
#define RT_STR_HASH_CACHE_BYTES (RT_STR_HASH_CACHE * sizeof(rt_str_hash_cache_t))
static _Thread_local rt_str_hash_cache_t *g_str_hash_cache;

static rt_str_hash_cache_t *rt_str_hash_cache_table(void) {
  if (__builtin_expect(g_str_hash_cache != NULL, 1))
    return g_str_hash_cache;
#ifndef _WIN32
  void *table = mmap(NULL, RT_STR_HASH_CACHE_BYTES, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (table == MAP_FAILED)
    return NULL;
#else
  void *table = calloc(RT_STR_HASH_CACHE, sizeof(rt_str_hash_cache_t));
  if (!table)
    return NULL;
#endif
  g_str_hash_cache = (rt_str_hash_cache_t *)table;
  return g_str_hash_cache;
}

static void rt_str_hash_cache_release(void) {
  rt_str_hash_cache_t *table = g_str_hash_cache;
  g_str_hash_cache = NULL;
  if (!table)
    return;
#ifndef _WIN32
  munmap(table, RT_STR_HASH_CACHE_BYTES);
#else
  free(table);
#endif
}

/*
 * Called before storage is released to evict hash-cache and intern-table
 * entries for it. Otherwise a recycled address can alias a stale entry.
 */
void rt_str_forget_pointer(int64_t v);

/*
 * The intern table of the calling thread: an index of strings by content,
 * not a reference to them (rt_free removes a freed string's entry).
 */
void rt_fc_intern_table(uintptr_t *start, uintptr_t *end) {
  *start = (uintptr_t)g_intern;
  *end = *start + g_intern_cap * sizeof(*g_intern);
}

void rt_fc_str_hash_cache(uintptr_t *start, uintptr_t *end) {
  *start = (uintptr_t)g_str_hash_cache;
  *end = g_str_hash_cache ? *start + RT_STR_HASH_CACHE_BYTES : *start;
}

_Atomic uint64_t g_rt_str_forget_gen = 1;
_Atomic uint64_t g_rt_literal_str_bits[1024];

void rt_str_intern_clear(void) {
  atomic_fetch_add_explicit(&g_rt_str_forget_gen, 1, memory_order_release);
  free(g_intern);
  g_intern = NULL;
  g_intern_cap = 0;
  g_intern_count = 0;
  g_intern_tombstones = 0;
  rt_str_hash_cache_release();
}

/*
 * The decimal-string cache indexes strings by value; like the intern table
 * it is told when one of them goes away.
 */
static void rt_int_str_cache_forget(int64_t v) {
  const unsigned char *text = (const unsigned char *)(uintptr_t)v;
  int64_t value = 0;
  size_t n = 0;
  for (; n < 6 && text[n]; ++n) {
    if (text[n] < '0' || text[n] > '9')
      return;
    value = value * 10 + (text[n] - '0');
  }
  if (n == 0 || n == 6 || value >= NY_INT_STR_CACHE_SIZE)
    return;
  if (s_cached_int_strs[value] == v)
    s_cached_int_strs[value] = 0;
}

void rt_fc_int_str_cache(uintptr_t *start, uintptr_t *end) {
  *start = (uintptr_t)s_cached_int_strs;
  *end = *start + sizeof(s_cached_int_strs);
}

/*
 * Set by rt_free_long_str around its rt_free: the string carries the
 * concatenation mark, so it was never interned.
 */
_Thread_local bool rt_str_forget_not_interned;

void rt_str_forget_pointer(int64_t v) {
  uint64_t idx = ((uint64_t)(uintptr_t)v >> 4) & (RT_STR_HASH_CACHE - 1);
  if (g_str_hash_cache && g_str_hash_cache[idx].ptr == v)
    g_str_hash_cache[idx].ptr = 0;

  /*
   * A string is removed before its storage is released (heap strings by
   * rt_free, small strings by the heap collector); keep a tombstone to
   * preserve the probe chain.
   */
  if (!is_v_str(v) || (!is_heap_ptr(v) && !rt_is_sso_string(v)))
    return;
  rt_int_str_cache_forget(v);
  if (!g_intern_cap || rt_str_forget_not_interned)
    return;
  size_t len = rt_tagged_str_len(v);
  /*
   * Only strings up to RT_INTERN_MAX_LEN are ever interned. Hashing a
   * freed multi-megabyte buffer (a decoded image) cost a full pass over it
   * on every free.
   */
  if (len > RT_INTERN_MAX_LEN)
    return;
  uint64_t hash = rt_intern_fnv((const unsigned char *)(uintptr_t)v, len);
  size_t at = (size_t)hash & (g_intern_cap - 1);
  for (size_t probes = 0; probes < g_intern_cap; ++probes) {
    rt_intern_slot_t *slot = &g_intern[at];
    if (!slot->ptr)
      return;
    if (slot->ptr == v) {
      slot->ptr = RT_INTERN_TOMBSTONE;
      --g_intern_count;
      ++g_intern_tombstones;
      /*
       * Literal caches (rt_cstr_to_str) hold interned results only; they
       * stop trusting their entries once one of theirs leaves an intern
       * table. (They keep what they hold reachable, so that is rare.)
       */
      unsigned bit = rt_literal_str_bit(v);
      if (atomic_load_explicit(&g_rt_literal_str_bits[bit >> 6],
                               memory_order_acquire) &
          (UINT64_C(1) << (bit & 63)))
        atomic_fetch_add_explicit(&g_rt_str_forget_gen, 1,
                                  memory_order_release);
      return;
    }
    at = (at + 1) & (g_intern_cap - 1);
  }
}

int64_t rt_str_hash(int64_t v) {
  if (!is_v_str(v))
    return rt_tag_v(0);
  /*
   * Only the SSO arena has a lifetime tied to cache cleanup. JIT constants
   * can be unmapped and replaced at the same address between comptime runs.
   */
  int64_t magic = 0;
  bool cacheable = rt_try_read_i64((uintptr_t)v - 32, &magic) &&
                   (uint64_t)magic == NY_SSO_STRING_MAGIC;
  uint64_t idx = ((uint64_t)(uintptr_t)v >> 4) & (RT_STR_HASH_CACHE - 1);
  rt_str_hash_cache_t *cache = cacheable ? rt_str_hash_cache_table() : NULL;
  if (cache && cache[idx].ptr == v)
    return rt_tag_v((int64_t)cache[idx].hash);
  size_t n = rt_tagged_str_len(v);
  const unsigned char *s = (const unsigned char *)(uintptr_t)v;
  uint64_t h = 2166136261u;
  for (size_t i = 0; i < n; i++)
    h = ((h ^ (uint64_t)s[i]) * 16777619u) & 2147483647u;
  if (cache) {
    cache[idx].ptr = v;
    cache[idx].hash = h;
  }
  return rt_tag_v((int64_t)h);
}

int64_t rt_str_eq(int64_t a, int64_t b) {
  if (a == b)
    return NY_IMM_TRUE;
  if (!is_v_str(a) || !is_v_str(b))
    return NY_IMM_FALSE;
  size_t n = rt_tagged_str_len(a);
  if (n != rt_tagged_str_len(b))
    return NY_IMM_FALSE;
  return memcmp((const void *)(uintptr_t)a, (const void *)(uintptr_t)b, n) == 0
             ? NY_IMM_TRUE
             : NY_IMM_FALSE;
}

static struct {
  uint64_t len_tag;
  uint64_t type_tag;
  char s[8];
} _str_nil = {((3ULL << 1) | 1), TAG_STR_CONST, "nil"},
  _str_true = {((4ULL << 1) | 1), TAG_STR_CONST, "true"},
  _str_false = {((5ULL << 1) | 1), TAG_STR_CONST, "false"};

int64_t rt_to_str(int64_t v) {
  if (is_v_str(v))
    return v;
  /*
   * Integer conversion is a common print/interpolation path.  Test the
   * tagged-integer representation before the other immediate values so an
   * integer does not pay three predictable but unnecessary tag branches.
   */
  if (is_int(v)) {
    int64_t val = (int64_t)(v >> 1);
    if (val >= 0 && val < NY_INT_STR_CACHE_SIZE) {
      int64_t cached = s_cached_int_strs[val];
      if (cached)
        return rt_fc_weak(cached);
      char ibuf[32];
      int ilen = snprintf(ibuf, sizeof(ibuf), "%lld", (long long)val);
      int64_t s = rt_alloc_string_len(ibuf, ilen);
      s_cached_int_strs[val] = s;
      return s;
    }
    /*
     * Integer conversion is a hot path for dictionary keys and interpolation.
     * Avoid routing a single scalar through libc's general printf formatter.
     * Build backwards so negative values, including INT64_MIN, need no
     * signed absolute-value operation.
     */
    char ibuf[21];
    char *end = ibuf + sizeof(ibuf);
    char *p = end;
    uint64_t magnitude = val < 0 ? 0u - (uint64_t)val : (uint64_t)val;
    do {
      *--p = (char)('0' + magnitude % 10u);
      magnitude /= 10u;
    } while (magnitude != 0);
    if (val < 0)
      *--p = '-';
    size_t len = (size_t)(end - p);
    int64_t s = rt_alloc_string_len(p, len);
    if (val >= 0 && val < NY_INT_STR_CACHE_SIZE)
      s_cached_int_strs[val] = s;
    return s;
  }
  if (rt_is_nil_imm(v))
    return (int64_t)(uintptr_t)_str_nil.s;

  if (rt_is_true_imm(v))
    return (int64_t)(uintptr_t)_str_true.s;
  if (rt_is_false_imm(v))
    return (int64_t)(uintptr_t)_str_false.s;
  char buf[128];
  const char *s;
  int len;
  rt_val_to_str_info(v, buf, sizeof(buf), &s, &len);
  if (len > (int)sizeof(buf) && s == buf)
    len = sizeof(buf);
  return rt_alloc_string_len(s, len);
}
