/*
 * File purpose: Regression fixture for asm unsupported dropped in the assembly test group.
 */
unsigned long g(unsigned long r, unsigned long y) {
  unsigned long q;
  __asm__("bswapq %0 ; sarq $3, %0" : "=r"(q) : "0"(r));
  return q + y;
}
