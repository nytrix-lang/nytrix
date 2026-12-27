/* Live-swap backend interface for runtime hot reload (JIT and AOT images). */
#ifndef NY_RUNTIME_HOT_H
#define NY_RUNTIME_HOT_H

#include <stdbool.h>
#include <stddef.h>

/*
 * A live-swap backend. The native JIT attaches one (its image is not an ELF
 * file); an AOT executable needs none: the runtime links new code against
 * its own symbol table (runtime/hot.c).
 */
typedef struct {
  /* Link `<image>.obj` into this process and redirect every function. */
  bool (*swap)(const char *image, size_t *patched, char *err, size_t err_len);
  /* Each function symbol of the live program (watch list). */
  void (*each_function)(void (*fn)(const char *name, void *ud), void *ud);
  const char *root; /* source root: module files resolve under it */
  const char *base; /* rebuilt images land at <base>.hot.<pid>.<n>.obj */
} rt_hot_backend_t;

void rt_hot_attach(const rt_hot_backend_t *backend);

#endif
