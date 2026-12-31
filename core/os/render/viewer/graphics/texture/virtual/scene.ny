;; Optional glTF base-color virtual texture adapter. Authored NVT1 sidecars
;; and RVT1 procedural recipes avoid decoding/uploading the full original
;; image. The ordinary texture remains the fallback for unsupported assets
;; and backends. Runtime recipes are loaded once, then baked on demand.
module core.os.render.viewer.graphics.texture.virtual.scene(begin_load, try_load, has_loading, finish_load, abort_load, collect, prepare, release)
use core
use core.mem
use core.math
use core.math.float (is_nan, is_inf)
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os (file_exists)
use core.os.render as gfx
use core.os.render.viewer.graphics.texture.virtual as vt

def max_textures = 4
def max_triangles = 4096
def tri_bytes = 64
def clip_stride = 48
def clip_capacity = 12
mut _loading = {}
mut _states = []
mut _enabled = false

fn abort_load() {
   if _states.len > 0 {
      for s in _states { _ = vt.close(s) }
      _states = []
   }
   if _loading.len > 0 { _loading = {} }
   _enabled = false
}

fn begin_load(bool eligible) {
   abort_load()
   _enabled = eligible && profile.env_truthy_cached("NY_UI_VIRTUAL_TEXTURES") &&
   gfx.get_active_backend() == int(gfx.BACKEND_VK)
}

fn try_load(str path, str usage, int filter, int wrap_s, int wrap_t) int {
   if !_enabled || usage != "base_color" || filter != 1 || wrap_s != 33071 || wrap_t != 33071 || path == "" { return -1 }
   if _loading.contains(path) { return int(_loading.get(path, -1)) }
   if _states.len >= max_textures || !file_exists(path) { return -1 }
   ;; An explicit RVT recipe is preferred; invalid recipes fall through to
   ;; the authored NVT path, then to the original glTF texture.
   mut s = file_exists(path+".rvt") ? vt.open_runtime(path+".rvt",4) : {}
   if s.len == 0 && file_exists(path+".nvt") { s = vt.open(path+".nvt",4) }
   if s.len == 0 { return -1 }
   if int(s.get("size")) < 2048 || int(s.get("format")) != 43 || !vt.attach(s, true, true) || !s.get("live") {
      _ = vt.close(s)
      return -1
   }
   def tail = int(s.get("tail"))
   _states = _states.append(s)
   _loading[path] = tail
   tail
}

fn has_loading() bool { _states.len > 0 }

fn finish_load() list {
   def owned = _states
   _states = []
   _loading = {}
   _enabled = false
   owned
}

fn _matrix(any m, ptr dst) {
   def base = is_list(m) && m.len == 18 && int(m.get(0,0)) == 4 && int(m.get(1,0)) == 4 ? 2 : 0
   for i in range(16) {
      store64_f64(dst, is_list(m) && m.len >= base + 16 ? float(m.get(base + i)) : (i % 5 == 0 ? 1.0 : 0.0), i * 8)
   }
}

fn _component(ptr m, int row, f64 x, f64 y, f64 z) f64 {
   float(load64_f64(m,row*8))*x + float(load64_f64(m,(row+4)*8))*y +
   float(load64_f64(m,(row+8)*8))*z + float(load64_f64(m,(row+12)*8))
}

fn _uv_scale(int value) f64 { value == 0 ? 1.0 : float(value)*64.0/2047.0-32.0 }

fn _vertex(ptr dst, ptr v, ptr m, int xf0, int xf1) bool {
   def f64 x = float(load32_f32(v,0))
   def f64 y = float(load32_f32(v,4))
   def f64 z = float(load32_f32(v,8))
   def uv_off = (xf1 & 0xc0000000) != 0 ? 52 : 12
   mut f64 u = float(load32_f32(v,uv_off))
   mut f64 w = float(load32_f32(v,uv_off+4))
   if xf0 != 0 || (xf1 & 0x3fffffff) != 0 {
      def f64 sx = u * _uv_scale(xf1 & 2047)
      def f64 sy = w * _uv_scale((xf1 >> 11) & 2047)
      def rb = (xf1 >> 22) & 255
      def f64 r = rb == 128 ? 0.0 : float(rb)*6.283185307179586/255.0-3.141592653589793
      u = cos(r)*sx + sin(r)*sy + float(xf0 & 65535)*16.0/65535.0-8.0
      w = -sin(r)*sx + cos(r)*sy + float((xf0 >> 16) & 65535)*16.0/65535.0-8.0
   }
   if is_nan(u) || is_inf(u) || is_nan(w) || is_inf(w) { return false }
   for row in range(3) {
      def f64 q = _component(m,row,x,y,z)
      if is_nan(q) || is_inf(q) { return false }
      store32_f32(dst,q,row*4)
   }
   store32_f32(dst,u,12) store32_f32(dst,w,16)
   true
}

fn _state_index(list states, int tail) int {
   for i in range(states.len) { if int(states[i].get("tail")) == tail { return i } }
   -1
}

fn _tri_count(dict part) int {
   if !part.get("vptr") || !part.get("visible",true) || int(part.get("primitive_mode",4)) != 4 { return 0 }
   int(part.get("iptr") ? part.get("icnt",0) : part.get("vcnt",0)) / 3
}

fn collect(list states, list parts) dict {
   "Copy a bounded sample of actual material triangles before GPU upload discards source geometry."
   if states.len == 0 { return {} }
   mut total = 0
   for p in parts {
      if is_dict(p) && _state_index(states,int(p.get("tex_id",-1))) >= 0 { total += _tri_count(p) }
   }
   def stride = max(1,(total + max_triangles - 1)/max_triangles)
   def ptr slab = zalloc(max_triangles*tri_bytes + 2*clip_capacity*clip_stride + 3*128)
   if !slab { return {"states":states} }
   def ptr model = slab + max_triangles*tri_bytes + 2*clip_capacity*clip_stride
   mut count = 0
   mut seen = 0
   for part in parts {
      if !is_dict(part) { continue }
      def index = _state_index(states,int(part.get("tex_id",-1)))
      if index < 0 { continue }
      def n = _tri_count(part)
      if n <= 0 { continue }
      def ptr vp = part.get("vptr")
      def ptr ip = part.get("iptr",0)
      def opts = part.get("opts",{})
      def wide = part.get("index_type_u32",opts.get("index_type_u32",false))
      def vc = int(part.get("vcnt",0))
      def xf0 = int(part.get("base_uv_xf0",0))
      def xf1 = int(part.get("base_uv_xf1",0))
      _matrix(part.get("model",0),model)
      mut int tri = int((stride - seen % stride) % stride)
      while tri < n && count < max_triangles {
         def ptr dst = slab + count*tri_bytes
         mut bool valid = true
         for j in range(3) {
            def at = tri*3+j
            def vi = ip ? (wide ? load32(ip,at*4) : load16(ip,at*2)) : at
            if vi < 0 || vi >= vc || !_vertex(dst+j*20,vp+vi*64,model,xf0,xf1) { valid = false break }
         }
         if valid { store32(dst,index,60) count += 1 }
         tri += stride
      }
      seen += n
   }
   {"states":states,"slab":slab,"triangles":count,"source_triangles":total,"view_valid":false}
}

fn _distance(ptr v, int plane) f64 {
   def f64 w = float(load64_f64(v,24))
   def f64 x = float(load64_f64(v,0))
   def f64 y = float(load64_f64(v,8))
   def f64 z = float(load64_f64(v,16))
   if plane == 0 { return w+x }
   if plane == 1 { return w-x }
   if plane == 2 { return w+y }
   if plane == 3 { return w-y }
   if plane == 4 { return z }
   w-z
}

fn _clip(ptr out, ptr src, int n, int plane) int {
   mut count = 0
   mut ptr a = src+(n-1)*clip_stride
   mut f64 da = _distance(a,plane)
   for i in range(n) {
      def ptr b = src+i*clip_stride
      def f64 db = _distance(b,plane)
      if (da >= 0.0) != (db >= 0.0) {
         if count >= clip_capacity { return 0 }
         def f64 t = da/(da-db)
         def ptr dst = out+count*clip_stride
         for c in range(6) {
            def f64 v = float(load64_f64(a,c*8))
            store64_f64(dst,v+(float(load64_f64(b,c*8))-v)*t,c*8)
         }
         count += 1
      }
      if db >= 0.0 {
         if count >= clip_capacity { return 0 }
         memcpy(out+count*clip_stride,b,clip_stride)
         count += 1
      }
      a = b da = db
   }
   count
}

mut list _projected_demand_out = 0

fn _projected_demand(ptr poly, int n, f64 width, f64 height, f64 size) list {
   ;; Perspective-correct UV gradient at the centroid of each clipped
   ;; triangle fan. Unlike axis-aligned UV/screen bounds, rotated UVs and
   ;; foreshortened surfaces measure the actual texel/pixel footprint.
   mut f64 area = 0.0
   mut f64 footprint = 0.0
   def f64 q0 = 1.0/float(load64_f64(poly,24))
   def f64 x0 = float(load64_f64(poly,0))*q0*width*0.5
   def f64 y0 = float(load64_f64(poly,8))*q0*height*0.5
   def f64 u0 = float(load64_f64(poly,32))*q0
   def f64 v0 = float(load64_f64(poly,40))*q0
   for i in range(1,n-1) {
      def ptr b = poly+i*clip_stride
      def ptr c = b+clip_stride
      def f64 q1 = 1.0/float(load64_f64(b,24))
      def f64 q2 = 1.0/float(load64_f64(c,24))
      def f64 x1 = float(load64_f64(b,0))*q1*width*0.5-x0
      def f64 y1 = float(load64_f64(b,8))*q1*height*0.5-y0
      def f64 x2 = float(load64_f64(c,0))*q2*width*0.5-x0
      def f64 y2 = float(load64_f64(c,8))*q2*height*0.5-y0
      def f64 det = x1*y2-x2*y1
      if abs(det)<0.000001 { continue }
      def f64 u1 = float(load64_f64(b,32))*q1
      def f64 v1 = float(load64_f64(b,40))*q1
      def f64 u2 = float(load64_f64(c,32))*q2
      def f64 v2 = float(load64_f64(c,40))*q2
      def f64 q = (q0+q1+q2)/3.0
      def f64 u = (u0+u1+u2)/(3.0*q)
      def f64 v = (v0+v1+v2)/(3.0*q)
      def f64 dxq = ((q1-q0)*y2-(q2-q0)*y1)/det
      def f64 dyq = (x1*(q2-q0)-x2*(q1-q0))/det
      def f64 dxu = (((u1-u0)*y2-(u2-u0)*y1)/det-u*dxq)/q
      def f64 dyu = ((x1*(u2-u0)-x2*(u1-u0))/det-u*dyq)/q
      def f64 dxv = (((v1-v0)*y2-(v2-v0)*y1)/det-v*dxq)/q
      def f64 dyv = ((x1*(v2-v0)-x2*(v1-v0))/det-v*dyq)/q
      def f64 f = size*sqrt(max(dxu*dxu+dxv*dxv,dyu*dyu+dyv*dyv))
      if is_nan(f) || is_inf(f) { continue }
      footprint = max(footprint,f)
      area += abs(det)*0.5
   }
   if !is_list(_projected_demand_out) { _projected_demand_out = [0.0, 0.0] }
   _projected_demand_out[0] = max(1.0,footprint)
   _projected_demand_out[1] = area
   _projected_demand_out
}

fn _request_triangle(dict s, ptr tri, ptr matrix, ptr scratch, f64 width, f64 height) {
   mut ptr a = scratch
   mut ptr b = scratch+clip_capacity*clip_stride
   for i in range(3) {
      def ptr v = tri+i*20
      def ptr out = a+i*clip_stride
      def f64 x = float(load32_f32(v,0))
      def f64 y = float(load32_f32(v,4))
      def f64 z = float(load32_f32(v,8))
      for row in range(4) { store64_f64(out,_component(matrix,row,x,y,z),row*8) }
      store64_f64(out,float(load32_f32(v,12)),32)
      store64_f64(out,float(load32_f32(v,16)),40)
   }
   mut n = 3
   for plane in range(6) {
      n = _clip(b,a,n,plane)
      if n < 3 { return }
      def ptr tmp = a
      a = b b = tmp
   }
   mut f64 xmin = 1e30, ymin = 1e30, umax = -1e30, vmax = -1e30
   mut f64 xmax = -1e30, ymax = -1e30, umin = 1e30, vmin = 1e30
   for i in range(n) {
      def ptr p = a+i*clip_stride
      def f64 w = float(load64_f64(p,24))
      if w <= 0.000001 { return }
      def f64 x = float(load64_f64(p,0))/w
      def f64 y = float(load64_f64(p,8))/w
      def f64 u = float(load64_f64(p,32))
      def f64 v = float(load64_f64(p,40))
      xmin = min(xmin,x) xmax = max(xmax,x)
      ymin = min(ymin,y) ymax = max(ymax,y)
      umin = min(umin,u) umax = max(umax,u)
      vmin = min(vmin,v) vmax = max(vmax,v)
   }
   def f64 sw = (xmax-xmin)*width*0.5
   def f64 sh = (ymax-ymin)*height*0.5
   if sw < 1.0 || sh < 1.0 { return }
   ;; Clamp-to-edge source. A constant UV still requests its containing texel.
   def f64 eps = 0.5/float(s.get("size"))
   umin = clamp(umin,0.0,1.0-eps) umax = clamp(umax,umin+eps,1.0)
   vmin = clamp(vmin,0.0,1.0-eps) vmax = clamp(vmax,vmin+eps,1.0)
   def demand = _projected_demand(a,n,width,height,float(s.get("size")))
   _ = vt.demand_region(s,umin,vmin,umax,vmax,float(demand[0]),float(demand[1]))
}

fn prepare(dict plan, list source_to_clip, f64 width, f64 height, int budget=4) bool {
   "Before begin_frame: rebuild a capped visible request set only on view change, then stream a total of at most four pages per scene frame."
   def ptr slab = plan.get("slab",0)
   if !slab || width <= 0.0 || height <= 0.0 { return false }
   def states = plan.get("states",[])
   def ptr scratch = slab+max_triangles*tri_bytes
   def ptr matrix = scratch+2*clip_capacity*clip_stride
   def ptr prev = matrix+128
   _matrix(source_to_clip,matrix)
   if !plan.get("view_valid") || memcmp(matrix,prev,128) != 0 || float(plan.get("width",0.0)) != width || float(plan.get("height",0.0)) != height {
      memcpy(prev,matrix,128)
      plan["width"] = width plan["height"] = height plan["view_valid"] = true
      for s in states { vt.begin_requests(s) }
      for i in range(int(plan.get("triangles",0))) {
         def ptr tri = slab+i*tri_bytes
         def s = states[load32(tri,60)]
         if s.get("live") { _request_triangle(s,tri,matrix,scratch,width,height) }
      }
      for s in states { if s.get("live") { _ = vt.commit_demands(s) } }
   }
   mut remaining = int(clamp(budget,0,4))
   mut bool changed = false
   mut active = 0
   for s in states { if s.get("live") && int(s.get("queued"))>0 { active += 1 } }
   def start = int(plan.get("stream_start",0))
   for i in range(states.len) {
      if remaining <= 0 { break }
      def s = states[(start+i)%states.len]
      if !s.get("live") || int(s.get("queued")) == 0 { continue }
      def errors = int(s.get("read_errors"))
      def slice = min(remaining,max(1,(remaining+active-1)/active))
      def n = vt.stream(s,slice)
      active -= 1
      if n > 0 || !s.get("live") { changed = true }
      if n > 0 && profile.env_truthy_cached("NY_UI_VIRTUAL_TEXTURE_TRACE") {
         print("[vt] visible uploads",n,"resident",s.get("resident"),"pending",s.get("queued"),"triangles",plan.get("triangles"),
            "selected",s.get("selected"),"runtime_baked",s.get("baked"))
      }
      ;; Count attempted requests, including failed source reads.
      remaining -= n + int(s.get("read_errors")) - errors + (s.get("live") ? 0 : 1)
   }
   if states.len>0 { plan["stream_start"] = (start+1)%states.len }
   changed
}

fn release(dict plan) {
   for s in plan.get("states",[]) { _ = vt.close(s) }
   if plan.get("slab") { free(plan.get("slab")) }
   plan["slab"] = 0 plan["states"] = []
}
