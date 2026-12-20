/*
 * File purpose: Regression fixture for ibt main in the elf test group.
 */
#include <stdio.h>
int ibt_target(void);
int main(void) {
  unsigned char *p = (unsigned char *)(void *)ibt_target;
  printf("%d %d %d %d %d\n", p[0], p[1], p[2], p[3], ibt_target());
  return 0;
}
