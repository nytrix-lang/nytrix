;; Freedesktop global thumbnail repository. This stores only display pixels
;; and standard source identity metadata, independently of Quick Look's
;; full-resolution pixels, model geometry and private cache records.
module core.os.render.viewer.files.preview.thumbnail(file_uri, filename, lookup, publish)
use core
use core.mem (memcmp)
use core.os (env, uid, pid, ticks, file_remove, file_rename)
use core.os.atomic as atom
use core.os.proc as proc
use core.os.sys as sys
use core.str as str
use core.math.hash as digest
use core.math.parse.img.png as png
use core.math.parse.img.ops as image_ops
use core.os.render.viewer.files.ops as ops
use core.os.render.viewer.files.ops.staging as stage
use core.os.render.viewer.files.preview.cache as disk

def max_file = 1048576

fn _stopped(ptr stop) bool { stop != 0 && atom.atomic_load(stop) != 0 }

fn _fd_path(int fd) str { "/proc/self/fd/" + to_str(fd) }

fn _physical(int fd) str {
   def file = proc.readlink(_fd_path(fd))
   file.len > 0 && file.len < 4096 && load8(file, 0) == 47 ? file : ""
}

fn _same_source(int fd, str file, dict source) bool {
   def stamp = source.get("stamp", "")
   if stamp == "" || disk.source_stamp(fd) != stamp { return false }
   ;; A path can be replaced while its original descriptor remains readable.
   ;; The standard cache is keyed by path, so check both identities.
   def check = __open_raw(file, stage.read_flags(), 0)
   if check < 0 { return false }
   defer { sys.sys_close_quiet(check) }
   disk.source_stamp(check) == stamp
}

fn _uri(str file) str {
   ;; The kernel supplies an absolute path for the pinned file, avoiding
   ;; lexical '..' collapsing through symlinked ancestors and treating literal
   ;; backslashes as filename bytes on Linux. Match GIO's escaped file URIs.
   if file == "" { return "" }
   def ptr out = bytes_new_raw(7 + file.len * 3 + 1)
   if !out { return "" }
   memcpy(out, "file://", 7)
   def hex = "0123456789ABCDEF"
   def safe = "/!$&'()*+,-.:=@_~"
   mut n = 7
   for i in range(file.len) {
      def c = load8(file, i)
      mut allowed = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57)
      for j in range(safe.len) { if c == load8(safe, j) { allowed = true break } }
      if allowed {
         store8(out, c, n)
         n += 1
      } else {
         store8(out, 37, n)
         store8(out, load8(hex, c >> 4), n + 1)
         store8(out, load8(hex, c & 15), n + 2)
         n += 3
      }
   }
   init_str(out, n)
}

fn file_uri(int fd) str {
   ops.supported() ? _uri(_physical(fd)) : ""
}

fn filename(str uri) str {
   if uri == "" { return "" }
   def key = digest.md5(uri)
   key.len == 32 ? str.lower(key) + ".png" : ""
}

fn _root(str override) str {
   if override != "" { return override }
   def xdg = env("XDG_CACHE_HOME")
   if is_str(xdg) && xdg.len > 0 && load8(xdg, 0) == 47 { return xdg }
   def home = env("HOME")
   if !is_str(home) || home.len == 0 || load8(home, 0) != 47 { return "" }
   to_str(home) + "/.cache"
}

fn _stat(int fd, ptr info) bool {
   mut statx = 332
   #aarch64 { statx = 291 } #endif
   sys.syscall(statx, fd, "", 4096, 2047, info) == 0 &&
      (load32(info, 0) & 2047) == 2047
}

fn _mode(int fd, int kind, bool private) bool {
   def ptr info = malloc(256)
   if !info { return false }
   defer { free(info) }
   if !_stat(fd, info) || load32(info, 20) != uid() { return false }
   def mode = load16(info, 28)
   if (mode & 61440) != kind || (mode & (private ? 63 : 18)) != 0 { return false }
   if kind == 32768 { return load32(info, 16) == 1 }
   true
}

fn _directory(str file, bool private, bool create) int {
   if create {
      mut mkdirat = 258
      #aarch64 { mkdirat = 34 } #endif
      _ = sys.syscall(mkdirat, -100, file, 448)
   }
   mut directory = 65536
   #aarch64 { directory = 16384 } #endif
   def fd = __open_raw(file, stage.read_flags() | directory, 0)
   if fd < 0 { return -1 }
   if !_mode(fd, 16384, private) { sys.sys_close_quiet(fd) return -1 }
   fd
}

fn _inside(str file, str folder) bool {
   folder != "" && (file == folder || str.startswith(file, folder + "/"))
}

fn _repo(str root, str source_file, bool create) int {
   def base = _root(root)
   if base == "" { return -1 }
   def dir = _directory(base, false, create)
   if dir < 0 { return -1 }
   defer { sys.sys_close_quiet(dir) }
   def cache = _directory(_fd_path(dir) + "/thumbnails", true, create)
   if cache < 0 { return -1 }
   def real = _physical(cache)
   ;; The standard forbids generating thumbnails of the thumbnails.
   if real == "" || _inside(source_file, real) { sys.sys_close_quiet(cache) return -1 }
   cache
}

fn _read(str file, ptr stop) str {
   def fd = __open_raw(file, stage.read_flags(), 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   if !_mode(fd, 32768, true) { return "" }
   def stamp = disk.source_stamp(fd)
   if stamp == "" { return "" }
   def ptr info = malloc(256)
   if !info { return "" }
   defer { free(info) }
   if !_stat(fd, info) { return "" }
   def size = load64_i(info, 40)
   if size < 45 || size > max_file { return "" }
   def ptr buf = bytes_new_raw(size + 2)
   if !buf { return "" }
   mut n = 0
   while n <= size {
      if _stopped(stop) { return "" }
      def count = __read_fd_raw(fd, ptr_add(buf, n), size + 1 - n)
      if count < 0 { return "" }
      if count == 0 { break }
      n += count
   }
   if n != size || disk.source_stamp(fd) != stamp || !_mode(fd, 32768, true) { return "" }
   init_str(buf, n)
}

fn _u32be(str data, int off) int {
   (load8(data, off) << 24) | (load8(data, off + 1) << 16) |
      (load8(data, off + 2) << 8) | load8(data, off + 3)
}

fn _bounded(str data, int edge) bool {
   if data.len < 45 || memcmp(data, "\x89PNG\r\n\x1a\n", 8) != 0 ||
      _u32be(data, 8) != 13 || memcmp(ptr_add(data, 12), "IHDR", 4) != 0 { return false }
   def w = _u32be(data, 16)
   def h = _u32be(data, 20)
   if w < 1 || h < 1 || w > edge || h > edge || load8(data, 24) != 8 || load8(data, 28) != 0 { return false }
   ;; The general decoder can inflate compressed ancillary metadata. These
   ;; fields are not needed for a thumbnail; refuse them before decoding.
   mut pos = 8
   mut chunks = 0
   while pos <= data.len - 12 {
      def n = _u32be(data, pos)
      if n < 0 || n > data.len - pos - 12 || chunks >= 1024 { return false }
      def kind = str._substr(data, pos + 4, pos + 8)
      if kind == "iCCP" || kind == "zTXt" || kind == "iTXt" { return false }
      if kind == "tEXt" && n > 16384 { return false }
      pos += n + 12
      chunks += 1
   }
   pos == data.len
}

fn _valid_metadata(dict image, str uri, dict source) bool {
   mut found = {}
   for entry in image.get("metadata", []) {
      if entry[0] != "tEXt" { continue }
      def payload = entry[1]
      mut n = 0
      while n < payload.len && load8(payload, n) != 0 { n += 1 }
      def key = str._substr(payload, 0, n)
      if key != "Thumb::URI" && key != "Thumb::MTime" && key != "Thumb::Size" { continue }
      if found.contains(key) || n >= payload.len { return false }
      found[key] = str._substr(payload, n + 1, payload.len)
   }
   found.get("Thumb::URI", "") == uri &&
      found.get("Thumb::MTime", "") == to_str(source.get("mtime")) &&
      (!found.contains("Thumb::Size") || found.get("Thumb::Size") == to_str(source.get("size")))
}

fn _lookup(int dir, str name, str uri, dict source, int edge, ptr stop) dict {
   def data = _read(_fd_path(dir) + "/" + name, stop)
   if !_bounded(data, edge) || _stopped(stop) { return {} }
   def image = png.decode(data, stop)
   if !is_dict(image) || !_valid_metadata(image, uri, source) { return {} }
   ;; Do not expose metadata from another program as source metadata.
   {"width":image.get("width"), "height":image.get("height"), "channels":4, "data":image.get("data")}
}

fn lookup(str root, int fd, dict source, int edge, ptr stop) dict {
   if !ops.supported() || (edge != 128 && edge != 256) || _stopped(stop) || !source.contains("mtime") { return {} }
   def file = _physical(fd)
   if file == "" || !_same_source(fd, file, source) { return {} }
   def uri = _uri(file)
   def name = filename(uri)
   if name == "" { return {} }
   def repo = _repo(root, file, false)
   if repo < 0 { return {} }
   defer { sys.sys_close_quiet(repo) }
   def dir = _directory(_fd_path(repo) + (edge == 128 ? "/normal" : "/large"), true, false)
   if dir < 0 { return {} }
   defer { sys.sys_close_quiet(dir) }
   def hit = _lookup(dir, name, uri, source, edge, stop)
   _same_source(fd, file, source) ? hit : {}
}

fn _scaled(dict image, int edge) dict {
   def w = int(image.get("width", 0))
   def h = int(image.get("height", 0))
   def pixels = image.get("data", "")
   if w < 1 || h < 1 || w > 32768 || h > 32768 || w > 16777216 / h ||
      image.get("channels") != 4 || !(is_str(pixels) || is_bytes(pixels)) ||
      pixels.len != w * h * 4 { return {} }
   mut dict scaled = {}
   if w <= edge && h <= edge {
      def ptr copy = bytes_new_raw(pixels.len + 1)
      if !copy { return {} }
      memcpy(copy, pixels, pixels.len)
      scaled = {"width":w, "height":h, "channels":4, "data":init_str(copy, pixels.len)}
   } else {
      def nw = w >= h ? edge : (w * edge + h / 2) / h
      def nh = h >= w ? edge : (h * edge + w / 2) / w
      def resized = image_ops.resize(image, nw < 1 ? 1 : nw, nh < 1 ? 1 : nh)
      if !is_dict(resized) { return {} }
      scaled = {"width":resized.get("width"), "height":resized.get("height"), "channels":4, "data":resized.get("data")}
   }
   ;; RGB bytes under fully transparent pixels are invisible, and may hold
   ;; hidden source content. Only retain pixels that contribute to display.
   def data = scaled.get("data")
   mut i = 0
   while i < data.len {
      if load8(data, i + 3) == 0 {
         store8(data, 0, i)
         store8(data, 0, i + 1)
         store8(data, 0, i + 2)
      }
      i += 4
   }
   scaled
}

fn _publish(int dir, str name, str uri, str file, int fd, dict source, dict image, int edge, ptr stop) {
   if _stopped(stop) { return }
   def scaled = _scaled(image, edge)
   if scaled.len == 0 || _stopped(stop) { return }
   def prior = _lookup(dir, name, uri, source, edge, stop)
   def data = scaled.get("data")
   ;; The existing stronger private cache detects changes within one second.
   ;; Do not keep a shared thumbnail with stale pixels on a same-mtime rewrite.
   if prior.get("width") == scaled.get("width") && prior.get("height") == scaled.get("height") &&
      prior.get("data", "").len == data.len && memcmp(prior.get("data"), data, data.len) == 0 { return }
   scaled["metadata"] = [["tEXt","Thumb::URI\x00" + uri],
      ["tEXt","Thumb::MTime\x00" + to_str(source.get("mtime"))],
      ["tEXt","Thumb::Size\x00" + to_str(source.get("size"))]]
   def encoded = png.encode(scaled)
   if !is_str(encoded) || encoded.len == 0 || encoded.len > max_file || _stopped(stop) { return }
   def folder = _fd_path(dir)
   def tmp = folder + "/.ny-thumb-" + to_str(pid()) + "-" + to_str(ticks())
   ;; O_EXCL|O_CREAT|O_WRONLY with O_NOFOLLOW. Never truncate another
   ;; program's file or publish a partial PNG.
   def output = __open_raw(tmp, stage.read_flags() | 193, 384)
   if output < 0 { return }
   defer { _ = file_remove(tmp) }
   mut n = 0
   if _mode(output, 32768, true) {
      while n < encoded.len && !_stopped(stop) {
         def written = __write_fd_raw(output, ptr_add(encoded, n), encoded.len - n)
         if written <= 0 { break }
         n += written
      }
   }
   sys.sys_close_quiet(output)
   if n == encoded.len && !_stopped(stop) && _same_source(fd, file, source) {
      _ = file_rename(tmp, folder + "/" + name)
   }
}

fn publish(str root, int fd, dict source, dict item, ptr stop) {
   if !ops.supported() || _stopped(stop) || !source.contains("mtime") { return }
   if item.get("kind") != "Image" && item.get("kind") != "Model" { return }
   def file = _physical(fd)
   if file == "" || !_same_source(fd, file, source) { return }
   def uri = _uri(file)
   def name = filename(uri)
   if name == "" { return }
   def repo = _repo(root, file, true)
   if repo < 0 { return }
   defer { sys.sys_close_quiet(repo) }
   def image = item.get("image", {})
   for edge in [128, 256] {
      if _stopped(stop) { return }
      def dir = _directory(_fd_path(repo) + (edge == 128 ? "/normal" : "/large"), true, true)
      if dir < 0 { continue }
      _publish(dir, name, uri, file, fd, source, image, edge, stop)
      sys.sys_close_quiet(dir)
   }
}
