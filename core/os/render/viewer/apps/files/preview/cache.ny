;; Persistent CPU previews. The worker alone reads and publishes cache records.
;; Fixed slots bound disk usage even after an interrupted write. A complete
;; source identity and a checked, versioned record are required for every hit.
module core.os.render.viewer.apps.files.preview.cache(source_info, source_stamp, identity, lookup, remember)
use core
use core.mem (memcpy, memcmp)
use core.os (uid, file_remove, file_rename)
use core.os.atomic as atom
use core.os.path as path
use core.os.sys as sys
use core.math.hash as digest
use core.math.parse.data.json (json_encode, json_try_decode_bounded)
use core.str as str
use core.os.render.viewer.apps.files.ops as ops

def max_record = 8388608
def max_metadata = 1048576
def header = 128
def nofollow = 0xA0800

fn _stat(int fd, ptr info) bool {
   mut number = 332
   #aarch64 { number = 291 } #endif
   sys.syscall(number, fd, "", 4096, 2047, info) == 0 &&
   (load32(info, 0) & 2047) == 2047
}

fn source_info(int fd) dict {
   if !ops.supported() { return {} }
   def ptr info = malloc(256)
   if !info { return {} }
   defer { free(info) }
   if !_stat(fd, info) || (load16(info, 28) & 61440) != 32768 { return {} }
   ;; Device, inode, size, mode, ctime and mtime (including nanoseconds).
   ;; Unlike atime, these do not change just because a preview reads the file.
   mut stamp = to_str(load16(info, 28))
   for off in [32, 40, 96, 104, 112, 120, 136] {
      stamp += ":" + to_str(load64_i(info, off))
   }
   {"stamp":stamp, "size":load64_i(info, 40), "mtime":load64_i(info, 112)}
}

fn source_stamp(int fd) str { source_info(fd).get("stamp", "") }

fn identity(str file, bool raw, int offset, str stamp, str data, str dependencies="") str {
   if stamp == "" { return "" }
   def file_hash = digest.sha256_hex(file)
   def data_hash = digest.sha256_hex(data)
   if file_hash.len != 64 || data_hash.len != 64 { return "" }
   digest.sha256_hex("preview-v2:" + file_hash + ":" +
      to_str(raw) + ":" + to_str(offset) + ":" + stamp + ":" + data_hash + ":" + dependencies)
}

fn _valid_key(str key) bool {
   if key.len != 64 { return false }
   mut i = 0
   while i < 64 {
      def c = load8(key, i)
      if !(c >= 48 && c <= 57) && !(c >= 97 && c <= 102) { return false }
      i += 1
   }
   true
}

fn _private(int fd, int kind) bool {
   def ptr info = malloc(256)
   if !info { return false }
   defer { free(info) }
   if !_stat(fd, info) { return false }
   def mode = load16(info, 28)
   if (mode & 61440) != kind || (mode & 63) != 0 || load32(info, 20) != uid() { return false }
   kind != 32768 || load32(info, 16) == 1
}

fn _directory(str root) int {
   if !ops.supported() { return -1 }
   def dir = path.join(root == "" ? path.cache_dir() : root, "ny-preview-v1-" + to_str(uid()))
   mut mkdirat = 258
   #aarch64 { mkdirat = 34 } #endif
   _ = sys.syscall(mkdirat, -100, dir, 448)
   def int fd = __open_raw(dir, nofollow | 65536, 0)
   if fd < 0 { return -1 }
   if !_private(fd, 16384) { sys.sys_close_quiet(fd) return -1 }
   fd
}

fn _slot(int fd, str key) str {
   ;; Use the first hexadecimal nibble (16 slots). The complete key remains
   ;; in the record, so a collision evicts an entry and never becomes a hit.
   "/proc/self/fd/" + to_str(fd) + "/slot-" + str._substr(key, 0, 1)
}

fn _slice(any data, int start, int count) str {
   def ptr copy = bytes_new_raw(count + 1)
   if !copy { return "" }
   if count > 0 { memcpy(copy, ptr_add(data, start), count) }
   init_str(copy, count)
}

fn _read(str file, str key, ptr stop) str {
   def int fd = __open_raw(file, nofollow, 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   if !_private(fd, 32768) { return "" }
   def ptr info = malloc(256)
   if !info { return "" }
   defer { free(info) }
   if !_stat(fd, info) { return "" }
   def size = load64_i(info, 40)
   if size <= header + 12 || size > max_record { return "" }
   ;; A full slot may belong to a different source. Read its key first,
   ;; before allocating or touching megabytes of unrelated pixels.
   def ptr prefix = malloc(64)
   if !prefix { return "" }
   defer { free(prefix) }
   mut n = 0
   while n < 64 {
      if atom.atomic_load(stop) != 0 { return "" }
      def count = __read_fd_raw(fd, ptr_add(prefix, n), 64 - n)
      if count <= 0 { return "" }
      n += count
   }
   if memcmp(prefix, key, 64) != 0 { return "" }
   def ptr data = bytes_new_raw(size + 2)
   if !data { return "" }
   memcpy(data, prefix, 64)
   while n <= size {
      if atom.atomic_load(stop) != 0 { return "" }
      def room = size + 1 - n
      def count = __read_fd_raw(fd, ptr_add(data, n), room > 262144 ? 262144 : room)
      if count < 0 { return "" }
      if count == 0 { break }
      n += count
   }
   n == size ? init_str(data, size) : ""
}

fn _pixel_kind(str kind) bool { kind == "Image" || kind == "Font" || kind == "Model" }

fn _lines_valid(any lines, any runs) bool {
   if !is_list(lines) || lines.len > 514 || !is_list(runs) || (runs.len != 0 && runs.len != lines.len) { return false }
   for line in lines { if !is_str(line) { return false } }
   for row in runs {
      if !is_list(row) { return false }
      for run in row {
         if !is_list(run) || run.len != 2 || !is_str(run[0]) || !is_str(run[1]) { return false }
         if run[1] != "text" && run[1] != "accent" && run[1] != "warn" && run[1] != "ok" && run[1] != "text_dim" { return false }
      }
   }
   true
}

fn _decode(str record, str key, str head) dict {
   if record.len <= header + 12 || memcmp(record, key, 64) != 0 { return {} }
   def body = _slice(record, header, record.len - header)
   if body.len != record.len - header { return {} }
   def hash = digest.sha256_hex(body)
   if hash.len != 64 || memcmp(ptr_add(record, 64), hash, 64) != 0 { return {} }
   def meta_len = load32(body, 0)
   def pixel_len = load32(body, 4)
   def points_len = load32(body, 8)
   if meta_len < 1 || meta_len > max_metadata || pixel_len < 0 || points_len < 0 ||
   12 + meta_len + pixel_len + points_len != body.len { return {} }
   def parsed = json_try_decode_bounded(_slice(body, 12, meta_len), 6)
   if !parsed.get("ok", false) { return {} }
   def meta = parsed.get("value")
   if !is_dict(meta) { return {} }
   def kind = meta.get("kind", "")
   if !is_str(kind) { return {} }
   def item = {"kind":kind, "bytes":head}
   if _pixel_kind(kind) {
      def w = meta.get("width", 0)
      def h = meta.get("height", 0)
      if !is_int(w) || !is_int(h) || w < 1 || h < 1 || w > 32768 || h > 32768 || w * h * 4 != pixel_len { return {} }
      def pixels = _slice(body, 12 + meta_len, pixel_len)
      if pixels.len != pixel_len { return {} }
      def image = {"width":w, "height":h, "channels":4, "data":pixels}
      if meta.contains("tintable") {
         if type(meta.get("tintable")) != "bool" { return {} }
         image["tintable"] = meta.get("tintable")
      }
      item["image"] = image
      item["width"] = w
      item["height"] = h
      if kind == "Font" {
         def glyphs = meta.get("glyphs", 0)
         if !is_int(glyphs) || glyphs < 1 { return {} }
         item["glyphs"] = glyphs
      }
      if kind == "Model" {
         def triangles = meta.get("triangles", 0)
         if !is_int(triangles) || triangles < 1 || triangles > 100000 || triangles * 36 != points_len || w != 448 || h != 448 { return {} }
         def points = _slice(body, 12 + meta_len + pixel_len, points_len)
         if points.len != points_len { return {} }
         item["points"] = points
         item["triangles"] = triangles
         if meta.contains("renderLimited") {
            if type(meta.get("renderLimited")) != "bool" { return {} }
            item["renderLimited"] = meta.get("renderLimited")
         }
      } elif points_len != 0 { return {} }
   } elif kind == "Text" || kind == "Archive" || kind == "Hex" {
      if pixel_len != 0 || points_len != 0 { return {} }
      def lines = meta.get("lines", [])
      def runs = meta.get("runs", [])
      if !_lines_valid(lines, runs) { return {} }
      item["lines"] = lines
      if meta.contains("runs") { item["runs"] = runs }
      if kind == "Hex" && meta.contains("offset") {
         def offset = meta.get("offset")
         if !is_int(offset) || offset < 0 { return {} }
         item["offset"] = offset
      }
   } else { return {} }
   for field in ["format", "reason"] {
      if meta.contains(field) {
         if !is_str(meta.get(field)) || meta.get(field).len > 256 { return {} }
         item[field] = meta.get(field)
      }
   }
   if meta.contains("size") {
      if !is_int(meta.get("size")) || meta.get("size") < 0 { return {} }
      item["size"] = meta.get("size")
   }
   if meta.contains("limited") {
      if type(meta.get("limited")) != "bool" { return {} }
      item["limited"] = meta.get("limited")
   }
   item
}

fn _encode(str key, dict item) str {
   def kind = item.get("kind", "")
   def meta = {"kind":kind}
   mut any pixels = ""
   mut any points = ""
   if _pixel_kind(kind) {
      def image = item.get("image", {})
      pixels = image.get("data", "")
      if image.get("channels") != 4 || !(is_str(pixels) || is_bytes(pixels)) { return "" }
      def w = item.get("width", 0)
      def h = item.get("height", 0)
      if w < 1 || h < 1 || w * h * 4 != pixels.len { return "" }
      meta["width"] = w
      meta["height"] = h
      if image.contains("tintable") { meta["tintable"] = image.get("tintable") }
      if kind == "Font" { meta["glyphs"] = item.get("glyphs") }
      if kind == "Model" {
         points = item.get("points", "")
         meta["triangles"] = item.get("triangles")
         if item.contains("renderLimited") { meta["renderLimited"] = item.get("renderLimited") }
      }
   } elif kind == "Text" || kind == "Archive" || kind == "Hex" {
      meta["lines"] = item.get("lines", [])
      if item.contains("runs") { meta["runs"] = item.get("runs") }
      if item.contains("offset") { meta["offset"] = item.get("offset") }
   } else { return "" }
   for field in ["format", "reason", "size"] {
      if item.contains(field) { meta[field] = item.get(field) }
   }
   if item.contains("limited") { meta["limited"] = item.get("limited") }
   if pixels.len + points.len + header + 12 >= max_record { return "" }
   def json = json_encode(meta)
   def body_len = 12 + json.len + pixels.len + points.len
   if json.len > max_metadata || header + body_len > max_record { return "" }
   def ptr body_buf = bytes_new_raw(body_len + 1)
   if !body_buf { return "" }
   store32(body_buf, json.len, 0)
   store32(body_buf, pixels.len, 4)
   store32(body_buf, points.len, 8)
   memcpy(ptr_add(body_buf, 12), json, json.len)
   if pixels.len > 0 { memcpy(ptr_add(body_buf, 12 + json.len), pixels, pixels.len) }
   if points.len > 0 { memcpy(ptr_add(body_buf, 12 + json.len + pixels.len), points, points.len) }
   def body = init_str(body_buf, body_len)
   def hash = digest.sha256_hex(body)
   if hash.len != 64 { return "" }
   def ptr record = bytes_new_raw(header + body_len + 1)
   if !record { return "" }
   memcpy(record, key, 64)
   memcpy(ptr_add(record, 64), hash, 64)
   memcpy(ptr_add(record, header), body, body_len)
   init_str(record, header + body_len)
}

fn lookup(str root, str key, str head, ptr stop) dict {
   if !_valid_key(key) || atom.atomic_load(stop) != 0 { return {} }
   def fd = _directory(root)
   if fd < 0 { return {} }
   defer { sys.sys_close_quiet(fd) }
   def record = _read(_slot(fd, key), key, stop)
   if atom.atomic_load(stop) != 0 { return {} }
   _decode(record, key, head)
}

fn remember(str root, str key, dict item, ptr stop) {
   if !_valid_key(key) || atom.atomic_load(stop) != 0 { return }
   def record = _encode(key, item)
   if record.len == 0 || atom.atomic_load(stop) != 0 { return }
   def dir = _directory(root)
   if dir < 0 { return }
   defer { sys.sys_close_quiet(dir) }
   def slot = _slot(dir, key)
   ;; Nonblocking lock protects the fixed scratch name across instances. A
   ;; busy cache slot simply misses; it must never delay a preview.
   def lock = __open_raw(slot + ".lock", nofollow | 66, 384)
   if lock < 0 { return }
   defer { sys.sys_close_quiet(lock) }
   if !_private(lock, 32768) { return }
   mut flock = 73
   #aarch64 { flock = 32 } #endif
   if sys.syscall(flock, lock, 6) != 0 { return }
   def tmp = slot + ".tmp"
   _ = file_remove(tmp)
   def fd = __open_raw(tmp, nofollow | 193, 384)
   if fd < 0 { return }
   mut n = 0
   while n < record.len && atom.atomic_load(stop) == 0 {
      def room = record.len - n
      def count = __write_fd_raw(fd, ptr_add(record, n), room > 262144 ? 262144 : room)
      if count <= 0 { break }
      n += count
   }
   sys.sys_close_quiet(fd)
   if n == record.len && atom.atomic_load(stop) == 0 { _ = file_rename(tmp, slot) }
   _ = file_remove(tmp)
}
