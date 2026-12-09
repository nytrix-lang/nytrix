#include <stdint.h>
#include <stdlib.h>

/*
 * A small executable differential oracle for the NYC -> NYIR -> NYR route.
 * It deliberately exercises widths, XOR, casts, arrays, nested control flow,
 * compound assignments, switches, and early returns without undefined C
 * signed-overflow behavior.
 */
static uint64_t rotate_left(uint64_t value, uint32_t shift) {
  return (value << shift) | (value >> (64u - shift));
}

static uint64_t array_mix(uint64_t seed) {
  uint64_t words[4] = {seed, seed ^ UINT64_C(0x9e3779b97f4a7c15),
                       seed + 17u, ~seed};
  uint64_t result = 0;
  for (uint32_t i = 0; i < 4; ++i)
    result ^= rotate_left(words[i], i * 7u + 1u);
  return result;
}

static uint64_t control_mix(uint64_t seed) {
  uint64_t result = seed;
  for (uint32_t i = 0; i < 16; ++i) {
    switch (i & 3u) {
    case 0: result ^= UINT64_C(0xabcdef0123456789); break;
    case 1: result += seed + i; break;
    case 2: result &= (seed | UINT64_C(0xf0f0f0f0f0f0f0f0)); break;
    default: result |= (seed >> (i & 31u)); break;
    }
  }
  uint32_t steps = 0;
  while (steps < 3u) {
    result ^= (result >> 7u);
    ++steps;
  }
  if ((result & 1u) != 0u)
    return result ^ 50u;
  return result + 3u;
}

int main(int argc, char **argv) {
  uint64_t seed = argc > 1 ? strtoull(argv[1], NULL, 10) : 0u;
  uint64_t result = array_mix(seed) ^ control_mix(seed);
  return (int)((result ^ (uint64_t)(uint32_t)seed) & 127u);
}
