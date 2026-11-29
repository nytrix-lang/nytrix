/*
 * NYC's register arithmetic subset does not model a memory clobber.
 */
int main(void) {
  unsigned long value = 1;
  unsigned long increment = 2;
  __asm__("addq %1, %0" : "+r"(value) : "r"(increment) : "memory");
  return (int)value;
}
