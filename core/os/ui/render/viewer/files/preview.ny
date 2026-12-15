;; Bounded Quick Look reads and image decoding. The render thread owns textures.
module core.os.ui.render.viewer.files.preview(create, request, poll, cancel, close)
use core
use core.math (min)
use core.mem (memcmp)
use core.os (thread_spawn, thread_join)
use core.os.sys as sys
use core.os.atomic as atom
use core.os.path as path
use core.str as str
use core.os.ui.render.viewer.files.hexview as hexview
use core.os.ui.render.viewer.files.properties as props
use core.os.ui.render.viewer.files.specimen as specimen
use core.os.ui.render.viewer.files.audio as audio
use core.os.ui.render.viewer.files.geometry as geometry
use core.os.ui.render.viewer.files.turntable as orbit
use core.math.parse.data.archive as archive
use core.math.parse.img.png as png
use core.math.parse.img.jpeg as jpeg
use core.math.parse.img.svg as svg
use core.math.parse.syntax as syntax

fn create() dict { {"active":false, "thread":0, "queued":"", "file":"", "result":{}} }

fn _prefix(str data, int count) str {
   ;; Offsets are bytes. Character slicing can cross a page boundary in binary data.
   if count >= data.len { return data }
   def ptr copy = bytes_new_raw(count + 1)
   if !copy { return "" }
   memcpy(copy, data, count)
   init_str(copy, count)
}

fn _tone(int kind) str {
   match kind {
      syntax.TOK_KEYWORD, syntax.TOK_DIRECTIVE, syntax.TOK_PREPROC, syntax.TOK_FUNCTION -> "accent"
      syntax.TOK_TYPE, syntax.TOK_STRUCT, syntax.TOK_TAG, syntax.TOK_NUMBER, syntax.TOK_CONSTANT -> "warn"
      syntax.TOK_STRING, syntax.TOK_VALUE -> "ok"
      syntax.TOK_COMMENT -> "text_dim"
      _ -> "text"
   }
}

fn _highlight(list lines, str file, ptr stop) list {
   if syntax.detect_language(file) == "text" { return [] }
   ;; Tokenize the bounded sample once so block comments and strings carry
   ;; across lines. Token offsets and slices both use UTF-8 bytes.
   def tokens = syntax.tokenize_auto(str.join(lines, "\n"), file, [])
   mut rows = []
   mut index = 0
   mut base = 0
   for line in lines {
      if atom.atomic_load(stop) != 0 { return [] }
      mut runs = []
      def end = base + line.len
      mut pos = base
      while pos < end && index < tokens.len {
         def token = tokens[index]
         def lo = int(token[1])
         def hi = lo + int(token[2])
         if hi <= pos { index += 1 continue }
         if lo >= end { break }
         if pos < lo {
            runs = runs.append([str._substr(line, pos - base, lo - base), "text"])
            pos = lo
         }
         def next = min(end, hi)
         runs = runs.append([str._substr(line, pos - base, next - base), _tone(token[0])])
         pos = next
         if hi <= end { index += 1 }
      }
      if pos < end { runs = runs.append([str._substr(line, pos - base, line.len), "text"]) }
      rows = rows.append(runs)
      base = end + 1
   }
   rows
}

fn _text(str data, str file, ptr stop) dict {
   def n = min(data.len, 16384)
   mut end = n
   while end > 0 && end < data.len && (load8(data, end) & 192) == 128 { end -= 1 }
   def sample = _prefix(data, end)
   mut binary = !str.utf8_valid(sample)
   mut i = 0
   while !binary && i < n {
      def c = load8(data, i)
      if c < 32 && c != 9 && c != 10 && c != 13 { binary = true }
      i += 1
   }
   if binary { return {"kind":"Hex", "lines":hexview.hex_lines(data), "limited":data.len > 4096} }
   def text = str.str_replace(str.str_replace(sample, "\r", ""), "\t", "   ")
   def parts = str.split(text, "\n")
   mut lines = []
   for line in parts {
      if lines.len >= 512 { break }
      lines = lines.append(line)
   }
   {"kind":"Text", "lines":lines, "runs":_highlight(lines, file, stop), "limited":data.len > end || parts.len > lines.len}
}

fn _archive(str data, str ext, ptr stop) dict {
   def info = ext == ".tar" ? archive.tar_entries(data, stop) : archive.zip_entries(data, stop)
   if !info.contains("entries") { return {} }
   def entries = info.get("entries")
   mut lines = []
   if entries.len == 0 { lines = lines.append("Empty archive") }
   else { lines = lines.append("     Bytes   Name") }
   for row in entries {
      def label = row[2] ? "Folder" : to_str(row[1])
      lines = lines.append(str.pad_start(label, 10) + "   " + row[0])
   }
   if info.get("limited") { lines = lines.append("Showing the first 512 entries.") }
   {"kind":"Archive", "lines":lines, "limited":info.get("limited")}
}

fn _cached(dict job, str file, str data) dict {
   ;; Compare the bounded input bytes, including embedded NULs. Replacing a
   ;; file in place, even within one timestamp tick, cannot serve old pixels.
   for entry in job.get("cache", []) {
      if entry.get("file") != file { continue }
      def source = entry.get("source")
      if source.len == data.len && memcmp(source, data, data.len) == 0 {
         job["hit"] = true
         return clone(entry.get("item"))
      }
   }
   {}
}

fn _remember(dict job, str file, str data, dict item) {
   def cost = data.len + item.get("points", "").len + int(item.get("width", 0)) * int(item.get("height", 0)) * 4
   if cost > 16777216 { return }
   mut kept = [{"file":file, "source":data, "item":clone(item), "cost":cost}]
   mut total = cost
   for entry in job.get("cache", []) {
      if entry.get("file") == file || kept.len >= 4 { continue }
      if total + entry.get("cost") > 16777216 { continue }
      kept = kept.append(entry)
      total += entry.get("cost")
   }
   job["cache"] = kept
}

fn _load(str file, bool raw, int offset, ptr stop, dict job) dict {
   def ext = str.lower(path.extname(file))
   def graphic = ext == ".svg" || ext == ".png" || ext == ".jpg" || ext == ".jpeg"
   def binary = raw || ext == ".bin" || ext == ".exe" || ext == ".so" || ext == ".o"
   def model = ext == ".glb" || ext == ".gltf" || ext == ".obj" || ext == ".stl"
   def sound = ext == ".wav" || ext == ".flac" || ext == ".ogg" || ext == ".mp3" || ext == ".aif" ||
      ext == ".aiff" || ext == ".opus" || ext == ".au"
   def font = ext == ".ttf" || ext == ".otf"
   def packed = ext == ".zip" || ext == ".tar"
   def int limit = binary || sound ? 4096 : (graphic || packed || font || model ? 8388608 : 16384)
   mut flags = 0
   #linux { flags = 0xA0800 } #endif
   def int fd = __open_raw(file, flags, 0)
   if fd < 0 { return {"error":"Cannot read this file."} }
   defer { sys.sys_close_quiet(fd) }
   if !hexview.seek_bytes(fd, offset) { return {"error":"Cannot seek to this offset."} }
   def ptr buf = bytes_new_raw(limit + 2)
   if !buf { return {"error":"Cannot allocate preview."} }
   mut int n = 0
   while n <= limit {
      if atom.atomic_load(stop) != 0 { return {} }
      def int amount = __read_fd_raw(fd, ptr_add(buf, n), limit + 1 - n)
      if amount < 0 { return {"error":"Cannot read this file."} }
      if amount == 0 { break }
      n += amount
   }
   if n == 0 { return {"error":"Empty file"} }
   def str bytes = init_str(buf, n)
   ;; Do not pin an 8 MiB read buffer in the cache for every tiny icon.
   def str data = (graphic || packed || font || model) && !raw && n < limit / 2 ? str._substr(bytes, 0, n) : bytes
   if !raw && !sound && ext != ".gltf" && offset == 0 {
      def cached = _cached(job, file, data)
      if cached.len > 0 { return cached }
      job["source"] = data
   }
   def head = _prefix(data, 4096)
   if packed && !binary && n <= limit {
      def item = _archive(data, ext, stop)
      if item.len > 0 {
         item["bytes"] = head
         return item
      }
   }
   if font && !binary && n <= limit {
      def item = specimen.render(data, stop)
      if item.len > 0 {
         item["bytes"] = head
         return item
      }
   }
   if sound && !binary {
      ;; Reopen the pinned descriptor so the waveform and the raw bytes
      ;; always refer to the same file. A short header is not a cache key.
      mut pinned = file
      #linux { pinned = "/proc/self/fd/" + to_str(fd) } #endif
      def item = audio.decode(pinned, stop)
      if item.len > 0 { item["bytes"] = head return item }
   }
   if model && !binary && n <= limit {
      def item = geometry.decode(data, file, stop)
      if item.len > 0 {
         def image = orbit.render(item.get("points"), 0.55, 0.22, 1.0, stop)
         if image.len > 0 {
            item["image"] = image
            item["width"] = orbit.edge
            item["height"] = orbit.edge
            item["bytes"] = head
            return item
         }
      }
   }
   if binary || packed || font || sound || model {
      return {"kind":"Hex", "offset":offset, "bytes":head, "lines":hexview.hex_lines(head, 16, offset), "limited":n > 4096}
   }
   if !graphic {
      def item = _text(data, file, stop)
      item["bytes"] = head
      return item
   }
   if n > limit { return {"error":"Image exceeds the 8 MiB preview limit."} }
   if atom.atomic_load(stop) != 0 { return {} }
   mut any pixels = 0
   if ext == ".svg" { pixels = svg.decode(data, file, 1024, stop) }
   elif n >= 2 && load8(data, 0) == 255 && load8(data, 1) == 216 {
      pixels = jpeg.decode_bounded(data, 16777216, stop)
   } else {
      ;; The PNG decoder applies the same 16-megapixel cap in its header scan.
      pixels = png.decode(data, stop)
   }
   if !is_dict(pixels) { return {"error":"Cannot decode image within the 16-megapixel limit."} }
   {"kind":"Image", "bytes":head, "image":pixels, "width":pixels.get("width"), "height":pixels.get("height")}
}

fn _worker(dict job) {
   if job.get("properties") {
      job["result"] = props.inspect(job.get("file"), job.get("checksum"), job.get("stop"))
   } else {
      job["result"] = _load(job.get("file"), job.get("raw"), job.get("offset"), job.get("stop"), job)
      if job.contains("source") && job.get("result").contains("kind") && atom.atomic_load(job.get("stop")) == 0 {
         _remember(job, job.get("file"), job.get("source"), job.get("result"))
      }
   }
   atom.atomic_store(job.get("done"), 1)
}

fn cancel(dict s) {
   if s.get("thread") { atom.atomic_store(s.get("job").get("stop"), 1) }
   s["active"] = false
   s["queued"] = ""
   s["result"] = {}
}

fn _release(dict job) {
   atom.atomic_free(job.get("done"))
   atom.atomic_free(job.get("stop"))
}

fn _launch(dict s) {
   def job = {"file":s.get("queued"), "raw":s.get("raw"), "offset":s.get("offset"), "done":atom.atomic_i64(),
      "cache":s.get("cache", []), "stop":atom.atomic_i64(), "properties":s.get("properties"), "checksum":s.get("checksum"), "result":{}}
   s["queued"] = ""
   if !job.get("done") || !job.get("stop") {
      _release(job)
      s["result"] = {"error":"Cannot allocate preview."}
      return
   }
   def handle = thread_spawn(_worker, job)
   if int(handle) <= 0 {
      _release(job)
      s["result"] = {"error":"Cannot start preview."}
      return
   }
   s["job"] = job
   s["thread"] = handle
}

fn request(dict s, str file, bool raw=false, int offset=0, bool properties=false, bool checksum=false) {
   if s.get("thread") { atom.atomic_store(s.get("job").get("stop"), 1) }
   s["properties"] = properties
   s["checksum"] = checksum
   s["raw"] = raw
   s["offset"] = offset
   s["active"] = true
   s["file"] = file
   s["result"] = {}
   s["queued"] = file
   if !s.get("thread") { _launch(s) }
}

fn close(dict s) {
   cancel(s)
   s["cache"] = []
   if s.get("thread") {
      _ = thread_join(s.get("thread"))
      _release(s.get("job"))
      s["thread"] = 0
      s["job"] = {}
   }
}

fn poll(dict s) dict {
   if s.get("thread") {
      def job = s.get("job")
      if atom.atomic_load(job.get("done")) == 0 { return {} }
      _ = thread_join(s.get("thread"))
      _release(job)
      s["thread"] = 0
      s["job"] = {}
      if s.get("queued") != "" { _launch(s) }
      elif s.get("active") {
         s["cache"] = job.get("cache")
         s["hit"] = job.get("hit", false)
         s["result"] = job.get("result")
      }
   }
   s.get("result")
}
