;; Read-only views borrow the loaded glTF buffers. Edits live in sparse history
;; until export forks only the selected node's mesh and position accessor.
module core.math.parse.3d.gltf.vertices(open_mesh, original, position, index_at, change, history, save_copy)
use core
use core.math (min, max)
use core.math.float (is_nan, is_inf)
use core.encoding as codec
use core.math.parse.3d.gltf.shared as shared
use core.math.parse.3d.gltf.copies as copies

fn _view(dict g, int id, bool points) dict {
   if id < 0 { return {} }
   def acc = g.get("accessors",[]).get(id,{})
   def view = int(acc.get("bufferView",-1))
   if view < 0 || acc.contains("sparse") || acc.get("normalized",false) { return {} }
   def bv = g.get("bufferViews",[]).get(view,{})
   def buffer = int(bv.get("buffer",0))
   if buffer < 0 || bv.contains("extensions") { return {} }
   def blob = g.get("_ny_buffer_data",[]).get(buffer,0)
   if !is_dict(blob) || !blob.get("ptr",0) { return {} }
   def comp = int(acc.get("componentType",0))
   if points {
      if comp != 5126 || acc.get("type","") != "VEC3" { return {} }
   } elif (comp != 5121 && comp != 5123 && comp != 5125) || acc.get("type","") != "SCALAR" { return {} }
   def size = points ? 12 : shared._gltf_comp_size(comp)
   def count = int(acc.get("count",0))
   def stride = int(bv.get("byteStride",size))
   def base = int(bv.get("byteOffset",0))
   def offset = int(acc.get("byteOffset",0))
   def length = int(bv.get("byteLength",0))
   if stride < size || stride > 252 || count < 1 || count > 16777216 { return {} }
   if base < 0 || offset < 0 || length < size || base > int(blob.get("len",0))-length { return {} }
   if offset > length-size-(count-1)*stride { return {} }
   {"ptr":blob.get("ptr"),"start":base+offset,"count":count,"stride":stride,"comp":comp}
}

fn open_mesh(dict data, int node, int primitive=0) dict {
   def g = data.get("gltf",{})
   if node < 0 || primitive < 0 { return {} }
   def n = g.get("nodes",[]).get(node,{})
   def mesh = int(n.get("mesh",-1))
   if mesh < 0 || n.contains("skin") || n.get("extensions",{}).contains("EXT_mesh_gpu_instancing") { return {} }
   def parts = g.get("meshes",[]).get(mesh,{}).get("primitives",[])
   def part = parts.get(primitive,{})
   if part.contains("targets") || part.get("mode",4)!=4 || part.get("extensions",{}).contains("KHR_draco_mesh_compression") { return {} }
   def id = int(part.get("attributes",{}).get("POSITION",-1))
   def p = _view(g,id,true)
   if p.len == 0 { return {} }
   def indices = _view(g,int(part.get("indices",-1)),false)
   if part.contains("indices") && indices.len == 0 { return {} }
   def count = int(indices.get("count",p.get("count")))
   if count % 3 != 0 { return {} }
   {"node":node,"mesh":mesh,"primitive":primitive,"parts":parts.len,"id":id,
      "points":p,"count":p.get("count"),"indices":indices,"corners":count,
      "selected":0,"changes":{},"undo":[],"redo":[]}
}

fn index_at(dict edit, int corner) int {
   if corner < 0 || corner >= int(edit.get("corners",0)) { return -1 }
   def view = edit.get("indices")
   if view.len == 0 { return corner }
   def id = shared._gltf_read_index_acc(view.get("ptr"),int(view.get("start"))+corner*int(view.get("stride")),int(view.get("comp")))
   id >= 0 && id < int(edit.get("count")) ? id : -1
}

fn original(dict edit, int id) list {
   if id < 0 || id >= int(edit.get("count",0)) { return [] }
   def p = edit.get("points")
   def off = int(p.get("start")) + id*int(p.get("stride"))
   def raw = p.get("ptr")
   [load32_f32(raw,off),load32_f32(raw,off+4),load32_f32(raw,off+8)]
}

fn position(dict edit, int id) list {
   def changes = edit.get("changes",{})
   if changes.contains(to_str(id)) { return changes.get(to_str(id)) }
   original(edit,id)
}

fn _apply(dict edit, int id, list next) {
   def changes = edit.get("changes")
   changes[to_str(id)] = next
   edit["selected"] = id
   edit["message"] = ""
   edit["saved_path"] = ""
}

fn change(dict edit, int id, list xyz, bool begin=true) bool {
   def before = position(edit,id)
   if before.len != 3 || xyz.len != 3 { return false }
   for v in xyz { if is_nan(v) || is_inf(v) || abs(float(v)) > 3.4e38 { return false } }
   ;; GUI numeric fields and raw F32 loads can have distinct runtime tags.
   ;; Only numeric changes start a transaction or invalidate the redo stack.
   if abs(float(before[0])-float(xyz[0]))<=1e-12 && abs(float(before[1])-float(xyz[1]))<=1e-12 &&
   abs(float(before[2])-float(xyz[2]))<=1e-12 { return false }
   def undo = edit.get("undo")
   if begin || undo.len == 0 || undo[undo.len-1][0]!=id {
      mut retained = []
      mut i = max(0,undo.len-63)
      while i < undo.len { retained=retained.append(undo[i]) i+=1 }
      edit["undo"] = retained.append([id,before])
   }
   edit["redo"] = []
   _apply(edit,id,xyz)
   true
}

fn history(dict edit, bool redo) bool {
   def src = redo ? "redo" : "undo"
   def dst = redo ? "undo" : "redo"
   def stack = edit.get(src,[])
   if stack.len == 0 { return false }
   def item = stack[stack.len-1]
   def id = int(item[0])
   edit[dst] = edit.get(dst,[]).append([id,position(edit,id)])
   mut rest = []
   mut i = 0
   while i+1 < stack.len { rest=rest.append(stack[i]) i+=1 }
   edit[src] = rest
   _apply(edit,id,item[1])
   true
}

fn save_copy(dict edit, str source, str dest) bool {
   def count = int(edit.get("count",0))
   if count < 1 { return false }
   def file = copies.read_source(source,dest)
   if file.len == 0 { return false }
   def doc = file.get("doc")
   def node = doc.get("nodes",[]).get(edit.get("node"),{})
   if node.get("mesh",-1) != edit.get("mesh") { return false }
   def meshes = doc.get("meshes")
   mut dict mesh = clone(meshes[edit.get("mesh")])
   mut list parts = clone(mesh.get("primitives"))
   def k = int(edit.get("primitive"))
   if k >= parts.len { return false }
   mut dict part = clone(parts[k])
   mut dict attrs = clone(part.get("attributes"))
   if attrs.get("POSITION",-1) != edit.get("id") { return false }
   def buf = malloc(count*12)
   if !buf { return false }
   defer { free(buf) }
   mut list lo = [0.0,0.0,0.0]
   mut list hi = [0.0,0.0,0.0]
   mut i = 0
   while i < count {
      def xyz = position(edit,i)
      mut axis = 0
      while axis < 3 {
         def value = float(xyz[axis])
         if is_nan(value) || is_inf(value) { return false }
         store32_f32(buf,value,12*i+4*axis)
         def stored = load32_f32(buf,12*i+4*axis)
         if i == 0 || stored < float(lo[axis]) { lo[axis] = stored }
         if i == 0 || stored > float(hi[axis]) { hi[axis] = stored }
         axis+=1
      }
      i+=1
   }
   def uri = "data:application/octet-stream;base64,"+codec.base64_encode(buf,count*12)
   def buffers = doc.get("buffers")
   def views = doc.get("bufferViews")
   def accs = doc.get("accessors")
   attrs["POSITION"] = accs.len
   part["attributes"] = attrs
   parts[k] = part
   mesh["primitives"] = parts
   node["mesh"] = meshes.len
   doc["meshes"] = meshes.append(mesh)
   doc["accessors"] = accs.append({"bufferView":views.len,"componentType":5126,"count":count,"type":"VEC3","min":lo,"max":hi})
   doc["bufferViews"] = views.append({"buffer":buffers.len,"byteLength":12*count,"target":34962})
   doc["buffers"] = buffers.append({"uri":uri,"byteLength":12*count})
   copies.write_copy(file)
}
