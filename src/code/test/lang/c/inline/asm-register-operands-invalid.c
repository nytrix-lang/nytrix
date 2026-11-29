/*
 * NYC intentionally does not model the SIMD register-class constraint.
 */
int main(void) {
  unsigned long value = 1;
  unsigned long result;
  __asm__("movq %1,%0" : "=x"(result) : "r"(value));
  return (int)result;
}
