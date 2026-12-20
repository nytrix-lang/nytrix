/*
 * File purpose: Regression fixture for return thunk main in the elf test group.
 */
#include <stdio.h>
int rethunk_target(int);
int main(void) {
  printf("%d %d\n", rethunk_target(0), rethunk_target(1));
  return 0;
}
