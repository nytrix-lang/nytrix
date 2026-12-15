;; Prepare an entire tree or archive in a private sibling. The Manager publishes
;; the result with a single no-replace rename after the helper has finished.
module core.os.ui.render.viewer.files.staging(publish, rename_new, archive_target, archive_tool)
use core
use core.str as str
use core.os (ticks, pid, msleep)
use core.os.sys as sys
use core.os.path as path
use core.os.fs as fs
use core.os.proc as proc
use core.os.process as process
use core.os.atomic as atom

fn rename_new(str src, str dest) int {
   ;; renameat2(AT_FDCWD, ..., RENAME_NOREPLACE) also guards dangling links.
   mut number = 316
   #aarch64 { number = 276 } #endif
   sys.syscall(number, -100, src, -100, dest, 1)
}

fn archive_tool() bool { fs.is_file("/usr/bin/bsdtar") }

fn _physical(str dir) str {
   ;; O_PATH | O_DIRECTORY | O_CLOEXEC. Compare resolved ancestors, so a
   ;; symlinked destination cannot put a staging folder inside its source.
   def int fd = __open_raw(dir, 0x290000, 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   proc.readlink("/proc/self/fd/" + to_str(fd))
}

fn _private(str dir) str {
   mut mkdirat = 258
   #aarch64 { mkdirat = 34 } #endif
   def folder = path.join(dir, ".ny-stage-" + to_str(pid()) + "-" + to_str(ticks()))
   if sys.syscall(mkdirat, -100, folder, 448) != 0 { return "" }
   folder
}

fn _discard(str stage) {
   ;; Only clean the scratch directory allocated by _private. Never traverse
   ;; a user-supplied path, even if a copied tree contains symbolic links.
   if stage == "" || !str.startswith(path.basename(stage), ".ny-stage-" + to_str(pid()) + "-") { return }
   if is_ok(fs.remove_dir(stage)) { return }
   _ = process.run("/usr/bin/rm", ["-rf", "--one-file-system", "--", stage])
}

fn archive_target(list paths, bool unpack) str {
   if paths.len == 0 { return "" }
   def dir = path.dirname(paths[0])
   mut name = "Archive.zip"
   if unpack {
      if paths.len != 1 { return "" }
      def parts = path.splitext(path.basename(paths[0]))
      if parts[0] == "" || parts[0] == "." || parts[0] == ".." { return "" }
      name = parts[0] + " (extracted)"
   } elif paths.len == 1 { name = path.basename(paths[0]) + ".zip" }
   path.join(dir, name)
}

fn _helper(str tool, list args, ptr stop, ptr written) int {
   ;; Only signal our own unreaped child. Drain its diagnostic pipe without
   ;; blocking so a noisy helper cannot stall the worker or hide cancellation.
   if atom.atomic_load(stop) != 0 { return -125 }
   def ptr scratch = malloc(8192)
   if !scratch { return -12 }
   defer { free(scratch) }
   def child = process.popen(tool, [tool].extend(args))
   if !is_list(child) { return -5 }
   def int id = child[0]
   def int fd = child[2]
   sys.sys_close_quiet(child[1])
   defer { sys.sys_close_quiet(fd) }
   mut fcntl, wait4 = 72, 61
   #aarch64 { fcntl = 25 wait4 = 260 } #endif
   def nonblocking = sys.syscall(fcntl, fd, 4, 2048) == 0
   def io = "/proc/" + to_str(id) + "/io"
   mut int sampled = 0
   mut int sent = 0
   while true {
      def int exited = sys.syscall(wait4, id, scratch, 1, 0)
      if exited == id {
         if sent != 0 || atom.atomic_load(stop) != 0 { return -125 }
         return load32(scratch, 0) == 0 ? 0 : -5
      }
      if exited == -4 { continue }
      if exited < 0 { return -5 }
      def now = ticks()
      if !nonblocking || atom.atomic_load(stop) != 0 {
         if sent == 0 { _ = sys.sys_kill(id, 15) sent = now }
         elif sent > 0 && now - sent >= 500000000 { _ = sys.sys_kill(id, 9) sent = -1 }
      }
      if nonblocking { _ = __read_fd_raw(fd, scratch, 8192) }
      if written && now - sampled > 50000000 {
         def n = proc.kv_int(proc.read(io, 512), "wchar", -1)
         if n > 0 { atom.atomic_store(written, n) }
         sampled = now
      }
      msleep(8)
   }
   -5
}

fn publish(str action, list paths, str dest, ptr stop, bool replace=false, ptr written=0) int {
   if replace && action != "copy" { return -22 }
   if paths.len == 0 || !path.is_abs(dest) { return -22 }
   def src = paths[0]
   def parent = path.dirname(dest)
   if action == "copy" && fs.is_dir(src) {
      def origin = _physical(src)
      def target = _physical(parent)
      if origin == "" || origin == "/" || target == "" || target == origin || str.startswith(target, origin + "/") {
         return -22
      }
   }
   if action != "copy" && !archive_tool() { return -38 }
   if atom.atomic_load(stop) != 0 { return -125 }
   def stage = _private(parent)
   if stage == "" { return -13 }
   defer { _discard(stage) }
   def temp = path.join(stage, "payload")
   mut result = -1
   if action == "copy" {
      ;; Copy links as links and keep timestamps, mode, ACLs and hard links.
      result = _helper("/usr/bin/cp", ["-a", "--", src, temp], stop, written)
   } elif action == "extract" {
      if is_ok(fs.make_dir(temp)) {
         result = _helper("/usr/bin/bsdtar", ["-xf", src, "-C", temp, "--no-same-owner", "--no-same-permissions"], stop, written)
      }
   } elif action == "compress" {
      mut args = ["--format", "zip", "-cf", temp, "-C", parent, "--"]
      for file in paths {
         if path.dirname(file) != parent { return -22 }
         args = args.append("./" + path.basename(file))
      }
      result = _helper("/usr/bin/bsdtar", args, stop, written)
   }
   if atom.atomic_load(stop) != 0 { return -125 }
   if result != 0 { return -5 }
   if replace { return __rename_raw(temp, dest) }
   rename_new(temp, dest)
}
