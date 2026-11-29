/*
 * Reject invalid failure orders, mismatched expected object types and
 * runtime memory-order expressions instead of silently weakening atomics.
 */
static unsigned long object;
static unsigned long expected;
#if defined(TEST_ORDER_RELEASE)
int probe(void) {
  return __atomic_compare_exchange_n(&object, &expected, 3ul, 0,
                                     __ATOMIC_SEQ_CST, __ATOMIC_RELEASE);
}
#elif defined(TEST_ORDER_TOO_STRONG)
int probe(void) {
  return __atomic_compare_exchange_n(&object, &expected, 3ul, 0,
                                     __ATOMIC_RELEASE, __ATOMIC_ACQUIRE);
}
#elif defined(TEST_ORDER_NONCONSTANT)
int probe(int failure_order) {
  return __atomic_compare_exchange_n(&object, &expected, 3ul, 0,
                                     __ATOMIC_SEQ_CST, failure_order);
}
#elif defined(TEST_EXPECTED_MISMATCH)
static unsigned int wrong_expected;
int probe(void) {
  return __atomic_compare_exchange_n(&object, &wrong_expected, 3ul, 0,
                                     __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE);
}
#endif
