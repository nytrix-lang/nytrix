/*
 * File purpose: Regression fixture for asm hardening in the codegen test group.
 */
#include <stdio.h>
int (*volatile fp)(int) = 0;
int inc(int x) { return x + 1; }
int call_through(int x) { return fp ? fp(x) : x; }
int guarded(const char *s) { char b[8]; b[0] = s[0]; b[1] = 0; return b[0]; }
int main(void) {
  fp = inc;
  printf("%d %d\n", call_through(1), guarded("A"));
  return 0;
}
