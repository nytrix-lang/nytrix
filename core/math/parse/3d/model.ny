;; Keywords: 3d model parse loader fbx obj stl ply dae gltf
;; Shared native model loader. Converts basic formats (glTF/GLB, OBJ, FBX,
;; STL, PLY, COLLADA) into the engine's glTF data using pure Ny parsers.
;; References:
;; - core.math.parse.3d
;; - core.math.parse
module core.math.parse.3d.model(
   MODEL_EXTENSIONS,
   extension_supported,
   is_supported_extension,
   mesh_from_obj_bytes,
   mesh_to_glb_bytes,
   parse_model_bytes,
   load_model_file,
   native_mesh_from_file,
   convert_native_to_glb
)

use core
use core.str as str
use core.os (file_read, file_write)
use core.os.path as ospath
use core.os.fs as fs
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.obj as obj_parser
use core.math.parse.3d.fbx as fbx
use core.math.parse.3d.stl as stl
use core.math.parse.3d.ply as ply
use core.math.parse.3d.dae as dae

def list MODEL_EXTENSIONS = [".glb", ".gltf", ".obj", ".fbx", ".stl", ".ply", ".dae"]

fn extension_supported(str ext) bool {
   "True for a supported lowercase model extension."
   MODEL_EXTENSIONS.contains(str.lower(ext))
}

fn is_supported_extension(str path) bool {
   extension_supported(str.lower(ospath.extname(path)))
}

fn _clamp01(f64 x) f64 {
   if x < 0.0 { return 0.0 }
   if x > 1.0 { return 1.0 }
   x
}

fn _color(any raw, list fallback) list {
   if !is_list(raw) || raw.len < 3 { return fallback }
   [_clamp01(float(raw[0])), _clamp01(float(raw[1])), _clamp01(float(raw[2]))]
}

fn _normalize_materials(any mesh) list {
   mut out = []
   if is_dict(mesh) {
      for m in mesh.get("materials", []) {
         if !is_dict(m) { continue }
         def name = to_str(m.get("name", "Material"))
         if name.len == 0 { name = "Material" }
         out = out.append({"name": name, "color": _color(m.get("color", 0), [0.78, 0.78, 0.78])})
      }
   }
   if out.len == 0 { out = [{"name": "default", "color": [0.78, 0.78, 0.78]}] }
   out
}

fn _norm3(f64 x, f64 y, f64 z) list {
   def l = sqrt(x * x + y * y + z * z)
   if l > 1e-12 && l < 1e30 { [x / l, y / l, z / l] } else { [0.0, 1.0, 0.0] }
}

fn _face_normals(list pos, list idx, int vcount) list {
   "Accumulate area-weighted smooth normals for every vertex."
   mut nx = list(vcount)
   mut ny = list(vcount)
   mut nz = list(vcount)
   mut i = 0
   while i < vcount {
      nx[i] = 0.0
      ny[i] = 0.0
      nz[i] = 0.0
      i += 1
   }
   mut t = 0
   while t + 2 < idx.len {
      def a, b, c = int(idx[t]), int(idx[t + 1]), int(idx[t + 2])
      if a >= 0 && b >= 0 && c >= 0 && a < vcount && b < vcount && c < vcount {
         def ax, ay, az = float(pos[a * 3]), float(pos[a * 3 + 1]), float(pos[a * 3 + 2])
         def bx, by, bz = float(pos[b * 3]), float(pos[b * 3 + 1]), float(pos[b * 3 + 2])
         def cx, cy, cz = float(pos[c * 3]), float(pos[c * 3 + 1]), float(pos[c * 3 + 2])
         def ux, uy, uz = bx - ax, by - ay, bz - az
         def vx, vy, vz = cx - ax, cy - ay, cz - az
         def fx, fy, fz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
         nx[a] = nx[a] + fx ny[a] = ny[a] + fy nz[a] = nz[a] + fz
         nx[b] = nx[b] + fx ny[b] = ny[b] + fy nz[b] = nz[b] + fz
         nx[c] = nx[c] + fx ny[c] = ny[c] + fy nz[c] = nz[c] + fz
      }
      t += 3
   }
   mut out = []
   mut v = 0
   while v < vcount {
      def n = _norm3(float(nx[v]), float(ny[v]), float(nz[v]))
      out = out.append(n[0]).append(n[1]).append(n[2])
      v += 1
   }
   out
}

fn _prepare_primitive(any p) dict {
   "Validate/sanitize one normalized primitive into builder geometry."
   if !is_dict(p) { return {} }
   mut pos = p.get("positions", [])
   if !is_list(pos) || pos.len < 9 { return {} }
   def vcount = pos.len / 3
   if vcount > 2000000 { return {} }
   mut clean_pos = []
   mut i = 0
   while i < vcount * 3 {
      def v = float(pos[i])
      if !(v == v) || v > 3.4e38 || v < -3.4e38 { return {} }
      clean_pos = clean_pos.append(v)
      i += 1
   }
   mut idx = p.get("indices", [])
   if !is_list(idx) || idx.len == 0 || idx.len % 3 != 0 {
      idx = []
      mut k = 0
      while k < vcount {
         idx = idx.append(k)
         k += 1
      }
   }
   mut clean_idx = []
   for raw in idx {
      def v = int(float(raw))
      if v < 0 || v >= vcount { return {} }
      clean_idx = clean_idx.append(v)
   }
   if clean_idx.len < 3 || clean_idx.len % 3 != 0 { return {} }
   mut normals = p.get("normals", [])
   mut clean_norm = []
   if is_list(normals) && normals.len == vcount * 3 {
      mut ni = 0
      while ni < vcount {
         def n = _norm3(float(normals[ni * 3]), float(normals[ni * 3 + 1]), float(normals[ni * 3 + 2]))
         clean_norm = clean_norm.append(n[0]).append(n[1]).append(n[2])
         ni += 1
      }
   } else {
      clean_norm = _face_normals(clean_pos, clean_idx, vcount)
   }
   mut uv = p.get("uv", [])
   mut clean_uv = []
   if is_list(uv) && uv.len == vcount * 2 {
      mut ui = 0
      while ui < vcount * 2 {
         def f = float(uv[ui])
         clean_uv = clean_uv.append(f == f && f < 3.4e38 && f > -3.4e38 ? f : 0.0)
         ui += 1
      }
   }
   {"positions": clean_pos, "normals": clean_norm, "uv": clean_uv, "indices": clean_idx,
      "material": int(float(p.get("material", 0)))}
}

fn _split_triangles(dict mesh) list {
   "Split a flat mesh with per-triangle material ids into primitives."
   def tri_mats = mesh.get("triangle_materials", [])
   if !is_list(tri_mats) || tri_mats.len == 0 {
      return [_prepare_primitive(mesh)]
   }
   def pos = mesh.get("positions", [])
   def nor = mesh.get("normals", [])
   def uv = mesh.get("uv", [])
   def idx = mesh.get("indices", [])
   mut buckets = {}
   mut t = 0
   while t < tri_mats.len && t * 3 + 2 < idx.len {
      def key = to_str(int(float(tri_mats[t])))
      mut b = buckets.get(key, {"p": [], "n": [], "u": [], "i": [], "mat": int(float(tri_mats[t]))})
      mut k = 0
      while k < 3 {
         def vi = int(idx[t * 3 + k])
         def base = vi * 3
         if base + 2 < pos.len {
            b["p"] = b["p"].append(pos[base]).append(pos[base + 1]).append(pos[base + 2])
            if base + 2 < nor.len {
               b["n"] = b["n"].append(nor[base]).append(nor[base + 1]).append(nor[base + 2])
            }
            def ub = vi * 2
            if ub + 1 < uv.len {
               b["u"] = b["u"].append(uv[ub]).append(uv[ub + 1])
            }
         }
         k += 1
      }
      b["i"] = b["i"].append(b["p"].len / 3 - 3).append(b["p"].len / 3 - 2).append(b["p"].len / 3 - 1)
      buckets[key] = b
      t += 1
   }
   mut out = []
   for key in buckets.keys() { out = out.append(buckets[key]) }
   out
}

fn mesh_to_glb_bytes(any raw_mesh, str name="Model") dict {
   "Encode a normalized mesh dictionary as an in-memory GLB. Returns {ok, glb, error}."
   if !is_dict(raw_mesh) {
      return {"ok": false, "glb": bytes(0), "error": "Invalid model mesh"}
   }
   def mats = _normalize_materials(raw_mesh)
   mut raw_prims = raw_mesh.get("primitives", [])
   if !is_list(raw_prims) || raw_prims.len == 0 {
      raw_prims = _split_triangles(raw_mesh)
   }
   def ctx = gb.document("Nytrix native model importer")
   def doc = ctx["doc"]
   mut mat_count = mats.len
   mut mi = 0
   while mi < mat_count {
      def m = mats[mi]
      def c = m.get("color", [0.78, 0.78, 0.78])
      gb.push(doc, "materials", {
            "name": to_str(m.get("name", "Material")),
            "pbrMetallicRoughness": {
               "baseColorFactor": [c[0], c[1], c[2], 1.0],
               "metallicFactor": 0.0,
               "roughnessFactor": 0.8
            }
         })
      mi += 1
   }
   mut prims = []
   for rp in raw_prims {
      if prims.len >= 256 { break }
      def p = _prepare_primitive(rp)
      if p.len == 0 { continue }
      def gp = gb.primitive(ctx, p)
      if !is_dict(gp) || gp.len == 0 { continue }
      def mslot = int(p.get("material", 0))
      if mslot < 0 || mslot >= mat_count { mslot = 0 }
      gp["material"] = mslot
      prims = prims.append(gp)
   }
   if prims.len == 0 {
      return {"ok": false, "glb": bytes(0), "error": "Model contains no valid triangles"}
   }
   def mesh_idx = gb.push(doc, "meshes", {"name": name, "primitives": prims})
   def node_idx = gb.push(doc, "nodes", {"name": name, "mesh": mesh_idx})
   doc["scenes"] = [{"name": name, "nodes": [node_idx]}]
   doc["scene"] = 0
   def blob = gb.encode(ctx)
   if blob.len == 0 { return {"ok": false, "glb": blob, "error": "GLB encoding failed"} }
   {"ok": true, "glb": blob, "error": ""}
}

fn _obj_int(str tok) int {
   mut t = str.strip(tok)
   if t.len == 0 { return 0 }
   mut neg = false
   if load8(t, 0) == 45 { neg = true t = str._substr(t, 1, t.len) }
   def v = str.atoi(t)
   neg ? -v : v
}

fn mesh_from_obj_bytes(any data) dict {
   "Convert Wavefront OBJ text into the normalized mesh dictionary."
   if !is_str(data) && !is_bytes(data) { return {} }
   if data.len > 512 * 1024 * 1024 { return {} }
   def parsed = obj_parser.parse_obj_str(to_str(data))
   def vs = parsed.get("vertices", [])
   def vns = parsed.get("normals", [])
   def vts = parsed.get("uvs", [])
   def fs = parsed.get("faces", [])
   if vs.len == 0 || fs.len == 0 { return {} }
   mut positions = []
   mut normals = []
   mut uvs = []
   mut indices = []
   for face in fs {
      if face.len < 3 { continue }
      mut corners = []
      for corner in face {
         def raw_v = int(corner[0])
         def raw_t = int(corner[1])
         def raw_n = int(corner[2])
         def vi = raw_v < 0 ? vs.len + raw_v : raw_v - 1
         def ti = raw_t < 0 ? vts.len + raw_t : (raw_t > 0 ? raw_t - 1 : -1)
         def ni = raw_n < 0 ? vns.len + raw_n : (raw_n > 0 ? raw_n - 1 : -1)
         if vi < 0 || vi >= vs.len { corners = [] break }
         def p = vs[vi]
         corners = corners.append({"p": p, "vi": vi, "ti": ti, "ni": ni})
      }
      if corners.len < 3 { continue }
      def p0 = corners[0]["p"]
      def p1 = corners[1]["p"]
      def p2 = corners[2]["p"]
      def face_n = _norm3(
         (float(p1[1]) - float(p0[1])) * (float(p2[2]) - float(p0[2])) - (float(p1[2]) - float(p0[2])) * (float(p2[1]) - float(p0[1])),
         (float(p1[2]) - float(p0[2])) * (float(p2[0]) - float(p0[0])) - (float(p1[0]) - float(p0[0])) * (float(p2[2]) - float(p0[2])),
         (float(p1[0]) - float(p0[0])) * (float(p2[1]) - float(p0[1])) - (float(p1[1]) - float(p0[1])) * (float(p2[0]) - float(p0[0])))
      mut tri = []
      for c in corners {
         def p = c["p"]
         def pos_i = positions.len / 3
         positions = positions.append(float(p[0])).append(float(p[1])).append(float(p[2]))
         mut n = face_n
         def ni = int(c["ni"])
         if ni >= 0 && ni < vns.len {
            def vn = vns[ni]
            n = _norm3(float(vn[0]), float(vn[1]), float(vn[2]))
         }
         normals = normals.append(n[0]).append(n[1]).append(n[2])
         def ti = int(c["ti"])
         if ti >= 0 && ti < vts.len {
            def vt = vts[ti]
            uvs = uvs.append(float(vt[0])).append(1.0 - float(vt[1]))
         } else {
            uvs = uvs.append(0.0).append(0.0)
         }
         tri = tri.append(pos_i)
      }
      indices = indices.append(tri[0]).append(tri[1]).append(tri[2])
      if corners.len > 3 {
         mut k = 2
         while k + 1 < corners.len {
            ;; Fan triangulation for polygons: reuse the first corner and the
            ;; previous corner entries.
            def a = int(tri[0])
            def b = int(tri[k - 1])
            def cidx = int(tri[k])
            indices = indices.append(a).append(b).append(cidx)
            k += 1
         }
      }
   }
   if positions.len == 0 || indices.len == 0 { return {} }
   {"positions": positions, "normals": normals, "uv": uvs, "indices": indices,
      "materials": [{"name": "default", "color": [0.78, 0.78, 0.78]}]}
}

fn native_mesh_from_file(str path) any {
   "Parse a non-glTF basic model file into the normalized mesh dictionary."
   def ext = str.lower(ospath.extname(path))
   def res = file_read(path)
   if is_err(res) { return 0 }
   def text = to_str(unwrap(res))
   if ext == ".fbx" { return fbx.parse_fbx_bytes(text) }
   if ext == ".stl" { return stl.parse_stl_bytes(text) }
   if ext == ".ply" { return ply.parse_ply_bytes(text) }
   if ext == ".dae" { return dae.parse_dae_bytes(text) }
   if ext == ".obj" { return mesh_from_obj_bytes(text) }
   0
}

fn parse_model_bytes(str ext, any data, str base_dir="") dict {
   "Parse model bytes in any supported native format into glTF data."
   def e = str.lower(ext)
   if e == ".glb" || e == ".gltf" {
      return {"error": "Use load_model_file for glTF/GLB input"}
   }
   def text = to_str(data)
   mut mesh = 0
   if e == ".fbx" { mesh = fbx.parse_fbx_bytes(text) }
   elif e == ".stl" { mesh = stl.parse_stl_bytes(text) }
   elif e == ".ply" { mesh = ply.parse_ply_bytes(text) }
   elif e == ".dae" { mesh = dae.parse_dae_bytes(text) }
   elif e == ".obj" { mesh = mesh_from_obj_bytes(text) }
   if !is_dict(mesh) || mesh.len == 0 {
      return {"error": "Failed to parse " + e + " model"}
   }
   def built = mesh_to_glb_bytes(mesh, "Model")
   if !bool(built.get("ok", false)) {
      return {"error": to_str(built.get("error", "Model conversion failed"))}
   }
   def gltf_data = gltf.parse_glb_bytes(built["glb"], base_dir)
   if is_dict(gltf_data) && !gltf_data.contains("error") {
      gltf_data["anim_duration_hint"] = 0.0
   }
   gltf_data
}

fn load_model_file(str path) any {
   "Load any supported model file into the engine's glTF scene data contract."
   def clean = str.strip(to_str(path))
   if clean.len == 0 { return {"error": "Missing model path"} }
   def ext = str.lower(ospath.extname(clean))
   if ext == ".glb" || ext == ".gltf" {
      return gltf.load_gltf_file(clean)
   }
   if ext != ".fbx" && ext != ".obj" && ext != ".stl" && ext != ".ply" && ext != ".dae" {
      return {"error": "Unsupported model format: " + ext}
   }
   def res = file_read(clean)
   if is_err(res) { return {"error": "Failed to read model file: " + clean} }
   def data = to_str(unwrap(res))
   if data.len > 268435456 { return {"error": "Model file exceeds 256 MiB: " + clean} }
   def parsed = parse_model_bytes(ext, data, ospath.dirname(clean))
   if is_dict(parsed) && !parsed.contains("error") {
      parsed["source_path"] = clean
   }
   parsed
}

fn convert_native_to_glb(str source, str target, str name="Model") dict {
   "Convert a native basic model file to a GLB file without external tools."
   def ext = str.lower(ospath.extname(source))
   if ext != ".fbx" && ext != ".obj" && ext != ".stl" && ext != ".ply" && ext != ".dae" {
      return {"ok": false, "error": "Unsupported native conversion format: " + ext}
   }
   def res = file_read(source)
   if is_err(res) { return {"ok": false, "error": "Unable to read " + source} }
   def data = to_str(unwrap(res))
   if data.len > 268435456 { return {"ok": false, "error": "Model exceeds 256 MiB"} }
   mut mesh = 0
   if ext == ".fbx" { mesh = fbx.parse_fbx_bytes(data) }
   elif ext == ".stl" { mesh = stl.parse_stl_bytes(data) }
   elif ext == ".ply" { mesh = ply.parse_ply_bytes(data) }
   elif ext == ".dae" { mesh = dae.parse_dae_bytes(data) }
   elif ext == ".obj" { mesh = mesh_from_obj_bytes(data) }
   if !is_dict(mesh) || mesh.len == 0 {
      return {"ok": false, "error": "Failed to parse " + ext + " model"}
   }
   def built = mesh_to_glb_bytes(mesh, name)
   if !bool(built.get("ok", false)) { return built }
   def out = file_write(target, built["glb"])
   if is_err(out) { return {"ok": false, "error": "Unable to write " + target} }
   {"ok": true, "error": "", "glb": built["glb"]}
}
