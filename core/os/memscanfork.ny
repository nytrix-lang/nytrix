;; Managed debugging of one explicitly launched, unprivileged child.
module core.os.memscanfork(start, stop, active, target_pid, last_error, poll)
use core
use core.os as os
use core.os.io as io
use core.os.proc as proc
use core.os.sys as sys
use core.os.memscan as ms
use core.os.net.socket as sock
use core.str as str

mut any _child = 0
mut int _child_pid = 0
mut int _pidfd = -1
mut str _error = ""

fn last_error() str { _error }
fn active() bool { _pidfd >= 0 && _child_pid > 0 }
fn target_pid() int { active() ? _child_pid : 0 }

fn _unprivileged(str status) bool {
   def dict fields = proc.kv(status)
   def list ids = str.split_words(str.replace(to_str(fields.get("Uid", "")), "\t", " "))
   def int user = os.uid()
   if user <= 0 || ids.len != 4 { return false }
   mut int i = 0
   while i < 4 {
      if to_str(ids.get(i, "")) != to_str(user) { return false }
      i += 1
   }
   to_str(fields.get("CapEff", "")) == "0000000000000000" &&
      to_str(fields.get("CapPrm", "")) == "0000000000000000"
}

fn _exited(int timeout_ms=0) bool {
   _pidfd >= 0 && sock.socket_poll_fds([_pidfd], 1, timeout_ms).len > 0
}

fn _release() any {
   if is_dict(_child) { io.close(_child) }
   sys.sys_close_quiet(_pidfd)
   _child = 0
   _child_pid = 0
   _pidfd = -1
   0
}

fn stop() bool {
   "Detach and close the owned child; never signal a user-selected PID."
   if !active() { return true }
   if ms.pid() == _child_pid { ms.detach_process() }
   if !_exited() {
      proc.pidfd_signal(_pidfd, 15)
      if !_exited(150) { proc.pidfd_signal(_pidfd, 9) }
      if !_exited(750) {
         _error = "Debug target has not exited yet"
         return false
      }
   }
   _release()
   true
}

fn start(list argv, bool allow_write=true) bool {
   "Launch a debug target using normal user permissions. Bind its exact process identity."
   _error = ""
   if !stop() { return false }
   if argv.len == 0 { _error = "Select a debug executable" return false }
   if !_unprivileged(proc.read("/proc/self/status")) {
      _error = "Managed debugging must run as an unprivileged user"
      return false
   }
   def str path = to_str(argv.get(0, ""))
   if !str.startswith(path, "/") || !os.is_file(path) {
      _error = "Provide an explicit absolute executable path"
      return false
   }
   def int check_fd = proc.pidfd_open(os.pid())
   if check_fd < 0 { _error = "Managed debugging requires Linux pidfd support" return false }
   sys.sys_close_quiet(check_fd)
   ms.detach_process()
   _child = io.spawn(path, argv)
   if !is_dict(_child) { _child = 0 _error = "Could not launch debug target" return false }
   _child_pid = int(_child.get("pid", 0))
   _pidfd = proc.pidfd_open(_child_pid)
   if _pidfd < 0 {
      ;; This PID belongs to our freshly spawned, unreaped direct child.
      if _child_pid > 0 { sys.sys_kill(_child_pid, 9) }
      _release()
      _error = "Could not bind the debug target process"
      return false
   }
   def str base = "/proc/" + to_str(_child_pid)
   def str status = proc.read(base + "/status")
   if _exited() || proc.kv_int(status, "PPid", -1) != os.pid() || !_unprivileged(status) {
      stop()
      _error = "Debug target exited or is not an unprivileged direct child"
      return false
   }
   ;; Noninteractive target. Drain output during polling rather than allowing
   ;; a full stdout pipe to stall it.
   io.shutdown_send(_child)
   if sock.socket_set_nonblocking(int(_child.get("out", -1)), true) != 0 {
      stop()
      _error = "Could not configure debug target output"
      return false
   }
   if !ms.attach(_child_pid, allow_write) {
      def str reason = ms.last_error()
      stop()
      _error = reason
      return false
   }
   true
}

fn poll() bool {
   "Service the managed child's output and detect termination."
   if !active() { return false }
   if _exited() {
      if ms.pid() == _child_pid { ms.detach_process() }
      _release()
      _error = "Debug target exited"
      return false
   }
   if ms.pid() != _child_pid {
      stop()
      _error = "Debug session detached"
      return false
   }
   mut int i = 0
   while i < 4 {
      def data = io.recv(_child, 4096)
      if !is_str(data) || data.len == 0 { break }
      i += 1
   }
   true
}
