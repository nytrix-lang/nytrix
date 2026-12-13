;; Blender-style navigation stays anchored to the point under the view centre.
module core.os.ui.render.viewer.engine.editor.navigation(begin, update, shortcut)
use core
use core.math (cos, sin, tan, clamp, PI, max)
use core.os.ui.window.consts

fn shortcut(int k, int mods, bool pose, bool blender) str {
   if mods == MOD_SHIFT && k == KEY_TAB { return "snap" }
   if mods == MOD_CONTROL && k == KEY_TAB { return "pose" }
   if pose {
      if mods == MOD_ALT && k == KEY_R { return "clear" }
      if mods == MOD_CONTROL && k == KEY_Z { return "undo" }
      if (mods == MOD_CONTROL && k == KEY_Y) || (mods == (MOD_CONTROL | MOD_SHIFT) && k == KEY_Z) { return "redo" }
      if mods == 0 && k == KEY_R { return "joint" }
      return ""
   }
   if !blender || mods != 0 { return "" }
   if k == KEY_G { return "move" }
   if k == KEY_R { return "rotate" }
   if k == KEY_S { return "scale" }
   ""
}

fn _direction(f64 yaw, f64 pitch) list {
   def a = yaw * PI / 180.0
   def b = pitch * PI / 180.0
   [sin(a)*cos(b),sin(b),-cos(a)*cos(b)]
}

fn begin(list camera, f64 x, f64 y, f64 distance, bool pan) dict {
   def yaw = float(camera[6])
   def pitch = float(camera[7])
   def d = _direction(yaw,pitch)
   def r = clamp(distance,0.05,10000.0)
   {"x":x, "y":y, "yaw":yaw, "pitch":pitch, "pan":pan, "radius":r,
      "center":[float(camera[0])+r*d[0],float(camera[1])+r*d[1],float(camera[2])+r*d[2]]}
}

fn update(dict state, f64 x, f64 y, f64 height, f64 fov, f64 orbit_gain=0.24, f64 pan_gain=1.0) list {
   def dx = x - float(state.get("x"))
   def dy = y - float(state.get("y"))
   def pan = bool(state.get("pan"))
   def yaw = float(state.get("yaw")) + (pan ? 0.0 : dx*orbit_gain)
   def pitch = clamp(float(state.get("pitch")) + (pan ? 0.0 : dy*orbit_gain),-89.5,89.5)
   def r = float(state.get("radius"))
   def center = state.get("center")
   def d = _direction(yaw,pitch)
   def a = yaw * PI / 180.0
   def b = pitch * PI / 180.0
   def unit = pan ? pan_gain*2.0*r*tan(fov*PI/360.0)/max(height,1.0) : 0.0
   [center[0]-r*d[0]-unit*(dx*cos(a)+dy*sin(a)*sin(b)),
      center[1]-r*d[1]+unit*dy*cos(b),
      center[2]-r*d[2]+unit*(dy*cos(a)*sin(b)-dx*sin(a)),yaw,pitch]
}
