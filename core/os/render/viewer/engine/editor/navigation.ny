;; Shared editor navigation and direct transforms, anchored to the view centre.
module core.os.render.viewer.engine.editor.navigation(begin, update, advance, shortcut, direction_angles, axis_view, focus_radius, dolly)
use core
use core.math (cos, sin, tan, exp, clamp, PI, max)
use core.math.float (is_nan,is_inf)
use core.os.render.window.consts

fn shortcut(int k, int mods, bool pose) str {
   if mods == MOD_SHIFT && k == KEY_TAB { return "snap" }
   if mods == MOD_CONTROL && k == KEY_TAB { return "pose" }
   if pose {
      if mods == MOD_ALT && k == KEY_R { return "clear" }
      if mods == MOD_CONTROL && k == KEY_Z { return "undo" }
      if (mods == MOD_CONTROL && k == KEY_Y) || (mods == (MOD_CONTROL | MOD_SHIFT) && k == KEY_Z) { return "redo" }
      if mods == 0 && k == KEY_R { return "joint" }
      return ""
   }
   if mods != 0 { return "" }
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

fn begin(list camera, f64 x, f64 y, f64 distance, bool pan, f64 roll=0.0) dict {
   def yaw = float(camera[6])
   def pitch = float(camera[7])
   def d = _direction(yaw,pitch)
   def r = clamp(distance,0.05,10000.0)
   {"x":x, "y":y, "yaw":yaw, "pitch":pitch, "pan":pan, "radius":r, "roll":roll,
      "center":[float(camera[0])+r*d[0],float(camera[1])+r*d[1],float(camera[2])+r*d[2]]}
}

fn update(dict state, f64 x, f64 y, f64 height, f64 fov, f64 orbit_gain=0.24, f64 pan_gain=1.0, f64 ortho_height=0.0) list {
   def dx = x - float(state.get("x"))
   def dy = y - float(state.get("y"))
   def pan = bool(state.get("pan"))
   def yaw = float(state.get("yaw")) + (pan ? 0.0 : dx*orbit_gain)
   def pitch = pan || dy==0.0 ? float(state.get("pitch")) :
      clamp(float(state.get("pitch")) + dy*orbit_gain,-89.5,89.5)
   def r = float(state.get("radius"))
   def center = state.get("center")
   def d = _direction(yaw,pitch)
   def a = yaw * PI / 180.0
   def b = pitch * PI / 180.0
   def span = ortho_height>0.0 ? ortho_height : 2.0*r*tan(fov*PI/360.0)
   def unit = pan ? pan_gain*span/max(height,1.0) : 0.0
   ;; Match the actual view's right/up basis, including authored camera roll.
   ;; In the unrolled basis the screen-space pan is -dx*right + dy*up.
   def roll=float(state.get("roll",0.0))
   def ux=dx*cos(roll)-dy*sin(roll)
   def uy=dy*cos(roll)+dx*sin(roll)
   [center[0]-r*d[0]-unit*(ux*cos(a)+uy*sin(a)*sin(b)),
      center[1]-r*d[1]+unit*uy*cos(b),
      center[2]-r*d[2]+unit*(uy*cos(a)*sin(b)-ux*sin(a)),yaw,pitch]
}

fn advance(dict state,f64 x,f64 y,f64 height,f64 fov,f64 orbit_gain=0.24,f64 pan_gain=1.0,f64 ortho_height=0.0) list {
   "Interactive orbit rebases the pointer after each event so reversing away from a pole responds immediately."
   def view=update(state,x,y,height,fov,orbit_gain,pan_gain,ortho_height)
   ;; Keep the pivot fixed and preserve absolute pan behavior. Rebase orbit
   ;; only: any movement discarded by the pitch limit is not owed later.
   if !bool(state.get("pan",false)) {
      state["x"]=x
      state["y"]=y
      state["yaw"]=view[3]
      state["pitch"]=view[4]
   }
   view
}

fn focus_radius(list camera,list point,f64 fallback=4.0) f64 {
   "Positive forward depth of a world-space focus point, falling back when it is behind the view."
   if camera.len<8 || point.len<3 { return clamp(fallback,0.05,10000.0) }
   def d=_direction(float(camera[6]),float(camera[7]))
   def depth=(float(point[0])-float(camera[0]))*d[0]+(float(point[1])-float(camera[1]))*d[1]+(float(point[2])-float(camera[2]))*d[2]
   if is_nan(depth) || is_inf(depth) || depth<=0.05 { return clamp(fallback,0.05,10000.0) }
   clamp(depth,0.05,10000.0)
}

fn dolly(list camera,f64 radius,f64 steps,f64 gain=0.12,f64 min_radius=0.05,f64 max_radius=10000.0) list {
   "Moves along the view axis while keeping the orbit pivot and field of view fixed. Returns pose plus radius."
   if camera.len<8 { return [] }
   def r=clamp(radius,min_radius,max_radius)
   def next_r=clamp(r*exp(clamp(-steps*gain,-50.0,50.0)),min_radius,max_radius)
   def yaw=float(camera[6])
   def pitch=float(camera[7])
   def d=_direction(yaw,pitch)
   def distance=r-next_r
   [float(camera[0])+distance*d[0],float(camera[1])+distance*d[1],float(camera[2])+distance*d[2],yaw,pitch,next_r]
}

fn direction_angles(str direction) list {
   match direction {
      "front" -> [0.0,0.0]
      "back" -> [180.0,0.0]
      "right" -> [-90.0,0.0]
      "left" -> [90.0,0.0]
      "top" -> [0.0,-90.0]
      "bottom" -> [0.0,90.0]
      _ -> []
   }
}

fn axis_view(list camera,f64 radius,str direction) list {
   def angles=direction_angles(direction)
   if angles.len!=2 || camera.len<8 { return [] }
   def state=begin(camera,0.0,0.0,radius,false)
   def center=state.get("center",[])
   def r=float(state.get("radius",4.0))
   def yaw=float(angles[0])
   def pitch=float(angles[1])
   def d=_direction(yaw,pitch)
   [center[0]-r*d[0],center[1]-r*d[1],center[2]-r*d[2],yaw,pitch]
}
