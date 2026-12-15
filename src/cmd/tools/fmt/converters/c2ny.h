/* C source to Nytrix/NYR conversion entry points. */
#ifndef NY_FMT_CONVERTERS_C2NY_H
#define NY_FMT_CONVERTERS_C2NY_H

#include <stddef.h>

#include "sb.h"

/* Practical C subset -> Nytrix text. Unsupported constructs are emitted as
 * `;; c2ny: unsupported:` markers and the return value is nonzero. */
int cny_convert(const char *src, size_t n, cny_sb_t *out);

/* C -> typed NYIR -> validated NYR text. Returns nonzero with a diagnostic
 * when the source cannot be represented faithfully. */
int cny_convert_nyc_nyr(const char *src, size_t n, const char *input_path,
                        cny_sb_t *out, char *err, size_t err_len);

/* C -> typed NYIR -> validated NYR -> Nytrix. Returns nonzero with a
 * diagnostic when the source cannot be represented faithfully. */
int cny_convert_nyc_ny(const char *src, size_t n, const char *input_path,
                       cny_sb_t *out, char *err, size_t err_len);

int ny_c2ny_selftest(void);

#endif
