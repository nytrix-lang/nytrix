;; Owned screen pixels, image loading, blur and resident GPU samplers.
module core.os.render.viewer.zoomer.capture(screen, adopt_rgba, build_blur, release_pixels, release_textures, upload, toggle_filter, pixel, rgb_hex, width, height, texture, nearest_texture, blurred_texture, source, has_image)
use core
use core.math as math
use core.os (env, file_exists, file_remove, temp_dir, run_capture)
use core.str (upper, to_hex)
use core.math.parse.img as image
use core.os.render as gfx
use core.os.render.viewer.zoomer.config as config

fn clamp_i(int v, int lo, int hi) int { v < lo ? lo : (v > hi ? hi : v) }

;; RGBA8, clamp-to-edge, nearest/linear samplers.
def int FMT_RGBA = 37
def int WRAP_CLAMP = 33071
def int FILTER_NEAREST = 0
def int FILTER_LINEAR = 1

;; Prefer native Wayland capture, then X11 tools.
def list CAPTURE_TOOLS = [
   ["grim", "-t", "png"],
   ["spectacle", "-b", "-n", "-o"],
   ["gnome-screenshot", "-f"],
   ["scrot", "-o"],
   ["maim"]
]

;; Screen capture
mut ptr shot = 0
mut int shot_w = 0
mut int shot_h = 0

;; Keep both samplers resident: toggling never destroys an in-flight texture.
mut int shot_tex = 0
mut int shot_tex_nearest = 0
mut int shot_tex_linear = 0
mut int image_filter = FILTER_NEAREST
mut ptr shot_blur = 0
mut int blur_tex = 0
mut str shot_source = "none"

fn release_pixels() any {
   if shot != 0 { free(shot) shot = 0 }
   if shot_blur != 0 { free(shot_blur) shot_blur = 0 }
   shot_w = 0
   shot_h = 0
   0
}

fn adopt_rgba(ptr pixels, int w, int h, str label) bool {
   "Take ownership of an RGBA8 pixel buffer on success; the caller retains it on failure."
   if pixels == 0 || w <= 0 || h <= 0 { return false }
   if pixels != shot {
      release_pixels()
      shot = pixels
   } elif shot_blur != 0 {
      free(shot_blur)
      shot_blur = 0
   }
   shot_w = w
   shot_h = h
   shot_source = label
   true
}

;; Normalize decoded RGB/RGBA bytes to owned RGBA8.
fn load_shot_file(str path) bool {
   def im = image.load(path)
   if !is_dict(im) { return false }
   def int iw = int(im.get("width", 0))
   def int ih = int(im.get("height", 0))
   if iw <= 0 || ih <= 0 { return false }
   def raw = im.get("data", 0)
   if !is_str(raw) { return false }
   def str bytes = to_str(raw)
   def int pixels = iw * ih
   if pixels <= 0 || bytes.len < pixels * 3 { return false }
   mut int bpp = 4
   if bytes.len < pixels * 4 { bpp = 3 }
   def ptr buf = malloc(pixels * 4)
   if buf == 0 { return false }
   mut int i = 0
   while i < pixels {
      def int si = i * bpp
      def int r = load8(bytes, si)
      def int g = load8(bytes, si + 1)
      def int b = load8(bytes, si + 2)
      def int a = bpp == 4 ? load8(bytes, si + 3) : 255
      store32(buf, r | (g << 8) | (b << 16) | (a << 24), i * 4)
      i += 1
   }
   release_pixels()
   shot = buf
   shot_w = iw
   shot_h = ih
   true
}

fn capture_tool() bool {
   def str path = temp_dir() + "/nytrix-zoomer-shot.png"
   mut int i = 0
   while i < CAPTURE_TOOLS.len {
      def list tool = CAPTURE_TOOLS.get(i, [])
      def str name = to_str(tool.get(0, ""))
      mut list args = []
      mut int j = 1
      while j < tool.len {
         args = args.append(to_str(tool.get(j, "")))
         j += 1
      }
      args = args.append(path)
      if file_exists(path) { file_remove(path) }
      config.trace("capture tool: " + name)
      run_capture(name, args, nil, false)
      def bool captured = file_exists(path) && load_shot_file(path)
      if file_exists(path) { file_remove(path) }
      if captured {
         shot_source = name
         return true
      }
      i += 1
   }
   false
}

fn screen() bool {
   def img_env = env("NYTRIX_ZOOMER_IMAGE")
   if is_str(img_env) {
      def str p = to_str(img_env)
      if p.len > 0 {
         if load_shot_file(p) {
            shot_source = p
            return true
         }
         eprint("zoomer: could not decode " + p + "; trying a screenshot tool")
      }
   }
   if capture_tool() { return true }
   eprint("zoomer: no screenshot tool worked (grim, spectacle, gnome-screenshot, scrot, maim); using the synthetic desktop")
   false
}

;; Precompute the static flashlight backdrop.
fn blur_pass(ptr src, ptr dst, int radius, int length, int count, int stride, int pitch) any {
   def int samples = radius * 2 + 1
   mut int row = 0
   while row < count {
      def int base = row * pitch
      mut int ar, ag, ab = 0, 0, 0
      mut int k = -radius
      while k <= radius {
         def int pos = base + clamp_i(k, 0, length - 1) * stride
         ar += load8(src, pos)
         ag += load8(src, pos + 1)
         ab += load8(src, pos + 2)
         k += 1
      }
      mut int x = 0
      while x < length {
         store32(dst, (ar / samples) | ((ag / samples) << 8) |
            ((ab / samples) << 16) | (255 << 24), base + x * stride)
         def int old = base + clamp_i(x - radius, 0, length - 1) * stride
         def int next = base + clamp_i(x + radius + 1, 0, length - 1) * stride
         ar += load8(src, next) - load8(src, old)
         ag += load8(src, next + 1) - load8(src, old + 1)
         ab += load8(src, next + 2) - load8(src, old + 2)
         x += 1
      }
      row += 1
   }
   0
}

fn build_blur(int radius) bool {
   if shot_blur != 0 { free(shot_blur) shot_blur = 0 }
   def int r = math.max(1, radius)
   def int n = shot_w * shot_h
   if n <= 0 || shot == 0 { return false }
   def ptr tmp = malloc(n * 4)
   def ptr out = malloc(n * 4)
   if tmp == 0 || out == 0 {
      if tmp != 0 { free(tmp) }
      if out != 0 { free(out) }
      return false
   }
   blur_pass(shot, tmp, r, shot_w, shot_h, 4, shot_w * 4)
   blur_pass(tmp, out, r, shot_h, shot_w, shot_w * 4, 4)
   free(tmp)
   shot_blur = out
   true
}

fn release_textures() any {
   shot_tex = 0
   if shot_tex_nearest > 0 { gfx.texture_destroy(shot_tex_nearest) shot_tex_nearest = 0 }
   if shot_tex_linear > 0 { gfx.texture_destroy(shot_tex_linear) shot_tex_linear = 0 }
   if blur_tex > 0 { gfx.texture_destroy(blur_tex) blur_tex = 0 }
   0
}

fn upload_texture(ptr pixels, int filter) int {
   if pixels == 0 || shot_w <= 0 || shot_h <= 0 { return 0 }
   gfx.texture_create_rgba(shot_w, shot_h, pixels, FMT_RGBA, filter, WRAP_CLAMP, WRAP_CLAMP, true)
}

fn upload() any {
   release_textures()
   shot_tex_nearest = upload_texture(shot, FILTER_NEAREST)
   shot_tex_linear = upload_texture(shot, FILTER_LINEAR)
   blur_tex = upload_texture(shot_blur, FILTER_LINEAR)
   shot_tex = shot_tex_nearest
   image_filter = FILTER_NEAREST
   0
}

fn toggle_filter() any {
   def int next_filter = image_filter == FILTER_NEAREST ? FILTER_LINEAR : FILTER_NEAREST
   def int next_tex = next_filter == FILTER_NEAREST ? shot_tex_nearest : shot_tex_linear
   if next_tex <= 0 {
      eprint("zoomer: requested image filter is unavailable")
      return 0
   }
   image_filter = next_filter
   shot_tex = next_tex
   config.trace(image_filter == FILTER_NEAREST ? "filter nearest" : "filter linear")
   0
}

fn pixel(int x, int y) int {
   if shot == 0 || shot_w <= 0 || shot_h <= 0 { return 0 }
   def int cx = clamp_i(x, 0, shot_w - 1)
   def int cy = clamp_i(y, 0, shot_h - 1)
   load32(shot, (cy * shot_w + cx) * 4) & 0xffffff
}

fn rgb_hex(int c) str {
   "#" + to_str(upper(to_hex((c >> 16) & 255, 2))) +
   to_str(upper(to_hex((c >> 8) & 255, 2))) +
   to_str(upper(to_hex(c & 255, 2)))
}

fn width() int { shot_w }

fn height() int { shot_h }

fn texture() int { shot_tex }

fn nearest_texture() int { shot_tex_nearest }

fn blurred_texture() int { blur_tex }

fn source() str { shot_source }

fn has_image() bool { shot != 0 }
