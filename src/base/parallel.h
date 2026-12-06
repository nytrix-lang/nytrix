/*
 * Shared work-queue API. The default backend is the internal persistent
 * thread pool; OpenMP is an explicit opt-in oracle build.
 */
#ifndef NYTRIX_BASE_PARALLEL_H
#define NYTRIX_BASE_PARALLEL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef bool (*ny_parallel_task_fn)(size_t index, void *ctx);

typedef struct {
  uint64_t regions;
  uint64_t tasks;
  uint64_t serial_regions;
  uint64_t openmp_regions;
  uint64_t c11_regions;
  uint64_t pool_regions;
} ny_parallel_stats_t;

int ny_parallel_threads(void);
int ny_parallel_physical_cores(void);
int ny_parallel_l3_core_count(void);
size_t ny_parallel_min_work(void);
bool ny_parallel_enabled(size_t count, size_t work_items);
bool ny_parallel_for(size_t count, size_t work_items, ny_parallel_task_fn fn,
                     void *ctx);
void ny_parallel_stats(ny_parallel_stats_t *out);
/* Run every region serially in this process (a forked child inherits the
 * pool's bookkeeping but none of its threads). */
void ny_parallel_force_serial(bool on);
void ny_parallel_stats_reset(void);

#endif
