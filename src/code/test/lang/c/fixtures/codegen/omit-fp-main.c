/*
 * File purpose: Regression fixture for omit fp main in the codegen test group.
 */
#include <stdio.h>
int callee(int x) { return x + 1; }
int calls(int); int loop(int); int array(int); int leaf(void); int vol(void);
static int opens_frame(const void *fn) {
  return ((const unsigned char *)fn)[0] == 0x55;
}
int main(void) {
  printf("%d %d %d %d %d %d\n", opens_frame((const void *)calls),
         opens_frame((const void *)loop), opens_frame((const void *)array),
         opens_frame((const void *)leaf), opens_frame((const void *)vol),
         calls(1) + loop(3) + array(2) + leaf() + vol());
  return 0;
}
