;; Bounded Quick Look reads and image decoding. The render thread owns textures.
module core.os.render.viewer.apps.files.preview(create, request, poll, cancel, close, classify)
use core
use core.math (min)
use core.mem (memcmp)
use core.os (thread_spawn, thread_join)
use core.os.sys as sys
use core.os.atomic as atom
use core.os.path as path
use core.str as str
use core.os.render.viewer.graphics.gpu.shader as shader
use core.os.render.viewer.graphics.assets.catalog as assets
use core.os.render.viewer.apps.files.preview.hexview as hexview
use core.os.render.viewer.apps.files.ui.properties as props
use core.os.render.viewer.apps.files.ops as ops
use core.os.render.viewer.apps.files.ops.staging as stage
use core.os.fs as fs
use core.os.render.viewer.apps.files.preview.specimen as specimen
use core.os.render.viewer.apps.files.preview.audio as audio
use core.os.render.viewer.apps.files.preview.geometry as geometry
use core.os.render.viewer.apps.files.preview.turntable as orbit
use core.os.render.viewer.apps.files.preview.cache as disk
use core.os.render.viewer.apps.files.preview.thumbnail as thumbnail
use core.os.render.viewer.apps.files.preview.texture as texture_preview
use core.os.render.viewer.apps.files.preview.animation as animation
use core.os.render.viewer.apps.files.preview.rgbe as rgbe
use core.math.parse.data.archive as archive
use core.math.parse.img.png as png
use core.math.parse.img.jpeg as jpeg
use core.math.parse.img.svg as svg
use core.math.parse.img.bmp as bmp
use core.math.parse.img.tga as tga
use core.math.parse.img.webp as webp
use core.math.parse.img.gif as gif
use core.math.parse.img.exr as exr
use core.math.parse.syntax as syntax

fn create(str cache_root="", bool thumbnail_only=false) dict {
   {"active":false, "thread":0, "queued":"", "file":"", "result":{}, "cache_root":cache_root,
      "thumbnail_only":thumbnail_only}
}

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
   def name=shader.stage_for_path(file)!="" ? "shader.c" : file
   if syntax.detect_language(name) == "text" { return [] }
   ;; Tokenize the bounded sample once so block comments and strings carry
   ;; across lines. Token offsets and slices both use UTF-8 bytes.
   def tokens = syntax.tokenize_auto(str.join(lines, "\n"), name, [])
   mut rows = []
   mut index = 0
   mut base = 0
   for line in lines {
      if atom.atomic_load(stop) != 0 { return [] }
      mut runs = []
      def end = base + line.len
      mut pos = base
      mut start = base
      mut str tone = "text"
      ;; Some tokenizers emit individual bytes for unstyled text. Never
      ;; submit half a UTF-8 scalar as a separate render run. Merge adjacent
      ;; equal tones, including ordinary gaps, before allocating strings.
      while pos < end {
         mut int next = end
         mut str next_tone = "text"
         if index < tokens.len {
            def list token = tokens[index]
            def lo = int(token[1])
            def hi = lo + int(token[2])
            if hi <= pos { index += 1 continue }
            if lo > pos { next = min(end, lo) }
            else {
               next = min(end, hi)
               next_tone = _tone(int(token[0]))
            }
         }
         while next < end && (load8(line, next - base) & 192) == 128 { next += 1 }
         if next_tone != tone {
            if start < pos { runs = runs.append([str._substr(line, start - base, pos - base), tone]) }
            start = pos
            tone = next_tone
         }
         pos = next
      }
      if start < end { runs = runs.append([str._substr(line, start - base, end - base), tone]) }
      rows = rows.append(runs)
      base = end + 1
   }
   rows
}

fn _text_end(str data) int {
   mut end = min(data.len, 16384)
   while end > 0 && end < data.len && (load8(data, end) & 192) == 128 { end -= 1 }
   end
}

fn _displayable(str sample) bool {
   if !str.utf8_valid(sample) { return false }
   mut i = 0
   while i < sample.len {
      def c = load8(sample, i)
      if c < 32 && c != 9 && c != 10 && c != 13 { return false }
      i += 1
   }
   true
}

fn _text(str data, str file, ptr stop) dict {
   def end = _text_end(data)
   def sample = _prefix(data, end)
   if !_displayable(sample) { return _hex(data, 0) }
   def text = str.str_replace(str.str_replace(sample, "\r", ""), "\t", "   ")
   def parts = str.split(text, "\n")
   mut lines = []
   for line in parts {
      if lines.len >= 512 { break }
      lines = lines.append(line)
   }
   {"kind":"Text", "lines":lines, "runs":_highlight(lines, file, stop), "limited":data.len > end || parts.len > lines.len}
}

fn _archive_listing(dict info) dict {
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

fn _cached(dict job, str file, bool raw, int offset, str stamp, str data, str dependencies) dict {
   ;; Compare the bounded input bytes, including embedded NULs. Replacing a
   ;; file in place, even within one timestamp tick, cannot serve old pixels.
   for entry in job.get("cache", []) {
      if entry.get("file") != file || entry.get("raw") != raw ||
      entry.get("offset") != offset || entry.get("stamp") != stamp || entry.get("dependencies") != dependencies { continue }
      def source = entry.get("source")
      if source.len == data.len && memcmp(source, data, data.len) == 0 {
         job["hit"] = true
         return clone(entry.get("item"))
      }
   }
   {}
}

fn _remember(dict job, str file, bool raw, int offset, str stamp, str data, str dependencies, dict item) {
   def cost = data.len + item.get("points", "").len + int(item.get("width", 0)) * int(item.get("height", 0)) * 4
   if cost > 16777216 { return }
   mut kept = [{"file":file, "raw":raw, "offset":offset, "dependencies":dependencies,
         "stamp":stamp, "source":data, "item":clone(item), "cost":cost}]
   mut total = cost
   for entry in job.get("cache", []) {
      if kept.len >= 4 || (entry.get("file") == file &&
         entry.get("raw") == raw && entry.get("offset") == offset) { continue }
      if total + entry.get("cost") > 16777216 { continue }
      kept = kept.append(entry)
      total += entry.get("cost")
   }
   job["cache"] = kept
}

;; Content signatures win over filename suffixes. A suffix only suggests a
;; decoder for formats without reliable magic (or a damaged known file).
;; Classification examines at most 16 KiB, even when called independently.
fn _magic(str data, int off, str magic) bool {
   off >= 0 && off + magic.len <= data.len && memcmp(ptr_add(data, off), magic, magic.len) == 0
}

fn _type(str kind, str ext, str format) dict { {"kind":kind, "ext":ext, "format":format} }

fn _texture_container(str ext) bool {
   ext == ".dds" || ext == ".ktx" || ext == ".ktx2" || ext == ".basis"
}

fn _svg_root(str data) bool {
   ;; Match the document root, not an arbitrary nested SVG fragment. The
   ;; rasterizer itself looks for the marker within its first 768 bytes.
   def end = min(data.len, 768)
   mut pos = _magic(data, 0, "\xef\xbb\xbf") ? 3 : 0
   while pos < end {
      def c = load8(data, pos)
      if c == 9 || c == 10 || c == 13 || c == 32 { pos += 1 continue }
      if _magic(data, pos, "<!--") {
         pos += 4
         while pos < end && !_magic(data, pos, "-->") { pos += 1 }
         pos += 3
         continue
      }
      if _magic(data, pos, "<?") {
         pos += 2
         while pos < end && !_magic(data, pos, "?>") { pos += 1 }
         pos += 2
         continue
      }
      if _magic(data, pos, "<!DOCTYPE") {
         pos += 9
         while pos < end && load8(data, pos) != 62 { pos += 1 }
         pos += 1
         continue
      }
      if c != 60 || pos + 4 >= data.len { return false }
      def tail = load8(data, pos + 4)
      return (load8(data, pos + 1) | 32) == 115 &&
      (load8(data, pos + 2) | 32) == 118 && (load8(data, pos + 3) | 32) == 103 &&
      (tail == 9 || tail == 10 || tail == 13 || tail == 32 || tail == 47 || tail == 62)
   }
   false
}

fn classify(str file, str bytes, bool raw=false) dict {
   if raw { return _type("Hex", "", "Raw bytes") }
   ;; A single extra byte lets the UTF-8 sample end on a character boundary.
   def data = _prefix(bytes, 16385)
   def ext = str.lower(path.extname(file))
   if data.len == 0 { return _type("Text", ext, "Empty file") }
   if data.len >= 8 && load8(data, 0) == 137 && _magic(data, 1, "PNG\r\n\x1a\n") { return _type("Image", ".png", "PNG image") }
   if data.len >= 3 && load8(data, 0) == 255 && load8(data, 1) == 216 && load8(data, 2) == 255 { return _type("Image", ".jpg", "JPEG image") }
   if _magic(data, 0, "RIFF") && _magic(data, 8, "WEBP") { return _type("Image", ".webp", "WebP image") }
   if data.len >= 54 && _magic(data, 0, "BM") && load32(data, 14) >= 40 && load32(data, 14) <= 124 { return _type("Image", ".bmp", "BMP image") }
   if _magic(data, 0, "GIF87a") || _magic(data, 0, "GIF89a") { return _type("Image", ".gif", "GIF image") }
   if data.len >= 4 && load32(data, 0) == 0x01312f76 { return _type("Image", ".exr", "OpenEXR image") }
   if _magic(data, 0, "#?RADIANCE") || _magic(data, 0, "#?RGBE") { return _type("Image", ".hdr", "Radiance HDR image") }
   if _magic(data, 0, "DDS ") { return _type("Hex", ".dds", "DDS texture") }
   if _magic(data, 0, "\xabKTX 11\xbb\r\n\x1a\n") { return _type("Hex", ".ktx", "KTX texture") }
   if _magic(data, 0, "\xabKTX 20\xbb\r\n\x1a\n") { return _type("Hex", ".ktx2", "KTX2 texture") }
   if _magic(data, 0, "glTF") { return _type("Model", ".glb", "GLB model") }
   if (_magic(data, 0, "RIFF") || _magic(data, 0, "RIFX") || _magic(data, 0, "RF64")) && _magic(data, 8, "WAVE") { return _type("Audio", ".wav", "WAVE audio") }
   if _magic(data, 0, "FORM") && (_magic(data, 8, "AIFF") || _magic(data, 8, "AIFC")) { return _type("Audio", ".aiff", "AIFF audio") }
   if _magic(data, 0, "fLaC") { return _type("Audio", ".flac", "FLAC audio") }
   if _magic(data, 0, "OggS") { return _type("Audio", ".ogg", "Ogg audio candidate") }
   if _magic(data, 0, "ID3") { return _type("Audio", ".mp3", "MPEG audio candidate") }
   if _magic(data, 0, ".snd") { return _type("Audio", ".au", "AU audio") }
   if _magic(data, 0, "PK\x03\x04") || _magic(data, 0, "PK\x05\x06") { return _type("Archive", ".zip", "ZIP archive") }
   if _magic(data, 257, "ustar") { return _type("Archive", ".tar", "TAR archive") }
   if _magic(data, 0, "OTTO") || (data.len >= 4 && load32(data, 0) == 256) { return _type("Font", ".ttf", "SFNT font") }
   if _magic(data, 0, "%PDF-") { return _type("Hex", "", "PDF document") }
   if data.len >= 4 && load8(data, 0) == 127 && _magic(data, 1, "ELF") { return _type("Hex", "", "ELF binary") }
   if _magic(data, 0, "MZ") && data.len >= 64 { return _type("Hex", "", "DOS/Windows binary candidate") }
   if data.len >= 2 && load8(data, 0) == 31 && load8(data, 1) == 139 { return _type("Hex", "", "Gzip data") }
   if _magic(data, 4, "ftyp") { return _type("Hex", "", "ISO media container") }
   ;; SVG is textual; a root marker can identify it even without an extension.
   if _svg_root(data) { return _type("Image", ".svg", "SVG image") }
   if _texture_container(ext) { return _type("Hex", ext, "Texture candidate (" + ext + ")") }
   def candidate=assets.preview_kind(ext)
   if candidate!="" { return _type(candidate,ext,candidate+" candidate ("+ext+")") }
   if ext == ".bin" || ext == ".exe" || ext == ".so" || ext == ".o" || ext == ".dll" || ext == ".a" || ext == ".nyr" {
      return _type("Hex", ext, "Binary file (" + ext + ")")
   }
   if _displayable(_prefix(data, _text_end(data))) { return _type("Text", ext, "UTF-8 text") }
   _type("Hex", ext, "Unknown binary data")
}

fn _hex(str data, int offset) dict {
   def head = _prefix(data, 4096)
   {"kind":"Hex", "offset":offset, "bytes":head, "lines":hexview.hex_lines(head, 16, offset), "limited":data.len > 4096}
}

fn _fallback(str data, int offset, str reason) dict {
   def item = _hex(data, offset)
   item["reason"] = reason
   item
}

fn _read_more(int fd, ptr buf, int from, int limit, ptr stop) int {
   mut n = from
   while n <= limit {
      if atom.atomic_load(stop) != 0 { return -1 }
      def amount = __read_fd_raw(fd, ptr_add(buf, n), min(limit + 1 - n, 262144))
      if amount < 0 { return -1 }
      if amount == 0 { break }
      n += amount
   }
   n
}

fn _large_zip(int fd, int size, ptr stop) dict {
   ;; Most directories fit in the first tail read. Retry only within the
   ;; ordinary preview budget and never read compressed member data to decode it.
   for length in [262144, 8388608] {
      def base = size - length
      if !hexview.seek_bytes(fd, base) { return {} }
      def ptr buffer = bytes_new_raw(length + 1)
      if !buffer { return {} }
      def n = _read_more(fd, buffer, 0, length - 1, stop)
      def bytes = init_str(buffer, n == length ? n : 0)
      if n != length { return {} }
      def listing = archive.zip_tail_entries(bytes, base, stop)
      if listing.contains("entries") { return _archive_listing(listing) }
   }
   {}
}

fn _load(str file, bool raw, int offset, ptr stop, dict job) dict {
   if offset < 0 || (!raw && offset != 0) { return {"error":"Invalid preview byte offset."} }
   def watched = {}
   job["watched"] = watched
   ;; Do not open a FIFO, device, symlink or directory as a byte stream.
   if ops.supported() {
      watched[file] = ""
      def info = props.inspect(file, false, stop)
      if info.contains("error") { return info }
      if !info.get("regular", false) { return info }
   } elif fs.is_dir(file) { return {"error":"Cannot read a directory as a file."} }
   mut flags = 0
   #linux { flags = stage.read_flags() } #endif
   def int fd = __open_raw(file, flags, 0)
   if fd < 0 { return {"error":"Cannot read this file."} }
   defer { sys.sys_close_quiet(fd) }
   def source = disk.source_info(fd)
   def stamp = source.get("stamp", "")
   if stamp != "" { watched[file] = stamp }
   if ops.supported() && stamp == "" { return {"error":"Preview requires a regular file."} }
   if !hexview.seek_bytes(fd, offset) { return {"error":"Cannot seek to this offset."} }
   ;; First read only a bounded sample. Full-file decoders can then extend
   ;; the same pinned stream to their input budget, never past it. EXR and
   ;; RGBE get 16 MiB for common 4K HDR assets; other codecs keep 8 MiB.
   def initial = raw ? 4096 : 16384
   def ptr small = bytes_new_raw(initial + 2)
   if !small { return {"error":"Cannot allocate preview."} }
   mut n = _read_more(fd, small, 0, initial, stop)
   if n < 0 { return atom.atomic_load(stop) != 0 ? {} : {"error":"Cannot read this file."} }
   mut data = init_str(small, n)
   def info = classify(file, data, raw)
   def kind = info.get("kind")
   def ext = info.get("ext")
   def gltf = kind == "Model" && (ext == ".gltf" || ext == ".glb")
   ;; A row needs only display pixels. Use a standard thumbnail before
   ;; extending the source read to its full decoder budget. glTF siblings
   ;; must first be resolved, since source mtime cannot validate those.
   if job.get("thumbnail_only", false) && !raw && !gltf && (kind == "Image" || kind == "Model") {
      def cached = _shared_thumbnail(job, fd, source, info, stop)
      if cached.len > 0 { return cached }
   }
   def full = kind == "Image" || kind == "Archive" || kind == "Font" || kind == "Model"
   def limit = full ? (ext == ".exr" ? texture_preview.exr_input_limit : ext == ".hdr" ? rgbe.input_limit : 8388608) : initial
   def int source_size = int(source.get("size", -1))
   if !raw && kind == "Archive" && ext == ".zip" && stamp != "" && source_size > limit {
      def item = _large_zip(fd, source_size, stop)
      if atom.atomic_load(stop) != 0 { return {} }
      if disk.source_stamp(fd) != stamp { return {"error":"File changed while reading preview."} }
      if item.len > 0 {
         item["bytes"] = _prefix(data, 4096)
         item["format"] = "ZIP archive"
         item["size"] = source_size
         return item
      }
      def fallback = _fallback(data, 0, "ZIP directory exceeds the preview budget or is unsupported. Showing bytes.")
      fallback["format"] = "ZIP archive"
      fallback["size"] = source_size
      return fallback
   }
   if full && n > initial {
      def ptr large = bytes_new_raw(limit + 2)
      if !large { return {"error":"Cannot allocate preview."} }
      memcpy(large, data, n)
      n = _read_more(fd, large, n, limit, stop)
      if n < 0 { return atom.atomic_load(stop) != 0 ? {} : {"error":"Cannot read this file."} }
      def str bytes = init_str(large, n)
      data = n < limit / 2 ? str._substr(bytes, 0, n) : bytes
   }
   def head = _prefix(data, 4096)
   if stamp != "" && disk.source_stamp(fd) != stamp { return {"error":"File changed while reading preview."} }
   ;; Resolve glTF sibling buffers once and use the exact same snapshots for
   ;; identity and decoding. Audio reads beyond the sample and bypasses reuse.
   def model_file = str.lower(path.extname(file)) == ext ? file : file + ext
   def prepared = gltf && data.len <= limit ? geometry.prepare(data, model_file, stop, watched) : {}
   ;; Older preview builds cached unknown texture formats as binary/text.
   ;; Give revised texture and SVG classification their own cache identity.
   def revised = ext == ".exr" || ext == ".hdr" || ext == ".svg" || _texture_container(ext)
   def dependencies = revised ? "texture-preview-v2:" + ext : prepared.get("_ny_preview_dependencies", "")
   ;; Still-image cache entries cannot preserve animation timing or frames.
   ;; Do not retain decoded animations in either cache after the panel closes.
   def animated = !job.get("thumbnail_only", false) && kind == "Image" && animation.candidate(ext,data,stop)
   def eligible = !animated && kind != "Audio" && (!gltf || prepared.get("_ny_preview_deps_valid", false))
   ;; The standard identity tracks one source file, not sibling buffers.
   ;; Keep external-buffer models in the stronger private cache only.
   def share = !raw && (kind == "Image" || kind == "Model") &&
   (!gltf || (eligible && prepared.get("_ny_preview_dependencies", "") == ""))
   if atom.atomic_load(stop) != 0 { return {} }
   if stamp != "" && gltf && disk.source_stamp(fd) != stamp { return {"error":"File changed while reading preview."} }
   if job.get("thumbnail_only", false) && gltf && share {
      def cached = _shared_thumbnail(job, fd, source, info, stop)
      if cached.len > 0 { return cached }
   }
   mut key = ""
   if eligible {
      def cached = _cached(job, file, raw, offset, stamp, data, dependencies)
      if cached.len > 0 { return cached }
      key = disk.identity(file, raw, offset, stamp, data, dependencies)
      if key != "" {
         def saved = disk.lookup(job.get("cache_root"), key, head, stop)
         if saved.len > 0 {
            if disk.source_stamp(fd) != stamp { return {"error":"File changed while reading preview."} }
            job["hit"] = true
            job["disk_hit"] = true
            _remember(job, file, raw, offset, stamp, data, dependencies, saved)
            if share { thumbnail.publish(job.get("cache_root"), fd, source, saved, stop) }
            return saved
         }
      }
   }
   if atom.atomic_load(stop) != 0 { return {} }
   def item = _decode(file, model_file, info, offset, fd, data, head, limit, prepared, stop, animated)
   if atom.atomic_load(stop) != 0 { return {} }
   if stamp != "" && disk.source_stamp(fd) != stamp { return {"error":"File changed while reading preview."} }
   if item.contains("kind") {
      def format = info.get("format", "")
      if item.get("kind") != "Hex" && ext.len > 1 && str.find(format, " candidate (") >= 0 {
         item["format"] = str.upper(str._substr(ext, 1, ext.len)) + " " + str.lower(kind)
      } else { item["format"] = format }
      def size = source.get("size", n <= limit ? offset + n : -1)
      if size >= 0 { item["size"] = size }
      if item.get("kind") == "Hex" && size >= 0 { item["limited"] = size - offset > 4096 }
      ;; Do not cache a specialized decoder's potentially transient failure.
      if eligible && (item.get("kind") != "Hex" || kind == "Hex" || kind == "Text") {
         _remember(job, file, raw, offset, stamp, data, dependencies, item)
         if key != "" { disk.remember(job.get("cache_root"), key, item, stop) }
         if share { thumbnail.publish(job.get("cache_root"), fd, source, item, stop) }
      } elif animated && ext!=".png" && item.get("kind")=="Image" && share {
         ;; A standard thumbnail remains a still image, even for animation.
         ;; APNG can have a separate default image: let the still-only row
         ;; worker publish that PNG, not our first animation frame.
         thumbnail.publish(job.get("cache_root"), fd, source, item, stop)
      }
   }
   item
}

fn _shared_thumbnail(dict job, int fd, dict source, dict info, ptr stop) dict {
   mut image = thumbnail.lookup(job.get("cache_root"), fd, source, 128, stop)
   if image.len == 0 { image = thumbnail.lookup(job.get("cache_root"), fd, source, 256, stop) }
   if image.len == 0 || atom.atomic_load(stop) != 0 { return {} }
   job["hit"] = true
   job["disk_hit"] = true
   job["thumbnail_hit"] = true
   {"kind":info.get("kind"), "image":image, "width":image.get("width"),
      "height":image.get("height"), "format":info.get("format"), "size":source.get("size")}
}

;; The general GIF decoder retains every composed frame. Feed only the
;; first complete frame to it, keeping animation preview memory bounded.
fn _gif_blocks(str data, int start, ptr stop) int {
   mut pos = start
   while pos < data.len {
      if atom.atomic_load(stop) != 0 { return -1 }
      def n = load8(data, pos)
      pos += 1
      if n == 0 { return pos }
      if n > data.len - pos { return -1 }
      pos += n
   }
   -1
}

fn _gif_first(str data, ptr stop) str {
   if data.len < 13 || !(_magic(data, 0, "GIF87a") || _magic(data, 0, "GIF89a")) { return "" }
   def flags = load8(data, 10)
   mut pos = 13 + ((flags & 128) != 0 ? 3 * (1 << ((flags & 7) + 1)) : 0)
   while pos < data.len {
      if atom.atomic_load(stop) != 0 { return "" }
      def tag = load8(data, pos)
      pos += 1
      if tag == 33 {
         if pos >= data.len { return "" }
         pos = _gif_blocks(data, pos + 1, stop)
         if pos < 0 { return "" }
      } elif tag == 44 {
         if pos + 9 > data.len { return "" }
         def local = load8(data, pos + 8)
         pos += 9 + ((local & 128) != 0 ? 3 * (1 << ((local & 7) + 1)) : 0)
         if pos >= data.len { return "" }
         pos = _gif_blocks(data, pos + 1, stop)
         if pos < 0 { return "" }
         return _prefix(data, pos) + ";"
      } else { return "" }
   }
   ""
}

;; The optional libwebp path allocates a canvas before returning dimensions.
;; Check the leading RIFF image header before either native or library decode.
fn _webp_bounded(str data) bool {
   if data.len < 25 || !_magic(data, 0, "RIFF") || !_magic(data, 8, "WEBP") { return false }
   mut w = 0
   mut h = 0
   if _magic(data, 12, "VP8X") && data.len >= 30 && load32(data, 16) == 10 {
      w = 1 + load8(data, 24) + (load8(data, 25) << 8) + (load8(data, 26) << 16)
      h = 1 + load8(data, 27) + (load8(data, 28) << 8) + (load8(data, 29) << 16)
   } elif _magic(data, 12, "VP8L") && load8(data, 20) == 47 {
      def packed = load32(data, 21)
      w = 1 + (packed & 16383)
      h = 1 + ((packed >> 14) & 16383)
   } elif _magic(data, 12, "VP8 ") && data.len >= 30 && load8(data, 23) == 157 &&
   load8(data, 24) == 1 && load8(data, 25) == 42 {
      w = load16(data, 26) & 16383
      h = load16(data, 28) & 16383
   }
   w > 0 && h > 0 && w <= 16384 && h <= 16384 && w <= 16777216 / h
}

fn _decode(str file, str model_file, dict info, int offset, int fd, str data, str head, int limit, dict prepared, ptr stop, bool animated=false) dict {
   def kind = info.get("kind")
   def ext = info.get("ext")
   def n = data.len
   if n == 0 {
      if kind == "Hex" || offset > 0 { return _fallback(data, offset, "No bytes at this offset.") }
      return {"kind":"Text", "bytes":"", "lines":[], "reason":"File is empty."}
   }
   if kind == "Hex" {
      if info.get("format") == "Raw bytes" { return _hex(data, offset) }
      if _texture_container(ext) { return _fallback(data, offset, "No bounded CPU image decoder for this texture container. Showing bytes.") }
      if info.get("format") == "Unknown binary data" { return _fallback(data, offset, "Not valid displayable UTF-8. Showing bytes.") }
      return _fallback(data, offset, "No bounded content decoder for this format. Showing bytes.")
   }
   if kind == "Text" {
      def item = _text(data, file, stop)
      item["bytes"] = head
      if item.get("kind") == "Hex" { item["reason"] = "Not valid displayable UTF-8. Showing bytes." }
      return item
   }
   if n > limit && kind != "Audio" { return _fallback(data, offset, "File exceeds the " + to_str(limit / 1048576) + " MiB content preview limit. Showing bytes.") }
   if kind == "Archive" {
      def listing = ext == ".tar" ? archive.tar_entries(data, stop) : archive.zip_entries(data, stop)
      def item = _archive_listing(listing)
      if item.len > 0 { item["bytes"] = head return item }
   }
   elif kind == "Font" {
      def item = specimen.render(data, stop)
      if item.len > 0 { item["bytes"] = head return item }
   }
   elif kind == "Audio" {
      ;; Reopen the pinned descriptor so the waveform and raw bytes refer
      ;; to the same file. The decoder reads at most 15 seconds of PCM.
      mut pinned = file
      #linux { pinned = "/proc/self/fd/" + to_str(fd) } #endif
      def item = audio.decode(pinned, stop)
      if item.len > 0 { item["bytes"] = head return item }
   }
   elif kind == "Model" {
      def item = geometry.decode(data, model_file, stop, prepared)
      if item.len > 0 {
         def image = orbit.render(item.get("points"), 0.55, 0.22, 1.0, stop)
         if image.len > 0 {
            item["image"] = image
            item["width"] = orbit.edge
            item["height"] = orbit.edge
            item["renderLimited"] = image.get("limited", false)
            item["bytes"] = head
            return item
         }
      }
   }
   elif kind == "Image" {
      mut any pixels = 0
      mut anim = {}
      if animated {
         anim=animation.decode(ext,data,stop)
         if atom.atomic_load(stop)!=0 { return {} }
         if anim.len>0 {
            pixels={"data":anim["frames"][0]["data"],"width":anim["width"],"height":anim["height"],"channels":4}
         }
      }
      if !is_dict(pixels) {
         if ext == ".svg" { pixels = svg.decode(data, file, 1024, stop) }
         elif ext == ".exr" && texture_preview.exr_bounded(data, stop) { pixels = exr.decode_bytes(data) }
         elif ext == ".hdr" { pixels = rgbe.decode(data, stop) }
         elif ext == ".jpg" || ext == ".jpeg" { pixels = jpeg.decode_bounded(data, 16777216, stop) }
         elif ext == ".png" { pixels = png.decode(data, stop) }
         elif ext == ".webp" && _webp_bounded(data) {
            if webp.is_animation(data) { pixels=webp.decode_first(data,stop) }
            else { pixels=webp.decode(data) }
         }
         elif ext == ".gif" {
            def first = _gif_first(data, stop)
            if first.len > 0 {
               def still=gif.decode_frames(first,67108864,1,stop)
               if is_dict(still) {
                  pixels={"data":still["frames"][0]["data"],"width":still["width"],"height":still["height"],"channels":4}
               }
            }
         }
         elif ext == ".tga" { pixels = tga.decode(data) }
         elif ext == ".bmp" && n >= 54 {
            def w = load32(data, 18)
            def h = load32(data, 22)
            def abs_h = h < 0 ? -h : h
            if w > 0 && abs_h > 0 && w <= 32768 && abs_h <= 32768 && w <= 16777216 / abs_h { pixels = bmp.decode(data) }
         }
      }
      if is_dict(pixels) {
         def w = int(pixels.get("width", 0))
         def h = int(pixels.get("height", 0))
         if w > 0 && h > 0 && w <= 32768 && h <= 32768 && w <= 16777216 / h &&
         pixels.get("channels", 0) == 4 && pixels.get("data", "").len == w * h * 4 {
            def item = {"kind":"Image", "bytes":head, "image":pixels, "width":w, "height":h}
            if ext == ".exr" || ext == ".hdr" { item["reason"] = "HDR radiance tone-mapped to display RGBA8." }
            if anim.len>0 && anim["frames"].len>1 { item["animation"]=anim }
            elif animated && anim.len==0 {
               item["reason"]="Animation exceeds preview limits or could not be decoded. Showing a still image."
            }
            elif !animated && (ext == ".gif" || (ext==".webp" && webp.is_animation(data))) { item["reason"] = "Showing the first image frame." }
            return item
         }
      }
   }
   _fallback(data, offset, "Content decoder could not produce a bounded preview. Showing bytes.")
}

fn _worker(dict job) {
   if job.get("properties") {
      job["result"] = props.inspect(job.get("file"), job.get("checksum"), job.get("stop"))
   } else {
      job["result"] = _load(job.get("file"), job.get("raw"), job.get("offset"), job.get("stop"), job)
   }
   atom.atomic_store(job.get("done"), 1)
}

fn cancel(dict s) {
   if s.get("thread") { atom.atomic_store(s.get("job").get("stop"), 1) }
   s["active"] = false
   s["queued"] = ""
   s["result"] = {}
   s["hit"] = false
   s["disk_hit"] = false
   s["watched"] = {}
   s["thumbnail_hit"] = false
}

fn _release(dict job) {
   atom.atomic_free(job.get("done"))
   atom.atomic_free(job.get("stop"))
}

fn _launch(dict s) {
   def job = {"file":s.get("queued"), "raw":s.get("raw"), "offset":s.get("offset"), "done":atom.atomic_i64(),
      "cache":s.get("cache", []), "cache_root":s.get("cache_root", ""), "stop":atom.atomic_i64(),
      "properties":s.get("properties"), "checksum":s.get("checksum"), "result":{},
      "thumbnail_only":s.get("thumbnail_only", false)}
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
   if file == "" { cancel(s) return }
   if s.get("thread") { atom.atomic_store(s.get("job").get("stop"), 1) }
   s["properties"] = properties
   s["checksum"] = checksum
   s["raw"] = raw
   s["offset"] = offset
   s["active"] = true
   s["file"] = file
   s["result"] = {}
   s["hit"] = false
   s["disk_hit"] = false
   s["watched"] = {}
   s["thumbnail_hit"] = false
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
      def canceled = atom.atomic_load(job.get("stop")) != 0
      _release(job)
      s["thread"] = 0
      s["job"] = {}
      if s.get("queued") != "" { _launch(s) }
      elif s.get("active") && !canceled {
         s["cache"] = job.get("cache")
         s["hit"] = job.get("hit", false)
         s["disk_hit"] = job.get("disk_hit", false)
         s["watched"] = job.get("watched", {})
         s["thumbnail_hit"] = job.get("thumbnail_hit", false)
         s["result"] = job.get("result")
      }
   }
   s.get("result")
}
