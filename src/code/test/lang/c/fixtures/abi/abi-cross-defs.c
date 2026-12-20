/*
 * File purpose: Regression fixture for abi cross defs in the abi test group.
 */
struct II { const char *p; unsigned long n; };
struct MI { long i; double d; };
struct IM { double d; long i; };
struct MM { double a, b; };
struct BIG { long a, b, c; double d; };
struct II f_ii(struct II v) { v.p += 1; v.n *= 3; return v; }
struct MI f_mi(struct MI v) { v.i += 1; v.d *= 2; return v; }
struct IM f_im(struct IM v) { v.d *= 2; v.i -= 1; return v; }
struct MM f_mm(struct MM v) { v.a += v.b; v.b -= 1; return v; }
struct BIG f_big(struct BIG v) { v.a += 1; v.d += 2; return v; }
double f_split(long a, long b, long c, long d, long e, long f, long g,
               struct MM v, long h) {
  return a + b + c + d + e + f + g + h + 2*v.a + 3*v.b;
}
