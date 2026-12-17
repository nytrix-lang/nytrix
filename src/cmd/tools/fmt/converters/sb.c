/*
 * Growable NUL-terminated string builder shared by the source converters.
 */
#include "sb.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static int cny_sb_grow(cny_sb_t *b, size_t need) {
  if (need <= b->cap)
    return 1;
  size_t nc = b->cap ? b->cap : 256;
  while (nc < need)
    nc *= 2;
  char *p = (char *)realloc(b->data, nc);
  if (!p)
    return 0;
  b->data = p;
  b->cap = nc;
  return 1;
}

void cny_sb_add(cny_sb_t *b, const char *s) {
  size_t n = strlen(s);
  if (cny_sb_grow(b, b->len + n + 1)) {
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = 0;
  }
}

void cny_sb_addn(cny_sb_t *b, const char *s, size_t n) {
  if (n >= SIZE_MAX / 2 - b->len)
    return;
  if (cny_sb_grow(b, b->len + n + 1)) {
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = 0;
  }
}

void cny_sb_clear(cny_sb_t *b) {
  if (b->data)
    b->data[0] = 0;
  b->len = 0;
}
