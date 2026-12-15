;; One background transfer per Manager. Publish complete copies and require
;; explicit conflict resolution before replacing another regular file.
module core.os.ui.render.viewer.files.ops(rename_new, start, poll, cancel, close, supported)
use core
use core.os (thread_spawn, thread_join, file_remove, ticks)
use core.os.atomic as atom
use core.os.sys as sys
use core.os.path as path
use core.os.ui.render.viewer.files.staging as stage

fn supported() bool {
   #linux {
      #if x86_64 || aarch64 { return true } #endif
   } #endif
   false
}

fn rename_new(str src, str dest) int { stage.rename_new(src, dest) }

fn _validate(str src, str dest, bool replace, dict job) int {
   ;; Compare the device/inode pair, including aliases through a different parent.
   mut statx = 332
   #aarch64 { statx = 291 } #endif
   def ptr info = malloc(256)
   if !info { return -12 }
   defer { free(info) }
   def result = sys.syscall(statx, -100, src, 256, 2047, info)
   if result != 0 { return result }
   def kind = load16(info, 28) & 61440
   if kind != 32768 && kind != 16384 { return -22 }
   job["directory"] = kind == 16384
   if job.get("action") == "extract" && kind != 32768 { return -22 }
   def int inode = load64_i(info, 32)
   def int device = load64_i(info, 136)
   def other = sys.syscall(statx, -100, dest, 256, 2047, info)
   if other == -2 { return 0 }
   if other != 0 { return other }
   if !replace || kind == 16384 { return -17 }
   if (load16(info, 28) & 61440) != 32768 { return -22 }
   if inode == load64_i(info, 32) && device == load64_i(info, 136) { return -22 }
   0
}

fn _staged(dict job, str action) int {
   stage.publish(action, job.get("paths"), job.get("dest"), job.get("stop"), job.get("replace") && !job.get("directory"), job.get("bytes"))
}

fn _copy(dict job) int {
   ;; Open only a regular file. O_NONBLOCK prevents waiting on a named pipe.
   def int input = __open_raw(job.get("src"), 0xA0800, 0)
   if input < 0 { return input }
   defer { sys.sys_close_quiet(input) }
   mut statx, sync, linkat = 332, 74, 265
   #aarch64 { statx = 291 sync = 82 linkat = 37 } #endif
   def ptr info = malloc(256)
   if !info { return -12 }
   defer { free(info) }
   if sys.syscall(statx, input, "", 4096, 2047, info) != 0 { return -5 }
   def int mode = load16(info, 28)
   if (mode & 61440) != 32768 { return -22 }
   def int size = load64_i(info, 40)
   atom.atomic_store(job.get("total"), size)
   ;; O_TMPFILE | O_WRONLY | O_CLOEXEC. An interrupted or failed job needs
   ;; only a close. No temporary path can be mistaken for a finished file.
   def dest = job.get("dest")
   def int output = __open_raw(path.dirname(dest), 0x490001, mode & 511)
   if output == -95 || output == -22 || output == -21 { return _staged(job, "copy") }
   if output < 0 { return output }
   defer { sys.sys_close_quiet(output) }
   def ptr buf = malloc(1048576)
   if !buf { return -12 }
   defer { free(buf) }
   mut int done = 0
   while done < size {
      if atom.atomic_load(job.get("stop")) != 0 { return -125 }
      def int amount = size - done > 1048576 ? 1048576 : size - done
      def int n = __read_fd_raw(input, buf, amount)
      if n <= 0 { return -5 }
      mut int off = 0
      while off < n {
         def int sent = __write_off_raw(output, buf, n - off, off)
         if sent <= 0 { return -5 }
         off += sent
      }
      done += n
      atom.atomic_store(job.get("bytes"), done)
   }
   if __read_fd_raw(input, buf, 1) != 0 { return -5 }
   ;; Preserve ordinary access bits and nanosecond access/modification times.
   ;; Privileged mode bits do not belong on a copy owned by a different user.
   mut chmod, utimensat = 91, 280
   #aarch64 { chmod = 52 utimensat = 88 } #endif
   memcpy(buf, ptr_add(info, 64), 16)
   memcpy(ptr_add(buf, 16), ptr_add(info, 112), 16)
   if sys.syscall(chmod, output, mode & 511) != 0 || sys.syscall(utimensat, output, 0, buf, 0) != 0 { return -5 }
   if sys.syscall(sync, output) != 0 { return -5 }
   if atom.atomic_load(job.get("stop")) != 0 { return -125 }
   def source = "/proc/self/fd/" + to_str(output)
   if !job.get("replace") { return sys.syscall(linkat, -100, source, -100, dest, 1024) }
   ;; Publish a completed sibling first so failed copies never truncate the old file.
   def temp = path.join(path.dirname(dest), ".ny-copy-" + to_str(ticks()))
   def linked = sys.syscall(linkat, -100, source, -100, temp, 1024)
   if linked != 0 { return linked }
   def rc = __rename_raw(temp, dest)
   if rc < 0 { _ = file_remove(temp) }
   rc
}

fn _across(dict job) int {
   ;; Recheck source identity and modification time after publication. If the
   ;; source changed, leave both files in place and surface the conflict.
   mut statx = 332
   #aarch64 { statx = 291 } #endif
   def ptr info = malloc(512)
   if !info { return -12 }
   defer { free(info) }
   def src = job.get("src")
   if sys.syscall(statx, -100, src, 256, 2047, info) != 0 { return -5 }
   if (load16(info, 28) & 61440) != 32768 { return -18 }
   def result = _copy(job)
   if result != 0 { return result }
   if sys.syscall(statx, -100, src, 256, 2047, ptr_add(info, 256)) != 0 { return -116 }
   for offset in [32, 40, 96, 104, 112, 120, 136] {
      if load64_i(info, offset) != load64_i(info, offset + 256) { return -116 }
   }
   if atom.atomic_load(job.get("stop")) != 0 || is_err(file_remove(src)) { return -116 }
   0
}

fn _worker(dict job) {
   def src = job.get("src")
   def dest = job.get("dest")
   def replace = job.get("replace")
   mut result = _validate(src, dest, replace, job)
   if atom.atomic_load(job.get("stop")) != 0 { result = -125 }
   if result == 0 {
      if job.get("action") != "" { result = _staged(job, job.get("action")) }
      elif job.get("link") {
         ;; symlinkat fails atomically on collision, including dangling links.
         mut symlinkat = 266
         #aarch64 { symlinkat = 36 } #endif
         result = sys.syscall(symlinkat, src, -100, dest)
      } elif job.get("move") {
         if replace { result = __rename_raw(src, dest) }
         else { result = rename_new(src, dest) }
         if result == -18 && !job.get("directory") { job["crossed"] = true result = _across(job) }
      } elif job.get("directory") { result = _staged(job, "copy") }
      else { result = _copy(job) }
   }
   atom.atomic_store(job.get("result"), result)
}

fn _release(dict job) {
   for field in ["stop", "total", "bytes", "result"] { atom.atomic_free(job.get(field)) }
}

fn start(str src, str dest, bool move, bool replace=false, bool link=false, str action="", list paths=[]) dict {
   if !supported() || !path.is_abs(src) || !path.is_abs(dest) { return {} }
   if link && (move || replace) { return {} }
   if action != "" && action != "compress" && action != "extract" { return {} }
   if action != "" && (move || link || replace || paths.len == 0 || src != paths[0]) { return {} }
   def job = {"crossed":false, "directory":false, "action":action, "paths":action == "" ? [src] : paths, "link":link, "src":src, "dest":dest, "move":move, "replace":replace, "stop":atom.atomic_i64(),
      "total":atom.atomic_i64(), "bytes":atom.atomic_i64(), "result":atom.atomic_i64(1)}
   for field in ["stop", "total", "bytes", "result"] {
      if !job.get(field) { _release(job) return {} }
   }
   def handle = thread_spawn(_worker, job)
   if int(handle) <= 0 { _release(job) return {} }
   {"thread":handle, "job":job, "status":1, "done":0, "total":0}
}

fn poll(dict state) int {
   "Return 1 while running, 0 on success or a negative Linux error."
   if state.get("status", -1) != 1 { return int(state.get("status", -1)) }
   def job = state.get("job")
   def code = int(atom.atomic_load(job.get("result")))
   state["done"] = atom.atomic_load(job.get("bytes"))
   state["total"] = atom.atomic_load(job.get("total"))
   if code != 1 {
      _ = thread_join(state.get("thread"))
      _release(job)
      state["status"] = code
   }
   code
}

fn cancel(dict state) {
   if state.get("status", -1) == 1 { atom.atomic_store(state.get("job").get("stop"), 1) }
}

fn close(dict state) {
   if state.get("status", -1) != 1 { return }
   cancel(state)
   _ = thread_join(state.get("thread"))
   _release(state.get("job"))
   state["status"] = -125
}
