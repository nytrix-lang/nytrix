;; Bounded static geometry for the file viewer. Flatten triangle positions
;; once, retaining no faces, materials or scene graphs between rotations.
module core.os.render.viewer.files.preview.geometry(decode, prepare)
use core
use core.str as str
use core.math (min, max, sqrt)
use core.math.bin (u32le)
use core.math.float (is_nan, is_inf)
use core.math.parse.data.json (json_decode)
use core.math.parse.3d.obj as obj
use core.math.parse.3d.gltf.math as matrices
use core.math.parse.3d.gltf.vertices as vertices
use core.math.parse.3d.gltf.scene as scene
use core.math.encoding.base as base
use core.math.hash as digest
use core.os.path as path
use core.os.sys as sys
use core.os.atomic as atom
use core.encoding as encoding

def limit = 100000

fn _vertex(ptr buf, int corner, f64 x, f64 y, f64 z) bool {
   if is_nan(x) || is_nan(y) || is_nan(z) || is_inf(x) || is_inf(y) || is_inf(z) { return false }
   if x < -1e15 || x > 1e15 || y < -1e15 || y > 1e15 || z < -1e15 || z > 1e15 { return false }
   store32_f32(buf, x, corner * 12)
   store32_f32(buf, y, corner * 12 + 4)
   store32_f32(buf, z, corner * 12 + 8)
   true
}

fn _obj(str data, ptr buf, ptr stop) int {
   if data.len > 2097152 { return 0 }
   def mesh = obj.parse_obj_str(data)
   def points = mesh.get("vertices")
   mut count = 0
   for face in mesh.get("faces") {
      if stop && atom.atomic_load(stop) != 0 { return 0 }
      mut i = 2
      while i < face.len && count < limit * 3 {
         for k in [0, i - 1, i] {
            def index = int(face[k][0])
            def id = index < 0 ? points.len + index : index - 1
            if id < 0 || id >= points.len { return 0 }
            def point = points[id]
            if !_vertex(buf, count, point[0], point[1], point[2]) { return 0 }
            count += 1
         }
         i += 1
      }
   }
   count
}

fn _stl(str data, ptr buf, ptr stop) int {
   mut n = 0
   if data.len >= 84 && 84 + 50 * u32le(data, 80) == data.len {
      mut start = 84
      while start < data.len && n < limit * 3 {
         if stop && atom.atomic_load(stop) != 0 { return 0 }
         mut j = start + 12
         while j < start + 48 {
            if !_vertex(buf, n, load32_f32(data, j), load32_f32(data, j + 4), load32_f32(data, j + 8)) { return 0 }
            j += 12
            n += 1
         }
         start += 50
      }
   } elif data.len <= 2097152 {
      for line in str.split(data, "\n") {
         if n == limit * 3 { break }
         if stop && atom.atomic_load(stop) != 0 { return 0 }
         def parts = str.split_words(line)
         if parts.len != 4 || parts[0] != "vertex" { continue }
         if !_vertex(buf, n, str.atof(parts[1]), str.atof(parts[2]), str.atof(parts[3])) { return 0 }
         n += 1
      }
   }
   n
}

fn _sibling(str file, str uri, int length, ptr stop) str {
   ;; Only load a bounded, ordinary sibling buffer. Never resolve a URL,
   ;; directory traversal or final symlink just because a row is highlighted.
   def name = encoding.percent_decode(uri)
   if name == "" || name == "." || name == ".." || path.has_sep(name) || str.str_contains(uri, "%00") { return "" }
   mut flags = 0
   #linux { flags = 0xA0800 } #else { return "" } #endif
   def int fd = __open_raw(path.join(path.dirname(file), name), flags, 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   def ptr bytes = bytes_new_raw(length + 1)
   if !bytes { return "" }
   mut n = 0
   while n < length {
      if stop && atom.atomic_load(stop) != 0 { return "" }
      def got = __read_fd_raw(fd, ptr_add(bytes, n), min(length - n, 262144))
      if got <= 0 { return "" }
      n += got
   }
   init_str(bytes, length)
}

fn prepare(str data, str file, ptr stop=0) dict {
   ;; Resolve buffers once. The cache hashes the same bytes that will
   ;; actually reach the geometry decoder, including external siblings.
   mut text = data
   mut binary = ""
   if data.len >= 20 && u32le(data, 0) == 0x46546c67 {
      if u32le(data, 4) != 2 || u32le(data, 8) != data.len || u32le(data, 16) != 0x4e4f534a { return {} }
      def end = 20 + u32le(data, 12)
      if end + 8 > data.len || u32le(data, end + 4) != 0x004e4942 { return {} }
      def last = end + 8 + u32le(data, end)
      if last > data.len { return {} }
      text = str._substr(data, 20, end)
      binary = str._substr(data, end + 8, last)
   }
   def g = json_decode(text)
   if !is_dict(g) || !is_list(g.get("nodes")) || !is_list(g.get("buffers")) { return {} }
   if g.get("nodes").len > 512 || g.get("buffers").len > 32 { return {} }
   mut blobs = []
   mut total = 0
   mut dependencies = ""
   mut bool deps_valid = true
   for source in g.get("buffers") {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      if !is_dict(source) { return {} }
      def len = int(source.get("byteLength", 0))
      if len <= 0 || len > 8388608 - total { return {} }
      total += len
      def uri = source.get("uri", "")
      mut bytes = binary
      if str.startswith(uri, "data:") {
         def i = str.find(uri, ";base64,")
         if i < 0 { return {} }
         bytes = base.decode64(str._substr(uri, i + 8, uri.len))
      } elif uri != "" {
         bytes = _sibling(file, uri, len, stop)
         def hash = digest.sha256_hex(bytes)
         if hash.len != 64 { deps_valid = false }
         dependencies += hash
      }
      if !is_str(bytes) || bytes.len < len { return {} }
      blobs = blobs.append({"ptr":bytes, "len":len})
   }
   g["_ny_buffer_data"] = blobs
   g["_ny_preview_dependencies"] = dependencies
   g["_ny_preview_deps_valid"] = deps_valid
   g
}

fn _gltf(dict g, ptr buf, ptr stop) int {
   if g.len == 0 { return 0 }
   def nodes = g.get("nodes")
   def scenes = g.get("scenes", [])
   def roots = scenes.get(int(g.get("scene", 0)), {}).get("nodes", [])
   mut mats = dict(nodes.len + 2)
   for root in roots {
      mats = scene._gltf_build_node_world_mats(g, int(root), matrices.mat4_identity(), mats)
   }
   def asset = {"gltf":g}
   mut n = 0
   mut index = -1
   for node in nodes {
      index += 1
      if !is_dict(node) || !node.contains("mesh") || (roots.len > 0 && mats.get(index, []).len == 0) { continue }
      def transform = roots.len > 0 ? mats.get(index) : matrices.node_local_matrix(node)
      def mesh = g.get("meshes", []).get(int(node.get("mesh")), {})
      mut primitive = -1
      for part in mesh.get("primitives", []) {
         primitive += 1
         def view = vertices.open_mesh(asset, index, primitive)
         if view.len == 0 { continue }
         def count = min(int(view.get("corners")), limit * 3 - n)
         mut i = 0
         while i < count {
            if stop && (i & 255) == 0 && atom.atomic_load(stop) != 0 { return 0 }
            def id = vertices.index_at(view, i)
            if id < 0 { return 0 }
            def p = vertices.original(view, id)
            def xyz = matrices.mat4_apply_pos(transform, p[0], p[1], p[2])
            if !_vertex(buf, n, xyz[0], xyz[1], xyz[2]) { return 0 }
            n += 1
            i += 1
         }
         if n == limit * 3 { return n }
      }
   }
   n
}

fn decode(str data, str file, ptr stop=0, any prepared=nil) dict {
   if data.len == 0 || data.len > 8388608 || (stop && atom.atomic_load(stop) != 0) { return {} }
   def ptr buf = malloc(36 * limit)
   if !buf { return {} }
   defer { free(buf) }
   def ext = str.lower(path.extname(file))
   mut count = 0
   if ext == ".obj" { count = _obj(data, buf, stop) }
   elif ext == ".stl" { count = _stl(data, buf, stop) }
   elif ext == ".glb" || ext == ".gltf" {
      def document = is_dict(prepared) ? prepared : prepare(data, file, stop)
      count = _gltf(document, buf, stop)
   }
   if count < 3 || count % 3 != 0 { return {} }
   def ptr compact = bytes_new_raw(count * 12 + 1)
   if !compact { return {} }
   mut lo = [1e16, 1e16, 1e16]
   mut hi = [-1e16, -1e16, -1e16]
   for axis in [0, 1, 2] {
      mut i = axis * 4
      mut low = 1e16
      mut high = -1e16
      while i < count * 12 {
         def x = load32_f32(buf, i)
         if x < low { low = x }
         if x > high { high = x }
         i += 12
      }
      lo[axis] = low
      hi[axis] = high
   }
   def extent = max(hi[0] - lo[0], max(hi[1] - lo[1], hi[2] - lo[2]))
   if extent < 1e-12 { return {} }
   ;; Use a fixed bounding sphere so turning a corner toward the camera
   ;; never clips a fitted model or changes the apparent zoom.
   def mx = (hi[0] + lo[0]) * 0.5
   def my = (hi[1] + lo[1]) * 0.5
   def mz = (hi[2] + lo[2]) * 0.5
   mut radius2 = 0.0
   mut offset = 0
   while offset < count * 12 {
      def x = load32_f32(buf, offset) - mx
      def y = load32_f32(buf, offset + 4) - my
      def z = load32_f32(buf, offset + 8) - mz
      def r2 = x * x + y * y + z * z
      if r2 > radius2 { radius2 = r2 }
      offset += 12
   }
   def diameter = 2.0 * sqrt(radius2)
   if diameter < 1e-12 { return {} }
   for axis in [0, 1, 2] {
      def center = (hi[axis] + lo[axis]) * 0.5
      mut i = axis * 4
      while i < count * 12 {
         store32_f32(compact, (load32_f32(buf, i) - center) / diameter, i)
         i += 12
      }
   }
   {"kind":"Model", "points":init_str(compact, count * 12), "triangles":int(count / 3), "limited":count >= limit * 3}
}
