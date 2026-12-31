;; Keywords: engine overlay profile console info os ui render viewer scene
;; Viewport overlay helpers for profile, console, selection, and status information.
;; References:
;; - core.os.render.viewer.engine.state
;; - core.os.render.viewer.base.diagnostics.dump
module core.os.render.viewer.engine.ui.overlay(init, prepare_pass, fps_skip_reuse, draw_fps, draw_backdrop, draw_crosshair_pixels, draw_crosshair, orientation_axes, orientation_targets, orientation_pick, draw_orientation)
use core
use core.math (sqrt, cos, sin, PI)
use core.math.float (is_nan,is_inf)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render as gfx
use core.os.render.viewer.engine.ui.reticle as sight
use core.os.render.viewer.graphics.geometry.matrix as rmat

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
def list _ORIENTATION_NAMES = ["right", "top", "front", "left", "bottom", "back"]
def list _ORIENTATION_AXIS_LABELS = ["+X", "+Y", "+Z", "-X", "-Y", "-Z"]
mut bool _ot_valid = false
mut f64 _ot_v00 = 0.0 mut f64 _ot_v01 = 0.0 mut f64 _ot_v02 = 0.0
mut f64 _ot_v10 = 0.0 mut f64 _ot_v11 = 0.0 mut f64 _ot_v12 = 0.0
mut f64 _ot_v20 = 0.0 mut f64 _ot_v21 = 0.0 mut f64 _ot_v22 = 0.0
mut f64 _ot_rx = 0.0 mut f64 _ot_ry = 0.0 mut f64 _ot_rw = 0.0 mut f64 _ot_rh = 0.0
mut f64 _ot_scale = 0.0
mut list _ot_cached = []
mut int _cached_marker_src_font = 0
mut int _cached_marker_px = -1
mut int _cached_marker_font = 0

fn init() bool { _reset_overlay() }

fn _reset_overlay() bool {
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
   "Invert the five ticks. Fall back to the cached mesh or pixels on draw failure. Returns [center_x, center_y]."
   def cx = float(int(ww * 0.5))
   def cy = float(int(wh * 0.5))
   sight.begin()
   sight.tick(cx-1.0,cy-1.0,2.0,2.0)
   sight.tick(cx-1.0,cy-9.0,2.0,4.0)
   sight.tick(cx-1.0,cy+5.0,2.0,4.0)
   sight.tick(cx-9.0,cy-1.0,4.0,2.0)
   sight.tick(cx+5.0,cy-1.0,4.0,2.0)
   if sight.flush() { return [cx,cy] }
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

fn orientation_axes(any view, any rect, f64 scale=1.0) list {
   "Returns three camera-oriented world axes in the lower-left of a viewport. Rows are [axis, cx, cy, ex, ey, depth, label_x, label_y]; an undersized viewport returns []."
   if !is_list(view) || view.len < 18 || !is_list(rect) || rect.len < 4 || scale <= 0.0 { return [] }
   def w = float(rect[2])
   def h = float(rect[3])
   if w < 90.0*scale || h < 90.0*scale { return [] }
   def cx = float(rect[0]) + 40.0*scale
   def cy = float(rect[1]) + h - 40.0*scale
   def radius = 19.0*scale
   mut list axes = []
   for axis in range(3) {
      ;; The camera view's basis columns transform the world unit axes.
      ;; Discard translation and projection; invert Y for screen coordinates.
      def dx = rmat.mat4_get(view,0,axis)
      def dy = -rmat.mat4_get(view,1,axis)
      def depth = rmat.mat4_get(view,2,axis)
      def length = sqrt(dx*dx+dy*dy)
      def ex, ey = cx+dx*radius, cy+dy*radius
      mut lx, ly = cx-8.0*scale, cy+8.0*scale
      if length > 0.10 {
         lx = ex+dx/length*8.0*scale
         ly = ey+dy/length*8.0*scale
      }
      ;; Two axes may project to the same endpoint at diagonal views. Offset
      ;; the later label sideways while preserving the actual axis direction.
      for a in axes {
         def ox, oy = lx-float(a[6]), ly-float(a[7])
         if ox*ox+oy*oy < 12.0*scale*12.0*scale && length > 0.10 {
            lx -= dy/length*12.0*scale
            ly += dx/length*12.0*scale
         }
      }
      axes = axes.append([axis,cx,cy,ex,ey,depth,lx,ly])
   }
   axes
}

fn _orientation_room(f64 x,f64 y,f64 cx,f64 cy,f64 scale,list placed) f64 {
   def dx=x-cx,dy=y-cy
   if dx*dx+dy*dy>32.0*32.0*scale*scale { return -1.0 }
   mut f64 distance=1000000.0
   for a in placed {
      def ox=x-float(a[5]),oy=y-float(a[6])
      distance=min(distance,ox*ox+oy*oy)
   }
   distance
}

fn _orientation_place(f64 x,f64 y,f64 cx,f64 cy,f64 scale,list placed) list {
   def clearance=20.5*20.5*scale*scale
   mut f64 best=_orientation_room(x,y,cx,cy,scale,placed)
   if best>=clearance { return [x,y] }
   mut f64 bx=x,by=y
   ;; A front/back pair can project to exactly the same point. Keep the
   ;; nearer target in its true position and fan the obscured target out
   ;; to the closest free spot, so both directions remain selectable.
   def offsets=[[1.0,0.0],[-1.0,0.0],[0.0,-1.0],[0.0,1.0],
      [0.707107,-0.707107],[-0.707107,-0.707107],[0.707107,0.707107],[-0.707107,0.707107]]
   for step in [6.0,12.0,18.0,24.0,30.0,36.0] {
      for d in offsets {
         def px=x+float(d[0])*float(step)*scale
         def py=y+float(d[1])*float(step)*scale
         def room=_orientation_room(px,py,cx,cy,scale,placed)
         if room>=clearance { return [px,py] }
         if room>best { bx=px by=py best=room }
      }
   }
   ;; With a rolled cardinal camera, four nearly orthogonal spokes can
   ;; occupy the perimeter and leave the occluded direction at the pivot.
   ;; Sample the full perimeter for the gap between spokes rather than
   ;; favoring a screen-space diagonal that may be occupied.
   for i in range(32) {
      def angle=float(i)*PI/16.0
      def px=cx+cos(angle)*31.99*scale
      def py=cy+sin(angle)*31.99*scale
      def room=_orientation_room(px,py,cx,cy,scale,placed)
      if room>best { bx=px by=py best=room }
   }
   [bx,by]
}

fn orientation_targets(any view,any rect,f64 scale=1.0) list {
   "Returns six camera direction targets in the top-right of the viewport, farthest first. Rows are [name,axis,sign,cx,cy,x,y,depth,radius]. Targets share geometry with drawing and picking."
   if !is_list(view) || view.len<18 || !is_list(rect) || rect.len<4 || scale<=0.0 || is_nan(scale) || is_inf(scale) { return [] }
   def rx=float(rect[0]),ry=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<90.0*scale || h<90.0*scale || is_nan(w) || is_nan(h) || is_inf(w) || is_inf(h) { return [] }
   def v00=rmat.mat4_get(view,0,0),v01=rmat.mat4_get(view,0,1),v02=rmat.mat4_get(view,0,2)
   def v10=rmat.mat4_get(view,1,0),v11=rmat.mat4_get(view,1,1),v12=rmat.mat4_get(view,1,2)
   def v20=rmat.mat4_get(view,2,0),v21=rmat.mat4_get(view,2,1),v22=rmat.mat4_get(view,2,2)
   if _ot_valid && _ot_scale==scale && _ot_rx==rx && _ot_ry==ry && _ot_rw==w && _ot_rh==h &&
   _ot_v00==v00 && _ot_v01==v01 && _ot_v02==v02 &&
   _ot_v10==v10 && _ot_v11==v11 && _ot_v12==v12 &&
   _ot_v20==v20 && _ot_v21==v21 && _ot_v22==v22 {
      return _ot_cached
   }
   def cx=rx+w-45.0*scale
   def cy=ry+45.0*scale
   if is_nan(cx) || is_inf(cx) || is_nan(cy) || is_inf(cy) { return [] }
   def radius=9.5*scale
   mut list raw=[]
   for i in range(6) {
      def axis=i%3
      def sign=i<3 ? 1.0 : -1.0
      def dx=(axis==0 ? v00 : (axis==1 ? v01 : v02))*sign
      def dy=-(axis==0 ? v10 : (axis==1 ? v11 : v12))*sign
      def depth=(axis==0 ? v20 : (axis==1 ? v21 : v22))*sign
      if is_nan(dx) || is_nan(dy) || is_nan(depth) || is_inf(dx) || is_inf(dy) || is_inf(depth) { return [] }
      raw=__append(raw, [_ORIENTATION_NAMES[i],axis,sign,cx,cy,cx+dx*29.0*scale,cy+dy*29.0*scale,depth,radius])
   }
   ;; Reserve screen space for the nearest targets first, independent of
   ;; camera distance, FOV or projection. Reverse that order for painting.
   mut list placed=[]
   mut list used=[false,false,false,false,false,false]
   while placed.len<6 {
      mut int best=-1
      mut f64 depth=-1e9
      for i in range(6) {
         if !bool(used[i]) && float(raw[i][7])>depth {
            best=i
            depth=float(raw[i][7])
         }
      }
      if best<0 { return [] }
      used[best]=true
      def a=raw[best]
      def p=_orientation_place(float(a[5]),float(a[6]),cx,cy,scale,placed)
      placed=__append(placed, [a[0],a[1],a[2],cx,cy,p[0],p[1],depth,radius])
   }
   mut list out=[]
   mut int i=placed.len-1
   while i>=0 { out=__append(out, placed[i]) i-=1 }
   _ot_v00=v00 _ot_v01=v01 _ot_v02=v02
   _ot_v10=v10 _ot_v11=v11 _ot_v12=v12
   _ot_v20=v20 _ot_v21=v21 _ot_v22=v22
   _ot_rx=rx _ot_ry=ry _ot_rw=w _ot_rh=h _ot_scale=scale
   _ot_cached=out _ot_valid=true
   out
}

fn _orientation_projection_rect(any rect,f64 cx,f64 cy,f64 scale) list {
   ;; The chip is optional on short viewports; the six directions still fit.
   if float(rect[3])<111.0*scale { return [] }
   [cx-28.0*scale,cy+45.0*scale,56.0*scale,17.0*scale]
}

fn _orientation_chip_contains(list chip,f64 x,f64 y,f64 scale) bool {
   if chip.len!=4 { return false }
   def left=float(chip[0]),top=float(chip[1]),w=float(chip[2]),h=float(chip[3])
   if x<left || x>left+w || y<top || y>top+h { return false }
   def r=4.0*scale
   def dx=x-max(left+r,min(left+w-r,x))
   def dy=y-max(top+r,min(top+h-r,y))
   dx*dx+dy*dy<=r*r
}

fn orientation_pick(any view,any rect,f64 scale,f64 x,f64 y,bool projection=false,bool orbit=false) str {
   "Returns a camera direction, an enabled projection/orbit control, or an empty string. Overlapping targets are hit in reverse paint order."
   def targets=orientation_targets(view,rect,scale)
   if targets.len!=6 { return "" }
   mut int i=targets.len-1
   while i>=0 {
      def a=targets[i]
      def dx=x-float(a[5]),dy=y-float(a[6]),r=float(a[8])
      if dx*dx+dy*dy<=r*r { return to_str(a[0]) }
      i-=1
   }
   def cx=float(targets[0][3]),cy=float(targets[0][4])
   if projection && _orientation_chip_contains(_orientation_projection_rect(rect,cx,cy,scale),x,y,scale) { return "projection" }
   if orbit {
      def dx=x-cx,dy=y-cy
      if dx*dx+dy*dy<=42.5*42.5*scale*scale { return "orbit" }
   }
   ""
}

fn draw_orientation(any view, any rect, int font, f64 scale=1.0, str hover="",str projection="",bool orbit=false) bool {
   "Draws the six camera navigation targets in a prepared 2D overlay pass. Projection ('perspective' or 'orthographic') and orbit are optional controls the caller must handle."
   def targets=orientation_targets(view,rect,scale)
   if targets.len!=6 || !font { return false }
   def cx=float(targets[0][3]),cy=float(targets[0][4])
   def list neutral=gui.theme_color_alpha("bg_canvas",1.0)
   def list text=gui.theme_color_alpha("text",1.0)
   def int marker_px=int(max(7.0,11.0*scale+0.5))
   if font!=_cached_marker_src_font || marker_px!=_cached_marker_px {
      _cached_marker_font=gfx.font_at_size(font,marker_px)
      _cached_marker_src_font=font
      _cached_marker_px=marker_px
   }
   def marker_font=_cached_marker_font
   ;; A quiet backing keeps spokes legible on a bright or busy model.
   ;; Only show the orbit boundary when the caller supports dragging it.
   gfx.draw_circle(cx,cy,42.5*scale,gui.theme_color_u32("bg_canvas",hover=="orbit" && orbit ? 0.88 : 0.52),40)
   if orbit { gfx.draw_circle_lines(cx,cy,42.0*scale,gui.theme_color_u32("text",hover=="orbit" ? 0.8 : 0.24),scale,40) }
   for a in targets {
      def x=float(a[5]),y=float(a[6])
      def dx=x-cx,dy=y-cy
      if dx*dx+dy*dy>1.0*scale*scale {
         def hot=hover==to_str(a[0])
         gfx.draw_line_2d(cx,cy,x,y,gui.theme_axis(int(a[1]),hot ? 1.0 : (float(a[7])<0.0 ? 0.4 : 0.86)),(hot ? 2.0 : 1.25)*scale)
      }
   }
   gfx.draw_circle(cx,cy,3.0*scale,neutral,16)
   gfx.draw_circle(cx,cy,1.7*scale,gui.theme_color_u32("text",0.9),16)
   for a in targets {
      def axis=int(a[1])
      def x=float(a[5]),y=float(a[6]),r=float(a[8])
      def depth=float(a[7])
      def facing=depth>=0.0
      def hot=hover==to_str(a[0])
      def aligned=depth>0.999
      def col=gui.theme_axis(axis,1.0)
      ;; The front hemisphere is filled; the back hemisphere is hollow.
      ;; Keep the active/hover ring inside the hit circle, including at the
      ;; densest camera angles, so the visible button matches the hit area.
      gfx.draw_circle(x,y,r,col,24)
      if !facing { gfx.draw_circle(x,y,r-1.5*scale,neutral,24) }
      if hot || aligned {
         gfx.draw_circle_lines(x,y,r-0.8*scale,gui.theme_color_u32("text",hot ? 1.0 : 0.68),(hot ? 1.6 : 1.0)*scale,24)
      }
      def label=_ORIENTATION_AXIS_LABELS[axis+(float(a[2])<0.0 ? 3 : 0)]
      gfx.draw_text_centered(marker_font,label,x,y,facing ? neutral : col)
   }
   if projection=="perspective" || projection=="orthographic" {
      def chip=_orientation_projection_rect(rect,cx,cy,scale)
      if chip.len==4 {
         def x=float(chip[0]),y=float(chip[1]),w=float(chip[2]),h=float(chip[3])
         def hot=hover=="projection"
         gfx.draw_rect_rounded_sdf(x,y,w,h,4.0*scale,gui.theme_color_u32(hot ? "surface_hover" : "bg_canvas",0.9))
         gfx.draw_rect_rounded_sdf_outline(x,y,w,h,4.0*scale,scale,gui.theme_color_u32(hot ? "text" : "border",hot ? 0.9 : 0.72))
         gfx.draw_text_centered(marker_font,projection=="orthographic" ? "Ortho" : "Persp",x+w*0.5,y+h*0.5,text)
      }
   }
   true
}

#main {
   assert(_reset_overlay(), "overlay init")
   assert(fps_skip_reuse(false, 60) == false, "overlay fps reuse")
   assert(f"{841:04}" == "0841", "overlay fps padding")
   print("✓ viewer overlay self-test passed")
}
