/*
 * File purpose: Regression fixture for complex locals in the complex test group.
 */
#include <complex.h>
#include <stdio.h>
struct S { double _Complex z; };
static double _Complex cadd(double _Complex a, double _Complex b) {
  return a + b;
}
static float _Complex fcadd(float _Complex a, float _Complex b) {
  return a + b;
}
static void complex_copy(double _Complex *d, double _Complex *s) { *d = *s; }
int main(void) {
  double _Complex x, y;
  __real__ x = 1.5;
  __imag__ x = 2.5;
  y = x;
  printf("%zu %zu %g %g %g %g\n", sizeof x, sizeof y, __real__ y, __imag__ y,
         __real__ x, __imag__ x);
  __real__ y += 0.25;
  printf("%g %g\n", __real__ y, __imag__ y);
  float _Complex a, b;
  __real__ a = 0.5f;
  __imag__ a = -1.5f;
  b = a;
  printf("%g %g\n", __real__ b, __imag__ b);
  struct S s, t;
  __real__ s.z = 1.25;
  __imag__ s.z = -2.5;
  t.z = s.z;
  printf("%g %g\n", __real__ t.z, __imag__ t.z);
  double _Complex u, v;
  __real__ u = 3.5;
  __imag__ u = -4.5;
  complex_copy(&v, &u);
  printf("%g %g\n", __real__ v, __imag__ v);
  double _Complex p, q, r;
  __real__ p = 1.5;
  __imag__ p = 2.5;
  __real__ q = 0.5;
  __imag__ q = -4.0;
  r = p + q;
  printf("%g %g\n", __real__ r, __imag__ r);
  r = p - q;
  printf("%g %g\n", __real__ r, __imag__ r);
  float _Complex fp, fq, fr;
  __real__ fp = 1.5f;
  __imag__ fp = 2.5f;
  __real__ fq = 0.5f;
  __imag__ fq = -4.0f;
  fr = fp + fq;
  printf("%g %g\n", __real__ fr, __imag__ fr);
  r = p * q;
  printf("%g %g\n", __real__ r, __imag__ r);
  r = p / q;
  printf("%g %g\n", __real__ r, __imag__ r);
  r = cadd(p, q);
  printf("%g %g\n", __real__ r, __imag__ r);
  fr = fcadd(fp, fq);
  printf("%g %g\n", __real__ fr, __imag__ fr);
  fr = fp * fq;
  printf("%g %g\n", __real__ fr, __imag__ fr);
  fr = fp / fq;
  printf("%g %g\n", __real__ fr, __imag__ fr);
  double _Complex lit;
  lit = 2.0i;
  printf("%g %g\n", __real__ lit, __imag__ lit);
  lit = 2.0;
  printf("%g %g\n", __real__ lit, __imag__ lit);
  lit = 3;
  printf("%g %g\n", __real__ lit, __imag__ lit);
  float _Complex flit;
  flit = 1.5fi;
  printf("%g %g\n", __real__ flit, __imag__ flit);
  double _Complex dfromf;
  dfromf = 1.0iF;
  printf("%g %g\n", __real__ dfromf, __imag__ dfromf);
  float _Complex ffromd;
  ffromd = 2.0i;
  printf("%g %g\n", __real__ ffromd, __imag__ ffromd);
  double _Complex initd = 2.0i;
  printf("%g %g\n", __real__ initd, __imag__ initd);
  float _Complex initf = 1.5fi;
  printf("%g %g\n", __real__ initf, __imag__ initf);
  double _Complex initv = 4.0;
  printf("%g %g\n", __real__ initv, __imag__ initv);
  double _Complex initcross = 3.0iF;
  printf("%g %g\n", __real__ initcross, __imag__ initcross);
  double _Complex mixc = 2.0 * I;
  printf("%g %g\n", __real__ mixc, __imag__ mixc);
  double _Complex sqc = I * I;
  printf("%g %g\n", __real__ sqc, __imag__ sqc);
  double _Complex negc = -(2.0 + 3.0i);
  printf("%g %g\n", __real__ negc, __imag__ negc);
  printf("%d %d\n", mixc == mixc, mixc != sqc);
  return 0;
}
