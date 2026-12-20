/*
 * File purpose: Regression fixture for abi cross main in the abi test group.
 */
#include <stdio.h>
struct II { const char *p; unsigned long n; };
struct MI { long i; double d; };
struct IM { double d; long i; };
struct MM { double a, b; };
struct BIG { long a, b, c; double d; };
struct II f_ii(struct II v);
struct MI f_mi(struct MI v);
struct IM f_im(struct IM v);
struct MM f_mm(struct MM v);
struct BIG f_big(struct BIG v);
double f_split(long, long, long, long, long, long, long, struct MM, long);
int main(void) {
  struct II z = f_ii((struct II){"abc", 257});
  struct MI a = f_mi((struct MI){3, 1.5});
  struct IM m = f_im((struct IM){2.25, 9});
  struct MM b = f_mm((struct MM){2.5, 4.0});
  struct BIG c = f_big((struct BIG){1, 2, 3, 4.5});
  printf("%s %lu | %ld %g | %g %ld | %g %g | %ld %ld %ld %g\n",
         z.p, z.n, a.i, a.d, m.d, m.i, b.a, b.b, c.a, c.b, c.c, c.d);
  printf("%g\n", f_split(1, 2, 3, 4, 5, 6, 7, (struct MM){2.5, 4.0}, 8));
  return 0;
}
