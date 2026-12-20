/*
 * File purpose: Regression fixture for complex long double return in the complex test group.
 */
long double _Complex host_value(void);
void call_host_value(void) { host_value(); }
