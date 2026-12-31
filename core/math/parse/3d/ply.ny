;; Keywords: 3d ply model parse polygon
;; Native PLY (ASCII and binary little-endian) polygon loader for basic meshes.
;; Reference: https://en.wikipedia.org/wiki/PLY_(file_format)
;; References:
;; - core.math.parse.3d
;; - core.math.parse
module core.math.parse.3d.ply(parse_ply_bytes, load_ply)
use core
use core.str as str
use core.os (file_read)

def PLY_MAX_ELEMENTS = 2000000

fn _seq(int n) list {
   mut out = list()
   mut i = 0
   while i < n { out = out.append(i) i += 1 }
   out
}

fn _unit(f64 x, f64 y, f64 z) list {
   def l = sqrt(x * x + y * y + z * z)
   if l > 1e-12 { [x / l, y / l, z / l] } else { [0.0, 1.0, 0.0] }
}

fn _type_size(str t) int {
   match t {
      "char" -> 1
      "int8" -> 1
      "uchar" -> 1
      "uint8" -> 1
      "short" -> 2
      "int16" -> 2
      "ushort" -> 2
      "uint16" -> 2
      "int", "int32" -> 4
      "uint", "uint32" -> 4
      "float", "float32" -> 4
      "double", "float64" -> 8
      _ -> 0
   }
}

fn _is_float_type(str t) bool { t == "float" || t == "float32" || t == "double" || t == "float64" }

fn _is_binary_type_str(str t) bool { t == "uchar" || t == "uint8" || t == "char" || t == "int8" || t == "short" || t == "int16" || t == "ushort" || t == "uint16" }

fn _read_ascii_num(str tok, bool want_float) f64 {
   if want_float { return str.atof(tok) }
   float(str.atoi(tok))
}

fn _parse_header(str text) dict {
   def lines = str.split(text, "\n")
   mut p = 0
   mut fmt = ""
   mut elements = []
   mut current = 0
   while p < lines.len {
      def line = str.strip(lines[p])
      p += 1
      if line.len == 0 || line == "comment" || str.startswith(line, "comment ") || str.startswith(line, "obj_info") { continue }
      def w = str.split_words(line)
      if w.len == 0 { continue }
      if w[0] == "format" && w.len >= 3 {
         fmt = w[1]
         continue
      }
      if w[0] == "element" && w.len >= 3 {
         current = {"name": w[1], "count": str.atoi(w[2]), "props": []}
         elements = elements.append(current)
      } elif w[0] == "property" && current != 0 {
         mut prop = {"kind": "scalar", "type": w[1], "name": w[2], "i": ""}
         if w[1] == "list" && w.len >= 5 {
            prop = {"kind": "list", "count": w[2], "type": w[3], "name": w[4]}
         }
         current["props"] = current["props"].append(prop)
         elements[elements.len - 1] = current
      } elif w[0] == "end_header" { break }
   }
   {"format": fmt, "elements": elements, "data_line": p}
}

fn _signed(int v, int bits) int {
   def sign = 1 << (bits - 1)
   (v & (sign - 1)) - ((v & sign) != 0 ? (1 << bits) : 0)
}

fn _read_le(any data, int off, str t) any {
   match t {
      "char", "int8" -> float(_signed(load8(data, off), 8))
      "uchar", "uint8" -> float(load8(data, off) & 255)
      "short", "int16" -> float(_signed(load8(data, off) | (load8(data, off + 1) << 8), 16))
      "ushort", "uint16" -> float(load8(data, off) | (load8(data, off + 1) << 8))
      "int", "int32" -> float(_signed(load8(data, off) | (load8(data, off + 1) << 8) | (load8(data, off + 2) << 16) | (load8(data, off + 3) << 24), 32))
      "uint", "uint32" -> float((load8(data, off) | (load8(data, off + 1) << 8) | (load8(data, off + 2) << 16) | (load8(data, off + 3) << 24)) & 0xffffffff)
      "float", "float32" -> float(load32_f32(data, off))
      "double", "float64" -> float(load64_f64(data, off))
      _ -> 0.0
   }
}

fn parse_ply_bytes(any data) dict {
   "Parse a PLY file with vertex and face elements (ASCII or binary little-endian). Returns mesh dict or {}."
   if !is_str(data) && !is_bytes(data) { return {} }
   if data.len < 16 || data.len > 512 * 1024 * 1024 { return {} }
   if !is_str(data) { return {} }
   def end_marker = str.find(data, "end_header")
   if end_marker < 0 { return {} }
   def nl = str.find_from(data, "\n", end_marker)
   if nl < 0 { return {} }
   def header = str._substr(data, 0, nl)
   def info = _parse_header(header)
   def fmt = info["format"]
   if fmt != "ascii" && fmt != "binary_little_endian" { return {} }
   def elements = info["elements"]
   def body_off = nl + 1
   def ascii = fmt == "ascii"
   mut positions = []
   mut normals = []
   mut uvs = []
   mut indices = []
   if ascii {
      def body_text = str.str_replace(str.str_replace(str._substr(data, body_off, data.len), "\r", " "), "\n", " ")
      def toks = str.split_words(str.str_replace(body_text, "\t", " "))
      mut at = 0
      for el in elements {
         def count = int(el["count"])
         if count < 0 || count > PLY_MAX_ELEMENTS { return {} }
         mut i = 0
         while i < count {
            mut vals = {}
            for pr in el["props"] {
               if pr["kind"] == "list" {
                  def n = str.atoi(toks.get(at, "0"))
                  at += 1
                  if n < 0 || n > 64 { return {} }
                  mut items = []
                  mut k = 0
                  while k < n {
                     items = items.append(_read_ascii_num(toks.get(at, "0"), _is_float_type(pr["type"])))
                     at += 1
                     k += 1
                  }
                  vals[pr["name"]] = items
               } else {
                  vals[pr["name"]] = _read_ascii_num(toks.get(at, "0"), _is_float_type(pr["type"]))
                  at += 1
               }
            }
            if el["name"] == "vertex" { _add_vertex(vals, [positions, normals, uvs]) }
            elif el["name"] == "face" { _add_face(vals, [positions, normals, uvs, indices]) }
            i += 1
         }
      }
   } else {
      mut off = body_off
      for el in elements {
         def count = int(el["count"])
         if count < 0 || count > PLY_MAX_ELEMENTS { return {} }
         mut i = 0
         while i < count {
            mut vals = {}
            for pr in el["props"] {
               if pr["kind"] == "list" {
                  def csz = _type_size(pr["count"])
                  if csz <= 0 { return {} }
                  def n = int(_read_le(data, off, pr["count"]))
                  off += csz
                  if n < 0 || n > 64 { return {} }
                  mut items = []
                  def vsz = _type_size(pr["type"])
                  if vsz <= 0 || off + n * vsz > data.len { return {} }
                  mut k = 0
                  while k < n { items = items.append(_read_le(data, off, pr["type"])) off += vsz k += 1 }
                  vals[pr["name"]] = items
               } else {
                  def sz = _type_size(pr["type"])
                  if sz <= 0 || off + sz > data.len { return {} }
                  vals[pr["name"]] = _read_le(data, off, pr["type"])
                  off += sz
               }
            }
            if el["name"] == "vertex" { _add_vertex(vals, [positions, normals, uvs]) }
            elif el["name"] == "face" { _add_face(vals, [positions, normals, uvs, indices]) }
            i += 1
         }
      }
   }
   def vcount = positions.len / 3
   if vcount == 0 { return {} }
   if normals.len != positions.len {
      normals = []
      mut i = 0
      while i < vcount { normals = normals.append(0.0).append(1.0).append(0.0) i += 1 }
   }
   if uvs.len != vcount * 2 {
      uvs = []
      mut i = 0
      while i < vcount { uvs = uvs.append(0.0).append(0.0) i += 1 }
   }
   {"positions": positions, "normals": normals, "uv": uvs, "indices": indices, "materials": [{"name": "default", "color": [0.78, 0.78, 0.78]}]}
}

fn _add_vertex(any vals, list out) {
   def x, y, z = float(vals.get("x", 0.0)), float(vals.get("y", 0.0)), float(vals.get("z", 0.0))
   out[0] = out[0].append(x).append(y).append(z)
   mut nx, ny, nz = float(vals.get("nx", 0.0)), float(vals.get("ny", 0.0)), float(vals.get("nz", 0.0))
   def l = sqrt(nx * nx + ny * ny + nz * nz)
   if l <= 1e-12 { nx, ny, nz = 0.0, 1.0, 0.0 } else { nx, ny, nz = nx / l, ny / l, nz / l }
   out[1] = out[1].append(nx).append(ny).append(nz)
   out[2] = out[2].append(float(vals.get("u", vals.get("s", vals.get("texture_u", 0.0))))).append(float(vals.get("v", vals.get("t", vals.get("texture_v", 0.0)))))
}

fn _add_face(any vals, list out) {
   def vcount = out[0].len / 3
   def face = vals.get("vertex_indices", vals.get("vertex_index", []))
   if !is_list(face) || face.len < 3 { return }
   mut i = 1
   while i + 1 < face.len {
      mut a = int(float(face[0]))
      mut b = int(float(face[i]))
      mut c = int(float(face[i + 1]))
      if a >= 0 && b >= 0 && c >= 0 && a < vcount && b < vcount && c < vcount {
         mut next = out[3]
         next = next.append(a)
         next = next.append(b)
         next = next.append(c)
         out[3] = next
      }
      i += 1
   }
}

fn load_ply(str path) any {
   "Load a PLY file from disk. Returns the mesh dict or 0."
   def res = file_read(path)
   if is_err(res) { return 0 }
   def mesh = parse_ply_bytes(unwrap(res))
   mesh.len > 0 ? mesh : 0
}
