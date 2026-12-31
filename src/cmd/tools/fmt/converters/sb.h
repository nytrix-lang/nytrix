/* Growable NUL-terminated string builder shared by the source converters. */
#ifndef NY_FMT_CONVERTERS_SB_H
#define NY_FMT_CONVERTERS_SB_H

#include <stddef.h>

typedef struct {
  char *data;
  size_t len;
  size_t cap;
} cny_sb_t;

/* Accept worker output only when it matches the native emission. */
void ny_convert_verified(const char *mode, const char *input, size_t len,
                         cny_sb_t *output);

/* Appends a NUL-terminated string. */
void cny_sb_add(cny_sb_t *b, const char *s);

/* Appends exactly n bytes (which may contain NULs). */
void cny_sb_addn(cny_sb_t *b, const char *s, size_t n);

/* Resets the builder to empty without releasing its storage. */
void cny_sb_clear(cny_sb_t *b);

#endif
