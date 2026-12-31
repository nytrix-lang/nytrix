;; Keywords: viewer gizmo transform axis rotate os ui render
;; Shared transform gizmo geometry, handles, and drawing helpers.
;; References:
;; - core.os.render.viewer.interface.toolkit.gui
;; - core.os.render.viewer.graphics.geometry.matrix
module core.os.render.viewer.interface.toolkit.gizmo(compact_view, metrics, metrics_screen, metrics_pixels, draw_box, draw_box_corners, draw_axes, project_point, axis_tangent, hit_test, hit_test_screen, draw_overlay, transform_space, transform_axes, transform_apply, transform_geometry, transform_pick, transform_begin, transform_update, transform_end, transform_cancel, draw_transform, draw_demo)
use core
use core.math (PI, abs, clamp, cos, max, min, sin, sqrt, atan2, round)
use core.math.float (is_nan,is_inf)
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.window.consts as key
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render as render
use core.os.render.viewer.base.shared (color_u32)
use core.os.render.viewer.interface.toolkit.gui as gui

fn compact_view(win_w, win_h) bool {
   "Returns whether the viewport needs compact gizmos."
   min(float(win_w), float(win_h)) < 560.0
}

;; Thickness and handle sizes are world units by default. The pixel_units
;; argument of the draw functions switches them to framebuffer pixels: lines
;; become screen-space quads and handles are sized from the pixel footprint
;; at their own position, so the gizmo keeps one weight at every distance.
mut _pixel_units = false

fn _line(list a, list b, any col, any thickness) bool {
   if _pixel_units { return render.draw_line_px(a, b, col, float(thickness)) }
   render.draw_line(a, b, col, float(thickness))
}

fn _cube(list pos, any size, any col) bool {
   if _pixel_units {
      def wpp = render.pixel_world_size(float(pos.get(0, 0.0)), float(pos.get(1, 0.0)), float(pos.get(2, 0.0)))
      if wpp <= 0.0 { return false }
      return render.draw_cube(pos, float(size) * wpp, col)
   }
   render.draw_cube(pos, float(size), col)
}

fn metrics_pixels(any mode, any win_w, any win_h) list {
   "Returns the gizmo's screen-space weights in pixels: [axis line, box line, handle, centre]. Pass them to draw_axes and draw_box_corners with pixel_units=true."
   def compact = compact_view(win_w, win_h)
   [compact ? 1.75 : 2.25, 1.25, int(mode) == 2 ? 9.5 : 7.5, 8.0]
}

fn draw_box(minx, miny, minz, maxx, maxy, maxz, col, thickness, bool pixel_units=false) bool {
   "Draws a world-space bounds box. `thickness` is world units, or pixels with pixel_units."
   _pixel_units = pixel_units
   _line([minx, miny, minz], [maxx, miny, minz], col, thickness)
   _line([minx, maxy, minz], [maxx, maxy, minz], col, thickness)
   _line([minx, miny, maxz], [maxx, miny, maxz], col, thickness)
   _line([minx, maxy, maxz], [maxx, maxy, maxz], col, thickness)
   _line([minx, miny, minz], [minx, maxy, minz], col, thickness)
   _line([maxx, miny, minz], [maxx, maxy, minz], col, thickness)
   _line([minx, miny, maxz], [minx, maxy, maxz], col, thickness)
   _line([maxx, miny, maxz], [maxx, maxy, maxz], col, thickness)
   _line([minx, miny, minz], [minx, miny, maxz], col, thickness)
   _line([maxx, miny, minz], [maxx, miny, maxz], col, thickness)
   _line([minx, maxy, minz], [minx, maxy, maxz], col, thickness)
   _line([maxx, maxy, minz], [maxx, maxy, maxz], col, thickness)
   _pixel_units = false
   true
}

fn _draw_corner_lines(f64 x, f64 y, f64 z, f64 sx, f64 sy, f64 sz, f64 lx, f64 ly, f64 lz, any col, any thickness) bool {
   _line([x, y, z], [x + sx * lx, y, z], col, thickness)
   _line([x, y, z], [x, y + sy * ly, z], col, thickness)
   _line([x, y, z], [x, y, z + sz * lz], col, thickness)
   true
}

fn draw_box_corners(minx, miny, minz, maxx, maxy, maxz, col, thickness, any corner_len=0.0, bool pixel_units=false) bool {
   "Draws a world-space bounds box with emphasized corners. `thickness` is world units, or pixels with pixel_units."
   _pixel_units = pixel_units
   def dx = max(0.001, abs(float(maxx) - float(minx)))
   def dy = max(0.001, abs(float(maxy) - float(miny)))
   def dz = max(0.001, abs(float(maxz) - float(minz)))
   def span = max(dx, max(dy, dz))
   def want = float(corner_len) > 0.0 ? float(corner_len) : clamp(span * 0.16, 0.22, span * 0.34)
   def lx = min(dx * 0.42, want)
   def ly = min(dy * 0.42, want)
   def lz = min(dz * 0.42, want)
   _draw_corner_lines(minx, miny, minz, 1.0, 1.0, 1.0, lx, ly, lz, col, thickness)
   _draw_corner_lines(maxx, miny, minz, -1.0, 1.0, 1.0, lx, ly, lz, col, thickness)
   _draw_corner_lines(minx, maxy, minz, 1.0, -1.0, 1.0, lx, ly, lz, col, thickness)
   _draw_corner_lines(maxx, maxy, minz, -1.0, -1.0, 1.0, lx, ly, lz, col, thickness)
   _draw_corner_lines(minx, miny, maxz, 1.0, 1.0, -1.0, lx, ly, lz, col, thickness)
   _draw_corner_lines(maxx, miny, maxz, -1.0, 1.0, -1.0, lx, ly, lz, col, thickness)
   _draw_corner_lines(minx, maxy, maxz, 1.0, -1.0, -1.0, lx, ly, lz, col, thickness)
   _draw_corner_lines(maxx, maxy, maxz, -1.0, -1.0, -1.0, lx, ly, lz, col, thickness)
   _pixel_units = false
   true
}

fn _draw_axis(px, py, pz, ax, ay, az, length, col, thickness, handle_size, compact) bool {
   def ex = px + ax * length
   def ey = py + ay * length
   def ez = pz + az * length
   _line([px, py, pz], [ex, ey, ez], col, thickness)
   if !compact { _cube([ex, ey, ez], handle_size, col) }
   true
}

fn _draw_move_tip(px, py, pz, ax, ay, az, length, col, thickness, size, compact) bool {
   if compact { return true }
   def ex = px + ax * length
   def ey = py + ay * length
   def ez = pz + az * length
   mut tip = float(size)
   if _pixel_units { tip = tip * render.pixel_world_size(ex, ey, ez) }
   def back = max(tip * 1.8, length * 0.075)
   def side = back * 0.42
   if abs(ax) > 0.5 {
      _line([ex, ey, ez], [ex - ax * back, ey + side, ez], col, thickness)
      _line([ex, ey, ez], [ex - ax * back, ey - side, ez], col, thickness)
      _line([ex, ey, ez], [ex - ax * back, ey, ez + side], col, thickness)
      _line([ex, ey, ez], [ex - ax * back, ey, ez - side], col, thickness)
   } elif abs(ay) > 0.5 {
      _line([ex, ey, ez], [ex + side, ey - ay * back, ez], col, thickness)
      _line([ex, ey, ez], [ex - side, ey - ay * back, ez], col, thickness)
      _line([ex, ey, ez], [ex, ey - ay * back, ez + side], col, thickness)
      _line([ex, ey, ez], [ex, ey - ay * back, ez - side], col, thickness)
   } else {
      _line([ex, ey, ez], [ex + side, ey, ez - az * back], col, thickness)
      _line([ex, ey, ez], [ex - side, ey, ez - az * back], col, thickness)
      _line([ex, ey, ez], [ex, ey + side, ez - az * back], col, thickness)
      _line([ex, ey, ez], [ex, ey - side, ez - az * back], col, thickness)
   }
   true
}

fn _draw_move_axis(px, py, pz, ax, ay, az, length, col, thickness, handle_size, compact) bool {
   def ex = px + ax * length
   def ey = py + ay * length
   def ez = pz + az * length
   _line([px, py, pz], [ex, ey, ez], col, thickness)
   _draw_move_tip(px, py, pz, ax, ay, az, length, col, thickness, handle_size, compact)
}

fn _ring_steps(win_w, win_h) int {
   if ui_profile.env_present_cached("NY_UI_GIZMO_RING_STEPS") {
      return ui_profile.env_int_cached("NY_UI_GIZMO_RING_STEPS", 48, 12, 96)
   }
   def px = max(1.0, min(float(win_w), float(win_h)))
   if px < 520.0 { return 24 }
   if px < 900.0 { return 36 }
   48
}

fn _draw_ring(f64 px, f64 py, f64 pz, f64 radius, int plane, any col, f64 thickness, any win_w, any win_h) bool {
   def steps = _ring_steps(win_w, win_h)
   mut i = 0
   mut prev = [px, py, pz]
   while i <= steps {
      def a = (float(i) / float(steps)) * (PI * 2.0)
      mut p = [px, py, pz]
      if plane == 0 { p = [px, py + cos(a) * radius, pz + sin(a) * radius] }
      elif plane == 1 { p = [px + cos(a) * radius, py, pz + sin(a) * radius] }
      else { p = [px + cos(a) * radius, py + sin(a) * radius, pz] }
      if i > 0 { _line(prev, p, col, thickness) }
      prev = p
      i += 1
   }
   true
}

fn _draw_ring_band(f64 px, f64 py, f64 pz, f64 radius, int plane, any col, f64 thickness, any win_w, any win_h) bool {
   def halo = [float(col.get(0, 1.0)), float(col.get(1, 1.0)), float(col.get(2, 1.0)), float(col.get(3, 1.0)) * 0.22]
   _draw_ring(px, py, pz, radius, plane, halo, thickness * 2.40, win_w, win_h)
   _draw_ring(px, py, pz, radius, plane, col, thickness, win_w, win_h)
   true
}

fn _screen_norm(f64 dx, f64 dy) list {
   def len2 = dx * dx + dy * dy
   if len2 <= 0.000001 { return [0.0, 0.0] }
   def inv = 1.0 / sqrt(len2)
   [dx * inv, dy * inv]
}

fn _screen_dist2(f64 px, f64 py, f64 x0, f64 y0, f64 x1, f64 y1) f64 {
   def vx = x1 - x0
   def vy = y1 - y0
   def wx = px - x0
   def wy = py - y0
   def len2 = vx * vx + vy * vy
   if len2 <= 0.000001 { return wx * wx + wy * wy }
   def t = clamp((wx * vx + wy * vy) / len2, 0.0, 1.0)
   def cx = x0 + vx * t
   def cy = y0 + vy * t
   def dx = px - cx
   def dy = py - cy
   dx * dx + dy * dy
}

fn _hit_threshold(any win_w, any win_h) f64 {
   clamp(min(float(win_w), float(win_h)) * 0.018, 10.0, 22.0)
}

fn _pick_axis_line(any mvp, any win_w, any win_h, f64 mx, f64 my, f64 px, f64 py, f64 pz, f64 ax, f64 ay, f64 az, f64 length, int axis, f64 best_d2) dict {
   mut steps = 12
   mut i = 0
   mut prev_p = project_point(mvp, win_w, win_h, px, py, pz)
   mut prev_t = 0.0
   mut out = {"axis": -1, "dist2": best_d2, "screen_axis_x": 0.0, "screen_axis_y": 0.0, "screen_world_per_pixel": 0.0}
   while i < steps {
      i += 1
      def t = float(i) / float(steps)
      def cur_p = project_point(mvp, win_w, win_h, px + ax * length * t, py + ay * length * t, pz + az * length * t)
      if !is_list(prev_p) || !is_list(cur_p) {
         prev_p = cur_p
         prev_t = t
         continue
      }
      def x0 = float(prev_p.get(0, 0.0))
      def y0 = float(prev_p.get(1, 0.0))
      def x1 = float(cur_p.get(0, 0.0))
      def y1 = float(cur_p.get(1, 0.0))
      def seg_dx=x1-x0
      def seg_dy=y1-y0
      if seg_dx*seg_dx+seg_dy*seg_dy<0.0001 {
         prev_p=cur_p
         prev_t=t
         continue
      }
      def d2 = _screen_dist2(mx, my, x0, y0, x1, y1)
      if d2 >= float(out.get("dist2", best_d2)) {
         prev_p = cur_p
         prev_t = t
         continue
      }
      def n = _screen_norm(x1 - x0, y1 - y0)
      def seg_px = sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0))
      def seg_world = abs(length * (t - prev_t))
      def wpp = seg_px > 0.0001 ? seg_world / seg_px : 0.0
      out = {"axis": axis, "dist2": d2, "screen_axis_x": float(n.get(0, 0.0)), "screen_axis_y": float(n.get(1, 0.0)), "screen_world_per_pixel": wpp}
      prev_p = cur_p
      prev_t = t
   }
   out
}

fn axis_tangent(any mvp, any win_w, any win_h, f64 px, f64 py, f64 pz, f64 ax, f64 ay, f64 az, f64 length) list {
   "Finds the screen-space tangent for a world-space axis."
   mut steps = 12
   mut i = 0
   mut prev_p = project_point(mvp, win_w, win_h, px, py, pz)
   mut prev_t = 0.0
   while i < steps {
      i += 1
      def t = float(i) / float(steps)
      def cur_p = project_point(mvp, win_w, win_h, px + ax * length * t, py + ay * length * t, pz + az * length * t)
      if is_list(prev_p) && is_list(cur_p) {
         return _screen_norm(float(cur_p.get(0, 0.0)) - float(prev_p.get(0, 0.0)), float(cur_p.get(1, 0.0)) - float(prev_p.get(1, 0.0)))
      }
      prev_p = cur_p
      prev_t = t
   }
   [0.0, -1.0]
}

fn _ring_point(f64 px, f64 py, f64 pz, f64 r, int plane, f64 a) list {
   if plane == 0 { return [px, py + cos(a) * r, pz + sin(a) * r] }
   if plane == 1 { return [px + cos(a) * r, py, pz + sin(a) * r] }
   [px + cos(a) * r, py + sin(a) * r, pz]
}

fn _pick_ring(any mvp, any win_w, any win_h, f64 mx, f64 my, f64 px, f64 py, f64 pz, f64 radius, int plane, int axis, f64 best_d2) dict {
   def steps = _ring_steps(win_w, win_h)
   mut i = 1
   mut prev_world = _ring_point(px, py, pz, radius, plane, 0.0)
   mut prev = project_point(mvp, win_w, win_h, prev_world.get(0, px), prev_world.get(1, py), prev_world.get(2, pz))
   mut out = {"axis": -1, "dist2": best_d2, "screen_axis_x": 0.0, "screen_axis_y": 0.0, "screen_world_per_pixel": 0.0}
   while i <= steps {
      def a = (float(i) / float(steps)) * (PI * 2.0)
      def cur_world = _ring_point(px, py, pz, radius, plane, a)
      def cur = project_point(mvp, win_w, win_h, cur_world.get(0, px), cur_world.get(1, py), cur_world.get(2, pz))
      if is_list(prev) && is_list(cur) {
         def x0, y0 = float(prev.get(0, 0.0)), float(prev.get(1, 0.0))
         def x1, y1 = float(cur.get(0, 0.0)), float(cur.get(1, 0.0))
         def d2 = _screen_dist2(mx, my, x0, y0, x1, y1)
         if d2 < float(out.get("dist2", best_d2)) {
            def n = _screen_norm(x1 - x0, y1 - y0)
            out = {"axis": axis, "dist2": d2, "screen_axis_x": float(n.get(0, 0.0)), "screen_axis_y": float(n.get(1, 0.0)), "screen_world_per_pixel": 0.0}
         }
      }
      prev = cur
      i += 1
   }
   out
}

fn metrics(bounds, mode) list {
   "Computes center, span, thickness, and handle sizes for gizmos."
   def minx = bounds.get(0, 0.0)
   def miny = bounds.get(1, 0.0)
   def minz = bounds.get(2, 0.0)
   def maxx = bounds.get(3, 0.0)
   def maxy = bounds.get(4, 0.0)
   def maxz = bounds.get(5, 0.0)
   def px = (minx + maxx) * 0.5
   def py = (miny + maxy) * 0.5
   def pz = (minz + maxz) * 0.5
   def span_x = max(0.001, maxx - minx)
   def span_y = max(0.001, maxy - miny)
   def span_z = max(0.001, maxz - minz)
   def span = max(max(span_x, span_y), span_z)
   def axis_len = max(0.28, span * 0.52)
   def axis_thick = clamp(axis_len * 0.0058, 0.0020, max(0.014, span * 0.0040))
   def box_thick = clamp(axis_thick * 0.45, 0.0010, 0.0040)
   def handle_size = clamp(axis_len * (int(mode) == 2 ? 0.040 : 0.028), 0.018, max(0.065, span * 0.030))
   def center_size = clamp(axis_len * 0.032, 0.014, max(0.052, span * 0.024))
   [px, py, pz, span, axis_len, axis_thick, box_thick, handle_size, center_size]
}

fn _screen_world_per_pixel(any mvp, any win_w, any win_h, f64 px, f64 py, f64 pz, f64 span) f64 {
   def c = project_point(mvp, win_w, win_h, px, py, pz)
   if !is_list(c) { return max(span, 1.0) / 180.0 }
   def probe = clamp(max(span * 0.001, 1.0), 0.05, max(span * 0.08, 2.0))
   def qx = project_point(mvp, win_w, win_h, px + probe, py, pz)
   def qy = project_point(mvp, win_w, win_h, px, py + probe, pz)
   def qz = project_point(mvp, win_w, win_h, px, py, pz + probe)
   mut best = 0.0
   def cx = float(c.get(0, 0.0))
   def cy = float(c.get(1, 0.0))
   if is_list(qx) {
      def dx = float(qx.get(0, 0.0)) - cx
      def dy = float(qx.get(1, 0.0)) - cy
      best = max(best, sqrt(dx * dx + dy * dy))
   }
   if is_list(qy) {
      def dx = float(qy.get(0, 0.0)) - cx
      def dy = float(qy.get(1, 0.0)) - cy
      best = max(best, sqrt(dx * dx + dy * dy))
   }
   if is_list(qz) {
      def dx = float(qz.get(0, 0.0)) - cx
      def dy = float(qz.get(1, 0.0)) - cy
      best = max(best, sqrt(dx * dx + dy * dy))
   }
   if best <= 0.0001 { return max(span, 1.0) / 180.0 }
   clamp(probe / best, max(span, 1.0) / 16000.0, max(span, 1.0) / 16.0)
}

fn metrics_screen(any bounds, any mode, any mvp, any win_w, any win_h) list {
   "Computes screen-stable gizmo metrics for huge or tiny scenes."
   def m = metrics(bounds, mode)
   def px, py = float(m.get(0, 0.0)), float(m.get(1, 0.0))
   def pz = float(m.get(2, 0.0))
   def span = max(0.001, float(m.get(3, 1.0)))
   def wpp = _screen_world_per_pixel(mvp, win_w, win_h, px, py, pz, span)
   def target = compact_view(win_w, win_h) ? 74.0 : 104.0
   def axis_len = clamp(wpp * target, max(0.10, span * 0.020), max(0.28, span * 0.38))
   def thick = clamp(wpp * 2.25, span * 0.00020, max(0.018, span * 0.0040))
   def box_thick = clamp(wpp * 1.15, span * 0.00012, max(0.010, span * 0.0020))
   def handle = clamp(wpp * (int(mode) == 2 ? 9.5 : 7.5), max(0.018, span * 0.0010), max(0.085, span * 0.030))
   def center = clamp(wpp * 8.0, max(0.014, span * 0.0008), max(0.070, span * 0.024))
   [px, py, pz, span, axis_len, thick, box_thick, handle, center]
}

fn _axis_col(any col, int axis, int active_axis) list {
   if active_axis <= 0 || active_axis == axis {
      return col
   }
   [
      float(col.get(0, 1.0)) * 0.58,
      float(col.get(1, 1.0)) * 0.58,
      float(col.get(2, 1.0)) * 0.58,
      float(col.get(3, 1.0)) * 0.34
   ]
}

fn draw_axes(px, py, pz, span, axis_len, axis_thick, handle_size, red, green, blue, mode, win_w, win_h, axis=0, bool pixel_units=false) bool {
   "Draws translate/rotate/scale gizmo axes. `axis_thick` and `handle_size` are world units, or pixels with pixel_units."
   _pixel_units = pixel_units
   def ok = _draw_axes_body(px, py, pz, span, axis_len, axis_thick, handle_size, red, green, blue, mode, win_w, win_h, axis)
   _pixel_units = false
   ok
}

fn _draw_axes_body(px, py, pz, span, axis_len, axis_thick, handle_size, red, green, blue, mode, win_w, win_h, axis) bool {
   def compact = compact_view(win_w, win_h)
   def center = [0.92, 0.94, 0.92, 0.82]
   def active_axis = int(axis)
   def red_c = _axis_col(red, 1, active_axis)
   def green_c = _axis_col(green, 2, active_axis)
   def blue_c = _axis_col(blue, 3, active_axis)
   if !compact { _cube([px, py, pz], max(handle_size * 0.72, axis_thick * 2.4), center) }
   if int(mode) == 1 {
      def ring_r = max(axis_len * 0.92, span * 0.58)
      def f64 ring_thick = axis_thick * 1.22
      _draw_ring_band(px, py, pz, ring_r, 0, red_c, ring_thick, win_w, win_h)
      _draw_ring_band(px, py, pz, ring_r, 1, green_c, ring_thick, win_w, win_h)
      _draw_ring_band(px, py, pz, ring_r, 2, blue_c, ring_thick, win_w, win_h)
      if compact { return true }
      _draw_axis(px, py, pz, 1.0, 0.0, 0.0, axis_len * 0.30, red_c, axis_thick * 0.62, handle_size * 0.48, compact)
      _draw_axis(px, py, pz, 0.0, 1.0, 0.0, axis_len * 0.30, green_c, axis_thick * 0.62, handle_size * 0.48, compact)
      _draw_axis(px, py, pz, 0.0, 0.0, 1.0, axis_len * 0.30, blue_c, axis_thick * 0.62, handle_size * 0.48, compact)
      return true
   }
   if int(mode) == 0 {
      _draw_move_axis(px, py, pz, 1.0, 0.0, 0.0, axis_len, red_c, axis_thick, handle_size, compact)
      _draw_move_axis(px, py, pz, 0.0, 1.0, 0.0, axis_len, green_c, axis_thick, handle_size, compact)
      _draw_move_axis(px, py, pz, 0.0, 0.0, 1.0, axis_len, blue_c, axis_thick, handle_size, compact)
      return true
   }
   _draw_axis(px, py, pz, 1.0, 0.0, 0.0, axis_len, red_c, axis_thick, handle_size, compact)
   _draw_axis(px, py, pz, 0.0, 1.0, 0.0, axis_len, green_c, axis_thick, handle_size, compact)
   _draw_axis(px, py, pz, 0.0, 0.0, 1.0, axis_len, blue_c, axis_thick, handle_size, compact)
   if int(mode) == 2 {
      _draw_axis(px, py, pz, -1.0, 0.0, 0.0, axis_len * 0.46, red_c, axis_thick * 0.72, handle_size * 0.82, compact)
      _draw_axis(px, py, pz, 0.0, -1.0, 0.0, axis_len * 0.46, green_c, axis_thick * 0.72, handle_size * 0.82, compact)
      _draw_axis(px, py, pz, 0.0, 0.0, -1.0, axis_len * 0.46, blue_c, axis_thick * 0.72, handle_size * 0.82, compact)
   }
   true
}

fn _hit_test_metric(any mvp, any win_w, any win_h, any bounds, any mode, any mouse_x, any mouse_y, any m) dict {
   "Hit-tests the projected world gizmo. Returns mode, axis, and screen drag tangent."
   if !is_list(bounds) || bounds.len < 6 { return {"hit": false, "axis": 0, "mode": int(mode)} }
   if !is_list(m) || m.len < 9 { return {"hit": false, "axis": 0, "mode": int(mode)} }
   def px = float(m.get(0, 0.0))
   def py = float(m.get(1, 0.0))
   def pz = float(m.get(2, 0.0))
   def axis_len = float(m.get(4, 1.0))
   def center = project_point(mvp, win_w, win_h, px, py, pz)
   if !is_list(center) { return {"hit": false, "axis": 0, "mode": int(mode)} }
   def mx = float(mouse_x)
   def my = float(mouse_y)
   def cx = float(center.get(0, 0.0))
   def cy = float(center.get(1, 0.0))
   def threshold = _hit_threshold(win_w, win_h)
   ;; A collapsed axis or an overlapping ring must not steal the visible
   ;; center handle's free transform.
   def center_dx=mx-cx
   def center_dy=my-cy
   def center_r=max(8.0,threshold*0.72)
   if center_dx*center_dx+center_dy*center_dy<=center_r*center_r {
      return {"hit":true,"axis":0,"mode":int(mode),"screen_axis_x":0.0,"screen_axis_y":0.0,"screen_world_per_pixel":0.0,"dist2":center_dx*center_dx+center_dy*center_dy}
   }
   mut best_d2 = threshold * threshold
   mut best = {"axis": -1, "dist2": best_d2, "screen_axis_x": 0.0, "screen_axis_y": 0.0}
   if int(mode) == 1 {
      def ring_r = max(axis_len * 0.92, float(m.get(3, 1.0)) * 0.58)
      def ry = _pick_ring(mvp, win_w, win_h, mx, my, px, py, pz, ring_r, 1, 2, best_d2)
      if int(ry.get("axis", -1)) >= 0 {
         best = ry
         best_d2 = float(ry.get("dist2", best_d2))
      }
      def rx = _pick_ring(mvp, win_w, win_h, mx, my, px, py, pz, ring_r, 0, 1, best_d2)
      if int(rx.get("axis", -1)) >= 0 {
         best = rx
         best_d2 = float(rx.get("dist2", best_d2))
      }
      def rz = _pick_ring(mvp, win_w, win_h, mx, my, px, py, pz, ring_r, 2, 3, best_d2)
      if int(rz.get("axis", -1)) >= 0 {
         best = rz
      }
   } else {
      def ay = _pick_axis_line(mvp, win_w, win_h, mx, my, px, py, pz, 0.0, 1.0, 0.0, axis_len, 2, best_d2)
      if int(ay.get("axis", -1)) >= 0 {
         best = ay
         best_d2 = float(ay.get("dist2", best_d2))
      }
      def ax = _pick_axis_line(mvp, win_w, win_h, mx, my, px, py, pz, 1.0, 0.0, 0.0, axis_len, 1, best_d2)
      if int(ax.get("axis", -1)) >= 0 {
         best = ax
         best_d2 = float(ax.get("dist2", best_d2))
      }
      def az = _pick_axis_line(mvp, win_w, win_h, mx, my, px, py, pz, 0.0, 0.0, 1.0, axis_len, 3, best_d2)
      if int(az.get("axis", -1)) >= 0 {
         best = az
         best_d2 = float(az.get("dist2", best_d2))
      }
      if int(mode) == 2 {
         def ny = _pick_axis_line(mvp, win_w, win_h, mx, my, px, py, pz, 0.0, -1.0, 0.0, axis_len * 0.46, 2, best_d2)
         if int(ny.get("axis", -1)) >= 0 {
            best = ny
            best_d2 = float(ny.get("dist2", best_d2))
         }
         def nx = _pick_axis_line(mvp, win_w, win_h, mx, my, px, py, pz, -1.0, 0.0, 0.0, axis_len * 0.46, 1, best_d2)
         if int(nx.get("axis", -1)) >= 0 {
            best = nx
            best_d2 = float(nx.get("dist2", best_d2))
         }
         def nz = _pick_axis_line(mvp, win_w, win_h, mx, my, px, py, pz, 0.0, 0.0, -1.0, axis_len * 0.46, 3, best_d2)
         if int(nz.get("axis", -1)) >= 0 {
            best = nz
         }
      }
   }
   def axis = int(best.get("axis", -1))
   if axis < 0 {
      def center_dx = mx - cx
      def center_dy = my - cy
      def center_r = max(8.0, threshold * 0.72)
      if center_dx * center_dx + center_dy * center_dy <= center_r * center_r {
         return {"hit": true, "axis": 0, "mode": int(mode), "screen_axis_x": 0.0, "screen_axis_y": 0.0, "screen_world_per_pixel": 0.0, "dist2": 0.0}
      }
      return {"hit": false, "axis": 0, "mode": int(mode)}
   }
   {
      "hit": true,
      "axis": axis,
      "mode": int(mode),
      "screen_axis_x": float(best.get("screen_axis_x", 0.0)),
      "screen_axis_y": float(best.get("screen_axis_y", 0.0)),
      "screen_world_per_pixel": float(best.get("screen_world_per_pixel", 0.0)),
      "dist2": float(best.get("dist2", 0.0))
   }
}

fn hit_test(any mvp, any win_w, any win_h, any bounds, any mode, any mouse_x, any mouse_y) dict {
   "Hit-tests the projected world gizmo. Returns mode, axis, and screen drag tangent."
   _hit_test_metric(mvp, win_w, win_h, bounds, mode, mouse_x, mouse_y, metrics(bounds, mode))
}

fn hit_test_screen(any mvp, any win_w, any win_h, any bounds, any mode, any mouse_x, any mouse_y) dict {
   "Hit-tests using screen-stable gizmo metrics for large scenes."
   _hit_test_metric(mvp, win_w, win_h, bounds, mode, mouse_x, mouse_y, metrics_screen(bounds, mode, mvp, win_w, win_h))
}

fn project_point(mvp, win_w, win_h, px, py, pz) any {
   "Projects a world-space point to screen coordinates."
   def x = float(px)
   def y = float(py)
   def z = float(pz)
   def cx = x * float(mvp.get(2, 1.0)) + y * float(mvp.get(6, 0.0)) + z * float(mvp.get(10, 0.0)) + float(mvp.get(14, 0.0))
   def cy = x * float(mvp.get(3, 0.0)) + y * float(mvp.get(7, 1.0)) + z * float(mvp.get(11, 0.0)) + float(mvp.get(15, 0.0))
   def cz = x * float(mvp.get(4, 0.0)) + y * float(mvp.get(8, 0.0)) + z * float(mvp.get(12, 1.0)) + float(mvp.get(16, 0.0))
   def cw = x * float(mvp.get(5, 0.0)) + y * float(mvp.get(9, 0.0)) + z * float(mvp.get(13, 0.0)) + float(mvp.get(17, 1.0))
   if cw <= 0.000001 || is_nan(cw) || is_inf(cw) { return 0 }
   def nx, ny = cx / cw, cy / cw
   def sx = (nx * 0.5 + 0.5) * float(win_w)
   def sy = (1.0 - (ny * 0.5 + 0.5)) * float(win_h)
   if is_nan(sx) || is_inf(sx) || is_nan(sy) || is_inf(sy) || is_nan(cz) || is_inf(cz) { return 0 }
   if sx < -160.0 || sx > float(win_w) + 160.0 || sy < -160.0 || sy > float(win_h) + 160.0 { return 0 }
   [sx, sy, cz / cw]
}

fn _draw_overlay_axis(mvp, win_w, win_h, px, py, pz, ax, ay, az, length, int col) bool {
   def a = project_point(mvp, win_w, win_h, px, py, pz)
   def b = project_point(mvp, win_w, win_h, px + ax * length, py + ay * length, pz + az * length)
   if !is_list(a) || !is_list(b) { return false }
   def x0, y0 = float(a.get(0, 0.0)), float(a.get(1, 0.0))
   def x1, y1 = float(b.get(0, 0.0)), float(b.get(1, 0.0))
   render.draw_line_2d(x0, y0, x1, y1, col, 2.0)
   render.draw_circle(x1, y1, 3.4, col)
   true
}

fn draw_overlay(mvp, win_w, win_h, px, py, pz, axis_len, mode) bool {
   "Draws a compact 2D gizmo overlay for small viewports."
   if !compact_view(win_w, win_h) { return false }
   def c = project_point(mvp, win_w, win_h, px, py, pz)
   if !is_list(c) { return false }
   def cx = float(c.get(0, 0.0))
   def cy = float(c.get(1, 0.0))
   def red = color_u32(gui.theme_axis(0,0.92))
   def green = color_u32(gui.theme_axis(1,0.92))
   def blue = color_u32(gui.theme_axis(2,0.92))
   def white = gui.theme_color_u32("text",0.90)
   render.draw_circle(cx, cy, 3.8, white)
   if int(mode) == 1 {
      render.draw_circle_lines(cx, cy, 17.0, red, 2.0, 40)
      render.draw_circle_lines(cx, cy, 21.0, green, 2.0, 40)
      render.draw_circle_lines(cx, cy, 25.0, blue, 2.0, 40)
      return true
   }
   def f64 l = axis_len * (int(mode) == 2 ? 0.68 : 0.78)
   _draw_overlay_axis(mvp, win_w, win_h, px, py, pz, 1.0, 0.0, 0.0, l, red)
   _draw_overlay_axis(mvp, win_w, win_h, px, py, pz, 0.0, 1.0, 0.0, l, green)
   _draw_overlay_axis(mvp, win_w, win_h, px, py, pz, 0.0, 0.0, 1.0, l, blue)
   true
}

;; Reusable affine TRS manipulator. Interaction ideas from ImGuizmo (MIT);
;; the geometry, ray solving, matrix application, and rendering are native.
;; World/local translation and rotation operate about the object's origin.
;; Nonuniform scaling is explicitly local, so it cannot introduce shear.
fn _tf_finite(f64 v) bool { !is_nan(v) && !is_inf(v) }

fn _tf_dot(list a,list b) f64 {
   float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2])
}

fn _tf_cross(list a,list b) list {
   def f64 ax=float(a[0])
   def f64 ay=float(a[1])
   def f64 az=float(a[2])
   def f64 bx=float(b[0])
   def f64 by=float(b[1])
   def f64 bz=float(b[2])
   [ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx]
}

fn _tf_sub(list a,list b) list {
   [float(a[0])-float(b[0]),float(a[1])-float(b[1]),float(a[2])-float(b[2])]
}

fn _tf_offset(list p,list dir,f64 amount) list {
   [float(p[0])+float(dir[0])*amount,float(p[1])+float(dir[1])*amount,float(p[2])+float(dir[2])*amount]
}

fn _tf_norm(list a) list {
   def f64 len=sqrt(_tf_dot(a,a))
   if len<0.0000001 || !_tf_finite(len) { return [] }
   [float(a[0])/len,float(a[1])/len,float(a[2])/len]
}

fn _tf_copy(list m) list {
   def list out=mat.mat4_identity()
   for i in range(2,18) { out[i]=float(m[i]) }
   out
}

fn _tf_matrix_valid(list m) bool {
   if m.len!=18 || int(m[0])!=4 || int(m[1])!=4 { return false }
   for i in range(2,18) {
      if !_tf_finite(float(m[i])) { return false }
   }
   true
}

fn _tf_column(list m,int c) list {
   [mat.mat4_get(m,0,c),mat.mat4_get(m,1,c),mat.mat4_get(m,2,c)]
}

fn _tf_world_axes() list {
   [[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0]]
}

fn _tf_local_axes(list model) list {
   if !_tf_matrix_valid(model) { return [] }
   if abs(float(model[5]))>0.000001 || abs(float(model[9]))>0.000001 ||
   abs(float(model[13]))>0.000001 || abs(float(model[17])-1.0)>0.000001 { return [] }
   def list a=_tf_norm(_tf_column(model,0))
   def list b=_tf_norm(_tf_column(model,1))
   def list c=_tf_norm(_tf_column(model,2))
   ;; An invertible, orthogonal TRS basis (including mirrored transforms)
   ;; is required. Sheared or singular objects need a different editor.
   if a.len!=3 || b.len!=3 || c.len!=3 { return [] }
   if abs(_tf_dot(a,b))>0.0001 || abs(_tf_dot(b,c))>0.0001 || abs(_tf_dot(c,a))>0.0001 { return [] }
   [a,b,c]
}

fn transform_space(int mode,str space) str {
   "Scale is local-only; translation and rotation can use world or local axes."
   if mode<0 || mode>2 || (space!="local" && space!="world") { return "" }
   mode==2 ? "local" : space
}

fn transform_axes(list model,int mode,str space) list {
   def str effective=transform_space(mode,space)
   if effective=="" { return [] }
   def list axes=_tf_local_axes(model)
   if axes.len!=3 { return [] }
   effective=="world" ? _tf_world_axes() : axes
}

fn _tf_snap(f64 value,f64 step) f64 {
   if step<=0.0 || !_tf_finite(step) || !_tf_finite(value) { return value }
   def f64 q=value/step
   if !_tf_finite(q) || abs(q)>1000000000.0 { return value }
   float(round(q))*step
}

fn _tf_rotate_vec(list v,list axis,f64 radians) list {
   ;; Right-hand Rodrigues rotation; preserve each original column length.
   def f64 c=cos(radians)
   def f64 s=sin(radians)
   def f64 projection=_tf_dot(v,axis)*(1.0-c)
   def list cross=_tf_cross(axis,v)
   [float(v[0])*c+float(cross[0])*s+float(axis[0])*projection,
      float(v[1])*c+float(cross[1])*s+float(axis[1])*projection,
      float(v[2])*c+float(cross[2])*s+float(axis[2])*projection]
}

fn _tf_translate(list model,list delta) list {
   def list result=_tf_copy(model)
   for i in range(3) { result[14+i]=float(model[14+i])+float(delta[i]) }
   result
}

fn _tf_rotate(list model,list axis,f64 angle) list {
   def list result=_tf_copy(model)
   for c in range(3) {
      def int column=int(c)
      def list v=_tf_rotate_vec(_tf_column(model,column),axis,angle*PI/180.0)
      for r in range(3) { _=mat.mat4_set(result,int(r),column,float(v[r])) }
   }
   result
}

fn _tf_scale(list model,int axis,f64 factor) list {
   def list result=_tf_copy(model)
   ;; No zero crossing. Preserve existing reflection signs and translation.
   def f64 s=clamp(factor,0.01,100.0)
   for c in range(3) {
      def int column=int(c)
      if axis!=0 && axis!=column+1 { continue }
      for r in range(3) {
         def int row=int(r)
         _=mat.mat4_set(result,row,column,mat.mat4_get(model,row,column)*s)
      }
   }
   result
}

fn transform_apply(list model,int mode,str space,int axis,f64 amount,f64 snap=0.0) list {
   "Apply one transform to a valid TRS matrix. Amount is world units, degrees, or positive scale ratio. Axis 1..3; 0 is uniform scale. Snap is in the corresponding unit. Invalid requests return []."
   def list axes=transform_axes(model,mode,space)
   if axes.len!=3 || !_tf_finite(amount) || axis<0 || axis>3 || (axis==0 && mode!=2) { return [] }
   if mode==2 { return _tf_scale(model,axis,1.0+_tf_snap(amount-1.0,snap)) }
   def f64 v=_tf_snap(amount,snap)
   def list dir=axes[axis-1]
   if mode==0 { return _tf_translate(model,_tf_offset([0.0,0.0,0.0],dir,v)) }
   _tf_rotate(model,dir,v)
}

fn _tf_project(list vp,list rect,list p) list {
   def projected=project_point(vp,float(rect[2]),float(rect[3]),float(p[0]),float(p[1]),float(p[2]))
   if !is_list(projected) { return [] }
   [float(rect[0])+float(projected[0]),float(rect[1])+float(projected[1]),float(projected[2])]
}

fn _tf_ring_basis(list axis) list {
   def list ref=abs(float(axis[1]))<0.85 ? [0.0,1.0,0.0] : [1.0,0.0,0.0]
   def list a=_tf_norm(_tf_cross(axis,ref))
   [a,_tf_cross(axis,a)]
}

fn _tf_length(list pivot,list vp,list rect) f64 {
   def f64 w=float(rect[2])
   def f64 h=float(rect[3])
   def list p=mat.mat4_mul_vec4(vp,[float(pivot[0]),float(pivot[1]),float(pivot[2]),1.0])
   def f64 cx=float(p[0])
   def f64 cy=float(p[1])
   def f64 cw=float(p[3])
   if cw<=0.000001 || !_tf_finite(cw) { return 0.0 }
   mut f64 max_ppu=0.0
   mut f64 max_dw=0.0
   for c in range(3) {
      def int i=int(c)
      def f64 dw=mat.mat4_get(vp,3,i)
      def f64 dx=(mat.mat4_get(vp,0,i)-cx/cw*dw)/cw*w*0.5
      def f64 dy=(mat.mat4_get(vp,1,i)-cy/cw*dw)/cw*h*0.5
      def f64 pp=sqrt(dx*dx+dy*dy)
      if pp>max_ppu { max_ppu=pp }
      if abs(dw)>max_dw { max_dw=abs(dw) }
   }
   if max_ppu<=0.000001 || !_tf_finite(max_ppu) { return 0.0 }
   def f64 target=clamp(min(w,h)*0.26,24.0,86.0)
   def f64 length=target/max_ppu
   max_dw>0.000001 ? min(length,cw*0.35/(max_dw*sqrt(3.0))) : length
}

fn transform_geometry(list model,list vp,list rect,int mode=0,str space="world") dict {
   "Draw/pick geometry for a TRS origin in an absolute framebuffer rectangle."
   def list axes=transform_axes(model,mode,space)
   if axes.len!=3 || !_tf_matrix_valid(vp) || rect.len<4 || float(rect[2])<24.0 || float(rect[3])<24.0 { return {} }
   for i in range(4) { if !_tf_finite(float(rect[i])) { return {} } }
   def list pivot=_tf_column(model,3)
   def list center=_tf_project(vp,rect,pivot)
   if center.len!=3 || float(center[2])<0.0 || float(center[2])>1.0 { return {} }
   def f64 length=_tf_length(pivot,vp,rect)
   if length<=0.000001 || !_tf_finite(length) { return {} }
   mut list paths=[]
   for i in range(3) {
      def int index=int(i)
      def list dir=axes[index]
      mut list points=[]
      if mode==1 {
         def list basis=_tf_ring_basis(dir)
         def list a=basis[0]
         def list b=basis[1]
         for j in range(49) {
            def f64 theta=float(j)*2.0*PI/48.0
            def list world=_tf_offset(_tf_offset(pivot,a,length*cos(theta)),b,length*sin(theta))
            points=points.append(_tf_project(vp,rect,world))
         }
      } else {
         def list end=_tf_project(vp,rect,_tf_offset(pivot,dir,length))
         if end.len!=3 { continue }
         def f64 dx=float(end[0])-float(center[0])
         def f64 dy=float(end[1])-float(center[1])
         if dx*dx+dy*dy<25.0 { continue }
         points=[center,end]
      }
      paths=paths.append({"axis":index+1,"points":points})
   }
   {"model":model,"vp":vp,"rect":rect,"pivot":pivot,"center":center,"axes":axes,"length":length,
      "mode":mode,"space":transform_space(mode,space),"paths":paths}
}

fn _tf_in_rect(list rect,f64 x,f64 y) bool {
   x>=float(rect[0]) && y>=float(rect[1]) && x<float(rect[0])+float(rect[2]) && y<float(rect[1])+float(rect[3])
}

fn transform_pick(dict geo,f64 x,f64 y) dict {
   "Select exactly the projected handle paths. The free center takes precedence."
   def dict miss={"hit":false,"axis": -1}
   if !geo.contains("center") || !_tf_finite(x) || !_tf_finite(y) || !_tf_in_rect(geo["rect"],x,y) { return miss }
   def list center=geo["center"]
   def f64 dx=x-float(center[0])
   def f64 dy=y-float(center[1])
   if dx*dx+dy*dy<=49.0 { return {"hit":true,"axis":0,"tx":0.0,"ty":0.0,"pixels":0.0} }
   def int mode=int(geo["mode"])
   mut f64 best=49.0
   mut dict hit=miss
   for raw in geo["paths"] {
      def dict path=raw
      def list pts=path["points"]
      for i in range(1,pts.len) {
         def list a=pts[i-1]
         def list b=pts[i]
         if a.len!=3 || b.len!=3 { continue }
         def f64 ax=float(a[0])
         def f64 ay=float(a[1])
         def f64 bx=float(b[0])
         def f64 by=float(b[1])
         def f64 vx=bx-ax
         def f64 vy=by-ay
         def f64 pixels=sqrt(vx*vx+vy*vy)
         if pixels<0.25 { continue }
         def f64 d2=_screen_dist2(x,y,ax,ay,bx,by)
         if d2>=best { continue }
         best=d2
         hit={"hit":true,"axis":int(path["axis"]),"tx":vx/pixels,"ty":vy/pixels,
            "pixels":mode==1 ? pixels*48.0/(2.0*PI) : pixels}
      }
   }
   hit
}

fn _tf_unproject(list inv,list rect,f64 x,f64 y,f64 z) list {
   def f64 nx=(x-float(rect[0]))*2.0/float(rect[2])-1.0
   def f64 ny=1.0-(y-float(rect[1]))*2.0/float(rect[3])
   def list q=mat.mat4_mul_vec4(inv,[nx,ny,z,1.0])
   def f64 w=float(q[3])
   if abs(w)<0.0000001 || !_tf_finite(w) { return [] }
   def list p=[float(q[0])/w,float(q[1])/w,float(q[2])/w]
   for v in p { if !_tf_finite(float(v)) { return [] } }
   p
}

fn _tf_ray(list inv,list rect,f64 x,f64 y) dict {
   def list a=_tf_unproject(inv,rect,x,y,0.0)
   def list b=_tf_unproject(inv,rect,x,y,1.0)
   if a.len!=3 || b.len!=3 { return {} }
   def list dir=_tf_norm(_tf_sub(b,a))
   dir.len==3 ? {"origin":a,"dir":dir} : {}
}

fn _tf_ray_plane(dict ray,list pivot,list axis) list {
   if !ray.contains("dir") { return [] }
   def list dir=ray["dir"]
   def list origin=ray["origin"]
   def f64 den=_tf_dot(dir,axis)
   if abs(den)<0.001 { return [] }
   def f64 t=_tf_dot(_tf_sub(pivot,origin),axis)/den
   if t<0.0 || !_tf_finite(t) { return [] }
   _tf_offset(origin,dir,t)
}

fn _tf_axis_coord(dict ray,list pivot,list axis) list {
   if !ray.contains("dir") { return [] }
   def list dir=ray["dir"]
   def list w=_tf_sub(pivot,ray["origin"])
   def f64 b=_tf_dot(axis,dir)
   def f64 den=1.0-b*b
   if den<0.001 { return [] }
   def f64 u=(b*_tf_dot(dir,w)-_tf_dot(axis,w))/den
   _tf_finite(u) ? [u] : []
}

fn transform_begin(dict drag,dict geo,f64 x,f64 y,f64 snap=0.0) bool {
   "Capture a visible handle and immutable matrix baseline. Snap: units, degrees, or scale ratio."
   if bool(drag.get("active",false)) { return false }
   def dict hit=transform_pick(geo,x,y)
   if !bool(hit.get("hit",false)) { return false }
   def list rect=geo["rect"]
   def list pivot=geo["pivot"]
   def list center=geo["center"]
   def list inv=mat.mat4_inverse(geo["vp"])
   def dict ray=_tf_ray(inv,rect,x,y)
   def dict center_ray=_tf_ray(inv,rect,float(center[0]),float(center[1]))
   if !ray.contains("dir") || !center_ray.contains("dir") { return false }
   def int axis=int(hit["axis"])
   def int mode=int(geo["mode"])
   def list axes=geo["axes"]
   def list dir=axis>0 ? axes[axis-1] : center_ray["dir"]
   drag["active"]=true
   drag["model"]=_tf_copy(geo["model"])
   drag["matrix"]=_tf_copy(geo["model"])
   drag["mode"]=mode
   drag["space"]=geo["space"]
   drag["axis"]=axis
   drag["axes"]=axes
   drag["dir"]=dir
   drag["rect"]=rect
   drag["inv"]=inv
   drag["pivot"]=pivot
   drag["length"]=float(geo["length"])
   drag["snap"]=_tf_finite(snap) && snap>0.0 ? snap : 0.0
   drag["x"]=x
   drag["y"]=y
   drag["last_x"]=x
   drag["last_y"]=y
   drag["angle"]=0.0
   drag["tx"]=float(hit["tx"])
   drag["ty"]=float(hit["ty"])
   drag["pixels"]=float(hit["pixels"])
   drag["coord"]=_tf_axis_coord(ray,pivot,dir)
   drag["plane"]=_tf_ray_plane(ray,pivot,dir)
   def list start=drag["plane"]
   drag["radial"]=start.len==3 ? _tf_norm(_tf_sub(start,pivot)) : []
   true
}

fn _tf_result(list matrix,bool changed) dict {
   {"changed":changed,"matrix":matrix}
}

fn _tf_changed(dict drag,list matrix) dict {
   if matrix.len!=18 || !_tf_matrix_valid(matrix) { return _tf_result([],false) }
   def list old=drag["matrix"]
   mut bool changed=false
   for i in range(2,18) {
      if abs(float(old[i])-float(matrix[i]))>0.0000001 { changed=true }
   }
   drag["matrix"]=matrix
   _tf_result(matrix,changed)
}

fn transform_update(dict drag,f64 x,f64 y) dict {
   "Evaluate against the captured baseline, with stable angular accumulation and no singular scale."
   if !bool(drag.get("active",false)) || !_tf_finite(x) || !_tf_finite(y) { return _tf_result([],false) }
   def int mode=int(drag["mode"])
   def int axis=int(drag["axis"])
   def str space=to_str(drag["space"])
   def list model=drag["model"]
   def list pivot=drag["pivot"]
   def list dir=drag["dir"]
   def f64 step=float(drag["snap"])
   def f64 length=float(drag["length"])
   def f64 dx=clamp(x-float(drag["x"]),-100000.0,100000.0)
   def f64 dy=clamp(y-float(drag["y"]),-100000.0,100000.0)
   def dict ray=_tf_ray(drag["inv"],drag["rect"],x,y)
   if !ray.contains("dir") { return _tf_result([],false) }
   if mode==1 {
      def list prev=drag["radial"]
      def list p=_tf_ray_plane(ray,pivot,dir)
      def list cur=p.len==3 ? _tf_norm(_tf_sub(p,pivot)) : []
      mut f64 delta=0.0
      if prev.len==3 && cur.len==3 {
         delta=atan2(_tf_dot(dir,_tf_cross(prev,cur)),clamp(_tf_dot(prev,cur),-1.0,1.0))
      } elif axis>0 {
         ;; Edge-on ring: the picked signed projected tangent is a bounded
         ;; linear fallback, rather than a near-parallel plane intersection.
         def f64 px=x-float(drag["last_x"])
         def f64 py=y-float(drag["last_y"])
         delta=(px*float(drag["tx"])+py*float(drag["ty"]))/max(12.0,float(drag["pixels"]))
      } else {
         delta=(x-float(drag["last_x"]))*0.012
      }
      drag["radial"]=cur
      drag["last_x"]=x
      drag["last_y"]=y
      def f64 angle=clamp(float(drag["angle"])+clamp(delta,-PI,PI)*180.0/PI,-360000.0,360000.0)
      drag["angle"]=angle
      return _tf_changed(drag,_tf_rotate(model,dir,_tf_snap(angle,step)))
   }
   if axis==0 && mode==0 {
      def list a=drag["plane"]
      def list p=_tf_ray_plane(ray,pivot,dir)
      if p.len!=3 || a.len!=3 { return _tf_result([],false) }
      def list delta=_tf_sub(p,a)
      if sqrt(_tf_dot(delta,delta))>length*100.0 { return _tf_result([],false) }
      if step>0.0 {
         def list axes=drag["axes"]
         mut list snapped=[0.0,0.0,0.0]
         for v in axes { snapped=_tf_offset(snapped,v,_tf_snap(_tf_dot(delta,v),step)) }
         return _tf_changed(drag,_tf_translate(model,snapped))
      }
      return _tf_changed(drag,_tf_translate(model,delta))
   }
   if axis==0 && mode==2 {
      return _tf_changed(drag,_tf_scale(model,0,1.0+_tf_snap((dx-dy)/120.0,step)))
   }
   def list start=drag["coord"]
   def list current=_tf_axis_coord(ray,pivot,dir)
   mut f64 delta=0.0
   if start.len==1 && current.len==1 {
      delta=float(current[0])-float(start[0])
   } else {
      delta=(dx*float(drag["tx"])+dy*float(drag["ty"]))*length/max(5.0,float(drag["pixels"]))
   }
   if !_tf_finite(delta) { return _tf_result([],false) }
   delta=clamp(delta,-length*100.0,length*100.0)
   def f64 amount=mode==2 ? 1.0+delta/length : delta
   _tf_changed(drag,transform_apply(model,mode,space,axis,amount,step))
}

fn transform_end(dict drag,f64 x,f64 y) dict {
   def dict result=transform_update(drag,x,y)
   drag["active"]=false
   result
}

fn transform_cancel(dict drag) dict {
   if !bool(drag.get("active",false)) { return _tf_result([],false) }
   def dict result=_tf_changed(drag,drag["model"])
   drag["active"]=false
   result
}

fn draw_transform(dict geo,int hover= -1,int active= -1) bool {
   "Paint the exact same screen geometry used for picking."
   if !geo.contains("center") { return false }
   def int mode=int(geo["mode"])
   def list center=geo["center"]
   for raw in geo["paths"] {
      def dict path=raw
      def int axis=int(path["axis"])
      def list pts=path["points"]
      def list ink=gui.theme_axis(axis-1,active>=0 && active!=axis ? 0.35 : 0.98)
      def f64 weight=hover==axis || active==axis ? 3.2 : 2.0
      for i in range(1,pts.len) {
         def list a=pts[i-1]
         def list b=pts[i]
         if a.len==3 && b.len==3 { gui.paint_line(float(a[0]),float(a[1]),float(b[0]),float(b[1]),ink,weight) }
      }
      if mode!=1 && pts.len==2 {
         def list end=pts[1]
         def f64 x=float(end[0])
         def f64 y=float(end[1])
         if mode==2 { gui.paint_rounded_rect(x-4.0,y-4.0,8.0,8.0,1.0,ink) }
         else {
            def f64 dx=x-float(center[0])
            def f64 dy=y-float(center[1])
            def f64 len=sqrt(dx*dx+dy*dy)
            if len>0.01 {
               def f64 ux=dx/len
               def f64 uy=dy/len
               def int color=color_u32(ink)
               gui.paint_triangles([x,y,color,x-ux*11.0+uy*4.5,y-uy*11.0-ux*4.5,color,
                     x-ux*11.0-uy*4.5,y-uy*11.0+ux*4.5,color])
            }
         }
      }
   }
   def f64 x=float(center[0])
   def f64 y=float(center[1])
   gui.paint_rounded_rect(x-5.0,y-5.0,10.0,10.0,5.0,gui.theme_color(hover==0 || active==0 ? "accent" : "text"))
   true
}

fn _tf_demo_cube(list model,list vp,list rect) {
   mut list pts=[]
   for i in range(8) {
      def int n=int(i)
      def list local_pt=[(n&1)!=0 ? 0.65 : -0.65,(n&2)!=0 ? 0.65 : -0.65,(n&4)!=0 ? 0.65 : -0.65,1.0]
      def list p=mat.mat4_mul_vec4(model,local_pt)
      pts=pts.append(_tf_project(vp,rect,p))
   }
   for i in range(8) {
      def int n=int(i)
      for a in range(3) {
         def int j=n^(1<<int(a))
         if j<=n { continue }
         def list p=pts[n]
         def list q=pts[j]
         if p.len==3 && q.len==3 { gui.paint_line(float(p[0]),float(p[1]),float(q[0]),float(q[1]),gui.theme_color_alpha("text",0.48),1.2) }
      }
   }
}

fn _tf_demo_commit(dict state,dict result) {
   if bool(result.get("changed",false)) { state["transform_matrix"]=result["matrix"] }
}

fn draw_demo(dict state) {
   if !state.contains("transform_matrix") {
      state["transform_matrix"]=mat.mat4_identity()
      state["transform_capture"]={}
      state["transform_mode"]=0
      state["transform_space"]="world"
      state["transform_snap"]=false
   }
   def int mode=gui.tab_strip("transform_mode",["Move","Rotate","Scale"],int(state["transform_mode"]))
   state["transform_mode"]=mode
   if mode!=2 {
      state["transform_space"]=gui.tab_strip("transform_space",["World","Local"],state["transform_space"]=="local" ? 1 : 0)==1 ? "local" : "world"
   } else { gui.text_colored("Local scale (preserves the TRS basis)","text_dim") }
   state["transform_snap"]=gui.checkbox("transform_snap","Snap",bool(state["transform_snap"]))
   def f64 snap=bool(state["transform_snap"]) ? (mode==0 ? 0.25 : mode==1 ? 15.0 : 0.10) : 0.0
   def f64 z=gui.scale()
   def list rect=gui._layout_rect(gui.remaining_w(),220.0*z)
   def f64 x=float(rect[0])
   def f64 y=float(rect[1])
   def f64 w=float(rect[2])
   def f64 h=float(rect[3])
   if w<24.0 || h<24.0 { return }
   def list vp=mat.mat4_mul(mat.mat4_perspective(0.9,w/h,0.1,100.0),
      mat.mat4_look_at_xyz(4.0,3.0,5.0,0.0,0.0,0.0,0.0,1.0,0.0))
   def dict capture=state["transform_capture"]
   mut dict geo=transform_geometry(state["transform_matrix"],vp,rect,mode,to_str(state["transform_space"]))
   def str full=gui._wid("transform_canvas")
   gui._register_focusable(full)
   gui._begin_interact_widget(full,x,y,w,h,true)
   def list pointer=gui.mouse_xy()
   def f64 mx=float(pointer[0])
   def f64 my=float(pointer[1])
   if gui._disabled_on==0 {
      if gui._iw_held && !bool(capture.get("active",false)) && int(state.get("transform_press_seq",-1))!=gui.mouse_press_seq() {
         state["transform_press_seq"]=gui.mouse_press_seq()
         def list press=gui.mouse_press_xy()
         _=transform_begin(capture,geo,float(press[0]),float(press[1]),snap)
      }
      if gui._iw_held { _tf_demo_commit(state,transform_update(capture,mx,my)) }
      elif gui._iw_released { _tf_demo_commit(state,transform_end(capture,mx,my)) }
      elif bool(capture.get("active",false)) { _tf_demo_commit(state,transform_cancel(capture)) }
      if gui.focused_id()==full && gui.key_pressed(key.KEY_ESCAPE) { _tf_demo_commit(state,transform_cancel(capture)) }
   } elif bool(capture.get("active",false)) { _tf_demo_commit(state,transform_cancel(capture)) }
   geo=transform_geometry(state["transform_matrix"],vp,rect,mode,to_str(state["transform_space"]))
   if gui._iw_visible {
      gui.push_clip_rect(rect)
      gui.paint_rounded_rect(x,y,w,h,4.0*z,gui.theme_color("surface"))
      _tf_demo_cube(state["transform_matrix"],vp,rect)
      def int hover=gui._iw_hovered ? int(transform_pick(geo,mx,my).get("axis",-1)) : -1
      def int active=bool(capture.get("active",false)) ? int(capture["axis"]) : -1
      _=draw_transform(geo,hover,active)
      gui.pop_clip_rect()
   }
   gui._accessibility_record(full,"group","Transform manipulator","Drag a projected axis or free center; Escape cancels",rect)
   if gui.button("transform_reset","Reset transform") { state["transform_matrix"]=mat.mat4_identity() }
   gui.text_colored("Drag a handle or the center. Escape cancels.","text_dim")
}

#main {
   assert(compact_view(320, 800) && !compact_view(800, 800), "viewer gizmo compact")
   assert(metrics([0, 0, 0, 2, 2, 2], 0).len == 9, "viewer gizmo metrics")
   assert(metrics_screen([-500, -10, -500, 500, 80, 500], 0, [4, 4, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0], 1280, 720).len == 9, "viewer gizmo screen metrics")
   def id = [4, 4, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
   assert(bool(hit_test(id, 100, 100, [-1, -1, -1, 1, 1, 1], 0, 50, 50).get("hit", false)), "viewer gizmo center hit")
   assert(int(hit_test(id, 100, 100, [-1, -1, -1, 1, 1, 1], 0, 80, 50).get("axis", 0)) == 1, "viewer gizmo x hit")
   print("✓ core.os.render.viewer.interface.toolkit.gizmo self-test passed")
}
