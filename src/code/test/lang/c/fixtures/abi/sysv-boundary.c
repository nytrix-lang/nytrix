/*
 * File purpose: Regression fixture for sysv boundary in the abi test group.
 */
#include <stdarg.h>
#include <stdio.h>
struct MI { long i; double d; };
struct MM { double a, b; };
struct II { long a, b; };
struct BIG { long a, b, c; double d; };
struct MI f_mi(struct MI v) { v.i += 1; v.d *= 2; return v; }
struct MM f_mm(struct MM v) { v.a += v.b; v.b -= 1; return v; }
struct II f_ii(struct II v) { v.a += v.b; v.b *= 3; return v; }
struct BIG f_big(struct BIG v) { v.a += 1; v.d += 2; return v; }
double spill(int a, int b, int c, int d, int e, struct MI m, struct MM n,
             struct II o, long p) {
  return a + b + c + d + e + m.i + m.d + n.a + n.b + o.a + o.b + p;
}
double stacked(int a, int b, int c, int d, int e, int f, int g,
               struct II h, struct MM i, struct MI j) {
  return a + b + c + d + e + f + g + h.a + h.b + i.a + i.b + j.i + j.d;
}
double va_after(struct MI fixed, int n, ...) {
  va_list ap; va_start(ap, n);
  double s = fixed.i + fixed.d;
  for (int k = 0; k < n; ++k) s += va_arg(ap, double);
  va_end(ap); return s;
}
double va_scalars(int a, double b, int c, double d, int n, ...) {
  va_list ap; va_start(ap, n);
  double s = a + b + c + d;
  for (int k = 0; k < n; ++k) { s += va_arg(ap, int); s += va_arg(ap, double); }
  va_end(ap); return s;
}
int main(void) {
  struct MI mi = f_mi((struct MI){3, 1.5});
  struct MM mm = f_mm((struct MM){2.5, 4.0});
  struct II ii = f_ii((struct II){7, 5});
  struct BIG bg = f_big((struct BIG){1, 2, 3, 4.5});
  printf("%ld %g\n", mi.i, mi.d);
  printf("%g %g\n", mm.a, mm.b);
  printf("%ld %ld\n", ii.a, ii.b);
  printf("%ld %ld %ld %g\n", bg.a, bg.b, bg.c, bg.d);
  printf("%g\n", spill(1,2,3,4,5,(struct MI){6,0.5},(struct MM){1.5,2.5},(struct II){8,9},10));
  printf("%g\n", stacked(1,2,3,4,5,6,7,(struct II){8,9},(struct MM){1.5,2.5},(struct MI){6,0.5}));
  printf("%g\n", va_after((struct MI){4,0.25}, 2, 1.5, 2.5));
  printf("%g\n", va_scalars(1,2.5,3,4.5,2, 5,6.5,7,8.5));
  return 0;
}
