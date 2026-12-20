/*
 * Process-level privilege elevation for `ny` invocations.
 *
 * `--elevate` re-executes the whole ny process through pkexec/sudo so that
 * user programs can perform privileged in-process operations (for example
 * attaching to /proc/<pid>/mem).  The elevated child restores the original
 * user environment/argv, then drops effective privileges back to the
 * invoking user for compilation and temporarily regains them around
 * user-code execution, so compiler artifacts stay user-owned while the
 * program itself runs as root.
 */
#ifndef NY_ELEVATE_H
#define NY_ELEVATE_H

#include <stdbool.h>

/* Snapshot the original invocation (argv, environment, cwd, umask, groups)
 * before anything in main can mutate them.  Safe to call unconditionally:
 * the elevated child skips the snapshot because its authoritative state
 * comes from the launcher's state file. */
void ny_elevate_capture(int argc, char **argv, char **envp);

/* In the elevated child (started via the launcher state file): restore the
 * original environment, cwd, umask, groups and argv in place, mark this
 * process as the elevated one, drop effective privileges to the original
 * user for compilation, and remove the state file.  Returns false in the
 * ordinary (never re-exec'd) process, in which case nothing happens. */
bool ny_elevate_after_exec(int argc, char **argv);

/* True when this process is the elevated re-exec'd child. */
bool ny_elevate_active(void);

/* Resolve the effective elevation mode from the parsed --elevate value (or
 * NULL) plus the NYTRIX_ELEVATE environment variable.  Returns one of
 * "auto", "sudo", "pkexec", or NULL when elevation is not requested. */
const char *ny_elevate_resolve_mode(const char *opt_value);

/* Maybe re-exec this ny invocation through pkexec/sudo.  Only launches when
 * elevation is requested (mode != NULL), user code will actually execute,
 * the process is not already root, and this is not the elevated child.
 * Returns the child's exit status when a launch happened (the caller should
 * exit with it), or -1 when the current process should continue unchanged. */
int ny_elevate_maybe_launch(const char *mode, bool runs_user_code);

/* Enter the privileged window around user-code execution: the process
 * temporarily becomes fully privileged again.  Reference-counted and
 * pair-safe; no-op unless this is the elevated child. */
void ny_elevate_enter(void);

/* Leave the privileged window; drops back to the original user while
 * keeping the ability to re-enter.  No-op unless elevated. */
void ny_elevate_leave(void);

#endif
