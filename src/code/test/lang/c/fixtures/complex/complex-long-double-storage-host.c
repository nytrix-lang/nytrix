/*
 * File purpose: Regression fixture for complex long double storage host in the complex test group.
 */
unsigned long complex_storage_size(const long double _Complex *src);
void complex_storage_copy(long double _Complex *dst,
                          const long double _Complex *src);

int main(void) {
  long double _Complex src[2] = {0}, dst[2] = {0};
  __real__ src[1] = 0x1.0000000000000002p0L;
  __imag__ src[1] = -0x1.8p1000L;
  __real__ dst[1] = 123;
  __imag__ dst[1] = -456;
  complex_storage_copy(dst, src);
  return complex_storage_size(src) != sizeof(src[0]) ||
         __real__ dst[0] != __real__ src[1] ||
         __imag__ dst[0] != __imag__ src[1] ||
         __real__ dst[1] != 123 || __imag__ dst[1] != -456;
}
