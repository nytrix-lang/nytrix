/*
 * Process-level privilege elevation for `ny` invocations (--elevate).
 *
 * The parent process (running as the ordinary user) snapshots the original
 * invocation, writes it to a private state file, and re-execs itself through
 * pkexec/sudo:
 *
 *     pkexec /usr/bin/env NYTRIX_ELEVATE_STATE=<file> <ny> <original args...>
 *
 * The elevated child reads the state file, restores the original
 * environment/cwd/umask/groups and argv, and then drops effective
 * privileges back to the original user while keeping the capability to
 * re-enter root (Linux PR_SET_KEEPCAPS + permitted capability set).
 * Compilation and cache writes therefore stay user-owned; the enter/leave
 * pair around user-code execution temporarily restores full root.  On
 * non-Linux POSIX systems the child simply stays root for the whole run.
 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "base/compat.h"
#include "base/elevate.h"
#include "base/util.h"

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef _WIN32
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
extern char **environ;
#endif

#if defined(__linux__)
#include <grp.h>
#include <linux/capability.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#elif defined(__APPLE__)
#include <mach-o/dyld.h>
#endif

#define NY_ELEVATE_STATE_ENV "NYTRIX_ELEVATE_STATE"
#define NY_ELEVATE_STATE_MAGIC UINT32_C(0x4E594531) /* "NYE1" */

typedef struct {
  uint32_t uid;
  uint32_t gid;
  uint32_t group_count;
  uint32_t *groups;
  uint32_t umask;
  char *cwd;
  uint32_t argc;
  char **argv; /* owned */
  uint32_t envc;
  char **env;  /* owned */
} ny_elevate_state_t;

static ny_elevate_state_t *g_launch_snapshot;
static bool g_active;
static int g_depth;

#if defined(__linux__)
static struct __user_cap_data_struct g_root_caps[2];
#endif

/*
 * state encode/decode
 */

static char *ny_elevate_strdup_n(const char *s, size_t n) {
  char *out = (char *)malloc(n + 1);
  if (!out)
    return NULL;
  if (n)
    memcpy(out, s, n);
  out[n] = '\0';
  return out;
}

static bool ny_elevate_write_u32(FILE *f, uint32_t v) {
  unsigned char b[4] = {(unsigned char)(v & 0xff),
                        (unsigned char)((v >> 8) & 0xff),
                        (unsigned char)((v >> 16) & 0xff),
                        (unsigned char)((v >> 24) & 0xff)};
  return fwrite(b, 1, sizeof(b), f) == sizeof(b);
}

static bool ny_elevate_read_u32(FILE *f, uint32_t *v) {
  unsigned char b[4];
  if (fread(b, 1, sizeof(b), f) != sizeof(b))
    return false;
  *v = (uint32_t)b[0] | ((uint32_t)b[1] << 8) | ((uint32_t)b[2] << 16) |
       ((uint32_t)b[3] << 24);
  return true;
}

static bool ny_elevate_write_str(FILE *f, const char *s) {
  size_t n = s ? strlen(s) : 0;
  if (n > UINT32_MAX)
    return false;
  if (!ny_elevate_write_u32(f, (uint32_t)n))
    return false;
  if (n && fwrite(s, 1, n, f) != n)
    return false;
  return true;
}

static char *ny_elevate_read_str(FILE *f) {
  uint32_t n;
  if (!ny_elevate_read_u32(f, &n) || n > (16u << 20))
    return NULL;
  char *s = (char *)malloc((size_t)n + 1);
  if (!s)
    return NULL;
  if (n && fread(s, 1, n, f) != n) {
    free(s);
    return NULL;
  }
  s[n] = '\0';
  return s;
}

static bool ny_elevate_write_char_list(FILE *f, uint32_t count, char **items) {
  if (!ny_elevate_write_u32(f, count))
    return false;
  for (uint32_t i = 0; i < count; ++i)
    if (!ny_elevate_write_str(f, items ? items[i] : NULL))
      return false;
  return true;
}

static char **ny_elevate_read_char_list(FILE *f, uint32_t *count) {
  uint32_t n;
  if (!ny_elevate_read_u32(f, &n) || n > (64u << 10))
    return NULL;
  char **items = (char **)calloc((size_t)n + 1, sizeof(char *));
  if (!items)
    return NULL;
  for (uint32_t i = 0; i < n; ++i) {
    items[i] = ny_elevate_read_str(f);
    if (!items[i]) {
      for (uint32_t j = 0; j < i; ++j)
        free(items[j]);
      free(items);
      return NULL;
    }
  }
  *count = n;
  return items;
}

static void ny_elevate_state_free(ny_elevate_state_t *st) {
  if (!st)
    return;
  if (st->argv) {
    for (uint32_t i = 0; i < st->argc; ++i)
      free(st->argv[i]);
    free(st->argv);
  }
  if (st->env) {
    for (uint32_t i = 0; i < st->envc; ++i)
      free(st->env[i]);
    free(st->env);
  }
  free(st->groups);
  free(st->cwd);
  free(st);
}

/*
 * capture (parent, before main touches argv/env)
 */

void ny_elevate_capture(int argc, char **argv, char **envp) {
  if (getenv(NY_ELEVATE_STATE_ENV))
    return; /* elevated child: authoritative state comes from the file */
  if (g_launch_snapshot)
    return;
  ny_elevate_state_t *st = (ny_elevate_state_t *)calloc(1, sizeof(*st));
  if (!st)
    return;
  st->uid = 0;
  st->gid = 0;
#if !defined(_WIN32)
  st->uid = (uint32_t)getuid();
  st->gid = (uint32_t)getgid();
  {
    int n = getgroups(0, NULL);
    if (n < 0)
      n = 0;
    if (n > 512)
      n = 512;
    st->group_count = (uint32_t)n;
    st->groups = NULL;
    if (n > 0) {
      st->groups = (uint32_t *)calloc((size_t)n, sizeof(uint32_t));
      if (st->groups) {
        gid_t *gids = (gid_t *)calloc((size_t)n, sizeof(gid_t));
        if (gids && getgroups(n, gids) == n)
          for (int i = 0; i < n; ++i)
            st->groups[i] = (uint32_t)gids[i];
        free(gids);
      }
    }
    mode_t m = umask(0);
    umask(m);
    st->umask = (uint32_t)m;
    char cwd[4096];
    if (getcwd(cwd, sizeof(cwd)))
      st->cwd = ny_elevate_strdup_n(cwd, strlen(cwd));
    else
      st->cwd = ny_elevate_strdup_n(".", 1);
  }
#else
  st->umask = 0;
  st->cwd = ny_elevate_strdup_n(".", 1);
#endif
  int ac = argc > 0 ? argc : 0;
  st->argc = (uint32_t)ac;
  st->argv = (char **)calloc((size_t)ac + 1, sizeof(char *));
  for (int i = 0; i < ac; ++i)
    st->argv[i] = argv && argv[i]
                      ? ny_elevate_strdup_n(argv[i], strlen(argv[i]))
                      : ny_elevate_strdup_n("", 0);
  char **env = envp;
#ifndef _WIN32
  if (!env)
    env = environ;
#else
  if (!env)
    env = _environ;
#endif
  uint32_t ec = 0;
  if (env) {
    while (env[ec])
      ++ec;
    if (ec > (64u << 10))
      ec = 64u << 10;
  }
  st->envc = ec;
  st->env = (char **)calloc((size_t)ec + 1, sizeof(char *));
  for (uint32_t i = 0; i < ec; ++i)
    st->env[i] = env[i] ? ny_elevate_strdup_n(env[i], strlen(env[i]))
                        : ny_elevate_strdup_n("", 0);
  g_launch_snapshot = st;
}

bool ny_elevate_active(void) { return g_active; }

/*
 * Linux capability toggle
 */

#if defined(__linux__)

static int ny_elevate_cap_get(struct __user_cap_data_struct *data) {
  struct __user_cap_header_struct hdr;
  memset(&hdr, 0, sizeof(hdr));
  hdr.version = _LINUX_CAPABILITY_VERSION_3;
  return (int)syscall(SYS_capget, &hdr, data);
}

static int ny_elevate_cap_set(const struct __user_cap_data_struct *data) {
  struct __user_cap_header_struct hdr;
  memset(&hdr, 0, sizeof(hdr));
  hdr.version = _LINUX_CAPABILITY_VERSION_3;
  return (int)syscall(SYS_capset, &hdr, data);
}

static int ny_elevate_cap_set_sets(uint32_t perm0, uint32_t perm1, uint32_t eff0,
                                   uint32_t eff1) {
  struct __user_cap_data_struct d[2];
  if (ny_elevate_cap_get(d) != 0)
    return -1;
  d[0].permitted = perm0;
  d[1].permitted = perm1;
  d[0].effective = eff0;
  d[1].effective = eff1;
  d[0].inheritable = 0;
  d[1].inheritable = 0;
  return ny_elevate_cap_set(d);
}

/*
 * Called once, still fully privileged, right after the state file was read.
 * Drops to the original user while keeping the root permitted set so the
 * enter/leave pair can toggle back.  Mirrors the verified prototype in
 * /tmp/opencode/captest2.c.
 */
static bool ny_elevate_drop_to_user(const ny_elevate_state_t *st) {
  if (ny_elevate_cap_get(g_root_caps) != 0)
    return false;
  if (prctl(PR_SET_KEEPCAPS, 1, 0, 0, 0) != 0)
    return false;
  if (st->groups && st->group_count) {
    gid_t *gids = (gid_t *)calloc(st->group_count, sizeof(gid_t));
    if (!gids)
      return false;
    for (uint32_t i = 0; i < st->group_count; ++i)
      gids[i] = (gid_t)st->groups[i];
    int rc = setgroups(st->group_count, gids);
    free(gids);
    if (rc != 0)
      return false;
  } else if (setgroups(0, NULL) != 0) {
    return false;
  }
  gid_t gid = (gid_t)st->gid;
  uid_t uid = (uid_t)st->uid;
  if (setresgid(gid, gid, gid) != 0)
    return false;
  if (setresuid(uid, uid, uid) != 0)
    return false;
  uint32_t keep = (uint32_t)((1u << CAP_SETUID) | (1u << CAP_SETGID));
  return ny_elevate_cap_set_sets(g_root_caps[0].permitted,
                                 g_root_caps[1].permitted, keep, 0) == 0;
}

static bool ny_elevate_restore_groups_and_ids(const ny_elevate_state_t *st) {
  if (prctl(PR_SET_KEEPCAPS, 1, 0, 0, 0) != 0)
    return false;
  if (st->groups && st->group_count) {
    gid_t *gids = (gid_t *)calloc(st->group_count, sizeof(gid_t));
    if (!gids)
      return false;
    for (uint32_t i = 0; i < st->group_count; ++i)
      gids[i] = (gid_t)st->groups[i];
    int rc = setgroups(st->group_count, gids);
    free(gids);
    if (rc != 0)
      return false;
  } else if (setgroups(0, NULL) != 0) {
    return false;
  }
  gid_t gid = (gid_t)st->gid;
  uid_t uid = (uid_t)st->uid;
  if (setresgid(gid, gid, gid) != 0)
    return false;
  if (setresuid(uid, uid, uid) != 0)
    return false;
  uint32_t keep = (uint32_t)((1u << CAP_SETUID) | (1u << CAP_SETGID));
  return ny_elevate_cap_set_sets(g_root_caps[0].permitted,
                                 g_root_caps[1].permitted, keep, 0) == 0;
}

#else /* !__linux__ */

static bool ny_elevate_drop_to_user(const ny_elevate_state_t *st) {
  /*
   * No capability toggle off Linux: the elevated child simply stays root
   * for the whole run, exactly like `sudo ny`.
   */
  (void)st;
  return true;
}

static bool ny_elevate_restore_groups_and_ids(const ny_elevate_state_t *st) {
  (void)st;
  return true;
}

#endif

void ny_elevate_enter(void) {
#if defined(__linux__)
  if (!g_active)
    return;
  if (g_depth++ > 0)
    return;
  const char *failed = NULL;
  int saved_errno = 0;
  if (setgroups(0, NULL) != 0) {
    failed = "setgroups";
    saved_errno = errno;
  } else if (setresgid(0, 0, 0) != 0) {
    failed = "setresgid";
    saved_errno = errno;
  } else if (setresuid(0, 0, 0) != 0) {
    failed = "setresuid";
    saved_errno = errno;
  } else if (ny_elevate_cap_set_sets(g_root_caps[0].permitted,
                                     g_root_caps[1].permitted,
                                     g_root_caps[0].permitted,
                                     g_root_caps[1].permitted) != 0) {
    failed = "capset";
    saved_errno = errno;
  }
  if (failed)
    fprintf(stderr, "ny: --elevate: cannot re-enter privileged state (%s): %s\n",
            failed, strerror(saved_errno));
#else
  (void)0;
#endif
}

void ny_elevate_leave(void) {
#if defined(__linux__)
  if (!g_active || g_depth == 0)
    return;
  if (--g_depth > 0)
    return;
  (void)ny_elevate_restore_groups_and_ids(g_launch_snapshot);
#else
  (void)0;
#endif
}

/*
 * elevated-child restore
 */

static ny_elevate_state_t *ny_elevate_read_state(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return NULL;
  ny_elevate_state_t *st = (ny_elevate_state_t *)calloc(1, sizeof(*st));
  if (!st) {
    fclose(f);
    return NULL;
  }
  uint32_t magic = 0;
  if (!ny_elevate_read_u32(f, &magic) || magic != NY_ELEVATE_STATE_MAGIC)
    goto fail;
  if (!ny_elevate_read_u32(f, &st->uid) || !ny_elevate_read_u32(f, &st->gid))
    goto fail;
  if (!ny_elevate_read_u32(f, &st->group_count) || st->group_count > 512)
    goto fail;
  if (st->group_count) {
    st->groups = (uint32_t *)calloc(st->group_count, sizeof(uint32_t));
    if (!st->groups)
      goto fail;
    for (uint32_t i = 0; i < st->group_count; ++i)
      if (!ny_elevate_read_u32(f, &st->groups[i]))
        goto fail;
  }
  if (!ny_elevate_read_u32(f, &st->umask))
    goto fail;
  st->cwd = ny_elevate_read_str(f);
  if (!st->cwd)
    goto fail;
  st->argv = ny_elevate_read_char_list(f, &st->argc);
  if (!st->argv)
    goto fail;
  st->env = ny_elevate_read_char_list(f, &st->envc);
  if (!st->env)
    goto fail;
  fclose(f);
  return st;
fail:
  ny_elevate_state_free(st);
  fclose(f);
  return NULL;
}

static void ny_elevate_apply_env(const ny_elevate_state_t *st) {
  /*
   * Clear the helper-inherited environment, then replay the snapshot.
   */
  char **env;
#ifndef _WIN32
  env = environ;
#else
  env = _environ;
#endif
  size_t n = 0;
  if (env) {
    while (env[n])
      ++n;
  }
  char **keys = (char **)calloc(n + 1, sizeof(char *));
  if (keys) {
    for (size_t i = 0; i < n; ++i) {
      const char *eq = strchr(env[i], '=');
      size_t len = eq ? (size_t)(eq - env[i]) : strlen(env[i]);
      keys[i] = ny_elevate_strdup_n(env[i], len);
    }
    for (size_t i = 0; i < n; ++i) {
      if (keys[i] && *keys[i])
        unsetenv(keys[i]);
      free(keys[i]);
    }
    free(keys);
  }
  for (uint32_t i = 0; i < st->envc; ++i) {
    const char *entry = st->env[i];
    if (!entry)
      continue;
    const char *eq = strchr(entry, '=');
    if (!eq)
      continue;
    char *key = ny_elevate_strdup_n(entry, (size_t)(eq - entry));
    if (key)
      setenv(key, eq + 1, 1);
    free(key);
  }
}

bool ny_elevate_after_exec(int argc, char **argv) {
  const char *path = getenv(NY_ELEVATE_STATE_ENV);
  if (!path || !*path)
    return false;
#ifdef _WIN32
  /*
   * The elevation launcher never runs on Windows, so a state pointer in the
   * environment cannot have come from us.
   */
  (void)argc;
  (void)argv;
  return false;
#else
  ny_elevate_state_t *st = ny_elevate_read_state(path);
  if (!st) {
    fprintf(stderr, "ny: elevation state file unreadable (%s)\n", path);
    unsetenv(NY_ELEVATE_STATE_ENV);
    return false;
  }
  remove(path);
  unsetenv(NY_ELEVATE_STATE_ENV);
  ny_elevate_apply_env(st);
  if (st->cwd && *st->cwd && chdir(st->cwd) != 0)
    fprintf(stderr, "ny: --elevate: cannot restore working directory %s: %s\n",
            st->cwd, strerror(errno));
  umask((mode_t)st->umask);
  /*
   * argv in place: the rest of main must see the exact original words.
   */
  if (argv) {
    int limit = argc < (int)st->argc ? argc : (int)st->argc;
    for (int i = 0; i < limit; ++i)
      if (st->argv[i])
        argv[i] = st->argv[i];
  }
  if (!ny_elevate_drop_to_user(st)) {
    fprintf(stderr, "ny: failed to drop back to uid %u for compilation\n",
            st->uid);
  } else {
    g_active = true;
  }
  if (g_launch_snapshot)
    ny_elevate_state_free(g_launch_snapshot);
  g_launch_snapshot = st; /* borrowed by the enter/leave toggle */
  return true;
#endif
}

/*
 * launcher (parent)
 */

const char *ny_elevate_resolve_mode(const char *opt_value) {
  const char *mode = opt_value && *opt_value ? opt_value : getenv("NYTRIX_ELEVATE");
  if (!mode || !*mode)
    return NULL;
  if (strcmp(mode, "none") == 0 || strcmp(mode, "off") == 0 ||
      strcmp(mode, "false") == 0 || strcmp(mode, "0") == 0)
    return NULL;
  if (strcmp(mode, "sudo") == 0)
    return "sudo";
  if (strcmp(mode, "pkexec") == 0)
    return "pkexec";
  if (strcmp(mode, "auto") == 0 || strcmp(mode, "on") == 0 ||
      strcmp(mode, "true") == 0 || strcmp(mode, "1") == 0)
    return "auto";
  return NULL;
}

#ifndef _WIN32

static bool ny_elevate_path_has(const char *helper) {
  const char *path = getenv("PATH");
  if (!path || !*path)
    path = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";
  const char *p = path;
  for (;;) {
    const char *end = strchr(p, ':');
    size_t dir_len = end ? (size_t)(end - p) : strlen(p);
    char candidate[4096];
    int n;
    if (dir_len)
      n = snprintf(candidate, sizeof(candidate), "%.*s/%s", (int)dir_len, p,
                   helper);
    else
      n = snprintf(candidate, sizeof(candidate), "%s", helper);
    if (n > 0 && (size_t)n < sizeof(candidate) && access(candidate, X_OK) == 0) {
      struct stat st;
      if (stat(candidate, &st) == 0 && S_ISREG(st.st_mode))
        return true;
    }
    if (!end)
      break;
    p = end + 1;
  }
  return false;
}

static char *ny_elevate_self_exe(void) {
#if defined(__linux__) || defined(__NetBSD__)
  char buf[4096];
  ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
  if (n <= 0)
    return NULL;
  buf[n] = '\0';
  return ny_elevate_strdup_n(buf, (size_t)n);
#elif defined(__APPLE__)
  uint32_t size = 4096;
  char *buf = (char *)malloc(size);
  if (!buf)
    return NULL;
  if (_NSGetExecutablePath(buf, &size) != 0) {
    free(buf);
    buf = (char *)malloc(size);
    if (!buf || _NSGetExecutablePath(buf, &size) != 0) {
      free(buf);
      return NULL;
    }
  }
  char *out = ny_elevate_strdup_n(buf, strlen(buf));
  free(buf);
  return out;
#else
  return NULL;
#endif
}

static bool ny_elevate_write_state(const ny_elevate_state_t *st,
                                   const char *path) {
  FILE *f = fopen(path, "wb");
  if (!f)
    return false;
  bool ok = ny_elevate_write_u32(f, NY_ELEVATE_STATE_MAGIC);
  ok = ok && ny_elevate_write_u32(f, st->uid);
  ok = ok && ny_elevate_write_u32(f, st->gid);
  ok = ok && ny_elevate_write_u32(f, st->group_count);
  if (ok && st->groups)
    for (uint32_t i = 0; i < st->group_count; ++i)
      ok = ok && ny_elevate_write_u32(f, st->groups[i]);
  ok = ok && ny_elevate_write_u32(f, st->umask);
  ok = ok && ny_elevate_write_str(f, st->cwd ? st->cwd : ".");
  ok = ok && ny_elevate_write_char_list(f, st->argc, st->argv);
  ok = ok && ny_elevate_write_char_list(f, st->envc, st->env);
  fclose(f);
  return ok;
}

static int ny_elevate_child_status(int status) {
  if (WIFEXITED(status))
    return WEXITSTATUS(status);
  if (WIFSIGNALED(status))
    return 128 + WTERMSIG(status);
  return 127;
}

static bool ny_elevate_xhost_root_granted;

/*
 * Run a short helper command with stdio discarded (stdout optionally
 * captured into an owned buffer).  Returns 0 on a clean exit, -1 otherwise.
 */
static int ny_elevate_run_helper(const char *const argv[], char **out_stdout) {
  int pipefd[2] = {-1, -1};
  if (out_stdout && pipe(pipefd) != 0)
    return -1;
  pid_t pid = fork();
  if (pid < 0) {
    if (pipefd[0] >= 0) {
      close(pipefd[0]);
      close(pipefd[1]);
    }
    return -1;
  }
  if (pid == 0) {
    int devnull = open("/dev/null", O_WRONLY);
    if (pipefd[1] >= 0)
      dup2(pipefd[1], STDOUT_FILENO);
    else if (devnull >= 0)
      dup2(devnull, STDOUT_FILENO);
    if (devnull >= 0)
      dup2(devnull, STDERR_FILENO);
    execvp(argv[0], (char *const *)argv);
    _exit(127);
  }
  if (pipefd[1] >= 0)
    close(pipefd[1]);
  char *buf = NULL;
  if (out_stdout) {
    size_t len = 0, cap = 1024;
    buf = (char *)malloc(cap);
    while (buf) {
      if (len + 1 >= cap) {
        cap *= 2;
        char *grown = (char *)realloc(buf, cap);
        if (!grown) {
          free(buf);
          buf = NULL;
          break;
        }
        buf = grown;
      }
      ssize_t n = read(pipefd[0], buf + len, cap - len - 1);
      if (n <= 0)
        break;
      len += (size_t)n;
    }
    if (buf)
      buf[len] = '\0';
    close(pipefd[0]);
  }
  int status = 0;
  pid_t waited;
  do {
    waited = waitpid(pid, &status, 0);
  } while (waited < 0 && errno == EINTR);
  if (waited != pid || !WIFEXITED(status) || WEXITSTATUS(status) != 0) {
    free(buf);
    return -1;
  }
  if (out_stdout)
    *out_stdout = buf;
  else
    free(buf);
  return 0;
}

/*
 * The elevated child connects to the user's X display as root.  Desktops
 * usually authorize the session user through an xhost "localuser" entry
 * rather than the cookie in ~/.Xauthority, so that cookie can be stale and
 * every root X connection would print "Invalid MIT-MAGIC-COOKIE-1 key".
 * Grant localuser:root access to the display for the duration of the
 * elevated run and revoke it afterwards; skip when the entry already exists
 * or access control is disabled (everyone may connect already).
 */
static void ny_elevate_revoke_display(void);

static void ny_elevate_grant_display(void) {
  const char *display = getenv("DISPLAY");
  if (!display || !*display || !ny_elevate_path_has("xhost"))
    return;
  char *acl = NULL;
  const char *query[] = {"xhost", NULL};
  if (ny_elevate_run_helper(query, &acl) != 0)
    return;
  bool skip = !acl || strstr(acl, "localuser:root") != NULL ||
              strstr(acl, "disabled") != NULL;
  free(acl);
  if (skip)
    return;
  const char *grant[] = {"xhost", "+SI:localuser:root", NULL};
  if (ny_elevate_run_helper(grant, NULL) == 0) {
    ny_elevate_xhost_root_granted = true;
    /*
     * Backstop: if the launcher parent ever exits without unwinding the
     * wait path, the exit handler still restores the display ACL.
     */
    static bool revoke_registered;
    if (!revoke_registered) {
      revoke_registered = true;
      atexit(ny_elevate_revoke_display);
    }
  }
}

static void ny_elevate_revoke_display(void) {
  if (!ny_elevate_xhost_root_granted)
    return;
  ny_elevate_xhost_root_granted = false;
  const char *revoke[] = {"xhost", "-SI:localuser:root", NULL};
  for (int attempt = 0; attempt < 3; ++attempt) {
    if (ny_elevate_run_helper(revoke, NULL) == 0)
      return;
    struct timespec ts = {0, 50 * 1000 * 1000};
    nanosleep(&ts, NULL);
  }
}

static const char *ny_elevate_pick_helper(const char *mode, bool *explicit_mode,
                                          const char *argv0) {
  *explicit_mode = strcmp(mode, "auto") != 0;
  if (strcmp(mode, "pkexec") == 0) {
    if (!ny_elevate_path_has("pkexec")) {
      fprintf(stderr, "%s: --elevate=pkexec: pkexec not found in PATH\n",
              argv0 ? argv0 : "ny");
      return NULL;
    }
    return "pkexec";
  }
  if (strcmp(mode, "sudo") == 0) {
    if (!ny_elevate_path_has("sudo")) {
      fprintf(stderr, "%s: --elevate=sudo: sudo not found in PATH\n",
              argv0 ? argv0 : "ny");
      return NULL;
    }
    return "sudo";
  }
  /*
   * auto: prefer the graphical polkit prompt, fall back to sudo.
   */
  if (ny_elevate_path_has("pkexec"))
    return "pkexec";
  if (ny_elevate_path_has("sudo"))
    return "sudo";
  fprintf(stderr,
          "%s: --elevate: neither pkexec nor sudo found; running "
          "unelevated\n",
          argv0 ? argv0 : "ny");
  return NULL;
}

int ny_elevate_maybe_launch(const char *mode, bool runs_user_code) {
  if (!mode || !runs_user_code || g_active)
    return -1;
#ifndef _WIN32
  if (geteuid() == 0)
    return -1; /* already privileged: run as-is */
  const ny_elevate_state_t *st = g_launch_snapshot;
  if (!st || st->argc == 0 || !st->argv || !st->argv[0])
    return -1;
  bool explicit_mode = false;
  const char *helper = ny_elevate_pick_helper(mode, &explicit_mode, st->argv[0]);
  if (!helper)
    return explicit_mode ? 126 : -1;
  char *exe = ny_elevate_self_exe();
  if (!exe) {
    fprintf(stderr, "ny: --elevate: cannot resolve the running executable\n");
    return 126;
  }
  const char *env_exe = access("/usr/bin/env", X_OK) == 0 ? "/usr/bin/env" : "env";
  char tmpl[4096];
  int n = snprintf(tmpl, sizeof(tmpl), "%s/ny-elevate-%ld-XXXXXX",
                   ny_get_temp_dir(), (long)getpid());
  if (n <= 0 || (size_t)n >= sizeof(tmpl)) {
    free(exe);
    return 126;
  }
  int fd = mkstemp(tmpl);
  if (fd < 0) {
    fprintf(stderr, "ny: --elevate: cannot create state file: %s\n",
            strerror(errno));
    free(exe);
    return 126;
  }
  close(fd);
  if (!ny_elevate_write_state(st, tmpl)) {
    fprintf(stderr, "ny: --elevate: cannot write state file %s\n", tmpl);
    unlink(tmpl);
    free(exe);
    return 126;
  }
  char state_arg[4200];
  n = snprintf(state_arg, sizeof(state_arg), NY_ELEVATE_STATE_ENV "=%s", tmpl);
  bool sudo = strcmp(helper, "sudo") == 0;
  uint32_t extra = 4 + (sudo ? 1u : 0u);
  char **child = (char **)calloc((size_t)st->argc + extra + 1, sizeof(char *));
  if (n <= 0 || (size_t)n >= sizeof(state_arg) || !child) {
    unlink(tmpl);
    free(child);
    free(exe);
    return 126;
  }
  size_t w = 0;
  child[w++] = (char *)helper;
  if (sudo)
    child[w++] = (char *)"--";
  child[w++] = (char *)env_exe;
  child[w++] = state_arg;
  child[w++] = exe;
  for (uint32_t i = 1; i < st->argc; ++i)
    child[w++] = st->argv[i];
  child[w] = NULL;
  ny_elevate_grant_display();
  pid_t pid = fork();
  if (pid < 0) {
    fprintf(stderr, "ny: --elevate: fork failed: %s\n", strerror(errno));
    ny_elevate_revoke_display();
    unlink(tmpl);
    free(child);
    free(exe);
    return 126;
  }
  if (pid == 0) {
    execvp(helper, child);
    fprintf(stderr, "ny: --elevate: failed to run %s: %s\n", helper,
            strerror(errno));
    _exit(127);
  }
  int status = 0;
  pid_t waited;
  do {
    waited = waitpid(pid, &status, 0);
  } while (waited < 0 && errno == EINTR);
  ny_elevate_revoke_display();
  unlink(tmpl);
  free(child);
  free(exe);
  if (waited != pid)
    return 127;
  return ny_elevate_child_status(status);
#else
  (void)0;
  return -1;
#endif
}

#else /* _WIN32 */

int ny_elevate_maybe_launch(const char *mode, bool runs_user_code) {
  (void)mode;
  (void)runs_user_code;
  return -1; /* elevation is a POSIX feature */
}

#endif
