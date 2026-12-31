;; Keywords: render opengl gl texture readback
;; OpenGL texture upload and framebuffer readback.
;; References:
;; - core.os.render.backend.gl.state
;; - core.os.render.backend.gl.constants
;;
;; OpenGL texture upload and framebuffer readback.
module core.os.render.backend.gl.texture(
   create_cubemap, create_texture, create_texture_ex, destroy_texture,
   last_created_texture_id, read_framebuffer, texture_count, texture_format,
   texture_size, update_texture_rect
)

use core
use core.os.render.backend.gl.resolve as color_resolve
use core.math
use core.os.ffi as ffi
use core.os.render.viewer.base.shared as render_shared
use core.os.render.viewer.graphics.texture as render_texture
use core.os.render.backend.gl.constants as gl_constants
use core.os.render.backend.gl.state as gl_state

;; Creates and returns the texture.
fn create_texture(int width, int height, any pixels) int {
   create_texture_ex(width, height, pixels, 37, 1, GL_REPEAT, GL_REPEAT, false, 0)
}

fn create_texture_ex(
   int width,
   int height,
   any pixels,
   int format=37,
   int filter=1,
   int wrap_s=GL_REPEAT,
   int wrap_t=GL_REPEAT,
   bool use_mipmaps=false,
   int _upload_prebaked_bytes=0, str usage=""
) int {
   "Creates an OpenGL texture from raw pixels."
   if width <= 0 || height <= 0 { return -1 }
   def compressed = render_texture.bc_block_bytes(format) > 0
   if format >= 131 && format <= 146 && !compressed { return -1 }
   mut levels = 1
   if compressed {
      if !pixels || _soft_enabled() { return -1 }
      levels = render_texture.bc_mip_levels_for_bytes(width, height, format, _upload_prebaked_bytes)
      if levels <= 0 || (!use_mipmaps && levels != 1) { return -1 }
      if (is_str(pixels) || is_bytes(pixels)) && pixels.len < _upload_prebaked_bytes { return -1 }
   }
   if _soft_enabled() {
      if !pixels { return -1 }
      if _last_tex < 0 { _last_tex = 0 }
      _last_tex += 1
      def id = _last_tex
      def cp = _soft_copy_texture_pixels(width, height, pixels, format)
      if !cp { return -1 }
      _tex_live[id] = {"width": width, "height": height, "format": format, "filter": filter, "wrap_s":wrap_s, "wrap_t":wrap_t}
      _tex_formats[id] = format
      _tex_pixels[id] = cp
      def bool s_srgb = render_texture.texture_format_is_srgb(format)
      gl_state._set_tex_flags(id, (s_srgb ? 1 : 2) | (format == 141 ? 4 : 0))
      return id
   }
   def id = _gen_name("glGenTextures")
   if id <= 0 { return -1 }
   _bound_tex = -999999
   gl_state.bind_texture(id)
   _call3("glTexParameteri", GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, _filter_value(filter, true, compressed ? levels > 1 : use_mipmaps))
   _call3("glTexParameteri", GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, _filter_value(filter, false, false))
   _call3("glTexParameteri", GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, wrap_s)
   _call3("glTexParameteri", GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, wrap_t)
   _call2("glPixelStorei", GL_UNPACK_ALIGNMENT, 1)
   ;; Decode material colour before interpolation and mip generation. Fixed
   ;; function UI textures still feed display-space values to the framebuffer.
   mut bool decoded=compressed && render_texture.bc_is_srgb(format)
   #linux {
      if !compressed && usage!="" && usage!="ui" && usage!="hero" && (format==43 || format==50) { decoded=true }
   }
   if compressed {
      def internal = render_texture.bc_gl_format(format)
      def ptr source = __ffi_untag_ptr(pixels)
      mut level = 0
      mut offset = 0
      mut cw, ch = width, height
      while level < levels {
         def bytes = render_texture.bc_level_bytes(cw, ch, format)
         if !gl_state._upload_compressed_level(level, internal, cw, ch, bytes, source + offset) {
            _delete_name("glDeleteTextures", id)
            _bound_tex = -999999
            return -1
         }
         offset += bytes
         cw, ch = max(1, cw >> 1), max(1, ch >> 1)
         level += 1
      }
      if !gl_state._set_compressed_max_level(levels - 1) {
         _delete_name("glDeleteTextures", id)
         _bound_tex = -999999
         return -1
      }
   } else {
      ;; VK_FORMAT_R32G32B32A32_SFLOAT (109): exact float tables (the meadow's tree cells).
      if format==109 { _call9("glTexImage2D", GL_TEXTURE_2D, 0, 0x8814, width, height, 0, GL_RGBA, 0x1406, pixels) }
      else { _call9("glTexImage2D", GL_TEXTURE_2D, 0, decoded ? 0x8C43 : _format_internal(format), width, height, 0, _format_external(format), GL_UNSIGNED_BYTE, pixels) }
      if use_mipmaps { _call1("glGenerateMipmap", GL_TEXTURE_2D) }
   }
   _tex_live[id] = {"width": width, "height": height, "format": format, "filter": filter, "decoded":decoded, "mipmaps":use_mipmaps}
   _tex_formats[id] = format
   def bool is_srgb = render_texture.texture_format_is_srgb(format)
   gl_state._set_tex_flags(id, ((!decoded && is_srgb) ? 1 : 0) | (!is_srgb ? 2 : 0) | (format == 141 ? 4 : 0))
   _last_tex = id
   id
}

fn update_texture_rect(int tex_id, int x, int y, int w, int h, any pixels) bool {
   "Updates a sub-rectangle of an existing OpenGL texture."
   if tex_id <= 0 || x < 0 || y < 0 || w <= 0 || h <= 0 || !pixels { return false }
   def meta = _tex_live.get(tex_id, 0)
   if !is_dict(meta) || meta.get("cube_map",false) { return false }
   if render_texture.bc_block_bytes(int(meta.get("format", 0))) > 0 { return false }
   def tw, th = int(meta.get("width", 0)), int(meta.get("height", 0))
   if x + w > tw || y + h > th { return false }
   if _soft_enabled() {
      def dst = _tex_pixels.get(tex_id, 0)
      if !dst { return false }
      return _soft_update_texture_pixels(dst, tw, x, y, w, h, pixels, int(meta.get("format", 37)))
   }
   gl_state.bind_texture(tex_id)
   _call2("glPixelStorei", GL_UNPACK_ALIGNMENT, 1)
   if !_call9("glTexSubImage2D", GL_TEXTURE_2D, 0, x, y, w, h, _format_external(int(meta.get("format", 37))), GL_UNSIGNED_BYTE, pixels) { return false }
   if meta.get("mipmaps",false) { return _call1("glGenerateMipmap", GL_TEXTURE_2D) }
   true
}

;; Returns true when destroy texture.
fn destroy_texture(int tex_id) bool {
   if tex_id <= 0 || !is_dict(_tex_live.get(tex_id,0)) { return false }
   if !_soft_enabled() { _delete_name("glDeleteTextures", tex_id) }
   def pix = _tex_pixels.get(tex_id, 0)
   gl_state._soft_free_pixels(pix)
   _tex_pixels = _tex_pixels.delete(tex_id)
   _tex_live = _tex_live.delete(tex_id)
   _tex_formats = _tex_formats.delete(tex_id)
   gl_state._set_tex_flags(tex_id, 0)
   if _bound_tex == tex_id { _bound_tex = -999999 }
   true
}

;; Returns the result of the `texture_size` operation.
fn texture_size(int tex_id) list {
   def t = _tex_live.get(tex_id, 0)
   if is_dict(t) { return [int(t.get("width", 0)), int(t.get("height", 0))] }
   [0, 0]
}

fn texture_format(int tex_id) int { int(_tex_formats.get(tex_id, 0)) }

;; Returns the texture count.
fn texture_count() int { dict_keys(_tex_live).len }

;; Returns the result of the `last_created_texture_id` operation.
fn last_created_texture_id() int { _last_tex }

;; Real GL/WebGL2 cubemap creation (no unsupported stub). Uploads 6 RGBA8 face
;; buffers to a GL_TEXTURE_CUBE_MAP; the software path keeps the 6 face buffers.
fn create_cubemap(int face_size, list face_pixels_list) int {
   "Creates a GL cubemap texture from 6 RGBA8 face buffers."
   if face_size <= 0 { return -1 }
   if !is_list(face_pixels_list) || face_pixels_list.len < 6 { return -1 }
   mut int face=0
   while face<6 { if !face_pixels_list[face] { return -1 } face+=1 }
   def CUBE = 0x8513 ;; GL_TEXTURE_CUBE_MAP
   def CUBE_PX = 0x8515 ;; GL_TEXTURE_CUBE_MAP_POSITIVE_X
   if _soft_enabled() {
      if _last_tex < 0 { _last_tex = 0 }
      _last_tex += 1
      def id = _last_tex
      mut faces = list(0)
      mut s_i = 0
      while s_i < 6 {
         def px = face_pixels_list.get(s_i, 0)
         def cp = _soft_copy_texture_pixels(face_size, face_size, px, GL_RGBA)
         if !cp { gl_state._soft_free_pixels(faces) return -1 }
         faces = faces.append(cp)
         s_i += 1
      }
      _tex_live[id] = {"width": face_size, "height": face_size, "format": GL_RGBA, "filter": 1, "cube_map": true}
      _tex_formats[id] = GL_RGBA
      _tex_pixels[id] = faces
      return id
   }
   def id = _gen_name("glGenTextures")
   if id <= 0 { return -1 }
   _bound_tex = -999999
   _call2("glBindTexture", CUBE, id)
   _call3("glTexParameteri", CUBE, GL_TEXTURE_MIN_FILTER, GL_LINEAR)
   _call3("glTexParameteri", CUBE, GL_TEXTURE_MAG_FILTER, GL_LINEAR)
   _call3("glTexParameteri", CUBE, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
   _call3("glTexParameteri", CUBE, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
   mut u_i = 0
   while u_i < 6 {
      if !_call9("glTexImage2D", CUBE_PX + u_i, 0, GL_RGBA8, face_size, face_size, 0, GL_RGBA, GL_UNSIGNED_BYTE, face_pixels_list.get(u_i, 0)) { return -1 }
      u_i += 1
   }
   _tex_live[id] = {"width": face_size, "height": face_size, "format": GL_RGBA, "filter": 1, "cube_map": true}
   _tex_formats[id] = GL_RGBA
   _bound_tex = -999999
   _last_tex = id
   id
}

fn read_framebuffer() any {
   "Reads the visible OpenGL framebuffer as top-left-origin RGBA pixels."
   if _w <= 0 || _h <= 0 { return 0 }
   if _soft_enabled() {
      if !_soft_ensure_surface() { return 0 }
      def bytes = _soft_w * _soft_h * 4
      def out = malloc(bytes)
      if !out { return 0 }
      memcpy(out, _soft_buf, bytes)
      return {"width": _soft_w, "height": _soft_h, "data": out, "channels": 4, "bpp": 4}
   }
   def bytes = _w * _h * 4
   def row_bytes = _w * 4
   def out = malloc(bytes)
   if !out { return 0 }
   def row = malloc(row_bytes)
   if !row { free(out) return 0 }
   ;; The open back buffer owns this frame, including a uniform fade or
   ;; black loading screen. glReadPixels synchronizes the client read.
   _ny_glReadBuffer(_frame_open ? GL_BACK : GL_FRONT)
   def resolved=_frame_open && color_resolve.begin_read(0,0,_w,_h)
   _ny_glReadPixels(0, 0, _w, _h, GL_RGBA, GL_UNSIGNED_BYTE, out)
   if resolved { color_resolve.end_read() }
   mut int y = 0
   while y < _h / 2 {
      def top = out + y * row_bytes
      def bottom = out + (_h - 1 - y) * row_bytes
      __copy_mem(row, top, row_bytes)
      __copy_mem(top, bottom, row_bytes)
      __copy_mem(bottom, row, row_bytes)
      y += 1
   }
   free(row)
   {"width": _w, "height": _h, "data": out, "channels": 4, "bpp": 4}
}

#main {
   assert(capabilities().get("opengl", false), "gl capability flag")
   assert(texture_size(-1) == [0, 0], "gl missing texture size")
   assert(get_swapchain_image_count() == 2, "gl double buffered")
   print("✓ core.os.render.backend.gl self-test passed")
}
