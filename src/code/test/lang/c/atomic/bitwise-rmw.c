/*
 * All four bitwise RMW operations return either the old or new word exactly.
 * The test deliberately crosses sign bits and byte/halfword boundaries.
 */
static unsigned char b = 0xf3;
static short s = -8;
static unsigned short h = 0x800fu;
static int i = -9;
static unsigned int u = 0x80000009u;
static long l = -9;
static unsigned long q = 0x8000000000000009ul;

int main(void) {
  if (__atomic_fetch_and(&b, 0x0f, __ATOMIC_RELAXED) != 0xf3 || b != 3)
    return 1;
  if (__atomic_or_fetch(&b, 0x80, __ATOMIC_SEQ_CST) != 0x83 || b != 0x83)
    return 2;
  if (__atomic_fetch_xor(&b, 3, __ATOMIC_ACQUIRE) != 0x83 || b != 0x80)
    return 3;
  if (__atomic_nand_fetch(&b, 0x0f, __ATOMIC_ACQ_REL) != 0xff || b != 0xff)
    return 4;
  if (__sync_fetch_and_and(&s, 0x7ff) != -8 || s != 0x7f8)
    return 5;
  if (__sync_or_and_fetch(&s, 0x8000) != (short)0x87f8 || s != (short)0x87f8)
    return 6;
  if (__sync_fetch_and_xor(&h, 0x8000) != 0x800f || h != 0x0f)
    return 7;
  if (__sync_nand_and_fetch(&h, 0xff) != (unsigned short)0xfff0 || h != 0xfff0)
    return 8;
  if (__atomic_fetch_and(&i, 0x7fffffff, __ATOMIC_RELEASE) != -9 ||
      i != 0x7ffffff7)
    return 9;
  if (__atomic_xor_fetch(&u, 0x80000000u, __ATOMIC_SEQ_CST) != 9 || u != 9)
    return 10;
  if (__sync_fetch_and_or(&l, 0x10l) != -9 || l != -9)
    return 11;
  if (__atomic_fetch_nand(&q, 0xfful, __ATOMIC_RELAXED) !=
          0x8000000000000009ul || q != ~9ul)
    return 12;
  if (__atomic_and_fetch(&q, 0x3fful, __ATOMIC_SEQ_CST) !=
          (~9ul & 0x3fful) || q != (~9ul & 0x3fful))
    return 13;
  return 0;
}
