/*
 * File purpose: Regression fixture for pic machine main in the codegen test group.
 */
int shared_value = 7;
int pic_machine(int);
int main(void) {
  return pic_machine(3) == 21 && pic_machine(2) == 24 && shared_value == 12
             ? 0 : 1;
}
