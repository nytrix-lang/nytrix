;; Keywords: render ui post process screen effects vignette tint invert scanlines grain fade letterbox glow
;; Screen-space effects drawn over a finished 2D or 3D frame.
;; References:
;; - core.os.render
;;
;;
;; Each effect is one or more full-screen passes built from vertex-colored
;; triangles and a blend state (set_blend_mode / set_blend_factors), so the
;; same code runs on Vulkan, GL (which has no programmable post pass here) and
;; the mock renderer. Call apply(w, h, t) after the scene and before the UI,
;; with a Y-down orthographic projection over the framebuffer:
;;
;;   gfx.set_ortho_2d(0.0, w, h, 0.0)
;;   postfx.apply(w, h, gfx.get_time())
;;
;; Effects, in the order they are drawn:
;;   tint       multiplies the frame by a color (color grading)
;;   glow       screen-blends a color: lifts the shadows toward it
;;   invert     replaces every color with its complement
;;   fade       mixes the frame toward a color by an amount
;;   grain      animated film grain
;;   scanlines  darkened rows every few pixels (CRT look)
;;   vignette   darkens toward the edges and corners
;;   letterbox  black bars to a wider aspect ratio
;;
;; Every effect is off until enabled and has one `amount` (set_amount); tint,
;; glow and fade also take a color (set_effect_color).
module core.os.render.viewer.graphics.effects.postfx(
   prepare_scene, sun_key, sun_now, render_peel_composite, render_scene_transparency, scene_peel_requested, prepare_voxel_shadow, EFFECTS, effect_index, enable, toggle, enabled, enabled_mask, set_mask, disable_all,
   set_amount, amount, set_effect_color, effect_color, apply, last_passes
)

use core
use core.os.render.viewer.graphics.effects.style as scene_look
use core.math (min, max, floor, cos, sin, sqrt, PI)
use core.os.render.backend.vk.renderer as vk_pass
use core.os.render.backend.vk.depth.peel as peel
use core.os.render.backend.vk.lighting.prepass as light_prepass
use core.os.render.viewer.graphics.visibility.hiz as hiz
use core.os.render.viewer.graphics.geometry.matrix as matrices
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.lighting.cascades as shadow_cascades
use core.common as common
use core.os.render.viewer.base.diagnostics.dump as pass_profile
use core.os.render as gfx
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.str as str
use core.os.render.viewer.engine.editor.voxel as voxel_edit
use core.os.render.viewer.engine.game as game
use core.os.render.viewer.base.shared as shared

def EFFECTS = ["tint", "glow", "invert", "fade", "grain", "scanlines", "vignette", "letterbox"]
def int _PEEL_DRAW_FLAG=0x40000000
def int _N = 8

;; Per-effect amounts and colors live in raw f64 slots, the enable flags in an
;; int mask: no bools or floats stored in lists or dicts.
mut int _mask = 0
mut ptr _amounts = 0
mut ptr _colors = 0
mut ptr _vb = 0
mut int _vb_cap = 0
mut int _vb_n = 0
mut int _passes = 0

fn _init() bool {
   if _amounts { return true }
   _amounts = malloc(_N * 8)
   _colors = malloc(_N * 3 * 8)
   if !_amounts || !_colors { return false }
   ;; Defaults chosen to read clearly at amount 1 without hiding the frame.
   def list amts = [1.0, 0.35, 1.0, 0.45, 0.10, 0.28, 0.65, 2.35]
   def list cols = [[1.0, 0.86, 0.70], [0.20, 0.32, 0.55], [1.0, 1.0, 1.0], [0.02, 0.02, 0.03],
      [1.0, 1.0, 1.0], [0.0, 0.0, 0.0], [0.0, 0.0, 0.0], [0.0, 0.0, 0.0]]
   mut int i = 0
   while i < _N {
      store64_f64(_amounts, float(amts.get(i, 1.0)), i * 8)
      def list c = cols.get(i, [1.0, 1.0, 1.0])
      store64_f64(_colors, float(c.get(0, 1.0)), (i * 3) * 8)
      store64_f64(_colors, float(c.get(1, 1.0)), (i * 3 + 1) * 8)
      store64_f64(_colors, float(c.get(2, 1.0)), (i * 3 + 2) * 8)
      i += 1
   }
   true
}

fn effect_index(str name) int {
   "Returns the index of an effect name in EFFECTS, or -1."
   mut int i = 0
   while i < _N {
      if to_str(EFFECTS.get(i, "")) == name { return i }
      i += 1
   }
   -1
}

fn enable(str name, bool on=true) bool {
   "Turns an effect on or off. Returns false for an unknown name."
   def int i = effect_index(name)
   if i < 0 { return false }
   _init()
   if on { _mask = _mask | (1 << i) } else { _mask = _mask & ~(1 << i) }
   true
}

fn toggle(str name) bool {
   "Flips an effect and returns its new state(false for an unknown name)."
   def int i = effect_index(name)
   if i < 0 { return false }
   enable(name, !enabled(name))
   enabled(name)
}

fn enabled(str name) bool {
   "Returns whether an effect is on."
   def int i = effect_index(name)
   i >= 0 && ((_mask >> i) & 1) == 1
}

fn enabled_mask() int { "Returns the on/off state of all effects as a bit mask in EFFECTS order." _mask }

fn set_mask(int m) any {
   "Sets every effect at once from a bit mask in EFFECTS order."
   _init()
   _mask = m & ((1 << _N) - 1)
   0
}

fn disable_all() any { "Turns every effect off." _mask = 0 0 }

fn set_amount(str name, f64 v) bool {
   "Sets an effect's strength: tint and invert mix 0..1(1 = full effect), glow/fade/grain/scanlines/vignette opacity 0..1, letterbox the target aspect ratio(2.35 = cinemascope)."
   def int i = effect_index(name)
   if i < 0 || !_init() { return false }
   store64_f64(_amounts, v, i * 8)
   true
}

fn amount(str name) f64 {
   "Returns an effect's strength(0 for an unknown name)."
   def int i = effect_index(name)
   if i < 0 || !_init() { return 0.0 }
   def f64 v = load64_f64(_amounts, i * 8)
   v
}

fn set_effect_color(str name, f64 r, f64 g, f64 b) bool {
   "Sets the color of tint, glow or fade."
   def int i = effect_index(name)
   if i < 0 || !_init() { return false }
   store64_f64(_colors, r, (i * 3) * 8)
   store64_f64(_colors, g, (i * 3 + 1) * 8)
   store64_f64(_colors, b, (i * 3 + 2) * 8)
   true
}

fn effect_color(str name) list {
   "Returns an effect's color as [r, g, b]."
   def int i = effect_index(name)
   if i < 0 || !_init() { return [0.0, 0.0, 0.0] }
   def f64 r = load64_f64(_colors, (i * 3) * 8)
   def f64 g = load64_f64(_colors, (i * 3 + 1) * 8)
   def f64 b = load64_f64(_colors, (i * 3 + 2) * 8)
   [r, g, b]
}

fn last_passes() int { "Returns how many draw passes the last apply issued." _passes }

;; ---- vertex stream ------------------------------------------------------------
fn _reserve(int extra) bool {
   def int need = _vb_n + extra
   if need <= _vb_cap { return true }
   mut int cap = _vb_cap < 256 ? 256 : _vb_cap
   while cap < need { cap = cap * 2 }
   def ptr next = malloc(cap * shared.VERTEX_STRIDE)
   if !next { return false }
   if _vb {
      if _vb_n > 0 { __copy_mem(next, _vb, _vb_n * shared.VERTEX_STRIDE) }
      free(_vb)
   }
   mut int i = _vb_n
   while i < cap {
      shared.store_vertex64_typed(next, i, 0.0, 0.0, 0.0, 0.0, 0.0, 0, 0)
      i += 1
   }
   _vb = next
   _vb_cap = cap
   true
}

fn _v(f64 x, f64 y, int col) any {
   def ptr at = _vb + _vb_n * shared.VERTEX_STRIDE
   store32_f32(at, x, shared.OFF_X)
   store32_f32(at, y, shared.OFF_Y)
   store32(at, col, shared.OFF_C)
   _vb_n += 1
}

fn _quad(f64 x0, f64 y0, f64 x1, f64 y1, int c00, int c10, int c11, int c01) any {
   ;; Corners: c00 top-left, c10 top-right, c11 bottom-right, c01 bottom-left.
   if !_reserve(6) { return 0 }
   _v(x0, y0, c00)
   _v(x1, y0, c10)
   _v(x1, y1, c11)
   _v(x0, y0, c00)
   _v(x1, y1, c11)
   _v(x0, y1, c01)
}

fn _flush() bool {
   if _vb_n <= 0 { return false }
   def bool ok = gfx.draw_vertices(_vb, _vb_n, -1)
   _vb_n = 0
   _passes += 1
   ok
}

fn _pack(f64 r, f64 g, f64 b, f64 a) int { gfx.color_pack(r, g, b, a) }

;; ---- effects -------------------------------------------------------------------
fn _amt(int i) f64 { load64_f64(_amounts, i * 8) }

fn _col(int i, int c) f64 { load64_f64(_colors, (i * 3 + c) * 8) }

fn _full(f64 w, f64 h, int col) any { _quad(0.0, 0.0, w, h, col, col, col, col) }

fn _tint(f64 w, f64 h) any {
   ;; dst * mix(1, color, amount): multiply blend, source factor = dst color.
   def f64 a = max(0.0, min(1.0, _amt(0)))
   def f64 r = 1.0 + (_col(0, 0) - 1.0) * a
   def f64 g = 1.0 + (_col(0, 1) - 1.0) * a
   def f64 b = 1.0 + (_col(0, 2) - 1.0) * a
   gfx.set_blend_factors(6, 0)
   _full(w, h, _pack(r, g, b, 1.0))
   _flush()
}

fn _glow(f64 w, f64 h) any {
   ;; Screen blend: src + dst * (1 - src).
   def f64 a = max(0.0, min(1.0, _amt(1)))
   gfx.set_blend_factors(1, 9)
   _full(w, h, _pack(_col(1, 0) * a, _col(1, 1) * a, _col(1, 2) * a, 0.0))
   _flush()
}

fn _invert(f64 w, f64 h) any {
   ;; out = mix(dst, 1 - dst, a). Below a half that is dst * (1 - 2a) + a;
   ;; above, the full complement d' = 1 - dst first, then d' * (2a - 1) + (1 - a).
   def f64 a = max(0.0, min(1.0, _amt(2)))
   if a <= 0.0 { return 0 }
   mut f64 scale = 1.0 - 2.0 * a
   mut f64 lift = a
   if a >= 0.5 {
      gfx.set_blend_factors(7, 0)
      _full(w, h, _pack(1.0, 1.0, 1.0, 1.0))
      _flush()
      scale = 2.0 * a - 1.0
      lift = 1.0 - a
   }
   if scale < 0.999 {
      gfx.set_blend_factors(6, 0)
      _full(w, h, _pack(scale, scale, scale, 1.0))
      _flush()
   }
   if lift > 0.001 {
      gfx.set_blend_factors(1, 1)
      _full(w, h, _pack(lift, lift, lift, 0.0))
      _flush()
   }
}

fn _fade(f64 w, f64 h) any {
   def f64 a = max(0.0, min(1.0, _amt(3)))
   gfx.set_blend_mode(0)
   _full(w, h, _pack(_col(3, 0), _col(3, 1), _col(3, 2), a))
   _flush()
}

;; Grain geometry is immutable between identical derived keys. Keep one
;; CPU stream separate from the shared effect scratch: every apply still
;; submits it to the current frame with the usual blend state.
def int _GRAIN_MAX_VERTICES = 24000 * 6
mut ptr _grain_vb = 0
mut int _grain_cap = 0
mut int _grain_n = 0
mut int _grain_cols = 0
mut int _grain_rows = 0
mut int _grain_seed = 0
mut int _grain_light = 0
mut int _grain_dark = 0

fn _grain_generate(ptr dst, int cols, int rows, int n, int initial_seed, int light, int dark) {
   def int stride = shared.VERTEX_STRIDE
   def int off_x = shared.OFF_X
   def int off_y = shared.OFF_Y
   def int off_c = shared.OFF_C
   def f64 cell = 3.0
   mut int seed = initial_seed
   mut int i = 0
   while i < n {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff
      def int cx = (seed >> 4) % cols
      seed = (seed * 1103515245 + 12345) & 0x7fffffff
      def int cy = (seed >> 4) % rows
      def f64 x = float(cx) * cell
      def f64 y = float(cy) * cell
      def f64 x1 = x + cell * 0.67
      def f64 y1 = y + cell * 0.67
      def int c = (seed & 1024) != 0 ? light : dark
      if dst {
         def ptr at = dst + i * 6 * stride
         ;; Identical triangle order and f64 -> f32 conversion as _quad/_v.
         store32_f32(at, x, off_x)
         store32_f32(at, y, off_y)
         store32(at, c, off_c)
         store32_f32(at, x1, stride + off_x)
         store32_f32(at, y, stride + off_y)
         store32(at, c, stride + off_c)
         store32_f32(at, x1, 2 * stride + off_x)
         store32_f32(at, y1, 2 * stride + off_y)
         store32(at, c, 2 * stride + off_c)
         store32_f32(at, x, 3 * stride + off_x)
         store32_f32(at, y, 3 * stride + off_y)
         store32(at, c, 3 * stride + off_c)
         store32_f32(at, x1, 4 * stride + off_x)
         store32_f32(at, y1, 4 * stride + off_y)
         store32(at, c, 4 * stride + off_c)
         store32_f32(at, x, 5 * stride + off_x)
         store32_f32(at, y1, 5 * stride + off_y)
         store32(at, c, 5 * stride + off_c)
      } else {
         _quad(x, y, x1, y1, c, c, c, c)
      }
      i += 1
   }
}

fn _grain_vertices(int cols, int rows, int n, int initial_seed, int light, int dark) ptr {
   def int count = n * 6
   if _grain_vb && _grain_n == count && _grain_cols == cols && _grain_rows == rows &&
   _grain_seed == initial_seed && _grain_light == light && _grain_dark == dark {
      return _grain_vb
   }
   if count > _grain_cap {
      def int cap = min(_GRAIN_MAX_VERTICES, max(count, _grain_cap * 2))
      def ptr next = malloc(cap * shared.VERTEX_STRIDE)
      if !next { return 0 }
      ;; Initialize the same fixed vertex fields as _reserve. Only the
      ;; position and color words are changed when regenerating grain.
      mut int i = 0
      while i < cap {
         shared.store_vertex64_typed(next, i, 0.0, 0.0, 0.0, 0.0, 0.0, 0, 0)
         i += 1
      }
      if _grain_vb { free(_grain_vb) }
      _grain_vb = next
      _grain_cap = cap
   }
   _grain_generate(_grain_vb, cols, rows, n, initial_seed, light, dark)
   _grain_cols = cols
   _grain_rows = rows
   _grain_seed = initial_seed
   _grain_light = light
   _grain_dark = dark
   _grain_n = count
   _grain_vb
}

fn _grain(f64 w, f64 h, f64 t) any {
   ;; Small light and dark specks, reseeded about 24 times a second.
   def f64 a = max(0.0, min(1.0, _amt(4)))
   if a <= 0.0 { return 0 }
   gfx.set_blend_mode(0)
   def f64 cell = 3.0
   def int cols = int(w / cell) + 1
   def int rows = int(h / cell) + 1
   def int n = min(cols * rows / 6, 24000)
   if n <= 0 || n > 24000 || cols <= 0 || rows <= 0 { return 0 }
   def int seed = (int(floor(t * 24.0)) * 2654435761 + 12345) & 0x7fffffff
   def int light = _pack(1.0, 1.0, 1.0, a)
   def int dark = _pack(0.0, 0.0, 0.0, a * 1.4)
   def ptr vertices = _grain_vertices(cols, rows, n, seed, light, dark)
   if !vertices {
      ;; A failed cache allocation must not publish the old key or drop
      ;; grain when the original scratch stream can still render it.
      _grain_generate(0, cols, rows, n, seed, light, dark)
      return _flush()
   }
   def bool ok = gfx.draw_vertices(vertices, n * 6, -1)
   _passes += 1
   ok
}

fn _scanlines(f64 w, f64 h) any {
   def f64 a = max(0.0, min(1.0, _amt(5)))
   gfx.set_blend_mode(0)
   def int c = _pack(0.0, 0.0, 0.0, a)
   mut f64 y = 0.0
   while y < h {
      _quad(0.0, y, w, y + 1.0, c, c, c, c)
      y = y + 3.0
   }
   _flush()
}

fn _vignette(f64 w, f64 h) any {
   ;; Four edge bands, opaque at the edge, clear at the inner rectangle; the
   ;; corners, covered by two bands, come out darker, as a lens's do.
   def f64 a = max(0.0, min(1.0, _amt(6)))
   gfx.set_blend_mode(0)
   def int edge = _pack(0.0, 0.0, 0.0, a)
   def int clear = _pack(0.0, 0.0, 0.0, 0.0)
   def f64 bx = w * 0.28
   def f64 by = h * 0.28
   _quad(0.0, 0.0, w, by, edge, edge, clear, clear)
   _quad(0.0, h - by, w, h, clear, clear, edge, edge)
   _quad(0.0, 0.0, bx, h, edge, clear, clear, edge)
   _quad(w - bx, 0.0, w, h, clear, edge, edge, clear)
   _flush()
}

fn _letterbox(f64 w, f64 h) any {
   def f64 ratio = max(1.0, _amt(7))
   def f64 inner = w / ratio
   if inner >= h { return 0 }
   def f64 bar = (h - inner) * 0.5
   gfx.set_blend_mode(0)
   def int c = _pack(0.0, 0.0, 0.0, 1.0)
   _quad(0.0, 0.0, w, bar, c, c, c, c)
   _quad(0.0, h - bar, w, h, c, c, c, c)
   _flush()
}

fn apply(f64 w, f64 h, f64 t=0.0) int {
   "Draws the enabled effects over the current frame(w by h, Y-down) and returns the number of passes drawn. Leaves the UI blend mode in effect."
   _passes = 0
   if _mask == 0 || w <= 0.0 || h <= 0.0 || !_init() { return 0 }
   if (_mask & 1) != 0 { _tint(w, h) }
   if (_mask & 2) != 0 { _glow(w, h) }
   if (_mask & 4) != 0 { _invert(w, h) }
   if (_mask & 8) != 0 { _fade(w, h) }
   if (_mask & 16) != 0 { _grain(w, h, t) }
   if (_mask & 32) != 0 { _scanlines(w, h) }
   if (_mask & 64) != 0 { _vignette(w, h) }
   if (_mask & 128) != 0 { _letterbox(w, h) }
   gfx.set_blend_mode(0)
   _passes
}

;; Allocate the light camera once. Scene fit and sun direction can change between frames.
mut list _sun_view = []
mut list _sun_projection = []
mut list _sun_vp = []
mut bool _studio_active = false

;; A captured depth image is reusable only for the exact static opaque mesh
;; that produced it. The renderer additionally checks the full view projection.
;; Unknown grouped/dynamic scenes never receive an automatic revision.
mut bool _hiz_static_valid = false
mut int _hiz_static_generation = 1
mut int _hiz_static_scene = 0
mut int _hiz_static_surface = 0
mut int _hiz_static_slab = 0
mut int _hiz_static_material = 0
mut ?handle _hiz_static_vertex_buffer = 0
mut ?handle _hiz_static_index_buffer = 0
mut int _hiz_static_vertex_offset = 0
mut int _hiz_static_index_offset = 0
mut int _hiz_static_gpu_flags = 0
mut int _hiz_static_geometry = 0
mut int _hiz_static_alpha = 0
mut int _hiz_static_count = 0
mut int _hiz_static_indices = 0
mut list _hiz_static_model = []

fn _hiz_static_surface_revision(dict scene,list model,any surface,bool permitted) int {
   "Certify one immutable, fully opaque mesh as a safe depth snapshot."
   if !permitted || !is_dict(surface) || model.len<16 ||
   surface.get("dynamic_vertices",false) || surface.get("impostor",false) ||
   surface.get("is_lines",false) || surface.get("is_points",false) ||
   surface.get("morphable",false) || surface.get("skinned",false) ||
   surface.get("animated",false) || scene.get("anim_playing",false) ||
   scene.get("anim_time_override",false) || scene.get("anim_gpu_rigid_ready",false) {
      _hiz_static_valid=false
      return 0
   }
   def slab=surface.get("gpu_draw_slab",0)
   def material=surface.get("material_slab",0)
   if !slab || !surface.get("sbuf_handle",0) ||
   int(surface.get("draw_count",surface.get("count",0)))<3 {
      _hiz_static_valid=false
      return 0
   }
   def vertex_buffer=load64_h(slab,0)
   def vertex_offset=int(load64_h(slab,8))
   def index_buffer=load64_h(slab,16)
   def index_offset=int(load64_h(slab,24))
   def gpu_flags=int(load32(slab,40))
   if !vertex_buffer || vertex_offset<0 || index_offset<0 {
      _hiz_static_valid=false
      return 0
   }
   ;; Alpha masking, transparency and the optical transmission layers do not
   ;; provide reliable opaque occlusion. Unknown extensions must fail open.
   def alpha=material ? int(load32(material,24)) : int(surface.get("alpha_u32",0))
   def bsdf0=material ? int(load32(material,36)) : int(surface.get("bsdf0_u32",0))
   def bsdf5=material ? int(load32(material,148)) : int(surface.get("bsdf5_u32",0))
   if (alpha&3)!=0 || (int(surface.get("alpha_u32",alpha))&3)!=0 ||
   ((bsdf0>>16)&255)!=0 || (bsdf5&65535)!=0 {
      _hiz_static_valid=false
      return 0
   }
   def off=model.len>=18 ? 2 : 0
   if float(model[off+3])!=0.0 || float(model[off+7])!=0.0 ||
   float(model[off+11])!=0.0 || float(model[off+15])!=1.0 {
      _hiz_static_valid=false
      return 0
   }
   mut bool equal=_hiz_static_valid && _hiz_static_scene==to_int(scene) &&
   _hiz_static_surface==to_int(surface) && _hiz_static_slab==to_int(slab) &&
   _hiz_static_material==to_int(material) &&
   _hiz_static_vertex_buffer==vertex_buffer && _hiz_static_index_buffer==index_buffer &&
   _hiz_static_vertex_offset==vertex_offset && _hiz_static_index_offset==index_offset &&
   _hiz_static_gpu_flags==gpu_flags &&
   _hiz_static_geometry==int(scene.get("geometry_revision",0)) &&
   _hiz_static_alpha==alpha &&
   _hiz_static_count==int(surface.get("count",0)) &&
   _hiz_static_indices==int(surface.get("draw_index_count",0)) &&
   _hiz_static_model.len==16
   mut i=0
   while i<16 {
      def value=float(model[off+i])
      if !(abs(value)<=1e30) { _hiz_static_valid=false return 0 }
      if equal && float(_hiz_static_model[i])!=value { equal=false }
      i+=1
   }
   if !equal {
      _hiz_static_generation+=1
      _hiz_static_scene=to_int(scene)
      _hiz_static_surface=to_int(surface)
      _hiz_static_slab=to_int(slab)
      _hiz_static_material=to_int(material)
      _hiz_static_vertex_buffer=vertex_buffer
      _hiz_static_index_buffer=index_buffer
      _hiz_static_vertex_offset=vertex_offset
      _hiz_static_index_offset=index_offset
      _hiz_static_gpu_flags=gpu_flags
      _hiz_static_geometry=int(scene.get("geometry_revision",0))
      _hiz_static_alpha=alpha
      _hiz_static_count=int(surface.get("count",0))
      _hiz_static_indices=int(surface.get("draw_index_count",0))
      _hiz_static_model=[]
      for j in range(16) { _hiz_static_model=_hiz_static_model.append(float(model[off+j])) }
   }
   _hiz_static_valid=true
   _hiz_static_generation
}

fn _fit_sun_bounds(list low,list high,f64 dx,f64 dy,f64 dz) {
   if _sun_vp.len != 18 {
      _sun_projection = matrices.mat4_identity()
      _sun_view = matrices.mat4_identity()
      _sun_vp = matrices.mat4_identity()
   }
   def x, y, z = (float(low[0])+float(high[0]))*0.5, (float(low[1])+float(high[1]))*0.5, (float(low[2])+float(high[2]))*0.5
   def w, h, d = float(high[0])-float(low[0]), float(high[1])-float(low[1]), float(high[2])-float(low[2])
   def r = float(max(0.01, sqrt(w*w+h*h+d*d)*0.51))
   def polar = dy > 0.999 || dy < -0.999
   matrices.mat4_look_at_into_xyz(x+2.0*r*dx, y+2.0*r*dy, z+2.0*r*dz, x,y,z,
      0.0, polar ? 0.0 : 1.0, polar ? 1.0 : 0.0, _sun_view)
   matrices.mat4_ortho_into(-r,r,-r,r,r*0.95,r*3.05,_sun_projection)
   matrices.mat4_mul_into(_sun_projection,_sun_view,_sun_vp)
}

mut bool _sc_valid=false
mut dict _sc_casters={}
mut int _sc_w=0
mut int _sc_h=0
mut bool _sc_variance=false
mut int _sc_parts=0
mut int _sc_frames=0
mut list _sc_sun_vp=[]
mut list _sc_mid_vp=[]
mut list _sc_near_vp=[]
mut f64 _sc_px=0.0
mut f64 _sc_py=0.0
mut f64 _sc_pz=0.0
mut f64 _sc_pyaw=0.0
mut f64 _sc_ppitch=0.0
mut int _sc_pheld= -99
mut bool _sc_pfirst=false
mut int _sc_pactive=0
mut int _sc_near_age=0
mut bool _dp_valid=false
mut dict _dp_casters={}
mut int _dp_w=0
mut int _dp_h=0
mut int _dp_parts=0
mut list _dp_vp=[]
mut f64 _dp_px=0.0
mut f64 _dp_py=0.0
mut f64 _dp_pz=0.0
mut f64 _dp_pyaw=0.0
mut f64 _dp_ppitch=0.0
mut int _dp_pheld= -99
mut bool _dp_pfirst=false
mut int _dp_pactive=0
mut int _dp_age=0
def dict _sc_empty_d={}

fn _mat4_max_diff(list a,list b) f64 {
   if a.len!=18 || b.len!=18 { return 1e9 }
   mut f64 best=0.0
   mut int i=2
   while i<18 {
      def f64 d=abs(float(a[i])-float(b[i]))
      if d>best { best=d }
      i+=1
   }
   best
}

fn _copy_mat4_into(list src,list dst) {
   if dst.len!=18 { return }
   mut int i=2
   while i<18 { dst[i]=float(src[i]) i+=1 }
}

fn _geometry_pass(dict mesh, list model, list vp, int pass_id,any surface,int prepared_revision=0,bool screen_hierarchy=false,int cascade=-1,bool variance=false,bool keep_cached=false,int flush_shadow=-1) bool {
   if pass_id==2 { hiz.set_active_revision(0) hiz.set_previous_revision(0) }
   if !vk_pass.begin_geometry_pass(pass_id) { return false }
   gfx.set_view_proj(vp,true,pass_id==1)
   gfx.set_model_matrix(model)
   gfx.reset_overlay_state()
   gfx.set_unlit(false)
   def bool certified_group=pass_id==2 && !is_dict(surface) && prepared_revision>0 &&
   prepared_revision==hiz.group_revision()
   if certified_group { hiz.set_previous_revision(prepared_revision) }
   def drawn = is_dict(surface) ? gfx.draw_mesh(surface) : gfx.draw_mesh_group(mesh)
   if pass_id==1 && cascade<2 && drawn && mesh.contains("cast_world") && mesh.contains("physics") {
      gfx.reset_overlay_state()
      gfx.set_view_proj(vp,true,true)
      gfx.set_unlit(false)
      game.draw_shadow(mesh,mesh["cast_world"])
      gfx.set_unlit(false)
      gfx.set_model_matrix(model)
   }
   def bool valid_group=!certified_group || hiz.previous_revision()==prepared_revision
   hiz.set_previous_revision(0)
   def revision=pass_id==2 && drawn && valid_group ? (prepared_revision>0 ? prepared_revision : int(mesh.get("occlusion_revision",0))) : 0
   def completed=vk_pass.finish_geometry_pass(revision,screen_hierarchy && drawn,cascade,variance,keep_cached,flush_shadow) && drawn
   if pass_id==2 && pass_profile.env_truthy_cached("NYTRIX_VK_HIZ_TRACE") {
      print("HZB-PASS",certified_group,valid_group,drawn,revision,completed)
   }
   if completed && revision>0 { hiz.set_active_revision(revision) }
   completed
}

mut list _sun_seen=[]

fn sun_now() list {
   "Direction to this frame's sun, or [] where no sunlight reaches."
   lighting.sun_blocked ? [] : _sun_seen
}

fn sun_key(dict mesh) list {
   "The scene's sun for this frame: [dx, dy, dz, cast, energy, sky fill, exposure lift].
   Advances the island clock and writes the daylight key into light 0 of the
   scene light slab, as the Vulkan pass does ; the GL backend shares it."
   def a = lighting.azimuth * PI / 180.0
   def e = lighting.elevation * PI / 180.0
   mut dx, dy, dz = sin(a)*cos(e), sin(e), cos(a)*cos(e)
   mut cast = lighting.shadows || lighting.display==5
   if !lighting.override_sun {
      def lights = mesh.get("scene_lights", [])
      if lights.len == 0 {
         dx, dy, dz = -0.40, 0.82, 0.42
      } elif lights[0].get("type", "") == "directional" {
         def dir = lights[0].get("direction")
         dx, dy, dz = -float(dir[0]), -float(dir[1]), -float(dir[2])
      } else { cast = false }
   }
   ;; The island's clock moves the authored sun, and the moon at night.
   mut f64 energy=lighting.override_sun ? lighting.intensity : -1.0
   mut f64 fill=1.0
   mut f64 lift=0.0
   if !lighting.override_sun && !lighting.sun_blocked && daylight.live() && pass_profile.env_trim_cached("NY_DAY")!="0" {
      def list keys=mesh.get("scene_lights",[])
      def any slab=mesh.get("scene_lights_slab",0)
      if keys.len>0 && slab && to_str(keys[0].get("type",""))=="directional" {
         def str hour=pass_profile.env_trim_cached("NY_DAY_HOUR")
         def str span=pass_profile.env_trim_cached("NY_DAY_MINUTES")
         def f64 f=daylight.advance(hour=="" ? 13.968 : str.atof(hour),span=="" ? 24.0 : str.atof(span))
         def list k=daylight.key(f)
         dx, dy, dz = float(k[0]), float(k[1]), float(k[2])
         def ptr base=__ffi_untag_ptr(slab)
         ;; The renderer copies lights only when their revision moves. Without
         ;; this the floor kept the sun of the first frame while its shadows
         ;; followed the clock, and the two drew stripes over each other.
         if abs(load32_f32(base,36)+dx)+abs(load32_f32(base,40)+dy)+abs(load32_f32(base,44)+dz)>0.0004 ||
         abs(load32_f32(base,24)-float(k[6]))+abs(load32_f32(base,12)-float(k[3]))+abs(load32_f32(base,20)-float(k[5]))>0.0004 {
            mesh["scene_lights_revision"]=int(mesh.get("scene_lights_revision",0))+1
         } else {
            dx, dy, dz = -load32_f32(base,36), -load32_f32(base,40), -load32_f32(base,44)
         }
         store32_f32(base,float(k[3]),12)
         store32_f32(base,float(k[4]),16)
         store32_f32(base,float(k[5]),20)
         store32_f32(base,float(k[6]),24)
         store32_f32(base,-dx,36)
         store32_f32(base,-dy,40)
         store32_f32(base,-dz,44)
         ;; A headlamp or flashlight makes the draw state use the
         ;; combined slab. Keep its directional key on the same clock.
         if mesh.get("__rt_lights_on",false) {
            def ptr active=__ffi_untag_ptr(mesh.get("__rt_lights_slab",0))
            if active && active!=base { __copy_mem(active,base,56) }
         }
         if float(k[6])<=0.0 { cast=false }
         energy= -2.0-f
         fill=float(k[7])
         lift=float(k[8])
      }
   }
   if lighting.sun_blocked { cast = false }
   _sun_seen=[dx,dy,dz]
   [dx,dy,dz,cast,energy,fill,lift]
}

fn prepare_scene(dict mesh, list model, list view_proj, any background,any surface=0,bool static_hiz=false,bool outdoor_meadow=false) bool {
   "Render optional depth and emission inputs before the sky and opaque buckets."
   hiz.set_active_revision(0)
   hiz.set_previous_revision(0)
   if pass_profile.env_truthy_cached("NYTRIX_VK_DEPTH_PEEL") { vk_pass.set_mask(0) }
   if !gfx.vk_available() { return false }
   ;; A positive revision certifies an unchanged opaque occluder set, including
   ;; transforms and material visibility. A zero revision must fail open.
   def surface_revision=_hiz_static_surface_revision(mesh,model,surface,
      static_hiz && pass_profile.env_truthy_cached("NYTRIX_VK_HIZ"))
   def bool certify_group=static_hiz && !is_dict(surface) &&
   pass_profile.env_truthy_cached("NYTRIX_VK_HIZ")
   mut list group_signature=[]
   if certify_group { group_signature=gfx.hiz_group_signature(mesh,model) }
   def int group_revision=hiz.certify_group(group_signature)
   def automatic_revision=surface_revision>0 ? surface_revision : group_revision
   def revision=automatic_revision>0 ? automatic_revision : int(mesh.get("occlusion_revision",0))
   def hiz_pass=revision>0 && pass_profile.env_truthy_cached("NYTRIX_VK_HIZ")
   if pass_profile.env_truthy_cached("NYTRIX_VK_HIZ_TRACE") {
      print("HZB-PREPARE",static_hiz,certify_group,surface_revision,group_revision,revision,hiz_pass)
   }
   ;; Inspection of face orientation or optical transport needs no sun
   ;; maps, AO, bloom or surfel history. Keep Hi-Z and peeling independent.
   def bool lit=lighting.display==0
   def want_gibs=(lit || lighting.display==4) && pass_profile.env_truthy_cached("NY_UI_GIBS")
   def peel=pass_profile.env_truthy_cached("NYTRIX_VK_DEPTH_PEEL") &&
   is_dict(surface) && surface.get("gpu_draw_slab",0) &&
   !surface.get("material_slab",0) && !surface.get("mesh_task_data",0) &&
   !surface.get("mesh_dag_task_data",0) && !surface.get("mesh_skin_data",0) &&
   !surface.get("dynamic_vertices",false) && !surface.get("skinned",false) &&
   !surface.get("animated",false) && !surface.get("is_lines",false) &&
   !surface.get("is_points",false) && !surface.get("impostor",false) &&
   (int(surface.get("alpha_u32",0))&3)==0 &&
   (int(surface.get("bsdf0_u32",0))&0x00ff0000)==0 &&
   (int(surface.get("bsdf5_u32",0))&65535)==0
   def active = lighting.active()
   if light_prepass.requested() && pass_profile.env_truthy_cached("NY_UI_LIGHT_PREPASS_TRACE") {
      print("[vk:light-prepass] eligibility",active,_studio_active,static_hiz,is_dict(surface),hiz_pass,want_gibs,peel,
         is_dict(mesh.get("gltf_data",0)),mesh.get("gpu_parts_count",0),mesh.get("scene_lights_count",0),
         mesh.get("has_blend",false),mesh.get("has_optical",false))
   }
   if !active && !_studio_active {
      _sc_valid=false
      ;; An opt-in, single-view static glTF light prepass. Optical/blended
      ;; buckets, editing/deformation, studio effects and other auxiliary
      ;; pass configurations keep the ordinary forward renderer.
      if light_prepass.requested() && static_hiz && !is_dict(surface) &&
      !hiz_pass && !want_gibs && !peel &&
      !pass_profile.env_truthy_cached("NYTRIX_VK_DEPTH_PEEL") &&
      is_dict(mesh.get("gltf_data",0)) &&
      int(mesh.get("scene_lights_count",0))>0 &&
      !mesh.get("has_blend",false) && !mesh.get("has_optical",false) {
         def normal=_geometry_pass(mesh,model,view_proj,5,0)
         def prelit=normal && _geometry_pass(mesh,model,view_proj,6,0)
         gfx.clear_background(background)
         gfx.set_view_proj(view_proj)
         return prelit
      }
      if !hiz_pass && !want_gibs && !peel {
         if pass_profile.env_truthy_cached("NYTRIX_VK_DEPTH_PEEL") {
            _=vk_pass.configure_lighting(view_proj,false,false,0.0,0.0,
               lighting.exposure,lighting.tone,lighting.shader_view(lighting.display),
               0.0,0.0,1.0,-1.0,1.0,1.0,1.0,false,false)
         }
         return false
      }
      ;; Depth-driven meshlet visibility works even when the scene's optional
      ;; lighting and screen-space passes are disabled.
      def captured=(hiz_pass || peel) && _geometry_pass(mesh,model,view_proj,2,surface,peel ? 0 : revision)
      def outgoing=want_gibs && _geometry_pass(mesh,model,view_proj,3,surface)
      def surfels=outgoing && _geometry_pass(mesh,model,view_proj,4,surface)
      if captured || surfels {
         gfx.clear_background(background)
         gfx.set_view_proj(view_proj)
      }
      if peel {
         hiz.set_active_revision(0)
         _=vk_pass.configure_lighting(view_proj,false,captured,0.0,0.0,
            lighting.exposure,lighting.tone,lighting.shader_view(lighting.display),
            0.0,0.0,1.0,-1.0,1.0,1.0,1.0,false,false,
            0.0,false,0.22,0.0,2,0,0,captured)
         if captured { vk_pass.set_mask(_PEEL_DRAW_FLAG) }
      }
      return captured || surfels
   }
   _studio_active = active
   def list key=sun_key(mesh)
   mut dx, dy, dz = float(key[0]), float(key[1]), float(key[2])
   mut cast = bool(key[3]) && (lit || lighting.display==4 || lighting.display==5)
   def f64 energy,fill,lift=float(key[4]),float(key[5]),float(key[6])
   mut shadow, depth = false, false
   mut any cascades=0
   def int sw=vk_pass.get_swapchain_width(),sh=vk_pass.get_swapchain_height()
   vk_pass.shadow_moments(lighting.shadow_mode==2)
   def int tile_w=vk_pass.shadow_width(),tile_h=vk_pass.shadow_height()
   def int parts=int(mesh.get("gpu_parts_count",0))+int(mesh.get("parts_count",0))*65536
   def dict phys_d=mesh.get("physics",_sc_empty_d)
   def dict pl_d=phys_d.get("player",_sc_empty_d)
   def dict dr_d=phys_d.get("drill",_sc_empty_d)
   def int p_active=int(phys_d.get("active",0))
   def f64 px=float(pl_d.get("x",0.0)),py=float(pl_d.get("y",0.0)),pz=float(pl_d.get("z",0.0))
   def f64 pyaw=float(pl_d.get("yaw",0.0)),ppitch=float(pl_d.get("pitch",0.0))
   def int pheld=int(dr_d.get("held",-1))
   def bool pfirst=bool(pl_d.get("first_person",false))
   def bool anim_on=bool(mesh.get("anim_playing",false)) || bool(mesh.get("anim_time_override",false))
   def length = sqrt(dx*dx+dy*dy+dz*dz)
   ;; A preview can switch to Sun visibility before its bounds arrive.
   ;; Skip the map and invalidate cached cascades until the fit is valid.
   def lo=cast ? mesh.get("fit_world_min",mesh.get("min")) : 0
   def hi=cast ? mesh.get("fit_world_max",mesh.get("max")) : 0
   cast=cast && length>0.00001 && is_list(lo) && is_list(hi) && lo.len>=3 && hi.len>=3
   if cast {
      _fit_sun_bounds(lo,hi,dx/length,dy/length,dz/length)
      if lighting.shadow_mode>0 {
         def bool first=mesh.contains("cast_world") && pfirst
         cascades=shadow_cascades.plan(_sun_vp,view_proj,lo,hi,tile_w,tile_h,first)
      }
      if is_dict(cascades) {
         def variance=lighting.shadow_mode==2
         def bool cache_on=!pass_profile.env_present_cached("NY_SHADOW_CACHE") || pass_profile.env_truthy_cached("NY_SHADOW_CACHE")
         def bool sc_match=cache_on && _sc_valid && _sc_w==tile_w && _sc_h==tile_h && _sc_variance==variance && _sc_parts==parts &&
         shadow_cascades.same_casters(_sc_casters,mesh,model,surface)
         def bool dyn_changed=anim_on || p_active>0 || _sc_pactive>0 ||
         abs(px-_sc_px)>0.0005 || abs(py-_sc_py)>0.0005 || abs(pz-_sc_pz)>0.0005 ||
         abs(pyaw-_sc_pyaw)>0.0005 || abs(ppitch-_sc_ppitch)>0.0005 ||
         pheld!=_sc_pheld || pfirst!=_sc_pfirst
         def far_vp=cascades.get("far",_sun_vp)
         def bool need_far=!sc_match || _mat4_max_diff(far_vp,_sc_sun_vp)>0.0001
         def bool need_mid=need_far || _mat4_max_diff(cascades["mid"],_sc_mid_vp)>0.0001 || p_active>0 || _sc_pactive>0 || (_sc_frames&63)==0
         def bool need_near=need_mid || dyn_changed || _mat4_max_diff(cascades["near"],_sc_near_vp)>0.0001 || _sc_near_age>=16
         def bool keep_cached=sc_match && !need_far
         def int flush0=(!need_mid && !need_far) ? 1 : 0
         def int flush1=!need_far ? 1 : 0
         def n=need_near ? _geometry_pass(mesh,model,cascades["near"],1,surface,0,false,0,variance,keep_cached,flush0) : true
         def m=need_mid ? _geometry_pass(mesh,model,cascades["mid"],1,surface,0,false,1,variance,true,flush1) : true
         shadow=need_far ? _geometry_pass(mesh,model,far_vp,1,surface,0,false,2,variance,true,1) : true
         if !n || !m || !shadow {
            ;; The far tile no longer holds the whole sun map, so the single
            ;; map fallback cannot read it: no sun shadow this frame.
            _sc_valid=false
            cascades=0
            shadow=false
         } else {
            if _sc_sun_vp.len!=18 { _sc_sun_vp=matrices.mat4_identity() }
            if _sc_mid_vp.len!=18 { _sc_mid_vp=matrices.mat4_identity() }
            if _sc_near_vp.len!=18 { _sc_near_vp=matrices.mat4_identity() }
            if need_far { _copy_mat4_into(far_vp,_sc_sun_vp) }
            if need_mid { _copy_mat4_into(cascades["mid"],_sc_mid_vp) }
            if need_near { _copy_mat4_into(cascades["near"],_sc_near_vp) _sc_near_age=0 } else { _sc_near_age+=1 }
            ;; Read a kept tile through the matrix it was drawn with. The new
            ;; plan differs by less than the reuse threshold, yet that is
            ;; several times the depth bias: as the sun moved, flat floors
            ;; shaded themselves in bands and teeth until the next redraw.
            cascades["mid"]=_sc_mid_vp
            cascades["near"]=_sc_near_vp
            if !sc_match { shadow_cascades.record_casters(_sc_casters,mesh,model,surface) }
            _sc_px=px _sc_py=py _sc_pz=pz _sc_pyaw=pyaw _sc_ppitch=ppitch _sc_pheld=pheld _sc_pfirst=pfirst _sc_pactive=p_active
            _sc_w=tile_w _sc_h=tile_h _sc_variance=variance _sc_parts=parts _sc_valid=true _sc_frames+=1
         }
      } else { _sc_valid=false shadow = _geometry_pass(mesh, model, _sun_vp, 1,surface) }
   } else { _sc_valid=false }
   def contact = lighting.display==3 ? (lighting.contact>0.0 ? lighting.contact : 1.0) : (lit ? lighting.contact : 0.0)
   def f64 glow=lit ? lighting.bloom : 0.0
   def reflect = lighting.reflections && lighting.display == 0
   ;; The bounce is mostly sunlight: with the sun blocked (buried halls) it
   ;; changed a capture by 0.6/255 on average yet cost 26 ms a frame, so skip it.
   ;; On the outdoor meadow surface, the Museum is buried beneath the turf
   ;; and meadow.glsl uses its own 8000-probe GI rather than the Museum's
   ;; screen-space outgoing buffer. Skipping mode 3 saves ~3.8 ms GPU at 1440x920.
   ;; NY_OUTDOOR_SSGI=1 restores it for A/B.
   def bool skip_outdoor_gi=outdoor_meadow && !reflect && lighting.display==0 && !pass_profile.env_truthy_cached("NY_OUTDOOR_SSGI")
   def gain = lighting.display == 4 ? 1.0 : (lighting.display == 0 && !lighting.sun_blocked && !skip_outdoor_gi ? lighting.indirect : 0.0)
   def radiance = reflect || gain > 0.0
   if contact > 0.0 || (shadow && lighting.trace_contacts()) || glow > 0.0 || radiance || hiz_pass || peel {
      def bool dp_cache_on=!pass_profile.env_present_cached("NY_DEPTH_CACHE") || pass_profile.env_truthy_cached("NY_DEPTH_CACHE")
      def bool dp_dyn_changed=anim_on || p_active>0 || _dp_pactive>0 ||
      abs(px-_dp_px)>0.0005 || abs(py-_dp_py)>0.0005 || abs(pz-_dp_pz)>0.0005 ||
      abs(pyaw-_dp_pyaw)>0.0005 || abs(ppitch-_dp_ppitch)>0.0005 ||
      pheld!=_dp_pheld || pfirst!=_dp_pfirst
      def bool dp_reuse=dp_cache_on && !peel && !hiz_pass && !reflect && _dp_valid &&
      _dp_w==sw && _dp_h==sh && _dp_parts==parts && !dp_dyn_changed &&
      _dp_age<64 && _mat4_max_diff(view_proj,_dp_vp)<=0.00001 &&
      shadow_cascades.same_casters(_dp_casters,mesh,model,surface)
      if dp_reuse {
         depth=true
         _dp_age+=1
      } else {
         depth = _geometry_pass(mesh, model, view_proj, 2,surface,peel ? 0 : revision,reflect)
         if depth && !peel && !hiz_pass && !reflect {
            if _dp_vp.len!=18 { _dp_vp=matrices.mat4_identity() }
            _copy_mat4_into(view_proj,_dp_vp)
            shadow_cascades.record_casters(_dp_casters,mesh,model,surface)
            _dp_w=sw _dp_h=sh _dp_parts=parts
            _dp_px=px _dp_py=py _dp_pz=pz _dp_pyaw=pyaw _dp_ppitch=ppitch
            _dp_pheld=pheld _dp_pfirst=pfirst _dp_pactive=p_active
            _dp_valid=true _dp_age=0
         } else { _dp_valid=false }
      }
   } else { _dp_valid=false }
   def outgoing = (want_gibs || (radiance && depth)) && _geometry_pass(mesh,model,view_proj,3,surface)
   def captured = radiance && depth && outgoing
   def surfels=want_gibs && outgoing && _geometry_pass(mesh,model,view_proj,4,surface)
   if cast || contact > 0.0 || glow > 0.0 || radiance || hiz_pass || surfels || peel {
      gfx.clear_background(background)
      gfx.set_view_proj(view_proj)
   }
   if pass_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] passes", shadow, depth, lighting.tone, lighting.display, dx, dy, dz, _sun_vp) }
   if peel { hiz.set_active_revision(0) }
   ;; The far tile holds the cropped far view (cascades.plan), not the
   ;; whole fitted sun map: the shader reads that tile through sunVP.
   vk_pass.configure_lighting(is_dict(cascades) && _sc_sun_vp.len==18 ? _sc_sun_vp : _sun_vp, shadow, depth, contact, glow,
      lighting.exposure+lift, lighting.tone, scene_look.blocks()>0 ? scene_look.blocks() : lighting.shader_view(lighting.display), dx, dy, dz,
      lighting.sun_blocked ? 0.0 : energy, lighting.red, lighting.green, lighting.blue, lighting.overcast, captured, gain, reflect, lighting.radius, lighting.sun_diameter, lighting.screen_modes(),cascades,lighting.shadow_mode,peel && depth,
      lighting.sun_blocked && lighting.display == 0 ? float(pass_profile.env_int_cached("NY_HALL_SKY_FILL",35,0,100))*0.01 : fill)
   if peel && depth { vk_pass.set_mask(_PEEL_DRAW_FLAG) }
}

fn scene_peel_requested(dict scene) bool {
   "Static triangle groups with actual BLEND materials use bounded depth peeling.
   Refraction needs the ordinary opaque-color capture, and animated/deforming
   geometry cannot be replayed several times without advancing its pose."
   if !pass_profile.env_truthy_cached("NYTRIX_VK_DEPTH_PEEL") || !gfx.vk_available() ||
   !scene.get("has_blend",false) || scene.get("has_optical",false) ||
   scene.get("anim_playing",false) || scene.get("anim_time_override",false) ||
   int(scene.get("anim_count",0))>0 || int(scene.get("skin_count",0))>0 ||
   int(scene.get("morph_target_count",0))>0 || scene.get("physics_edits",false) { return false }
   def parts=scene.get("parts",[])
   if is_list(parts) {
      for part in parts {
         if is_dict(part) && (part.get("is_lines",false) || part.get("is_points",false) ||
            part.get("dynamic_vertices",false) || part.get("impostor",false)) { return false }
      }
   }
   true
}

fn render_scene_transparency(dict scene,list model,list vp,int layers=8) bool {
   "Composite the nearest distinct scene layers using per-fragment material alpha.
   Called after the opaque sky and editor background have been drawn. Depth
   peeling is opt-in and bounded ; layers behind the limit are omitted."
   if !scene_peel_requested(scene) || !vk_pass.peel_prepare(layers) { return false }
   if !vk_pass.capture_temporal_history(peel.color_slot(-1)) { return false }
   hiz.set_active_revision(0)
   vk_pass.set_mask(0)
   mut bool ok=true
   mut i=0
   while i<layers {
      if !vk_pass.peel_layer_begin(i==0 ? -1 : peel.depth_slot(i-1)) { ok=false break }
      gfx.set_view_proj(vp,true)
      gfx.set_model_matrix(model)
      gfx.reset_overlay_state()
      gfx.set_unlit(false)
      def drawn=gfx.draw_mesh_group(scene)
      vk_pass.peel_layer_end()
      if !drawn || !vk_pass.peel_capture(peel.color_slot(i),peel.depth_slot(i)) { ok=false break }
      i+=1
   }
   vk_pass.peel_layer_end()
   vk_pass.set_mask(0)
   gfx.reset_overlay_state()
   gfx.set_unlit(false)
   gfx.clear_depth()
   ;; Failure after extraction began restores the captured background before
   ;; the caller takes the ordinary material path.
   def w=vk_pass.get_swapchain_width()
   def h=vk_pass.get_swapchain_height()
   def params=peel.composite_params(ok ? i : 0,common.reverse_depth())
   def composed=gfx.draw_shader_rect(0.0,0.0,float(w),float(h),peel.composite_pipe(),params,48,64)
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(model)
   if ok && composed && pass_profile.env_truthy_cached("NY_UI_DEPTH_PEEL_TRACE") {
      print("[depth-peel] scene layers="+to_str(i))
   }
   ok && composed
}

fn render_peel_composite(dict scene,list model,list vp,any background,dict surface,
   f64 front_opacity=0.5) bool {
   "Render two static opaque depth layers and source-over the nearest layer
   at an inspection opacity. Call inside an open Vulkan frame in place of its
   ordinary mesh draw. The nearest color layer is captured with alpha-zero
   clear, preserving its actual coverage so outside pixels do not tint the
   rear layer/background. This handles one certified static mesh, not general
   glTF blend/optical transparency."
   if !pass_profile.env_truthy_cached("NYTRIX_VK_DEPTH_PEEL") ||
   !gfx.vk_available() || front_opacity<0.0 || front_opacity>1.0 ||
   !is_dict(surface) || !is_list(background) || background.len<3 { return false }
   if !prepare_scene(scene,model,vp,background,surface) { return false }
   ;; Render the nearest full-color layer without the peel test. A transparent
   ;; clear is crucial: otherwise its captured background becomes an opaque
   ;; overlay and erases pixels that have no front-layer coverage.
   vk_pass.set_mask(0)
   gfx.clear_background([0.0,0.0,0.0,0.0])
   gfx.clear_depth()
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(model)
   if !gfx.draw_mesh(surface) { return false }
   if !vk_pass.capture_scene_color_resume_pass() {
      vk_pass.clear_scene_color_capture()
      return false
   }
   def front=vk_pass.scene_color_capture_texture_id()
   if front<0 {
      vk_pass.clear_scene_color_capture()
      return false
   }
   ;; A new D32 clear lets the strict packed clip-W test select the next
   ;; distinct visible layer. Keep its missing-layer alpha at zero: the
   ;; subsequent Porter-Duff source-over steps use destination alpha to
   ;; detect missing rear pixels. Background is filled exactly once last.
   gfx.clear_background([0.0,0.0,0.0,0.0])
   gfx.clear_depth()
   vk_pass.set_mask(_PEEL_DRAW_FLAG)
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(model)
   if !gfx.draw_mesh(surface) {
      vk_pass.set_mask(0)
      vk_pass.clear_scene_color_capture()
      return false
   }
   vk_pass.set_mask(0)
   ;; Source-over first: where both layers exist, front opacity mixes them.
   def w=vk_pass.get_swapchain_width()
   def h=vk_pass.get_swapchain_height()
   gfx.set_ortho_2d(0.0,float(w),float(h),0.0)
   _=gfx.set_blend_mode(0)
   if !gfx.draw_texture(front,0.0,0.0,1.0,[1.0,1.0,1.0,front_opacity]) {
      vk_pass.clear_scene_color_capture()
      return false
   }
   ;; Complete the nearest surface where there is NO second layer. The
   ;; existing Porter-Duff destination-over operator (source factor
   ;; 1-destination alpha, destination factor 1) restores both RGB and alpha
   ;; at source-only pixels while leaving actual two-layer overlaps alone.
   ;; After that, the same operator fills only still-uncovered background.
   ;; draw_vertices honors Porter-Duff modes, unlike the batched draw_texture
   ;; shortcut; both passes use the renderer's attachment color convention.
   def quad=zalloc(6*64)
   if !quad {
      vk_pass.clear_scene_color_capture()
      return false
   }
   defer { free(quad) }
   def white=gfx.color_pack(1.0,1.0,1.0,1.0)
   gfx.push_vertex(quad,0.0,0.0,0.0,0.0,0.0,white)
   gfx.push_vertex(ptr_add(quad,64),float(w),0.0,0.0,1.0,0.0,white)
   gfx.push_vertex(ptr_add(quad,128),float(w),float(h),0.0,1.0,1.0,white)
   gfx.push_vertex(ptr_add(quad,192),0.0,0.0,0.0,0.0,0.0,white)
   gfx.push_vertex(ptr_add(quad,256),float(w),float(h),0.0,1.0,1.0,white)
   gfx.push_vertex(ptr_add(quad,320),0.0,float(h),0.0,0.0,1.0,white)
   ;; Raw vertex submission uses its per-vertex bindless texture id. The
   ;; regular draw_texture helper fills this automatically; populate it here
   ;; before the Porter-Duff pipeline's raw vertex path.
   for i in range(6) { store32(quad,front,i*64+60) }
   _=gfx.set_blend_mode(4)
   def recovered=gfx.draw_vertices(quad,6,front)
   if recovered {
      def bg=gfx.color_pack(float(background[0]),float(background[1]),float(background[2]),1.0)
      for i in range(6) {
         store32(quad,bg,i*64+20)
         store32(quad,0,i*64+60)
      }
   }
   def result=recovered && gfx.draw_vertices(quad,6,-1)
   _=gfx.set_blend_mode(0)
   vk_pass.clear_scene_color_capture()
   result
}

;; Dynamic voxel geometry uses its live bounds and a fresh orthographic
;; sun map. Do not feed this moving geometry into static Hi-Z or TAA.
fn prepare_voxel_shadow(dict mesh,list model,list receiver_model,list view_proj,any background) bool {
   _sc_valid=false
   hiz.set_active_revision(0)
   if !gfx.vk_available() { return false }
   def a=lighting.azimuth*PI/180.0
   def e=lighting.elevation*PI/180.0
   mut f64 dx=sin(a)*cos(e),dy=sin(e),dz=cos(a)*cos(e)
   mut bool cast=lighting.shadows
   if !lighting.override_sun {
      def lights=mesh.get("scene_lights",[])
      if lights.len==0 { dx=-0.40 dy=0.82 dz=0.42 }
      elif lights[0].get("type","")=="directional" {
         def dir=lights[0].get("direction")
         dx=-float(dir[0]) dy=-float(dir[1]) dz=-float(dir[2])
      } else { cast=false }
   }
   mut bool shadow=false
   def length=sqrt(dx*dx+dy*dy+dz*dz)
   if cast && length>0.00001 {
      def bounds=voxel_edit.shadow_bounds(model)
      if bounds.len==2 {
         def lo=bounds[0],hi=bounds[1]
         if voxel_edit.receivers() {
            def rlo=mesh.get("fit_world_min",mesh.get("min",[]))
            def rhi=mesh.get("fit_world_max",mesh.get("max",[]))
            if rlo.len==3 && rhi.len==3 {
               mut i=0
               while i<3 { lo[i]=min(float(lo[i]),float(rlo[i])) hi[i]=max(float(hi[i]),float(rhi[i])) i+=1 }
            }
         }
         _fit_sun_bounds(lo,hi,dx/length,dy/length,dz/length)
         if vk_pass.begin_geometry_pass(1) {
            gfx.set_view_proj(_sun_vp,true)
            gfx.reset_overlay_state()
            if voxel_edit.receivers() {
               gfx.set_model_matrix(receiver_model)
               gfx.set_unlit(false)
               _=gfx.draw_mesh_group(mesh)
            }
            gfx.set_model_matrix(model)
            def drawn=voxel_edit.draw_shadow()
            shadow=vk_pass.finish_geometry_pass() && drawn
            gfx.clear_background(background)
            gfx.set_view_proj(view_proj)
            if pass_profile.env_truthy_cached("NY_UI_SHADOW_TRACE") { print("[shadow:voxel]",shadow,voxel_edit.prepare(),lo,hi) }
         }
      }
   }
   ;; Clear stale screen-space/cascade state inherited from the ordinary mesh.
   _studio_active=lighting.active()
   def configured=vk_pass.configure_lighting(_sun_vp,shadow,false,0.0,0.0,lighting.exposure,
      lighting.tone,lighting.shader_view(lighting.display),dx,dy,dz,lighting.override_sun ? lighting.intensity : -1.0,
      lighting.red,lighting.green,lighting.blue,lighting.overcast,false,0.0,false,lighting.radius,lighting.sun_diameter)
   shadow && configured
}
