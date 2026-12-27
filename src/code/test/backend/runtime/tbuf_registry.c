/*
 * Exercise every packed slot, cache invalidation and concurrent neighbours.
 * Static registration and removal only manipulate provenance, so the test
 * can stress millions of distinct addresses without allocating list bodies.
 */
#include "code/backend/runtime/shared.h"

#include <pthread.h>
#include <stdio.h>

static _Alignas(128) uint64_t cells[16];

static void *cycle(void *arg) {
  int64_t data = (int64_t)(uintptr_t)arg;
  for (int i = 0; i < 50000; ++i) {
    rt_tbuf_register_static_handle(data);
    rt_tbuf_register_static_handle(data);
    if (rt_tbuf_release_handle(data) != -1 || rt_tbuf_release_handle(data))
      return arg;
  }
  return NULL;
}

int main(void) {
  size_t count = (1u << 22) + 32;
  uint64_t *slots = malloc(count * sizeof(*slots));
  if (!slots)
    return 1;
  for (size_t i = 0; i < count; ++i)
    rt_tbuf_register_static_handle((int64_t)(uintptr_t)&slots[i]);
  for (size_t i = count; i-- > 0;) {
    int64_t data = (int64_t)(uintptr_t)&slots[i];
    if (rt_tbuf_release_handle(data + 1) ||
        rt_tbuf_release_handle(data) != -1 || rt_tbuf_release_handle(data))
      return 1;
  }
  free(slots);

  pthread_t workers[16];
  for (int i = 0; i < 16; ++i)
    if (pthread_create(&workers[i], NULL, cycle, &cells[i]))
      return 1;
  for (int i = 0; i < 16; ++i) {
    void *error = NULL;
    if (pthread_join(workers[i], &error) || error)
      return 1;
  }
  puts("TBUF-REGISTRY-OK");
  return 0;
}
