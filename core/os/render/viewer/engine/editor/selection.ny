;; CPU object picking. The caller supplies the same framebuffer projection
;; and scene-level model matrix used to draw scene.parts (including dock
;; projection). Each display part's own model is applied exactly once.
module core.os.render.viewer.engine.editor.selection(pick,pick_detail,selected_bounds,group_bounds,scene_bounds)
use core
use core.math (min,max,sqrt)
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.math.parse.3d.gltf.shared as gltf

fn _finite(f64 v) bool { !is_nan(v) && !is_inf(v) }

fn _matrix(any m) list {
   if !is_list(m) { return mat.mat4_identity() }
   if m.len==18 && int(m[0])==4 && int(m[1])==4 { return m }
   if m.len!=16 && !(m.len==18 && is_str(m.get(16,0))) { return [] }
   mut out=[4,4]
   for i in range(16) { out=out.append(float(m[i])) }
   out
}

fn _point(list inverse,f64 x,f64 y,f64 z) list {
   def p=mat.mat4_mul_vec4(inverse,[x,y,z,1.0])
   def w=float(p[3])
   if !_finite(w) || abs(w)<1e-15 { return [] }
   def px=float(p[0])/w, py=float(p[1])/w, pz=float(p[2])/w
   if !_finite(px) || !_finite(py) || !_finite(pz) { return [] }
   [px,py,pz]
}

fn _ray(list transform,f64 nx,f64 ny) list {
   if transform.len!=18 { return [] }
   def inverse=mat.mat4_inverse(transform)
   ;; Renderer clip depth is [0,1] in both perspective and orthographic.
   def a=_point(inverse,nx,ny,0.0)
   def b=_point(inverse,nx,ny,1.0)
   if a.len!=3 || b.len!=3 { return [] }
   def dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1]),dz=float(b[2])-float(a[2])
   def norm=sqrt(dx*dx+dy*dy+dz*dz)
   if !_finite(norm) || norm<=0.0 { return [] }
   ;; Keep the full near-to-far displacement: t is comparable between
   ;; different affine part models, even with nonuniform scale.
   [float(a[0]),float(a[1]),float(a[2]),dx,dy,dz,norm]
}

fn _bounds(any pair) bool {
   if !is_list(pair) || pair.len<2 { return false }
   def lo=pair[0],hi=pair[1]
   if !is_list(lo) || !is_list(hi) || lo.len<3 || hi.len<3 { return false }
   for i in range(3) {
      def a=float(lo[i]),b=float(hi[i])
      if !_finite(a) || !_finite(b) || a>b { return false }
   }
   true
}

fn _display_bounds(dict p) list {
   def raw=p.get("mesh",{})
   def mesh=is_dict(raw) ? raw : {}
   def b=[p.get("min",mesh.get("min",0)),p.get("max",mesh.get("max",0))]
   _bounds(b) ? b : []
}

fn _box(list ray,list bounds) f64 {
   if ray.len!=7 || !_bounds(bounds) { return -1.0 }
   def lo=bounds[0],hi=bounds[1]
   mut near=0.0
   mut far=1.0
   for i in range(3) {
      def origin=float(ray[i]),delta=float(ray[i+3])
      def mn=float(lo[i]),mx=float(hi[i])
      ;; Slight numerical padding, also for zero-thickness triangle boxes.
      def eps=1e-7*max(1.0,max(abs(mn),abs(mx)))
      if abs(delta)<=1e-15*float(ray[6]) {
         if origin<mn-eps || origin>mx+eps { return -1.0 }
      } else {
         def t0=(mn-eps-origin)/delta,t1=(mx+eps-origin)/delta
         near=max(near,min(t0,t1))
         far=min(far,max(t0,t1))
         if near>far { return -1.0 }
      }
   }
   near
}

fn _same_bounds(list a,list b) bool {
   if !_bounds(a) || !_bounds(b) { return false }
   for j in range(2) {
      for i in range(3) {
         def x=float(a[j][i]),y=float(b[j][i])
         if abs(x-y)>1e-6*max(1.0,max(abs(x),abs(y))) { return false }
      }
   }
   true
}

fn _geometry(dict p) bool {
   def vc=int(p.get("vcnt",0))
   def n=int(p.get("iptr",0) ? p.get("icnt",0) : vc)
   def mode=int(p.get("primitive_mode",4))
   ;; Renderer packs strips/fans as triangle streams; points/lines use
   ;; other topology and are supported only by approximate bounds.
   p.get("vptr",0) && vc>0 && vc<=50000000 && n>=3 && n%3==0 &&
   n<=150000000 && mode>=4 && mode<=6 &&
   !p.get("is_lines",false) && !p.get("is_points",false)
}

fn _source_table(dict scene,int only_node=-1) dict {
   mut dict table={}
   def sources=scene.get("collision_parts",[])
   def fallback=scene.get("physics_source",[])
   def parts=is_list(sources) && sources.len>0 ? sources : fallback
   if !is_list(parts) { return table }
   for p in parts {
      if !is_dict(p) || !_geometry(p) { continue }
      def node=int(p.get("node_idx",-1))
      if node<0 || (only_node>=0 && node!=only_node) { continue }
      def k=to_str(node)
      table[k]=table.get(k,[]).append(p)
   }
   table
}

fn _matched(dict table,dict display) dict {
   def node=int(display.get("node_idx",-1))
   if node<0 { return {} }
   def material=int(display.get("mat_idx",display.get("material_idx",-1)))
   def bounds=_display_bounds(display)
   mut found={}
   for p in table.get(to_str(node),[]) {
      if int(p.get("skin_idx",-1))>=0 || p.get("morphable",false) { continue }
      if material>=0 && int(p.get("mat_idx",p.get("material_idx",-1)))!=material { continue }
      ;; GPU proxy records retain the pre-fit authored world bounds. Do
      ;; not guess which primitive belongs to a merged or ambiguous record.
      if !_same_bounds(bounds,_display_bounds(p)) { continue }
      if found.len>0 && (found.get("vptr")!=p.get("vptr") ||
         found.get("iptr",0)!=p.get("iptr",0) || found.get("vcnt")!=p.get("vcnt") ||
         found.get("icnt",0)!=p.get("icnt",0)) { return {} }
      found=p
   }
   found
}

fn _local_bounds(dict display,dict geometry) list {
   ;; Refit/CPU deformation can replace min/max with freshly measured LOCAL
   ;; positions while leaving the original accessor bounds in the record.
   ;; A proxy loses this flag, so the matched CPU source supplies it.
   if display.contains("bounds_world") && !display.get("bounds_world",true) {
      return _display_bounds(display)
   }
   if !display.contains("bounds_world") && geometry.contains("bounds_world") &&
   !geometry.get("bounds_world",true) {
      return _display_bounds(geometry)
   }
   ;; A merged CPU batch can inherit the first source primitive's accessor
   ;; bounds; they no longer enclose the entire batch.
   if int(display.get("merged_parts",0))>1 || int(geometry.get("merged_parts",0))>1 { return [] }
   ;; Without a refit's explicit current local bounds, accessor bounds for
   ;; deformed geometry are not reliable. Keep the CPU triangle test, but
   ;; do not use the stale box to reject it or to draw the selection outline.
   if int(display.get("skin_idx",-1))>=0 || int(geometry.get("skin_idx",-1))>=0 ||
   display.get("morphable",false) || geometry.get("morphable",false) { return [] }
   def local=display.get("local_bounds",[])
   if _bounds(local) { return local }
   def source_local=geometry.get("local_bounds",[])
   _bounds(source_local) ? source_local : []
}

fn _index(ptr ip,bool wide,int i) int {
   if !ip { return i }
   wide ? int(load32(ip,i*4)) : int(load16(ip,i*2))
}

fn _triangle(list ray,ptr vp,int a,int b,int c) f64 {
   ;; Moller-Trumbore, two-sided. Selection tests geometry, not material
   ;; alpha or shader-side culling. All coordinates remain in local space.
   def stride=gltf._GLTF_VTX_STRIDE
   def ia=a*stride,ib=b*stride,ic=c*stride
   def ax=float(load32_f32(vp,ia)),ay=float(load32_f32(vp,ia+4)),az=float(load32_f32(vp,ia+8))
   def ex=float(load32_f32(vp,ib))-ax,ey=float(load32_f32(vp,ib+4))-ay,ez=float(load32_f32(vp,ib+8))-az
   def fx=float(load32_f32(vp,ic))-ax,fy=float(load32_f32(vp,ic+4))-ay,fz=float(load32_f32(vp,ic+8))-az
   def dx=float(ray[3]),dy=float(ray[4]),dz=float(ray[5])
   def px=dy*fz-dz*fy,py=dz*fx-dx*fz,pz=dx*fy-dy*fx
   def det=ex*px+ey*py+ez*pz
   def scale=sqrt((ex*ex+ey*ey+ez*ez)*(fx*fx+fy*fy+fz*fz))*float(ray[6])
   if !_finite(det) || !_finite(scale) || abs(det)<=scale*1e-12 { return -1.0 }
   def tx=float(ray[0])-ax,ty=float(ray[1])-ay,tz=float(ray[2])-az
   def u=(tx*px+ty*py+tz*pz)/det
   if u< -1e-9 || u>1.0+1e-9 { return -1.0 }
   def qx=ty*ez-tz*ey,qy=tz*ex-tx*ez,qz=tx*ey-ty*ex
   def v=(dx*qx+dy*qy+dz*qz)/det
   if v< -1e-9 || u+v>1.0+1e-9 { return -1.0 }
   def t=(fx*qx+fy*qy+fz*qz)/det
   _finite(t) && t>=0.0 && t<=1.0 ? t : -1.0
}

fn _triangles(dict geometry,list ray) f64 {
   def ptr vp=geometry.get("vptr")
   def ptr ip=geometry.get("iptr",0)
   def vc=int(geometry.get("vcnt",0))
   def n=ip ? int(geometry.get("icnt",0)) : vc
   def opts=geometry.get("opts",{})
   def wide=bool(geometry.get("index_type_u32",is_dict(opts) && opts.get("index_type_u32",false)))
   mut nearest=2.0
   mut i=0
   while i+2<n {
      def a=_index(ip,wide,i),b=_index(ip,wide,i+1),c=_index(ip,wide,i+2)
      if a>=0 && b>=0 && c>=0 && a<vc && b<vc && c<vc {
         def t=_triangle(ray,vp,a,b,c)
         if t>=0.0 && t<nearest { nearest=t }
      }
      i+=3
   }
   nearest<=1.0 ? nearest : -1.0
}

fn _authored_bounds_transform(dict scene,list parts_transform) list {
   ;; GPU proxies have world-space authored min/max, whereas their model
   ;; can already include the load-time fit. Apply fit to these bounds
   ;; only when the caller's scene matrix no longer carries it.
   mut baked=bool(scene.get("parts_model_baked",false))
   if !baked && scene.get("fit_applied",false) {
      def state=scene.get("gpu_draw_state",[])
      if is_list(state) && state.len>=7 && state.get(0,0) && int(state.get(1,0))>0 {
         baked=bool(state.get(state.len>=9 ? 5 : 4,false))
      } else {
         baked=bool(scene.get("gpu_model_baked",false))
      }
   }
   if baked {
      def s=float(scene.get("fit_scale",1.0))
      mut fit=mat.mat4_scale(s,s,s)
      fit[14]=float(scene.get("fit_tx",0.0))
      fit[15]=float(scene.get("fit_ty",0.0))
      fit[16]=float(scene.get("fit_tz",0.0))
      return mat.mat4_mul(parts_transform,fit)
   }
   parts_transform
}

fn pick_detail(dict scene,list parts_to_clip,f64 w,f64 h,f64 x,f64 y) dict {
   "Returns {part,method,depth}: triangle, bounds (approximate), or none. Inputs are framebuffer pixels and the actual display-part scene-to-clip matrix."
   def miss={"part":-1,"method":"none","depth":-1.0}
   if !_finite(w) || !_finite(h) || !_finite(x) || !_finite(y) ||
   w<=0.0 || h<=0.0 || x<0.0 || x>=w || y<0.0 || y>=h { return miss }
   def parts=scene.get("parts",[])
   if !is_list(parts) || parts.len==0 { return miss }
   def clip=_matrix(parts_to_clip)
   if clip.len!=18 { return miss }
   def nx=2.0*x/w-1.0,ny=1.0-2.0*y/h
   def bounds_ray=_ray(_authored_bounds_transform(scene,clip),nx,ny)
   def table=_source_table(scene)
   mut best=-1
   mut best_t=2.0
   mut approx=-1
   mut approx_t=2.0
   ;; Bound interactive work for giant meshes. A budget-exhausted candidate
   ;; is approximate, never claimed as a tested triangle hit or miss.
   mut budget=300000
   for i in range(parts.len) {
      def p=parts[i]
      if !is_dict(p) || !p.get("visible",true) || p.get("editor_hidden",false) { continue }
      def model=_matrix(p.get("model",0))
      if model.len!=18 { continue }
      def offset=p.get("editor_transform",0)
      def m=is_list(offset) ? mat.mat4_mul(clip,offset) : clip
      def ray=_ray(mat.mat4_mul(m,model),nx,ny)
      if ray.len!=7 { continue }
      def geometry=_geometry(p) ? p : _matched(table,p)
      def local=_local_bounds(p,geometry)
      def has_local=_bounds(local)
      mut box_t=-1.0
      if has_local {
         box_t=_box(ray,local)
         ;; A deforming mesh's original accessor bounds are not reliable.
         if box_t<0.0 && int(geometry.get("skin_idx",-1))<0 && !geometry.get("morphable",false) { continue }
      } else {
         box_t=_box(is_list(offset) ? _ray(_authored_bounds_transform(scene,m),nx,ny) : bounds_ray,_display_bounds(p))
      }
      if geometry.len>0 && _geometry(geometry) {
         def count=int(geometry.get("iptr",0) ? geometry.get("icnt",0) : geometry.get("vcnt",0))/3
         if count<=budget {
            budget-=int(count)
            def t=_triangles(geometry,ray)
            if t>=0.0 && t<best_t { best=i best_t=t }
            ;; Exact triangle miss never falls back to its bounding box.
            continue
         }
      }
      if box_t>=0.0 && box_t<approx_t { approx=i approx_t=box_t }
   }
   ;; Prefer actual surface hits to speculative box hits: a hollow or
   ;; oversized proxy should not steal a click on a known surface behind it.
   if best>=0 { return {"part":best,"method":"triangle","depth":best_t} }
   if approx>=0 { return {"part":approx,"method":"bounds","depth":approx_t} }
   miss
}

fn pick(dict scene,list parts_to_clip,f64 w,f64 h,f64 x,f64 y) int {
   "Returns the index into scene.parts, or -1 on miss."
   int(pick_detail(scene,parts_to_clip,w,h,x,y).get("part",-1))
}

fn _world_box(list bounds,list transform) list {
   if !_bounds(bounds) || transform.len!=18 { return [] }
   def lo=bounds[0],hi=bounds[1]
   mut f64 minx=0.0,miny=0.0,minz=0.0,maxx=0.0,maxy=0.0,maxz=0.0
   for corner in range(8) {
      def x=(corner&1)!=0 ? float(hi[0]) : float(lo[0])
      def y=(corner&2)!=0 ? float(hi[1]) : float(lo[1])
      def z=(corner&4)!=0 ? float(hi[2]) : float(lo[2])
      def p=_point(transform,x,y,z)
      if p.len!=3 { return [] }
      def px=float(p[0]),py=float(p[1]),pz=float(p[2])
      if corner==0 || px<minx { minx=px }
      if corner==0 || py<miny { miny=py }
      if corner==0 || pz<minz { minz=pz }
      if corner==0 || px>maxx { maxx=px }
      if corner==0 || py>maxy { maxy=py }
      if corner==0 || pz>maxz { maxz=pz }
   }
   [minx,miny,minz,maxx,maxy,maxz]
}

fn _part_world_box(dict p,dict table,list world,list authored) list {
   if !p.get("visible",true) || p.get("editor_hidden",false) { return [] }
   def model=_matrix(p.get("model",0))
   if model.len!=18 { return [] }
   def geometry=_geometry(p) ? p : _matched(table,p)
   def local=_local_bounds(p,geometry)
   def offset=p.get("editor_transform",0)
   def base=is_list(offset) ? mat.mat4_mul(world,offset) : world
   if _bounds(local) { return _world_box(local,mat.mat4_mul(base,model)) }
   ;; Render-only metadata may only have authored world min/max. It is
   ;; already node-transformed and must never receive model a second time.
   _world_box(_display_bounds(p),is_list(offset) ? mat.mat4_mul(authored,offset) : authored)
}

fn selected_bounds(dict scene,list scene_to_world,int idx) list {
   "Returns [minx,miny,minz,maxx,maxy,maxz] enclosing the selected display part in renderer world space, or []."
   def parts=scene.get("parts",[])
   if !is_list(parts) || idx<0 || idx>=parts.len { return [] }
   def p=parts[idx]
   if !is_dict(p) || !p.get("visible",true) || p.get("editor_hidden",false) { return [] }
   def world=_matrix(scene_to_world)
   if world.len!=18 { return [] }
   _part_world_box(p,_source_table(scene,int(p.get("node_idx",-1))),world,_authored_bounds_transform(scene,world))
}

fn _union(list a,list b) list {
   if b.len!=6 { return a }
   if a.len!=6 { return b }
   [min(float(a[0]),float(b[0])),min(float(a[1]),float(b[1])),min(float(a[2]),float(b[2])),
      max(float(a[3]),float(b[3])),max(float(a[4]),float(b[4])),max(float(a[5]),float(b[5]))]
}

fn group_bounds(dict scene,list scene_to_world,list ids) list {
   if ids.len==1 { return selected_bounds(scene,scene_to_world,int(ids[0])) }
   def world=_matrix(scene_to_world)
   if world.len!=18 || ids.len==0 { return [] }
   def parts=scene.get("parts",[])
   def authored=_authored_bounds_transform(scene,world)
   def table=_source_table(scene)
   mut out=[]
   for i in ids {
      if i<0 || i>=parts.len || !is_dict(parts[i]) || !parts[i].get("visible",true) || parts[i].get("editor_hidden",false) { continue }
      out=_union(out,_part_world_box(parts[i],table,world,authored))
   }
   out
}

fn scene_bounds(dict scene,list scene_to_world) list {
   "Unions visible render-part boxes in renderer world space using the actual scene draw model. Handles packed GPU scenes without display proxies."
   def world=_matrix(scene_to_world)
   if world.len!=18 { return [] }
   def authored=_authored_bounds_transform(scene,world)
   def table=_source_table(scene)
   mut out=[]
   def parts=scene.get("parts",[])
   if is_list(parts) && parts.len>0 {
      for p in parts {
         if is_dict(p) { out=_union(out,_part_world_box(p,table,world,authored)) }
      }
      return out
   }
   ;; Packed uploads may skip creating a display dictionary for every
   ;; draw. The same renderer record supplies its model and authored box.
   def gpu=scene.get("gpu_parts",[])
   if is_list(gpu) && gpu.len>0 {
      for rec in gpu {
         if !is_list(rec) || rec.len<40 || !rec.get(37,1) { continue }
         def proxy={"model":rec[10],"node_idx":rec[11],"mat_idx":rec.get(47,-1),
            "min":rec[38],"max":rec[39],"visible":true}
         out=_union(out,_part_world_box(proxy,table,world,authored))
      }
      return out
   }
   ;; Older scene types can have only the scene's authored aggregate box.
   _world_box([scene.get("min",0),scene.get("max",0)],authored)
}
