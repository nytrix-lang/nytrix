/*
 * File purpose: Regression fixture for complex long double in the complex test group.
 */
long double _Complex z;
long double real_part(void) { return __real__ z; }
