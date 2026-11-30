/*
 * NYC conformance: omitted frame pointer keeps rsp-relative stack arguments correct.
 */
#include <stdint.h>

static volatile uint64_t omit_fp_rsp_sink;

__attribute__((noinline)) static uint64_t omit_fp_rsp_sum8(
    uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f,
    uint64_t g, uint64_t h) {
  volatile uint64_t local[5] = {1, 2, 3, 4, 5};
  return a + b + c + d + e + f + g + h + local[4];
}

__attribute__((noinline, no_stack_protector))
uint64_t omit_fp_rsp_heavy(uint64_t x) {
  volatile uint64_t aligned16[2] __attribute__((aligned(16))) = {11, 12};
  volatile uint64_t aligned32[4] __attribute__((aligned(32))) = {21, 22, 23,
                                                                  24};
  volatile uint64_t spills[24];
  uint64_t live0 = x + 1, live1 = x + 2, live2 = x + 3, live3 = x + 4;
  uint64_t live4 = x + 5, live5 = x + 6, live6 = x + 7, live7 = x + 8;
  uint64_t live8 = x + 9, live9 = x + 10, live10 = x + 11, live11 = x + 12;
  if (((uintptr_t)aligned16 & 15u) || ((uintptr_t)aligned32 & 31u))
    return 0;
  for (unsigned i = 0; i < 24; ++i)
    spills[i] = x + i;
  /*
   * A loop-carried value is live across each non-leaf call.  The allocator's
   * carried-value path prefers callee-save GPR colors, making this exercise
   * the saved-register pushes as well as the RSP frame displacement.
   */
  uint64_t result = x;
  unsigned call_count = (unsigned)(x & 7u) + 1u;
  for (unsigned i = 0; i < call_count; ++i)
    result = result * 33u + omit_fp_rsp_sum8(
                                result, spills[3], spills[6], spills[9],
                                spills[12], spills[15], spills[18],
                                spills[23]);
  for (unsigned i = 0; i < 24; ++i)
    result += spills[i];
  omit_fp_rsp_sink = result + aligned16[0] + aligned32[3] + live0 + live1 +
                     live2 + live3 + live4 + live5 + live6 + live7 + live8 +
                     live9 + live10 + live11;
  return omit_fp_rsp_sink;
}

int main(void) { return omit_fp_rsp_heavy(7) == 0; }
