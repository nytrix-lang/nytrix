;; Keywords: image webp vp8 vp8l riff animation parse encode
;; Native RIFF WebP loader and encoder: VP8 lossy, VP8L lossless, ALPH, ANIM.
;; References:
;; - RFC 9649 (WebP image format)
;; - RFC 6386 (VP8 data format and decoding guide)
;; - core.math.parse.data.vp8
;;
;; libwebp is never required. NYTRIX_C_LIB=libwebp (or `all`) decodes through
;; the system libwebpdemux instead, for byte-for-byte A/B comparisons.
module core.math.parse.img.webp(decode, decode_frames, encode, encode_lossy)
use core
use core.str as str
use core.os.ffi as ffi
use core.math.parse.data.vp8 as vp8
use core.math.parse.data.vp8enc as vp8enc

fn encode(any img) any {
   "Encodes arbitrary RGBA8 images as native lossless WebP."
   vp8.encode_lossless(img)
}

fn encode_lossy(any img, int quality=75) any {
   "Encodes RGBA8 images as lossy VP8 (quality 0..100)."
   vp8enc.encode(img,vp8enc.coeff_update_probs(),quality)
}

fn _u32le(str s, int i) int {
   load8(s, i) | (load8(s, i + 1) << 8) | (load8(s, i + 2) << 16) | (load8(s, i + 3) << 24)
}

fn _u24le(str s, int i) int {
   load8(s, i) | (load8(s, i + 1) << 8) | (load8(s, i + 2) << 16)
}

fn _tag_is(str data, int offset, str tag) bool {
   if offset < 0 || offset + 4 > data.len || tag.len != 4 { return false }
   load8(data, offset) == load8(tag, 0) &&
   load8(data, offset + 1) == load8(tag, 1) &&
   load8(data, offset + 2) == load8(tag, 2) &&
   load8(data, offset + 3) == load8(tag, 3)
}

fn _valid_container(str data) bool {
   if data.len < 20 { return false }
   if !_tag_is(data, 0, "RIFF") || !_tag_is(data, 8, "WEBP") { return false }
   def size = _u32le(data, 4)
   size >= 12 && size <= data.len - 8
}

fn _valid_image(any img, int width, int height) bool {
   if !is_dict(img) { return false }
   def w = int(img.get("width", 0))
   def h = int(img.get("height", 0))
   if w < 1 || h < 1 || w > 16384 || h > 16384 || w * h > 16777216 { return false }
   if width > 0 && (w != width || h != height) { return false }
   def pixels = img.get("data", 0)
   int(img.get("channels", 0)) == 4 && is_str(pixels) && pixels.len == w * h * 4
}

fn _decode_still(any data) any {
   "Decodes a still WebP image into a dictionary containing RGBA8 pixels.
   Malformed or unsupported bitstreams return 0. No external codecs are used."
   if !is_str(data) || !_valid_container(data) { return 0 }
   def end = 8 + _u32le(data, 4)
   mut offset = 12
   mut canvas_w = 0
   mut canvas_h = 0
   mut extended = false
   mut extension_flags = 0
   mut alpha_chunk = false
   mut alpha_offset = 0
   mut alpha_size = 0
   mut image_seen = false
   mut any decoded = 0
   while offset + 8 <= end {
      def size = _u32le(data, offset + 4)
      if size < 0 || size > end - offset - 8 { return 0 }
      def payload = offset + 8
      if size + (size & 1) > end - payload { return 0 }
      if _tag_is(data, offset, "VP8X") {
         if offset != 12 || extended || image_seen || size != 10 { return 0 }
         extended = true
         def flags = load8(data, payload)
         extension_flags = flags
         ;; Animated WebP requires compositing ANMF frames; reject it until the
         ;; frame decoder and canvas blending both support that representation.
         if (flags & 0xC1) != 0 || (flags & 0x02) != 0 ||
         load8(data, payload+1) != 0 || load8(data, payload+2) != 0 ||
         load8(data, payload+3) != 0 { return 0 }
         canvas_w = 1 + _u24le(data, payload + 4)
         canvas_h = 1 + _u24le(data, payload + 7)
         if canvas_w < 1 || canvas_h < 1 || canvas_w > 16384 || canvas_h > 16384 || canvas_w * canvas_h > 16777216 { return 0 }
      } elif _tag_is(data, offset, "ALPH") {
         if !extended || image_seen || alpha_chunk || size < 2 ||
         (extension_flags & 0x10) == 0 { return 0 }
         alpha_chunk = true
         alpha_offset = payload
         alpha_size = size
      } elif _tag_is(data, offset, "ANIM") || _tag_is(data, offset, "ANMF") {
         return 0
      } elif _tag_is(data, offset, "VP8L") || _tag_is(data, offset, "VP8 ") {
         if image_seen { return 0 }
         image_seen = true
         mut any img = 0
         if _tag_is(data, offset, "VP8L") {
            if alpha_chunk { return 0 }
            img = vp8.decode_lossless(data, payload, size)
         } else {
            img = vp8.decode(data, payload, size)
         }
         if !_valid_image(img, canvas_w, canvas_h) {
            if is_dict(img) {
               def bad_pixels = img.get("data", 0)
               if is_str(bad_pixels) { free(bad_pixels) }
            }
            return 0
         }
         decoded = img
      }
      offset = payload + size + (size & 1)
   }
   if offset != end || !image_seen { return 0 }
   if alpha_chunk {
      def w = int(decoded.get("width"))
      def h = int(decoded.get("height"))
      def alphas = vp8.decode_alpha(data, alpha_offset, alpha_size, w, h)
      if !is_str(alphas) || alphas.len != w * h {
         if is_str(alphas) { free(alphas) }
         def bad_pixels = decoded.get("data", 0)
         if is_str(bad_pixels) { free(bad_pixels) }
         return 0
      }
      def rgba = decoded.get("data")
      mut i = 0
      while i < w * h {
         store8(rgba, load8(alphas, i), i * 4 + 3)
         i += 1
      }
      free(alphas)
   }
   decoded
}

;; Frame-local chunks use the same codecs as still images.
fn _frame_image(str data, int start, int end, int w, int h) any {
   mut offset = start
   mut ao = 0
   mut az = 0
   mut any img = 0
   while offset + 8 <= end {
      def size = _u32le(data, offset + 4)
      def payload = offset + 8
      if size < 0 || size + (size & 1) > end - payload { return 0 }
      if _tag_is(data, offset, "ALPH") {
         if ao || img || size < 2 { return 0 }
         ao = payload
         az = size
      } elif _tag_is(data, offset, "VP8L") {
         if ao || img { return 0 }
         img = vp8.decode_lossless(data, payload, size)
         if !_valid_image(img, w, h) {
            if is_dict(img) {
               def bad_pixels = img.get("data", 0)
               if is_str(bad_pixels) { free(bad_pixels) }
            }
            return 0
         }
      } elif _tag_is(data, offset, "VP8 ") {
         if img { return 0 }
         img = vp8.decode(data, payload, size)
         if !_valid_image(img, w, h) {
            if is_dict(img) {
               def bad_pixels = img.get("data", 0)
               if is_str(bad_pixels) { free(bad_pixels) }
            }
            return 0
         }
      } elif _tag_is(data, offset, "ANIM") || _tag_is(data, offset, "ANMF") || _tag_is(data, offset, "VP8X") {
         return 0
      }
      offset = payload + size + (size & 1)
   }
   if offset != end || !img { return 0 }
   if ao {
      def str pixels = img["data"]
      def any a = vp8.decode_alpha(data, ao, az, w, h)
      if !is_str(a) || a.len != w*h {
         if is_str(a) { free(a) }
         free(pixels)
         return 0
      }
      def str alphas = a
      mut i = 0
      while i < w*h {
         store8(pixels, load8(alphas,i), i*4+3)
         i += 1
      }
      free(alphas)
   }
   img
}

;; Match WebP's unassociated-alpha source-over compositor. The integer
;; operations also match the reference decoder's 8-bit rounding.
fn _blend_pixel(str canvas, int dst, str pixels, int src, bool replace) {
   def sa = load8(pixels, src+3)
   if replace || sa == 255 {
      store32(canvas, load32(pixels, src), dst)
      return
   }
   if sa == 0 { return }
   def da = load8(canvas, dst+3)
   def factor = (da * (256-sa)) >> 8
   def a = sa + factor
   def scale = (1 << 24) / a
   mut k = 0
   while k < 3 {
      def v = ((load8(pixels,src+k)*sa + load8(canvas,dst+k)*factor)*scale) >> 24
      store8(canvas,v,dst+k)
      k += 1
   }
   store8(canvas,a,dst+3)
}

fn _is_animation(str data) bool {
   data.len >= 30 && _tag_is(data,12,"VP8X") &&
   _u32le(data,16) == 10 && (load8(data,20) & 2) != 0
}

fn _decode_animation(str data, bool first_only) any {
   if !_valid_container(data) || !_is_animation(data) { return 0 }
   def end = 8 + _u32le(data,4)
   if end < 30 { return 0 }
   def flags = load8(data,20)
   if (flags & 0xc1) || load8(data,21) || load8(data,22) || load8(data,23) { return 0 }
   def w = 1 + _u24le(data,24)
   def h = 1 + _u24le(data,27)
   if w > 16384 || h > 16384 || w*h > 16777216 { return 0 }
   def n = w*h*4
   def raw = zalloc(n+32)
   if !raw { return 0 }
   def str canvas = init_str(raw,n)
   if !canvas { free(raw) return 0 }
   mut offset = 30
   mut seen_anim = false
   mut loop_count = 0
   mut background = [0,0,0,0]
   mut frames = []
   mut keep_frames = false
   defer {
      if !keep_frames {
         free(canvas)
         mut frame_i = 0
         while frame_i < frames.len {
            def frame_pixels = frames[frame_i].get("data", 0)
            if is_str(frame_pixels) { free(frame_pixels) }
            frame_i += 1
         }
      }
   }
   mut frame_count = 0
   mut timestamp = 0
   while offset + 8 <= end {
      def size = _u32le(data,offset+4)
      def payload = offset+8
      if size < 0 || size+(size&1) > end-payload { return 0 }
      if _tag_is(data,offset,"ANIM") {
         if seen_anim || frame_count || size != 6 { return 0 }
         seen_anim = true
         background = [load8(data,payload+2),load8(data,payload+1),load8(data,payload),load8(data,payload+3)]
         loop_count = load8(data,payload+4) | (load8(data,payload+5)<<8)
      } elif _tag_is(data,offset,"ANMF") {
         if !seen_anim || size < 24 { return 0 }
         def x = 2*_u24le(data,payload)
         def y = 2*_u24le(data,payload+3)
         def fw = 1+_u24le(data,payload+6)
         def fh = 1+_u24le(data,payload+9)
         def duration = _u24le(data,payload+12)
         def ff = load8(data,payload+15)
         if (ff & 0xfc) || x+fw > w || y+fh > h { return 0 }
         ;; Avoid retaining more than 512 MiB of composed pixel buffers.
         if !first_only && (frame_count+1)*n > 536870912 { return 0 }
         def any img = _frame_image(data,payload+16,payload+size,fw,fh)
         if !img { return 0 }
         def str pixels = img["data"]
         mut yy = 0
         while yy < fh {
            mut xx = 0
            while xx < fw {
               _blend_pixel(canvas,((y+yy)*w+x+xx)*4,pixels,(yy*fw+xx)*4,(ff&2)!=0)
               xx += 1
            }
            yy += 1
         }
         free(pixels)
         timestamp += duration
         if !first_only || frame_count == 0 {
            def frame_raw = malloc(n+32)
            if !frame_raw { return 0 }
            def str snapshot = init_str(frame_raw,n)
            if !snapshot { free(frame_raw) return 0 }
            memcpy(snapshot,canvas,n)
            frames.append({"data":snapshot,"delay":duration,"duration":duration,"timestamp":timestamp,
                  "x":x,"y":y,"w":fw,"h":fh,"blend":(ff&2)==0,"dispose":(ff&1)!=0})
         }
         frame_count += 1
         ;; Reference animation decoders clear to transparent black; ANIM's
         ;; background is a presentation hint, returned separately.
         if ff & 1 {
            yy = 0
            while yy < fh {
               mut xx = 0
               while xx < fw {
                  store32(canvas,0,((y+yy)*w+x+xx)*4)
                  xx += 1
               }
               yy += 1
            }
         }
      } elif _tag_is(data,offset,"VP8X") || _tag_is(data,offset,"VP8 ") ||
      _tag_is(data,offset,"VP8L") || _tag_is(data,offset,"ALPH") {
         return 0
      }
      offset = payload+size+(size&1)
   }
   if offset != end || !seen_anim || frame_count == 0 { return 0 }
   free(canvas)
   keep_frames = true
   {"frames":frames,"width":w,"height":h,"channels":4,"loop_count":loop_count,
      "background":background,"frame_count":frame_count,"duration":timestamp}
}

fn decode_frames(any data) any {
   "Returns composed RGBA frames with duration and cumulative timestamp in milliseconds, and animation loop count(0 means infinite)."
   if !is_str(data) { return 0 }
   def str input = data
   if _is_animation(input) { return _decode_animation(input,false) }
   def any img = _decode_still(input)
   if !img { return 0 }
   def int w = img["width"]
   def int h = img["height"]
   def str pixels = img["data"]
   {"frames":[{"data":pixels,"delay":0,"duration":0,"timestamp":0,"x":0,"y":0,"w":w,"h":h,"blend":false,"dispose":false}],
      "width":w,"height":h,"channels":4,"frame_count":1,"loop_count":1,"background":[0,0,0,0],"duration":0}
}

mut _c_lib_handle = 0
mut _c_lib_checked = false
mut _c_fn_opts_init = 0
mut _c_fn_new = 0
mut _c_fn_info = 0
mut _c_fn_next = 0
mut _c_fn_delete = 0

;; WEBP_DEMUX_ABI_VERSION and MODE_RGBA from libwebp's demux.h/decode.h.
def _C_DEMUX_ABI = 0x0107
def _C_MODE_RGBA = 1

fn _c_lib_requested() bool {
   "True when NYTRIX_C_LIB requests libwebp(or `all`)."
   def raw = __env_get("NYTRIX_C_LIB")
   if is_nil(raw) { return false }
   def v = str.lower(raw)
   v == "1" || v == "all" || v.contains("libwebp")
}

fn _c_lib_load() bool {
   if _c_lib_checked { return !!_c_lib_handle }
   _c_lib_checked = true
   mut lib = 0
   def sym = "WebPAnimDecoderNewInternal"
   if comptime { __os_name() == "linux" } {
      lib = ffi.dlopen_checked("libwebpdemux.so.2", sym, ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("libwebpdemux.so", sym, ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   } elif comptime { __os_name() == "macos" } {
      lib = ffi.dlopen_checked("libwebpdemux.2.dylib", sym, ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("libwebpdemux.dylib", sym, ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   } else {
      lib = ffi.dlopen_checked("libwebpdemux.dll", sym, ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("webpdemux.dll", sym, ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   }
   if !lib { return false }
   _c_fn_opts_init = ffi.dlsym(lib, "WebPAnimDecoderOptionsInitInternal")
   _c_fn_new = ffi.dlsym(lib, sym)
   _c_fn_info = ffi.dlsym(lib, "WebPAnimDecoderGetInfo")
   _c_fn_next = ffi.dlsym(lib, "WebPAnimDecoderGetNext")
   _c_fn_delete = ffi.dlsym(lib, "WebPAnimDecoderDelete")
   if !_c_fn_opts_init || !_c_fn_new || !_c_fn_info || !_c_fn_next || !_c_fn_delete { return false }
   _c_lib_handle = lib
   true
}

fn _decode_c_lib(str input) any {
   "Decodes a still image or the first composed animation frame through libwebpdemux."
   if !_c_lib_load() { return 0 }
   ;; WebPAnimDecoderOptions (36 bytes), WebPData (16), WebPAnimInfo (36),
   ;; then the frame pointer and timestamp out-parameters.
   def scratch = zalloc(128)
   if !scratch { return 0 }
   def opts = scratch
   def webp_data = scratch + 48
   def info = scratch + 64
   def out_buf = scratch + 104
   def out_ts = scratch + 112
   mut any result = 0
   if int(ffi.any2(_c_fn_opts_init, opts, _C_DEMUX_ABI)) & 4294967295 {
      store32(opts, _C_MODE_RGBA, 0)
      store32(opts, 0, 4)
      store64(webp_data, input, 0)
      store64(webp_data, input.len, 8)
      def dec = ffi.any3(_c_fn_new, webp_data, opts, _C_DEMUX_ABI)
      if dec {
         if (int(ffi.any2(_c_fn_info, dec, info)) & 4294967295) &&
         (int(ffi.any3(_c_fn_next, dec, out_buf, out_ts)) & 4294967295) {
            def w = load32(info, 0)
            def h = load32(info, 4)
            def frames = load32(info, 16)
            def src = load64(out_buf, 0)
            def n = w * h * 4
            def raw = (src && w > 0 && h > 0) ? malloc(n + 32) : 0
            if raw {
               memcpy(raw, src, n)
               result = {"data":init_str(raw, n),"width":w,"height":h,"channels":4,"frame_count":max(frames, 1)}
            }
         }
         ffi.any1(_c_fn_delete, dec)
      }
   }
   free(scratch)
   result
}

fn decode(any data) any {
   "Decodes a still WebP or the first composed animation frame to RGBA."
   if !is_str(data) { return 0 }
   def str input = data
   if _c_lib_requested() {
      def any via_c = _decode_c_lib(input)
      if via_c { return via_c }
   }
   if !_is_animation(input) { return _decode_still(input) }
   def any anim = _decode_animation(input,true)
   if !anim { return 0 }
   def list frames = anim["frames"]
   def any frame = frames[0]
   {"data":frame["data"],"width":anim["width"],"height":anim["height"],"channels":4,"frame_count":anim["frame_count"]}
}
