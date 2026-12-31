;; Keywords: engine gizmo transform move rotate scale os ui render viewer scene
;; Engine-specific transform gizmo interaction and selected-object manipulation helpers.
;; References:
;; - core.os.render.viewer.interface.toolkit.gizmo
;; - core.os.render.viewer.graphics.scene
module core.os.render.viewer.engine.ui.gizmo(_draw_scene_world_gizmo, _scene_world_gizmo_pick, _scene_world_gizmo_axis_tangent, _scene_world_gizmo_axis_drag_coord, _scene_world_gizmo_drag_bounds, root_gizmo_pivot, root_gizmo_geometry, root_gizmo_pick)
use core
use core.os.render.viewer.engine.ui.sections as sections
use core.os.render.viewer.graphics.scene.identity (active_scene)
use core.math
use core.os.render.viewer.graphics.geometry.matrix as rmat
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.gizmo as viewer_gizmo
use core.os.render.viewer.graphics.scene as scene_engine
use core.os.render.viewer.engine.ui.hierarchy as tree
use core.os.render.viewer.engine.editor.selection as selection
use core.os.render.viewer.engine.editor.placements as placement
use core.os.render.viewer.engine.state
use core.os.render.viewer.engine.workspace (_gui_probe_mode_enabled, _batch_dump_enabled, _proof_dump_active, _scene_selection_bounds)

fn root_gizmo_pivot(any scene) list {
   "Returns the exact world-space pivot of the renderer's root edit transform."
   if !is_dict(scene) { return [] }
   ;; The renderer applies T(edit) * T(pivot) * R * S * T(-pivot).
   ;; Neither the visible bounds nor an inspected part defines that pivot.
   def p=scene_engine._scene_edit_pivot(scene)
   [float(p[0])+scene_engine.scene_mesh_num(scene,"edit_tx",0.0),
      float(p[1])+scene_engine.scene_mesh_num(scene,"edit_ty",0.0),
      float(p[2])+scene_engine.scene_mesh_num(scene,"edit_tz",0.0)]
}

fn _part_index() int {
   if _scene_selected || !_gui_show_editor || !is_dict(active_scene) { return -1 }
   placement.target(active_scene,tree.selected_part())
}

fn _handle_target() dict {
   def i=_part_index()
   if i<0 { return active_scene }
   def world=scene_engine.scene_active_model_matrix_into(active_scene,M_SP,M_ID,M_W,M_PT,M_PR,M_PS,M_PW,M_Ptmp)
   def b=selection.selected_bounds(active_scene,world,i)
   if b.len!=6 { return {} }
   def d=placement.values(active_scene,i)
   {"edit_pivot_x":(float(b[0])+float(b[3]))*0.5,"edit_pivot_y":(float(b[1])+float(b[4]))*0.5,
      "edit_pivot_z":(float(b[2])+float(b[5]))*0.5,"edit_rx":d.get("edit_rx",0.0),
      "edit_ry":d.get("edit_ry",0.0),"edit_rz":d.get("edit_rz",0.0)}
}

fn _scene_world_gizmo_drag_bounds() list {
   "Captures a point AABB at the root pivot for drag ray/plane math, independently of selection bounds."
   def p=root_gizmo_pivot(_handle_target())
   if p.len!=3 { return [] }
   [p[0],p[1],p[2],p[0],p[1],p[2]]
}

fn _gizmo_column(list m,int axis) list {
   [rmat.mat4_get(m,0,axis),rmat.mat4_get(m,1,axis),rmat.mat4_get(m,2,axis)]
}

fn _gizmo_root_axes(any scene,int mode) list {
   if mode==0 { return [[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0]] }
   def rz=rmat.mat4_rotate_z(scene_engine.scene_mesh_num(scene,"edit_rz",0.0))
   def rzy=rmat.mat4_mul(rz,rmat.mat4_rotate_y(scene_engine.scene_mesh_num(scene,"edit_ry",0.0)))
   ;; Varying Euler X rotates about Rz*Ry*X; Euler Y about Rz*Y;
   ;; Euler Z about world Z. Scaling uses all three rotated local axes.
   if mode==1 { return [_gizmo_column(rzy,0),_gizmo_column(rz,1),[0.0,0.0,1.0]] }
   def r=rmat.mat4_mul(rzy,rmat.mat4_rotate_x(scene_engine.scene_mesh_num(scene,"edit_rx",0.0)))
   [_gizmo_column(r,0),_gizmo_column(r,1),_gizmo_column(r,2)]
}

fn _gizmo_cross(list a,list b) list {
   def ax=float(a[0]),ay=float(a[1]),az=float(a[2])
   def bx=float(b[0]),by=float(b[1]),bz=float(b[2])
   [ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx]
}

fn _gizmo_ring_basis(list axis) list {
   def reference=abs(float(axis[1]))<0.85 ? [0.0,1.0,0.0] : [1.0,0.0,0.0]
   def u0=_gizmo_cross(axis,reference)
   def u=_gizmo_norm3(float(u0[0]),float(u0[1]),float(u0[2]),[1.0,0.0,0.0])
   [u,_gizmo_cross(axis,u)]
}

fn _gizmo_offset(list p,list dir,f64 n) list {
   [float(p[0])+float(dir[0])*n,float(p[1])+float(dir[1])*n,float(p[2])+float(dir[2])*n]
}

fn _gizmo_screen_length(list pivot,list vp,f64 w,f64 h) f64 {
   ;; Derivative of clip/w at the actual pivot. Unlike a scene-span based
   ;; size, this works for huge imported scenes and tiny close-up props.
   def p=rmat.mat4_mul_vec4(vp,[pivot[0],pivot[1],pivot[2],1.0])
   def cx=float(p[0]),cy=float(p[1]),cw=float(p[3])
   if cw<=0.000001 || is_nan(cw) || is_inf(cw) { return 0.0 }
   mut f64 max_ppu=0.0,max_dw=0.0
   for axis in range(3) {
      def dw=rmat.mat4_get(vp,3,axis)
      def dx=(rmat.mat4_get(vp,0,axis)-cx/cw*dw)/cw*w*0.5
      def dy=(rmat.mat4_get(vp,1,axis)-cy/cw*dw)/cw*h*0.5
      max_ppu=max(max_ppu,sqrt(dx*dx+dy*dy))
      max_dw=max(max_dw,abs(dw))
   }
   if max_ppu<=0.0 || is_nan(max_ppu) || is_inf(max_ppu) { return 0.0 }
   def target=viewer_gizmo.compact_view(w,h) ? 58.0 : 80.0
   def length=target/max_ppu
   ;; Keep the whole handle in front of the camera even at wide FOV.
   max_dw>0.000001 ? min(length,cw*0.35/(max_dw*sqrt(3.0))) : length
}

fn root_gizmo_geometry(any scene,int mode,list vp,f64 w,f64 h) dict {
   "Returns root handle geometry; paths are [axis, sign, world-space points] for both rendering and picking."
   def pivot=root_gizmo_pivot(scene)
   if pivot.len!=3 || vp.len<18 || w<=0.0 || h<=0.0 { return {} }
   if !is_list(viewer_gizmo.project_point(vp,w,h,pivot[0],pivot[1],pivot[2])) { return {} }
   def length=_gizmo_screen_length(pivot,vp,w,h)
   if length<=0.0 { return {} }
   def axes=_gizmo_root_axes(scene,mode)
   def f64 px=float(pivot[0]),py=float(pivot[1]),pz=float(pivot[2])
   mut list paths=[]
   for i in range(3) {
      def dir=axes[i]
      if mode==1 {
         def basis=_gizmo_ring_basis(dir)
         def u=basis[0],v=basis[1]
         def f64 ux=float(u[0]),uy=float(u[1]),uz=float(u[2])
         def f64 vx=float(v[0]),vy=float(v[1]),vz=float(v[2])
         def steps=viewer_gizmo.compact_view(w,h) ? 24 : 36
         def f64 step_a=2.0*PI/float(steps)
         mut list ring=[]
         for j in range(steps+1) {
            def f64 a=float(j)*step_a
            def f64 c=length*cos(a),s=length*sin(a)
            ring=__append(ring, [px+ux*c+vx*s,py+uy*c+vy*s,pz+uz*c+vz*s])
         }
         paths=__append(paths, [i+1,1.0,ring])
      } else {
         paths=__append(paths, [i+1,1.0,[pivot,_gizmo_offset(pivot,dir,length)]])
         if mode==2 { paths=__append(paths, [i+1,-1.0,[pivot,_gizmo_offset(pivot,dir,-length*0.55)]]) }
      }
   }
   {"pivot":pivot,"axis_length":length,"axes":axes,"paths":paths}
}

fn _gizmo_pick_geometry(dict geo,int mode,list vp,f64 w,f64 h,f64 x,f64 y) dict {
   def miss={"hit":false,"axis":0,"mode":mode}
   if !geo.contains("pivot") { return miss }
   def pivot=geo["pivot"]
   def center=viewer_gizmo.project_point(vp,w,h,pivot[0],pivot[1],pivot[2])
   if !is_list(center) { return miss }
   def cx=x-float(center[0]),cy=y-float(center[1])
   ;; The center handle is free movement/rotation/scale, and must win over
   ;; every axis crossing the same pixels.
   if cx*cx+cy*cy<=49.0 {
      return {"hit":true,"axis":0,"mode":mode,"screen_axis_x":0.0,"screen_axis_y":0.0,"screen_world_per_pixel":0.0,"dist2":cx*cx+cy*cy}
   }
   def threshold=clamp(min(w,h)*0.014,8.0,12.0)
   mut f64 best_d2=threshold*threshold
   mut dict best=miss
   for path in geo["paths"] {
      def points=path[2]
      for i in range(1,points.len) {
         def a=points[i-1],b=points[i]
         def pa=viewer_gizmo.project_point(vp,w,h,a[0],a[1],a[2])
         def pb=viewer_gizmo.project_point(vp,w,h,b[0],b[1],b[2])
         if !is_list(pa) || !is_list(pb) { continue }
         def dx=float(pb[0])-float(pa[0]),dy=float(pb[1])-float(pa[1])
         def pixels=sqrt(dx*dx+dy*dy)
         if pixels<0.001 { continue }
         def d2=viewer_gizmo._screen_dist2(x,y,float(pa[0]),float(pa[1]),float(pb[0]),float(pb[1]))
         if d2>=best_d2 { continue }
         def wx=float(b[0])-float(a[0]),wy=float(b[1])-float(a[1]),wz=float(b[2])-float(a[2])
         best_d2=d2
         best={"hit":true,"axis":int(path[0]),"mode":mode,"screen_axis_x":dx/pixels,"screen_axis_y":dy/pixels,
            "screen_world_per_pixel":sqrt(wx*wx+wy*wy+wz*wz)/pixels,"dist2":d2}
      }
   }
   best
}

fn root_gizmo_pick(any scene,int mode,list vp,f64 w,f64 h,f64 x,f64 y) dict {
   "Picks the same root handle paths that are drawn, returning mode, axis and the signed screen tangent."
   _gizmo_pick_geometry(root_gizmo_geometry(scene,mode,vp,w,h),mode,vp,w,h,x,y)
}

fn _gizmo_editor_preferences() bool {
   _gui_show_editor && _selection_overlay_dump_mode == 0 && !_gui_probe_mode_enabled() && !_batch_dump_enabled() && !_proof_dump_active()
}

fn _gizmo_has_selection(bool editor_preferences) bool {
   !(_gui_show_editor && sections.front("camera_view")) && (_scene_selected || (editor_preferences && _part_index()>=0)) &&
   (editor_preferences || _scene_selection_rect) && is_dict(active_scene) && show_scene
}

fn _gizmo_draw_bounds(list b) bool {
   def x0, y0 = float(b.get(0, 0.0)), float(b.get(1, 0.0))
   def z0 = float(b.get(2, 0.0))
   def x1, y1 = float(b.get(3, 0.0)), float(b.get(4, 0.0))
   def z1 = float(b.get(5, 0.0))
   def span=max(max(x1-x0,y1-y0),max(z1-z0,0.001))
   def pad=max(0.001,span*0.004)
   def box_col = gui.theme_color_alpha("accent",0.86)
   def px = viewer_gizmo.metrics_pixels(_gizmo_mode, _win_w, _win_h)
   viewer_gizmo.draw_box_corners(x0-pad,y0-pad,z0-pad,x1+pad,y1+pad,z1+pad,box_col,float(px[1]),span*0.12,true)
}

fn _gizmo_draw_marker(list p,f64 pixels,list col) bool {
   def wpp=gfx.pixel_world_size(float(p[0]),float(p[1]),float(p[2]))
   if wpp<=0.0 { return false }
   gfx.draw_cube(p,wpp*pixels,col)
}

fn _gizmo_draw_handles(dict geo) bool {
   if !geo.contains("pivot") { return false }
   def pivot=geo["pivot"]
   def length=float(geo["axis_length"])
   def compact=viewer_gizmo.compact_view(_win_w,_win_h)
   def stroke=compact ? 2.0 : 2.5
   for path in geo["paths"] {
      def axis=int(path[0])
      def locked=_scene_drag_active && _gizmo_axis==axis
      def thickness=locked ? stroke+1.6 : stroke
      def col=locked ? gui.theme_color_alpha("accent",1.0) : gui.theme_axis(axis-1,_gizmo_axis<=0 || _gizmo_axis==axis ? 0.98 : 0.36)
      def points=path[2]
      for i in range(1,points.len) {
         if _gizmo_mode!=1 || locked { gfx.draw_line_px(points[i-1],points[i],[0.02,0.02,0.03,0.72],thickness+2.0) }
         gfx.draw_line_px(points[i-1],points[i],col,thickness)
      }
      def tip=points[points.len-1]
      if _gizmo_mode==0 {
         def dir=geo["axes"][axis-1]
         def basis=_gizmo_ring_basis(dir)
         def base=_gizmo_offset(tip,dir,-length*0.15)
         for wing in basis {
            gfx.draw_line_px(tip,_gizmo_offset(base,wing,length*0.06),col,thickness)
            gfx.draw_line_px(tip,_gizmo_offset(base,wing,-length*0.06),col,thickness)
         }
      } elif _gizmo_mode==2 {
         _gizmo_draw_marker(tip,9.0,col)
      }
   }
   _gizmo_draw_marker(pivot,10.0,gui.theme_color_alpha("text",0.90))
   true
}

fn _scene_world_gizmo_pick(any x, any y) dict {
   def preferences = _gizmo_editor_preferences()
   if !_gizmo_has_selection(preferences) || (preferences && !(_viewport_helpers && _viewport_transform)) {
      return {"hit": false, "axis": 0, "mode": _gizmo_mode}
   }
   def b = _scene_selection_bounds()
   if !is_list(b) || b.len < 6 { return {"hit": false, "axis": 0, "mode": _gizmo_mode} }
   root_gizmo_pick(_handle_target(),_gizmo_mode,M_VP,_win_w,_win_h,float(x),float(y))
}

fn _scene_world_gizmo_axis_tangent(any axis) dict {
   if !_gizmo_has_selection(_gizmo_editor_preferences()) {
      return {"ok": false, "axis": int(axis), "screen_axis_x": 0.0, "screen_axis_y": 0.0}
   }
   def geo=root_gizmo_geometry(_handle_target(),_gizmo_mode,M_VP,_win_w,_win_h)
   for path in geo.get("paths",[]) {
      if int(path[0])!=int(axis) { continue }
      def points=path[2]
      def a=points[0],b=points[1]
      def pa=viewer_gizmo.project_point(M_VP,_win_w,_win_h,a[0],a[1],a[2])
      def pb=viewer_gizmo.project_point(M_VP,_win_w,_win_h,b[0],b[1],b[2])
      if is_list(pa) && is_list(pb) {
         def dx=float(pb[0])-float(pa[0]),dy=float(pb[1])-float(pa[1])
         def n=sqrt(dx*dx+dy*dy)
         if n>0.001 { return {"ok":true,"axis":int(axis),"screen_axis_x":dx/n,"screen_axis_y":dy/n} }
      }
   }
   {"ok":false,"axis":int(axis),"screen_axis_x":0.0,"screen_axis_y":0.0}
}

fn _gizmo_axis_vec(int axis) list {
   if axis == 1 { return [1.0, 0.0, 0.0] }
   if axis == 2 { return [0.0, 1.0, 0.0] }
   if axis == 3 { return [0.0, 0.0, 1.0] }
   [0.0, 0.0, 0.0]
}

fn _gizmo_bounds_center(any bounds) list {
   if !is_list(bounds) || bounds.len < 6 { return [0.0, 0.0, 0.0] }
   [
      (float(bounds.get(0, 0.0)) + float(bounds.get(3, 0.0))) * 0.5,
      (float(bounds.get(1, 0.0)) + float(bounds.get(4, 0.0))) * 0.5,
      (float(bounds.get(2, 0.0)) + float(bounds.get(5, 0.0))) * 0.5
   ]
}

fn _gizmo_unproject(list inv_vp, f64 ndc_x, f64 ndc_y, f64 ndc_z) any {
   def v = rmat.mat4_mul_vec4(inv_vp, [ndc_x, ndc_y, ndc_z, 1.0])
   def w = float(v.get(3, 0.0))
   if abs(w) <= 0.000001 { return 0 }
   [float(v.get(0, 0.0)) / w, float(v.get(1, 0.0)) / w, float(v.get(2, 0.0)) / w]
}

fn _gizmo_ray_from_screen(any x, any y) dict {
   def ww = max(float(_win_w), 1.0)
   def wh = max(float(_win_h), 1.0)
   def ndc_x = (float(x) / ww) * 2.0 - 1.0
   def ndc_y = 1.0 - (float(y) / wh) * 2.0
   def inv = rmat.mat4_inverse(M_VP)
   def near_p = _gizmo_unproject(inv, ndc_x, ndc_y, 0.0)
   def far_p = _gizmo_unproject(inv, ndc_x, ndc_y, 1.0)
   if !is_list(near_p) || !is_list(far_p) {
      return {"ok": false, "ox": 0.0, "oy": 0.0, "oz": 0.0, "dx": 0.0, "dy": 0.0, "dz": -1.0}
   }
   def ox, oy = float(near_p.get(0, 0.0)), float(near_p.get(1, 0.0))
   def oz = float(near_p.get(2, 0.0))
   mut dx, dy = float(far_p.get(0, 0.0)) - ox, float(far_p.get(1, 0.0)) - oy
   mut dz = float(far_p.get(2, 0.0)) - oz
   def len = sqrt(dx * dx + dy * dy + dz * dz)
   if len <= 0.000001 { return {"ok": false, "ox": ox, "oy": oy, "oz": oz, "dx": 0.0, "dy": 0.0, "dz": -1.0} }
   dx = dx / len
   dy = dy / len
   dz = dz / len
   {"ok": true, "ox": ox, "oy": oy, "oz": oz, "dx": dx, "dy": dy, "dz": dz}
}

fn _gizmo_norm3(f64 x, f64 y, f64 z, any fallback) list {
   def len = sqrt(x * x + y * y + z * z)
   if len <= 0.000001 { return fallback }
   [x / len, y / len, z / len]
}

fn _gizmo_ray_plane_hit(any ray, list point, list normal) dict {
   def ox, oy = float(ray.get("ox", 0.0)), float(ray.get("oy", 0.0))
   def oz = float(ray.get("oz", 0.0))
   def dx, dy = float(ray.get("dx", 0.0)), float(ray.get("dy", 0.0))
   def dz = float(ray.get("dz", -1.0))
   def px, py = float(point.get(0, 0.0)), float(point.get(1, 0.0))
   def pz = float(point.get(2, 0.0))
   def nx, ny = float(normal.get(0, 0.0)), float(normal.get(1, 0.0))
   def nz = float(normal.get(2, 1.0))
   def den = dx * nx + dy * ny + dz * nz
   if abs(den) <= 0.00001 {
      return {"ok": false, "wx": px, "wy": py, "wz": pz, "t": 0.0}
   }
   def t = ((px - ox) * nx + (py - oy) * ny + (pz - oz) * nz) / den
   if t < 0.0 {
      return {"ok": false, "wx": px, "wy": py, "wz": pz, "t": t}
   }
   {"ok": true, "wx": ox + dx * t, "wy": oy + dy * t, "wz": oz + dz * t, "t": t}
}

fn _gizmo_axis_drag_normal(int axis, list center) list {
   def avec = _gizmo_axis_vec(axis)
   def ax, ay = float(avec.get(0, 0.0)), float(avec.get(1, 0.0))
   def az = float(avec.get(2, 0.0))
   if axis < 1 || axis > 3 {
      return _gizmo_norm3(
         float(center.get(0, 0.0)) - _cam_px,
         float(center.get(1, 0.0)) - _cam_py,
         float(center.get(2, 0.0)) - _cam_pz,
         [0.0, 0.0, 1.0]
      )
   }
   def vx = float(center.get(0, 0.0)) - _cam_px
   def vy = float(center.get(1, 0.0)) - _cam_py
   def vz = float(center.get(2, 0.0)) - _cam_pz
   def along = vx * ax + vy * ay + vz * az
   mut nx, ny = vx - ax * along, vy - ay * along
   mut nz = vz - az * along
   def nlen = sqrt(nx * nx + ny * ny + nz * nz)
   if nlen > 0.000001 { return [nx / nlen, ny / nlen, nz / nlen] }
   ;; Looking almost exactly down the axis: choose a deterministic plane that
   ;; still contains the axis instead of letting closest-point math explode.
   if axis == 1 { return [0.0, 1.0, 0.0] }
   if axis == 2 { return [1.0, 0.0, 0.0] }
   [0.0, 1.0, 0.0]
}

fn _gizmo_axis_closest_coord(any bounds, int axis, any ray) dict {
   if axis < 1 || axis > 3 { return {"ok": false, "axis": axis, "coord": 0.0} }
   def center = _gizmo_bounds_center(bounds)
   def avec = _gizmo_axis_vec(axis)
   def px, py = float(center.get(0, 0.0)), float(center.get(1, 0.0))
   def pz = float(center.get(2, 0.0))
   def ax, ay = float(avec.get(0, 0.0)), float(avec.get(1, 0.0))
   def az = float(avec.get(2, 0.0))
   def ox, oy = float(ray.get("ox", 0.0)), float(ray.get("oy", 0.0))
   def oz = float(ray.get("oz", 0.0))
   def dx, dy = float(ray.get("dx", 0.0)), float(ray.get("dy", 0.0))
   def dz = float(ray.get("dz", -1.0))
   def wx, wy = px - ox, py - oy
   def wz = pz - oz
   def b = ax * dx + ay * dy + az * dz
   def d = ax * wx + ay * wy + az * wz
   def e = dx * wx + dy * wy + dz * wz
   def den = 1.0 - b * b
   if abs(den) <= 0.00001 { return {"ok": false, "axis": axis, "coord": 0.0} }
   def u = (b * e - d) / den
   {"ok": true, "axis": axis, "coord": u}
}

fn _gizmo_drag_point(any bounds, int axis, any x, any y, any plane_normal=0) dict {
   def ray = _gizmo_ray_from_screen(x, y)
   if !bool(ray.get("ok", false)) {
      return {"ok": false, "axis": axis, "coord": 0.0, "wx": 0.0, "wy": 0.0, "wz": 0.0}
   }
   def center = _gizmo_bounds_center(bounds)
   mut normal = is_list(plane_normal) && plane_normal.len >= 3 ? plane_normal : _gizmo_axis_drag_normal(axis, center)
   normal = _gizmo_norm3(float(normal.get(0, 0.0)), float(normal.get(1, 0.0)), float(normal.get(2, 0.0)), _gizmo_axis_drag_normal(axis, center))
   def hit = _gizmo_ray_plane_hit(ray, center, normal)
   if !bool(hit.get("ok", false)) && axis > 0 {
      def coord = _gizmo_axis_closest_coord(bounds, axis, ray)
      if bool(coord.get("ok", false)) {
         def avec = _gizmo_axis_vec(axis)
         def c = float(coord.get("coord", 0.0))
         return {
            "ok": true, "axis": axis, "coord": c,
            "wx": float(center.get(0, 0.0)) + float(avec.get(0, 0.0)) * c,
            "wy": float(center.get(1, 0.0)) + float(avec.get(1, 0.0)) * c,
            "wz": float(center.get(2, 0.0)) + float(avec.get(2, 0.0)) * c,
            "nx": float(normal.get(0, 0.0)),
            "ny": float(normal.get(1, 0.0)),
            "nz": float(normal.get(2, 0.0))
         }
      }
   }
   if !bool(hit.get("ok", false)) {
      return {"ok": false, "axis": axis, "coord": 0.0, "wx": 0.0, "wy": 0.0, "wz": 0.0}
   }
   def wx, wy = float(hit.get("wx", 0.0)), float(hit.get("wy", 0.0))
   def wz = float(hit.get("wz", 0.0))
   mut coord = 0.0
   if axis > 0 {
      def avec = _gizmo_axis_vec(axis)
      coord = (wx - float(center.get(0, 0.0))) * float(avec.get(0, 0.0)) +
      (wy - float(center.get(1, 0.0))) * float(avec.get(1, 0.0)) +
      (wz - float(center.get(2, 0.0))) * float(avec.get(2, 0.0))
   }
   {
      "ok": true, "axis": axis, "coord": coord, "wx": wx, "wy": wy, "wz": wz,
      "nx": float(normal.get(0, 0.0)),
      "ny": float(normal.get(1, 0.0)),
      "nz": float(normal.get(2, 0.0))
   }
}

fn _scene_world_gizmo_axis_drag_coord(any axis, any x, any y, any bounds=[], any plane_normal=0) dict {
   ;; Visibility changes only what is drawn and picked. A keyboard-started
   ;; or already captured drag still needs the exact same ray coordinates.
   if !_gizmo_has_selection(_gizmo_editor_preferences()) {
      return {"ok": false, "axis": int(axis), "coord": 0.0, "wx": 0.0, "wy": 0.0, "wz": 0.0}
   }
   def b = (is_list(bounds) && bounds.len >= 6) ? bounds : _scene_world_gizmo_drag_bounds()
   if !is_list(b) || b.len < 6 { return {"ok": false, "axis": int(axis), "coord": 0.0, "wx": 0.0, "wy": 0.0, "wz": 0.0} }
   _gizmo_drag_point(b, int(axis), x, y, plane_normal)
}

def list _ZERO_RECT = [0.0, 0.0, 0.0, 0.0]

fn _gizmo_sync_overlay_rects() bool {
   _selection_overlay_panel_rect = _ZERO_RECT
   _selection_overlay_toolbar_rect = _ZERO_RECT
   _selection_overlay_move_rect = _ZERO_RECT
   _selection_overlay_rotate_rect = _ZERO_RECT
   _selection_overlay_scale_rect = _ZERO_RECT
   _selection_overlay_hover_mode = -1
   true
}

fn _draw_scene_world_gizmo(bool root_bounds=true) bool {
   def preferences = _gizmo_editor_preferences()
   def draw_bounds = root_bounds && (!preferences || (_viewport_helpers && _viewport_bounds))
   def draw_handles = !preferences || (_viewport_helpers && _viewport_transform)
   if !_gizmo_has_selection(preferences) || !(draw_bounds || draw_handles) {
      _gizmo_sync_overlay_rects()
      return false
   }
   def b = _scene_selection_bounds()
   if !is_list(b) || b.len < 6 {
      _gizmo_sync_overlay_rects()
      return false
   }
   _gizmo_sync_overlay_rects()
   ;; The gizmo is a tool, not scene geometry: clear depth so walls, floors and
   ;; the selected mesh itself never hide its handles. Postfx depth is a
   ;; separate pre-pass target, so this only affects later world draws.
   gfx.clear_depth()
   gfx.set_model_matrix(M_ID)
   gfx.set_unlit(true)
   if draw_bounds && _scene_selected { _gizmo_draw_bounds(b) }
   if draw_handles { _gizmo_draw_handles(root_gizmo_geometry(_handle_target(),_gizmo_mode,M_VP,_win_w,_win_h)) }
   gfx.set_unlit(false)
   true
}
