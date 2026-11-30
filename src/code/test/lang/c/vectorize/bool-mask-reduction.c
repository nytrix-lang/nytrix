/*
 * Counting reductions over comparison results, including logical combinations
 * of several comparisons, boundary operands, fixed and variable trip counts and
 * both signed and unsigned accumulators. The reference loops carry a compiler
 * barrier.
 */
#include <stdint.h>
#include <stdlib.h>

#define BARRIER() __asm__ __volatile__("" ::: "memory")
#define LOOPS(NAME, ACC_T, EXPR)                                              \
  static ACC_T NAME##_fast(const int64_t *a, const int64_t *b, int n) {       \
    ACC_T c = 0;                                                              \
    for (int i = 0; i < n; i++)                                               \
      c += (EXPR);                                                            \
    return c;                                                                 \
  }                                                                           \
  static ACC_T NAME##_ref(const int64_t *a, const int64_t *b, int n) {        \
    ACC_T c = 0;                                                              \
    for (int i = 0; i < n; i++) {                                             \
      BARRIER();                                                              \
      c += (EXPR);                                                            \
    }                                                                         \
    return c;                                                                 \
  }

LOOPS(lt, int64_t, a[i] < b[i])
LOOPS(ge, int64_t, a[i] >= b[i])
LOOPS(and_, int64_t, (a[i] < b[i]) & (b[i] < 100))
LOOPS(or_, int64_t, (a[i] < b[i]) | (a[i] > 1000))
LOOPS(xor_, int64_t, (a[i] < b[i]) ^ (a[i] < 50))
LOOPS(three, int64_t, (a[i] < 0) & (b[i] > -5) & (a[i] != b[i]))
LOOPS(mixed, int64_t, 3 * (a[i] < b[i]) + (a[i] == b[i]))
LOOPS(ucount, uint64_t, a[i] < b[i])
LOOPS(sub_, int64_t, -(a[i] < b[i]))
/*
 * narrow and unsigned accumulators wrap at their own width
 */
LOOPS(i32, int, 3 * (a[i] < b[i]) - (a[i] > 7))
LOOPS(u32, unsigned, (a[i] < b[i]) * 4000000000u)
LOOPS(i16, short, 700 * (a[i] < b[i]) + (a[i] >= b[i]))
LOOPS(u8, unsigned char, 5 * ((a[i] < b[i]) & (b[i] > 0)))

int main(void) {
  static const int sizes[] = {0, 1, 3, 4, 5, 8, 9, 31, 100, 203};
  static const int64_t edge[] = {INT64_MIN, INT64_MIN + 1, -5, -1, 0, 1,
                                 49,        50,            99, 100, 1001,
                                 INT64_MAX - 1, INT64_MAX};
  for (unsigned s = 0; s < sizeof sizes / sizeof *sizes; s++) {
    int n = sizes[s];
    int64_t *a = calloc((size_t)n + 1, 8), *b = calloc((size_t)n + 1, 8);
    if (!a || !b)
      return 90;
    for (int round = 0; round < 3; round++) {
      for (int i = 0; i < n; i++) {
        if (round == 0) {
          a[i] = (i * 37) % 120 - 20;
          b[i] = (i * 53) % 130 - 25;
        } else if (round == 1) {
          a[i] = edge[(unsigned)(i * 5 + 1) % (sizeof edge / sizeof *edge)];
          b[i] = edge[(unsigned)(i * 3 + 2) % (sizeof edge / sizeof *edge)];
        } else {
          a[i] = b[i] = edge[(unsigned)i % (sizeof edge / sizeof *edge)];
        }
      }
      if (lt_fast(a, b, n) != lt_ref(a, b, n))
        return 1;
      if (ge_fast(a, b, n) != ge_ref(a, b, n))
        return 2;
      if (and__fast(a, b, n) != and__ref(a, b, n))
        return 3;
      if (or__fast(a, b, n) != or__ref(a, b, n))
        return 4;
      if (xor__fast(a, b, n) != xor__ref(a, b, n))
        return 5;
      if (three_fast(a, b, n) != three_ref(a, b, n))
        return 6;
      if (mixed_fast(a, b, n) != mixed_ref(a, b, n))
        return 7;
      if (ucount_fast(a, b, n) != ucount_ref(a, b, n))
        return 8;
      if (sub__fast(a, b, n) != sub__ref(a, b, n))
        return 9;
      if (i32_fast(a, b, n) != i32_ref(a, b, n))
        return 10;
      if (u32_fast(a, b, n) != u32_ref(a, b, n))
        return 11;
      if (i16_fast(a, b, n) != i16_ref(a, b, n))
        return 12;
      if (u8_fast(a, b, n) != u8_ref(a, b, n))
        return 13;
    }
    free(a);
    free(b);
  }
  return 0;
}
