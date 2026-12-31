;; Joint outlines use the same projected points for rendering and hit tests.
module core.os.render.viewer.engine.editor.inspect.bones(draw, hit, drag, point, index_of)
use core
use core.os.render.viewer.interface.toolkit.gui as gui
use core.math (sqrt, abs, atan2, clamp)
use core.os.render.viewer.interface.toolkit.gizmo as gizmo
use core.os.render as gfx
use core.os.render.viewer.base.shared (color_u32)
use core.os.render.viewer.graphics.geometry.pose as pose
use core.os.render.viewer.graphics.geometry.snapping as grid

fn index_of(list ids, int id) int {
   mut i = 0
   while i < ids.len {
      if int(ids[i]) == id { return i }
      i += 1
   }
   0
}

fn point(dict matrices, int id, list mvp, f64 w, f64 h) list {
   def m = matrices.get(id, 0)
   if !is_list(m) || m.len < 16 { return [] }
   def screen = gizmo.project_point(mvp, w, h, m[12], m[13], m[14])
   if !is_list(screen) { return [] }
   screen
}

fn hit(dict p, f64 x, f64 y) int {
   def dict points = p.get("points", {})
   mut best = 144.0
   mut id = -1
   for i in p.get("ids", []) {
      def a = points.get(int(i), [])
      if a.len < 2 { continue }
      def dx, dy = x - float(a[0]), y - float(a[1])
      def d = dx*dx + dy*dy
      if d < best { best = d id = int(i) }
   }
   id
}

fn drag(dict p, f64 x, f64 y, bool fine, bool snap, int step) bool {
   def d = p.get("drag", {})
   if !d.contains("start") { return false }
   def start = d.get("start")
   def axis = int(p.get("axis", 2))
   def px, py = float(d.get("px")), float(d.get("py"))
   def sx, sy = float(d.get("sx")) - px, float(d.get("sy")) - py
   def dx, dy = x - px, y - py
   mut delta = (dx - sx - dy + sy) * 0.6
   if sx*sx + sy*sy > 100.0 && dx*dx + dy*dy > 4.0 {
      delta = atan2(sy*dx - sx*dy, sx*dx + sy*dy) * 57.29577951308232
   }
   mut xyz = [start[0],start[1],start[2]]
   def v = float(start[axis]) + delta * (fine ? 0.25 : 1.0)
   xyz[axis] = snap ? grid.quantize(v, grid.increment(1,step)*57.29577951308232) : v
   if !pose.set_angles(p, xyz, !d.get("changed", false)) { return false }
   d["changed"] = true
   true
}

fn draw(dict p, list mvp, f64 w, f64 h, int font) {
   def mats = p.get("matrices", {})
   if !p.get("visible", false) || mats.len == 0 { return }
   def ids = p.get("ids")
   def selected = int(p.get("selected"))
   def parents = p.get("parents")
   mut points = {}
   def accent = gui.theme_color_u32("accent",1.0)
   def light = gui.theme_color_u32("text",0.96)
   def shadow = gui.theme_color_u32("bg_canvas",0.9)
   for joint in ids {
      def id = int(joint)
      points[id] = point(mats,id,mvp,w,h)
   }
   p["points"] = points
   for joint in ids {
      def id = int(joint)
      def parent = int(parents.get(id, -1))
      def a = points.get(id, [])
      if a.len < 2 { continue }
      def x, y = float(a[0]), float(a[1])
      def b = points.get(parent, [])
      if b.len >= 2 {
         def bx, by = float(b[0]), float(b[1])
         def dx, dy = x-bx, y-by
         def length = sqrt(dx*dx+dy*dy)
         if length > 3.0 {
            def r = clamp(length*0.095, 1.8, 6.5)/length
            def col = parent == selected ? accent : light
            gfx.draw_line_2d(x,y,bx,by,shadow,3.8)
            for sign in [-1.0,1.0] {
               def u = bx + 0.23*dx + sign*dy*r
               def v = by + 0.23*dy - sign*dx*r
               gfx.draw_line_2d(bx,by,u,v,col,1.6)
               gfx.draw_line_2d(u,v,x,y,col,1.6)
            }
         }
      }
      gfx.draw_circle(x,y,id == selected ? 6.0 : 4.0,shadow,12)
      gfx.draw_circle(x,y,id == selected ? 4.8 : 2.5,id == selected ? accent : light,12)
   }
   def center = points.get(selected, [])
   if center.len < 2 { return }
   def cx, cy = float(center[0]), float(center[1])
   def axis = int(p.get("axis",2))
   def col = color_u32(gui.theme_axis(axis))
   gfx.draw_circle_lines(cx,cy,38.0,shadow,4.0,48)
   gfx.draw_circle_lines(cx,cy,38.0,col,2.0,48)
   def label = to_str(p.get("labels").get(index_of(ids,selected))) + "   " + ["X","Y","Z"][axis] + "  " + f"{float(pose.angles(p)[axis]):.1f}" + "°"
   gfx.draw_rect_fast(cx+26.0,cy-57.0,float(gfx.measure_text(font,label).get(0))+18.0,25.0,shadow)
   gfx.draw_text(font,label,cx+35.0,cy-53.0,accent)
}
