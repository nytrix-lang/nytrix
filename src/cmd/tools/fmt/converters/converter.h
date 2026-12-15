/* Language-neutral source conversion API.
 *
 * The converters are pure buffer transforms; file I/O and CLI receipts live in
 * convert.c so the same logic can be reused by ny-fmt, ny make, or a future
 * library front end.
 */
#ifndef NY_FMT_CONVERTERS_CONVERTER_H
#define NY_FMT_CONVERTERS_CONVERTER_H

#include <stddef.h>

#include "c2ny.h"
#include "py2ny.h"
#include "sb.h"

typedef enum {
  NY_CONVERT_LANG_C = 0,
  NY_CONVERT_LANG_PYTHON = 1
} NyConvertLang;

typedef enum {
  NY_CONVERT_TARGET_AUTO = 0, /* derive from the output path */
  NY_CONVERT_TARGET_NY,
  NY_CONVERT_TARGET_NYR,
  NY_CONVERT_TARGET_RAW
} NyConvertTarget;

typedef struct {
  NyConvertLang lang;
  NyConvertTarget target;
  const char *source_path; /* optional; used in diagnostics */
} NyConvertOptions;

typedef struct {
  cny_sb_t text;
  int unsupported; /* nonzero when marker comments were emitted */
  char diagnostic[2048];
} NyConvertResult;

void ny_convert_result_init(NyConvertResult *result);
void ny_convert_result_free(NyConvertResult *result);

/* Pure conversion: no file I/O and no stdout/stderr writes. */
int ny_convert_buffer(const NyConvertOptions *options, const char *src,
                      size_t len, NyConvertResult *result);

/* Reads input, converts, and writes output. Returns 0 on success, 1 on an
 * I/O or conversion failure, and 2 on an invalid request. */
int ny_convert_file(const NyConvertOptions *options, const char *input_path,
                    const char *output_path, NyConvertResult *result);

NyConvertTarget ny_convert_target_for_path(const char *path);
const char *ny_convert_lang_name(NyConvertLang lang);

int ny_convert_selftest(void);

#endif
