;; Native Vulkan: NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/bcn_dds_gpu.ny
;; Native OpenGL: NY_TEST_BCN_GL=1 NY_UI_BACKEND=x11 xvfb-run -a build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/bcn_dds_gpu.ny
use core
use core.os
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.texture as tex
use core.os.render.backend.vk as vk
use core.os.render.backend.gl as gl

def use_gl = common.env_truthy("NY_TEST_BCN_GL")
def backend = use_gl ? gfx.BACKEND_GL : gfx.BACKEND_VK

fn actual_format(int id) int { use_gl ? gl.texture_format(id) : vk.texture_format(id) }

fn put_bits(bytes p, int start, int bit, int count, int value) {
   mut i = 0
   while i < count {
      def b = bit + i
      def off = start + (b >> 3)
      if (value & (1 << i)) != 0 { store8(p, load8(p, off) | (1 << (b & 7)), off) }
      i += 1
   }
}

fn dds(int dxgi, int format, int levels=1, int w=8, int h=8) bytes {
   def p = bytes(148 + tex.bc_mip_bytes(w, h, format, levels))
   store32(p, 0x20534444, 0)
   store32(p, 124, 4)
   store32(p, 0xa1007, 8)
   store32(p, h, 12)
   store32(p, w, 16)
   store32(p, tex.bc_level_bytes(w, h, format), 20)
   store32(p, levels, 28)
   store32(p, 32, 76)
   store32(p, 4, 80)
   store32(p, 0x30315844, 84)
   store32(p, 0x401008, 108)
   store32(p, dxgi, 128)
   store32(p, 3, 132)
   store32(p, 1, 140)
   store32(p, 3, 144)
   def block = tex.bc_block_bytes(format)
   mut off = 148
   while off < p.len {
      if format == 131 || format == 132 { ;; BC1: red base, green tails.
         store16(p, off < 180 ? 0xf800 : 0x07e0, off)
      } elif format == 137 || format == 138 { ;; BC3: opaque blue.
         store8(p, 255, off)
         store16(p, 0x001f, off + 8)
      } elif format == 139 { ;; BC4: R=1.
         store8(p, 255, off)
      } elif format == 141 { ;; BC5: R=G=1.
         store8(p, 255, off)
         store8(p, 255, off + 8)
      } elif format == 145 || format == 146 { ;; BC7 mode 6: white endpoints, zero indices.
         put_bits(p, off, 6, 1, 1)
         put_bits(p, off, 7, 56, 0x00ffffffffffffff)
         put_bits(p, off, 63, 2, 3)
      }
      ;; BC6H mode 0, zero endpoints/indices, is black.
      off += block
   }
   p
}

def root = temp_dir() + "/ny-bcn-gpu-" + to_str(pid())
assert(gfx.set_backend_type(backend) && gfx.init_window(256, 96, "BCn DDS probe", 0, false, false, 1), "native render initialization")
assert(gfx.get_active_backend() == int(backend), "requested native backend")
def entries = [[71, 131, 3], [77, 137, 1], [80, 139, 1], [83, 141, 1], [95, 143, 1], [98, 145, 1], [99, 146, 1]]
mut ids = []
mut paths = []
def ptr rgba = zalloc(8 * 8 * 4)
for entry in entries {
   def format = int(entry[1])
   def p = root + "-" + to_str(format) + ".dds"
   def int tw = format == 131 ? 7 : 8
   def int th = format == 131 ? 5 : 8
   def contents = dds(int(entry[0]), format, int(entry[2]), tw, th)
   assert(is_ok(file_write(p, contents)), "write deterministic BC DDS")
   def id = gfx.texture_load_ex(p, format, true, false, 0)
   print(["load", format, id, actual_format(id)])
   assert(id > 0 && actual_format(id) == format, "native BC image creation in declared format")
   def size = gfx.texture_size(id)
   assert(int(size[0]) == tw && int(size[1]) == th, "native BC extent")
   assert(!gfx.texture_update_rgba(id, 8, 8, rgba), "reject raw RGBA update on compressed texture")
   ids = ids.append(id)
   paths = paths.append(p)
}

free(rgba)

;; A shared authored source must not alias a color and a linear map in cache.
def path = to_str(paths[0])
def gray_path = root + "-gray.dds"
def gray_dds = dds(71, 131)
for off in range(148, gray_dds.len, 8) { store16(gray_dds, 0x8410, off) }
assert(is_ok(file_write(gray_path, gray_dds)), "write gray BC1 source")
def color = gfx.texture_load_gltf(gray_path, "", "base_color", 0)
def data = gfx.texture_load_gltf(gray_path, "", "metallic_roughness", 0)
assert(color > 0 && data > 0 && color != data && actual_format(color) == 132 && actual_format(data) == 131, "material color/data views are distinct")
def normal = gfx.texture_load_gltf(to_str(paths[3]), "", "normal", 0)

if use_gl { assert(normal < 0, "fixed-function GL cannot reconstruct BC5 normal Z") }
else { assert(normal > 0 && actual_format(normal) == 141, "Vulkan material accepts BC5 XY normals") }
assert(gfx.texture_load_ex(path, 137, true, false, 0) < 0, "mismatched DDS format cannot reuse a live slot")
def malformed = root + "-bad.dds"
def short = bytes(128)
assert(is_ok(file_write(malformed, short)), "write malformed DDS")
assert(gfx.texture_load_ex(malformed, 131, true, false, 0) < 0, "malformed DDS rejected")
assert(gfx.begin_frame_clear(gfx.color_hex("#404040")), "begin native frame")
gfx.set_ortho_2d(0.0, 256.0, 0.0, 96.0)
gfx.set_unlit(true)
for i in range(7) {
   assert(gfx.draw_rect_tex(4.0 + float(i % 5) * 44.0, i < 5 ? 4.0 : 48.0, 32.0, 32.0, int(ids[i]), 1.0, 1.0, 1.0, 1.0), "draw compressed texture")
}

assert(gfx.draw_rect_tex_uv(92.0, 48.0, 32.0, 32.0, int(ids[0]), 0.0, 0.0, 16.0, 16.0, 1.0, 1.0, 1.0, 1.0), "draw minified compressed mip chain")
assert(gfx.draw_rect_tex(136.0, 48.0, 32.0, 32.0, color, 1.0, 1.0, 1.0, 1.0), "draw sRGB material view")
assert(gfx.draw_rect_tex(180.0, 48.0, 32.0, 32.0, data, 1.0, 1.0, 1.0, 1.0), "draw linear material view")
gfx.request_frame_capture()
assert(gfx.end_frame(), "submit native frame")
def fb = gfx.read_framebuffer()
assert(is_dict(fb), "native compressed image readback")
def ptr px = gfx._snapshot_data_ptr(fb.get("data", 0))
assert(px, "capture pixels")
def int w = int(fb.get("width", 0))
def int h = int(fb.get("height", 0))
assert(w > 0 && h > 0, "capture extent")
print(["framebuffer", w, h])

;; Read solid interior pixels, allowing either framebuffer Y convention.
def int rx = int(20.0 * float(w) / 256.0)
def int ry = int(20.0 * float(h) / 96.0)
def flipped = load8(px, (ry * w + rx) * 4) < 230
def expected = [[255, 0, 0], [0, 0, 255], [255, 0, 0], [255, 255, 0], [0, 0, 0],
   [255, 255, 255], [255, 255, 255], [0, 255, 0], use_gl ? [59, 57, 59] : [132, 130, 132], [132, 130, 132]]
for i in range(10) {
   def int x = int(float(20 + (i % 5) * 44) * float(w) / 256.0)
   def int y0 = int(float(i < 5 ? 20 : 64) * float(h) / 96.0)
   def y = flipped ? h - 1 - y0 : y0
   def o = (y * w + x) * 4
   def r, g, b = load8(px, o), load8(px, o + 1), load8(px, o + 2)
   def e = expected[i]
   print(["sample", i, r, g, b])
   assert(int(abs(r - int(e[0]))) <= 5 && int(abs(g - int(e[1]))) <= 5 && int(abs(b - int(e[2]))) <= 5, "correct native BC sample and mip/color-space behavior")
}

free(px)

if !use_gl { vk.wait_idle() }
for id in ids { gfx.texture_destroy(int(id)) }

if normal > 0 && normal != int(ids[3]) { gfx.texture_destroy(normal) }
gfx.texture_destroy(color)
gfx.texture_destroy(data)
for p in paths { file_remove(to_str(p)) }
file_remove(malformed)
file_remove(gray_path)
gfx.shutdown()
print("BCN-DDS-GPU-OK " + (use_gl ? "GL" : "VK"))
