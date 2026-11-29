;; Native Ny reference/capture contact sheets for human visual review.
;; Usage: ny .../gltf_contact_sheet.ny manifest captures output-dir
;; Eight models per sheet, reference left and real renderer capture right.
use core
use core.str as str
use core.math (min, max)
use core.os (file_read, file_remove)
use core.os.args (args)
use core.os.path as path
use core.os.fs as fs
use core.os.subprocess (run_capture)
use core.math.parse.img as img
use core.os.ui.font.truetype as ttf

def TILE_W = 360
def TILE_H = 210
def LABEL_H = 27
def SHEET_W = TILE_W * 4
def SHEET_H = (TILE_H + LABEL_H) * 4
def VIEWPORT_X = 388
def VIEWPORT_Y = 0
def VIEWPORT_W = 797
def VIEWPORT_H = 900

fn reference_path(str dir) str {
   for name in ["screenshot-skin-rigging", "screenshot", "screenshot_animated"] {
      for ext in ["png", "jpg", "jpeg", "webp", "gif"] {
         def p = path.join(dir, "screenshot/" + name + "." + ext)
         if fs.is_file(p) { return p }
      }
   }
   ""
}

fn load_ffmpeg_first_frame(str p, str name, str output) any {
   ;; Decode GIF and WebP frame zero straight to RGBA. Loading FFmpeg's PNG
   ;; output through img.load() loses valid frame pixels on some upstream
   ;; references, and the WebP decoder only exposes a still-image API.
   def probe = run_capture(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "csv=s=x:p=0", p], [], nil, false)
   if !bool(probe.get("ok", false)) { return 0 }
   def dims = str.split(str.strip(to_str(probe.get("stdout", ""))), "x")
   if dims.len < 2 { return 0 }
   def int width = int(str.atof(to_str(dims.get(0, "0"))))
   def int height = int(str.atof(to_str(dims.get(1, "0"))))
   if width <= 0 || height <= 0 || width > 8192 || height > 8192 || width * height > 16777216 { return 0 }
   def frame_path = path.join(output, ".reference-" + name + ".rgba")
   def decoded = run_capture(["ffmpeg", "-nostdin", "-v", "error", "-i", p, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "-y", frame_path], [], nil, false)
   if !bool(decoded.get("ok", false)) || !fs.is_file(frame_path) { _ = file_remove(frame_path) return 0 }
   def raw_result = file_read(frame_path)
   _ = file_remove(frame_path)
   if is_err(raw_result) { return 0 }
   def raw = unwrap(raw_result)
   if !is_str(raw) || raw.len != width * height * 4 { return 0 }
   mut frame = dict(4)
   frame["data"] = raw
   frame["width"] = width
   frame["height"] = height
   frame["channels"] = 4
   frame
}

fn load_reference(str p, str name, str output) any {
   def lower = str.lower(p)
   if str.endswith(lower, ".gif") || str.endswith(lower, ".webp") {
      def frame = load_ffmpeg_first_frame(p, name, output)
      if is_dict(frame) { return frame }
      print("[gltf:sheet:reference-decode-fail] " + name)
      return 0
   }
   img.load(p)
}

fn blit(any sheet, any source, int left, int top, int width, int height) bool {
   if !is_dict(source) { return false }
   def int sw = int(source.get("width", 0))
   def int sh = int(source.get("height", 0))
   def int sc = int(source.get("channels", 0))
   def src = source.get("data", 0)
   def dst = sheet.get("data", 0)
   if sw <= 0 || sh <= 0 || sc < 1 || sc > 4 || !src || !dst { return false }
   def f64 scale = float(min(float(width) / float(sw), float(height) / float(sh)))
   def int dw = int(max(1, int(float(sw) * scale)))
   def int dh = int(max(1, int(float(sh) * scale)))
   def int ox = left + (width - dw) / 2
   def int oy = top + (height - dh) / 2
   mut int y = 0
   while y < dh {
      def int sy = y * sh / dh
      mut int x = 0
      while x < dw {
         def int sx = x * sw / dw
         def int sp = (sy * sw + sx) * sc
         def int dp = ((oy + y) * SHEET_W + ox + x) * 4
         def int r = load8(src, sp)
         def int g = sc >= 3 ? load8(src, sp + 1) : r
         def int b = sc >= 3 ? load8(src, sp + 2) : r
         def int a = sc == 4 ? load8(src, sp + 3) : (sc == 2 ? load8(src, sp + 1) : 255)
         store8(dst, (r * a + 34 * (255 - a)) / 255, dp)
         store8(dst, (g * a + 36 * (255 - a)) / 255, dp + 1)
         store8(dst, (b * a + 40 * (255 - a)) / 255, dp + 2)
         store8(dst, 255, dp + 3)
         x += 1
      }
      y += 1
   }
   true
}

fn write_sheet(any sheet, str output, int page) bool {
   def p = path.join(output, "sheet-" + to_str(page) + ".png")
   def saved = img.save(sheet, p, "png")
   if !is_ok(saved) || !fs.is_file(p) { print("[gltf:sheet:fail] " + p) return false }
   print("[gltf:sheet] " + p)
   true
}

fn run(str manifest, str captures, str output) int {
   def loaded = file_read(manifest)
   if is_err(loaded) { return 1 }
   if !fs.is_dir(output) && !bool(run_capture(["mkdir", "-p", output], [], nil, false).get("ok", false)) { return 1 }
   def font = ttf.load_path("etc/assets/fonts/jetbrains.ttf")
   if !font { print("gltf_sheet: font load failed") return 1 }
   mut sheet = img.create(SHEET_W, SHEET_H, [34, 36, 40, 255])
   mut count, page, missing = 0, 1, 0
   def entries = str.split(unwrap(loaded), "\n")
   for raw in entries {
      def str model = str.strip(to_str(raw))
      if model.len == 0 { continue }
      def str basename = path.basename(model)
      def str name = str.str_slice(basename, 0, basename.len - (str.endswith(str.lower(basename), ".glb") ? 4 : 5))
      def str ref_path = reference_path(path.dirname(path.dirname(model)))
      def str shot_path = path.join(captures, name + ".png")
      def slot = count % 8
      def x = (slot % 2) * TILE_W * 2
      def y = (slot / 2) * (TILE_H + LABEL_H)
      def label = img.create(TILE_W * 2, LABEL_H, [34, 36, 40, 255])
      def title = to_str(count + 1) + ". " + name + "  [Khronos | Ny viewport]"
      def labeled = img.draw_text(label, font, title, 8, 3, 15, [230, 235, 242, 255])
      _ = blit(sheet, labeled, x, y, TILE_W * 2, LABEL_H)
      if ref_path.len == 0 || !blit(sheet, load_reference(ref_path, name, output), x + 4, y + LABEL_H, TILE_W - 8, TILE_H - 4) {
         print("[gltf:sheet:missing-reference] " + name)
         missing += 1
      }
      mut capture = img.load(shot_path)
      if is_dict(capture) && int(capture.get("width", 0)) == 1600 && int(capture.get("height", 0)) == 900 {
         capture = img.crop(capture, VIEWPORT_X, VIEWPORT_Y, VIEWPORT_W, VIEWPORT_H)
      }
      if !blit(sheet, capture, x + TILE_W + 4, y + LABEL_H, TILE_W - 8, TILE_H - 4) {
         print("[gltf:sheet:missing-capture] " + name)
         missing += 1
      }
      count += 1
      if count % 8 == 0 {
         if !write_sheet(sheet, output, page) { return 1 }
         sheet = img.create(SHEET_W, SHEET_H, [34, 36, 40, 255])
         page += 1
         _ = __heap_collect(2)
      }
   }
   if count % 8 != 0 && !write_sheet(sheet, output, page) { return 1 }
   print("gltf_sheet: " + to_str(count) + " models; missing images=" + to_str(missing))
   missing == 0 && count > 0 ? 0 : 1
}

def cli = args()
exit(run(to_str(cli.get(1, "build/gltf-testing-manifest-native.txt")), to_str(cli.get(2, "build/gltf-testing-renders")), to_str(cli.get(3, "build/gltf-testing-sheets"))))
