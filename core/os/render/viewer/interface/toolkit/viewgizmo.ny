;; View orientation control. Camera convention matches the native viewer:
;; camera[0:3] is world position, [6] yaw and [7] pitch in degrees; +Y is up.
;; Inspired by the interaction concepts in ImViewGuizmo (MIT), with native
;; Nytrix projection, orbit math, drawing, and caller-owned capture state.
module core.os.render.viewer.interface.toolkit.viewgizmo(geometry,pick,axis_direction,snap_axis,reset,begin_drag,update_drag,end_drag,cancel_drag,draw,draw_demo)
use core
use core.math (PI,cos,sin,sqrt,abs,min,max,clamp,round)
use core.math.float (is_nan,is_inf)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

fn _finite(f64 x) bool { !is_nan(x) && !is_inf(x) }

fn _valid_camera(list camera) bool {
   if camera.len<8 { return false }
   for i in [0,1,2,6,7] {
      if !_finite(float(camera[i])) { return false }
   }
   true
}

;; An orthonormal right/up/forward basis with optional camera roll (radians).
fn _basis(f64 yaw,f64 pitch,f64 roll=0.0) list {
   def f64 a=yaw*PI/180.0
   def f64 b=pitch*PI/180.0
   def f64 c=cos(a)
   def f64 s=sin(a)
   def f64 cp=cos(b)
   def f64 sp=sin(b)
   def f64 cr=cos(roll)
   def f64 sr=sin(roll)
   [[c*cr-s*sp*sr,cp*sr,s*cr+c*sp*sr],
      [-c*sr-s*sp*cr,cp*cr,-s*sr+c*sp*cr],
      [s*cp,sp,-c*cp]]
}

fn _dot(list a,list b) f64 {
   float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2])
}

fn _axis(int id) list {
   match id {
      1 -> [1.0,0.0,0.0]
      2 -> [-1.0,0.0,0.0]
      3 -> [0.0,1.0,0.0]
      4 -> [0.0,-1.0,0.0]
      5 -> [0.0,0.0,1.0]
      6 -> [0.0,0.0,-1.0]
      _ -> []
   }
}

fn axis_direction(int id) str {
   match id {
      1 -> "right"
      2 -> "left"
      3 -> "top"
      4 -> "bottom"
      5 -> "front"
      6 -> "back"
      _ -> ""
   }
}

fn _label(int id) str {
   match id {
      1 -> "+X"
      2 -> "-X"
      3 -> "+Y"
      4 -> "-Y"
      5 -> "+Z"
      6 -> "-Z"
      _ -> ""
   }
}

fn _angles(int id) list {
   match id {
      1 -> [-90.0,0.0]
      2 -> [90.0,0.0]
      3 -> [0.0,-90.0]
      4 -> [0.0,90.0]
      5 -> [0.0,0.0]
      6 -> [180.0,0.0]
      _ -> []
   }
}

fn _radius(f64 radius) f64 {
   _finite(radius) ? clamp(radius,0.05,10000.0) : 4.0
}

fn _pivot(list camera,f64 radius) list {
   def list b=_basis(float(camera[6]),float(camera[7]))
   def list f=b[2]
   [float(camera[0])+radius*float(f[0]),float(camera[1])+radius*float(f[1]),float(camera[2])+radius*float(f[2])]
}

fn _pose(list pivot,f64 radius,f64 yaw,f64 pitch) list {
   def list b=_basis(yaw,pitch)
   def list f=b[2]
   [float(pivot[0])-radius*float(f[0]),float(pivot[1])-radius*float(f[1]),float(pivot[2])-radius*float(f[2]),yaw,pitch]
}

fn _result(list pose,f64 roll,int axis=0) dict {
   {"changed":pose.len==5,"pose":pose,"roll":roll,"axis":axis}
}

fn snap_axis(list camera,f64 radius,int axis) dict {
   "Snap to a signed world axis, keeping the orbit pivot and distance fixed. Clears roll."
   def list a=_angles(axis)
   if !_valid_camera(camera) || a.len!=2 { return _result([],0.0) }
   def f64 r=_radius(radius)
   _result(_pose(_pivot(camera,r),r,float(a[0]),float(a[1])),0.0,axis)
}

fn reset(list camera,f64 radius,f64 yaw=35.0,f64 pitch= -25.0) dict {
   "Reset orientation around the existing pivot, not the world origin."
   if !_valid_camera(camera) || !_finite(yaw) || !_finite(pitch) { return _result([],0.0) }
   def f64 r=_radius(radius)
   _result(_pose(_pivot(camera,r),r,yaw,clamp(pitch,-90.0,90.0)),0.0)
}

fn geometry(list camera,list rect,f64 roll=0.0) dict {
   "Project six signed world-axis tips into the camera's right/up plane, farthest first."
   if !_valid_camera(camera) || rect.len<4 || !_finite(roll) { return {} }
   def f64 x=float(rect[0])
   def f64 y=float(rect[1])
   def f64 w=float(rect[2])
   def f64 h=float(rect[3])
   if !_finite(x) || !_finite(y) || !_finite(w) || !_finite(h) || w<24.0 || h<24.0 { return {} }
   def f64 cx=x+w*0.5
   def f64 cy=y+h*0.5
   def f64 radius=min(w,h)*0.46
   def f64 tip_radius=clamp(radius*0.22,3.0,15.0)
   def f64 span=radius-tip_radius-2.0
   def list b=_basis(float(camera[6]),float(camera[7]),roll)
   def list right=b[0]
   def list up=b[1]
   def list forward=b[2]
   mut list tips=[]
   for id in range(1,7) {
      def int axis=int(id)
      def list d=_axis(axis)
      def f64 z= -_dot(d,forward)
      def dict tip={"id":axis,"x":cx+span*_dot(d,right),"y":cy-span*_dot(d,up),
         "depth":z,"radius":tip_radius,"label":_label(axis),"direction":axis_direction(axis)}
      ;; Stable insertion sort of only six handles. Draw front handles last.
      mut int i=tips.len
      tips=tips.append(tip)
      while i>0 {
         def dict prev=tips[i-1]
         if float(prev["depth"])<=z { break }
         tips[i]=prev
         i-=1
      }
      tips[i]=tip
   }
   {"cx":cx,"cy":cy,"radius":radius,"tips":tips}
}

fn _pick_geometry(dict geo,f64 x,f64 y) int {
   if !geo.contains("tips") || !_finite(x) || !_finite(y) { return -1 }
   def f64 dx=x-float(geo["cx"])
   def f64 dy=y-float(geo["cy"])
   def f64 r=float(geo["radius"])
   if dx*dx+dy*dy>r*r { return -1 }
   def list tips=geo["tips"]
   ;; Hit the topmost visible circle first, exactly matching painter order.
   mut int i=tips.len-1
   while i>=0 {
      def dict p=tips[i]
      def f64 ux=x-float(p["x"])
      def f64 uy=y-float(p["y"])
      def f64 rad=float(p["radius"])
      if ux*ux+uy*uy<=rad*rad { return int(p["id"]) }
      i-=1
   }
   0
}

fn pick(list camera,list rect,f64 x,f64 y,f64 roll=0.0) int {
   "Returns -1 outside, 0 on the orbit disc, or 1..6 for +X,-X,+Y,-Y,+Z,-Z."
   _pick_geometry(geometry(camera,rect,roll),x,y)
}

fn _wrap_yaw(f64 a) f64 {
   ;; Bound pointer deltas before wrapping, so even corrupt input cannot loop.
   def f64 v=clamp(a,-7200.0,7200.0)
   mut f64 out=v
   while out>180.0 { out-=360.0 }
   while out<= -180.0 { out+=360.0 }
   out
}

fn begin_drag(dict state,list camera,f64 radius,list rect,f64 x,f64 y,f64 roll=0.0) bool {
   "Capture one primary press. No camera modification occurs before movement or release."
   if bool(state.get("active",false)) { return false }
   def int axis=pick(camera,rect,x,y,roll)
   if axis<0 { return false }
   def f64 r=_radius(radius)
   state["active"]=true
   state["dragging"]=false
   state["axis"]=axis
   state["rect"]=[float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3])]
   state["camera"]=[float(camera[0]),float(camera[1]),float(camera[2]),0.0,0.0,0.0,float(camera[6]),float(camera[7])]
   state["pivot"]=_pivot(camera,r)
   state["radius"]=r
   state["roll"]=roll
   state["x"]=x
   state["y"]=y
   state["yaw"]=float(camera[6])
   state["pitch"]=float(camera[7])
   state["threshold"]=clamp(min(float(rect[2]),float(rect[3]))*0.025,3.0,7.0)
   true
}

fn update_drag(dict state,f64 x,f64 y) dict {
   "Move the camera around the captured pivot. The pitch limit rebases each event."
   def f64 roll=float(state.get("roll",0.0))
   if !bool(state.get("active",false)) || !_finite(x) || !_finite(y) { return _result([],roll) }
   def f64 dx=x-float(state["x"])
   def f64 dy=y-float(state["y"])
   if dx==0.0 && dy==0.0 { return _result([],roll) }
   def f64 threshold=float(state["threshold"])
   if !bool(state["dragging"]) && dx*dx+dy*dy<threshold*threshold { return _result([],roll) }
   state["dragging"]=true
   def f64 yaw=_wrap_yaw(float(state["yaw"])+clamp(dx,-2000.0,2000.0)*0.5)
   def f64 pitch=dy==0.0 ? float(state["pitch"]) : clamp(float(state["pitch"])+clamp(dy,-2000.0,2000.0)*0.5,-89.5,89.5)
   state["x"]=x
   state["y"]=y
   state["yaw"]=yaw
   state["pitch"]=pitch
   _result(_pose(state["pivot"],float(state["radius"]),yaw,pitch),roll)
}

fn end_drag(dict state,f64 x,f64 y) dict {
   "Release capture. Click a visible tip to snap, or complete an orbit."
   def f64 roll=float(state.get("roll",0.0))
   if !bool(state.get("active",false)) { return _result([],roll) }
   def dict out=update_drag(state,x,y)
   state["active"]=false
   if bool(state["dragging"]) { state["dragging"]=false return out }
   def list camera=state["camera"]
   def int axis=int(state["axis"])
   if axis<=0 || pick(camera,state["rect"],x,y,roll)!=axis { return _result([],roll) }
   ;; At an exact axial view the opposite endpoint is occluded. Clicking
   ;; the facing endpoint again selects its opposite without fake geometry.
   def list b=_basis(float(camera[6]),float(camera[7]))
   if -_dot(_axis(axis),b[2])>0.99999 {
      axis=(axis&1)==1 ? axis+1 : axis-1
   }
   snap_axis(camera,float(state["radius"]),axis)
}

fn cancel_drag(dict state) dict {
   "Cancel capture; restore the starting pose if a drag already moved it."
   def f64 roll=float(state.get("roll",0.0))
   def bool restore=bool(state.get("active",false)) && bool(state.get("dragging",false))
   state["active"]=false
   state["dragging"]=false
   if !restore { return _result([],roll) }
   def list c=state["camera"]
   _result([float(c[0]),float(c[1]),float(c[2]),float(c[6]),float(c[7])],roll)
}

fn draw(list camera,list rect,int hover= -1,f64 roll=0.0) bool {
   "Paint orientation disc and signed axis handles in current GUI layer."
   def dict geo=geometry(camera,rect,roll)
   if !geo.contains("tips") { return false }
   def f64 cx=float(geo["cx"])
   def f64 cy=float(geo["cy"])
   def f64 r=float(geo["radius"])
   def list tips=geo["tips"]
   gui.paint_rounded_rect(cx-r,cy-r,r*2.0,r*2.0,r,gui.theme_color_alpha("surface",hover>=0 ? 0.96 : 0.76))
   for raw in tips {
      def dict p=raw
      def int id=int(p["id"])
      def f64 x=float(p["x"])
      def f64 y=float(p["y"])
      def f64 z=float(p["depth"])
      def list ink=gui.theme_axis((id-1)/2,z>=0.0 ? 0.95 : 0.42)
      gui.paint_line(cx,cy,x,y,ink,max(1.0,r*0.027))
   }
   for raw in tips {
      def dict p=raw
      def int id=int(p["id"])
      def f64 x=float(p["x"])
      def f64 y=float(p["y"])
      def f64 z=float(p["depth"])
      def f64 rr=float(p["radius"])
      if id==hover { gui.paint_rounded_rect(x-rr-2.0,y-rr-2.0,(rr+2.0)*2.0,(rr+2.0)*2.0,rr+2.0,gui.theme_color("text")) }
      gui.paint_rounded_rect(x-rr,y-rr,rr*2.0,rr*2.0,rr,gui.theme_color("surface"))
      gui.paint_rounded_rect(x-rr,y-rr,rr*2.0,rr*2.0,rr,gui.theme_axis((id-1)/2,z>=0.0 ? 1.0 : 0.55))
      if rr>=7.0 { gui.paint_centered_text([x-rr,y-rr,rr*2.0,rr*2.0],to_str(p["label"]),gui.theme_color("text"),true) }
   }
   true
}

fn _demo_commit(dict state,dict result) {
   if !bool(result.get("changed",false)) { return }
   def list p=result["pose"]
   state["view_camera"]=[float(p[0]),float(p[1]),float(p[2]),0.0,0.0,0.0,float(p[3]),float(p[4])]
   state["view_roll"]=float(result["roll"])
}

fn _cube_preview(list camera,list rect,f64 roll) {
   def list b=_basis(float(camera[6]),float(camera[7]),roll)
   def list right=b[0]
   def list up=b[1]
   def f64 cx=float(rect[0])+float(rect[2])*0.5
   def f64 cy=float(rect[1])+float(rect[3])*0.5
   def f64 s=min(float(rect[2]),float(rect[3]))*0.24
   mut list points=[]
   for i in range(8) {
      def int n=int(i)
      def list p=[(n&1)!=0 ? 1.0 : -1.0,(n&2)!=0 ? 1.0 : -1.0,(n&4)!=0 ? 1.0 : -1.0]
      points=points.append([cx+s*_dot(p,right),cy-s*_dot(p,up)])
   }
   for i in range(8) {
      def int n=int(i)
      for axis in range(3) {
         def int j=n^(1<<int(axis))
         if j<=n { continue }
         def list p=points[n]
         def list q=points[j]
         gui.paint_line(float(p[0]),float(p[1]),float(q[0]),float(q[1]),gui.theme_axis(int(axis),0.66),max(1.0,gui.scale()*1.6))
      }
   }
}

fn draw_demo(dict state) {
   if !state.contains("view_camera") {
      def dict initial=reset([0.0,0.0,4.0,0.0,0.0,0.0,0.0,0.0],4.0)
      state["view_capture"]={}
      state["view_roll"]=0.0
      _demo_commit(state,initial)
   }
   def f64 z=gui.scale()
   def list canvas=gui._layout_rect(gui.remaining_w(),156.0*z)
   def f64 x=float(canvas[0])
   def f64 y=float(canvas[1])
   def f64 w=float(canvas[2])
   def f64 h=float(canvas[3])
   if w<=0.0 || h<=0.0 { return }
   def f64 size=min(min(w,h),144.0*z)
   def bool preview=w>=size*1.65
   def f64 gx=preview ? x+w-size-4.0*z : x+(w-size)*0.5
   def list rect=[gx,y+(h-size)*0.5,size,size]
   def dict drag=state["view_capture"]
   def str full=gui._wid("view_orientation")
   gui._register_focusable(full)
   gui._begin_interact_widget(full,float(rect[0]),float(rect[1]),size,size,true)
   def list mouse=gui.mouse_xy()
   def f64 mx=float(mouse[0])
   def f64 my=float(mouse[1])
   if gui._disabled_on==0 {
      if gui._iw_held && !bool(drag.get("active",false)) && int(state.get("view_press_seq",-1))!=gui.mouse_press_seq() {
         state["view_press_seq"]=gui.mouse_press_seq()
         def list press=gui.mouse_press_xy()
         _=begin_drag(drag,state["view_camera"],4.0,rect,float(press[0]),float(press[1]),float(state["view_roll"]))
      }
      if gui._iw_held { _demo_commit(state,update_drag(drag,mx,my)) }
      elif gui._iw_released { _demo_commit(state,end_drag(drag,mx,my)) }
      elif bool(drag.get("active",false)) { _demo_commit(state,cancel_drag(drag)) }
      if gui.focused_id()==full {
         if gui.key_pressed(key.KEY_ESCAPE) { _demo_commit(state,cancel_drag(drag)) }
         if gui.key_pressed(key.KEY_HOME) { _demo_commit(state,reset(state["view_camera"],4.0)) }
      }
   } elif bool(drag.get("active",false)) { _demo_commit(state,cancel_drag(drag)) }
   if gui._iw_visible {
      gui.push_clip_rect(canvas)
      gui.paint_rounded_rect(x,y,w,h,5.0*z,gui.theme_color("surface"))
      if preview { _cube_preview(state["view_camera"],[x,y,gx-x,h],float(state["view_roll"])) }
      def int hover=gui._iw_hovered ? pick(state["view_camera"],rect,mx,my,float(state["view_roll"])) : -1
      _=draw(state["view_camera"],rect,hover,float(state["view_roll"]))
      gui.pop_clip_rect()
   }
   gui._accessibility_record(full,"group","View orientation","Drag to orbit; select an axis; Home resets",rect)
   def f64 bw=max(36.0*z,min(72.0*z,(w-16.0*z)/3.0))
   for id in range(1,7) {
      def int axis=int(id)
      if axis!=1 && axis!=4 { gui.same_line() }
      if gui.button("view_axis_"+to_str(axis),_label(axis),bw) {
         _demo_commit(state,snap_axis(state["view_camera"],4.0,axis))
      }
   }
   if gui.button("view_reset","Reset view") { _demo_commit(state,reset(state["view_camera"],4.0)) }
   def list camera=state["view_camera"]
   gui.text_colored("Yaw "+to_str(round(float(camera[6])))+" / Pitch "+to_str(round(float(camera[7]))),"text_dim")
   gui.text_colored("Drag to orbit. Click axes to align.","text_dim")
}
