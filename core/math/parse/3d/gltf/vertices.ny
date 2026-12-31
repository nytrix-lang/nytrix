;; Read-only views borrow the loaded glTF buffers. Edits live in sparse history
;; until export forks only the selected node's mesh and position accessor.
module core.math.parse.3d.gltf.vertices(open_mesh, uv, transform, project_uv, original, position, index_at, change, history, save_copy)
use core
use core.math (min, max)
use core.math.float (is_nan, is_inf)
use core.encoding as codec
use core.math.parse.3d.gltf.shared as shared
use core.math.parse.3d.gltf.copies as copies

fn _view(dict g, int id, bool points,bool texture=false) dict {
   if id < 0 { return {} }
   def acc = g.get("accessors",[]).get(id,{})
   def view = int(acc.get("bufferView",-1))
   if view < 0 || acc.contains("sparse") || (!texture && acc.get("normalized",false)) { return {} }
   def bv = g.get("bufferViews",[]).get(view,{})
   def buffer = int(bv.get("buffer",0))
   if buffer < 0 || bv.contains("extensions") { return {} }
   def blob = g.get("_ny_buffer_data",[]).get(buffer,0)
   if !is_dict(blob) || !blob.get("ptr",0) { return {} }
   def comp = int(acc.get("componentType",0))
   if texture {
      if acc.get("type","")!="VEC2" || (comp!=5126 && !((comp==5121 || comp==5123) && acc.get("normalized",false))) { return {} }
   } elif points {
      if comp != 5126 || acc.get("type","") != "VEC3" { return {} }
   } elif (comp != 5121 && comp != 5123 && comp != 5125) || acc.get("type","") != "SCALAR" { return {} }
   def size = points ? 12 : shared._gltf_comp_size(comp)*(texture ? 2 : 1)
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
   def tex=_view(g,int(part.get("attributes",{}).get("TEXCOORD_0",-1)),false,true)
   {"texcoords":tex.get("count",0)==p.get("count") ? tex : {},"uv_edits":{},"projection":[],
      "material":part.get("material",-1),"node":node,"mesh":mesh,"primitive":primitive,"parts":parts.len,"id":id,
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
   ;; History snapshots can share the previous sparse map.
   def copy_map=clone(changes)
   copy_map[to_str(id)] = next
   edit["changes"]=copy_map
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

fn uv(dict edit,int i) list {
   if i<0 || i>=int(edit.get("count",0)) { return [] }
   def v=edit.get("uv_edits",{}).get(to_str(i),[])
   if v.len==2 { return v }
   def map=edit.get("projection",[])
   if map.len==6 {
      def p=original(edit,i)
      return [(float(p[map[0]])-map[2])*map[4],1.0-(float(p[map[1]])-map[3])*map[5]]
   }
   def t=edit.get("texcoords",{})
   if t.len==0 { return [] }
   def int at=int(t.get("start"))+i*int(t.get("stride"))
   def ptr p=t.get("ptr")
   if t.get("comp")==5121 { return [float(load8(p,at))/255.0,float(load8(p,at+1))/255.0] }
   if t.get("comp")==5123 { return [float(load16(p,at))/65535.0,float(load16(p,at+2))/65535.0] }
   [load32_f32(p,at),load32_f32(p,at+4)]
}

;; Multi-point operations and UV edits have one undo entry per gesture.
;; The older single-vertex records remain compatible.
fn _batch(dict edit,str field,dict values,bool begin) {
   def stack=edit.get("undo",[])
   if begin || stack.len==0 || stack[stack.len-1][0]!= -1 || stack[stack.len-1][1]!=field {
      edit["undo"]=slice(stack,max(0,stack.len-63),stack.len).append([-1,field,edit.get(field,{}),edit.get("projection",[]),edit.get("selected",0),edit.get("group",[]),edit.get("component",0)])
   }
   edit[field]=values
   edit["redo"]=[] edit["message"]="" edit["saved_path"]=""
}

fn transform(dict edit,list ids,list points,bool texture=false,bool begin=true) bool {
   if ids.len==0 || points.len!=ids.len { return false }
   def field=texture ? "uv_edits" : "changes"
   def next=clone(edit.get(field,{}))
   mut changed=false
   for k in range(ids.len) {
      def int id=int(ids[k])
      def before=texture ? uv(edit,id) : position(edit,id)
      def p=points[k]
      if before.len!=(texture ? 2 : 3) || p.len!=before.len { return false }
      for j in range(p.len) {
         def f64 v=float(p[j])
         if is_nan(v) || is_inf(v) || abs(v)>3.4e38 { return false }
         if abs(float(before[j])-v)>1e-12 { changed=true }
      }
      next[to_str(id)]=p
   }
   if !changed { return false }
   _batch(edit,field,next,begin)
   true
}

fn project_uv(dict edit,int u,int v) bool {
   if u<0 || u>2 || v<0 || v>2 || u==v || edit.get("count",0)<1 { return false }
   mut f64 x0=1e40,y0=1e40,x1= -1e40,y1= -1e40
   for i in range(edit["count"]) {
      def p=original(edit,i)
      def f64 x=float(p[u]),y=float(p[v])
      x0=min(x0,x) y0=min(y0,y) x1=max(x1,x) y1=max(y1,y)
   }
   if x1-x0<=1e-9 || y1-y0<=1e-9 { return false }
   _batch(edit,"uv_edits",{},true)
   edit["projection"]=[u,v,x0,y0,1.0/(x1-x0),1.0/(y1-y0)]
   true
}

fn history(dict edit, bool redo) bool {
   def src = redo ? "redo" : "undo"
   def dst = redo ? "undo" : "redo"
   def stack = edit.get(src,[])
   if stack.len == 0 { return false }
   def item = stack[stack.len-1]
   def id = int(item[0])
   if id== -1 {
      def field=item[1]
      edit[dst]=edit.get(dst,[]).append([-1,field,edit.get(field,{}),edit.get("projection",[]),edit.get("selected",0),edit.get("group",[]),edit.get("component",0)])
      edit[field]=item[2] edit["projection"]=item[3] edit["selected"]=item[4]
      edit[src]=slice(stack,0,stack.len-1)
      edit["message"]="" edit["saved_path"]="" edit["group"]=item[5] edit["component"]=item[6]
      return true
   }
   edit[dst] = edit.get(dst,[]).append([id,position(edit,id)])
   mut rest = []
   mut i = 0
   while i+1 < stack.len { rest=rest.append(stack[i]) i+=1 }
   edit[src] = rest
   edit["group"]=[]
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
   if edit.get("uv_edits",{}).len>0 || edit.get("projection",[]).len>0 {
      ;; Reuse the position scratch after encoding. Fork UV0 only on
      ;; the copied primitive and preserve other UV sets and materials.
      for j in range(count) {
         def pair=uv(edit,j)
         if pair.len!=2 { return false }
         store32_f32(buf,float(pair[0]),8*j)
         store32_f32(buf,float(pair[1]),8*j+4)
      }
      def tex="data:application/octet-stream;base64,"+codec.base64_encode(buf,count*8)
      attrs["TEXCOORD_0"]=doc["accessors"].len
      doc["accessors"]=doc["accessors"].append({"bufferView":doc["bufferViews"].len,"componentType":5126,"count":count,"type":"VEC2"})
      doc["bufferViews"]=doc["bufferViews"].append({"buffer":doc["buffers"].len,"byteLength":8*count,"target":34962})
      doc["buffers"]=doc["buffers"].append({"uri":tex,"byteLength":8*count})
   }
   copies.write_copy(file)
}
