/*
 * Live reload for programs the native JIT runs: attach the JIT's swap to
 * the runtime's reload driver (runtime/hot.c), which watches the sources,
 * rebuilds in a child process and calls back here to link the new image
 * (nyr_hot_swap: state cells shared, function entries patched).
 */
#include "base/util.h"
#include "code/backend/lower/native.h"
#include "code/backend/lower/hot.h"
#include "code/backend/runtime/hot.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !defined(_WIN32) && defined(__x86_64__)
/*
 * Weak: the backend library also links into standalone test tools that
 * carry neither the runtime nor the pipeline; there hot reload stays off.
 */
extern void rt_hot_attach(const rt_hot_backend_t *backend)
    __attribute__((weak));
extern const nyr_runtime_services_t *ny_pipeline_runtime_services_get(void)
    __attribute__((weak));

static bool nyr_hot_swap_image(const char *image, size_t *patched, char *err,
                               size_t err_len) {
  bool ok = nyr_hot_swap(image, ny_pipeline_runtime_services_get());
  *patched = nyr_hot_patched();
  if (!ok)
    snprintf(err, err_len, "%s", nyr_hot_error());
  return ok;
}

void nyr_hot_arm(const char *cache_path) {
  static char base[4096];
  if (!cache_path || !*cache_path || !rt_hot_attach ||
      !ny_pipeline_runtime_services_get || !nyr_hot_live() ||
      getenv("NYTRIX_HOT_EMIT"))
    return;
  snprintf(base, sizeof(base), "%s", cache_path);
  rt_hot_backend_t backend = {.swap = nyr_hot_swap_image,
                              .each_function = nyr_hot_each_function,
                              .root = ny_src_root(),
                              .base = base};
  rt_hot_attach(&backend);
}
#else
void nyr_hot_arm(const char *cache_path) { (void)cache_path; }
#endif
