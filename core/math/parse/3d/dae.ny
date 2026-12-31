;; Keywords: 3d dae collada model parse xml
;; Native COLLADA (.dae) loader for basic static triangle/polylist meshes.
;; Reference: https://en.wikipedia.org/wiki/COLLADA
;; References:
;; - core.math.parse.3d
;; - core.math.parse
module core.math.parse.3d.dae(parse_dae_bytes, load_dae)
use core
use core.str as str
use core.math.parse.data.xml as xml
use core.os (file_read)

def DAE_MAX_CORNERS = 3000000

fn _local_name(str name) str {
   def i = str.find(name, ":")
   i > 0 ? str._substr(name, i + 1, name.len) : name
}

fn _children_named(any node, str name) list {
   mut out = []
   if !is_dict(node) { return out }
   def kids = node.get("children", [])
   for ch in kids {
      if is_dict(ch) && _local_name(to_str(ch.get("name", ""))) == name { out = out.append(ch) }
   }
   out
}

fn _first_child(any node, str name) any {
   if !is_dict(node) { return 0 }
   for ch in node.get("children", []) {
      if is_dict(ch) && _local_name(to_str(ch.get("name", ""))) == name { return ch }
   }
   0
}

fn _collect(any node, str name, list out) list {
   if !is_dict(node) { return out }
   if _local_name(to_str(node.get("name", ""))) == name { out = out.append(node) }
   for ch in node.get("children", []) {
      if is_dict(ch) { out = _collect(ch, name, out) }
   }
   out
}

fn _numbers(any node, str child_name) list {
   def ch = _first_child(node, child_name)
   if !is_dict(ch) { return [] }
   def text = str.strip(to_str(ch.get("text", "")))
   if text.len == 0 { return [] }
   mut clean = str.str_replace(text, "\r", " ")
   clean = str.str_replace(clean, "\n", " ")
   clean = str.str_replace(clean, "\t", " ")
   mut out = []
   for tok in str.split_words(clean) { out = out.append(str.atof(tok)) }
   out
}

fn _ints(any node, str child_name) list {
   def nums = _numbers(node, child_name)
   mut out = []
   for n in nums { out = out.append(int(n)) }
   out
}

fn _source_map(any mesh) dict {
   "Map source ids to {data, stride} from a COLLADA mesh node."
   mut out = {}
   for src in _children_named(mesh, "source") {
      def id = to_str(src.get("attr", {}).get("id", ""))
      if id.len == 0 { continue }
      mut stride = 0
      def tc = _first_child(src, "technique_common")
      if is_dict(tc) {
         def acc = _first_child(tc, "accessor")
         if is_dict(acc) {
            stride = int(str.to_fixed(0.0, 0)) + 0
            def st = to_str(acc.get("attr", {}).get("stride", ""))
            if st.len > 0 { stride = str.atoi(st) }
         }
      }
      def data = _numbers(src, "float_array")
      out[id] = {"data": data, "stride": stride}
   }
   out
}

fn _source_ref(str raw) str {
   raw.len > 0 && str.startswith(raw, "#") ? str._substr(raw, 1, raw.len) : raw
}

fn _vertices_position_source(any mesh, any verts) str {
   if is_dict(verts) {
      for inp in _children_named(verts, "input") {
         if to_str(inp.get("attr", {}).get("semantic", "")) == "POSITION" {
            return _source_ref(to_str(inp.get("attr", {}).get("source", "")))
         }
      }
   }
   ;; Fallback: the first source in the mesh.
   def srcs = _children_named(mesh, "source")
   if srcs.len > 0 { return to_str(srcs[0].get("attr", {}).get("id", "")) }
   ""
}

fn _parse_geom(any geometry, list out) {
   def mesh = _first_child(geometry, "mesh")
   if !is_dict(mesh) { return }
   def sources = _source_map(mesh)
   def verts = _first_child(mesh, "vertices")
   def pos_id = _vertices_position_source(mesh, verts)
   if pos_id.len == 0 || !sources.contains(pos_id) { return }
   def pos_src = sources[pos_id]
   def pos_data = pos_src["data"]
   mut pos_stride = int(pos_src["stride"])
   if pos_stride <= 0 { pos_stride = 3 }
   if pos_data.len < 3 { return }
   for prim in mesh.get("children", []) {
      if !is_dict(prim) { continue }
      def kind = _local_name(to_str(prim.get("name", "")))
      if kind != "triangles" && kind != "polylist" { continue }
      def inputs = _children_named(prim, "input")
      if inputs.len == 0 { continue }
      mut stride = 1
      mut pos_off, norm_off, uv_off = -1, -1, -1
      mut normal_id, uv_id = "", ""
      for inp in inputs {
         def a = inp.get("attr", {})
         def sem = to_str(a.get("semantic", ""))
         def off = str.atoi(to_str(a.get("offset", "0")))
         if off + 1 > stride { stride = off + 1 }
         def sid = _source_ref(to_str(a.get("source", "")))
         if sem == "VERTEX" || sem == "POSITION" {
            pos_off = off
            ;; A VERTEX input may point to the vertices wrapper; resolve it.
            if sources.contains(sid) {
               pos_src = sources[sid]
               pos_data = pos_src["data"]
               mut st = int(pos_src["stride"])
               if st <= 0 { st = 3 }
               pos_stride = st
            } elif sid == to_str(verts.get("id", "")) {
               pos_id = _vertices_position_source(mesh, verts)
               if sources.contains(pos_id) {
                  pos_src = sources[pos_id]
                  pos_data = pos_src["data"]
                  mut st = int(pos_src["stride"])
                  if st <= 0 { st = 3 }
                  pos_stride = st
               }
            }
         } elif sem == "NORMAL" || sem == "TEXCOORD" {
            def usable = sources.contains(sid)
            if sem == "NORMAL" {
               if usable && norm_off < 0 { norm_off = off normal_id = sid }
            } else {
               if usable && uv_off < 0 { uv_off = off uv_id = sid }
            }
         }
      }
      if pos_off < 0 { continue }
      def p = _ints(prim, "p")
      if p.len < 2 { continue }
      def corners = p.len / stride
      if corners <= 0 { continue }
      mut tri_corners = []
      if kind == "triangles" {
         if corners % 3 != 0 { continue }
         tri_corners = _seq(corners)
      } else {
         def vc = _ints(prim, "vcount")
         mut at = 0
         mut poly = 0
         while poly < vc.len && at + 3 <= corners {
            def n = vc[poly]
            if n < 3 || at + n > corners { break }
            mut j = 1
            while j + 1 < n {
               tri_corners = tri_corners.append(at).append(at + j).append(at + j + 1)
               j += 1
            }
            at += n
            poly += 1
         }
      }
      def ns = norm_off >= 0 && sources.contains(normal_id) ? sources[normal_id] : 0
      def us = uv_off >= 0 && sources.contains(uv_id) ? sources[uv_id] : 0
      mut normals = ns != 0 ? ns["data"] : []
      mut uvs = us != 0 ? us["data"] : []
      mut nstride = ns != 0 ? int(ns["stride"]) : 0
      mut ustride = us != 0 ? int(us["stride"]) : 0
      if ns != 0 && nstride <= 0 { nstride = 3 }
      if us != 0 && ustride <= 0 { ustride = 2 }
      def base = out[0].len
      def corners_done = out[3].len
      mut emitted = 0
      for corner in tri_corners {
         def ci = int(corner)
         def base_idx = ci * stride
         if base_idx + pos_off >= p.len { break }
         def vi = int(p[base_idx + pos_off])
         def po = vi * pos_stride
         if po + 2 >= pos_data.len { break }
         def px, py, pz = float(pos_data[po]), float(pos_data[po + 1]), float(pos_data[po + 2])
         mut nx, ny, nz = 0.0, 1.0, 0.0
         if ns != 0 && norm_off >= 0 && base_idx + norm_off < p.len {
            def ni = int(p[base_idx + norm_off])
            def no = ni * nstride
            if no + 2 < normals.len {
               nx = float(normals[no])
               ny = float(normals[no + 1])
               nz = float(normals[no + 2])
            }
         }
         def l = sqrt(nx * nx + ny * ny + nz * nz)
         if l > 1e-12 { nx = nx / l ny = ny / l nz = nz / l } else { nx = 0.0 ny = 1.0 nz = 0.0 }
         mut u, v = 0.0, 0.0
         if us != 0 && uv_off >= 0 && base_idx + uv_off < p.len {
            def ui = int(p[base_idx + uv_off])
            def uo = ui * ustride
            if uo + 1 < uvs.len {
               u = float(uvs[uo])
               v = 1.0 - float(uvs[uo + 1])
            }
         }
         out[0] = out[0].append(px).append(py).append(pz)
         out[1] = out[1].append(nx).append(ny).append(nz)
         out[2] = out[2].append(u).append(v)
         emitted += 1
      }
      if emitted > 0 && emitted % 3 == 0 {
         mut k = 0
         while k < emitted {
            out[3] = out[3].append(base + k)
            k += 1
         }
      } else if emitted > 0 {
         ;; Drop a partial triangle's vertices from all streams.
         def keep_verts = out[0].len / 3 - (emitted % 3)
         mut j = 0
         mut pp, nn, uu = [], [], []
         while j < keep_verts * 3 {
            pp = pp.append(out[0][j])
            nn = nn.append(out[1][j])
            j += 1
         }
         j = 0
         while j < keep_verts * 2 {
            uu = uu.append(out[2][j])
            j += 1
         }
         out[0] = pp
         out[1] = nn
         out[2] = uu
      }
      if out[3].len < corners_done { return }
      if out[0].len / 3 > DAE_MAX_CORNERS { return }
   }
}

fn _seq(int n) list {
   mut out = []
   mut i = 0
   while i < n {
      out = out.append(i)
      i += 1
   }
   out
}

fn parse_dae_bytes(any data) dict {
   "Parse a COLLADA file with basic static triangle/polylist geometry. Returns mesh dict or {}."
   if !is_str(data) { return {} }
   if data.len < 32 || data.len > 512 * 1024 * 1024 { return {} }
   def root = xml.parse(data)
   if !is_dict(root) { return {} }
   def geoms = _collect(root, "geometry", [])
   if geoms.len == 0 { return {} }
   mut out = [[], [], [], []]
   for g in geoms {
      _parse_geom(g, out)
      if out[0].len / 3 > DAE_MAX_CORNERS { break }
   }
   if out[0].len == 0 || out[3].len == 0 { return {} }
   {"positions": out[0], "normals": out[1], "uv": out[2], "indices": out[3], "materials": [{"name": "default", "color": [0.78, 0.78, 0.78]}]}
}

fn load_dae(str path) any {
   "Load a COLLADA .dae file from disk. Returns mesh dict or 0."
   def res = file_read(path)
   if is_err(res) { return 0 }
   def mesh = parse_dae_bytes(unwrap(res))
   mesh.len > 0 ? mesh : 0
}
