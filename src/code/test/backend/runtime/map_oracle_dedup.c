/*
 * Regression for dynamic map range deduplication, recycling and invalidation.
 * Do not overwrite the process-wide snapshot or bounds: this test also runs
 * inside the combined backend runner.
 */
#include "code/backend/runtime/shared.h"
#include <stdio.h>
#include <stdlib.h>
#if defined(__linux__) && defined(NYR_MAP_ORACLE_CAS_RACE_TEST)
#include <pthread.h>
#include <sched.h>

typedef struct {
  uintptr_t start;
  _Atomic uint32_t *ready;
  _Atomic int *go;
} map_oracle_race_arg_t;

static void *map_oracle_register_race_page(void *opaque) {
  map_oracle_race_arg_t *arg = opaque;
  atomic_fetch_add_explicit(arg->ready, 1, memory_order_release);
  while (!atomic_load_explicit(arg->go, memory_order_acquire))
    sched_yield();
  rt_map_oracle_add(arg->start, 4096);
  return NULL;
}

/*
 * Run in its own CTest process: use a fresh synthetic root so concurrent
 * first-touch registration races to publish one shared bitmap leaf.
 */
static int check_map_oracle_concurrent_leaf_publish(void) {
  enum { THREADS = 16, PAGE_BYTES = 4096 };
  uintptr_t root = 1;
  while (root < (1u << RT_ORACLE_PAGE_ROOT_BITS) &&
         atomic_load_explicit(&g_rt_oracle_pages[root], memory_order_acquire))
    ++root;
  if (root >= (1u << RT_ORACLE_PAGE_ROOT_BITS))
    return 1;
  uintptr_t base = (root << (12u + RT_ORACLE_PAGE_LEAF_BITS)) + PAGE_BYTES;
  pthread_t threads[THREADS];
  map_oracle_race_arg_t args[THREADS];
  _Atomic uint32_t ready = 0;
  _Atomic int go = 0;
  size_t created = 0;
  for (; created < THREADS; ++created) {
    args[created] = (map_oracle_race_arg_t){
        .start = base + created * PAGE_BYTES, .ready = &ready, .go = &go};
    if (pthread_create(&threads[created], NULL, map_oracle_register_race_page,
                       &args[created]) != 0)
      break;
  }
  if (created != THREADS) {
    atomic_store_explicit(&go, 1, memory_order_release);
    for (size_t i = 0; i < created; ++i)
      pthread_join(threads[i], NULL);
    return 1;
  }
  while (atomic_load_explicit(&ready, memory_order_acquire) != THREADS)
    sched_yield();
  atomic_store_explicit(&go, 1, memory_order_release);
  int failed = 0;
  for (size_t i = 0; i < THREADS; ++i)
    if (pthread_join(threads[i], NULL) != 0)
      failed = 1;
  if (!rt_oracle_pages_contain(base, base + THREADS * PAGE_BYTES - 1))
    failed = 1;
  rt_map_oracle_forget(base, THREADS * PAGE_BYTES);
  return failed;
}
#endif

int main(void) {
#ifdef __linux__
  enum { RANGES = 320, PAGE_BYTES = 4096, LARGE_PAGES = 192 };
#ifdef NYR_MAP_ORACLE_CAS_RACE_TEST
  if (check_map_oracle_concurrent_leaf_publish() != 0) {
    fputs("map oracle concurrent leaf publication failed\n", stderr);
    return 1;
  }
#endif
  const size_t bytes = (size_t)RANGES * PAGE_BYTES;
  void *small = aligned_alloc(PAGE_BYTES, bytes);
  void *large = aligned_alloc(PAGE_BYTES, LARGE_PAGES * PAGE_BYTES);
  if (!small || !large) {
    free(small);
    free(large);
    return 1;
  }
  uintptr_t base = (uintptr_t)small, big = (uintptr_t)large;
  uint32_t before =
      atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_acquire);
  for (size_t pass = 0; pass < 4; ++pass)
    for (size_t i = 0; i < RANGES; ++i)
      rt_map_oracle_add(base + i * PAGE_BYTES, PAGE_BYTES);
  uint32_t after =
      atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_acquire);
  int failed = after != before;
  for (size_t i = 0; i < RANGES; ++i)
    if (!rt_oracle_pages_contain(base + i * PAGE_BYTES,
                                 base + (i + 1) * PAGE_BYTES - 1))
      failed = 1;

  /*
   * Repeated large range lifetimes must not consume new slots. The full
   * flag may already be set by earlier groups, but freed slots remain usable.
   */
  for (size_t pass = 0; pass < RANGES; ++pass) {
    rt_map_oracle_add(big, LARGE_PAGES * PAGE_BYTES);
    if (!rt_oracle_extra_contains_large(big, big + LARGE_PAGES * PAGE_BYTES - 1) ||
        rt_oracle_extra_contains_large(big, big + LARGE_PAGES * PAGE_BYTES))
      failed = 1;
    rt_map_oracle_forget(big + 96 * PAGE_BYTES, PAGE_BYTES);
    if (rt_oracle_extra_contains_large(big, big + LARGE_PAGES * PAGE_BYTES - 1) ||
        rt_oracle_page_known((big >> 12) + 96))
      failed = 1;
    rt_map_oracle_forget(big, LARGE_PAGES * PAGE_BYTES);
  }
  uint32_t final =
      atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_acquire);
  if (final > after + 1)
    failed = 1;
  /*
   * Page rounding must not wrap or register a zero-byte allocation.
   */
  rt_map_oracle_add(UINTPTR_MAX - 10u, 5);
  rt_map_oracle_forget(UINTPTR_MAX - 10u, 5);
  rt_map_oracle_add(base, 0);
  if (atomic_load_explicit(&g_rt_oracle_extra_count, memory_order_acquire) != final)
    failed = 1;
  rt_map_oracle_forget(base, bytes);
  free(small);
  free(large);
  if (failed) {
    fprintf(stderr, "map oracle lifetime/coverage failure: before=%u after=%u final=%u\n",
            before, after, final);
    return 2;
  }
#endif
  puts("MAP-ORACLE-DEDUP-OK");
  return 0;
}
