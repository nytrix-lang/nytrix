;; Native procedural glTF 2.0 authoring. The document is editable JSON and
;; the binary payload is accumulated in aligned chunks without quadratic copies.
module core.math.parse.3d.gltf.builder(document,json_doc,push,append_buffer,add_accessor,primitive,pack_f32,pack_uint,extension,binary,model,encode,write_glb)
use core
use core.math (min,max,abs)
use core.math.parse.data.json as json
use core.os (file_exists,file_write,file_remove,file_rename,pid)
use core.os.fs as fs

fn document(str generator="Nytrix procedural glTF") dict {
   "Create a mutable document and binary builder. Add geometry and scene roots explicitly."
   {"doc":{"asset":{"version":"2.0","generator":generator},"scene":0,
         "scenes":[{"nodes":[]}],"nodes":[],"meshes":[],"materials":[],
         "buffers":[{"byteLength":0}],"bufferViews":[],"accessors":[]},
      "chunks":[],"size":0}
}

fn json_doc(dict ctx) dict { ctx.get("doc",{}) }

fn push(dict doc,str key,any value) int {
   "Append to a document array, creating it if needed; return the index."
   mut list items=doc.get(key,[])
   def int index=items.len
   items=items.append(value)
   doc[key]=items
   index
}

fn _aligned(int n) int { (n+3)&(-4) }

fn _update_length(dict ctx) int {
   def dict doc=json_doc(ctx)
   def list buffers=doc["buffers"]
   def dict first=buffers[0]
   def int size=int(ctx["size"])
   first["byteLength"]=size
   size
}

fn append_buffer(dict ctx,any data,dict extra={}) int {
   "Append bytes or a binary string, retaining the data until encode. Return its bufferView."
   if !is_bytes(data) && !is_str(data) { return -1 }
   def int n=len(data)
   if n<=0 { return -1 }
   def int off=_aligned(int(ctx["size"]))
   if off+n>0xffffffff { return -1 }
   def dict view={"buffer":0,"byteOffset":off,"byteLength":n}
   for key in extra.keys() { view[key]=extra[key] }
   view["buffer"]=0
   view["byteOffset"]=off
   view["byteLength"]=n
   mut list chunks=ctx["chunks"]
   chunks=chunks.append([off,data])
   ctx["chunks"]=chunks
   ctx["size"]=off+n
   _update_length(ctx)
   push(json_doc(ctx),"bufferViews",view)
}

fn add_accessor(dict ctx,any data,int component,str shape,int count,dict extra={},dict view_extra={}) int {
   "Append packed data and its glTF accessor. Bounds, normalization and stride are optional metadata."
   if count<=0 { return -1 }
   def int view=append_buffer(ctx,data,view_extra)
   if view<0 { return -1 }
   def dict acc={"bufferView":view,"componentType":component,"type":shape,"count":count}
   for key in extra.keys() { acc[key]=extra[key] }
   acc["bufferView"]=view
   acc["componentType"]=component
   acc["type"]=shape
   acc["count"]=count
   push(json_doc(ctx),"accessors",acc)
}

fn pack_f32(list values) bytes {
   "Pack scalar values into the little-endian glTF FLOAT representation."
   def bytes out=bytes(values.len*4)
   def ptr p=out
   for i in range(values.len) { store32_f32(p,float(values[i]),i*4) }
   out
}

fn pack_uint(list values,int width) bytes {
   "Pack scalar unsigned integer values in 1, 2 or 4 byte lanes."
   if width!=1 && width!=2 && width!=4 { return bytes(0) }
   def bytes out=bytes(values.len*width)
   def ptr p=out
   for i in range(values.len) {
      def int v=int(values[i])
      for j in range(width) { store8(p,(v>>(8*j))&255,i*width+j) }
   }
   out
}

fn extension(dict doc,str key,bool required=false) int {
   def list used=doc.get("extensionsUsed",[])
   if !used.contains(key) { push(doc,"extensionsUsed",key) }
   if required {
      def list req=doc.get("extensionsRequired",[])
      if !req.contains(key) { push(doc,"extensionsRequired",key) }
   }
   0
}

fn _copy_binary(dict ctx,ptr dst) int {
   def int n=_update_length(ctx)
   if n>0 { memset(dst,0,n) }
   def list chunks=ctx["chunks"]
   for chunk in chunks {
      def int off=int(chunk[0])
      def any data=chunk[1]
      def ptr src=data
      memcpy(dst+off,src,len(data))
   }
   n
}

fn binary(dict ctx) bytes {
   "Return the exact buffer payload (internal alignment included, no final GLB padding)."
   def bytes out=bytes(int(ctx["size"]))
   if out.len>0 {
      def ptr dst=out
      _copy_binary(ctx,dst)
   }
   out
}

fn model(dict ctx) dict {
   "Return the editable JSON document and contiguous BIN payload for scene composition."
   {"doc":json_doc(ctx),"bin":binary(ctx)}
}

fn _u32le(ptr p,int off,int value) int {
   for k in range(4) { store8(p,(value>>(k*8))&255,off+k) }
   0
}

fn _omit_empty(str key,any value) bool {
   is_list(value) && len(value)==0 &&
   ["accessors","animations","bufferViews","buffers","cameras","extensionsRequired",
      "extensionsUsed","images","materials","meshes","nodes","samplers","skins","textures"].contains(key)
}

fn _serial_doc(dict ctx,int bin_size) dict {
   ;; The editing context keeps arrays available for appending. The glTF
   ;; schema requires nonempty arrays when present and forbids zero-byte
   ;; buffers; JSON-only scenes are therefore serialized without a BIN chunk.
   def dict source=json_doc(ctx)
   mut bool filter=bin_size==0
   for key in source.keys() {
      if _omit_empty(key,source[key]) { filter=true }
   }
   for scene in source.get("scenes",[]) {
      if scene.contains("nodes") && scene["nodes"].len==0 { filter=true }
   }
   if !filter { return source }
   def dict out=dict(source.len)
   for key in source.keys() {
      def any value=source[key]
      if (key=="buffers" && bin_size==0) || _omit_empty(key,value) { continue }
      if key=="scenes" {
         mut list scenes=[]
         for scene in value {
            if scene.contains("nodes") && scene["nodes"].len==0 {
               def dict clean=dict(scene.len)
               for field in scene.keys() {
                  if field!="nodes" { clean[field]=scene[field] }
               }
               scenes=scenes.append(clean)
            } else { scenes=scenes.append(scene) }
         }
         out[key]=scenes
      } else { out[key]=value }
   }
   out
}

fn encode(dict ctx) bytes {
   "Encode a self-contained GLB in memory; JSON pads with spaces and BIN pads with zeroes."
   def int bin_size=_update_length(ctx)
   def str text=json.json_encode(_serial_doc(ctx,bin_size))
   def int json_size=_aligned(text.len)
   def int padded_bin=_aligned(bin_size)
   def int total=20+json_size+(bin_size>0 ? 8+padded_bin : 0)
   if total>0xffffffff { return bytes(0) }
   def bytes blob=bytes(total)
   def ptr out=blob
   _u32le(out,0,0x46546c67)
   _u32le(out,4,2)
   _u32le(out,8,total)
   _u32le(out,12,json_size)
   _u32le(out,16,0x4e4f534a)
   def ptr src=text
   memcpy(out+20,src,text.len)
   for i in range(text.len,json_size) { store8(out,32,20+i) }
   if bin_size>0 {
      def int off=20+json_size
      _u32le(out,off,padded_bin)
      _u32le(out,off+4,0x004e4942)
      _copy_binary(ctx,out+off+8)
      for i in range(bin_size,padded_bin) { store8(out,0,off+8+i) }
   }
   blob
}

fn write_glb(dict ctx,str path) bool {
   "Write a new GLB via a temporary sibling file; preserve any existing asset."
   if file_exists(path) { return fs.is_file(path) }
   def bytes blob=encode(ctx)
   if blob.len==0 { return false }
   def str temp=path+".tmp-"+to_str(pid())
   if file_exists(temp) { return false }
   if !is_ok(file_write(temp,blob)) { _=file_remove(temp) return false }
   if file_exists(path) { _=file_remove(temp) return fs.is_file(path) }
   if !is_ok(file_rename(temp,path)) { _=file_remove(temp) return false }
   true
}

fn _floats(list values) bool {
   for v in values {
      if !(is_float(v) || is_int(v)) || !(abs(float(v))<=3.4028234e38) { return false }
   }
   true
}

fn primitive(dict ctx,dict geometry) dict {
   "Pack an indexed triangle mesh once. Reuse the returned accessor references
   for multiple material variants. Invalid input returns {} before any writes."
   def list p=geometry.get("positions",[])
   def list n=geometry.get("normals",[])
   def list uv=geometry.get("uv",[])
   def list ix=geometry.get("indices",[])
   def int count=p.len/3
   if count<3 || p.len%3!=0 || n.len!=p.len || ix.len==0 || ix.len%3!=0 { return {} }
   if uv.len>0 && uv.len!=2*count { return {} }
   ;; The maximum unsigned integer of the selected type is reserved by glTF.
   def int width=count<=65535 ? 2 : 4
   if _aligned(int(ctx["size"]))+4*(p.len+n.len+uv.len)+width*ix.len>0xffffffff { return {} }
   ;; Pack and validate positions, bounds, normals and indices in one pass.
   def bytes pos_b=bytes(p.len*4)
   def bytes nor_b=bytes(n.len*4)
   def bytes uv_b=bytes(uv.len*4)
   def bytes idx_b=bytes(ix.len*width)
   mut f64 lx=1e38,ly=1e38,lz=1e38
   mut f64 hx=-1e38,hy=-1e38,hz=-1e38
   mut int i=0
   while i<count {
      def int k=i*3
      def any p0=p[k],p1=p[k+1],p2=p[k+2]
      if !(is_float(p0) || is_int(p0)) || !(is_float(p1) || is_int(p1)) || !(is_float(p2) || is_int(p2)) { return {} }
      def f64 x=float(p0),y=float(p1),z=float(p2)
      if !(abs(x)<=3.4028234e38) || !(abs(y)<=3.4028234e38) || !(abs(z)<=3.4028234e38) { return {} }
      if x<lx { lx=x }
      if y<ly { ly=y }
      if z<lz { lz=z }
      if x>hx { hx=x }
      if y>hy { hy=y }
      if z>hz { hz=z }
      def int o=k*4
      store32_f32(pos_b,x,o) store32_f32(pos_b,y,o+4) store32_f32(pos_b,z,o+8)
      def any n0=n[k],n1=n[k+1],n2=n[k+2]
      if !(is_float(n0) || is_int(n0)) || !(is_float(n1) || is_int(n1)) || !(is_float(n2) || is_int(n2)) { return {} }
      def f64 nx=float(n0),ny=float(n1),nz=float(n2)
      if !(abs(nx)<=3.4028234e38) || !(abs(ny)<=3.4028234e38) || !(abs(nz)<=3.4028234e38) { return {} }
      def f64 length2=nx*nx+ny*ny+nz*nz
      if abs(length2-1.0)>0.0005 { return {} }
      store32_f32(nor_b,nx,o) store32_f32(nor_b,ny,o+4) store32_f32(nor_b,nz,o+8)
      i+=1
   }
   mut int j=0
   while j<uv.len {
      def any v=uv[j]
      if !(is_float(v) || is_int(v)) { return {} }
      def f64 fv=float(v)
      if !(abs(fv)<=3.4028234e38) { return {} }
      store32_f32(uv_b,fv,j*4)
      j+=1
   }
   j=0
   while j<ix.len {
      def any raw=ix[j]
      if !is_int(raw) { return {} }
      def int v=int(raw)
      if v<0 || v>=count { return {} }
      def int o=j*width
      store8(idx_b,v&255,o)
      store8(idx_b,(v>>8)&255,o+1)
      if width==4 { store8(idx_b,(v>>16)&255,o+2) store8(idx_b,(v>>24)&255,o+3) }
      j+=1
   }
   def dict attrs={}
   def dict vertex={"target":34962}
   attrs["POSITION"]=add_accessor(ctx,pos_b,5126,"VEC3",count,{"min":[lx,ly,lz],"max":[hx,hy,hz]},vertex)
   attrs["NORMAL"]=add_accessor(ctx,nor_b,5126,"VEC3",count,{},vertex)
   if uv.len>0 { attrs["TEXCOORD_0"]=add_accessor(ctx,uv_b,5126,"VEC2",count,{},vertex) }
   def int indices=add_accessor(ctx,idx_b,width==2 ? 5123 : 5125,"SCALAR",ix.len,{},{"target":34963})
   {"attributes":attrs,"indices":indices}
}
