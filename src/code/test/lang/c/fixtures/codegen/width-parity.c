/*
 * File purpose: Regression fixture for width parity in the codegen test group.
 */
#include <stdio.h>
__attribute__((section("mydata"))) int sec_g = 5;
__attribute__((section(".mytext"))) int secf(void) { return sec_g; }
int pointer_before(const void *a, const void *b) { return a < b; }
int unsigned_before(unsigned a, unsigned b) { return a < b; }
int bool_local(unsigned flags, double from_float) {
  _Bool selected = flags & 16u;
  int pools[] = {7, 9};
  int pool = pools[selected];
  selected = flags & 256u;
  int assigned = selected;
  selected += 2;
  _Bool converted = from_float;
  return pool * 1000 + assigned * 100 + selected * 10 + converted;
}
struct stack_arg { unsigned long a, b, c; };
__attribute__((noinline))
unsigned long stack_args(unsigned long a, unsigned long b, unsigned long c,
                         unsigned long d, unsigned long e, unsigned long f,
                         struct stack_arg x, unsigned long middle,
                         struct stack_arg y) {
  return a + b + c + d + e + f + middle + x.a + 3*x.b + 5*x.c +
         7*y.a + 11*y.b + 13*y.c;
}
int main(void) {
  unsigned a = 0xffffffffu, q, r;
  unsigned short s = 65535; short ss = -32768; unsigned char uc = 250;
  unsigned long long u64 = 0xffffffffffffffffULL;
  unsigned short s2 = (unsigned short)(s + 1), prod = (unsigned short)(s * 3u);
  q = a / 3u; r = a % 3u;
  printf("%u %u %u %d %u %d\n", q, r, a >> 31, (int)ss, (unsigned)s2, (int)uc);
  printf("%llu %llu %u %u %d\n", u64 / 10u, u64 % 10u,
         (unsigned)(s / 7u), (unsigned)prod, (int)(s2 < 2));
  printf("%d %u %d\n", secf(), (unsigned)(uc + 10u) & 0xffu, (int)(ss >> 3));
  const void *upper = (const void *)0xffff800000000002ULL;
  const void *lower = (const void *)254UL;
  printf("%d %d\n", pointer_before(upper, lower), pointer_before(lower, upper));
  printf("%d %d\n", unsigned_before(0x80000000u, 1),
         unsigned_before(1, 0xffffffffu));
  printf("%d %d\n", bool_local(272u, 0.25), bool_local(0u, -0.0));
  struct stack_arg x = {11, 12, 13}, y = {21, 22, 23};
  printf("%lu\n", stack_args(1, 2, 3, 4, 5, 6, x, 101, y));
  return 0;
}
