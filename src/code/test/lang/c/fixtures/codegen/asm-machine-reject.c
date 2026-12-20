/*
 * File purpose: Regression fixture for asm machine reject in the codegen test group.
 */
int leaf(int x) { return x + 1; }
int caller(int x) { return leaf(x) * 2; }
unsigned udiv(unsigned a, unsigned b) { return a / b; }
unsigned ushr(unsigned a) { return a >> 3; }
int narrow(short a) { return a + 1; }
int main(void) {
  return caller(3) == 8 && udiv(9, 2) == 4 && ushr(16) == 2 &&
                 narrow(-2) == -1
             ? 0
             : 1;
}
