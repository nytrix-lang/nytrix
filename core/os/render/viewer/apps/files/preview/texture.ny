;; Preflight the native EXR decoder's allocation and decompression work for
;; Quick Look. The codec remains responsible for complete header and payload
;; validation. No file is reopened and no GPU decoder is used.
module core.os.render.viewer.apps.files.preview.texture(exr_bounded, exr_input_limit)
use core
use core.mem (memcmp)
use core.os.atomic as atom

def exr_input_limit = 16777216
def max_pixels = 16777216
def max_channel_bytes = 134217728

fn _field_end(str data, int start, int end) int {
   mut p = start
   while p < end && p - start <= 255 {
      if load8(data, p) == 0 { return p }
      p += 1
   }
   -1
}

fn _field_is(str data, int start, int end, str expected) bool {
   end - start == expected.len && memcmp(ptr_add(data, start), expected, expected.len) == 0
}

fn _i32(str data, int pos) int {
   def value = load32(data, pos) & 0xffffffff
   value >= 2147483648 ? value - 4294967296 : value
}

fn _channel_stride(str data, int start, int end) int {
   mut p = start
   mut channels = 0
   mut stride = 0
   while p < end {
      def name_end = _field_end(data, p, end)
      if name_end < 0 { return 0 }
      if name_end == p { return p + 1 == end ? stride : 0 }
      p = name_end + 1
      if end - p < 16 || channels >= 64 { return 0 }
      def typ = _i32(data, p)
      if typ < 0 || typ > 2 || _i32(data, p + 8) != 1 || _i32(data, p + 12) != 1 { return 0 }
      stride += typ == 1 ? 2 : 4
      channels += 1
      p += 16
   }
   0
}

fn exr_bounded(str data, ptr stop=0) bool {
   "Checks the EXR display allocation and total uncompressed channel budget before decoding."
   if data.len < 12 || data.len > exr_input_limit || load32(data, 0) != 0x01312f76 { return false }
   ;; Scanline v2 only (the long-name flag is permitted).
   def version = load32(data, 4)
   if (version & 255) != 2 || (version & 0xfffffb00) != 0 { return false }
   mut p = 8
   mut attrs = 0
   mut w, h, stride = 0, 0, 0
   mut have_window, have_channels = false, false
   while p < data.len {
      if stop && atom.atomic_load(stop) != 0 { return false }
      def name_end = _field_end(data, p, data.len)
      if name_end < 0 { return false }
      if name_end == p {
         if !have_window || !have_channels || w <= 0 || h <= 0 || stride <= 0 { return false }
         if w > 32768 || h > 32768 || w > max_pixels / h { return false }
         return w * h <= max_channel_bytes / stride
      }
      attrs += 1
      if attrs > 512 { return false }
      def name_start = p
      def type_start = name_end + 1
      def type_end = _field_end(data, type_start, data.len)
      if type_end < 0 || data.len - type_end < 5 { return false }
      p = type_end + 1
      def size = _i32(data, p)
      p += 4
      if size < 0 || size > data.len - p { return false }
      if _field_is(data, name_start, name_end, "dataWindow") {
         if have_window || size != 16 || !_field_is(data, type_start, type_end, "box2i") { return false }
         w = _i32(data, p + 8) - _i32(data, p) + 1
         h = _i32(data, p + 12) - _i32(data, p + 4) + 1
         have_window = true
      } elif _field_is(data, name_start, name_end, "channels") {
         if have_channels || !_field_is(data, type_start, type_end, "chlist") { return false }
         stride = _channel_stride(data, p, p + size)
         have_channels = true
      }
      p += size
   }
   false
}
