/* Deterministic 64-bit generators shared by fuzzers and seeded tests. */
#ifndef NY_BASE_RNG_H
#define NY_BASE_RNG_H

#include <stdint.h>

/* splitmix64: advances *state by the golden-ratio increment. */
static inline uint64_t ny_splitmix64(uint64_t *state) {
  uint64_t z = (*state += UINT64_C(0x9e3779b97f4a7c15));
  z = (z ^ (z >> 30)) * UINT64_C(0xbf58476d1ce4e5b9);
  z = (z ^ (z >> 27)) * UINT64_C(0x94d049bb133111eb);
  return z ^ (z >> 31);
}

/* xorshift64*: a zero state is reseeded with the golden-ratio constant. */
static inline uint64_t ny_xorshift64star(uint64_t *state) {
  uint64_t x = *state ? *state : UINT64_C(0x9e3779b97f4a7c15);
  x ^= x >> 12;
  x ^= x << 25;
  x ^= x >> 27;
  *state = x;
  return x * UINT64_C(2685821657736338717);
}

#endif
