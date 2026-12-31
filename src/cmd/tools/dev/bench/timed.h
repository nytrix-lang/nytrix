#ifndef NY_PERF_TIMED_H
#define NY_PERF_TIMED_H
#include "../../execute.h"
#include <errno.h>
#include <string.h>
#ifdef __linux__
#include <sys/syscall.h>
#include <poll.h>
#ifdef SYS_pidfd_open
extern long syscall(long, ...);
#endif
#endif
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

/* Keep the wall timeout inclusive. Only the interval between the two
 * launcher stamps is excluded from successful benchmark samples. */
typedef struct {
  struct timespec start;
  int fd, timed_out;
} BenchClock;

static inline double bench_ms(struct timespec a, struct timespec b) {
  return (b.tv_sec - a.tv_sec) * 1000.0 + (b.tv_nsec - a.tv_nsec) / 1e6;
}

static inline pid_t bench_fork(BenchClock *timer) {
  int pipefd[2] = {-1, -1};
#ifdef NY_TOOL_EXEC_WORKER
  if (ny_use_read_worker && pipe(pipefd) == 0 &&
      (pipefd[0] <= 2 || fcntl(pipefd[0], F_SETFL, O_NONBLOCK) < 0 ||
       fcntl(pipefd[0], F_SETFD, FD_CLOEXEC) < 0 ||
       fcntl(pipefd[1], F_SETFD, FD_CLOEXEC) < 0)) {
    close(pipefd[0]);
    close(pipefd[1]);
    pipefd[0] = pipefd[1] = -1;
  }
#endif
  clock_gettime(CLOCK_MONOTONIC, &timer->start);
  pid_t pid = fork();
  timer->timed_out = 0;
  timer->fd = pipefd[pid == 0 ? 1 : 0];
  if (pipefd[0] >= 0) {
    close(pipefd[pid == 0 ? 0 : 1]);
    if (pid < 0) close(timer->fd);
  }
  return pid;
}

static inline void bench_exec(BenchClock *timer, const char *path,
                              char *const argv[], enum ny_launch_mode mode) {
#ifdef NY_TOOL_EXEC_WORKER
  char helper[PATH_MAX], *args[4101], fd[24];
  if (timer->fd >= 0 && ny_exec_args(path, argv, mode, helper, args)) {
    size_t n = 0;
    while (argv[n]) n++;
    memmove(args + 4, args + 3, (n + 1) * sizeof(*args));
    snprintf(fd, sizeof(fd), "%d", timer->fd);
    args[1] = mode == NY_EXACT ? "timed-exact" : "timed-path";
    args[3] = fd;
    struct timespec stamp;
    if (fcntl(timer->fd, F_SETFD, 0) == 0 &&
        clock_gettime(CLOCK_MONOTONIC, &stamp) == 0 &&
        write(timer->fd, &stamp, sizeof(stamp)) == sizeof(stamp))
      execv(helper, args);
  }
#else
  (void)timer;
#endif
  if (timer->fd >= 0) close(timer->fd);
  if (mode == NY_EXACT) execv(path, argv);
  else execvp(path, argv);
  _exit(127);
}

static inline int bench_wait(BenchClock *timer, pid_t pid, int timeout,
                             double *elapsed) {
  int status = 0;
  (void)setpgid(pid, pid);
  int rc = 1;
#ifdef SYS_pidfd_open
  /* Polling waitpid every millisecond quantizes short benchmark samples. */
  int watch = (int)syscall(SYS_pidfd_open, pid, 0);
#endif
  struct timespec end;
  for (;;) {
    pid_t r = waitpid(pid, &status, WNOHANG);
    if (r < 0 && errno == EINTR) continue;
    clock_gettime(CLOCK_MONOTONIC, &end);
    if (r == pid) {
      if (WIFEXITED(status)) rc = WEXITSTATUS(status);
      else if (WIFSIGNALED(status)) rc = 128 + WTERMSIG(status);
      break;
    }
    if (r < 0) break;
    if (bench_ms(timer->start, end) >= timeout * 1000.0) {
      (void)kill(-pid, SIGKILL);
      (void)kill(pid, SIGKILL);
      while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
      timer->timed_out = 1;
      rc = 2;
      break;
    }
#ifdef SYS_pidfd_open
    if (watch >= 0) {
      double left = timeout * 1000.0 - bench_ms(timer->start, end);
      struct pollfd item = {watch, POLLIN, 0};
      if (poll(&item, 1, left > 1000 ? 1000 : (int)left + 1) >= 0 || errno == EINTR)
        continue;
      close(watch);
      watch = -1;
    }
#endif
    struct timespec pause = {0, 1000000L};
    nanosleep(&pause, NULL);
  }
#ifdef SYS_pidfd_open
  if (watch >= 0) close(watch);
#endif
  double ms = bench_ms(timer->start, end);
  if (timer->fd >= 0) {
    struct timespec stamps[2];
    ssize_t n;
    do { n = read(timer->fd, stamps, sizeof(stamps)); } while (n < 0 && errno == EINTR);
    close(timer->fd);
    if (rc == 0 && n == sizeof(stamps)) {
      double overhead = bench_ms(stamps[0], stamps[1]);
      if (overhead >= 0 && overhead <= ms) ms -= overhead;
    }
  }
  if (elapsed) *elapsed = ms;
  return rc;
}
#endif
