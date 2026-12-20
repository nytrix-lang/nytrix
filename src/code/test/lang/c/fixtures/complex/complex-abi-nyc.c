/*
 * File purpose: Regression fixture for complex abi nyc in the complex test group.
 */
double _Complex host_transform(double _Complex);
double _Complex nyc_echo(double _Complex z) { return z; }
float _Complex nyc_fecho(float _Complex z) { return z; }
double _Complex nyc_sum(float _Complex a, double _Complex b) { return a + b; }
double _Complex nyc_bridge(double _Complex z) { return host_transform(z); }
