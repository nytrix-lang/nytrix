/*
 * Canonical environment-variable parsing, header-only so the compiler, the
 * tools and the embedded runtime share one definition. Reached through
 * base/common.h and base/util.h.
 *
 * A flag is false when unset or empty (then `fallback` applies), or when it
 * reads "0", "false", "off", "no" or "never" in any letter case. Every other
 * value is true. This resolves the old ny_env_truthy / ny_env_is_truthy split
 * ("never" and "False" used to disagree).
 */
#pragma once

#include <stdbool.h>
#include <stdlib.h>

static inline bool ny_env_ieq(const char *a, const char *b) {
  for (; *a && *b; ++a, ++b) {
    int x = (unsigned char)*a, y = (unsigned char)*b;
    if (x >= 'A' && x <= 'Z')
      x += 'a' - 'A';
    if (y >= 'A' && y <= 'Z')
      y += 'a' - 'A';
    if (x != y)
      return false;
  }
  return *a == *b;
}

/* Truthiness of a value already read from the environment. */
static inline bool ny_env_value_truthy(const char *v) {
  return v && *v && !ny_env_ieq(v, "0") && !ny_env_ieq(v, "false") && !ny_env_ieq(v, "off") &&
         !ny_env_ieq(v, "no") && !ny_env_ieq(v, "never");
}

/* NAME's flag value, or `fallback` when NAME is unset or empty. */
static inline bool ny_env_flag(const char *name, bool fallback) {
  const char *v = name && *name ? getenv(name) : NULL;
  return v && *v ? ny_env_value_truthy(v) : fallback;
}

/*
 * ny_env_flag read once per process into a caller-owned cache that starts
 * at -1: `static _Atomic int cache = -1;`. Racing first reads store the same
 * value, so the cache needs no lock.
 */
static inline bool ny_env_flag_cached(_Atomic int *cache, const char *name, bool fallback) {
  int c = *cache;
  if (c < 0) {
    c = ny_env_flag(name, fallback) ? 1 : 0;
    *cache = c;
  }
  return c != 0;
}

/* NAME as a double, or `fallback` when unset, empty or not a number. */
static inline double ny_env_double(const char *name, double fallback) {
  const char *v = name && *name ? getenv(name) : NULL;
  if (!v || !*v)
    return fallback;
  char *end = NULL;
  double x = strtod(v, &end);
  return end && end != v ? x : fallback;
}

/* NAME as an int clamped to i32, or `fallback` (defined in base/util.c). */
int ny_env_int(const char *name, int fallback);
