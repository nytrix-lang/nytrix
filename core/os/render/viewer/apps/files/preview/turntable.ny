;; Orthographic turntable for static triangle previews. The worker exclusively
;; owns the depth and color buffers until the frame is ready for upload.
module core.os.render.viewer.apps.files.preview.turntable(render, launch, poll, close, edge)
use core
use core.math (min, max, sin, cos, sqrt)
use core.os (thread_spawn, thread_join)
use core.os.atomic as atom
use core.os.render.viewer.engine.editor.inspect.finishes as finishes

def edge = 448
def size = edge * edge * 4

;; Bound raster work independently of triangle count: a dense or malformed
;; asset can cover the entire image thousands of times.
def raster_budget = edge * edge * 64

fn _shade(f64 nx, f64 ny, f64 nz,int finish) int {
   def length = sqrt(nx * nx + ny * ny + nz * nz)
   if length < 1e-10 { return 0 }
   def scale = nz < 0.0 ? -1.0 / length : 1.0 / length
   def key = max(0.0, (-0.48 * nx - 0.68 * ny + 0.55 * nz) * scale)
   def rim = 1.0 - nz * scale
   def fill = 0.13 + 0.77 * key + 0.10 * rim
   if finish>0 && finish<=finishes.factors.len {
      ;; The software turntable approximates the engine finish using a fixed studio light.
      def factors=finishes.factors[finish-1]
      def spec=key*key*(1.0-float(factors[4]))*(0.2+0.3*float(factors[3]))
      def red=int(255.0*min(1.0,float(factors[0])*fill+spec))
      def green=int(255.0*min(1.0,float(factors[1])*fill+spec))
      def blue=int(255.0*min(1.0,float(factors[2])*fill+spec))
      return red | (green << 8) | (blue << 16) | 0xff000000
   }
   def red = int(52.0 + 181.0 * fill)
   def green = int(36.0 + 174.0 * fill)
   def blue = int(88.0 + 151.0 * fill + 14.0 * rim)
   red | (green << 8) | (blue << 16) | 0xff000000
}

fn _triangle(ptr xy, ptr depth, ptr pixels, int remaining, ptr stop,int finish) int {
   def ax = load32_f32(xy, 0)
   def ay = load32_f32(xy, 4)
   def az = load32_f32(xy, 8)
   def bx = load32_f32(xy, 12)
   def by = load32_f32(xy, 16)
   def cx = load32_f32(xy, 24)
   def cy = load32_f32(xy, 28)
   def ux = bx - ax
   def uy = by - ay
   def uz = load32_f32(xy, 20) - az
   def vx = cx - ax
   def vy = cy - ay
   def vz = load32_f32(xy, 32) - az
   def area = ux * vy - uy * vx
   if area > -0.00001 && area < 0.00001 { return 0 }
   def color = _shade(uy * vz - uz * vy, uz * vx - ux * vz, area,finish)
   def left = max(0, int(min(ax, min(bx, cx))))
   def right = min(edge - 1, int(max(ax, max(bx, cx))))
   def top = max(0, int(min(ay, min(by, cy))))
   def bottom = min(edge - 1, int(max(ay, max(by, cy))))
   def work = max(0, right - left + 1) * max(0, bottom - top + 1)
   if work == 0 { return 0 }
   if work > remaining { return -1 }
   def du = vy / area
   def dv = -uy / area
   mut int y = top
   while y <= bottom {
      if stop && (y & 15) == 0 && atom.atomic_load(stop) != 0 { return -2 }
      def dy = float(y) + 0.5 - ay
      def dx = float(left) + 0.5 - ax
      mut f64 u = (dx * vy - dy * vx) / area
      mut f64 v = (dy * ux - dx * uy) / area
      mut int x = left
      while x <= right {
         if u >= 0.0 && v >= 0.0 && u + v <= 1.0 {
            def int pos = (y * edge + x) * 4
            def z = az + u * uz + v * vz
            if z > load32_f32(depth, pos) {
               store32_f32(depth, z, pos)
               store32(pixels, color, pos)
            }
         }
         u += du
         v += dv
         x += 1
      }
      y += 1
   }
   work
}

fn render(str points, f64 yaw, f64 tilt, f64 zoom, ptr stop=0, any buffers=nil) dict {
   if points.len == 0 || points.len > 3600000 || points.len % 36 != 0 { return {} }
   def ptr pixels = is_dict(buffers) ? buffers.get("pixels") : bytes_new_raw(size + 1)
   def ptr depth = is_dict(buffers) ? buffers.get("depth") : malloc(size)
   if !depth { return {} }
   defer { if !is_dict(buffers) { free(depth) } }
   if !pixels { return {} }
   def ptr tri = malloc(36)
   if !tri { return {} }
   defer { free(tri) }
   memset(pixels, 0, size)
   memset(depth, 0, size)
   def stretch=is_dict(buffers) ? float(buffers.get("stretch",1.0)) : 1.0
   def finish=is_dict(buffers) ? int(buffers.get("finish",0)) : 0
   def sx = sin(yaw)
   def cx = cos(yaw)
   def sy = sin(tilt)
   def cy = cos(tilt)
   def scale = float(edge) * 0.92 * max(0.35, min(2.5, zoom))
   def half = float(edge) * 0.5
   mut int off = 0
   mut int remaining = raster_budget
   mut bool limited = false
   while off < points.len {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      mut int k = 0
      while k < 36 {
         def x = load32_f32(points, off + k)
         def y = load32_f32(points, off + k + 4)*stretch
         def z = load32_f32(points, off + k + 8)
         def near = z * cx - x * sx
         store32_f32(tri, half + scale * (x * cx + z * sx), k)
         store32_f32(tri, half - scale * (y * cy - near * sy), k + 4)
         store32_f32(tri, scale * (2.0 + near * cy + y * sy), k + 8)
         k += 12
      }
      def work = _triangle(tri, depth, pixels, remaining, stop,finish)
      if work == -2 { return {} }
      if work == -1 { limited = true break }
      remaining -= work
      off += 36
   }
   if stop && atom.atomic_load(stop) != 0 { return {} }
   if is_dict(buffers) { return {"ready":true, "limited":limited} }
   {"data":init_str(pixels, size), "width":edge, "height":edge, "channels":4, "limited":limited}
}

fn _worker(dict job) {
   def frame = render(job.get("points"), job.get("yaw"), job.get("tilt"), job.get("zoom"), job.get("stop"), job)
   job["limited"] = frame.get("limited", false)
   atom.atomic_store(job.get("done"), frame.len > 0 ? 1 : -1)
}

fn launch(dict p, str points) bool {
   if p.get("rotation", 0) { return false }
   if !p.get("orbitPixels", 0) { p["orbitPixels"] = malloc(size) }
   if !p.get("orbitDepth", 0) { p["orbitDepth"] = malloc(size) }
   if !p.get("orbitPixels") || !p.get("orbitDepth") { return false }
   def job = {"pixels":p.get("orbitPixels"), "depth":p.get("orbitDepth"), "points":points,
      "stretch":p.get("stretch",1.0),"finish":p.get("finish",0),
      "yaw":p.get("yaw"), "tilt":p.get("tilt"), "zoom":p.get("magnify"), "stop":atom.atomic_i64(), "done":atom.atomic_i64()}
   if job.get("done") && job.get("stop") {
      def thread = thread_spawn(_worker, job)
      if int(thread) > 0 { p["rotation"] = thread p["renderJob"] = job return true }
   }
   atom.atomic_free(job.get("done"))
   atom.atomic_free(job.get("stop"))
   false
}

fn _join(dict p) {
   _ = thread_join(p.get("rotation"))
   atom.atomic_free(p.get("renderJob").get("stop"))
   atom.atomic_free(p.get("renderJob").get("done"))
   p["rotation"] = 0
   p["renderJob"] = {}
}

fn poll(dict p, bool discard) bool {
   if !p.get("rotation", 0) { return false }
   def job = p.get("renderJob")
   if discard { atom.atomic_store(job.get("stop"), 1) }
   def result = atom.atomic_load(job.get("done"))
   if result == 0 { return false }
   def publish = result == 1 && atom.atomic_load(job.get("stop")) == 0
   if publish { p["renderLimited"] = job.get("limited", false) }
   _join(p)
   publish
}

fn close(dict p) {
   if p.get("rotation", 0) {
      atom.atomic_store(p.get("renderJob").get("stop"), 1)
      _join(p)
   }
   for key in ["orbitPixels", "orbitDepth"] {
      if p.get(key, 0) { free(p.get(key)) p[key] = 0 }
   }
}
