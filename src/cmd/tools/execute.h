/* Called in the child after descriptor setup, limits and group isolation.
 * An unsuccessful exec of the helper leaves the original command unstarted.
 * Never retry after the helper has taken ownership of the child. */
#ifndef NY_TOOLS_EXECUTE_H
#define NY_TOOLS_EXECUTE_H
#ifndef _WIN32
#include <unistd.h>
#ifdef NY_TOOL_EXEC_WORKER
#include "read.h"
#endif

enum ny_launch_mode { NY_EXACT, NY_PATH, NY_FUZZ, NY_PROFILE };
#ifdef NY_TOOL_EXEC_WORKER
static inline int ny_exec_args(const char *file, char *const argv[],
                               enum ny_launch_mode mode, char *helper,
                               char **args) {
  if (ny_use_read_worker && file && *file && argv && argv[0] &&
      strcmp(file, "/proc/self/exe")) {
    if (ny_read_sibling(helper)) {
      char *base = strrchr(helper, '/');
      memcpy(base, "/ny-tool-exec", sizeof("/ny-tool-exec"));
      size_t count = 0;
      while (count < 4096 && argv[count])
        ++count;
      if (!argv[count]) {
        args[0] = helper;
        /* Profile requests carry the operation, data path and target only. */
        if (mode == NY_PROFILE) {
          args[1] = "profile";
          args[2] = "perf";
          if (count >= 9 && !strcmp(argv[1], "record")) {
            args[3] = "record";
            args[4] = argv[3];
            args[5] = argv[7];
            memcpy(args + 6, argv + 8, (count - 7) * sizeof(*args));
          } else if (count >= 5 && !strcmp(argv[1], "stat")) {
            args[3] = "stat";
            memcpy(args + 4, argv + 4, (count - 3) * sizeof(*args));
          } else if ((count == 8 || count == 12) && !strcmp(argv[1], "report")) {
            args[3] = count == 8 ? "report" : "graph";
            args[4] = argv[5];
            args[5] = NULL;
          } else {
            return 0;
          }
          return 1;
        }
        args[1] = mode == NY_EXACT ? "exact" : mode == NY_FUZZ ? "fuzz" : "path";
        args[2] = (char *)file;
        memcpy(args + 3, argv, (count + 1) * sizeof(*args));
        return 1;
      }
    }
  }
  return 0;
}
#endif

static inline int ny_tool_exec(const char *file, char *const argv[],
                               enum ny_launch_mode mode) {
#ifdef NY_TOOL_EXEC_WORKER
  char helper[PATH_MAX], *args[4100];
  if (ny_exec_args(file, argv, mode, helper, args))
    execv(helper, args);
#endif
  return mode == NY_EXACT ? execv(file, argv) : execvp(file, argv);
}
#endif
#endif
