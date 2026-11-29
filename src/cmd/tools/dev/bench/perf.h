/* Top-level performance testing command interface. */
#ifndef NYTRIX_CMD_TEST_PERF_H
#define NYTRIX_CMD_TEST_PERF_H

int ny_perf_main(int argc, char **argv);
int ny_perf_bench_main(int argc, char **argv);
#ifndef _WIN32
int ny_perf_loops_main(int argc, char **argv);
#endif

#endif
