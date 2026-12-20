/*
 * File purpose: Regression fixture for complex long double storage in the complex test group.
 */
unsigned long complex_storage_size(const long double _Complex *src) {
  return sizeof(*src);
}

void complex_storage_copy(long double _Complex *dst,
                          const long double _Complex *src) {
  *dst = *(src + 1);
}
