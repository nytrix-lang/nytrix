/*
 * File purpose: Regression fixture for complex components in the complex test group.
 */
#include <stdio.h>
struct S { double _Complex z; };
void store(double _Complex *p, double re, double im) {
  __real__ *p = re;
  __imag__ *p = im;
}
double load_real(double _Complex *p) { return __real__ *p; }
double load_imag(double _Complex *p) { return __imag__ *p; }
void fstore(float _Complex *p, float re, float im) {
  __real__ *p = re;
  __imag__ *p = im;
}
float fload_real(float _Complex *p) { return __real__ *p; }
float fload_imag(float _Complex *p) { return __imag__ *p; }
int main(void) {
  double _Complex z;
  float _Complex w;
  store(&z, 1.25, -2.5);
  fstore(&w, 0.5f, -1.5f);
  printf("%g %g\n", load_real(&z), load_imag(&z));
  printf("%g %g\n", fload_real(&w), fload_imag(&w));
  struct S s;
  struct S *sp = &s;
  __real__ sp->z = 1.25;
  __imag__ sp->z = -2.5;
  __real__ s.z += 0.25;
  printf("%g %g\n", __real__ s.z, __imag__ s.z);
  struct S t;
  t.z = s.z;
  printf("%g %g\n", __real__ t.z, __imag__ t.z);
  return 0;
}
