;; Real EXR -> BC6H -> hardware pixels; run headless Vulkan or native GL.
use core
use core.os
use core.common as common
use core.os.ffi as ffi
use core.math.parse.img.exr as exr
use core.os.render as gfx
use core.os.render.viewer.graphics.texture.bcn as bc
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.renderer as vr
use core.os.render.viewer.base.shared.utils as ru
use core.os.render.backend.gl as gl
use core.os.render.backend.gl.state as gs
use core.os.render.viewer.graphics.trace.output as exr_writer
use core.os.render.viewer.base.host.runtime as viewer

;; Standard uncompressed scanline FLOAT EXR, with non-display-range values.
;; The header builder is the same one used by the bucket renderer.
fn make_exr(int w, int h, bool varied=false) str {
   def int head = 313
   def int row = 8 + w * 12
   def int size = head + 8*h + row*h
   def ptr raw = malloc(size + 32)
   def str out = init_str(raw, size)
   memset(out, 0, size)
   store32(out, 0x01312f76, 0) store32(out, 2, 4)
   mut int pos = exr_writer._attribute(out, 8, "channels", "chlist", 55)
   for c in [66,71,82] {
      store8(out, c, pos) store32(out, 2, pos+2)
      store32(out, 1, pos+10) store32(out, 1, pos+14)
      pos += 18
   }
   pos = exr_writer._attribute(out, pos+1, "compression", "compression", 1)+1
   for name in ["dataWindow","displayWindow"] {
      pos = exr_writer._attribute(out, pos, name, "box2i", 16)
      store32(out, w-1, pos+8) store32(out, h-1, pos+12)
      pos += 16
   }
   pos = exr_writer._attribute(out, pos, "lineOrder", "lineOrder", 1)+1
   pos = exr_writer._attribute(out, pos, "pixelAspectRatio", "float", 4)
   store32(out, 0x3f800000, pos)
   pos = exr_writer._attribute(out, pos+4, "screenWindowCenter", "v2f", 8)+8
   pos = exr_writer._attribute(out, pos, "screenWindowWidth", "float", 4)
   store32(out, 0x3f800000, pos)
   assert(pos+5 == head, "EXR header")
   for y in range(h) {
      def int base = head + 8*h + row*y
      store32(out, base, head+8*y)
      store32(out, y, base) store32(out, 12*w, base+4)
      for x in range(w) {
         ;; A descending ramp forces the BC6H anchor endpoint swap.
         def f64 scale = varied ? (x % 4 < 2 ? 2.0 : 0.5) : 1.0
         store32_f32(out, scale, base+8+4*x)
         store32_f32(out, 2.0*scale, base+8+4*(w+x))
         store32_f32(out, 4.0*scale, base+8+4*(2*w+x))
      }
   }
   out
}

def use_gl = common.env_truthy("NY_TEST_BCN_GL")
def soft = use_gl && common.env_truthy("NY_GL_SOFTWARE_DRAW")
def backend = use_gl ? gfx.BACKEND_GL : gfx.BACKEND_VK
assert(gfx.set_backend_type(backend) && gfx.init_window(128,96,"BC6H HDR",0,false,false,1), "native init")
assert(gfx.get_active_backend() == int(backend), "backend")

fn fmt(int id) int { use_gl ? gl.texture_format(id) : vk.texture_format(id) }
def path = temp_dir() + "/ny-bcn-hdr-" + to_str(pid()) + ".exr"
def str source = make_exr(7,5)
assert(is_ok(file_write(path, source)), "real EXR fixture")
def im = exr.load_hdr_path(path)
assert(is_dict(im) && im.get("linear_hdr",false) && int(im.get("format")) == 97, "linear HDR decoder")
def data = im.get("data")
assert(data.len == 7*5*8 && load16(data,0)==0x4400 && load16(data,2)==0x4000 && load16(data,4)==0x3c00 && load16(data,6)==0x3c00, "EXR radiance survives decode")
def legacy = exr.load_path(path)
assert(legacy.get("data").len == 7*5*4 && !legacy.get("linear_hdr",false), "legacy display decode unchanged")
def int tex = viewer.load_equirect_skybox(path)
print(["source texture",tex,fmt(tex)])
assert(tex > 0 && fmt(tex) == (soft ? 37 : 143), "actual viewer loads BC6H or display fallback")
mut int cached = tex

if !soft {
   assert(gfx.texture_hdr_cache_ready(path), "BC6 cache")
   gfx.texture_destroy(tex)
   cached = gfx.texture_try_load_hdr_cached(path)
   assert(cached > 0 && fmt(cached)==143, "BC6 native cache reload")
}

def varied_path = path + "-varied.exr"
assert(is_ok(file_write(varied_path, make_exr(7,5,true))), "varied EXR")
def varied = gfx.texture_load_hdr(varied_path)
assert(varied > 0 && fmt(varied) == (soft ? 37 : 143), "varied native texture")

if use_gl && !soft {
   ;; Ask the native GL implementation for decoded float pixels, including
   ;; the final mip. An RGBA8 roundtrip cannot satisfy these values.
   def p = gs._proc("glGetTexImage")
   assert(p, "native float readback available")
   def ptr px = zalloc(7*5*16)
   gl.bind_texture(cached)
   ffi.void5(p, 0x0de1, 0, 0x1908, 0x1406, px)
   print(["GL HDR",load32_f32(px,0),load32_f32(px,4),load32_f32(px,8)])
   assert(abs(load32_f32(px,0)-4.0)<0.12 && abs(load32_f32(px,4)-2.0)<0.07 && abs(load32_f32(px,8)-1.0)<0.04, "native BC6H HDR values")
   gl.bind_texture(varied)
   ffi.void5(p, 0x0de1, 0, 0x1908, 0x1406, px)
   print(["GL HDR varied",load32_f32(px,0),load32_f32(px,32)])
   assert(abs(load32_f32(px,0)-8.0)<0.25 && abs(load32_f32(px,32)-2.0)<0.07, "anchor swap and endpoint indices")
   ;; Average first 3 pixels then last 4 in the odd 7-wide image, with
   ;; repeated downsample levels. The final mip must remain HDR.
   ffi.void5(p, 0x0de1, 2, 0x1908, 0x1406, px)
   print(["GL HDR final mip",load32_f32(px,0),load32_f32(px,4),load32_f32(px,8)])
   assert(load32_f32(px,0)>3.0 && load32_f32(px,0)<8.0, "linear HDR mip")
   free(px)
} elif !use_gl {
   ;; Compare the actual sky shader to an uncompressed FP16 texture. At
   ;; -4 EV all three HDR channels lie within the display range; an LDR
   ;; clamped sample cannot match. A half-float mip chain also verifies
   ;; the unsupported-compression fallback upload format.
   def int n = bc.half_mip_bytes(7,5,true)
   def ptr half = malloc(n)
   assert(bc.generate_half_mips(__ffi_untag_ptr(data),7,5,half,n), "half mip chain")
   def ref = vk.create_texture_ex(7,5,half,97,1,10497,33071,true,n)
   free(half)
   assert(ref > 0 && fmt(ref)==97, "float reference/fallback")
   def identity = [1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
   mut samples = []
   for id in [cached,ref] {
      assert(gfx.begin_frame_clear(gfx.BLACK), "sky frame")
      gfx.set_view_proj(identity)
      gfx.set_model_matrix(identity)
      assert(vr.configure_lighting(identity,false,false,0.0,0.0,-4.0,0,0,0.0,0.0,1.0,0.0,1.0,1.0,1.0,false,false), "exposure")
      assert(gfx.draw_skybox(int(id)), "sky draw")
      gfx.request_frame_capture()
      assert(gfx.end_frame(), "sky submit")
      def fb = gfx.read_framebuffer()
      def ptr px = gfx._snapshot_data_ptr(fb.get("data"))
      def int off = (48*int(fb.get("width"))+64)*4
      def rgb = [load8(px,off),load8(px,off+1),load8(px,off+2)]
      samples = samples.append(rgb)
      free(px)
   }
   print(["VK sky HDR",samples])
   def a = samples[0]
   def b = samples[1]
   assert(a[0]>110 && a[0]<145 && a[1]>65 && a[1]<100 && a[2]>25 && a[2]<60, "exposed HDR pixels, not clipped or double-gamma")
   for c in range(3) { assert(abs(int(a[c])-int(b[c]))<=4, "BC6H and float sky match") }
   ;; Both IBL words must skip the legacy display gamma conversion, not
   ;; just the dedicated sky vertex flag. Compare a lit material under
   ;; native BC6H vs linear float and against the default no-map fallback.
   def ptr vertices = zalloc(6*64)
   gfx.push_vertex(vertices, -0.8,-0.8,0.5, 0.0,0.0,gfx.WHITE)
   gfx.push_vertex(vertices+64, 0.8,-0.8,0.5, 1.0,0.0,gfx.WHITE)
   gfx.push_vertex(vertices+128, 0.8,0.8,0.5, 1.0,1.0,gfx.WHITE)
   gfx.push_vertex(vertices+192, -0.8,-0.8,0.5, 0.0,0.0,gfx.WHITE)
   gfx.push_vertex(vertices+256, 0.8,0.8,0.5, 1.0,1.0,gfx.WHITE)
   gfx.push_vertex(vertices+320, -0.8,0.8,0.5, 0.0,1.0,gfx.WHITE)
   mut mesh = gfx.mesh_create_cpu(vertices,6,false,{"unlit":false,"no_cull":true})
   def ptr slab = ru.pack_material_slab({"double_sided":true})
   mesh["material_slab"] = slab
   mut lit = []
   for id in [cached,ref,-1] {
      assert(gfx.begin_frame_clear(gfx.BLACK), "IBL frame")
      gfx.set_view_proj(identity)
      gfx.set_model_matrix(identity)
      gfx.set_cam_pos(0.0,0.0,3.0)
      gfx.set_scene_lights([])
      gfx.set_env_tex(int(id))
      gfx.set_env_spec_tex(int(id))
      assert(vr.configure_lighting(identity,false,false,0.0,0.0,-4.0,0,0,0.0,0.0,1.0,0.0,1.0,1.0,1.0,false,false), "IBL exposure")
      assert(gfx.draw_mesh(mesh), "IBL lit mesh")
      gfx.request_frame_capture()
      assert(gfx.end_frame(), "IBL submit")
      def fb = gfx.read_framebuffer()
      def ptr px = gfx._snapshot_data_ptr(fb.get("data"))
      def int off = (48*int(fb.get("width"))+64)*4
      lit = lit.append([load8(px,off),load8(px,off+1),load8(px,off+2)])
      free(px)
   }
   print(["VK IBL HDR",lit])
   for c in range(3) { assert(abs(int(lit[0][c])-int(lit[1][c]))<=5,"BC6H and float material IBL match") }
   assert(int(lit[0][0])>int(lit[2][0])+20,"HDR environment affects lit material")
   vk.wait_idle()
   mesh["material_slab"] = 0
   free(slab)
   gfx.mesh_destroy(mesh)
   gfx.texture_destroy(ref)
} else {
   assert(!gfx.texture_hdr_cache_ready(path), "fallback cannot persist misleading native cache")
   def word = gs._soft_sample_tex(cached,0.5,0.5)
   print(["GL display fallback",word])
   assert((word&255)>200 && ((word>>8)&255)>170 && ((word>>16)&255)>160, "tonemapped display fallback")
}

gfx.texture_destroy(cached)
gfx.texture_destroy(varied)
file_remove(path) file_remove(varied_path)
gfx.shutdown()
print("BCN-HDR-GPU-OK " + (soft ? "GL-FALLBACK" : (use_gl ? "GL" : "VK")))
