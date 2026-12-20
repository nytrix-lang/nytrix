/*
 * File purpose: Regression fixture for pic machine in the codegen test group.
 */
extern int shared_value;
static int private_value = 11;
__attribute__((section(".pic_machine")))
int pic_machine(int x) {
  shared_value += x;
  return shared_value + private_value++;
}
