/*
 * File purpose: Regression fixture for complex layout in the complex test group.
 */
#include <stdio.h>
struct S { double _Complex z; };
struct F { float _Complex z; };
struct M { char c; double _Complex z; };
struct L { long double _Complex z; };
int main(void) {
  printf("%zu %zu %zu %zu %zu %zu %zu %zu %zu %zu\n",
         sizeof(double _Complex), sizeof(float _Complex),
         _Alignof(double _Complex), _Alignof(float _Complex),
         sizeof(struct S), sizeof(struct F), sizeof(struct M),
         sizeof(long double _Complex), _Alignof(long double _Complex),
         sizeof(struct L));
  double _Complex g;
  __real__ g = 1.5;
  __imag__ g = -2.5;
  printf("%g %g\n", __real__ g, __imag__ g);
  return 0;
}
