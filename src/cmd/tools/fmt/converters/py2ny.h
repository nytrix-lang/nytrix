/* Python source to Nytrix conversion entry points. */
#ifndef NY_FMT_CONVERTERS_PY2NY_H
#define NY_FMT_CONVERTERS_PY2NY_H

#include <stddef.h>

#include "sb.h"

/* Practical Python subset -> Nytrix text. Unsupported constructs are emitted
 * as `;; py2ny: unsupported:` markers and the return value is nonzero. */
int pny_convert(const char *src, size_t n, cny_sb_t *out);

int ny_py2ny_selftest(void);

#endif
