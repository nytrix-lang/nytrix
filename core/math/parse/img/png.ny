;; Keywords: image png parse
;; Portable Network Graphics (PNG) Image Loader and Encoder for Nytrix
;; References:
;; - core.math.parse.img
;; - core.math.parse
module core.math.parse.img.png(decode, encode)
use core
use core.checksum as csum
use core.dict
use core.mem as core_mem
use core.os
use core.os.sys
use core.os.atomic as atom
use core.os.path
use core.math as math
use core.math.hash as math_hash
use core.math.parse.data.zlib as zlib
use core.common as common

mut _png_encode_level_cache = -2
def _PNG_MAX_METADATA_BYTES = 64 * 1024 * 1024

fn _png_paeth(int a, int b, int c) int {
   def p = a + b - c
   def pa = p - a
   def pb = p - b
   def pc = p - c
   def apa = (pa < 0) ? (0 - pa) : pa
   def apb = (pb < 0) ? (0 - pb) : pb
   def apc = (pc < 0) ? (0 - pc) : pc
   if apa <= apb && apa <= apc { return a }
   if apb <= apc { return b }
   c
}

fn _s32be(any p, int v, int o) any {
   store8(p, (v >> 24) & 255, o)
   store8(p, (v >> 16) & 255, o + 1)
   store8(p, (v >> 8) & 255, o + 2)
   store8(p, v & 255, o + 3)
}

fn _u16be(any p, int o) int {
   (load8(p, o) << 8) | load8(p, o + 1)
}

fn _u32be(any p, int o) int {
   (load8(p, o) << 24) | (load8(p, o + 1) << 16) | (load8(p, o + 2) << 8) | load8(p, o + 3)
}

fn _png_rgb_opaque32(any p, int o) int {
   load8(p, o) | (load8(p, o + 1) << 8) | (load8(p, o + 2) << 16) | (255 << 24)
}

fn _copy_bytes_safe(any dst, int dst_off, any src, int src_off, int count) any {
   if count > 0 { memcpy(ptr_add(to_int(dst), dst_off), ptr_add(to_int(src), src_off), count) }
}

fn _png_chunk_is(any data, int chunk_pos, int a, int b, int c, int d) bool {
   load8(data, chunk_pos + 4) == a &&
   load8(data, chunk_pos + 5) == b &&
   load8(data, chunk_pos + 6) == c &&
   load8(data, chunk_pos + 7) == d
}

fn _png_encode_level() int {
   if _png_encode_level_cache != -2 { return _png_encode_level_cache }
   mut level = 6
   if common.env_present("NY_PNG_ENCODE_LEVEL") { level = common.env_int_clamped("NY_PNG_ENCODE_LEVEL", level, 0, 9) } elif common.env_truthy("NYTRIX_AUTO_DUMP") || common.env_truthy("NY_UI_BATCH_FAST_ENV") { level = 1 }
   _png_encode_level_cache = level
   level
}

fn _fail(any msg) int {
   print("[png] error: " + msg)
   0
}

fn _png_decode_result(any pixels, int w, int h) dict {
   mut out = dict(8)
   out["data"] = pixels
   out["width"] = w
   out["height"] = h
   out["channels"] = 4
   out
}

fn _png_free_tmp(any s) int {
   if s { free(s) }
   0
}

fn _png_decode_result_clean(any pixels,
   int w,
   int h,
   any raw=0,
   any idat=0,
   any gray_lut=0,
   any palette_lut=0,
   any palette=0,
   any palette_alpha=0,
   any prev_row=0,
   any cur_row=0) dict {
   _png_free_tmp(raw)
   _png_free_tmp(idat)
   _png_free_tmp(gray_lut)
   _png_free_tmp(palette_lut)
   _png_free_tmp(palette)
   _png_free_tmp(palette_alpha)
   _png_free_tmp(prev_row)
   _png_free_tmp(cur_row)
   _png_decode_result(pixels, w, h)
}

fn _png_decode_fail(any msg,
   any raw=0,
   any idat=0,
   any palette=0,
   any palette_alpha=0,
   any gray_lut=0,
   any palette_lut=0,
   any prev_row=0,
   any cur_row=0,
   any pixels=0) any {
   _png_free_tmp(raw)
   _png_free_tmp(idat)
   _png_free_tmp(palette)
   _png_free_tmp(palette_alpha)
   _png_free_tmp(gray_lut)
   _png_free_tmp(palette_lut)
   _png_free_tmp(prev_row)
   _png_free_tmp(cur_row)
   _png_free_tmp(pixels)
   _fail(msg)
}

fn _png_build_gray_lut(int bit_depth, int trns_gray) any {
   if bit_depth < 1 || bit_depth > 8 { return 0 }
   def count = 1 << bit_depth
   def lut_raw = malloc(count * 4 + 32)
   if !lut_raw { return 0 }
   def lut = init_str(lut_raw, count * 4)
   if !lut { free(lut_raw) return 0 }
   def maxv = count - 1
   mut i = 0
   while i < count {
      def v = (maxv > 0) ? int((i * 255 + (maxv >> 1)) / maxv) : 0
      def a = (trns_gray >= 0 && i == (trns_gray & maxv)) ? 0 : 255
      store32(lut, v | (v << 8) | (v << 16) | (a << 24), i * 4)
      i += 1
   }
   lut
}

fn _png_build_palette_lut(any palette, any palette_alpha) any {
   if !palette || palette.len == 0 || (palette.len % 3) != 0 { return 0 }
   def count = palette.len / 3
   def lut_raw = malloc(count * 4 + 32)
   if !lut_raw { return 0 }
   def lut = init_str(lut_raw, count * 4)
   if !lut { free(lut_raw) return 0 }
   mut i = 0
   while i < count {
      def r, g = load8(palette, i * 3), load8(palette, i * 3 + 1)
      def b = load8(palette, i * 3 + 2)
      mut a = 255
      if palette_alpha && i < palette_alpha.len { a = load8(palette_alpha, i) }
      store32(lut, r | (g << 8) | (b << 16) | (a << 24), i * 4)
      i += 1
   }
   lut
}

fn _png_adam7_pass_w(int w, int x0, int xstep) int {
   if w <= x0 { return 0 }
   (w - x0 + xstep - 1) / xstep
}

fn _png_adam7_pass_h(int h, int y0, int ystep) int {
   if h <= y0 { return 0 }
   (h - y0 + ystep - 1) / ystep
}

fn _png_adam7_pass_params(int pi) list {
   "Returns `[x0, y0, xstep, ystep]` for Adam7 pass `pi`."
   match pi {
      0 -> [0, 0, 8, 8]
      1 -> [4, 0, 8, 8]
      2 -> [0, 4, 4, 8]
      3 -> [2, 0, 4, 4]
      4 -> [0, 2, 2, 4]
      5 -> [1, 0, 2, 2]
      _ -> [0, 1, 1, 2]
   }
}

fn _png_adam7_expected_raw(int w, int h, int channels, int bytes_per_sample, int bit_depth) int {
   mut total = 0
   mut pi = 0
   while pi < 7 {
      def params = _png_adam7_pass_params(pi)
      def pw = _png_adam7_pass_w(w, int(params.get(0)), int(params.get(2)))
      def ph = _png_adam7_pass_h(h, int(params.get(1)), int(params.get(3)))
      if pw > 0 && ph > 0 { total += ph * (1 + _png_decode_stride(pw, channels, bit_depth, bytes_per_sample)) }
      pi += 1
   }
   total
}

fn _png_color_channels(int color_type) int {
   match color_type {
      6 -> 4
      4 -> 2
      2 -> 3
      0, 3 -> 1
      _ -> 0
   }
}

fn _png_bit_depth_ok(int color_type, int bit_depth) bool {
   match color_type {
      0 -> bit_depth == 1 || bit_depth == 2 || bit_depth == 4 || bit_depth == 8 || bit_depth == 16
      2 -> bit_depth == 8 || bit_depth == 16
      3 -> bit_depth == 1 || bit_depth == 2 || bit_depth == 4 || bit_depth == 8
      4, 6 -> bit_depth == 8 || bit_depth == 16
      _ -> false
   }
}

fn _png_bit_depth_error(int color_type, int bit_depth) str {
   match color_type {
      0 -> "unsupported grayscale bit depth " + to_str(bit_depth)
      2 -> "unsupported truecolor bit depth " + to_str(bit_depth)
      3 -> "unsupported palette bit depth " + to_str(bit_depth)
      4, 6 -> "unsupported alpha bit depth " + to_str(bit_depth)
      _ -> "unsupported color type " + to_str(color_type)
   }
}

fn _png_unfilter_row_8(any raw, int src_off, any cur, any prev, int stride, int bpp, int filter) bool {
   if filter == 0 {
      if stride > 0 { memcpy(cur, ptr_add(to_int(raw), src_off), stride) }
      return true
   }
   mut x = 0
   if filter == 1 {
      while x < bpp {
         store8(cur, load8(raw, src_off + x), x)
         x += 1
      }
      while x < stride {
         store8(cur, (load8(raw, src_off + x) + load8(cur, x - bpp)) & 255, x)
         x += 1
      }
      return true
   }
   if filter == 2 {
      if !prev {
         mut ci = 0
         while ci < stride {
            store8(cur, load8(raw, src_off + ci), ci)
            ci += 1
         }
         return true
      }
      while x + 8 <= stride {
         store8(cur, (load8(raw, src_off + x) + load8(prev, x)) & 255, x)
         store8(cur, (load8(raw, src_off + x + 1) + load8(prev, x + 1)) & 255, x + 1)
         store8(cur, (load8(raw, src_off + x + 2) + load8(prev, x + 2)) & 255, x + 2)
         store8(cur, (load8(raw, src_off + x + 3) + load8(prev, x + 3)) & 255, x + 3)
         store8(cur, (load8(raw, src_off + x + 4) + load8(prev, x + 4)) & 255, x + 4)
         store8(cur, (load8(raw, src_off + x + 5) + load8(prev, x + 5)) & 255, x + 5)
         store8(cur, (load8(raw, src_off + x + 6) + load8(prev, x + 6)) & 255, x + 6)
         store8(cur, (load8(raw, src_off + x + 7) + load8(prev, x + 7)) & 255, x + 7)
         x += 8
      }
      while x < stride {
         store8(cur, (load8(raw, src_off + x) + load8(prev, x)) & 255, x)
         x += 1
      }
      return true
   }
   if filter == 3 {
      while x < stride {
         def left = (x >= bpp) ? load8(cur, x - bpp) : 0
         def above = prev ? load8(prev, x) : 0
         store8(cur, (load8(raw, src_off + x) + ((left + above) >> 1)) & 255, x)
         x += 1
      }
      return true
   }
   if filter == 4 {
      while x < stride {
         def a, b = (x >= bpp) ? load8(cur, x - bpp) : 0, prev ? load8(prev, x) : 0
         def c = (prev && x >= bpp) ? load8(prev, x - bpp) : 0
         store8(cur, (load8(raw, src_off + x) + _png_paeth(a, b, c)) & 255, x)
         x += 1
      }
      return true
   }
   false
}

fn _png_unfilter_raw_row_inplace(any raw, int raw_p, int stride, int bpp, int row_idx, int filter) bool {
   match filter {
      0 -> true
      1 -> {
         mut x = 0
         while x < stride {
            def left = (x >= bpp) ? load8(raw, raw_p + x - bpp) : 0
            store8(raw, (load8(raw, raw_p + x) + left) & 255, raw_p + x)
            x += 1
         }
         true
      }
      2 -> {
         if row_idx > 0 {
            def prev_row = raw_p - (stride + 1)
            mut x = 0
            while x + 4 <= stride {
               store8(raw, (load8(raw, raw_p + x) + load8(raw, prev_row + x)) & 255, raw_p + x)
               store8(raw, (load8(raw, raw_p + x + 1) + load8(raw, prev_row + x + 1)) & 255, raw_p + x + 1)
               store8(raw, (load8(raw, raw_p + x + 2) + load8(raw, prev_row + x + 2)) & 255, raw_p + x + 2)
               store8(raw, (load8(raw, raw_p + x + 3) + load8(raw, prev_row + x + 3)) & 255, raw_p + x + 3)
               x += 4
            }
            while x < stride {
               store8(raw, (load8(raw, raw_p + x) + load8(raw, prev_row + x)) & 255, raw_p + x)
               x += 1
            }
         }
         true
      }
      3 -> {
         def prev_row = raw_p - (stride + 1)
         mut x = 0
         while x < stride {
            def cur = load8(raw, raw_p + x)
            def left = (x >= bpp) ? load8(raw, raw_p + x - bpp) : 0
            def above = (row_idx > 0) ? load8(raw, prev_row + x) : 0
            store8(raw, (cur + ((left + above) >> 1)) & 255, raw_p + x)
            x += 1
         }
         true
      }
      4 -> {
         def prev_row = raw_p - (stride + 1)
         mut x = 0
         while x < stride {
            def cur = load8(raw, raw_p + x)
            def a = (x >= bpp) ? load8(raw, raw_p + x - bpp) : 0
            def b = (row_idx > 0) ? load8(raw, prev_row + x) : 0
            def c = (row_idx > 0 && x >= bpp) ? load8(raw, prev_row + x - bpp) : 0
            store8(raw, (cur + _png_paeth(a, b, c)) & 255, raw_p + x)
            x += 1
         }
         true
      }
      _ -> false
   }
}

fn _png_expand_row_rgba8(any dst, int dst_off, any src, int w) any {
   if w > 0 { memcpy(ptr_add(to_int(dst), dst_off), to_int(src), w * 4) }
}

fn _png_expand_row_rgb8(any dst, int dst_off, any src, int w) any {
   mut i, s = 0, 0
   mut d = dst_off
   while i + 4 <= w {
      store32(dst, _png_rgb_opaque32(src, s), d)
      store32(dst, _png_rgb_opaque32(src, s + 3), d + 4)
      store32(dst, _png_rgb_opaque32(src, s + 6), d + 8)
      store32(dst, _png_rgb_opaque32(src, s + 9), d + 12)
      i += 4
      s += 12
      d += 16
   }
   while i < w {
      store32(dst, _png_rgb_opaque32(src, s), d)
      i += 1
      s += 3
      d += 4
   }
}

fn _png_expand_row_rgb8_trns(any dst, int dst_off, any src, int w, int trns_r, int trns_g, int trns_b) any {
   def tr, tg = trns_r & 255, trns_g & 255
   def tb = trns_b & 255
   mut i, s = 0, 0
   mut d = dst_off
   while i < w {
      def r, g = load8(src, s), load8(src, s + 1)
      def b, a = load8(src, s + 2), (r == tr && g == tg && b == tb) ? 0 : 255
      store32(dst, r | (g << 8) | (b << 16) | (a << 24), d)
      i += 1
      s += 3
      d += 4
   }
}

fn _png_expand_row_gray8_lut(any dst, int dst_off, any src, int w, any gray_lut) any {
   mut i, d = 0, dst_off
   while i + 4 <= w {
      store32(dst, load32(gray_lut, load8(src, i) * 4), d)
      store32(dst, load32(gray_lut, load8(src, i + 1) * 4), d + 4)
      store32(dst, load32(gray_lut, load8(src, i + 2) * 4), d + 8)
      store32(dst, load32(gray_lut, load8(src, i + 3) * 4), d + 12)
      i += 4
      d += 16
   }
   while i < w {
      store32(dst, load32(gray_lut, load8(src, i) * 4), d)
      i += 1
      d += 4
   }
}

fn _png_expand_row_palette8_lut(any dst, int dst_off, any src, int w, any palette_lut) bool {
   mut i, d = 0, dst_off
   while i + 4 <= w {
      def i0, i1 = load8(src, i), load8(src, i + 1)
      def i2, i3 = load8(src, i + 2), load8(src, i + 3)
      def count = palette_lut.len / 4
      if i0 >= count || i1 >= count || i2 >= count || i3 >= count { return false }
      store32(dst, load32(palette_lut, i0 * 4), d)
      store32(dst, load32(palette_lut, i1 * 4), d + 4)
      store32(dst, load32(palette_lut, i2 * 4), d + 8)
      store32(dst, load32(palette_lut, i3 * 4), d + 12)
      i += 4
      d += 16
   }
   while i < w {
      def idx = load8(src, i)
      if idx >= palette_lut.len / 4 { return false }
      store32(dst, load32(palette_lut, idx * 4), d)
      i += 1
      d += 4
   }
   true
}

fn _png_expand_row_gray_alpha8(any dst, int dst_off, any src, int w) any {
   mut i, s = 0, 0
   mut d = dst_off
   while i < w {
      def v, a = load8(src, s), load8(src, s + 1)
      store32(dst, v | (v << 8) | (v << 16) | (a << 24), d)
      i += 1
      s += 2
      d += 4
   }
}

fn _png_decode_fast_rows8(
   any raw, int raw_len, any pixels, int w, int h, int stride,
   int bytes_per_pixel, int color_type, int trns_r, int trns_g, int trns_b,
   any idat, any palette, any palette_alpha, any gray_lut, any palette_lut, ptr stop
) list {
   mut prev_raw = malloc(stride + 32)
   mut cur_raw = malloc(stride + 32)
   if !prev_raw || !cur_raw {
      if prev_raw { free(prev_raw) }
      if cur_raw { free(cur_raw) }
      return [true, _png_decode_fail("row buffer alloc failed", raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels)]
   }
   mut prev_row = init_str(prev_raw, stride)
   mut cur_row = init_str(cur_raw, stride)
   if !prev_row || !cur_row {
      if !prev_row { free(prev_raw) }
      if !cur_row { free(cur_raw) }
      return [true, _png_decode_fail("row buffer alloc failed", raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)]
   }
   memset(prev_row, 0, stride)
   mut y = 0
   mut raw_p = 0
   while y < h {
      if stop && atom.atomic_load(stop) != 0 { return [true, _png_decode_fail("canceled", raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      if raw_p >= raw_len { return [true, _png_decode_fail("raw underrun before row " + to_str(y), raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      def filter = load8(raw, raw_p)
      raw_p += 1
      if raw_p + stride > raw_len { return [true, _png_decode_fail("raw underrun row payload " + to_str(y), raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      if !_png_unfilter_row_8(raw, raw_p, cur_row, (y > 0) ? prev_row : 0, stride, bytes_per_pixel, filter) { return [true, _png_decode_fail("unsupported filter " + to_str(filter), raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      def dst_row = y * w * 4
      if color_type == 6 {
         _png_expand_row_rgba8(pixels, dst_row, cur_row, w)
      } elif color_type == 2 {
         if trns_r < 0 { _png_expand_row_rgb8(pixels, dst_row, cur_row, w) }
         else { _png_expand_row_rgb8_trns(pixels, dst_row, cur_row, w, trns_r, trns_g, trns_b) }
      } elif color_type == 0 {
         if !gray_lut { return [true, _png_decode_fail("missing gray_lut", raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
         _png_expand_row_gray8_lut(pixels, dst_row, cur_row, w, gray_lut)
      } elif color_type == 3 {
         if !palette_lut { return [true, _png_decode_fail("missing palette_lut", raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
         if !_png_expand_row_palette8_lut(pixels, dst_row, cur_row, w, palette_lut) { return [true, _png_decode_fail("palette index out of range", raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      } elif color_type == 4 {
         _png_expand_row_gray_alpha8(pixels, dst_row, cur_row, w)
      } else {
         _png_free_tmp(prev_row)
         _png_free_tmp(cur_row)
         return [false, 0]
      }
      raw_p += stride
      def swap_row = prev_row
      prev_row = cur_row
      cur_row = swap_row
      y += 1
   }
   [true, _png_decode_result_clean(pixels, w, h, raw, idat, gray_lut, palette_lut, palette, palette_alpha, prev_row, cur_row)]
}

fn _png_decode_packed_rows(
   any raw, int raw_len, any pixels, int w, int h, int stride,
   int bit_depth, int color_type,
   any idat, any palette, any palette_alpha, any gray_lut, any palette_lut, ptr stop
) list {
   mut prev_raw = malloc(stride + 32)
   mut cur_raw = malloc(stride + 32)
   if !prev_raw || !cur_raw {
      if prev_raw { free(prev_raw) }
      if cur_raw { free(cur_raw) }
      return [true, _png_decode_fail("row buffer alloc failed", raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels)]
   }
   mut prev_row = init_str(prev_raw, stride)
   mut cur_row = init_str(cur_raw, stride)
   if !prev_row || !cur_row {
      if !prev_row { free(prev_raw) }
      if !cur_row { free(cur_raw) }
      return [true, _png_decode_fail("row buffer alloc failed", raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)]
   }
   memset(prev_row, 0, stride)
   mut y = 0
   mut raw_p = 0
   def packed_mask = (1 << bit_depth) - 1
   while y < h {
      if stop && atom.atomic_load(stop) != 0 { return [true, _png_decode_fail("canceled", raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      if raw_p >= raw_len { return [true, _png_decode_fail("raw underrun before packed row " + to_str(y), raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      def filter = load8(raw, raw_p)
      raw_p += 1
      if raw_p + stride > raw_len { return [true, _png_decode_fail("raw underrun packed row payload " + to_str(y), raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      if !_png_unfilter_row_8(raw, raw_p, cur_row, (y > 0) ? prev_row : 0, stride, 1, filter) { return [true, _png_decode_fail("unsupported filter " + to_str(filter), raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
      mut i = 0
      while i < w {
         def dst_off = (y * w + i) * 4
         def packed_off = (i * bit_depth) / 8
         def packed_shift = 8 - bit_depth - ((i * bit_depth) & 7)
         if color_type == 0 {
            def s = (load8(cur_row, packed_off) >> packed_shift) & packed_mask
            if gray_lut { store32(pixels, load32(gray_lut, s * 4), dst_off) }
         } else {
            def idx = (load8(cur_row, packed_off) >> packed_shift) & packed_mask
            if !palette_lut || idx >= palette_lut.len / 4 { return [true, _png_decode_fail("palette index out of range", raw, idat, palette, palette_alpha, gray_lut, palette_lut, prev_row, cur_row, pixels)] }
            store32(pixels, load32(palette_lut, idx * 4), dst_off)
         }
         i += 1
      }
      raw_p += stride
      def swap_row = prev_row
      prev_row = cur_row
      cur_row = swap_row
      y += 1
   }
   [true, _png_decode_result_clean(pixels, w, h, raw, idat, gray_lut, palette_lut, palette, palette_alpha, prev_row, cur_row)]
}

fn _join_chunks(any chunks) any {
   mut total = 0
   mut i = 0
   def n = chunks.len
   while i < n {
      total += len(chunks.get(i))
      i += 1
   }
   if total == 0 { return "" }
   def res_p = malloc(total + 32)
   if !res_p { return "" }
   def res = init_str(res_p, total)
   mut off = 0
   i = 0
   while i < n {
      def ch = chunks.get(i)
      def clen = ch.len
      if clen > 0 {
         _copy_bytes_safe(res, off, ch, 0, clen)
         off += clen
      }
      i += 1
   }
   res
}

fn _png_scan_decode_chunks(any data) dict {
   mut p = 8
   mut metadata = []
   mut metadata_bytes = 0
   mut idat_ranges = []
   mut idat_total = 0
   mut w, h, bit_depth, color_type = 0, 0, 0, 0
   mut seen_ihdr = false
   mut seen_plte = false
   mut seen_trns = false
   mut seen_idat = false
   mut idat_ended = false
   mut seen_iend = false
   mut chunk_count = 0
   mut palette, palette_alpha = 0, 0
   mut keep_palette = false
   defer {
      if !keep_palette {
         _png_free_tmp(palette)
         _png_free_tmp(palette_alpha)
      }
   }
   mut trns_gray, trns_r, trns_g, trns_b = -1, -1, -1, -1
   mut interlace_method = 0
   while p + 8 <= data.len {
      def chunk_data = p + 8
      def length = _u32be(data, p)
      if length < 0 || data.len - chunk_data < 4 || length > data.len - chunk_data - 4 {
         return {"ok": false, "error": "chunk overflow at " + to_str(p) + " len=" + to_str(length)}
      }
      def next_p = chunk_data + length + 4
      mut type_i = 0
      while type_i < 4 {
         def ch = load8(data, p + 4 + type_i)
         if !((ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122)) {
            return {"ok": false, "error": "invalid PNG chunk type"}
         }
         type_i += 1
      }
      if (load8(data, p + 6) & 32) != 0 {
         return {"ok": false, "error": "PNG chunk reserved bit is set"}
      }
      def is_ihdr = _png_chunk_is(data, p, 73, 72, 68, 82)
      def is_plte = _png_chunk_is(data, p, 80, 76, 84, 69)
      def is_trns = _png_chunk_is(data, p, 116, 82, 78, 83)
      def is_idat = _png_chunk_is(data, p, 73, 68, 65, 84)
      def is_iend = _png_chunk_is(data, p, 73, 69, 78, 68)
      if chunk_count == 0 && !is_ihdr { return {"ok": false, "error": "IHDR must be the first chunk"} }
      if !seen_ihdr && !is_ihdr { return {"ok": false, "error": "chunk before IHDR"} }
      if seen_idat && !is_idat && !is_iend { idat_ended = true }
      if is_idat && idat_ended { return {"ok": false, "error": "nonconsecutive IDAT chunks"} }
      ;; CRC can be computed directly over the original input range; avoid
      ;; allocating and copying every complete chunk just to validate it.
      def want_crc = _png_chunk_crc(ptr_add(to_int(data), p + 4), length + 4)
      def got_crc = _u32be(data, next_p - 4)
      if want_crc != got_crc { return {"ok": false, "error": "crc mismatch at " + to_str(p)} }
      if is_ihdr {
         if chunk_count != 0 || seen_ihdr || length != 13 { return {"ok": false, "error": "invalid IHDR placement/length"} }
         seen_ihdr = true
         w = _u32be(data, chunk_data)
         h = _u32be(data, chunk_data + 4)
         bit_depth = load8(data, chunk_data + 8)
         color_type = load8(data, chunk_data + 9)
         def compression_method = load8(data, chunk_data + 10)
         def filter_method = load8(data, chunk_data + 11)
         interlace_method = load8(data, chunk_data + 12)
         if w < 1 || h < 1 || w > 32768 || h > 32768 || w > 16777216 / h {
            return {"ok": false, "error": "PNG dimensions exceed supported limits"}
         }
         if compression_method != 0 || filter_method != 0 || (interlace_method != 0 && interlace_method != 1) { return {"ok": false, "error": "unsupported IHDR methods"} }
         if !_png_bit_depth_ok(color_type, bit_depth) { return {"ok": false, "error": _png_bit_depth_error(color_type, bit_depth) } }
      } elif is_plte {
         if seen_plte || seen_trns || seen_idat || length < 3 || length > 768 || (length % 3) != 0 { return {"ok": false, "error": "invalid PLTE"} }
         if color_type != 2 && color_type != 3 && color_type != 6 { return {"ok": false, "error": "PLTE is not valid for this color type"} }
         def palette_raw = malloc(length + 32)
         if !palette_raw { return {"ok": false, "error": "out of memory reading PNG palette"} }
         palette = init_str(palette_raw, length)
         if !palette { free(palette_raw) return {"ok": false, "error": "out of memory reading PNG palette"} }
         if length > 0 { _copy_bytes_safe(palette, 0, data, chunk_data, length) }
         seen_plte = true
      } elif is_trns {
         if seen_trns || seen_idat || (color_type == 3 && !seen_plte) { return {"ok": false, "error": "invalid tRNS placement"} }
         seen_trns = true
         if color_type == 3 {
            if length < 1 || length > palette.len / 3 { return {"ok": false, "error": "invalid palette tRNS length"} }
            def alpha_raw = malloc(length + 32)
            if !alpha_raw { return {"ok": false, "error": "out of memory reading PNG transparency"} }
            palette_alpha = init_str(alpha_raw, length)
            if !palette_alpha { free(alpha_raw) return {"ok": false, "error": "out of memory reading PNG transparency"} }
            if length > 0 { _copy_bytes_safe(palette_alpha, 0, data, chunk_data, length) }
         } elif color_type == 0 && length == 2 {
            trns_gray = _u16be(data, chunk_data)
            if trns_gray >= (1 << bit_depth) { return {"ok": false, "error": "grayscale tRNS sample exceeds bit depth"} }
         } elif color_type == 2 && length == 6 {
            trns_r, trns_g = _u16be(data, chunk_data), _u16be(data, chunk_data + 2)
            trns_b = _u16be(data, chunk_data + 4)
            def max_sample = (1 << bit_depth) - 1
            if trns_r > max_sample || trns_g > max_sample || trns_b > max_sample {
               return {"ok": false, "error": "truecolor tRNS sample exceeds bit depth"}
            }
         } else {
            return {"ok": false, "error": "invalid tRNS for color type"}
         }
      } elif is_idat {
         if color_type == 3 && !seen_plte { return {"ok": false, "error": "missing PLTE before IDAT"} }
         idat_ranges = idat_ranges.append([chunk_data, length])
         if length > data.len - idat_total { return {"ok": false, "error": "PNG IDAT size overflow"} }
         idat_total += length
         seen_idat = true
      } elif is_iend {
         if !seen_idat || length != 0 || next_p != data.len { return {"ok": false, "error": "invalid IEND"} }
         seen_iend = true
         break
      } else {
         ;; PNG critical chunk names have an uppercase first byte. Unknown
         ;; critical chunks must be rejected rather than silently ignored.
         if (load8(data, p + 4) & 32) == 0 { return {"ok": false, "error": "unknown critical PNG chunk"} }
         def kind = _png_metadata_bytes(data,p+4,4)
         if _png_metadata_supported(kind) {
            if length > _PNG_MAX_METADATA_BYTES - metadata_bytes { return {"ok":false,"error":"PNG metadata exceeds 64 MiB safety limit"} }
            def payload = _png_metadata_bytes(data,chunk_data,length)
            if !is_str(payload) || !_png_metadata_valid(kind,payload) || _png_metadata_conflict(metadata,kind) { return {"ok":false,"error":"invalid or duplicate PNG metadata: " + kind} }
            if (_png_metadata_early(kind) && (seen_plte || seen_idat)) || (kind=="pHYs" && seen_idat) { return {"ok":false,"error":"invalid metadata placement"} }
            metadata = metadata.append([kind,payload])
            metadata_bytes += length
         }
      }
      chunk_count += 1
      p = next_p
   }
   if !seen_ihdr { return {"ok": false, "error": "missing IHDR"} }
   if !seen_idat || !seen_iend { return {"ok": false, "error": "missing IDAT or IEND"} }
   if color_type == 3 && palette && palette.len / 3 > (1 << bit_depth) { return {"ok": false, "error": "PLTE exceeds indexed bit depth"} }
   keep_palette = true
   {
      "ok": true, "idat_ranges": idat_ranges, "idat_total": idat_total, "width": w, "height": h,
      "bit_depth": bit_depth, "color_type": color_type,
      "palette": palette, "palette_alpha": palette_alpha,
      "trns_gray": trns_gray, "trns_r": trns_r, "trns_g": trns_g, "trns_b": trns_b,
      "interlace_method": interlace_method, "metadata": metadata
   }
}

fn _png_signature_ok(any data) bool {
   is_str(data) && data.len >= 8
   && load8(data, 0) == 137 && load8(data, 1) == 80 && load8(data, 2) == 78 && load8(data, 3) == 71
   && load8(data, 4) == 13 && load8(data, 5) == 10 && load8(data, 6) == 26 && load8(data, 7) == 10
}

fn _png_join_idat_list(any idat_list) any {
   mut idat = _join_chunks(idat_list)
   def idat_list_n = idat_list.len
   mut ci = 0
   while ci < idat_list_n {
      _png_free_tmp(idat_list.get(ci))
      ci += 1
   }
   idat
}

fn _png_join_idat_ranges(any data, any ranges, int total) any {
   if total <= 0 { return "" }
   def raw = malloc(total + 32)
   if !raw { return 0 }
   def out = init_str(raw, total)
   if !out { free(raw) return 0 }
   mut dst_off = 0
   mut i = 0
   while i < ranges.len {
      def span = ranges[i]
      def src_off, count = int(span[0]), int(span[1])
      if count > 0 {
         _copy_bytes_safe(out, dst_off, data, src_off, count)
         dst_off += count
      }
      i += 1
   }
   if dst_off != total { free(out) return 0 }
   out
}

fn _png_decode_stride(int w, int channels, int bit_depth, int bytes_per_sample) int {
   if bit_depth < 8 { return ((w * channels * bit_depth) + 7) / 8 }
   w * channels * bytes_per_sample
}

fn _png_expected_raw(int w, int h, int channels, int bytes_per_sample, int stride, int interlace_method, int bit_depth) int {
   if interlace_method == 1 { return _png_adam7_expected_raw(w, h, channels, bytes_per_sample, bit_depth) }
   (stride + 1) * h
}

fn _png_copy_raw(any raw_src, int raw_len) any {
   def raw_ptr = malloc(raw_len + 32)
   if !raw_ptr { return 0 }
   mut raw = init_str(raw_ptr, raw_len)
   if !raw { return 0 }
   mut raw_i = 0
   while raw_i < raw_len {
      store8(raw, load8(raw_src, raw_i), raw_i)
      raw_i += 1
   }
   raw
}

fn _png_decode_raw_payload(any idat, int expect_raw, any palette=0, any palette_alpha=0) any {
   def raw_src = zlib.decompress_zlib_exact(idat, expect_raw)
   if !raw_src { return _png_decode_fail("zlib decompress failed/empty", raw_src, idat, palette, palette_alpha) }
   def raw_len = raw_src.len
   if raw_len == 0 || len(zlib.error()) > 0 { return _png_decode_fail("zlib decompress failed/empty", raw_src, idat, palette, palette_alpha) }
   if raw_len != expect_raw { return _png_decode_fail("zlib output size mismatch", raw_src, idat, palette, palette_alpha) }
   ;; zlib already returns an owned, NUL-terminated output buffer. Re-copying
   ;; every inflated byte doubled peak raw-image memory and added a full pass.
   raw_src
}

fn _png_decode_luts(int color_type,
   int bit_depth,
   int trns_gray,
   any palette,
   any palette_alpha,
   any raw,
   any idat,
   any pixels) list {
   def gray_lut = (color_type == 0 && bit_depth <= 8) ? _png_build_gray_lut(bit_depth, trns_gray) : 0
   def palette_lut = (color_type == 3) ? _png_build_palette_lut(palette, palette_alpha) : 0
   if color_type == 0 && bit_depth <= 8 && !gray_lut { return [false, _png_decode_fail("gray lookup build failed", raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels)] }
   if color_type == 3 && !palette_lut { return [false, _png_decode_fail("palette lookup build failed", raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels)] }
   mut keep_palette = palette
   mut keep_palette_alpha = palette_alpha
   if gray_lut || palette_lut {
      _png_free_tmp(keep_palette)
      _png_free_tmp(keep_palette_alpha)
      keep_palette = 0
      keep_palette_alpha = 0
   }
   [true, 0, gray_lut, palette_lut, keep_palette, keep_palette_alpha]
}

fn _png_try_fast_decode_paths(any raw,
   int raw_len,
   any pixels,
   int w,
   int h,
   int stride,
   int bytes_per_pixel,
   int bit_depth,
   int color_type,
   int interlace_method,
   int trns_r,
   int trns_g,
   int trns_b,
   any idat,
   any palette,
   any palette_alpha,
   any gray_lut,
   any palette_lut,
   ptr stop) list {
   if interlace_method == 0 && bit_depth == 8 {
      def fast8 = _png_decode_fast_rows8(raw, raw_len, pixels, w, h, stride, bytes_per_pixel, color_type, trns_r, trns_g, trns_b, idat, palette, palette_alpha, gray_lut, palette_lut, stop)
      if fast8.get(0, false) { return [true, fast8.get(1, 0)] }
   }
   if interlace_method == 0 && bit_depth < 8 && (color_type == 0 || color_type == 3) {
      def packed = _png_decode_packed_rows(raw, raw_len, pixels, w, h, stride, bit_depth, color_type, idat, palette, palette_alpha, gray_lut, palette_lut, stop)
      if packed.get(0, false) { return [true, packed.get(1, 0)] }
   }
   [false, 0]
}

fn _png_packed_index(any raw, int row_p, int i, int bit_depth) int {
   "Extracts sub-byte sample `i` (1/2/4-bit depths) from an unfiltered row."
   def packed_off = (i * bit_depth) / 8
   def packed_shift = 8 - bit_depth - ((i * bit_depth) & 7)
   (load8(raw, row_p + packed_off) >> packed_shift) & ((1 << bit_depth) - 1)
}

fn _png_row_bytes_per_pixel(int channels, int bit_depth, int bytes_per_sample) int {
   "Filter distance in bytes: packed depths filter on whole bytes."
   if bit_depth < 8 { return 1 }
   def bpp = channels * bytes_per_sample
   if bpp < 1 { return 1 }
   bpp
}

fn _png_pixel_ctx(
   int w, int h, int channels, int bytes_per_sample, int bytes_per_pixel,
   int bit_depth, int color_type, int trns_gray, int trns_r, int trns_g, int trns_b,
   any gray_lut, any palette_lut
) list {
   "Bundles per-image decoding parameters for the row decoders."
   [w, h, channels, bytes_per_sample, bytes_per_pixel, bit_depth, color_type,
      trns_gray, trns_r, trns_g, trns_b, gray_lut, palette_lut]
}

fn _png_write_pixel(any pixels, int dst_off, any raw, int src_off, int packed_idx, list ctx) any {
   "Writes one decoded sample as RGBA8 at `dst_off`.
   `packed_idx` carries the sample value for sub-byte depths, `src_off` the
   sample byte offset for byte depths."
   def bit_depth = int(ctx.get(5, 0))
   def color_type = int(ctx.get(6, 0))
   def trns_gray = int(ctx.get(7, -1))
   def trns_r = int(ctx.get(8, -1))
   def trns_g = int(ctx.get(9, -1))
   def trns_b = int(ctx.get(10, -1))
   def gray_lut = ctx.get(11, 0)
   def palette_lut = ctx.get(12, 0)
   if bit_depth < 8 {
      if color_type == 0 {
         if gray_lut { store32(pixels, load32(gray_lut, packed_idx * 4), dst_off) }
      } elif color_type == 3 {
         if !palette_lut || packed_idx >= palette_lut.len / 4 { return -1 }
         store32(pixels, load32(palette_lut, packed_idx * 4), dst_off)
      }
      return 0
   }
   if bit_depth == 16 {
      ;; 16-bit samples keep their high byte when reducing to RGBA8.
      if color_type == 2 {
         def r, g = load8(raw, src_off), load8(raw, src_off + 2)
         def b, a = load8(raw, src_off + 4), 255
         if trns_r >= 0 && _u16be(raw, src_off) == trns_r && _u16be(raw, src_off + 2) == trns_g && _u16be(raw, src_off + 4) == trns_b { a = 0 }
         store32(pixels, r | (g << 8) | (b << 16) | (a << 24), dst_off)
      } elif color_type == 6 {
         store8(pixels, load8(raw, src_off), dst_off)
         store8(pixels, load8(raw, src_off + 2), dst_off + 1)
         store8(pixels, load8(raw, src_off + 4), dst_off + 2)
         store8(pixels, load8(raw, src_off + 6), dst_off + 3)
      } elif color_type == 0 {
         def v, a = load8(raw, src_off), 255
         if trns_gray >= 0 && _u16be(raw, src_off) == trns_gray { a = 0 }
         store32(pixels, v | (v << 8) | (v << 16) | (a << 24), dst_off)
      } elif color_type == 4 {
         def v = load8(raw, src_off)
         store32(pixels, v | (v << 8) | (v << 16) | (load8(raw, src_off + 2) << 24), dst_off)
      }
      return 0
   }
   if color_type == 6 {
      store32(pixels, load32(raw, src_off), dst_off)
   } elif color_type == 2 {
      def r, g = load8(raw, src_off), load8(raw, src_off + 1)
      def b = load8(raw, src_off + 2)
      mut a = 255
      if trns_r >= 0 && r == (trns_r & 255) && g == (trns_g & 255) && b == (trns_b & 255) { a = 0 }
      store32(pixels, r | (g << 8) | (b << 16) | (a << 24), dst_off)
   } elif color_type == 0 {
      def v = load8(raw, src_off)
      if gray_lut {
         store32(pixels, load32(gray_lut, v * 4), dst_off)
      } else {
         store32(pixels, v | (v << 8) | (v << 16) | (255 << 24), dst_off)
      }
   } elif color_type == 4 {
      def v = load8(raw, src_off)
      store32(pixels, v | (v << 8) | (v << 16) | (load8(raw, src_off + 1) << 24), dst_off)
   } elif color_type == 3 {
      def idx = load8(raw, src_off)
      if !palette_lut || idx >= palette_lut.len / 4 { return -1 }
      store32(pixels, load32(palette_lut, idx * 4), dst_off)
   }
   0
}

fn _png_write_row(any pixels, int w, int y, any raw, int raw_p, list ctx) any {
   "Expands one unfiltered row into the RGBA8 pixel buffer."
   def channels = int(ctx.get(2, 1))
   def bytes_per_sample = int(ctx.get(3, 1))
   def bit_depth = int(ctx.get(5, 0))
   mut i = 0
   while i < w {
      mut packed_idx = 0
      mut src_off = 0
      if bit_depth < 8 {
         packed_idx = _png_packed_index(raw, raw_p, i, bit_depth)
         src_off = raw_p
      } else {
         src_off = raw_p + i * channels * bytes_per_sample
      }
      if _png_write_pixel(pixels, (y * w + i) * 4, raw, src_off, packed_idx, ctx) != 0 { return false }
      i += 1
   }
   true
}

fn _png_decode_adam7_rows(any raw, int raw_len, any pixels, list ctx, any idat, any palette, any palette_alpha, ptr stop) any {
   def w = int(ctx.get(0, 0))
   def h = int(ctx.get(1, 0))
   def channels = int(ctx.get(2, 1))
   def bytes_per_sample = int(ctx.get(3, 1))
   def bit_depth = int(ctx.get(5, 0))
   def gray_lut = ctx.get(11, 0)
   def palette_lut = ctx.get(12, 0)
   def pass_bpp = _png_row_bytes_per_pixel(channels, bit_depth, bytes_per_sample)
   mut raw_p = 0
   mut pi = 0
   while pi < 7 {
      def params = _png_adam7_pass_params(pi)
      def x0, y0 = int(params.get(0)), int(params.get(1))
      def xstep, ystep = int(params.get(2)), int(params.get(3))
      def pw, ph = _png_adam7_pass_w(w, x0, xstep), _png_adam7_pass_h(h, y0, ystep)
      if pw > 0 && ph > 0 {
         def pass_stride = _png_decode_stride(pw, channels, bit_depth, bytes_per_sample)
         mut py = 0
         while py < ph {
            if stop && atom.atomic_load(stop) != 0 { return _png_decode_fail("canceled", raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
            if raw_p >= raw_len { return _png_decode_fail("raw underrun before interlace pass " + to_str(pi), raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
            def filter = load8(raw, raw_p)
            raw_p += 1
            if raw_p + pass_stride > raw_len { return _png_decode_fail("raw underrun interlace pass payload " + to_str(pi), raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
            if !_png_unfilter_raw_row_inplace(raw, raw_p, pass_stride, pass_bpp, py, filter) { return _png_decode_fail("unsupported filter " + to_str(filter), raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
            mut px = 0
            while px < pw {
               mut packed_idx = 0
               mut src_off = 0
               if bit_depth < 8 {
                  packed_idx = _png_packed_index(raw, raw_p, px, bit_depth)
                  src_off = raw_p
               } else {
                  src_off = raw_p + px * channels * bytes_per_sample
               }
               def dst_y = y0 + py * ystep
               def dst_x = x0 + px * xstep
               if _png_write_pixel(pixels, (dst_y * w + dst_x) * 4, raw, src_off, packed_idx, ctx) != 0 { return _png_decode_fail("palette index out of range", raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
               px += 1
            }
            raw_p += pass_stride
            py += 1
         }
      }
      pi += 1
   }
   _png_decode_result_clean(pixels, w, h, raw, idat, gray_lut, palette_lut, palette, palette_alpha)
}

fn _png_decode_flat_rows(any raw, int raw_len, any pixels, list ctx, any idat, any palette, any palette_alpha, ptr stop) any {
   def w = int(ctx.get(0, 0))
   def h = int(ctx.get(1, 0))
   def channels = int(ctx.get(2, 1))
   def bytes_per_sample = int(ctx.get(3, 1))
   def bytes_per_pixel = int(ctx.get(4, 1))
   def bit_depth = int(ctx.get(5, 0))
   def color_type = int(ctx.get(6, 0))
   def gray_lut = ctx.get(11, 0)
   def palette_lut = ctx.get(12, 0)
   def stride = _png_decode_stride(w, channels, bit_depth, bytes_per_sample)
   mut y = 0
   mut raw_p = 0
   while y < h {
      if stop && atom.atomic_load(stop) != 0 { return _png_decode_fail("canceled", raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
      if raw_p >= raw_len { return _png_decode_fail("raw underrun before row " + to_str(y), raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
      def filter = load8(raw, raw_p)
      raw_p += 1
      if raw_p + stride > raw_len { return _png_decode_fail("raw underrun row payload " + to_str(y), raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
      if !_png_unfilter_raw_row_inplace(raw, raw_p, stride, bytes_per_pixel, y, filter) { return _png_decode_fail("unsupported filter " + to_str(filter), raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
      if !_png_write_row(pixels, w, y, raw, raw_p, ctx) { return _png_decode_fail("palette index out of range", raw, idat, palette, palette_alpha, gray_lut, palette_lut, 0, 0, pixels) }
      raw_p += stride
      y += 1
   }
   _png_decode_result_clean(pixels, w, h, raw, idat, gray_lut, palette_lut, palette, palette_alpha)
}

;; Binary chunks may contain embedded NULs: do not use text slicing.
fn _png_metadata_bytes(any data,int offset,int count) any {
   if count < 0 || count > _PNG_MAX_METADATA_BYTES { return 0 }
   def mem = malloc(count+32)
   if !mem { return 0 }
   def payload = init_str(mem,count)
   _copy_bytes_safe(payload,0,data,offset,count)
   payload
}

fn _png_metadata_inflate(any payload,int offset,bool profile) bool {
   if offset>=payload.len { return false }
   def compressed = _png_metadata_bytes(payload,offset,payload.len-offset)
   if !compressed { return false }
   defer { free(compressed) }
   ;; Bound ancillary decompression separately from pixel storage.
   def raw = zlib.decompress_zlib_exact(compressed,_PNG_MAX_METADATA_BYTES)
   if zlib.error().len != 0 { return false }
   if !is_str(raw) { return false }
   defer { free(raw) }
   if !profile { return true }
   if raw.len<132 || _u32be(raw,0)!=raw.len { return false }
   if _u32be(raw,36)!=1633907568 { return false } ;; acsp
   def tags = _u32be(raw,128)
   if tags>(raw.len-132)/12 { return false }
   mut i=0
   while i<tags {
      def at=132+12*i
      def off=_u32be(raw,at+4)
      def size=_u32be(raw,at+8)
      if size==0 || off<132+12*tags || (off&3)!=0 || off>raw.len || size>raw.len-off { return false }
      mut j=0
      while j<i {
         def prior=132+12*j
         def prior_off=_u32be(raw,prior+4)
         def prior_size=_u32be(raw,prior+8)
         ;; ICC permits exact shared tag data, but partial overlap makes
         ;; independently addressable tag values ambiguous.
         if off<prior_off+prior_size && prior_off<off+size && (off!=prior_off || size!=prior_size) { return false }
         j+=1
      }
      i+=1
   }
   true
}

;; Validate the fixed-size metadata and the common keyword/compression prefix.
fn _png_metadata_valid(any kind, any payload) bool {
   def n = payload.len
   if kind == "gAMA" { return n == 4 && _u32be(payload,0)>0 }
   if kind == "cHRM" { return n == 32 }
   if kind == "sRGB" { return n == 1 && load8(payload,0)<=3 }
   if kind == "pHYs" { return n == 9 && load8(payload,8)<=1 }
   if kind == "tIME" {
      return n == 7 && load8(payload,2)>=1 && load8(payload,2)<=12 && load8(payload,3)>=1 && load8(payload,3)<=31 && load8(payload,4)<24 && load8(payload,5)<60 && load8(payload,6)<=60
   }
   mut k = 0
   while k<n && k<80 && load8(payload,k)!=0 {
      def ch=load8(payload,k)
      if ch<32 || (ch>=127 && ch<161) { return false }
      if ch==32 && (k==0 || load8(payload,k-1)==32) { return false }
      k+=1
   }
   if k<1 || k>79 || k>=n || load8(payload,k)!=0 || load8(payload,k-1)==32 { return false }
   if kind=="tEXt" { return true }
   if kind=="iTXt" {
      if k+4>=n || load8(payload,k+1)>1 || load8(payload,k+2)!=0 { return false }
      mut pos=k+3
      while pos<n && load8(payload,pos)!=0 { pos+=1 }
      if pos>=n { return false }
      pos+=1
      while pos<n && load8(payload,pos)!=0 { pos+=1 }
      if pos>=n { return false }
      if load8(payload,k+1)==1 { return _png_metadata_inflate(payload,pos+1,false) }
      return true
   }
   if k+2>=n || load8(payload,k+1)!=0 { return false }
   _png_metadata_inflate(payload,k+2,kind=="iCCP")
}

fn _png_metadata_early(any kind) bool {
   kind=="gAMA" || kind=="cHRM" || kind=="sRGB" || kind=="iCCP"
}

fn _png_metadata_unique(any kind) bool {
   kind!="tEXt" && kind!="zTXt" && kind!="iTXt"
}

fn _png_metadata_conflict(list metadata, any kind) bool {
   mut i=0
   while i<metadata.len {
      def old=metadata.get(i).get(0)
      if (old==kind && _png_metadata_unique(kind)) || (old=="sRGB" && kind=="iCCP") || (old=="iCCP" && kind=="sRGB") { return true }
      i+=1
   }
   false
}

fn _png_metadata_supported(any kind) bool {
   kind == "tEXt" || kind == "zTXt" || kind == "iTXt" || kind == "pHYs" || kind == "gAMA" || kind == "cHRM" || kind == "sRGB" || kind == "iCCP" || kind == "tIME"
}

fn _png_attach_metadata(any result, any scan) any {
   if is_dict(result) { result["metadata"] = scan.get("metadata",[]) }
   result
}

fn decode(any data, ptr stop=0) any {
   "Decodes PNG bytes into an image dict with RGBA8 pixel data.
   16-bit samples are reduced to their high byte ; colorspace metadata does not alter samples."
   if !is_str(data) || data.len < 8 { return _fail("bad input type/size") }
   if !_png_signature_ok(data) { return _fail("bad signature") }
   if stop && atom.atomic_load(stop) != 0 { return 0 }
   def scan = _png_scan_decode_chunks(data)
   if !scan.get("ok", false) { return _fail(to_str(scan.get("error", "bad chunks"))) }
   def idat_ranges = scan.get("idat_ranges", [])
   def idat_total = int(scan.get("idat_total", 0))
   def w = int(scan.get("width", 0))
   def h = int(scan.get("height", 0))
   def bit_depth = int(scan.get("bit_depth", 0))
   def color_type = int(scan.get("color_type", 0))
   mut palette = scan.get("palette", 0)
   mut palette_alpha = scan.get("palette_alpha", 0)
   def trns_gray = int(scan.get("trns_gray", -1))
   def trns_r = int(scan.get("trns_r", -1))
   def trns_g = int(scan.get("trns_g", -1))
   def trns_b = int(scan.get("trns_b", -1))
   def interlace_method = int(scan.get("interlace_method", 0))
   if color_type == 3 && (!palette || palette.len == 0) { return _fail("missing PLTE for palette image") }
   if _png_color_channels(color_type) > 0 && !_png_bit_depth_ok(color_type, bit_depth) { return _fail(_png_bit_depth_error(color_type, bit_depth)) }
   mut idat = _png_join_idat_ranges(data, idat_ranges, idat_total)
   if !idat {
      _png_free_tmp(palette)
      _png_free_tmp(palette_alpha)
      return _fail("IDAT allocation failed")
   }
   if idat.len == 0 {
      _png_free_tmp(palette)
      _png_free_tmp(palette_alpha)
      return _fail("missing IDAT")
   }
   def channels = _png_color_channels(color_type)
   if channels == 0 { return _png_decode_fail("unsupported color type " + to_str(color_type), 0, idat, palette, palette_alpha) }
   if bit_depth < 8 && color_type != 0 && color_type != 3 { return _png_decode_fail("packed depth with unsupported color type", 0, idat, palette, palette_alpha) }
   def bytes_per_sample = (bit_depth == 16) ? 2 : 1
   mut bytes_per_pixel = channels * bytes_per_sample
   if bytes_per_pixel < 1 { bytes_per_pixel = 1 }
   def stride = _png_decode_stride(w, channels, bit_depth, bytes_per_sample)
   def expect_raw = _png_expected_raw(w, h, channels, bytes_per_sample, stride, interlace_method, bit_depth)
   if expect_raw <= 0 || expect_raw > 512 * 1024 * 1024 { return _png_decode_fail("raw size invalid " + to_str(expect_raw), 0, idat, palette, palette_alpha) }
   if stop && atom.atomic_load(stop) != 0 { return _png_decode_fail("canceled", 0, idat, palette, palette_alpha) }
   def raw = _png_decode_raw_payload(idat, expect_raw, palette, palette_alpha)
   if !raw { return 0 }
   def raw_len = raw.len
   if stop && atom.atomic_load(stop) != 0 { return _png_decode_fail("canceled", raw, idat, palette, palette_alpha) }
   def pixels_raw = malloc(w * h * 4 + 32)
   if !pixels_raw { return _png_decode_fail("pixel buffer alloc failed", raw, idat, palette, palette_alpha) }
   def pixels = init_str(pixels_raw, w * h * 4)
   if !pixels {
      free(pixels_raw)
      return _png_decode_fail("pixel buffer alloc failed", raw, idat, palette, palette_alpha)
   }
   memset(pixels, 0, w * h * 4)
   def luts = _png_decode_luts(color_type, bit_depth, trns_gray, palette, palette_alpha, raw, idat, pixels)
   if !luts.get(0, false) { return luts.get(1, 0) }
   def gray_lut = luts.get(2, 0)
   def palette_lut = luts.get(3, 0)
   palette = luts.get(4, 0)
   palette_alpha = luts.get(5, 0)
   def fast_decode = _png_try_fast_decode_paths(raw, raw_len, pixels, w, h, stride, bytes_per_pixel, bit_depth, color_type, interlace_method, trns_r, trns_g, trns_b, idat, palette, palette_alpha, gray_lut, palette_lut, stop)
   if fast_decode.get(0, false) { return _png_attach_metadata(fast_decode.get(1, 0),scan) }
   def ctx = _png_pixel_ctx(w, h, channels, bytes_per_sample, bytes_per_pixel, bit_depth, color_type, trns_gray, trns_r, trns_g, trns_b, gray_lut, palette_lut)
   if interlace_method == 1 { return _png_attach_metadata(_png_decode_adam7_rows(raw, raw_len, pixels, ctx, idat, palette, palette_alpha, stop),scan) }
   _png_attach_metadata(_png_decode_flat_rows(raw, raw_len, pixels, ctx, idat, palette, palette_alpha, stop),scan)
}

fn _png_chunk_crc(ptr chunk, int count) int { csum.crc32_raw(0, int(chunk), count) }

fn _make_chunk(any chunk_type, any data) any {
   def length = data.len
   def total = 8 + length + 4
   def res_p = malloc(total + 32)
   if !res_p { return 0 }
   def res = init_str(res_p, total)
   _s32be(res, length, 0)
   store8(res, load8(to_int(chunk_type), 0), 4)
   store8(res, load8(to_int(chunk_type), 1), 5)
   store8(res, load8(to_int(chunk_type), 2), 6)
   store8(res, load8(to_int(chunk_type), 3), 7)
   if length > 0 { _copy_bytes_safe(res, 8, data, 0, length) }
   def crc = _png_chunk_crc(ptr_add(res_p, 4), length + 4)
   _s32be(res, crc, 8 + length)
   res
}

fn _png_encode_rows(any pixels, any raw, int w, int h, int ch, int depth, int interlace, int filter) bool {
   def sample_bytes = (depth == 16) ? 2 : 1
   def bpp = ch * sample_bytes
   def max_stride = _png_decode_stride(w, ch, depth, sample_bytes)
   def cur = malloc(max_stride + 32)
   def prev = malloc(max_stride + 32)
   if !cur || !prev {
      if cur { free(cur) }
      if prev { free(prev) }
      return false
   }
   defer { free(cur) free(prev) }
   mut off = 0
   mut pi = 0
   while pi < ((interlace == 1) ? 7 : 1) {
      def params = (interlace == 1) ? _png_adam7_pass_params(pi) : [0, 0, 1, 1]
      def x0, y0 = int(params.get(0)), int(params.get(1))
      def xs, ys = int(params.get(2)), int(params.get(3))
      def pw = _png_adam7_pass_w(w, x0, xs)
      def ph = _png_adam7_pass_h(h, y0, ys)
      def stride = _png_decode_stride(pw, ch, depth, sample_bytes)
      if pw > 0 && ph > 0 {
         memset(prev, 0, stride)
         mut y = 0
         while y < ph {
            memset(cur, 0, stride)
            mut x = 0
            while x < pw {
               def src = ((y0 + y * ys) * w + x0 + x * xs) * bpp
               if depth < 8 {
                  def v = load8(pixels, src)
                  if v >= (1 << depth) { return false }
                  def bit = x * depth
                  def at = bit / 8
                  store8(cur, load8(cur, at) | (v << (8 - depth - (bit % 8))), at)
               } else { _copy_bytes_safe(cur, x * bpp, pixels, src, bpp) }
               x += 1
            }
            ;; Choose the filter with the smallest sum of signed residual magnitudes.
            mut best = filter
            if filter == -1 {
               mut score_best = 2147483647
               mut f = 0
               while f <= 4 {
                  mut score = 0
                  mut i = 0
                  while i < stride {
                     def v = _png_encode_residual(cur, prev, i, bpp, f)
                     score += (v < 128) ? v : 256 - v
                     i += 1
                  }
                  if score < score_best { score_best = score best = f }
                  f += 1
               }
            }
            store8(raw, best, off)
            mut i = 0
            while i < stride {
               store8(raw, _png_encode_residual(cur, prev, i, bpp, best), off + 1 + i)
               i += 1
            }
            _copy_bytes_safe(prev, 0, cur, 0, stride)
            off += stride + 1
            y += 1
         }
      }
      pi += 1
   }
   off == raw.len
}

fn _png_encode_residual(any cur, any prev, int i, int bpp, int filter) int {
   def a = (i >= bpp) ? load8(cur, i - bpp) : 0
   def b = load8(prev, i)
   def c = (i >= bpp) ? load8(prev, i - bpp) : 0
   mut pred = 0
   if filter == 1 { pred = a }
   elif filter == 2 { pred = b }
   elif filter == 3 { pred = (a + b) / 2 }
   elif filter == 4 { pred = _png_paeth(a, b, c) }
   (load8(cur, i) - pred) & 255
}

fn encode(any img) any {
   "Encodes PNG; sub-byte input uses one unscaled sample/index per byte, 16-bit input is big-endian. Optional palette(RGB bytes), transparency(PNG tRNS bytes), interlace(0/1), filter(-1 adaptive or 0..4)."
   if !is_dict(img) { return 0 }
   def w, h = img.get("width", 0), img.get("height", 0)
   def pixels = img.get("data", 0)
   if !is_int(w) || !is_int(h) { return 0 }
   if w < 1 || h < 1 || w > 32768 || h > 32768 || w * h > 16777216 || (!is_str(pixels) && !is_bytes(pixels)) { return 0 }
   def ch = img.get("channels", img.get("bpp", 4))
   def bit_depth = img.get("bit_depth", 8)
   def interlace = img.get("interlace", 0)
   def filter = img.get("filter", -1)
   if !is_int(ch) || !is_int(bit_depth) || !is_int(interlace) || !is_int(filter) { return 0 }
   if ch < 1 || ch > 4 || interlace < 0 || interlace > 1 || filter < -1 || filter > 4 { return 0 }
   def palette = img.get("palette", 0)
   def trns = img.get("transparency", 0)
   mut color_type = 0
   if ch == 2 { color_type = 4 }
   elif ch == 3 { color_type = 2 }
   elif ch == 4 { color_type = 6 }
   if palette {
      if ch != 1 || !is_str(palette) || palette.len < 3 || palette.len > 768 || palette.len % 3 != 0 { return 0 }
      color_type = 3
   }
   if !_png_bit_depth_ok(color_type, bit_depth) { return 0 }
   def bytes_per_sample = (bit_depth == 16) ? 2 : 1
   if pixels.len != w * h * ch * bytes_per_sample { return 0 }
   if color_type == 3 {
      if palette.len / 3 > (1 << bit_depth) { return 0 }
      mut i = 0
      while i < pixels.len {
         if load8(pixels, i) >= palette.len / 3 { return 0 }
         i += 1
      }
   }
   if trns {
      if !is_str(trns) { return 0 }
      if color_type == 3 {
         if trns.len < 1 || trns.len > palette.len / 3 { return 0 }
      } elif color_type == 0 || color_type == 2 {
         if trns.len != ch * 2 { return 0 }
         mut i = 0
         while i < trns.len {
            if _u16be(trns, i) >= (1 << bit_depth) { return 0 }
            i += 2
         }
      } else { return 0 }
   }
   def ihdr_p = malloc(13 + 32)
   if !ihdr_p { return 0 }
   def ihdr = init_str(ihdr_p, 13)
   _s32be(ihdr, w, 0)
   _s32be(ihdr, h, 4)
   store8(ihdr, bit_depth, 8)
   store8(ihdr, color_type, 9)
   store8(ihdr, 0, 10)
   store8(ihdr, 0, 11)
   store8(ihdr, interlace, 12)
   def stride = _png_decode_stride(w, ch, bit_depth, bytes_per_sample)
   def raw_size = _png_expected_raw(w, h, ch, bytes_per_sample, stride, interlace, bit_depth)
   def raw_p = malloc(raw_size + 32)
   if !raw_p { free(ihdr) return 0 }
   def raw = init_str(raw_p, raw_size)
   if !_png_encode_rows(pixels, raw, w, h, ch, bit_depth, interlace, filter) { free(raw) free(ihdr) return 0 }
   def compressed = zlib.compress_zlib(raw, _png_encode_level())
   if !compressed || compressed.len == 0 {
      _png_free_tmp(ihdr)
      _png_free_tmp(raw)
      return 0
   }
   def ihdr_chunk = _make_chunk("IHDR", ihdr)
   def plte_chunk = palette ? _make_chunk("PLTE", palette) : ""
   def trns_chunk = trns ? _make_chunk("tRNS", trns) : ""
   def idat_chunk = _make_chunk("IDAT", compressed)
   def iend_chunk = _make_chunk("IEND", "")
   _png_free_tmp(ihdr)
   _png_free_tmp(raw)
   if !ihdr_chunk || !idat_chunk || !iend_chunk || (palette && !plte_chunk) || (trns && !trns_chunk) { return 0 }
   mut chunks = [ihdr_chunk]
   def metadata = img.get("metadata",[])
   if !is_list(metadata) { return 0 }
   mut accepted = []
   mut mi = 0
   while mi < metadata.len {
      def entry = metadata.get(mi)
      if !is_list(entry) || entry.len != 2 { return 0 }
      def kind = entry.get(0)
      def payload = entry.get(1)
      if !is_str(kind) || !_png_metadata_supported(kind) || !is_str(payload) { return 0 }
      if !_png_metadata_valid(kind,payload) || _png_metadata_conflict(accepted,kind) { return 0 }
      accepted = accepted.append(entry)
      def chunk = _make_chunk(kind,payload)
      if !chunk { return 0 }
      chunks = chunks.append(chunk)
      mi += 1
   }
   chunks = chunks.append(plte_chunk).append(trns_chunk).append(idat_chunk).append(iend_chunk)
   mut total_file_len = 8
   mut i = 0
   while i < chunks.len { total_file_len += chunks.get(i).len i += 1 }
   def final_p = malloc(total_file_len + 32)
   if !final_p { return 0 }
   def res = init_str(final_p, total_file_len)
   _copy_bytes_safe(res, 0, "\x89PNG\r\n\x1a\n", 0, 8)
   mut off = 8
   i = 0
   while i < chunks.len {
      def chunk = chunks.get(i)
      _copy_bytes_safe(res, off, chunk, 0, chunk.len)
      off += chunk.len
      i += 1
   }
   res
}

#main {
   fn byte_str(list bytes) any {
      def n = bytes.len
      def out = malloc(n + 1)
      assert(out != 0, "png byte string allocation")
      init_str(out, n)
      mut i = 0
      while i < n {
         store8(out, bytes.get(i), i)
         i += 1
      }
      store8(out, 0, n)
      out
   }
   def rgba = byte_str([
         255, 0, 0, 255,
         0, 255, 0, 255,
         0, 0, 255, 255,
         255, 255, 0, 128
      ])
   if !rgba { panic("png self-test rgba allocation failed") }
   def encoded = encode({"width": 2, "height": 2, "channels": 4, "data": rgba})
   if !encoded { panic("png self-test encode failed") }
   assert(is_str(encoded), "png encoded string")
   assert(load8(encoded, 0) == 137 && load8(encoded, 1) == 80 && load8(encoded, 2) == 78, "png signature")
   def decoded = decode(encoded)
   assert(is_dict(decoded), "png decoded dict")
   assert(decoded.get("width") == 2 && decoded.get("height") == 2 && decoded.get("channels") == 4, "png decoded shape")
   def data = decoded.get("data")
   assert(is_str(data) && data.len == 16, "png data size")
   assert(load8(data, 0) == 255 && load8(data, 1) == 0 && load8(data, 2) == 0 && load8(data, 3) == 255, "png first pixel")
   assert(load8(data, 12) == 255 && load8(data, 13) == 255 && load8(data, 14) == 0 && load8(data, 15) == 128, "png alpha pixel")
   free(rgba)
   print("✓ core.math.parse.img.png self-test passed")
}
