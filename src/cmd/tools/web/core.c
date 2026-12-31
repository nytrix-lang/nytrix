/*
 * ny-doc core: manual generator, API-reference extraction, Markdown
 * rendering, and website builder shared by `ny doc` and `ny web`.
 */
#include "base/args.h"
#include "cmd/tools/read.h"
#include "base/strbuf.h"
#include "base/util.h"
#include "base/ui.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#ifdef __linux__
#include <linux/limits.h>
#endif
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif
#ifndef _WIN32
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/wait.h>
#else
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <windows.h>
#include <winsock2.h>
#endif

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

static int copy_file_bytes(const char *src, const char *dst) {
  FILE *in = fopen(src, "rb");
  if (!in)
    return 0;
  FILE *out = fopen(dst, "wb");
  if (!out) {
    fclose(in);
    return 0;
  }
  char buf[8192];
  int ok = 1;
  for (;;) {
    size_t n = fread(buf, 1, sizeof(buf), in);
    if (n > 0 && fwrite(buf, 1, n, out) != n) {
      ok = 0;
      break;
    }
    if (n < sizeof(buf)) {
      if (ferror(in))
        ok = 0;
      break;
    }
  }
  if (fclose(out) != 0)
    ok = 0;
  fclose(in);
  return ok;
}

static int join_path(char *out, size_t out_n, const char *a, const char *b);

/*
 * Validate and normalize a relative output path. Unsafe paths are rejected
 * rather than rewritten so publication cannot escape its destination.
 */
static char *web_relative_path_c(const char *value) {
  if (!value || !*value)
    return NULL;
  size_t len = strlen(value);
  if (len == 0 || len >= 4096)
    return NULL;
  if (value[0] == '/' || value[0] == '\\' || value[len - 1] == '/' ||
      value[len - 1] == '\\')
    return NULL;
  char *out = (char *)malloc(len + 1);
  if (!out)
    return NULL;
  size_t used = 0;
  int pending = 0;
  for (size_t i = 0; i < len; i++) {
    unsigned char c = (unsigned char)value[i];
    if (c == '\\')
      c = '/';
    if (c < 32 || c == 127) {
      free(out);
      return NULL;
    }
    if (c == '/') {
      if (used > 0)
        pending = 1;
      continue;
    }
    if (pending) {
      if (used + 1 >= 4096) {
        free(out);
        return NULL;
      }
      out[used++] = '/';
      pending = 0;
    }
    if (used + 1 >= 4096) {
      free(out);
      return NULL;
    }
    out[used++] = (char)c;
  }
  out[used] = '\0';
  if (used == 0) {
    free(out);
    return NULL;
  }
  char *component = out;
  while (*component) {
    char *slash = strchr(component, '/');
    size_t n = slash ? (size_t)(slash - component) : strlen(component);
    if ((n == 1 && component[0] == '.') ||
        (n == 2 && component[0] == '.' && component[1] == '.')) {
      free(out);
      return NULL;
    }
    if (!slash)
      break;
    component = slash + 1;
  }
  return out;
}

static int web_cmp_cstr(const void *a, const void *b) {
  const char *sa = *(const char *const *)a;
  const char *sb = *(const char *const *)b;
  return strcmp(sa, sb);
}

/*
 * Planner modes validate and sort relative paths; C keeps the fallback and
 * only uses the exact worker bytes it can verify against the native plan.
 */
static int web_relative_plan(const char *mode, const char **items,
                             size_t count, char ***out_items,
                             size_t *out_n);

typedef struct {
  char **items;
  size_t len;
  size_t cap;
} web_rel_paths_t;

static int web_rel_push(web_rel_paths_t *list, const char *rel) {
  if (!list || !rel || list->len >= 100000)
    return 0;
  if (list->len == list->cap) {
    size_t next = list->cap ? list->cap * 2 : 32;
    if (next > 100000)
      next = 100000;
    char **items = (char **)realloc(list->items, next * sizeof(*items));
    if (!items)
      return 0;
    list->items = items;
    list->cap = next;
  }
  list->items[list->len] = strdup(rel);
  if (!list->items[list->len])
    return 0;
  list->len++;
  return 1;
}

static int web_collect_relative_files(const char *src_dir, const char *rel,
                                      const char *skip_name,
                                      const char *skip_dir, int depth,
                                      web_rel_paths_t *list) {
  if (depth > 128) return 0;
  char dir[PATH_MAX];
  if (rel && *rel) {
    if (!join_path(dir, sizeof(dir), src_dir, rel))
      return 0;
  } else {
    snprintf(dir, sizeof(dir), "%s", src_dir);
  }
  DIR *d = opendir(dir);
  if (!d)
    return 0;
  int ok = 1;
  struct dirent *ent;
  while (ok && (ent = readdir(d)) != NULL) {
    if (ent->d_name[0] == '.')
      continue;
    if (skip_name && strcmp(ent->d_name, skip_name) == 0)
      continue;
    /*
     * Generated chapters are published atomically, never copied in place.
     */
    if (depth == 0 && skip_dir && strcmp(ent->d_name, skip_dir) == 0)
      continue;
    char child_rel[PATH_MAX], child_src[PATH_MAX];
    if (rel && *rel) {
      if (!join_path(child_rel, sizeof(child_rel), rel, ent->d_name)) { ok = 0; break; }
    } else if (!join_path(child_rel, sizeof(child_rel), ".", ent->d_name)) {
      ok = 0; break;
    }
    const char *clean_rel = child_rel;
    while (clean_rel[0] == '.' && clean_rel[1] == '/')
      clean_rel += 2;
    if (!join_path(child_src, sizeof(child_src), dir, ent->d_name)) { ok = 0; break; }
    struct stat st;
    if (lstat(child_src, &st) != 0 || S_ISLNK(st.st_mode)) {
      ok = 0;
      break;
    }
    if (S_ISDIR(st.st_mode)) {
      if (!web_collect_relative_files(src_dir, clean_rel, skip_name, NULL,
                                      depth + 1, list))
        ok = 0;
    } else if (S_ISREG(st.st_mode)) {
      if (!web_rel_push(list, clean_rel))
        ok = 0;
    }
  }
  closedir(d);
  return ok;
}

static int copy_regular_files_in_dir(const char *src_dir, const char *dst_dir,
                                     const char *skip_name, const char *skip_dir) {
  if (!ny_mkdir_p(dst_dir))
    return 0;
  web_rel_paths_t list = {0};
  if (!web_collect_relative_files(src_dir, NULL, skip_name, skip_dir, 0,
                                  &list)) {
    for (size_t i = 0; i < list.len; i++)
      free(list.items[i]);
    free(list.items);
    return 0;
  }
  if (!list.len) {
    free(list.items);
    return 1;
  }
  char **planned = NULL;
  size_t planned_n = 0;
  int ok = web_relative_plan("doc-asset-plan", (const char **)list.items,
                             list.len, &planned, &planned_n);
  for (size_t i = 0; ok && i < planned_n; i++) {
    char src[PATH_MAX], dst[PATH_MAX];
    if (!join_path(src, sizeof(src), src_dir, planned[i]) ||
        !join_path(dst, sizeof(dst), dst_dir, planned[i])) {
      ok = 0;
      break;
    }
    char *slash = strrchr(dst, '/');
    if (slash) {
      *slash = '\0';
      if (!ny_mkdir_p(dst))
        ok = 0;
      *slash = '/';
    }
    if (ok && !copy_file_bytes(src, dst))
      ok = 0;
  }
  if (planned)
    for (size_t i = 0; i < planned_n; i++)
      free(planned[i]);
  free(planned);
  for (size_t i = 0; i < list.len; i++)
    free(list.items[i]);
  free(list.items);
  return ok;
}

static int web_manifest_walk(const char *base, const char *rel,
                             web_rel_paths_t *list) {
  char dir[PATH_MAX];
  if (rel && *rel) {
    if (!join_path(dir, sizeof(dir), base, rel))
      return 0;
  } else {
    snprintf(dir, sizeof(dir), "%s", base);
  }
  DIR *d = opendir(dir);
  if (!d)
    return 0;
  int ok = 1;
  struct dirent *ent;
  while (ok && (ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
      continue;
    char child[PATH_MAX], child_rel[PATH_MAX];
    if (!join_path(child, sizeof(child), dir, ent->d_name)) { ok = 0; break; }
    if (rel && *rel) {
      if (!join_path(child_rel, sizeof(child_rel), rel, ent->d_name)) { ok = 0; break; }
    } else if (!join_path(child_rel, sizeof(child_rel), ".", ent->d_name)) {
      ok = 0; break;
    }
    const char *clean = child_rel;
    while (clean[0] == '.' && clean[1] == '/')
      clean += 2;
    struct stat st;
    if (lstat(child, &st) != 0)
      ok = 0;
    else if (S_ISDIR(st.st_mode))
      ok = web_manifest_walk(base, clean, list);
    else if (S_ISREG(st.st_mode))
      ok = web_rel_push(list, clean);
    else
      ok = 0;
  }
  closedir(d);
  return ok;
}

/*
 * Validate the complete staged tree before it can replace an output dir.
 */
static int web_validate_publication(const char *stage_dir) {
  web_rel_paths_t list = {0};
  int ok = web_manifest_walk(stage_dir, NULL, &list) && list.len > 0;
  if (ok) {
    char **planned = NULL;
    size_t planned_n = 0;
    ok = web_relative_plan("doc-publish-plan", (const char **)list.items,
                           list.len, &planned, &planned_n);
    if (planned)
      for (size_t i = 0; i < planned_n; i++)
        free(planned[i]);
    free(planned);
  }
  for (size_t i = 0; i < list.len; i++)
    free(list.items[i]);
  free(list.items);
  return ok;
}

static int join_path(char *out, size_t out_n, const char *a, const char *b) {
  size_t al = strlen(a), bl = strlen(b);
  int need_slash = al > 0 && a[al - 1] != '/';
  if (al + (size_t)need_slash + bl + 1 > out_n)
    return 0;
  memmove(out, a, al);
  size_t p = al;
  if (need_slash)
    out[p++] = '/';
  memmove(out + p, b, bl);
  out[p + bl] = '\0';
  return 1;
}

static int path_is_dir(const char *path) {
  struct stat st;
  return path && *path && stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

static int path_has_suffix(const char *path, const char *suffix) {
  return ny_has_suffix(path, suffix) ? 1 : 0;
}

static void abs_path_for_display(char *out, size_t out_n, const char *path) {
  if (!out || out_n == 0)
    return;
  out[0] = '\0';
  if (!path || !*path)
    return;
  if (path[0] == '/') {
    snprintf(out, out_n, "%s", path);
    return;
  }
  char cwd[PATH_MAX];
  if (getcwd(cwd, sizeof(cwd)) && join_path(out, out_n, cwd, path))
    return;
  snprintf(out, out_n, "%s", path);
}

static int has_web_assets(const char *root) {
  char probe[PATH_MAX];
  return join_path(probe, sizeof(probe), root, "etc/assets/website/web.html") &&
         ny_path_readable(probe);
}

static const char *find_cwd_share_root(void) {
  static char root[PATH_MAX];
  char cur[PATH_MAX];
  if (!getcwd(cur, sizeof(cur)))
    return NULL;
  for (;;) {
    if (has_web_assets(cur)) {
      snprintf(root, sizeof(root), "%s", cur);
      return root;
    }
    char *slash = strrchr(cur, '/');
    if (!slash || slash == cur)
      break;
    *slash = '\0';
  }
  return NULL;
}

static const char *nyt_web_executable_path(void) {
  static char path[PATH_MAX];
  if (path[0])
    return path;
#ifdef _WIN32
  DWORD len = GetModuleFileNameA(NULL, path, sizeof(path));
  if (len > 0 && len < sizeof(path)) {
    path[len] = '\0';
    return path;
  }
#elif defined(__APPLE__)
  uint32_t size = (uint32_t)sizeof(path);
  if (_NSGetExecutablePath(path, &size) == 0)
    return path;
#else
  ssize_t len = readlink("/proc/self/exe", path, sizeof(path) - 1);
  if (len >= 0) {
    path[len] = '\0';
    return path;
  }
#endif
  return NULL;
}

static const char *find_nytrix_share_root(void) {
  static char root[PATH_MAX];
  if (root[0])
    return root;
  const char *envs[] = {getenv("NYTRIX_SHARE_ROOT"), getenv("NYTRIX_ROOT")};
  for (size_t i = 0; i < sizeof(envs) / sizeof(envs[0]); i++) {
    const char *env = envs[i];
    if (env && *env && has_web_assets(env)) {
      snprintf(root, sizeof(root), "%s", env);
      return root;
    }
  }
  const char *cwd_root = find_cwd_share_root();
  if (cwd_root && *cwd_root) {
    snprintf(root, sizeof(root), "%s", cwd_root);
    return root;
  }
  {
    const char *resolved_exe = nyt_web_executable_path();
    if (resolved_exe && *resolved_exe) {
      char exe_path[PATH_MAX];
      snprintf(exe_path, sizeof(exe_path), "%s", resolved_exe);
      char *slash = strrchr(exe_path, '/');
#ifdef _WIN32
      char *backslash = strrchr(exe_path, '\\');
      if (!slash || (backslash && backslash > slash))
        slash = backslash;
#endif
      if (slash) {
        *slash = '\0';
        const char *suffixes[] = {"../share/nytrix", "../../share/nytrix",
                                  "../.."};
        for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); i++) {
          char cand[PATH_MAX];
          if (join_path(cand, sizeof(cand), exe_path, suffixes[i]) &&
              has_web_assets(cand)) {
            snprintf(root, sizeof(root), "%s", cand);
            return root;
          }
        }
      }
    }
  }
  const char *system_roots[] = {
      "/usr/share/nytrix",          "/usr/local/share/nytrix",
      "/opt/nytrix/share/nytrix",   "/opt/nytrix/share",
      "/opt/homebrew/share/nytrix",
  };
  for (size_t i = 0; i < sizeof(system_roots) / sizeof(system_roots[0]); i++) {
    if (!has_web_assets(system_roots[i]))
      continue;
    snprintf(root, sizeof(root), "%s", system_roots[i]);
    return root;
  }
  return NULL;
}

typedef ny_strbuf_t sb_t;

static int sb_addn(sb_t *sb, const char *s, size_t n) {
  return ny_strbuf_append_n(sb, s, n) ? 1 : 0;
}

static int sb_add(sb_t *sb, const char *s) { return sb_addn(sb, s, strlen(s)); }
static void sb_add_xml_escaped(sb_t *sb, const char *s);

#define NYT_OG_W 1200
#define NYT_OG_H 630

static char *file_data_uri_from_file(const char *path, const char *mime) {
  size_t n = 0;
  char *raw = ny_read_file_raw(path, &n);
  if (!raw)
    return NULL;
  static const char table[] =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  sb_t out = {0};
  sb_add(&out, "data:");
  sb_add(&out, mime && *mime ? mime : "application/octet-stream");
  sb_add(&out, ";base64,");
  for (size_t i = 0; i < n; i += 3) {
    unsigned int a = (unsigned char)raw[i];
    unsigned int b = i + 1 < n ? (unsigned char)raw[i + 1] : 0;
    unsigned int c = i + 2 < n ? (unsigned char)raw[i + 2] : 0;
    char enc[4];
    enc[0] = table[(a >> 2) & 63];
    enc[1] = table[((a & 3) << 4) | ((b >> 4) & 15)];
    enc[2] = i + 1 < n ? table[((b & 15) << 2) | ((c >> 6) & 3)] : '=';
    enc[3] = i + 2 < n ? table[c & 63] : '=';
    sb_addn(&out, enc, sizeof(enc));
  }
  free(raw);
  return out.data;
}

static char *svg_data_uri_from_file(const char *path) {
  return file_data_uri_from_file(path, "image/svg+xml");
}

static int run_doc_tool_with_fontconfig(char *const argv[],
                                        const char *fontconfig_file) {
#ifdef _WIN32
  if (fontconfig_file && *fontconfig_file)
    ny_setenv("FONTCONFIG_FILE", fontconfig_file, 1);
  intptr_t rc = _spawnvp(_P_WAIT, argv[0], (const char *const *)argv);
  return rc == 0;
#else
  pid_t pid = fork();
  if (pid < 0)
    return 0;
  if (pid == 0) {
    if (fontconfig_file && *fontconfig_file)
      setenv("FONTCONFIG_FILE", fontconfig_file, 1);
    execvp(argv[0], argv);
    _exit(127);
  }
  int status = 0;
  while (waitpid(pid, &status, 0) < 0) {
    if (errno != EINTR)
      return 0;
  }
  return WIFEXITED(status) && WEXITSTATUS(status) == 0;
#endif
}

static int dirname_into(char *out, size_t out_n, const char *path) {
  if (!out || !out_n || !path || !*path)
    return 0;
  snprintf(out, out_n, "%s", path);
  char *slash = strrchr(out, '/');
  char *backslash = strrchr(out, '\\');
  if (!slash || (backslash && backslash > slash))
    slash = backslash;
  if (!slash) {
    snprintf(out, out_n, ".");
    return 1;
  }
  if (slash == out)
    slash[1] = '\0';
  else
    *slash = '\0';
  return 1;
}

static int write_og_fontconfig(const char *path, const char *font_path) {
  if (!font_path || !ny_path_readable(font_path))
    return 0;
  char font_dir[PATH_MAX];
  if (!dirname_into(font_dir, sizeof(font_dir), font_path))
    return 0;
  sb_t xml = {0};
  sb_add(&xml,
         "<?xml version=\"1.0\"?>\n"
         "<!DOCTYPE fontconfig SYSTEM \"urn:fontconfig:fonts.dtd\">\n"
         "<fontconfig>\n"
         "  <include ignore_missing=\"yes\">/etc/fonts/fonts.conf</include>\n"
         "  <dir>");
  sb_add_xml_escaped(&xml, font_dir);
  sb_add(&xml, "</dir>\n</fontconfig>\n");
  int ok = xml.data && ny_write_file(path, xml.data, strlen(xml.data)) == 0;
  free(xml.data);
  return ok;
}

static int generate_website_og_png(const char *svg_path, const char *png_path,
                                   const char *font_path) {
  unlink(png_path);
  char fontconfig_path[PATH_MAX];
  int has_fontconfig = 0;
  if (font_path && *font_path &&
      snprintf(fontconfig_path, sizeof(fontconfig_path), "%s.fonts.conf",
               png_path) < (int)sizeof(fontconfig_path)) {
    has_fontconfig = write_og_fontconfig(fontconfig_path, font_path);
  }
  char *rsvg[] = {"rsvg-convert",
                  "-w",
                  "1200",
                  "-h",
                  "630",
                  "-f",
                  "png",
                  "-o",
                  (char *)png_path,
                  (char *)svg_path,
                  NULL};
  if (run_doc_tool_with_fontconfig(rsvg,
                                   has_fontconfig ? fontconfig_path : NULL) &&
      ny_path_readable(png_path))
    return 1;

  char *magick[] = {"magick",    (char *)svg_path, "-resize",
                    "1200x630!", (char *)png_path, NULL};
  if (run_doc_tool_with_fontconfig(magick,
                                   has_fontconfig ? fontconfig_path : NULL) &&
      ny_path_readable(png_path))
    return 1;

  char *convert[] = {"convert",   (char *)svg_path, "-resize",
                     "1200x630!", (char *)png_path, NULL};
  if (run_doc_tool_with_fontconfig(convert,
                                   has_fontconfig ? fontconfig_path : NULL) &&
      ny_path_readable(png_path))
    return 1;
  return 0;
}

static int generate_website_og_svg(const char *path, const char *logo_path,
                                   const char *favicon_path,
                                   const char *mono_font_path,
                                   const char *display_font_path, int modules,
                                   int symbols, int files) {
  (void)modules;
  (void)symbols;
  (void)files;
  char *logo_uri = svg_data_uri_from_file(logo_path);
  char *favicon_uri = svg_data_uri_from_file(favicon_path);
  char *mono_font_uri =
      mono_font_path && ny_path_readable(mono_font_path)
          ? file_data_uri_from_file(mono_font_path, "font/ttf")
          : NULL;
  char *display_font_uri =
      display_font_path && ny_path_readable(display_font_path)
          ? file_data_uri_from_file(display_font_path, "font/ttf")
          : NULL;
  if (!logo_uri || !favicon_uri) {
    free(logo_uri);
    free(favicon_uri);
    free(mono_font_uri);
    free(display_font_uri);
    return 0;
  }
  sb_t svg = {0};
  sb_add(&svg, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1200\" "
               "height=\"630\" viewBox=\"0 0 1200 630\" role=\"img\" "
               "aria-label=\"Nytrix\">\n"
               "  <defs>\n"
               "    <style><![CDATA[\n");
  if (mono_font_uri) {
    sb_add(&svg, "      @font-face{font-family:'NyOGMono';src:url(");
    sb_add(&svg, mono_font_uri);
    sb_add(&svg, ") format('truetype');font-weight:400 900;}\n");
  }
  if (display_font_uri) {
    sb_add(&svg, "      @font-face{font-family:'NyOGDisplay';src:url(");
    sb_add(&svg, display_font_uri);
    sb_add(&svg, ") format('truetype');font-weight:400;}\n");
  }
  sb_add(
      &svg,
      "    ]]></style>\n"
      "    <linearGradient id=\"rule\" x1=\"0\" y1=\"0\" x2=\"1\" y2=\"0\">\n"
      "      <stop offset=\"0\" stop-color=\"#8ccfff\"/>\n"
      "      <stop offset=\"0.48\" stop-color=\"#b8b0ff\"/>\n"
      "      <stop offset=\"1\" stop-color=\"#8bdc9a\"/>\n"
      "    </linearGradient>\n"
      "    <pattern id=\"checker\" width=\"48\" height=\"48\" "
      "patternUnits=\"userSpaceOnUse\">\n"
      "      <rect width=\"48\" height=\"48\" fill=\"#000\"/>\n"
      "      <path d=\"M0 0h24v24H0zM24 24h24v24H24z\" fill=\"#040405\" "
      "opacity=\"0.62\"/>\n"
      "      <path d=\"M24 0h24v24H24zM0 24h24v24H0z\" fill=\"#010102\" "
      "opacity=\"0.72\"/>\n"
      "      <path d=\"M47.5 0v48M0 47.5h48\" stroke=\"#b6a0ff\" "
      "stroke-width=\"1\" opacity=\"0.035\"/>\n"
      "    </pattern>\n"
      "  </defs>\n"
      "  <rect width=\"1200\" height=\"630\" fill=\"#000\"/>\n"
      "  <rect width=\"1200\" height=\"630\" fill=\"url(#checker)\" "
      "opacity=\"0.72\"/>\n"
      "  <path d=\"M0 0h1200v630H0z\" fill=\"#000\" opacity=\"0.36\"/>\n"
      "  <path d=\"M84 548h1040\" stroke=\"#202433\" stroke-width=\"1.5\"/>\n"
      "  <image x=\"70\" y=\"113\" width=\"90\" height=\"90\" "
      "preserveAspectRatio=\"xMidYMid meet\" href=\"");
  sb_add(&svg, favicon_uri);
  sb_add(&svg, "\"/>\n"
               "  <image x=\"168\" y=\"113\" width=\"106\" height=\"106\" "
               "preserveAspectRatio=\"xMidYMid meet\" href=\"");
  sb_add(&svg, logo_uri);
  sb_add(
      &svg,
      "\"/>\n"
      "  <g font-family=\"NyOGDisplay, Quantico, Inter, DejaVu Sans, Arial, "
      "sans-serif\">\n"
      "    <text x=\"257\" y=\"197\" fill=\"#f6f7fb\" "
      "font-family=\"NyOGDisplay, Quantico, Inter, DejaVu Sans, Arial, "
      "sans-serif\" font-size=\"76\" font-weight=\"400\">ytrix</text>\n"
      "    <text x=\"84\" y=\"258\" fill=\"#f0f1f5\" font-size=\"36\" "
      "font-weight=\"400\">Think freely.</text>\n"
      "    <text x=\"84\" y=\"298\" fill=\"#b9bdc8\" font-size=\"25\" "
      "font-weight=\"400\">Native. Explicit. Comptime. Cross-platform.</text>\n"
      "  </g>\n"
      "  <g font-family=\"NyOGMono, JetBrains Mono, DejaVu Sans Mono, "
      "Consolas, monospace\">\n"
      "    <rect x=\"72\" y=\"330\" width=\"1052\" height=\"150\" "
      "fill=\"#010102\" stroke=\"#202433\"/>\n"
      "    <path d=\"M72 361h1052\" stroke=\"#151823\" stroke-width=\"1\"/>\n"
      "    <text x=\"80\" y=\"350\" fill=\"#77717f\" font-size=\"13\" "
      "font-weight=\"700\" letter-spacing=\"2\">NYTRIX</text>\n"
      "    <text x=\"80\" y=\"382\" xml:space=\"preserve\" font-size=\"19\" "
      "font-weight=\"720\"><tspan fill=\"#b6a0ff\" "
      "font-weight=\"760\">use</tspan><tspan fill=\"#aebdff\"> "
      "core</tspan></text>\n"
      "    <text x=\"80\" y=\"410\" xml:space=\"preserve\" font-size=\"19\" "
      "font-weight=\"720\"><tspan fill=\"#b6a0ff\" "
      "font-weight=\"760\">fn</tspan><tspan fill=\"#d1c2ff\"> "
      "area</tspan><tspan fill=\"#85808d\" font-weight=\"700\">(</tspan><tspan "
      "fill=\"#bcaaff\">int</tspan><tspan fill=\"#eeeeef\"> w</tspan><tspan "
      "fill=\"#85808d\" font-weight=\"700\">, </tspan><tspan "
      "fill=\"#bcaaff\">int</tspan><tspan fill=\"#eeeeef\"> h</tspan><tspan "
      "fill=\"#85808d\" font-weight=\"700\">) </tspan><tspan "
      "fill=\"#bcaaff\">int</tspan><tspan fill=\"#85808d\" "
      "font-weight=\"700\"> {</tspan><tspan fill=\"#b6a0ff\" "
      "font-weight=\"760\"> return</tspan><tspan fill=\"#eeeeef\"> "
      "w</tspan><tspan fill=\"#c4bed2\"> *</tspan><tspan fill=\"#eeeeef\"> "
      "h</tspan><tspan fill=\"#85808d\" font-weight=\"700\"> }</tspan></text>\n"
      "    <text x=\"80\" y=\"438\" xml:space=\"preserve\" font-size=\"19\" "
      "font-weight=\"720\"><tspan fill=\"#b6a0ff\" "
      "font-weight=\"760\">def</tspan><tspan fill=\"#eeeeef\"> "
      "pixels</tspan><tspan fill=\"#c4bed2\"> =</tspan><tspan "
      "fill=\"#d1c2ff\"> area</tspan><tspan fill=\"#85808d\" "
      "font-weight=\"700\">(</tspan><tspan fill=\"#c9b6ff\">12</tspan><tspan "
      "fill=\"#85808d\" font-weight=\"700\">, </tspan><tspan "
      "fill=\"#c9b6ff\">8</tspan><tspan fill=\"#85808d\" "
      "font-weight=\"700\">)</tspan></text>\n"
      "    <text x=\"80\" y=\"466\" xml:space=\"preserve\" font-size=\"19\" "
      "font-weight=\"720\"><tspan fill=\"#e4ddff\">print</tspan><tspan "
      "fill=\"#85808d\" font-weight=\"700\">(</tspan><tspan "
      "fill=\"#eeeeef\">pixels</tspan><tspan fill=\"#85808d\" "
      "font-weight=\"700\">)</tspan></text>\n"
      "  </g>\n"
      "  <g font-family=\"NyOGDisplay, Quantico, Inter, DejaVu Sans, Arial, "
      "sans-serif\" font-size=\"21\" font-weight=\"400\">\n"
      "    <text x=\"84\" y=\"584\" fill=\"#858a96\">nytrix.org</text>\n"
      "    <text x=\"798\" y=\"584\" fill=\"#858a96\">learn / spec / changelog "
      "/ API</text>\n"
      "  </g>\n"
      "</svg>\n");
  free(logo_uri);
  free(favicon_uri);
  free(mono_font_uri);
  free(display_font_uri);
  if (!svg.data)
    return 0;
  int ok = ny_write_file(path, svg.data, svg.data ? strlen(svg.data) : 0) == 0;
  free(svg.data);
  return ok;
}

static int generate_website_og_assets(
    const char *svg_path, const char *png_path, const char *logo_path,
    const char *favicon_path, const char *mono_font_path,
    const char *display_font_path, int modules, int symbols, int files) {
  return generate_website_og_svg(svg_path, logo_path, favicon_path,
                                 mono_font_path, display_font_path, modules,
                                 symbols, files) &&
         generate_website_og_png(svg_path, png_path, display_font_path);
}

static int sb_add_json_strn(sb_t *sb, const char *s, size_t n) {
  if (!sb_add(sb, "\""))
    return 0;
  if (!s)
    n = 0;
  for (size_t i = 0; i < n; i++) {
    char escaped[7];
    size_t escaped_len = ny_json_escape_byte((unsigned char)s[i], escaped);
    if (!sb_addn(sb, escaped, escaped_len))
      return 0;
  }
  return sb_add(sb, "\"");
}

static int sb_add_json_str(sb_t *sb, const char *s) {
  return sb_add_json_strn(sb, s ? s : "", s ? strlen(s) : 0);
}

/*
 * JSON embedded in a script element must not contain literal '<' bytes.
 * HTML tokenization happens before JS/JSON parsing, even inside strings.
 * Escape only at the HTML boundary so other JSON consumers see unchanged
 * data and browsers recover the original source text when parsing it.
 */
static int sb_add_script_json(sb_t *sb, const char *json) {
  const char *lt;
  while ((lt = strchr(json, '<')) != NULL) {
    if (!sb_addn(sb, json, (size_t)(lt - json)) ||
        !sb_add(sb, "\\u003c"))
      return 0;
    json = lt + 1;
  }
  return sb_add(sb, json);
}

static int sb_add_script_json_str(sb_t *sb, const char *s) {
  sb_t json = {0};
  int ok = sb_add_json_str(&json, s) && sb_add_script_json(sb, json.data);
  free(json.data);
  return ok;
}

static char *strndup0(const char *s, size_t n) {
  char *p = (char *)malloc(n + 1);
  if (!p)
    return NULL;
  memmove(p, s, n);
  p[n] = '\0';
  return p;
}

static int web_relative_plan(const char *mode, const char **items,
                             size_t count, char ***out_items,
                             size_t *out_n) {
  if (out_items)
    *out_items = NULL;
  if (out_n)
    *out_n = 0;
  if (!count) return 1;
  if (!items || count > 100000)
    return 0;
  char **planned = (char **)calloc(count, sizeof(*planned));
  if (!planned)
    return 0;
  int ok = 1;
  for (size_t i = 0; ok && i < count; i++) {
    planned[i] = web_relative_path_c(items[i]);
    if (!planned[i])
      ok = 0;
  }
  if (ok) {
    qsort(planned, count, sizeof(*planned), web_cmp_cstr);
    for (size_t i = 1; ok && i < count; i++)
      if (strcmp(planned[i - 1], planned[i]) == 0)
        ok = 0;
  }
  if (!ok) {
    for (size_t i = 0; i < count; i++)
      free(planned[i]);
    free(planned);
    return 0;
  }
  sb_t reference = {0};
  ok = sb_add(&reference, "1\n");
  for (size_t i = 0; ok && i < count; i++)
    ok = sb_add(&reference, planned[i]) && sb_add(&reference, "\n");
  FILE *batch = ny_read_begin();
  if (batch && ok) {
    int wrote = 1;
    for (size_t i = 0; wrote && i < count; i++)
      wrote = ny_read_field(batch, items[i]);
    if (wrote) {
      FILE *ref = tmpfile();
      if (ref) {
        if (fwrite(reference.data, 1, reference.len, ref) == reference.len) {
          char *validated = ny_read_verified(batch, mode, ref);
          if (validated) {
            /*
             * Use the validated worker plan instead of the native order.
             */
            char **replaced = (char **)calloc(count, sizeof(*replaced));
            int parsed = replaced != NULL;
            const char *p = validated;
            if (strncmp(p, "1\n", 2) != 0)
              parsed = 0;
            p += parsed ? 2 : 0;
            for (size_t i = 0; parsed && i < count; i++) {
              const char *end = strchr(p, '\n');
              if ((i + 1 < count) != (end != NULL))
                parsed = 0;
              else {
                size_t n = end ? (size_t)(end - p) : strlen(p);
                replaced[i] = strndup0(p, n);
                if (!replaced[i])
                  parsed = 0;
                p += n + (end ? 1 : 0);
              }
            }
            if (parsed && *p == '\0') {
              for (size_t i = 0; i < count; i++)
                free(planned[i]);
              free(planned);
              planned = replaced;
            } else {
              for (size_t i = 0; replaced && i < count; i++)
                free(replaced[i]);
              free(replaced);
            }
          }
          free(validated);
        }
        fclose(ref);
      }
    }
    fclose(batch);
  }
  free(reference.data);
  if (out_items)
    *out_items = planned;
  else
    for (size_t i = 0; i < count; i++)
      free(planned[i]);
  if (out_items && out_n)
    *out_n = count;
  return 1;
}

static int starts_with_at(const char *s, size_t pos, const char *prefix) {
  return strncmp(s + pos, prefix, strlen(prefix)) == 0;
}

static int ny_brace_depth_at(const char *s, size_t pos);

static int is_ident_ch(int c) {
  return isalnum((unsigned char)c) || c == '_' || c == '.' || c == ':';
}

static int is_line_decl_at(const char *s, size_t pos, const char *prefix) {
  if (!starts_with_at(s, pos, prefix))
    return 0;
  size_t line_start = pos;
  while (line_start && s[line_start - 1] != '\n')
    line_start--;
  for (size_t i = line_start; i < pos; i++)
    if (s[i] != ' ' && s[i] != '\t')
      return 0;
  return ny_brace_depth_at(s, pos) == 0;
}

static char *trim_copy(const char *s, size_t n) {
  while (n && isspace((unsigned char)*s)) {
    s++;
    n--;
  }
  while (n && isspace((unsigned char)s[n - 1]))
    n--;
  return strndup0(s, n);
}

static char *sanitize_id(const char *name) {
  char *out = strdup(name ? name : "");
  if (!out)
    return NULL;
  for (char *p = out; *p; p++)
    if (!isalnum((unsigned char)*p) && *p != '_')
      *p = '_';
  return out;
}

static int seen_cstr(char **items, int n, const char *needle) {
  for (int i = 0; i < n; i++)
    if (strcmp(items[i], needle) == 0)
      return 1;
  return 0;
}

static char *unique_symbol_id(const char *id_src, char **seen_ids,
                              int *seen_id_n, int seen_id_cap) {
  char *base = sanitize_id(id_src);
  if (!base)
    return strdup("");
  char *id = strdup(base);
  int suffix = 2;
  while (id && seen_cstr(seen_ids, *seen_id_n, id)) {
    free(id);
    sb_t b = {0};
    char num[32];
    snprintf(num, sizeof(num), "_%d", suffix++);
    sb_add(&b, base);
    sb_add(&b, num);
    id = b.data ? b.data : strdup(base);
  }
  if (id && *seen_id_n < seen_id_cap)
    seen_ids[(*seen_id_n)++] = strdup(id);
  free(base);
  return id ? id : strdup("");
}

static char *parse_value_decl_name(const char *body, size_t body_n, size_t p,
                                   size_t *name_end) {
  while (p < body_n && isspace((unsigned char)body[p]) && body[p] != '\n')
    p++;
  size_t first = p;
  while (p < body_n && ny_symbol_path_char((unsigned char)body[p]))
    p++;
  size_t first_end = p;
  while (p < body_n && isspace((unsigned char)body[p]) && body[p] != '\n')
    p++;
  if (first_end > first && p < body_n && body[p] == ':') {
    p++;
    while (p < body_n && isspace((unsigned char)body[p]) && body[p] != '\n')
      p++;
    size_t ns = p;
    while (p < body_n && (isalnum((unsigned char)body[p]) || body[p] == '_'))
      p++;
    if (p > ns) {
      if (name_end)
        *name_end = p;
      return strndup0(body + ns, p - ns);
    }
  }
  p = first;
  while (p < body_n && (isalnum((unsigned char)body[p]) || body[p] == '_'))
    p++;
  if (name_end)
    *name_end = p;
  return p > first ? strndup0(body + first, p - first) : NULL;
}

static char *dedent_clean_code(const char *code, size_t n) {
  if (!code)
    return strdup("");
  size_t start = 0, end = n;
  while (start < end) {
    size_t p = start;
    while (p < end && code[p] != '\n')
      p++;
    int blank = 1;
    for (size_t i = start; i < p; i++) {
      if (code[i] == ' ' || code[i] == '\t' || code[i] == '\r')
        continue;
      blank = 0;
      break;
    }
    if (!blank)
      break;
    start = p < end ? p + 1 : p;
  }
  while (end > start && isspace((unsigned char)code[end - 1]))
    end--;
  char *tmp = strndup0(code + start, end - start);
  if (!tmp)
    return NULL;
  int min_indent = -1;
  for (char *line = tmp; *line;) {
    char *next = strchr(line, '\n');
    size_t ln = next ? (size_t)(next - line) : strlen(line);
    size_t i = 0;
    while (i < ln && (line[i] == ' ' || line[i] == '\t'))
      i++;
    if (i < ln) {
      if (min_indent < 0 || (int)i < min_indent)
        min_indent = (int)i;
    }
    if (!next)
      break;
    line = next + 1;
  }
  if (min_indent <= 0)
    return tmp;
  sb_t sb = {0};
  for (char *line = tmp; *line;) {
    char *next = strchr(line, '\n');
    size_t ln = next ? (size_t)(next - line) : strlen(line);
    size_t cut = ln >= (size_t)min_indent ? (size_t)min_indent : 0;
    sb_addn(&sb, line + cut, ln - cut);
    if (next)
      sb_add(&sb, "\n");
    else
      break;
    line = next + 1;
  }
  free(tmp);
  return sb.data ? sb.data : strdup("");
}

/*
 * One character of the shared string/comment/escape scanner.  Returns true
 * when the character was consumed by a string or comment state and the
 * caller must skip delimiter handling.
 */
static bool ny_web_scan_step(char c, int *in_string, char *quote,
                             int *in_comment, int *esc_next) {
  if (*esc_next) {
    *esc_next = 0;
    return true;
  }
  if (*in_string && c == '\\') {
    *esc_next = 1;
    return true;
  }
  if (!*in_string && c == ';') {
    *in_comment = 1;
    return true;
  }
  if (*in_comment) {
    if (c == '\n')
      *in_comment = 0;
    return true;
  }
  if (!*in_string && (c == '"' || c == '\'')) {
    *in_string = 1;
    *quote = c;
    return true;
  }
  if (*in_string) {
    if (c == *quote)
      *in_string = 0;
    return true;
  }
  return false;
}

static int find_matching_delim(const char *s, size_t open_pos, size_t limit,
                               size_t *close_pos, char open, char close) {
  int depth = 0, in_string = 0, in_comment = 0, esc_next = 0;
  char quote = 0;
  for (size_t i = open_pos; i < limit; i++) {
    char c = s[i];
    if (ny_web_scan_step(c, &in_string, &quote, &in_comment, &esc_next))
      continue;
    if (c == open)
      depth++;
    else if (c == close) {
      depth--;
      if (depth == 0) {
        *close_pos = i;
        return 1;
      }
    }
  }
  return 0;
}

static int find_matching_brace(const char *s, size_t open_pos, size_t limit,
                               size_t *close_pos) {
  return find_matching_delim(s, open_pos, limit, close_pos, '{', '}');
}

static int find_matching_paren(const char *s, size_t open_pos, size_t limit,
                               size_t *close_pos) {
  return find_matching_delim(s, open_pos, limit, close_pos, '(', ')');
}

typedef struct {
  size_t ret_start;
  size_t ret_end;
  size_t body_open;
  size_t body_close;
  char *name;
  char *args;
} ny_web_fn_decl_t;

static void ny_web_fn_decl_free(ny_web_fn_decl_t *decl) {
  if (!decl)
    return;
  free(decl->name);
  free(decl->args);
  memset(decl, 0, sizeof(*decl));
}

static size_t ny_web_skip_ws(const char *s, size_t n, size_t p) {
  while (p < n && isspace((unsigned char)s[p]))
    p++;
  return p;
}

static size_t ny_web_trim_end_ws(const char *s, size_t start, size_t end) {
  while (end > start && isspace((unsigned char)s[end - 1]))
    end--;
  return end;
}

static int parse_fn_decl_at(const char *body, size_t body_n, size_t pos,
                            ny_web_fn_decl_t *out) {
  ny_web_fn_decl_t decl = {0};
  if (!out || pos + 3 >= body_n || !is_line_decl_at(body, pos, "fn "))
    return 0;

  size_t p = pos + 3;
  while (p < body_n && isspace((unsigned char)body[p]) && body[p] != '\n')
    p++;
  size_t name_start = p;
  while (p < body_n && is_ident_ch((unsigned char)body[p]))
    p++;
  if (p == name_start)
    return 0;
  size_t name_end = p;

  p = ny_web_skip_ws(body, body_n, p);
  if (p >= body_n || body[p] != '(')
    return 0;
  size_t args_open = p, args_close = 0;
  if (!find_matching_paren(body, args_open, body_n, &args_close))
    return 0;

  p = ny_web_skip_ws(body, body_n, args_close + 1);
  size_t ret_start = p, ret_end = p;
  int has_ret = 0;
  if (p < body_n && body[p] == ':') {
    p = ny_web_skip_ws(body, body_n, p + 1);
    ret_start = p;
    has_ret = 1;
  } else if (p + 1 < body_n && body[p] == '-' && body[p + 1] == '>') {
    p = ny_web_skip_ws(body, body_n, p + 2);
    ret_start = p;
    has_ret = 1;
  } else if (p < body_n && body[p] != '{') {
    ret_start = p;
    has_ret = 1;
  }

  if (has_ret) {
    while (p < body_n && body[p] != '{' && body[p] != '\n' && body[p] != '\r' &&
           body[p] != ';')
      p++;
    ret_end = ny_web_trim_end_ws(body, ret_start, p);
    p = ny_web_skip_ws(body, body_n, p);
  }

  if (p >= body_n || body[p] != '{')
    return 0;
  size_t closep = 0;
  if (!find_matching_brace(body, p, body_n, &closep))
    return 0;

  decl.ret_start = ret_start;
  decl.ret_end = ret_end;
  decl.body_open = p;
  decl.body_close = closep;
  decl.name = strndup0(body + name_start, name_end - name_start);
  decl.args = trim_copy(body + args_open + 1, args_close - args_open - 1);
  if (!decl.name || !decl.args) {
    ny_web_fn_decl_free(&decl);
    return 0;
  }
  *out = decl;
  return 1;
}

static void append_fn_signature(sb_t *sig, const char *display_name,
                                const ny_web_fn_decl_t *decl,
                                const char *body) {
  sb_add(sig, "fn ");
  sb_add(sig, display_name ? display_name : (decl ? decl->name : ""));
  sb_add(sig, "(");
  sb_add(sig, (decl && decl->args) ? decl->args : "");
  sb_add(sig, ")");
  if (decl && decl->ret_end > decl->ret_start) {
    sb_add(sig, " ");
    sb_addn(sig, body + decl->ret_start, decl->ret_end - decl->ret_start);
  }
}

typedef struct {
  const char *source;
  size_t scanned;
  int depth;
  int in_string;
  int in_comment;
  int esc_next;
  char quote;
} ny_brace_depth_cursor_t;

static int ny_brace_depth_at(const char *s, size_t pos) {
  static _Thread_local ny_brace_depth_cursor_t cursor;
  if (cursor.source != s || pos < cursor.scanned) {
    cursor = (ny_brace_depth_cursor_t){.source = s};
  }
  for (size_t i = cursor.scanned; i < pos; i++) {
    char c = s[i];
    if (ny_web_scan_step(c, &cursor.in_string, &cursor.quote,
                         &cursor.in_comment, &cursor.esc_next))
      continue;
    if (c == '{')
      cursor.depth++;
    else if (c == '}' && cursor.depth > 0)
      cursor.depth--;
  }
  cursor.scanned = pos;
  return cursor.depth;
}

static char *leading_comments(const char *s, size_t start) {
  if (start == 0)
    return strdup("");
  size_t line_end = start;
  while (line_end && s[line_end - 1] != '\n')
    line_end--;
  sb_t rev = {0};
  int any = 0;
  while (line_end > 0) {
    size_t prev_end = line_end - 1;
    size_t line_start = prev_end;
    while (line_start && s[line_start - 1] != '\n')
      line_start--;
    const char *line = s + line_start;
    size_t ln = prev_end - line_start;
    while (ln && isspace((unsigned char)*line) && *line != '\n') {
      line++;
      ln--;
    }
    if (ln >= 2 && line[0] == ';' && line[1] == ';') {
      char *part = trim_copy(line + 2, ln - 2);
      if (!part)
        break;
      sb_t next = {0};
      sb_add(&next, part);
      if (any)
        sb_add(&next, "\n");
      if (rev.data)
        sb_add(&next, rev.data);
      free(part);
      free(rev.data);
      rev = next;
      any = 1;
    } else if (ln == 0) {

    } else {
      break;
    }
    line_end = line_start;
  }
  return rev.data ? rev.data : strdup("");
}

static char *leading_file_comments(const char *s, size_t n) {
  sb_t out = {0};
  int any = 0;
  for (size_t p = 0; p < n;) {
    const char *line = s + p;
    size_t e = p;
    while (e < n && s[e] != '\n')
      e++;
    size_t ln = e - p;
    while (ln && isspace((unsigned char)*line) && *line != '\n') {
      line++;
      ln--;
    }
    if (ln >= 2 && line[0] == ';' && line[1] == ';') {
      char *part = trim_copy(line + 2, ln - 2);
      if (!part)
        break;
      if (any)
        sb_add(&out, "\n");
      sb_add(&out, part);
      free(part);
      any = 1;
    } else if (ln == 0) {

    } else {
      break;
    }
    p = e < n ? e + 1 : e;
  }
  return out.data ? out.data : strdup("");
}

static char *extract_docstring(const char *body, size_t n, size_t *code_start) {
  size_t i = 0;
  while (i < n && isspace((unsigned char)body[i]))
    i++;
  if (i >= n || (body[i] != '"' && body[i] != '\'')) {
    *code_start = 0;
    return strdup("");
  }
  char quote = body[i++];
  sb_t doc = {0};
  int esc_next = 0;
  for (; i < n; i++) {
    char c = body[i];
    if (esc_next) {
      if (c == 'n')
        sb_add(&doc, "\n");
      else if (c == 't')
        sb_add(&doc, "\t");
      else
        sb_addn(&doc, &c, 1);
      esc_next = 0;
      continue;
    }
    if (c == '\\') {
      esc_next = 1;
      continue;
    }
    if (c == quote) {
      /*
       * Only a standalone first statement is documentation.  Without this
       * check, the first literal in an expression such as
       * `"prefix" + value` is incorrectly published as the docstring.
       */
      size_t next = i + 1;
      while (next < n && (body[next] == ' ' || body[next] == '\t' ||
                          body[next] == '\f' || body[next] == '\v'))
        next++;
      if (next < n && body[next] != '\r' && body[next] != '\n') {
        free(doc.data);
        *code_start = 0;
        return strdup("");
      }
      *code_start = i + 1;
      return doc.data ? doc.data : strdup("");
    }
    sb_addn(&doc, &c, 1);
  }
  free(doc.data);
  *code_start = 0;
  return strdup("");
}

static char *extract_body_html(const char *html) {
  const char *lo = html;
  const char *body = NULL;
  for (const char *p = lo; *p; p++) {
    if (strncasecmp(p, "<body", 5) != 0)
      continue;
    body = strchr(p, '>');
    if (body)
      body++;
    break;
  }
  if (!body)
    return strdup(html);
  const char *end = NULL;
  for (const char *p = body; *p; p++) {
    if (strncasecmp(p, "</body>", 7) != 0)
      continue;
    end = p;
    break;
  }
  return strndup0(body, end ? (size_t)(end - body) : strlen(body));
}

static void replace_all(sb_t *out, const char *src, const char *needle,
                        const char *repl) {
  size_t nl = strlen(needle);
  const char *p = src;
  const char *hit;
  while ((hit = strstr(p, needle))) {
    sb_addn(out, p, (size_t)(hit - p));
    sb_add(out, repl);
    p = hit + nl;
  }
  sb_add(out, p);
}

static const char *find_case(const char *haystack, const char *needle) {
  size_t nl = strlen(needle);
  if (!nl)
    return haystack;
  for (const char *p = haystack; *p; p++) {
    size_t i = 0;
    while (i < nl && p[i] &&
           tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i]))
      i++;
    if (i == nl)
      return p;
  }
  return NULL;
}

static void remove_html_block(sb_t *out, const char *src,
                              const char *open_needle,
                              const char *close_needle) {
  const char *p = src;
  size_t open_n = strlen(open_needle), close_n = strlen(close_needle);
  for (;;) {
    const char *open = find_case(p, open_needle);
    if (!open) {
      sb_add(out, p);
      return;
    }
    sb_addn(out, p, (size_t)(open - p));
    const char *close = find_case(open + open_n, close_needle);
    if (!close)
      return;
    p = close + close_n;
  }
}

static char *refine_info_html(char *html) {
  sb_t out = {0};

  replace_all(&out, html,
              "<div class=\"contents\" style=\"margin-left: 20px;\">",
              "<div class=\"contents\">");
  free(html);
  html = out.data ? out.data : strdup("");
  out = (sb_t){0};

  replace_all(&out, html,
              "<ul class=\"mini-toc\" style=\"margin-left: 20px;\">",
              "<ul class=\"mini-toc\">");
  free(html);
  html = out.data ? out.data : strdup("");
  out = (sb_t){0};

  remove_html_block(&out, html, "<div class=\"nav-panel\">", "</div>");
  free(html);
  html = out.data ? out.data : strdup("");
  out = (sb_t){0};

  replace_all(&out, html, "[Contents] [Index]", "");
  free(html);
  html = out.data ? out.data : strdup("");
  out = (sb_t){0};

  replace_all(&out, html, "[Contents]&nbsp;[Index]", "");
  free(html);
  html = out.data ? out.data : strdup("");
  out = (sb_t){0};

  remove_html_block(&out, html, "<a class=\"copiable-link\"", "</a>");
  free(html);
  return out.data ? out.data : strdup("");
}

static const char *path_basename(const char *p) {
  const char *slash = strrchr(p, '/');
  return slash ? slash + 1 : p;
}

static char *stem_name(const char *p) {
  const char *base = path_basename(p);
  const char *dot = strrchr(base, '.');
  if (!dot)
    return strdup(base);
  return strndup0(base, (size_t)(dot - base));
}

static char *doc_route_name(const char *base_dir, const char *path) {
  const char *rel = path;
  if (base_dir && *base_dir && path && *path) {
    size_t n = strlen(base_dir);
    if (strncmp(path, base_dir, n) == 0 &&
        (path[n] == '/' || path[n] == '\\' || path[n] == '\0')) {
      rel = path + n;
      while (*rel == '/' || *rel == '\\')
        rel++;
    }
  }
  sb_t out = {0};
  const char *p = rel ? rel : path;
  const char *last_dot = strrchr(p, '.');
  size_t n = last_dot ? (size_t)(last_dot - p) : strlen(p);
  for (size_t i = 0; i < n; i++)
    sb_addn(&out, (p[i] == '\\') ? "/" : p + i, 1);
  return out.data ? out.data : stem_name(path);
}

static char *doc_title_from_route(const char *route) {
  sb_t out = {0};
  int word_start = 1;
  for (const char *p = route ? route : ""; *p; p++) {
    if (*p == '/' || *p == '\\') {
      sb_add(&out, " / ");
      word_start = 1;
    } else if (*p == '-' || *p == '_') {
      sb_add(&out, " ");
      word_start = 1;
    } else {
      char c = word_start ? (char)toupper((unsigned char)*p) : *p;
      sb_addn(&out, &c, 1);
      word_start = 0;
    }
  }
  return out.data ? out.data : strdup(route ? route : "");
}

static int cmp_cstr_ptr(const void *a, const void *b) {
  const char *sa = *(const char *const *)a;
  const char *sb = *(const char *const *)b;
  return strcmp(sa, sb);
}

static int path_is_under(const char *root, const char *path) {
  if (!root || !*root || !path || !*path)
    return 0;
  size_t n = strlen(root);
  return strncmp(path, root, n) == 0 &&
         (path[n] == '/' || path[n] == '\\' || path[n] == '\0');
}

static int paths_overlap(const char *a, const char *b) {
  return path_is_under(a, b) || path_is_under(b, a);
}

static int web_skip_source_dir(const char *name) {
  return !name || strcmp(name, ".") == 0 || strcmp(name, "..") == 0 ||
         strcmp(name, ".git") == 0 || strcmp(name, ".cache") == 0 ||
         strcmp(name, "build") == 0 || strcmp(name, "tmp") == 0 ||
         strcmp(name, "node_modules") == 0 || strcmp(name, "__pycache__") == 0;
}

static int append_source_file_bundle(sb_t *bundle, const char *path,
                                     int *source_count) {
  char *txt = ny_read_file_raw(path, NULL);
  if (!txt)
    return 0;
  sb_add(bundle, "\n;; Module from ");
  sb_add(bundle, path);
  sb_add(bundle, "\n");
  sb_add(bundle, txt);
  if (bundle->len == 0 || bundle->data[bundle->len - 1] != '\n')
    sb_add(bundle, "\n");
  free(txt);
  if (source_count)
    (*source_count)++;
  return 1;
}

static int append_sources_from_dir(sb_t *bundle, const char *dir,
                                   int *source_count) {
  DIR *d = opendir(dir);
  if (!d)
    return 0;
  char **names = NULL;
  size_t len = 0, cap = 0;
  struct dirent *ent;
  while ((ent = readdir(d))) {
    if (web_skip_source_dir(ent->d_name))
      continue;
    if (len == cap) {
      size_t next = cap ? cap * 2 : 64;
      char **tmp = (char **)realloc(names, next * sizeof(*names));
      if (!tmp)
        break;
      names = tmp;
      cap = next;
    }
    names[len++] = strdup(ent->d_name);
  }
  closedir(d);
  qsort(names, len, sizeof(*names), cmp_cstr_ptr);
  for (size_t i = 0; i < len; i++) {
    char path[PATH_MAX];
    if (join_path(path, sizeof(path), dir, names[i])) {
      if (path_is_dir(path))
        append_sources_from_dir(bundle, path, source_count);
      else if (path_has_suffix(path, ".ny"))
        append_source_file_bundle(bundle, path, source_count);
    }
    free(names[i]);
  }
  free(names);
  return 1;
}

static int bundle_has_source_markers(const char *text) {
  return text && (strstr(text, "\n;; Module from ") ||
                  strncmp(text, ";; Module from ", 15) == 0 ||
                  strstr(text, "\n#line ") || strncmp(text, "#line ", 6) == 0);
}

static int append_system_source_roots(sb_t *bundle, const char *asset_root,
                                      const char *input, int *source_count) {
  int before = source_count ? *source_count : 0;
  char core_path[PATH_MAX];
  char input_abs[PATH_MAX];
  const char *input_root = input;
  if (input && *input && input[0] != '/') {
    char cwd[PATH_MAX];
    if (getcwd(cwd, sizeof(cwd))) {
      if (strcmp(input, ".") == 0) {
        snprintf(input_abs, sizeof(input_abs), "%s", cwd);
        input_root = input_abs;
      } else if (join_path(input_abs, sizeof(input_abs), cwd, input))
        input_root = input_abs;
    }
  }
  if (asset_root && join_path(core_path, sizeof(core_path), asset_root, "core") &&
      path_is_dir(core_path) &&
      (!input_root || !paths_overlap(input_root, core_path)))
    append_sources_from_dir(bundle, core_path, source_count);

  const char *env_lib = getenv("NYTRIX_LIB_PATH");
  if (env_lib && *env_lib) {
    const char *p = env_lib;
    while (*p) {
      const char *colon = strchr(p, ':');
      size_t n = colon ? (size_t)(colon - p) : strlen(p);
      if (n > 0 && n < sizeof(core_path)) {
        memmove(core_path, p, n);
        core_path[n] = '\0';
        if (path_is_dir(core_path) &&
            (!input_root || !paths_overlap(input_root, core_path)))
          append_sources_from_dir(bundle, core_path, source_count);
      }
      if (!colon)
        break;
      p = colon + 1;
    }
  }

  return source_count ? (*source_count > before) : 0;
}

static char *read_web_input_bundle(const char *input, const char *asset_root,
                                   int *source_count) {
  if (source_count)
    *source_count = 0;
  if (path_is_dir(input)) {
    sb_t bundle = {0};
    append_sources_from_dir(&bundle, input, source_count);
    append_system_source_roots(&bundle, asset_root, input, source_count);
    return bundle.data ? bundle.data : strdup("");
  }
  char *txt = ny_read_file_raw(input, NULL);
  if (!txt)
    return NULL;
  if (bundle_has_source_markers(txt)) {
    if (source_count)
      *source_count = 1;
    return txt;
  }
  sb_t bundle = {0};
  sb_add(&bundle, ";; Module from ");
  sb_add(&bundle, input ? input : "unknown");
  sb_add(&bundle, "\n");
  sb_add(&bundle, txt);
  if (bundle.len == 0 || bundle.data[bundle.len - 1] != '\n')
    sb_add(&bundle, "\n");
  free(txt);
  if (source_count)
    *source_count = 1;
  return bundle.data ? bundle.data : strdup("");
}

static int docs_origin_is_lib(const char *root, const char *orig) {
  if (!orig || !*orig || strcmp(orig, "unknown") == 0)
    return 0;
  char norm[PATH_MAX];
  snprintf(norm, sizeof(norm), "%s", orig);
  for (char *p = norm; *p; p++)
    if (*p == '\\')
      *p = '/';
  const char *rel = norm;
  if (root && *root && path_is_under(root, norm)) {
    rel = norm + strlen(root);
    while (*rel == '/')
      rel++;
  }
  while (rel[0] == '.' && rel[1] == '/')
    rel += 2;
  if (strncmp(rel, "etc/labs/", 13) == 0 ||
      strncmp(rel, "etc/labs/tests/", 15) == 0 || strstr(rel, "/etc/labs/") ||
      strstr(rel, "/etc/labs/tests/"))
    return 0;
  char core_dir[PATH_MAX];
  if (join_path(core_dir, sizeof(core_dir), root, "core")) {
    size_t n = strlen(core_dir);
    if (strncmp(norm, core_dir, n) == 0 && (norm[n] == '/' || norm[n] == '\0'))
      return 1;
  }
  if (strcmp(rel, "core") == 0 || strncmp(rel, "core/", 5) == 0 ||
      strstr(rel, "/core/"))
    return 1;
  if (root && *root && path_is_under(root, norm))
    return 0;
  return path_has_suffix(orig, ".ny");
}

static char *docs_origin_relative(const char *root, const char *orig) {
  if (!orig || !*orig)
    return strdup("unknown");
  const char *rel = NULL;
  char core_dir[PATH_MAX];
  if (join_path(core_dir, sizeof(core_dir), root, "core")) {
    size_t n = strlen(core_dir);
    if (strncmp(orig, core_dir, n) == 0 &&
        (orig[n] == '/' || orig[n] == '\\' || orig[n] == '\0')) {
      rel = orig + n;
      while (*rel == '/' || *rel == '\\')
        rel++;
    }
  }
  if (!rel) {
    const char *slash = strstr(orig, "/core/");
    const char *backslash = strstr(orig, "\\core\\");
    if (slash)
      rel = slash + 6;
    else if (backslash)
      rel = backslash + 6;
    else if (strncmp(orig, "core/", 5) == 0 || strncmp(orig, "core\\", 5) == 0)
      rel = orig + 5;
  }
  sb_t out = {0};
  const char *prefix = "core/";
  char cwd[PATH_MAX];
  if (!rel && getcwd(cwd, sizeof(cwd))) {
    size_t n = strlen(cwd);
    if (strncmp(orig, cwd, n) == 0 &&
        (orig[n] == '/' || orig[n] == '\\' || orig[n] == '\0')) {
      rel = orig + n;
      while (*rel == '/' || *rel == '\\')
        rel++;
      prefix = "./";
    }
  }
  if (!rel)
    prefix = "";
  sb_add(&out, prefix);
  const char *p = rel ? rel : orig;
  while (*p) {
    sb_addn(&out, (*p == '\\') ? "/" : p, 1);
    p++;
  }
  return out.data ? out.data : strdup(orig);
}

static char *docs_origin_module_name(const char *root, const char *orig) {
  char *rel = docs_origin_relative(root, orig);
  const char *p = rel ? rel : (orig ? orig : "source");
  if (strncmp(p, "core/", 5) == 0 || strncmp(p, "core\\", 5) == 0)
    p += 5;
  else if (strncmp(p, "./", 2) == 0 || strncmp(p, ".\\", 2) == 0)
    p += 2;

  size_t n = strlen(p);
  if (n >= 3 && strcmp(p + n - 3, ".ny") == 0)
    n -= 3;

  sb_t out = {0};
  int last_dot = 1;
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)p[i];
    if (c == '/' || c == '\\' || c == '.') {
      if (!last_dot) {
        sb_add(&out, ".");
        last_dot = 1;
      }
    } else if (isalnum(c) || c == '_') {
      char ch[2] = {(char)c, 0};
      sb_add(&out, ch);
      last_dot = 0;
    } else if (c == '-' || isspace(c)) {
      sb_add(&out, "_");
      last_dot = 0;
    }
  }
  while (out.len && out.data[out.len - 1] == '.')
    out.data[--out.len] = '\0';
  free(rel);
  return out.data && *out.data ? out.data : strdup("source");
}

static int markdown_include_path_ok(const char *path) {
  return path && *path && path[0] != '/' && !strchr(path, '\\') &&
         !strstr(path, "..");
}

static char *site_href_for_markdown(const char *root, const char *source_path,
                                    const char *href, size_t href_n) {
  if (!href || href_n == 0 || !path_is_under(root, source_path))
    return NULL;
  const char *scheme = memchr(href, ':', href_n);
  const char *slash = memchr(href, '/', href_n);
  if (href[0] == '/' ||
      (scheme && (!slash || scheme < slash)))
    return NULL;
  size_t path_n = href_n;
  const char *suffix = NULL;
  for (size_t i = 0; i < href_n; i++) {
    if (href[i] == '?' || href[i] == '#') {
      path_n = i;
      suffix = href + i;
      break;
    }
  }
  char path[PATH_MAX];
  if (path_n == 0 || path_n >= sizeof(path))
    return NULL;
  memmove(path, href, path_n);
  path[path_n] = '\0';
  for (char *p = path; *p; p++)
    if (*p == '\\')
      *p = '/';
  /*
   * Keep the established documentation-root spellings. Ordinary links are
   * relative to the source Markdown file, not its shorter generated route.
   */
  if (!strncmp(path, "learn/", 6) || !strncmp(path, "spec/", 5) ||
      !strncmp(path, "docs/", 5) || !strncmp(path, "etc/docs/", 9))
    return NULL;

  const char *source = source_path + strlen(root);
  while (*source == '/' || *source == '\\')
    source++;
  char parent[PATH_MAX], combined[PATH_MAX];
  if (!dirname_into(parent, sizeof(parent), source) ||
      !join_path(combined, sizeof(combined), parent, path))
    return NULL;
  for (char *p = combined; *p; p++)
    if (*p == '\\')
      *p = '/';
  char *parts[128], *save = NULL;
  size_t count = 0;
  for (char *part = strtok_r(combined, "/", &save); part;
       part = strtok_r(NULL, "/", &save)) {
    if (!strcmp(part, "."))
      continue;
    if (!strcmp(part, "..")) {
      if (!count)
        return NULL;
      count--;
    } else {
      if (count == sizeof(parts) / sizeof(*parts))
        return NULL;
      parts[count++] = part;
    }
  }
  sb_t resolved = {0};
  for (size_t i = 0; i < count; i++) {
    if (i)
      sb_add(&resolved, "/");
    sb_add(&resolved, parts[i]);
  }
  const char *rel = resolved.data;
  if (!rel)
    return NULL;
  sb_t out = {0};
  if (!strncmp(rel, "etc/docs/", 9)) {
    /*
     * A rooted generated href also works for sibling links in the SPA.
     */
    sb_add(&out, "/");
    sb_add(&out, rel + 9);
  } else if (!strncmp(rel, "src/", 4) || !strncmp(rel, "core/", 5) ||
             !strncmp(rel, "etc/", 4) || !strcmp(rel, "LICENSE")) {
    const char *name = strrchr(rel, '/');
    name = name ? name + 1 : rel;
    int directory = path[path_n - 1] == '/' ||
                    (!strchr(name, '.') && strcmp(name, "LICENSE"));
    sb_add(&out, directory
                     ? "https://github.com/nytrix-lang/nytrix/tree/main/"
                     : "https://github.com/nytrix-lang/nytrix/blob/main/");
    sb_add(&out, rel);
    if (path[path_n - 1] == '/')
      sb_add(&out, "/");
  }
  free(resolved.data);
  if (!out.data)
    return NULL;
  if (suffix)
    sb_addn(&out, suffix, href_n - (size_t)(suffix - href));
  return out.data;
}

static void rewrite_markdown_source_links_line(sb_t *out, const char *root,
                                               const char *source_path,
                                               const char *line, size_t len) {
  size_t last = 0;
  for (size_t i = 0; i < len; i++) {
    if (line[i] == '`') {
      size_t width = 1;
      while (i + width < len && line[i + width] == '`')
        width++;
      size_t end = i + width;
      while (end < len) {
        if (line[end] != '`') {
          end++;
          continue;
        }
        size_t run = 1;
        while (end + run < len && line[end + run] == '`')
          run++;
        if (run == width) {
          i = end + run - 1;
          break;
        }
        end += run;
      }
      if (end == len)
        i += width - 1;
      continue;
    }
    if (line[i] != '[' || (i > 0 && line[i - 1] == '!'))
      continue;
    const char *label_end = memchr(line + i + 1, ']', len - i - 1);
    if (!label_end)
      break;
    size_t after_label = (size_t)(label_end - line + 1);
    if (after_label >= len || line[after_label] != '(')
      continue;
    const char *href_start = line + after_label + 1;
    const char *href_end = memchr(href_start, ')', line + len - href_start);
    if (!href_end)
      break;
    char *resolved = site_href_for_markdown(
        root, source_path, href_start, (size_t)(href_end - href_start));
    if (resolved) {
      sb_addn(out, line + last, (size_t)(href_start - (line + last)));
      sb_add(out, resolved);
      free(resolved);
      last = (size_t)(href_end - line);
      i = last;
    }
  }
  sb_addn(out, line + last, len - last);
}

static char *rewrite_markdown_site_source_links(const char *root,
                                                const char *source_path,
                                                const char *md) {
  if (!md)
    return strdup("");
  sb_t out = {0};
  char fence = 0;
  size_t fence_width = 0;
  for (const char *line = md; *line;) {
    const char *next = strchr(line, '\n');
    size_t len = next ? (size_t)(next - line) : strlen(line);
    size_t indent = 0;
    while (indent < len && isspace((unsigned char)line[indent]))
      indent++;
    size_t width = 0;
    if (indent < len && (line[indent] == '`' || line[indent] == '~'))
      while (indent + width < len && line[indent + width] == line[indent])
        width++;
    if (width >= 3) {
      if (!fence) {
        fence = line[indent];
        fence_width = width;
      } else if (line[indent] == fence && width >= fence_width) {
        fence = 0;
      }
      sb_addn(&out, line, len);
    } else if (fence) {
      sb_addn(&out, line, len);
    } else {
      rewrite_markdown_source_links_line(&out, root, source_path, line, len);
    }
    if (next)
      sb_add(&out, "\n");
    else
      break;
    line = next + 1;
  }
  return out.data ? out.data : strdup(md);
}

static char *expand_markdown_code_includes(const char *root, const char *md);

/*
 * Benchmark output is generated into untracked files so the committed
 * etc/docs/spec/stats.md only carries markers and placeholders:
 *   - `ny-test --bench` writes the latest full run to
 *     build/bench-reports/latest-results.md (or NYTRIX_BENCH_RESULTS_MD),
 *     spliced between AUTO_BENCHMARK_RESULTS markers;
 *   - `./make bench` writes the chart dashboard to
 *     build/bench-reports/dashboard.md (or NYTRIX_BENCH_DASHBOARD_MD),
 *     spliced between AUTO_MEASUREMENT_CHARTS markers.
 * Splice them in here, at render time. Without a generated file the
 * placeholder between its markers renders unchanged.
 */
static char *splice_generated_block(const char *root, const char *txt,
                                    const char *begin_marker,
                                    const char *end_marker,
                                    const char *env_name,
                                    const char *default_rel) {
  size_t begin_n = strlen(begin_marker);
  const char *begin = txt ? strstr(txt, begin_marker) : NULL;
  const char *end = begin ? strstr(begin + begin_n, end_marker) : NULL;
  if (!begin || !end)
    return NULL;
  char path[PATH_MAX];
  const char *env_path = getenv(env_name);
  if (env_path && *env_path)
    snprintf(path, sizeof(path), "%s", env_path);
  else if (!root || !*root ||
           !join_path(path, sizeof(path), root, default_rel))
    return NULL;
  char *results = ny_read_file_raw(path, NULL);
  if (!results)
    return NULL;
  size_t head = (size_t)(begin - txt) + begin_n;
  size_t results_n = strlen(results);
  size_t tail_n = strlen(end);
  char *out = malloc(head + 2 + results_n + 2 + tail_n + 1);
  if (out) {
    size_t at = 0;
    memcpy(out + at, txt, head);
    at += head;
    memcpy(out + at, "\n\n", 2);
    at += 2;
    memcpy(out + at, results, results_n);
    at += results_n;
    memcpy(out + at, "\n", 1);
    at += 1;
    memcpy(out + at, end, tail_n + 1);
  }
  free(results);
  return out;
}

/*
 * Both generated benchmark blocks; NULL when neither marker pair had a
 * generated file, otherwise a new buffer the caller frees.
 */
static char *splice_generated_bench_results(const char *root, const char *txt) {
  char *charts = splice_generated_block(
      root, txt, "<!-- AUTO_MEASUREMENT_CHARTS_BEGIN -->",
      "<!-- AUTO_MEASUREMENT_CHARTS_END -->", "NYTRIX_BENCH_DASHBOARD_MD",
      "build/bench-reports/dashboard.md");
  char *results = splice_generated_block(
      root, charts ? charts : txt, "<!-- AUTO_BENCHMARK_RESULTS_BEGIN -->",
      "<!-- AUTO_BENCHMARK_RESULTS_END -->", "NYTRIX_BENCH_RESULTS_MD",
      "build/bench-reports/latest-results.md");
  if (results) {
    free(charts);
    return results;
  }
  return charts;
}

static char *prepare_markdown_doc_body(const char *root, const char *source_path,
                                      const char *txt) {
  char *spliced = splice_generated_bench_results(root, txt);
  if (spliced)
    txt = spliced;
  char *expanded = expand_markdown_code_includes(root, txt);
  free(spliced);
  char *linked = rewrite_markdown_site_source_links(root, source_path, expanded);
  free(expanded);
  return linked;
}

static int parse_code_include_directive(const char *line, size_t len,
                                        char **lang_out, char **path_out) {
  if (lang_out)
    *lang_out = NULL;
  if (path_out)
    *path_out = NULL;
  while (len && isspace((unsigned char)*line)) {
    line++;
    len--;
  }
  while (len && isspace((unsigned char)line[len - 1]))
    len--;
  const char *open = "<!--";
  const char *key = "ny-doc-include-code:";
  const char *close = "-->";
  size_t open_n = strlen(open), key_n = strlen(key), close_n = strlen(close);
  if (len < open_n + key_n + close_n || strncmp(line, open, open_n) != 0)
    return 0;
  line += open_n;
  len -= open_n;
  while (len && isspace((unsigned char)*line)) {
    line++;
    len--;
  }
  if (len < key_n || strncmp(line, key, key_n) != 0)
    return 0;
  line += key_n;
  len -= key_n;
  while (len && isspace((unsigned char)*line)) {
    line++;
    len--;
  }
  const char *lang = line;
  size_t lang_n = 0;
  while (lang_n < len && !isspace((unsigned char)line[lang_n]))
    lang_n++;
  if (lang_n == 0)
    return 0;
  line += lang_n;
  len -= lang_n;
  while (len && isspace((unsigned char)*line)) {
    line++;
    len--;
  }
  const char *path = line;
  size_t path_n = 0;
  while (path_n < len && !isspace((unsigned char)line[path_n]))
    path_n++;
  if (path_n == 0)
    return 0;
  line += path_n;
  len -= path_n;
  while (len && isspace((unsigned char)*line)) {
    line++;
    len--;
  }
  if (len != close_n || strncmp(line, close, close_n) != 0)
    return 0;
  char *lang_copy = strndup0(lang, lang_n);
  char *path_copy = strndup0(path, path_n);
  if (!lang_copy || !path_copy || !markdown_include_path_ok(path_copy)) {
    free(lang_copy);
    free(path_copy);
    return 0;
  }
  if (lang_out)
    *lang_out = lang_copy;
  else
    free(lang_copy);
  if (path_out)
    *path_out = path_copy;
  else
    free(path_copy);
  return 1;
}

static char *expand_markdown_code_includes(const char *root, const char *md) {
  if (!md)
    return strdup("");
  sb_t out = {0};
  for (const char *line = md; *line;) {
    const char *next = strchr(line, '\n');
    size_t len = next ? (size_t)(next - line) : strlen(line);
    char *lang = NULL, *rel = NULL;
    if (parse_code_include_directive(line, len, &lang, &rel)) {
      char full[PATH_MAX];
      char *code = NULL;
      if (root && *root && join_path(full, sizeof(full), root, rel))
        code = ny_read_file_raw(full, NULL);
      if (code) {
        sb_add(&out, "```");
        sb_add(&out, lang);
        sb_add(&out, "\n");
        sb_add(&out, code);
        if (!out.len || out.data[out.len - 1] != '\n')
          sb_add(&out, "\n");
        sb_add(&out, "```\n");
        free(code);
      } else {
        sb_addn(&out, line, len);
        if (next)
          sb_add(&out, "\n");
      }
      free(lang);
      free(rel);
    } else {
      sb_addn(&out, line, len);
      if (next)
        sb_add(&out, "\n");
    }
    if (!next)
      break;
    line = next + 1;
  }
  return out.data ? out.data : strdup(md);
}

typedef struct {
  char *name;
  char *title;
  char *format;
  char *overview;
  char *html;
} seo_manifest_entry_t;

typedef struct {
  seo_manifest_entry_t *data;
  size_t len;
  size_t cap;
} seo_manifest_entries_t;

static void seo_manifest_entries_push(seo_manifest_entries_t *entries,
                                      const char *name, const char *title,
                                      const char *format, const char *overview,
                                      const char *html) {
  if (entries->len == entries->cap) {
    size_t cap = entries->cap ? entries->cap * 2 : 32;
    seo_manifest_entry_t *next =
        (seo_manifest_entry_t *)realloc(entries->data,
                                        cap * sizeof(seo_manifest_entry_t));
    if (!next)
      return;
    entries->data = next;
    entries->cap = cap;
  }
  seo_manifest_entry_t *entry = &entries->data[entries->len];
  entry->name = strdup(name ? name : "");
  entry->title = strdup(title ? title : "");
  entry->format = strdup(format ? format : "");
  entry->overview = strdup(overview ? overview : "");
  entry->html = strdup(html ? html : "");
  if (!entry->name || !entry->title || !entry->format || !entry->overview ||
      !entry->html) {
    free(entry->name);
    free(entry->title);
    free(entry->format);
    free(entry->overview);
    free(entry->html);
    return;
  }
  entries->len++;
}

static void seo_manifest_entries_free(seo_manifest_entries_t *entries) {
  for (size_t i = 0; i < entries->len; i++) {
    free(entries->data[i].name);
    free(entries->data[i].title);
    free(entries->data[i].format);
    free(entries->data[i].overview);
    free(entries->data[i].html);
  }
  free(entries->data);
  entries->data = NULL;
  entries->len = 0;
  entries->cap = 0;
}

static int append_markdown_doc_json_item(sb_t *json, const char *base_dir,
                                         const char *root, const char *path,
                                         const char *overview_path, int *first,
                                         char **seen, int *seen_n,
                                         seo_manifest_entries_t *entries,
                                         int seen_cap) {
  const char *dot = strrchr(path, '.');
  if (!dot || (strcmp(dot, ".md") != 0 && strcmp(dot, ".html") != 0))
    return 1;
  char *name = doc_route_name(base_dir, path);
  if (!name)
    return 0;
  /*
   * The root README owns the website overview. A etc/docs/README.md, when one
   * exists, takes the overview slot instead and the root copy keeps its own
   * route, so the two files never collide.
   */
  if (overview_path && strcmp(path, overview_path) == 0) {
    free(name);
    name = strdup("Overview");
    if (!name)
      return 0;
  }
  for (int i = 0; i < *seen_n; i++) {
    if (strcmp(seen[i], name) == 0) {
      free(name);
      return 1;
    }
  }
  char *txt = ny_read_file_raw(path, NULL);
  if (!txt) {
    free(name);
    return 1;
  }
  char *body = NULL;
  const char *fmt = "md";
  if (strcmp(dot, ".html") == 0) {
    body = refine_info_html(extract_body_html(txt));
    fmt = "html";
    free(txt);
  } else {
    body = prepare_markdown_doc_body(root, path, txt);
    free(txt);
  }
  char *title = doc_title_from_route(name);
  int is_overview = overview_path && strcmp(path, overview_path) == 0;
  if (!*first)
    sb_add(json, ",");
  *first = 0;
  sb_add(json, "{\"name\":");
  sb_add_json_str(json, name);
  sb_add(json, ",\"title\":");
  sb_add_json_str(json, title ? title : name);
  sb_add(json, ",\"format\":");
  sb_add_json_str(json, fmt);
  sb_add(json, ",\"overview\":");
  sb_add(json, is_overview ? "true" : "false");
  sb_add(json, ",\"html\":");
  sb_add_json_str(json, body ? body : "");
  sb_add(json, "}");
  if (*seen_n < seen_cap)
    seen[(*seen_n)++] = strdup(name);
  if (entries)
    seo_manifest_entries_push(entries, name, title ? title : name, fmt,
                              is_overview ? "1" : "0", body ? body : "");
  free(name);
  free(title);
  free(body);
  return 1;
}

static int append_markdown_docs_from_ny(sb_t *json, const char *base_dir,
                                        const char *root, const char *dir,
                                        const char *overview_path, int *first,
                                        char **seen, int *seen_n,
                                        seo_manifest_entries_t *entries,
                                        int seen_cap);

static void append_markdown_docs_from_dir(sb_t *json, const char *base_dir,
                                          const char *root, const char *dir,
                                          const char *overview_path, int *first,
                                          char **seen, int *seen_n,
                                          seo_manifest_entries_t *entries,
                                          int seen_cap, int recursive) {
  if (recursive &&
      append_markdown_docs_from_ny(json, base_dir, root, dir, overview_path,
                                   first, seen, seen_n, entries, seen_cap))
    return;
  DIR *d = opendir(dir);
  if (!d)
    return;
  char **names = NULL;
  int names_n = 0, names_cap = 0;
  struct dirent *ent;
  while ((ent = readdir(d))) {
    if (web_skip_source_dir(ent->d_name))
      continue;
    if (names_n == names_cap) {
      int next_cap = names_cap ? names_cap * 2 : 32;
      char **next = (char **)realloc(names, (size_t)next_cap * sizeof(char *));
      if (!next)
        break;
      names = next;
      names_cap = next_cap;
    }
    names[names_n++] = strdup(ent->d_name);
  }
  closedir(d);
  qsort(names, (size_t)names_n, sizeof(char *), cmp_cstr_ptr);
  for (int i = 0; i < names_n; i++) {
    char path[PATH_MAX];
    if (join_path(path, sizeof(path), dir, names[i])) {
      if (recursive && path_is_dir(path))
        append_markdown_docs_from_dir(json, base_dir, root, path, overview_path,
                                      first, seen, seen_n, entries, seen_cap,
                                      recursive);
      else
        append_markdown_doc_json_item(json, base_dir, root, path, overview_path,
                                      first, seen, seen_n, entries, seen_cap);
    }
    free(names[i]);
  }
  free(names);
}

static void append_markdown_docs_json(sb_t *json, const char *root) {
  char docs_dir[PATH_MAX], env_dir[PATH_MAX], root_readme[PATH_MAX],
      docs_readme[PATH_MAX];
  if (!join_path(docs_dir, sizeof(docs_dir), root, "etc/docs"))
    docs_dir[0] = '\0';
  if (!join_path(root_readme, sizeof(root_readme), root, "README.md"))
    root_readme[0] = '\0';
  if (!join_path(docs_readme, sizeof(docs_readme), docs_dir, "README.md"))
    docs_readme[0] = '\0';
  const char *info_dir = getenv("NYTRIX_DOC_INFO_DIR");
  if (!info_dir || !*info_dir)
    info_dir = getenv("NYTRIX_WEBDOC_INFO_DIR");
  if (info_dir && *info_dir)
    snprintf(env_dir, sizeof(env_dir), "%s", info_dir);
  else if (!join_path(env_dir, sizeof(env_dir), nyt_temp_dir(), "nytrix-info"))
    env_dir[0] = '\0';
  int first = 1;
  char *seen[1024];
  int seen_n = 0;
  sb_t docs = {0};
  seo_manifest_entries_t entries = {0};
  sb_add(&docs, "[");
  int docs_overview = docs_readme[0] && access(docs_readme, R_OK) == 0;
  if (root_readme[0])
    append_markdown_doc_json_item(&docs, root, root, root_readme,
                                  docs_overview ? NULL : root_readme, &first,
                                  seen, &seen_n, &entries,
                                  (int)(sizeof(seen) / sizeof(seen[0])));
  if (docs_dir[0])
    append_markdown_docs_from_dir(
        &docs, docs_dir, root, docs_dir, docs_overview ? docs_readme : NULL,
        &first, seen, &seen_n, &entries,
        (int)(sizeof(seen) / sizeof(seen[0])), 1);
  if (env_dir[0])
    append_markdown_docs_from_dir(&docs, env_dir, root, env_dir, NULL, &first,
                                  seen, &seen_n, &entries,
                                  (int)(sizeof(seen) / sizeof(seen[0])), 0);
  for (int i = 0; i < seen_n; i++)
    free(seen[i]);
  sb_add(&docs, "]");
  const char *docs_c = docs.data ? docs.data : "[]";
  {
    FILE *batch = ny_read_begin();
    if (batch) {
      FILE *reference = tmpfile();
      if (reference) {
        int written = fputs(docs_c, reference) >= 0 &&
                      fputc('\n', reference) != EOF;
        int ok = written &&
                 ny_read_decimal(batch, (long long)entries.len);
        for (size_t i = 0; ok && i < entries.len; i++)
          ok = ny_read_field(batch, entries.data[i].name) &&
               ny_read_field(batch, entries.data[i].title) &&
               ny_read_field(batch, entries.data[i].format) &&
               ny_read_field(batch, entries.data[i].overview) &&
               ny_read_field(batch, entries.data[i].html);
        char *validated =
            ok ? ny_read_verified(batch, "doc-manifest", reference) : NULL;
        if (validated) {
          free(docs.data);
          docs.data = validated;
          docs.len = strlen(validated);
          docs_c = validated;
        }
        fclose(reference);
      }
      fclose(batch);
    }
  }
  sb_add(json, docs_c);
  seo_manifest_entries_free(&entries);
  free(docs.data);
}

static int read_file_bytes(const char *path, char **out, size_t *out_n);
static int read_published_file(const char *root, const char *rel, char **out,
                               size_t *out_n);

typedef struct {
  char *name;
  char *path;
  char *source;
} seo_example_entry_t;

typedef struct {
  seo_example_entry_t *data;
  size_t len;
  size_t cap;
} seo_example_entries_t;

static void seo_example_entries_push(seo_example_entries_t *entries,
                                     const char *name, const char *path,
                                     const char *source) {
  if (entries->len == entries->cap) {
    size_t cap = entries->cap ? entries->cap * 2 : 16;
    seo_example_entry_t *next =
        (seo_example_entry_t *)realloc(entries->data,
                                       cap * sizeof(seo_example_entry_t));
    if (!next)
      return;
    entries->data = next;
    entries->cap = cap;
  }
  seo_example_entry_t *entry = &entries->data[entries->len];
  entry->name = strdup(name ? name : "");
  entry->path = strdup(path ? path : "");
  entry->source = strdup(source ? source : "");
  if (!entry->name || !entry->path || !entry->source) {
    free(entry->name);
    free(entry->path);
    free(entry->source);
    return;
  }
  entries->len++;
}

static void seo_example_entries_free(seo_example_entries_t *entries) {
  for (size_t i = 0; i < entries->len; i++) {
    free(entries->data[i].name);
    free(entries->data[i].path);
    free(entries->data[i].source);
  }
  free(entries->data);
  entries->data = NULL;
  entries->len = 0;
  entries->cap = 0;
}

static void append_project_examples_json(sb_t *json, const char *root,
                                         seo_example_entries_t *entries) {
  const char *examples_dir = "etc/labs/demo";
  char dir_path[PATH_MAX];
  if (!join_path(dir_path, sizeof(dir_path), root, examples_dir)) {
    sb_add(json, "[]");
    return;
  }
  DIR *dir = opendir(dir_path);
  if (!dir) {
    sb_add(json, "[]");
    return;
  }
  char **names = NULL;
  int names_n = 0, names_cap = 0;
  struct dirent *ent;
  while ((ent = readdir(dir))) {
    const char *name = ent->d_name;
    size_t n = strlen(name);
    if (n < 4 || strcmp(name + n - 3, ".ny") != 0)
      continue;
    if (names_n == names_cap) {
      int next_cap = names_cap ? names_cap * 2 : 16;
      char **next = (char **)realloc(names, (size_t)next_cap * sizeof(char *));
      if (!next)
        break;
      names = next;
      names_cap = next_cap;
    }
    names[names_n++] = strdup(name);
  }
  closedir(dir);
  qsort(names, (size_t)names_n, sizeof(char *), cmp_cstr_ptr);
  int first = 1;
  sb_add(json, "[");
  for (int i = 0; i < names_n; i++) {
    char path[PATH_MAX], *source = NULL;
    size_t source_n = 0;
    if (!join_path(path, sizeof(path), dir_path, names[i]) ||
        !read_file_bytes(path, &source, &source_n)) {
      free(names[i]);
      continue;
    }
    if (!first)
      sb_add(json, ",");
    first = 0;
    sb_add(json, "{\"name\":");
    sb_add_json_str(json, names[i]);
    sb_add(json, ",\"path\":");
    char rel[PATH_MAX];
    snprintf(rel, sizeof(rel), "%s/%s", examples_dir, names[i]);
    sb_add_json_str(json, rel);
    sb_add(json, ",\"source\":");
    sb_add_json_strn(json, source, source_n);
    sb_add(json, "}");
    if (entries)
      seo_example_entries_push(entries, names[i], rel, source ? source : "");
    free(source);
    free(names[i]);
  }
  free(names);
  sb_add(json, "]");
}

static void append_hero_data_json(sb_t *json, const char *root) {
  char path[PATH_MAX], *source = NULL;
  size_t source_n = 0;
  int has_source = 0;
  sb_t hero = {0};
  seo_example_entries_t examples = {0};
  sb_add(&hero, ",\"hero_source\":");
  if (join_path(path, sizeof(path), root, "etc/assets/website/herodoc.ny") &&
      read_file_bytes(path, &source, &source_n)) {
    has_source = 1;
    sb_add_json_strn(&hero, source, source_n);
  } else {
    sb_add(&hero, "null");
  }
  sb_add(&hero, ",\"project_examples\":");
  append_project_examples_json(&hero, root, &examples);
  const char *hero_c = hero.data ? hero.data : "";
  {
    FILE *batch = ny_read_begin();
    if (batch) {
      FILE *reference = tmpfile();
      if (reference) {
        int written = fputs(hero_c, reference) >= 0 &&
                      fputc('\n', reference) != EOF;
        int ok = written && ny_read_field(batch, has_source ? "1" : "0") &&
                 ny_read_field(batch, has_source ? source : "") &&
                 ny_read_decimal(batch, (long long)examples.len);
        for (size_t i = 0; ok && i < examples.len; i++)
          ok = ny_read_field(batch, examples.data[i].name) &&
               ny_read_field(batch, examples.data[i].path) &&
               ny_read_field(batch, examples.data[i].source);
        char *validated =
            ok ? ny_read_verified(batch, "doc-hero", reference) : NULL;
        if (validated) {
          free(hero.data);
          hero.data = validated;
          hero.len = strlen(validated);
          hero_c = validated;
        }
        fclose(reference);
      }
      fclose(batch);
    }
  }
  sb_add(json, hero_c);
  seo_example_entries_free(&examples);
  free(source);
  free(hero.data);
}

static void append_one_import_json(sb_t *json, const char *full,
                                   const char *module, const char *symbol,
                                   const char *alias, int *first) {
  if (!*first)
    sb_add(json, ",");
  *first = 0;
  sb_add(json, "{\"full_path\":");
  sb_add_json_str(json, full);
  sb_add(json, ",\"module_target\":");
  sb_add_json_str(json, module);
  sb_add(json, ",\"symbol_target\":");
  sb_add_json_str(json, symbol);
  sb_add(json, ",\"alias\":");
  if (alias)
    sb_add_json_str(json, alias);
  else
    sb_add(json, "null");
  sb_add(json, "}");
}

static char *parse_import_target(const char *body, size_t n, size_t *pos) {
  size_t p = *pos;
  if (p < n && (body[p] == '"' || body[p] == '\'')) {
    char q = body[p++];
    size_t start = p;
    while (p < n && body[p] != q) {
      if (body[p] == '\\' && p + 1 < n)
        p += 2;
      else
        p++;
    }
    char *target = strndup0(body + start, p - start);
    if (p < n)
      p++;
    *pos = p;
    return target;
  }
  size_t start = p;
  while (p < n &&
         (isalnum((unsigned char)body[p]) || body[p] == '_' || body[p] == '.'))
    p++;
  if (p == start)
    return NULL;
  *pos = p;
  return strndup0(body + start, p - start);
}

static int parse_import_symbol(const char *body, size_t n, size_t *pos,
                               char **sym_out, char **alias_out) {
  size_t p = *pos;
  while (p < n && (isspace((unsigned char)body[p]) || body[p] == ','))
    p++;
  size_t ss = p;
  while (p < n &&
         (isalnum((unsigned char)body[p]) || body[p] == '_' || body[p] == '*'))
    p++;
  if (p == ss)
    return 0;
  *sym_out = strndup0(body + ss, p - ss);
  *alias_out = NULL;
  while (p < n && isspace((unsigned char)body[p]))
    p++;
  if (p + 3 <= n && strncmp(body + p, "as ", 3) == 0) {
    p += 3;
    while (p < n && isspace((unsigned char)body[p]))
      p++;
    size_t as = p;
    while (p < n && (isalnum((unsigned char)body[p]) || body[p] == '_'))
      p++;
    *alias_out = strndup0(body + as, p - as);
  }
  *pos = p;
  return 1;
}

static void append_imports_json(sb_t *json, const char *body, size_t n) {
  sb_add(json, "[");
  int first = 1;
  for (size_t i = 0; i + 4 < n; i++) {
    if (!is_line_decl_at(body, i, "use "))
      continue;
    size_t p = i + 4;
    while (p < n && isspace((unsigned char)body[p]))
      p++;
    char *target = parse_import_target(body, n, &p);
    if (!target)
      continue;
    while (p < n && isspace((unsigned char)body[p]))
      p++;
    if (p < n && body[p] == '(') {
      p++;
      while (p < n && body[p] != ')') {
        char *sym = NULL, *alias = NULL;
        if (!parse_import_symbol(body, n, &p, &sym, &alias))
          break;
        sb_t full = {0};
        sb_add(&full, target);
        if (strcmp(sym, "*") != 0) {
          sb_add(&full, ".");
          sb_add(&full, sym);
        }
        append_one_import_json(json, full.data ? full.data : target, target,
                               sym, alias, &first);
        free(full.data);
        free(sym);
        free(alias);
      }
    } else {
      char *alias = NULL;
      if (p + 3 <= n && strncmp(body + p, "as ", 3) == 0) {
        p += 3;
        while (p < n && isspace((unsigned char)body[p]))
          p++;
        size_t as = p;
        while (p < n && (isalnum((unsigned char)body[p]) || body[p] == '_'))
          p++;
        alias = strndup0(body + as, p - as);
      }
      char *lastdot = strrchr(target, '.');
      char *module =
          lastdot ? strndup0(target, (size_t)(lastdot - target)) : strdup("");
      char *sym = strdup(lastdot ? lastdot + 1 : target);
      append_one_import_json(json, target, module, sym, alias, &first);
      free(alias);
      free(module);
      free(sym);
    }
    free(target);
  }
  sb_add(json, "]");
}

static void append_symbol_json(sb_t *json, const char *id_src, const char *name,
                               const char *kind, const char *doc,
                               const char *code, const char *imports_body,
                               size_t imports_n, char **seen_ids,
                               int *seen_id_n, int seen_id_cap,
                               int *first_sym) {
  char *id = unique_symbol_id(id_src, seen_ids, seen_id_n, seen_id_cap);
  if (!*first_sym)
    sb_add(json, ",");
  *first_sym = 0;
  sb_add(json, "{\"id\":");
  sb_add_json_str(json, id ? id : "");
  sb_add(json, ",\"name\":");
  sb_add_json_str(json, name ? name : "");
  sb_add(json, ",\"kind\":");
  sb_add_json_str(json, kind ? kind : "");
  sb_add(json, ",\"doc\":");
  sb_add_json_str(json, doc ? doc : "");
  sb_add(json, ",\"code\":");
  sb_add_json_str(json, code ? code : "");
  if (imports_body) {
    sb_add(json, ",\"imports\":");
    append_imports_json(json, imports_body, imports_n);
  }
  sb_add(json, "}");
  free(id);
}

static char *module_doc_with_generated_summary(const char *mod_name,
                                               const char *mod_doc,
                                               const char *decl_tail,
                                               size_t decl_tail_n) {
  (void)mod_name;
  (void)decl_tail;
  (void)decl_tail_n;
  return strdup(mod_doc ? mod_doc : "");
}

typedef struct {
  const char *body;
  size_t body_n;
  char orig[PATH_MAX];
  size_t next;
} bundle_chunk_t;

static int bundle_read_chunk(const char *bundle, size_t len, size_t start,
                             bundle_chunk_t *out) {
  size_t chunk_end = len;
  char orig[PATH_MAX] = "unknown";
  int had_marker = 0;
  size_t chunk_start = start;
  for (size_t i = chunk_start; i < len; i++) {
    if ((i == 0 || bundle[i - 1] == '\n') &&
        (starts_with_at(bundle, i, "#line ") ||
         starts_with_at(bundle, i, ";; Module from "))) {
      had_marker = 1;
      size_t line_end = i;
      while (line_end < len && bundle[line_end] != '\n')
        line_end++;
      if (starts_with_at(bundle, i, "#line ")) {
        const char *q1 = memchr(bundle + i, '"', line_end - i);
        const char *q2 =
            q1 ? memchr(q1 + 1, '"', (size_t)(bundle + line_end - q1 - 1))
               : NULL;
        if (q1 && q2) {
          size_t n = (size_t)(q2 - q1 - 1);
          if (n >= sizeof(orig))
            n = sizeof(orig) - 1;
          memmove(orig, q1 + 1, n);
          orig[n] = '\0';
        }
      } else {
        const char *p = bundle + i + strlen(";; Module from ");
        size_t n = (size_t)(bundle + line_end - p);
        if (n >= sizeof(orig))
          n = sizeof(orig) - 1;
        memmove(orig, p, n);
        orig[n] = '\0';
      }
      chunk_start = line_end < len ? line_end + 1 : line_end;
      break;
    }
  }
  if (!had_marker && chunk_start != 0)
    return 0;
  if (had_marker) {
    for (size_t i = chunk_start; i < len; i++) {
      if ((i == 0 || bundle[i - 1] == '\n') &&
          (starts_with_at(bundle, i, "#line ") ||
           starts_with_at(bundle, i, ";; Module from "))) {
        chunk_end = i;
        break;
      }
    }
  }
  out->body = bundle + chunk_start;
  out->body_n = chunk_end - chunk_start;
  memcpy(out->orig, orig, sizeof(orig));
  out->next = chunk_end;
  return 1;
}

/*
 * A repeated source marker can leave a comments-only preamble before
 * the actual module. Do not index it as a separate path-derived script.
 */
static int bundle_next_chunk(const char *bundle, size_t len, size_t start,
                             bundle_chunk_t *out) {
  while (bundle_read_chunk(bundle, len, start, out)) {
    size_t marker = (size_t)(out->body - (bundle + start));
    if (!marker || marker > len - out->next ||
        memcmp(bundle + start, bundle + out->next, marker))
      return 1;
    const char *p = out->body, *end = p + out->body_n;
    while (p < end) {
      if (isspace((unsigned char)*p))
        p++;
      else if (end - p >= 2 && p[0] == ';' && p[1] == ';') {
        while (p < end && *p != '\n')
          p++;
      } else
        return 1;
    }
    start = out->next;
  }
  return 0;
}

static char *parse_docs_json(const char *bundle, const char *root,
                             int *module_count, int *symbol_count) {
  sb_t json = {0};
  sb_add(&json,
         "[{\"name\":\"Overview\",\"module_doc\":\"Nytrix library reference.\","
         "\"symbols\":[],\"path\":[\"Home\"],\"markdown_docs\":");
  append_markdown_docs_json(&json, root);
  append_hero_data_json(&json, root);
  sb_add(&json, "}");

  size_t len = strlen(bundle);
  *module_count = 0;
  *symbol_count = 0;
  for (size_t chunk_start = 0; chunk_start < len;) {
    bundle_chunk_t chunk;
    if (!bundle_next_chunk(bundle, len, chunk_start, &chunk))
      break;
    chunk_start = chunk.next;
    const char *orig = chunk.orig;
    const char *body = chunk.body;
    size_t body_n = chunk.body_n;
    if (!docs_origin_is_lib(root, orig))
      continue;
    const char *mm = NULL;
    for (size_t i = 0; i + 7 < body_n; i++) {
      if (is_line_decl_at(body, i, "module ")) {
        mm = body + i;
        break;
      }
    }
    if (!mm) {
      char *mod_name = docs_origin_module_name(root, orig);
      char *mod_doc = leading_file_comments(body, body_n);
      sb_add(&json, ",{\"name\":");
      sb_add_json_str(&json, mod_name);
      sb_add(&json, ",\"module_doc\":");
      sb_add_json_str(&json, mod_doc ? mod_doc : "");
      sb_add(&json, ",\"symbols\":[");
      int first_sym = 1;
      char *seen_ids[20000];
      int seen_id_n = 0;

      for (size_t i = 0; i + 3 < body_n; i++) {
        ny_web_fn_decl_t fn = {0};
        if (!parse_fn_decl_at(body, body_n, i, &fn))
          continue;
        size_t p = fn.body_open;
        size_t closep = fn.body_close;
        char *doc = leading_comments(body, i);
        size_t code_start = 0;
        char *inner =
            extract_docstring(body + p + 1, closep - p - 1, &code_start);
        sb_t doc2 = {0};
        if (doc && *doc)
          sb_add(&doc2, doc);
        if (inner && *inner) {
          if (doc2.len)
            sb_add(&doc2, "\n\n");
          sb_add(&doc2, inner);
        }
        char *code = dedent_clean_code(body + p + 1 + code_start,
                                       closep - p - 1 - code_start);
        sb_t sig = {0};
        append_fn_signature(&sig, fn.name, &fn, body);
        append_symbol_json(
            &json, fn.name, sig.data, "function", doc2.data ? doc2.data : "",
            code, body + p + 1, closep - p - 1, seen_ids, &seen_id_n,
            (int)(sizeof(seen_ids) / sizeof(seen_ids[0])), &first_sym);
        (*symbol_count)++;
        ny_web_fn_decl_free(&fn);
        free(doc);
        free(inner);
        free(doc2.data);
        free(code);
        free(sig.data);
        i = closep;
      }

      sb_add(&json, "],\"path\":[");
      char *tmp = strdup(mod_name);
      int first_path = 1;
      for (char *part = strtok(tmp, "."); part; part = strtok(NULL, ".")) {
        if (!first_path)
          sb_add(&json, ",");
        first_path = 0;
        sb_add_json_str(&json, part);
      }
      free(tmp);
      sb_add(&json, "],\"orig_file\":");
      char *rel_orig = docs_origin_relative(root, orig);
      sb_add_json_str(&json, rel_orig ? rel_orig : orig);
      free(rel_orig);
      sb_add(&json, ",\"source\":");
      size_t source_n = 0;
      char *source_txt = ny_read_file_raw(orig, &source_n);
      if (source_txt) {
        sb_add_json_strn(&json, source_txt, source_n);
        free(source_txt);
      } else {
        sb_add_json_strn(&json, body, body_n);
      }
      sb_add(&json, "}");
      (*module_count)++;
      for (int sid = 0; sid < seen_id_n; sid++)
        free(seen_ids[sid]);
      free(mod_name);
      free(mod_doc);
    }
    if (mm) {
      size_t mp = (size_t)(mm - body) + 7;
      while (mp < body_n && isspace((unsigned char)body[mp]))
        mp++;
      size_t name_start = mp;
      while (mp < body_n && ny_symbol_path_char((unsigned char)body[mp]))
        mp++;
      char *mod_name = strndup0(body + name_start, mp - name_start);
      char *mod_doc = leading_comments(body, (size_t)(mm - body));
      size_t mdp = mp;
      while (mdp < body_n && isspace((unsigned char)body[mdp]))
        mdp++;
      if (mdp < body_n && body[mdp] == '(') {
        int depth = 1;
        mdp++;
        while (mdp < body_n && depth) {
          if (body[mdp] == '(')
            depth++;
          else if (body[mdp] == ')')
            depth--;
          mdp++;
        }
      }
      while (mdp < body_n && isspace((unsigned char)body[mdp]))
        mdp++;
      if (mdp < body_n && body[mdp] == '{')
        mdp++;
      size_t unused_code_start = 0;
      char *body_doc =
          extract_docstring(body + mdp, body_n - mdp, &unused_code_start);
      if (body_doc && *body_doc) {
        sb_t merged = {0};
        if (mod_doc && *mod_doc) {
          sb_add(&merged, mod_doc);
          sb_add(&merged, "\n\n");
        }
        sb_add(&merged, body_doc);
        free(mod_doc);
        mod_doc = merged.data ? merged.data : strdup("");
      }
      free(body_doc);
      char *generated_mod_doc = module_doc_with_generated_summary(
          mod_name, mod_doc, body + mp, body_n - mp);
      free(mod_doc);
      mod_doc = generated_mod_doc;
      sb_add(&json, ",{\"name\":");
      sb_add_json_str(&json, mod_name);
      sb_add(&json, ",\"module_doc\":");
      sb_add_json_str(&json, mod_doc);
      sb_add(&json, ",\"symbols\":[");
      int first_sym = 1;
      char *seen_ids[20000];
      int seen_id_n = 0;
      size_t ranges[20000][2];
      int range_n = 0;

      for (size_t i = 0; i + 3 < body_n; i++) {
        ny_web_fn_decl_t fn = {0};
        if (!parse_fn_decl_at(body, body_n, i, &fn))
          continue;
        size_t p = fn.body_open;
        size_t closep = fn.body_close;
        if (range_n < (int)(sizeof(ranges) / sizeof(ranges[0]))) {
          ranges[range_n][0] = i;
          ranges[range_n][1] = closep;
          range_n++;
        }
        char *doc = leading_comments(body, i);
        size_t code_start = 0;
        char *inner =
            extract_docstring(body + p + 1, closep - p - 1, &code_start);
        sb_t doc2 = {0};
        if (doc && *doc)
          sb_add(&doc2, doc);
        if (inner && *inner) {
          if (doc2.len)
            sb_add(&doc2, "\n\n");
          sb_add(&doc2, inner);
        }
        char *code = dedent_clean_code(body + p + 1 + code_start,
                                       closep - p - 1 - code_start);
        sb_t sig = {0};
        append_fn_signature(&sig, fn.name, &fn, body);
        append_symbol_json(
            &json, fn.name, sig.data, "function", doc2.data ? doc2.data : "",
            code, body + p + 1, closep - p - 1, seen_ids, &seen_id_n,
            (int)(sizeof(seen_ids) / sizeof(seen_ids[0])), &first_sym);
        (*symbol_count)++;
        ny_web_fn_decl_free(&fn);
        free(doc);
        free(inner);
        free(doc2.data);
        free(code);
        free(sig.data);
        i = closep;
      }

      const char *kinds[] = {"struct", "@repr(c) struct", "enum"};
      for (int kk = 0; kk < 3; kk++) {
        const char *kw = kinds[kk];
        size_t kwl = strlen(kw);
        char decl_kw[16];
        snprintf(decl_kw, sizeof(decl_kw), "%s ", kw);
        for (size_t i = 0; i + kwl + 1 < body_n; i++) {
          if (!is_line_decl_at(body, i, decl_kw))
            continue;
          int inside = 0;
          for (int r = 0; r < range_n; r++)
            if (ranges[r][0] <= i && i <= ranges[r][1])
              inside = 1;
          if (inside)
            continue;
          size_t p = i + kwl;
          while (p < body_n && isspace((unsigned char)body[p]))
            p++;
          size_t ns = p;
          while (p < body_n &&
                 (isalnum((unsigned char)body[p]) || body[p] == '_'))
            p++;
          if (p == ns)
            continue;
          char *nm = strndup0(body + ns, p - ns);
          const char *open = memchr(body + p, '{', body_n - p);
          if (!open) {
            free(nm);
            continue;
          }
          size_t op = (size_t)(open - body), closep = 0;
          if (!find_matching_brace(body, op, body_n, &closep)) {
            free(nm);
            continue;
          }
          char *doc = leading_comments(body, i);
          if (!doc || !*doc) {
            free(doc);
            sb_t d = {0};
            sb_add(&d, kw);
            sb_add(&d, " definition.");
            doc = d.data;
          }
          sb_t code = {0}, name = {0};
          char *inner = dedent_clean_code(body + op + 1, closep - op - 1);
          sb_add(&code, kw);
          sb_add(&code, " ");
          sb_add(&code, nm);
          sb_add(&code, " {\n");
          sb_add(&code, inner ? inner : "");
          sb_add(&code, "\n}");
          sb_add(&name, kw);
          sb_add(&name, " ");
          sb_add(&name, nm);
          append_symbol_json(&json, nm, name.data, kw, doc, code.data, NULL, 0,
                             seen_ids, &seen_id_n,
                             (int)(sizeof(seen_ids) / sizeof(seen_ids[0])),
                             &first_sym);
          (*symbol_count)++;
          free(nm);
          free(doc);
          free(inner);
          free(code.data);
          free(name.data);
          i = closep;
        }
      }

      const char *topkinds[] = {"extern fn ", "def ", "mut ", "alias "};
      for (int tk = 0; tk < 4; tk++) {
        const char *kw = topkinds[tk];
        size_t kwl = strlen(kw);
        for (size_t i = 0; i + kwl < body_n; i++) {
          if (!is_line_decl_at(body, i, kw))
            continue;
          int inside = 0;
          for (int r = 0; r < range_n; r++)
            if (ranges[r][0] <= i && i <= ranges[r][1])
              inside = 1;
          if (inside)
            continue;
          size_t p = i + kwl, name_end = p;
          char *nm = (tk == 1 || tk == 2)
                         ? parse_value_decl_name(body, body_n, p, &name_end)
                         : NULL;
          if (!nm) {
            size_t ns = p;
            while (p < body_n &&
                   (isalnum((unsigned char)body[p]) || body[p] == '_'))
              p++;
            if (p > ns) {
              nm = strndup0(body + ns, p - ns);
              name_end = p;
            }
          }
          if (!nm)
            continue;
          size_t le = name_end;
          while (le < body_n && body[le] != '\n')
            le++;
          char *code = trim_copy(body + i, le - i);
          char *doc = leading_comments(body, i);
          const char *kind = tk == 0   ? "extern"
                             : tk == 1 ? "constant"
                             : tk == 2 ? "variable"
                                       : "alias";
          if (!doc || !*doc) {
            free(doc);
            sb_t d = {0};
            sb_add(&d, kind);
            sb_add(&d, " definition.");
            doc = d.data;
          }
          sb_t name = {0};
          if (tk == 0)
            sb_add(&name, code);
          else if (tk == 3) {
            sb_add(&name, "alias ");
            sb_add(&name, nm);
          } else
            sb_add(&name, nm);
          append_symbol_json(&json, nm, name.data, kind, doc, code, NULL, 0,
                             seen_ids, &seen_id_n,
                             (int)(sizeof(seen_ids) / sizeof(seen_ids[0])),
                             &first_sym);
          (*symbol_count)++;
          free(nm);
          free(code);
          free(doc);
          free(name.data);
          i = le;
        }
      }

      sb_add(&json, "],\"path\":[");
      char *tmp = strdup(mod_name);
      int first_path = 1;
      for (char *part = strtok(tmp, "."); part; part = strtok(NULL, ".")) {
        if (!first_path)
          sb_add(&json, ",");
        first_path = 0;
        sb_add_json_str(&json, part);
      }
      free(tmp);
      sb_add(&json, "],\"orig_file\":");
      char *rel_orig = docs_origin_relative(root, orig);
      sb_add_json_str(&json, rel_orig ? rel_orig : orig);
      free(rel_orig);
      sb_add(&json, ",\"source\":");
      size_t source_n = 0;
      char *source_txt = ny_read_file_raw(orig, &source_n);
      if (source_txt) {
        sb_add_json_strn(&json, source_txt, source_n);
        free(source_txt);
      } else {
        sb_add_json_strn(&json, body, body_n);
      }
      sb_add(&json, "}");
      (*module_count)++;
      for (int sid = 0; sid < seen_id_n; sid++)
        free(seen_ids[sid]);
      free(mod_name);
      free(mod_doc);
    }
  }
  sb_add(&json, "]");
  return json.data;
}

typedef struct {
  char *kind;
  char *name;
  char *full_name;
  char *path;
  char *signature;
  char *keywords;
  char *doc;
  char *code;
  int line;
} doc_search_entry_t;

typedef struct {
  doc_search_entry_t *items;
  size_t len;
  size_t cap;
  size_t *dedup_slots;
  size_t dedup_cap;
  bool cli;
} doc_search_index_t;

static uint64_t doc_search_hash_field(uint64_t hash, const char *value) {
  const unsigned char *p = (const unsigned char *)(value ? value : "");
  while (*p) {
    hash ^= *p++;
    hash *= UINT64_C(1099511628211);
  }
  hash ^= 0xff;
  return hash * UINT64_C(1099511628211);
}

static uint64_t doc_search_entry_hash(int line, const char *kind,
                                      const char *full_name, const char *path,
                                      const char *signature,
                                      const char *keywords) {
  uint64_t hash = UINT64_C(14695981039346656037);
  hash = doc_search_hash_field(hash, kind);
  hash = doc_search_hash_field(hash, full_name);
  hash = doc_search_hash_field(hash, path);
  hash = doc_search_hash_field(hash, signature);
  hash = doc_search_hash_field(hash, keywords);
  hash ^= (uint32_t)line;
  hash *= UINT64_C(1099511628211);
  return hash;
}

static int doc_search_rehash(doc_search_index_t *idx, size_t capacity) {
  size_t *slots = (size_t *)calloc(capacity, sizeof(*slots));
  if (!slots)
    return 0;
  for (size_t i = 0; i < idx->len; i++) {
    const doc_search_entry_t *e = &idx->items[i];
    uint64_t hash = doc_search_entry_hash(e->line, e->kind, e->full_name,
                                          e->path, e->signature, e->keywords);
    size_t slot = (size_t)hash & (capacity - 1);
    while (slots[slot])
      slot = (slot + 1) & (capacity - 1);
    slots[slot] = i + 1;
  }
  free(idx->dedup_slots);
  idx->dedup_slots = slots;
  idx->dedup_cap = capacity;
  return 1;
}

static void doc_search_index_free(doc_search_index_t *idx) {
  if (!idx)
    return;
  for (size_t i = 0; i < idx->len; i++) {
    free(idx->items[i].kind);
    free(idx->items[i].name);
    free(idx->items[i].full_name);
    free(idx->items[i].path);
    free(idx->items[i].signature);
    free(idx->items[i].keywords);
    free(idx->items[i].doc);
    free(idx->items[i].code);
  }
  free(idx->items);
  free(idx->dedup_slots);
  idx->items = NULL;
  idx->len = 0;
  idx->cap = 0;
}

static int doc_keyword_line_value(const char *line, size_t n,
                                  const char **value, size_t *value_n) {
  size_t p = 0;
  while (p < n && isspace((unsigned char)line[p]))
    p++;
  while (p < n && (line[p] == ';' || line[p] == '#' || line[p] == '-')) {
    p++;
    while (p < n && isspace((unsigned char)line[p]))
      p++;
  }
  if (p + 8 > n || strncasecmp(line + p, "Keywords", 8) != 0)
    return 0;
  p += 8;
  while (p < n && isspace((unsigned char)line[p]))
    p++;
  if (p >= n || (line[p] != ':' && line[p] != '='))
    return 0;
  p++;
  while (p < n && isspace((unsigned char)line[p]))
    p++;
  size_t e = n;
  while (e > p && isspace((unsigned char)line[e - 1]))
    e--;
  if (value)
    *value = line + p;
  if (value_n)
    *value_n = e - p;
  return 1;
}

static char *doc_extract_keywords(const char *txt) {
  if (!txt || !*txt)
    return strdup("");
  sb_t out = {0};
  for (const char *line = txt; *line;) {
    const char *next = strchr(line, '\n');
    size_t n = next ? (size_t)(next - line) : strlen(line);
    const char *value = NULL;
    size_t value_n = 0;
    if (doc_keyword_line_value(line, n, &value, &value_n) && value_n > 0) {
      if (out.len)
        sb_add(&out, " ");
      sb_addn(&out, value, value_n);
    }
    if (!next)
      break;
    line = next + 1;
  }
  return out.data ? out.data : strdup("");
}

static char *doc_without_keyword_lines(const char *txt) {
  if (!txt || !*txt)
    return strdup("");
  sb_t out = {0};
  for (const char *line = txt; *line;) {
    const char *next = strchr(line, '\n');
    size_t n = next ? (size_t)(next - line) : strlen(line);
    if (!doc_keyword_line_value(line, n, NULL, NULL)) {
      if (out.len)
        sb_add(&out, "\n");
      sb_addn(&out, line, n);
    }
    if (!next)
      break;
    line = next + 1;
  }
  return out.data ? out.data : strdup("");
}

static char *doc_merge_keywords(const char *inherited, const char *local) {
  int has_inherited = inherited && *inherited;
  int has_local = local && *local;
  if (!has_inherited && !has_local)
    return strdup("");
  if (!has_inherited)
    return strdup(local);
  if (!has_local)
    return strdup(inherited);
  sb_t out = {0};
  sb_add(&out, inherited);
  sb_add(&out, " ");
  sb_add(&out, local);
  return out.data ? out.data : strdup("");
}

static int doc_search_add(doc_search_index_t *idx, const char *kind,
                          const char *name, const char *full_name,
                          const char *path, int line, const char *signature,
                          const char *keywords, const char *doc,
                          const char *code) {
  if (!idx || !name || !*name)
    return 0;
  const char *entry_kind = kind ? kind : "doc";
  const char *entry_full = (full_name && *full_name) ? full_name : name;
  const char *entry_path = path ? path : "";
  const char *entry_sig = signature ? signature : "";
  char *local_keywords = doc_extract_keywords(doc);
  char *entry_keywords_owned = doc_merge_keywords(keywords, local_keywords);
  char *entry_doc_owned = doc_without_keyword_lines(doc);
  const char *entry_keywords = entry_keywords_owned ? entry_keywords_owned : "";
  const char *entry_doc = entry_doc_owned ? entry_doc_owned : "";
  if (!idx->dedup_cap && !doc_search_rehash(idx, 512)) {
    free(local_keywords);
    free(entry_keywords_owned);
    free(entry_doc_owned);
    return 0;
  }
  if ((idx->len + 1) * 10 >= idx->dedup_cap * 7 &&
      !doc_search_rehash(idx, idx->dedup_cap * 2)) {
    free(local_keywords);
    free(entry_keywords_owned);
    free(entry_doc_owned);
    return 0;
  }
  uint64_t hash = doc_search_entry_hash(line, entry_kind, entry_full,
                                        entry_path, entry_sig, entry_keywords);
  size_t slot = (size_t)hash & (idx->dedup_cap - 1);
  while (idx->dedup_slots[slot]) {
    doc_search_entry_t *old = &idx->items[idx->dedup_slots[slot] - 1];
    if (old->line == line && strcmp(old->kind, entry_kind) == 0 &&
        strcmp(old->full_name, entry_full) == 0 &&
        strcmp(old->path, entry_path) == 0 &&
        strcmp(old->signature, entry_sig) == 0 &&
        strcmp(old->keywords ? old->keywords : "", entry_keywords) == 0) {
      free(local_keywords);
      free(entry_keywords_owned);
      free(entry_doc_owned);
      return 1;
    }
    slot = (slot + 1) & (idx->dedup_cap - 1);
  }
  if (idx->len == idx->cap) {
    size_t next_cap = idx->cap ? idx->cap * 2 : 256;
    doc_search_entry_t *next = (doc_search_entry_t *)realloc(
        idx->items, next_cap * sizeof(doc_search_entry_t));
    if (!next) {
      free(local_keywords);
      free(entry_keywords_owned);
      free(entry_doc_owned);
      return 0;
    }
    idx->items = next;
    idx->cap = next_cap;
  }
  doc_search_entry_t *e = &idx->items[idx->len++];
  memset(e, 0, sizeof(*e));
  e->kind = strdup(entry_kind);
  e->name = strdup(name);
  e->full_name = strdup(entry_full);
  e->path = strdup(entry_path);
  e->signature = strdup(entry_sig);
  e->keywords = strdup(entry_keywords);
  e->doc = strdup(entry_doc);
  e->code = strdup(code ? code : "");
  e->line = line;
  if (e->kind && e->full_name && e->path && e->signature && e->keywords)
    idx->dedup_slots[slot] = idx->len;
  free(local_keywords);
  free(entry_keywords_owned);
  free(entry_doc_owned);
  return e->kind && e->name && e->full_name && e->path && e->signature &&
         e->keywords && e->doc && e->code;
}

static char *display_path_for(const char *root, const char *path) {
  char cwd[PATH_MAX];
  if (path && *path && getcwd(cwd, sizeof(cwd))) {
    size_t n = strlen(cwd);
    if (strncmp(path, cwd, n) == 0 &&
        (path[n] == '/' || path[n] == '\\' || path[n] == '\0')) {
      const char *rel = path + n;
      while (*rel == '/' || *rel == '\\')
        rel++;
      sb_t out = {0};
      if (*rel)
        sb_add(&out, rel);
      else
        sb_add(&out, ".");
      return out.data ? out.data : strdup(path);
    }
  }
  if (root && path && *path) {
    size_t n = strlen(root);
    if (strncmp(path, root, n) == 0 &&
        (path[n] == '/' || path[n] == '\\' || path[n] == '\0')) {
      const char *rel = path + n;
      while (*rel == '/' || *rel == '\\')
        rel++;
      return strdup(*rel ? rel : ".");
    }
  }
  return strdup(path ? path : "");
}

static int line_number_at(const char *s, size_t pos) {
  int line = 1;
  for (size_t i = 0; i < pos; i++)
    if (s[i] == '\n')
      line++;
  return line;
}

static int docs_file_supported(const char *name) {
  return path_has_suffix(name, ".md") || path_has_suffix(name, ".txt") ||
         path_has_suffix(name, ".texi");
}

static char *ny_web_doc_collect_paths(const char *docs_dir);
static char *json_read_string(const char **pp);
static int collect_doc_files_from_ny(doc_search_index_t *idx, const char *root,
                                     const char *dir);
static char *markdown_heading_title(const char *line, size_t n) {
  size_t p = 0;
  while (p < n && p < 3 && (line[p] == ' ' || line[p] == '\t'))
    p++;
  size_t hashes = 0;
  while (p + hashes < n && line[p + hashes] == '#')
    hashes++;
  if (hashes == 0 || hashes > 6 || p + hashes >= n ||
      !isspace((unsigned char)line[p + hashes]))
    return NULL;
  p += hashes;
  while (p < n && isspace((unsigned char)line[p]))
    p++;
  size_t e = n;
  while (e > p && isspace((unsigned char)line[e - 1]))
    e--;
  while (e > p && line[e - 1] == '#')
    e--;
  while (e > p && isspace((unsigned char)line[e - 1]))
    e--;
  return e > p ? strndup0(line + p, e - p) : NULL;
}

/*
 * Validate the ordered section offsets against the original buffer before
 * adding anything. A malformed response discards the entire document batch.
 */
static char *doc_heading_rows(const char *text, size_t length) {
  if (!length || length > 1048576) return NULL;
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  char *rows = ny_read_field(batch, text)
                   ? ny_read_run(batch, "sections", 4 * length + 32)
                   : NULL;
  fclose(batch);
  if (!rows) return NULL;
  const char *line = text;
  long at = 1, previous = 0;
  for (char *row = rows; row;) {
    char *end;
    long number = strtol(row, &end, 10);
    if (number <= previous || number > (long)length+1 || *end != ' ')
      goto invalid;
    while (at < number) {
      line = strchr(line, '\n');
      if (!line) goto invalid;
      ++line;
      ++at;
    }
    ++end;
    size_t n = strcspn(end, "\n");
    if (!n && (previous || number != 1 || end[n])) goto invalid;
    if (n > strcspn(line, "\n")) goto invalid;
    previous = number;
    row = end[n] ? end+n+1 : NULL;
  }
  return rows;
invalid:
  free(rows);
  return NULL;
}

static void add_markdown_doc_entries(doc_search_index_t *idx, const char *root,
                                     const char *path, const char *txt) {
  char *display = display_path_for(root, path);
  char *stem = stem_name(path);
  if (!display || !stem) {
    free(display);
    free(stem);
    return;
  }

  int saw_heading = 0;
  size_t len = strlen(txt);
  size_t section_start = 0;
  int section_line = 1;
  char *rows = idx->cli ? doc_heading_rows(txt, len) : NULL;
  char *next = rows;
  char *section_title = NULL;
  int line = 1;

  for (size_t pos = 0; pos <= len;) {
    size_t line_start = pos;
    while (pos < len && txt[pos] != '\n')
      pos++;
    size_t line_len = pos - line_start;
    char *title = NULL;
    if (!rows) {
      title = markdown_heading_title(txt + line_start, line_len);
    } else if (next && strtol(next, NULL, 10) == line) {
      char *value = strchr(next, ' ') + 1;
      next = strchr(value, '\n');
      if (next) *next++ = 0;
      if (*value) title = strdup(value);
    }
    if (title) {
      saw_heading = 1;
      if (section_title) {
        char *section =
            trim_copy(txt + section_start, line_start - section_start);
        sb_t full = {0};
        sb_add(&full, display);
        sb_add(&full, "#");
        sb_add(&full, section_title);
        doc_search_add(idx, "doc", section_title,
                       full.data ? full.data : section_title, display,
                       section_line, "", NULL, section ? section : "", "");
        free(full.data);
        free(section);
      }
      free(section_title);
      section_title = title;
      section_start = line_start;
      section_line = line;
    }
    if (pos >= len)
      break;
    pos++;
    line++;
  }
  if (section_title) {
    char *section = trim_copy(txt + section_start, len - section_start);
    sb_t full = {0};
    sb_add(&full, display);
    sb_add(&full, "#");
    sb_add(&full, section_title);
    doc_search_add(idx, "doc", section_title,
                   full.data ? full.data : section_title, display, section_line,
                   "", NULL, section ? section : "", "");
    free(full.data);
    free(section);
    free(section_title);
  }
  if (!saw_heading) {
    char *body = trim_copy(txt, len);
    doc_search_add(idx, "doc", stem, display, display, 1, "", NULL,
                   body ? body : "", "");
    free(body);
  }
  free(rows);
  free(display);
  free(stem);
}

static void add_plain_doc_entry(doc_search_index_t *idx, const char *root,
                                const char *path, const char *txt) {
  char *display = display_path_for(root, path);
  char *stem = stem_name(path);
  char *excerpt = trim_copy(txt, strlen(txt));
  if (display && stem)
    doc_search_add(idx, "doc", stem, display, display, 1, "", NULL,
                   excerpt ? excerpt : "", "");
  free(display);
  free(stem);
  free(excerpt);
}

static bool collect_all_docs(doc_search_index_t *idx, const char *root) {
  char docs_dir[PATH_MAX], status_dir[PATH_MAX];
  if (!join_path(docs_dir, sizeof(docs_dir), root, "etc/docs") ||
      !join_path(status_dir, sizeof(status_dir), root, "status") ||
      !collect_doc_files_from_ny(idx, root, docs_dir))
    return false;
  if (path_is_dir(status_dir) &&
      !collect_doc_files_from_ny(idx, root, status_dir))
    return false;

  const char *info_dir = getenv("NYTRIX_DOC_INFO_DIR");
  if (!info_dir || !*info_dir)
    info_dir = getenv("NYTRIX_WEBDOC_INFO_DIR");
  if (info_dir && *info_dir && path_is_dir(info_dir) &&
      !collect_doc_files_from_ny(idx, root, info_dir))
    return false;
  return true;
}

static void append_symbol_entries_from_bundle(doc_search_index_t *idx,
                                              const char *bundle,
                                              const char *root,
                                              int *module_count,
                                              int *symbol_count) {
  size_t len = strlen(bundle);
  if (module_count)
    *module_count = 0;
  if (symbol_count)
    *symbol_count = 0;
  for (size_t chunk_start = 0; chunk_start < len;) {
    bundle_chunk_t chunk;
    if (!bundle_next_chunk(bundle, len, chunk_start, &chunk))
      break;
    chunk_start = chunk.next;
    const char *orig = chunk.orig;
    const char *body = chunk.body;
    size_t body_n = chunk.body_n;
    if (!docs_origin_is_lib(root, orig))
      continue;

    const char *mm = NULL;
    for (size_t i = 0; i + 7 < body_n; i++) {
      if (is_line_decl_at(body, i, "module ")) {
        mm = body + i;
        break;
      }
    }
    if (!mm) {
      char *doc = leading_file_comments(body, body_n);
      char *rel_orig = docs_origin_relative(root, orig);
      char *stem = stem_name(rel_orig ? rel_orig : orig);
      char *mod_name = docs_origin_module_name(root, orig);
      char *mod_keywords = doc_extract_keywords(doc);
      if (doc && *doc) {
        char *code = dedent_clean_code(body, body_n);
        if (stem && *stem) {
          doc_search_add(idx, "script", stem, rel_orig ? rel_orig : orig,
                         rel_orig ? rel_orig : orig, 1, "", NULL, doc,
                         code ? code : "");
          if (symbol_count)
            (*symbol_count)++;
        }
        free(code);
      }
      for (size_t i = 0; i + 3 < body_n; i++) {
        ny_web_fn_decl_t fn = {0};
        if (!parse_fn_decl_at(body, body_n, i, &fn))
          continue;
        size_t p = fn.body_open;
        size_t closep = fn.body_close;
        char *fn_doc = leading_comments(body, i);
        size_t code_start = 0;
        char *inner =
            extract_docstring(body + p + 1, closep - p - 1, &code_start);
        sb_t doc2 = {0};
        if (fn_doc && *fn_doc)
          sb_add(&doc2, fn_doc);
        if (inner && *inner) {
          if (doc2.len)
            sb_add(&doc2, "\n\n");
          sb_add(&doc2, inner);
        }
        sb_t display = {0}, sig = {0}, full = {0};
        if (mod_name && *mod_name && !strchr(fn.name, '.')) {
          sb_add(&display, mod_name);
          sb_add(&display, ".");
          sb_add(&full, mod_name);
          sb_add(&full, ".");
        }
        sb_add(&display, fn.name);
        sb_add(&full, fn.name);
        append_fn_signature(&sig, display.data ? display.data : fn.name, &fn,
                            body);
        char *code = dedent_clean_code(body + i, closep - i + 1);
        doc_search_add(idx, "function", fn.name,
                       full.data ? full.data : fn.name,
                       rel_orig ? rel_orig : orig, line_number_at(body, i),
                       sig.data ? sig.data : fn.name, mod_keywords,
                       doc2.data ? doc2.data : "", code ? code : "");
        if (symbol_count)
          (*symbol_count)++;
        ny_web_fn_decl_free(&fn);
        free(fn_doc);
        free(inner);
        free(doc2.data);
        free(display.data);
        free(sig.data);
        free(full.data);
        free(code);
        i = closep;
      }
      free(rel_orig);
      free(stem);
      free(mod_name);
      free(mod_keywords);
      free(doc);
      continue; /* A script has no module header to index. */
    }

    size_t mp = (size_t)(mm - body) + 7;
    while (mp < body_n && isspace((unsigned char)body[mp]))
      mp++;
    size_t name_start = mp;
    while (mp < body_n && ny_symbol_path_char((unsigned char)body[mp]))
      mp++;
    char *mod_name = strndup0(body + name_start, mp - name_start);
    char *mod_doc = leading_comments(body, (size_t)(mm - body));
    char *generated_mod_doc = module_doc_with_generated_summary(
        mod_name, mod_doc, body + mp, body_n - mp);
    free(mod_doc);
    mod_doc = generated_mod_doc;
    char *mod_keywords = doc_extract_keywords(mod_doc);
    char *rel_orig = docs_origin_relative(root, orig);
    int mod_line = line_number_at(body, (size_t)(mm - body));
    if (mod_name && *mod_name) {
      doc_search_add(idx, "module", mod_name, mod_name,
                     rel_orig ? rel_orig : orig, mod_line, "", NULL,
                     mod_doc ? mod_doc : "", "");
      if (module_count)
        (*module_count)++;
    }

    size_t ranges[20000][2];
    int range_n = 0;
    for (size_t i = 0; i + 3 < body_n; i++) {
      ny_web_fn_decl_t fn = {0};
      if (!parse_fn_decl_at(body, body_n, i, &fn))
        continue;
      size_t p = fn.body_open;
      size_t closep = fn.body_close;
      if (range_n < (int)(sizeof(ranges) / sizeof(ranges[0]))) {
        ranges[range_n][0] = i;
        ranges[range_n][1] = closep;
        range_n++;
      }
      char *doc = leading_comments(body, i);
      size_t code_start = 0;
      char *inner =
          extract_docstring(body + p + 1, closep - p - 1, &code_start);
      sb_t doc2 = {0};
      if (doc && *doc)
        sb_add(&doc2, doc);
      if (inner && *inner) {
        if (doc2.len)
          sb_add(&doc2, "\n\n");
        sb_add(&doc2, inner);
      }
      sb_t sig = {0};
      sb_t display = {0};
      if (mod_name && *mod_name && !strchr(fn.name, '.')) {
        sb_add(&display, mod_name);
        sb_add(&display, ".");
      }
      sb_add(&display, fn.name);
      append_fn_signature(&sig, display.data ? display.data : fn.name, &fn,
                          body);
      sb_t full = {0};
      if (mod_name && *mod_name && !strchr(fn.name, '.')) {
        sb_add(&full, mod_name);
        sb_add(&full, ".");
      }
      sb_add(&full, fn.name);
      char *code = dedent_clean_code(body + i, closep - i + 1);
      doc_search_add(idx, "function", fn.name, full.data ? full.data : fn.name,
                     rel_orig ? rel_orig : orig, line_number_at(body, i),
                     sig.data ? sig.data : fn.name, mod_keywords,
                     doc2.data ? doc2.data : "", code ? code : "");
      if (symbol_count)
        (*symbol_count)++;
      ny_web_fn_decl_free(&fn);
      free(doc);
      free(inner);
      free(doc2.data);
      free(sig.data);
      free(display.data);
      free(full.data);
      free(code);
      i = closep;
    }

    const char *kinds[] = {"struct", "@repr(c) struct", "enum"};
    for (int kk = 0; kk < 3; kk++) {
      const char *kw = kinds[kk];
      size_t kwl = strlen(kw);
      char decl_kw[16];
      snprintf(decl_kw, sizeof(decl_kw), "%s ", kw);
      for (size_t i = 0; i + kwl + 1 < body_n; i++) {
        if (!is_line_decl_at(body, i, decl_kw))
          continue;
        int inside = 0;
        for (int r = 0; r < range_n; r++)
          if (ranges[r][0] <= i && i <= ranges[r][1])
            inside = 1;
        if (inside)
          continue;
        size_t p = i + kwl;
        while (p < body_n && isspace((unsigned char)body[p]))
          p++;
        size_t ns = p;
        while (p < body_n &&
               (isalnum((unsigned char)body[p]) || body[p] == '_'))
          p++;
        if (p == ns)
          continue;
        char *nm = strndup0(body + ns, p - ns);
        const char *open = memchr(body + p, '{', body_n - p);
        if (!open) {
          free(nm);
          continue;
        }
        size_t op = (size_t)(open - body), closep = 0;
        if (!find_matching_brace(body, op, body_n, &closep)) {
          free(nm);
          continue;
        }
        char *doc = leading_comments(body, i);
        char *code = dedent_clean_code(body + i, closep - i + 1);
        sb_t full = {0}, sig = {0};
        if (mod_name && *mod_name) {
          sb_add(&full, mod_name);
          sb_add(&full, ".");
        }
        sb_add(&full, nm);
        sb_add(&sig, kw);
        sb_add(&sig, " ");
        sb_add(&sig, full.data ? full.data : nm);
        doc_search_add(idx, kw, nm, full.data ? full.data : nm,
                       rel_orig ? rel_orig : orig, line_number_at(body, i),
                       sig.data ? sig.data : nm, mod_keywords, doc ? doc : "",
                       code ? code : "");
        if (symbol_count)
          (*symbol_count)++;
        free(nm);
        free(doc);
        free(code);
        free(full.data);
        free(sig.data);
        i = closep;
      }
    }

    free(rel_orig);
    free(mod_name);
    free(mod_doc);
    free(mod_keywords);
  }
}

static char *doc_search_query_terms_copy(const char *query) {
  const char *src = query ? query : "";
  size_t n = strlen(src);
  char *out = (char *)malloc(n + 1);
  if (!out)
    return NULL;
  size_t w = 0;
  for (size_t i = 0; i < n; i++) {
    if (src[i] == '\\' && i + 1 < n && src[i + 1] == '|') {
      out[w++] = ' ';
      i++;
    } else if (src[i] == '|') {
      out[w++] = ' ';
    } else {
      out[w++] = src[i];
    }
  }
  out[w] = '\0';
  return out;
}

static void print_limited_text(const char *txt, int max_lines, int max_chars,
                               const char *prefix) {
  if (!txt || !*txt)
    return;
  int lines = 0, chars = 0, at_line_start = 1;
  for (const char *p = txt; *p; p++) {
    if (chars >= max_chars || lines >= max_lines) {
      printf("\n%s...%s\n", nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET));
      return;
    }
    if (at_line_start && prefix)
      fputs(prefix, stdout);
    fputc(*p, stdout);
    chars++;
    at_line_start = 0;
    if (*p == '\n') {
      lines++;
      at_line_start = 1;
    }
  }
  if (!at_line_start)
    fputc('\n', stdout);
}

static int low_value_snippet_line(const char *line, size_t n) {
  while (n && isspace((unsigned char)*line)) {
    line++;
    n--;
  }
  if (!n)
    return 1;
  if (line[0] == '#')
    return 1;
  if (n >= 3 && line[0] == '`' && line[1] == '`' && line[2] == '`')
    return 1;
  return doc_keyword_line_value(line, n, NULL, NULL);
}

static char *snippet_line_copy(const char *line, size_t n) {
  while (n && isspace((unsigned char)*line)) {
    line++;
    n--;
  }
  while (n && isspace((unsigned char)line[n - 1]))
    n--;
  if (n > 160)
    n = 160;
  return strndup0(line, n);
}

static char *snippet_around_term(const char *txt, const char *term) {
  if (!txt || !*txt || !term || !*term)
    return NULL;
  const char *scan = txt;
  while (*scan) {
    const char *hit = find_case(scan, term);
    if (!hit)
      return NULL;
    const char *line = hit;
    while (line > txt && line[-1] != '\n')
      line--;
    const char *end = hit;
    while (*end && *end != '\n')
      end++;
    size_t n = (size_t)(end - line);
    if (!low_value_snippet_line(line, n))
      return snippet_line_copy(line, n);
    scan = *end ? end + 1 : end;
  }
  return NULL;
}

static char *one_line_snippet_for_query(const char *txt, const char *query) {
  if (!txt)
    return strdup("");
  char *copy = doc_search_query_terms_copy(query);
  if (copy) {
    for (char *term = strtok(copy, " \t\r\n"); term;
         term = strtok(NULL, " \t\r\n")) {
      char *hit = snippet_around_term(txt, term);
      if (hit && *hit) {
        free(copy);
        return hit;
      }
      free(hit);
    }
    free(copy);
  }
  for (const char *line = txt; *line;) {
    const char *end = strchr(line, '\n');
    size_t n = end ? (size_t)(end - line) : strlen(line);
    if (!low_value_snippet_line(line, n))
      return snippet_line_copy(line, n);
    if (!end)
      break;
    line = end + 1;
  }
  return strdup("");
}

static char *keyword_snippet_for_query(const char *keywords,
                                       const char *query) {
  if (!keywords || !*keywords || !query || !*query)
    return NULL;
  char *copy = doc_search_query_terms_copy(query);
  if (!copy)
    return NULL;
  for (char *term = strtok(copy, " \t\r\n"); term;
       term = strtok(NULL, " \t\r\n")) {
    if (find_case(keywords, term)) {
      free(copy);
      return snippet_line_copy(keywords, strlen(keywords));
    }
  }
  free(copy);
  return NULL;
}

static void print_search_result(const doc_search_entry_t *e, int rank,
                                const char *query) {
  const char *title =
      e->signature && *e->signature ? e->signature : e->full_name;
  printf("%s%2d%s  %s%-9s%s %s%s%s", nyt_clr(NYT_GRAY), rank,
         nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN), e->kind, nyt_clr(NYT_RESET),
         nyt_clr(NYT_BOLD), title, nyt_clr(NYT_RESET));
  if (e->path && *e->path) {
    printf(" %s%s", nyt_clr(NYT_GRAY), e->path);
    if (e->line > 0)
      printf(":%d", e->line);
    printf("%s", nyt_clr(NYT_RESET));
  }
  fputc('\n', stdout);
  char *keyword_snippet = keyword_snippet_for_query(e->keywords, query);
  char *snippet = keyword_snippet
                      ? NULL
                      : one_line_snippet_for_query(
                            e->doc && *e->doc ? e->doc : e->code, query);
  if (keyword_snippet && *keyword_snippet)
    printf("    keywords: %s\n", keyword_snippet);
  else if (snippet && *snippet)
    printf("    %s\n", snippet);
  else if (e->keywords && *e->keywords)
    printf("    keywords: %s\n", e->keywords);
  free(keyword_snippet);
  free(snippet);
}

static void print_doc_entry_detail(const doc_search_entry_t *e) {
  const char *title =
      e->signature && *e->signature ? e->signature : e->full_name;
  printf("%s%s%s\n", nyt_clr(NYT_BOLD), title, nyt_clr(NYT_RESET));
  nyt_rule(stdout);
  nyt_kv("kind", "%s", e->kind);
  if (e->path && *e->path) {
    if (e->line > 0)
      nyt_kv("path", "%s:%d", e->path, e->line);
    else
      nyt_kv("path", "%s", e->path);
  }
  if (e->keywords && *e->keywords)
    nyt_kv("keywords", "%s", e->keywords);
  if (e->doc && *e->doc) {
    nyt_subheading("Docs");
    print_limited_text(e->doc, 80, 12000, NULL);
  }
  if (e->code && *e->code) {
    nyt_subheading("Source");
    print_limited_text(e->code, 160, 24000, NULL);
  }
}

static int build_search_index(doc_search_index_t *idx, const char *root,
                              const char *input, int include_docs,
                              int include_symbols, int *source_files,
                              int *module_count, int *symbol_count) {
  if (source_files)
    *source_files = 0;
  if (module_count)
    *module_count = 0;
  if (symbol_count)
    *symbol_count = 0;
  if (include_docs && !collect_all_docs(idx, root))
    return 0;
  if (include_symbols) {
    int src_n = 0;
    char *bundle = read_web_input_bundle(input, root, &src_n);
    if (!bundle)
      return 0;
    append_symbol_entries_from_bundle(idx, bundle, root, module_count,
                                      symbol_count);
    free(bundle);
    if (source_files)
      *source_files = src_n;
  }
  return 1;
}

typedef struct {
  const char *input;
  char *query;
  int include_docs;
  int include_symbols;
  int limit;
} doc_search_opts_t;

static void doc_search_print_usage(int get_one) {
  nyt_heading(get_one ? "Nytrix Docs Get" : "Nytrix Docs Search");
  printf("%susage:%s %sny doc %s%s %s[--input PATH] [--docs|--symbols] [-n "
         "N] QUERY%s\n\n",
         nyt_clr(NYT_BOLD), nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN),
         get_one ? "get" : "search", nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  printf("Fuzzy-searches Nytrix docs, modules, symbols, and documented "
         "scripts.\n");
}

static int doc_search_parse_args(int argc, char **argv, int get_one,
                                 doc_search_opts_t *opts, char *err,
                                 size_t err_sz) {
  memset(opts, 0, sizeof(*opts));
  opts->include_docs = 1;
  opts->include_symbols = 1;
  opts->limit = get_one ? 1 : 20;
  sb_t query_sb = {0};

  for (int i = 2; i < argc; i++) {
    const char *a = argv[i];
    if (ny_arg_match(a, "--help", "-h")) {
      doc_search_print_usage(get_one);
      return 1;
    }
    int color_mode = -2;
    int color_idx = i;
    int color_rc =
        ny_arg_consume_color(&color_idx, argc, argv, &color_mode, err, err_sz);
    if (color_rc < 0) {
      nyt_err("ny-doc", "%s", err);
      free(query_sb.data);
      return 2;
    }
    if (color_rc > 0) {
      ny_arg_apply_color_mode(color_mode);
      i = color_idx;
      continue;
    }
    if (ny_arg_match(a, "--input", "-i")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, err_sz)) {
        nyt_err("ny-doc", "%s", err);
        free(query_sb.data);
        return 2;
      }
      opts->input = v;
    } else if (ny_arg_match(a, "--limit", "-n")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 1, 200, &opts->limit, "limit",
                           err, err_sz)) {
        nyt_err("ny-doc", "%s", err);
        free(query_sb.data);
        return 2;
      }
    } else if (strcmp(a, "--docs") == 0) {
      opts->include_docs = 1;
      opts->include_symbols = 0;
    } else if (strcmp(a, "--symbols") == 0 || strcmp(a, "--functions") == 0) {
      opts->include_docs = 0;
      opts->include_symbols = 1;
    } else if (a[0] == '-') {
      nyt_err("ny-doc", "unknown option: %s", a);
      free(query_sb.data);
      return 2;
    } else {
      if (query_sb.len)
        sb_add(&query_sb, " ");
      sb_add(&query_sb, a);
    }
  }

  char *query = query_sb.data ? query_sb.data : strdup("");
  if (!query || !*query) {
    free(query);
    nyt_err("ny-doc", "missing search query");
    return 2;
  }
  opts->query = query;
  return 0;
}

static const char *doc_search_resolve_input(const char *root, const char *input,
                                            char *default_input) {
  if (input)
    return input;
  if (join_path(default_input, PATH_MAX, root, "core") &&
      path_is_dir(default_input))
    return default_input;
  return root;
}

static unsigned char doc_rank_lower(unsigned char c) {
  return c >= 'A' && c <= 'Z' ? (unsigned char)(c + ('a' - 'A')) : c;
}

static int doc_rank_equal_fold(const char *a, const char *b) {
  if (!a || !b)
    return (!a || !*a) && (!b || !*b);
  while (*a && *b &&
         doc_rank_lower((unsigned char)*a) ==
             doc_rank_lower((unsigned char)*b)) {
    ++a;
    ++b;
  }
  return *a == '\0' && *b == '\0';
}

static int doc_rank_boundary(const char *value, size_t at) {
  if (at == 0)
    return 1;
  unsigned char c = (unsigned char)value[at - 1];
  return c == '.' || c == '/' || c == '-' || c == '_' || c == ' ' ||
         (c >= 9 && c <= 13);
}

static int doc_rank_fuzzy(const char *candidate, const char *query) {
  size_t cn = strlen(candidate ? candidate : "");
  size_t qn = strlen(query ? query : "");
  if (!cn || !qn)
    return 0;
  if (qn <= cn) {
    for (size_t at = 0; at <= cn - qn; ++at) {
      size_t i = 0;
      while (i < qn && doc_rank_lower((unsigned char)candidate[at + i]) ==
                           doc_rank_lower((unsigned char)query[i]))
        ++i;
      if (i == qn) {
        int score = 10000 + (at == 0 ? 2000 : 0) +
                    (doc_rank_boundary(candidate, at) ? 700 : 0);
        size_t gap = cn - qn;
        if (gap > 0 && gap < 200)
          score += (int)(200 - gap);
        return score;
      }
    }
  }
  int score = 0, streak = 0;
  size_t last = SIZE_MAX;
  for (size_t qi = 0; qi < qn; ++qi) {
    size_t ci = last == SIZE_MAX ? 0 : last + 1;
    while (ci < cn && doc_rank_lower((unsigned char)candidate[ci]) !=
                          doc_rank_lower((unsigned char)query[qi]))
      ++ci;
    if (ci == cn)
      return 0;
    score += 20 + (doc_rank_boundary(candidate, ci) ? 20 : 0);
    if (last != SIZE_MAX && ci == last + 1) {
      ++streak;
      score += 15 + streak * 2;
    } else {
      streak = 0;
    }
    last = ci;
  }
  return score;
}

static int doc_rank_field_score(const char *field, const char *term,
                                int weight) {
  int score = doc_rank_fuzzy(field, term);
  return score ? score + weight : 0;
}

static int doc_rank_max(int a, int b) { return a > b ? a : b; }
static int doc_rank_min(int a, int b) { return a < b ? a : b; }

static int doc_rank_score_terms(const doc_search_entry_t *e, char *query) {
  const char *full = e->full_name ? e->full_name : "";
  const char *name = e->name ? e->name : "";
  if (*query) {
    if (doc_rank_equal_fold(full, query))
      return 1000000;
    if (doc_rank_equal_fold(name, query))
      return 950000;
    const char *leaf = strrchr(full, '.');
    if (leaf && doc_rank_equal_fold(leaf + 1, query))
      return 925000;
  }
  size_t qn = strlen(query), terms = 0, matched = 0, strong = 0;
  int total = 0;
  for (size_t start = 0; start < qn;) {
    while (start < qn && isspace((unsigned char)query[start]))
      ++start;
    if (start == qn)
      break;
    size_t end = start;
    while (end < qn && !isspace((unsigned char)query[end]))
      ++end;
    char saved = query[end];
    query[end] = '\0';
    const char *term = query + start;
    ++terms;
    const char *fields[] = {full,
                            name,
                            e->signature ? e->signature : "",
                            e->keywords ? e->keywords : "",
                            e->path ? e->path : "",
                            e->doc ? e->doc : "",
                            e->code ? e->code : ""};
    const int weights[] = {600, 550, 450, 700, 300, 80, 30};
    const int caps[] = {500, 650, 450, 700, 180, 550, 80};
    int scores[7], best = 0;
    for (size_t i = 0; i < 7; ++i) {
      scores[i] = doc_rank_field_score(fields[i], term, weights[i]);
      best = doc_rank_max(best, scores[i]);
    }
    if (best) {
      ++matched;
      if (best >= 10000)
        ++strong;
      total += best;
      for (size_t i = 0; i < 7; ++i)
        total += doc_rank_min(scores[i], caps[i]);
    }
    query[end] = saved;
    start = end;
  }
  if (!matched)
    return 0;
  if ((terms >= 4 && matched < terms - 1) || (terms == 3 && matched < 2))
    return 0;
  if (terms > 1 && matched < terms) {
    if (terms <= 2 || (matched * 2 < terms && !strong))
      return 0;
    total -= (int)(terms - matched) * 2400;
  }
  total += (int)matched * 1200;
  if (matched == terms)
    total += 3000;
  if (e->kind && strcmp(e->kind, "function") == 0) {
    const char *qualified = *full ? full : name;
    const char *dot = strrchr(qualified, '.');
    const char *leaf = dot ? dot + 1 : name;
    if (*leaf == '_' && !strchr(query, '_'))
      total -= 2500;
    else if (*leaf != '_')
      total += 300;
  }
  return total > 0 ? total : 1;
}

static int doc_rank_score(const doc_search_entry_t *e, char *query) {
  size_t qn = strlen(query ? query : "");
  if (!qn)
    return 0;
  int has_alt = 0;
  for (size_t i = 0; i < qn; ++i)
    if (query[i] == '|' ||
        (query[i] == '\\' && i + 1 < qn && query[i + 1] == '|')) {
      has_alt = 1;
      break;
    }
  if (!has_alt)
    return doc_rank_score_terms(e, query);
  int best = 0;
  size_t start = 0;
  for (size_t i = 0; i <= qn; ++i) {
    if (i < qn && query[i] != '|' &&
        !(query[i] == '\\' && i + 1 < qn && query[i + 1] == '|'))
      continue;
    size_t left = start, right = i;
    while (left < right && isspace((unsigned char)query[left]))
      ++left;
    while (right > left && isspace((unsigned char)query[right - 1]))
      --right;
    char saved = query[right];
    query[right] = '\0';
    best = doc_rank_max(best, doc_rank_score_terms(e, query + left));
    query[right] = saved;
    if (i < qn && query[i] == '\\')
      ++i;
    start = i + 1;
  }
  return best;
}

typedef struct {
  doc_search_entry_t *entry;
  size_t source_order;
  int score;
} doc_search_match_t;

static int doc_search_match_compare(const void *left, const void *right) {
  const doc_search_match_t *a = (const doc_search_match_t *)left;
  const doc_search_match_t *b = (const doc_search_match_t *)right;
  if (a->score != b->score)
    return a->score > b->score ? -1 : 1;
  int kind = strcmp(a->entry->kind ? a->entry->kind : "",
                    b->entry->kind ? b->entry->kind : "");
  if (kind)
    return kind;
  int name = strcmp(a->entry->full_name ? a->entry->full_name : "",
                    b->entry->full_name ? b->entry->full_name : "");
  if (name)
    return name;
  return (a->source_order > b->source_order) -
         (a->source_order < b->source_order);
}

static int *doc_rank_batch(doc_search_index_t *idx, const char *query) {
  FILE *batch = ny_read_begin();
  if (!batch)
    return NULL;
  int ok = ny_read_field(batch, query);
  for (size_t i = 0; ok && i < idx->len; ++i) {
    const doc_search_entry_t *e = &idx->items[i];
    ok = ny_read_field(batch, e->full_name) && ny_read_field(batch, e->name) &&
         ny_read_field(batch, e->signature) && ny_read_field(batch, e->keywords) &&
         ny_read_field(batch, e->path) && ny_read_field(batch, e->doc) &&
         ny_read_field(batch, e->code) && ny_read_field(batch, e->kind);
  }
  int *scores = ok ? ny_read_numbers(batch, "rank", idx->len) : NULL;
  fclose(batch);
  return scores;
}

static bool doc_search_collect_matches(doc_search_index_t *idx,
                                       const char *query, bool cli,
                                       doc_search_entry_t ***matches_out,
                                       size_t *match_n_out) {
  *matches_out = NULL;
  *match_n_out = 0;
  if (!idx->len)
    return true;
  doc_search_match_t *ranked =
      (doc_search_match_t *)malloc(idx->len * sizeof(*ranked));
  if (!ranked)
    return false;
  char *query_copy = strdup(query ? query : "");
  if (!query_copy) {
    free(ranked);
    return false;
  }
  int *scores = cli ? doc_rank_batch(idx, query_copy) : NULL;
  size_t count = 0;
  for (size_t i = 0; i < idx->len; ++i) {
    int score = scores ? scores[i] : doc_rank_score(&idx->items[i], query_copy);
    if (!score)
      continue;
    ranked[count++] = (doc_search_match_t){
        .entry = &idx->items[i], .source_order = i, .score = score};
  }
  free(scores);
  free(query_copy);
  if (count > 1)
    qsort(ranked, count, sizeof(*ranked), doc_search_match_compare);
  doc_search_entry_t **matches =
      count ? (doc_search_entry_t **)malloc(count * sizeof(*matches)) : NULL;
  if (count && !matches) {
    free(ranked);
    return false;
  }
  for (size_t i = 0; i < count; ++i)
    matches[i] = ranked[i].entry;
  free(ranked);
  *matches_out = matches;
  *match_n_out = count;
  return true;
}

static int ny_doc_search_main(int argc, char **argv, int get_one) {
  doc_search_opts_t opts = {0};
  char err[256];
  int rc = doc_search_parse_args(argc, argv, get_one, &opts, err, sizeof(err));
  if (rc != 0) {
    free(opts.query);
    return rc == 1 ? 0 : rc;
  }

  const char *root = find_nytrix_share_root();
  if (!root || !*root) {
    nyt_err("ny-doc", "failed to resolve nytrix share root");
    free(opts.query);
    return 1;
  }

  char default_input[PATH_MAX];
  const char *input = doc_search_resolve_input(root, opts.input, default_input);

  doc_search_index_t idx = {.cli = true};
  int source_files = 0, modules = 0, symbols = 0;
  if (!build_search_index(&idx, root, input, opts.include_docs,
                          opts.include_symbols, &source_files, &modules,
                          &symbols)) {
    doc_search_index_free(&idx);
    free(opts.query);
    nyt_err("ny-doc", "failed to build search index from %s", input);
    return 1;
  }

  doc_search_entry_t **matches = NULL;
  size_t match_n = 0;
  if (!doc_search_collect_matches(&idx, opts.query, true, &matches, &match_n)) {
    doc_search_index_free(&idx);
    free(opts.query);
    return 1;
  }

  if (get_one) {
    if (match_n == 0) {
      nyt_err("ny-doc", "no docs or symbols matched '%s'", opts.query);
      free(matches);
      doc_search_index_free(&idx);
      free(opts.query);
      return 1;
    }
    print_doc_entry_detail(matches[0]);
  } else {
    printf("%sny doc%s search '%s' %s(%zu matches, %zu indexed",
           nyt_clr(NYT_BOLD), nyt_clr(NYT_RESET), opts.query, nyt_clr(NYT_GRAY),
           match_n, idx.len);
    if (opts.include_symbols)
      printf(", %d modules, %d symbols, %d source files", modules, symbols,
             source_files);
    printf(")%s\n", nyt_clr(NYT_RESET));
    size_t shown = match_n < (size_t)opts.limit ? match_n : (size_t)opts.limit;
    for (size_t i = 0; i < shown; i++)
      print_search_result(matches[i], (int)i + 1, opts.query);
    if (shown < match_n)
      printf("%s... %zu more%s\n", nyt_clr(NYT_GRAY), match_n - shown,
             nyt_clr(NYT_RESET));
  }

  free(matches);
  doc_search_index_free(&idx);
  free(opts.query);
  return 0;
}

static char *replace_doc_template(const char *tpl, const char *data,
                                  const char *script, const char *css,
                                  const char *seo_head) {
  sb_t out = {0};
  const char *p = tpl;
  while (*p) {
    if (strncmp(p, "DATA_PLACEHOLDER", 16) == 0) {
      if (!sb_add_script_json(&out, data)) {
        free(out.data);
        return NULL;
      }
      p += 16;
    } else if (strncmp(p, "SCRIPT_PLACEHOLDER", 18) == 0) {
      sb_add(&out, script);
      p += 18;
    } else if (strncmp(p, "CSS_PLACEHOLDER", 15) == 0) {
      sb_add(&out, css);
      p += 15;
    } else if (strncmp(p, "SEO_PLACEHOLDER", 15) == 0) {
      sb_add(&out, seo_head ? seo_head : "");
      p += 15;
    } else {
      sb_addn(&out, p, 1);
      p++;
    }
  }
  if (!out.data)
    return NULL;
  const char *page = out.data;
  FILE *batch = ny_read_begin();
  if (batch) {
    FILE *reference = tmpfile();
    if (reference) {
      int written = fputs(page, reference) >= 0 &&
                    fputc('\n', reference) != EOF;
      int ok = written && ny_read_field(batch, tpl) &&
               ny_read_field(batch, data ? data : "") &&
               ny_read_field(batch, script ? script : "") &&
               ny_read_field(batch, css ? css : "") &&
               ny_read_field(batch, seo_head ? seo_head : "");
      char *validated =
          ok ? ny_read_verified(batch, "doc-template", reference) : NULL;
      if (validated) {
        free(out.data);
        return validated;
      }
      fclose(reference);
    }
    fclose(batch);
  }
  return out.data;
}

static void sb_add_html_escaped(sb_t *sb, const char *s);

static void append_site_url(sb_t *out, const char *site, const char *rel) {
  if (!site || !*site) {
    while (rel && *rel == '/')
      rel++;
    if (rel && *rel)
      sb_add(out, rel);
    return;
  }
  const char *base = site;
  sb_add(out, base);
  if (out->len && out->data[out->len - 1] != '/')
    sb_add(out, "/");
  while (rel && *rel == '/')
    rel++;
  if (rel && *rel)
    sb_add(out, rel);
}

typedef struct {
  char *route;
  char *title;
  char *path;
  time_t mtime;
} ny_doc_meta_entry_t;

typedef struct {
  ny_doc_meta_entry_t *data;
  size_t len;
  size_t cap;
} ny_doc_meta_list_t;

static char *ny_web_doc_collect_paths(const char *docs_dir);
static char *json_read_string(const char **pp);
static void ny_doc_meta_list_free(ny_doc_meta_list_t *list);

static void ny_doc_meta_list_push(ny_doc_meta_list_t *list, char *route,
                                  char *title, char *path, time_t mtime) {
  if (!list || !route || !title) {
    free(route);
    free(title);
    free(path);
    return;
  }
  if (list->len == list->cap) {
    size_t next_cap = list->cap ? list->cap * 2u : 32u;
    ny_doc_meta_entry_t *next = (ny_doc_meta_entry_t *)realloc(
        list->data, next_cap * sizeof(*list->data));
    if (!next) {
      free(route);
      free(title);
      free(path);
      return;
    }
    list->data = next;
    list->cap = next_cap;
  }
  list->data[list->len++] = (ny_doc_meta_entry_t){route, title, path, mtime};
}

static char *ny_doc_meta_title_from_source(const char *source) {
  if (!source)
    return NULL;
  size_t len = strlen(source), start = 0;
  while (start < len) {
    size_t stop = start;
    while (stop < len && source[stop] != '\n')
      ++stop;
    size_t left = start, right = stop;
    while (left < right && (source[left] == ' ' || source[left] == '\t'))
      ++left;
    if (right > left && source[right - 1] == '\r')
      --right;
    if (right - left >= 2 && source[left] == ';' && source[left + 1] == ';') {
      left += 2;
      while (left < right && (source[left] == ' ' || source[left] == '\t'))
        ++left;
      bool keywords =
          right - left >= 9 && strncasecmp(source + left, "keywords:", 9) == 0;
      if (!keywords) {
        size_t title_len = right - left;
        if (title_len && title_len < 256)
          return strndup0(source + left, title_len);
      }
    } else if (right > left && source[left] != '#') {
      break;
    }
    start = stop < len ? stop + 1 : len;
  }
  return NULL;
}

static bool ny_doc_meta_collect_from_ny(const char *root,
                                        ny_doc_meta_list_t *list) {
  if (!root || !list)
    return false;
  char docs_dir[PATH_MAX];
  if (!join_path(docs_dir, sizeof(docs_dir), root, "etc/docs"))
    return false;
  char *json = ny_web_doc_collect_paths(docs_dir);
  if (!json)
    return false;
  const char *p = json;
  while (isspace((unsigned char)*p))
    p++;
  if (*p != '[') {
    free(json);
    return false;
  }
  p++;
  bool ok = true;
  for (;;) {
    while (isspace((unsigned char)*p))
      p++;
    if (*p == ']') {
      p++;
      break;
    }
    char *doc_path = json_read_string(&p);
    if (!doc_path || !docs_file_supported(doc_path) ||
        !path_is_under(docs_dir, doc_path) || path_is_dir(doc_path)) {
      free(doc_path);
      ok = false;
      break;
    }
    char *route = doc_route_name(docs_dir, doc_path);
    char *source = ny_read_file_raw(doc_path, NULL);
    char *title = source ? ny_doc_meta_title_from_source(source) : NULL;
    free(source);
    if (!route || !title)
      if (route && !title)
        title = doc_title_from_route(route);
    if (!route || !title) {
      free(route);
      free(title);
      free(doc_path);
      ok = false;
      break;
    }
    struct stat st;
    time_t mtime = stat(doc_path, &st) == 0 ? st.st_mtime : 0;
    ny_doc_meta_list_push(list, route, title, doc_path, mtime);
    while (isspace((unsigned char)*p))
      ++p;
    if (*p == ',')
      ++p;
    else if (*p != ']') {
      ok = false;
      break;
    }
  }
  while (isspace((unsigned char)*p))
    p++;
  ok = ok && *p == '\0';
  free(json);
  if (!ok) {
    ny_doc_meta_list_free(list);
    return false;
  }
  return true;
}

static void append_doc_url(sb_t *out, const char *site, const char *route) {
  if (site && *site) {
    char rel[PATH_MAX];
    snprintf(rel, sizeof(rel), "%s/", route && *route ? route : "");
    append_site_url(out, site, rel);
    return;
  }
  sb_add(out, route && *route ? route : ".");
  if (route && *route)
    sb_add(out, "/");
}

static void append_doc_link_metadata(sb_t *out, const char *site,
                                     const ny_doc_meta_list_t *docs) {
  if (!out || !docs)
    return;
  for (size_t i = 0; i < docs->len; i++) {
    const char *route = docs->data[i].route;
    const char *title = docs->data[i].title;
    /*
     * info/ manuals have no static page; their links go to the source.
     */
    if (!route || !*route || !title || !*title || !strncmp(route, "info/", 5))
      continue;
    const char *rel =
        strncmp(route, "learn/", 6) == 0 || strncmp(route, "spec/", 5) == 0
            ? "help"
            : "section";
    sb_add(out, "    <link rel=\"");
    sb_add(out, rel);
    sb_add(out, "\" href=\"");
    append_doc_url(out, site, route);
    sb_add(out, "\" title=\"");
    sb_add_html_escaped(out, title);
    sb_add(out, "\" />\n");
  }
}

static void ny_doc_meta_list_free(ny_doc_meta_list_t *list) {
  if (!list)
    return;
  for (size_t i = 0; i < list->len; i++) {
    free(list->data[i].route);
    free(list->data[i].title);
    free(list->data[i].path);
  }
  free(list->data);
  memset(list, 0, sizeof(*list));
}

static void append_site_open_graph(sb_t *out, const char *site,
                                   const sb_t *root_url, const sb_t *logo_url,
                                   const sb_t *feed_url) {
  if (!site || !*site) {
    sb_add(out, "    <link rel=\"alternate\" type=\"application/rss+xml\" "
                "title=\"Nytrix RSS feed\" href=\"feed.xml\" />\n");
    return;
  }
  sb_add(out, "    <link rel=\"canonical\" href=\"");
  sb_add_html_escaped(out, root_url->data ? root_url->data : "");
  sb_add(out, "\" />\n    <meta property=\"og:url\" content=\"");
  sb_add_html_escaped(out, root_url->data ? root_url->data : "");
  sb_add(out, "\" />\n    <meta property=\"og:image\" content=\"");
  sb_add_html_escaped(out, logo_url->data ? logo_url->data : "");
  sb_add(out, "\" />\n    <meta property=\"og:image:secure_url\" content=\"");
  sb_add_html_escaped(out, logo_url->data ? logo_url->data : "");
  sb_add(out,
         "\" />\n    <meta property=\"og:image:width\" content=\"1200\" />\n"
         "    <meta property=\"og:image:height\" content=\"630\" />\n"
         "    <meta name=\"twitter:image\" content=\"");
  sb_add_html_escaped(out, logo_url->data ? logo_url->data : "");
  sb_add(out, "\" />\n    <link rel=\"sitemap\" type=\"application/xml\" "
              "href=\"sitemap.xml\" />\n");
  sb_add(out, "    <link rel=\"alternate\" type=\"application/rss+xml\" "
              "title=\"Nytrix RSS feed\" href=\"");
  sb_add_html_escaped(out, feed_url->data ? feed_url->data : "");
  sb_add(out, "\" />\n");
}

static void append_site_ld_json(sb_t *out, const char *site,
                                const char *doc_url,
                                const ny_doc_meta_list_t *docs) {
  sb_add(out, "    <script type=\"application/ld+json\">\n        {\n"
              "            \"@context\": \"https://schema.org\",\n"
              "            \"@graph\": [\n"
              "                {\n"
              "                    \"@type\": \"WebSite\",\n"
              "                    \"@id\": ");
  sb_add_script_json_str(out, doc_url);
  sb_add(out, ",\n                    \"name\": \"Nytrix Lang\",\n"
              "                    \"headline\": \"Nytrix native programming "
              "language manual\",\n"
              "                    \"description\": \"Nytrix language manual, "
              "quick start, examples, standard library API reference, and "
              "local documentation search.\",\n"
              "                    \"url\": ");
  sb_add_script_json_str(out, doc_url);
  sb_add(out, ",\n                    \"sameAs\": [");
  sb_add_script_json_str(out, "https://discord.gg/XQDR6DZWb");
  sb_add(out, ", ");
  sb_add_script_json_str(out, "https://mastodon.social/@nytrix");
  sb_add(out, "]");
  sb_add(out,
         ",\n                    \"about\": [\"native programming language\", "
         "\"compiler\", \"compile-time execution\", \"native FFI\", \"C ABI\", "
         "\"standard library\", \"networking\", \"native FFI\", \"parsing\"],\n"
         "                    \"hasPart\": [");
  bool first_part = true;
  for (size_t i = 0; i < docs->len; i++) {
    if (docs->data[i].route && !strncmp(docs->data[i].route, "info/", 5))
      continue;
    if (!first_part)
      sb_add(out, ",");
    first_part = false;
    sb_add(out, "\n                        {\"@type\":\"WebPage\",\"name\":");
    sb_add_script_json_str(out, docs->data[i].title ? docs->data[i].title : "");
    sb_add(out, ",\"url\":");
    sb_t page_url = {0};
    append_doc_url(&page_url, site, docs->data[i].route);
    sb_add_script_json_str(out, page_url.data ? page_url.data : "");
    free(page_url.data);
    sb_add(out, "}");
  }
  if (docs->len)
    sb_add(out, "\n                    ");
  sb_add(out, "],\n"
              "                    \"potentialAction\": {\n"
              "                        \"@type\": \"SearchAction\",\n"
              "                        \"target\": ");
  if (site && *site) {
    sb_t search_url = {0};
    append_site_url(&search_url, site, "?q={search_term_string}");
    sb_add_script_json_str(out, search_url.data ? search_url.data : "");
    free(search_url.data);
  } else {
    sb_add_script_json_str(out, "?q={search_term_string}");
  }
  sb_add(out, ",\n                        \"query-input\": \"required "
              "name=search_term_string\"\n"
              "                    }\n"
              "                },\n"
              "                {\n"
              "                    \"@type\": \"SoftwareSourceCode\",\n"
              "                    \"name\": \"Nytrix\",\n"
              "                    \"codeRepository\": ");
  sb_add_script_json_str(out, "https://github.com/nytrix-lang/nytrix");
  sb_add(
      out,
      ",\n                    \"programmingLanguage\": \"Nytrix\",\n"
      "                    \"license\": "
      "\"https://opensource.org/licenses/MIT\",\n"
      "                    \"runtimePlatform\": [\"Linux\", \"macOS\", "
      "\"Windows\"],\n"
      "                    \"description\": \"Nytrix is a compact native "
      "programming language with compile-time execution, native FFI, OS APIs, "
      "networking, parsing, UI, and source-linked documentation.\"\n"
      "                },\n"
      "                {\n"
      "                    \"@type\": \"TechArticle\",\n"
      "                    \"name\": \"Nytrix Documentation\",\n"
      "                    \"url\": ");
  sb_add_script_json_str(out, doc_url);
  sb_add(out, ",\n                    \"isPartOf\": {\"@id\": ");
  sb_add_script_json_str(out, doc_url);
  sb_add(out,
         "}\n                }\n            ]\n        }\n    </script>\n");
}

static char *render_site_head(const char *site, const char *root) {
  ny_doc_meta_list_t docs = {0};
  if (!ny_doc_meta_collect_from_ny(root, &docs)) {
    nyt_err("ny-doc", "Ny documentation metadata collection failed");
    return NULL;
  }
  sb_t root_url = {0}, logo_url = {0}, feed_url = {0}, out = {0};
  if (site && *site) {
    append_site_url(&root_url, site, "");
    append_site_url(&logo_url, site, "og.png");
    append_site_url(&feed_url, site, "feed.xml");
  }
  append_site_open_graph(&out, site, &root_url, &logo_url, &feed_url);
  append_doc_link_metadata(&out, site, &docs);
  const char *doc_url = (root_url.data && *root_url.data)
                            ? root_url.data
                            : "https://github.com/nytrix-lang/nytrix";
  append_site_ld_json(&out, site, doc_url, &docs);
  const char *head_page = out.data ? out.data : "";
  FILE *batch = ny_read_begin();
  if (batch) {
    FILE *reference = tmpfile();
    if (reference) {
      int written = fputs(head_page, reference) >= 0 &&
                    fputc('\n', reference) != EOF;
      int ok = written && ny_read_field(batch, site ? site : "");
      for (size_t i = 0; ok && i < docs.len; i++)
        ok = ny_read_field(batch, docs.data[i].route
                                   ? docs.data[i].route : "") &&
             ny_read_field(batch, docs.data[i].title
                                   ? docs.data[i].title : "");
      char *validated =
          ok ? ny_read_verified(batch, "doc-site-head", reference) : NULL;
      if (validated) {
        free(out.data);
        out.data = validated;
        out.len = strlen(validated);
      }
      fclose(reference);
    }
    fclose(batch);
  }
  ny_doc_meta_list_free(&docs);
  free(root_url.data);
  free(logo_url.data);
  free(feed_url.data);
  return out.data ? out.data : strdup("");
}

static void sb_add_xml_escaped(sb_t *sb, const char *s) {
  for (const char *p = s ? s : ""; *p; p++) {
    switch (*p) {
    case '&':
      sb_add(sb, "&amp;");
      break;
    case '<':
      sb_add(sb, "&lt;");
      break;
    case '>':
      sb_add(sb, "&gt;");
      break;
    case '"':
      sb_add(sb, "&quot;");
      break;
    default:
      sb_addn(sb, p, 1);
      break;
    }
  }
}

static void sb_add_html_escaped(sb_t *sb, const char *s) {
  sb_add_xml_escaped(sb, s);
}

static void sb_add_html_escapedn(sb_t *sb, const char *s, size_t n) {
  if (!s || n == 0)
    return;
  /*
   * Work out the final size first.  Documentation often contains many angle
   * brackets in code samples; appending each entity through sb_add() used to
   * reserve/check the buffer once per character.
   */
  size_t extra = 0;
  for (size_t i = 0; i < n; i++) {
    size_t add = 0;
    switch (s[i]) {
    case '&':
      add = 4;
      break;
    case '<':
    case '>':
      add = 3;
      break;
    case '"':
      add = 5;
      break;
    case '\0':
      break;
    default:
      continue;
    }
    if (extra > SIZE_MAX - add)
      return;
    extra += add;
  }
  if (extra > SIZE_MAX - n)
    return;
  size_t expanded = n + extra;
  if (expanded == SIZE_MAX || sb->len > SIZE_MAX - expanded - 1 ||
      !ny_strbuf_reserve(sb, expanded + 1))
    return;

  size_t write = sb->len;
  for (size_t i = 0; i < n; i++) {
    const char *entity = NULL;
    size_t entity_len = 0;
    switch (s[i]) {
    case '&':
      entity = "&amp;";
      entity_len = 5;
      break;
    case '<':
      entity = "&lt;";
      entity_len = 4;
      break;
    case '>':
      entity = "&gt;";
      entity_len = 4;
      break;
    case '"':
      entity = "&quot;";
      entity_len = 6;
      break;
    case '\0':
      break;
    default:
      sb->data[write++] = s[i];
      continue;
    }
    if (entity) {
      memcpy(sb->data + write, entity, entity_len);
      write += entity_len;
    }
  }
  sb->len = write;
  sb->data[write] = '\0';
}

static void append_static_site_end_html(sb_t *html, const char *feed_href) {
  sb_add(html,
         "<footer class=\"site-end\" aria-label=\"Nytrix feeds and social "
         "links\"><div class=\"site-end-head\"><h2>Updates</h2><p>Reader-ready "
         "RSS for docs, release notes, and API changes.</p></div><nav "
         "class=\"site-links\" aria-label=\"Nytrix social links\"><a "
         "class=\"primary\" href=\"");
  sb_add_html_escaped(html, feed_href && *feed_href ? feed_href : "feed.xml");
  sb_add(html,
         "\" rel=\"noopener noreferrer\" title=\"Open RSS feed\">RSS</a>"
         "<a href=\"https://discord.gg/XQDR6DZWb\" target=\"_blank\" "
         "rel=\"me noopener noreferrer\" title=\"Open Discord\">Discord</a>"
         "<a href=\"https://mastodon.social/@nytrix\" target=\"_blank\" "
         "rel=\"me noopener noreferrer\" title=\"Open Mastodon\">Mastodon</a>"
         "</nav></footer>");
}

static int safe_route_path_c(char *out, size_t out_n, const char *route) {
  if (!out || out_n == 0)
    return 0;
  size_t j = 0;
  for (const char *p = route ? route : ""; *p; p++) {
    unsigned char c = (unsigned char)*p;
    char ch = 0;
    if (isalnum(c) || c == '_' || c == '-')
      ch = (char)c;
    else if (c == '/' || c == '\\')
      ch = '/';
    else if (c == '.')
      ch = '-';
    else
      ch = '-';
    if (j + 1 >= out_n)
      return 0;
    if (ch == '/' && (j == 0 || out[j - 1] == '/'))
      continue;
    out[j++] = ch;
  }
  while (j > 0 && out[j - 1] == '/')
    j--;
  out[j] = '\0';
  return j > 0 && strstr(out, "..") == NULL;
}

static char *doc_dup_n(const char *p, size_t n) {
  char *out = (char *)malloc(n + 1);
  if (!out)
    return NULL;
  if (n)
    memcpy(out, p, n);
  out[n] = '\0';
  return out;
}

static int safe_route_path(char *out, size_t out_n, const char *route) {
  int ok = safe_route_path_c(out, out_n, route);
#ifdef NY_TOOL_READ_WORKER
  if (!ny_use_read_worker || !out || out_n == 0)
    return ok;
  FILE *batch = ny_read_begin();
  FILE *reference = batch ? tmpfile() : NULL;
  if (!batch || !reference) {
    if (reference) fclose(reference);
    if (batch) fclose(batch);
    return ok;
  }
  int written = ok ? (fputs("1\n", reference) >= 0 &&
                      fputs(out, reference) >= 0 &&
                      fputc('\n', reference) != EOF)
                   : (fputs("0\n", reference) >= 0);
  char *validated = NULL;
  if (written && ny_read_field(batch, route ? route : ""))
    validated = ny_read_verified(batch, "doc-route-safe", reference);
  fclose(reference);
  fclose(batch);
  if (!validated)
    return ok;
  int accepted = 0;
  if (!ok) {
    accepted = strcmp(validated, "0") == 0 ? 0 : ok;
  } else if (!strncmp(validated, "1\n", 2)) {
    const char *value = validated + 2;
    if (strlen(value) < out_n) {
      strcpy(out, value);
      ok = 1;
      accepted = 1;
    }
  }
  free(validated);
  return accepted;
#else
  return ok;
#endif
}

/*
 * Plan every documentation route and safe output path together. The worker
 * result must match the native plan byte for byte before it is used.
 */
static int web_route_plan(const char *base, const char **paths, size_t count,
                          char ***routes_out, char ***safes_out) {
  if (routes_out)
    *routes_out = NULL;
  if (safes_out)
    *safes_out = NULL;
  if (!routes_out || !safes_out || !count || count > 100000)
    return 0;
  char **routes = (char **)calloc(count, sizeof(*routes));
  char **safes = (char **)calloc(count, sizeof(*safes));
  if (!routes || !safes) {
    free(routes);
    free(safes);
    return 0;
  }
  int ok = 1;
  for (size_t i = 0; ok && i < count; i++) {
    routes[i] = doc_route_name(base, paths[i]);
    if (!routes[i]) {
      ok = 0;
      break;
    }
    char safe[PATH_MAX];
    if (safe_route_path_c(safe, sizeof(safe), routes[i]))
      safes[i] = strdup(safe);
  }
  if (ok) {
    int all_safe = 1;
    for (size_t i = 0; i < count; i++)
      if (!safes[i])
        all_safe = 0;
    sb_t reference = {0};
    int ref_ok = all_safe ? 1 : sb_add(&reference, "0\n");
    for (size_t i = 0; ref_ok && all_safe && i < count; i++)
      ref_ok = sb_add(&reference, routes[i]) && sb_add(&reference, "\n") &&
               sb_add(&reference, safes[i]) && sb_add(&reference, "\n");
    FILE *batch = ny_read_begin();
    if (batch && ref_ok) {
      int wrote = ny_read_field(batch, base ? base : "");
      for (size_t i = 0; wrote && i < count; i++)
        wrote = ny_read_field(batch, paths[i] ? paths[i] : "");
      if (wrote) {
        FILE *ref = tmpfile();
        if (ref) {
          if (fwrite(reference.data ? reference.data : "", 1, reference.len,
                     ref) == reference.len) {
            char *validated = ny_read_verified(batch, "doc-route-plan", ref);
            if (validated && all_safe && strcmp(validated, "0") != 0) {
              char **new_routes = (char **)calloc(count, sizeof(*new_routes));
              char **new_safes = (char **)calloc(count, sizeof(*new_safes));
              int parsed = new_routes && new_safes;
              const char *p = validated;
              for (size_t i = 0; parsed && i < count; i++) {
                const char *end = strchr(p, '\n');
                if (!end) {
                  parsed = 0;
                  break;
                }
                size_t n = (size_t)(end - p);
                new_routes[i] = strndup0(p, n);
                p = end + 1;
                end = strchr(p, '\n');
                if ((i + 1 < count) != (end != NULL)) {
                  parsed = 0;
                  break;
                }
                n = end ? (size_t)(end - p) : strlen(p);
                new_safes[i] = strndup0(p, n);
                p += n + (end ? 1 : 0);
                if (!new_routes[i] || !new_safes[i])
                  parsed = 0;
              }
              if (parsed && *p == '\0') {
                for (size_t i = 0; i < count; i++) {
                  free(routes[i]);
                  free(safes[i]);
                }
                free(routes);
                free(safes);
                routes = new_routes;
                safes = new_safes;
                new_routes = NULL;
                new_safes = NULL;
              }
              if (new_routes) {
                for (size_t i = 0; i < count; i++) {
                  free(new_routes[i]);
                  free(new_safes[i]);
                }
                free(new_routes);
                free(new_safes);
              }
            }
            free(validated);
          }
          fclose(ref);
        }
      }
      fclose(batch);
    }
    free(reference.data);
  }
  if (!ok) {
    for (size_t i = 0; i < count; i++) {
      free(routes[i]);
      free(safes[i]);
    }
    free(routes);
    free(safes);
    return 0;
  }
  *routes_out = routes;
  *safes_out = safes;
  return 1;
}

static char *markdown_summary_c(const char *md) {
  if (!md)
    return strdup("Nytrix documentation page.");
  int in_code = 0;
  for (const char *line = md; *line;) {
    const char *next = strchr(line, '\n');
    size_t n = next ? (size_t)(next - line) : strlen(line);
    const char *p = line;
    size_t len = n;
    while (len && isspace((unsigned char)*p)) {
      p++;
      len--;
    }
    while (len && isspace((unsigned char)p[len - 1]))
      len--;
    if (len >= 3 && strncmp(p, "```", 3) == 0) {
      in_code = !in_code;
    } else if (!in_code && len > 0 && p[0] != '#' && p[0] != '|' &&
               !(len >= 4 && !strncmp(p, "<!--", 4)) &&
               !(len >= 2 && p[0] == '-' && p[1] == ' ')) {
      sb_t out = {0};
      int bracket = 0, paren = 0;
      for (size_t i = 0; i < len && out.len < 190; i++) {
        char c = p[i];
        if (c == '[') {
          bracket = 1;
          continue;
        }
        if (c == ']') {
          bracket = 0;
          continue;
        }
        if (!bracket && c == '(') {
          paren = 1;
          continue;
        }
        if (paren) {
          if (c == ')')
            paren = 0;
          continue;
        }
        if (c == '`' || c == '*' || c == '_' || c == '~')
          continue;
        sb_addn(&out, &c, 1);
      }
      return out.data ? out.data : strdup("Nytrix documentation page.");
    }
    if (!next)
      break;
    line = next + 1;
  }
  return strdup("Nytrix documentation page.");
}

static char *markdown_summary(const char *md) {
#ifdef NY_TOOL_READ_WORKER
  char *fallback = markdown_summary_c(md);
  if (!fallback) return NULL;
  FILE *batch = ny_read_begin();
  if (batch) {
    FILE *reference = tmpfile();
    if (reference) {
      bool written = fputs(fallback, reference) >= 0 &&
                     fputc('\n', reference) != EOF;
      if (written && ny_read_field(batch, md ? md : "")) {
        char *out = ny_read_verified(batch, "doc-summary", reference);
        fclose(reference);
        fclose(batch);
        if (out) {
          free(fallback);
          return out;
        }
        return fallback;
      }
      fclose(reference);
    }
    fclose(batch);
  }
  return fallback;
#else
  return markdown_summary_c(md);
#endif
}

static int href_span_is_external(const char *href, size_t len) {
  if (!href || len == 0)
    return 0;
  if (len > 1 && href[0] == '/' && href[1] == '/')
    return 1;
  for (size_t i = 0; i < len; i++) {
    if (href[i] == ':')
      return 1;
    if (href[i] == '/' || href[i] == '#' || href[i] == '?')
      return 0;
  }
  return 0;
}

static int href_is_external(const char *href) {
  return href ? href_span_is_external(href, strlen(href)) : 0;
}

static char *doc_route_from_href_static_c(const char *base_route,
                                          const char *href,
                                          char **suffix_out) {
  if (suffix_out)
    *suffix_out = NULL;
  if (!href || !*href || href_is_external(href))
    return NULL;

  const char *hash = strchr(href, '#');
  const char *query = strchr(href, '?');
  size_t path_n = strlen(href);
  if (hash && (size_t)(hash - href) < path_n)
    path_n = (size_t)(hash - href);
  if (query && (size_t)(query - href) < path_n)
    path_n = (size_t)(query - href);
  char path[4096];
  if (path_n >= sizeof(path))
    return NULL;
  if (!path_n) {
    if (base_route && strlen(base_route) >= sizeof(path))
      return NULL;
    if (suffix_out)
      *suffix_out = strdup(href);
    return strdup(base_route ? base_route : "");
  }
  memcpy(path, href, path_n);
  path[path_n] = 0;
  for (char *p = path; *p; p++)
    if (*p == '\\')
      *p = '/';
  char *path_start = path;
  while (strncmp(path_start, "./", 2) == 0)
    path_start += 2;
  while (path_start[0] == '/')
    path_start++;
  if (strncmp(path_start, "etc/docs/", 9) == 0)
    path_start += 9;
  char *dot = strrchr(path_start, '.');
  int source_markdown = dot && !strcmp(dot, ".md");
  if (dot &&
      (!strcmp(dot, ".md") || !strcmp(dot, ".html") || !strcmp(dot, ".htm")))
    *dot = '\0';
  size_t l = strlen(path_start);
  if (!source_markdown && l >= 6 && strcmp(path_start + l - 6, "/index") == 0)
    path_start[l - 6] = '\0';

  char buf[sizeof(path)];
  size_t prefix = 0;
  if (*href != '/' && strncmp(href, "etc/docs/", 9) &&
      strncmp(path_start, "learn/", 6) && strncmp(path_start, "spec/", 5) &&
      base_route) {
    const char *slash = strrchr(base_route, '/');
    if (slash)
      prefix = (size_t)(slash - base_route);
  }
  size_t sep = prefix && *path_start;
  if (prefix >= sizeof(buf) || prefix + sep + strlen(path_start) >= sizeof(buf))
    return NULL;
  if (prefix)
    memcpy(buf, base_route, prefix);
  if (sep)
    buf[prefix++] = '/';
  strcpy(buf + prefix, path_start);
  char *parts[128];
  int n = 0;
  char *save = NULL;
  for (char *tok = strtok_r(buf, "/", &save); tok;
       tok = strtok_r(NULL, "/", &save)) {
    if (!tok[0] || !strcmp(tok, "."))
      continue;
    if (!strcmp(tok, "..")) {
      if (n > 0)
        n--;
      continue;
    }
    if (n == 128)
      return NULL;
    parts[n++] = tok;
  }
  if (suffix_out && href[path_n])
    *suffix_out = strdup(href + path_n);
  sb_t out = {0};
  for (int i = 0; i < n; i++) {
    if (i)
      sb_add(&out, "/");
    sb_add(&out, parts[i]);
  }
  return out.data ? out.data : strdup("");
}

static char *doc_route_from_href_static(const char *base_route,
                                        const char *href, char **suffix_out) {
  if (suffix_out)
    *suffix_out = NULL;
  char *fallback_suffix = NULL;
  char *fallback =
      doc_route_from_href_static_c(base_route, href, &fallback_suffix);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = 0;
      if (!fallback)
        written = fputs("0\n", reference) >= 0;
      else
        written = fprintf(reference, "1\n%zu\n%zu\n%s%s\n",
                          strlen(fallback),
                          strlen(fallback_suffix ? fallback_suffix : ""),
                          fallback, fallback_suffix ? fallback_suffix : "") > 0;
      char *validated = NULL;
      if (written &&
          ny_read_field(batch, base_route ? base_route : "") &&
          ny_read_field(batch, href ? href : ""))
        validated = ny_read_verified(batch, "doc-route-href", reference);
      if (validated) {
        if (!fallback) {
          if (strcmp(validated, "0") == 0) {
            free(fallback_suffix);
            fclose(reference);
            fclose(batch);
            return NULL;
          }
        } else {
          const char *p = validated;
          if (!strncmp(p, "1\n", 2)) {
            p += 2;
            char *end = NULL;
            unsigned long route_len = strtoul(p, &end, 10);
            if (end != p && *end == '\n') {
              p = end + 1;
              unsigned long suffix_len = strtoul(p, &end, 10);
              if (end != p && *end == '\n') {
                p = end + 1;
                if (strlen(p) == route_len + suffix_len) {
                  char *route = doc_dup_n(p, (size_t)route_len);
                  char *suffix = doc_dup_n(p + route_len, (size_t)suffix_len);
                  if (route && suffix) {
                    free(fallback);
                    free(fallback_suffix);
                    if (suffix_out)
                      *suffix_out = suffix;
                    else
                      free(suffix);
                    free(validated);
                    fclose(reference);
                    fclose(batch);
                    return route;
                  }
                  free(route);
                  free(suffix);
                }
              }
            }
          }
        }
        free(validated);
      }
    }
    if (reference) fclose(reference);
    if (batch) fclose(batch);
  }
#endif
  if (suffix_out)
    *suffix_out = fallback_suffix;
  else
    free(fallback_suffix);
  return fallback;
}

static char *static_href_for_doc_route_c(const char *from_route,
                                         const char *to_route,
                                         const char *suffix) {
  if (!to_route)
    return NULL;
  if (!strncmp(to_route, "src/", 4) || !strncmp(to_route, "core/", 5) ||
      !strncmp(to_route, "etc/", 4) || !strncmp(to_route, "info/", 5) ||
      !strcmp(to_route, "LICENSE")) {
    sb_t source = {0};
    const char *name = strrchr(to_route, '/');
    name = name ? name + 1 : to_route;
    sb_add(&source, strchr(name, '.') || !strcmp(name, "LICENSE")
                        ? "https://github.com/nytrix-lang/nytrix/blob/main/"
                        : "https://github.com/nytrix-lang/nytrix/tree/main/");
    if (!strncmp(to_route, "info/", 5))
      sb_add(&source, "etc/docs/");
    sb_add(&source, to_route);
    if (suffix)
      sb_add(&source, suffix);
    return source.data;
  }
  if (from_route && to_route && strcmp(from_route, to_route) == 0) {
    sb_t same = {0};
    sb_add(&same, suffix && *suffix ? suffix : "#");
    return same.data ? same.data : strdup("#");
  }
  int depth = 0;
  if (from_route && *from_route) {
    depth = 1;
    for (const char *p = from_route; *p; p++)
      if (*p == '/')
        depth++;
  }
  sb_t out = {0};
  for (int i = 0; i < depth; i++)
    sb_add(&out, "../");
  sb_add(&out, to_route && *to_route ? to_route : ".");
  if (out.len && out.data[out.len - 1] != '/')
    sb_add(&out, "/");
  if (suffix)
    sb_add(&out, suffix);
  return out.data ? out.data : strdup("#");
}

static char *static_href_for_doc_route(const char *from_route,
                                       const char *to_route,
                                       const char *suffix) {
  char *fallback = static_href_for_doc_route_c(from_route, to_route, suffix);
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = 0;
      if (!fallback)
        written = fputs("0\n", reference) >= 0;
      else
        written = fprintf(reference, "1\n%zu\n%s\n", strlen(fallback),
                          fallback) > 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, to_route ? "1" : "0") &&
          ny_read_field(batch, from_route ? from_route : "") &&
          ny_read_field(batch, to_route ? to_route : "") &&
          ny_read_field(batch, suffix ? "1" : "0") &&
          ny_read_field(batch, suffix ? suffix : ""))
        validated = ny_read_verified(batch, "doc-href", reference);
      if (validated) {
        if (!fallback) {
          if (strcmp(validated, "0") == 0) {
            fclose(reference);
            fclose(batch);
            return NULL;
          }
        } else if (!strncmp(validated, "1\n", 2)) {
          const char *p = validated + 2;
          char *end = NULL;
          unsigned long n = strtoul(p, &end, 10);
          if (end != p && *end == '\n' && strlen(end + 1) == n) {
            char *href = doc_dup_n(end + 1, n);
            if (href) {
              free(fallback);
              free(validated);
              fclose(reference);
              fclose(batch);
              return href;
            }
          }
        }
        free(validated);
      }
    }
    if (reference) fclose(reference);
    if (batch) fclose(batch);
  }
#endif
  return fallback;
}

static void markdown_render_inline(sb_t *out, const char *s, size_t n,
                                   const char *route) {
  int in_code = 0;
  for (size_t i = 0; i < n; i++) {
    char c = s[i];
    if (c == '\\' && i + 1 < n &&
        (s[i + 1] == '|' || (!in_code && ispunct((unsigned char)s[i + 1])))) {
      sb_add_html_escapedn(out, s + ++i, 1);
      continue;
    }
    if (!in_code && (c == '*' || c == '_')) {
      size_t width = i + 1 < n && s[i + 1] == c ? 2 : 1;
      size_t end = i + width;
      while (end < n &&
             (s[end] != c || (width == 2 && (end + 1 >= n || s[end + 1] != c))))
        end++;
      if (end < n) {
        sb_add(out, width == 2 ? "<strong>" : "<em>");
        markdown_render_inline(out, s + i + width, end - i - width, route);
        sb_add(out, width == 2 ? "</strong>" : "</em>");
        i = end + width - 1;
        continue;
      }
    }
    if (c == '`') {
      sb_add(out, in_code ? "</code>" : "<code>");
      in_code = !in_code;
      continue;
    }
    if (!in_code && c == '[') {
      const char *label_end = memchr(s + i + 1, ']', n - i - 1);
      if (label_end && (size_t)(label_end - s + 1) < n && label_end[1] == '(') {
        const char *href_start = label_end + 2;
        const char *href_end = memchr(href_start, ')', s + n - href_start);
        if (href_end) {
          size_t href_n = (size_t)(href_end - href_start);
          if (href_span_is_external(href_start, href_n)) {
            /*
             * External links need no route normalization or temporary copy.
             */
            sb_add(out, "<a href=\"");
            sb_add_html_escapedn(out, href_start, href_n);
            sb_add(out, "\" rel=\"noopener noreferrer\">");
            markdown_render_inline(out, s + i + 1,
                                   (size_t)(label_end - (s + i + 1)), route);
            sb_add(out, "</a>");
            i = (size_t)(href_end - s);
            continue;
          }
          char *href = strndup0(href_start, (size_t)(href_end - href_start));
          char *anchor = NULL;
          char *doc_route = doc_route_from_href_static(route, href, &anchor);
          char *final_href =
              doc_route ? static_href_for_doc_route(route, doc_route, anchor)
                        : NULL;
          sb_add(out, "<a href=\"");
          sb_add_html_escaped(out, final_href ? final_href : href);
          if (!doc_route && href_is_external(href))
            sb_add(out, "\" rel=\"noopener noreferrer\"");
          else
            sb_add(out, "\"");
          sb_add(out, ">");
          markdown_render_inline(out, s + i + 1,
                                 (size_t)(label_end - (s + i + 1)), route);
          sb_add(out, "</a>");
          free(href);
          free(anchor);
          free(doc_route);
          free(final_href);
          i = (size_t)(href_end - s);
          continue;
        }
      }
    }
    if (!in_code && c == '[') {
      sb_add_html_escapedn(out, s + i, 1);
      continue;
    }
    size_t start = i;
    do {
      i++;
    } while (i < n && s[i] != '`' && s[i] != '\\' &&
             (in_code || (s[i] != '[' && s[i] != '*' && s[i] != '_')));
    sb_add_html_escapedn(out, s + start, i - start);
    i--;
  }
  if (in_code)
    sb_add(out, "</code>");
}

static int markdown_table_separator(const char *p, size_t len) {
  for (size_t i = 0; i < len; i++) {
    char c = p[i];
    if (c == '|' || c == '-' || c == ':' || isspace((unsigned char)c))
      continue;
    return 0;
  }
  return 1;
}

static void markdown_render_table_row(sb_t *out, const char *p, size_t len,
                                      const char *route) {
  if (markdown_table_separator(p, len))
    return;
  sb_add(out, "<tr>");
  size_t start = 0;
  if (start < len && p[start] == '|')
    start++;
  while (start < len) {
    size_t end = start;
    while (end < len) {
      if (p[end] == '\\' && end + 1 < len) {
        end += 2;
        continue;
      }
      if (p[end] == '|')
        break;
      end++;
    }
    size_t next = end < len ? end + 1 : end;
    size_t cell_start = start;
    size_t cell_end = end;
    while (cell_start < cell_end && isspace((unsigned char)p[cell_start]))
      cell_start++;
    while (cell_end > cell_start && isspace((unsigned char)p[cell_end - 1]))
      cell_end--;
    sb_add(out, "<td>");
    markdown_render_inline(out, p + cell_start, cell_end - cell_start, route);
    sb_add(out, "</td>");
    start = next;
  }
  sb_add(out, "</tr>\n");
}

static void render_md_close_structures(sb_t *out, int *in_ul, int *in_table) {
  if (*in_ul) {
    sb_add(out, "</ul>\n");
    *in_ul = 0;
  }
  if (*in_table) {
    sb_add(out, "</tbody></table>\n");
    *in_table = 0;
  }
}

static void render_md_code_block(sb_t *out, const char *p, size_t len,
                                 int closing) {
  if (closing) {
    sb_add(out, "</code></pre>\n");
    return;
  }
  sb_add(out, "<pre><code");
  size_t off = 3;
  while (off < len && isspace((unsigned char)p[off]))
    off++;
  size_t lang_start = off;
  while (off < len &&
         (isalnum((unsigned char)p[off]) || p[off] == '_' || p[off] == '-'))
    off++;
  if (off > lang_start) {
    sb_add(out, " class=\"language-");
    sb_add_html_escapedn(out, p + lang_start, off - lang_start);
    sb_add(out, "\"");
  } else {
    sb_add(out, " class=\"language-ny\"");
  }
  sb_add(out, ">");
}

static void render_md_heading(sb_t *out, const char *p, size_t len,
                              const char *route) {
  int level = 0;
  while ((size_t)level < len && p[level] == '#')
    level++;
  if (level < 1)
    level = 1;
  if (level > 4)
    level = 4;
  size_t off = (size_t)level;
  while (off < len && isspace((unsigned char)p[off]))
    off++;
  char tag[16];
  snprintf(tag, sizeof(tag), "h%d", level);
  sb_add(out, "<");
  sb_add(out, tag);
  sb_add(out, " id=\"");
  for (size_t i = off; i < len; i++) {
    unsigned char c = (unsigned char)p[i];
    if (isalnum(c) || c == '_' || c == '-' || c >= 128) {
      char lower = c < 128 ? (char)tolower(c) : (char)c;
      sb_addn(out, &lower, 1);
    } else if (isspace(c)) {
      sb_add(out, "-");
    }
  }
  sb_add(out, "\">");
  markdown_render_inline(out, p + off, len - off, route);
  sb_add(out, "</");
  sb_add(out, tag);
  sb_add(out, ">\n");
}

static void render_md_list_item(sb_t *out, const char *p, size_t len,
                                const char *route) {
  size_t off = 2;
  while (off < len && isspace((unsigned char)p[off]))
    off++;
  sb_add(out, "<li>");
  markdown_render_inline(out, p + off, len - off, route);
  sb_add(out, "</li>\n");
}

static void render_md_paragraph(sb_t *out, const char *p, size_t len,
                                const char *route) {
  sb_add(out, "<p>");
  markdown_render_inline(out, p, len, route);
  sb_add(out, "</p>\n");
}

static void render_md_blockquote(sb_t *out, const char *p, size_t len,
                                 const char *route, int *in_quote) {
  size_t off = 1;
  while (off < len && isspace((unsigned char)p[off]))
    off++;
  if (!*in_quote) {
    sb_add(out, "<blockquote class=\"callout\">\n");
    *in_quote = 1;
  }
  sb_add(out, "<p>");
  markdown_render_inline(out, p + off, len - off, route);
  sb_add(out, "</p>\n");
}

static void render_md_line(sb_t *out, const char *p, size_t len,
                           const char *route, int *in_ul, int *in_table,
                           int *in_quote) {
  if (len == 0) {
    render_md_close_structures(out, in_ul, in_table);
  } else if (p[0] == '#') {
    render_md_close_structures(out, in_ul, in_table);
    render_md_heading(out, p, len, route);
  } else if (p[0] == '>') {
    render_md_close_structures(out, in_ul, in_table);
    render_md_blockquote(out, p, len, route, in_quote);
  } else if (len >= 2 && p[0] == '-' && isspace((unsigned char)p[1])) {
    if (*in_table) {
      sb_add(out, "</tbody></table>\n");
      *in_table = 0;
    }
    if (!*in_ul) {
      sb_add(out, "<ul>\n");
      *in_ul = 1;
    }
    render_md_list_item(out, p, len, route);
  } else if (p[0] == '|') {
    if (*in_ul) {
      sb_add(out, "</ul>\n");
      *in_ul = 0;
    }
    if (!*in_table) {
      sb_add(out, "<table><tbody>\n");
      *in_table = 1;
    }
    markdown_render_table_row(out, p, len, route);
  } else {
    render_md_close_structures(out, in_ul, in_table);
    render_md_paragraph(out, p, len, route);
  }
}

static int markdown_raw_block(const char *p, size_t len) {
  if (len >= sizeof("<figure data-clip=</figure>") - 1 &&
      !strncmp(p, "<figure data-clip=", sizeof("<figure data-clip=") - 1) &&
      !memcmp(p + len - 9, "</figure>", 9))
    return 1;
  static const char *const prefixes[] = {
      "<div",       "</div>",    "<img ",      "<details>",
      "</details>", "<summary>", "</summary>", "<svg"};
  for (size_t i = 0; i < sizeof(prefixes) / sizeof(prefixes[0]); i++) {
    size_t n = strlen(prefixes[i]);
    if (len >= n && !strncmp(p, prefixes[i], n))
      return 1;
  }
  return 0;
}

static char *render_markdown_static(const char *md, const char *route) {
  sb_t out = {0};
  size_t source_len = md ? strlen(md) : 0;
  /*
   * Most output bytes are input text plus compact tags.  Reserving the input
   * once avoids repeated reallocations for large pages while keeping the
   * reserve proportional to source size.
   */
  if (source_len < SIZE_MAX - 1)
    (void)ny_strbuf_reserve(&out, source_len + 1);
  int in_code = 0, in_svg = 0, in_ul = 0, in_table = 0, in_comment = 0,
      in_quote = 0;
  int ordered = 0, list_item = 0;
  sb_t paragraph = {0};
  for (const char *line = md ? md : ""; *line;) {
    const char *next = strchr(line, '\n');
    size_t n = next ? (size_t)(next - line) : strlen(line);
    const char *p = line;
    size_t len = n;
    while (len && (p[len - 1] == '\r' || p[len - 1] == '\n'))
      len--;
    size_t code_len = len;
    while (len && isspace((unsigned char)*p)) {
      p++;
      len--;
    }
    int fence = len >= 3 && !strncmp(p, "```", 3);
    if (in_code && !fence) {
      sb_add_html_escapedn(&out, line, code_len);
      sb_add(&out, "\n");
    } else {
      while (len && isspace((unsigned char)p[len - 1]))
        len--;
      int quote = len > 0 && p[0] == '>';
      if (in_quote && !quote) {
        sb_add(&out, "</blockquote>\n");
        in_quote = 0;
      }
      if (in_comment || (len >= 4 && !strncmp(p, "<!--", 4))) {
        in_comment = 1;
        for (size_t j = 0; j + 2 < len; j++) {
          if (!strncmp(p + j, "-->", 3)) {
            in_comment = 0;
            break;
          }
        }
        if (!next)
          break;
        line = next + 1;
        continue;
      }
      size_t marker = 0;
      int next_ordered = 0;
      if (len >= 2 && (p[0] == '-' || p[0] == '*') &&
          isspace((unsigned char)p[1])) {
        marker = 2;
      } else {
        while (marker < len && isdigit((unsigned char)p[marker]))
          marker++;
        if (marker && marker + 1 < len &&
            (p[marker] == '.' || p[marker] == ')') &&
            isspace((unsigned char)p[marker + 1])) {
          marker += 2;
          next_ordered = 1;
        } else {
          marker = 0;
        }
      }
      int raw = in_svg || markdown_raw_block(p, len);
      int boundary = !len || p[0] == '#' || p[0] == '>' || p[0] == '|' ||
                     fence || marker || raw;
      if (boundary && paragraph.len) {
        sb_add(&out, list_item ? "<li>" : "<p>");
        markdown_render_inline(&out, paragraph.data, paragraph.len, route);
        sb_add(&out, list_item ? "</li>\n" : "</p>\n");
        paragraph.len = 0;
        paragraph.data[0] = '\0';
      }
      if (marker) {
        if (in_table) {
          sb_add(&out, "</tbody></table>\n");
          in_table = 0;
        }
        if (in_ul && ordered != next_ordered) {
          sb_add(&out, ordered ? "</ol>\n" : "</ul>\n");
          in_ul = 0;
        }
        ordered = next_ordered;
        if (!in_ul) {
          sb_add(&out, ordered ? "<ol>\n" : "<ul>\n");
          in_ul = 1;
        }
        list_item = 1;
        sb_addn(&paragraph, p + marker, len - marker);
      } else if (boundary) {
        if (in_ul) {
          sb_add(&out, ordered ? "</ol>\n" : "</ul>\n");
          in_ul = 0;
        }
        list_item = 0;
        if (raw) {
          render_md_close_structures(&out, &in_ul, &in_table);
          sb_addn(&out, p, len);
          sb_add(&out, "\n");
          if (!in_svg && len >= 4 && !strncmp(p, "<svg", 4))
            in_svg = 1;
          else if (in_svg && len >= 6 && !strncmp(p, "</svg>", 6))
            in_svg = 0;
        } else if (fence) {
          render_md_close_structures(&out, &in_ul, &in_table);
          render_md_code_block(&out, p, len, in_code);
          in_code = !in_code;
        } else {
          render_md_line(&out, p, len, route, &in_ul, &in_table, &in_quote);
        }
      } else {
        if (in_table) {
          sb_add(&out, "</tbody></table>\n");
          in_table = 0;
        }
        if (paragraph.len)
          sb_add(&paragraph, " ");
        sb_addn(&paragraph, p, len);
      }
    }
    if (!next)
      break;
    line = next + 1;
  }
  if (in_code)
    sb_add(&out, "</code></pre>\n");
  if (paragraph.len) {
    sb_add(&out, list_item ? "<li>" : "<p>");
    markdown_render_inline(&out, paragraph.data, paragraph.len, route);
    sb_add(&out, list_item ? "</li>\n" : "</p>\n");
  }
  if (in_quote)
    sb_add(&out, "</blockquote>\n");
  free(paragraph.data);
  if (in_ul) {
    sb_add(&out, ordered ? "</ol>\n" : "</ul>\n");
    in_ul = 0;
  }
  render_md_close_structures(&out, &in_ul, &in_table);
  return out.data ? out.data : strdup("");
}

static int write_static_doc_page(const char *out_dir, const char *site,
                                 const char *route, const char *title,
                                 const char *summary, const char *body_html) {
  char safe[PATH_MAX], dir[PATH_MAX], path[PATH_MAX];
  if (!safe_route_path(safe, sizeof(safe), route) ||
      !join_path(dir, sizeof(dir), out_dir, safe) || !ny_mkdir_p(dir) ||
      !join_path(path, sizeof(path), dir, "index.html"))
    return 0;
  sb_t canonical = {0}, app = {0}, feed = {0}, root_rel = {0}, html = {0};
  int has_site = site && *site;
  if (has_site) {
    append_site_url(&canonical, site, safe);
    if (canonical.len && canonical.data[canonical.len - 1] != '/')
      sb_add(&canonical, "/");
    append_site_url(&app, site, "#");
    append_site_url(&feed, site, "feed.xml");
  } else {
    int depth = 1;
    for (const char *p = safe; *p; p++)
      if (*p == '/')
        depth++;
    for (int i = 0; i < depth; i++)
      sb_add(&root_rel, "../");
    sb_add(&app, root_rel.data ? root_rel.data : "");
    sb_add(&app, "index.html#");
    sb_add(&feed, root_rel.data ? root_rel.data : "");
    sb_add(&feed, "feed.xml");
  }
  sb_add(&app, route);

  sb_add(&html,
         "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta "
         "name=\"viewport\" "
         "content=\"width=device-width,initial-scale=1\"><meta name=\"robots\" "
         "content=\"index,follow\"><title>");
  sb_add(&html, "Nytrix - ");
  sb_add_html_escaped(&html, title);
  sb_add(&html, "</title><meta name=\"description\" content=\"");
  sb_add_html_escaped(&html, summary);
  sb_add(&html, "\">");
  if (has_site) {
    sb_add(&html, "<link rel=\"canonical\" href=\"");
    sb_add_html_escaped(&html, canonical.data ? canonical.data : "");
    sb_add(&html, "\"><link rel=\"alternate\" href=\"");
    sb_add_html_escaped(&html, app.data ? app.data : "");
    sb_add(&html, "\">");
  }
  sb_add(&html, "<link rel=\"alternate\" type=\"application/rss+xml\" "
                "title=\"Nytrix RSS feed\" href=\"");
  sb_add_html_escaped(&html, feed.data ? feed.data : "feed.xml");
  sb_add(&html, "\">");
  sb_add(
      &html,
      "<style>:root{color-scheme:light dark;--c1:#b6a0ff;--c2:#8ccfff;"
      "--c3:#ffc27a;--ok:#7ee0a1;--warn:#ffc27a;--bad:#ff8a8a;"
      "--border:#292832;--muted:#c6c6ca}body{margin:0;background:#000;color:#"
      "f5f5f6;font:15px/1.62 "
      "system-ui,-apple-system,Segoe "
      "UI,sans-serif}body:before{content:\"\";position:fixed;inset:0;pointer-"
      "events:none;"
      "background:linear-gradient(90deg,rgba(182,160,255,.01) 1px,transparent "
      "1px),linear-gradient(180deg,rgba(182,160,255,.007) 1px,transparent 1px);"
      "background-size:48px 48px}main{max-width:920px;margin:0 "
      "auto;padding:34px 16px 68px;position:relative}a{color:#8ccfff;"
      "text-decoration:none;border-bottom:1px solid "
      "rgba(182,160,255,.24)}h1,h2,h3,h4{line-height:1.18;color:#fff}h1{font-"
      "size:31px;margin:0 0 17px}"
      "h2{margin-top:27px;border-left:2px solid "
      "#b6a0ff;padding-left:10px;font-size:21px}h3{font-size:17px}p,li{color:#"
      "c6c6ca}"
      "code,pre{font-family:JetBrains "
      "Mono,ui-monospace,monospace}code{background:#030304;border:1px solid "
      "#17171b;border-radius:2px;padding:1px 4px;color:#dedee3}"
      "pre{overflow:auto;background:#010102;border:1px solid "
      "#17171b;border-radius:2px;padding:11px}table{width:100%;border-collapse:"
      "collapse;margin:14px 0;"
      "background:#020203;border:1px solid #17171b}td{border-top:1px solid "
      "#17171b;padding:7px 8px;color:#c6c6ca;vertical-align:top}tr:first-child "
      "td{border-top:0;color:#f5f5f6}"
      ".render-slideshow{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,240px),1fr));gap:16px}"
      ".render-slideshow figure{margin:0;min-width:0}.render-slideshow img{width:100%;aspect-ratio:16/9;display:block}"
      ".render-slideshow figcaption{display:grid;gap:4px;padding-block:8px;font-size:14px}"
      "article svg{display:block;box-sizing:border-box;width:100%;height:auto;"
      "margin:18px 0;padding:12px;border:1px solid #292832;border-radius:8px;"
      "background:linear-gradient(135deg,rgba(182,160,255,.055),"
      "rgba(140,207,255,.025))}article details{margin:16px 0;border:1px solid "
      "#292832;border-radius:6px;background:#050506}article summary{padding:"
      "10px 12px;color:#dedee3;font-weight:600;cursor:pointer}article "
      "details[open]>summary{border-bottom:1px solid #292832}article "
      "details>table{margin:0;border:0;border-radius:0}article "
      "details>table tr:last-child td{border-bottom:0}"
      ".open{display:inline-flex;margin:0 0 24px;padding:6px 8px;border:1px "
      "solid #292832;border-radius:2px;color:#d6d3e6;background:#020203;"
      "font:700 12px ui-monospace,monospace}.site-end{margin-top:26px;padding-"
      "top:12px;border-top:1px solid #17171b}.site-end-head{display:flex;"
      "align-items:end;justify-content:space-between;gap:10px;margin-bottom:"
      "8px}.site-end h2{margin:0;border-left:0;padding-left:0;font-size:16px}"
      ".site-end p{margin:0;color:#808087;font-size:12px}.site-links{display:"
      "flex;flex-wrap:wrap;gap:6px}.site-links a{display:inline-flex;align-"
      "items:center;min-height:24px;padding:3px 7px;border:1px solid #292832;"
      "background:#020203;font:700 11px ui-monospace,monospace}.site-links "
      "a.primary{color:#d6d3e6;border-color:rgba(182,160,255,.32)}"
      "blockquote.callout{margin:12px 0;padding:8px 12px;border-left:3px solid "
      "#b6a0ff;background:#15151d;color:#f5f5f6}"
      "@media(prefers-color-scheme:light){body{background:#fff;color:#1b1b1f}"
      "body:before{display:none}a{color:#005ea8}h1,h2,h3,h4{color:#17171b}"
      "p,li,td{color:#303038}code{background:#f4f4f6;border-color:#d5d5dc;"
      "color:#202027}pre,table{background:#fafafd;border-color:#d5d5dc}"
      "td{border-color:#d5d5dc}tr:first-child td{color:#17171b}"
      ":root{--c1:#5b3fa0;--c2:#155d83;--c3:#9a5b00;--ok:#1d7a45;"
      "--warn:#9a5b00;--bad:#b42323;--border:#d5d5dc;--muted:#555560}"
      ".render-slideshow{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,240px),1fr));gap:16px}"
      ".render-slideshow figure{margin:0;min-width:0}.render-slideshow img{width:100%;aspect-ratio:16/9;display:block}"
      ".render-slideshow figcaption{display:grid;gap:4px;padding-block:8px;font-size:14px}"
      "article svg{border-color:#d5d5dc;background:linear-gradient(135deg,"
      "rgba(91,63,160,.065),rgba(21,93,131,.035))}article "
      "details{background:#fafafd;border-color:#d5d5dc}article "
      "summary{color:#30234f}article details[open]>summary{border-color:#"
      "d5d5dc}"
      ".open{background:#fafafd;color:#272333;border-color:#c7c3d4}"
      ".site-end{border-color:#d5d5dc}.site-end p{color:#555560}"
      ".site-links a{background:#fafafd;border-color:#c7c7ce}"
      ".site-links a.primary{color:#30234f;border-color:#9f91c7}"
      "blockquote.callout{background:#f3f0ff;color:#202027;border-color:#"
      "6040a8}}@media(max-width:640px){main{padding:22px 12px 48px}h1{font-"
      "size:27px}table{display:block;max-width:100%;overflow-x:auto}article "
      "svg{padding:8px}}"
      "</style></"
      "head>"
      "<body><main><a "
      "class=\"open\" "
      "href=\"");
  sb_add_html_escaped(&html, app.data ? app.data : "");
  sb_add(&html, "\">Open Manual</a><article>");
  sb_add(&html, body_html ? body_html : "");
  sb_add(&html, "</article>");
  append_static_site_end_html(&html, feed.data ? feed.data : "feed.xml");
  sb_add(&html, "</main></body></html>");

  const char *page = html.data ? html.data : "";
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      bool ok = fputs(page, reference) >= 0 && fputc('\n', reference) != EOF &&
                ny_read_field(batch, has_site ? "1" : "0") &&
                ny_read_field(batch, canonical.data ? canonical.data : "") &&
                ny_read_field(batch, app.data ? app.data : "") &&
                ny_read_field(batch, feed.data ? feed.data : "") &&
                ny_read_field(batch, title ? title : "") &&
                ny_read_field(batch, summary ? summary : "") &&
                ny_read_field(batch, body_html ? body_html : "");
      char *validated = ok ? ny_read_verified(batch, "doc-page", reference) : NULL;
      if (validated) {
        free(html.data);
        html.data = validated;
        html.len = strlen(validated);
        page = validated;
      }
      fclose(reference);
      fclose(batch);
    } else {
      if (reference) fclose(reference);
      if (batch) fclose(batch);
    }
  }
#endif
  int ok = ny_write_file(path, page, strlen(page)) == 0;
  free(canonical.data);
  free(app.data);
  free(feed.data);
  free(root_rel.data);
  free(html.data);
  return ok;
}

static void append_sitemap_url(sb_t *sitemap, const char *site, const char *rel,
                               const char *priority) {
  if (!sitemap || !site || !*site)
    return;
  sb_t loc = {0};
  append_site_url(&loc, site, rel);
  if (loc.len && loc.data[loc.len - 1] != '/' &&
      (!rel || !strchr(path_basename(rel), '.')))
    sb_add(&loc, "/");
  sb_add(sitemap, "  <url><loc>");
  sb_add_xml_escaped(sitemap, loc.data ? loc.data : "");
  sb_add(sitemap, "</loc><changefreq>weekly</changefreq><priority>");
  sb_add(sitemap, priority ? priority : "0.7");
  sb_add(sitemap, "</priority></url>\n");
  free(loc.data);
}

typedef struct {
  char *rel;
  char *priority;
} seo_sitemap_entry_t;

typedef struct {
  seo_sitemap_entry_t *data;
  size_t len;
  size_t cap;
} seo_sitemap_entries_t;

static void seo_sitemap_entries_push(seo_sitemap_entries_t *entries,
                                     const char *rel, const char *priority) {
  if (!entries)
    return;
  if (entries->len == entries->cap) {
    size_t next_cap = entries->cap ? entries->cap * 2u : 32u;
    seo_sitemap_entry_t *next = (seo_sitemap_entry_t *)realloc(
        entries->data, next_cap * sizeof(*entries->data));
    if (!next)
      return;
    entries->data = next;
    entries->cap = next_cap;
  }
  char *rel_copy = strdup(rel ? rel : "");
  char *priority_copy = strdup(priority ? priority : "0.7");
  if (!rel_copy || !priority_copy) {
    free(rel_copy);
    free(priority_copy);
    return;
  }
  entries->data[entries->len++] = (seo_sitemap_entry_t){rel_copy, priority_copy};
}

static void seo_sitemap_entries_free(seo_sitemap_entries_t *entries) {
  if (!entries)
    return;
  for (size_t i = 0; i < entries->len; i++) {
    free(entries->data[i].rel);
    free(entries->data[i].priority);
  }
  free(entries->data);
  memset(entries, 0, sizeof(*entries));
}

typedef struct {
  char *route;
  char *title;
  char *summary;
  char *content;
} seo_manual_entry_t;

typedef struct {
  seo_manual_entry_t *data;
  size_t len;
  size_t cap;
} seo_manual_entries_t;

static void seo_manual_entries_push(seo_manual_entries_t *entries,
                                    const char *route, const char *title,
                                    const char *summary, const char *content) {
  if (!entries)
    return;
  if (entries->len == entries->cap) {
    size_t next_cap = entries->cap ? entries->cap * 2u : 32u;
    seo_manual_entry_t *next = (seo_manual_entry_t *)realloc(
        entries->data, next_cap * sizeof(*entries->data));
    if (!next)
      return;
    entries->data = next;
    entries->cap = next_cap;
  }
  char *route_copy = strdup(route ? route : "");
  char *title_copy = strdup(title ? title : "");
  char *summary_copy = strdup(summary ? summary : "");
  char *content_copy = strdup(content ? content : "");
  if (!route_copy || !title_copy || !summary_copy || !content_copy) {
    free(route_copy);
    free(title_copy);
    free(summary_copy);
    free(content_copy);
    return;
  }
  entries->data[entries->len++] = (seo_manual_entry_t){
      route_copy, title_copy, summary_copy, content_copy};
}

static void seo_manual_entries_free(seo_manual_entries_t *entries) {
  if (!entries)
    return;
  for (size_t i = 0; i < entries->len; i++) {
    free(entries->data[i].route);
    free(entries->data[i].title);
    free(entries->data[i].summary);
    free(entries->data[i].content);
  }
  free(entries->data);
  memset(entries, 0, sizeof(*entries));
}

static void append_sitemap_url_collect(sb_t *sitemap,
                                       seo_sitemap_entries_t *entries,
                                       const char *site, const char *rel,
                                       const char *priority) {
  append_sitemap_url(sitemap, site, rel, priority);
  if (sitemap && site && *site)
    seo_sitemap_entries_push(entries, rel, priority);
}

static void format_rss_date(time_t when, char *out, size_t out_n) {
  if (!out || out_n == 0)
    return;
  if (when <= 0)
    when = time(NULL);
  struct tm tmv;
#ifdef _WIN32
  if (gmtime_s(&tmv, &when) != 0) {
    snprintf(out, out_n, "Thu, 01 Jan 1970 00:00:00 GMT");
    return;
  }
#else
  if (!gmtime_r(&when, &tmv)) {
    snprintf(out, out_n, "Thu, 01 Jan 1970 00:00:00 GMT");
    return;
  }
#endif
  if (!strftime(out, out_n, "%a, %d %b %Y %H:%M:%S GMT", &tmv))
    snprintf(out, out_n, "Thu, 01 Jan 1970 00:00:00 GMT");
}

static int cmp_doc_meta_recent(const void *a, const void *b) {
  const ny_doc_meta_entry_t *da = (const ny_doc_meta_entry_t *)a;
  const ny_doc_meta_entry_t *db = (const ny_doc_meta_entry_t *)b;
  if (da->mtime != db->mtime)
    return da->mtime > db->mtime ? -1 : 1;
  const char *ra = da->route ? da->route : "";
  const char *rb = db->route ? db->route : "";
  return strcmp(ra, rb);
}

static time_t doc_meta_latest_mtime(const ny_doc_meta_list_t *docs) {
  time_t latest = 0;
  if (!docs)
    return time(NULL);
  for (size_t i = 0; i < docs->len; i++) {
    if (docs->data[i].mtime > latest)
      latest = docs->data[i].mtime;
  }
  return latest > 0 ? latest : time(NULL);
}

static const char *doc_feed_category_c(const char *route) {
  if (!route)
    return "Documentation";
  if (strncmp(route, "learn/", 6) == 0)
    return "Learn";
  if (strncmp(route, "spec/", 5) == 0)
    return "Specification";
  return "Project";
}

static char *rss_doc_fallback_summary(const ny_doc_meta_entry_t *doc) {
  sb_t out = {0};
  sb_add(&out, "Nytrix documentation page");
  if (doc && doc->title && *doc->title) {
    sb_add(&out, ": ");
    sb_add(&out, doc->title);
  }
  sb_add(&out, ".");
  return out.data ? out.data : strdup("Nytrix documentation page.");
}

static char *rss_doc_summary(const char *root, const ny_doc_meta_entry_t *doc) {
  if (!doc || !doc->path)
    return rss_doc_fallback_summary(doc);
  if (path_has_suffix(doc->path, ".texi"))
    return rss_doc_fallback_summary(doc);
  char *txt = ny_read_file_raw(doc->path, NULL);
  if (!txt)
    return rss_doc_fallback_summary(doc);
  char *expanded = prepare_markdown_doc_body(root, doc->path, txt);
  char *summary = markdown_summary(expanded ? expanded : txt);
  free(expanded);
  free(txt);
  return summary ? summary : rss_doc_fallback_summary(doc);
}

static void append_rss_item(sb_t *rss, const char *title, const char *link,
                            const char *description, const char *category,
                            const char *date) {
  sb_add(rss, "    <item>\n      <title>");
  sb_add_xml_escaped(rss, title ? title : "Nytrix");
  sb_add(rss, "</title>\n      <link>");
  sb_add_xml_escaped(rss, link ? link : "");
  sb_add(rss, "</link>\n      <guid isPermaLink=\"true\">");
  sb_add_xml_escaped(rss, link ? link : "");
  sb_add(rss, "</guid>\n      <pubDate>");
  sb_add_xml_escaped(rss, date);
  sb_add(rss, "</pubDate>\n");
  if (category && *category) {
    sb_add(rss, "      <category>");
    sb_add_xml_escaped(rss, category);
    sb_add(rss, "</category>\n");
  }
  sb_add(rss, "      <description>");
  sb_add_xml_escaped(rss, description ? description : "");
  sb_add(rss, "</description>\n    </item>\n");
}

static bool write_rss_feed(const char *out_dir, const char *site,
                           const char *root) {
  char path[PATH_MAX];
  if (!join_path(path, sizeof(path), out_dir, "feed.xml"))
    return false;

  ny_doc_meta_list_t docs = {0};
  if (!ny_doc_meta_collect_from_ny(root, &docs)) {
    nyt_err("ny-doc", "Ny documentation metadata collection failed");
    return false;
  }
  if (docs.len > 1)
    qsort(docs.data, docs.len, sizeof(*docs.data), cmp_doc_meta_recent);
  time_t latest = doc_meta_latest_mtime(&docs);

  sb_t rss = {0}, root_url = {0}, api_url = {0}, feed_url = {0};
  if (site && *site)
    append_site_url(&root_url, site, "");
  else
    sb_add(&root_url, ".");
  append_site_url(&api_url, site, "api/");
  append_site_url(&feed_url, site, "feed.xml");
  if (!feed_url.data || !*feed_url.data)
    sb_add(&feed_url, "feed.xml");

  char latest_date[64];
  format_rss_date(latest, latest_date, sizeof(latest_date));
  FILE *batch = ny_read_begin();
  if (batch && (!ny_read_field(batch, site ? site : "") ||
                !ny_read_field(batch, latest_date))) {
    fclose(batch);
    batch = NULL;
  }

  sb_add(&rss, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
               "<rss version=\"2.0\" "
               "xmlns:atom=\"http://www.w3.org/2005/Atom\">\n"
               "  <channel>\n"
               "    <title>Nytrix RSS feed</title>\n"
               "    <link>");
  sb_add_xml_escaped(&rss, root_url.data ? root_url.data : "");
  sb_add(&rss, "</link>\n"
               "    <description>Nytrix updates: documentation, release "
               "notes, and API index changes.</description>\n"
               "    <language>en</language>\n"
               "    <generator>ny tools web</generator>\n"
               "    <docs>https://www.rssboard.org/rss-specification</docs>\n"
               "    <ttl>60</ttl>\n"
               "    <lastBuildDate>");
  sb_add_xml_escaped(&rss, latest_date);
  sb_add(&rss, "</lastBuildDate>\n"
               "    <pubDate>");
  sb_add_xml_escaped(&rss, latest_date);
  sb_add(&rss, "</pubDate>\n"
               "    <atom:link href=\"");
  sb_add_xml_escaped(&rss, feed_url.data ? feed_url.data : "feed.xml");
  sb_add(&rss, "\" rel=\"self\" type=\"application/rss+xml\" />\n");
  append_rss_item(&rss, "Nytrix Manual", root_url.data ? root_url.data : "",
                  "Nytrix manual, specification, examples, and source-linked "
                  "API reference.",
                  "Documentation", latest_date);

  for (size_t i = 0; i < docs.len; i++) {
    sb_t page_url = {0};
    append_doc_url(&page_url, site, docs.data[i].route);
    char *summary = rss_doc_summary(root, &docs.data[i]);
    const char *description =
        summary ? summary : "Nytrix documentation page.";
    char date[64];
    format_rss_date(docs.data[i].mtime > 0 ? docs.data[i].mtime : latest,
                    date, sizeof(date));
    const char *title = docs.data[i].title ? docs.data[i].title : "";
    append_rss_item(&rss, title, page_url.data ? page_url.data : "",
                    description, doc_feed_category_c(docs.data[i].route),
                    date);
    if (batch && (!ny_read_field(batch, docs.data[i].route
                                         ? docs.data[i].route : "") ||
                  !ny_read_field(batch, title) ||
                  !ny_read_field(batch, description) ||
                  !ny_read_field(batch, date))) {
      fclose(batch);
      batch = NULL;
    }
    free(page_url.data);
    free(summary);
  }
  append_rss_item(
      &rss, "Nytrix Standard Library API", api_url.data ? api_url.data : "api/",
      "Source-linked map for the bundled standard library.", "API", latest_date);
  sb_add(&rss, "  </channel>\n</rss>\n");

  const char *rss_page = rss.data ? rss.data : "";
  if (batch) {
    FILE *reference = tmpfile();
    if (reference) {
      int written = fputs(rss_page, reference) >= 0 &&
                    fputc('\n', reference) != EOF;
      char *validated =
          written ? ny_read_verified(batch, "doc-feed", reference) : NULL;
      if (validated) {
        free(rss.data);
        rss.data = validated;
        rss.len = strlen(validated);
        rss_page = validated;
      }
      fclose(reference);
    }
    fclose(batch);
  }

  bool ok = ny_write_file(path, rss_page, strlen(rss_page)) == 0;
  ny_doc_meta_list_free(&docs);
  free(root_url.data);
  free(api_url.data);
  free(feed_url.data);
  free(rss.data);
  return ok;
}

/*
 * The worker receives expanded Markdown and logical routes, never a
 * destination. Length framing preserves arbitrary newlines in the HTML.
 */
static char *static_markdown_batch(const char *root, const char *docs_dir,
                                   char **paths, size_t len, char **pages) {
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  size_t count = 0;
  int ok = 1;
  for (size_t i = 0; ok && i < len; ++i) {
    if (!path_has_suffix(paths[i], ".md")) continue;
    ++count;
    size_t n = 0;
    char *txt = ny_read_file_raw(paths[i], &n);
    char *route = doc_route_name(docs_dir, paths[i]);
    char *expanded = txt && strlen(txt) == n
                         ? prepare_markdown_doc_body(root, paths[i], txt) : NULL;
    ok = route && expanded && ny_read_field(batch, expanded) &&
         ny_read_field(batch, route);
    free(expanded);
    free(route);
    free(txt);
  }
  long size = ftell(batch);
  char *data = ok && size > 0 && size <= NY_READ_LIMIT
                   ? ny_read_blocks(batch, "markdown", pages, count, (size_t)size * 4)
                   : NULL;
  fclose(batch);
  if (data) {
    for (size_t i = len; i > 0; --i)
      pages[i-1] = path_has_suffix(paths[i-1], ".md") ? pages[--count] : NULL;
  }
  return data;
}

static void generate_static_doc_file(const char *out_dir, const char *root,
                                     const char *docs_dir, const char *path,
                                     const char *site, sb_t *sitemap,
                                     seo_sitemap_entries_t *sitemap_entries,
                                     seo_manual_entries_t *manual_entries,
                                     sb_t *plain, sb_t *full, int *count,
                                     const char *rendered_body,
                                     const char *planned_route,
                                     const char *planned_safe) {
  if (!path_has_suffix(path, ".md"))
    return;
  char *route = planned_route ? strdup(planned_route)
                              : doc_route_name(docs_dir, path);
  char *title = doc_title_from_route(route);
  char *txt = ny_read_file_raw(path, NULL);
  char *expanded = prepare_markdown_doc_body(root, path, txt);
  char *summary = markdown_summary(expanded);
  char *native = render_markdown_static(expanded, route);
  const char *body = rendered_body && native && !strcmp(rendered_body, native)
                         ? rendered_body : native;
  if (route && title && body && (!planned_safe || *planned_safe) &&
      write_static_doc_page(out_dir, site, route, title, summary, body)) {
    char safe[PATH_MAX];
    int have_safe = planned_safe
                        ? snprintf(safe, sizeof(safe), "%s", planned_safe) > 0
                        : safe_route_path(safe, sizeof(safe), route);
    if (site && *site && have_safe)
      append_sitemap_url_collect(
          sitemap, sitemap_entries, site, safe,
          strstr(route, "learn/") || strstr(route, "spec/") ? "0.84" : "0.64");
  }
  if (route && title) {
    sb_add(plain, "- [");
    sb_add(plain, title);
    sb_add(plain, "](");
    sb_add(plain, route);
    sb_add(plain, "/): ");
    sb_add(plain, summary);
    sb_add(plain, "\n");
    sb_add(full, "\n\n# ");
    sb_add(full, title);
    sb_add(full, "\n\n");
    char *full_txt = splice_generated_bench_results(root, txt);
    const char *full_body = full_txt ? full_txt : txt ? txt : "";
    seo_manual_entries_push(manual_entries, route, title, summary, full_body);
    sb_add(full, full_body);
    free(full_txt);
    if (count)
      (*count)++;
  }
  free(route);
  free(title);
  free(txt);
  free(expanded);
  free(summary);
  free(native);
}

static int generate_static_docs_from_ny(const char *out_dir, const char *root,
                                        const char *docs_dir, const char *dir,
                                        const char *site, sb_t *sitemap,
                                        seo_sitemap_entries_t *sitemap_entries,
                                        seo_manual_entries_t *manual_entries,
                                        sb_t *plain, sb_t *full, int *count);

static char *json_read_string(const char **pp) {
  const char *p = *pp;
  if (*p != '"')
    return NULL;
  p++;
  sb_t out = {0};
  int esc = 0;
  for (; *p; p++) {
    char c = *p;
    if (esc) {
      if (c == 'n')
        sb_add(&out, "\n");
      else if (c == 't')
        sb_add(&out, "\t");
      else
        sb_addn(&out, &c, 1);
      esc = 0;
      continue;
    }
    if (c == '\\') {
      esc = 1;
      continue;
    }
    if (c == '"') {
      *pp = p + 1;
      return out.data ? out.data : strdup("");
    }
    sb_addn(&out, &c, 1);
  }
  free(out.data);
  return NULL;
}

/*
 * Small JSON object reader for the read-only docs MCP endpoint.
 */
static const char *mcp_json_skip_ws(const char *p) {
  while (p && isspace((unsigned char)*p))
    p++;
  return p;
}

static const char *mcp_json_skip_value(const char *p, unsigned depth) {
  p = mcp_json_skip_ws(p);
  if (!p || depth > 64)
    return NULL;
  if (*p == '"') {
    char *value = json_read_string(&p);
    int ok = value != NULL;
    free(value);
    return ok ? p : NULL;
  }
  if (*p == '{' || *p == '[') {
    char close = *p++ == '{' ? '}' : ']';
    p = mcp_json_skip_ws(p);
    if (*p == close)
      return p + 1;
    for (;;) {
      if (close == '}' && *p == '"') {
        char *key = json_read_string(&p);
        if (!key)
          return NULL;
        free(key);
        p = mcp_json_skip_ws(p);
        if (*p++ != ':')
          return NULL;
      }
      p = mcp_json_skip_value(p, depth + 1);
      if (!p)
        return NULL;
      p = mcp_json_skip_ws(p);
      if (*p == close)
        return p + 1;
      if (*p++ != ',')
        return NULL;
      p = mcp_json_skip_ws(p);
    }
  }
  const char *start = p;
  while (*p && *p != ',' && *p != ']' && *p != '}' &&
         !isspace((unsigned char)*p))
    p++;
  return p > start ? p : NULL;
}

static int mcp_json_object_field(const char *object, const char *key,
                                 const char **value, size_t *value_n) {
  if (value)
    *value = NULL;
  if (value_n)
    *value_n = 0;
  const char *p = mcp_json_skip_ws(object);
  if (!p || *p++ != '{')
    return 0;
  p = mcp_json_skip_ws(p);
  while (*p && *p != '}') {
    char *name = json_read_string(&p);
    if (!name)
      return 0;
    p = mcp_json_skip_ws(p);
    if (*p++ != ':') {
      free(name);
      return 0;
    }
    p = mcp_json_skip_ws(p);
    const char *start = p;
    const char *end = mcp_json_skip_value(p, 0);
    if (!end) {
      free(name);
      return 0;
    }
    if (strcmp(name, key) == 0) {
      if (value)
        *value = start;
      if (value_n)
        *value_n = (size_t)(end - start);
      free(name);
      return 1;
    }
    free(name);
    p = mcp_json_skip_ws(end);
    if (*p == '}')
      break;
    if (*p++ != ',')
      return 0;
    p = mcp_json_skip_ws(p);
  }
  return 0;
}

static char *mcp_json_string_field(const char *object, const char *key) {
  const char *value = NULL;
  size_t value_n = 0;
  if (!mcp_json_object_field(object, key, &value, &value_n) || !value ||
      *value != '"')
    return NULL;
  const char *end = value + value_n;
  char *copy = strndup0(value, value_n);
  if (!copy)
    return NULL;
  const char *p = copy;
  char *result = json_read_string(&p);
  if (!result || p != copy + value_n || end == value) {
    free(result);
    result = NULL;
  }
  free(copy);
  return result;
}

static char *mcp_doc_url(const char *repo_root, const char *display_path) {
  if (!repo_root || !display_path)
    return NULL;
  char docs_root[PATH_MAX], source_path[PATH_MAX];
  if (!join_path(docs_root, sizeof(docs_root), repo_root, "etc/docs") ||
      !join_path(source_path, sizeof(source_path), repo_root, display_path))
    return NULL;
  char *route = doc_route_name(docs_root, source_path);
  if (!route)
    return NULL;
  sb_t url = {0};
  sb_add(&url, "https://nytrix.org/");
  sb_add(&url, route);
  if (*route)
    sb_add(&url, "/");
  free(route);
  return url.data;
}

static int mcp_append_jsonrpc_id(sb_t *out, const char *request) {
  const char *id = NULL;
  size_t id_n = 0;
  if (!mcp_json_object_field(request, "id", &id, &id_n))
    return sb_add(out, "null");
  return sb_addn(out, id, id_n);
}

static char *mcp_tool_search(const char *repo_root, const char *query) {
  doc_search_index_t idx = {0};
  char default_input[PATH_MAX];
  const char *input = doc_search_resolve_input(repo_root, NULL, default_input);
  if (!build_search_index(&idx, repo_root, input, 1, 0, NULL, NULL, NULL)) {
    doc_search_index_free(&idx);
    return strdup("Could not build the Nytrix documentation index.");
  }
  doc_search_entry_t **matches = NULL;
  size_t count = 0;
  if (!doc_search_collect_matches(&idx, query, false, &matches, &count)) {
    doc_search_index_free(&idx);
    return strdup("Could not search the Nytrix documentation index.");
  }
  sb_t result = {0};
  size_t shown = count < 12 ? count : 12;
  if (!shown)
    sb_add(&result, "No Nytrix documentation matched that query.");
  else {
    ny_strbuf_appendf(&result,
                      "Found %zu documentation matches (showing %zu):\n",
                      count, shown);
    for (size_t i = 0; i < shown; i++) {
      doc_search_entry_t *entry = matches[i];
      char *url = mcp_doc_url(repo_root, entry->path);
      char *snippet = one_line_snippet_for_query(entry->doc, query);
      ny_strbuf_appendf(&result, "\n%zu. %s\nPath: %s", i + 1,
                        entry->full_name ? entry->full_name : entry->name,
                        entry->path ? entry->path : "");
      if (entry->line > 0)
        ny_strbuf_appendf(&result, ":%d", entry->line);
      if (url)
        ny_strbuf_appendf(&result, "\nURL: %s", url);
      if (snippet && *snippet)
        ny_strbuf_appendf(&result, "\n%s", snippet);
      sb_add(&result, "\n");
      free(url);
      free(snippet);
    }
  }
  free(matches);
  doc_search_index_free(&idx);
  return result.data ? result.data : strdup("");
}

static char *mcp_tool_read_doc(const char *repo_root, const char *path) {
  if (!path || !*path || strstr(path, "..") || strchr(path, '\\') ||
      path[0] == '/')
    return strdup("Invalid documentation path. Use a path such as learn/tooling.md.");
  const char *rel = path;
  if (strncmp(rel, "etc/docs/", 9) == 0)
    rel += 9;
  if (!(strncmp(rel, "learn/", 6) == 0 || strncmp(rel, "spec/", 5) == 0 ||
        strcmp(rel, "CONTRIBUTE.md") == 0 ||
        strcmp(rel, "CHANGELOG.md") == 0) ||
      !path_has_suffix(rel, ".md"))
    return strdup("Only published Nytrix Markdown documentation can be read.");
  char docs_root[PATH_MAX];
  if (!join_path(docs_root, sizeof(docs_root), repo_root, "etc/docs"))
    return strdup("Documentation path is too long.");
  char *text = NULL;
  size_t length = 0;
  if (!read_published_file(docs_root, rel, &text, &length))
    return strdup("No documentation page exists at that path.");
  const size_t max_bytes = 48000;
  if (length > max_bytes) {
    text[max_bytes] = '\0';
    sb_t clipped = {0};
    sb_add(&clipped, text);
    sb_add(&clipped, "\n\n[Page clipped at 48,000 bytes. Use section links or request a narrower topic.]\n");
    free(text);
    text = clipped.data ? clipped.data : strdup("");
  }
  return text;
}

static char *mcp_tool_guidance(const char *repo_root) {
  return mcp_tool_read_doc(repo_root, "learn/agents.md");
}

static int mcp_response(sb_t *out, const char *request, const char *result_json) {
  return sb_add(out, "{\"jsonrpc\":\"2.0\",\"id\":") &&
         mcp_append_jsonrpc_id(out, request) &&
         sb_add(out, ",\"result\":") && sb_add(out, result_json) &&
         sb_add(out, "}");
}

static char *mcp_handle_request(const char *repo_root, const char *request,
                               int *notification) {
  if (notification)
    *notification = 0;
  char *method = mcp_json_string_field(request, "method");
  if (!method)
    return strdup("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}");
  const char *id = NULL;
  size_t id_n = 0;
  int has_id = mcp_json_object_field(request, "id", &id, &id_n);
  sb_t out = {0}, result = {0};
  if (!has_id && strncmp(method, "notifications/", 14) == 0) {
    if (notification)
      *notification = 1;
    free(method);
    return strdup("");
  }
  if (strcmp(method, "ping") == 0) {
    sb_add(&result, "{}");
  } else if (strcmp(method, "initialize") == 0) {
    const char *params_start = NULL;
    size_t params_n = 0;
    char *params = NULL;
    if (mcp_json_object_field(request, "params", &params_start, &params_n))
      params = strndup0(params_start, params_n);
    char *version = params ? mcp_json_string_field(params, "protocolVersion")
                           : NULL;
    const char *negotiated = "2025-11-25";
    if (version &&
        (strcmp(version, "2024-11-05") == 0 ||
         strcmp(version, "2025-03-26") == 0 ||
         strcmp(version, "2025-06-18") == 0 ||
         strcmp(version, "2025-11-25") == 0))
      negotiated = version;
    sb_add(&result, "{\"protocolVersion\":");
    sb_add_json_str(&result, negotiated);
    sb_add(&result,
           ",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"nytrix-docs\",\"version\":\"1.0.0\"},\"instructions\":\"Read-only official Nytrix language documentation. Search this server before relying on memory for Nytrix syntax, APIs, compiler behavior, or project workflows. Use read_doc for the canonical page and follow the agent guidance.\"}");
    free(version);
    free(params);
  } else if (strcmp(method, "tools/list") == 0) {
    sb_add(&result,
           "{\"tools\":["
           "{\"name\":\"search_docs\",\"description\":\"Search official Nytrix documentation. Use this before answering Nytrix questions or changing Nytrix code; then read the matching page.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\",\"description\":\"Topic, API, compiler behavior, or workflow to find.\"}},\"required\":[\"query\"]},\"annotations\":{\"readOnlyHint\":true,\"destructiveHint\":false}},"
           "{\"name\":\"read_doc\",\"description\":\"Read a published Nytrix documentation page by path, such as learn/tooling.md or spec/syntax.md. Read the complete relevant contract before making changes.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]},\"annotations\":{\"readOnlyHint\":true,\"destructiveHint\":false}},"
           "{\"name\":\"agent_guidance\",\"description\":\"Get the official instructions for agents working on Nytrix: source of truth, implementation workflow, verification, and contribution rules. Call at the start of a Nytrix task.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false},\"annotations\":{\"readOnlyHint\":true,\"destructiveHint\":false}}]}");
  } else if (strcmp(method, "tools/call") == 0) {
    const char *params_start = NULL, *args_start = NULL;
    size_t params_n = 0, args_n = 0;
    char *params = NULL, *args = NULL;
    if (mcp_json_object_field(request, "params", &params_start, &params_n))
      params = strndup0(params_start, params_n);
    if (params &&
        mcp_json_object_field(params, "arguments", &args_start, &args_n))
      args = strndup0(args_start, args_n);
    char *name = params ? mcp_json_string_field(params, "name") : NULL;
    char *query = args ? mcp_json_string_field(args, "query") : NULL;
    char *path = args ? mcp_json_string_field(args, "path") : NULL;
    char *content = NULL;
    int tool_error = 0;
    if (name && strcmp(name, "search_docs") == 0 && query && *query)
      content = mcp_tool_search(repo_root, query);
    else if (name && strcmp(name, "read_doc") == 0 && path && *path)
      content = mcp_tool_read_doc(repo_root, path);
    else if (name && strcmp(name, "agent_guidance") == 0)
      content = mcp_tool_guidance(repo_root);
    else {
      tool_error = 1;
      content = strdup("Unknown tool or missing required argument.");
    }
    sb_add(&result, "{\"content\":[{\"type\":\"text\",\"text\":");
    sb_add_json_str(&result, content ? content : "");
    sb_add(&result, tool_error ? "}],\"isError\":true}"
                               : "}],\"isError\":false}");
    free(name);
    free(query);
    free(path);
    free(content);
    free(params);
    free(args);
  } else {
    sb_add(&out,
           "{\"jsonrpc\":\"2.0\",\"id\":");
    mcp_append_jsonrpc_id(&out, request);
    sb_add(&out,
           ",\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}");
    free(method);
    free(result.data);
    return out.data;
  }
  if (!mcp_response(&out, request, result.data ? result.data : "{}")) {
    free(out.data);
    out.data = NULL;
  }
  free(result.data);
  free(method);
  return out.data ? out.data : strdup("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}");
}

static int ny_web_doc_paths_decode(const char *json, char ***out_paths,
                                   size_t *out_len) {
  if (!json || !out_paths || !out_len)
    return 0;
  char **paths = NULL;
  size_t len = 0, cap = 0;
  const char *p = json;
  while (isspace((unsigned char)*p))
    p++;
  int ok = *p == '[';
  if (ok)
    p++;
  while (ok) {
    while (isspace((unsigned char)*p))
      p++;
    if (*p == ']') {
      p++;
      break;
    }
    char *path = json_read_string(&p);
    if (!path || len >= 100000) {
      free(path);
      ok = 0;
      break;
    }
    if (len == cap) {
      size_t next_cap = cap ? cap * 2 : 32;
      char **next = (char **)realloc(paths, next_cap * sizeof(*paths));
      if (!next) {
        free(path);
        ok = 0;
        break;
      }
      paths = next;
      cap = next_cap;
    }
    paths[len++] = path;
    while (isspace((unsigned char)*p))
      p++;
    if (*p == ',') {
      p++;
      continue;
    }
    if (*p == ']') {
      p++;
      break;
    }
    ok = 0;
  }
  while (isspace((unsigned char)*p))
    p++;
  ok = ok && *p == '\0';
  if (!ok) {
    for (size_t i = 0; i < len; i++)
      free(paths[i]);
    free(paths);
    return 0;
  }
  *out_paths = paths;
  *out_len = len;
  return 1;
}

static int generate_static_docs_from_ny(const char *out_dir, const char *root,
                                        const char *docs_dir, const char *dir,
                                        const char *site, sb_t *sitemap,
                                        seo_sitemap_entries_t *sitemap_entries,
                                        seo_manual_entries_t *manual_entries,
                                        sb_t *plain, sb_t *full, int *count) {
  char *encoded_paths = ny_web_doc_collect_paths(dir);
  if (!encoded_paths)
    return 0;
  char **paths = NULL;
  size_t len = 0;
  int ok = ny_web_doc_paths_decode(encoded_paths, &paths, &len);
  free(encoded_paths);
  if (!ok)
    return 0;
  for (size_t i = 0; i < len; i++) {
    if (!docs_file_supported(paths[i]) || !path_is_under(dir, paths[i]) ||
        path_is_dir(paths[i])) {
      for (size_t j = 0; j < len; j++)
        free(paths[j]);
      free(paths);
      return 0;
    }
  }
  char **pages = NULL;
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker && len && len <= 100000) pages = calloc(len, sizeof(*pages));
#endif
  char *data = pages ? static_markdown_batch(root, docs_dir, paths, len, pages) : NULL;
  char **routes = NULL, **safes = NULL;
  int planned = len ? web_route_plan(docs_dir, (const char **)paths, len,
                                     &routes, &safes)
                    : 1;
  for (size_t i = 0; i < len; i++) {
    generate_static_doc_file(out_dir, root, docs_dir, paths[i], site, sitemap,
                             sitemap_entries, manual_entries, plain, full, count,
                             data ? pages[i] : NULL,
                             planned ? routes[i] : NULL,
                             planned ? safes[i] : NULL);
    free(paths[i]);
  }
  if (routes)
    for (size_t i = 0; i < len; i++)
      free(routes[i]);
  if (safes)
    for (size_t i = 0; i < len; i++)
      free(safes[i]);
  free(routes);
  free(safes);
  free(data);
  free(pages);
  free(paths);
  return 1;
}

static int collect_doc_files_from_ny(doc_search_index_t *idx, const char *root,
                                     const char *dir) {
  char *json = ny_web_doc_collect_paths(dir);
  if (!json)
    return 0;
  char **paths = NULL;
  size_t len = 0;
  int ok = ny_web_doc_paths_decode(json, &paths, &len);
  free(json);
  if (!ok)
    return 0;
  for (size_t i = 0; i < len; i++) {
    if (!docs_file_supported(paths[i]) || !path_is_under(dir, paths[i]) ||
        path_is_dir(paths[i])) {
      for (size_t j = 0; j < len; j++)
        free(paths[j]);
      free(paths);
      return 0;
    }
  }
  for (size_t i = 0; i < len; i++) {
    char *txt = ny_read_file_raw(paths[i], NULL);
    if (txt) {
      if (path_has_suffix(paths[i], ".md")) {
        char *spliced = splice_generated_bench_results(root, txt);
        add_markdown_doc_entries(idx, root, paths[i], spliced ? spliced : txt);
        free(spliced);
      }
      else
        add_plain_doc_entry(idx, root, paths[i], txt);
      free(txt);
    }
    free(paths[i]);
  }
  free(paths);
  return 1;
}

static int append_markdown_docs_from_ny(sb_t *json, const char *base_dir,
                                        const char *root, const char *dir,
                                        const char *overview_path, int *first,
                                        char **seen, int *seen_n,
                                        seo_manifest_entries_t *entries,
                                        int seen_cap) {
  char *encoded_paths = ny_web_doc_collect_paths(dir);
  if (!encoded_paths)
    return 0;
  char **paths = NULL;
  size_t len = 0;
  int ok = ny_web_doc_paths_decode(encoded_paths, &paths, &len);
  free(encoded_paths);
  if (!ok)
    return 0;
  for (size_t i = 0; i < len; i++) {
    if (path_has_suffix(paths[i], ".md"))
      append_markdown_doc_json_item(json, base_dir, root, paths[i],
                                    overview_path, first, seen, seen_n,
                                    entries, seen_cap);
    free(paths[i]);
  }
  free(paths);
  return 1;
}

static void write_api_seo_index(const char *out_dir, const char *site,
                                const char *docs_json, sb_t *sitemap,
                                seo_sitemap_entries_t *sitemap_entries,
                                sb_t *plain, int module_count,
                                int symbol_count) {
  char dir[PATH_MAX], path[PATH_MAX], txt_path[PATH_MAX];
  if (!join_path(dir, sizeof(dir), out_dir, "api") || !ny_mkdir_p(dir) ||
      !join_path(path, sizeof(path), dir, "index.html") ||
      !join_path(txt_path, sizeof(txt_path), dir, "modules.txt"))
    return;
  sb_t html = {0}, txt = {0}, feed = {0};
  sb_add(&html, "<!doctype html><html lang=\"en\"><head><meta "
                "charset=\"utf-8\"><meta name=\"viewport\" "
                "content=\"width=device-width,initial-scale=1\"><meta "
                "name=\"robots\" content=\"index,follow\">"
                "<title>Nytrix - Standard Library API</title><meta "
                "name=\"description\" content=\"Source-linked Nytrix "
                "standard library reference for core APIs, OS integration, "
                "native FFI, networking, parsers, math, media, and UI.\">");
  sb_t api_url = {0};
  if (site && *site) {
    append_site_url(&api_url, site, "api/");
    append_site_url(&feed, site, "feed.xml");
    sb_add(&html, "<link rel=\"canonical\" href=\"");
    sb_add_html_escaped(&html, api_url.data ? api_url.data : "");
    sb_add(&html, "\">");
  } else {
    sb_add(&feed, "../feed.xml");
  }
  sb_add(&html, "<link rel=\"alternate\" type=\"application/rss+xml\" "
                "title=\"Nytrix RSS feed\" href=\"");
  sb_add_html_escaped(&html, feed.data ? feed.data : "../feed.xml");
  sb_add(&html, "\">");
  sb_add(
      &html,
      "<style>:root{color-scheme:dark}body{margin:0;background:#000;color:#"
      "f5f5f6;font:15px/1.58 "
      "system-ui,-apple-system,Segoe "
      "UI,sans-serif}body:before{content:\"\";position:fixed;inset:0;pointer-"
      "events:none;"
      "background:linear-gradient(90deg,rgba(182,160,255,.01) 1px,transparent "
      "1px),linear-gradient(180deg,rgba(182,160,255,.007) 1px,transparent 1px);"
      "background-size:48px 48px}main{max-width:980px;margin:0 "
      "auto;padding:34px 16px 68px;position:relative}"
      "a{color:#8ccfff;text-decoration:none;border-bottom:1px solid "
      "rgba(182,160,255,.22)}h1{font-size:31px;line-height:1.15;margin:0 0 "
      "12px}"
      "p{color:#808087}ul{columns:3;column-gap:28px;padding-left:18px}li{break-"
      "inside:avoid;margin:3px 0;color:#c6c6ca}"
      ".site-end{margin-top:26px;padding-top:12px;border-top:1px solid "
      "#17171b}.site-end-head{display:flex;align-items:end;justify-content:"
      "space-between;gap:10px;margin-bottom:8px}.site-end h2{margin:0;font-"
      "size:16px}.site-end p{margin:0;color:#808087;font-size:12px}.site-"
      "links{display:flex;flex-wrap:wrap;gap:6px}.site-links a{display:inline-"
      "flex;align-items:center;min-height:24px;padding:3px 7px;border:1px "
      "solid #292832;background:#020203;font:700 11px ui-monospace,monospace}"
      ".site-links a.primary{color:#d6d3e6;border-color:rgba(182,160,255,.32)}"
      "@media(max-width:800px){ul{columns:1}}</style></"
      "head><body><main><h1>Nytrix Standard Library "
      "API</h1><p>");
  char count_buf[128];
  (void)module_count;
  (void)symbol_count;
  snprintf(count_buf, sizeof(count_buf),
           "Source-indexed API pages for local lookup.");
  sb_add_html_escaped(&html, count_buf);
  sb_add(&html, "</p><ul>");
  sb_add(&txt, "Nytrix Standard Library API\n\n");
  char **names = NULL;
  int names_n = 0, names_cap = 0;
  const char *p = docs_json;
  /*
   * Match the module records produced by parse_docs_json, not a legacy
   * namespace prefix or the names of individual symbols.
   */
  while ((p = strstr(p, "{\"name\":"))) {
    p += strlen("{\"name\":");
    char *name = json_read_string(&p);
    if (!name)
      break;
    if (strcmp(name, "Overview") == 0 ||
        strncmp(p, ",\"module_doc\":", strlen(",\"module_doc\":")) != 0) {
      free(name);
      continue;
    }
    if (names_n == names_cap) {
      int next_cap = names_cap ? names_cap * 2 : 128;
      char **next = (char **)realloc(names, (size_t)next_cap * sizeof(char *));
      if (!next) {
        free(name);
        break;
      }
      names = next;
      names_cap = next_cap;
    }
    names[names_n++] = name;
  }
  qsort(names, (size_t)names_n, sizeof(char *), cmp_cstr_ptr);
  for (int i = 0; i < names_n; i++) {
    char *name = names[i];
    sb_add(&html, "<li><a href=\"../index.html#");
    sb_add_html_escaped(&html, name);
    sb_add(&html, "\">");
    sb_add_html_escaped(&html, name);
    sb_add(&html, "</a></li>");
    sb_add(&txt, name);
    sb_add(&txt, "\n");
  }
  sb_add(&html, "</ul>");
  append_static_site_end_html(&html, feed.data ? feed.data : "../feed.xml");
  sb_add(&html, "</main></body></html>");
  const char *api_page = html.data ? html.data : "";
  FILE *batch = ny_read_begin();
  if (batch) {
    FILE *reference = tmpfile();
    if (reference) {
      int written = fputs(api_page, reference) >= 0 &&
                    fputc('\n', reference) != EOF;
      int ok = written &&
               ny_read_field(batch, site && *site ? "1" : "0") &&
               ny_read_field(batch, api_url.data ? api_url.data : "") &&
               ny_read_field(batch, feed.data ? feed.data : "../feed.xml");
      for (int i = 0; ok && i < names_n; i++)
        ok = ny_read_field(batch, names[i] ? names[i] : "");
      char *validated =
          ok ? ny_read_verified(batch, "doc-api-index", reference) : NULL;
      if (validated) {
        free(html.data);
        html.data = validated;
        html.len = strlen(validated);
        api_page = validated;
      }
      fclose(reference);
    }
    fclose(batch);
  }
  const char *api_txt = txt.data ? txt.data : "";
  {
    FILE *batch = ny_read_begin();
    if (batch) {
      FILE *reference = tmpfile();
      if (reference) {
        int written = fputs(api_txt, reference) >= 0 &&
                      fputc('\n', reference) != EOF;
        int ok = written && ny_read_decimal(batch, names_n);
        for (int i = 0; ok && i < names_n; i++)
          ok = ny_read_field(batch, names[i] ? names[i] : "");
        char *validated =
            ok ? ny_read_verified(batch, "doc-api-modules", reference) : NULL;
        if (validated) {
          free(txt.data);
          txt.data = validated;
          txt.len = strlen(validated);
          api_txt = validated;
        }
        fclose(reference);
      }
      fclose(batch);
    }
  }
  ny_write_file(path, api_page, strlen(api_page));
  ny_write_file(txt_path, api_txt, strlen(api_txt));
  for (int i = 0; i < names_n; i++)
    free(names[i]);
  free(names);
  append_sitemap_url_collect(sitemap, sitemap_entries, site, "api/", "0.8");
  sb_add(plain, "- [Standard Library API](api/): source-linked map for the "
                "bundled standard library.\n");
  free(api_url.data);
  free(feed.data);
  free(html.data);
  free(txt.data);
}

static bool write_seo_artifacts(const char *out_dir, const char *root,
                                const char *docs_json, int module_count,
                                int symbol_count, const char *site) {
  int has_site = site && *site;
  sb_t sitemap = {0}, plain = {0}, full = {0}, robots = {0};
  seo_sitemap_entries_t sitemap_entries = {0};
  seo_manual_entries_t manual_entries = {0};
  if (has_site) {
    sb_add(&sitemap,
           "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
           "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");
    append_sitemap_url_collect(&sitemap, &sitemap_entries, site, "", "1.0");
  }
  sb_add(&plain, "# Nytrix\n\n");
  sb_add(&plain, "> Nytrix is a compact native programming language with "
                 "compile-time execution, native FFI, OS APIs, networking, "
                 "parsing, UI, and source-linked local documentation.\n\n");
  sb_add(&plain, "## Public Manual\n\n");
  sb_add(&full, "# Nytrix Full Documentation\n");

  char docs_dir[PATH_MAX];
  int doc_count = 0;
  if (!join_path(docs_dir, sizeof(docs_dir), root, "etc/docs") ||
      !generate_static_docs_from_ny(out_dir, root, docs_dir, docs_dir, site,
                                    has_site ? &sitemap : NULL,
                                    has_site ? &sitemap_entries : NULL,
                                    &manual_entries, &plain, &full, &doc_count)) {
    nyt_err("ny-doc", "Ny documentation path collection failed");
    seo_sitemap_entries_free(&sitemap_entries);
    seo_manual_entries_free(&manual_entries);
    free(sitemap.data);
    free(plain.data);
    free(full.data);
    free(robots.data);
    return false;
  }

  sb_add(&plain, "\n## API\n\n");
  write_api_seo_index(out_dir, site, docs_json, has_site ? &sitemap : NULL,
                      has_site ? &sitemap_entries : NULL, &plain,
                      module_count, symbol_count);
  sb_add(&plain, "\n## Feed and social\n\n"
                 "- [RSS](feed.xml): reader-ready feed for documentation, "
                 "release notes, and API index changes.\n"
                 "- [Discord](https://discord.gg/XQDR6DZWb)\n"
                 "- [Mastodon](https://mastodon.social/@nytrix)\n");
  const char *manual_page = plain.data ? plain.data : "";
  {
    FILE *batch = ny_read_begin();
    if (batch) {
      FILE *reference = tmpfile();
      if (reference) {
        int written = fputs(manual_page, reference) >= 0 &&
                      fputc('\n', reference) != EOF;
        int ok = written &&
                 ny_read_decimal(batch, (long long)manual_entries.len);
        for (size_t i = 0; ok && i < manual_entries.len; i++)
          ok = ny_read_field(batch, manual_entries.data[i].route) &&
               ny_read_field(batch, manual_entries.data[i].title) &&
               ny_read_field(batch, manual_entries.data[i].summary);
        char *validated =
            ok ? ny_read_verified(batch, "doc-manual", reference) : NULL;
        if (validated) {
          free(plain.data);
          plain.data = validated;
          plain.len = strlen(validated);
          manual_page = validated;
        }
        fclose(reference);
      }
      fclose(batch);
    }
  }
  const char *full_page = full.data ? full.data : "";
  {
    FILE *batch = ny_read_begin();
    if (batch) {
      FILE *reference = tmpfile();
      if (reference) {
        int written = fputs(full_page, reference) >= 0 &&
                      fputc('\n', reference) != EOF;
        int ok = written &&
                 ny_read_decimal(batch, (long long)manual_entries.len);
        for (size_t i = 0; ok && i < manual_entries.len; i++)
          ok = ny_read_field(batch, manual_entries.data[i].title) &&
               ny_read_field(batch, manual_entries.data[i].content);
        char *validated =
            ok ? ny_read_verified(batch, "doc-manual-full", reference) : NULL;
        if (validated) {
          free(full.data);
          full.data = validated;
          full.len = strlen(validated);
          full_page = validated;
        }
        fclose(reference);
      }
      fclose(batch);
    }
  }
  if (has_site)
    append_sitemap_url_collect(&sitemap, &sitemap_entries, site, "feed.xml",
                               "0.5");
  if (has_site)
    sb_add(&sitemap, "</urlset>\n");

  sb_t sitemap_url = {0};
  if (has_site) {
    append_site_url(&sitemap_url, site, "sitemap.xml");
    sb_add(&robots, "User-agent: *\nAllow: /\nSitemap: ");
    sb_add(&robots, sitemap_url.data ? sitemap_url.data : "");
    sb_add(&robots, "\n");
  }
  const char *sitemap_page = sitemap.data ? sitemap.data : "";
  const char *robots_page = robots.data ? robots.data : "";
  if (has_site) {
    FILE *batch = ny_read_begin();
    if (batch) {
      FILE *reference = tmpfile();
      if (reference) {
        int written = fputs(sitemap_page, reference) >= 0 &&
                      fputc('\n', reference) != EOF;
        int ok = written && ny_read_field(batch, site);
        for (size_t i = 0; ok && i < sitemap_entries.len; i++)
          ok = ny_read_field(batch, sitemap_entries.data[i].rel) &&
               ny_read_field(batch, sitemap_entries.data[i].priority);
        char *validated =
            ok ? ny_read_verified(batch, "doc-sitemap", reference) : NULL;
        if (validated) {
          free(sitemap.data);
          sitemap.data = validated;
          sitemap.len = strlen(validated);
          sitemap_page = validated;
        }
        fclose(reference);
      }
      fclose(batch);
    }
  }
  if (has_site) {
    FILE *batch = ny_read_begin();
    if (batch) {
      FILE *reference = tmpfile();
      if (reference) {
        int written = fputs(robots_page, reference) >= 0 &&
                      fputc('\n', reference) != EOF;
        int ok = written && ny_read_field(batch, site);
        char *validated =
            ok ? ny_read_verified(batch, "doc-robots", reference) : NULL;
        if (validated) {
          free(robots.data);
          robots.data = validated;
          robots.len = strlen(validated);
          robots_page = validated;
        }
        fclose(reference);
      }
      fclose(batch);
    }
  }

  char path[PATH_MAX];
  if (has_site && join_path(path, sizeof(path), out_dir, "sitemap.xml"))
    ny_write_file(path, sitemap_page, strlen(sitemap_page));
  else if (!has_site && join_path(path, sizeof(path), out_dir, "sitemap.xml"))
    unlink(path);
  if (has_site && join_path(path, sizeof(path), out_dir, "robots.txt"))
    ny_write_file(path, robots_page, strlen(robots_page));
  else if (!has_site && join_path(path, sizeof(path), out_dir, "robots.txt"))
    unlink(path);
  if (!write_rss_feed(out_dir, site, root)) {
    seo_sitemap_entries_free(&sitemap_entries);
    seo_manual_entries_free(&manual_entries);
    free(sitemap_url.data);
    free(sitemap.data);
    free(plain.data);
    free(full.data);
    free(robots.data);
    return false;
  }
  if (join_path(path, sizeof(path), out_dir, "manual.txt"))
    ny_write_file(path, manual_page, strlen(manual_page));
  if (join_path(path, sizeof(path), out_dir, "manual-full.txt"))
    ny_write_file(path, full_page, strlen(full_page));
  sb_t site_txt = {0};
  sb_add(&site_txt,
         "Nytrix Lang native programming language documentation\n");
  sb_add(&site_txt, "URL: ");
  sb_add(&site_txt, has_site ? site : "local");
  sb_add(&site_txt, "\nDocs pages: ");
  char tmp[64];
  snprintf(tmp, sizeof(tmp), "%d\nAPI index: source-linked\n", doc_count);
  sb_add(&site_txt, tmp);
  sb_add(&site_txt, "RSS feed: feed.xml\n");
  sb_add(&site_txt, "Discord: https://discord.gg/XQDR6DZWb\n");
  sb_add(&site_txt, "Mastodon: https://mastodon.social/@nytrix\n");
  const char *site_txt_page = site_txt.data ? site_txt.data : "";
  {
    FILE *batch = ny_read_begin();
    if (batch) {
      FILE *reference = tmpfile();
      if (reference) {
        int written = fputs(site_txt_page, reference) >= 0 &&
                      fputc('\n', reference) != EOF;
        int ok = written && ny_read_field(batch, has_site ? "1" : "0") &&
                 ny_read_field(batch, has_site ? site : "") &&
                 ny_read_decimal(batch, doc_count);
        char *validated =
            ok ? ny_read_verified(batch, "doc-site-txt", reference) : NULL;
        if (validated) {
          free(site_txt.data);
          site_txt.data = validated;
          site_txt.len = strlen(validated);
          site_txt_page = validated;
        }
        fclose(reference);
      }
      fclose(batch);
    }
  }
  if (join_path(path, sizeof(path), out_dir, "site.txt"))
    ny_write_file(path, site_txt_page, strlen(site_txt_page));
  free(site_txt.data);
  seo_sitemap_entries_free(&sitemap_entries);
  seo_manual_entries_free(&manual_entries);
  free(sitemap_url.data);
  free(sitemap.data);
  free(plain.data);
  free(full.data);
  free(robots.data);
  return true;
}

static int read_file_bytes(const char *path, char **out, size_t *out_n) {
  if (!out || !out_n)
    return 0;
  size_t n = 0;
  char *buf = ny_read_file_raw(path, &n);
  if (!buf)
    return 0;
  *out = buf;
  *out_n = n;
  return 1;
}

/*
 * Serve only bounded regular files beneath the selected root. On POSIX walk
 * relative to opened directories, rejecting symlinks at every component.
 * On Windows verify the final opened handle's path, not the requested name.
 */
static FILE *open_published_file(const char *root, const char *rel,
                                 size_t max_bytes, size_t *out_n) {
  if (!root || !rel || !*rel || !out_n || strlen(rel) >= PATH_MAX ||
      strchr(rel, '\\') || strchr(rel, ':'))
    return NULL;
  *out_n = 0;
  for (const char *p = rel; *p;) {
    const char *slash = strchr(p, '/');
    size_t n = slash ? (size_t)(slash - p) : strlen(p);
    if (!n || (n == 1 && p[0] == '.') ||
        (n == 2 && p[0] == '.' && p[1] == '.'))
      return NULL;
    if (!slash)
      break;
    p = slash + 1;
    if (!*p)
      return NULL;
  }
#ifdef _WIN32
  char path[PATH_MAX], base[PATH_MAX], final[PATH_MAX];
  if (!join_path(path, sizeof(path), root, rel))
    return NULL;
  HANDLE dir = CreateFileA(root, FILE_READ_ATTRIBUTES,
                           FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  if (dir == INVALID_HANDLE_VALUE)
    return NULL;
  DWORD base_n = GetFinalPathNameByHandleA(dir, base, sizeof(base), 0);
  CloseHandle(dir);
  if (!base_n || base_n >= sizeof(base))
    return NULL;
  HANDLE file = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL,
                            OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (file == INVALID_HANDLE_VALUE)
    return NULL;
  DWORD final_n = GetFinalPathNameByHandleA(file, final, sizeof(final), 0);
  BY_HANDLE_FILE_INFORMATION info;
  LARGE_INTEGER length;
  if (!final_n || final_n >= sizeof(final) || final_n <= base_n ||
      memcmp(base, final, base_n) ||
      (base[base_n - 1] != '\\' && final[base_n] != '\\') ||
      GetFileType(file) != FILE_TYPE_DISK ||
      !GetFileInformationByHandle(file, &info) ||
      (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
      !GetFileSizeEx(file, &length) || length.QuadPart < 0 ||
      (uint64_t)length.QuadPart > max_bytes) {
    CloseHandle(file);
    return NULL;
  }
  *out_n = (size_t)length.QuadPart;
  int fd = _open_osfhandle((intptr_t)file, _O_RDONLY | _O_BINARY);
  if (fd < 0) {
    CloseHandle(file);
    return NULL;
  }
  FILE *stream = _fdopen(fd, "rb");
  if (!stream)
    _close(fd);
#else
  int fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (fd < 0)
    return NULL;
  char parts[PATH_MAX];
  memcpy(parts, rel, strlen(rel) + 1);
  for (char *p = parts; p;) {
    char *slash = strchr(p, '/');
    if (slash)
      *slash = '\0';
    int next = openat(fd, p, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK |
                             (slash ? O_DIRECTORY : 0));
    close(fd);
    if (next < 0)
      return NULL;
    fd = next;
    p = slash ? slash + 1 : NULL;
  }
  struct stat st;
  if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 0 ||
      (uint64_t)st.st_size > max_bytes) {
    close(fd);
    return NULL;
  }
  *out_n = (size_t)st.st_size;
  FILE *stream = fdopen(fd, "rb");
  if (!stream)
    close(fd);
#endif
  return stream;
}

static int read_published_file(const char *root, const char *rel, char **out,
                               size_t *out_n) {
  if (!out || !out_n)
    return 0;
  *out = NULL;
  *out_n = 0;
  size_t size = 0;
  FILE *stream = open_published_file(root, rel, 64u * 1024u * 1024u, &size);
  if (!stream)
    return 0;
  char *buf = malloc(size + 1);
  size_t have = buf ? fread(buf, 1, size, stream) : 0;
  fclose(stream);
  if (!buf || have != size) {
    free(buf);
    return 0;
  }
  buf[size] = '\0';
  *out = buf;
  *out_n = size;
  return 1;
}
static const char *guess_mime(const char *path) {
  const char *dot = strrchr(path, '.');
  if (!dot)
    return "application/octet-stream";
  if (strcmp(dot, ".html") == 0 || strcmp(dot, ".htm") == 0)
    return "text/html; charset=utf-8";
  if (strcmp(dot, ".css") == 0)
    return "text/css; charset=utf-8";
  if (strcmp(dot, ".js") == 0)
    return "application/javascript; charset=utf-8";
  if (strcmp(dot, ".json") == 0)
    return "application/json; charset=utf-8";
  if (strcmp(dot, ".xml") == 0)
    return "application/xml; charset=utf-8";
  if (strcmp(dot, ".svg") == 0)
    return "image/svg+xml";
  if (strcmp(dot, ".png") == 0)
    return "image/png";
  if (strcmp(dot, ".jpg") == 0 || strcmp(dot, ".jpeg") == 0)
    return "image/jpeg";
  if (strcmp(dot, ".webm") == 0)
    return "video/webm";
  if (strcmp(dot, ".wasm") == 0)
    return "application/wasm";
  if (strcmp(dot, ".gif") == 0)
    return "image/gif";
  if (strcmp(dot, ".txt") == 0)
    return "text/plain; charset=utf-8";
  return "application/octet-stream";
}

#ifdef _WIN32
typedef SOCKET ny_doc_socket_t;
#else
typedef int ny_doc_socket_t;
#endif

static int send_all(ny_doc_socket_t fd, const char *buf, size_t n) {
  size_t off = 0;
  ny_tick_t start = ny_ticks_now();
  while (off < n) {
    if (ny_ticks_elapsed_sec(start) >= 5.0)
      return 0;
#ifdef _WIN32
    int wr = send(fd, buf + off, (int)(n - off), 0);
#else
    ssize_t wr = send(fd, buf + off, n - off,
#ifdef MSG_NOSIGNAL
                      MSG_NOSIGNAL
#else
                      0
#endif
    );
#endif
    if (wr <= 0)
      return 0;
    off += (size_t)wr;
  }
  return 1;
}

/*
 * Parse one HTTP byte range header. Returns 1 for a valid range, 0 when
 * absent, and -1 for an unsatisfiable or malformed range.
 */
static int ny_doc_parse_range(const char *req, const char *header_end,
                              size_t total, size_t open_window,
                              size_t *out_start, size_t *out_end) {
  const char *nl = strstr(req, "\r\n");
  if (!nl || nl >= header_end)
    return 0;
  const char *p = nl + 2;
  while (p + 2 <= header_end) {
    const char *line_end = strstr(p, "\r\n");
    if (!line_end || line_end > header_end)
      break;
    if (line_end == p)
      break;
    if ((size_t)(line_end - p) >= 6 &&
        strncasecmp(p, "Range:", 6) == 0) {
      const char *v = p + 6;
      while (v < line_end && (*v == ' ' || *v == '\t'))
        v++;
      if ((size_t)(line_end - v) < 6 || strncasecmp(v, "bytes=", 6) != 0)
        return -1;
      v += 6;
      if (memchr(v, ',', (size_t)(line_end - v)) || total == 0)
        return -1;
      size_t start = 0, end = total - 1;
      if (*v == '-') {
        v++;
        size_t suffix = 0;
        if (v >= line_end)
          return -1;
        while (v < line_end) {
          if (*v < '0' || *v > '9')
            return -1;
          size_t digit = (size_t)(*v - '0');
          if (suffix > (SIZE_MAX - digit) / 10)
            return -1;
          suffix = suffix * 10 + digit;
          v++;
        }
        if (suffix == 0)
          return -1;
        start = suffix >= total ? 0 : total - suffix;
      } else {
        if (v >= line_end || *v < '0' || *v > '9')
          return -1;
        while (v < line_end && *v >= '0' && *v <= '9') {
          size_t digit = (size_t)(*v - '0');
          if (start > (SIZE_MAX - digit) / 10)
            return -1;
          start = start * 10 + digit;
          v++;
        }
        if (v < line_end) {
          if (*v != '-')
            return -1;
          v++;
          if (v < line_end) {
            end = 0;
            while (v < line_end) {
              if (*v < '0' || *v > '9')
                return -1;
              size_t digit = (size_t)(*v - '0');
              if (end > (SIZE_MAX - digit) / 10)
                return -1;
              end = end * 10 + digit;
              v++;
            }
          }
        }
        if (start >= total || end < start)
          return -1;
        if (end >= total)
          end = total - 1;
        /*
         * Bound open-ended browser reads so the serial server can answer
         * seeks and other requests. Preserve explicit and suffix ranges.
         */
        if (open_window && line_end[-1] == '-' && total - start > open_window)
          end = start + open_window - 1;
      }
      *out_start = start;
      *out_end = end;
      return 1;
    }
    p = line_end + 2;
  }
  return 0;
}

static int mcp_http_header_length(const char *headers, size_t header_n,
                                  size_t *content_length) {
  const char *end = headers + header_n;
  *content_length = 0;
  int found_length = 0;
  const char *p = memchr(headers, '\n', header_n);
  if (!p || p == headers || p[-1] != '\r')
    return 0;
  ++p;
  while (p < end) {
    const char *lf = memchr(p, '\n', (size_t)(end - p));
    if (!lf || lf == p || lf[-1] != '\r')
      return 0;
    const char *line_end = lf - 1;
    if (line_end == p)
      return found_length && lf + 1 == end;
    const char *colon = memchr(p, ':', (size_t)(line_end - p));
    if (!colon || colon == p)
      return 0;
    for (const char *q = p; q < colon; ++q)
      if (!isalnum((unsigned char)*q) &&
          !strchr("!#$%&'*+-.^_`|~", *q))
        return 0;
    for (const char *q = colon + 1; q < line_end; ++q)
      if (((unsigned char)*q < 32 && *q != '\t') || *q == 127)
        return 0;
    /*
     * This endpoint accepts only a single, explicit Content-Length.
     */
    if ((size_t)(colon - p) == 17 &&
        strncasecmp(p, "Transfer-Encoding", 17) == 0)
      return 0;
    if ((size_t)(colon - p) == 14 &&
        strncasecmp(p, "Content-Length", 14) == 0) {
      if (found_length)
        return 0;
      found_length = 1;
      const char *v = colon + 1;
      while (v < line_end && (*v == ' ' || *v == '\t'))
        v++;
      const char *value_end = line_end;
      while (value_end > v && (value_end[-1] == ' ' || value_end[-1] == '\t'))
        --value_end;
      size_t n = 0;
      if (v == value_end)
        return 0;
      for (; v < value_end; v++) {
        size_t digit = (size_t)(*v - '0');
        if (!isdigit((unsigned char)*v) || n > (SIZE_MAX - digit) / 10)
          return 0;
        n = n * 10 + digit;
      }
      *content_length = n;
    }
    p = lf + 1;
  }
  return 0;
}

static void mcp_send_http(ny_doc_socket_t cfd, int status, const char *reason,
                          const char *body) {
  size_t body_n = body ? strlen(body) : 0;
  char header[768];
  snprintf(header, sizeof(header),
           "HTTP/1.1 %d %s\r\nConnection: close\r\n"
           "Content-Type: application/json; charset=utf-8\r\n"
           "Content-Length: %zu\r\n"
           "Access-Control-Allow-Origin: *\r\n"
           "Access-Control-Allow-Methods: POST, OPTIONS\r\n"
           "Access-Control-Allow-Headers: Content-Type, MCP-Protocol-Version\r\n"
           "Cache-Control: no-store\r\n\r\n",
           status, reason, body_n);
  (void)send_all(cfd, header, strlen(header));
  if (body_n)
    (void)send_all(cfd, body, body_n);
}

static void mcp_serve_client(ny_doc_socket_t cfd, const char *initial,
                             size_t initial_n, const char *header_end,
                             const char *repo_root) {
  size_t header_n = (size_t)(header_end - initial) + 4;
  if (header_n > initial_n) {
    mcp_send_http(cfd, 400, "Bad Request", "{}");
    return;
  }
  size_t body_n = 0;
  if (!mcp_http_header_length(initial, header_n, &body_n)) {
    mcp_send_http(cfd, 400, "Bad Request", "{}");
    return;
  }
  if (body_n > 65536) {
    mcp_send_http(cfd, 413, "Content Too Large", "{}");
    return;
  }
  char *request = (char *)malloc(body_n + 1);
  if (!request) {
    mcp_send_http(cfd, 500, "Internal Server Error", "{}");
    return;
  }
  size_t have = initial_n - header_n;
  if (have > body_n) {
    free(request);
    mcp_send_http(cfd, 400, "Bad Request", "{}");
    return;
  }
  if (have)
    memcpy(request, initial + header_n, have);
  ny_tick_t start = ny_ticks_now();
  while (have < body_n) {
    if (ny_ticks_elapsed_sec(start) >= 5.0) {
      free(request);
      return;
    }
#ifdef _WIN32
    int n = recv(cfd, request + have, (int)(body_n - have), 0);
#else
    ssize_t n = recv(cfd, request + have, body_n - have, 0);
#endif
    if (n <= 0) {
      free(request);
      mcp_send_http(cfd, 400, "Bad Request", "{}");
      return;
    }
    have += (size_t)n;
  }
  if (memchr(request, '\0', body_n)) {
    free(request);
    mcp_send_http(cfd, 400, "Bad Request", "{}");
    return;
  }
  request[body_n] = '\0';
  int notification = 0;
  char *response = mcp_handle_request(repo_root, request, &notification);
  free(request);
  if (notification)
    mcp_send_http(cfd, 202, "Accepted", NULL);
  else if (response)
    mcp_send_http(cfd, 200, "OK", response);
  else
    mcp_send_http(cfd, 500, "Internal Server Error", "{}");
  free(response);
}

static int seek_published_file(FILE *file, size_t offset) {
#ifdef _WIN32
  return _fseeki64(file, (__int64)offset, SEEK_SET) == 0;
#else
  return fseeko(file, (off_t)offset, SEEK_SET) == 0;
#endif
}

static void serve_client(ny_doc_socket_t cfd, const char *root) {
  char req[16384];
  ny_tick_t start = ny_ticks_now();
#ifdef _WIN32
  int rn = recv(cfd, req, sizeof(req) - 1, 0);
#else
  ssize_t rn = recv(cfd, req, sizeof(req) - 1, 0);
#endif
  if (rn <= 0)
    return;
  size_t req_n = (size_t)rn;
  req[req_n] = '\0';
  while (!strstr(req, "\r\n\r\n") && req_n + 1 < sizeof(req)) {
    if (ny_ticks_elapsed_sec(start) >= 5.0)
      return;
#ifdef _WIN32
    int n = recv(cfd, req + req_n, (int)(sizeof(req) - req_n - 1), 0);
#else
    ssize_t n = recv(cfd, req + req_n, sizeof(req) - req_n - 1, 0);
#endif
    if (n <= 0)
      return;
    req_n += (size_t)n;
    req[req_n] = '\0';
  }

  char method[16] = {0}, path[1024] = {0};
  const char *header_end = strstr(req, "\r\n\r\n");
  const char *line_end = strstr(req, "\r\n");
  const char *space = strchr(req, ' ');
  const char *version = space ? strchr(space + 1, ' ') : NULL;
  if (!header_end || !line_end || !space || !version || space >= line_end ||
      version >= line_end || space == req || version == space + 1 ||
      (size_t)(space - req) >= sizeof(method) ||
      (size_t)(version - space - 1) >= sizeof(path) ||
      line_end - version != 9 ||
      (memcmp(version, " HTTP/1.1", 9) && memcmp(version, " HTTP/1.0", 9)) ||
      space[1] != '/') {
    const char *resp = "HTTP/1.1 400 Bad Request\r\nConnection: "
                       "close\r\nContent-Length: 0\r\n\r\n";
    (void)send_all(cfd, resp, strlen(resp));
    return;
  }
  memcpy(method, req, (size_t)(space - req));
  memcpy(path, space + 1, (size_t)(version - space - 1));
  if (strcmp(method, "OPTIONS") == 0 &&
      (strcmp(path, "/") == 0 || strcmp(path, "/mcp") == 0 ||
       strcmp(path, "/mcp/") == 0)) {
    mcp_send_http(cfd, 204, "No Content", NULL);
    return;
  }
  if (strcmp(method, "POST") == 0 &&
      (strcmp(path, "/") == 0 || strcmp(path, "/mcp") == 0 ||
       strcmp(path, "/mcp/") == 0)) {
    char *headers_end = strstr(req, "\r\n\r\n");
    if (!headers_end) {
      mcp_send_http(cfd, 400, "Bad Request", "{}");
      return;
    }
    const char *repo_root = find_nytrix_share_root();
    if (!repo_root || !*repo_root) {
      mcp_send_http(cfd, 500, "Internal Server Error", "{}");
      return;
    }
    mcp_serve_client(cfd, req, req_n, headers_end, repo_root);
    return;
  }
  if ((strcmp(method, "GET") == 0 || strcmp(method, "HEAD") == 0) &&
      (strcmp(path, "/mcp") == 0 || strcmp(path, "/mcp/") == 0)) {
    const char *resp = "HTTP/1.1 405 Method Not Allowed\r\nAllow: POST, "
                       "OPTIONS\r\nConnection: close\r\nContent-Length: "
                       "0\r\n\r\n";
    (void)send_all(cfd, resp, strlen(resp));
    return;
  }
  if (strcmp(method, "GET") != 0 && strcmp(method, "HEAD") != 0) {
    const char *resp = "HTTP/1.1 405 Method Not Allowed\r\nConnection: "
                       "close\r\nContent-Length: 0\r\n\r\n";
    (void)send_all(cfd, resp, strlen(resp));
    return;
  }

  const char *rel = path;
  if (rel[0] == '/')
    rel++;
  if (*rel == '\0')
    rel = "index.html";
  if (strstr(rel, "..")) {
    const char *resp = "HTTP/1.1 403 Forbidden\r\nConnection: "
                       "close\r\nContent-Length: 0\r\n\r\n";
    (void)send_all(cfd, resp, strlen(resp));
    return;
  }
  const char *mime = guess_mime(rel);
  /*
   * The generated index embeds the entire manual and API. Like the film,
   * it streams from the validated handle in bounded chunks.
   */
  const int video = !strcmp(mime, "video/webm");
  const int stream = video || !strcmp(rel, "index.html");
  size_t limit = stream ? SIZE_MAX : 64u * 1024u * 1024u;
  size_t body_n = 0;
  FILE *asset = open_published_file(root, rel, limit, &body_n);
  if (!asset) {
    const char *msg = "404 Not Found\n";
    char hdr[256];
    snprintf(hdr, sizeof(hdr),
             "HTTP/1.1 404 Not Found\r\nConnection: close\r\nContent-Type: "
             "text/plain; charset=utf-8\r\nContent-Length: "
             "%zu\r\n\r\n",
             strlen(msg));
    (void)send_all(cfd, hdr, strlen(hdr));
    if (strcmp(method, "HEAD") != 0)
      (void)send_all(cfd, msg, strlen(msg));
    return;
  }

  size_t range_start = 0, range_end = body_n ? body_n - 1 : 0;
  int range_state = ny_doc_parse_range(req, header_end, body_n,
                                       video ? 4u * 1024u * 1024u : 0,
                                       &range_start, &range_end);
  if (range_state < 0) {
    char hdr[320];
    snprintf(hdr, sizeof(hdr),
             "HTTP/1.1 416 Range Not Satisfiable\r\nConnection: close\r\n"
             "Accept-Ranges: bytes\r\nContent-Range: bytes */%zu\r\n"
             "Content-Length: 0\r\n\r\n",
             body_n);
    (void)send_all(cfd, hdr, strlen(hdr));
    fclose(asset);
    return;
  }
  char hdr[640];
  if (range_state > 0) {
    size_t send_n = range_end - range_start + 1;
    snprintf(hdr, sizeof(hdr),
             "HTTP/1.1 206 Partial Content\r\nContent-Type: %s\r\n"
             "Accept-Ranges: bytes\r\nContent-Range: bytes %zu-%zu/%zu\r\n"
             "Content-Length: %zu\r\nCache-Control: no-cache\r\n\r\n",
             mime, range_start, range_end, body_n, send_n);
  } else {
    snprintf(hdr, sizeof(hdr),
             "HTTP/1.1 200 OK\r\nContent-Type: %s\r\nAccept-Ranges: bytes\r\n"
             "Content-Length: %zu\r\nCache-Control: no-cache\r\n\r\n",
             mime, body_n);
  }
  /*
   * Seek on the validated handle. A metadata probe or scrub must not
   * allocate or read the rest of the film. send_all and SO_SNDTIMEO
   * bound stalled writes, even when a transfer takes over five seconds.
   */
  if (send_all(cfd, hdr, strlen(hdr)) && strcmp(method, "HEAD") &&
      (!range_start || seek_published_file(asset, range_start))) {
    size_t left = range_state > 0 ? range_end - range_start + 1 : body_n;
    char chunk[64 * 1024];
    ny_tick_t start = ny_ticks_now();
    while (left && (stream || ny_ticks_elapsed_sec(start) < 5.0)) {
      size_t n = fread(chunk, 1, left < sizeof(chunk) ? left : sizeof(chunk), asset);
      if (!n || !send_all(cfd, chunk, n))
        break;
      left -= n;
    }
  }
  fclose(asset);
}

static int serve_http_forever(const char *root, int port) {
#ifdef _WIN32
  WSADATA wsa;
  if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
    nyt_err("ny-doc", "WSAStartup failed");
    return 1;
  }
#endif
  ny_doc_socket_t sfd = socket(AF_INET, SOCK_STREAM, 0);
#ifdef _WIN32
  if (sfd == INVALID_SOCKET) {
    nyt_err("ny-doc", "socket failed: win32=%d", WSAGetLastError());
    WSACleanup();
    return 1;
  }
  BOOL one = TRUE;
  setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, (const char *)&one, sizeof(one));
#else
  if (sfd < 0) {
    nyt_err("ny-doc", "socket failed: %s", strerror(errno));
    return 1;
  }
  int one = 1;
  setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
#endif

  struct sockaddr_in addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  /*
   * Keep the docs/MCP process behind the site's TLS reverse proxy.
   */
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  addr.sin_port = htons((uint16_t)port);

  if (bind(sfd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
#ifdef _WIN32
    nyt_err("ny-doc", "bind failed on port %d: win32=%d", port,
            WSAGetLastError());
    closesocket(sfd);
    WSACleanup();
#else
    nyt_err("ny-doc", "bind failed on port %d: %s", port, strerror(errno));
    close(sfd);
#endif
    return 1;
  }
  if (listen(sfd, 64) != 0) {
#ifdef _WIN32
    nyt_err("ny-doc", "listen failed: win32=%d", WSAGetLastError());
    closesocket(sfd);
    WSACleanup();
#else
    nyt_err("ny-doc", "listen failed: %s", strerror(errno));
    close(sfd);
#endif
    return 1;
  }

  nyt_msg("SERVE", NYT_CYAN, "docs from %s at http://127.0.0.1:%d/", root,
          port);
  unsigned delay_ms = 10;
  for (;;) {
    ny_doc_socket_t cfd = accept(sfd, NULL, NULL);
#ifdef _WIN32
    if (cfd == INVALID_SOCKET) {
      Sleep(delay_ms);
#else
    if (cfd < 0) {
      if (errno == EINTR) continue;
      struct timespec delay = {delay_ms / 1000, (long)(delay_ms % 1000) * 1000000L};
      nanosleep(&delay, NULL);
#endif
      if (delay_ms < 1000) delay_ms = delay_ms > 500 ? 1000 : delay_ms * 2;
      continue;
    }
    delay_ms = 10;
#ifdef _WIN32
    DWORD timeout_ms = 5000;
    setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, (const char *)&timeout_ms, sizeof(timeout_ms));
    setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, (const char *)&timeout_ms, sizeof(timeout_ms));
#else
    struct timeval timeout = {5, 0};
    setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
#ifdef SO_NOSIGPIPE
    setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
#endif
    serve_client(cfd, root);
#ifdef _WIN32
    closesocket(cfd);
#else
    close(cfd);
#endif
  }
}

typedef struct {
  const char *input;
  const char *out_dir;
  const char *site_url;
  int serve;
  int serve_only;
  int port;
} web_opts_t;

typedef struct {
  char index_path[PATH_MAX];
  char cache_web_path[PATH_MAX];
  char cache_og_svg_path[PATH_MAX];
  char cache_og_png_path[PATH_MAX];
  char cache_website_dir[PATH_MAX];
  char website_assets_dir[PATH_MAX];
  char website_svg_dir[PATH_MAX];
  char out_assets_dir[PATH_MAX];
  char out_website_assets_dir[PATH_MAX];
  char out_website_svg_dir[PATH_MAX];
  char template_path[PATH_MAX];
  char js_path[PATH_MAX];
  char css_path[PATH_MAX];
  char favicon_path[PATH_MAX];
  char mono_font_path[PATH_MAX];
  char display_font_path[PATH_MAX];
  char out_favicon_path[PATH_MAX];
  char logo_path[PATH_MAX];
  char logo_png_path[PATH_MAX];
  char out_logo_path[PATH_MAX];
  char out_logo_png_path[PATH_MAX];
  char out_og_svg_path[PATH_MAX];
  char out_og_png_path[PATH_MAX];
  char out_assets_og_svg_path[PATH_MAX];
  char out_assets_og_png_path[PATH_MAX];
} web_paths_t;

static void web_print_usage(void) {
  nyt_heading("Nytrix Web and Documentation");
  nyt_subheading("Usage");
  printf("%susage:%s %sny web|doc%s %s[-o OUTPUT] [--site URL] [-s] [-p PORT] "
         "[--color MODE] [input]%s\n",
         nyt_clr(NYT_BOLD), nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("       %sny web|doc search%s %s[--input PATH] [--docs|--symbols] [-n "
         "N] QUERY%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  printf("       %sny web|doc get%s %s[--input PATH] [--docs|--symbols] "
         "QUERY%s\n\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  nyt_subheading("Commands");
  nyt_kv("ny web / ny doc", "Build the documentation portal");
  nyt_kv("MCP endpoint", "POST /mcp exposes read-only Nytrix docs tools");
  nyt_kv("ny web|doc search", "Search documentation or exported symbols");
  nyt_kv("ny doc meta", "Read a source header or --collect DOCS_DIR");
  nyt_kv("ny web|doc get", "Print the best documentation or symbol match");
  nyt_kv("--serve-only -o DIR", "Serve an existing manual without rebuilding it");
  nyt_kv("Search options", "--docs or --symbols selects the search catalog");
}

static int web_parse_args(int argc, char **argv, web_opts_t *opts, char *err,
                          size_t err_sz) {
  memset(opts, 0, sizeof(*opts));
  opts->out_dir = "build/docs";
  opts->port = 8000;

  for (int i = 1; i < argc; i++) {
    const char *a = argv[i];
    if (ny_arg_match(a, "--help", "-h")) {
      web_print_usage();
      return 1;
    }
    int color_mode = -2;
    int color_idx = i;
    int color_rc =
        ny_arg_consume_color(&color_idx, argc, argv, &color_mode, err, err_sz);
    if (color_rc < 0) {
      nyt_err("ny-doc", "%s", err);
      return 2;
    }
    if (color_rc > 0) {
      ny_arg_apply_color_mode(color_mode);
      i = color_idx;
      continue;
    }
    if (ny_arg_match(a, "--output", "-o")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, err_sz)) {
        nyt_err("ny-doc", "%s", err);
        return 2;
      }
      opts->out_dir = v;
    } else if (ny_arg_match_with_value(a, "--site") ||
               ny_arg_match(a, "--site", NULL) ||
               ny_arg_match_with_value(a, "--site-url") ||
               ny_arg_match(a, "--site-url", NULL)) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, err_sz)) {
        nyt_err("ny-doc", "%s", err);
        return 2;
      }
      opts->site_url = v;
    } else if (ny_arg_match(a, "--port", "-p")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 1, 65535, &opts->port, "port",
                           err, err_sz)) {
        nyt_err("ny-doc", "%s", err);
        return 2;
      }
    } else if (ny_arg_match(a, "--serve", "-s"))
      opts->serve = 1;
    else if (ny_arg_match(a, "--serve-only", NULL))
      opts->serve_only = 1;
    else if (a[0] == '-') {
      nyt_err("ny-doc", "unknown option: %s", a);
      return 2;
    } else
      opts->input = a;
  }
  return 0;
}

static const char *web_resolve_input(const char *root, const char *input,
                                     char *default_input) {
  if (input)
    return input;
  if (join_path(default_input, PATH_MAX, root, "core") &&
      path_is_dir(default_input))
    return default_input;
  return root;
}

static int web_build_asset_paths(const char *root, const char *out_dir,
                                 const char *cache_docs_dir,
                                 const char *cache_website_dir,
                                 web_paths_t *paths) {
  snprintf(paths->cache_website_dir, sizeof(paths->cache_website_dir), "%s",
           cache_website_dir);
  return join_path(paths->index_path, sizeof(paths->index_path), out_dir,
                   "index.html") &&
         join_path(paths->cache_web_path, sizeof(paths->cache_web_path),
                   cache_docs_dir, "web.html") &&
         join_path(paths->cache_og_svg_path, sizeof(paths->cache_og_svg_path),
                   cache_website_dir, "og.svg") &&
         join_path(paths->cache_og_png_path, sizeof(paths->cache_og_png_path),
                   cache_website_dir, "og.png") &&
         join_path(paths->website_assets_dir, sizeof(paths->website_assets_dir),
                   root, "etc/assets/website") &&
         join_path(paths->website_svg_dir, sizeof(paths->website_svg_dir),
                   root, "etc/assets/images/icons") &&
         join_path(paths->template_path, sizeof(paths->template_path),
                   paths->website_assets_dir, "web.html") &&
         join_path(paths->js_path, sizeof(paths->js_path),
                   paths->website_assets_dir, "web.js") &&
         join_path(paths->css_path, sizeof(paths->css_path),
                   paths->website_assets_dir, "web.css") &&
         join_path(paths->favicon_path, sizeof(paths->favicon_path),
                   paths->website_assets_dir, "favicon.svg") &&
         join_path(paths->mono_font_path, sizeof(paths->mono_font_path), root,
                   "etc/assets/fonts/jetbrains.ttf") &&
         join_path(paths->display_font_path, sizeof(paths->display_font_path),
                   root, "etc/assets/fonts/quantico.ttf") &&
         join_path(paths->logo_path, sizeof(paths->logo_path),
                   root, "etc/assets/images/logo.svg") &&
         join_path(paths->logo_png_path, sizeof(paths->logo_png_path),
                   root, "etc/assets/images/logo.png") &&
         join_path(paths->out_favicon_path, sizeof(paths->out_favicon_path),
                   out_dir, "favicon.svg") &&
         join_path(paths->out_logo_path, sizeof(paths->out_logo_path), out_dir,
                   "logo.svg") &&
         join_path(paths->out_logo_png_path, sizeof(paths->out_logo_png_path),
                   out_dir, "logo.png") &&
         join_path(paths->out_og_svg_path, sizeof(paths->out_og_svg_path),
                   out_dir, "og.svg") &&
         join_path(paths->out_og_png_path, sizeof(paths->out_og_png_path),
                   out_dir, "og.png") &&
         join_path(paths->out_assets_dir, sizeof(paths->out_assets_dir),
                   out_dir, "assets") &&
         join_path(paths->out_website_assets_dir,
                   sizeof(paths->out_website_assets_dir), paths->out_assets_dir,
                   "website") &&
         join_path(paths->out_website_svg_dir,
                   sizeof(paths->out_website_svg_dir),
                   paths->out_website_assets_dir, "svg") &&
         join_path(paths->out_assets_og_svg_path,
                   sizeof(paths->out_assets_og_svg_path),
                   paths->out_website_assets_dir, "og.svg") &&
         join_path(paths->out_assets_og_png_path,
                   sizeof(paths->out_assets_og_png_path),
                   paths->out_website_assets_dir, "og.png");
}

static int web_render_docs_page(const char *root, const char *site_url,
                                const char *bundle, int source_files,
                                const char *out_dir, const web_paths_t *paths,
                                int *parsed_modules, int *parsed_symbols) {
  char *html_tpl = ny_read_file_raw(paths->template_path, NULL);
  char *js_tpl = ny_read_file_raw(paths->js_path, NULL);
  char *css_tpl = ny_read_file_raw(paths->css_path, NULL);
  if (!html_tpl) {
    free(js_tpl);
    free(css_tpl);
    nyt_err("ny-doc", "failed to read template: %s", paths->template_path);
    return 0;
  }
  if (!js_tpl)
    js_tpl = strdup("");
  if (!css_tpl)
    css_tpl = strdup("");

  char *docs_json =
      parse_docs_json(bundle, root, parsed_modules, parsed_symbols);
  if (!docs_json) {
    free(html_tpl);
    free(js_tpl);
    free(css_tpl);
    nyt_err("ny-doc", "failed to build docs data");
    return 0;
  }
  if (!generate_website_og_assets(
          paths->cache_og_svg_path, paths->cache_og_png_path, paths->logo_path,
          paths->favicon_path, paths->mono_font_path, paths->display_font_path,
          *parsed_modules, *parsed_symbols, source_files)) {
    free(html_tpl);
    free(js_tpl);
    free(css_tpl);
    free(docs_json);
    nyt_err("ny-doc", "failed generating website OG assets in %s",
            paths->cache_website_dir);
    return 0;
  }
  char *seo_head = render_site_head(site_url, root);
  if (!seo_head) {
    free(docs_json);
    free(html_tpl);
    free(js_tpl);
    free(css_tpl);
    nyt_err("ny-doc", "failed to collect documentation metadata");
    return 0;
  }
  char *html =
      replace_doc_template(html_tpl, docs_json, js_tpl, css_tpl, seo_head);
  free(html_tpl);
  free(js_tpl);
  free(css_tpl);
  free(seo_head);
  if (!html) {
    free(docs_json);
    nyt_err("ny-doc", "failed to render docs HTML");
    return 0;
  }

  if (ny_write_file(paths->cache_web_path, html, strlen(html)) != 0) {
    free(html);
    free(docs_json);
    nyt_err("ny-doc", "failed writing %s", paths->cache_web_path);
    return 0;
  }
  if (ny_write_file(paths->index_path, html, strlen(html)) != 0) {
    free(html);
    free(docs_json);
    nyt_err("ny-doc", "failed writing %s", paths->index_path);
    return 0;
  }
  free(html);
  bool seo_ok = write_seo_artifacts(out_dir, root, docs_json, *parsed_modules,
                                    *parsed_symbols, site_url);
  free(docs_json);
  if (!seo_ok) {
    nyt_err("ny-doc", "failed to write documentation SEO artifacts");
    return 0;
  }
  return 1;
}

static int web_copy_output_assets(const web_paths_t *paths) {
  if (ny_path_readable(paths->favicon_path) &&
      !copy_file_bytes(paths->favicon_path, paths->out_favicon_path)) {
    nyt_err("ny-doc", "failed writing %s", paths->out_favicon_path);
    return 0;
  }
  if (!ny_path_readable(paths->favicon_path))
    unlink(paths->out_favicon_path);
  if (ny_path_readable(paths->logo_path) &&
      !copy_file_bytes(paths->logo_path, paths->out_logo_path)) {
    nyt_err("ny-doc", "failed writing %s", paths->out_logo_path);
    return 0;
  }
  if (ny_path_readable(paths->logo_png_path) &&
      !copy_file_bytes(paths->logo_png_path, paths->out_logo_png_path)) {
    nyt_err("ny-doc", "failed writing %s", paths->out_logo_png_path);
    return 0;
  }
  if (!ny_path_readable(paths->logo_png_path))
    unlink(paths->out_logo_png_path);
  if (!copy_file_bytes(paths->cache_og_svg_path, paths->out_og_svg_path)) {
    nyt_err("ny-doc", "failed writing %s", paths->out_og_svg_path);
    return 0;
  }
  if (!copy_file_bytes(paths->cache_og_png_path, paths->out_og_png_path)) {
    nyt_err("ny-doc", "failed writing %s", paths->out_og_png_path);
    return 0;
  }
  if (!copy_regular_files_in_dir(paths->website_assets_dir,
                                 paths->out_website_assets_dir, "web.html", "rendering")) {
    nyt_err("ny-doc", "failed writing website assets: %s",
            paths->out_website_assets_dir);
    return 0;
  }
  if (!copy_regular_files_in_dir(paths->website_svg_dir,
                                 paths->out_website_svg_dir, NULL, NULL)) {
    nyt_err("ny-doc", "failed writing website SVG assets: %s",
            paths->out_website_svg_dir);
    return 0;
  }
  if (!copy_file_bytes(paths->cache_og_svg_path,
                       paths->out_assets_og_svg_path) ||
      !copy_file_bytes(paths->cache_og_png_path,
                       paths->out_assets_og_png_path)) {
    nyt_err("ny-doc", "failed writing generated website assets: %s",
            paths->out_website_assets_dir);
    return 0;
  }
  /*
   * Keep the established generated website URLs, but source both logo
   * formats from the same artwork used by the native boot screen.
   */
  const char *logos[] = {paths->logo_path, paths->logo_png_path};
  const char *names[] = {"logo.svg", "logo.png"};
  for (size_t i = 0; i < sizeof(logos) / sizeof(logos[0]); ++i) {
    char target[PATH_MAX];
    if (!join_path(target, sizeof(target), paths->out_website_assets_dir,
                   names[i]))
      return 0;
    if (ny_path_readable(logos[i])) {
      if (!copy_file_bytes(logos[i], target)) {
        nyt_err("ny-doc", "failed writing %s", target);
        return 0;
      }
    } else {
      unlink(target);
    }
  }
  const char *retired[] = {"boot-logo.png", "generate-boot-logo.py", "boot-lockup.svg"};
  for (size_t i = 0; i < sizeof(retired) / sizeof(retired[0]); ++i) {
    char stale[PATH_MAX];
    if (join_path(stale, sizeof(stale), paths->out_website_assets_dir,
                  retired[i]))
      unlink(stale);
  }
  return 1;
}
