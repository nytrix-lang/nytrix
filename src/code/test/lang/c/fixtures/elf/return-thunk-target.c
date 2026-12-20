/*
 * File purpose: Regression fixture for return thunk target in the elf test group.
 */
int rethunk_target(int selector) {
  if (selector == 0) return 3;
  volatile int v = 7;
  return v;
}
