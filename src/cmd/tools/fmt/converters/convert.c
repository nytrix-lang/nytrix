/*
 * Language-neutral converter dispatch and file I/O.
 */
#include "converter.h"
#include "cmd/tools/read.h"

#include <errno.h>
#ifndef _WIN32
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif
#include <stdio.h>

#define NY_CONVERT_MAX_BYTES (16u * 1024u * 1024u)
#include <stdlib.h>
#include <string.h>

void ny_convert_verified(const char *mode, const char *input, size_t len,
                         cny_sb_t *output) {
  if (!input || !output->len || len >= NY_READ_LIMIT ||
      output->len >= NY_READ_LIMIT || memchr(input, 0, len))
    return;
  FILE *batch = ny_read_begin();
  if (!batch)
    return;
  FILE *reference = tmpfile();
  if (reference) {
    if (fwrite(input, 1, len, batch) == len && fputc(0, batch) != EOF &&
        fwrite(output->data, 1, output->len, reference) == output->len &&
        fputc('\n', reference) != EOF) {
      char *text = ny_read_verified(batch, mode, reference);
      if (text) {
        free(output->data);
        output->data = text;
        output->cap = output->len + 1;
      }
    }
    fclose(reference);
  }
  fclose(batch);
}

static int ny_convert_read_file(const char *path, char **out, size_t *out_len) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return 0;
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return 0;
  }
  long end = ftell(f);
  if (end < 0 || end > NY_CONVERT_MAX_BYTES || fseek(f, 0, SEEK_SET) != 0) {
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
  if (got != len || fgetc(f) != EOF || ferror(f) || memchr(buf, 0, got)) {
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
#ifndef _WIN32
  struct stat st;
  int exists = lstat(path, &st) == 0;
  if ((!exists && errno != ENOENT) ||
      (exists && (!S_ISREG(st.st_mode) || st.st_nlink != 1 ||
                  st.st_uid != geteuid() || (st.st_mode & 07000) ||
                  access(path, W_OK) != 0)))
    return 0;
  size_t cap = strlen(path) + 32;
  char *tmp = malloc(cap);
  if (!tmp)
    return 0;
  snprintf(tmp, cap, "%s.ny-conv-XXXXXX", path);
  if (!mkdtemp(tmp)) {
    free(tmp);
    return 0;
  }
  size_t dir_len = strlen(tmp);
  strcpy(tmp + dir_len, "/output");
  int fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0666);
  FILE *f = fd < 0 ? NULL : fdopen(fd, "wb");
  int ok = 0;
  if (f) {
    ok = (!len || fwrite(data, 1, len, f) == len) && !fflush(f) &&
         (!exists || !fchmod(fd, st.st_mode & 0777));
    if (fclose(f))
      ok = 0;
    if (ok)
      ok = rename(tmp, path) == 0;
  } else if (fd >= 0) {
    close(fd);
  }
  if (!ok && fd >= 0)
    unlink(tmp);
  tmp[dir_len] = 0;
  rmdir(tmp);
  free(tmp);
  return ok;
#else
  FILE *f = fopen(path, "wb");
  if (!f)
    return 0;
  int ok = len == 0 || fwrite(data, 1, len, f) == len;
  if (fclose(f) != 0)
    ok = 0;
  return ok;
#endif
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
  if (len > NY_CONVERT_MAX_BYTES || memchr(src, 0, len)) {
    snprintf(result->diagnostic, sizeof(result->diagnostic),
             "expected text input up to 16 MiB");
    return 2;
  }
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
      if (!rc)
        ny_convert_verified("py2ny", src, len, &result->text);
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

#ifndef _WIN32
  struct stat input, output;
  if (!stat(input_path, &input) && !stat(output_path, &output) &&
      input.st_dev == output.st_dev && input.st_ino == output.st_ino) {
    snprintf(result->diagnostic, sizeof(result->diagnostic),
             "input and output refer to the same file");
    return 1;
  }
#endif
  char *src = NULL;
  size_t len = 0;
  if (!ny_convert_read_file(input_path, &src, &len)) {
    snprintf(result->diagnostic, sizeof(result->diagnostic),
             "failed to read %s as text up to 16 MiB", input_path);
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
   * Preserve the previous output whenever conversion reports an error.
   */
  if (rc != 0) {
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
    free(result->text.data);
    memset(&result->text, 0, sizeof(result->text));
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
