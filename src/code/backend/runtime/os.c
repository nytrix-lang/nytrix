/*
 * OS runtime: filesystem I/O, process management, networking,
 * time, threading, and platform-specific system-call wrappers.
 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <stdatomic.h>
#include "code/backend/runtime/shared.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <time.h>
#ifdef _WIN32
#include <conio.h>
#include <direct.h>
#include <io.h>
#include <process.h>
#include <windows.h>
#else
#include <dirent.h>
#include <poll.h>
#include <pthread.h>
#include <spawn.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>
#endif
#ifdef __linux__
#include <pty.h>
#include <sys/inotify.h>
#include <utmp.h>
#endif
#ifdef __APPLE__
#include <fcntl.h>
#include <sys/event.h>
#endif
#ifdef _WIN32
#include <windows.h>
#endif
#ifdef __APPLE__
#include <util.h>
#endif
#ifdef __APPLE__
extern int openpty(int *amaster, int *aslave, char *name, struct termios *termp,
                   struct winsize *winp);
#endif
int64_t rt_tty_install_cleanup(void);

/*
 * Decode the sole process-argument view used by spawn/exec helpers. Native
 * counted buffers expose raw string descriptors; managed list/tuple values
 * expose tagged string elements. Reject unrecognized pointers instead of
 * guessing that they are sentinel-terminated argv arrays.
 */
static char *ny_process_argv_cstr(int64_t value) {
  if (is_v_str(value))
    return (char *)(uintptr_t)value;
  if (NY_NATIVE_IS(value)) {
    uintptr_t decoded = (uintptr_t)NY_NATIVE_DECODE(value);
    /*
     * Raw string pointers can overlap the encoded-handle tag bits.
     */
    if (!rt_addr_readable_safe((uintptr_t)value, 1) &&
        rt_addr_readable_safe(decoded, 1))
      return (char *)decoded;
  }
  return (char *)(uintptr_t)value;
}

static char **ny_process_argv_view(int64_t value, bool *needs_free) {
  if (needs_free)
    *needs_free = false;
  if (!value)
    return NULL;

  size_t count = 0;
  bool native_tbuf = false;
  uintptr_t native_ptr =
      (uintptr_t)(NY_NATIVE_IS(value) ? NY_NATIVE_DECODE(value)
                                      : (void *)(uintptr_t)value);
  const int64_t *tbuf_header = NULL;
  if (rt_tbuf_check((int64_t)native_ptr, &tbuf_header) == RT_TBUF_OK) {
    const int64_t *hdr = tbuf_header;
    if (hdr[1] < 0 || hdr[2] < 8 || hdr[1] > (hdr[3] & INT64_MAX) ||
        (uint64_t)hdr[1] > SIZE_MAX / sizeof(char *) - 1 ||
        (uint64_t)hdr[1] > SIZE_MAX / (uint64_t)hdr[2])
      return NULL;
    count = (size_t)hdr[1];
    native_tbuf = true;
  }

  int64_t *managed_slots = NULL;
  if (!native_tbuf) {
    int64_t tag = rt_value_tag(value);
    if (tag != TAG_LIST && tag != TAG_TUPLE)
      return NULL;
    uintptr_t managed_ptr = (uintptr_t)rt_heap_object_ptr(value);
    int64_t tagged_count = 0;
    if (!managed_ptr || !rt_try_read_i64(managed_ptr, &tagged_count))
      return NULL;
    int64_t raw_count =
        is_int(tagged_count) ? rt_untag_v(tagged_count) : tagged_count;
    if (raw_count < 0 || (uint64_t)raw_count > (UINT64_C(1) << 20) ||
        (uint64_t)raw_count > SIZE_MAX / sizeof(char *) - 1)
      return NULL;
    count = (size_t)raw_count;
    managed_slots = (int64_t *)(managed_ptr + 16);
  }

  char **argv = (char **)calloc(count + 1, sizeof(char *));
  if (!argv)
    return NULL;
  for (size_t i = 0; i < count; ++i) {
    int64_t item = native_tbuf ? rt_tbuf_get((int64_t)native_ptr, (int64_t)i, 0)
                               : managed_slots[i];
    if (native_tbuf) {
      if (!is_v_str(item)) {
        free(argv);
        return NULL;
      }
      argv[i] = ny_process_argv_cstr(item);
    } else {
      int64_t tag = rt_value_tag(item);
      if (tag != TAG_STR && tag != TAG_STR_CONST) {
        free(argv);
        return NULL;
      }
      argv[i] = ny_process_argv_cstr(item);
    }
  }
  if (needs_free)
    *needs_free = true;
  return argv;
}

#ifndef _WIN32
/*
 * Optional subprocess elevation.  The compiler sets NYTRIX_ELEVATE from the
 * `--elevate` flag (auto|sudo|pkexec|none).  Wrap only user-program spawns;
 * compiler toolchain processes stay unelevated.  With the process-level
 * --elevate re-exec, user code runs privileged (geteuid()==0) and this
 * wrapping is skipped, so it now mostly serves unelevated runs where the
 * program itself asks for privileged children.
 */
static bool rt_elevate_path_has(const char *helper) {
  if (!helper || !*helper)
    return false;
  const char *path = getenv("PATH");
  if (!path || !*path)
    path = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";
  const char *p = path;
  size_t helper_len = strlen(helper);
  for (;;) {
    const char *end = strchr(p, ':');
    size_t dir_len = end ? (size_t)(end - p) : strlen(p);
    size_t need = (dir_len ? dir_len + 1 : 0) + helper_len + 1;
    char *candidate = (char *)malloc(need);
    if (!candidate)
      return false;
    if (dir_len) {
      memcpy(candidate, p, dir_len);
      candidate[dir_len] = '/';
      memcpy(candidate + dir_len + 1, helper, helper_len + 1);
    } else {
      memcpy(candidate, helper, helper_len + 1);
    }
    bool executable = access(candidate, X_OK) == 0;
    if (executable) {
      struct stat st;
      if (stat(candidate, &st) != 0 || S_ISDIR(st.st_mode))
        executable = false;
    }
    free(candidate);
    if (executable)
      return true;
    if (!end)
      break;
    p = end + 1;
  }
  return false;
}

static const char *rt_elevate_select_helper(const char *target) {
  if (geteuid() == 0)
    return NULL;
  const char *mode = getenv("NYTRIX_ELEVATE");
  if (!mode || !*mode)
    return NULL;
  if (strcmp(mode, "none") == 0 || strcmp(mode, "off") == 0 ||
      strcmp(mode, "false") == 0 || strcmp(mode, "0") == 0)
    return NULL;
  const char *base = target ? strrchr(target, '/') : NULL;
  base = base ? base + 1 : target;
  if (base && (strcmp(base, "sudo") == 0 || strcmp(base, "pkexec") == 0 ||
               strcmp(base, "doas") == 0 || strcmp(base, "su") == 0))
    return NULL;
  if (strcmp(mode, "sudo") == 0)
    return "sudo";
  if (strcmp(mode, "pkexec") == 0)
    return "pkexec";
  if (strcmp(mode, "auto") == 0 || strcmp(mode, "on") == 0 ||
      strcmp(mode, "true") == 0 || strcmp(mode, "1") == 0) {
    if (rt_elevate_path_has("pkexec"))
      return "pkexec";
    if (rt_elevate_path_has("sudo"))
      return "sudo";
  }
  return NULL;
}

static char **rt_elevate_wrap_argv(char **av, const char *command, const char *helper,
                                bool *wrapped) {
  if (wrapped)
    *wrapped = false;
  if (!av || !av[0] || !helper || !*helper)
    return av;
  const char *cmd = command && *command ? command : av[0];
  size_t argc = 0;
  while (av[argc])
    argc++;
  bool sudo = strcmp(helper, "sudo") == 0;
  size_t extra = sudo ? 2 : 1;
  char **out = (char **)calloc(argc + extra + 1, sizeof(char *));
  if (!out)
    return NULL;
  size_t w = 0;
  out[w++] = (char *)helper;
  if (sudo)
    out[w++] = (char *)"--";
  out[w++] = (char *)cmd;
  /*
   * av[0] is only the child's argv[0]; the resolved command replaces it.
   */
  for (size_t i = 1; i < argc; i++)
    out[w++] = av[i];
  out[w] = NULL;
  if (wrapped)
    *wrapped = true;
  return out;
}
#endif

/*
 * platform syscall boundary
 */
static int64_t rt_syscall_invoke_raw(int64_t n, int64_t a, int64_t b, int64_t c,
                                     int64_t d, int64_t e, int64_t f) {
#if defined(__linux__)
  /*
   * Apply the restricted-syscall policy before selecting the host path.
   */
  switch (n) {
#ifdef SYS_mprotect
  case SYS_mprotect:
#endif
#ifdef SYS_clone
  case SYS_clone:
#endif
#ifdef SYS_clone3
  case SYS_clone3:
#endif
#ifdef SYS_fork
  case SYS_fork:
#endif
#ifdef SYS_vfork
  case SYS_vfork:
#endif
    return -EPERM;
  }
#if defined(__x86_64__) || defined(rt_x86_64__)
  register long _num __asm__("rax") = (long)n;
  register long _arg1 __asm__("rdi") = (long)a;
  register long _arg2 __asm__("rsi") = (long)b;
  register long _arg3 __asm__("rdx") = (long)c;
  register long _arg4 __asm__("r10") = (long)d;
  register long _arg5 __asm__("r8") = (long)e;
  register long _arg6 __asm__("r9") = (long)f;
  __asm__ __volatile__("syscall\n"
                       : "+r"(_num)
                       : "r"(_arg1), "r"(_arg2), "r"(_arg3), "r"(_arg4),
                         "r"(_arg5), "r"(_arg6)
                       : "rcx", "r11", "memory");
  return (int64_t)_num;
#else
  long result = syscall(n, a, b, c, d, e, f);
  return result < 0 ? -errno : (int64_t)result;
#endif
#else
  (void)n;
  (void)a;
  (void)b;
  (void)c;
  (void)d;
  (void)e;
  (void)f;
  return -1;
#endif
}

static int64_t rt_syscall_dynamic_arg(int64_t value) {
  /*
   * Readable raw pointers take precedence because their low bits may equal
   * the native-handle tag (for example an address ending in 0x6).
   */
  if (rt_addr_readable_safe((uintptr_t)value, 1))
    return value;
  /*
   * Native FFI results carry an encoded pointer handle in the dynamic ABI.
   */
  if (NY_NATIVE_IS(value)) {
    uintptr_t decoded = (uintptr_t)NY_NATIVE_DECODE(value);
    if (decoded)
      return (int64_t)decoded;
  }
  /*
   * `syscall` also accepts tagged integer scalars through its dynamic `any`
   * signature.
   */
  return rt_untag_v(value);
}

int64_t rt_syscall_raw(int64_t n, int64_t a, int64_t b, int64_t c, int64_t d,
                       int64_t e, int64_t f) {
  return rt_syscall_invoke_raw(n, a, b, c, d, e, f);
}

int64_t rt_syscall(int64_t n, int64_t a, int64_t b, int64_t c, int64_t d,
                   int64_t e, int64_t f) {
  /*
   * Dynamic entry: all scalar arguments use Ny's tagged integer ABI.
   */
  return rt_tag_v(rt_syscall_invoke_raw(
      rt_untag_v(n), rt_syscall_dynamic_arg(a), rt_syscall_dynamic_arg(b),
      rt_syscall_dynamic_arg(c), rt_syscall_dynamic_arg(d),
      rt_syscall_dynamic_arg(e), rt_syscall_dynamic_arg(f)));
}

/*
 * console and descriptor I/O
 */
#ifdef _WIN32
static int64_t rt_write_console_utf8_fd(int fd, const char *ptr, size_t len) {
  if (!ptr)
    return -1;
  if (len == 0)
    return 0;
  intptr_t raw = _get_osfhandle(fd);
  if (raw == -1)
    return -1;
  HANDLE h = (HANDLE)raw;
  DWORD mode = 0;
  if (!GetConsoleMode(h, &mode))
    return -1;
  SetConsoleOutputCP(CP_UTF8);
  int wlen = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, ptr, (int)len,
                                 NULL, 0);
  if (wlen <= 0)
    return -1;
  WCHAR *wide = (WCHAR *)malloc(sizeof(WCHAR) * (size_t)wlen);
  if (!wide)
    return -1;
  int got = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, ptr, (int)len,
                                wide, wlen);
  if (got != wlen) {
    free(wide);
    return -1;
  }

  size_t extra = 0;
  for (int i = 0; i < wlen; ++i) {
    if (wide[i] == L'\n' && (i == 0 || wide[i - 1] != L'\r'))
      extra++;
  }
  WCHAR *out = wide;
  size_t out_len = (size_t)wlen;
  if (extra > 0) {
    out = (WCHAR *)malloc(sizeof(WCHAR) * ((size_t)wlen + extra));
    if (!out) {
      free(wide);
      return -1;
    }
    size_t j = 0;
    for (int i = 0; i < wlen; ++i) {
      if (wide[i] == L'\n' && (i == 0 || wide[i - 1] != L'\r'))
        out[j++] = L'\r';
      out[j++] = wide[i];
    }
    out_len = j;
  }

  size_t done = 0;
  while (done < out_len) {
    DWORD chunk = (DWORD)((out_len - done) > 32768 ? 32768 : (out_len - done));
    DWORD written = 0;
    if (!WriteConsoleW(h, out + done, chunk, &written, NULL) || written == 0) {
      if (out != wide)
        free(out);
      free(wide);
      return -1;
    }
    done += written;
  }
  if (out != wide)
    free(out);
  free(wide);
  return (int64_t)len;
}

int64_t rt_write_stdout_console(const char *ptr, size_t len) {
  return rt_write_console_utf8_fd(1, ptr, len);
}
#endif

/*
 * Tagged OS entry points receive language integers for descriptors, lengths,
 * and offsets, but buffers are pointer values.  A raw pointer is allowed to
 * have an odd address, so testing its low bit as an integer tag is not a
 * representation check.  Resolve readable pointer provenance first and only
 * decode the value as a tagged integer when it is not a pointer.
 */
static int64_t rt_os_tagged_buffer_ptr(int64_t value) {
  if (!value)
    return 0;
  if (rt_addr_readable_safe((uintptr_t)value, 1))
    return value;
  return rt_untag_v(value);
}

int64_t rt_read_off(int64_t fd, int64_t buf, int64_t len, int64_t off) {
  fd = rt_untag_v(fd);
  len = rt_untag_v(len);
  off = rt_untag_v(off);
  buf = rt_os_tagged_buffer_ptr(buf);
  if (!rt_check_oob("sys_read", buf, off, (size_t)len))
    return rt_tag_v(-1);
  char *ptr = (char *)((intptr_t)buf + (intptr_t)off);
#ifdef _WIN32
  ssize_t r = _read((int)fd, ptr, (unsigned int)len);
  if (r < 0)
    r = -errno;
#else
  ssize_t r = read((int)fd, ptr, (size_t)len);
  if (r < 0)
    r = -errno;
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_write_off(int64_t fd, int64_t buf, int64_t len, int64_t off) {
  fd = rt_untag_v(fd);
  len = rt_untag_v(len);
  off = rt_untag_v(off);
  buf = rt_os_tagged_buffer_ptr(buf);
  if (fd == 1) {
    extern int64_t rt_print_flush(void);
    rt_print_flush();
  }
  if (!rt_check_oob("sys_write", buf, off, (size_t)len))
    return rt_tag_v(-1);
  char *ptr = (char *)((intptr_t)buf + (intptr_t)off);
#ifdef _WIN32
  int64_t cr = (fd == 1 || fd == 2)
                   ? rt_write_console_utf8_fd((int)fd, ptr, (size_t)len)
                   : -1;
  ssize_t r = cr >= 0 ? (ssize_t)cr : _write((int)fd, ptr, (unsigned int)len);
  if (r < 0)
    r = -errno;
#else
  ssize_t r = write((int)fd, ptr, (size_t)len);
  if (r < 0)
    r = -errno;
#endif
  return rt_tag_v((int64_t)r);
}

/*
 * Native NYIR passes typed integer arguments unboxed. Keep the historical
 * tagged entry points above for interpreter/LLVM callers, and expose an
 * explicit raw ABI for source wrappers that operate on raw counters.
 */
int64_t rt_read_off_raw(int64_t fd, int64_t buf, int64_t len, int64_t off) {
  if (fd < 0 || len < 0 || off < 0)
    return -1;
  if (!rt_check_oob("sys_read", buf, off, (size_t)len))
    return -1;
  char *ptr = (char *)(intptr_t)(uintptr_t)buf + off;
  ssize_t r;
  do {
#ifdef _WIN32
    r = _read((int)fd, ptr, (unsigned int)len);
#else
    r = read((int)fd, ptr, (size_t)len);
#endif
  } while (r < 0 && errno == EINTR);
  return r < 0 ? -errno : (int64_t)r;
}

int64_t rt_read_fd_raw(int64_t fd, int64_t buf, int64_t len) {
  return rt_read_off_raw(fd, buf, len, 0);
}

int64_t rt_write_off_raw(int64_t fd, int64_t buf, int64_t len, int64_t off) {
  if (fd < 0 || len < 0 || off < 0)
    return -1;
  buf = rt_os_tagged_buffer_ptr(buf);
  if (!rt_check_oob("sys_write", buf, off, (size_t)len))
    return -1;
  char *ptr = (char *)(intptr_t)(uintptr_t)buf + off;
#ifdef _WIN32
  ssize_t r = _write((int)fd, ptr, (unsigned int)len);
#else
  ssize_t r = write((int)fd, ptr, (size_t)len);
#endif
  return r < 0 ? -errno : (int64_t)r;
}

int64_t rt_write_fd_raw(int64_t fd, int64_t buf, int64_t len) {
  return rt_write_off_raw(fd, buf, len, 0);
}

int64_t rt_save_tga_rgba(int64_t path, int64_t data, int64_t width,
                         int64_t height, int64_t channels) {
  const char *path_p =
      (const char *)(uintptr_t)(is_int(path) ? rt_untag_v(path) : path);
  const uint8_t *src =
      (const uint8_t *)(uintptr_t)(is_int(data) ? rt_untag_v(data) : data);
  int64_t w64 = is_int(width) ? rt_untag_v(width) : width;
  int64_t h64 = is_int(height) ? rt_untag_v(height) : height;
  int64_t ch64 = is_int(channels) ? rt_untag_v(channels) : channels;
  if (!path_p || !src || w64 <= 0 || h64 <= 0 || w64 > 65535 || h64 > 65535 ||
      ch64 <= 0)
    return rt_tag_v(-22);
  size_t w = (size_t)w64;
  size_t h = (size_t)h64;
  size_t ch = (size_t)ch64;
  if (ch > 4)
    ch = 4;
  if (w > SIZE_MAX / h || w * h > SIZE_MAX / 4 || w * ch > SIZE_MAX / h)
    return rt_tag_v(-75);
  size_t src_size = w * h * ch;
  if (!rt_check_oob("save_tga_rgba", data, 0, src_size))
    return rt_tag_v(-14);

  FILE *fp = fopen(path_p, "wb");
  if (!fp)
    return rt_tag_v((int64_t)-errno);

  uint8_t header[18] = {0};
  header[2] = 2;
  header[12] = (uint8_t)(w & 255u);
  header[13] = (uint8_t)((w >> 8) & 255u);
  header[14] = (uint8_t)(h & 255u);
  header[15] = (uint8_t)((h >> 8) & 255u);
  header[16] = 32;
  header[17] = 40;
  if (fwrite(header, 1, sizeof(header), fp) != sizeof(header)) {
    int e = errno ? errno : EIO;
    fclose(fp);
    return rt_tag_v((int64_t)-e);
  }

  size_t row_bytes = w * 4u;
  uint8_t *row = (uint8_t *)malloc(row_bytes);
  if (!row) {
    fclose(fp);
    return rt_tag_v(-12);
  }

  for (size_t y = 0; y < h; ++y) {
    const uint8_t *srow = src + y * w * ch;
    if (ch == 4) {
      for (size_t x = 0; x < w; ++x) {
        const uint8_t *s = srow + x * 4u;
        uint8_t *d = row + x * 4u;
        d[0] = s[2];
        d[1] = s[1];
        d[2] = s[0];
        d[3] = s[3];
      }
    } else if (ch == 3) {
      for (size_t x = 0; x < w; ++x) {
        const uint8_t *s = srow + x * 3u;
        uint8_t *d = row + x * 4u;
        d[0] = s[2];
        d[1] = s[1];
        d[2] = s[0];
        d[3] = 255u;
      }
    } else if (ch == 2) {
      for (size_t x = 0; x < w; ++x) {
        const uint8_t *s = srow + x * 2u;
        uint8_t *d = row + x * 4u;
        d[0] = s[0];
        d[1] = s[0];
        d[2] = s[0];
        d[3] = s[1];
      }
    } else {
      for (size_t x = 0; x < w; ++x) {
        uint8_t v = srow[x];
        uint8_t *d = row + x * 4u;
        d[0] = v;
        d[1] = v;
        d[2] = v;
        d[3] = 255u;
      }
    }
    if (fwrite(row, 1, row_bytes, fp) != row_bytes) {
      int e = errno ? errno : EIO;
      free(row);
      fclose(fp);
      return rt_tag_v((int64_t)-e);
    }
  }
  free(row);
  if (fclose(fp) != 0)
    return rt_tag_v((int64_t)-(errno ? errno : EIO));
  return rt_tag_v((int64_t)(18u + w * h * 4u));
}

/*
 * Resolve string provenance before treating an odd address as an integer tag.
 * Ny strings can point at odd byte addresses, so low-bit-only path decoding
 * corrupts valid paths such as argv-backed Legacy LLVM strings.
 */
static int rt_os_path_raw_cstr(int64_t value) {
  if (!value || rt_heap_object_ptr(value) ||
      rt_magic_tbuf_elem_size(value) > 0 ||
      rt_native_is_dict(value) == NY_IMM_TRUE ||
      !rt_addr_readable_safe((uintptr_t)value, 1))
    return 0;
  size_t len = 0;
  return rt_checked_cstr_len((const char *)(uintptr_t)value, 1024 * 1024, &len);
}

static int rt_os_path_is_string(int64_t value) {
  if (is_v_str(value) || rt_os_path_raw_cstr(value))
    return 1;
  if (NY_NATIVE_IS(value)) {
    int64_t decoded = (int64_t)(uintptr_t)NY_NATIVE_DECODE(value);
    return is_v_str(decoded) ||
           rt_os_path_raw_cstr(decoded);
  }
  return 0;
}

static intptr_t rt_os_path_cstr(int64_t value) {
  if (is_v_str(value))
    return (intptr_t)value;
  if (rt_os_path_raw_cstr(value))
    return (intptr_t)value;
  /*
   * Typed Ny `str` results may cross the native ABI as raw C-string pointers
   * rather than managed string objects. Accept only readable, bounded strings
   * here; integer immediates, managed non-string objects, and native buffers
   * retain their existing conversion/error paths.
   */
  if (NY_NATIVE_IS(value)) {
    uintptr_t raw = (uintptr_t)value;
    uintptr_t decoded = (uintptr_t)NY_NATIVE_DECODE(value);
    if (!rt_addr_readable_safe(raw, 1) && rt_addr_readable_safe(decoded, 1)) {
      value = (int64_t)decoded;
      if (is_v_str(value) ||
          rt_os_path_raw_cstr(value))
        return (intptr_t)value;
    }
  }
  return (intptr_t)rt_any_to_cstr(value);
}

int64_t rt_open(int64_t path, int64_t flags, int64_t mode) {
  intptr_t rpath = rt_os_path_cstr(path);
  int64_t rflags = (flags & 1) ? (flags >> 1) : flags;
  int64_t rmode = (mode & 1) ? (mode >> 1) : mode;
#ifdef _WIN32
  int f = 0;
  if (rflags & 1)
    f |= _O_WRONLY;
  else if (rflags & 2)
    f |= _O_RDWR;
  else
    f |= _O_RDONLY;
  if (rflags & 64)
    f |= _O_CREAT;
  if (rflags & 128)
    f |= _O_EXCL;
  if (rflags & 512)
    f |= _O_TRUNC;
  if (rflags & 1024)
    f |= _O_APPEND;
  f |= _O_BINARY;
  int fd = _open((const char *)rpath, f, (int)rmode);
  if (fd < 0)
    return rt_tag_v((int64_t)-errno);
#else
  int fd = open((const char *)rpath, (int)rflags, (mode_t)rmode);
#endif
  return rt_tag_v((int64_t)fd);
}

/*
 * Native NYIR passes descriptors and scalar flags unboxed.  Keep this
 * explicit raw entry point paired with the native __read_off/__close bridges;
 * routing native __open through rt_open would return a tagged fd that the
 * raw consumers interpret as a different descriptor.
 */
int64_t rt_open_raw(int64_t path, int64_t flags, int64_t mode) {
  const char *rpath = (const char *)(uintptr_t)path;
#ifdef _WIN32
  int f = 0;
  if (flags & 1)
    f |= _O_WRONLY;
  else if (flags & 2)
    f |= _O_RDWR;
  else
    f |= _O_RDONLY;
  if (flags & 64)
    f |= _O_CREAT;
  if (flags & 128)
    f |= _O_EXCL;
  if (flags & 512)
    f |= _O_TRUNC;
  if (flags & 1024)
    f |= _O_APPEND;
  f |= _O_BINARY;
  int fd = _open(rpath, f, (int)mode);
  return fd < 0 ? -(int64_t)errno : (int64_t)fd;
#else
  int fd = open(rpath, (int)flags, (mode_t)mode);
  return fd < 0 ? -(int64_t)errno : (int64_t)fd;
#endif
}

int64_t rt_close_raw(int64_t fd) {
#ifdef _WIN32
  int r = _close((int)fd);
#else
  int r = close((int)fd);
#endif
  return r < 0 ? -(int64_t)errno : (int64_t)r;
}

int64_t rt_close(int64_t fd) {
  RT_UNTAG_INT(fd);
#ifdef _WIN32
  int r = _close((int)fd);
  if (r < 0)
    r = -errno;
#else
  int r = close((int)fd);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_ioctl(int64_t fd, int64_t req, int64_t arg) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(req);
  RT_UNTAG_INT(arg);
#ifdef _WIN32
  int r = -1;
#else
  int r = ioctl((int)fd, (unsigned long)req, (void *)(uintptr_t)arg);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_clock_gettime(int64_t clk, int64_t ts_ptr) {
  RT_UNTAG_INT(clk);
  RT_UNTAG_INT(ts_ptr);
#ifdef _WIN32
  if (!ts_ptr)
    return (int64_t)-1;
  int64_t *t = (int64_t *)(uintptr_t)ts_ptr;
  if (clk == 0) {
    FILETIME ft;
    ULARGE_INTEGER uli;
    GetSystemTimeAsFileTime(&ft);
    uli.LowPart = ft.dwLowDateTime;
    uli.HighPart = ft.dwHighDateTime;
    uint64_t t100 = uli.QuadPart;
    const uint64_t EPOCH = 116444736000000000ULL;
    if (t100 < EPOCH)
      t100 = EPOCH;
    t100 -= EPOCH;
    uint64_t sec = t100 / 10000000ULL;
    uint64_t nsec = (t100 % 10000000ULL) * 100ULL;
    t[0] = (int64_t)sec;
    t[1] = (int64_t)nsec;
  } else {
    LARGE_INTEGER freq, counter;
    if (!QueryPerformanceFrequency(&freq) ||
        !QueryPerformanceCounter(&counter) || freq.QuadPart == 0) {
      return (int64_t)-1;
    }
    uint64_t sec = (uint64_t)counter.QuadPart / (uint64_t)freq.QuadPart;
    uint64_t rem = (uint64_t)counter.QuadPart % (uint64_t)freq.QuadPart;
    uint64_t nsec = (uint64_t)((rem * 1000000000ULL) / (uint64_t)freq.QuadPart);
    t[0] = (int64_t)sec;
    t[1] = (int64_t)nsec;
  }
  return (int64_t)((0 << 1) | 1);
#else
  int r = clock_gettime((clockid_t)clk, (struct timespec *)(uintptr_t)ts_ptr);
  return rt_tag_v((int64_t)r);
#endif
}

int64_t rt_nanosleep(int64_t ts_ptr) {
  RT_UNTAG_INT(ts_ptr);
#ifdef _WIN32
  if (!ts_ptr)
    return (int64_t)-1;
  int64_t sec = ((int64_t *)(uintptr_t)ts_ptr)[0];
  int64_t nsec = ((int64_t *)(uintptr_t)ts_ptr)[1];
  int64_t ms = sec * 1000 + nsec / 1000000;
  if (ms < 0)
    ms = 0;
  Sleep((DWORD)ms);
  return (int64_t)((0 << 1) | 1);
#else
  int r = nanosleep((const struct timespec *)(uintptr_t)ts_ptr, NULL);
  return rt_tag_v((int64_t)r);
#endif
}

/*
 * time and scheduler
 */
int64_t rt_time_seconds(void) {
#ifdef _WIN32
  FILETIME ft;
  ULARGE_INTEGER uli;
  GetSystemTimeAsFileTime(&ft);
  uli.LowPart = ft.dwLowDateTime;
  uli.HighPart = ft.dwHighDateTime;
  uint64_t t100 = uli.QuadPart;
  const uint64_t EPOCH = 116444736000000000ULL;
  if (t100 < EPOCH)
    t100 = EPOCH;
  return rt_tag_v((int64_t)((t100 - EPOCH) / 10000000ULL));
#else
  struct timespec ts;
  if (clock_gettime(CLOCK_REALTIME, &ts) != 0)
    return rt_tag_v(0);
  return rt_tag_v((int64_t)ts.tv_sec);
#endif
}

int64_t rt_time_milliseconds(void) {
#ifdef _WIN32
  FILETIME ft;
  ULARGE_INTEGER uli;
  GetSystemTimeAsFileTime(&ft);
  uli.LowPart = ft.dwLowDateTime;
  uli.HighPart = ft.dwHighDateTime;
  uint64_t t100 = uli.QuadPart;
  const uint64_t EPOCH = 116444736000000000ULL;
  if (t100 < EPOCH)
    t100 = EPOCH;
  return rt_tag_v((int64_t)((t100 - EPOCH) / 10000ULL));
#else
  struct timespec ts;
  if (clock_gettime(CLOCK_REALTIME, &ts) != 0)
    return rt_tag_v(0);
  return rt_tag_v((int64_t)(ts.tv_sec * 1000 + ts.tv_nsec / 1000000));
#endif
}

/*
 * Raw (untagged) monotonic nanoseconds for benchmark timing.  rt_ticks_ns
 * returns the tagged encoding, and raw subtraction of two tagged words
 * doubled every self-timed measurement; this entry returns the plain clock
 * value so `t1 - t0` in user code is the true elapsed time.
 */
int64_t rt_monotonic_ns_raw(void) {
#ifdef _WIN32
  LARGE_INTEGER freq, counter;
  if (!QueryPerformanceFrequency(&freq) || !QueryPerformanceCounter(&counter) ||
      freq.QuadPart == 0)
    return 0;
  uint64_t sec = (uint64_t)counter.QuadPart / (uint64_t)freq.QuadPart;
  uint64_t rem = (uint64_t)counter.QuadPart % (uint64_t)freq.QuadPart;
  uint64_t nsec = (rem * 1000000000ULL) / (uint64_t)freq.QuadPart;
  return (int64_t)(sec * 1000000000ULL + nsec);
#else
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
    return 0;
  return (int64_t)((uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec);
#endif
}

int64_t rt_ticks_ns(void) {
#ifdef _WIN32
  LARGE_INTEGER freq, counter;
  if (!QueryPerformanceFrequency(&freq) || !QueryPerformanceCounter(&counter) ||
      freq.QuadPart == 0) {
    return rt_tag_v(0);
  }
  uint64_t sec = (uint64_t)counter.QuadPart / (uint64_t)freq.QuadPart;
  uint64_t rem = (uint64_t)counter.QuadPart % (uint64_t)freq.QuadPart;
  uint64_t nsec = (rem * 1000000000ULL) / (uint64_t)freq.QuadPart;
  uint64_t total = sec * 1000000000ULL + nsec;
#else
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
    return rt_tag_v(0);
  uint64_t total = (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
#endif
  if (total > (uint64_t)INT64_MAX / 2u)
    total = (uint64_t)INT64_MAX / 2u;
  return rt_tag_v((int64_t)total);
}

int64_t rt_msleep_ms(int64_t ms) {
  RT_UNTAG_INT(ms);
  if (ms < 0)
    ms = 0;
#ifdef _WIN32
  Sleep((DWORD)ms);
#else
  struct timespec req;
  req.tv_sec = (time_t)(ms / 1000);
  req.tv_nsec = (long)((ms % 1000) * 1000000);
  while (nanosleep(&req, &req) != 0 && errno == EINTR) {
  }
#endif
  return rt_tag_v(0);
}

int64_t rt_web_fetch(int64_t url) {
  (void)url;
  return rt_tag_v(0);
}

int64_t rt_web_present_rgba(int64_t pixels, int64_t width, int64_t height) {
  (void)pixels;
  (void)width;
  (void)height;
  return rt_tag_v(0);
}

int64_t rt_web_clipboard_write(int64_t text) {
  (void)text;
  return rt_tag_v(0);
}

int64_t rt_web_clipboard_read(void) { return rt_tag_v(0); }

#ifndef _WIN32
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

typedef struct nyWsSocket_t {
  int fd;
  bool open;
} nyWsSocket_t;

#define NY_MAX_WS_SOCKETS 64
static nyWsSocket_t g_ws_sockets[NY_MAX_WS_SOCKETS] = {0};
static atomic_flag g_ws_lock = ATOMIC_FLAG_INIT;

static void ny_ws_lock(void) {
  while (atomic_flag_test_and_set_explicit(&g_ws_lock, memory_order_acquire)) {
#if defined(__x86_64__) || defined(__i386__)
    __builtin_ia32_pause();
#elif defined(__aarch64__)
    __asm__ __volatile__("yield");
#endif
  }
}

static void ny_ws_unlock(void) {
  atomic_flag_clear_explicit(&g_ws_lock, memory_order_release);
}

static int ny_ws_alloc_handle(int fd) {
  ny_ws_lock();
  int res = -1;
  for (int i = 1; i < NY_MAX_WS_SOCKETS; i++) {
    if (!g_ws_sockets[i].open) {
      g_ws_sockets[i].fd = fd;
      g_ws_sockets[i].open = true;
      res = i;
      break;
    }
  }
  ny_ws_unlock();
  return res;
}

int64_t rt_websocket_open(int64_t rurl) {
  const char *url = (const char *)(uintptr_t)rt_untag_v(rurl);
  if (!url || !*url)
    return rt_tag_v(-1);
  const char *p = url;
  if (strncmp(p, "ws://", 5) == 0)
    p += 5;
  else if (strncmp(p, "wss://", 6) == 0)
    p += 6;
  char host[256] = {0};
  int port = 80;
  const char *slash = strchr(p, '/');
  const char *colon = strchr(p, ':');
  size_t host_len = slash ? (size_t)(slash - p) : strlen(p);
  if (colon && colon < (slash ? slash : p + host_len)) {
    host_len = (size_t)(colon - p);
    port = atoi(colon + 1);
  }
  if (host_len >= sizeof(host))
    return rt_tag_v(-1);
  memcpy(host, p, host_len);
  host[host_len] = '\0';

#ifdef _WIN32
  return rt_tag_v(-1);
#else
  struct hostent *he = gethostbyname(host);
  if (!he)
    return rt_tag_v(-1);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd < 0)
    return rt_tag_v(-1);
  struct sockaddr_in addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_port = htons((uint16_t)port);
  memcpy(&addr.sin_addr, he->h_addr_list[0], (size_t)he->h_length);
  if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
    close(fd);
    return rt_tag_v(-1);
  }
  char req[512];
  snprintf(req, sizeof(req),
           "GET / HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: "
           "Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n",
           host);
  if (send(fd, req, strlen(req), 0) < 0) {
    close(fd);
    return rt_tag_v(-1);
  }
  int h = ny_ws_alloc_handle(fd);
  return rt_tag_v(h > 0 ? h : -1);
#endif
}

int64_t rt_websocket_state(int64_t rhandle) {
  int h = (int)(is_int(rhandle) ? (rhandle >> 1) : rhandle);
  ny_ws_lock();
  bool open = (h > 0 && h < NY_MAX_WS_SOCKETS) ? g_ws_sockets[h].open : false;
  ny_ws_unlock();
  return rt_tag_v(open ? 1 : 3);
}

int64_t rt_websocket_send(int64_t rhandle, int64_t rtext) {
  int h = (int)(is_int(rhandle) ? (rhandle >> 1) : rhandle);
  ny_ws_lock();
  bool open = (h > 0 && h < NY_MAX_WS_SOCKETS) ? g_ws_sockets[h].open : false;
  int fd = open ? g_ws_sockets[h].fd : -1;
  ny_ws_unlock();
  if (!open || fd < 0)
    return rt_tag_v(-1);
  const char *text = (const char *)(uintptr_t)rt_untag_v(rtext);
  if (!text)
    return rt_tag_v(-1);
  size_t len = strlen(text);
#ifdef _WIN32
  return rt_tag_v(-1);
#else
  uint8_t header[10];
  size_t hlen = 0;
  header[0] = 0x81; /* Final text frame */
  if (len <= 125) {
    header[1] = 0x80 | (uint8_t)len; /* Masked bit set */
    hlen = 2;
  } else if (len <= 65535) {
    header[1] = 0x80 | 126;
    header[2] = (uint8_t)(len >> 8);
    header[3] = (uint8_t)(len & 0xFF);
    hlen = 4;
  } else {
    return rt_tag_v(-1);
  }
  uint8_t mask[4] = {0x12, 0x34, 0x56, 0x78};
  memcpy(header + hlen, mask, 4);
  hlen += 4;
  if (send(fd, header, hlen, 0) < 0)
    return rt_tag_v(-1);
  uint8_t *masked_payload = malloc(len);
  if (!masked_payload)
    return rt_tag_v(-1);
  for (size_t i = 0; i < len; i++)
    masked_payload[i] = (uint8_t)text[i] ^ mask[i % 4];
  ssize_t sent = send(fd, masked_payload, len, 0);
  free(masked_payload);
  return rt_tag_v(sent == (ssize_t)len ? 0 : -1);
#endif
}

int64_t rt_websocket_receive(int64_t rhandle) {
  int h = (int)(is_int(rhandle) ? (rhandle >> 1) : rhandle);
  ny_ws_lock();
  bool open = (h > 0 && h < NY_MAX_WS_SOCKETS) ? g_ws_sockets[h].open : false;
  int fd = open ? g_ws_sockets[h].fd : -1;
  ny_ws_unlock();
  if (!open || fd < 0)
    return rt_tag_v(0);
#ifdef _WIN32
  return rt_tag_v(0);
#else
  uint8_t hdr[2];
  if (recv(fd, hdr, 2, 0) < 2)
    return rt_tag_v(0);
  size_t len = hdr[1] & 0x7F;
  if (len == 126) {
    uint8_t ext[2];
    if (recv(fd, ext, 2, 0) < 2)
      return rt_tag_v(0);
    len = ((size_t)ext[0] << 8) | ext[1];
  }
  char *buf = malloc(len + 1);
  if (!buf)
    return rt_tag_v(0);
  ssize_t read_bytes = recv(fd, buf, len, 0);
  if (read_bytes < (ssize_t)len) {
    free(buf);
    return rt_tag_v(0);
  }
  buf[len] = '\0';
  int64_t res = (int64_t)(uintptr_t)buf;
  return rt_tag_v(res);
#endif
}

int64_t rt_websocket_close(int64_t rhandle) {
  int h = (int)(is_int(rhandle) ? (rhandle >> 1) : rhandle);
  ny_ws_lock();
  if (h <= 0 || h >= NY_MAX_WS_SOCKETS || !g_ws_sockets[h].open) {
    ny_ws_unlock();
    return rt_tag_v(0);
  }
  int fd = g_ws_sockets[h].fd;
  g_ws_sockets[h].open = false;
  g_ws_sockets[h].fd = 0;
  ny_ws_unlock();
#ifndef _WIN32
  uint8_t close_frame[6] = {0x88, 0x80, 0x12, 0x34, 0x56, 0x78};
  send(fd, close_frame, sizeof(close_frame), 0);
  close(fd);
#endif
  return rt_tag_v(0);
}

int64_t rt_getpid(void) {
#ifdef _WIN32
  int pid = _getpid();
#else
  int pid = getpid();
#endif
  return rt_tag_v((int64_t)pid);
}

int64_t rt_getppid(void) {
#ifdef _WIN32
  int ppid = 0;
#else
  int ppid = getppid();
#endif
  return rt_tag_v((int64_t)ppid);
}

int64_t rt_getuid(void) {
#ifdef _WIN32
  int uid = 0;
#else
  int uid = getuid();
#endif
  return rt_tag_v((int64_t)uid);
}

int64_t rt_getgid(void) {
#ifdef _WIN32
  int gid = 0;
#else
  int gid = getgid();
#endif
  return rt_tag_v((int64_t)gid);
}

int64_t rt_getlogin(void) {
#ifdef _WIN32
  const char *name = getenv("USERNAME");
#else
  const char *name = getlogin();
#endif
  return name && *name ? rt_alloc_string(name) : 0;
}

int64_t rt_gettimeofday(int64_t tv, int64_t tz) {
#ifdef _WIN32
  (void)tv;
  (void)tz;
  return -1;
#else
  if (is_int(tv))
    tv = rt_untag_v(tv);
  if (is_int(tz))
    tz = rt_untag_v(tz);
  return gettimeofday((struct timeval *)(uintptr_t)tv,
                      (struct timezone *)(uintptr_t)tz);
#endif
}

int64_t rt_getcwd(int64_t buf, int64_t size) {
  RT_UNTAG_INT(buf);
  RT_UNTAG_INT(size);
#ifdef _WIN32
  char *r = _getcwd((char *)(uintptr_t)buf, (int)size);
#else
  char *r = getcwd((char *)(uintptr_t)buf, (size_t)size);
#endif
  if (!r)
    return (int64_t)-1;
  int64_t len = (int64_t)strlen(r);
  return rt_tag_v((int64_t)len);
}

int64_t rt_access(int64_t path, int64_t mode) {
  intptr_t rpath = rt_os_path_cstr(path);
  int64_t rmode = (mode & 1) ? (mode >> 1) : mode;
  int r = ny_access((const char *)rpath, (int)rmode);
  return rt_tag_v((int64_t)r);
}

int64_t rt_unlink(int64_t path) {
  intptr_t rpath = rt_os_path_cstr(path);
#ifdef _WIN32
  int r = _unlink((const char *)rpath);
  if (r < 0)
    r = -errno;
#else
  int r = unlink((const char *)rpath);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_mkdir(int64_t path) {
  intptr_t rpath = rt_os_path_cstr(path);
#ifdef _WIN32
  int r = _mkdir((const char *)rpath);
  if (r < 0)
    r = -errno;
#else
  int r = mkdir((const char *)rpath, 0755);
  if (r < 0)
    r = -errno;
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_rmdir(int64_t path) {
  intptr_t rpath = rt_os_path_cstr(path);
#ifdef _WIN32
  int r = _rmdir((const char *)rpath);
  if (r < 0)
    r = -errno;
#else
  int r = rmdir((const char *)rpath);
  if (r < 0)
    r = -errno;
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_rename(int64_t old_path, int64_t new_path) {
  intptr_t rold = rt_os_path_cstr(old_path);
  intptr_t rnew = rt_os_path_cstr(new_path);
#ifdef _WIN32
  int r = MoveFileExA((const char *)rold, (const char *)rnew,
                      MOVEFILE_REPLACE_EXISTING)
              ? 0
              : -((int)GetLastError());
#else
  int r = rename((const char *)rold, (const char *)rnew);
  if (r < 0)
    r = -errno;
#endif
  return rt_tag_v((int64_t)r);
}

/*
 * The filesystem library passes native string pointers along with raw file
 * descriptors. Do not format those pointers through rt_any_to_cstr: the
 * raw call contract is paired with __open_raw and returns an untagged status.
 */
int64_t rt_rename_raw(int64_t old_path, int64_t new_path) {
  const char *old_name = (const char *)(uintptr_t)old_path;
  const char *new_name = (const char *)(uintptr_t)new_path;
#ifdef _WIN32
  return MoveFileExA(old_name, new_name, MOVEFILE_REPLACE_EXISTING)
             ? 0
             : -((int64_t)GetLastError());
#else
  int result = rename(old_name, new_name);
  return result < 0 ? -(int64_t)errno : (int64_t)result;
#endif
}

int64_t rt_pipe(int64_t fds_ptr) {
  RT_UNTAG_INT(fds_ptr);
#ifdef _WIN32
  int r = -1;
  if (fds_ptr) {
    int fds[2];
    r = _pipe(fds, 4096, _O_BINARY);
    if (r == 0) {
      ((int32_t *)(uintptr_t)fds_ptr)[0] = fds[0];
      ((int32_t *)(uintptr_t)fds_ptr)[1] = fds[1];
    }
  }
#else
  int r = pipe((int *)(uintptr_t)fds_ptr);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_dup2(int64_t oldfd, int64_t newfd) {
  RT_UNTAG_INT(oldfd);
  RT_UNTAG_INT(newfd);
#ifdef _WIN32
  int r = _dup2((int)oldfd, (int)newfd);
#else
  int r = dup2((int)oldfd, (int)newfd);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_fork(void) {
#ifdef _WIN32
  int r = -1;
#else
  int r = fork();
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_wait4(int64_t pid, int64_t status_ptr, int64_t options) {
  RT_UNTAG_INT(pid);
  RT_UNTAG_INT(status_ptr);
  RT_UNTAG_INT(options);
#ifdef _WIN32
  int r = -1;
#else
  int r = waitpid((pid_t)pid, (int *)(uintptr_t)status_ptr, (int)options);
#endif
  return rt_tag_v((int64_t)r);
}

extern int64_t rt_print_flush(void);

static void rt_tty_atexit_restore(void);

int64_t rt_exit(int64_t code) {
  RT_UNTAG_INT(code);
  rt_print_flush();
  /*
   * _exit skips atexit handlers, so a program that calls exit() while its
   * terminal is raw would leave it raw, on the alternate screen, with no
   * cursor.
   */
  rt_tty_atexit_restore();
#ifdef _WIN32
  ExitProcess((unsigned int)code);
#else
  _exit((int)code);
#endif
  return (int64_t)((0 << 1) | 1);
}

int64_t rt_enable_vt(void) {
#ifdef _WIN32
  int ok = 0;
  HANDLE h = GetStdHandle(STD_OUTPUT_HANDLE);
  if (h != INVALID_HANDLE_VALUE) {
    DWORD mode = 0;
    if (GetConsoleMode(h, &mode)) {
      mode |= ENABLE_VIRTUAL_TERMINAL_PROCESSING;
      if (SetConsoleMode(h, mode))
        ok = 1;
    }
  }
  h = GetStdHandle(STD_ERROR_HANDLE);
  if (h != INVALID_HANDLE_VALUE) {
    DWORD mode = 0;
    if (GetConsoleMode(h, &mode)) {
      mode |= ENABLE_VIRTUAL_TERMINAL_PROCESSING;
      if (SetConsoleMode(h, mode))
        ok = 1;
    }
  }
  if (!ok)
    return (int64_t)-1;
  return (int64_t)((0 << 1) | 1);
#else
  return (int64_t)((0 << 1) | 1);
#endif
}

/*
 * terminal state and signal cleanup
 */
#ifdef _WIN32
static int rt_tty_mode_saved = 0;
static DWORD rt_tty_mode_prev = 0;
#else
static int rt_tty_mode_saved = 0;
static struct termios rt_tty_mode_prev;
#endif

static int rt_tty_atexit_registered = 0;

static void rt_tty_atexit_restore(void) {
  if (!rt_tty_mode_saved)
    return;
#ifdef _WIN32
  HANDLE hIn = GetStdHandle(STD_INPUT_HANDLE);
  if (hIn != INVALID_HANDLE_VALUE)
    SetConsoleMode(hIn, rt_tty_mode_prev);
#else
  tcsetattr(STDIN_FILENO, TCSANOW, &rt_tty_mode_prev);
  /*
   * Still raw at exit means the program left without its own teardown
   * (exit() from a frame loop, a panic). A full-screen program is then
   * usually on the alternate screen with the cursor hidden; put the
   * terminal back: default attributes, visible cursor, primary screen.
   */
  if (isatty(STDOUT_FILENO)) {
    static const char reset[] = "\x1b[0m\x1b[?25h\x1b[?1049l";
    ssize_t ignored = write(STDOUT_FILENO, reset, sizeof(reset) - 1);
    (void)ignored;
  }
#endif
  rt_tty_mode_saved = 0;
}

int64_t rt_openpty(int64_t fds_ptr) {
  intptr_t ptr = (intptr_t)rt_untag_v(fds_ptr);
#if !defined(_WIN32)
  int m, s;
  int r = openpty(&m, &s, NULL, NULL, NULL);
  if (r == 0) {
    if (ptr) {
      ((int32_t *)ptr)[0] = m;
      ((int32_t *)ptr)[1] = s;
    }
  } else {
    r = -errno;
  }
  return rt_tag_v((int64_t)r);
#else
  (void)ptr;
  return rt_tag_v((int64_t)-1);
#endif
}

int64_t rt_setsid(void) {
#ifdef _WIN32
  return rt_tag_v((int64_t)-1);
#else
  return rt_tag_v((int64_t)setsid());
#endif
}

int64_t rt_tty_raw(int64_t enable) {
  RT_UNTAG_INT(enable);
#ifdef _WIN32
  HANDLE hIn = GetStdHandle(STD_INPUT_HANDLE);
  if (hIn == INVALID_HANDLE_VALUE)
    return rt_tag_v((int64_t)-1);
  if (enable) {
    DWORD mode = 0;
    if (!GetConsoleMode(hIn, &mode))
      return rt_tag_v((int64_t)-1);
    if (!rt_tty_mode_saved) {
      rt_tty_mode_prev = mode;
      rt_tty_mode_saved = 1;
    }
    mode &= ~(ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT);
    if (!SetConsoleMode(hIn, mode))
      return rt_tag_v((int64_t)-1);
    (void)rt_tty_install_cleanup();
    if (!rt_tty_atexit_registered) {
      atexit(rt_tty_atexit_restore);
      rt_tty_atexit_registered = 1;
    }
    return rt_tag_v((int64_t)0);
  }
  if (rt_tty_mode_saved && !SetConsoleMode(hIn, rt_tty_mode_prev))
    return rt_tag_v((int64_t)-1);
  rt_tty_mode_saved = 0;
  return rt_tag_v((int64_t)0);
#else
  if (enable) {
    if (!isatty(STDIN_FILENO))
      return rt_tag_v((int64_t)-1);
    struct termios t;
    if (tcgetattr(STDIN_FILENO, &t) != 0)
      return rt_tag_v((int64_t)-errno);
    if (!rt_tty_mode_saved) {
      rt_tty_mode_prev = t;
      rt_tty_mode_saved = 1;
    }
    t.c_lflag &= (tcflag_t) ~(ICANON | ECHO | ISIG);
#ifdef IEXTEN
    t.c_lflag &= (tcflag_t)~IEXTEN;
#endif
#ifdef IXON
    t.c_iflag &= (tcflag_t)~IXON;
#endif
#ifdef ICRNL
    t.c_iflag &= (tcflag_t)~ICRNL;
#endif
#ifdef BRKINT
    t.c_iflag &= (tcflag_t)~BRKINT;
#endif
#ifdef INPCK
    t.c_iflag &= (tcflag_t)~INPCK;
#endif
#ifdef ISTRIP
    t.c_iflag &= (tcflag_t)~ISTRIP;
#endif
#ifdef OPOST
    t.c_oflag &= (tcflag_t)~OPOST;
#endif
#ifdef CS8
    t.c_cflag |= CS8;
#endif
    t.c_cc[VMIN] = 1;
    t.c_cc[VTIME] = 0;
    if (tcsetattr(STDIN_FILENO, TCSANOW, &t) != 0)
      return rt_tag_v((int64_t)-errno);
    (void)rt_tty_install_cleanup();
    if (!rt_tty_atexit_registered) {
      atexit(rt_tty_atexit_restore);
      rt_tty_atexit_registered = 1;
    }
    return rt_tag_v((int64_t)0);
  }
  if (rt_tty_mode_saved &&
      tcsetattr(STDIN_FILENO, TCSANOW, &rt_tty_mode_prev) != 0)
    return rt_tag_v((int64_t)-errno);
  rt_tty_mode_saved = 0;
  return rt_tag_v((int64_t)0);
#endif
}

int64_t rt_tty_sane_fd(int64_t fd) {
  RT_UNTAG_INT(fd);
#ifdef _WIN32
  (void)fd;
  return rt_tag_v((int64_t)-1);
#else
  if (fd < 0 || !isatty((int)fd))
    return rt_tag_v((int64_t)-1);
  struct termios t;
  if (tcgetattr((int)fd, &t) != 0)
    return rt_tag_v((int64_t)-errno);
  t.c_lflag |= (tcflag_t)(ICANON | ECHO | ISIG);
#ifdef IEXTEN
  t.c_lflag |= (tcflag_t)IEXTEN;
#endif
#ifdef ICRNL
  t.c_iflag |= (tcflag_t)ICRNL;
#endif
#ifdef IXON
  t.c_iflag |= (tcflag_t)IXON;
#endif
#ifdef IUTF8
  t.c_iflag |= (tcflag_t)IUTF8;
#endif
#ifdef OPOST
  t.c_oflag |= (tcflag_t)OPOST;
#endif
#ifdef ONLCR
  t.c_oflag |= (tcflag_t)ONLCR;
#endif
  if (tcsetattr((int)fd, TCSANOW, &t) != 0)
    return rt_tag_v((int64_t)-errno);
  return rt_tag_v((int64_t)0);
#endif
}

int64_t rt_tty_isatty(int64_t fd) {
  RT_UNTAG_INT(fd);
#ifdef _WIN32
  (void)fd;
  return rt_tag_v((int64_t)0);
#else
  /*
   * Runtime calls use the normal Ny value ABI.  Native lowering unwraps this
   * tagged integer after the call; returning raw 0/1 makes true become zero
   * there and causes every TUI program to take its non-interactive path.
   */
  return rt_tag_v(fd >= 0 && isatty((int)fd) ? 1 : 0);
#endif
}

/*
 * Native NYIR passes file descriptors unboxed.  Keep this bridge separate
 * from the interpreter-ABI entry above: small raw descriptors 0/1/2 are
 * indistinguishable from tagged immediates to the legacy helper.
 */
int64_t rt_tty_isatty_raw(int64_t fd) {
#ifdef _WIN32
  return fd >= 0 && _isatty((int)fd) ? 1 : 0;
#else
  return fd >= 0 && isatty((int)fd) ? 1 : 0;
#endif
}

#ifndef _WIN32
#include <signal.h>
static volatile sig_atomic_t rt_tty_sig_installed = 0;
static struct sigaction rt_tty_old_sigint;
static struct sigaction rt_tty_old_sigterm;
static struct sigaction rt_tty_old_sigquit;
static struct sigaction rt_tty_old_sighup;

static struct sigaction *rt_tty_old_sigaction(int sig) {
  if (sig == SIGINT)
    return &rt_tty_old_sigint;
  if (sig == SIGTERM)
    return &rt_tty_old_sigterm;
#ifdef SIGQUIT
  if (sig == SIGQUIT)
    return &rt_tty_old_sigquit;
#endif
#ifdef SIGHUP
  if (sig == SIGHUP)
    return &rt_tty_old_sighup;
#endif
  return NULL;
}

static void rt_tty_sig_restore(int sig) {
  int had_tty_mode = rt_tty_mode_saved;

  if (rt_tty_mode_saved) {
    tcsetattr(STDIN_FILENO, TCSANOW, &rt_tty_mode_prev);
    rt_tty_mode_saved = 0;
  }

  if (had_tty_mode) {
    static const char cleanup[] = "\033[0m"
                                  "\033[?25h"
                                  "\033[?7h"
                                  "\033[?1049l"
                                  "\033[?2004l"
                                  "\033[?1000l"
                                  "\033[?1002l"
                                  "\033[?1003l"
                                  "\033[?1006l"
                                  "\033[2K\r";
    write(STDOUT_FILENO, cleanup, sizeof(cleanup) - 1);
    fsync(STDOUT_FILENO);
  }

  struct sigaction *old = rt_tty_old_sigaction(sig);
  if (old)
    sigaction(sig, old, NULL);
  else
    signal(sig, SIG_DFL);
  raise(sig);
}

int64_t rt_tty_install_cleanup(void) {
  if (rt_tty_sig_installed)
    return 0;
  struct sigaction sa;
  unsigned char *_p_sa = (unsigned char *)&sa;
  for (size_t _i_sa = 0; _i_sa < sizeof(sa); _i_sa++)
    _p_sa[_i_sa] = 0;
  sa.sa_handler = rt_tty_sig_restore;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESETHAND;
  sigaction(SIGINT, &sa, &rt_tty_old_sigint);
  sigaction(SIGTERM, &sa, &rt_tty_old_sigterm);
#ifdef SIGQUIT
  sigaction(SIGQUIT, &sa, &rt_tty_old_sigquit);
#endif
#ifdef SIGHUP
  sigaction(SIGHUP, &sa, &rt_tty_old_sighup);
#endif
  rt_tty_sig_installed = 1;
  return 0;
}
#else
int64_t rt_tty_install_cleanup(void) { return 0; }
#endif

int64_t rt_tty_pending(void) {
#ifdef _WIN32
  return rt_tag_v((int64_t)(_kbhit() ? 1 : 0));
#else
  int n = 0;
  if (ioctl(STDIN_FILENO, FIONREAD, &n) < 0)
    return rt_tag_v((int64_t)0);
  if (n < 0)
    n = 0;
  return rt_tag_v((int64_t)n);
#endif
}

/*
 * Native NYIR uses unboxed status/count results.  Keep the interpreter ABI
 * above tagged while exposing an explicit raw bridge to terminal code.
 */
int64_t rt_tty_pending_raw(void) {
#ifdef _WIN32
  return _kbhit() ? 1 : 0;
#else
  int n = 0;
  if (ioctl(STDIN_FILENO, FIONREAD, &n) < 0 || n < 0)
    return 0;
  return n;
#endif
}

int64_t rt_tty_raw_raw(int64_t enable) {
  int64_t result = rt_tty_raw(rt_tag_v(enable));
  return is_int(result) ? rt_untag_v(result) : result;
}

int64_t rt_tty_size(int64_t out_ptr) {
  RT_UNTAG_INT(out_ptr);
  if (!out_ptr)
    return rt_tag_v((int64_t)-1);
#ifdef _WIN32
  HANDLE h = GetStdHandle(STD_OUTPUT_HANDLE);
  if (h == INVALID_HANDLE_VALUE)
    h = GetStdHandle(STD_ERROR_HANDLE);
  if (h == INVALID_HANDLE_VALUE)
    return rt_tag_v((int64_t)-1);
  CONSOLE_SCREEN_BUFFER_INFO info;
  if (!GetConsoleScreenBufferInfo(h, &info))
    return rt_tag_v((int64_t)-1);
  int cols = (int)(info.srWindow.Right - info.srWindow.Left + 1);
  int rows = (int)(info.srWindow.Bottom - info.srWindow.Top + 1);
  if (cols <= 0)
    cols = (int)info.dwSize.X;
  if (rows <= 0)
    rows = (int)info.dwSize.Y;
  if (cols <= 0 || rows <= 0)
    return rt_tag_v((int64_t)-1);
  ((int32_t *)(uintptr_t)out_ptr)[0] = (int32_t)cols;
  ((int32_t *)(uintptr_t)out_ptr)[1] = (int32_t)rows;
  return rt_tag_v((int64_t)0);
#else
  struct winsize ws;
  if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) != 0) {
    if (ioctl(STDIN_FILENO, TIOCGWINSZ, &ws) != 0)
      return rt_tag_v((int64_t)-1);
  }
  int cols = (int)ws.ws_col;
  int rows = (int)ws.ws_row;
  if (cols <= 0 || rows <= 0)
    return rt_tag_v((int64_t)-1);
  ((int32_t *)(uintptr_t)out_ptr)[0] = (int32_t)cols;
  ((int32_t *)(uintptr_t)out_ptr)[1] = (int32_t)rows;
  return rt_tag_v((int64_t)0);
#endif
}

/*
 * Native replacement for the interpreter-ABI core.term leaf.
 */
int64_t rt_terminal_size_raw(void) {
  int32_t dims[2] = {0, 0};
  int64_t status = rt_tty_size((int64_t)(uintptr_t)dims);
  int64_t cols = 0;
  int64_t rows = 0;
  if (is_int(status) && (status >> 1) == 0 && dims[0] > 0 && dims[1] > 0) {
    cols = dims[0];
    rows = dims[1];
  } else {
    const char *columns = getenv("COLUMNS");
    const char *lines = getenv("LINES");
    if (columns && lines) {
      char *end_columns = NULL;
      char *end_lines = NULL;
      long parsed_columns = strtol(columns, &end_columns, 10);
      long parsed_lines = strtol(lines, &end_lines, 10);
      if (end_columns != columns && *end_columns == '\0' &&
          end_lines != lines && *end_lines == '\0' && parsed_columns > 0 &&
          parsed_lines > 0) {
        cols = parsed_columns;
        rows = parsed_lines;
      }
    }
    if (cols <= 0 || rows <= 0) {
      cols = 80;
      rows = 24;
    }
  }
  /*
   * Descriptor slots store raw integer payloads plus their tag separately.
   * The tagged setter removes the integer tag once; using the raw setter here
   * stores 2*n+1 as the payload, so `.get()` reports doubled terminal sizes.
   */
  int64_t out = rt_tbuf_new_raw(2, 24);
  if (!out)
    return 0;
  rt_tbuf_set_tagged(out, 0, rt_tag_v(cols));
  rt_tbuf_set_tagged(out, 1, rt_tag_v(rows));
  return out;
}

/*
 * Raw-C-string implementation of core.term.color().
 */
int64_t rt_color_raw(int64_t text, int64_t color) {
  const char *code = "\033[37m";
  if (rt_native_is_str(color)) {
    const char *name = (const char *)(uintptr_t)color;
    if (strcmp(name, "black") == 0)
      code = "\033[30m";
    else if (strcmp(name, "red") == 0)
      code = "\033[31m";
    else if (strcmp(name, "green") == 0)
      code = "\033[32m";
    else if (strcmp(name, "yellow") == 0)
      code = "\033[33m";
    else if (strcmp(name, "blue") == 0)
      code = "\033[34m";
    else if (strcmp(name, "magenta") == 0)
      code = "\033[35m";
    else if (strcmp(name, "cyan") == 0)
      code = "\033[36m";
    else if (strcmp(name, "gray") == 0)
      code = "\033[90m";
  }
  int64_t prefixed = rt_cstr_concat((int64_t)(uintptr_t)code, text);
  return prefixed ? rt_cstr_concat(prefixed, (int64_t)(uintptr_t)"\033[0m") : 0;
}

typedef struct {
  int64_t width;
  int64_t height;
  char *cells;
  unsigned char *colors;
  unsigned char *attrs;
  char *shown_cells;
  unsigned char *shown_colors;
  unsigned char *shown_attrs;
  char *frame_buf;
  size_t frame_buf_cap;
} ny_native_canvas_t;

int64_t rt_canvas(int64_t width, int64_t height) {
  if (width < 0)
    width = 0;
  if (height < 0)
    height = 0;
  if (width != 0 && (uint64_t)height > SIZE_MAX / (uint64_t)width)
    return 0;
  size_t count = (size_t)width * (size_t)height;
  if (count > SIZE_MAX / 8)
    return 0;
  ny_native_canvas_t *canvas = (ny_native_canvas_t *)calloc(1, sizeof(*canvas));
  if (!canvas)
    return 0;
  canvas->width = width;
  canvas->height = height;
  canvas->cells = (char *)calloc(count ? count : 1, 8);
  canvas->colors = (unsigned char *)calloc(count ? count : 1, 1);
  canvas->attrs = (unsigned char *)calloc(count ? count : 1, 1);
  if (!canvas->cells || !canvas->colors || !canvas->attrs) {
    free(canvas->cells);
    free(canvas->colors);
    free(canvas->attrs);
    free(canvas);
    return 0;
  }
  for (size_t i = 0; i < count; ++i)
    canvas->cells[i * 8] = ' ';
  return (int64_t)(uintptr_t)canvas;
}

int64_t rt_canvas_clear(int64_t canvas) {
  ny_native_canvas_t *c = (ny_native_canvas_t *)(uintptr_t)canvas;
  if (!c || !c->cells)
    return canvas;
  size_t count = (size_t)c->width * (size_t)c->height;
  for (size_t i = 0; i < count; ++i) {
    memset(c->cells + i * 8, 0, 8);
    c->cells[i * 8] = ' ';
    c->colors[i] = 0;
    c->attrs[i] = 0;
  }
  return canvas;
}

int64_t rt_canvas_free(int64_t canvas) {
  ny_native_canvas_t *c = (ny_native_canvas_t *)(uintptr_t)canvas;
  if (!c)
    return 0;
  free(c->cells);
  free(c->colors);
  free(c->attrs);
  free(c->shown_cells);
  free(c->shown_colors);
  free(c->shown_attrs);
  free(c->frame_buf);
  free(c);
  return 0;
}

static size_t rt_canvas_utf8_len(const unsigned char *s, size_t remaining) {
  return rt_utf8_valid_width(s, remaining);
}

static void rt_canvas_put_cell(ny_native_canvas_t *c, int64_t x, int64_t y,
                               const char *src, size_t len, int64_t color,
                               int64_t bold) {
  if (!c || !c->cells || x < 0 || y < 0 || x >= c->width || y >= c->height)
    return;
  size_t i = (size_t)y * (size_t)c->width + (size_t)x;
  char *dst = c->cells + i * 8;
  memset(dst, 0, 8);
  if (src && len) {
    if (len > 4)
      len = 4;
    memcpy(dst, src, len);
  } else
    dst[0] = ' ';
  c->colors[i] = (unsigned char)(color < 0 ? 0 : color > 255 ? 255 : color);
  c->attrs[i] = bold ? 1 : 0;
}

static void rt_canvas_refresh_changed(ny_native_canvas_t *c, size_t width,
                                      size_t height, size_t count) {
  if (!c->shown_cells) {
    c->shown_cells = (char *)malloc(count * 8);
    c->shown_colors = (unsigned char *)malloc(count);
    c->shown_attrs = (unsigned char *)malloc(count);
    if (!c->shown_cells || !c->shown_colors || !c->shown_attrs) {
      free(c->shown_cells);
      free(c->shown_colors);
      free(c->shown_attrs);
      c->shown_cells = NULL;
      c->shown_colors = NULL;
      c->shown_attrs = NULL;
      return;
    }
    memset(c->shown_cells, 0xff, count * 8);
    memset(c->shown_colors, 0xff, count);
    memset(c->shown_attrs, 0xff, count);
  }
  if (height > (SIZE_MAX - 64) / 2 || count > (SIZE_MAX - height * 2 - 64) / 40)
    return;
  size_t cap = count * 40 + height * 2 + 64;
  if (cap > c->frame_buf_cap) {
    char *frame_buf = (char *)realloc(c->frame_buf, cap);
    if (!frame_buf)
      return;
    c->frame_buf = frame_buf;
    c->frame_buf_cap = cap;
  }
  char *out = c->frame_buf;
  size_t p = 0;
#define NY_CANVAS_DIFF_BYTE(v) \
  do {                         \
    if (p < cap)               \
      out[p++] = (char)(v);    \
  } while (0)
  int last_color = -1, last_bold = -1;
  for (size_t y = 0; y < height; ++y) {
    size_t x = 0;
    while (x < width) {
      size_t i = y * width + x;
      char *cell = c->cells + i * 8;
      int visible = cell[0] != ' ';
      int changed = memcmp(cell, c->shown_cells + i * 8, 8) != 0 ||
                    (visible && (c->colors[i] != c->shown_colors[i] ||
                                 c->attrs[i] != c->shown_attrs[i]));
      if (!changed) {
        ++x;
        continue;
      }
      char cursor[32];
      int cursor_len =
          snprintf(cursor, sizeof(cursor), "\033[%zu;%zuH", y + 1, x + 1);
      for (int j = 0; j < cursor_len; ++j)
        NY_CANVAS_DIFF_BYTE(cursor[j]);
      do {
        i = y * width + x;
        cell = c->cells + i * 8;
        int color = c->colors[i], bold = c->attrs[i];
        /*
         * Foreground and bold do not affect blank cells; keep the active SGR.
         */
        if (cell[0] != ' ' && (color != last_color || bold != last_bold)) {
          NY_CANVAS_DIFF_BYTE(27);
          NY_CANVAS_DIFF_BYTE('[');
          if (bold)
            NY_CANVAS_DIFF_BYTE('1');
          if (bold && color)
            NY_CANVAS_DIFF_BYTE(';');
          if (color) {
            char code[4];
            int ncode = snprintf(code, sizeof(code), "%d", 30 + color % 8);
            for (int j = 0; j < ncode; ++j)
              NY_CANVAS_DIFF_BYTE(code[j]);
          } else {
            NY_CANVAS_DIFF_BYTE('0');
          }
          NY_CANVAS_DIFF_BYTE('m');
          last_color = color;
          last_bold = bold;
        }
        size_t len = strnlen(cell, 8);
        for (size_t j = 0; j < len; ++j)
          NY_CANVAS_DIFF_BYTE(cell[j]);
        memcpy(c->shown_cells + i * 8, cell, 8);
        c->shown_colors[i] = c->colors[i];
        c->shown_attrs[i] = c->attrs[i];
        ++x;
        if (x >= width)
          break;
        i = y * width + x;
        cell = c->cells + i * 8;
        visible = cell[0] != ' ';
        changed = memcmp(cell, c->shown_cells + i * 8, 8) != 0 ||
                  (visible && (c->colors[i] != c->shown_colors[i] ||
                               c->attrs[i] != c->shown_attrs[i]));
      } while (changed);
    }
  }
  NY_CANVAS_DIFF_BYTE(27);
  NY_CANVAS_DIFF_BYTE('[');
  NY_CANVAS_DIFF_BYTE('0');
  NY_CANVAS_DIFF_BYTE('m');
#ifndef _WIN32
  (void)write(STDOUT_FILENO, out, p);
#else
  fwrite(out, 1, p, stdout);
#endif
#undef NY_CANVAS_DIFF_BYTE
}

int64_t rt_canvas_set(int64_t canvas, int64_t x, int64_t y, int64_t ch,
                      int64_t color, int64_t bold) {
  ny_native_canvas_t *c = (ny_native_canvas_t *)(uintptr_t)canvas;
  static const char replacement[] = "\xef\xbf\xbd";
  const char *src = NULL;
  size_t len = 0;
  if (is_v_str(ch)) {
    src = (const char *)(uintptr_t)ch;
    len = rt_tagged_str_len(ch);
  } else if (rt_native_is_str(ch)) {
    src = (const char *)(uintptr_t)ch;
    len = strlen(src);
  }
  if (src && len) {
    size_t cell_len = rt_canvas_utf8_len((const unsigned char *)src, len);
    if (!cell_len) {
      src = replacement;
      len = sizeof(replacement) - 1;
    } else {
      len = cell_len;
    }
  }
  rt_canvas_put_cell(c, x, y, src, len, color, bold);
  return canvas;
}

int64_t rt_canvas_print(int64_t canvas, int64_t x, int64_t y, int64_t text,
                        int64_t color, int64_t bold) {
  ny_native_canvas_t *c = (ny_native_canvas_t *)(uintptr_t)canvas;
  static const char replacement[] = "\xef\xbf\xbd";
  const char *src = NULL;
  size_t len = 0;
  if (is_v_str(text)) {
    src = (const char *)(uintptr_t)text;
    len = rt_tagged_str_len(text);
  } else if (rt_native_is_str(text)) {
    src = (const char *)(uintptr_t)text;
    len = strlen(src);
  }
  if (!c || !src || y < 0 || y >= c->height || x >= c->width)
    return canvas;
  int64_t dst_x = x;
  for (size_t i = 0; i < len;) {
    if (dst_x >= c->width)
      break;
    size_t clen = rt_canvas_utf8_len((const unsigned char *)src + i, len - i);
    if (!clen) {
      if (dst_x >= 0)
        rt_canvas_put_cell(c, dst_x, y, replacement, sizeof(replacement) - 1,
                           color, bold);
      i++;
    } else {
      if (dst_x >= 0)
        rt_canvas_put_cell(c, dst_x, y, src + i, clen, color, bold);
      i += clen;
    }
    if (dst_x == INT64_MAX)
      break;
    dst_x++;
  }
  return canvas;
}

int64_t rt_canvas_refresh(int64_t canvas) {
  ny_native_canvas_t *c = (ny_native_canvas_t *)(uintptr_t)canvas;
  if (!c || !c->cells || c->width <= 0 || c->height <= 0)
    return 0;
#ifdef _WIN32
  int interactive = _isatty(_fileno(stdin)) && _isatty(_fileno(stdout));
#else
  int interactive = isatty(STDIN_FILENO) && isatty(STDOUT_FILENO);
#endif
  size_t width = (size_t)c->width;
  size_t height = (size_t)c->height;
  if (width > SIZE_MAX / height)
    return 0;
  size_t count = width * height;
  if (interactive && c->shown_cells) {
    rt_canvas_refresh_changed(c, width, height, count);
    return canvas;
  }
  if (height > (SIZE_MAX - 64) / 2)
    return 0;
  size_t row_overhead = height * 2 + 64;
  if (count > (SIZE_MAX - row_overhead) / 24)
    return 0;
  size_t cap = count * 24 + row_overhead;
  char *out = (char *)malloc(cap);
  if (!out)
    return 0;
  size_t p = 0;
#define NY_CANVAS_BYTE(v)   \
  do {                      \
    if (p < cap)            \
      out[p++] = (char)(v); \
  } while (0)
  if (interactive) {
    NY_CANVAS_BYTE(27);
    NY_CANVAS_BYTE('[');
    NY_CANVAS_BYTE('H');
  }
  for (int64_t y = 0; y < c->height; ++y) {
    int last_color = -1, last_bold = -1;
    for (int64_t x = 0; x < c->width; ++x) {
      size_t i = (size_t)y * (size_t)c->width + (size_t)x;
      int color = c->colors[i], bold = c->attrs[i];
      if (interactive && (color != last_color || bold != last_bold)) {
        NY_CANVAS_BYTE(27);
        NY_CANVAS_BYTE('[');
        if (bold)
          NY_CANVAS_BYTE('1');
        if (bold && color)
          NY_CANVAS_BYTE(';');
        if (color) {
          char code[4];
          int ncode = snprintf(code, sizeof(code), "%d", 30 + color % 8);
          for (int j = 0; j < ncode; ++j)
            NY_CANVAS_BYTE(code[j]);
        } else
          NY_CANVAS_BYTE('0');
        NY_CANVAS_BYTE('m');
        last_color = color;
        last_bold = bold;
      }
      char *cell = c->cells + i * 8;
      size_t len = strnlen(cell, 8);
      for (size_t j = 0; j < len; ++j)
        NY_CANVAS_BYTE(cell[j]);
    }
    if (y + 1 < c->height) {
      if (interactive)
        NY_CANVAS_BYTE('\r');
      NY_CANVAS_BYTE('\n');
    }
  }
  if (interactive) {
    NY_CANVAS_BYTE(27);
    NY_CANVAS_BYTE('[');
    NY_CANVAS_BYTE('0');
    NY_CANVAS_BYTE('m');
  }
#ifndef _WIN32
  (void)write(STDOUT_FILENO, out, p);
#else
  fwrite(out, 1, p, stdout);
#endif
  if (interactive) {
    c->shown_cells = (char *)malloc(count * 8);
    c->shown_colors = (unsigned char *)malloc(count);
    c->shown_attrs = (unsigned char *)malloc(count);
    if (c->shown_cells && c->shown_colors && c->shown_attrs) {
      memcpy(c->shown_cells, c->cells, count * 8);
      memcpy(c->shown_colors, c->colors, count);
      memcpy(c->shown_attrs, c->attrs, count);
    } else {
      free(c->shown_cells);
      free(c->shown_colors);
      free(c->shown_attrs);
      c->shown_cells = NULL;
      c->shown_colors = NULL;
      c->shown_attrs = NULL;
    }
  }
  free(out);
#undef NY_CANVAS_BYTE
  return canvas;
}

/*
 * Native sound smoke tests can cleanly report an unavailable backend.
 */
int64_t rt_sound_init(int64_t force_async) {
  (void)force_async;
  return NY_IMM_FALSE;
}
int64_t rt_sound_shutdown(void) { return 0; }
int64_t rt_poll_key(void) {
  int64_t key = 0;
#ifdef _WIN32
  if (_kbhit())
    key = (int64_t)_getch();
#else
  if (isatty(STDIN_FILENO) && isatty(STDOUT_FILENO)) {
    int old_flags = fcntl(STDIN_FILENO, F_GETFL, 0);
    if (old_flags >= 0 &&
        fcntl(STDIN_FILENO, F_SETFL, old_flags | O_NONBLOCK) == 0) {
      unsigned char byte = 0;
      ssize_t n = read(STDIN_FILENO, &byte, 1);
      (void)fcntl(STDIN_FILENO, F_SETFL, old_flags);
      if (n == 1)
        key = (int64_t)byte;
    }
  }
#endif
  /*
   * __poll_key is a boxed Ny builtin (unlike the *_raw terminal bridges).
   * Returning an untagged ASCII code made every nonzero key fail the Ny-side
   * comparison against 27/113/81.
   */
  return rt_tag_v(key);
}

/*
 * A path argument as a C string, or NULL when the value is not one.
 */
const char *rt_os_path_text(int64_t path) {
  if (!path || !rt_os_path_is_string(path))
    return NULL;
  return (const char *)rt_os_path_cstr(path);
}

int64_t rt_file_exists(int64_t path) {
  if (!path || !rt_os_path_is_string(path))
    return 0;
  return ny_access((const char *)rt_os_path_cstr(path), 0) == 0;
}

/*
 * Native lowering passes a raw string pointer; do not reinterpret an odd
 * address as a tagged integer at this ABI boundary.
 */
int64_t rt_file_exists_raw(int64_t path) {
  if (!path || !rt_os_path_is_string(path))
    return 0;
  return ny_access((const char *)rt_os_path_cstr(path), 0) == 0;
}
int64_t rt_sound_backend_name(void) { return (int64_t)(uintptr_t)"none"; }
int64_t rt_sound_web_play(int64_t path) {
  /*
   * The native runtime has no Web Audio playback path.  Report unavailable
   * rather than returning success for an operation that did not play audio.
   */
  (void)path;
  return NY_IMM_FALSE;
}
int64_t rt_web_test_report_touch(int64_t count, int64_t x, int64_t y) {
  (void)count;
  (void)x;
  (void)y;
  return NY_IMM_TRUE;
}
int64_t rt_web_test_report_gamepad(int64_t count, int64_t button_a,
                                   int64_t left_x) {
  (void)count;
  (void)button_a;
  (void)left_x;
  return NY_IMM_TRUE;
}

/*
 * filesystem and directory operations
 * Raw (untagged) 0/1 result: the source-level callers compare against 1
 * directly, so no __untag glue is needed at the call sites.
 */
int64_t rt_is_dir(int64_t path) {
  intptr_t rpath = rt_os_path_cstr(path);
#ifdef _WIN32
  DWORD attr = GetFileAttributesA((const char *)rpath);
  if (attr == INVALID_FILE_ATTRIBUTES)
    return 0;
  return (attr & FILE_ATTRIBUTE_DIRECTORY) ? 1 : 0;
#else
  struct stat st;
  if (stat((const char *)rpath, &st) != 0)
    return 0;
  return S_ISDIR(st.st_mode) ? 1 : 0;
#endif
}

#ifdef _WIN32
typedef struct ny_dir {
  HANDLE h;
  WIN32_FIND_DATAA data;
  int first;
} ny_dir;
#endif

int64_t rt_dir_open(int64_t path) {
  intptr_t rpath = rt_os_path_cstr(path);
#ifdef _WIN32
  ny_dir *d = (ny_dir *)malloc(sizeof(ny_dir));
  if (!d)
    return 0;
  d->first = 1;
  char pattern[MAX_PATH];
  size_t len = strlen((const char *)rpath);
  if (len > 0 && (((const char *)rpath)[len - 1] == '\\' ||
                  ((const char *)rpath)[len - 1] == '/')) {
    snprintf(pattern, sizeof(pattern), "%s*", (const char *)rpath);
  } else {
    snprintf(pattern, sizeof(pattern), "%s\\*", (const char *)rpath);
  }
  d->h = FindFirstFileA(pattern, &d->data);
  if (d->h == INVALID_HANDLE_VALUE) {
    free(d);
    return 0;
  }
  return (int64_t)(uintptr_t)d;
#else
  DIR *dir = opendir((const char *)rpath);
  if (!dir)
    return 0;
  return (int64_t)(uintptr_t)dir;
#endif
}

int64_t rt_dir_read(int64_t handle) {
  RT_UNTAG_INT(handle);
#ifdef _WIN32
  ny_dir *d = (ny_dir *)(uintptr_t)handle;
  if (!d)
    return 0;
  WIN32_FIND_DATAA *data = &d->data;
  while (1) {
    if (d->first) {
      d->first = 0;
    } else {
      if (!FindNextFileA(d->h, data))
        return 0;
    }
    const char *name = data->cFileName;
    if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0)
      continue;
    return rt_alloc_string(name);
  }
#else
  DIR *dir = (DIR *)(uintptr_t)handle;
  if (!dir)
    return 0;
  struct dirent *ent;
  while ((ent = readdir(dir)) != NULL) {
    const char *name = ent->d_name;
    if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0)
      continue;
    return rt_alloc_string(name);
  }
  return 0;
#endif
}

int64_t rt_dir_close(int64_t handle) {
  RT_UNTAG_INT(handle);
#ifdef _WIN32
  ny_dir *d = (ny_dir *)(uintptr_t)handle;
  if (!d)
    return NY_IMM_FALSE;
  BOOL closed = FindClose(d->h);
  free(d);
  return closed ? NY_IMM_TRUE : NY_IMM_FALSE;
#else
  DIR *dir = (DIR *)(uintptr_t)handle;
  if (!dir)
    return NY_IMM_FALSE;
  return closedir(dir) == 0 ? NY_IMM_TRUE : NY_IMM_FALSE;
#endif
}

#ifdef _WIN32
static int rt_ws_init_done = 0;
static void rt_ws_init(void) {
  if (rt_ws_init_done)
    return;
  WSADATA wsa;
  if (WSAStartup(MAKEWORD(2, 2), &wsa) == 0) {
    rt_ws_init_done = 1;
  }
}
#endif

#ifdef _WIN32
static bool rt_cmdline_append(char **buf, size_t *len, size_t *cap,
                              const char *data, size_t size) {
  if (!buf || !len || !cap || (!data && size) || size > SIZE_MAX - *len - 1)
    return false;
  size_t need = *len + size + 1;
  if (need > *cap) {
    size_t next = *cap ? *cap : 256;
    while (next < need) {
      if (next > SIZE_MAX / 2)
        return false;
      next *= 2;
    }
    char *grown = (char *)realloc(*buf, next);
    if (!grown)
      return false;
    *buf = grown;
    *cap = next;
  }
  if (size)
    memcpy(*buf + *len, data, size);
  *len += size;
  (*buf)[*len] = '\0';
  return true;
}

static char *rt_build_cmdline(char **argv) {
  size_t cap = 0;
  size_t len = 0;
  char *buf = NULL;
  for (size_t i = 0; argv && argv[i]; ++i) {
    if (len > 0)
      if (!rt_cmdline_append(&buf, &len, &cap, " ", 1))
        goto fail;
    if (!rt_cmdline_append(&buf, &len, &cap, "\"", 1))
      goto fail;
    size_t slashes = 0;
    const char *s = argv[i] ? argv[i] : "";
    for (const char *p = s;; ++p) {
      if (*p == '\\') {
        ++slashes;
        continue;
      }
      if (*p == '"' || *p == '\0') {
        size_t count = slashes * 2 + (*p == '"' ? 1u : 0u);
        for (size_t j = 0; j < count; ++j)
          if (!rt_cmdline_append(&buf, &len, &cap, "\\", 1))
            goto fail;
        slashes = 0;
        if (*p == '\0')
          break;
        if (!rt_cmdline_append(&buf, &len, &cap, "\"", 1))
          goto fail;
        continue;
      }
      for (size_t j = 0; j < slashes; ++j) {
        if (!rt_cmdline_append(&buf, &len, &cap, "\\", 1))
          goto fail;
      }
      slashes = 0;
      if (!rt_cmdline_append(&buf, &len, &cap, p, 1))
        goto fail;
    }
    if (!rt_cmdline_append(&buf, &len, &cap, "\"", 1))
      goto fail;
  }
  if (!buf) {
    buf = (char *)calloc(1, 1);
    if (!buf)
      return NULL;
  }
  return buf;
fail:
  free(buf);
  return NULL;
}

static HANDLE rt_dup_inheritable(HANDLE src) {
  if (!src || src == INVALID_HANDLE_VALUE)
    return NULL;
  HANDLE out = NULL;
  if (!DuplicateHandle(GetCurrentProcess(), src, GetCurrentProcess(), &out, 0,
                       TRUE, DUPLICATE_SAME_ACCESS))
    return NULL;
  return out;
}

static HANDLE rt_open_nul_handle(DWORD access) {
  SECURITY_ATTRIBUTES sa;
  ZeroMemory(&sa, sizeof(sa));
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = TRUE;
  return CreateFileA("NUL", access, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                     OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
}

typedef struct rt_proc_handle_node {
  DWORD pid;
  HANDLE h;
  struct rt_proc_handle_node *next;
} rt_proc_handle_node;

static rt_proc_handle_node *rt_proc_handles = NULL;

static void rt_proc_handle_put(DWORD pid, HANDLE h) {
  if (!pid || !h || h == INVALID_HANDLE_VALUE) {
    if (h && h != INVALID_HANDLE_VALUE)
      CloseHandle(h);
    return;
  }
  rt_proc_handle_node *n =
      (rt_proc_handle_node *)malloc(sizeof(rt_proc_handle_node));
  if (!n) {
    CloseHandle(h);
    return;
  }
  n->pid = pid;
  n->h = h;
  n->next = rt_proc_handles;
  rt_proc_handles = n;
}

static HANDLE rt_proc_handle_take(DWORD pid) {
  rt_proc_handle_node *prev = NULL;
  rt_proc_handle_node *cur = rt_proc_handles;
  while (cur) {
    if (cur->pid == pid) {
      HANDLE h = cur->h;
      if (prev) {
        prev->next = cur->next;
      } else {
        rt_proc_handles = cur->next;
      }
      free(cur);
      return h;
    }
    prev = cur;
    cur = cur->next;
  }
  return NULL;
}
#endif

/*
 * sockets and process launch
 */
int64_t rt_socket(int64_t domain, int64_t type, int64_t protocol) {
  RT_UNTAG_INT(domain);
  RT_UNTAG_INT(type);
  RT_UNTAG_INT(protocol);
#ifdef _WIN32
  rt_ws_init();
  SOCKET s = socket((int)domain, (int)type, (int)protocol);
  if (s == INVALID_SOCKET)
    return (int64_t)-1;
  return rt_tag_v((int64_t)s);
#else
  int fd = socket((int)domain, (int)type, (int)protocol);
  return rt_tag_v((int64_t)fd);
#endif
}

int64_t rt_connect(int64_t fd, int64_t addr, int64_t addrlen) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(addr);
  RT_UNTAG_INT(addrlen);
#ifdef _WIN32
  int r = connect((SOCKET)fd, (const struct sockaddr *)(uintptr_t)addr,
                  (int)addrlen);
#else
  int r = connect((int)fd, (const struct sockaddr *)(uintptr_t)addr,
                  (socklen_t)addrlen);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_bind(int64_t fd, int64_t addr, int64_t addrlen) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(addr);
  RT_UNTAG_INT(addrlen);
#ifdef _WIN32
  int r =
      bind((SOCKET)fd, (const struct sockaddr *)(uintptr_t)addr, (int)addrlen);
#else
  int r = bind((int)fd, (const struct sockaddr *)(uintptr_t)addr,
               (socklen_t)addrlen);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_listen(int64_t fd, int64_t backlog) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(backlog);
#ifdef _WIN32
  int r = listen((SOCKET)fd, (int)backlog);
#else
  int r = listen((int)fd, (int)backlog);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_accept(int64_t fd, int64_t addr, int64_t addrlen) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(addr);
  RT_UNTAG_INT(addrlen);
#ifdef _WIN32
  SOCKET s = accept((SOCKET)fd, (struct sockaddr *)(uintptr_t)addr,
                    (int *)(uintptr_t)addrlen);
  if (s == INVALID_SOCKET)
    return (int64_t)-1;
  return rt_tag_v((int64_t)s);
#else
  int s = accept((int)fd, (struct sockaddr *)(uintptr_t)addr,
                 (socklen_t *)(uintptr_t)addrlen);
  return rt_tag_v((int64_t)s);
#endif
}

int64_t rt_sendto(int64_t fd, int64_t buf, int64_t len, int64_t flags,
                  int64_t addr, int64_t addrlen) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(buf);
  RT_UNTAG_INT(len);
  RT_UNTAG_INT(flags);
  RT_UNTAG_INT(addr);
  RT_UNTAG_INT(addrlen);
#ifdef _WIN32
  int r = sendto((SOCKET)fd, (const char *)(uintptr_t)buf, (int)len, (int)flags,
                 (const struct sockaddr *)(uintptr_t)addr, (int)addrlen);
#else
  ssize_t r =
      sendto((int)fd, (const void *)(uintptr_t)buf, (size_t)len, (int)flags,
             (const struct sockaddr *)(uintptr_t)addr, (socklen_t)addrlen);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_recvfrom(int64_t fd, int64_t buf, int64_t len, int64_t flags,
                    int64_t addr, int64_t addrlen) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(buf);
  RT_UNTAG_INT(len);
  RT_UNTAG_INT(flags);
  RT_UNTAG_INT(addr);
  RT_UNTAG_INT(addrlen);
#ifdef _WIN32
  int alen = (int)addrlen;
  int r = recvfrom((SOCKET)fd, (char *)(uintptr_t)buf, (int)len, (int)flags,
                   (struct sockaddr *)(uintptr_t)addr, &alen);
#else
  socklen_t alen = (socklen_t)addrlen;
  ssize_t r = recvfrom((int)fd, (void *)(uintptr_t)buf, (size_t)len, (int)flags,
                       (struct sockaddr *)(uintptr_t)addr, &alen);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_setsockopt(int64_t fd, int64_t level, int64_t optname,
                      int64_t optval, int64_t optlen) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(level);
  RT_UNTAG_INT(optname);
  RT_UNTAG_INT(optval);
  RT_UNTAG_INT(optlen);
#ifdef _WIN32
  int r = setsockopt((SOCKET)fd, (int)level, (int)optname,
                     (const char *)(uintptr_t)optval, (int)optlen);
#else
  int r = setsockopt((int)fd, (int)level, (int)optname,
                     (const void *)(uintptr_t)optval, (socklen_t)optlen);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_recv(int64_t fd, int64_t buf, int64_t len, int64_t flags) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(buf);
  RT_UNTAG_INT(len);
  RT_UNTAG_INT(flags);
#ifdef _WIN32
  int r = recv((SOCKET)fd, (char *)(uintptr_t)buf, (int)len, (int)flags);
#else
  ssize_t r = recv((int)fd, (void *)(uintptr_t)buf, (size_t)len, (int)flags);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_send(int64_t fd, int64_t buf, int64_t len, int64_t flags) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(buf);
  RT_UNTAG_INT(len);
  RT_UNTAG_INT(flags);
#ifdef _WIN32
  int r = send((SOCKET)fd, (const char *)(uintptr_t)buf, (int)len, (int)flags);
#else
  ssize_t r =
      send((int)fd, (const void *)(uintptr_t)buf, (size_t)len, (int)flags);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_closesocket(int64_t fd) {
  RT_UNTAG_INT(fd);
#ifdef _WIN32
  int r = closesocket((SOCKET)fd);
#else
  int r = close((int)fd);
#endif
  return rt_tag_v((int64_t)r);
}

int64_t rt_spawn_wait(int64_t path, int64_t argv) {
  intptr_t rpath = rt_os_path_cstr(path);
#ifdef _WIN32
  bool av_free = false;
  char **av = ny_process_argv_view(argv, &av_free);
  char *cmd = rt_build_cmdline(av);
  if (!cmd) {
    if (av_free)
      free(av);
    return (int64_t)-1;
  }
  STARTUPINFOA si;
  PROCESS_INFORMATION pi;
  HANDLE child_stdin = NULL;
  HANDLE child_stdout = NULL;
  HANDLE child_stderr = NULL;
  ZeroMemory(&si, sizeof(si));
  ZeroMemory(&pi, sizeof(pi));
  si.cb = sizeof(si);
  child_stdin = rt_dup_inheritable(GetStdHandle(STD_INPUT_HANDLE));
  if (!child_stdin || child_stdin == INVALID_HANDLE_VALUE)
    child_stdin = rt_open_nul_handle(GENERIC_READ);
  child_stdout = rt_dup_inheritable(GetStdHandle(STD_OUTPUT_HANDLE));
  if (!child_stdout || child_stdout == INVALID_HANDLE_VALUE)
    child_stdout = rt_open_nul_handle(GENERIC_WRITE);
  child_stderr = rt_dup_inheritable(GetStdHandle(STD_ERROR_HANDLE));
  if (!child_stderr || child_stderr == INVALID_HANDLE_VALUE)
    child_stderr = rt_open_nul_handle(GENERIC_WRITE);
  if (!child_stdin || child_stdin == INVALID_HANDLE_VALUE || !child_stdout ||
      child_stdout == INVALID_HANDLE_VALUE || !child_stderr ||
      child_stderr == INVALID_HANDLE_VALUE) {
    if (child_stdin && child_stdin != INVALID_HANDLE_VALUE)
      CloseHandle(child_stdin);
    if (child_stdout && child_stdout != INVALID_HANDLE_VALUE)
      CloseHandle(child_stdout);
    if (child_stderr && child_stderr != INVALID_HANDLE_VALUE)
      CloseHandle(child_stderr);
    free(cmd);
    if (av_free)
      free(av);
    return (int64_t)-1;
  }
  si.dwFlags |= STARTF_USESTDHANDLES;
  si.hStdInput = child_stdin;
  si.hStdOutput = child_stdout;
  si.hStdError = child_stderr;
  const char *app = NULL;
  if (rpath)
    app = (const char *)rpath;
  BOOL ok = FALSE;
  size_t cmd_len = strlen(cmd);
  char *cmd_try = (char *)malloc(cmd_len + 1);
  if (cmd_try) {
    memcpy(cmd_try, cmd, cmd_len + 1);
    if (app) {
      ok = CreateProcessA(app, cmd_try, NULL, NULL, TRUE, 0, NULL, NULL, &si,
                          &pi);
    }
    free(cmd_try);
  }
  if (!ok) {
    ZeroMemory(&pi, sizeof(pi));
    cmd_try = (char *)malloc(cmd_len + 1);
    if (cmd_try) {
      memcpy(cmd_try, cmd, cmd_len + 1);
      ok = CreateProcessA(NULL, cmd_try, NULL, NULL, TRUE, 0, NULL, NULL, &si,
                          &pi);
      free(cmd_try);
    }
  }
  if (child_stdin && child_stdin != INVALID_HANDLE_VALUE)
    CloseHandle(child_stdin);
  if (child_stdout && child_stdout != INVALID_HANDLE_VALUE)
    CloseHandle(child_stdout);
  if (child_stderr && child_stderr != INVALID_HANDLE_VALUE)
    CloseHandle(child_stderr);
  free(cmd);
  if (av_free)
    free(av);
  if (!ok)
    return (int64_t)-1;
  WaitForSingleObject(pi.hProcess, INFINITE);
  DWORD code = 0;
  GetExitCodeProcess(pi.hProcess, &code);
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  return rt_tag_v((int64_t)code);
#elif defined(__APPLE__)
  bool av_free = false;
  char **av = ny_process_argv_view(argv, &av_free);
  if (!av)
    return (int64_t)-1;
  const char *spawn_path = (const char *)rpath;
  const char *elevate = rt_elevate_select_helper(spawn_path);
  bool wrapped_free = false;
  char **spawn_av = rt_elevate_wrap_argv(av, spawn_path, elevate, &wrapped_free);
  if (!spawn_av) {
    if (av_free)
      free(av);
    return (int64_t)-1;
  }
  if (wrapped_free)
    spawn_path = elevate;
  pid_t pid = 0;
  int r = posix_spawnp(&pid, spawn_path, NULL, NULL, (char *const *)spawn_av,
                       environ);
  if (wrapped_free)
    free(spawn_av);
  if (av_free)
    free(av);
  if (r != 0)
    return (int64_t)-1;
  int status = 0;
  if (waitpid(pid, &status, 0) < 0)
    return (int64_t)-1;
  if (WIFEXITED(status)) {
    int code = WEXITSTATUS(status);
    return rt_tag_v((int64_t)code);
  }
  if (WIFSIGNALED(status)) {
    int code = 128 + WTERMSIG(status);
    return rt_tag_v((int64_t)code);
  }
  return (int64_t)-1;
#else
  bool av_free = false;
  char **av = ny_process_argv_view(argv, &av_free);
  if (!av)
    return (int64_t)-1;
  const char *spawn_path = (const char *)rpath;
  const char *elevate = rt_elevate_select_helper(spawn_path);
  bool wrapped_free = false;
  char **spawn_av = rt_elevate_wrap_argv(av, spawn_path, elevate, &wrapped_free);
  if (!spawn_av) {
    if (av_free)
      free(av);
    return (int64_t)-1;
  }
  if (wrapped_free)
    spawn_path = elevate;
  pid_t pid = fork();
  if (pid == 0) {
    execvp(spawn_path, (char *const *)spawn_av);
    _exit(127);
  }
  if (pid < 0) {
    if (wrapped_free)
      free(spawn_av);
    if (av_free)
      free(av);
    return (int64_t)-1;
  }
  int status = 0;
  if (waitpid(pid, &status, 0) < 0) {
    if (wrapped_free)
      free(spawn_av);
    if (av_free)
      free(av);
    return (int64_t)-1;
  }
  if (wrapped_free)
    free(spawn_av);
  if (av_free)
    free(av);
  if (WIFEXITED(status)) {
    int code = WEXITSTATUS(status);
    return rt_tag_v((int64_t)code);
  }
  if (WIFSIGNALED(status)) {
    int code = 128 + WTERMSIG(status);
    return rt_tag_v((int64_t)code);
  }
  return (int64_t)-1;
#endif
}

#ifndef _WIN32
static int rt_pipe_cloexec(int fds[2]) {
#ifdef __linux__
  if (pipe2(fds, O_CLOEXEC) != 0)
    return -1;
#else
  if (pipe(fds) != 0)
    return -1;
  for (int i = 0; i < 2; i++) {
    int flags = fcntl(fds[i], F_GETFD);
    if (flags < 0 || fcntl(fds[i], F_SETFD, flags | FD_CLOEXEC) < 0) {
      int saved_errno = errno;
      close(fds[0]);
      close(fds[1]);
      errno = saved_errno;
      return -1;
    }
  }
#endif
  /*
   * Spawn file actions duplicate the child ends onto stdin/stdout/stderr and
   * then close every original pipe descriptor. Keep all originals above
   * stderr so a closed parent standard descriptor cannot make an addclose
   * action close the newly installed child stream.
   */
  for (int i = 0; i < 2; i++) {
    if (fds[i] >= STDERR_FILENO + 1)
      continue;
#ifdef F_DUPFD_CLOEXEC
    int replacement = fcntl(fds[i], F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
#else
    int replacement = fcntl(fds[i], F_DUPFD, STDERR_FILENO + 1);
#endif
    if (replacement < 0) {
      int saved_errno = errno;
      close(fds[0]);
      close(fds[1]);
      errno = saved_errno;
      return -1;
    }
#ifndef F_DUPFD_CLOEXEC
    int flags = fcntl(replacement, F_GETFD);
    if (flags < 0 || fcntl(replacement, F_SETFD, flags | FD_CLOEXEC) < 0) {
      int saved_errno = errno;
      close(replacement);
      close(fds[0]);
      close(fds[1]);
      errno = saved_errno;
      return -1;
    }
#endif
    close(fds[i]);
    fds[i] = replacement;
  }
  return 0;
}
#endif

int64_t rt_spawn_pipe(int64_t path, int64_t argv, int64_t fds_ptr) {
  (void)path;
  RT_UNTAG_INT(fds_ptr);
#ifndef _WIN32
  intptr_t rpath = rt_os_path_cstr(path);
#endif
#ifdef _WIN32
  int in_fds[2];
  int out_fds[2];
  if (_pipe(in_fds, 4096, _O_BINARY) != 0)
    return 0;
  if (_pipe(out_fds, 4096, _O_BINARY) != 0) {
    _close(in_fds[0]);
    _close(in_fds[1]);
    return 0;
  }
  HANDLE hIn = (HANDLE)_get_osfhandle(in_fds[0]);
  HANDLE hOut = (HANDLE)_get_osfhandle(out_fds[1]);
  SetHandleInformation(hIn, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
  SetHandleInformation(hOut, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
  SetHandleInformation((HANDLE)_get_osfhandle(in_fds[1]), HANDLE_FLAG_INHERIT,
                       0);
  SetHandleInformation((HANDLE)_get_osfhandle(out_fds[0]), HANDLE_FLAG_INHERIT,
                       0);
  STARTUPINFOA si;
  PROCESS_INFORMATION pi;
  ZeroMemory(&si, sizeof(si));
  ZeroMemory(&pi, sizeof(pi));
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = hIn;
  si.hStdOutput = hOut;
  si.hStdError = hOut;
  bool av_free = false;
  char **av = ny_process_argv_view(argv, &av_free);
  char *cmd = rt_build_cmdline(av);
  if (!cmd) {
    if (av_free)
      free(av);
    _close(in_fds[0]);
    _close(in_fds[1]);
    _close(out_fds[0]);
    _close(out_fds[1]);
    return 0;
  }
  BOOL ok =
      CreateProcessA(NULL, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi);
  free(cmd);
  if (av_free)
    free(av);
  if (!ok) {
    _close(in_fds[0]);
    _close(in_fds[1]);
    _close(out_fds[0]);
    _close(out_fds[1]);
    return 0;
  }
  CloseHandle(pi.hThread);
  rt_proc_handle_put(pi.dwProcessId, pi.hProcess);
  _close(in_fds[0]);
  _close(out_fds[1]);
  ((int32_t *)(uintptr_t)fds_ptr)[0] = in_fds[1];
  ((int32_t *)(uintptr_t)fds_ptr)[1] = out_fds[0];
  return (int64_t)pi.dwProcessId;
#else
  bool av_free = false;
  char **av = ny_process_argv_view(argv, &av_free);
  if (!av)
    return 0;
  const char *spawn_path = (const char *)rpath;
  const char *elevate = rt_elevate_select_helper(spawn_path);
  bool wrapped_free = false;
  char **spawn_av = rt_elevate_wrap_argv(av, spawn_path, elevate, &wrapped_free);
  if (!spawn_av) {
    if (av_free)
      free(av);
    return 0;
  }
  if (wrapped_free)
    spawn_path = elevate;
  int in_fds[2];
  int out_fds[2];
  if (rt_pipe_cloexec(in_fds) != 0) {
    if (wrapped_free)
      free(spawn_av);
    if (av_free)
      free(av);
    return 0;
  }
  if (rt_pipe_cloexec(out_fds) != 0) {
    close(in_fds[0]);
    close(in_fds[1]);
    if (wrapped_free)
      free(spawn_av);
    if (av_free)
      free(av);
    return 0;
  }
  posix_spawn_file_actions_t actions;
  int spawn_error = posix_spawn_file_actions_init(&actions);
  bool actions_ready = spawn_error == 0;
  if (actions_ready) {
    spawn_error =
        posix_spawn_file_actions_adddup2(&actions, in_fds[0], STDIN_FILENO);
    if (spawn_error == 0)
      spawn_error =
          posix_spawn_file_actions_adddup2(&actions, out_fds[1], STDOUT_FILENO);
    if (spawn_error == 0)
      spawn_error =
          posix_spawn_file_actions_adddup2(&actions, out_fds[1], STDERR_FILENO);
    if (spawn_error == 0)
      spawn_error = posix_spawn_file_actions_addclose(&actions, in_fds[0]);
    if (spawn_error == 0)
      spawn_error = posix_spawn_file_actions_addclose(&actions, in_fds[1]);
    if (spawn_error == 0)
      spawn_error = posix_spawn_file_actions_addclose(&actions, out_fds[0]);
    if (spawn_error == 0)
      spawn_error = posix_spawn_file_actions_addclose(&actions, out_fds[1]);
  }
  pid_t pid = 0;
  if (spawn_error == 0)
    spawn_error = posix_spawnp(&pid, spawn_path, &actions, NULL,
                               (char *const *)spawn_av, environ);
  if (actions_ready)
    posix_spawn_file_actions_destroy(&actions);
  if (wrapped_free)
    free(spawn_av);
  if (av_free)
    free(av);
  if (spawn_error != 0) {
    close(in_fds[0]);
    close(in_fds[1]);
    close(out_fds[0]);
    close(out_fds[1]);
    return (int64_t)-1;
  }
  close(in_fds[0]);
  close(out_fds[1]);
  ((int32_t *)(uintptr_t)fds_ptr)[0] = in_fds[1];
  ((int32_t *)(uintptr_t)fds_ptr)[1] = out_fds[0];
  return (int64_t)pid;
#endif
}

int64_t rt_wait_process(int64_t pid) {
  RT_UNTAG_INT(pid);
#ifdef _WIN32
  if (pid <= 0)
    return (int64_t)-1;
  HANDLE h = rt_proc_handle_take((DWORD)pid);
  if (!h) {
    h = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_INFORMATION, FALSE, (DWORD)pid);
  }
  if (!h)
    return (int64_t)-1;
  DWORD wr = WaitForSingleObject(h, INFINITE);
  if (wr == WAIT_FAILED) {
    CloseHandle(h);
    return (int64_t)-1;
  }
  DWORD code = 0;
  if (!GetExitCodeProcess(h, &code)) {
    CloseHandle(h);
    return (int64_t)-1;
  }
  CloseHandle(h);
  return rt_tag_v((int64_t)code);
#else
  (void)pid;
  return (int64_t)-1;
#endif
}

int64_t rt_execve(int64_t path, int64_t argv, int64_t envp) {
  /*
   * The dynamic path can be a raw C pointer, tagged address, or explicit
   * native handle. Preserve raw pointers (including odd addresses) and decode
   * only representations whose tags identify an encoded value.
   */
  intptr_t rpath;
  if (NY_NATIVE_IS(path))
    rpath = (intptr_t)NY_NATIVE_DECODE(path);
  else if (is_int(path))
    rpath = (intptr_t)rt_untag_v(path);
  else
    rpath = (intptr_t)path;
#ifdef _WIN32
  bool av_free = false;
  bool env_free = false;
  char **av = ny_process_argv_view(argv, &av_free);
  char **ev = envp ? ny_process_argv_view(envp, &env_free) : _environ;
  if (!av || !ev) {
    if (av_free)
      free(av);
    if (env_free)
      free(ev);
    return rt_tag_v(-EINVAL);
  }
  int64_t res = _execvpe((const char *)rpath, (const char *const *)av,
                         (const char *const *)ev);
  if (res < 0)
    res = (int64_t)-errno;
  if (av_free)
    free(av);
  if (env_free && ev != _environ)
    free(ev);
#else
  bool av_free = false;
  bool env_free = false;
  char **av = ny_process_argv_view(argv, &av_free);
  char **ev = envp ? ny_process_argv_view(envp, &env_free) : environ;
  if (!av || !ev) {
    if (av_free)
      free(av);
    if (env_free)
      free(ev);
    return rt_tag_v(-EINVAL);
  }
  int64_t res =
      execve((const char *)rpath, (char *const *)av, (char *const *)ev);
  if (res < 0)
    perror("execve");
  if (av_free)
    free(av);
  if (env_free)
    free(ev);
#endif
  return rt_tag_v(res);
}

static int64_t rt_thread_call_dispatch_raw(int64_t fn, int64_t argc,
                                           const int64_t *argv);

static int64_t rt_thread_call_dispatch(int64_t fn, int64_t argc,
                                       const int64_t *argv) {
  if (rt_dynamic_callable_has_arg_mask(fn))
    return rt_call_any_mixed(fn, argc, (int64_t)(uintptr_t)argv);
  if (!rt_dynamic_callable_uses_any_abi(fn))
    return rt_thread_call_dispatch_raw(fn, argc, argv);
  switch (argc) {
  case 0:
    return rt_call_any0(fn);
  case 1:
    return rt_call_any1(fn, argv[0]);
  case 2:
    return rt_call_any2(fn, argv[0], argv[1]);
  case 3:
    return rt_call_any3(fn, argv[0], argv[1], argv[2]);
  case 4:
    return rt_call_any4(fn, argv[0], argv[1], argv[2], argv[3]);
  case 5:
    return rt_call_any5(fn, argv[0], argv[1], argv[2], argv[3], argv[4]);
  case 6:
    return rt_call_any6(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                        argv[5]);
  case 7:
    return rt_call_any7(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                        argv[5], argv[6]);
  case 8:
    return rt_call_any8(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                        argv[5], argv[6], argv[7]);
  case 9:
    return rt_call_any9(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                        argv[5], argv[6], argv[7], argv[8]);
  case 10:
    return rt_call_any10(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                         argv[5], argv[6], argv[7], argv[8], argv[9]);
  case 11:
    return rt_call_any11(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                         argv[5], argv[6], argv[7], argv[8], argv[9], argv[10]);
  case 12:
    return rt_call_any12(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                         argv[5], argv[6], argv[7], argv[8], argv[9], argv[10],
                         argv[11]);
  case 13:
    return rt_call_any13(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                         argv[5], argv[6], argv[7], argv[8], argv[9], argv[10],
                         argv[11], argv[12]);
  case 14:
    return rt_call_any14(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                         argv[5], argv[6], argv[7], argv[8], argv[9], argv[10],
                         argv[11], argv[12], argv[13]);
  case 15:
    return rt_call_any15(fn, argv[0], argv[1], argv[2], argv[3], argv[4],
                         argv[5], argv[6], argv[7], argv[8], argv[9], argv[10],
                         argv[11], argv[12], argv[13], argv[14]);
  default:
    return 0;
  }
}

/*
 * Native NYIR thread callbacks are raw code addresses.  They must bypass the
 * tagged callable dispatcher because a perfectly valid executable address can
 * coincidentally have the NY_NATIVE tag bits.
 */
static int64_t rt_thread_call_dispatch_raw(int64_t fn, int64_t argc,
                                           const int64_t *argv) {
  switch (argc) {
  case 0:
    return ((int64_t (*)(void))fn)();
  case 1:
    return ((int64_t (*)(int64_t))fn)(argv[0]);
  case 2:
    return ((int64_t (*)(int64_t, int64_t))fn)(argv[0], argv[1]);
  case 3:
    return ((int64_t (*)(int64_t, int64_t, int64_t))fn)(argv[0], argv[1],
                                                        argv[2]);
  case 4:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3]);
  case 5:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4]);
  case 6:
    return (
        (int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4], argv[5]);
  case 7:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t))fn)(argv[0], argv[1], argv[2], argv[3],
                                      argv[4], argv[5], argv[6]);
  case 8:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4], argv[5], argv[6], argv[7]);
  case 9:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4], argv[5], argv[6], argv[7],
        argv[8]);
  case 10:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t, int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4], argv[5], argv[6], argv[7],
        argv[8], argv[9]);
  case 11:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t, int64_t, int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4], argv[5], argv[6], argv[7],
        argv[8], argv[9], argv[10]);
  case 12:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t))fn)(argv[0], argv[1], argv[2], argv[3],
                                      argv[4], argv[5], argv[6], argv[7],
                                      argv[8], argv[9], argv[10], argv[11]);
  case 13:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4], argv[5], argv[6], argv[7],
        argv[8], argv[9], argv[10], argv[11], argv[12]);
  case 14:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4], argv[5], argv[6], argv[7],
        argv[8], argv[9], argv[10], argv[11], argv[12], argv[13]);
  case 15:
    return ((int64_t (*)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                         int64_t, int64_t, int64_t))fn)(
        argv[0], argv[1], argv[2], argv[3], argv[4], argv[5], argv[6], argv[7],
        argv[8], argv[9], argv[10], argv[11], argv[12], argv[13], argv[14]);
  default:
    return 0;
  }
}

static bool rt_callback_abi_decode_flags(int64_t raw_fn_v,
                                         int64_t result_kind_v,
                                         bool *raw_fn_out,
                                         int *result_kind_out) {
  if (!is_int(raw_fn_v) || !is_int(result_kind_v) || !raw_fn_out ||
      !result_kind_out)
    return false;
  int64_t raw_fn = rt_untag_v(raw_fn_v);
  int64_t result_kind = rt_untag_v(result_kind_v);
  if ((raw_fn != 0 && raw_fn != 1) ||
      result_kind < RT_CALLBACK_RESULT_RAW_I64 ||
      result_kind > RT_CALLBACK_RESULT_BOOL)
    return false;
  *raw_fn_out = raw_fn != 0;
  *result_kind_out = (int)result_kind;
  return true;
}

static int64_t rt_thread_call_dispatch_abi(int64_t fn, int64_t argc,
                                           const int64_t *argv, bool raw_fn,
                                           int result_kind) {
  if (!raw_fn)
    return rt_thread_call_dispatch(fn, argc, argv);
  int64_t result = rt_thread_call_dispatch_raw(fn, argc, argv);
  /*
   * A raw scalar result entering a dynamic thread result must use Ny's
   * integer boxing path so values outside the small-int range become
   * BigInts instead of overflowing the immediate tag.
   */
  if (result_kind == RT_CALLBACK_RESULT_TAGGED)
    return result;
  if (result_kind == RT_CALLBACK_RESULT_BOOL)
    return result ? NY_IMM_TRUE : NY_IMM_FALSE;
  return ny_value_from_i64(result);
}

static bool rt_thread_prepare_call_args(int64_t argc, int64_t argv_ptr,
                                        int64_t *argc_raw_out,
                                        int64_t **argv_copy_out) {
  if (!argc_raw_out || !argv_copy_out)
    return false;
  /*
   * These runtime entry points use the raw scalar C ABI declared by RT_DEF.
   * `is_int` cannot distinguish a raw odd count from a tagged Ny integer:
   * raw argc=1 was mistaken for tagged 0, silently dropping the callback's
   * only argument. Callback representation lives in the explicit ABI flags.
   */
  int64_t argc_raw = argc;
  if (argc_raw < 0 || argc_raw > 15)
    return false;
  int64_t *argv_copy = NULL;
  if (argc_raw > 0) {
    int64_t src_ptr = is_int(argv_ptr) ? (argv_ptr >> 1) : argv_ptr;
    if (!src_ptr)
      return false;
    argv_copy = (int64_t *)malloc((size_t)argc_raw * sizeof(int64_t));
    if (!argv_copy)
      return false;
    /*
     * Lists whose elements were stored through the dynamic ABI are 24-byte
     * descriptor buffers (payload, pad, tag per slot).  A contiguous memcpy
     * would hand the callee padding and tag words instead of the argument
     * values; read each payload for that layout.
     */
    {
      int64_t *hdr = (int64_t *)((uintptr_t)src_ptr - RT_NATIVE_TBUF_HEADER);
      const int64_t *checked_header = NULL;
      if ((uint64_t)argc_raw <= 15 &&
          rt_tbuf_check(src_ptr, &checked_header) == RT_TBUF_OK &&
          checked_header == hdr && hdr[2] == 24 && hdr[1] >= argc_raw) {
        for (int64_t i = 0; i < argc_raw; ++i)
          argv_copy[i] = *((const int64_t *)(uintptr_t)src_ptr + (size_t)i * 3);
      } else {
        memcpy(argv_copy, (const void *)(uintptr_t)src_ptr,
               (size_t)argc_raw * sizeof(int64_t));
      }
    }
  }
  *argc_raw_out = argc_raw;
  *argv_copy_out = argv_copy;
  return true;
}

static bool rt_thread_copy_dynamic_args(int64_t args, int64_t *argc_out,
                                        int64_t **argv_out) {
  if (!argc_out || !argv_out)
    return false;
  int64_t argc = rt_tbuf_len_raw(args);
  if (argc < 0 || argc > 15)
    return false;
  int64_t *argv = argc ? malloc((size_t)argc * sizeof(*argv)) : NULL;
  if (argc && !argv)
    return false;
  for (int64_t i = 0; i < argc; ++i)
    argv[i] = rt_tbuf_get_any(args, i, 0);
  *argc_out = argc;
  *argv_out = argv;
  return true;
}

typedef enum rt_async_state {
  RT_ASYNC_READY = 0,
  RT_ASYNC_RUNNING = 1,
  RT_ASYNC_WAITING = 2,
  RT_ASYNC_DONE = 3,
  RT_ASYNC_FAILED = 4,
  RT_ASYNC_CANCELLED = 5,
} rt_async_state;

typedef enum rt_async_kind {
  RT_ASYNC_CALL = 0,
  RT_ASYNC_TIMER = 1,
  RT_ASYNC_WAIT_FD = 2,
  RT_ASYNC_RECV = 3,
  RT_ASYNC_SEND = 4,
  RT_ASYNC_ACCEPT = 5,
  RT_ASYNC_CONNECT = 6,
  RT_ASYNC_READ_SOCKET = 7,
  RT_ASYNC_WRITE_ALL = 8,
  RT_ASYNC_READ_UNTIL = 9,
} rt_async_kind;

#define RT_ASYNC_MAGIC 0x4e595441534b3031ULL
#define RT_ASYNC_EV_READ 1
#define RT_ASYNC_EV_WRITE 2

typedef struct rt_async_task {
  uint64_t magic;
  rt_async_state state;
  rt_async_kind kind;
  int64_t result;
  int64_t fn;
  int64_t argc;
  int64_t *argv;
  bool raw_fn;
  int result_kind;
  int64_t fd;
  int64_t flags;
  int64_t events;
  int64_t timeout_ms;
  int64_t deadline_ms;
  int64_t buf;
  int64_t len;
  int64_t off;
  int64_t data;
  int connect_started;
  int old_flags;
  unsigned char addr[128];
  int64_t addrlen;
  char *heap_buf;
  char *send_buf;
  int64_t heap_len;
  int64_t heap_cap;
  char *needle_buf;
  int64_t needle_len;
  struct rt_async_task *next;
  struct rt_async_task *all_next;
} rt_async_task;

static rt_async_task *g_async_ready_head = NULL;
static rt_async_task *g_async_ready_tail = NULL;
static rt_async_task *g_async_all = NULL;
int g_rt_async_active = 0;
static rt_async_task **g_async_task_index = NULL;
static size_t g_async_task_index_cap = 0;
static size_t g_async_task_index_len = 0;
static bool g_async_task_index_complete = false;

static void rt_async_complete(rt_async_task *t, int64_t result);

static int64_t rt_async_raw(int64_t v) {
  if (NY_NATIVE_IS(v))
    return (int64_t)(uintptr_t)NY_NATIVE_DECODE(v);
  return is_int(v) ? (v >> 1) : v;
}

static int64_t rt_async_now_ms(void) {
#if defined(_WIN32)
  return (int64_t)GetTickCount64();
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000);
#endif
}

static size_t rt_async_task_hash(uintptr_t key) {
  uint64_t mixed = (uint64_t)(key >> 4);
  mixed ^= mixed >> 33;
  mixed *= UINT64_C(0xff51afd7ed558ccd);
  mixed ^= mixed >> 33;
  return (size_t)mixed;
}

static void rt_async_ready_push(rt_async_task *t) {
  if (!t || t->state == RT_ASYNC_DONE || t->state == RT_ASYNC_FAILED ||
      t->state == RT_ASYNC_CANCELLED)
    return;
  t->next = NULL;
  if (g_async_ready_tail)
    g_async_ready_tail->next = t;
  else
    g_async_ready_head = t;
  g_async_ready_tail = t;
  t->state = RT_ASYNC_READY;
}

static rt_async_task *rt_async_ready_pop(void) {
  rt_async_task *t = g_async_ready_head;
  if (!t)
    return NULL;
  g_async_ready_head = t->next;
  if (!g_async_ready_head)
    g_async_ready_tail = NULL;
  t->next = NULL;
  return t;
}

static void rt_async_all_add(rt_async_task *t) {
  if (!t)
    return;
  t->all_next = g_async_all;
  g_async_all = t;
  g_rt_async_active = 1;
  if (!g_async_task_index_complete ||
      g_async_task_index_len + 1 >= g_async_task_index_cap / 2) {
    size_t cap = g_async_task_index_cap ? g_async_task_index_cap : 64;
    while (cap <= g_async_task_index_len * 2)
      cap *= 2;
    rt_async_task **index =
        (rt_async_task **)calloc(cap, sizeof(*g_async_task_index));
    if (!index) {
      g_async_task_index_complete = false;
      return;
    }
    for (rt_async_task *it = g_async_all; it; it = it->all_next) {
      size_t slot = rt_async_task_hash((uintptr_t)it) & (cap - 1);
      while (index[slot])
        slot = (slot + 1) & (cap - 1);
      index[slot] = it;
    }
    free(g_async_task_index);
    g_async_task_index = index;
    g_async_task_index_cap = cap;
    g_async_task_index_len = 0;
    for (rt_async_task *it = g_async_all; it; it = it->all_next)
      g_async_task_index_len++;
    g_async_task_index_complete = true;
    return;
  }
  size_t slot = rt_async_task_hash((uintptr_t)t) & (g_async_task_index_cap - 1);
  while (g_async_task_index[slot])
    slot = (slot + 1) & (g_async_task_index_cap - 1);
  g_async_task_index[slot] = t;
  g_async_task_index_len++;
}

static void rt_async_all_remove(rt_async_task *t) {
  if (!t)
    return;
  rt_async_task **pp = &g_async_all;
  while (*pp) {
    if (*pp == t) {
      *pp = t->all_next;
      t->all_next = NULL;
      g_async_task_index_complete = false;
      return;
    }
    pp = &(*pp)->all_next;
  }
}

static rt_async_task *rt_async_find_task(int64_t handle) {
  uintptr_t raw = (uintptr_t)rt_async_raw(handle);
  if (!raw)
    return NULL;
  if (g_async_task_index_complete && g_async_task_index_cap) {
    size_t slot = rt_async_task_hash(raw) & (g_async_task_index_cap - 1);
    while (g_async_task_index[slot]) {
      rt_async_task *t = g_async_task_index[slot];
      if ((uintptr_t)t == raw)
        return t->magic == RT_ASYNC_MAGIC ? t : NULL;
      slot = (slot + 1) & (g_async_task_index_cap - 1);
    }
    return NULL;
  }
  for (rt_async_task *t = g_async_all; t; t = t->all_next) {
    if ((uintptr_t)t == raw && t->magic == RT_ASYNC_MAGIC)
      return t;
  }
  return NULL;
}

int64_t rt_async_is_handle(int64_t handle) {
  return rt_async_find_task(handle) != NULL;
}

static void rt_async_task_free(rt_async_task *t) {
  if (!t)
    return;
  if (t->argv)
    free(t->argv);
  if (t->heap_buf)
    free(t->heap_buf);
  if (t->send_buf)
    free(t->send_buf);
  if (t->needle_buf)
    free(t->needle_buf);
  t->magic = 0;
  free(t);
}

/*
 * Handles remain valid for repeated await/state queries until runtime
 * shutdown.  Drain the completion registry as one owned arena at teardown so
 * retaining handles during execution does not become a process-lifetime leak.
 */
void rt_async_cleanup(void) {
  rt_async_task *tasks = g_async_all;
  g_async_all = NULL;
  g_rt_async_active = 0;
  g_async_ready_head = NULL;
  g_async_ready_tail = NULL;
  free(g_async_task_index);
  g_async_task_index = NULL;
  g_async_task_index_cap = 0;
  g_async_task_index_len = 0;
  g_async_task_index_complete = false;
  while (tasks) {
    rt_async_task *next = tasks->all_next;
    tasks->all_next = NULL;
    rt_async_task_free(tasks);
    tasks = next;
  }
}

static int64_t rt_async_find_bytes(const char *hay, int64_t hay_len,
                                   const char *needle, int64_t needle_len) {
  if (needle_len <= 0)
    return 0;
  if (!hay || !needle || hay_len < needle_len)
    return -1;
  if (needle_len <= 2 || hay_len < 64) {
    for (int64_t i = 0; i <= hay_len - needle_len; ++i)
      if (memcmp(hay + i, needle, (size_t)needle_len) == 0)
        return i;
    return -1;
  }
  int64_t skip[256];
  for (int i = 0; i < 256; ++i)
    skip[i] = needle_len;
  for (int64_t i = 0; i < needle_len - 1; ++i)
    skip[(unsigned char)needle[i]] = needle_len - 1 - i;
  int64_t pos = 0;
  int64_t last = needle_len - 1;
  while (pos <= hay_len - needle_len) {
    int64_t j = last;
    while (j >= 0 && (unsigned char)hay[pos + j] == (unsigned char)needle[j])
      --j;
    if (j < 0)
      return pos;
    pos += skip[(unsigned char)hay[pos + last]];
  }
  return -1;
}

static bool rt_async_read_until_finish(rt_async_task *t, int64_t out_len) {
  if (!t)
    return false;
  if (out_len < 0)
    out_len = 0;
  if (out_len > t->heap_len)
    out_len = t->heap_len;
  int64_t s =
      rt_alloc_string_len(t->heap_buf ? t->heap_buf : "", (size_t)out_len);
  rt_async_complete(t, s ? s : rt_alloc_string_len("", 0));
  return true;
}

static bool rt_async_read_until_append(rt_async_task *t, const char *src,
                                       int64_t n) {
  if (!t || n <= 0)
    return true;
  if (t->heap_len + n > t->heap_cap) {
    int64_t next_cap = t->heap_cap > 0 ? t->heap_cap : 256;
    while (next_cap < t->heap_len + n)
      next_cap *= 2;
    if (next_cap > t->len)
      next_cap = t->len;
    if (next_cap < t->heap_len + n)
      return false;
    char *next = (char *)realloc(t->heap_buf, (size_t)next_cap);
    if (!next)
      return false;
    t->heap_buf = next;
    t->heap_cap = next_cap;
  }
  memcpy(t->heap_buf + t->heap_len, src, (size_t)n);
  t->heap_len += n;
  return true;
}

static void rt_async_complete(rt_async_task *t, int64_t result) {
  if (!t)
    return;
  t->result = result;
  t->state = RT_ASYNC_DONE;
}

/*
 * A pending send must not retain a caller-owned pointer across scheduler turns.
 * Copying establishes an operation-local snapshot before any callback, close,
 * or allocation can invalidate/reuse the source storage.
 */
static bool rt_async_snapshot_send(rt_async_task *t, const void *src,
                                   int64_t len) {
  if (!t || len < 0 || len > 64 * 1024 * 1024)
    return false;
  size_t n = (size_t)len;
  if (n && !src)
    return false;
  char *copy = n ? (char *)malloc(n) : NULL;
  if (n && !copy)
    return false;
  if (n)
    memcpy(copy, src, n);
  t->send_buf = copy;
  t->buf = (int64_t)(uintptr_t)copy;
  t->len = len;
  return true;
}

static rt_async_task *rt_async_task_alloc(rt_async_kind kind) {
  rt_async_task *t = (rt_async_task *)calloc(1, sizeof(rt_async_task));
  if (!t)
    return NULL;
  t->magic = RT_ASYNC_MAGIC;
  t->kind = kind;
  t->state = RT_ASYNC_WAITING;
  t->result = 0;
  t->timeout_ms = -1;
  t->deadline_ms = -1;
  rt_async_all_add(t);
  return t;
}

static int rt_async_fd_ready(int64_t fd, int64_t events, int timeout_ms) {
  int rfd = (int)fd;
  if (rfd < 0)
    return -1;
#ifdef _WIN32
  fd_set rfds;
  fd_set wfds;
  FD_ZERO(&rfds);
  FD_ZERO(&wfds);
  if (events & RT_ASYNC_EV_READ)
    FD_SET((SOCKET)rfd, &rfds);
  if (events & RT_ASYNC_EV_WRITE)
    FD_SET((SOCKET)rfd, &wfds);
  struct timeval tv;
  tv.tv_sec = timeout_ms < 0 ? 0 : timeout_ms / 1000;
  tv.tv_usec = timeout_ms < 0 ? 0 : (timeout_ms % 1000) * 1000;
  int rc = select(0, &rfds, &wfds, NULL, timeout_ms < 0 ? NULL : &tv);
  if (rc <= 0)
    return rc;
  return 1;
#else
  struct pollfd pfd;
  memset(&pfd, 0, sizeof(pfd));
  pfd.fd = rfd;
  if (events & RT_ASYNC_EV_READ)
    pfd.events |= POLLIN;
  if (events & RT_ASYNC_EV_WRITE)
    pfd.events |= POLLOUT;
  int rc;
  do {
    rc = poll(&pfd, 1, timeout_ms);
  } while (rc < 0 && errno == EINTR);
  if (rc <= 0)
    return rc;
  if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))
    return 1;
  return (pfd.revents & pfd.events) ? 1 : 0;
#endif
}

static void rt_async_close_fd(int64_t fd) {
#ifdef _WIN32
  closesocket((SOCKET)fd);
#else
  close((int)fd);
#endif
}

static int rt_async_set_nonblock(int64_t fd, int enabled, int *old_flags) {
#ifdef _WIN32
  u_long mode = enabled ? 1u : 0u;
  (void)old_flags;
  return ioctlsocket((SOCKET)fd, FIONBIO, &mode);
#else
  int flags = fcntl((int)fd, F_GETFL, 0);
  if (flags < 0)
    return -1;
  if (old_flags)
    *old_flags = flags;
  int next = enabled ? (flags | O_NONBLOCK)
                     : (old_flags ? *old_flags : (flags & ~O_NONBLOCK));
  return fcntl((int)fd, F_SETFL, next);
#endif
}

static void rt_async_restore_blocking(int64_t fd, int old_flags) {
#ifdef _WIN32
  u_long mode = 0u;
  (void)old_flags;
  ioctlsocket((SOCKET)fd, FIONBIO, &mode);
#else
  if (old_flags >= 0)
    fcntl((int)fd, F_SETFL, old_flags);
#endif
}

static bool rt_async_would_block(void) {
#ifdef _WIN32
  int e = WSAGetLastError();
  return e == WSAEWOULDBLOCK || e == WSAEINPROGRESS || e == WSAEALREADY;
#else
  return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINPROGRESS ||
         errno == EALREADY;
#endif
}

static int rt_async_socket_error(int64_t fd) {
  int err = 0;
#ifdef _WIN32
  int len = sizeof(err);
  if (getsockopt((SOCKET)fd, SOL_SOCKET, SO_ERROR, (char *)&err, &len) != 0)
    return WSAGetLastError();
#else
  socklen_t len = sizeof(err);
  if (getsockopt((int)fd, SOL_SOCKET, SO_ERROR, &err, &len) != 0)
    return errno ? errno : -1;
#endif
  return err;
}

/*
 * core.os.async stores its single any argument in a raw word vector before
 * handing it to the scheduler. Rebuild the dynamic value only for a marked
 * dynamic callback; raw callbacks keep their scalar ABI.
 */
static int64_t rt_async_dynamic_arg(int64_t value) {
  if (value == 0 || is_v_flt(value) || rt_native_is_str(value) ||
      rt_magic_tbuf_elem_size(value) > 0 ||
      rt_native_is_dict(value) == NY_IMM_TRUE || is_heap_ptr(value) ||
      NY_NATIVE_IS(value))
    return value;
  return rt_tag_v(value);
}

static bool rt_async_deadline_expired(rt_async_task *t, int64_t now) {
  return t && t->deadline_ms >= 0 && now >= t->deadline_ms;
}

static bool rt_async_progress_connect(rt_async_task *t, int block,
                                      int wait_ms) {
  if (!t->connect_started) {
    t->old_flags = -1;
    rt_async_set_nonblock(t->fd, 1, &t->old_flags);
#ifdef _WIN32
    int rc = connect((SOCKET)t->fd, (const struct sockaddr *)t->addr,
                     (int)t->addrlen);
#else
    int rc = connect((int)t->fd, (const struct sockaddr *)t->addr,
                     (socklen_t)t->addrlen);
#endif
    t->connect_started = 1;
    if (rc == 0) {
      rt_async_restore_blocking(t->fd, t->old_flags);
      rt_async_complete(t, rt_tag_v(t->fd));
      return true;
    }
    if (!rt_async_would_block()) {
      rt_async_restore_blocking(t->fd, t->old_flags);
      rt_async_close_fd(t->fd);
      rt_async_complete(t, rt_tag_v(-1));
      return true;
    }
  }
  int ready = rt_async_fd_ready(t->fd, RT_ASYNC_EV_WRITE, block ? wait_ms : 0);
  if (ready <= 0)
    return false;
  int err = rt_async_socket_error(t->fd);
  rt_async_restore_blocking(t->fd, t->old_flags);
  if (err == 0) {
    rt_async_complete(t, rt_tag_v(t->fd));
  } else {
    rt_async_close_fd(t->fd);
    rt_async_complete(t, rt_tag_v(-1));
  }
  return true;
}

static bool rt_async_progress_accept(rt_async_task *t, int block, int wait_ms) {
  int ready = rt_async_fd_ready(t->fd, RT_ASYNC_EV_READ, block ? wait_ms : 0);
  if (ready <= 0)
    return false;
#ifdef _WIN32
  SOCKET s = accept((SOCKET)t->fd, NULL, NULL);
  if (s == INVALID_SOCKET) {
    if (rt_async_would_block())
      return false;
    rt_async_complete(t, rt_tag_v(-1));
  } else {
    rt_async_complete(t, rt_tag_v((int64_t)s));
  }
#else
  int s = accept((int)t->fd, NULL, NULL);
  if (s < 0) {
    if (rt_async_would_block())
      return false;
    rt_async_complete(t, rt_tag_v(-1));
  } else {
    rt_async_complete(t, rt_tag_v((int64_t)s));
  }
#endif
  return true;
}

static bool rt_async_progress_recv(rt_async_task *t, int block, int wait_ms) {
  int ready = rt_async_fd_ready(t->fd, RT_ASYNC_EV_READ, block ? wait_ms : 0);
  if (ready < 0) {
    rt_async_complete(t, rt_tag_v(-1));
    return true;
  }
  if (ready == 0)
    return false;
#ifdef _WIN32
  int r = recv((SOCKET)t->fd, (char *)(uintptr_t)t->buf, (int)t->len,
               (int)t->flags);
#else
  ssize_t r = recv((int)t->fd, (void *)(uintptr_t)t->buf, (size_t)t->len,
                   (int)t->flags);
#endif
  if (r < 0 && rt_async_would_block())
    return false;
  rt_async_complete(t, rt_tag_v((int64_t)r));
  return true;
}

static bool rt_async_progress_send(rt_async_task *t, int block, int wait_ms) {
  int ready = rt_async_fd_ready(t->fd, RT_ASYNC_EV_WRITE, block ? wait_ms : 0);
  if (ready < 0) {
    rt_async_complete(t, rt_tag_v(-1));
    return true;
  }
  if (ready == 0)
    return false;
  const char *base = (const char *)(uintptr_t)t->buf;
  int64_t remaining = t->len - t->off;
  if (remaining <= 0) {
    rt_async_complete(t, rt_tag_v(t->off));
    return true;
  }
#ifdef _WIN32
  int r = send((SOCKET)t->fd, base + t->off, (int)remaining, (int)t->flags);
#else
  ssize_t r = send((int)t->fd, base + t->off, (size_t)remaining, (int)t->flags);
#endif
  if (r < 0 && rt_async_would_block())
    return false;
  if (r <= 0) {
    rt_async_complete(t, rt_tag_v(t->off > 0 ? t->off : -1));
    return true;
  }
  t->off += r;
  if (t->kind == RT_ASYNC_SEND || t->off >= t->len) {
    rt_async_complete(t,
                      rt_tag_v(t->kind == RT_ASYNC_SEND ? (int64_t)r : t->off));
    return true;
  }
  return false;
}

static bool rt_async_progress_read_socket(rt_async_task *t, int block,
                                          int wait_ms) {
  int ready = rt_async_fd_ready(t->fd, RT_ASYNC_EV_READ, block ? wait_ms : 0);
  if (ready <= 0)
    return false;
  int64_t max_len = t->len;
  if (max_len <= 0)
    max_len = 1;
  if (max_len > 1048576)
    max_len = 1048576;
  char *buf = (char *)malloc((size_t)max_len);
  if (!buf) {
    rt_async_complete(t, rt_alloc_string_len("", 0));
    return true;
  }
#ifdef _WIN32
  int r = recv((SOCKET)t->fd, buf, (int)max_len, 0);
#else
  ssize_t r = recv((int)t->fd, buf, (size_t)max_len, 0);
#endif
  if (r < 0 && rt_async_would_block()) {
    free(buf);
    return false;
  }
  if (r <= 0) {
    free(buf);
    rt_async_complete(t, rt_alloc_string_len("", 0));
    return true;
  }
  int64_t value = rt_alloc_string_len(buf, (size_t)r);
  free(buf);
  rt_async_complete(t, value ? value : rt_alloc_string_len("", 0));
  return true;
}

static bool rt_async_progress_read_until(rt_async_task *t, int block,
                                         int wait_ms) {
  if (t->needle_len == 0)
    return rt_async_read_until_finish(t, 0);
  int64_t at = rt_async_find_bytes(t->heap_buf, t->heap_len, t->needle_buf,
                                   t->needle_len);
  if (at >= 0)
    return rt_async_read_until_finish(t, at + t->needle_len);
  if (t->heap_len >= t->len)
    return rt_async_read_until_finish(t, t->heap_len);
  int ready = rt_async_fd_ready(t->fd, RT_ASYNC_EV_READ, block ? wait_ms : 0);
  if (ready <= 0)
    return false;
  char tmp[4096];
  int64_t want = t->len - t->heap_len;
  if (want > (int64_t)sizeof(tmp))
    want = (int64_t)sizeof(tmp);
#ifdef _WIN32
  int r = recv((SOCKET)t->fd, tmp, (int)want, 0);
#else
  ssize_t r = recv((int)t->fd, tmp, (size_t)want, 0);
#endif
  if (r < 0 && rt_async_would_block())
    return false;
  if (r <= 0)
    return rt_async_read_until_finish(t, t->heap_len);
  if (!rt_async_read_until_append(t, tmp, (int64_t)r))
    return rt_async_read_until_finish(t, t->heap_len);
  at = rt_async_find_bytes(t->heap_buf, t->heap_len, t->needle_buf,
                           t->needle_len);
  if (at >= 0)
    return rt_async_read_until_finish(t, at + t->needle_len);
  if (t->heap_len >= t->len)
    return rt_async_read_until_finish(t, t->heap_len);
  return false;
}

static bool rt_async_progress_task(rt_async_task *t, int block, int wait_ms) {
  if (!t || t->magic != RT_ASYNC_MAGIC)
    return false;
  if (t->state == RT_ASYNC_RUNNING)
    return false;
  if (t->state == RT_ASYNC_DONE || t->state == RT_ASYNC_FAILED ||
      t->state == RT_ASYNC_CANCELLED)
    return true;
  int64_t now = rt_async_now_ms();
  if (rt_async_deadline_expired(t, now) && t->kind != RT_ASYNC_TIMER) {
    rt_async_complete(t, rt_tag_v(-1));
    return true;
  }
  switch (t->kind) {
  case RT_ASYNC_CALL:
    t->state = RT_ASYNC_RUNNING;
    if (!t->raw_fn && NY_DYNAMIC_CALLABLE_IS(t->fn) && t->argc == 1) {
      /*
       * The stdlib wrapper carries the callback ABI in the callable marker,
       * not in the argc high bit. Use the normal dynamic callback bridge.
       */
      t->result = rt_call_any1(t->fn, rt_async_dynamic_arg(t->argv[0]));
    } else {
      if (!t->raw_fn) {
        t->result = rt_thread_call_dispatch(t->fn, t->argc, t->argv);
      } else {
        int64_t raw = rt_thread_call_dispatch_raw(t->fn, t->argc, t->argv);
        t->result = t->result_kind == RT_CALLBACK_RESULT_TAGGED ? raw
                    : t->result_kind == RT_CALLBACK_RESULT_BOOL
                        ? (raw ? NY_IMM_TRUE : NY_IMM_FALSE)
                        : ny_value_from_i64(raw);
      }
    }
    t->state = RT_ASYNC_DONE;
    return true;
  case RT_ASYNC_TIMER:
    if (t->deadline_ms <= now) {
      rt_async_complete(t, rt_tag_v(0));
      return true;
    }
    if (block) {
      int64_t delta = t->deadline_ms - now;
      if (delta > 0) {
#ifdef _WIN32
        Sleep((DWORD)delta);
#else
        struct timespec req;
        req.tv_sec = delta / 1000;
        req.tv_nsec = (delta % 1000) * 1000000;
        while (nanosleep(&req, &req) != 0 && errno == EINTR) {
        }
#endif
      }
      rt_async_complete(t, rt_tag_v(0));
      return true;
    }
    return false;
  case RT_ASYNC_WAIT_FD: {
    int timeout = block ? wait_ms : 0;
    int ready = rt_async_fd_ready(t->fd, t->events, timeout);
    if (ready > 0) {
      rt_async_complete(t, rt_tag_v(0));
      return true;
    }
    if (ready < 0) {
      rt_async_complete(t, rt_tag_v(-1));
      return true;
    }
    return false;
  }
  case RT_ASYNC_ACCEPT:
    return rt_async_progress_accept(t, block, wait_ms);
  case RT_ASYNC_CONNECT:
    return rt_async_progress_connect(t, block, wait_ms);
  case RT_ASYNC_RECV:
    return rt_async_progress_recv(t, block, wait_ms);
  case RT_ASYNC_SEND:
  case RT_ASYNC_WRITE_ALL:
    return rt_async_progress_send(t, block, wait_ms);
  case RT_ASYNC_READ_SOCKET:
    return rt_async_progress_read_socket(t, block, wait_ms);
  case RT_ASYNC_READ_UNTIL:
    return rt_async_progress_read_until(t, block, wait_ms);
  default:
    rt_async_complete(t, rt_tag_v(-1));
    return true;
  }
}

static int rt_async_compute_wait_ms(void) {
  int wait_ms = 10;
  int64_t now = rt_async_now_ms();
  for (rt_async_task *t = g_async_all; t; t = t->all_next) {
    if (t->state == RT_ASYNC_RUNNING || t->state == RT_ASYNC_DONE ||
        t->state == RT_ASYNC_FAILED || t->state == RT_ASYNC_CANCELLED)
      continue;
    if (t->kind == RT_ASYNC_TIMER && t->deadline_ms >= 0) {
      int64_t delta = t->deadline_ms - now;
      if (delta < 0)
        return 0;
      if (delta < wait_ms)
        wait_ms = (int)delta;
    } else if (t->deadline_ms >= 0) {
      int64_t delta = t->deadline_ms - now;
      if (delta < 0)
        return 0;
      if (delta < wait_ms)
        wait_ms = (int)delta;
    }
  }
  if (wait_ms < 0)
    wait_ms = 0;
  return wait_ms;
}

static int rt_async_scheduler_step(int block) {
  rt_async_task *ready = rt_async_ready_pop();
  if (ready) {
    rt_async_progress_task(ready, 0, 0);
    return 1;
  }
  for (rt_async_task *t = g_async_all; t; t = t->all_next) {
    if (t->state == RT_ASYNC_RUNNING || t->state == RT_ASYNC_DONE ||
        t->state == RT_ASYNC_FAILED || t->state == RT_ASYNC_CANCELLED)
      continue;
    if (rt_async_progress_task(t, 0, 0))
      return 1;
  }
  if (!block)
    return 0;
  int wait_ms = rt_async_compute_wait_ms();
  for (rt_async_task *t = g_async_all; t; t = t->all_next) {
    if (t->state == RT_ASYNC_RUNNING || t->state == RT_ASYNC_DONE ||
        t->state == RT_ASYNC_FAILED || t->state == RT_ASYNC_CANCELLED)
      continue;
    if (rt_async_progress_task(t, 1, wait_ms))
      return 1;
  }
  if (wait_ms > 0) {
#ifdef _WIN32
    Sleep((DWORD)wait_ms);
#else
    struct timespec req;
    req.tv_sec = wait_ms / 1000;
    req.tv_nsec = (wait_ms % 1000) * 1000000;
    while (nanosleep(&req, &req) != 0 && errno == EINTR) {
    }
#endif
  }
  return 0;
}

int64_t rt_async_task_new_abi(int64_t fn, int64_t argc, int64_t argv_ptr,
                              int64_t raw_fn_v, int64_t tagged_result_v) {
  int64_t argc_raw = 0;
  int64_t *argv_copy = NULL;
  bool raw_fn = false;
  int result_kind = RT_CALLBACK_RESULT_RAW_I64;
  if (!rt_callback_abi_decode_flags(raw_fn_v, tagged_result_v, &raw_fn,
                                    &result_kind) ||
      !rt_thread_prepare_call_args(argc, argv_ptr, &argc_raw, &argv_copy))
    return 0;
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_CALL);
  if (!t) {
    free(argv_copy);
    return 0;
  }
  t->fn = fn;
  t->argc = argc_raw;
  t->argv = argv_copy;
  t->raw_fn = raw_fn;
  t->result_kind = result_kind;
  rt_async_ready_push(t);
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_task_new(int64_t fn, int64_t argc, int64_t argv_ptr) {
  return rt_async_task_new_abi(fn, argc, argv_ptr, rt_tag_v(0), rt_tag_v(0));
}

int64_t rt_async_value(int64_t value) {
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_TIMER);
  if (!t)
    return 0;
  rt_async_complete(t, value);
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_await_blocking(int64_t handle) {
  if (!handle)
    return 0;
  rt_async_task *t = rt_async_find_task(handle);
  if (!t)
    return handle;
  while (t->state != RT_ASYNC_DONE && t->state != RT_ASYNC_FAILED &&
         t->state != RT_ASYNC_CANCELLED) {
    rt_async_scheduler_step(1);
  }
  int64_t result = t->result;
  /*
   * Handles are ordinary values and may remain in user containers after
   * await. Keep the completed task record alive so runtime classification and
   * a repeated await cannot dereference freed storage.
   */
  return result;
}

int64_t rt_async_run(int64_t handle) { return rt_async_await_blocking(handle); }

int64_t rt_async_yield(void) {
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_TIMER);
  if (!t)
    return 0;
  t->deadline_ms = rt_async_now_ms();
  rt_async_ready_push(t);
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_sleep_ms(int64_t ms) {
  int64_t raw = rt_async_raw(ms);
  if (raw < 0)
    raw = 0;
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_TIMER);
  if (!t)
    return 0;
  t->deadline_ms = rt_async_now_ms() + raw;
  if (raw == 0)
    rt_async_ready_push(t);
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_wait_fd(int64_t fd, int64_t events, int64_t timeout_ms) {
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_WAIT_FD);
  if (!t)
    return 0;
  t->fd = fd;
  t->events = rt_async_raw(events);
  t->timeout_ms = rt_async_raw(timeout_ms);
  if (t->timeout_ms >= 0)
    t->deadline_ms = rt_async_now_ms() + t->timeout_ms;
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_recv(int64_t fd, int64_t buf, int64_t len, int64_t flags) {
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_RECV);
  if (!t)
    return 0;
  t->fd = fd;
  t->buf = rt_async_raw(buf);
  t->len = rt_async_raw(len);
  t->flags = rt_async_raw(flags);
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_send(int64_t fd, int64_t buf, int64_t len, int64_t flags) {
  int64_t raw_buf = rt_async_raw(buf);
  int64_t raw_len = rt_async_raw(len);
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_SEND);
  if (!t)
    return 0;
  if (!rt_async_snapshot_send(t, (const void *)(uintptr_t)raw_buf, raw_len)) {
    rt_async_all_remove(t);
    rt_async_task_free(t);
    return 0;
  }
  t->fd = fd;
  t->flags = rt_async_raw(flags);
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_accept(int64_t fd) {
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_ACCEPT);
  if (!t)
    return 0;
  t->fd = fd;
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_connect(int64_t fd, int64_t addr, int64_t addrlen) {
  int64_t raw_len = rt_async_raw(addrlen);
  int64_t raw_addr = rt_async_raw(addr);
  if (raw_len <= 0 || raw_len > 128 || !raw_addr)
    return 0;
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_CONNECT);
  if (!t)
    return 0;
  t->fd = fd;
  t->addrlen = raw_len;
  memcpy(t->addr, (const void *)(uintptr_t)raw_addr, (size_t)raw_len);
  t->old_flags = -1;
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_read_socket(int64_t fd, int64_t max_len) {
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_READ_SOCKET);
  if (!t)
    return 0;
  t->fd = fd;
  t->len = rt_async_raw(max_len);
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_write_socket_part(int64_t fd, int64_t data, int64_t off,
                                   int64_t size) {
  int64_t raw_data = rt_async_raw(data);
  int64_t raw_off = rt_async_raw(off);
  int64_t raw_size = rt_async_raw(size);
  if (!raw_data || raw_off < 0)
    return 0;
  size_t slen = rt_tagged_str_len(data);
  if ((size_t)raw_off > slen)
    raw_off = (int64_t)slen;
  if (raw_size < 0 || (size_t)(raw_off + raw_size) > slen)
    raw_size = (int64_t)slen - raw_off;
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_SEND);
  if (!t)
    return 0;
  if (!rt_async_snapshot_send(t, (const void *)(uintptr_t)(raw_data + raw_off),
                              raw_size)) {
    rt_async_all_remove(t);
    rt_async_task_free(t);
    return 0;
  }
  t->fd = fd;
  t->flags = 0;
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_write_socket_all(int64_t fd, int64_t data) {
  int64_t raw_data = rt_async_raw(data);
  if (!raw_data)
    return 0;
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_WRITE_ALL);
  if (!t)
    return 0;
  if (!rt_async_snapshot_send(t, (const void *)(uintptr_t)raw_data,
                              (int64_t)rt_tagged_str_len(data))) {
    rt_async_all_remove(t);
    rt_async_task_free(t);
    return 0;
  }
  t->fd = fd;
  t->flags = 0;
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_read_socket_until(int64_t fd, int64_t needle,
                                   int64_t max_bytes) {
  int64_t raw_needle = rt_async_raw(needle);
  if (!raw_needle)
    return rt_async_value(rt_alloc_string_len("", 0));
  int64_t max_len = rt_async_raw(max_bytes);
  if (max_len <= 0)
    max_len = 65536;
  if (max_len > 1048576)
    max_len = 1048576;
  size_t nlen = rt_tagged_str_len(needle);
  rt_async_task *t = rt_async_task_alloc(RT_ASYNC_READ_UNTIL);
  if (!t)
    return 0;
  t->fd = fd;
  t->len = max_len;
  t->needle_len = (int64_t)nlen;
  if (nlen > 0) {
    t->needle_buf = (char *)malloc(nlen);
    if (!t->needle_buf) {
      rt_async_complete(t, rt_alloc_string_len("", 0));
      return (int64_t)(uintptr_t)t;
    }
    memcpy(t->needle_buf, (const void *)(uintptr_t)raw_needle, nlen);
  }
  int64_t initial_cap = max_len < 256 ? max_len : 256;
  if (initial_cap < 1)
    initial_cap = 1;
  t->heap_buf = (char *)malloc((size_t)initial_cap);
  if (!t->heap_buf) {
    rt_async_complete(t, rt_alloc_string_len("", 0));
    return (int64_t)(uintptr_t)t;
  }
  t->heap_cap = initial_cap;
  return (int64_t)(uintptr_t)t;
}

int64_t rt_async_state_of(int64_t handle) {
  if (!handle)
    return rt_tag_v(-1);
  rt_async_task *t = rt_async_find_task(handle);
  if (!t)
    return rt_tag_v(-1);
  return rt_tag_v((int64_t)t->state);
}

/*
 * Threads the program started that have not finished. An in-process run must
 * not tear down after its entry returns while one of these is still executing
 * generated code; see ny_exit_if_threads_outlive_program.
 */
static _Atomic int64_t g_rt_live_threads;

int64_t rt_thread_live_count(void) {
  return atomic_load_explicit(&g_rt_live_threads, memory_order_acquire);
}

#ifdef _WIN32
typedef struct rt_thread_state {
  HANDLE h;
  int64_t ret;
} rt_thread_state;

typedef struct rt_thread_arg {
  int64_t fn;
  int64_t arg;
  int64_t argc;
  int64_t *argv;
  rt_thread_state *st;
  bool raw_fn;
  int result_kind;
} rt_thread_arg;

static DWORD WINAPI rt_thread_trampoline(LPVOID p) {
  rt_thread_arg *ta = (rt_thread_arg *)p;
  rt_thread_state *st = ta->st;
  int64_t fn = ta->fn;
  int64_t arg = ta->arg;
  int64_t ret = 0;
  if (ta->argc >= 0) {
    ret = rt_thread_call_dispatch_abi(fn, ta->argc, ta->argv, ta->raw_fn,
                                      ta->result_kind);
  } else if (ta->argc == -2) {
    /*
     * A raw callback is either a code address or a closure object whose
     * captured environment must be passed as the first argument.
     */
    int64_t closure_base = is_heap_ptr(fn) ? rt_untag_v(fn) : 0;
    if (closure_base &&
        *(int64_t *)(closure_base - 8) == TAG_CLOSURE) {
      int64_t code = *(int64_t *)closure_base;
      int64_t env = *(int64_t *)(closure_base + 8);
      ret = ((int64_t (*)(int64_t, int64_t))code)(env, arg);
    } else if (NY_NATIVE_IS(fn)) {
      int64_t (*f)(int64_t) = (int64_t (*)(int64_t))NY_NATIVE_DECODE(fn);
      ret = f(rt_untag_v(arg));
    } else {
      ret = ((int64_t (*)(int64_t))fn)(arg);
    }
  } else {
    if (NY_NATIVE_IS(fn)) {
      int64_t (*f)(int64_t) = (int64_t (*)(int64_t))NY_NATIVE_DECODE(fn);
      ret = rt_tag_v(f(rt_untag_v(arg)));
    } else if (is_heap_ptr(fn) &&
               *(int64_t *)(rt_untag_v(fn) - 8) == TAG_CLOSURE) {
      int64_t base = rt_untag_v(fn);
      int64_t code = *(int64_t *)base;
      int64_t env = *(int64_t *)(base + 8);
      ret = ((int64_t (*)(int64_t, int64_t))code)(env, arg);
    } else if ((fn & 1) == 0) {
      ret = ((int64_t (*)(int64_t))fn)(arg);
    } else {
      ret = ((int64_t (*)(int64_t))fn)(arg);
    }
  }
  /*
   * This thread's small-string arena and intern table are thread-local; only
   * the main thread reaches runtime cleanup, so release them here. A result
   * that still points into the arena is copied to the shared heap first.
   */
  ret = rt_thread_release_string_storage(ret);
  if (st)
    st->ret = ret;
  if (ta->argv)
    free(ta->argv);
  rt_thread_stacks_release();
  atomic_fetch_sub_explicit(&g_rt_live_threads, 1, memory_order_release);
  free(ta);
  return 0;
}

static HANDLE rt_thread_start(rt_thread_arg *ta) {
  atomic_fetch_add_explicit(&g_rt_live_threads, 1, memory_order_acq_rel);
  HANDLE h = CreateThread(NULL, 0, rt_thread_trampoline, ta, 0, NULL);
  if (!h)
    atomic_fetch_sub_explicit(&g_rt_live_threads, 1, memory_order_release);
  return h;
}

int64_t rt_thread_spawn(int64_t fn, int64_t arg) {
  rt_thread_state *st = (rt_thread_state *)malloc(sizeof(rt_thread_state));
  if (!st)
    return -1;
  st->ret = 0;
  rt_thread_arg *ta = (rt_thread_arg *)malloc(sizeof(rt_thread_arg));
  if (!ta) {
    free(st);
    return -1;
  }
  ta->fn = fn;
  ta->arg = arg;
  ta->argc = -1;
  ta->argv = NULL;
  ta->st = st;
  ta->raw_fn = false;
  ta->result_kind = RT_CALLBACK_RESULT_RAW_I64;
  HANDLE h = rt_thread_start(ta);
  if (!h) {
    free(ta);
    free(st);
    return -1;
  }
  st->h = h;
  return (int64_t)(uintptr_t)st;
}
int64_t rt_thread_spawn_raw(int64_t fn, int64_t arg) {
  if (!fn)
    return -1;
  rt_thread_state *st = (rt_thread_state *)malloc(sizeof(rt_thread_state));
  if (!st)
    return -1;
  st->ret = 0;
  rt_thread_arg *ta = (rt_thread_arg *)malloc(sizeof(rt_thread_arg));
  if (!ta) {
    free(st);
    return -1;
  }
  ta->fn = fn;
  ta->arg = arg;
  ta->argc = -2;
  ta->argv = NULL;
  ta->st = st;
  ta->raw_fn = false;
  ta->result_kind = RT_CALLBACK_RESULT_RAW_I64;
  HANDLE h = rt_thread_start(ta);
  if (!h) {
    free(ta);
    free(st);
    return -1;
  }
  st->h = h;
  return (int64_t)(uintptr_t)st;
}

int64_t rt_thread_spawn_call_abi(int64_t fn, int64_t argc, int64_t argv_ptr,
                                 int64_t raw_fn_v, int64_t tagged_result_v) {
  int64_t argc_raw = 0;
  int64_t *argv_copy = NULL;
  bool raw_fn = false;
  int result_kind = RT_CALLBACK_RESULT_RAW_I64;
  if (!rt_callback_abi_decode_flags(raw_fn_v, tagged_result_v, &raw_fn,
                                    &result_kind) ||
      !rt_thread_prepare_call_args(argc, argv_ptr, &argc_raw, &argv_copy))
    return -1;
  rt_thread_state *st = (rt_thread_state *)malloc(sizeof(rt_thread_state));
  if (!st) {
    if (argv_copy)
      free(argv_copy);
    return -1;
  }
  st->ret = 0;
  rt_thread_arg *ta = (rt_thread_arg *)malloc(sizeof(rt_thread_arg));
  if (!ta) {
    free(st);
    if (argv_copy)
      free(argv_copy);
    return -1;
  }
  ta->fn = fn;
  ta->arg = 0;
  ta->argc = argc_raw;
  ta->argv = argv_copy;
  ta->st = st;
  ta->raw_fn = raw_fn;
  ta->result_kind = result_kind;
  HANDLE h = rt_thread_start(ta);
  if (!h) {
    free(ta);
    free(st);
    if (argv_copy)
      free(argv_copy);
    return -1;
  }
  st->h = h;
  return (int64_t)(uintptr_t)st;
}

int64_t rt_thread_launch_call_abi(int64_t fn, int64_t argc, int64_t argv_ptr,
                                  int64_t raw_fn_v, int64_t tagged_result_v) {
  int64_t argc_raw = 0;
  int64_t *argv_copy = NULL;
  bool raw_fn = false;
  int result_kind = RT_CALLBACK_RESULT_RAW_I64;
  if (!rt_callback_abi_decode_flags(raw_fn_v, tagged_result_v, &raw_fn,
                                    &result_kind) ||
      !rt_thread_prepare_call_args(argc, argv_ptr, &argc_raw, &argv_copy))
    return rt_tag_v(-1);
  rt_thread_arg *ta = (rt_thread_arg *)malloc(sizeof(rt_thread_arg));
  if (!ta) {
    if (argv_copy)
      free(argv_copy);
    return rt_tag_v(-1);
  }
  ta->fn = fn;
  ta->arg = 0;
  ta->argc = argc_raw;
  ta->argv = argv_copy;
  ta->st = NULL;
  ta->raw_fn = raw_fn;
  ta->result_kind = result_kind;
  HANDLE h = rt_thread_start(ta);
  if (!h) {
    free(ta);
    if (argv_copy)
      free(argv_copy);
    return rt_tag_v(-1);
  }
  CloseHandle(h);
  return rt_tag_v(0);
}

int64_t rt_thread_spawn_call_argv(int64_t fn, int64_t argc, int64_t argv_ptr) {
  return rt_thread_spawn_call_abi(fn, argc, argv_ptr, rt_tag_v(0), rt_tag_v(1));
}

int64_t rt_thread_launch_call_argv(int64_t fn, int64_t argc, int64_t argv_ptr) {
  return rt_thread_launch_call_abi(fn, argc, argv_ptr, rt_tag_v(0),
                                   rt_tag_v(1));
}

int64_t rt_thread_spawn_call(int64_t fn, int64_t args) {
  int64_t argc = 0;
  int64_t *argv = NULL;
  if (!rt_thread_copy_dynamic_args(args, &argc, &argv))
    return -1;
  int64_t result = rt_thread_spawn_call_abi(fn, argc, (int64_t)(uintptr_t)argv,
                                            rt_tag_v(0), rt_tag_v(1));
  free(argv);
  return result;
}

int64_t rt_thread_launch_call(int64_t fn, int64_t args) {
  int64_t argc = 0;
  int64_t *argv = NULL;
  if (!rt_thread_copy_dynamic_args(args, &argc, &argv))
    return -1;
  int64_t result = rt_thread_launch_call_abi(fn, argc, (int64_t)(uintptr_t)argv,
                                             rt_tag_v(0), rt_tag_v(1));
  free(argv);
  return rt_any_to_i64(result);
}

int64_t rt_thread_join(int64_t tid) {
  if (!tid)
    return -1;
  if (is_int(tid))
    tid = rt_untag_v(tid);
  else if (NY_NATIVE_IS(tid))
    tid = (int64_t)(uintptr_t)NY_NATIVE_DECODE(tid);
  /*
   * A failed spawn returns a negative errno; dereferencing it as a state
   * pointer would fault, so reject it as the declared invalid-handle error.
   */
  if (tid <= 0)
    return -1;
  rt_thread_state *st = (rt_thread_state *)(uintptr_t)tid;
  WaitForSingleObject(st->h, INFINITE);
  CloseHandle(st->h);
  int64_t res = st->ret;
  free(st);
  return res;
}

int64_t rt_mutex_new(void) {
  HANDLE h = CreateMutexA(NULL, FALSE, NULL);
  return (int64_t)(uintptr_t)h;
}

int64_t rt_mutex_lock64(int64_t m) {
  if (is_int(m))
    m = rt_untag_v(m);
  else if (NY_NATIVE_IS(m))
    m = (int64_t)(uintptr_t)NY_NATIVE_DECODE(m);
  if (!m)
    return -1;
  DWORD r = WaitForSingleObject((HANDLE)(uintptr_t)m, INFINITE);
  return (r == WAIT_OBJECT_0) ? 0 : -1;
}

int64_t rt_mutex_unlock64(int64_t m) {
  if (is_int(m))
    m = rt_untag_v(m);
  else if (NY_NATIVE_IS(m))
    m = (int64_t)(uintptr_t)NY_NATIVE_DECODE(m);
  if (!m)
    return -1;
  return ReleaseMutex((HANDLE)(uintptr_t)m) ? 0 : -1;
}

int64_t rt_mutex_free(int64_t m) {
  if (is_int(m))
    m = rt_untag_v(m);
  else if (NY_NATIVE_IS(m))
    m = (int64_t)(uintptr_t)NY_NATIVE_DECODE(m);
  if (!m)
    return 0;
  CloseHandle((HANDLE)(uintptr_t)m);
  return 0;
}
#else
typedef struct rt_thread_arg {
  int64_t fn;
  int64_t arg;
  int64_t argc;
  int64_t *argv;
  bool raw_fn;
  int result_kind;
} rt_thread_arg;

static void *rt_thread_trampoline(void *p) {
  rt_thread_arg *ta = (rt_thread_arg *)p;
  int64_t fn = ta->fn;
  int64_t arg = ta->arg;
  int64_t res = 0;
  rt_fc_thread_enter();
  if (ta->argc >= 0) {
    res = rt_thread_call_dispatch_abi(fn, ta->argc, ta->argv, ta->raw_fn,
                                      ta->result_kind);
  } else if (ta->argc == -2) {
    /*
     * A raw callback is either a code address or a closure object whose
     * captured environment must be passed as the first argument.
     */
    int64_t closure_base = is_heap_ptr(fn) ? rt_untag_v(fn) : 0;
    if (closure_base &&
        *(int64_t *)(closure_base - 8) == TAG_CLOSURE) {
      int64_t code = *(int64_t *)closure_base;
      int64_t env = *(int64_t *)(closure_base + 8);
      res = ((int64_t (*)(int64_t, int64_t))code)(env, arg);
    } else if (NY_NATIVE_IS(fn)) {
      int64_t (*f)(int64_t) = __extension__ (int64_t (*)(int64_t))NY_NATIVE_DECODE(fn);
      res = f(rt_untag_v(arg));
    } else {
      res = ((int64_t (*)(int64_t))fn)(arg);
    }
  } else {
    if (NY_NATIVE_IS(fn)) {
      int64_t (*f)(int64_t) = __extension__ (int64_t (*)(int64_t))NY_NATIVE_DECODE(fn);
      res = rt_tag_v(f(rt_untag_v(arg)));
    } else if (is_heap_ptr(fn) &&
               *(int64_t *)(rt_untag_v(fn) - 8) == TAG_CLOSURE) {
      int64_t base = rt_untag_v(fn);
      int64_t code = *(int64_t *)base;
      int64_t env = *(int64_t *)(base + 8);
      res = ((int64_t (*)(int64_t, int64_t))code)(env, arg);
    } else if ((fn & 1) == 0) {
      res = ((int64_t (*)(int64_t))fn)(arg);
    } else {
      res = ((int64_t (*)(int64_t))fn)(arg);
    }
  }
  if (ta->argv)
    free(ta->argv);
  /*
   * This thread's small-string arena and intern table are thread-local; only
   * the main thread reaches runtime cleanup, so release them here. A result
   * that still points into the arena is copied to the shared heap first.
   */
  res = rt_thread_release_string_storage(res);
  rt_thread_stacks_release();
  rt_fc_thread_exit();
  atomic_fetch_sub_explicit(&g_rt_live_threads, 1, memory_order_release);
  free(ta);
  return (void *)(uintptr_t)res;
}

/*
 * Worker threads get an explicit stack. With attr NULL glibc sizes it from
 * RLIMIT_STACK, which is 2 MiB when the limit is unlimited (as under some
 * test harnesses and shells): deep -O0 JIT frames, such as the file
 * browser's folder scan, overflowed that. NYTRIX_THREAD_STACK_MB overrides
 * the 16 MiB default (clamped to 1..1024).
 */
static size_t rt_thread_stack_bytes(void) {
  static size_t cached;
  if (cached)
    return cached;
  size_t mb = 16;
  const char *env = getenv("NYTRIX_THREAD_STACK_MB");
  if (env && *env) {
    long v = strtol(env, NULL, 10);
    if (v >= 1 && v <= 1024)
      mb = (size_t)v;
  }
  cached = mb << 20;
  return cached;
}

static int rt_thread_start(pthread_t *tid, rt_thread_arg *ta) {
  atomic_fetch_add_explicit(&g_rt_live_threads, 1, memory_order_acq_rel);
  pthread_attr_t attr;
  int r;
  if (pthread_attr_init(&attr) == 0) {
    (void)pthread_attr_setstacksize(&attr, rt_thread_stack_bytes());
    r = pthread_create(tid, &attr, rt_thread_trampoline, ta);
    pthread_attr_destroy(&attr);
  } else {
    r = pthread_create(tid, NULL, rt_thread_trampoline, ta);
  }
  if (r)
    atomic_fetch_sub_explicit(&g_rt_live_threads, 1, memory_order_release);
  return r;
}

int64_t rt_thread_spawn(int64_t fn, int64_t arg) {
  pthread_t tid;
  rt_thread_arg *ta = malloc(sizeof(rt_thread_arg));
  if (!ta)
    return -1;
  ta->fn = fn;
  ta->arg = arg;
  ta->argc = -1;
  ta->argv = NULL;
  ta->raw_fn = false;
  ta->result_kind = RT_CALLBACK_RESULT_RAW_I64;
  int r = rt_thread_start(&tid, ta);
  if (r != 0) {
    free(ta);
    return -r;
  }
  return (int64_t)tid;
}
int64_t rt_thread_spawn_raw(int64_t fn, int64_t arg) {
  if (!fn)
    return -1;
  pthread_t tid;
  rt_thread_arg *ta = malloc(sizeof(rt_thread_arg));
  if (!ta)
    return -1;
  ta->fn = fn;
  ta->arg = arg;
  ta->argc = -2;
  ta->argv = NULL;
  ta->raw_fn = false;
  ta->result_kind = RT_CALLBACK_RESULT_RAW_I64;
  int r = rt_thread_start(&tid, ta);
  if (r != 0) {
    free(ta);
    return -r;
  }
  return (int64_t)tid;
}

int64_t rt_thread_spawn_call_abi(int64_t fn, int64_t argc, int64_t argv_ptr,
                                 int64_t raw_fn_v, int64_t tagged_result_v) {
  int64_t argc_raw = 0;
  int64_t *argv_copy = NULL;
  bool raw_fn = false;
  int result_kind = RT_CALLBACK_RESULT_RAW_I64;
  bool flags_ok = rt_callback_abi_decode_flags(raw_fn_v, tagged_result_v,
                                               &raw_fn, &result_kind);
  bool args_ok = flags_ok && rt_thread_prepare_call_args(argc, argv_ptr,
                                                         &argc_raw, &argv_copy);
  if (!flags_ok || !args_ok)
    return -1;
  pthread_t tid;
  rt_thread_arg *ta = malloc(sizeof(rt_thread_arg));
  if (!ta) {
    if (argv_copy)
      free(argv_copy);
    return -1;
  }
  ta->fn = fn;
  ta->arg = 0;
  ta->argc = argc_raw;
  ta->argv = argv_copy;
  ta->raw_fn = raw_fn;
  ta->result_kind = result_kind;
  int r = rt_thread_start(&tid, ta);
  if (r != 0) {
    if (argv_copy)
      free(argv_copy);
    free(ta);
    return -r;
  }
  return (int64_t)tid;
}

int64_t rt_thread_launch_call_abi(int64_t fn, int64_t argc, int64_t argv_ptr,
                                  int64_t raw_fn_v, int64_t tagged_result_v) {
  int64_t argc_raw = 0;
  int64_t *argv_copy = NULL;
  bool raw_fn = false;
  int result_kind = RT_CALLBACK_RESULT_RAW_I64;
  if (!rt_callback_abi_decode_flags(raw_fn_v, tagged_result_v, &raw_fn,
                                    &result_kind) ||
      !rt_thread_prepare_call_args(argc, argv_ptr, &argc_raw, &argv_copy))
    return rt_tag_v(-1);
  pthread_t tid;
  rt_thread_arg *ta = malloc(sizeof(rt_thread_arg));
  if (!ta) {
    if (argv_copy)
      free(argv_copy);
    return rt_tag_v(-1);
  }
  ta->fn = fn;
  ta->arg = 0;
  ta->argc = argc_raw;
  ta->argv = argv_copy;
  ta->raw_fn = raw_fn;
  ta->result_kind = result_kind;
  int r = rt_thread_start(&tid, ta);
  if (r != 0) {
    if (argv_copy)
      free(argv_copy);
    free(ta);
    return rt_tag_v(-r);
  }
  r = pthread_detach(tid);
  if (r != 0)
    return rt_tag_v(-r);
  return rt_tag_v(0);
}

int64_t rt_thread_spawn_call_argv(int64_t fn, int64_t argc, int64_t argv_ptr) {
  return rt_thread_spawn_call_abi(fn, argc, argv_ptr, rt_tag_v(0), rt_tag_v(1));
}

int64_t rt_thread_launch_call_argv(int64_t fn, int64_t argc, int64_t argv_ptr) {
  return rt_thread_launch_call_abi(fn, argc, argv_ptr, rt_tag_v(0),
                                   rt_tag_v(1));
}

int64_t rt_thread_spawn_call(int64_t fn, int64_t args) {
  int64_t argc = 0;
  int64_t *argv = NULL;
  if (!rt_thread_copy_dynamic_args(args, &argc, &argv))
    return -1;
  int64_t result = rt_thread_spawn_call_abi(fn, argc, (int64_t)(uintptr_t)argv,
                                            rt_tag_v(0), rt_tag_v(1));
  free(argv);
  return result;
}

int64_t rt_thread_launch_call(int64_t fn, int64_t args) {
  int64_t argc = 0;
  int64_t *argv = NULL;
  if (!rt_thread_copy_dynamic_args(args, &argc, &argv))
    return -1;
  int64_t result = rt_thread_launch_call_abi(fn, argc, (int64_t)(uintptr_t)argv,
                                             rt_tag_v(0), rt_tag_v(1));
  free(argv);
  return rt_any_to_i64(result);
}

int64_t rt_thread_join(int64_t tid) {
  if (is_int(tid))
    tid = rt_untag_v(tid);
  else if (NY_NATIVE_IS(tid))
    tid = (int64_t)(uintptr_t)NY_NATIVE_DECODE(tid);
  /*
   * A failed spawn returns 0 or a negative errno; pthread_join on such a
   * value is undefined behavior (glibc faults on -1), so reject it as the
   * declared invalid-handle error instead.
   */
  if (tid <= 0)
    return -1;
  void *ret = NULL;
  int r = pthread_join((pthread_t)tid, &ret);
  if (r != 0)
    return -r;
  return (int64_t)(uintptr_t)ret;
}

int64_t rt_mutex_new(void) {
  static _Atomic int no_padding = -1;
  if (no_padding < 0) {
    const char *env = getenv("NYTRIX_NO_MUTEX_PADDING");
    no_padding = env && *env && strcmp(env, "0") != 0;
  }
  /*
   * Distinct 128-byte allocations isolate the usual 40-byte pthread mutex
   * objects on 64-byte cache lines, even without cache-line alignment.
   */
  size_t alloc_size = !no_padding && sizeof(pthread_mutex_t) < 128u
                          ? 128u
                          : sizeof(pthread_mutex_t);
  pthread_mutex_t *m = calloc(1, alloc_size);
  if (!m)
    return 0;
  int rc = -1;
#if defined(__linux__) && defined(PTHREAD_MUTEX_ADAPTIVE_NP)
  /*
   * Short critical sections (such as thread-ring's poll/handoff loop) contend
   * briefly and pay full futex sleep/wake syscalls under non-adaptive mutexes.
   * PTHREAD_MUTEX_ADAPTIVE_NP preserves non-recursive POSIX mutex semantics
   * while spinning briefly in user space before blocking on futex.
   * NYTRIX_NO_MUTEX_ADAPTIVE=1 restores default pthread_mutex_init(m, NULL).
   */
  static _Atomic int no_adaptive = -1;
  if (no_adaptive < 0) {
    const char *env = getenv("NYTRIX_NO_MUTEX_ADAPTIVE");
    no_adaptive = env && *env && strcmp(env, "0") != 0;
  }
  if (!no_adaptive) {
    pthread_mutexattr_t attr;
    if (pthread_mutexattr_init(&attr) == 0) {
      if (pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_ADAPTIVE_NP) == 0)
        rc = pthread_mutex_init(m, &attr);
      pthread_mutexattr_destroy(&attr);
    }
  }
#endif
  if (rc != 0 && pthread_mutex_init(m, NULL) != 0) {
    free(m);
    return 0;
  }
  return (int64_t)(uintptr_t)m;
}

int64_t rt_mutex_lock64(int64_t m) {
  if (__builtin_expect(!is_int(m) && !NY_NATIVE_IS(m) && m != 0, 1))
    return pthread_mutex_lock((pthread_mutex_t *)(uintptr_t)m);
  if (is_int(m))
    m = rt_untag_v(m);
  else if (NY_NATIVE_IS(m))
    m = (int64_t)(uintptr_t)NY_NATIVE_DECODE(m);
  if (!m)
    return -1;
  return pthread_mutex_lock((pthread_mutex_t *)(uintptr_t)m);
}

int64_t rt_mutex_unlock64(int64_t m) {
  if (__builtin_expect(!is_int(m) && !NY_NATIVE_IS(m) && m != 0, 1))
    return pthread_mutex_unlock((pthread_mutex_t *)(uintptr_t)m);
  if (is_int(m))
    m = rt_untag_v(m);
  else if (NY_NATIVE_IS(m))
    m = (int64_t)(uintptr_t)NY_NATIVE_DECODE(m);
  if (!m)
    return -1;
  return pthread_mutex_unlock((pthread_mutex_t *)(uintptr_t)m);
}

int64_t rt_mutex_free(int64_t m) {
  if (is_int(m))
    m = rt_untag_v(m);
  else if (NY_NATIVE_IS(m))
    m = (int64_t)(uintptr_t)NY_NATIVE_DECODE(m);
  if (!m)
    return 0;
  pthread_mutex_destroy((pthread_mutex_t *)(uintptr_t)m);
  free((void *)(uintptr_t)m);
  return 0;
}
#endif

int64_t rt_os_name(void) {
  static int64_t cached = 0;
  if (cached)
    return cached;
#if defined(__linux__)
  const char *s = "linux";
#elif defined(__APPLE__)
  const char *s = "macos";
#elif defined(rt_FreeBSD__)
  const char *s = "freebsd";
#elif defined(_WIN32)
  const char *s = "windows";
#else
  const char *s = "unknown";
#endif
  cached = rt_alloc_string(s);
  return cached;
}

int64_t rt_arch_name(void) {
  static int64_t cached = 0;
  if (cached)
    return cached;
#if defined(__x86_64__) || defined(_M_X64)
  const char *s = "x86_64";
#elif defined(__i386__) || defined(_M_IX86)
  const char *s = "x86";
#elif defined(__aarch64__) || defined(_M_ARM64)
  const char *s = "aarch64";
#elif defined(__arm__) || defined(_M_ARM)
  const char *s = "arm";
#elif defined(__riscv)
  const char *s = "riscv";
#else
  const char *s = "unknown";
#endif
  cached = rt_alloc_string(s);
  return cached;
}

int64_t rt_main(void) {
  return (getenv("NYTRIX_TEST_MODE") != NULL) ? NY_IMM_TRUE : NY_IMM_FALSE;
}

#ifdef __linux__
int64_t rt_inotify_init(int64_t flags) {
  int fl = is_int(flags) ? (int)(flags >> 1) : (int)flags;
  int fd = inotify_init1(fl);
  if (fd < 0) {
    fd = inotify_init();
    if (fd >= 0 && (fl & O_NONBLOCK) != 0) {
      int oldfl = fcntl(fd, F_GETFL, 0);
      if (oldfl != -1)
        fcntl(fd, F_SETFL, oldfl | O_NONBLOCK);
    }
  }
  return rt_tag_v((int64_t)fd);
}

int64_t rt_inotify_add_watch(int64_t fd, int64_t path, int64_t mask) {
  RT_UNTAG_INT(fd);
  const char *p = NULL;
  if (path && !is_int(path))
    p = (const char *)path;
  else if (is_int(path) && (path >> 1) != 0)
    p = (const char *)(uintptr_t)(path >> 1);
  if (!p)
    return rt_tag_v(-1);
  int m = is_int(mask) ? (int)(mask >> 1) : (int)mask;
  int wd = inotify_add_watch((int)fd, p, (uint32_t)m);
  return rt_tag_v((int64_t)wd);
}

int64_t rt_inotify_rm_watch(int64_t fd, int64_t wd) {
  RT_UNTAG_INT(fd);
  RT_UNTAG_INT(wd);
  int r = inotify_rm_watch((int)fd, (int)wd);
  return rt_tag_v((int64_t)r);
}
#else
int64_t rt_inotify_init(int64_t flags) {
  (void)flags;
  return rt_tag_v(-1);
}
int64_t rt_inotify_add_watch(int64_t fd, int64_t path, int64_t mask) {
  (void)fd;
  (void)path;
  (void)mask;
  return rt_tag_v(-1);
}
int64_t rt_inotify_rm_watch(int64_t fd, int64_t wd) {
  (void)fd;
  (void)wd;
  return rt_tag_v(-1);
}
#endif

/*
 * macOS / BSD kqueue for file/directory watching (EVFILT_VNODE)
 */
#ifdef __APPLE__
int64_t rt_kqueue(void) {
  int kq = kqueue();
  return rt_tag_v((int64_t)kq);
}

int64_t rt_kevent(int64_t kq, int64_t ident, int64_t filter, int64_t flags,
                  int64_t fflags, int64_t data, int64_t udata) {
  RT_UNTAG_INT(kq);
  RT_UNTAG_INT(ident);
  struct kevent chlist[1];
  struct kevent *ch = NULL;
  int nch = 0;
  int do_wait = 1;
  /*
   * If ident or flags indicate register, setup changelist and do not wait for
   * events.
   */
  if (ident != 0 || flags != 0) {
    int16_t f = (int16_t)(filter ? (filter >> 1) : EVFILT_VNODE);
    uint16_t fl = (uint16_t)(flags ? (flags >> 1) : (EV_ADD | EV_CLEAR));
    uint32_t ff = (uint32_t)(fflags ? (fflags >> 1)
                                    : (NOTE_WRITE | NOTE_DELETE | NOTE_RENAME |
                                       NOTE_ATTRIB | NOTE_EXTEND));
    EV_SET(&chlist[0], (uintptr_t)ident, f, fl, ff,
           (intptr_t)(data ? (data >> 1) : 0),
           (void *)(uintptr_t)(udata ? (udata >> 1) : 0));
    ch = chlist;
    nch = 1;
    do_wait = 0;
  }
  struct kevent out[4];
  struct kevent *evout = do_wait ? out : NULL;
  int nout = do_wait ? 4 : 0;
  int n = kevent((int)kq, ch, nch, evout, nout, NULL);
  if (!do_wait) {
    return (n >= 0 ? 1 : 0); /* register result */
  }
  if (n <= 0)
    return 0;
  return rt_tag_v((int64_t)out[0].fflags);
}

int64_t rt_kqueue_close(int64_t kq) {
  RT_UNTAG_INT(kq);
  close((int)kq);
  return 0;
}

/*
 * helper to open a path for vnode watching (returns fd or 0)
 */
int64_t rt_watch_open_vnode(int64_t path) {
  const char *p = NULL;
  if (path && !is_int(path))
    p = (const char *)path;
  else if (is_int(path) && (path >> 1))
    p = (const char *)(uintptr_t)(path >> 1);
  if (!p)
    return 0;
  int fd = open(p, O_EVTONLY | O_CLOEXEC);
  if (fd < 0)
    fd = open(p, O_EVTONLY);
  return fd > 0 ? rt_tag_v((int64_t)fd) : 0;
}
#else
int64_t rt_kqueue(void) { return rt_tag_v(-1); }
int64_t rt_kevent(int64_t kq, int64_t ident, int64_t filter, int64_t flags,
                  int64_t fflags, int64_t data, int64_t udata) {
  (void)kq;
  (void)ident;
  (void)filter;
  (void)flags;
  (void)fflags;
  (void)data;
  (void)udata;
  return 0;
}
int64_t rt_kqueue_close(int64_t kq) {
  (void)kq;
  return 0;
}
int64_t rt_watch_open_vnode(int64_t path) {
  (void)path;
  return 0;
}
#endif

/*
 * Windows directory change notifications (basic support)
 */
#ifdef _WIN32
int64_t rt_win32_find_first_change(int64_t path, int64_t watch_subtree,
                                   int64_t filter) {
  const char *p = NULL;
  if (path && !is_int(path))
    p = (const char *)path;
  else if (is_int(path) && (path >> 1))
    p = (const char *)(uintptr_t)(path >> 1);
  if (!p)
    return 0;
  int subtree =
      is_int(watch_subtree) ? (int)(watch_subtree >> 1) : (int)watch_subtree;
  int filt = is_int(filter) ? (int)(filter >> 1) : (int)filter;
  if (filt == 0)
    filt = FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_FILE_NAME |
           FILE_NOTIFY_CHANGE_DIR_NAME;
  HANDLE h =
      FindFirstChangeNotificationA(p, subtree ? TRUE : FALSE, (DWORD)filt);
  return h != INVALID_HANDLE_VALUE ? (int64_t)(uintptr_t)h : 0;
}

int64_t rt_win32_find_next_change(int64_t handle) {
  if (!handle)
    return 0;
  HANDLE h = (HANDLE)(uintptr_t)handle;
  BOOL ok = FindNextChangeNotification(h);
  return ok ? 1 : 0;
}

int64_t rt_win32_find_close_change(int64_t handle) {
  if (!handle)
    return 0;
  HANDLE h = (HANDLE)(uintptr_t)handle;
  FindCloseChangeNotification(h);
  return 0;
}
#else
int64_t rt_win32_find_first_change(int64_t path, int64_t watch_subtree,
                                   int64_t filter) {
  (void)path;
  (void)watch_subtree;
  (void)filter;
  return 0;
}
int64_t rt_win32_find_next_change(int64_t handle) {
  (void)handle;
  return 0;
}
int64_t rt_win32_find_close_change(int64_t handle) {
  (void)handle;
  return 0;
}
#endif
