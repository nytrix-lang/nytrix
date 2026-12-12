/* Top-level performance testing command interface. */
#ifndef NYTRIX_CMD_TEST_PERF_H
#define NYTRIX_CMD_TEST_PERF_H

int ny_perf_main(int argc, char **argv);
/* Read a file up to 16 MiB as a NUL-terminated string (caller frees). */
char *ny_perf_read_small_file(const char *path);
/* Write the `source LANG <<'TAG'` block of a .nshape to out_path. */
int ny_perf_extract_shape_source(const char *shape_path, const char *lang,
                                 const char *tag, const char *out_path);
int ny_perf_bench_main(int argc, char **argv);
#ifndef _WIN32
int ny_perf_loops_main(int argc, char **argv);
#endif

#endif
