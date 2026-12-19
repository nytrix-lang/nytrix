;; Keywords: image exr openexr hdr parse
;; Native OpenEXR v2 single-part scanline reader. No external image codec is used.
module core.math.parse.img.exr(decode, decode_bytes, load_path, decode_hdr, load_hdr_path, available, last_error, backend_name)
use core
use core.math
use core.os
use core.math.parse.data.zlib as zlib
use core.math.parse.data.piz as piz
use core.math.parse.img.hdr as hdr

mut _exr_last_error = ""
mut _half_u8_lut = 0
mut _half_a8_lut = 0

fn _set_error(any msg) int {
   _exr_last_error = to_str(msg)
   0
}

fn last_error() str { _exr_last_error }

fn backend_name() str { "Nytrix" }

fn available() bool { true }

fn _u32(any p, int off) int {
   load8(p, off) | (load8(p, off+1) << 8) | (load8(p, off+2) << 16) | (load8(p, off+3) << 24)
}

fn _i32(any p, int off) int {
   def v = _u32(p, off)
   v >= 2147483648 ? v - 4294967296 : v
}

fn _u64(any p, int off) int {
   def low = _u32(p, off)
   def high = _u32(p, off+4)
   if high >= 2147483648 { return -1 }
   high * 4294967296 + low
}

;; Returns -1 for unterminated names. The end is bounded by the current
;; attribute, rather than relying on NUL-terminated or pointer-based strings.
fn _zero_end(str data, int start, int end) int {
   mut int pos = start
   while pos < end && pos - start <= 255 {
      if load8(data, pos) == 0 { return pos }
      pos += 1
   }
   -1
}

;; core.slice(str) indexes UTF-8 characters and scans the entire source.
;; Header names and compressed chunks need bounded binary byte offsets.
fn _byte_slice(str data, int start, int size) any {
   if start < 0 || size < 0 || size > data.len - start { return 0 }
   def p = malloc(size + 32)
   if !p { return 0 }
   def out = init_str(p, size)
   if !out { free(p) return 0 }
   mut int i = 0
   while i < size {
      store8(out, load8(data, start + i), i)
      i += 1
   }
   out
}

fn _half_to_float(any h) float {
   def bits = int(h) & 65535
   def sign = (bits >> 15) & 1
   def exp = (bits >> 10) & 31
   def frac = bits & 1023
   mut out = 0.0
   if exp == 0 {
      if frac == 0 { out = 0.0 } else { out = float(frac) * pow(2.0, -24.0) }
   } elif exp == 31 {
      if frac == 0 { out = 65504.0 } else { out = 0.0 }
   } else {
      out = (1.0 + float(frac) / 1024.0) * pow(2.0, float(exp - 15))
   }
   if sign != 0 { return 0.0 - out }
   out
}

fn _linear_to_u8(any v) int {
   mut x = float(v)
   if !(x >= 0.0) { x = 0.0 }
   if x < 0.0 { x = 0.0 }
   x = x / (1.0 + x)
   x = pow(x, 1.0 / 2.2)
   if x < 0.0 { x = 0.0 }
   if x > 1.0 { x = 1.0 }
   int(x * 255.0 + 0.5)
}

fn _alpha_to_u8(any v) int {
   mut x = float(v)
   if !(x >= 0.0) { x = 0.0 }
   if x < 0.0 { x = 0.0 }
   if x > 1.0 { x = 1.0 }
   int(x * 255.0 + 0.5)
}

fn _ensure_half_luts() bool {
   if _half_u8_lut && _half_a8_lut { return true }
   def n = 65536
   def pu = malloc(n)
   def pa = malloc(n)
   if !pu || !pa {
      if pu { free(pu) }
      if pa { free(pa) }
      return false
   }
   mut int i = 0
   while i < n {
      def v = _half_to_float(i)
      store8(pu, _linear_to_u8(v), i)
      store8(pa, _alpha_to_u8(v), i)
      i += 1
   }
   _half_u8_lut = init_str(pu, n)
   _half_a8_lut = init_str(pa, n)
   true
}

;; A channel list is a sequence of NUL-terminated names, 16-byte channel
;; records, then an empty name. Reject subsampling and duplicate names.
fn _parse_channels(str data, int pos, int end) any {
   mut channels = []
   while pos < end {
      def finish = _zero_end(data, pos, end)
      if finish < 0 { return 0 }
      if finish == pos {
         if finish + 1 != end || channels.len == 0 { return 0 }
         return channels
      }
      def name = _byte_slice(data, pos, finish - pos)
      pos = finish + 1
      if end - pos < 16 || channels.len >= 64 { return 0 }
      def typ = _u32(data, pos)
      def xs = _i32(data, pos + 8)
      def ys = _i32(data, pos + 12)
      if typ > 2 || xs != 1 || ys != 1 { return 0 }
      mut int i = 0
      while i < channels.len {
         if channels[i][0] == name { return 0 }
         i += 1
      }
      channels = append(channels, [name, typ, (typ == 1 ? 2 : 4)])
      pos += 16
   }
   0
}

;; EXR ZIP and RLE use the same predictor and even/odd byte shuffle.
;; 'predicted' is an owned, mutable Ny string of exactly n bytes.
fn _undo_predictor(any predicted, int n) any {
   mut int i = 1
   while i < n {
      store8(predicted, (load8(predicted, i) + load8(predicted, i-1) - 128) & 255, i)
      i += 1
   }
   def raw_ptr = malloc(n + 32)
   if !raw_ptr { return 0 }
   def raw = init_str(raw_ptr, n)
   if !raw { free(raw_ptr) return 0 }
   def mid = (n + 1) / 2
   i = 0
   while i < mid {
      store8(raw, load8(predicted, i), i * 2)
      i += 1
   }
   i = 0
   while i < n / 2 {
      store8(raw, load8(predicted, mid + i), i * 2 + 1)
      i += 1
   }
   raw
}

fn _unpack_rle(str data, int start, int packed_size, int expected) any {
   def dst_ptr = malloc(expected + 32)
   if !dst_ptr { return 0 }
   def dst = init_str(dst_ptr, expected)
   if !dst { free(dst_ptr) return 0 }
   mut dst_owned = dst
   defer { if dst_owned { free(dst_owned) } }
   mut int i = start
   def end = start + packed_size
   mut int out = 0
   while i < end {
      def code = load8(data, i)
      i += 1
      def signed = code < 128 ? code : code - 256
      if signed < 0 {
         def run = -signed
         if run > end - i || run > expected - out { return 0 }
         mut int j = 0
         while j < run {
            store8(dst, load8(data, i + j), out + j)
            j += 1
         }
         i += run
         out += run
      } else {
         def run = signed + 1
         if i >= end || run > expected - out { return 0 }
         def value = load8(data, i)
         i += 1
         mut int j = 0
         while j < run {
            store8(dst, value, out + j)
            j += 1
         }
         out += run
      }
   }
   if out != expected { return 0 }
   _undo_predictor(dst, expected)
}

fn _unpack_zip(str data, int start, int packed_size, int expected) any {
   mut compressed = _byte_slice(data, start, packed_size)
   if !compressed { return 0 }
   defer { if compressed { free(compressed) } }
   def predicted = zlib.decompress_zlib_exact(compressed, expected)
   if !is_str(predicted) || predicted.len != expected || zlib.error() != "" { return 0 }
   def raw = _undo_predictor(predicted, expected)
   free(predicted)
   raw
}

;; 0,1,2,3,4 identify R,G,B,A,Y. Non-primary channels are skipped, but
;; their bytes remain part of the uncompressed scanline layout.
fn _component(str name, str layer) int {
   if name == layer + "R" { return 0 }
   if name == layer + "G" { return 1 }
   if name == layer + "B" { return 2 }
   if name == layer + "A" { return 3 }
   if name == layer + "Y" { return 4 }
   -1
}

fn _has_channel(list channels, str name) bool {
   mut int i = 0
   while i < channels.len {
      if channels[i][0] == name { return true }
      i += 1
   }
   false
}

fn _layer_for(list channels) str {
   ;; Prefer complete, unlayered RGB or Y. A partial default layer must
   ;; not hide a complete RGB layer stored with a named prefix.
   if _has_channel(channels, "Y") ||
   (_has_channel(channels, "R") && _has_channel(channels, "G") && _has_channel(channels, "B")) {
      return ""
   }
   mut int i = 0
   while i < channels.len {
      def name = channels[i][0]
      if name.len >= 3 && load8(name, name.len-2) == 46 {
         def end = load8(name, name.len-1)
         if end == 82 || end == 89 {
            def layer = slice(name, 0, name.len-1)
            if _has_channel(channels, layer + "Y") ||
            (_has_channel(channels, layer + "R") && _has_channel(channels, layer + "G") && _has_channel(channels, layer + "B")) {
               return layer
            }
         }
      }
      i += 1
   }
   ""
}

fn _channel_map(list channels) any {
   def layer = _layer_for(channels)
   def full_rgb = _has_channel(channels, layer + "R") && _has_channel(channels, layer + "G") && _has_channel(channels, layer + "B")
   mut map = []
   mut has_r = false
   mut has_g = false
   mut has_b = false
   mut has_y = false
   mut int i = 0
   while i < channels.len {
      mut int c = _component(channels[i][0], layer)
      if c == 4 && full_rgb { c = -1 }
      map = append(map, c)
      if c == 0 { has_r = true }
      if c == 1 { has_g = true }
      if c == 2 { has_b = true }
      if c == 4 { has_y = true }
      i += 1
   }
   if !(has_r && has_g && has_b) && !has_y { return 0 }
   map
}

fn _paint_chunk(str bytes, int start, int rows, int scan_y, int y_min,
   int width, int row_bytes, list channels, list component_map, any rgba) bool {
   mut int row = 0
   while row < rows {
      mut int src = start + row * row_bytes
      def dst = (scan_y - y_min + row) * width * 4
      mut int ci = 0
      while ci < channels.len {
         def int c = int(component_map[ci])
         def int typ = int(channels[ci][1])
         def int size = int(channels[ci][2])
         if c >= 0 {
            mut int x = 0
            while x < width {
               def int o = src + x * size
               mut int u = 0
               if typ == 1 {
                  def bits = load16(bytes, o) & 65535
                  u = load8(c == 3 ? _half_a8_lut : _half_u8_lut, bits)
               } elif typ == 2 {
                  u = c == 3 ? _alpha_to_u8(load32_f32(bytes, o)) : _linear_to_u8(load32_f32(bytes, o))
               } else {
                  ;; OpenEXR UINT samples are numeric 32-bit unsigned values,
                  ;; not normalized fixed-point values.
                  def value = float(_u32(bytes, o))
                  u = c == 3 ? _alpha_to_u8(value) : _linear_to_u8(value)
               }
               if c == 4 {
                  store8(rgba, u, dst + x*4)
                  store8(rgba, u, dst + x*4+1)
                  store8(rgba, u, dst + x*4+2)
               } else {
                  store8(rgba, u, dst + x*4+c)
               }
               x += 1
            }
         }
         src += width * size
         ci += 1
      }
      row += 1
   }
   true
}

;; All-HALF RGB(A) is the common HDR sky case. The mapping is computed once
;; from the channel header, then the whole pixel is written in one store.
;; Inputs are still planar, in EXR channel order, within each scanline.
fn _paint_half_rgb(str bytes, int start, int rows, int scan_y, int y_min,
   int width, int row_bytes, int r_off, int g_off, int b_off, int a_off,
   any rgba) bool {
   mut int row = 0
   while row < rows {
      def int src = start + row * row_bytes
      def int dst = (scan_y - y_min + row) * width * 4
      mut int x = 0
      while x < width {
         def int px = src + x * 2
         def int r = load8(_half_u8_lut, load16(bytes, px + r_off) & 65535)
         def int g = load8(_half_u8_lut, load16(bytes, px + g_off) & 65535)
         def int b = load8(_half_u8_lut, load16(bytes, px + b_off) & 65535)
         mut int a = 255
         if a_off >= 0 { a = load8(_half_a8_lut, load16(bytes, px + a_off) & 65535) }
         store32(rgba, r | (g << 8) | (b << 16) | (a << 24), dst + x * 4)
         x += 1
      }
      row += 1
   }
   true
}

fn _paint_hdr_chunk(str bytes, int start, int rows, int scan_y, int y_min,
   int width, int row_bytes, list channels, list component_map, ptr rgba) bool {
   mut int row = 0
   while row < rows {
      mut int src = start + row * row_bytes
      def int dst = (scan_y - y_min + row) * width * 8
      mut int ci = 0
      while ci < channels.len {
         def int c = int(component_map[ci])
         def int typ = int(channels[ci][1])
         def int size = int(channels[ci][2])
         if c >= 0 {
            mut int x = 0
            while x < width {
               def int o = src + x * size
               mut int h = 0
               if typ == 1 { h = hdr.clean_half(load16(bytes, o) & 65535) }
               elif typ == 2 { h = hdr.float_bits_half(_u32(bytes, o)) }
               else { h = hdr.radiance_half(float(_u32(bytes, o))) }
               if c == 4 {
                  store16(rgba, h, dst + x * 8)
                  store16(rgba, h, dst + x * 8 + 2)
                  store16(rgba, h, dst + x * 8 + 4)
               } else { store16(rgba, c == 3 ? min(0x3c00, h) : h, dst + x * 8 + c * 2) }
               x += 1
            }
         }
         src += width * size
         ci += 1
      }
      row += 1
   }
   true
}

fn _paint_half_hdr(str bytes, int start, int rows, int scan_y, int y_min,
   int width, int row_bytes, int r_off, int g_off, int b_off, int a_off, ptr rgba) bool {
   mut int row = 0
   while row < rows {
      def int src = start + row * row_bytes
      def int dst = (scan_y - y_min + row) * width * 8
      mut int x = 0
      while x < width {
         def int p = src + x * 2
         def int off = dst + x * 8
         store16(rgba, hdr.clean_half(load16(bytes, p + r_off) & 65535), off)
         store16(rgba, hdr.clean_half(load16(bytes, p + g_off) & 65535), off + 2)
         store16(rgba, hdr.clean_half(load16(bytes, p + b_off) & 65535), off + 4)
         store16(rgba, a_off >= 0 ? min(0x3c00, hdr.clean_half(load16(bytes, p + a_off) & 65535)) : 0x3c00, off + 6)
         x += 1
      }
      row += 1
   }
   true
}

fn decode_bytes(any data, any ext="", bool linear_hdr=false) any {
   "Decodes scanline OpenEXR as display RGBA8, or linear nonnegative RGBA16F radiance."
   _exr_last_error = ""
   if !is_str(data) || data.len < 12 { return _set_error("truncated EXR header") }
   if _u32(data, 0) != 0x01312f76 { return _set_error("not an OpenEXR stream") }
   def version = _u32(data, 4)
   if (version & 255) != 2 { return _set_error("unsupported EXR version") }
   if (version & 0xfffffb00) != 0 { return _set_error("tiled, deep, multipart, or unknown EXR flags unsupported") }
   ;; The long-name bit changes no layout constraints; other flags fail closed.
   if (version & 0x200) != 0 || (version & 0x800) != 0 || (version & 0x1000) != 0 {
      return _set_error("tiled, deep, and multipart EXR unsupported")
   }
   mut int pos = 8
   mut list channels = []
   mut int compression = -1
   mut int line_order = -1
   mut int xmin = 0
   mut int ymin = 0
   mut int xmax = -1
   mut int ymax = -1
   mut bool have_window = false
   mut bool have_display = false
   mut bool have_aspect = false
   mut bool have_center = false
   mut bool have_width = false
   mut bool done = false
   mut int attrs = 0
   while pos < data.len {
      def name_end = _zero_end(data, pos, data.len)
      if name_end < 0 || name_end - pos > 255 { return _set_error("truncated or oversized EXR attribute name") }
      if name_end == pos {
         pos += 1
         done = true
         break
      }
      def name = _byte_slice(data, pos, name_end - pos)
      pos = name_end + 1
      def type_end = _zero_end(data, pos, data.len)
      if type_end < 0 || type_end - pos > 255 || data.len - type_end < 5 { return _set_error("truncated EXR attribute type") }
      def typ = _byte_slice(data, pos, type_end - pos)
      pos = type_end + 1
      def size = _u32(data, pos)
      pos += 4
      if size > 16777216 || size > data.len - pos { return _set_error("invalid EXR attribute size") }
      def end = pos + size
      attrs += 1
      if attrs > 512 { return _set_error("too many EXR attributes") }
      if name == "channels" {
         if typ != "chlist" || channels.len != 0 { return _set_error("invalid or duplicate EXR channels") }
         def parsed = _parse_channels(data, pos, end)
         if !parsed { return _set_error("invalid EXR channel list") }
         channels = parsed
      } elif name == "compression" {
         if typ != "compression" || size != 1 || compression != -1 { return _set_error("invalid EXR compression attribute") }
         compression = load8(data, pos)
      } elif name == "dataWindow" {
         if typ != "box2i" || size != 16 || have_window { return _set_error("invalid EXR dataWindow") }
         xmin, ymin, xmax, ymax = _i32(data, pos), _i32(data, pos+4), _i32(data, pos+8), _i32(data, pos+12)
         have_window = true
      } elif name == "displayWindow" {
         if typ != "box2i" || size != 16 || have_display { return _set_error("invalid EXR displayWindow") }
         if _i32(data, pos+8) < _i32(data, pos) || _i32(data, pos+12) < _i32(data, pos+4) {
            return _set_error("inverted EXR displayWindow")
         }
         have_display = true
      } elif name == "lineOrder" {
         if typ != "lineOrder" || size != 1 || line_order != -1 { return _set_error("invalid EXR lineOrder") }
         line_order = load8(data, pos)
      } elif name == "pixelAspectRatio" {
         if typ != "float" || size != 4 || have_aspect { return _set_error("invalid EXR pixelAspectRatio") }
         if !(load32_f32(data, pos) > 0.0) { return _set_error("invalid EXR pixel aspect ratio") }
         have_aspect = true
      } elif name == "screenWindowCenter" {
         if typ != "v2f" || size != 8 || have_center { return _set_error("invalid EXR screenWindowCenter") }
         have_center = true
      } elif name == "screenWindowWidth" {
         if typ != "float" || size != 4 || have_width { return _set_error("invalid EXR screenWindowWidth") }
         if !(load32_f32(data, pos) > 0.0) { return _set_error("invalid EXR screen window width") }
         have_width = true
      } elif name == "chromaticities" {
         if typ != "chromaticities" || size != 32 { return _set_error("invalid EXR chromaticities") }
      } elif name == "tiles" || name == "type" {
         ;; v2 part type is meaningful only on multipart/non-image files.
         if name == "tiles" { return _set_error("tiled EXR unsupported") }
         if !((size == 13 && _byte_slice(data, pos, size) == "scanlineimage") ||
            (size == 14 && _byte_slice(data, pos, size - 1) == "scanlineimage" && load8(data, end - 1) == 0)) {
            return _set_error("unsupported EXR part type")
         }
      }
      pos = end
   }
   if !done || channels.len == 0 || !have_window || !have_display || !have_aspect || !have_center || !have_width || line_order < 0 || compression < 0 {
      return _set_error("missing or truncated EXR header attributes")
   }
   if line_order > 1 { return _set_error("unsupported EXR line order") }
   if compression != 0 && compression != 1 && compression != 2 && compression != 3 && compression != 4 {
      return _set_error("unsupported EXR compression: " + to_str(compression))
   }
   def width = xmax - xmin + 1
   def height = ymax - ymin + 1
   if width <= 0 || height <= 0 || width > 32768 || height > 32768 || width * height > 67108864 {
      return _set_error("invalid EXR dimensions")
   }
   def map = _channel_map(channels)
   if !map { return _set_error("unsupported EXR channel layout") }
   mut int row_bytes = 0
   mut types = []
   mut int fast_r = -1
   mut int fast_g = -1
   mut int fast_b = -1
   mut int fast_a = -1
   mut bool fast_half = true
   mut int ci = 0
   while ci < channels.len {
      def size = channels[ci][2]
      if width > (16777216 - row_bytes) / size { return _set_error("EXR scanline too large") }
      def int component = int(map[ci])
      if component >= 0 && component <= 3 {
         if int(channels[ci][1]) != 1 { fast_half = false }
         if component == 0 { fast_r = row_bytes }
         if component == 1 { fast_g = row_bytes }
         if component == 2 { fast_b = row_bytes }
         if component == 3 { fast_a = row_bytes }
      } elif component == 4 { fast_half = false }
      row_bytes += width * size
      types = append(types, channels[ci][1])
      ci += 1
   }
   fast_half = fast_half && fast_r >= 0 && fast_g >= 0 && fast_b >= 0
   def lines = compression == 3 ? 16 : (compression == 4 ? 32 : 1)
   if row_bytes > 67108864 / min(lines, height) { return _set_error("EXR scanline block too large") }
   def chunk_count = (height + lines - 1) / lines
   if chunk_count > (data.len - pos) / 8 { return _set_error("truncated EXR chunk offset table") }
   def offset_table = pos
   def chunks_start = pos + chunk_count * 8
   if !linear_hdr && !_ensure_half_luts() { return _set_error("out of memory building EXR conversion LUTs") }
   def pixels_n = width * height
   def int pixel_bytes = linear_hdr ? 8 : 4
   def rgba_ptr = malloc(pixels_n * pixel_bytes + 32)
   if !rgba_ptr { return _set_error("out of memory allocating EXR pixels") }
   mut rgba_owned = rgba_ptr
   defer { if rgba_owned { free(rgba_owned) } }
   ;; Give the pixel buffer a managed Ny string header before writing it.
   def rgba = init_str(rgba_ptr, pixels_n * pixel_bytes)
   if !rgba { return _set_error("failed initializing EXR pixels") }
   rgba_owned = rgba
   memset(rgba, 0, pixels_n * pixel_bytes)
   ;; A present alpha channel will overwrite every destination alpha byte.
   ;; The all-HALF fast path also writes 255 explicitly when A is absent.
   ;; Avoid an 8-million-iteration prefill for the common 4K HDR RGBA sky.
   if fast_a < 0 && !fast_half {
      mut int p = 0
      while p < pixels_n {
         if linear_hdr { store16(rgba, 0x3c00, p * 8 + 6) }
         else { store8(rgba, 255, p*4 + 3) }
         p += 1
      }
   }
   mut int chunk = 0
   mut int previous_chunk_pos = -1
   ;; One byte per scanline block marks blocks already decoded; chunk_count
   ;; is bounded by the offset table size checked above.
   def chunk_seen = zalloc(chunk_count + 1)
   if !chunk_seen { return _set_error("out of memory tracking EXR scanline chunks") }
   defer { free(chunk_seen) }
   while chunk < chunk_count {
      def chunk_pos = _u64(data, offset_table + chunk*8)
      if chunk_pos < chunks_start || chunk_pos > data.len - 8 { return _set_error("invalid EXR chunk offset") }
      ;; The offset table is indexed by increasing scanline Y, while the
      ;; physical chunk offsets run in the declared lineOrder direction.
      if chunk > 0 && ((line_order == 0 && chunk_pos <= previous_chunk_pos) ||
         (line_order == 1 && chunk_pos >= previous_chunk_pos)) {
         return _set_error("EXR chunk offsets contradict lineOrder")
      }
      previous_chunk_pos = chunk_pos
      def y = _i32(data, chunk_pos)
      def packed_size = _i32(data, chunk_pos+4)
      if y < ymin || y > ymax || (y - ymin) % lines != 0 || packed_size < 0 || packed_size > data.len - chunk_pos - 8 {
         return _set_error("invalid or truncated EXR scanline chunk")
      }
      ;; Use the chunk's own Y coordinate for both validation and destination
      ;; placement. This remains correct when physical chunks are written in
      ;; decreasing-Y order and their offsets therefore run backwards.
      def slot = (y - ymin) / lines
      if slot >= chunk_count { return _set_error("invalid EXR chunk scanline") }
      if load8(chunk_seen, slot) { return _set_error("duplicate EXR scanline chunk") }
      store8(chunk_seen, 1, slot)
      def rows = min(lines, ymax - y + 1)
      def expected = row_bytes * rows
      def packed_start = chunk_pos + 8
      mut any decoded = 0
      mut bool decoded_owned = false
      mut any src = data
      mut int src_off = packed_start
      if compression != 0 && packed_size < expected {
         if compression == 1 { decoded = _unpack_rle(data, packed_start, packed_size, expected) }
         elif compression == 2 || compression == 3 { decoded = _unpack_zip(data, packed_start, packed_size, expected) }
         elif compression == 4 {
            def packed = _byte_slice(data, packed_start, packed_size)
            if packed {
               decoded = piz.decompress(packed, width, rows, types)
               free(packed)
            }
         }
         if !decoded || !is_str(decoded) || decoded.len != expected {
            if is_str(decoded) && decoded.len > 0 { free(decoded) }
            return _set_error("corrupt EXR compressed chunk " + to_str(chunk))
         }
         src = decoded
         src_off = 0
         decoded_owned = true
      } elif packed_size != expected {
         return _set_error("invalid EXR chunk uncompressed length")
      }
      mut bool painted = false
      if linear_hdr {
         def ptr target = __ffi_untag_ptr(rgba)
         painted = fast_half ? _paint_half_hdr(src, src_off, rows, y, ymin, width, row_bytes, fast_r, fast_g, fast_b, fast_a, target) : _paint_hdr_chunk(src, src_off, rows, y, ymin, width, row_bytes, channels, map, target)
      } else {
         painted = fast_half ? _paint_half_rgb(src, src_off, rows, y, ymin, width, row_bytes, fast_r, fast_g, fast_b, fast_a, rgba) : _paint_chunk(src, src_off, rows, y, ymin, width, row_bytes, channels, map, rgba)
      }
      if !painted {
         if decoded_owned { free(decoded) }
         return _set_error("failed converting EXR pixels")
      }
      if decoded_owned { free(decoded) }
      chunk += 1
   }
   ;; The pixel buffer received its managed string header before any pixel
   ;; was written, so it is returned as is: no second full-image buffer.
   rgba_owned = 0
   mut any out = {}
   out["data"] = rgba
   out["width"] = width
   out["height"] = height
   out["channels"] = 4
   out["source_format"] = "exr"
   if linear_hdr { out["linear_hdr"] = true out["format"] = 97 out["bytes_per_pixel"] = 8 }
   out
}

fn decode(any data, any ext="") any { decode_bytes(data, ext) }

fn decode_hdr(any data) any { decode_bytes(data, "", true) }

fn load_path(any path, bool linear_hdr=false) any {
   "Reads an EXR file once, then decodes it entirely in Ny memory."
   _exr_last_error = ""
   if !is_str(path) || path.len == 0 { return _set_error("empty EXR path") }
   def result = file_read(path)
   if !is_ok(result) { return _set_error("failed to read EXR file: " + to_str(path)) }
   def str contents = unwrap(result)
   decode_bytes(contents, "", linear_hdr)
}

fn load_hdr_path(any path) any { load_path(path, true) }
