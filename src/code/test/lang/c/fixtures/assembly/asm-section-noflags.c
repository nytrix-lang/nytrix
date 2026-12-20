/*
 * File purpose: Regression fixture for asm section noflags in the assembly test group.
 */
__asm__(".pushsection .discard.nyc_test\n.long 1\n.popsection\n");
int f(void) { return 1; }
