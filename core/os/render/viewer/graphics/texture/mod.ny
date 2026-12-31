;; Keywords: render texture image atlas environment mip os ui
;; Backend-neutral texture helpers: CPU mip generation, atlas packing, environment images, and upload-job planning.
;; References:
;; - core.os.render
module core.os.render.viewer.graphics.texture(
   tex_job_make, tex_job_queue_make, tex_job_queue_push, tex_job_queue_pop,
   tex_job_result_make, tex_job_cache_key, tex_job_worker_plan, tex_job_upload_plan,
   resize, rgba_mip_level_count, rgba_mip_total_bytes, generate_rgba_mips,
   bc_block_bytes, bc_level_bytes, bc_mip_bytes, bc_mip_levels_for_bytes,
   bc_gl_format, bc_is_srgb, bc_color_space_format, texture_format_is_srgb, material_texture_format, parse_bc_dds,
   RECT_PACK_HEURISTIC_BL, RECT_PACK_HEURISTIC_BF, rect_pack_init, rect_pack,
   srgb_to_linear_chan, linear_to_srgb_chan, linear_to_srgb_u8,
   image_sample_linear_rgb_uv, env_dir_to_uv, generate_spec_env_slab,
   generate_env_image, generate_neutral_env_image, generate_compare_visible_env_image,
   generate_compare_reflect_env_image, generate_studio_env_image,
   scene_prefers_studio_env, scene_prefers_neutral_env,
   scene_prefers_compare_reflect_env, scene_prefers_compare_visible_env,
   scene_prefers_optical_spec_env, scene_prefers_black_visible_env,
   scene_prefers_gray_proof_bg
)

use core
use core.mem
use core.math
use core.os.render.viewer.graphics.scene.env as render_env
use core.math.hash as hash
use core.math.float (is_nan)

;; GPU format numbers use VkFormat throughout the renderer. BC4/5/6H have
;; no sRGB variants: these are linear scalar, vector and HDR data formats.
fn bc_block_bytes(int format) int {
   if (format >= 131 && format <= 134) || format == 139 || format == 140 { return 8 }
   if (format >= 137 && format <= 138) || (format >= 141 && format <= 146) { return 16 }
   0
}

@inline
fn bc_is_srgb(int format) bool {
   format == 132 || format == 134 || format == 138 || format == 146
}

@inline
fn texture_format_is_srgb(int format) bool {
   format == 43 || format == 50 || bc_is_srgb(format)
}

fn bc_color_space_format(int format, bool srgb) int {
   "Retags BC1/3/7 blocks for their use. BC4/5/6H only admit linear sampling."
   if format >= 131 && format <= 134 { return (format <= 132 ? 131 : 133) + (srgb ? 1 : 0) }
   if format == 137 || format == 138 { return srgb ? 138 : 137 }
   if format == 145 || format == 146 { return srgb ? 146 : 145 }
   if !srgb && format >= 139 && format <= 144 { return format }
   0
}

fn material_texture_format(str usage) int {
   "Color maps use sRGB; scalar, vector, packed and HDR data use linear formats."
   if usage == "color" || usage == "base_color" || usage == "albedo" || usage == "diffuse" ||
   usage == "emissive" || usage == "specular_color" || usage == "sheen_color" ||
   usage == "diffuse_transmission_color" || usage == "hero" || usage == "ui" { return 43 }
   37
}

fn bc_level_bytes(int w, int h, int format) int {
   "Returns tightly packed 4x4 block bytes, including incomplete edge blocks."
   def block = bc_block_bytes(format)
   if block == 0 || w <= 0 || h <= 0 || w > 32768 || h > 32768 { return 0 }
   ((w + 3) >> 2) * ((h + 3) >> 2) * block
}

fn bc_mip_bytes(int w, int h, int format, int levels) int {
   if bc_level_bytes(w, h, format) <= 0 || levels <= 0 || levels > rgba_mip_level_count(w, h) { return 0 }
   mut total = 0
   mut cw, ch = w, h
   mut level = 0
   while level < levels {
      total += bc_level_bytes(cw, ch, format)
      cw, ch = max(1, cw >> 1), max(1, ch >> 1)
      level += 1
   }
   total
}

fn bc_mip_levels_for_bytes(int w, int h, int format, int bytes) int {
   "Accepts only an exact, nonempty prefix of complete tightly packed mip levels."
   if bc_level_bytes(w, h, format) <= 0 || bytes <= 0 { return 0 }
   mut total = 0
   mut cw, ch = w, h
   mut level = 1
   while true {
      total += bc_level_bytes(cw, ch, format)
      if total == bytes { return level }
      if total > bytes || (cw == 1 && ch == 1) { return 0 }
      cw, ch = max(1, cw >> 1), max(1, ch >> 1)
      level += 1
   }
   0
}

fn bc_gl_format(int format) int {
   if format == 131 { return 0x83F0 }
   if format == 132 { return 0x8C4C }
   if format == 133 { return 0x83F1 }
   if format == 134 { return 0x8C4D }
   if format == 137 { return 0x83F3 }
   if format == 138 { return 0x8C4F }
   if format == 139 { return 0x8DBB }
   if format == 140 { return 0x8DBC }
   if format == 141 { return 0x8DBD }
   if format == 142 { return 0x8DBE }
   if format == 143 { return 0x8E8F }
   if format == 144 { return 0x8E8E }
   if format == 145 { return 0x8E8C }
   if format == 146 { return 0x8E8D }
   0
}

fn _bc_dxgi_format(int dxgi, bool opaque) int {
   if dxgi == 71 { return opaque ? 131 : 133 }
   if dxgi == 72 { return opaque ? 132 : 134 }
   if dxgi == 77 { return 137 }
   if dxgi == 78 { return 138 }
   if dxgi == 80 { return 139 }
   if dxgi == 81 { return 140 }
   if dxgi == 83 { return 141 }
   if dxgi == 84 { return 142 }
   if dxgi == 95 { return 143 }
   if dxgi == 96 { return 144 }
   if dxgi == 98 { return 145 }
   if dxgi == 99 { return 146 }
   0
}

fn parse_bc_dds(any data, int requested_format=0) any {
   "Validates a tightly packed 2D BCn DDS; returns metadata borrowing the original bytes."
   if !(is_str(data) || is_bytes(data)) || data.len < 128 { return 0 }
   if load32(data, 0) != 0x20534444 || load32(data, 4) != 124 || load32(data, 76) != 32 { return 0 }
   if (load32(data, 8) & 0x1007) != 0x1007 || (load32(data, 80) & 4) == 0 { return 0 }
   ;; Cube faces, volumes and arrays are different image types, not 2D mips.
   if (load32(data, 112) & 0x20FE00) != 0 || load32(data, 24) > 1 { return 0 }
   def w, h = load32(data, 16), load32(data, 12)
   def levels = max(1, int(load32(data, 28)))
   def fourcc = load32(data, 84)
   mut format = 0
   mut offset = 128
   if fourcc == 0x30315844 { ;; DX10
      if data.len < 148 || load32(data, 132) != 3 || load32(data, 140) != 1 || (load32(data, 136) & 4) != 0 { return 0 }
      format = _bc_dxgi_format(load32(data, 128), (load32(data, 144) & 7) == 3)
      offset = 148
      if requested_format != 0 && format != requested_format { return 0 }
   } elif fourcc == 0x31545844 { ;; DXT1: no color-space metadata
      format = (load32(data, 80) & 1) != 0 ? 133 : 131
      if requested_format >= 131 && requested_format <= 134 { format = requested_format }
   } elif fourcc == 0x35545844 { ;; DXT5
      format = requested_format == 138 ? 138 : 137
   } elif fourcc == 0x31495441 || fourcc == 0x55344342 { format = 139 } ;; ATI1 / BC4U
   elif fourcc == 0x53344342 { format = 140 }
   elif fourcc == 0x32495441 || fourcc == 0x55354342 { format = 141 } ;; ATI2 / BC5U
   elif fourcc == 0x53354342 { format = 142 }
   if requested_format != 0 && format != requested_format { return 0 }
   def bytes = bc_mip_bytes(w, h, format, levels)
   if bytes <= 0 || data.len != offset + bytes { return 0 }
   {"width": w, "height": h, "format": format, "levels": levels, "offset": offset, "bytes": bytes}
}

fn rgba_mip_level_count(int w, int h) int {
   "Returns the number of RGBA mip levels for an image size."
   mut levels = 1
   mut cw = max(1, int(w))
   mut ch = max(1, int(h))
   while cw > 1 || ch > 1 {
      cw, ch = max(1, cw >> 1), max(1, ch >> 1)
      levels += 1
   }
   levels
}

fn rgba_mip_total_bytes(int w, int h) int {
   "Returns the total bytes needed for all packed RGBA mip levels."
   mut total = 0
   mut cw = max(1, int(w))
   mut ch = max(1, int(h))
   while cw > 0 && ch > 0 {
      total += cw * ch * 4
      if cw == 1 && ch == 1 { break }
      cw, ch = max(1, cw >> 1), max(1, ch >> 1)
   }
   total
}

fn generate_rgba_mips(ptr src_pixels, int w, int h, bool copy_single=false) any {
   "Generates packed RGBA mip levels from a source RGBA image."
   def iw, ih = int(w), int(h)
   if !src_pixels || iw <= 0 || ih <= 0 { return 0 }
   def levels = rgba_mip_level_count(iw, ih)
   if levels <= 1 {
      if !copy_single { return src_pixels }
      def single_bytes = iw * ih * 4
      def copy = malloc(single_bytes)
      if !copy { return 0 }
      memcpy(copy, src_pixels, single_bytes)
      return copy
   }
   def total = rgba_mip_total_bytes(iw, ih)
   mut dst = malloc(total)
   if !dst { return 0 }
   memcpy(dst, src_pixels, iw * ih * 4)
   mut src_off = 0
   mut dst_off = iw * ih * 4
   mut prev_w = iw
   mut prev_h = ih
   mut i = 1
   while i < levels {
      mut next_w, next_h = prev_w >> 1, prev_h >> 1
      if next_w < 1 { next_w = 1 }
      if next_h < 1 { next_h = 1 }
      mut y = 0
      while y < next_h {
         mut x = 0
         while x < next_w {
            mut sx0, sy0 = x << 1, y << 1
            if sx0 >= prev_w { sx0 = prev_w - 1 }
            if sy0 >= prev_h { sy0 = prev_h - 1 }
            mut sx1, sy1 = sx0 + 1, sy0 + 1
            if sx1 >= prev_w { sx1 = prev_w - 1 }
            if sy1 >= prev_h { sy1 = prev_h - 1 }
            def p00, p10 = src_off + (sy0 * prev_w + sx0) * 4, src_off + (sy0 * prev_w + sx1) * 4
            def p01, p11 = src_off + (sy1 * prev_w + sx0) * 4, src_off + (sy1 * prev_w + sx1) * 4
            def dp = dst_off + (y * next_w + x) * 4
            mut c = 0
            while c < 4 {
               def sum = int(load8(dst, p00 + c)) + int(load8(dst, p10 + c)) + int(load8(dst, p01 + c)) + int(load8(dst, p11 + c))
               store8(dst, (sum + 2) / 4, dp + c)
               c += 1
            }
            x += 1
         }
         y += 1
      }
      src_off = dst_off
      dst_off += next_w * next_h * 4
      prev_w, prev_h = next_w, next_h
      i += 1
   }
   dst
}

fn resize(dict img, int new_w, int new_h) any {
   "Resizes an image dictionary using bilinear interpolation."
   if !is_dict(img) { return 0 }
   def w, h = img.get("width"), img.get("height")
   def pixels = img.get("data")
   def new_pixels = malloc(new_w * new_h * 4)
   if !new_pixels { return 0 }
   def x_ratio, y_ratio = float(w - 1) / float(new_w), float(h - 1) / float(new_h)
   mut y = 0
   while y < new_h {
      mut x = 0
      while x < new_w {
         def px, py = float(x) * x_ratio, float(y) * y_ratio
         def x_l, x_h = int(floor(px)), int(ceil(px))
         def y_l, y_h = int(floor(py)), int(ceil(py))
         def x_weight, y_weight = px - float(x_l), py - float(y_l)
         mut c = 0
         while c < 4 {
            def a, b = float(load8(pixels, (y_l * w + x_l) * 4 + c)), float(load8(pixels, (y_l * w + x_h) * 4 + c))
            def d, e = float(load8(pixels, (y_h * w + x_l) * 4 + c)), float(load8(pixels, (y_h * w + x_h) * 4 + c))
            def val = a * (1 - x_weight) * (1 - y_weight) +
            b * x_weight * (1 - y_weight) +
            d * y_weight * (1 - x_weight) +
            e * x_weight * y_weight
            store8(new_pixels, int(val), (y * new_w + x) * 4 + c)
            c += 1
         }
         x += 1
      }
      y += 1
   }
   return {"data": new_pixels, "width": new_w, "height": new_h, "channels": 4}
}

def RECT_PACK_HEURISTIC_BL = 0
def RECT_PACK_HEURISTIC_BF = 1

fn _node_new(list nodes, any x, any y, any nxt) int {
   def d = [x, y, nxt]
   def idx = nodes.len
   nodes = nodes.append(d)
   idx
}

fn _nx(list nodes, any idx) any { nodes.get(idx).get(0) }

fn _ny(list nodes, any idx) any { nodes.get(idx).get(1) }

fn _nn(list nodes, any idx) any { nodes.get(idx).get(2) }

fn _set_nxt(list nodes, any idx, any v) any { nodes.get(idx).set(2, v) }

fn _set_x(list nodes, any idx, any v) any { nodes.get(idx).set(0, v) }

fn rect_pack_init(any width, any height, any heuristic=0) dict {
   "Creates a new texture-atlas rect-pack context for a bin of `width` x `height`."
   def nodes = list(width + 4)
   _node_new(nodes, 0,     0,        1)
   _node_new(nodes, width, 0x3FFFFFFF, -1)
   return {
      "w": width,
      "h": height,
      "heur": heuristic,
      "nodes": nodes,
      "active": 0,
      "free": -1,
      "align": 1
   }
}

fn _skyline_find_min_y(list nodes, any first_idx, any x0, any width) list {
   def x1 = x0 + width
   mut node_idx = first_idx
   mut min_y = 0
   mut waste = 0
   mut visited_w = 0
   while _nx(nodes, node_idx) < x1 {
      def ny = _ny(nodes, node_idx)
      def nn_idx = _nn(nodes, node_idx)
      def nx2 = _nx(nodes, nn_idx)
      if ny > min_y {
         waste += visited_w * (ny - min_y)
         min_y = ny
         if _nx(nodes, node_idx) < x0 { visited_w += nx2 - x0 } else { visited_w += nx2 - _nx(nodes, node_idx) }
      } else {
         mut under_w = nx2 - _nx(nodes, node_idx)
         if under_w + visited_w > width { under_w = width - visited_w }
         waste += under_w * (min_y - ny)
         visited_w += under_w
      }
      node_idx = nn_idx
   }
   [min_y, waste]
}

fn _skyline_find_best_pos(dict ctx, any w, any h) list {
   def nodes  = ctx.get("nodes")
   def cw     = ctx.get("w")
   def ch     = ctx.get("h")
   def heur   = ctx.get("heur")
   def align  = ctx.get("align")
   mut aw = (w + align - 1)
   aw -= (aw % align)
   if aw > cw || h > ch { return [0, 0, 0, -1] }
   mut best_waste = 0x3FFFFFFF
   mut best_x = 0
   mut best_y = 0x3FFFFFFF
   mut best_prev = -2
   mut prev_idx = -1
   mut node_idx = ctx.get("active")
   while _nx(nodes, node_idx) + aw <= cw {
      def res = _skyline_find_min_y(nodes, node_idx, _nx(nodes, node_idx), aw)
      def y   = res.get(0)
      def wst = res.get(1)
      if heur == RECT_PACK_HEURISTIC_BL {
         if y < best_y {
            best_y    = y
            best_prev = prev_idx
            best_x    = _nx(nodes, node_idx)
         }
      } else {
         if y + h <= ch {
            if y < best_y || (y == best_y && wst < best_waste) {
               best_y    = y
               best_waste = wst
               best_prev = prev_idx
               best_x    = _nx(nodes, node_idx)
            }
         }
      }
      prev_idx = node_idx
      node_idx = _nn(nodes, node_idx)
   }
   if heur == RECT_PACK_HEURISTIC_BF {
      mut tail_idx = ctx.get("active")
      mut pv2 = -1
      mut nd2 = ctx.get("active")
      while _nx(nodes, tail_idx) < aw { tail_idx = _nn(nodes, tail_idx) }
      while tail_idx != -1 {
         def xpos = _nx(nodes, tail_idx) - aw
         if xpos < 0 { tail_idx = _nn(nodes, tail_idx) }
         while _nx(nodes, _nn(nodes, nd2)) <= xpos {
            pv2 = nd2
            nd2 = _nn(nodes, nd2)
         }
         def res = _skyline_find_min_y(nodes, nd2, xpos, aw)
         def y   = res.get(0)
         def wst = res.get(1)
         if y + h <= ch && y <= best_y {
            if y < best_y || wst < best_waste || (wst == best_waste && xpos < best_x) {
               best_x, best_y = xpos, y
               best_waste = wst
               best_prev = pv2
            }
         }
         tail_idx = _nn(nodes, tail_idx)
      }
   }
   if best_prev == -2 { return [0, 0, 0, -1] }
   [1, best_x, best_y, best_prev]
}

fn _skyline_pack_one(dict ctx, any w, any h) list {
   def nodes   = ctx.get("nodes")
   def ch      = ctx.get("h")
   def align   = ctx.get("align")
   mut aw = (w + align - 1)
   aw -= (aw % align)
   def res = _skyline_find_best_pos(ctx, w, h)
   def found   = res.get(0)
   def rx      = res.get(1)
   def ry      = res.get(2)
   def prev_idx = res.get(3)
   if !found || ry + h > ch { return [0, 0, 0] }
   def new_idx = _node_new(nodes, rx, ry + h, -1)
   def active = ctx.get("active")
   def cur_idx = (prev_idx == -1) ? active : _nn(nodes, prev_idx)
   if _nx(nodes, cur_idx) < rx {
      def after = _nn(nodes, cur_idx)
      _set_nxt(nodes, cur_idx, new_idx)
      _set_nxt(nodes, new_idx, after)
      mut scan = after
      while scan != -1 && _nn(nodes, scan) != -1 && _nx(nodes, _nn(nodes, scan)) <= rx + aw {
         def next = _nn(nodes, scan)
         scan = next
      }
      _set_nxt(nodes, new_idx, scan)
   } else {
      if prev_idx == -1 { ctx.set("active", new_idx) } else { _set_nxt(nodes, prev_idx, new_idx) }
      _set_nxt(nodes, new_idx, cur_idx)
      mut scan = cur_idx
      while scan != -1 && _nn(nodes, scan) != -1 && _nx(nodes, _nn(nodes, scan)) <= rx + aw { scan = _nn(nodes, scan) }
      _set_nxt(nodes, new_idx, scan)
      if scan != -1 && _nx(nodes, scan) < rx + aw { _set_x(nodes, scan, rx + aw) }
   }
   [1, rx, ry]
}

fn _sort_by_height(list rects) any {
   def n = rects.len
   mut i = 1
   while i < n {
      def key = rects.get(i)
      def kh = key.get("h")
      def kw = key.get("w")
      mut j = i - 1
      while j >= 0 {
         def rj = rects.get(j)
         def rjh = rj.get("h")
         def rjw = rj.get("w")
         if rjh > kh || (rjh == kh && rjw >= kw) { break }
         rects.set(j + 1, rj)
         j -= 1
      }
      rects.set(j + 1, key)
      i += 1
   }
}

fn rect_pack(dict ctx, list rects) int {
   "Packs texture-atlas rect dicts {id, w, h} into ctx. Sets x, y, packed on each."
   def n = rects.len
   mut i = 0
   while i < n {
      rects.get(i).set("_ord", i)
      i += 1
   }
   _sort_by_height(rects)
   mut all_packed = 1
   i = 0
   while i < n {
      mut r  = rects.get(i)
      def rw = r.get("w")
      def rh = r.get("h")
      if rw == 0 || rh == 0 {
         r.set("x", 0)
         r.set("y", 0)
         r.set("packed", 1)
      } else {
         def res = _skyline_pack_one(ctx, rw, rh)
         if res.get(0) {
            r.set("x", res.get(1))
            r.set("y", res.get(2))
            r.set("packed", 1)
         } else {
            r.set("x", 0)
            r.set("y", 0)
            r.set("packed", 0)
            all_packed = 0
         }
      }
      i += 1
   }
   mut sorted = list(n)
   i = 0
   while i < n { sorted = sorted.append(0) i += 1 }
   i = 0
   while i < n {
      def r = rects.get(i)
      sorted.set(r.get("_ord"), r)
      i += 1
   }
   i = 0
   while i < n { rects.set(i, sorted.get(i)) i += 1 }
   all_packed
}

@jit
fn _v3_norm(any v) list {
   def x = float(v.get(0, 0.0))
   def y = float(v.get(1, 0.0))
   def z = float(v.get(2, 0.0))
   def l = sqrt(x * x + y * y + z * z)
   if l <= 0.000000001 { return [0.0, 0.0, 0.0] }
   [x / l, y / l, z / l]
}

@jit
fn _v3_dot(any a, any b) f64 {
   float(a.get(0, 0.0)) * float(b.get(0, 0.0)) +
   float(a.get(1, 0.0)) * float(b.get(1, 0.0)) +
   float(a.get(2, 0.0)) * float(b.get(2, 0.0))
}

@jit
fn _v3_cross(any a, any b) list {
   def ax, ay = float(a.get(0, 0.0)), float(a.get(1, 0.0))
   def az = float(a.get(2, 0.0))
   def bx, by = float(b.get(0, 0.0)), float(b.get(1, 0.0))
   def bz = float(b.get(2, 0.0))
   [ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx]
}

@jit
fn _srgb_to_linear_chan_f64(f64 c) f64 {
   if c <= 0.04045 { return c / 12.92 }
   float(__flt_pow((c + 0.055) / 1.055, 2.4))
}

@jit
fn srgb_to_linear_chan(any x) f64 {
   "Converts a normalized sRGB channel to linear."
   _srgb_to_linear_chan_f64(clamp(float(x), 0.0, 1.0))
}

@jit
fn _linear_to_srgb_chan_f64(f64 c) f64 {
   ;; `c != c` is the NaN test on a typed float; is_nan() boxes its argument.
   if c != c { c = 0.0 }
   if c < 0.0 { c = 0.0 } elif c > 1.0 { c = 1.0 }
   if c <= 0.0031308 { return c * 12.92 }
   1.055 * float(__flt_pow(c, 1.0 / 2.4)) - 0.055
}

@jit
fn linear_to_srgb_chan(any x) f64 {
   "Converts a normalized linear channel to sRGB."
   _linear_to_srgb_chan_f64(float(x))
}

@jit
fn _linear_to_srgb_u8_f64(f64 x) int {
   def f64 y = _linear_to_srgb_chan_f64(x)
   if y != y { return 0 }
   clamp(int(y * 255.0 + 0.5), 0, 255)
}

@jit
fn linear_to_srgb_u8(any x) int {
   "Converts a normalized linear channel to an 8-bit sRGB channel."
   _linear_to_srgb_u8_f64(float(x))
}

@jit
fn _texel_linear(any data, int i) f64 {
   _srgb_to_linear_chan_f64(float(load8(data, i) & 255) / 255.0)
}

fn image_sample_linear_rgb_uv(any im, any u, any v) list {
   "Samples an RGBA image dictionary in linear RGB using wrapped U and clamped V."
   if !is_dict(im) { return [0.0, 0.0, 0.0] }
   def data = im.get("data", 0)
   def w = int(im.get("width", 0))
   def h = int(im.get("height", 0))
   if !data || !is_str(data) || w <= 0 || h <= 0 { return [0.0, 0.0, 0.0] }
   def f64 uu = float(u) - float(floor(float(u)))
   def f64 vv = float(clamp(float(v), 0.0, 1.0))
   def f64 fx = uu * float(w) - 0.5
   def f64 fy = vv * float(h) - 0.5
   mut int x0 = int(floor(fx))
   mut int y0 = int(floor(fy))
   mut int x1 = x0 + 1
   mut int y1 = y0 + 1
   def f64 tx = fx - float(x0)
   def f64 ty = fy - float(y0)
   while x0 < 0 { x0 += w }
   while x1 < 0 { x1 += w }
   x0, x1 = x0 % w, x1 % w
   if y0 < 0 { y0 = 0 }
   if y1 < 0 { y1 = 0 }
   if y0 >= h { y0 = h - 1 }
   if y1 >= h { y1 = h - 1 }
   def int i00 = ((y0 * w) + x0) * 4
   def int i10 = ((y0 * w) + x1) * 4
   def int i01 = ((y1 * w) + x0) * 4
   def int i11 = ((y1 * w) + x1) * 4
   ;; Scalar bilinear blend per channel. The previous version built and
   ;; indexed small f64 lists and returned near-zero colour for bright texels.
   def f64 w00 = (1.0 - tx) * (1.0 - ty)
   def f64 w10 = tx * (1.0 - ty)
   def f64 w01 = (1.0 - tx) * ty
   def f64 w11 = tx * ty
   def f64 r = _texel_linear(data, i00) * w00 + _texel_linear(data, i10) * w10 + _texel_linear(data, i01) * w01 + _texel_linear(data, i11) * w11
   def f64 g = _texel_linear(data, i00 + 1) * w00 + _texel_linear(data, i10 + 1) * w10 + _texel_linear(data, i01 + 1) * w01 + _texel_linear(data, i11 + 1) * w11
   def f64 b = _texel_linear(data, i00 + 2) * w00 + _texel_linear(data, i10 + 2) * w10 + _texel_linear(data, i01 + 2) * w01 + _texel_linear(data, i11 + 2) * w11
   [r, g, b]
}

@jit
fn env_dir_to_uv(any d) list {
   "Converts a direction vector to equirectangular UV coordinates."
   def n = _v3_norm(d)
   def x = float(n.get(0, 0.0))
   def y, z = float(n.get(1, 0.0)), float(n.get(2, 0.0))
   def u_raw = 0.5 + atan2(x, 0.0 - z) / 6.283185307179586
   def v = clamp(0.5 - asin(clamp(y, -1.0, 1.0)) / 3.141592653589793, 0.00001, 0.99999)
   [u_raw - floor(u_raw), v]
}

@jit
fn _radical_inverse_vdc32(any bits0) f64 {
   mut bits = int(bits0)
   bits = ((bits << 16) | ((bits >> 16) & 0xffff)) & 0xffffffff
   bits = (((bits & 0x55555555) << 1) | ((bits & 0xaaaaaaaa) >> 1)) & 0xffffffff
   bits = (((bits & 0x33333333) << 2) | ((bits & 0xcccccccc) >> 2)) & 0xffffffff
   bits = (((bits & 0x0f0f0f) << 4) | ((bits & 0xf0f0f0) >> 4)) & 0xffffffff
   bits = (((bits & 0x00ff00ff) << 8) | ((bits & 0xff00ff00) >> 8)) & 0xffffffff
   float(bits) * 2.3283064365386963e-10
}

@jit
fn _importance_sample_ggx(any xi_x, any xi_y, any roughness, any N) list {
   def a = roughness * roughness
   def a2 = a * a
   def phi = 6.283185307179586 * xi_x
   def cos_theta = sqrt((1.0 - xi_y) / max(1.0 + (a2 - 1.0) * xi_y, 1e-6))
   def sin_theta = sqrt(max(1.0 - cos_theta * cos_theta, 0.0))
   def H = [cos(phi) * sin_theta, sin(phi) * sin_theta, cos_theta]
   def Nz = float(N.get(2, 0.0))
   def up = (abs(Nz) < 0.999) ? [0.0, 0.0, 1.0] : [1.0, 0.0, 0.0]
   def tangent = _v3_norm(_v3_cross(up, N))
   def bitangent = _v3_cross(N, tangent)
   _v3_norm([
         tangent.get(0, 0.0) * H.get(0, 0.0) + bitangent.get(0, 0.0) * H.get(1, 0.0) + float(N.get(0, 0.0)) * H.get(2, 0.0),
         tangent.get(1, 0.0) * H.get(0, 0.0) + bitangent.get(1, 0.0) * H.get(1, 0.0) + float(N.get(1, 0.0)) * H.get(2, 0.0),
         tangent.get(2, 0.0) * H.get(0, 0.0) + bitangent.get(2, 0.0) * H.get(1, 0.0) + float(N.get(2, 0.0)) * H.get(2, 0.0)
      ])
}

fn _lin_bilerp(ptr lin, int p00, int p10, int p01, int p11, f64 w00, f64 w10, f64 w01, f64 w11) f64 {
   def f64 a = float(load64_f64(lin, p00))
   def f64 b = float(load64_f64(lin, p10))
   def f64 c = float(load64_f64(lin, p01))
   def f64 d = float(load64_f64(lin, p11))
   a * w00 + b * w10 + c * w01 + d * w11
}

fn generate_spec_env_slab(any im, int base_w=256) any {
   "Generates a packed specular environment mip slab from an equirectangular RGBA image.
   Each level is GGX-prefiltered for its roughness. The source is linearised
   once and the tangent-space sample set is built once per level, so the inner
   loop is plain arithmetic with no list, dict, or box allocation."
   if !is_dict(im) { return 0 }
   def src_w, src_h = int(im.get("width", 0)), int(im.get("height", 0))
   def data = im.get("data", 0)
   if src_w <= 0 || src_h <= 0 || !data || !is_str(data) { return 0 }
   mut w0 = clamp(int(base_w), 64, 512)
   if w0 > src_w { w0 = src_w }
   def h0 = max(1, w0 / 2)
   mut levels = 1
   mut tw = w0
   mut th = h0
   mut total = 0
   while true {
      total += tw * th * 4
      if tw <= 1 && th <= 1 { break }
      tw, th = max(1, tw >> 1), max(1, th >> 1)
      levels += 1
   }
   def slab = malloc(total)
   if !slab { return 0 }
   ;; Linear RGB of the source, 3 f64 per texel.
   def lut = malloc(256 * 8)
   def lin = malloc(src_w * src_h * 24)
   def samples = malloc(64 * 24)
   if !lut || !lin || !samples {
      free(slab)
      if lut { free(lut) }
      if lin { free(lin) }
      if samples { free(samples) }
      return 0
   }
   mut li = 0
   while li < 256 {
      store64_f64(lut, _srgb_to_linear_chan_f64(float(li) / 255.0), li * 8)
      li += 1
   }
   def int texels = src_w * src_h
   mut ti = 0
   while ti < texels {
      def int sp = ti * 4
      def int dp = ti * 24
      store64_f64(lin, float(load64_f64(lut, (load8(data, sp) & 255) * 8)), dp)
      store64_f64(lin, float(load64_f64(lut, (load8(data, sp + 1) & 255) * 8)), dp + 8)
      store64_f64(lin, float(load64_f64(lut, (load8(data, sp + 2) & 255) * 8)), dp + 16)
      ti += 1
   }
   def f64 fsw, fsh = float(src_w), float(src_h)
   mut off = 0
   mut level = 0
   while level < levels {
      def w, h = max(1, w0 >> level), max(1, h0 >> level)
      def f64 roughness = (levels > 1) ? float(level) / float(levels - 1) : 0.0
      mut sample_count = 1
      if level > 0 {
         if roughness < 0.15 { sample_count = 64 }
         elif roughness < 0.5 { sample_count = 32 }
         else { sample_count = 16 }
      }
      ;; GGX half vectors in tangent space depend only on the level.
      def f64 a = roughness * roughness
      def f64 a2 = a * a
      mut si = 0
      while si < sample_count {
         def f64 xi_x = float(si) / float(sample_count)
         def f64 xi_y = _radical_inverse_vdc32(si)
         def f64 phi_s = 6.283185307179586 * xi_x
         def f64 cos_t = float(sqrt((1.0 - xi_y) / max(1.0 + (a2 - 1.0) * xi_y, 1e-6)))
         def f64 sin_t = float(sqrt(max(1.0 - cos_t * cos_t, 0.0)))
         store64_f64(samples, float(cos(phi_s)) * sin_t, si * 24)
         store64_f64(samples, float(sin(phi_s)) * sin_t, si * 24 + 8)
         store64_f64(samples, cos_t, si * 24 + 16)
         si += 1
      }
      mut y = 0
      while y < h {
         def f64 vv = (float(y) + 0.5) / float(h)
         def f64 elev = (0.5 - vv) * 3.141592653589793
         def f64 sin_e = float(sin(elev))
         def f64 cos_e = float(cos(elev))
         mut x = 0
         while x < w {
            def f64 uu = (float(x) + 0.5) / float(w)
            def f64 phi = (uu - 0.5) * 6.283185307179586
            ;; N is unit length by construction.
            def f64 nx = cos_e * float(cos(phi))
            def f64 ny = sin_e
            def f64 nz = cos_e * float(sin(phi))
            ;; Tangent frame: up x N, then N x tangent (as the reference does).
            mut f64 ux, uy, uz = 0.0, 0.0, 1.0
            if float(abs(nz)) >= 0.999 { ux, uy, uz = 1.0, 0.0, 0.0 }
            mut f64 tx = uy * nz - uz * ny
            mut f64 ty = uz * nx - ux * nz
            mut f64 tz = ux * ny - uy * nx
            def f64 tl = float(sqrt(tx * tx + ty * ty + tz * tz))
            if tl > 0.0 { tx, ty, tz = tx / tl, ty / tl, tz / tl }
            def f64 bx = ny * tz - nz * ty
            def f64 by = nz * tx - nx * tz
            def f64 bz = nx * ty - ny * tx
            mut f64 c0, c1, c2, weight = 0.0, 0.0, 0.0, 0.0
            mut s = 0
            while s < sample_count {
               mut f64 lx, ly, lz = nx, ny, nz
               mut f64 nol = 1.0
               if sample_count > 1 {
                  def f64 hx0 = float(load64_f64(samples, s * 24))
                  def f64 hy0 = float(load64_f64(samples, s * 24 + 8))
                  def f64 hz0 = float(load64_f64(samples, s * 24 + 16))
                  mut f64 hx = tx * hx0 + bx * hy0 + nx * hz0
                  mut f64 hy = ty * hx0 + by * hy0 + ny * hz0
                  mut f64 hz = tz * hx0 + bz * hy0 + nz * hz0
                  def f64 hl = float(sqrt(hx * hx + hy * hy + hz * hz))
                  if hl > 0.0 { hx, hy, hz = hx / hl, hy / hl, hz / hl }
                  def f64 voh = float(max(nx * hx + ny * hy + nz * hz, 0.0))
                  lx = 2.0 * voh * hx - nx
                  ly = 2.0 * voh * hy - ny
                  lz = 2.0 * voh * hz - nz
                  def f64 ll = float(sqrt(lx * lx + ly * ly + lz * lz))
                  if ll > 0.0 { lx, ly, lz = lx / ll, ly / ll, lz / ll }
                  nol = float(max(nx * lx + ny * ly + nz * lz, 0.0))
               }
               if nol > 0.0 {
                  ;; Direction to equirectangular UV, then bilinear fetch.
                  def f64 u_raw = 0.5 + float(atan2(lx, 0.0 - lz)) / 6.283185307179586
                  def f64 su = u_raw - float(floor(u_raw))
                  def f64 sv = float(clamp(0.5 - float(asin(float(clamp(ly, -1.0, 1.0)))) / 3.141592653589793, 0.00001, 0.99999))
                  def f64 fx = su * fsw - 0.5
                  def f64 fy = sv * fsh - 0.5
                  mut int x0 = int(floor(fx))
                  mut int y0 = int(floor(fy))
                  def f64 wx = fx - float(x0)
                  def f64 wy = fy - float(y0)
                  mut int x1 = x0 + 1
                  mut int y1 = y0 + 1
                  while x0 < 0 { x0 += src_w }
                  while x1 < 0 { x1 += src_w }
                  x0, x1 = x0 % src_w, x1 % src_w
                  if y0 < 0 { y0 = 0 }
                  if y1 < 0 { y1 = 0 }
                  if y0 >= src_h { y0 = src_h - 1 }
                  if y1 >= src_h { y1 = src_h - 1 }
                  def int p00 = (y0 * src_w + x0) * 24
                  def int p10 = (y0 * src_w + x1) * 24
                  def int p01 = (y1 * src_w + x0) * 24
                  def int p11 = (y1 * src_w + x1) * 24
                  def f64 w00 = (1.0 - wx) * (1.0 - wy)
                  def f64 w10 = wx * (1.0 - wy)
                  def f64 w01 = (1.0 - wx) * wy
                  def f64 w11 = wx * wy
                  c0 += _lin_bilerp(lin, p00, p10, p01, p11, w00, w10, w01, w11) * nol
                  c1 += _lin_bilerp(lin, p00 + 8, p10 + 8, p01 + 8, p11 + 8, w00, w10, w01, w11) * nol
                  c2 += _lin_bilerp(lin, p00 + 16, p10 + 16, p01 + 16, p11 + 16, w00, w10, w01, w11) * nol
                  weight += nol
               }
               s += 1
            }
            if weight > 0.0 {
               c0, c1, c2 = c0 / weight, c1 / weight, c2 / weight
            }
            def dp = off + ((y * w) + x) * 4
            store8(slab, _linear_to_srgb_u8_f64(c0), dp + 0)
            store8(slab, _linear_to_srgb_u8_f64(c1), dp + 1)
            store8(slab, _linear_to_srgb_u8_f64(c2), dp + 2)
            store8(slab, 255, dp + 3)
            x += 1
         }
         y += 1
      }
      off += w * h * 4
      level += 1
   }
   free(lut)
   free(lin)
   free(samples)
   mut out = dict(8)
   out["pixels"] = slab
   out["width"] = w0
   out["height"] = h0
   out["levels"] = levels
   out["bytes"] = total
   out
}

fn _rgba_image_result(any pixels, int w, int h) dict {
   mut out = dict(8)
   out["data"] = init_str(pixels, w * h * 4)
   out["width"] = w
   out["height"] = h
   out["channels"] = 4
   out
}

fn generate_env_image(int kind=0, int w=1024, int h=512) any {
   "Generates a procedural RGBA environment image."
   ;; Every local in the pixel loop is typed: untyped multi-assignments made
   ;; each step a boxed dynamic operation (about 120 ms for a 256x128 image,
   ;; paid on the first frame of a scene that wants a generated environment).
   def int iw = max(1, int(w))
   def int ih = max(1, int(h))
   def pixels = malloc(iw * ih * 4)
   if !pixels { return 0 }
   def f64 fw = float(iw)
   def f64 fh = float(ih)
   mut int y = 0
   while y < ih {
      def f64 v = (float(y) + 0.5) / fh
      def f64 elev = (0.5 - v) * 3.141592653589793
      def f64 dy = sin(elev)
      def f64 sky_t = clamp(dy * 0.5 + 0.5, 0.0, 1.0)
      def f64 top_t = clamp(dy, 0.0, 1.0)
      def f64 floor_t = clamp(-dy, 0.0, 1.0)
      def int row = y * iw * 4
      mut int x = 0
      while x < iw {
         def f64 u = (float(x) + 0.5) / fw
         mut f64 c0 = 0.0
         mut f64 c1 = 0.0
         mut f64 c2 = 0.0
         if kind == 0 {
            c0 = (0.58 * (1.0 - sky_t)) + ((0.78 + 0.035 * top_t) * sky_t)
            c1 = (0.60 * (1.0 - sky_t)) + ((0.80 + 0.036 * top_t) * sky_t)
            c2 = (0.66 * (1.0 - sky_t)) + ((0.86 + 0.040 * top_t) * sky_t)
            def f64 key1_dx = (u - 0.74) / 0.055
            def f64 key1_dy = (v - 0.27) / 0.085
            def f64 key1 = exp(-(key1_dx * key1_dx + key1_dy * key1_dy))
            def f64 key2_dx = (u - 0.28) / 0.070
            def f64 key2_dy = (v - 0.30) / 0.095
            def f64 key2 = exp(-(key2_dx * key2_dx + key2_dy * key2_dy))
            def f64 top_dy = (v - 0.17) / 0.040
            def f64 top_dx = (u - 0.50) / 0.32
            def f64 top_dx2 = top_dx * top_dx
            def f64 top_strip = exp(-(top_dy * top_dy)) * exp(-(top_dx2 * top_dx2 * top_dx2))
            def f64 horizon_dy = (v - 0.50) / 0.11
            def f64 horizon = exp(-(horizon_dy * horizon_dy)) * 0.012
            c0 += key1 * 0.10 + key2 * 0.08 + top_strip * 0.034 + horizon
            c1 += key1 * 0.10 + key2 * 0.08 + top_strip * 0.034 + horizon
            c2 += key1 * 0.11 + key2 * 0.09 + top_strip * 0.038 + horizon
         } elif kind == 4 {
            ;; Low-frequency daylight for reflection and diffuse lighting.
            ;; Keep the lower hemisphere dim to preserve contact contrast.
            def f64 up = sqrt(top_t)
            def f64 down = sqrt(floor_t)
            c0 = 0.34 - 0.25*up - 0.285*down
            c1 = 0.42 - 0.22*up - 0.365*down
            c2 = 0.49 - 0.11*up - 0.435*down
         } elif kind == 1 {
            c0 = 0.70 + 0.15 * top_t - 0.08 * floor_t
            c1 = 0.66 + 0.14 * top_t - 0.07 * floor_t
            c2 = 0.74 + 0.16 * top_t - 0.04 * floor_t
            def f64 broad1_dx = (u - 0.72) / 0.18
            def f64 broad1_dy = (v - 0.24) / 0.16
            def f64 broad1 = exp(-(broad1_dx * broad1_dx + broad1_dy * broad1_dy))
            def f64 broad2_dx = (u - 0.28) / 0.18
            def f64 broad2_dy = (v - 0.30) / 0.18
            def f64 broad2 = exp(-(broad2_dx * broad2_dx + broad2_dy * broad2_dy))
            def f64 top_dy = (v - 0.16) / 0.040
            def f64 top_dx = (u - 0.50) / 0.34
            def f64 top_dx2 = top_dx * top_dx
            def f64 top_strip = exp(-(top_dy * top_dy)) * exp(-(top_dx2 * top_dx2 * top_dx2))
            def f64 horizon_dy = (v - 0.56) / 0.14
            def f64 horizon = exp(-(horizon_dy * horizon_dy))
            def f64 floor_dy = (v - 0.82) / 0.16
            def f64 warm_floor = exp(-(floor_dy * floor_dy))
            c0 += broad1 * 0.16 + broad2 * 0.12 + top_strip * 0.08 + horizon * 0.06 + warm_floor * 0.05
            c1 += broad1 * 0.12 + broad2 * 0.10 + top_strip * 0.06 + horizon * 0.04 + warm_floor * 0.03
            c2 += broad1 * 0.18 + broad2 * 0.16 + top_strip * 0.10 + horizon * 0.08 + warm_floor * 0.05
         } elif kind == 2 {
            mut f64 l = 0.30 + 0.42 * top_t + 0.02 * floor_t
            def f64 key_left_dx = (u - 0.22) / 0.090
            def f64 key_left_dy = (v - 0.23) / 0.085
            def f64 key_left = exp(-(key_left_dx * key_left_dx + key_left_dy * key_left_dy))
            def f64 key_right_dx = (u - 0.78) / 0.095
            def f64 key_right_dy = (v - 0.24) / 0.090
            def f64 key_right = exp(-(key_right_dx * key_right_dx + key_right_dy * key_right_dy))
            def f64 top_dy = (v - 0.15) / 0.070
            def f64 top_dx = (u - 0.50) / 0.42
            def f64 top_dx2 = top_dx * top_dx
            def f64 top_strip = exp(-(top_dy * top_dy)) * exp(-(top_dx2 * top_dx2))
            def f64 mid_dy = (v - 0.44) / 0.16
            def f64 mid_dx = (u - 0.50) / 0.36
            def f64 mid_dx2 = mid_dx * mid_dx
            def f64 mid_soft = exp(-(mid_dy * mid_dy)) * exp(-(mid_dx2 * mid_dx2))
            def f64 floor_dy = (v - 0.82) / 0.18
            def f64 floor_soft = exp(-(floor_dy * floor_dy))
            def f64 center_shadow_x = max(abs((u - 0.50) / 0.25), abs((v - 0.63) / 0.30))
            def f64 center_shadow_x2 = center_shadow_x * center_shadow_x
            def f64 center_shadow = exp(-(center_shadow_x2 * center_shadow_x2))
            l += key_left * 1.05 + key_right * 1.00 + top_strip * 0.24 + mid_soft * 0.10 + floor_soft * 0.035
            l -= center_shadow * 0.035
            l = max(l, 0.075)
            def f64 warm = key_left * 0.035 + floor_t * 0.018
            def f64 cool = key_right * 0.025 + top_t * 0.020
            c0 = l * 1.01 + warm
            c1 = l * 1.00
            c2 = l * 1.02 + cool
         } else {
            c0 = 0.18 + 0.08 * sky_t - 0.02 * floor_t
            c1 = 0.18 + 0.08 * sky_t - 0.02 * floor_t
            c2 = 0.20 + 0.09 * sky_t - 0.02 * floor_t
            def f64 soft1_dx = (u - 0.24) / 0.060
            def f64 soft1_dy = (v - 0.23) / 0.055
            def f64 soft1 = exp(-(soft1_dx * soft1_dx + soft1_dy * soft1_dy))
            def f64 soft2_dx = (u - 0.76) / 0.060
            def f64 soft2_dy = (v - 0.23) / 0.055
            def f64 soft2 = exp(-(soft2_dx * soft2_dx + soft2_dy * soft2_dy))
            def f64 fill_dx = (u - 0.50) / 0.20
            def f64 fill_dy = (v - 0.19) / 0.08
            def f64 fill = exp(-(fill_dx * fill_dx + fill_dy * fill_dy))
            def f64 warm_dx = (u - 0.50) / 0.30
            def f64 warm_dy = (v - 0.74) / 0.16
            def f64 warm = exp(-(warm_dx * warm_dx + warm_dy * warm_dy))
            def f64 horizon_dy = (v - 0.50) / 0.090
            def f64 horizon = exp(-(horizon_dy * horizon_dy))
            c0 += soft1 * 1.14 + soft2 * 1.14 + fill * 0.30 + warm * 0.04 + horizon * 0.03
            c1 += soft1 * 1.14 + soft2 * 1.14 + fill * 0.30 + warm * 0.04 + horizon * 0.03
            c2 += soft1 * 1.16 + soft2 * 1.16 + fill * 0.31 + warm * 0.03 + horizon * 0.04
         }
         def int p = row + x * 4
         store8(pixels, _linear_to_srgb_u8_f64(c0), p + 0)
         store8(pixels, _linear_to_srgb_u8_f64(c1), p + 1)
         store8(pixels, _linear_to_srgb_u8_f64(c2), p + 2)
         store8(pixels, 255, p + 3)
         x += 1
      }
      y += 1
   }
   _rgba_image_result(pixels, iw, ih)
}

fn generate_neutral_env_image(int w=1024, int h=512) any { generate_env_image(0, w, h) }

fn generate_compare_visible_env_image(int w=1024, int h=512) any { generate_env_image(1, w, h) }

fn generate_compare_reflect_env_image(int w=1024, int h=512) any { generate_env_image(2, w, h) }

fn generate_studio_env_image(int w=1024, int h=512) any { generate_env_image(3, w, h) }

fn scene_prefers_studio_env(any name) bool { render_env.scene_prefers_studio_env(name) }

fn scene_prefers_neutral_env(any name) bool { render_env.scene_prefers_neutral_env(name) }

fn scene_prefers_compare_reflect_env(any name) bool { render_env.scene_prefers_compare_reflect_env(name) }

fn scene_prefers_compare_visible_env(any name) bool { render_env.scene_prefers_compare_visible_env(name) }

fn scene_prefers_optical_spec_env(any name) bool { render_env.scene_prefers_optical_spec_env(name) }

fn scene_prefers_black_visible_env(any name) bool { render_env.scene_prefers_black_visible_env(name) }

fn scene_prefers_gray_proof_bg(any name) bool { render_env.scene_prefers_gray_proof_bg(name) }

fn tex_job_make(int index, any uri, any mime="", any sampler=0, int material=-1, any slot="") dict {
   "Creates a texture decode/upload planning job."
   def j = {
      "index": int(index), "uri": to_str(uri), "mime": to_str(mime),
      "sampler": sampler, "material": int(material), "slot": to_str(slot)
   }
   j
}

fn tex_job_queue_make() dict {
   "Creates an in-memory texture job queue."
   def q = {"head": 0, "items": list(0)}
   q
}

fn tex_job_queue_push(any q, any job) dict {
   "Pushes a texture job into a queue."
   if !is_dict(q) { q = tex_job_queue_make() }
   def items = q.get("items", [])
   q["items"] = items.append(job)
   q
}

fn tex_job_queue_pop(any q) any {
   "Pops the next texture job from a queue."
   if !is_dict(q) { return 0 }
   def items = q.get("items", [])
   mut head = int(q.get("head", 0))
   if !is_list(items) || head >= items.len { return 0 }
   def job = items.get(head, 0)
   q["head"] = head + 1
   job
}

fn tex_job_result_make(any job, int width, int height, any rgba_or_mips, bool ok=true, any err="") dict {
   "Creates a texture job result record."
   def r = {
      "job": job, "ok": ok ? true : false, "error": to_str(err),
      "width": int(width), "height": int(height), "pixels": rgba_or_mips
   }
   r
}

fn tex_job_cache_key(any uri, any mime="", int flags=0) str {
   "Builds a stable cache key for a decoded texture job."
   "ntex_" + to_str(hash.fnv1a(to_str(uri) + "|" + to_str(mime) + "|" + to_str(flags)))
}

fn tex_job_worker_plan(int worker_count=4) dict {
   "Describes how texture decode jobs should be split from renderer upload work."
   def p = {
      "workers": int(worker_count), "worker_touches_renderer": false,
      "worker_output": "decoded_rgba_or_prebaked_mip_slab",
      "main_thread_upload": true, "preserve_material_ids": true
   }
   p
}

fn tex_job_upload_plan(any results) list {
   "Filters completed texture job results down to uploadable records."
   if !is_list(results) { return [] }
   mut out = list(0)
   mut i = 0
   def results_n = results.len
   while i < results_n {
      def r = results.get(i, 0)
      if is_dict(r) && r.get("ok", false) { out = out.append(r) }
      i += 1
   }
   out
}
