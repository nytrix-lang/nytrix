/*
 * Native C-versus-Ny AOT oracle. No shell wrappers, Python, or JIT.
 *
 * Compile once per real Glyphcode source with C2NY_SCALAR, C2NY_ARRAY,
 * or C2NY_SEQUENCE. This executable owns the C reference implementation,
 * generates a Ny assertion main, invokes ny-fmt and ny directly, and checks
 * their native exit status. Wider NYR coverage is separate from the
 * functions this harness actually executes.
 */
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(C2NY_SCALAR)
#include "tmp/projects/glyphcode/ny/port/gc_scalar.c"
#define C2NY_SOURCE "tmp/projects/glyphcode/ny/port/gc_scalar.c"
#define C2NY_NAME "scalar"
#elif defined(C2NY_ARRAY)
#include "tmp/projects/glyphcode/src/nyr_array.c"
#define C2NY_SOURCE "tmp/projects/glyphcode/src/nyr_array.c"
#define C2NY_NAME "array"
#elif defined(C2NY_SEQUENCE)
#include "tmp/projects/glyphcode/src/nyr_sequence.c"
#define C2NY_SOURCE "tmp/projects/glyphcode/src/nyr_sequence.c"
#define C2NY_NAME "sequence"
#elif defined(C2NY_CONTROL)
#include "etc/labs/tests/code/c2ny/scalar_control.c"
#define C2NY_SOURCE "etc/labs/tests/code/c2ny/scalar_control.c"
#define C2NY_NAME "scalar-control"
#else
#error "Choose one C2NY source fixture"
#endif

static int command(const char *binary, char *const argv[]) {
  pid_t child = fork();
  if (child < 0) {
    perror("fork");
    return -1;
  }
  if (!child) {
    execv(binary, argv);
    perror(binary);
    _exit(127);
  }
  int status = 0;
  if (waitpid(child, &status, 0) < 0) {
    perror("waitpid");
    return -1;
  }
  if (WIFEXITED(status))
    return WEXITSTATUS(status);
  if (WIFSIGNALED(status))
    fprintf(stderr, "%s: terminated by signal %d\n",
            binary, WTERMSIG(status));
  return -1;
}

static int append_text(FILE *out, const char *path, int omit_large) {
  FILE *in = fopen(path, "rb");
  if (!in) {
    perror(path);
    return -1;
  }
  char *line = NULL;
  size_t capacity = 0;
  int skipping = 0;
  while (getline(&line, &capacity, in) >= 0) {
    if (omit_large && strncmp(line, "fn ", 3) == 0) {
#if defined(C2NY_ARRAY)
      if (strncmp(line, "fn join_eval(", 13) == 0)
        skipping = 1;
#endif
    }
    if (!skipping)
      fputs(line, out);
    if (skipping && strcmp(line, "}\n") == 0)
      skipping = 0;
  }
  free(line);
  int error = ferror(in);
  fclose(in);
  return error ? -1 : 0;
}

static void append_oracle_check(FILE *out, unsigned *index,
                                const char *function, const char *call,
                                const char *input, const char *expected) {
  unsigned n = (*index)++;
  fprintf(out, "  def c2ny_actual_%u = str(%s)\n", n, call);
  fprintf(out, "  def c2ny_expected_%u = \"%s\"\n", n, expected);
  fprintf(out,
          "  assert(c2ny_actual_%u == c2ny_expected_%u, "
          "\"C2NY %s function %s input %s expected \" + "
          "to_str(c2ny_expected_%u) + "
          "\" got \" + c2ny_actual_%u)\n",
          n, n, C2NY_SOURCE, function, input, n, n);
}

static int append_oracle(FILE *out) {
#if defined(C2NY_CONTROL)
  static const int32_t seeds[] = {
      INT32_MIN, INT32_MIN + 1, -1000, -101, -1, 0, 1,
      7,          23,            99,    1000, INT32_MAX - 1, INT32_MAX};
#else
  static const int64_t seeds[] = {
      0, 1, -1, 3, 7, -23, 50, -127, 255, -65535,
      INT32_MAX, INT32_MIN, INT64_C(1099511627776),
      INT64_MAX, INT64_MIN};
#endif
  unsigned assertions = 0;
  unsigned check_index = 0;
  fputs("fn main() int {\n"
        "  def i64 half = 4611686018427387903\n"
        "  def i64 high = half + half + 1\n"
        "  def i64 low = -half - half - 2\n", out);
#if defined(C2NY_CONTROL)
  for (size_t i = 0; i < sizeof(seeds) / sizeof(seeds[0]); ++i) {
    int32_t value = seeds[i];
    char call[128], input[48], expected[48];
    snprintf(input, sizeof(input), "value=%" PRId32, value);
#define C2NY_CONTROL_CHECK(FN) do {                                       \
      snprintf(call, sizeof(call), #FN "(%" PRId32 ")", value);           \
      snprintf(expected, sizeof(expected), "%" PRId32, FN(value));        \
      append_oracle_check(out, &check_index, #FN, call, input, expected); \
    } while (0)
    C2NY_CONTROL_CHECK(c2ny_identity);
    C2NY_CONTROL_CHECK(c2ny_classify);
    C2NY_CONTROL_CHECK(c2ny_z_leaf);
    C2NY_CONTROL_CHECK(c2ny_a_forward);
#undef C2NY_CONTROL_CHECK
    assertions += 4;
  }
#else
  for (size_t i = 0; i < sizeof(seeds) / sizeof(seeds[0]); ++i) {
    int64_t s = seeds[i];
    char arg[64];
    if (s == INT64_MIN)
      strcpy(arg, "low");
    else if (s == INT64_MAX)
      strcpy(arg, "high");
    else
      snprintf(arg, sizeof(arg), "%" PRId64, s);
#if defined(C2NY_SCALAR)
    int status = (int)s;
    char call[128], input[48], expected[48];
    snprintf(call, sizeof(call), "gc_status_exit(%d)", status);
    snprintf(input, sizeof(input), "status=%d", status);
    snprintf(expected, sizeof(expected), "%d", gc_status_exit(status));
    append_oracle_check(out, &check_index, "gc_status_exit", call,
                        input, expected);
    ++assertions;
#endif
#if defined(C2NY_SCALAR)
    (void)arg;
#else
#if defined(C2NY_ARRAY)
#define FN_ADD wrapadd
#define FN_SUB wrapsub
#define FN_MUL wrapmul
#define NAME_ADD "wrapadd"
#define NAME_SUB "wrapsub"
#define NAME_MUL "wrapmul"
#else
#define FN_ADD addw
#define FN_SUB subw
#define FN_MUL mulw
#define NAME_ADD "addw"
#define NAME_SUB "subw"
#define NAME_MUL "mulw"
#endif
    char call[160], input[80], expected[48];
#define C2NY_I64_CHECK(FN, LABEL) do {                                      \
      snprintf(call, sizeof(call), LABEL "(%s, 3)", arg);                   \
      snprintf(input, sizeof(input), "value=%" PRId64 ", addend=3", s);     \
      snprintf(expected, sizeof(expected), "%" PRId64, FN(s, 3));           \
      append_oracle_check(out, &check_index, LABEL, call, input, expected); \
    } while (0)
    C2NY_I64_CHECK(FN_ADD, NAME_ADD);
    C2NY_I64_CHECK(FN_SUB, NAME_SUB);
    C2NY_I64_CHECK(FN_MUL, NAME_MUL);
#undef C2NY_I64_CHECK
    assertions += 3;
#if defined(C2NY_ARRAY)
    snprintf(call, sizeof(call), "absword(%s)", arg);
    snprintf(input, sizeof(input), "value=%" PRId64, s);
    snprintf(expected, sizeof(expected), "%" PRId64, absword(s));
    append_oracle_check(out, &check_index, "absword", call, input, expected);
    ++assertions;
    for (int op = SUM; op <= ALL; ++op) {
      snprintf(call, sizeof(call), "combine(%d, %s, 3)", op, arg);
      snprintf(input, sizeof(input), "op=%d, value=%" PRId64 ", arg=3",
               op, s);
      snprintf(expected, sizeof(expected), "%" PRId64, combine(op, s, 3));
      append_oracle_check(out, &check_index, "combine", call, input,
                          expected);
      ++assertions;
    }
#else
    for (int op = KEEP_POS; op <= KEEP_EVEN; ++op) {
      snprintf(call, sizeof(call), "keep(%d, %s)", op, arg);
      snprintf(input, sizeof(input), "op=%d, value=%" PRId64, op, s);
      snprintf(expected, sizeof(expected), "%d", keep(op, s));
      append_oracle_check(out, &check_index, "keep", call, input, expected);
      ++assertions;
    }
    for (int op = ID; op <= NEGONLY; ++op) {
      snprintf(call, sizeof(call), "mapval(%d, %s)", op, arg);
      snprintf(input, sizeof(input), "op=%d, value=%" PRId64, op, s);
      snprintf(expected, sizeof(expected), "%" PRId64, mapval(op, s));
      append_oracle_check(out, &check_index, "mapval", call, input,
                          expected);
      ++assertions;
    }
    for (int op = SCAN_SUM; op <= DELTA; ++op) {
      snprintf(call, sizeof(call), "scanval(%d, %s, 3)", op, arg);
      snprintf(input, sizeof(input), "op=%d, value=%" PRId64 ", step=3",
               op, s);
      snprintf(expected, sizeof(expected), "%" PRId64, scanval(op, s, 3));
      append_oracle_check(out, &check_index, "scanval", call, input,
                          expected);
      ++assertions;
    }
#endif
#endif
  }
#if defined(C2NY_SCALAR)
  {
    static const uint64_t hashes[] = {
        UINT64_C(0), UINT64_C(1), UINT64_C(0x8000000000000000),
        UINT64_C(0x7fffffffffffffff), UINT64_MAX,
        UINT64_C(1469598103934665603)};
    static const char *const ny_hashes[] = {
        "0u64", "1u64", "c2ny_high", "c2ny_high - 1u64",
        "c2ny_high | (c2ny_high - 1u64)", "1469598103934665603u64"};
    static const uint64_t bytes[] = {0, 1, 0x7f, 0x80, 0xff};
    fputs("  def u64 c2ny_high = 1u64 << 63\n", out);
    for (size_t hi = 0; hi < sizeof(hashes) / sizeof(hashes[0]); ++hi) {
      for (size_t bi = 0; bi < sizeof(bytes) / sizeof(bytes[0]); ++bi) {
        uint64_t value = gc_fnv_step(hashes[hi], bytes[bi]);
        unsigned id = (unsigned)(hi * 5 + bi);
        char input[96];
        snprintf(input, sizeof(input), "hash-case=%zu, byte=%" PRIu64,
                 hi, bytes[bi]);
        fprintf(out,
            "  def u64 c2ny_fnv_%u = gc_fnv_step(%s, %" PRIu64 "u64)\n"
            "  assert((c2ny_fnv_%u & 65535u64) == %u && "
            "((c2ny_fnv_%u >> 16) & 65535u64) == %u && "
            "((c2ny_fnv_%u >> 32) & 65535u64) == %u && "
            "((c2ny_fnv_%u >> 48) & 65535u64) == %u, "
            "\"C2NY %s function gc_fnv_step input %s expected chunks "
            "%u:%u:%u:%u got \" + to_str(c2ny_fnv_%u & 65535u64) + \":\" + "
            "to_str((c2ny_fnv_%u >> 16) & 65535u64) + \":\" + "
            "to_str((c2ny_fnv_%u >> 32) & 65535u64) + \":\" + "
            "to_str((c2ny_fnv_%u >> 48) & 65535u64))\n",
            id, ny_hashes[hi], bytes[bi], id,
            (unsigned)(value & UINT64_C(0xffff)), id,
            (unsigned)((value >> 16) & UINT64_C(0xffff)), id,
            (unsigned)((value >> 32) & UINT64_C(0xffff)), id,
            (unsigned)((value >> 48) & UINT64_C(0xffff)),
            C2NY_SOURCE, input,
            (unsigned)(value & UINT64_C(0xffff)),
            (unsigned)((value >> 16) & UINT64_C(0xffff)),
            (unsigned)((value >> 32) & UINT64_C(0xffff)),
            (unsigned)((value >> 48) & UINT64_C(0xffff)),
            id, id, id, id);
        ++assertions;
      }
    }
  }
#endif
#if defined(C2NY_ARRAY)
  /*
   * term_eval is emitted and has a compact finite selector domain. Compare
   * every term across mixed-sign values, previous values, and representative
   * array indexes; all arithmetic stays in the defined C domain.
   */
  {
    static const int64_t values[] = {-7, -1, 0, 9};
    static const int64_t previous[] = {-2, 0, 4};
    static const int indexes[] = {0, 1, 63};
    fputs("  def c2ny_term_values = [-7, -1, 0, 9]\n"
          "  def c2ny_term_previous = [-2, 0, 4]\n"
          "  def c2ny_term_indexes = [0, 1, 63]\n"
          "  def c2ny_term_expected = [", out);
    for (int term = 0; term < TERM_N; ++term) {
      for (size_t xi = 0; xi < sizeof(values) / sizeof(values[0]); ++xi) {
        for (size_t pi = 0;
             pi < sizeof(previous) / sizeof(previous[0]); ++pi) {
          for (size_t ii = 0; ii < sizeof(indexes) / sizeof(indexes[0]);
               ++ii) {
            fprintf(out, "%s%" PRId64,
                    term || xi || pi || ii ? ", " : "",
                    term_eval(term, values[xi], previous[pi], indexes[ii]));
          }
        }
      }
    }
    fprintf(out, "]\n  mut c2ny_term = 0\n  while c2ny_term < %d {\n"
          "    mut c2ny_xi = 0\n    while c2ny_xi < 4 {\n"
          "      mut c2ny_pi = 0\n      while c2ny_pi < 3 {\n"
          "        mut c2ny_ii = 0\n        while c2ny_ii < 3 {\n"
          "          assert(term_eval(c2ny_term, "
          "c2ny_term_values[c2ny_xi], "
          "c2ny_term_previous[c2ny_pi], "
          "c2ny_term_indexes[c2ny_ii]) == "
          "c2ny_term_expected[((c2ny_term * 4 + c2ny_xi) * 3 + "
          "c2ny_pi) * 3 + c2ny_ii], \"C2NY %s function term_eval input "
          "term=\" + to_str(c2ny_term) + \", value-index=\" + "
          "to_str(c2ny_xi) + \", previous-index=\" + "
          "to_str(c2ny_pi) + \", array-index=\" + to_str(c2ny_ii))\n"
          "          c2ny_ii += 1\n        }\n        c2ny_pi += 1\n"
          "      }\n      c2ny_xi += 1\n    }\n    c2ny_term += 1\n"
          "  }\n", TERM_N, C2NY_SOURCE);
    assertions += TERM_N * 4 * 3 * 3;
  }
  for (int term = -1; term <= TERM_N + 1; ++term) {
    char call[64], input[32], expected[32];
    snprintf(call, sizeof(call), "term_cost(%d)", term);
    snprintf(input, sizeof(input), "term=%d", term);
    snprintf(expected, sizeof(expected), "%u", term_cost(term));
    append_oracle_check(out, &check_index, "term_cost", call, input,
                        expected);
    ++assertions;
  }
#endif
#if defined(C2NY_SEQUENCE)
  for (int op = ID; op < OPS; ++op) {
    fprintf(out, "  assert(streamable(%d) == %d)\n", op, streamable(op));
    fprintf(out, "  assert(sorting(%d) == %d)\n", op, sorting(op));
    fprintf(out, "  assert(filtering(%d) == %d)\n", op, filtering(op));
    assertions += 3;
  }
  for (int op = PART_POS; op <= PART_EVEN; ++op) {
    fprintf(out, "  assert(partition_pred(%d) == %d)\n",
            op, partition_pred(op));
    ++assertions;
  }
  /*
   * `cancel` is a pure scalar helper in the real sequence module. Exercise
   * its complete finite input domain instead of leaving an emitted function
   * out of the differential run.
   */
  fputs("  def c2ny_cancel_expected = [", out);
  for (int left = 0; left < OPS; ++left) {
    for (int right = 0; right < OPS; ++right) {
      fprintf(out, "%s%d", left || right ? ", " : "",
              cancel(left, right));
    }
  }
  fprintf(out, "]\n  mut c2ny_left = 0\n  while c2ny_left < %d {\n"
              "    mut c2ny_right = 0\n    while c2ny_right < %d {\n"
              "      assert(cancel(c2ny_left, c2ny_right) == "
              "c2ny_cancel_expected[c2ny_left * %d + c2ny_right], "
              "\"C2NY %s function cancel input left=\" + "
              "to_str(c2ny_left) + \", right=\" + to_str(c2ny_right))\n"
              "      c2ny_right += 1\n    }\n    c2ny_left += 1\n  }\n",
          OPS, OPS, OPS, C2NY_SOURCE);
  assertions += OPS * OPS;
#endif
#endif /* !C2NY_CONTROL */
  fputs("  0\n}\n", out);
  return (int)assertions;
}

int main(int argc, char **argv) {
  if (argc != 3) {
    fprintf(stderr, "usage: %s NYTRIX_ROOT BUILD_DIR\n", argv[0]);
    return 2;
  }
  const char *root = argv[1], *build = argv[2];
  if (chdir(root) != 0) {
    perror(root);
    return 2;
  }
  char temp[] = "/tmp/c2ny-native-XXXXXX";
  if (!mkdtemp(temp)) {
    perror("mkdtemp");
    return 2;
  }
  char ny_fmt[4096], ny[4096], source_ny[4096], runnable[4096];
  snprintf(ny_fmt, sizeof(ny_fmt), "%s/ny-fmt", build);
  snprintf(ny, sizeof(ny), "%s/ny", build);
  snprintf(source_ny, sizeof(source_ny), "%s/source.ny", temp);
  snprintf(runnable, sizeof(runnable), "%s/differential.ny", temp);
  char *convert[] = {ny_fmt, "--c2ny", C2NY_SOURCE, "-o", source_ny, NULL};
  char *emit[] = {ny, "-emit-only", source_ny, NULL};
  /*
   * Explicitly use the ahead-of-time route. `-run` may select the normal
   * runtime/JIT path depending on the caller's CLI configuration.
   */
  char *run[] = {ny, "--run=aot", runnable, NULL};
  int status = 1;
  if (command(ny_fmt, convert) || command(ny, emit))
    goto cleanup;
  FILE *f = fopen(runnable, "wb");
  if (!f) {
    perror(runnable);
    goto cleanup;
  }
  int assertions = 0;
  if (append_text(f, source_ny, 1) != 0) {
    fclose(f);
    goto cleanup;
  }
  assertions = append_oracle(f);
  if (fclose(f) != 0) {
    perror(runnable);
    goto cleanup;
  }
  if (command(ny, run))
    goto cleanup;
  printf("C2NY native %s: %d C-versus-Ny AOT assertions passed\n",
         C2NY_NAME, assertions);
  status = 0;
cleanup:
  unlink(runnable);
  unlink(source_ny);
  rmdir(temp);
  return status;
}
