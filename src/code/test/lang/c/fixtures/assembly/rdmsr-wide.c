/*
 * File purpose: Regression fixture for rdmsr wide in the assembly test group.
 */
typedef unsigned long u64; typedef unsigned int u32;
static inline __attribute__((__always_inline__)) u64 rd(u32 msr) {
  unsigned long low, high;
  asm volatile("1: rdmsr\n2:\n .pushsection __ex_table, \"aM\", @progbits, 12\n .balign 4\n .long (1b) - .\n .long (2b) - .\n .long 9 \n .popsection\n" : "=a"(low), "=d"(high) : "c"(msr));
  return (low) | (high) << 32;
}
u64 f(void) { return rd(27); }
