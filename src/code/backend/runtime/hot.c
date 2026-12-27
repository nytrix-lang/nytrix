/*
 * Live reload: file watches, and code swaps between frames.
 *
 * File watches work in every build. __hot_watch(path) returns an id and
 * __hot_changed(id) reports, once, that the file was saved. Linux watches
 * the parent directories with inotify, so asking each frame costs one
 * non-blocking read; elsewhere the files are re-stated every 200 ms.
 *
 * Code swaps: a program calls __hot_poll() once a frame. The first call
 * arms the driver when this process can take new code:
 *   - a native JIT run: the compiler attached a backend (rt_hot_attach);
 *   - an AOT run started by `ny`: the launcher left NYTRIX_HOT_NY and
 *     NYTRIX_HOT_ARGV, and the runtime links new code itself against the
 *     executable's own symbol table (no compiler inside the program).
 * The driver watches the program's module files. When one is saved it runs
 * the compiler in a child process (`ny --run=native <args>` with
 * NYTRIX_HOT_EMIT, so it writes a native image and exits), and the program
 * keeps drawing frames. The next poll after the child finished links the
 * image: module state cells bind to the live ones, and every function entry
 * of the live program jumps to its new version. A new module variable
 * refuses the swap (its initialiser would never run).
 *
 * NYTRIX_HOT_OFF=1 disables swaps; NYTRIX_HOT_TRACE=1 prints each step.
 */
#include "base/common.h"
#include "code/backend/runtime/shared.h"
#include "code/backend/runtime/hot.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

int64_t rt_alloc_string(const char *s);

static int64_t rt_hot_now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000000ll + ts.tv_nsec;
}

/*
 * File watches
 */

typedef struct {
  char *path;
  int64_t mtime, size;
  bool dirty;      /* for __hot_changed */
  bool source;     /* may also be watched by __hot_changed */
  bool src_dirty;  /* for the swap driver */
  int dir;         /* index into g_rt_hot_dirs, -1 when stat-polled */
} rt_hot_file_t;

static rt_hot_file_t *g_rt_hot_files;
static size_t g_rt_hot_file_count, g_rt_hot_file_cap;
static int64_t g_rt_hot_file_scan;
static bool g_rt_hot_sources_dirty;
static size_t g_rt_hot_sources;

static void rt_hot_file_stat(const char *path, int64_t *mtime,
                             int64_t *size) {
  struct stat st;
  if (stat(path, &st) != 0) {
    *mtime = -1;
    *size = -1;
    return;
  }
  *mtime = (int64_t)st.st_mtim.tv_sec * 1000000000ll + st.st_mtim.tv_nsec;
  *size = (int64_t)st.st_size;
}

static void rt_hot_file_touched(rt_hot_file_t *f) {
  int64_t mtime, size;
  rt_hot_file_stat(f->path, &mtime, &size);
  /*
   * A file mid-save (missing or empty) waits for the next event or scan.
   */
  if (size <= 0 || (mtime == f->mtime && size == f->size))
    return;
  f->mtime = mtime;
  f->size = size;
  f->dirty = true;
  if (f->source)
    f->src_dirty = g_rt_hot_sources_dirty = true;
}

#if defined(__linux__)
#include <errno.h>
#include <fcntl.h>
#include <sys/inotify.h>
#include <unistd.h>

typedef struct {
  char *path;
  int wd;
} rt_hot_dir_t;

static int g_rt_hot_inotify = -2; /* -2 unopened, -1 unavailable */
static rt_hot_dir_t *g_rt_hot_dirs;
static size_t g_rt_hot_dir_count, g_rt_hot_dir_cap;

static int rt_hot_dir_for(const char *file) {
  if (g_rt_hot_inotify == -2) {
    g_rt_hot_inotify = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (g_rt_hot_inotify < 0)
      g_rt_hot_inotify = -1;
  }
  if (g_rt_hot_inotify < 0)
    return -1;
  const char *slash = strrchr(file, '/');
  if (!slash || slash == file)
    return -1;
  size_t len = (size_t)(slash - file);
  for (size_t i = 0; i < g_rt_hot_dir_count; ++i)
    if (strlen(g_rt_hot_dirs[i].path) == len &&
        strncmp(g_rt_hot_dirs[i].path, file, len) == 0)
      return g_rt_hot_dirs[i].wd < 0 ? -1 : (int)i;
  if (g_rt_hot_dir_count == g_rt_hot_dir_cap) {
    size_t cap = g_rt_hot_dir_cap ? g_rt_hot_dir_cap * 2 : 32;
    rt_hot_dir_t *grown = realloc(g_rt_hot_dirs, cap * sizeof(*grown));
    if (!grown)
      return -1;
    g_rt_hot_dirs = grown;
    g_rt_hot_dir_cap = cap;
  }
  char *dir = strndup(file, len);
  if (!dir)
    return -1;
  /*
   * Editors save by writing in place (close_write) or by renaming a
   * finished temporary over the file (moved_to).
   */
  int wd = inotify_add_watch(g_rt_hot_inotify, dir,
                             IN_CLOSE_WRITE | IN_MOVED_TO | IN_CREATE |
                                 IN_MOVE_SELF | IN_DELETE_SELF);
  if (wd < 0) {
    free(dir);
    return -1;
  }
  g_rt_hot_dirs[g_rt_hot_dir_count] = (rt_hot_dir_t){dir, wd};
  return (int)g_rt_hot_dir_count++;
}

static void rt_hot_files_pump(void) {
  if (g_rt_hot_inotify < 0)
    return;
  _Alignas(struct inotify_event) char buf[16384];
  for (;;) {
    ssize_t n = read(g_rt_hot_inotify, buf, sizeof(buf));
    if (n <= 0)
      return;
    for (ssize_t off = 0; off < n;) {
      const struct inotify_event *ev = (const struct inotify_event *)(buf + off);
      off += (ssize_t)sizeof(*ev) + ev->len;
      if (ev->mask & IN_Q_OVERFLOW) {
        for (size_t i = 0; i < g_rt_hot_file_count; ++i)
          rt_hot_file_touched(&g_rt_hot_files[i]);
        continue;
      }
      size_t dir = SIZE_MAX;
      for (size_t i = 0; i < g_rt_hot_dir_count; ++i)
        if (g_rt_hot_dirs[i].wd == ev->wd) {
          dir = i;
          break;
        }
      if (dir == SIZE_MAX)
        continue;
      if (ev->mask & (IN_IGNORED | IN_MOVE_SELF | IN_DELETE_SELF)) {
        /*
         * A replaced directory invalidates the descriptor. Keep following
         * its original paths via the periodic fallback scan.
         */
        g_rt_hot_dirs[dir].wd = -1;
        for (size_t i = 0; i < g_rt_hot_file_count; ++i)
          if (g_rt_hot_files[i].dir == (int)dir)
            g_rt_hot_files[i].dir = -1;
        continue;
      }
      if (!ev->len)
        continue;
      size_t dlen = strlen(g_rt_hot_dirs[dir].path);
      for (size_t i = 0; i < g_rt_hot_file_count; ++i) {
        rt_hot_file_t *f = &g_rt_hot_files[i];
        if (f->dir == (int)dir && strcmp(f->path + dlen + 1, ev->name) == 0)
          rt_hot_file_touched(f);
      }
    }
  }
}
#else
static int rt_hot_dir_for(const char *file) {
  (void)file;
  return -1;
}
static void rt_hot_files_pump(void) {}
#endif

static int64_t rt_hot_file_add(const char *path) {
  for (size_t i = 0; i < g_rt_hot_file_count; ++i)
    if (strcmp(g_rt_hot_files[i].path, path) == 0)
      return (int64_t)i;
  if (g_rt_hot_file_count == g_rt_hot_file_cap) {
    size_t cap = g_rt_hot_file_cap ? g_rt_hot_file_cap * 2 : 64;
    rt_hot_file_t *grown = realloc(g_rt_hot_files, cap * sizeof(*grown));
    if (!grown)
      return -1;
    g_rt_hot_files = grown;
    g_rt_hot_file_cap = cap;
  }
  rt_hot_file_t *f = &g_rt_hot_files[g_rt_hot_file_count];
  f->path = strdup(path);
  if (!f->path)
    return -1;
  rt_hot_file_stat(path, &f->mtime, &f->size);
  f->dirty = false;
  f->source = false;
  f->src_dirty = false;
  f->dir = rt_hot_dir_for(f->path);
  return (int64_t)g_rt_hot_file_count++;
}

/*
 * Bring every watch up to date: inotify events, or a stat sweep of the
 * files no directory watch covers at most every 200 ms.
 */
static void rt_hot_files_update(void) {
  rt_hot_files_pump();
  int64_t now = rt_hot_now_ns();
  if (now - g_rt_hot_file_scan < 200000000ll)
    return;
  g_rt_hot_file_scan = now;
  for (size_t i = 0; i < g_rt_hot_file_count; ++i)
    if (g_rt_hot_files[i].dir < 0)
      rt_hot_file_touched(&g_rt_hot_files[i]);
}

int64_t rt_hot_watch(int64_t path_value) {
  const char *path = rt_os_path_text(path_value);
  if (!path || !*path)
    return rt_tag_v(-1);
  char full[4096];
  const char *use = realpath(path, full) ? full : path;
  return rt_tag_v(rt_hot_file_add(use));
}

int64_t rt_hot_changed(int64_t id_value) {
  int64_t id = rt_untag_v(id_value);
  if (id < 0 || (size_t)id >= g_rt_hot_file_count)
    return rt_tag_v(0);
  rt_hot_files_update();
  bool dirty = g_rt_hot_files[id].dirty;
  g_rt_hot_files[id].dirty = false;
  return rt_tag_v(dirty ? 1 : 0);
}

/*
 * Swap driver
 */

#if defined(__linux__) && defined(__x86_64__)
#include <elf.h>
#include <dlfcn.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <sys/auxv.h>
#include <sys/mman.h>
#include <sys/wait.h>

extern char **environ;

static struct {
  int state; /* 0 untried, 1 armed, -1 off */
  rt_hot_backend_t backend;
  char root[4096];
  char base[4096];
  char **argv; /* the compiler command for a rebuild */
  int64_t dirty_since;
  bool requested;
  pid_t child;
  int64_t build_start;
  unsigned builds;
  char out[4200];
  char status[640];
  char modules[8192]; /* changed modules of the pending build */
  bool whole;         /* a change outside any module: build it all */
} g_hot;

static void rt_hot_add_source(const char *path) {
  int64_t id = rt_hot_file_add(path);
  if (id >= 0 && !g_rt_hot_files[id].source) {
    g_rt_hot_files[id].source = true;
    ++g_rt_hot_sources;
  }
}

static bool rt_hot_trace(void) {
  static int trace = -1;
  if (trace < 0) {
    const char *v = getenv("NYTRIX_HOT_TRACE");
    trace = v && *v && strcmp(v, "0") != 0;
  }
  return trace == 1;
}

static void rt_hot_say(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
#include <stdarg.h>
static void rt_hot_say(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(g_hot.status, sizeof(g_hot.status), fmt, ap);
  va_end(ap);
  if (rt_hot_trace())
    fprintf(stderr, "[hot] %s\n", g_hot.status);
}

/*
 * `ny_fn_core.os.render.mod.draw` (or `core.os...`) lives in
 * core/os/render/mod.ny, or core/os/render/mod/mod.ny for a package.
 */
static void rt_hot_watch_module(const char *symbol, void *ud) {
  (void)ud;
  const char *name = strncmp(symbol, "ny_fn_", 6) == 0 ? symbol + 6 : symbol;
  if (strncmp(name, "rt_", 3) == 0 || strncmp(name, "nyg.", 4) == 0 ||
      !strchr(name, '.'))
    return;
  const char *dot = strrchr(name, '.');
  if (!dot || dot == name || (size_t)(dot - name) > 400)
    return;
  static char last[512];
  size_t len = (size_t)(dot - name);
  if (strlen(last) == len && strncmp(last, name, len) == 0)
    return;
  memcpy(last, name, len);
  last[len] = '\0';
  /*
   * Symbols of one module are not contiguous in the symbol table: resolve
   * each module once (the path probes are syscalls, ~42k symbols).
   */
  static char *seen[16384];
  uint64_t h = 1469598103934665603ull;
  for (size_t i = 0; i < len; ++i)
    h = (h ^ (unsigned char)last[i]) * 1099511628211ull;
  size_t slot = (size_t)h & 16383u;
  for (size_t probe = 0; probe < 16384u; ++probe, slot = (slot + 1) & 16383u) {
    if (!seen[slot]) {
      seen[slot] = strdup(last);
      break;
    }
    if (strcmp(seen[slot], last) == 0)
      return;
  }
  char rel[512];
  for (size_t i = 0; i <= len; ++i)
    rel[i] = last[i] == '.' ? '/' : last[i];
  char path[4600];
  snprintf(path, sizeof(path), "%s/%s.ny", g_hot.root, rel);
  if (access(path, R_OK) != 0) {
    snprintf(path, sizeof(path), "%s/%s/mod.ny", g_hot.root, rel);
    if (access(path, R_OK) != 0) {
      char cwd[4096];
      if (!getcwd(cwd, sizeof(cwd)))
        return;
      snprintf(path, sizeof(path), "%s/%s.ny", cwd, rel);
      if (access(path, R_OK) != 0) {
        snprintf(path, sizeof(path), "%s/%s/mod.ny", cwd, rel);
        if (access(path, R_OK) != 0)
          return;
      }
    }
  }
  rt_hot_add_source(path);
}

static char *rt_hot_read_cmdline(size_t *len) {
  FILE *f = fopen("/proc/self/cmdline", "rb");
  if (!f)
    return NULL;
  char *buf = malloc(65536);
  size_t n = buf ? fread(buf, 1, 65535, f) : 0;
  fclose(f);
  if (!buf)
    return NULL;
  buf[n] = '\0';
  *len = n;
  return buf;
}

/*
 * The program's own .ny arguments are sources too.
 */
static void rt_hot_watch_args(void) {
  size_t n = 0;
  char *buf = rt_hot_read_cmdline(&n);
  for (size_t i = 0; buf && i < n; i += strlen(buf + i) + 1) {
    size_t l = strlen(buf + i);
    char full[4096];
    if (l > 3 && strcmp(buf + i + l - 3, ".ny") == 0 && realpath(buf + i, full))
      rt_hot_add_source(full);
  }
  free(buf);
}

/*
 * The rebuild command. A JIT run is the compiler: rerun this process's own
 * command. An AOT run uses what the launcher left in the environment.
 */
static bool rt_hot_build_argv(bool jit) {
  size_t cap = 256, argc = 0;
  char **argv = calloc(cap + 2, sizeof(char *));
  if (!argv)
    return false;
  if (jit) {
    size_t n = 0;
    char *buf = rt_hot_read_cmdline(&n);
    if (!buf) {
      free(argv);
      return false;
    }
    argv[argc++] = (char *)"/proc/self/exe";
    for (size_t i = strlen(buf) + 1; i < n && argc < cap; i += strlen(buf + i) + 1)
      argv[argc++] = buf + i;
  } else {
    const char *ny = getenv("NYTRIX_HOT_NY");
    const char *args = getenv("NYTRIX_HOT_ARGV");
    if (!ny || !*ny || !args || !*args) {
      free(argv);
      return false;
    }
    char *copy = strdup(args);
    if (!copy) {
      free(argv);
      return false;
    }
    argv[argc++] = strdup(ny);
    /*
     * The image comes from the native backend: the same code an AOT build
     * links, loadable without a linker.
     */
    argv[argc++] = (char *)"--run=native";
    char *save = NULL;
    bool first = true;
    for (char *tok = strtok_r(copy, "\x1f", &save); tok && argc < cap;
         tok = strtok_r(NULL, "\x1f", &save)) {
      if (first) { /* the launcher's argv[0] */
        first = false;
        continue;
      }
      if (strncmp(tok, "--run=", 6) == 0)
        continue;
      argv[argc++] = tok;
    }
  }
  argv[argc] = NULL;
  g_hot.argv = argv;
  return true;
}

/*
 * Module name of a watched source file, or NULL (the program file).
 */
static bool rt_hot_module_of_root(const char *root, const char *path,
                                  char *out, size_t out_len) {
  if (!root || !*root)
    return false;
  size_t rl = strlen(root);
  if (strncmp(path, root, rl) != 0 || path[rl] != '/')
    return false;
  const char *rel = path + rl + 1;
  size_t l = strlen(rel);
  if (l < 4 || strcmp(rel + l - 3, ".ny") != 0 || l - 3 >= out_len)
    return false;
  l -= 3;
  if (l > 4 && strncmp(rel + l - 4, "/mod", 4) == 0)
    l -= 4;
  for (size_t i = 0; i < l; ++i)
    out[i] = rel[i] == '/' ? '.' : rel[i];
  out[l] = '\0';
  return true;
}

static bool rt_hot_module_of(const char *path, char *out, size_t out_len) {
  if (rt_hot_module_of_root(g_hot.root, path, out, out_len))
    return true;
  char cwd[4096];
  if (getcwd(cwd, sizeof(cwd)) &&
      rt_hot_module_of_root(cwd, path, out, out_len))
    return true;
  return false;
}

static bool rt_hot_spawn(void) {
  snprintf(g_hot.out, sizeof(g_hot.out), "%s.hot.%ld.%u", g_hot.base,
           (long)getpid(), ++g_hot.builds);
  char object[4300];
  snprintf(object, sizeof(object), "%s.obj", g_hot.out);
  remove(object);
  size_t envc = 0;
  while (environ[envc])
    ++envc;
  char **envp = calloc(envc + 3, sizeof(char *));
  if (!envp)
    return false;
  static char emit[4300], only[8300];
  snprintf(emit, sizeof(emit), "NYTRIX_HOT_EMIT=%s", g_hot.out);
  snprintf(only, sizeof(only), "NYTRIX_HOT_ONLY=%s", g_hot.modules);
  /*
   * The launcher wrote its option settings (GC off, heap policy, fast
   * paths) into the environment this program inherited; the compiler must
   * not inherit them back. Keep only the NYTRIX_* names the user set.
   */
  const char *user = getenv("NYTRIX_HOT_USER_ENV");
  size_t k = 0;
  for (size_t i = 0; i < envc; ++i) {
    char *e = environ[i];
    if (strncmp(e, "NYTRIX_HOT_EMIT=", 16) == 0 ||
        strncmp(e, "NYTRIX_HOT_ONLY=", 16) == 0)
      continue;
    if (user && strncmp(e, "NYTRIX_", 7) == 0 && strncmp(e, "NYTRIX_HOT_", 11) != 0) {
      const char *eq = strchr(e, '=');
      size_t n = eq ? (size_t)(eq - e) : strlen(e);
      bool kept = false;
      for (const char *u = user; *u;) {
        const char *c = strchr(u, ',');
        size_t m = c ? (size_t)(c - u) : strlen(u);
        if (m == n && strncmp(u, e, n) == 0) {
          kept = true;
          break;
        }
        u += m + (c ? 1 : 0);
      }
      if (!kept)
        continue;
    }
    envp[k++] = e;
  }
  envp[k++] = emit;
  /*
   * Which modules changed: a compiler that can build part of a program
   * emits just what they affect; one that cannot ignores it.
   */
  if (g_hot.modules[0] && !g_hot.whole)
    envp[k++] = only;
  envp[k] = NULL;
  /*
   * The child is a compiler with its own threads and collector: it must not
   * inherit this program's blocked or ignored signals (the runtime parks
   * and suspends threads with signals; a blocked one corrupts its GC).
   */
  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  sigset_t none, all;
  sigemptyset(&none);
  sigfillset(&all);
  posix_spawnattr_setsigmask(&attr, &none);
  posix_spawnattr_setsigdefault(&attr, &all);
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
  if (rt_hot_trace()) {
    char path[4300];
    snprintf(path, sizeof(path), "%s.spawn", g_hot.base);
    FILE *f = fopen(path, "w");
    if (f) {
      for (char **a = g_hot.argv; *a; ++a)
        fprintf(f, "ARG %s\n", *a);
      for (char **e = envp; *e; ++e)
        fprintf(f, "ENV %s\n", *e);
      fclose(f);
    }
  }
  /*
   * Nor this program's descriptors: GPU, display socket, file watches.
   */
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
#if defined(__GLIBC__) && (__GLIBC__ > 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ >= 34))
  posix_spawn_file_actions_addclosefrom_np(&fa, 3);
#endif
  pid_t pid = 0;
  int rc = posix_spawn(&pid, g_hot.argv[0], &fa, &attr, g_hot.argv, envp);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&attr);
  free(envp);
  if (rc != 0)
    return false;
  g_hot.child = pid;
  g_hot.build_start = rt_hot_now_ns();
  rt_hot_say("building %s", g_hot.modules[0] && !g_hot.whole ? g_hot.modules : "program");
  return true;
}

/*
 * AOT: link a native image against this executable
 */

typedef struct {
  const char *name;
  uintptr_t addr;
  uint64_t size;
  bool func;
  uintptr_t *entries; /* earlier versions to redirect (exe first) */
  uint32_t entry_count, entry_cap;
} rt_hot_sym_t;

static rt_hot_sym_t *g_syms;
static size_t g_sym_cap, g_sym_count;
static char g_hot_seeded_deps[4300];

static void rt_hot_cleanup_deps(void) {
  if (g_hot_seeded_deps[0]) {
    remove(g_hot_seeded_deps);
    g_hot_seeded_deps[0] = '\0';
  }
}

static void rt_hot_seed_hotdeps(void) {
  char exe[4096];
  ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 9);
  if (n <= 0)
    return;
  exe[n] = '\0';
  char src[4300], dst[4300];
  snprintf(src, sizeof(src), "%s.hotdeps", exe);
  snprintf(dst, sizeof(dst), "%s.hotdeps", g_hot.base);
  int in_fd = open(src, O_RDONLY | O_CLOEXEC);
  if (in_fd < 0)
    return;
  int out_fd = open(dst, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  if (out_fd < 0) {
    close(in_fd);
    return;
  }
  char buf[8192];
  ssize_t r;
  bool ok = true;
  while ((r = read(in_fd, buf, sizeof(buf))) > 0) {
    ssize_t off = 0;
    while (off < r) {
      ssize_t w = write(out_fd, buf + off, (size_t)(r - off));
      if (w <= 0) {
        ok = false;
        break;
      }
      off += w;
    }
    if (!ok)
      break;
  }
  if (r < 0)
    ok = false;
  close(in_fd);
  if (close(out_fd) != 0)
    ok = false;
  if (ok) {
    snprintf(g_hot_seeded_deps, sizeof(g_hot_seeded_deps), "%s", dst);
    atexit(rt_hot_cleanup_deps);
  } else {
    remove(dst);
  }
}

static bool rt_hot_modules_has(const char *list, const char *mod) {
  if (!list || !*list || !mod || !*mod)
    return false;
  size_t ml = strlen(mod);
  for (const char *p = list; *p;) {
    const char *comma = strchr(p, ',');
    size_t n = comma ? (size_t)(comma - p) : strlen(p);
    if (n == ml && strncmp(p, mod, ml) == 0)
      return true;
    p = comma ? comma + 1 : p + n;
  }
  return false;
}

static uint64_t rt_hot_hash(const char *s) {
  uint64_t h = 1469598103934665603ull;
  for (; *s; ++s)
    h = (h ^ (unsigned char)*s) * 1099511628211ull;
  return h;
}

static rt_hot_sym_t *rt_hot_sym(const char *name, bool create) {
  if (!g_sym_cap)
    return NULL;
  for (size_t k = rt_hot_hash(name) & (g_sym_cap - 1);;
       k = (k + 1) & (g_sym_cap - 1)) {
    if (!g_syms[k].name) {
      if (!create)
        return NULL;
      g_syms[k].name = name;
      return &g_syms[k];
    }
    if (strcmp(g_syms[k].name, name) == 0)
      return &g_syms[k];
  }
}

static bool rt_hot_sym_entry(rt_hot_sym_t *s, uintptr_t at) {
  if (s->entry_count == s->entry_cap) {
    uint32_t cap = s->entry_cap ? s->entry_cap * 2 : 2;
    uintptr_t *grown = realloc(s->entries, cap * sizeof(*grown));
    if (!grown)
      return false;
    s->entries = grown;
    s->entry_cap = cap;
  }
  s->entries[s->entry_count++] = at;
  return true;
}

/*
 * Read this executable's .symtab (kept mapped: names point into it).
 */
static bool rt_hot_exe_symbols(void) {
  int fd = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return false;
  struct stat st;
  if (fstat(fd, &st) != 0 || (size_t)st.st_size < sizeof(Elf64_Ehdr)) {
    close(fd);
    return false;
  }
  const unsigned char *map =
      mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
  close(fd);
  if (map == MAP_FAILED)
    return false;
  const Elf64_Ehdr *eh = (const Elf64_Ehdr *)map;
  if (memcmp(eh->e_ident, ELFMAG, SELFMAG) != 0 || !eh->e_shoff ||
      eh->e_shoff + (size_t)eh->e_shnum * sizeof(Elf64_Shdr) > (size_t)st.st_size)
    return false;
  /*
   * A position-independent executable is loaded at a bias.
   */
  uintptr_t bias = 0;
  if (eh->e_type == ET_DYN) {
    const Elf64_Phdr *ph = (const Elf64_Phdr *)(map + eh->e_phoff);
    uintptr_t phdr_rt = (uintptr_t)getauxval(AT_PHDR);
    for (int i = 0; i < eh->e_phnum; ++i)
      if (ph[i].p_type == PT_PHDR)
        bias = phdr_rt - ph[i].p_vaddr;
    if (!bias)
      bias = phdr_rt - eh->e_phoff;
  }
  const Elf64_Shdr *sh = (const Elf64_Shdr *)(map + eh->e_shoff);
  for (int i = 0; i < eh->e_shnum; ++i) {
    if (sh[i].sh_type != SHT_SYMTAB || sh[i].sh_link >= eh->e_shnum)
      continue;
    const Elf64_Sym *syms = (const Elf64_Sym *)(map + sh[i].sh_offset);
    size_t count = sh[i].sh_size / sizeof(Elf64_Sym);
    const char *strs = (const char *)(map + sh[sh[i].sh_link].sh_offset);
    g_sym_cap = 1024;
    while (g_sym_cap < count * 2 + 4096)
      g_sym_cap <<= 1;
    g_syms = calloc(g_sym_cap, sizeof(*g_syms));
    if (!g_syms)
      return false;
    for (size_t k = 0; k < count; ++k) {
      unsigned type = ELF64_ST_TYPE(syms[k].st_info);
      if (syms[k].st_shndx == SHN_UNDEF || !syms[k].st_name ||
          (type != STT_FUNC && type != STT_OBJECT))
        continue;
      const char *name = strs + syms[k].st_name;
      rt_hot_sym_t *s = rt_hot_sym(name, true);
      if (s->addr)
        continue; /* first definition wins (locals share names) */
      ++g_sym_count;
      s->addr = bias + syms[k].st_value;
      s->size = syms[k].st_size;
      s->func = type == STT_FUNC;
      if (s->func && s->size >= 5 && !rt_hot_sym_entry(s, s->addr))
        return false;
    }
    return true;
  }
  return false;
}

static void rt_hot_exe_each_function(void (*fn)(const char *, void *),
                                     void *ud) {
  for (size_t k = 0; k < g_sym_cap; ++k)
    if (g_syms[k].name && g_syms[k].func &&
        strncmp(g_syms[k].name, "ny_fn_", 6) == 0)
      fn(g_syms[k].name, ud);
}

static bool rt_hot_is_state(const char *name, uint64_t size) {
  return size == 8 && name[0] != '.' && strncmp(name, "ny_str_", 7) != 0;
}

static bool rt_hot_rel32(uintptr_t target, uintptr_t after, int32_t *out) {
  intptr_t d = (intptr_t)target - (intptr_t)after;
  if (d < INT32_MIN || d > INT32_MAX)
    return false;
  *out = (int32_t)d;
  return true;
}

static void *rt_hot_alloc_near(uintptr_t anchor, size_t size) {
  size = (size + 4095) & ~(size_t)4095;
  const uintptr_t step = (uintptr_t)64 << 20;
  for (uintptr_t d = step; d < ((uintptr_t)1 << 31) - size - step; d += step) {
    uintptr_t hints[2] = {anchor + d, anchor > d ? anchor - d : 0};
    for (int h = 0; h < 2; ++h) {
      if (!hints[h])
        continue;
      void *p = mmap((void *)(hints[h] & ~(uintptr_t)4095), size,
                     PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
      if (p != MAP_FAILED)
        return p;
    }
  }
  return NULL;
}

/*
 * Redirect `from` to `to` with a 5-byte jmp. The 8 aligned bytes holding
 * it are stored at once when they lie in one word, so a thread entering the
 * function sees the old or the new entry, never half of each.
 */
static bool rt_hot_jump(uintptr_t from, uintptr_t to) {
  int32_t disp;
  if (!rt_hot_rel32(to, from + 5, &disp))
    return false;
  uintptr_t page = from & ~(uintptr_t)4095;
  size_t span = (from + 8 - page) > 4096 ? 8192 : 4096;
  if (mprotect((void *)page, span, PROT_READ | PROT_WRITE | PROT_EXEC) != 0)
    return false;
  unsigned char jmp[5] = {0xe9};
  memcpy(jmp + 1, &disp, 4);
  uintptr_t word = from & ~(uintptr_t)7;
  if (from + 5 <= word + 8) {
    uint64_t v;
    memcpy(&v, (void *)word, 8);
    memcpy((unsigned char *)&v + (from - word), jmp, 5);
    __atomic_store_n((uint64_t *)word, v, __ATOMIC_SEQ_CST);
  } else {
    memcpy((void *)from, jmp, 5);
  }
  __builtin___clear_cache((char *)from, (char *)from + 5);
  /*
   * Executable pages of this program are never writable otherwise.
   */
  mprotect((void *)page, span, PROT_READ | PROT_EXEC);
  return true;
}

typedef struct {
  uint64_t magic, code_len, def_count, reloc_count, strtab_len, flags,
      diag_meta_hash, diag_len, checksum;
} rt_hot_img_header_t;
typedef struct {
  uint32_t name_off, is_data;
  uint64_t off, size;
} rt_hot_img_def_t;
typedef struct {
  uint32_t sym_off, type;
  uint64_t disp_off;
} rt_hot_img_reloc_t;

#define RT_HOT_IMG_MAGIC 0x4e594a49544f4234ull
#define RT_HOT_RELOC_PC32 1u
#define RT_HOT_RELOC_PLT32 2u

static bool rt_hot_aot_swap(const char *image, size_t *patched, char *err,
                            size_t err_len) {
  char path[4300];
  snprintf(path, sizeof(path), "%s.obj", image);
  FILE *f = fopen(path, "rb");
  if (!f) {
    snprintf(err, err_len, "no image at %s", path);
    return false;
  }
  fseek(f, 0, SEEK_END);
  long fsize = ftell(f);
  fseek(f, 0, SEEK_SET);
  unsigned char *file = fsize > 0 ? malloc((size_t)fsize) : NULL;
  bool read_ok = file && fread(file, 1, (size_t)fsize, f) == (size_t)fsize;
  fclose(f);
  rt_hot_img_header_t h;
  if (!read_ok || (size_t)fsize < sizeof(h)) {
    free(file);
    snprintf(err, err_len, "unreadable image");
    return false;
  }
  memcpy(&h, file, sizeof(h));
  size_t need = sizeof(h) + h.code_len + h.def_count * sizeof(rt_hot_img_def_t) +
                h.reloc_count * sizeof(rt_hot_img_reloc_t) + h.strtab_len;
  if (h.magic != RT_HOT_IMG_MAGIC || need > (size_t)fsize) {
    free(file);
    snprintf(err, err_len, "not a native image");
    return false;
  }
  const unsigned char *code = file + sizeof(h);
  const rt_hot_img_def_t *defs = (const void *)(code + h.code_len);
  const rt_hot_img_reloc_t *relocs = (const void *)(defs + h.def_count);
  const char *strs = (const char *)(relocs + h.reloc_count);

  size_t data_start = h.code_len, data_end = h.code_len;
  bool have_data = false;
  for (size_t i = 0; i < h.def_count; ++i) {
    if (defs[i].name_off >= h.strtab_len ||
        defs[i].off + defs[i].size > h.code_len)
      goto bad;
    if (!defs[i].is_data)
      continue;
    if (!have_data || defs[i].off < data_start)
      data_start = defs[i].off;
    if (!have_data || defs[i].off + defs[i].size > data_end)
      data_end = defs[i].off + defs[i].size;
    have_data = true;
  }
  /*
   * A new module variable has no live cell and no initialiser run.
   */
  for (size_t i = 0; i < h.def_count; ++i) {
    const char *name = strs + defs[i].name_off;
    if (defs[i].is_data && rt_hot_is_state(name, defs[i].size)) {
      rt_hot_sym_t *s = rt_hot_sym(name, false);
      if (!s || !s->addr || s->func) {
        snprintf(err, err_len, "new module variable %s: restart to add it",
                 name);
        free(file);
        return false;
      }
    }
  }
  size_t text_len = have_data ? data_start : h.code_len;
  size_t text_cap = (text_len + 15) & ~(size_t)15;
  size_t stubs_len = (size_t)h.reloc_count * 16;
  size_t code_size = (text_cap + stubs_len + 4095) & ~(size_t)4095;
  size_t data_len = have_data ? ((data_end - data_start + 15) & ~(size_t)15) : 0;
  rt_hot_sym_t *anchor = rt_hot_sym("rt_hot_poll", false);
  unsigned char *mem = rt_hot_alloc_near(
      anchor ? anchor->addr : (uintptr_t)&rt_hot_aot_swap, code_size + data_len);
  if (!mem) {
    snprintf(err, err_len, "no address space near the program");
    free(file);
    return false;
  }
  memset(mem, 0x90, code_size);
  memcpy(mem, code, text_len);
  unsigned char *data = mem + code_size;
  if (data_len) {
    memset(data, 0, data_len);
    memcpy(data, code + data_start, data_end - data_start);
    rt_map_oracle_add((uintptr_t)data, data_len);
  }
  size_t stub_used = 0;
  for (size_t i = 0; i < h.reloc_count; ++i) {
    const rt_hot_img_reloc_t *r = &relocs[i];
    if (r->sym_off >= h.strtab_len || r->disp_off + 4 > text_len ||
        (r->type != RT_HOT_RELOC_PC32 && r->type != RT_HOT_RELOC_PLT32))
      goto bad_mapped;
    const char *name = strs + r->sym_off;
    bool call = r->type == RT_HOT_RELOC_PLT32;
    uintptr_t target = 0;
    /*
     * Defined in the image (linear: images are small or built once).
     */
    long def = -1;
    for (size_t k = 0; k < h.def_count; ++k)
      if (strcmp(strs + defs[k].name_off, name) == 0) {
        def = (long)k;
        break;
      }
    if (def >= 0 && defs[def].is_data && !call) {
      rt_hot_sym_t *live = rt_hot_is_state(name, defs[def].size)
                               ? rt_hot_sym(name, false)
                               : NULL;
      target = live && live->addr ? live->addr
                                  : (uintptr_t)(data + (defs[def].off - data_start));
    } else if (def >= 0 && !defs[def].is_data) {
      target = (uintptr_t)(mem + defs[def].off);
    } else {
      rt_hot_sym_t *s = rt_hot_sym(name, false);
      if (s && s->addr && (!call || s->func))
        target = s->addr;
      if (!target)
        target = (uintptr_t)dlsym(RTLD_DEFAULT, name);
    }
    if (!target) {
      snprintf(err, err_len, "unresolved symbol %s", name);
      goto fail_mapped;
    }
    unsigned char *at = mem + r->disp_off;
    int32_t disp;
    if (!rt_hot_rel32(target, (uintptr_t)at + 4, &disp)) {
      if (!call || stub_used + 16 > stubs_len) {
        snprintf(err, err_len, "%s out of reach", name);
        goto fail_mapped;
      }
      unsigned char *stub = mem + text_cap + stub_used;
      stub_used += 16;
      stub[0] = 0x48;
      stub[1] = 0xb8;
      memcpy(stub + 2, &target, 8);
      stub[10] = 0xff;
      stub[11] = 0xe0;
      if (!rt_hot_rel32((uintptr_t)stub, (uintptr_t)at + 4, &disp)) {
        snprintf(err, err_len, "%s stub out of reach", name);
        goto fail_mapped;
      }
    }
    memcpy(at, &disp, 4);
  }
  if (mprotect(mem, code_size, PROT_READ | PROT_EXEC) != 0) {
    snprintf(err, err_len, "could not seal the image");
    goto fail_mapped;
  }
  /*
   * Point every earlier version of each function at the new one.
   */
  size_t count = 0;
  for (size_t i = 0; i < h.def_count; ++i) {
    if (defs[i].is_data)
      continue;
    const char *name = strs + defs[i].name_off;
    if (strcmp(name, "main") == 0 || strcmp(name, "rt_main") == 0)
      continue;
    uintptr_t now = (uintptr_t)(mem + defs[i].off);
    rt_hot_sym_t *s = rt_hot_sym(name, false);
    if (!s) {
      /*
       * New function added in this swap: record it so later swaps can both
       * resolve calls to it and re-patch its entry.
       */
      if (g_sym_count + 1 < g_sym_cap) {
        char *owned = strdup(name);
        if (owned) {
          s = rt_hot_sym(owned, true);
          if (s && !s->addr) {
            ++g_sym_count;
            s->addr = now;
            s->size = defs[i].size;
            s->func = true;
            if (defs[i].size >= 5)
              (void)rt_hot_sym_entry(s, now);
          } else {
            free(owned);
          }
        }
      }
      continue;
    }
    if (!s->func)
      continue;
    for (uint32_t k = 0; k < s->entry_count; ++k)
      count += rt_hot_jump(s->entries[k], now) ? 1u : 0u;
    s->addr = now;
    if (defs[i].size >= 5) {
      if (!s->name) {
        char *owned = strdup(name);
        if (owned)
          s->name = owned;
      }
      (void)rt_hot_sym_entry(s, now);
    }
  }
  *patched = count;
  free(file);
  return true;

bad_mapped:
  snprintf(err, err_len, "malformed image");
fail_mapped:
  munmap(mem, code_size + data_len);
  free(file);
  return false;
bad:
  snprintf(err, err_len, "malformed image");
  free(file);
  return false;
}

/*
 * the driver
 */

static void rt_hot_arm(void) {
  int64_t arm_t0 = rt_hot_now_ns();
  g_hot.state = -1;
  const char *off = getenv("NYTRIX_HOT_OFF");
  if ((off && *off && strcmp(off, "0") != 0) || getenv("NYTRIX_HOT_EMIT"))
    return;
  bool jit = g_hot.backend.swap != NULL;
  if (!jit) {
    const char *root = getenv("NYTRIX_HOT_ROOT");
    if (!root || !*root || !getenv("NYTRIX_HOT_NY") || !rt_hot_exe_symbols())
      return;
    if (rt_hot_trace())
      fprintf(stderr, "[hot] symbols read in %.1f ms\n",
              (double)(rt_hot_now_ns() - arm_t0) / 1e6);
    snprintf(g_hot.root, sizeof(g_hot.root), "%s", root);
    snprintf(g_hot.base, sizeof(g_hot.base), "/tmp/ny_hot_%ld", (long)getpid());
    rt_hot_seed_hotdeps();
    g_hot.backend.swap = rt_hot_aot_swap;
    g_hot.backend.each_function = rt_hot_exe_each_function;
  }
  if (!rt_hot_build_argv(jit))
    return;
  rt_hot_watch_args();
  if (g_hot.root[0] && g_hot.backend.each_function)
    g_hot.backend.each_function(rt_hot_watch_module, NULL);
  if (!g_rt_hot_sources)
    return;
  g_hot.state = 1;
  rt_hot_say("watching %zu files (%s, armed in %.1f ms)", g_rt_hot_sources,
             jit ? "jit" : "aot", (double)(rt_hot_now_ns() - arm_t0) / 1e6);
}

void rt_hot_attach(const rt_hot_backend_t *b) {
  if (!b || !b->swap)
    return;
  g_hot.backend = *b;
  snprintf(g_hot.root, sizeof(g_hot.root), "%s", b->root ? b->root : "");
  snprintf(g_hot.base, sizeof(g_hot.base), "%s", b->base ? b->base : "/tmp/ny_hot");
  g_hot.state = 0;
}

static int64_t rt_hot_finish(int wstatus) {
  double secs = (double)(rt_hot_now_ns() - g_hot.build_start) / 1e9;
  g_hot.child = 0;
  if (!WIFEXITED(wstatus) || WEXITSTATUS(wstatus) != 0) {
    char why[48];
    if (WIFSIGNALED(wstatus))
      snprintf(why, sizeof(why), "signal %d", WTERMSIG(wstatus));
    else
      snprintf(why, sizeof(why), "exit %d", WIFEXITED(wstatus) ? WEXITSTATUS(wstatus) : -1);
    rt_hot_say("build failed (%.1f s, %s): fix and save again; the program keeps running",
               secs, why);
    return -1;
  }
  int64_t t0 = rt_hot_now_ns();
  size_t patched = 0;
  char err[512] = {0};
  bool ok = g_hot.backend.swap(g_hot.out, &patched, err, sizeof(err));
  char object[4300];
  snprintf(object, sizeof(object), "%s.obj", g_hot.out);
  remove(object);
  if (!ok) {
    rt_hot_say("not swapped: %s (build %.1f s)", err, secs);
    return -1;
  }
  rt_hot_say("swapped %zu functions (%s), build %.1f s, link %.3f s", patched,
             g_hot.modules[0] && !g_hot.whole ? g_hot.modules : "program", secs,
             (double)(rt_hot_now_ns() - t0) / 1e9);
  g_hot.modules[0] = '\0';
  g_hot.whole = false;
  return 1;
}

int64_t rt_hot_poll(void) {
  if (g_hot.state == 0)
    rt_hot_arm();
  if (g_hot.state != 1)
    return rt_tag_v(0);
  if (g_hot.child) {
    int wstatus = 0;
    pid_t r = waitpid(g_hot.child, &wstatus, WNOHANG);
    if (r == 0)
      return rt_tag_v(2);
    if (r < 0) {
      g_hot.child = 0;
      rt_hot_say("build process lost");
      return rt_tag_v(-1);
    }
    return rt_tag_v(rt_hot_finish(wstatus));
  }
  rt_hot_files_update();
  int64_t now = rt_hot_now_ns();
  /*
   * No source table walk on idle frames, including during debounce.
   */
  size_t dirty_end = g_rt_hot_sources_dirty ? g_rt_hot_file_count : 0;
  g_rt_hot_sources_dirty = false;
  for (size_t i = 0; i < dirty_end; ++i) {
    rt_hot_file_t *f = &g_rt_hot_files[i];
    if (!f->src_dirty)
      continue;
    f->src_dirty = false;
    if (rt_hot_trace())
      fprintf(stderr, "[hot] changed %s\n", f->path);
    char mod[1024];
    size_t used = strlen(g_hot.modules);
    if (!rt_hot_module_of(f->path, mod, sizeof(mod)))
      g_hot.whole = true; /* the program file itself */
    else if (!rt_hot_modules_has(g_hot.modules, mod)) {
      if (used + strlen(mod) + 2 > sizeof(g_hot.modules))
        g_hot.whole = true;
      else
        snprintf(g_hot.modules + used, sizeof(g_hot.modules) - used, "%s%s",
                 used ? "," : "", mod);
    }
    g_hot.dirty_since = now;
  }
  /*
   * A burst of saves settles for 150 ms before one build.
   */
  bool settled = g_hot.dirty_since && now - g_hot.dirty_since >= 150000000ll;
  if (!settled && !g_hot.requested)
    return rt_tag_v(0);
  g_hot.dirty_since = 0;
  g_hot.requested = false;
  if (!rt_hot_spawn()) {
    rt_hot_say("could not start the build");
    return rt_tag_v(-1);
  }
  return rt_tag_v(2);
}

int64_t rt_hot_request(void) {
  if (g_hot.state == 0)
    rt_hot_arm();
  if (g_hot.state != 1)
    return rt_tag_v(0);
  g_hot.requested = true;
  return rt_tag_v(1);
}

int64_t rt_hot_status(void) {
  if (g_hot.state == 0)
    rt_hot_arm();
  const char *s = g_hot.state == 1 ? (g_hot.status[0] ? g_hot.status : "watching") : "off";
  return rt_alloc_string(s);
}

#else /* no swaps on this platform; file watches still work */

void rt_hot_attach(const rt_hot_backend_t *backend) { (void)backend; }
int64_t rt_hot_poll(void) { return rt_tag_v(0); }
int64_t rt_hot_request(void) { return rt_tag_v(0); }
int64_t rt_hot_status(void) { return rt_alloc_string("off"); }

#endif

/*
 * A rebuild child exists to write an image. If its compiler took a route
 * that runs the program instead, stop before the program opens a window or
 * plays sound.
 */
void rt_hot_child_guard(void) {
  const char *emit = getenv("NYTRIX_HOT_EMIT");
  if (emit && *emit) {
    fprintf(stderr, "[hot] build child reached program start; not running it\n");
    _exit(3);
  }
}
