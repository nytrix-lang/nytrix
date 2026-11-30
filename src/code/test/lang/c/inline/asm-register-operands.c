/*
 * NYC conformance: inline-asm register outputs, tied inputs, and clobbers.
 */
#include <stdio.h>

/*
 * Focused coverage for register outputs, tied inputs, and clobber handling.
 */
static int scan(int value) {
  int bit = 0;
  __asm__("bsfl %1,%0" : "=r"(bit) : "rm"(value), "0"(-1) : "cc");
  return bit;
}

static unsigned int load_register_constant(void) {
  unsigned int value;
  __asm__("movl $42,%0" : "=r"(value) : : "cc");
  return value;
}

static unsigned long add_with_read_write_register(unsigned long value,
                                                   unsigned long increment) {
  __asm__("addq %1, %0" : "+r"(value) : "r"(increment) : "cc");
  return value;
}

static unsigned long subtract_with_read_write_register(unsigned long value,
                                                        unsigned long decrement) {
  __asm__("subq %1, %0" : "+r"(value) : "r"(decrement) : "cc");
  return value;
}

int main(void) {
  unsigned long checksum = 0;
  if (scan(0) != -1 || scan(1) != 0 || scan(0x80000000u) != 31)
    return 1;
  if (load_register_constant() != 42)
    return 2;
  if (add_with_read_write_register(40, 2) != 42 ||
      add_with_read_write_register(0xffff, 1) != 0x10000)
    return 3;
  if (subtract_with_read_write_register(42, 2) != 40 ||
      subtract_with_read_write_register(0x10000, 1) != 0xffff)
    return 4;
  checksum = scan(0) + scan(1) + scan(0x80000000u) +
             load_register_constant() +
             add_with_read_write_register(40, 2) +
             add_with_read_write_register(0xffff, 1) +
             subtract_with_read_write_register(42, 2) +
             subtract_with_read_write_register(0x10000, 1);
  printf("register-asm=%lu\n", checksum);
  return 0;
}

