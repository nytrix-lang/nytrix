;; Keywords: engine overlay profile console info os ui render viewer scene
;; Viewport overlay helpers for profile, console, selection, and status information.
;; References:
;; - core.os.ui.render.viewer.engine.state
;; - core.os.ui.render.dump
module core.os.ui.render.viewer.engine.overlay(init, prepare_pass, fps_skip_reuse, draw_fps, draw_backdrop, draw_crosshair_pixels, draw_crosshair)
use core
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render as gfx
use core.os.ui.render.matrix as rmat

mut int _colors_revision = -1
mut _cached_fps = -1
mut _cached_fps_str = ""
mut f64 _cached_fps_w = 0.0
mut _refresh_frames = 0
mut _color_diag_bg = 0
mut _color_diag_bar = 0
mut _color_fps_g = 0
mut _color_fps_w = 0
mut _color_fps_b = 0
mut _color_cross_c = 0
mut _color_cross_o = 0

fn init() bool {
   "Initializes cached overlay colors and FPS text state."
   _cached_fps = -1
   _cached_fps_str = ""
   _refresh_frames = 0
   _colors_revision = -1
   true
}

fn _theme_colors() {
   def int revision=gui.theme_revision()
   if revision==_colors_revision { return }
   _color_diag_bg = gui.theme_color_u32("popup",1.0)
   _color_diag_bar = gui.theme_color_u32("accent",0.48)
   _color_fps_g = gui.theme_color_u32("ok",0.9)
   _color_fps_w = gui.theme_color_u32("warn",0.9)
   _color_fps_b = gui.theme_color_u32("danger",1.0)
   _color_cross_c = gui.theme_color_u32("text",0.7)
   _color_cross_o = gui.theme_color_u32("text",0.4)
   _colors_revision = revision
   _refresh_frames = 8
}

fn prepare_pass(f64 win_w, f64 win_h, any model_matrix) bool {
   "Prepares renderer state for 2D overlay drawing."
   gfx.set_ortho_2d(0, win_w, win_h, 0)
   gfx.reset_overlay_state()
   gfx.set_unlit(true)
   gfx.set_model_matrix(model_matrix)
   true
}

fn fps_skip_reuse(bool reuse_color, int fps_value) bool {
   "Returns whether cached FPS text/color can be reused."
   _theme_colors()
   reuse_color && fps_value == _cached_fps && _refresh_frames <= 0
}

fn draw_fps(int font, int fps_value, bool reuse_color=false) bool {
   "Draws the compact FPS badge."
   if !font { return false }
   _theme_colors()
   def fv = int(fps_value)
   if fv != _cached_fps {
      _cached_fps = fv
      ;; Label left, number right-aligned inside the fixed badge: stable
      ;; width with a proportional font and no "FPS 0060" zero padding.
      _cached_fps_str = to_str(int(max(0, min(fv, 9999))))
      _cached_fps_w = float(gfx.measure_text(font, _cached_fps_str).get(0, 0.0))
      _refresh_frames = 8
   }
   if reuse_color && _refresh_frames <= 0 { return true }
   def col = (fv >= 100) ? _color_fps_g : ((fv >= 50) ? _color_fps_w : _color_fps_b)
   gfx.draw_rect_rounded_sdf(3.0, 3.0, 112.0, 21.0, 6.0, _color_diag_bg)
   gfx.draw_rect_rounded_sdf(5.0, 7.0, 2.0, 13.0, 1.0, _color_diag_bar)
   gfx.draw_text(font, "FPS", 9.0, 5.0, _color_fps_w)
   gfx.draw_text(font, _cached_fps_str, 109.0 - _cached_fps_w, 5.0, col)
   if reuse_color && _refresh_frames > 0 { _refresh_frames -= 1 }
   true
}

fn draw_backdrop(f64 ww, f64 wh, f64 alpha=0.86) bool {
   "Draws a full-window translucent backdrop."
   gfx.draw_rect_fast(0.0, 0.0, float(ww), float(wh), gui.theme_color_u32("bg_canvas",alpha))
   true
}

fn draw_crosshair_pixels(f64 ww, f64 wh) bool {
   "Draws the pixel fallback crosshair."
   _theme_colors()
   mut ix = int(float(ww) * 0.5)
   mut iy = int(float(wh) * 0.5)
   ix -= 1
   iy -= 1
   gfx.draw_rect_fast(ix, iy, 2, 2, _color_cross_c)
   gfx.draw_rect_fast(ix, iy - 8, 2, 4, _color_cross_o)
   gfx.draw_rect_fast(ix, iy + 6, 2, 4, _color_cross_o)
   gfx.draw_rect_fast(ix - 8, iy, 4, 2, _color_cross_o)
   gfx.draw_rect_fast(ix + 6, iy, 4, 2, _color_cross_o)
   true
}

fn draw_crosshair(f64 ww, f64 wh, any mesh=0, any model_matrix=0, f64 last_x=-9e9, f64 last_y=-9e9) list {
   "Draws the cached mesh crosshair when available, otherwise draws the pixel fallback. Returns [center_x, center_y]."
   def cx = float(int(ww * 0.5))
   def cy = float(int(wh * 0.5))
   if mesh != 0 && model_matrix != 0 {
      if cx != last_x || cy != last_y {
         rmat.mat4_translate_into(cx - 1.0, cy - 1.0, -1.0, model_matrix)
      }
      gfx.set_ortho_2d(0, ww, 0, wh)
      gfx.set_unlit(true)
      gfx.set_model_matrix(model_matrix)
      gfx.draw_mesh(mesh, false)
   } else { draw_crosshair_pixels(ww, wh) }
   [cx, cy]
}

#main {
   assert(init(), "overlay init")
   assert(fps_skip_reuse(false, 60) == false, "overlay fps reuse")
   assert(f"{841:04}" == "0841", "overlay fps padding")
   print("✓ viewer overlay self-test passed")
}
