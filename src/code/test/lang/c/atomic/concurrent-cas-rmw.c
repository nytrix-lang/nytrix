/*
 * Multi-threaded linearizability smoke test.  No reference-output oracle is
 * required: four workers each perform the same number of atomic updates;
 * no write can disappear, even under true concurrent scheduling.
 */
typedef unsigned long test_thread_t;
extern int pthread_create(test_thread_t *, const void *,
                          void *(*)(void *), void *);
extern int pthread_join(test_thread_t, void **);

static unsigned long count;
static unsigned long mask;

static void *work(void *arg) {
  unsigned long id = (unsigned long)arg;
  for (unsigned i = 0; i < 2000; ++i) {
    (void)__atomic_fetch_xor(&mask, 1ul << id, __ATOMIC_ACQ_REL);
    unsigned long expected = __atomic_load_n(&count, __ATOMIC_RELAXED);
    while (!__atomic_compare_exchange_n(&count, &expected, expected + 1,
                                        1, __ATOMIC_SEQ_CST,
                                        __ATOMIC_ACQUIRE)) {
      /*
       * expected now contains the competing thread's observed old value
       */
    }
  }
  return (void *)0;
}

int main(void) {
  test_thread_t threads[4];
  for (unsigned long id = 0; id < 4; ++id)
    if (pthread_create(&threads[id], (const void *)0, work, (void *)id))
      return 1;
  for (unsigned i = 0; i < 4; ++i)
    if (pthread_join(threads[i], (void **)0))
      return 2;
  return __atomic_load_n(&count, __ATOMIC_SEQ_CST) != 8000 ||
                 __atomic_load_n(&mask, __ATOMIC_SEQ_CST) != 0
             ? 3
             : 0;
}
