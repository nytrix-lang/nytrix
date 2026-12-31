;; Keywords: 3d fbx model parse binary ascii
;; Native FBX loader (binary versions 6100-7500+ and ASCII) for static meshes.
;; Supports control-point vertices, polygon triangulation, per-corner or
;; per-control-point normals/UVs, material slots, Lcl TRS and parent chains.
;; Reference: https://code.blender.org/2013/08/fbx-binary-file-format-specification/
;; References:
;; - core.math.parse.3d
;; - core.math.parse
module core.math.parse.3d.fbx(parse_fbx_bytes, load_fbx, is_fbx_binary)
use core
use core.str as str
use core.math.bin (u32le, u64le)
use core.math.parse.data.zlib as zlib
use core.os (file_read)

def FBX_MAX_FILE = 268435456
def FBX_MAX_VERTS = 3000000
def FBX_MAX_POLYGONS = 2000000

fn _slice(any src, int start, int count) str {
   if count <= 0 { return "" }
   def len_src = len(src)
   if start < 0 || start >= len_src || start + count > len_src { return "" }
   def out = malloc(count + 1)
   if !out { return "" }
   init_str(out, count)
   memcpy(out, ptr_add(src, start), count)
   store8(out, 0, count)
   out
}

fn _signed(int v, int bits) int {
   if bits == 8 {
      def x = v & 255
      return x >= 128 ? x - 256 : x
   }
   if bits == 16 {
      def x = v & 65535
      return x >= 32768 ? x - 65536 : x
   }
   def x = v & 4294967295
   x >= 2147483648 ? x - 4294967296 : x
}

fn is_fbx_binary(any data) bool {
   "True when the payload starts with the Kaydara FBX Binary signature."
   if (!is_str(data) && !is_bytes(data)) || data.len < 27 { return false }
   def sig = _slice(data, 0, 18)
   sig == "Kaydara FBX Binary"
}

fn _read_prop(any data, int p, int end) list {
   "Read one binary property at p. Returns [value, next_pos]."
   if p >= end { return [0, p] }
   def t = chr(load8(data, p))
   p += 1
   if t == "Y" {
      if p + 2 > end { return [0, end] }
      def v = _signed(load8(data, p) | (load8(data, p + 1) << 8), 16)
      return [v, p + 2]
   } elif t == "C" {
      if p + 1 > end { return [0, end] }
      return [load8(data, p) != 0, p + 1]
   } elif t == "I" {
      if p + 4 > end { return [0, end] }
      def v = _signed(load8(data, p) | (load8(data, p + 1) << 8) | (load8(data, p + 2) << 16) | (load8(data, p + 3) << 24), 32)
      return [v, p + 4]
   } elif t == "F" {
      if p + 4 > end { return [0.0, end] }
      return [float(load32_f32(data, p)), p + 4]
   } elif t == "D" {
      if p + 8 > end { return [0.0, end] }
      return [float(load64_f64(data, p)), p + 8]
   } elif t == "L" {
      if p + 8 > end { return [0, end] }
      return [int(u64le(data, p)), p + 8]
   } elif t == "S" || t == "R" {
      if p + 4 > end { return ["", end] }
      def n = u32le(data, p)
      p += 4
      if n < 0 || p + n > end { return ["", end] }
      def s = t == "S" ? _slice(data, p, n) : ""
      if t == "R" { s = _slice(data, p, n) }
      return [s, p + n]
   } elif t == "f" || t == "d" || t == "l" || t == "i" || t == "b" {
      if p + 12 > end { return [0, end] }
      def n = u32le(data, p)
      def enc = u32le(data, p + 4)
      def clen = u32le(data, p + 8)
      p += 12
      def esize = (t == "d" || t == "l") ? 8 : (t == "b" ? 1 : 4)
      def raw_len = n * esize
      if n < 0 || raw_len < 0 || raw_len > 536870912 { return [0, end] }
      mut raw = ""
      if enc == 1 {
         if clen < 0 || p + clen > end { return [0, end] }
         def comp = _slice(data, p, clen)
         p += clen
         raw = zlib.decompress_zlib_exact_silent(comp, raw_len)
         if raw.len != raw_len { return [0, end] }
      } else {
         if p + raw_len > end { return [0, end] }
         raw = _slice(data, p, raw_len)
         p += raw_len
      }
      return [{"t": t, "n": n, "s": raw}, p]
   }
   ;; Unknown scalar/container type: stop this property list safely.
   [0, end]
}

fn _read_binary_node(any data, int off, int limit, bool wide, int depth) list {
   "Returns [node_or_0, next_offset]."
   if depth > 64 { return [0, limit] }
   def hdr = wide ? 25 : 13
   if off + hdr > limit { return [0, limit] }
   mut end_off, nprops, plen = 0, 0, 0
   mut name_len = 0
   if wide {
      end_off = int(u64le(data, off))
      nprops = int(u64le(data, off + 8))
      plen = int(u64le(data, off + 16))
      name_len = load8(data, off + 24)
   } else {
      end_off = u32le(data, off)
      nprops = u32le(data, off + 4)
      plen = u32le(data, off + 8)
      name_len = load8(data, off + 12)
   }
   if end_off == 0 { return [0, off + hdr] }
   if end_off <= off || end_off > limit || name_len <= 0 || name_len > 255 || nprops < 0 || nprops > 100000 { return [0, limit] }
   def name_start = off + hdr
   if name_start + name_len > end_off { return [0, limit] }
   def name = _slice(data, name_start, name_len)
   mut p = name_start + name_len
   def props_end = p + plen
   if props_end > end_off || props_end < p { return [0, limit] }
   mut props = []
   mut pi = 0
   while pi < nprops && p < props_end {
      def got = _read_prop(data, p, props_end)
      props = props.append(got[0])
      p = int(got[1])
      pi += 1
   }
   p = props_end
   mut children = []
   while p + hdr <= end_off {
      def child = _read_binary_node(data, p, end_off, wide, depth + 1)
      def node = child[0]
      def next = int(child[1])
      if next <= p { break }
      if is_dict(node) { children = children.append(node) }
      p = next
   }
   [{"n": name, "p": props, "c": children}, end_off]
}

fn _parse_binary(any data) list {
   if data.len < 27 { return [] }
   def version = u32le(data, 23)
   def wide = version >= 7500
   def hdr = wide ? 25 : 13
   mut p = 27
   mut nodes = []
   while p + hdr <= data.len {
      def got = _read_binary_node(data, p, data.len, wide, 0)
      def node = got[0]
      def next = int(got[1])
      if next <= p { break }
      if is_dict(node) { nodes = nodes.append(node) }
      p = next
   }
   nodes
}

fn _ascii_tokens(str data) list {
   mut toks = []
   def n = data.len
   mut p = 0
   while p < n {
      def c = load8(data, p)
      if c == 59 {
         ;; ; comment to end of line
         while p < n && load8(data, p) != 10 { p += 1 }
         continue
      }
      if c == 10 || c == 13 {
         if c == 10 { toks = toks.append("\n") }
         p += 1
         continue
      }
      if c == 32 || c == 9 { p += 1 continue }
      if c == 123 || c == 125 || c == 58 || c == 44 {
         toks = toks.append(chr(c))
         p += 1
         continue
      }
      if c == 34 {
         def start = p + 1
         p += 1
         while p < n && load8(data, p) != 34 { p += 1 }
         toks = toks.append(_slice(data, start, p - start))
         if p < n { p += 1 }
         continue
      }
      def start = p
      while p < n {
         def d = load8(data, p)
         if d == 32 || d == 9 || d == 10 || d == 13 || d == 123 || d == 125 || d == 58 || d == 44 || d == 59 { break }
         p += 1
      }
      if p > start { toks = toks.append(_slice(data, start, p - start)) }
   }
   toks
}

fn _parse_ascii_block(list toks, int pos) list {
   "Returns [nodes, next_pos]."
   mut nodes = []
   mut i = pos
   while i < toks.len {
      def t = toks[i]
      if t == "\n" || t == "," || t == ":" {
         i += 1
         continue
      }
      if t == "}" { return [nodes, i + 1] }
      if t == "{" { i += 1 continue }
      def name = to_str(t)
      i += 1
      if i < toks.len && toks[i] == ":" { i += 1 }
      mut props = []
      mut children = []
      mut opened = false
      while i < toks.len {
         def v = toks[i]
         if v == "\n" {
            i += 1
            break
         }
         if v == "{" {
            i += 1
            opened = true
            def sub = _parse_ascii_block(toks, i)
            children = sub[0]
            i = int(sub[1])
            break
         }
         if v == "}" { break }
         if v != "," && v != ":" { props = props.append(v) }
         i += 1
      }
      nodes = nodes.append({"n": name, "p": props, "c": children})
      if !opened && i < toks.len && toks[i] == "}" { continue }
   }
   [nodes, i]
}

fn _parse_ascii(str data) list {
   def toks = _ascii_tokens(data)
   def parsed = _parse_ascii_block(toks, 0)
   parsed[0]
}

fn _find_child(any node, str name) any {
   if !is_dict(node) { return 0 }
   for ch in node.get("c", []) {
      if is_dict(ch) && to_str(ch.get("n", "")) == name { return ch }
   }
   0
}

fn _find_children(any node, str name) list {
   mut out = []
   if !is_dict(node) { return out }
   for ch in node.get("c", []) {
      if is_dict(ch) && to_str(ch.get("n", "")) == name { out = out.append(ch) }
   }
   out
}

fn _collect_nodes(list nodes, str name, list out, int depth=0) list {
   if depth > 24 { return out }
   for node in nodes {
      if !is_dict(node) { continue }
      if to_str(node.get("n", "")) == name { out = out.append(node) }
      out = _collect_nodes(node.get("c", []), name, out, depth + 1)
   }
   out
}

fn _top_node(list nodes, str name) any {
   def found = _collect_nodes(nodes, name, [], 0)
   found.len > 0 ? found[0] : 0
}

fn _pstr(any props, int idx) str {
   if !is_list(props) || idx < 0 || idx >= props.len { return "" }
   to_str(props[idx])
}

fn _pnum(any props, int idx) f64 {
   if !is_list(props) || idx < 0 || idx >= props.len { return 0.0 }
   def v = props[idx]
   if is_float(v) { return float(v) }
   if is_int(v) { return float(v) }
   if is_str(v) { return str.atof(v) }
   0.0
}

fn _pint(any props, int idx) int {
   if !is_list(props) || idx < 0 || idx >= props.len { return 0 }
   def v = props[idx]
   if is_int(v) { return int(v) }
   if is_float(v) { return int(v) }
   if is_str(v) { return str.atoi(v) }
   0
}

fn _array_raw(any data, any bin_prop, int i) f64 {
   def t = to_str(bin_prop.get("t", "d"))
   def s = bin_prop.get("s", "")
   if t == "d" { return float(load64_f64(s, i * 8)) }
   if t == "f" { return float(load32_f32(s, i * 4)) }
   if t == "i" { return float(_signed(load8(s, i * 4) | (load8(s, i * 4 + 1) << 8) | (load8(s, i * 4 + 2) << 16) | (load8(s, i * 4 + 3) << 24), 32)) }
   if t == "l" { return float(u64le(s, i * 8)) }
   if t == "b" { return float(load8(s, i) != 0 ? 1 : 0) }
   0.0
}

fn _node_array(any node, str child="") any {
   "Return a flat list of floats from a binary array property or an ASCII child node's `a` list."
   mut src = node
   if child.len > 0 { src = _find_child(node, child) }
   if !is_dict(src) { return [] }
   def props = src.get("p", [])
   if is_list(props) && props.len > 0 && is_dict(props[0]) {
      def bp = props[0]
      def n = int(bp.get("n", 0))
      if n < 0 || n > 80000000 { return [] }
      mut out = []
      mut i = 0
      while i < n {
         out = out.append(_array_raw(src, bp, i))
         i += 1
      }
      return out
   }
   ;; ASCII: values live in a child named `a`.
   mut an = src
   if to_str(src.get("n", "")) != "a" { an = _find_child(src, "a") }
   if !is_dict(an) { return [] }
   mut out = []
   for v in an.get("p", []) { out = out.append(str.atof(to_str(v))) }
   out
}

fn _array_len(any node, str child="") any {
   mut src = node
   if child.len > 0 { src = _find_child(node, child) }
   if !is_dict(src) { return [] }
   return _node_array(src)
}

fn _clean_name(str raw) str {
   def z = str.find(raw, chr(0))
   mut name = z >= 0 ? _slice(raw, 0, z) : raw
   def sep = str.find(name, "::")
   if sep >= 0 { name = str._substr(name, sep + 2, name.len) }
   str.strip(name)
}

fn _mat4_identity() list {
   [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
}

fn _mat4_mul(list a, list b) list {
   mut out = list(16)
   mut c = 0
   while c < 4 {
      mut r = 0
      while r < 4 {
         out[r * 4 + c] = a[r * 4] * b[c] + a[r * 4 + 1] * b[4 + c] + a[r * 4 + 2] * b[8 + c] + a[r * 4 + 3] * b[12 + c]
         r += 1
      }
      c += 1
   }
   out
}

fn _mat4_trs(list t, list r, list s) list {
   def rx, ry, rz = float(r[0]) * PI / 180.0, float(r[1]) * PI / 180.0, float(r[2]) * PI / 180.0
   def cx, sx, cy, sy, cz, sz = cos(rx), sin(rx), cos(ry), sin(ry), cos(rz), sin(rz)
   def r00, r01, r02 = cy * cz, -cy * sz, sy
   def r10, r11, r12 = sx * sy * cz + cx * sz, -sx * sy * sz + cx * cz, -sx * cy
   def r20, r21, r22 = -cx * sy * cz + sx * sz, cx * sy * sz + sx * cz, cx * cy
   def sxx, syy, szz = float(s[0]), float(s[1]), float(s[2])
   [r00 * sxx, r01 * syy, r02 * szz, float(t[0]),
      r10 * sxx, r11 * syy, r12 * szz, float(t[1]),
      r20 * sxx, r21 * syy, r22 * szz, float(t[2]),
      0.0, 0.0, 0.0, 1.0]
}

fn _read_trs(any node) dict {
   "Extract Lcl Translation/Rotation/Scaling from Properties70 or direct child nodes."
   mut t, r, s = [0.0, 0.0, 0.0], [0.0, 0.0, 0.0], [1.0, 1.0, 1.0]
   def p70 = _find_child(node, "Properties70")
   if is_dict(p70) {
      for p in _find_children(p70, "P") {
         def props = p.get("p", [])
         def key = _pstr(props, 0)
         mut vals = [_pnum(props, 4), _pnum(props, 5), _pnum(props, 6)]
         ;; Older or single-axis encodings.
         if props.len >= 8 && (_pnum(props, 4) != 0.0 || _pnum(props, 5) != 0.0 || _pnum(props, 6) != 0.0) {
            vals = [_pnum(props, 4), _pnum(props, 5), _pnum(props, 6)]
         }
         if key == "Lcl Translation" { t = vals }
         elif key == "Lcl Rotation" { r = vals }
         elif key == "Lcl Scaling" { s = vals }
      }
   }
   for key in ["Lcl Translation", "Lcl Rotation", "Lcl Scaling"] {
      def ch = _find_child(node, key)
      if is_dict(ch) {
         def props = ch.get("p", [])
         if props.len >= 3 {
            def vals = [_pnum(props, 0), _pnum(props, 1), _pnum(props, 2)]
            if key == "Lcl Translation" { t = vals }
            elif key == "Lcl Rotation" { r = vals }
            else { s = vals }
         }
      }
   }
   {"t": t, "r": r, "s": s}
}

fn _node_id(any node) int {
   def props = node.get("p", [])
   props.len > 0 ? _pint(props, 0) : 0
}

fn _node_name(any node, str fallback="Node") str {
   def props = node.get("p", [])
   if props.len < 2 { return fallback }
   def n = _clean_name(_pstr(props, 1))
   n.len > 0 ? n : fallback
}

fn _material_color(any node) list {
   def p70 = _find_child(node, "Properties70")
   if is_dict(p70) {
      for p in _find_children(p70, "P") {
         def props = p.get("p", [])
         def key = _pstr(props, 0)
         if key == "DiffuseColor" || key == "Diffuse" {
            return [min(1.0, max(0.0, _pnum(props, 4))), min(1.0, max(0.0, _pnum(props, 5))), min(1.0, max(0.0, _pnum(props, 6)))]
         }
      }
   }
   for key in ["DiffuseColor", "Diffuse"] {
      def ch = _find_child(node, key)
      if is_dict(ch) && ch.get("p", []).len >= 3 {
         def props = ch.get("p", [])
         return [min(1.0, max(0.0, _pnum(props, 0))), min(1.0, max(0.0, _pnum(props, 1))), min(1.0, max(0.0, _pnum(props, 2)))]
      }
   }
   [0.78, 0.78, 0.78]
}

fn _matrix_point(list m, f64 x, f64 y, f64 z) list {
   [m[0] * x + m[1] * y + m[2] * z + m[3],
      m[4] * x + m[5] * y + m[6] * z + m[7],
      m[8] * x + m[9] * y + m[10] * z + m[11]]
}

fn _matrix_normal(list m, f64 x, f64 y, f64 z) list {
   def nx, ny, nz = m[0] * x + m[1] * y + m[2] * z, m[4] * x + m[5] * y + m[6] * z, m[8] * x + m[9] * y + m[10] * z
   def l = sqrt(nx * nx + ny * ny + nz * nz)
   if l > 1e-12 { [nx / l, ny / l, nz / l] } else { [0.0, 1.0, 0.0] }
}

fn _face_normal(f64 ax, f64 ay, f64 az, f64 bx, f64 by, f64 bz, f64 cx, f64 cy, f64 cz) list {
   def ux, uy, uz = bx - ax, by - ay, bz - az
   def vx, vy, vz = cx - ax, cy - ay, cz - az
   def nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
   def l = sqrt(nx * nx + ny * ny + nz * nz)
   if l > 1e-12 { [nx / l, ny / l, nz / l] } else { [0.0, 1.0, 0.0] }
}

fn _layer_info(any geom, str layer_name, str data_name, str index_name) dict {
   mut out = {"on": false, "map": "", "ref": "Direct", "data": [], "index": []}
   def layer = _find_child(geom, layer_name)
   if !is_dict(layer) { return out }
   def map = _find_child(layer, "MappingInformationType")
   def ref = _find_child(layer, "ReferenceInformationType")
   def arr = _find_child(layer, data_name)
   if !is_dict(arr) { return out }
   mut idx = []
   if !is_dict(arr) { return out }
   def idxn = _find_child(layer, index_name)
   if is_dict(idxn) { idx = _node_array(idxn) }
   out = {"on": true,
      "map": is_dict(map) ? _pstr(map.get("p", []), 0) : "ByPolygonVertex",
      "ref": is_dict(ref) ? _pstr(ref.get("p", []), 0) : "Direct",
      "data": _node_array(arr),
      "index": idx}
   out
}

fn _layer_at(dict layer, int corner, int cp, int poly, int stride, int comps) list {
   "Return [base_index, ok] for a layer lookup."
   if !bool(layer.get("on", false)) { return [-1, false] }
   def data = layer.get("data", [])
   if data.len < comps { return [-1, false] }
   def arr = layer.get("index", [])
   def indexed = layer.get("ref", "Direct") != "Direct" && arr.len > 0
   def map = layer.get("map", "ByPolygonVertex")
   mut raw = 0
   if map == "ByPolygonVertex" { raw = corner }
   elif map == "ByVertice" || map == "ByControlPoint" { raw = cp }
   elif map == "ByPolygon" { raw = poly }
   elif map == "AllSame" { raw = 0 }
   else { raw = corner }
   mut which = raw
   if indexed {
      if raw < 0 || raw >= arr.len { return [-1, false] }
      which = int(arr[raw])
   }
   def max_entries = data.len / comps
   if which < 0 || which >= max_entries { return [-1, false] }
   [which, true]
}

fn _parse_geometry(any geom, list mats, list world, str geom_name, list out) {
   "Append triangles of one geometry to out streams with per-triangle material ids."
   def verts = _node_array(_find_child(geom, "Vertices"))
   def pvi = _node_array(_find_child(geom, "PolygonVertexIndex"))
   def vcount = verts.len / 3
   if vcount <= 0 || vcount > FBX_MAX_VERTS || pvi.len < 3 { return }
   def normals_l = _layer_info(geom, "LayerElementNormal", "Normals", "NormalsIndex")
   def uvs_l = _layer_info(geom, "LayerElementUV", "UV", "UVIndex")
   def mat_l = _layer_info(geom, "LayerElementMaterial", "Materials", "MaterialsIndex")
   ;; Build polygon corner spans from the negative-index terminator.
   mut corner_cp = []
   mut poly_spans = []
   mut start = 0
   mut i = 0
   while i < pvi.len {
      def vv = int(pvi[i])
      mut cp = vv < 0 ? -vv - 1 : vv
      if cp >= 0 && cp < vcount {
         corner_cp = corner_cp.append(cp)
         if vv < 0 {
            if corner_cp.len - start >= 3 && poly_spans.len < FBX_MAX_POLYGONS {
               poly_spans = poly_spans.append([start, corner_cp.len - start])
            }
            start = corner_cp.len
         }
      } else if vv < 0 {
         start = corner_cp.len
      }
      i += 1
   }
   if corner_cp.len < 3 || poly_spans.len == 0 { return }
   def corner_total = corner_cp.len
   def mat_map = mat_l.get("map", "")
   def mat_arr = mat_l.get("data", [])
   def nstride = normals_l.get("on", false) ? 3 : 3
   def ustride = uvs_l.get("on", false) ? 2 : 2
   for span in poly_spans {
      def cstart = int(span[0])
      def count = int(span[1])
      if cstart < 0 || count < 3 || cstart + count > corner_total { continue }
      ;; Material for this polygon.
      mut mi = 0
      if mat_l.get("on", false) && mat_arr.len > 0 {
         if mat_map == "AllSame" { mi = int(mat_arr[0]) }
         elif mat_map == "ByPolygon" && cstart >= 0 {
            def poly_idx = _poly_index(cstart, poly_spans)
            if poly_idx >= 0 && poly_idx < mat_arr.len { mi = int(mat_arr[poly_idx]) }
         }
      }
      if mi < 0 || mi >= mats.len { mi = 0 }
      ;; Fan triangulate this polygon.
      mut t = 1
      while t + 1 < count {
         mut tri = [cstart, cstart + t, cstart + t + 1]
         mut pts = []
         mut nrm = []
         mut uvv = []
         mut cp_list = []
         for c in tri {
            def cp = corner_cp[c]
            cp_list = cp_list.append(cp)
            def px, py, pz = float(verts[cp * 3]), float(verts[cp * 3 + 1]), float(verts[cp * 3 + 2])
            def p = _matrix_point(world, px, py, pz)
            pts = pts.append(p)
            def poly_guess = _poly_index(cstart, poly_spans)
            def nat = _layer_at(normals_l, c, cp, poly_guess, 3, 3)
            mut n = [0.0, 0.0, 0.0]
            if bool(nat[1]) {
               def ni = int(nat[0])
               def nd = normals_l.get("data", [])
               n = _matrix_normal(world, float(nd[ni * 3]), float(nd[ni * 3 + 1]), float(nd[ni * 3 + 2]))
            }
            nrm = nrm.append(n)
            def uat = _layer_at(uvs_l, c, cp, poly_guess, 2, 2)
            mut uv = [0.0, 0.0]
            if bool(uat[1]) {
               def ui = int(uat[0])
               def ud = uvs_l.get("data", [])
               uv = [float(ud[ui * 2]), 1.0 - float(ud[ui * 2 + 1])]
            }
            uvv = uvv.append(uv)
         }
         def fnormal = _face_normal(pts[0][0], pts[0][1], pts[0][2], pts[1][0], pts[1][1], pts[1][2], pts[2][0], pts[2][1], pts[2][2])
         mut k = 0
         while k < 3 {
            def pnt = pts[k]
            def nn = nrm[k]
            if nn[0] == 0.0 && nn[1] == 0.0 && nn[2] == 0.0 { nn = fnormal }
            def uvn = uvv[k]
            out[0] = out[0].append(pnt[0]).append(pnt[1]).append(pnt[2])
            out[1] = out[1].append(nn[0]).append(nn[1]).append(nn[2])
            out[2] = out[2].append(uvn[0]).append(uvn[1])
            k += 1
         }
         out[3] = out[3].append(mi)
         t += 1
      }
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

fn _list_index(list items, any v) int {
   mut i = 0
   while i < items.len {
      if items[i] == v { return i }
      i += 1
   }
   -1
}

fn _poly_index(int corner, list spans) int {
   mut i = 0
   while i < spans.len {
      def s = spans[i]
      if corner >= int(s[0]) && corner < int(s[0]) + int(s[1]) { return i }
      i += 1
   }
   -1
}

fn parse_fbx_bytes(any data) dict {
   "Parse binary or ASCII FBX bytes into {materials, primitives} or {}."
   if !is_str(data) && !is_bytes(data) { return {} }
   if data.len < 27 || data.len > FBX_MAX_FILE { return {} }
   mut nodes = []
   if is_fbx_binary(data) {
      nodes = _parse_binary(data)
   } else {
      if !is_str(data) { return {} }
      nodes = _parse_ascii(data)
   }
   if nodes.len == 0 { return {} }
   def objects = _top_node(nodes, "Objects")
   if !is_dict(objects) { return {} }
   def connections_node = _top_node(nodes, "Connections")
   mut conns = []
   if is_dict(connections_node) {
      for c in _find_children(connections_node, "C") {
         def props = c.get("p", [])
         if props.len >= 3 {
            conns = conns.append([_pstr(props, 0), _pint(props, 1), _pint(props, 2)])
         }
      }
   }
   ;; Materials
   mut mats = [{"name": "default", "color": [0.78, 0.78, 0.78]}]
   mut mat_ids = []
   for mn in _find_children(objects, "Material") {
      def mid = _node_id(mn)
      mat_ids = mat_ids.append(mid)
      mats = mats.append({"name": _node_name(mn, "Material"), "color": _material_color(mn)})
   }
   ;; Models
   mut model_ids = []
   mut model_info = {}
   for md in _find_children(objects, "Model") {
      def id = _node_id(md)
      model_ids = model_ids.append(id)
      model_info[id] = {"id": id, "name": _node_name(md, "Mesh"), "trs": _read_trs(md), "parent": 0, "materials": []}
   }
   ;; Connections: child -> parent and material -> model.
   mut geom_model = {}
   mut model_mats = {}
   for cn in conns {
      def ct = to_str(cn[0])
      def child = int(cn[1])
      def parent = int(cn[2])
      if ct != "OO" { continue }
      if model_info.contains(parent) && !model_info.contains(child) {
         ;; Geometry -> Model handled below when geometry list is known.
      }
      if model_info.contains(child) && model_info.contains(parent) {
         def info = model_info[child]
         info["parent"] = parent
         model_info[child] = info
      }
      if !model_info.contains(child) && model_info.contains(parent) && mat_ids.contains(child) {
         ;; Material connected to a Model.
      }
      if model_info.contains(parent) && mat_ids.contains(child) {
         mut list lm = model_mats.get(parent, [])
         lm = lm.append(1 + _list_index(mat_ids, child))
         model_mats[parent] = lm
      }
   }
   for id in model_ids {
      def info = model_info[id]
      info["materials"] = model_mats.get(id, [])
      model_info[id] = info
   }
   ;; Geometry -> Model mapping.
   for cn in conns {
      if to_str(cn[0]) != "OO" { continue }
      def child = int(cn[1])
      def parent = int(cn[2])
      if model_info.contains(parent) && !mat_ids.contains(child) && !model_info.contains(child) {
         geom_model[child] = parent
      }
   }
   ;; World matrices for each model.
   mut world_cache = {}
   for id in model_ids {
      world_cache[id] = _model_world(id, model_info, world_cache, 0)
   }
   ;; Collect geometry nodes.
   mut geoms = _find_children(objects, "Geometry")
   def result = {"materials": mats, "primitives": []}
   for gn in geoms {
      def gid = _node_id(gn)
      def parent = geom_model.get(gid, 0)
      mut world = _mat4_identity()
      mut used_mats = [0]
      if model_info.contains(parent) {
         def info = model_info[parent]
         def cid = int(info.get("id", 0))
         world = world_cache.get(cid, _mat4_identity())
         used_mats = info.get("materials", [])
         if used_mats.len == 0 { used_mats = [0] }
      }
      ;; Build material subset: remap layer material index into used_mats.
      def local_mats = used_mats
      mut out = [[], [], [], []]
      ;; _parse_geometry stores triangle material slot ids in out[3].
      _parse_geometry(gn, local_mats, world, _node_name(gn, "Mesh"), out)
      if out[0].len == 0 { continue }
      ;; Group triangles per material.
      mut buckets = {}
      mut v = 0
      def tri_n = out[3].len
      while v < tri_n {
         def mi = int(out[3][v])
         def key = to_str(mi)
         mut b = buckets.get(key, {"p": [], "n": [], "u": [], "i": [], "mat": mi})
         mut k = 0
         while k < 9 {
            b["p"] = b["p"].append(out[0][v * 9 + k])
            k += 1
         }
         k = 0
         while k < 9 {
            b["n"] = b["n"].append(out[1][v * 9 + k])
            k += 1
         }
         k = 0
         while k < 6 {
            b["u"] = b["u"].append(out[2][v * 6 + k])
            k += 1
         }
         buckets[key] = b
         v += 1
      }
      for key in buckets.keys() {
         def b = buckets[key]
         def slot = int(b.get("mat", 0))
         def global_mat = (slot >= 0 && slot < local_mats.len) ? int(local_mats[slot]) : 0
         result["primitives"] = result["primitives"].append({
               "positions": b["p"], "normals": b["n"], "uv": b["u"],
               "indices": _seq(b["p"].len / 3),
               "material": global_mat, "name": _node_name(gn, "Mesh")})
      }
      if result["primitives"].len >= 256 { break }
   }
   result["primitives"].len > 0 ? result : {}
}

fn _model_world(int id, dict model_info, dict cache, int depth) list {
   if depth > 32 || !model_info.contains(id) { return _mat4_identity() }
   if cache.contains(id) { return cache[id] }
   def info = model_info[id]
   def trs = info.get("trs", {})
   mut local = _mat4_trs(trs.get("t", [0.0, 0.0, 0.0]), trs.get("r", [0.0, 0.0, 0.0]), trs.get("s", [1.0, 1.0, 1.0]))
   def parent = int(info.get("parent", 0))
   if parent != 0 && model_info.contains(parent) {
      local = _mat4_mul(_model_world(parent, model_info, cache, depth + 1), local)
   }
   cache[id] = local
   local
}

fn load_fbx(str path) any {
   "Load an FBX file from disk. Returns mesh dict or 0."
   def res = file_read(path)
   if is_err(res) { return 0 }
   def mesh = parse_fbx_bytes(unwrap(res))
   mesh.len > 0 ? mesh : 0
}
