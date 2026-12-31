;; Shared byte offsets, hex pairs and printable ASCII for Quick Look and terminal output.
module core.os.render.viewer.apps.files.preview.hexview(run_hex, hex_row, hex_lines, seek_bytes)
use core
use core.math (min)
use core.os.sys as sys
use core.str as str

def USAGE = "usage: editor hexdump [-n N] [-s N] [-w N] FILE"

fn hex_row(str data, int off, int end, int width, int base=0) str {
   "Formats one row of `width` bytes starting at byte offset `off`."
   if width < 1 || width > 4096 || off < 0 || off >= end || off >= data.len { return "" }
   def digits = "0123456789abcdef"
   def count = min(width, min(end, data.len) - off)
   def address = str.to_hex(base + off, 8)
   def gutter = address.len + 2 + width * 3 + 2
   def size = gutter + count + 2
   def ptr row = bytes_new_raw(size + 1)
   if !row { return "" }
   memcpy(row, address, address.len)
   memset(ptr_add(row, address.len), 32, gutter - address.len)
   store8(row, 124, gutter)
   mut j = 0
   while j < count {
      def b = load8(data, off + j)
      def pos = address.len + 2 + j * 3 + (j >= width / 2 ? 1 : 0)
      store8(row, load8(digits, b >> 4), pos)
      store8(row, load8(digits, b & 15), pos + 1)
      store8(row, str.ascii_is_printable(b) ? b : 46, gutter + 1 + j)
      j += 1
   }
   store8(row, 124, size - 1)
   init_str(row, size)
}

fn hex_lines(str data, int width=16, int base=0) list {
   mut lines = []
   if width <= 0 { return lines }
   def end = min(data.len, 4096)
   mut off = 0
   while off < end {
      lines = lines.append(hex_row(data, off, end, width, base))
      off += width
   }
   lines
}

fn seek_bytes(int fd, int offset) bool {
   if offset == 0 { return true }
   if offset < 0 { return false }
   #linux {
      mut int seek = 8
      #aarch64 { seek = 62 } #elif arm { seek = 19 } #endif
      return sys.syscall(seek, fd, offset, 0) == offset
   } #else {
      def ptr buffer = malloc(4096)
      if !buffer { return false }
      defer { free(buffer) }
      mut left = offset
      while left > 0 {
         def n = __read_fd_raw(fd, buffer, min(4096, left))
         if n <= 0 { return n == 0 }
         left -= n
      }
      return true
   } #endif
}

fn run_hex(list args) int {
   mut path = ""
   mut limit = -1
   mut start = 0
   mut width = 16
   mut i = 1
   mut options = true
   while i < args.len {
      def arg = to_str(args[i])
      if options && (arg == "--help" || arg == "-h") { print(USAGE) return 0 }
      if options && arg == "--" { options = false }
      elif options && (arg == "-n" || arg == "-s" || arg == "-w") {
         i += 1
         def raw = to_str(args.get(i, ""))
         if raw.len == 0 || raw.len > 18 || !str.ascii_all_digit(raw) { eprint(USAGE) return 2 }
         def count = str.atoi(raw)
         if arg == "-n" { limit = count }
         elif arg == "-s" { start = count }
         elif count > 0 && count <= 4096 { width = count }
         else { eprint("hexdump: width must be 1..4096") return 2 }
      } elif path != "" || (options && str.startswith(arg, "-")) { eprint(USAGE) return 2 }
      else { path = arg }
      i += 1
   }
   if path == "" { eprint(USAGE) return 2 }
   def fd = __open_raw(path, 0, 0)
   if fd < 0 { eprint("hexdump: cannot open " + path) return 1 }
   defer { sys.sys_close_quiet(fd) }
   if !seek_bytes(fd, start) { eprint("hexdump: cannot seek in " + path) return 1 }
   ;; Read a whole number of rows per block, even with custom row widths.
   def block = (65536 / width) * width
   mut total = 0
   while limit < 0 || total < limit {
      def want = limit < 0 ? block : min(block, limit - total)
      def ptr buffer = bytes_new_raw(want + 1)
      if !buffer { return 1 }
      mut used = 0
      while used < want {
         def n = __read_fd_raw(fd, ptr_add(buffer, used), want - used)
         if n < 0 { eprint("hexdump: cannot read " + path) return 1 }
         if n == 0 { break }
         used += n
      }
      def str data = init_str(buffer, used)
      mut off = 0
      while off < used {
         print(hex_row(data, off, used, width, start + total))
         off += width
      }
      if used < want { break }
      total += used
   }
   0
}
