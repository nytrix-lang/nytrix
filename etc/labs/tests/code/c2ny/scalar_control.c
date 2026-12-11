#include <stdint.h>

/*
 * A compact source-level C2Ny differential fixture. The caller deliberately
 * appears before its callee; all operations are defined for the test domain.
 */
int c2ny_z_leaf(int value);

int c2ny_a_forward(int value) {
  if (value < -1000 || value > 1000)
    return value;
  return c2ny_z_leaf(value) + 1;
}

int c2ny_z_leaf(int value) {
  if (value < -1000 || value > 1000)
    return value;
  return value * 3;
}

int c2ny_classify(int value) {
  if (value == (-2147483647 - 1))
    return -1;
  if (value == 2147483647)
    return 1;
  return value < 0 ? 2 : 3;
}

int c2ny_identity(int value) { return value; }
