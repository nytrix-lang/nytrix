;; Keywords: 3d meshopt meshoptimizer parse gltf
;; meshoptimizer decoding and mesh-compression support for glTF assets.
;; References:
;; - core.math.parse.3d
;; - core.math.parse
module core.math.parse.3d.meshopt(
   meshopt_process_mesh, meshopt_select_lod_cut, build, release, indices, index_count, source_count,
   node_count, root_first, root_count, node_first, node_indices, node_source_first, node_source_count,
   node_child_first, node_child_count, node_level, node_error, node_cluster_first, node_cluster_count,
   cluster_first, cluster_indices, select_cut, select_cut_f32, cut_count, cut_node, cut_indices,
   projected_error, gpu_node, simplify_sloppy, lod_pixels
)

use core
use core.math
use core.common as common

fn vec_push(list xs, any v) list { xs.append(v) }

fn _filled_list(int count, any value) list {
   mut out = list(count)
   mut i = 0
   while i < count {
      out[i] = value
      i += 1
   }
   out
}

mut _meshopt_trace_cache = -1

fn _meshopt_trace_enabled() bool {
   _meshopt_trace_cache = common.cached_env_truthy(_meshopt_trace_cache, "NY_MESHOPT_TRACE")
   _meshopt_trace_cache == 1
}

@repr(c)
struct MeshletBounds {
   f32 center_x,
   f32 center_y,
   f32 center_z,
   f32 radius,
   f32 cone_ax,
   f32 cone_ay,
   f32 cone_az,
   f32 cone_cutoff
}

@repr(c)
struct Meshlet {
   u32 vertex_offset,
   u32 triangle_offset,
   u32 vertex_count,
   u32 triangle_count,
   MeshletBounds bounds,
   f32 cluster_error,
   f32 parent_error,
   u32 lod_level
}

fn _px(any vbuf, int vi, int stride) f64 { float(load32_f32(vbuf, vi * stride)) }

fn _py(any vbuf, int vi, int stride) f64 { float(load32_f32(vbuf, vi * stride + 4)) }

fn _pz(any vbuf, int vi, int stride) f64 { float(load32_f32(vbuf, vi * stride + 8)) }

fn _len3(any x, any y, any z) any { sqrt(x*x + y*y + z*z) }

fn _dot3(any ax, any ay, any az, any bx, any by, any bz) any { ax*bx + ay*by + az*bz }

fn _norm3(any x, any y, any z) list {
   def l = _len3(x, y, z)
   if l < 1e-15 { return [0.0, 1.0, 0.0] }
   [x/l, y/l, z/l]
}

fn _build_adj(list indices, int idx_count, int vcnt) dict {
   mut counts = _filled_list(vcnt, 0)
   mut offsets = _filled_list(vcnt, 0)
   mut data = _filled_list(idx_count, 0)
   def tri_count = idx_count / 3
   mut k = 0
   while k < idx_count {
      def v = int(indices.get(k))
      counts[v] = counts.get(v) + 1
      k += 1
   }
   mut off = 0
   k = 0
   while k < vcnt {
      offsets[k] = off
      off += counts.get(k)
      k += 1
   }
   mut write_pos = list(vcnt)
   k = 0
   while k < vcnt {
      write_pos[k] = offsets.get(k)
      k += 1
   }
   mut i = 0
   while i < tri_count {
      def a, b = int(indices.get(i*3)), int(indices.get(i*3+1))
      def c = int(indices.get(i*3+2))
      data[write_pos.get(a)] = i
      write_pos[a] = write_pos.get(a) + 1
      data[write_pos.get(b)] = i
      write_pos[b] = write_pos.get(b) + 1
      data[write_pos.get(c)] = i
      write_pos[c] = write_pos.get(c) + 1
      i += 1
   }
   return { "counts": counts, "offsets": offsets, "data": data }
}

def _CACHE  = [0.0, 0.779, 0.791, 0.789, 0.981, 0.843, 0.726, 0.847,
   0.882, 0.867, 0.799, 0.642, 0.613, 0.600, 0.568, 0.372, 0.234]
def _VALENCE = [0.0, 0.995, 0.713, 0.450, 0.404, 0.059, 0.005, 0.147, 0.006]

fn _vscore(int cache_pos, int live) any {
   def cs = _CACHE.get(cache_pos + 1)
   def lv = live < 8 ? live : 8
   cs + _VALENCE.get(lv)
}

fn meshopt_optimize_vertex_cache(list indices, int vertex_count) list {
   "Runs the meshopt optimize vertex cache operation."
   def idx_count = indices.len
   def tri_count = idx_count / 3
   if tri_count == 0 { return indices }
   def adj = _build_adj(indices, idx_count, vertex_count)
   def list live = adj.get("counts")
   def list offsets = adj.get("offsets")
   def list adj_data = adj.get("data")
   mut emitted = _filled_list(tri_count, 0)
   mut vscores = _filled_list(vertex_count, 0.0)
   mut tscores = _filled_list(tri_count, 0.0)
   mut dest = _filled_list(idx_count, 0)
   mut i = 0
   while i < vertex_count {
      vscores[i] = _vscore(-1, live.get(i))
      i += 1
   }
   i = 0
   while i < tri_count {
      def a, b = int(indices.get(i*3)), int(indices.get(i*3+1))
      def c = int(indices.get(i*3+2))
      tscores[i] = vscores.get(a) + vscores.get(b) + vscores.get(c)
      i += 1
   }
   def cache_sz = 16
   mut cache = [-1]*cache_sz
   mut cache_cnt = 0
   mut cur = 0
   mut out_tri = 0
   mut fallback_cursor = 1
   while cur != -1 {
      def ta, tb = int(indices.get(cur*3)), int(indices.get(cur*3+1))
      def tc = int(indices.get(cur*3+2))
      dest[out_tri*3] = ta
      dest[out_tri*3+1] = tb
      dest[out_tri*3+2] = tc
      out_tri += 1
      emitted[cur] = 1
      tscores[cur] = 0.0
      mut new_cache = [ta, tb, tc]
      i = 0
      while i < cache_cnt {
         def cv = cache.get(i)
         if cv != ta && cv != tb && cv != tc { new_cache = vec_push(new_cache, cv) }
         i += 1
      }
      cache_cnt = new_cache.len
      if cache_cnt > cache_sz { cache_cnt = cache_sz }
      i = 0
      while i < cache_cnt {
         cache[i] = new_cache.get(i)
         i += 1
      }
      mut k3 = 0
      while k3 < 3 {
         def vi = int(indices.get(cur*3+k3))
         def base = offsets.get(vi)
         def cnt  = live.get(vi)
         mut ai = 0
         while ai < cnt {
            if adj_data.get(base+ai) == cur {
               adj_data[base+ai] = adj_data.get(base+cnt-1)
               live[vi] = cnt - 1
               break
            }
            ai += 1
         }
         k3 += 1
      }
      mut best_tri = -1
      mut best_score = 0.0
      i = 0
      while i < cache_cnt {
         def vi = cache.get(i)
         def cnt = live.get(vi)
         if cnt == 0 {
            i += 1
            continue
         }
         def cp = i < cache_sz ? i : -1
         def ns = _vscore(cp, cnt)
         def diff = ns - vscores.get(vi)
         vscores[vi] = ns
         def base = offsets.get(vi)
         mut ai = 0
         while ai < live.get(vi) {
            def t = int(adj_data.get(base+ai))
            if emitted.get(t) == 0 {
               def ts = tscores.get(t) + diff
               tscores[t] = ts
               if ts > best_score {
                  best_score = ts
                  best_tri = t
               }
            }
            ai += 1
         }
         i += 1
      }
      cur = best_tri
      if cur == -1 {
         while fallback_cursor < tri_count {
            if emitted.get(fallback_cursor) == 0 {
               cur = fallback_cursor
               fallback_cursor += 1
               break
            }
            fallback_cursor += 1
         }
      }
   }
   dest
}

fn _compute_sphere(any vbuf, list idx_list, int pos_stride) dict {
   def n = idx_list.len
   if n == 0 { return { "cx":0.0, "cy":0.0, "cz":0.0, "r":0.0 } }
   mut cx, cy = _px(vbuf, idx_list.get(0), pos_stride), _py(vbuf, idx_list.get(0), pos_stride)
   mut cz = _pz(vbuf, idx_list.get(0), pos_stride)
   mut r  = 0.0
   mut pass = 0
   while pass < 2 {
      mut i = 0
      while i < n {
         def v = idx_list.get(i)
         def dx = _px(vbuf, v, pos_stride) - cx
         def dy = _py(vbuf, v, pos_stride) - cy
         def dz = _pz(vbuf, v, pos_stride) - cz
         def d  = _len3(dx, dy, dz)
         if d > r {
            def excess = (d - r) * 0.5
            r  += excess
            def inv = excess / d
            cx += dx * inv
            cy += dy * inv
            cz += dz * inv
         }
         i += 1
      }
      pass += 1
   }
   return { "cx":cx, "cy":cy, "cz":cz, "r":r }
}

fn _compute_cone(any vbuf, list tri_indices, int pos_stride) dict {
   mut anx, any_axis = 0.0, 0.0
   mut anz = 0.0
   mut ti = 0
   def tri_count = tri_indices.len / 3
   while ti < tri_count {
      def i0, i1 = tri_indices.get(ti*3), tri_indices.get(ti*3+1)
      def i2 = tri_indices.get(ti*3+2)
      def ax = _px(vbuf, i0, pos_stride)
      def ay = _py(vbuf, i0, pos_stride)
      def az = _pz(vbuf, i0, pos_stride)
      def bx = _px(vbuf, i1, pos_stride) - ax
      def by = _py(vbuf, i1, pos_stride) - ay
      def bz = _pz(vbuf, i1, pos_stride) - az
      def cx = _px(vbuf, i2, pos_stride) - ax
      def cy = _py(vbuf, i2, pos_stride) - ay
      def cz = _pz(vbuf, i2, pos_stride) - az
      anx += by*cz - bz*cy
      any_axis += bz*cx - bx*cz
      anz += bx*cy - by*cx
      ti += 1
   }
   if _len3(anx, any_axis, anz)<1e-12 {
      return { "ax":0.0, "ay":0.0, "az":0.0, "cutoff":1.0 }
   }
   def nn = _norm3(anx, any_axis, anz)
   def nax = nn.get(0)
   def nay = nn.get(1)
   def naz = nn.get(2)
   mut cutoff = 1.0
   ti = 0
   while ti < tri_count {
      def i0, i1 = tri_indices.get(ti*3), tri_indices.get(ti*3+1)
      def i2 = tri_indices.get(ti*3+2)
      def ax = _px(vbuf, i0, pos_stride)
      def ay = _py(vbuf, i0, pos_stride)
      def az = _pz(vbuf, i0, pos_stride)
      def bx = _px(vbuf, i1, pos_stride) - ax
      def by = _py(vbuf, i1, pos_stride) - ay
      def bz = _pz(vbuf, i1, pos_stride) - az
      def cx = _px(vbuf, i2, pos_stride) - ax
      def cy = _py(vbuf, i2, pos_stride) - ay
      def cz = _pz(vbuf, i2, pos_stride) - az
      def fnx = by*cz - bz*cy
      def fny = bz*cx - bx*cz
      def fnz = bx*cy - by*cx
      def len = _len3(fnx,fny,fnz)
      if len>1e-12 {
         def d = _dot3(fnx,fny,fnz,nax,nay,naz)/len
         if d < cutoff { cutoff = d }
      }
      ti += 1
   }
   ;; A cone wider than a hemisphere cannot safely reject backfaces.
   ;; The runtime tests the sine of the half angle, not its cosine.
   return { "ax":nax, "ay":nay, "az":naz, "cutoff":cutoff<=0.0 ? 1.0 : sqrt(max(0.0,1.0-cutoff*cutoff)) }
}

fn _qem_from_plane(any nx, any ny, any nz, any d) list {
   [nx*nx, nx*ny, nx*nz, nx*d,
      ny*ny, ny*nz, ny*d,
      nz*nz, nz*d,
      d*d]
}

fn _qem_add(list a, list b) list {
   [a.get(0)+b.get(0), a.get(1)+b.get(1), a.get(2)+b.get(2), a.get(3)+b.get(3),
      a.get(4)+b.get(4), a.get(5)+b.get(5), a.get(6)+b.get(6),
      a.get(7)+b.get(7), a.get(8)+b.get(8),
      a.get(9)+b.get(9)]
}

fn _qem_eval(list q, f64 x, f64 y, f64 z) f64 {
   def a=q.get(0) def b=q.get(1) def c=q.get(2) def d=q.get(3)
   def e=q.get(4) def f=q.get(5) def g=q.get(6)
   def h=q.get(7) def ii=q.get(8)
   def j=q.get(9)
   x*(a*x+b*y+c*z+d)+y*(b*x+e*y+f*z+g)+z*(c*x+f*y+h*z+ii)+(d*x+g*y+ii*z+j)
}

def _QEM_ZERO = [0.0,0.0,0.0,0.0, 0.0,0.0,0.0, 0.0,0.0, 0.0]

fn meshopt_simplify(list indices, any vbuf, int pos_stride, int target_tris, list locked) dict {
   "Runs the meshopt simplify operation."
   def tc = indices.len / 3
   if tc <= target_tris { return { "indices": indices, "error": 0.0 } }
   if _meshopt_trace_enabled() { print("[meshopt:simplify] tri_count=" + to_str(tc) + " -> " + to_str(target_tris)) }
   mut max_v = 0
   mut i = 0
   while i < indices.len {
      def v = int(indices.get(i))
      if v > max_v { max_v = v }
      i += 1
   }
   def vcnt = max_v + 1
   mut qs = _filled_list(vcnt, _QEM_ZERO)
   def tri_count = indices.len / 3
   i = 0
   while i < tri_count {
      def i0, i1 = int(indices.get(i*3)), int(indices.get(i*3+1))
      def i2 = int(indices.get(i*3+2))
      def ax = _px(vbuf, i0, pos_stride)
      def ay = _py(vbuf, i0, pos_stride)
      def az = _pz(vbuf, i0, pos_stride)
      def bx = _px(vbuf, i1, pos_stride) - ax
      def by = _py(vbuf, i1, pos_stride) - ay
      def bz = _pz(vbuf, i1, pos_stride) - az
      def cx = _px(vbuf, i2, pos_stride) - ax
      def cy = _py(vbuf, i2, pos_stride) - ay
      def cz = _pz(vbuf, i2, pos_stride) - az
      def nx = by*cz - bz*cy
      def ny = bz*cx - bx*cz
      def nz = bx*cy - by*cx
      def nl = _len3(nx, ny, nz)
      if nl > 1e-12 {
         def inv = 1.0 / nl
         def fnx = nx*inv
         def fny = ny*inv
         def fnz = nz*inv
         def fd  = -(fnx*ax + fny*ay + fnz*az)
         def q   = _qem_from_plane(fnx, fny, fnz, fd)
         qs[i0] = _qem_add(qs.get(i0), q)
         qs[i1] = _qem_add(qs.get(i1), q)
         qs[i2] = _qem_add(qs.get(i2), q)
      }
      i += 1
   }
   mut collapse = list(vcnt)
   mut displacement = _filled_list(vcnt, 0.0)
   i = 0
   while i < vcnt {
      collapse[i] = i
      i += 1
   }
   mut cur_idx = list(0)
   i = 0
   while i < indices.len {
      cur_idx = vec_push(cur_idx, indices.get(i))
      i += 1
   }
   mut cur_tris = tri_count
   mut max_error = 0.0
   while cur_tris > target_tris {
      mut best_cost = 1e30
      mut best_va = -1
      mut best_vb = -1
      mut t = 0
      while t < cur_tris {
         mut e = 0
         while e < 3 {
            def va, vb = int(cur_idx.get(t*3 + e)), int(cur_idx.get(t*3 + ((e+1)%3)))
            if va == vb || locked.get(vb) != 0 { e += 1 continue }
            ;; Indices collapse to the existing endpoint (no new vertex).
            def mx = _px(vbuf, va, pos_stride)
            def my = _py(vbuf, va, pos_stride)
            def mz = _pz(vbuf, va, pos_stride)
            def qab = _qem_add(qs.get(va), qs.get(vb))
            def cost = _qem_eval(qab, mx, my, mz)
            if cost < best_cost {
               best_cost = cost
               best_va = va
               best_vb = vb
            }
            e += 1
         }
         t += 1
      }
      if best_va < 0 { break }
      ;; Vertex displacement is a conservative length bound, unlike the
      ;; sum of squared quadric residuals used to rank candidate edges.
      def distance = _len3(_px(vbuf,best_va,pos_stride)-_px(vbuf,best_vb,pos_stride),
         _py(vbuf,best_va,pos_stride)-_py(vbuf,best_vb,pos_stride),
         _pz(vbuf,best_va,pos_stride)-_pz(vbuf,best_vb,pos_stride))
      displacement[best_va] = max(displacement.get(best_va), displacement.get(best_vb)+distance)
      max_error = max(max_error,displacement.get(best_va))
      collapse[best_vb] = best_va
      qs[best_va] = _qem_add(qs.get(best_va), qs.get(best_vb))
      mut new_idx = []
      mut t2 = 0
      while t2 < cur_tris {
         mut v0, v1 = int(cur_idx.get(t2*3)), int(cur_idx.get(t2*3+1))
         mut v2 = int(cur_idx.get(t2*3+2))
         mut lim = 32
         while collapse.get(v0) != v0 && lim > 0 {
            v0 = collapse.get(v0)
            lim -= 1
         }
         lim = 32
         while collapse.get(v1) != v1 && lim > 0 {
            v1 = collapse.get(v1)
            lim -= 1
         }
         lim = 32
         while collapse.get(v2) != v2 && lim > 0 {
            v2 = collapse.get(v2)
            lim -= 1
         }
         if v0 != v1 && v1 != v2 && v0 != v2 {
            new_idx = vec_push(new_idx, v0)
            new_idx = vec_push(new_idx, v1)
            new_idx = vec_push(new_idx, v2)
         }
         t2 += 1
      }
      cur_tris = new_idx.len / 3
      cur_idx = new_idx
   }
   return { "indices": cur_idx, "error": max_error }
}

fn _meshlet_find_seed(list emitted, int tri_count, int unseen) list {
   mut u = unseen
   while u < tri_count {
      if emitted.get(u) == 0 { return [u, u + 1] }
      u += 1
   }
   [-1, u]
}

fn _meshlet_local_vertex(list used, list m_verts, int gi) list {
   mut li = used.get(gi)
   if li < 0 {
      li = m_verts.len
      used[gi] = li
      m_verts = vec_push(m_verts, gi)
   }
   [li, m_verts]
}

fn _meshlet_append_tri(list indices, int t, list used, list live, list emitted, list m_verts, list m_tris) list {
   def gi0 = int(indices.get(t*3))
   def gi1 = int(indices.get(t*3+1))
   def gi2 = int(indices.get(t*3+2))
   def lv0 = _meshlet_local_vertex(used, m_verts, gi0)
   def li0 = int(lv0.get(0))
   m_verts = lv0.get(1)
   def lv1 = _meshlet_local_vertex(used, m_verts, gi1)
   def li1 = int(lv1.get(0))
   m_verts = lv1.get(1)
   def lv2 = _meshlet_local_vertex(used, m_verts, gi2)
   def li2 = int(lv2.get(0))
   m_verts = lv2.get(1)
   m_tris = vec_push(m_tris, (li0 & 255) | ((li1 & 255) << 8) | ((li2 & 255) << 16))
   emitted[t] = 1
   live[gi0] = live.get(gi0) - 1
   live[gi1] = live.get(gi1) - 1
   live[gi2] = live.get(gi2) - 1
   [m_verts, m_tris]
}

fn _meshlet_best_neighbor(list indices, list adj_offsets, list adj_counts, list adj_data, list emitted, list live, list used, list m_verts, int max_verts) int {
   mut nb = -1
   mut best_pri = 5
   mut best_score = 0
   mut bvi = 0
   while bvi < m_verts.len {
      def bgv = m_verts.get(bvi)
      def b_base = adj_offsets.get(bgv)
      def b_cnt = adj_counts.get(bgv)
      mut bai = 0
      while bai < b_cnt {
         def bt = int(adj_data.get(b_base+bai))
         if emitted.get(bt) == 0 {
            def bi0, bi1 = int(indices.get(bt*3)), int(indices.get(bt*3+1))
            def bi2 = int(indices.get(bt*3+2))
            mut extra = 0
            if used.get(bi0) < 0 { extra += 1 }
            if bi1!=bi0 && used.get(bi1) < 0 { extra += 1 }
            if bi2!=bi0 && bi2!=bi1 && used.get(bi2) < 0 { extra += 1 }
            if m_verts.len + extra <= max_verts {
               mut pri = 2 + extra
               if extra == 0 { pri = 0 }
               elif live.get(bi0) == 1 || live.get(bi1) == 1 || live.get(bi2) == 1 { pri = 1 }
               def score = -extra
               if pri < best_pri || (pri == best_pri && score > best_score) {
                  best_pri = pri
                  best_score = score
                  nb = bt
               }
            }
         }
         bai += 1
      }
      bvi += 1
   }
   nb
}

fn _meshlet_flat_indices(list m_verts, list m_tris) list {
   mut flat = []
   mut ti_f = 0
   while ti_f < m_tris.len {
      def int packed = int(m_tris.get(ti_f))
      def int li0 = packed & 255
      def int li1 = (packed >> 8) & 255
      def int li2 = (packed >> 16) & 255
      flat = vec_push(flat, m_verts.get(li0))
      flat = vec_push(flat, m_verts.get(li1))
      flat = vec_push(flat, m_verts.get(li2))
      ti_f += 1
   }
   flat
}

fn _meshlet_flush(any vbuf, int pos_stride, int lod_level, any cluster_error, list used, list out_meshlets, list out_vert_data, list out_tri_data, list m_verts, list m_tris) list {
   def flat = _meshlet_flat_indices(m_verts, m_tris)
   def sphere = _compute_sphere(vbuf, flat, pos_stride)
   def cone = _compute_cone(vbuf, flat, pos_stride)
   def bnd = {
      "center_x": sphere.get("cx"),
      "center_y": sphere.get("cy"),
      "center_z": sphere.get("cz"),
      "radius": sphere.get("r"),
      "cone_ax": cone.get("ax"),
      "cone_ay": cone.get("ay"),
      "cone_az": cone.get("az"),
      "cone_cutoff": cone.get("cutoff")
   }
   def m = {
      "vertex_offset": out_vert_data.len,
      "triangle_offset": out_tri_data.len,
      "vertex_count": m_verts.len,
      "triangle_count": m_tris.len,
      "bounds": bnd,
      "cluster_error": cluster_error,
      "parent_error": 1e30,
      "lod_level": lod_level
   }
   out_meshlets = vec_push(out_meshlets, m)
   mut vi_f = 0
   while vi_f < m_verts.len {
      def gv = m_verts.get(vi_f)
      out_vert_data = vec_push(out_vert_data, gv)
      used[gv] = -1
      vi_f += 1
   }
   mut ti_emit = 0
   while ti_emit < m_tris.len {
      out_tri_data = vec_push(out_tri_data, m_tris.get(ti_emit))
      ti_emit += 1
   }
   [out_meshlets, out_vert_data, out_tri_data]
}

fn meshopt_build_meshlets(list indices, int vcnt, any vbuf, int pos_stride, int max_verts, int max_tris, int lod_level, any cluster_error) dict {
   "Runs the meshopt build meshlets operation."
   def tri_count = indices.len / 3
   if tri_count == 0 { return { "meshlets":[], "vertex_data":[], "triangle_data":[] } }
   def adj = _build_adj(indices, indices.len, vcnt)
   def list adj_offsets = adj.get("offsets")
   def list adj_counts = adj.get("counts")
   def list adj_data = adj.get("data")
   mut live = list(vcnt)
   mut i = 0
   while i < vcnt {
      live[i] = adj_counts.get(i)
      i += 1
   }
   mut emitted = _filled_list(tri_count, 0)
   mut out_meshlets = []
   mut out_vert_data = []
   mut out_tri_data = []
   mut used = _filled_list(vcnt, -1)
   mut m_verts = []
   mut m_tris = []
   mut unseen = 0
   while unseen < tri_count {
      def seed_res = _meshlet_find_seed(emitted, tri_count, unseen)
      def seed = int(seed_res.get(0))
      unseen = int(seed_res.get(1))
      if seed < 0 { break }
      def seed_append = _meshlet_append_tri(indices, seed, used, live, emitted, m_verts, m_tris)
      m_verts = seed_append.get(0)
      m_tris = seed_append.get(1)
      while true {
         if m_tris.len >= max_tris { break }
         def nb = _meshlet_best_neighbor(indices, adj_offsets, adj_counts, adj_data, emitted, live, used, m_verts, max_verts)
         if nb < 0 { break }
         def nb_append = _meshlet_append_tri(indices, nb, used, live, emitted, m_verts, m_tris)
         m_verts = nb_append.get(0)
         m_tris = nb_append.get(1)
      }
      if m_tris.len > 0 {
         def flushed = _meshlet_flush(vbuf, pos_stride, lod_level, cluster_error, used, out_meshlets, out_vert_data, out_tri_data, m_verts, m_tris)
         out_meshlets = flushed.get(0)
         out_vert_data = flushed.get(1)
         out_tri_data = flushed.get(2)
         m_verts = []
         m_tris  = []
      }
   }
   return { "meshlets": out_meshlets, "vertex_data": out_vert_data, "triangle_data": out_tri_data }
}

fn _group_clusters(dict meshlets_result) list {
   def list ms = meshlets_result.get("meshlets")
   def mc = ms.len
   def target_group_sz = 4
   mut groups = []
   mut cur_grp = []
   mut ci = 0
   while ci < mc {
      cur_grp = vec_push(cur_grp, ci)
      if cur_grp.len >= target_group_sz || ci == mc - 1 {
         groups = vec_push(groups, cur_grp)
         cur_grp = []
      }
      ci += 1
   }
   groups
}

fn meshopt_build_lod_hierarchy(list indices, int vcnt, any vbuf, int pos_stride, int max_levels) dict {
   "Runs the meshopt build lod hierarchy operation."
   mut lods = []
   def opt0 = meshopt_optimize_vertex_cache(indices, vcnt)
   def lod0 = meshopt_build_meshlets(opt0, vcnt, vbuf, pos_stride, 256, 128, 0, 0.0)
   lods = vec_push(lods, { "level": 0, "result": lod0, "error": 0.0 })
   mut cur = list(0)
   mut i = 0
   while i < indices.len {
      cur = vec_push(cur, indices.get(i))
      i += 1
   }
   mut cur_tris  = indices.len / 3
   mut prev_err  = 0.0
   mut lod_level = 1
   while lod_level < max_levels && cur_tris > 64 {
      def dict prev_lod = lods.get(lod_level - 1)
      def dict prev_result = prev_lod.get("result")
      def list prev_meshlets = prev_result.get("meshlets")
      def list prev_vertices = prev_result.get("vertex_data")
      def list prev_triangles = prev_result.get("triangle_data")
      def list groups = _group_clusters(prev_result)
      ;; Do not remove a vertex referenced by another simplification group.
      ;; Keeping its exact index preserves attributes and the shared position.
      mut owners = _filled_list(vcnt,-1)
      mut locked = _filled_list(vcnt,0)
      for group_id in range(groups.len) {
         def list group = groups.get(group_id)
         for meshlet_id in group {
            def dict member = prev_meshlets.get(int(meshlet_id))
            def int vo = int(member.get("vertex_offset"))
            def int vc = int(member.get("vertex_count"))
            for j in range(vc) {
               def int v = int(prev_vertices.get(vo+j))
               def int owner = int(owners.get(v))
               if owner < 0 { owners[v] = group_id }
               elif owner != group_id { locked[v] = 1 }
            }
         }
      }
      mut new_idx = []
      mut stuck = true
      mut level_error = 0.0
      mut gi = 0
      while gi < groups.len {
         def list grp = groups.get(gi)
         mut merged = []
         mut ci = 0
         while ci < grp.len {
            def int m_idx = int(grp.get(ci))
            def dict m = prev_meshlets.get(m_idx)
            def int voff = int(m.get("vertex_offset"))
            def int toff = int(m.get("triangle_offset"))
            def int tc = int(m.get("triangle_count"))
            mut ti = 0
            while ti < tc {
               def int packed = int(prev_triangles.get(toff + ti))
               merged = vec_push(merged, prev_vertices.get(voff + (packed & 255)))
               merged = vec_push(merged, prev_vertices.get(voff + ((packed >> 8) & 255)))
               merged = vec_push(merged, prev_vertices.get(voff + ((packed >> 16) & 255)))
               ti += 1
            }
            ci += 1
         }
         def target_grp_tris = merged.len / 3 / 2
         if target_grp_tris < 2 {
            for idx in merged { new_idx = vec_push(new_idx, idx) }
            gi += 1
            continue
         }
         def dict simp = meshopt_simplify(merged, vbuf, pos_stride, target_grp_tris, locked)
         def list simplified = simp.get("indices")
         def ratio = float(simplified.len) / float(merged.len)
         if simplified.len>=3 && ratio < 0.92 {
            mut k = 0
            while k < simplified.len {
               new_idx = vec_push(new_idx, simplified.get(k))
               k += 1
            }
            level_error=max(level_error,float(simp.get("error")))
            stuck = false
         } else {
            mut k = 0
            while k < merged.len {
               new_idx = vec_push(new_idx, merged.get(k))
               k += 1
            }
         }
         gi += 1
      }
      if stuck || new_idx.len < 9 { break }
      def new_tris = new_idx.len / 3
      if new_tris >= int(float(cur_tris) * 0.95) { break }
      def opt_n = meshopt_optimize_vertex_cache(new_idx, vcnt)
      def simp_err = prev_err + level_error
      def lod_n = meshopt_build_meshlets(opt_n, vcnt, vbuf, pos_stride, 256, 128, lod_level, simp_err)
      def list prev_ms2 = prev_meshlets
      mut mi = 0
      while mi < prev_ms2.len {
         def m = prev_ms2.get(mi)
         def updated_m = {
            "vertex_offset":   m.get("vertex_offset"),
            "triangle_offset": m.get("triangle_offset"),
            "vertex_count":    m.get("vertex_count"),
            "triangle_count":  m.get("triangle_count"),
            "bounds":          m.get("bounds"),
            "cluster_error":   m.get("cluster_error"),
            "parent_error":    simp_err,
            "lod_level":       m.get("lod_level")
         }
         prev_ms2[mi] = updated_m
         mi += 1
      }
      lods = vec_push(lods, { "level": lod_level, "result": lod_n, "error": simp_err })
      cur = new_idx
      cur_tris  = new_tris
      prev_err  = simp_err
      lod_level += 1
   }
   return { "lods": lods, "bounds": _compute_sphere(vbuf,indices,pos_stride) }
}

fn meshopt_process_mesh(list indices, int vcnt, any vbuf, int pos_stride, int max_levels) dict {
   "Runs the meshopt process mesh operation."
   if !vbuf || vcnt<1 || pos_stride<12 || max_levels<1 || indices.len%3!=0 { return { "lods":[] } }
   for i in indices {
      if !is_int(i) || i<0 || i>=vcnt { return { "lods":[] } }
   }
   if _meshopt_trace_enabled() { print("[meshopt] Processing mesh: indices=" + to_str(indices.len) + " verts=" + to_str(vcnt)) }
   def res = meshopt_build_lod_hierarchy(indices, vcnt, vbuf, pos_stride, max_levels)
   if _meshopt_trace_enabled() { print("[meshopt] Hierarchy build complete.") }
   return res
}

fn meshopt_cluster_screen_error(f64 bounds_cx, f64 bounds_cy, f64 bounds_cz, f64 bounds_r, f64 cluster_error, f64 cam_x, f64 cam_y, f64 cam_z, f64 cam_proj, f64 cam_znear) f64 {
   "Runs the meshopt cluster screen error operation."
   def dx, dy = bounds_cx - cam_x, bounds_cy - cam_y
   def dz = bounds_cz - cam_z
   def dist = _len3(dx, dy, dz) - bounds_r
   def safe_dist = dist > cam_znear ? dist : cam_znear
   cluster_error / safe_dist * (cam_proj * 0.5)
}

fn meshopt_select_lod_cut(dict lod_hierarchy, f64 cam_x, f64 cam_y, f64 cam_z, f64 cam_proj, f64 cam_znear, f64 pixel_error_threshold, f64 screen_h) list {
   "Select one complete level until the hierarchy records real parent-child cluster relationships. Mixing independent levels can render duplicates or leave holes."
   def list lods = lod_hierarchy.get("lods",[])
   if lods.len==0 { return [] }
   def dict root = lods.get(0)
   def dict root_result = root.get("result")
   mut list render_list = root_result.get("meshlets")
   if screen_h<=0.0 || cam_proj<=0.0 || cam_znear<=0.0 || pixel_error_threshold<0.0 { return render_list }
   def bounds = lod_hierarchy.get("bounds",0)
   if !is_dict(bounds) { return render_list }
   def f64 threshold = pixel_error_threshold/screen_h
   mut int li = 1
   while li<lods.len {
      def dict level = lods.get(li)
      def f64 error = meshopt_cluster_screen_error(float(bounds.get("cx")),float(bounds.get("cy")),float(bounds.get("cz")),float(bounds.get("r")),
         float(level.get("error")),cam_x,cam_y,cam_z,cam_proj,cam_znear)
      if error>threshold { break }
      def dict result = level.get("result")
      render_list = result.get("meshlets")
      li += 1
   }
   render_list
}

;; Immutable, atomic replacement-group cluster DAG.
;;
;; Groups form a nested partition of the ORIGINAL triangle IDs. A group
;; contains one or more bounded clusters; the complete set of clusters in
;; a parent replaces the complete set in its children (many-to-many).
;; Cuts traverse groups, never individual clusters, so no triangle region
;; is emitted twice or omitted. Every external edge/vertex is kept.
;;
;; A conservative endpoint simplifier replaces only closed oriented
;; convex vertex fans with an existing ring vertex. It rejects ambiguous
;; topology, duplicate links, flips, and nonconvex projected fans. All
;; vertices remain source IDs. Bounds cover the original region, and
;; error = max(child errors) + max(cumulative endpoint displacement).
def int _header=64
def int _record=80
def int _leaf_triangles=64
def int _max_fan=64

fn release(ptr p) { if p { free(p) } }

fn indices(ptr p) ptr { p ? ptr_add(p,load32(p,16)) : 0 }

fn index_count(ptr p) int { p ? int(load32(p,4)) : 0 }

fn source_count(ptr p) int { p ? int(load32(p,24)) : 0 }

fn node_count(ptr p) int { p ? int(load32(p,0)) : 0 }

fn root_first(ptr p) int { p ? int(load32(p,8)) : 0 }

fn root_count(ptr p) int { p ? int(load32(p,12)) : 0 }

fn _node(ptr p,int n) ptr { ptr_add(p,_header+n*_record) }

fn node_first(ptr p,int n) int { int(load32(_node(p,n),0)) }

fn node_indices(ptr p,int n) int { int(load32(_node(p,n),4)) }

fn node_child_first(ptr p,int n) int { int(load32(_node(p,n),8)) }

fn node_child_count(ptr p,int n) int { int(load32(_node(p,n),12)) }

fn node_source_first(ptr p,int n) int { int(load32(_node(p,n),16)) }

fn node_source_count(ptr p,int n) int { int(load32(_node(p,n),20)) }

fn node_level(ptr p,int n) int { int(load32(_node(p,n),24)) }

fn node_error(ptr p,int n) f64 { load64_f64(_node(p,n),32) }

fn node_cluster_first(ptr p,int n) int { int(load32(_node(p,n),64)) }

fn node_cluster_count(ptr p,int n) int { int(load32(_node(p,n),68)) }

fn cluster_first(ptr p,int n,int local) int { node_first(p,n)+local*_leaf_triangles*3 }

fn cluster_indices(ptr p,int n,int local) int { min(_leaf_triangles*3,node_indices(p,n)-local*_leaf_triangles*3) }

fn cut_count(ptr p) int { p ? int(load32(p,28)) : 0 }

fn cut_indices(ptr p) int { p ? int(load32(p,32)) : 0 }

fn cut_node(ptr p,int i) int {
   if !p || i<0 || i>=cut_count(p) { return -1 }
   int(load32(p,int(load32(p,20))+i*4))
}

fn gpu_node(ptr p,int n,ptr out) bool {
   "Write the immutable GPU replacement-group record (48 bytes). Error is rounded conservatively to f32; parent index is -1 for roots."
   if !p || !out || n<0 || n>=node_count(p) { return false }
   def ptr r=_node(p,n)
   mut int parent=-1
   mut int i=n+1
   while i<node_count(p) {
      def int first=node_child_first(p,i)
      if n>=first && n<first+node_child_count(p,i) { parent=i break }
      i+=1
   }
   store32(out,parent,0)
   store32(out,node_child_count(p,n),4)
   store32(out,node_level(p,n),8)
   def f64 err=node_error(p,n)
   store32_f32(out,err==0.0 ? 0.0 : err*1.00001+1e-20,12)
   memcpy(ptr_add(out,16),ptr_add(r,40),12)
   memcpy(ptr_add(out,32),ptr_add(r,52),12)
   true
}

fn _pos(ptr src,int stride,int id,int axis) f64 {
   load32_f32(src,id*stride+axis*4)
}

fn _distance(ptr src,int stride,int a,int b) f64 {
   def f64 x=_pos(src,stride,a,0)-_pos(src,stride,b,0)
   def f64 y=_pos(src,stride,a,1)-_pos(src,stride,b,1)
   def f64 z=_pos(src,stride,a,2)-_pos(src,stride,b,2)
   sqrt(x*x+y*y+z*z)
}

;; Cross product of oriented triangle, dotted with a reference normal.
fn _dot_normal(ptr src,int stride,int a,int b,int c,ptr normal) f64 {
   def f64 x=_pos(src,stride,b,0)-_pos(src,stride,a,0)
   def f64 y=_pos(src,stride,b,1)-_pos(src,stride,a,1)
   def f64 z=_pos(src,stride,b,2)-_pos(src,stride,a,2)
   def f64 u=_pos(src,stride,c,0)-_pos(src,stride,a,0)
   def f64 v=_pos(src,stride,c,1)-_pos(src,stride,a,1)
   def f64 w=_pos(src,stride,c,2)-_pos(src,stride,a,2)
   (y*w-z*v)*load64_f64(normal,0)+(z*u-x*w)*load64_f64(normal,8)+(x*v-y*u)*load64_f64(normal,16)
}

fn _normal(ptr src,int stride,int a,int b,int c,ptr out) bool {
   def f64 x=_pos(src,stride,b,0)-_pos(src,stride,a,0)
   def f64 y=_pos(src,stride,b,1)-_pos(src,stride,a,1)
   def f64 z=_pos(src,stride,b,2)-_pos(src,stride,a,2)
   def f64 u=_pos(src,stride,c,0)-_pos(src,stride,a,0)
   def f64 v=_pos(src,stride,c,1)-_pos(src,stride,a,1)
   def f64 w=_pos(src,stride,c,2)-_pos(src,stride,a,2)
   def f64 nx=y*w-z*v
   def f64 ny=z*u-x*w
   def f64 nz=x*v-y*u
   def f64 len=sqrt(nx*nx+ny*ny+nz*nz)
   if !(len>1e-20 && len<1e60) { return false }
   store64_f64(out,nx/len,0)
   store64_f64(out,ny/len,8)
   store64_f64(out,nz/len,16)
   true
}

fn _ring_find(ptr ring,int n,int v) int {
   mut int i=0
   while i<n {
      if int(load32(ring,4*i))==v { return i }
      i+=1
   }
   -1
}

;; Gather the directed opposite edge of each triangle incident on v.
;; Exactly one closed, simple ring is required; open boundary fans and
;; nonmanifold stars are never collapsed.
fn _ring(ptr ix,int n,int v,ptr edges,ptr ring) int {
   mut int ec=0
   mut int i=0
   while i<n {
      def int a=int(load32(ix,4*i))
      def int b=int(load32(ix,4*i+4))
      def int c=int(load32(ix,4*i+8))
      if a==v || b==v || c==v {
         if ec>=_max_fan || a==b || b==c || a==c { return 0 }
         store32(edges,a==v ? b : (b==v ? c : a),8*ec)
         store32(edges,a==v ? c : (b==v ? a : b),8*ec+4)
         ec+=1
      }
      i+=3
   }
   if ec<3 { return 0 }
   def int start=int(load32(edges,0))
   mut int next=start
   i=0
   while i<ec {
      if _ring_find(ring,i,next)>=0 { return 0 }
      store32(ring,next,4*i)
      mut int found=-1
      mut int j=0
      while j<ec {
         if int(load32(edges,j*8))==next {
            if found>=0 { return 0 }
            found=j
         }
         j+=1
      }
      if found<0 { return 0 }
      next=int(load32(edges,found*8+4))
      i+=1
   }
   next==start ? ec : 0
}

;; Link condition: the collapsed edge's endpoints may only share the
;; two neighboring ring vertices. Otherwise the new fan would produce
;; duplicate faces/edges or change the topology.
fn _link(ptr ix,int n,int v,ptr ring,int rn,int pivot) bool {
   def int dst=int(load32(ring,pivot*4))
   def int prev=int(load32(ring,((pivot+rn-1)%rn)*4))
   def int next=int(load32(ring,((pivot+1)%rn)*4))
   mut int i=0
   while i<n {
      def int a=int(load32(ix,i*4))
      def int b=int(load32(ix,i*4+4))
      def int c=int(load32(ix,i*4+8))
      if a!=v && b!=v && c!=v && (a==dst || b==dst || c==dst) {
         ;; A tetrahedral star can satisfy the edge-neighbor test while
         ;; creating a face already present outside the star.
         if rn==3 && (a==prev || b==prev || c==prev) && (a==next || b==next || c==next) { return false }
         mut int j=0
         while j<3 {
            def int other=j==0 ? a : (j==1 ? b : c)
            if other!=dst && other!=prev && other!=next && _ring_find(ring,rn,other)>=0 { return false }
            j+=1
         }
      }
      i+=3
   }
   true
}

;; Select a valid endpoint of a locally convex fan. A common projected
;; normal keeps the original and new fan consistently oriented. The
;; unchanged ring is the exact boundary of the replacement.
;; A material fan can be retessellated only when the surface and all smooth
;; attributes are affine on the same plane. Test in double precision using
;; projected barycentric numerators, without division or an absolute epsilon
;; that could hide a UV seam on very small geometry. Flat packed attributes
;; must agree bit-for-bit. The original boundary and all split seams remain.
fn _material_fan(ptr src,int stride,int v,ptr ring,int rn,ptr normal) bool {
   if stride!=64 { return false }
   def int a=int(load32(ring,0))
   def int b=int(load32(ring,4))
   def f64 nx=abs(load64_f64(normal,0))
   def f64 ny=abs(load64_f64(normal,8))
   def f64 nz=abs(load64_f64(normal,16))
   def int drop=nx>=ny && nx>=nz ? 0 : (ny>=nz ? 1 : 2)
   def int x=(drop+1)%3
   def int y=(drop+2)%3
   def f64 ax=_pos(src,stride,a,x)-_pos(src,stride,v,x)
   def f64 ay=_pos(src,stride,a,y)-_pos(src,stride,v,y)
   def f64 bx=_pos(src,stride,b,x)-_pos(src,stride,v,x)
   def f64 by=_pos(src,stride,b,y)-_pos(src,stride,v,y)
   def f64 det=ax*by-ay*bx
   if !(abs(det)>1e-30 && abs(det)<1e60) { return false }
   mut int j=0
   while j<rn {
      def int c=int(load32(ring,j*4))
      if load32(src,c*stride+20)!=load32(src,v*stride+20) ||
      load32(src,c*stride+60)!=load32(src,v*stride+60) { return false }
      def f64 cx=_pos(src,stride,c,x)-_pos(src,stride,v,x)
      def f64 cy=_pos(src,stride,c,y)-_pos(src,stride,v,y)
      def f64 wa=cx*by-cy*bx
      def f64 wb=ax*cy-ay*cx
      mut int k=0
      while k<15 {
         if k!=x && k!=y && k!=5 {
            def f64 origin=_pos(src,stride,v,k)
            def f64 u=(_pos(src,stride,a,k)-origin)*wa
            def f64 w=(_pos(src,stride,b,k)-origin)*wb
            def f64 actual=(_pos(src,stride,c,k)-origin)*det
            ;; Permit f64 arithmetic roundoff only, not f32 attribute error.
            if !(abs(actual-u-w)<=1e-12*(abs(actual)+abs(u)+abs(w))) { return false }
         }
         k+=1
      }
      j+=1
   }
   true
}

fn _pivot(ptr src,int stride,ptr ix,int n,int v,ptr ring,int rn,ptr normal,bool material_safe) int {
   if !_normal(src,stride,v,int(load32(ring,0)),int(load32(ring,4)),normal) { return -1 }
   if material_safe && !_material_fan(src,stride,v,ring,rn,normal) { return -1 }
   mut int i=0
   while i<rn {
      def int a=int(load32(ring,i*4))
      def int b=int(load32(ring,((i+1)%rn)*4))
      if !(_dot_normal(src,stride,v,a,b,normal)>1e-20) { return -1 }
      ;; Every projected vertex must lie in the same half-plane of every
      ;; boundary edge. Checking only successive turns admits star polygons.
      mut int j=0
      while j<rn {
         def int c=int(load32(ring,j*4))
         if c!=a && c!=b && _dot_normal(src,stride,a,b,c,normal)<-1e-20 { return -1 }
         j+=1
      }
      i+=1
   }
   mut int best=-1
   mut f64 distance=1e60
   i=0
   while i<rn {
      def int dst=int(load32(ring,i*4))
      def f64 d=_distance(src,stride,v,dst)
      if d<distance {
         mut bool valid=true
         mut int j=0
         while j<rn {
            def int a=int(load32(ring,j*4))
            def int b=int(load32(ring,((j+1)%rn)*4))
            if a!=dst && b!=dst && !(_dot_normal(src,stride,dst,a,b,normal)>1e-20) { valid=false break }
            j+=1
         }
         if valid && _link(ix,n,v,ring,rn,i) { distance=d best=dst }
      }
      i+=1
   }
   best
}

fn _collapse(ptr ix,int n,int from,int to) int {
   mut int i=0
   mut int w=0
   while i<n {
      def int ra=int(load32(ix,4*i))
      def int rb=int(load32(ix,4*i+4))
      def int rc=int(load32(ix,4*i+8))
      def int a=ra==from ? to : ra
      def int b=rb==from ? to : rb
      def int c=rc==from ? to : rc
      if a!=b && b!=c && a!=c {
         store32(ix,a,4*w) store32(ix,b,4*w+4) store32(ix,c,4*w+8)
         w+=3
      }
      i+=3
   }
   w
}

;; minmax records contain first/last occurrence in the ORIGINAL stream.
;; A source vertex shared with ANY outside region is never removed, even
;; if the neighbor is drawn from a different hierarchy level. Local
;; closed-ring checks also lock open edges, split seams and boundaries.
fn _simplify(ptr src,int stride,ptr ix,int n,int first,int count,ptr minmax,ptr scratch,int vcnt,bool material_safe) int {
   def ptr seen=scratch
   def ptr errors=ptr_add(seen,vcnt*8)
   def ptr candidates=ptr_add(errors,vcnt*8)
   def ptr edges=ptr_add(candidates,(n*4+7)&~7)
   def ptr ring=ptr_add(edges,_max_fan*8)
   def ptr normal=ptr_add(ring,_max_fan*4)
   memset(seen,0,vcnt*16)
   mut int nc=0
   mut int i=0
   while i<n {
      def int v=int(load32(ix,4*i))
      if load32(seen,v*8)==0 {
         store32(seen,1,v*8)
         if int(load32(minmax,v*8))>=first && int(load32(minmax,v*8+4))<first+count {
            store32(candidates,v,nc*4)
            nc+=1
         }
      }
      i+=1
   }
   mut int live=n
   def int target=(n/12)*9
   mut f64 bound=0.0
   i=0
   while i<nc && live>target && live>12 {
      def int v=int(load32(candidates,4*i))
      def int rn=_ring(ix,live,v,edges,ring)
      if rn>=3 {
         def int dst=_pivot(src,stride,ix,live,v,ring,rn,normal,material_safe)
         if dst>=0 {
            def f64 d=_distance(src,stride,v,dst)+load64_f64(errors,v*8)
            def f64 old=load64_f64(errors,dst*8)
            def f64 e=max(old,d)
            store64_f64(errors,e,dst*8)
            bound=max(bound,e)
            live=_collapse(ix,live,v,dst)
         }
      }
      i+=1
   }
   store64_f64(scratch,bound,0)
   live
}

fn _bounds(ptr node,ptr src,int stride,ptr ix,int first,int n) bool {
   def int v=int(load32(ix,first*4))
   mut int axis=0
   while axis<3 {
      mut f64 lo=_pos(src,stride,v,axis)
      mut f64 hi=lo
      mut int i=1
      while i<n {
         def f64 x=_pos(src,stride,int(load32(ix,(first+i)*4)),axis)
         if !(abs(x)<=1e20) { return false }
         lo=min(lo,x) hi=max(hi,x)
         i+=1
      }
      if !(abs(lo)<=1e20 && abs(hi)<=1e20) { return false }
      store32_f32(node,lo,40+axis*4)
      store32_f32(node,hi,52+axis*4)
      axis+=1
   }
   true
}

fn _init_node(ptr p,int id,int first,int n,int child,int child_n,int source,int source_n,int level,f64 err,int cluster) {
   def ptr r=_node(p,id)
   store32(r,first,0) store32(r,n,4)
   store32(r,child,8) store32(r,child_n,12)
   store32(r,source,16) store32(r,source_n,20)
   store32(r,level,24) store64_f64(r,err,32)
   store32(r,cluster,64)
   store32(r,(n+_leaf_triangles*3-1)/(_leaf_triangles*3),68)
}

;; Validate oriented manifold edge incidence once, before any reduction.
;; Open edges are allowed (and locked by the closed-fan requirement).
;; Nonmanifold edges or duplicate directed edges fail open to original
;; indexed geometry rather than attempting an ambiguous collapse.
fn _valid_edges(ptr ix,int icnt,int vcnt) bool {
   mut int capacity=1
   while capacity<icnt*2 { capacity*=2 }
   def ptr table=zalloc(capacity*8)
   if !table { return false }
   defer { free(table) }
   mut int i=0
   while i<icnt {
      mut int e=0
      while e<3 {
         def int a=load32(ix,(i+e)*4)
         def int b=load32(ix,(i+(e+1)%3)*4)
         if a==b { return false }
         def int key=min(a,b)*vcnt+max(a,b)+1
         def int bit=a<b ? 1 : 2
         mut int slot=(key*2654435761)&(capacity-1)
         while true {
            def int stored=load32(table,slot*8)
            if stored==0 {
               store32(table,key,slot*8)
               store32(table,bit,slot*8+4)
               break
            }
            if stored==key {
               def int state=load32(table,slot*8+4)
               if (state&bit)!=0 { return false }
               store32(table,state|bit,slot*8+4)
               break
            }
            slot=(slot+1)&(capacity-1)
         }
         e+=1
      }
      i+=3
   }
   true
}

fn build(ptr src,int vcnt,int stride,ptr input,int icnt,bool wide=false,int levels=4,bool material_safe=false) ptr {
   "Build a bounded static cluster DAG. Returns zero on invalid inputs or if no useful simplification was found."
   if !src || !input || stride<12 || stride>4096 || (material_safe && stride!=64) || vcnt<3 || vcnt>32768 ||
   icnt<6 || icnt>24576 || icnt%3!=0 || levels<2 || levels>8 { return 0 }
   def int leaves=(icnt+_leaf_triangles*3-1)/(_leaf_triangles*3)
   if leaves<2 { return 0 }
   def int cap=2*leaves+levels
   def int index_off=_header+cap*_record
   def int cut_off=index_off+icnt*levels*4
   def int matrix_off=(cut_off+cap*4+7)&~7
   def ptr p=zalloc(matrix_off+256)
   if !p { return 0 }
   def ptr minmax=zalloc(vcnt*8)
   def ptr scratch=zalloc(vcnt*16+icnt*4+_max_fan*12+32)
   if !minmax || !scratch { if minmax { free(minmax) } if scratch { free(scratch) } free(p) return 0 }
   defer { free(minmax,scratch) }
   store32(p,index_off,16) store32(p,cut_off,20) store32(p,icnt,24)
   store32(p,matrix_off,36)
   def ptr ix=indices(p)
   mut int i=0
   while i<vcnt { store32(minmax,icnt,i*8) i+=1 }
   i=0
   while i<icnt {
      def int v=wide ? int(load32(input,i*4)) : int(load16(input,i*2))
      if v<0 || v>=vcnt { free(p) return 0 }
      store32(ix,v,i*4)
      if int(load32(minmax,v*8))==icnt { store32(minmax,i,v*8) }
      store32(minmax,i,v*8+4)
      i+=1
   }
   if !_valid_edges(ix,icnt,vcnt) { free(p) return 0 }
   ;; Degenerate source faces are not safe inputs to topology reduction.
   i=0
   while i<icnt {
      def int a=int(load32(ix,4*i))
      def int b=int(load32(ix,4*i+4))
      def int c=int(load32(ix,4*i+8))
      if a==b || a==c || b==c || !_normal(src,stride,a,b,c,scratch) { free(p) return 0 }
      i+=3
   }
   i=0
   mut int nc=0
   mut int cluster=0
   while nc<leaves {
      def int n=min(icnt-i,_leaf_triangles*3)
      _init_node(p,nc,i,n,0,0,i,n,0,0.0,cluster)
      if !_bounds(_node(p,nc),src,stride,ix,i,n) { free(p) return 0 }
      i+=n nc+=1 cluster+=1
   }
   mut int level=1
   mut int first=0
   mut int prev_n=leaves
   mut int used=icnt
   mut bool reduced=false
   while level<levels && prev_n>1 {
      def int next_first=nc
      mut int j=0
      while j<prev_n {
         def int child=first+j
         def int child_n=min(2,prev_n-j)
         def int sf=node_source_first(p,child)
         mut int sn=0
         mut int n=0
         mut f64 err=0.0
         mut int k=0
         while k<child_n {
            def int cn=node_indices(p,child+k)
            memcpy(ptr_add(ix,(used+n)*4),ptr_add(ix,node_first(p,child+k)*4),cn*4)
            n+=cn
            sn+=node_source_count(p,child+k)
            err=max(err,node_error(p,child+k))
            k+=1
         }
         mut int simple=n
         ;; Bound preprocessing cost. Larger groups retain exact child
         ;; geometry but still serve as a valid replacement/root group.
         if child_n>1 && n<=3072 {
            simple=_simplify(src,stride,ptr_add(ix,used*4),n,sf,sn,minmax,scratch,vcnt,material_safe)
            err+=load64_f64(scratch,0)
            if simple<n { reduced=true }
         }
         if nc>=cap || simple<3 || used+simple>icnt*levels { free(p) return 0 }
         _init_node(p,nc,used,simple,child,child_n,sf,sn,level,err,cluster)
         if !_bounds(_node(p,nc),src,stride,ix,sf,sn) { free(p) return 0 }
         cluster+=node_cluster_count(p,nc)
         used+=simple nc+=1 j+=child_n
      }
      first=next_first prev_n=nc-next_first level+=1
   }
   if !reduced { free(p) return 0 }
   store32(p,nc,0) store32(p,used,4) store32(p,first,8) store32(p,prev_n,12)
   p
}

fn _matrix(ptr out,list vp,list model) bool {
   def int a=vp.len==18 ? 2 : 0
   def int b=model.len==18 ? 2 : 0
   if vp.len-a!=16 || model.len-b!=16 { return false }
   mut int col=0
   while col<4 {
      mut int row=0
      while row<4 {
         mut f64 s=0.0
         mut f64 magnitude=0.0
         mut int k=0
         while k<4 {
            def f64 product=float(vp[a+4*k+row])*float(model[b+4*col+k])
            s+=product
            magnitude+=abs(product)
            k+=1
         }
         if !(magnitude<1e30) { return false }
         store64_f64(out,s,(col*4+row)*8)
         store64_f64(out,magnitude,128+(col*4+row)*8)
         row+=1
      }
      col+=1
   }
   true
}

fn _matrix_f32(ptr out,any vp,any model) bool {
   if !vp || !model { return false }
   mut int col=0
   while col<4 {
      mut int row=0
      while row<4 {
         mut f64 s=0.0
         mut f64 magnitude=0.0
         mut int k=0
         while k<4 {
            def f64 a=load32_f32(vp,(4*k+row)*4)
            def f64 b=load32_f32(model,(4*col+k)*4)
            def f64 product=a*b
            s+=product magnitude+=abs(product)
            k+=1
         }
         if !(magnitude<1e30) { return false }
         store64_f64(out,s,(col*4+row)*8)
         store64_f64(out,magnitude,128+(col*4+row)*8)
         row+=1
      }
      col+=1
   }
   true
}

fn _row(ptr matrix,int row,int col) f64 { load64_f64(matrix,(col*4+row)*8) }

fn _clip(ptr matrix,int row,f64 x,f64 y,f64 z) f64 {
   _row(matrix,row,0)*x+_row(matrix,row,1)*y+_row(matrix,row,2)*z+_row(matrix,row,3)
}

fn _norm_bound(ptr matrix,int row) f64 {
   abs(_row(matrix,row,0))+abs(_row(matrix,row,1))+abs(_row(matrix,row,2))
}

fn _roundoff(ptr node,ptr matrix,int row) f64 {
   ;; Two float32 matvecs in the vertex shader. Sum of absolute products
   ;; before cancellation, times a conservative gamma for both operations.
   def f64 x=max(abs(load32_f32(node,40)),abs(load32_f32(node,52)))
   def f64 y=max(abs(load32_f32(node,44)),abs(load32_f32(node,56)))
   def f64 z=max(abs(load32_f32(node,48)),abs(load32_f32(node,60)))
   def int off=128+row*8
   0.000002*(load64_f64(matrix,off)*x+load64_f64(matrix,off+32)*y+
      load64_f64(matrix,off+64)*z+load64_f64(matrix,off+96))+1e-30
}

fn _projected(ptr node,ptr matrix,f64 width,f64 height) f64 {
   def f64 error=load64_f64(node,32)
   if error==0.0 { return 0.0 }
   mut f64 minw=1e60
   mut f64 maxx=0.0
   mut f64 maxy=0.0
   def f64 ex=_roundoff(node,matrix,0)
   def f64 ey=_roundoff(node,matrix,1)
   def f64 ez=_roundoff(node,matrix,2)
   def f64 ew=_roundoff(node,matrix,3)
   mut int c=0
   while c<8 {
      def f64 x=load32_f32(node,(c&1)!=0 ? 52 : 40)
      def f64 y=load32_f32(node,(c&2)!=0 ? 56 : 44)
      def f64 z=load32_f32(node,(c&4)!=0 ? 60 : 48)
      def f64 w=_clip(matrix,3,x,y,z)
      def f64 depth=_clip(matrix,2,x,y,z)
      ;; Do not approximate geometry crossing the eye, near or far plane.
      if !(w-ew>1e-8 && depth>ez && w-depth>ew+ez) { return 1e60 }
      minw=min(minw,w)
      maxx=max(maxx,abs(_clip(matrix,0,x,y,z)))
      maxy=max(maxy,abs(_clip(matrix,1,x,y,z)))
      c+=1
   }
   ;; Bound the projective derivative over the whole source AABB. Both
   ;; surfaces use original endpoints, hence their convex combinations
   ;; stay inside this AABB. L1 row norms upper-bound Euclidean norms.
   def f64 wn=_norm_bound(matrix,3)
   minw-=ew
   def f64 dw=error*wn+2.0*ew
   def f64 dx=(error*_norm_bound(matrix,0)+2.0*ex+(maxx+ex)/minw*dw)/minw*width*0.5
   def f64 dy=(error*_norm_bound(matrix,1)+2.0*ey+(maxy+ey)/minw*dw)/minw*height*0.5
   def f64 result=dx+dy
   result>=0.0 && result<1e60 ? result : 1e60
}

fn _matrix_scratch(ptr p) ptr {
   ptr_add(p,int(load32(p,36)))
}

fn projected_error(ptr p,int id,list vp,list model,f64 width,f64 height) f64 {
   if !p || id<0 || id>=node_count(p) || !(width>0.0 && height>0.0) { return 1e60 }
   def ptr mat=_matrix_scratch(p)
   if !_matrix(mat,vp,model) { return 1e60 }
   _projected(_node(p,id),mat,width,height)
}

fn _select(ptr p,int n,ptr matrix,f64 width,f64 height,f64 budget,int written) int {
   def ptr node=_node(p,n)
   def int children=node_child_count(p,n)
   if children==0 || _projected(node,matrix,width,height)<=budget {
      store32(p,n,int(load32(p,20))+written*4)
      store32(p,int(load32(p,32))+node_indices(p,n),32)
      return written+1
   }
   mut int j=0
   mut int out=written
   while j<children {
      out=_select(p,node_child_first(p,n)+j,matrix,width,height,budget,out)
      j+=1
   }
   out
}

fn _select_ready(ptr p,ptr mat,f64 width,f64 height,f64 budget) int {
   mut int written=0
   mut int i=0
   while i<root_count(p) {
      written=_select(p,root_first(p)+i,mat,width,height,budget,written)
      i+=1
   }
   store32(p,written,28)
   written
}

fn select_cut(ptr p,list vp,list model,f64 width,f64 height,f64 budget) int {
   "Choose atomic replacement groups against a screen-space pixel bound. No frame-time allocations. Negative means use original indexed geometry."
   if !p { return -1 }
   store32(p,0,28) store32(p,0,32)
   if !(width>0.0 && height>0.0 && budget>=0.0 && budget<1e30) { return -1 }
   def ptr mat=_matrix_scratch(p)
   if !_matrix(mat,vp,model) { return -1 }
   _select_ready(p,mat,width,height,budget)
}

fn select_cut_f32(ptr p,any vp,any model,f64 width,f64 height,f64 budget) int {
   "Select using the actual float32 matrices sent to the Vulkan vertex shader."
   if !p { return -1 }
   store32(p,0,28) store32(p,0,32)
   if !(width>0.0 && height>0.0 && budget>=0.0 && budget<1e30) { return -1 }
   def ptr mat=_matrix_scratch(p)
   if !_matrix_f32(mat,vp,model) { return -1 }
   _select_ready(p,mat,width,height,budget)
}

;; Discrete LOD for big static parts (the museum scans: Bunny 69k, Dragon
;; 91k triangles). simplify_sloppy is a quadric-weighted vertex clustering
;; (meshoptimizer's "sloppy" mode): it snaps vertices to a grid, keeps per
;; cell the ORIGINAL vertex with the least plane error, and drops collapsed
;; triangles. Kept vertices are original ones, so the part's vertex buffer
;; and every attribute stay valid; only a new index list is produced.
;; Linear time per try; the grid is binary searched for the target count.

fn _cell_ids(ptr src,int vcnt,int stride,ptr cells,f64 lx,f64 ly,f64 lz,f64 inv,int g) {
   mut int v=0
   def int gm=g-1
   while v<vcnt {
      def int ix=clamp(int((load32_f32(src,v*stride)-lx)*inv),0,gm)
      def int iy=clamp(int((load32_f32(src,v*stride+4)-ly)*inv),0,gm)
      def int iz=clamp(int((load32_f32(src,v*stride+8)-lz)*inv),0,gm)
      store64(cells,(ix*g+iy)*g+iz,v*8)
      v+=1
   }
}

fn _ix(ptr input,bool wide,int i) int { wide ? int(load32(input,i*4)) : int(load16(input,i*2)) }

fn _kept(ptr input,bool wide,int icnt,ptr cells) int {
   mut int n=0
   mut int i=0
   while i<icnt {
      def int a=load64(cells,_ix(input,wide,i)*8)
      def int b=load64(cells,_ix(input,wide,i+1)*8)
      def int c=load64(cells,_ix(input,wide,i+2)*8)
      if a!=b && b!=c && a!=c { n+=3 }
      i+=3
   }
   n
}

@inline
fn _quad_add(ptr q,f64 area,f64 nx,f64 ny,f64 nz,f64 d) {
   store64_f64(q,load64_f64(q,0)+area*nx*nx,0)
   store64_f64(q,load64_f64(q,8)+area*nx*ny,8)
   store64_f64(q,load64_f64(q,16)+area*nx*nz,16)
   store64_f64(q,load64_f64(q,24)+area*nx*d,24)
   store64_f64(q,load64_f64(q,32)+area*ny*ny,32)
   store64_f64(q,load64_f64(q,40)+area*ny*nz,40)
   store64_f64(q,load64_f64(q,48)+area*ny*d,48)
   store64_f64(q,load64_f64(q,56)+area*nz*nz,56)
   store64_f64(q,load64_f64(q,64)+area*nz*d,64)
   store64_f64(q,load64_f64(q,72)+area*d*d,72)
}

fn simplify_sloppy(ptr src,int vcnt,int stride,ptr input,int icnt,bool wide,int target,ptr out) f64 {
   "Write at most icnt u32 indices to out, about target of them, reusing original vertices. Returns the grid cell size (geometric error, model units) and stores the index count at out-8 as i64; zero if nothing useful."
   if !src || !input || !out || vcnt<3 || icnt<3 || icnt%3!=0 || stride<12 || target<3 { return 0.0 }
   mut f64 lx=1e30,ly=1e30,lz=1e30,hx=-1e30,hy=-1e30,hz=-1e30
   mut int v=0
   while v<vcnt {
      def f64 x=load32_f32(src,v*stride),y=load32_f32(src,v*stride+4),z=load32_f32(src,v*stride+8)
      lx=min(lx,x) ly=min(ly,y) lz=min(lz,z) hx=max(hx,x) hy=max(hy,y) hz=max(hz,z)
      v+=1
   }
   def f64 ext=max(hx-lx,max(hy-ly,hz-lz))
   if !(ext>0.0 && ext<1e20) { return 0.0 }
   def ptr cells=zalloc(vcnt*8)
   if !cells { return 0.0 }
   defer { free(cells) }
   ;; Largest grid whose kept count stays within the target.
   mut int lo=2,hi=1024,best=0
   while lo<=hi {
      def int g=(lo+hi)/2
      _cell_ids(src,vcnt,stride,cells,lx,ly,lz,float(g)/ext*0.99999,g)
      if _kept(input,wide,icnt,cells)<=target { best=g lo=g+1 } else { hi=g-1 }
   }
   if best<2 { return 0.0 }
   _cell_ids(src,vcnt,stride,cells,lx,ly,lz,float(best)/ext*0.99999,best)
   ;; Cell -> slot through an open-addressed table, then one area-weighted
   ;; plane quadric (10 terms) per slot from the surviving triangles.
   mut int cap=16
   while cap<vcnt*2 { cap*=2 }
   def ptr table=zalloc(cap*16)
   def ptr slot=zalloc(vcnt*8)
   def ptr quad=zalloc(vcnt*80)
   def ptr pick=zalloc(vcnt*16)
   defer { free(table) free(slot) free(quad) free(pick) }
   if !table || !slot || !quad || !pick { return 0.0 }
   mut int slots=0
   v=0
   while v<vcnt {
      def int key=load64(cells,v*8)+1
      mut int h=(key*2654435761)&(cap-1)
      while true {
         def int k=load64(table,h*16)
         if k==0 { store64(table,key,h*16) store64(table,slots,h*16+8) store64(slot,slots,v*8) slots+=1 break }
         if k==key { store64(slot,load64(table,h*16+8),v*8) break }
         h=(h+1)&(cap-1)
      }
      v+=1
   }
   mut int i=0
   while i<icnt {
      def int a=_ix(input,wide,i),b=_ix(input,wide,i+1),c=_ix(input,wide,i+2)
      def f64 ax=load32_f32(src,a*stride),ay=load32_f32(src,a*stride+4),az=load32_f32(src,a*stride+8)
      def f64 ux=load32_f32(src,b*stride)-ax,uy=load32_f32(src,b*stride+4)-ay,uz=load32_f32(src,b*stride+8)-az
      def f64 wx=load32_f32(src,c*stride)-ax,wy=load32_f32(src,c*stride+4)-ay,wz=load32_f32(src,c*stride+8)-az
      mut f64 nx=uy*wz-uz*wy,ny=uz*wx-ux*wz,nz=ux*wy-uy*wx
      def f64 l=sqrt(nx*nx+ny*ny+nz*nz)
      if l>1e-30 {
         def f64 area=l*0.5
         nx/=l ny/=l nz/=l
         def f64 d=-(nx*ax+ny*ay+nz*az)
         _quad_add(ptr_add(quad,int(load64(slot,a*8))*80),area,nx,ny,nz,d)
         _quad_add(ptr_add(quad,int(load64(slot,b*8))*80),area,nx,ny,nz,d)
         _quad_add(ptr_add(quad,int(load64(slot,c*8))*80),area,nx,ny,nz,d)
      }
      i+=3
   }
   ;; Representative per slot: the member vertex with the least error.
   i=0
   while i<slots { store64(pick,-1,i*16) i+=1 }
   v=0
   while v<vcnt {
      def int s=load64(slot,v*8)
      def ptr q=ptr_add(quad,s*80)
      def f64 x=load32_f32(src,v*stride),y=load32_f32(src,v*stride+4),z=load32_f32(src,v*stride+8)
      def f64 e=load64_f64(q,0)*x*x+2.0*load64_f64(q,8)*x*y+2.0*load64_f64(q,16)*x*z+2.0*load64_f64(q,24)*x+
         load64_f64(q,32)*y*y+2.0*load64_f64(q,40)*y*z+2.0*load64_f64(q,48)*y+
         load64_f64(q,56)*z*z+2.0*load64_f64(q,64)*z+load64_f64(q,72)
      if load64(pick,s*16)<0 || e<load64_f64(pick,s*16+8) { store64(pick,v,s*16) store64_f64(pick,e,s*16+8) }
      v+=1
   }
   mut int n=0
   i=0
   while i<icnt {
      def int a=load64(pick,load64(slot,_ix(input,wide,i)*8)*16)
      def int b=load64(pick,load64(slot,_ix(input,wide,i+1)*8)*16)
      def int c=load64(pick,load64(slot,_ix(input,wide,i+2)*8)*16)
      if a!=b && b!=c && a!=c { store32(out,a,n*4) store32(out,b,n*4+4) store32(out,c,n*4+8) n+=3 }
      i+=3
   }
   store64(out,n,-8)
   ext/float(best)
}

fn lod_pixels(any vp,any model,f64 cx,f64 cy,f64 cz,f64 err,f64 height) f64 {
   "Screen pixels covered by a model-space error err at model-space point (cx,cy,cz), from the f32 column-major VP and model matrices sent to the shader."
   if !vp || !model || !(height>0.0) { return 1e30 }
   def f64 wx=load32_f32(model,0)*cx+load32_f32(model,16)*cy+load32_f32(model,32)*cz+load32_f32(model,48)
   def f64 wy=load32_f32(model,4)*cx+load32_f32(model,20)*cy+load32_f32(model,36)*cz+load32_f32(model,52)
   def f64 wz=load32_f32(model,8)*cx+load32_f32(model,24)*cy+load32_f32(model,40)*cz+load32_f32(model,56)
   def f64 w=load32_f32(vp,12)*wx+load32_f32(vp,28)*wy+load32_f32(vp,44)*wz+load32_f32(vp,60)
   if !(w>1e-4) { return 1e30 }
   def f64 sx=load32_f32(model,0),sy=load32_f32(model,4),sz=load32_f32(model,8)
   def f64 scale=sqrt(sx*sx+sy*sy+sz*sz)
   def f64 p0=load32_f32(vp,4),p1=load32_f32(vp,20),p2=load32_f32(vp,36)
   err*scale*sqrt(p0*p0+p1*p1+p2*p2)*height*0.5/w
}
