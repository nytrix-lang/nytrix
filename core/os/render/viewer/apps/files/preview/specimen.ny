;; Render a bounded type specimen off the UI thread. Only the finished RGBA
;; image reaches the renderer. The face, library and glyphs are worker-local.
module core.os.render.viewer.apps.files.preview.specimen(render)
use core
use core.math (min, max)
use core.os.atomic as atom
use core.os.ui.font.freetype as ft

def width = 1200
def height = 900

fn _blit(ptr target, dict glyph, int pen, int baseline) {
   def ptr bmp = __ffi_untag_ptr(glyph.get("data", 0))
   if !bmp { return }
   defer { free(bmp) }
   def w = int(glyph.get("width"))
   def h = int(glyph.get("height"))
   def left = pen + int(glyph.get("xoff"))
   def top = baseline - int(glyph.get("yoff"))
   mut y = max(0, -top)
   def bottom = min(h, height - top)
   def right = min(w, width - left)
   while y < bottom {
      mut x = max(0, -left)
      while x < right {
         def coverage = load8(bmp, (y * w + x) * 4 + 3)
         if coverage > 0 {
            def pos = ((y + top) * width + left + x) * 4
            if coverage > load8(target, pos + 3) { store8(target, coverage, pos + 3) }
         }
         x += 1
      }
      y += 1
   }
}

fn _line(dict face, ptr target, str sample, int px, int baseline, ptr stop) int {
   mut glyphs = []
   mut advance = 0
   for i in range(sample.len) {
      def gi = ft.get_glyph_index(face, load8(sample, i))
      glyphs = glyphs.append(gi)
      advance += int(ft.get_hmetrics(face, gi, px)[0])
   }
   def int fitted = advance > width - 80 ? max(1, int(float(px) * float(width - 80) / float(advance))) : px
   def scale = float(fitted) / float(max(1, int(face.get("ascender")) - int(face.get("descender"))))
   mut pen = 40
   mut count = 0
   for gi in glyphs {
      if stop && atom.atomic_load(stop) != 0 { return 0 }
      def bitmap = ft.get_glyph_bitmap(face, scale, scale, gi)
      if is_dict(bitmap) {
         if gi > 0 && bitmap.get("width") > 0 { count += 1 }
         _blit(target, bitmap, pen, baseline)
      }
      pen += int(ft.get_hmetrics(face, gi, fitted)[0])
   }
   count
}

fn render(str data, ptr stop=0) dict {
   if data.len < 12 || data.len > 8388608 { return {} }
   if stop && atom.atomic_load(stop) != 0 { return {} }
   def face = ft.load_worker(data)
   if !is_dict(face) { return {} }
   defer { _ = ft.unload(face) }
   if !face.get("is_scalable", false) || face.get("is_color", false) { return {} }
   def int size = width * height * 4
   def ptr target = bytes_new_raw(size + 1)
   if !target { return {} }
   mut i = 0
   while i < size {
      store32(target, 16777215, i)
      i += 4
   }
   def samples = [["Aa Gg 09", 220, 220], ["ABCDEFGHIJKLMNOPQRSTUVWXYZ", 70, 394],
      ["abcdefghijklmnopqrstuvwxyz", 70, 492], ["0123456789  !? @#% & +=", 72, 600],
      ["The quick brown fox", 88, 738], ["jumps over the lazy dog.", 80, 840]]
   mut painted = 0
   for line in samples {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      painted += _line(face, target, line[0], line[1], line[2], stop)
   }
   if painted == 0 { return {} }
   def image = {"width":width, "height":height, "data":init_str(target, size), "channels":4}
   {"kind":"Font", "width":width, "height":height, "image":image, "glyphs":face.get("num_glyphs", 0)}
}
