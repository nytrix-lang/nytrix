;; Keywords: 3d stl model parse stereolithography
;; Native STL (binary and ASCII) triangle loader.
;; Reference: https://en.wikipedia.org/wiki/STL_(file_format)
;; References:
;; - core.math.parse.3d
;; - core.math.parse
module core.math.parse.3d.stl(parse_stl_bytes, load_stl, mesh_from_stl)
use core
use core.str as str
use core.math.bin (u32le)
use core.os (file_read)

def STL_MAX_TRIANGLES = 1000000

fn _finite(f64 x) bool {
   !(x != x) && x > -3.4e38 && x < 3.4e38
}

fn _normal_from_points(f64 ax, f64 ay, f64 az, f64 bx, f64 by, f64 bz, f64 cx, f64 cy, f64 cz) list {
   def ux, uy, uz = bx - ax, by - ay, bz - az
   def vx, vy, vz = cx - ax, cy - ay, cz - az
   def nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
   def l = sqrt(nx * nx + ny * ny + nz * nz)
   if l > 1e-12 { [nx / l, ny / l, nz / l] } else { [0.0, 1.0, 0.0] }
}

fn _unit(list n) list {
   def x, y, z = float(n[0]), float(n[1]), float(n[2])
   def l = sqrt(x * x + y * y + z * z)
   if l > 1e-12 { [x / l, y / l, z / l] } else { [0.0, 1.0, 0.0] }
}

fn _push_tri(list out, f64 ax, f64 ay, f64 az, f64 bx, f64 by, f64 bz, f64 cx, f64 cy, f64 cz, list normal) {
   if !(_finite(ax) && _finite(ay) && _finite(az) && _finite(bx) && _finite(by) && _finite(bz) && _finite(cx) && _finite(cy) && _finite(cz)) { return }
   if out.len / 9 >= STL_MAX_TRIANGLES { return }
   out[0] = out[0].append(ax).append(ay).append(az).append(bx).append(by).append(bz).append(cx).append(cy).append(cz)
   out[1] = out[1].append(normal[0]).append(normal[1]).append(normal[2])
   .append(normal[0]).append(normal[1]).append(normal[2])
   .append(normal[0]).append(normal[1]).append(normal[2])
}

fn _parse_ascii(str data) dict {
   mut positions = []
   mut normals = []
   mut normal = [0.0, 1.0, 0.0]
   mut corners = []
   for line in str.split(data, "\n") {
      def parts = str.split_words(line)
      if parts.len == 0 { continue }
      if parts[0] == "facet" {
         if parts.len >= 5 && parts[1] == "normal" {
            normal = _unit([str.atof(parts[2]), str.atof(parts[3]), str.atof(parts[4])])
         }
         corners = []
      } elif parts[0] == "vertex" {
         if parts.len >= 4 && corners.len < 3 {
            corners = corners.append([str.atof(parts[1]), str.atof(parts[2]), str.atof(parts[3])])
            if corners.len == 3 {
               def a, b, c = corners[0], corners[1], corners[2]
               _push_tri([positions, normals], a[0], a[1], a[2], b[0], b[1], b[2], c[0], c[1], c[2], normal)
            }
         }
      } elif parts[0] == "endfacet" {
         corners = []
         normal = [0.0, 1.0, 0.0]
      }
   }
   {"positions": positions, "normals": normals, "uv": [], "indices": _seq(positions.len / 3), "materials": [{"name": "default", "color": [0.78, 0.78, 0.78]}]}
}

fn _parse_binary(any data, int count) dict {
   mut positions = []
   mut normals = []
   mut start = 84
   mut i = 0
   while i < count && i < STL_MAX_TRIANGLES {
      def base = start + 12
      def ax, ay, az = float(load32_f32(data, base)), float(load32_f32(data, base + 4)), float(load32_f32(data, base + 8))
      def bx, by, bz = float(load32_f32(data, base + 12)), float(load32_f32(data, base + 16)), float(load32_f32(data, base + 20))
      def cx, cy, cz = float(load32_f32(data, base + 24)), float(load32_f32(data, base + 28)), float(load32_f32(data, base + 32))
      def normal = _normal_from_points(ax, ay, az, bx, by, bz, cx, cy, cz)
      _push_tri([positions, normals], ax, ay, az, bx, by, bz, cx, cy, cz, normal)
      start += 50
      i += 1
   }
   {"positions": positions, "normals": normals, "uv": [], "indices": _seq(positions.len / 3), "materials": [{"name": "default", "color": [0.78, 0.78, 0.78]}]}
}

fn _seq(int n) list {
   mut out = list()
   mut i = 0
   while i < n { out = out.append(i) i += 1 }
   out
}

fn parse_stl_bytes(any data) dict {
   "Parse binary or ASCII STL bytes. Returns {positions, normals, uv, indices, materials} or {}."
   if !is_str(data) && !is_bytes(data) { return {} }
   mut out = {}
   if data.len >= 84 {
      def count = u32le(data, 80)
      if 84 + count * 50 == data.len { out = _parse_binary(data, count) }
   }
   if out.len == 0 {
      if data.len > 512 * 1024 * 1024 { return {} }
      if !is_str(data) { return {} }
      out = _parse_ascii(data)
   }
   out
}

fn load_stl(str path) any {
   "Loads an STL file and returns the native mesh dictionary, or 0."
   def res = file_read(path)
   if is_err(res) { return 0 }
   def mesh = parse_stl_bytes(unwrap(res))
   mesh.len > 0 ? mesh : 0
}

fn mesh_from_stl(any mesh) dict {
   "Compatibility helper mirroring core.math.parse.3d.obj.mesh_from_obj."
   is_dict(mesh) ? mesh : {}
}
