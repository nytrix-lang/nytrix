;; Native Vulkan:
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/virtual_texture_gpu.ny
use core
use core.math (abs)
use core.os (temp_dir, pid, ticks, file_remove)
use core.os.render as gfx
use core.os.render.viewer.graphics.texture as tex
use core.os.render.viewer.graphics.texture.virtual as vt
use core.os.render.backend.vk as vk

fn sample(ptr pixels, int width, int height, int x, int y, int r, int g, int b, str label) {
   def off = (y * width + x) * 4
   def ar, ag, ab = load8(pixels, off), load8(pixels, off + 1), load8(pixels, off + 2)
   print([label, ar, ag, ab])
   assert(int(abs(ar - r)) <= 5 && int(abs(ag - g)) <= 5 && int(abs(ab - b)) <= 5, label)
}

fn capture() dict {
   gfx.request_frame_capture()
   assert(gfx.end_frame(), "submit frame")
   def fb = gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width")) == 256 && int(fb.get("height")) == 96, "native capture")
   fb
}

fn frame() {
   assert(gfx.begin_frame_clear(gfx.BLACK), "begin native frame")
   gfx.set_ortho_2d(0.0, 256.0, 0.0, 96.0)
   gfx.set_unlit(true)
}

fn quad(dict s, f64 x, f64 u0, f64 u1) {
   assert(vt.draw(s, x, 0.0, 64.0, 96.0, u0, 0.0, u1, 96.0 / 2048.0), "virtual texture quad")
}

fn midpoint(dict s, f64 x) {
   ;; Odd pixel width aligns the central pixel exactly to the page boundary.
   assert(vt.draw(s, x, 0.0, 33.0, 96.0, 111.5 / 2048.0, 0.0, 144.5 / 2048.0, 96.0 / 2048.0),
      "sample neighbouring gutters")
}

fn exercise() {
   def size = 2048
   def n = tex.rgba_mip_total_bytes(size, size)
   def ptr source = malloc(n)
   assert(source, "source mip allocation")
   defer { free(source) }
   ;; Diagnostic authored mip colors deliberately differ. This establishes
   ;; whether the GPU selected the requested tile, a resident parent, or
   ;; the independent tail rather than mistaking a cache hit for a draw.
   for y in range(size) {
      for x in range(size) {
         def c = x < 128 ? 0 : (x < 256 ? 255 : (x < 384 ? 192 : 64))
         store32(source, 0xff000000 | c | (c << 8) | (c << 16), (y * size + x) * 4)
      }
   }
   mut off = size * size * 4
   mut dim = size / 2
   while dim >= 1 {
      def c = dim > 128 ? 0xff785028 : (dim == 128 ? 0xff302010 : 0xff104060)
      for i in range(dim * dim) { store32(source, c, off + i * 4) }
      off += dim * dim * 4
      dim = dim >> 1
   }
   def root = temp_dir() + "/ny-vt-gpu-" + to_str(pid()) + "-" + to_str(ticks())
   def color_file = root + "-color"
   def linear_file = root + "-data"
   defer { _ = file_remove(color_file) _ = file_remove(linear_file) }
   assert(vt.pack(color_file, size, 43, source, n) && vt.pack(linear_file, size, 37, source, n), "pack both color spaces")
   assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
      gfx.init_window(256, 96, "Virtual texture residency", 0, false, false, 1), "native Vulkan")
   assert(gfx.get_active_backend() == int(gfx.BACKEND_VK), "no mock fallback")
   defer { gfx.shutdown() }
   def color = vt.open(color_file, 1)
   def linear = vt.open(linear_file, 1)
   def conventional = vt.open(linear_file, 1)
   assert(color.len > 0 && linear.len > 0 && conventional.len > 0, "source opens")
   defer { assert(vt.close(conventional) && vt.close(linear) && vt.close(color), "close owned resources") }
   assert(vt.attach(color) && vt.attach(linear) && vt.attach(conventional, false), "attach resident tail and atlas")
   assert(vt.stats(color).get("live") && vt.stats(linear).get("live") && !vt.stats(conventional).get("live"),
      "custom GPU pipeline and explicit conventional fallback")
   assert(vk.texture_format(int(color.get("atlas"))) == 43 &&
      vk.texture_format(int(linear.get("atlas"))) == 37 &&
      vk.texture_format(int(color.get("indirection"))) == 37, "color and data atlas formats")
   ;; No tile resident. Both custom shader and ordinary texture fallback
   ;; show the same mip-tail content.
   frame()
   quad(color, 0.0, 0.0, 64.0/2048.0)
   quad(linear, 64.0, 0.0, 64.0/2048.0)
   quad(conventional, 128.0, 0.0, 64.0/2048.0)
   def a = capture()
   def ptr ap = a.get("data")
   sample(ap, 256, 96, 32, 48, 16, 32, 48, "missing color page uses tail")
   sample(ap, 256, 96, 96, 48, 16, 32, 48, "missing data page uses tail")
   sample(ap, 256, 96, 160, 48, 16, 32, 48, "ordinary fallback matches")
   free(ap)
   ;; Load a coarser authored parent only. Fine sampling finds the parent.
   assert(vt.request(color, 1, 0, 0) && vt.stream(color, 1) == 1, "stream parent")
   frame()
   quad(color, 0.0, 0.0, 64.0/2048.0)
   assert(vt.draw(color, 64.0, 0.0, 64.0, 96.0, 0.0, 0.0, 128.0/2048.0, 192.0/2048.0), "minified parent")
   def b = capture()
   def ptr bp = b.get("data")
   sample(bp, 256, 96, 32, 48, 40, 80, 120, "missing fine page resolves to parent")
   sample(bp, 256, 96, 96, 48, 40, 80, 120, "derivative selects mip one")
   free(bp)
   ;; Single-slot caches deliberately cannot hold both adjacent pages.
   ;; The second page has the real first-page gutter, so hardware linear
   ;; filtering across the boundary still produces the expected sample.
   assert(vt.request(color, 0, 1, 0) && vt.stream(color, 1) == 1, "replace parent with color page")
   assert(vt.request(linear, 0, 1, 0) && vt.stream(linear, 1) == 1, "stream linear page")
   assert(vt.resident_slot(color, 1, 0, 0) == -1, "evicted parent invalidated")
   frame()
   midpoint(color, 0.0)
   midpoint(linear, 64.0)
   quad(color, 128.0, 128.0/2048.0, 192.0/2048.0)
   quad(color, 192.0, 0.0, 64.0/2048.0)
   def c = capture()
   def ptr cp = c.get("data")
   sample(cp, 256, 96, 16, 48, 188, 188, 188, "sRGB gutter blends in linear light")
   sample(cp, 256, 96, 80, 48, 128, 128, 128, "linear data gutter stays linear")
   sample(cp, 256, 96, 160, 48, 255, 255, 255, "resident base page")
   sample(cp, 256, 96, 224, 48, 16, 32, 48, "eviction exposes tail, not reused slot")
   free(cp)
   ;; Move to a third logical page. The old indirection must not sample
   ;; the recycled physical slot, even across consecutive submitted frames.
   assert(vt.request(color, 0, 2, 0) && vt.stream(color, 1) == 1, "move visible page")
   frame()
   quad(color, 0.0, 128.0/2048.0, 192.0/2048.0)
   quad(color, 64.0, 256.0/2048.0, 320.0/2048.0)
   assert(vt.draw(color, 128.0, 0.0, 64.0, 96.0, 0.0, 0.0, 1.0, 1.0), "deep minification")
   def d = capture()
   def ptr dp = d.get("data")
   sample(dp, 256, 96, 32, 48, 16, 32, 48, "old mapping invalid")
   sample(dp, 256, 96, 96, 48, 192, 192, 192, "recycled physical page")
   sample(dp, 256, 96, 160, 48, 96, 64, 16, "deep mip-tail sampling")
   free(dp)
   assert(int(vt.stats(color).get("resident")) == 1 && int(vt.stats(color).get("evictions")) == 2, "one-slot residency bound")
}

exercise()
print("VIRTUAL-TEXTURE-GPU-OK")
