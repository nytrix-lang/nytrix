/*
 * File purpose: Regression fixture for complex abi host in the complex test group.
 */
#include <complex.h>
#include <stdio.h>
double _Complex nyc_echo(double _Complex);
float _Complex nyc_fecho(float _Complex);
double _Complex nyc_sum(float _Complex, double _Complex);
double _Complex nyc_bridge(double _Complex);
double _Complex host_transform(double _Complex z) { return z * (1.0 + 2.0i); }
int main(void) {
  double _Complex a = nyc_echo(1.25 + 2.5i);
  float _Complex b = nyc_fecho(0.5f - 1.5fi);
  double _Complex c = nyc_sum(0.5f - 1.5fi, 2.0 + 4.0i);
  double _Complex d = nyc_bridge(1.0 + 2.0i);
  printf("%.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f\n",
         creal(a), cimag(a), crealf(b), cimagf(b), creal(c), cimag(c),
         creal(d), cimag(d));
  return 0;
}
