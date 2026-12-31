/* Private synchronous transport for the optional read-only Ny worker.
 * NUL-separated byte strings in, one LF-terminated result per request out.
 * Never expose a partial batch to the caller. */
#ifndef NY_TOOLS_READ_H
#define NY_TOOLS_READ_H
#include <stdint.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define NY_READ_LIMIT (16u * 1024 * 1024)
#ifdef NY_TOOL_READ_WORKER
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
extern char **environ;
extern _Atomic int ny_use_read_worker;

static inline FILE *ny_read_begin(void) {
  return ny_use_read_worker ? tmpfile() : NULL;
}

static long long ny_read_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

/* Locate the sibling without PATH or argv[0]. The standalone fuzzer
 * deliberately does not link the compiler's utility and network libraries. */
static int ny_read_sibling(char path[PATH_MAX]) {
#ifdef __APPLE__
  uint32_t size = PATH_MAX;
  if (_NSGetExecutablePath(path, &size)) return 0;
#else
  ssize_t n = readlink("/proc/self/exe", path, PATH_MAX);
  if (n <= 0 || n >= PATH_MAX) return 0;
  path[n] = 0;
#endif
  char *base = strrchr(path, '/');
  if (path[0] != '/' || !base || (base - path) + sizeof("/ny-tool-read") > PATH_MAX)
    return 0;
  memcpy(base, "/ny-tool-read", sizeof("/ny-tool-read"));
  return 1;
}

static char *ny_read_spawn(FILE *input, const char *mode, size_t limit) {
  char path[PATH_MAX], size[32];
  long n = ftell(input);
  if (ferror(input) || n <= 0 || n > NY_READ_LIMIT || !ny_read_sibling(path) ||
      fseek(input, 0, SEEK_SET) || limit > 4 * NY_READ_LIMIT)
    return NULL;
  snprintf(size, sizeof(size), "%ld", n);
  char *args[] = {path, (char *)mode, size, NULL};
  int ends[2], fd = fileno(input);
  if (fd < 3 || pipe(ends))
    return NULL;
  pid_t pid;
  posix_spawn_file_actions_t actions;
  int init = posix_spawn_file_actions_init(&actions);
  int failed = init || ends[0] < 3 ||
      posix_spawn_file_actions_adddup2(&actions, fd, 0) ||
      posix_spawn_file_actions_adddup2(&actions, ends[1], 1) ||
      posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0) ||
      posix_spawn_file_actions_addclose(&actions, fd) ||
      posix_spawn_file_actions_addclose(&actions, ends[0]) ||
      posix_spawn_file_actions_addclose(&actions, ends[1]) ||
      posix_spawn(&pid, path, &actions, NULL, args, environ);
  if (!init)
    posix_spawn_file_actions_destroy(&actions);
  close(ends[1]);
  if (failed) {
    close(ends[0]);
    return NULL;
  }
  long long deadline = ny_read_ms() + 5000;
  struct pollfd p = {ends[0], POLLIN, 0};
  char *out = malloc(limit + 1);
  size_t used = 0;
  int status;
  while (out && used <= limit) {
    int ms = (int)(deadline - ny_read_ms());
    if (ms <= 0 || poll(&p, 1, ms) <= 0)
      break;
    ssize_t got = read(p.fd, out + used, limit + 1 - used);
    if (got < 0)
      break;
    if (got) {
      used += (size_t)got;
      continue;
    }
    pid_t done;
    while ((done = waitpid(pid, &status, WNOHANG)) == 0 &&
           ny_read_ms() < deadline)
      poll(NULL, 0, 1);
    if (done == pid) {
      close(p.fd);
      if (WIFEXITED(status) && !WEXITSTATUS(status) && used &&
          out[used - 1] == '\n' && !memchr(out, 0, used)) {
        out[used - 1] = 0;
        return out;
      }
      free(out);
      return NULL;
    }
    break;
  }
  close(p.fd);
  kill(pid, SIGKILL);
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
  free(out);
  return NULL;
}

static char *ny_read_run(FILE *input, const char *mode, size_t limit) {
  char *out = ny_read_spawn(input, mode, limit);
  /* A broken sibling must not incur another timeout for every later batch. */
  if (!out) ny_use_read_worker = 0;
  return out;
}
#else
static inline FILE *ny_read_begin(void) { return NULL; }
static char *ny_read_run(FILE *input, const char *mode, size_t limit) {
  (void)input;
  (void)mode;
  (void)limit;
  return NULL;
}
#endif

/* Compare every byte, including the final LF stripped by the transport. */
static inline char *ny_read_verified(FILE *batch, const char *mode,
                                      FILE *reference) {
  long n = ftell(reference);
  if (!batch || ferror(reference) || n <= 0 || n > NY_READ_LIMIT ||
      fseek(reference, 0, SEEK_SET)) return NULL;
  char *out = ny_read_run(batch, mode, (size_t)n);
  if (!out) return NULL;
  if (strlen(out) == (size_t)n - 1) {
    size_t i = 0;
    while (out[i] && fgetc(reference) == (unsigned char)out[i]) ++i;
    if (!out[i] && fgetc(reference) == '\n') return out;
  }
  free(out);
  return NULL;
}

static int ny_read_field(FILE *f, const char *text) {
  if (!text)
    text = "";
  size_t n = strlen(text) + 1;
  long at = ftell(f);
  return at >= 0 && n <= NY_READ_LIMIT && at <= (long)(NY_READ_LIMIT - n) &&
         fwrite(text, 1, n, f) == n;
}

/* Multiline results are framed as decimal byte length, LF, payload, LF.
 * A failed decode leaves no usable pointers in the caller's array. */
static inline char *ny_read_blocks(FILE *batch, const char *mode, char **blocks,
                                   size_t count, size_t limit) {
  if (!count || count > 100000) return NULL;
  char *data = ny_read_run(batch, mode, limit);
  if (!data) return NULL;
  char *p = data, *end = data + strlen(data);
  for (size_t i = 0; i < count; ++i) {
    if (p >= end || *p < '0' || *p > '9') goto invalid;
    char *start;
    unsigned long n = strtoul(p, &start, 10);
    if (*start != '\n' || n > (size_t)(end - start - 1)) goto invalid;
    blocks[i] = ++start;
    p = start + n;
    if (p < end && *p != '\n') goto invalid;
    *p++ = 0;
  }
  if (p == end + 1) return data;
invalid:
  memset(blocks, 0, count * sizeof(*blocks));
  free(data);
  return NULL;
}

static inline int ny_read_decimal(FILE *f, long long value) {
  char text[32];
  snprintf(text, sizeof(text), "%lld", value);
  return ny_read_field(f, text);
}

/* One complete JSON object per line. Validate the entire framing before
 * allowing the report writer to consume even its first record. */
static inline char *ny_read_records(FILE *batch, const char *mode,
                                    size_t count, const char *prefix) {
  long n = ftell(batch);
  if (!count || count > 100000 || n <= 0 || n > NY_READ_LIMIT) return NULL;
  size_t limit = 6 * (size_t)n + count * 256;
  if (limit > 4 * NY_READ_LIMIT) limit = 4 * NY_READ_LIMIT;
  char *out = ny_read_run(batch, mode, limit);
  if (!out) return NULL;
  char *p = out;
  for (size_t i = 0; i < count; ++i) {
    char *end = strchr(p, '\n');
    if ((end != NULL) != (i + 1 < count) ||
        strncmp(p, prefix, strlen(prefix))) {
      free(out);
      return NULL;
    }
    if (!end) end = p + strlen(p);
    if (end == p || end[-1] != '}') {
      free(out);
      return NULL;
    }
    *end = 0;
    p = end + 1;
  }
  return out;
}

static int *ny_read_numbers(FILE *input, const char *mode, size_t count) {
  if (!count || count > 100000)
    return NULL;
  char *out = ny_read_run(input, mode, count * 12);
  if (!out)
    return NULL;
  int *values = calloc(count, sizeof(int));
  char *cursor = out;
  for (size_t i = 0; values && i < count; ++i) {
    char *end;
    errno = 0;
    if (*cursor < '0' || *cursor > '9') {
      free(values);
      free(out);
      return NULL;
    }
    long v = strtol(cursor, &end, 10);
    if (errno || end == cursor || v < 0 || v > INT_MAX ||
        *end != (i + 1 == count ? 0 : '\n')) {
      free(values);
      values = NULL;
      break;
    }
    values[i] = (int)v;
    cursor = end + 1;
  }
  free(out);
  return values;
}

/* Check both the permutation and ordering before replacing the input. */
static inline int ny_read_order(FILE *batch, const char *mode, void *rows,
                                size_t count, size_t width,
                                int (*compare)(const void *, const void *)) {
  int *ids = ny_read_numbers(batch, mode, count);
  if (!ids) return 0;
  unsigned char *seen = calloc(count, 1);
  char *ordered = calloc(count, width);
  int ok = seen && ordered;
  for (size_t i = 0; ok && i < count; ++i) {
    size_t index = (size_t)ids[i];
    if (index >= count || seen[index]) { ok = 0; break; }
    seen[index] = 1;
    char *item = ordered + i * width;
    memcpy(item, (char *)rows + index * width, width);
    if (i && compare(item - width, item) > 0) ok = 0;
  }
  if (ok) memcpy(rows, ordered, count * width);
  free(ordered);
  free(seen);
  free(ids);
  return ok;
}
/* Fixture discovery and bench packs share the same bytewise ordering. */
static inline void ny_read_sort_paths(char **paths, size_t count,
                                      int (*compare)(const void *, const void *)) {
  if (count < 2) return;
  FILE *batch = count <= 100000 ? ny_read_begin() : NULL;
  int ok = batch != NULL;
  for (size_t i = 0; ok && i < count; ++i)
    ok = paths[i] && ny_read_field(batch, paths[i]);
  if (!ok || !ny_read_order(batch, "path-order", paths, count, sizeof(*paths), compare))
    qsort(paths, count, sizeof(*paths), compare);
  if (batch) fclose(batch);
}
#endif
