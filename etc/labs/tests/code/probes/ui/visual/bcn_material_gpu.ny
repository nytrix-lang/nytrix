;; Native Vulkan: NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/bcn_material_gpu.ny
;; Native GL: NY_TEST_BCN_GL=1 NY_UI_BACKEND=x11 build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/bcn_material_gpu.ny
use core
use core.os
use core.common as common
use core.math.parse.img as image
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.gl as gl
use core.os.render.backend.gl.state as gl_state
use core.os.render.viewer.base.shared.utils as ru
use core.os.render.viewer.interface.toolkit.icons as icons

def use_gl = common.env_truthy("NY_TEST_BCN_GL")
def use_soft = use_gl && common.env_truthy("NY_GL_SOFTWARE_DRAW")
def backend = use_gl ? gfx.BACKEND_GL : gfx.BACKEND_VK
assert(gfx.set_backend_type(backend) && gfx.init_window(256,96,"BCn material",0,false,false,1), "native window")
assert(gfx.get_active_backend() == int(backend), "native backend")

fn actual_format(int id) int { use_gl ? gl.texture_format(id) : vk.texture_format(id) }
def ptr rgba = zalloc(7 * 5 * 4)
def root = temp_dir() + "/ny-bcn-material-" + to_str(pid())
def im = {"width": 7, "height": 5, "channels": 4, "data": rgba}

;; Exercise the decoded upload entry point used by glTF predecode. Distinct
;; usages of one image path must never alias a cached texture of another kind.
fn upload(str path, str usage, int format, int word, int expected, bool mips=false) int {
   for i in range(35) { store32(rgba, word, i * 4) }
   def int id = gfx.texture_upload_image_ex(im, path, format, mips, true, 0, 10497, 10497, "", false, usage)
   print(["encoded", usage, id, actual_format(id)])
   assert(id > 0 && actual_format(id) == (use_soft ? format : expected), "automatic native BC selection or RGBA fallback")
   id
}

def opaque = upload(root + "-shared", "base_color", 43, 0xff0000ff, 132, true)
def alpha = upload(root + "-alpha", "base_color", 43, 0x800000ff, 138)
def mask = upload(root + "-shared", "occlusion", 37, 0xffd02080, 139)
def normal = upload(root + "-normal", "normal", 37, 0xffee80bf, use_gl ? 37 : 141, true)
def bad_normal = upload(root + "-badnormal", "normal", 37, 0xff0080bf, 37)
def hero = upload(root + "-hero", "hero", 43, 0xff808080, 146)
def data = upload(root + "-shared", "metallic_roughness", 37, 0xff00ff00, 131)
assert(opaque != mask && mask != data && opaque != data, "usage-aware cache identities")

;; Public URI path and on-disk native block cache round-trip.
def filename = root + ".png"
for i in range(35) { store32(rgba, 0xff00ff00, i * 4) }
def bytes png_pixels = bytes(7 * 5 * 4)
memcpy(png_pixels, rgba, png_pixels.len)
assert(is_ok(image.save({"width":7,"height":5,"channels":4,"data":png_pixels}, filename)), "write real RGBA PNG")
def png = gfx.texture_load_gltf(filename, "", "base_color", 0)
assert(png > 0 && actual_format(png) == (use_soft ? 43 : 132), "decoded PNG automatically compressed or RGBA fallback")
assert(gfx.texture_destroy(png), "remove live cache entry")
mut cached = gfx.texture_try_load_cached_ex(filename, 43, false, 0, 10497, 10497, "base_color")
print(["disk cache", cached, actual_format(cached)])

if use_soft {
   assert(cached < 0, "unsupported compression does not persist a misleading cache entry")
   cached = gfx.texture_load_gltf(filename, "", "base_color", 0)
   assert(cached > 0 && actual_format(cached) == 43, "source can be reloaded after fallback")
} else {
   assert(cached > 0 && actual_format(cached) == 132, "disk cache stores and reloads native block format")
}

def ui = gfx.texture_load_ex(filename, 37, false, true, 0, 10497, 10497, true, "ui")
assert(ui > 0 && actual_format(ui) == (use_soft ? 37 : 145), "display-space static UI selects BC7 without sRGB decode")
def icon = icons.icon_tex("tree", 48)
print(["immutable viewer icon", icon, actual_format(icon)])
assert(icon > 0 && actual_format(icon) == (use_soft ? 37 : 145), "actual immutable SVG icon selects BC7 or RGBA fallback")
assert(icons.icon_tex("tree", 48) == icon, "immutable icon cache")
def ids = [opaque, alpha, mask, normal, bad_normal, hero, data, cached, ui]

if use_soft {
   ;; Exercise the software renderer's actual texture sampler, independent of
   ;; the generic software triangle projection path.
   def expected_words = [0xff0000ff, 0x800000ff, 0xffd02080, 0xffee80bf, 0xff0080bf, 0xff808080, 0xff00ff00, 0xff00ff00, 0xff00ff00]
   for i in range(ids.len) {
      assert(gl_state._soft_sample_tex(int(ids[i]), 0.5, 0.5) == int(expected_words[i]), "software fallback samples original RGBA")
   }
} else {
   assert(gfx.begin_frame_clear(gfx.BLACK), "begin native frame")
   gfx.set_ortho_2d(0.0,256.0,0.0,96.0)
   gfx.set_unlit(true)
   for i in range(ids.len) {
      assert(gfx.draw_rect_tex(4.0 + float(i % 5) * 44.0, i < 5 ? 4.0 : 48.0, 32.0, 32.0, int(ids[i]), 1.0, 1.0, 1.0, 1.0), "draw automatic texture")
   }
   gfx.request_frame_capture()
   assert(gfx.end_frame(), "submit native frame")
   def fb = gfx.read_framebuffer()
   assert(is_dict(fb), "native readback")
   def ptr px = gfx._snapshot_data_ptr(fb.get("data"))
   def int w = int(fb.get("width"))
   def int h = int(fb.get("height"))
   assert(px && w > 0 && h > 0, "native pixels")
   def int rx = int(20.0 * float(w) / 256.0)
   def int ry = int(20.0 * float(h) / 96.0)
   def flipped = load8(px, (ry * w + rx) * 4) < 230
   def expected = [[255,0,0], [128,0,0], use_soft ? [128,32,208] : [128,0,0], use_gl ? [191,128,238] : [191,128,0], [191,128,0], use_gl && !use_soft ? [55,55,55] : [128,128,128], [0,255,0], [0,255,0], [0,255,0]]
   for i in range(ids.len) {
      def int x = int(float(20 + (i % 5) * 44) * float(w) / 256.0)
      def int y0 = int(float(i < 5 ? 20 : 64) * float(h) / 96.0)
      def int y = flipped ? h - 1 - y0 : y0
      def int off = (y * w + x) * 4
      def int r = load8(px, off)
      def int g = load8(px, off + 1)
      def int b = load8(px, off + 2)
      def e = expected[i]
      print(["sample", i, r, g, b])
      assert(int(abs(r - int(e[0]))) <= 5 && int(abs(g - int(e[1]))) <= 5 && int(abs(b - int(e[2]))) <= 5, "native automatic BC decode")
   }
   free(px)
}

if !use_gl {
   ;; Use the renderer's actual packed normal word and lit material shader.
   ;; The same surface rendered with RGB and BC5 normals must agree.
   for i in range(35) { store32(rgba, 0xffee80bf, i * 4) }
   def raw = gfx.texture_create_rgba(7, 5, rgba, 37, 0)
   assert(raw > 0, "RGB reference normal")
   def identity = [1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
   def ptr vertices = zalloc(6 * 64)
   gfx.push_vertex(vertices, -0.8,-0.8,0.5, 0.0,0.0,gfx.WHITE)
   gfx.push_vertex(vertices+64, 0.8,-0.8,0.5, 1.0,0.0,gfx.WHITE)
   gfx.push_vertex(vertices+128, 0.8,0.8,0.5, 1.0,1.0,gfx.WHITE)
   gfx.push_vertex(vertices+192, -0.8,-0.8,0.5, 0.0,0.0,gfx.WHITE)
   gfx.push_vertex(vertices+256, 0.8,0.8,0.5, 1.0,1.0,gfx.WHITE)
   gfx.push_vertex(vertices+320, -0.8,0.8,0.5, 0.0,1.0,gfx.WHITE)
   mut normal_mesh = gfx.mesh_create_cpu(vertices, 6, false, {"unlit":false,"no_cull":true})
   assert(is_dict(normal_mesh), "lit normal reference geometry")
   mut samples = []
   for tid in [raw, normal, bad_normal] {
      assert(gfx.begin_frame_clear(gfx.BLACK), "normal frame")
      gfx.set_view_proj(identity)
      gfx.set_model_matrix(identity)
      gfx.set_scene_lights([{"type":"directional","direction":[0.0,0.0,-1.0],"color":[1.0,1.0,1.0],"intensity":3.0}])
      def ptr mat = ru.pack_material_slab({"normal_tex_word":ru.pack_normal_tex_word(int(tid), 0), "double_sided":true})
      assert(mat, "material slab")
      normal_mesh["material_slab"] = mat
      assert(gfx.draw_mesh(normal_mesh), "draw lit normal map")
      gfx.request_frame_capture()
      assert(gfx.end_frame(), "normal submit")
      def cap = gfx.read_framebuffer()
      def ptr pixels = gfx._snapshot_data_ptr(cap.get("data"))
      def int stride = int(cap.get("width"))
      def int o = (48 * stride + 128) * 4
      samples = samples.append(load8(pixels, o))
      free(pixels)
      normal_mesh["material_slab"] = 0
      free(mat)
   }
   print(["normal light samples",samples])
   assert(int(samples[0]) > 50 && int(abs(int(samples[0]) - int(samples[1]))) <= 5 && int(abs(int(samples[0]) - int(samples[2]))) > 20, "BC5 Z reconstruction matches RGB normal under lighting")
   vk.wait_idle()
   gfx.mesh_destroy(normal_mesh)
   gfx.texture_destroy(raw)
}

if !use_gl { vk.wait_idle() }
for id in ids { gfx.texture_destroy(int(id)) }
gfx.texture_destroy(icon)
file_remove(filename)
free(rgba)
gfx.shutdown()
print("BCN-MATERIAL-GPU-OK " + (use_soft ? "GL-FALLBACK" : (use_gl ? "GL" : "VK")))
