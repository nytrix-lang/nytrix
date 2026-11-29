/*
 * Executable modern CAS regression for signed/unsigned, 8/16/32/64-bit types.
 * Expected storage must be updated on failure, never on success.
 */
static int i32 = -9;
static unsigned int u32 = 0xffffffffu;
static long i64 = -7;
static unsigned long u64 = ~0ul;

int main(void) {
  int e32 = -9;
  if (!__atomic_compare_exchange_n(&i32, &e32, 17, 0,
                                   __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST))
    return 1;
  if (i32 != 17 || e32 != -9)
    return 2;
  e32 = -9;
  if (__atomic_compare_exchange_n(&i32, &e32, 25, 0,
                                  __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
    return 3;
  if (e32 != 17 || i32 != 17)
    return 4;

  unsigned int eu32 = 0xffffffffu;
  if (!__atomic_compare_exchange_n(&u32, &eu32, 0x80000004u, 1,
                                   __ATOMIC_RELEASE, __ATOMIC_RELAXED))
    return 5;
  if (u32 != 0x80000004u || eu32 != 0xffffffffu)
    return 6;
  eu32 = 4;
  if (__atomic_compare_exchange_n(&u32, &eu32, 3, 1,
                                  __ATOMIC_RELAXED, __ATOMIC_RELAXED))
    return 7;
  if (eu32 != 0x80000004u || u32 != 0x80000004u)
    return 8;

  long e64 = -7;
  if (!__atomic_compare_exchange_n(&i64, &e64, -9223372036854775807L, 0,
                                   __ATOMIC_ACQUIRE, __ATOMIC_CONSUME))
    return 9;
  if (i64 != -9223372036854775807L || e64 != -7)
    return 10;
  e64 = 8;
  if (__atomic_compare_exchange_n(&i64, &e64, 14, 1,
                                  __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE))
    return 11;
  if (e64 != -9223372036854775807L)
    return 12;

  unsigned long eu64 = ~0ul;
  if (!__atomic_compare_exchange_n(&u64, &eu64, 0x8000000000001234ul,
                                   1, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST))
    return 13;
  if (u64 != 0x8000000000001234ul || eu64 != ~0ul)
    return 14;
  eu64 = 0;
  if (__atomic_compare_exchange_n(&u64, &eu64, 9ul, 0,
                                  __ATOMIC_ACQ_REL, __ATOMIC_RELAXED))
    return 15;
  if (eu64 != 0x8000000000001234ul || u64 != 0x8000000000001234ul)
    return 16;
  unsigned char b[3] = {91, 255, 92};
  unsigned char eb[3] = {93, 255, 94};
  if (!__atomic_compare_exchange_n(&b[1], &eb[1], 0x181, 0,
                                   __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE) ||
      b[1] != 129 || eb[1] != 255)
    return 17;
  if (__atomic_compare_exchange_n(&b[1], &eb[1], 7, 1,
                                  __ATOMIC_ACQ_REL, __ATOMIC_RELAXED) ||
      eb[1] != 129 || b[1] != 129 ||
      b[0] != 91 || b[2] != 92 || eb[0] != 93 || eb[2] != 94)
    return 18;

  unsigned short w[3] = {91, 0xffff, 92};
  unsigned short ew[3] = {93, 0xffff, 94};
  if (!__atomic_compare_exchange_n(&w[1], &ew[1], 0x18001, 0,
                                   __ATOMIC_RELEASE, __ATOMIC_RELAXED) ||
      w[1] != 0x8001 || ew[1] != 0xffff)
    return 19;
  if (__atomic_compare_exchange_n(&w[1], &ew[1], 7, 1,
                                  __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST) ||
      ew[1] != 0x8001 || w[1] != 0x8001 ||
      w[0] != 91 || w[2] != 92 || ew[0] != 93 || ew[2] != 94)
    return 20;

  short sw = -123;
  short esw = -123;
  if (!__atomic_compare_exchange_n(&sw, &esw, -32768, 0,
                                   __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE) ||
      sw != -32768 || esw != -123)
    return 21;
  if (__atomic_compare_exchange_n(&sw, &esw, 1, 1,
                                  __ATOMIC_SEQ_CST, __ATOMIC_RELAXED) ||
      esw != -32768 || sw != -32768)
    return 22;
  return 0;
}
