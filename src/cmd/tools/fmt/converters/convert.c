/*
 * Language-neutral converter dispatch and file I/O.
 */
#include "converter.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int ny_convert_read_file(const char *path, char **out, size_t *out_len) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return 0;
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return 0;
  }
  long end = ftell(f);
  if (end < 0 || fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return 0;
  }
  size_t len = (size_t)end;
  char *buf = (char *)malloc(len + 1);
  if (!buf) {
    fclose(f);
    return 0;
  }
  size_t got = fread(buf, 1, len, f);
  if (got != len && ferror(f)) {
    free(buf);
    fclose(f);
    return 0;
  }
  buf[got] = 0;
  fclose(f);
  *out = buf;
  *out_len = got;
  return 1;
}

static int ny_convert_write_file(const char *path, const char *data,
                                 size_t len) {
  if (len > 0 && !data)
    return 0;
  FILE *f = fopen(path, "wb");
  if (!f)
    return 0;
  int ok = len == 0 || fwrite(data, 1, len, f) == len;
  if (fclose(f) != 0)
    ok = 0;
  return ok;
}

void ny_convert_result_init(NyConvertResult *result) {
  if (!result)
    return;
  memset(result, 0, sizeof(*result));
}

void ny_convert_result_free(NyConvertResult *result) {
  if (!result)
    return;
  free(result->text.data);
  memset(result, 0, sizeof(*result));
}

NyConvertTarget ny_convert_target_for_path(const char *path) {
  if (!path)
    return NY_CONVERT_TARGET_RAW;
  size_t len = strlen(path);
  if (len >= 4 && strcmp(path + len - 4, ".nyr") == 0)
    return NY_CONVERT_TARGET_NYR;
  if (len >= 3 && strcmp(path + len - 3, ".ny") == 0)
    return NY_CONVERT_TARGET_NY;
  return NY_CONVERT_TARGET_RAW;
}

const char *ny_convert_lang_name(NyConvertLang lang) {
  switch (lang) {
  case NY_CONVERT_LANG_C:
    return "c";
  case NY_CONVERT_LANG_PYTHON:
    return "python";
  }
  return "unknown";
}

int ny_convert_buffer(const NyConvertOptions *options, const char *src,
                      size_t len, NyConvertResult *result) {
  if (!options || !src || !result)
    return 2;
  ny_convert_result_init(result);
#ifndef NY_FMT_SYNTAX_ONLY
  const char *path = options->source_path ? options->source_path : "<input>";
#endif
  int rc = 2;
  if (options->lang == NY_CONVERT_LANG_C) {
    switch (options->target) {
    case NY_CONVERT_TARGET_NYR:
#ifdef NY_FMT_SYNTAX_ONLY
      snprintf(result->diagnostic, sizeof(result->diagnostic),
               "C to NYR conversion requires a build with the NYC frontend");
      break;
    case NY_CONVERT_TARGET_NY:
      cny_sb_add(&result->text, ";; C syntax converter -> Ny\nuse core\n\n");
      rc = cny_convert(src, len, &result->text);
      break;
#else
      rc = cny_convert_nyc_nyr(src, len, path, &result->text,
                               result->diagnostic, sizeof(result->diagnostic));
      break;
    case NY_CONVERT_TARGET_NY:
      rc = cny_convert_nyc_ny(src, len, path, &result->text,
                              result->diagnostic, sizeof(result->diagnostic));
      break;
#endif
    case NY_CONVERT_TARGET_AUTO:
    case NY_CONVERT_TARGET_RAW:
      rc = cny_convert(src, len, &result->text);
      break;
    }
  } else if (options->lang == NY_CONVERT_LANG_PYTHON) {
    if (options->target == NY_CONVERT_TARGET_NYR) {
      snprintf(result->diagnostic, sizeof(result->diagnostic),
               "Python cannot be converted directly to NYR");
      rc = 2;
    } else {
      rc = pny_convert(src, len, &result->text);
    }
  } else {
    snprintf(result->diagnostic, sizeof(result->diagnostic),
             "unknown source language");
  }
  result->unsupported = rc;
  return rc;
}

int ny_convert_file(const NyConvertOptions *options, const char *input_path,
                    const char *output_path, NyConvertResult *result) {
  if (!options || !input_path || !output_path || !result)
    return 2;
  ny_convert_result_init(result);

  char *src = NULL;
  size_t len = 0;
  if (!ny_convert_read_file(input_path, &src, &len)) {
    snprintf(result->diagnostic, sizeof(result->diagnostic),
             "failed to read %s", input_path);
    return 1;
  }

  NyConvertOptions local = *options;
  if (local.target == NY_CONVERT_TARGET_AUTO)
    local.target = ny_convert_target_for_path(output_path);
  /*
   * Python has no typed-NYR path; keep the historical text output.
   */
  if (local.lang == NY_CONVERT_LANG_PYTHON &&
      local.target == NY_CONVERT_TARGET_NYR)
    local.target = NY_CONVERT_TARGET_RAW;
  if (!local.source_path)
    local.source_path = input_path;

  NyConvertResult raw;
  ny_convert_result_init(&raw);
  int rc = ny_convert_buffer(&local, src, len, &raw);
  free(src);

  /*
   * Typed Ny/NYR output is only written when the whole source converted; the
   * raw syntax path intentionally keeps marker comments in the artifact.
   */
  if (rc != 0 && local.lang == NY_CONVERT_LANG_C &&
      (local.target == NY_CONVERT_TARGET_NY ||
       local.target == NY_CONVERT_TARGET_NYR)) {
    ny_convert_result_free(result);
    *result = raw;
    /*
     * Nothing was written; do not report a receipt for partial text.
     */
    free(result->text.data);
    result->text.data = NULL;
    result->text.len = 0;
    result->text.cap = 0;
    return rc;
  }

  if (local.target != NY_CONVERT_TARGET_NYR &&
      (local.lang == NY_CONVERT_LANG_PYTHON ||
       local.target == NY_CONVERT_TARGET_RAW)) {
    cny_sb_add(&result->text, local.lang == NY_CONVERT_LANG_C
                                  ? ";; Generated by ny-fmt --c2ny from "
                                  : ";; Generated by ny-fmt --py2ny from ");
    cny_sb_add(&result->text, input_path);
    cny_sb_add(&result->text, "\nuse core\n\n");
  }
  cny_sb_addn(&result->text, raw.text.data, raw.text.len);
  result->unsupported = raw.unsupported;
  memcpy(result->diagnostic, raw.diagnostic, sizeof(result->diagnostic));
  ny_convert_result_free(&raw);

  if (!ny_convert_write_file(output_path, result->text.data, result->text.len)) {
    snprintf(result->diagnostic, sizeof(result->diagnostic),
             "failed to write %s", output_path);
    ny_convert_result_free(result);
    return 1;
  }
  return rc;
}

int ny_convert_selftest(void) {
  int rc = ny_c2ny_selftest();
  if (rc != 0)
    return rc;
  return ny_py2ny_selftest();
}
