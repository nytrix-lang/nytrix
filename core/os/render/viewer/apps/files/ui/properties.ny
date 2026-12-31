;; Inspect one entry without following symlinks. Compute checksums in bounded
;; memory on the preview worker, never on a frame or input callback.
module core.os.render.viewer.apps.files.ui.properties(inspect)
use core
use core.os.sys as sys
use core.os.atomic as atom
use core.os.time (format_time)
use core.math.hash as digest
use core.math.simd as simd
use core.math.bin as bin
use core.os.render.viewer.apps.files.ops as ops

fn _stat(int fd, str file, ptr buf) bool {
   mut number = 332
   #aarch64 { number = 291 } #endif
   sys.syscall(number, fd, file, fd == -100 ? 256 : 4096, 2047, buf) == 0
}

fn _unchanged(int fd, ptr original, ptr current) bool {
   if !_stat(fd, "", current) { return false }
   ;; inode, size, ctime, mtime and device.
   for off in [32, 40, 96, 104, 112, 120, 136] {
      if load64_i(original, off) != load64_i(current, off) { return false }
   }
   true
}

fn _checksum(str file, ptr info, ptr stop) str {
   ;; O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK.
   def int fd = __open_raw(file, 0xA0800, 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   def ptr current = malloc(256)
   if !current { return "" }
   defer { free(current) }
   if !_unchanged(fd, info, current) { return "" }
   def ptr state = digest.sha256_start()
   if !state { return "" }
   defer { free(state) }
   def capacity = 262144
   def ptr buf = malloc(capacity + 72)
   if !buf { return "" }
   defer { free(buf) }
   def size = load64_i(info, 40)
   mut int total = 0
   mut int used = 0
   while total < size {
      if stop && atom.atomic_load(stop) != 0 { return "" }
      def room = capacity - used
      def count = size - total < room ? size - total : room
      def int n = __read_fd_raw(fd, ptr_add(buf, used), count)
      if n <= 0 { return "" }
      total += n
      used += n
      if used == capacity {
         _ = simd.sha256_blocks(state, buf, capacity / 64)
         used = 0
      }
   }
   if __read_fd_raw(fd, ptr_add(buf, used), 1) != 0 || !_unchanged(fd, info, current) { return "" }
   bin.bytes_to_hex(digest.sha256_finish(state, buf, used, total))
}

fn _permissions(int mode) str {
   mut value = ""
   for mask in [256, 32, 4] {
      value += (mode & mask) != 0 ? "r" : "-"
      value += (mode & (mask >> 1)) != 0 ? "w" : "-"
      value += (mode & (mask >> 2)) != 0 ? "x" : "-"
   }
   value
}

fn inspect(str file, bool checksum=false, ptr stop=0) dict {
   if !ops.supported() { return {"error":"Properties are unavailable on this platform."} }
   def ptr info = malloc(256)
   if !info { return {"error":"Cannot allocate file information."} }
   defer { free(info) }
   if !_stat(-100, file, info) { return {"error":"Cannot read file information."} }
   def mode = load16(info, 28)
   def bits = mode & 61440
   def regular = bits == 32768
   def kind = regular ? "File" : (bits == 16384 ? "Folder" : (bits == 40960 ? "Symbolic link" : "Special file"))
   def modified = load64_i(info, 112)
   def date = modified >= 0 && modified < 253402300800 ? format_time(modified) + " UTC" : to_str(modified)
   def item = {"kind":"Properties", "type":kind, "size":load64_i(info, 40), "modified":date,
      "permissions":_permissions(mode), "uid":load32(info, 20), "gid":load32(info, 24), "regular":regular}
   if regular && checksum {
      item["digest"] = _checksum(file, info, stop)
   }
   item
}
