;; Editable self-contained glTF 2.0 composition. An imported scene is copied,
;; never mutated. Use the same {doc,bin} contract as gltf.builder.model.
module core.math.parse.3d.gltf.compose(new_model,open_model,decode_model,append_model,append_batch,compact_model,write_model,encode_model,bounds,add_camera,frame_camera)
use core
use core.math (sqrt,min,max,abs,tan)
use core.math.bin (u32le)
use core.math.parse.data.json as json
use core.math.parse.3d.gltf.compose_refs as refs
use core.math.parse.3d.gltf.math as gm
use core.math.parse.3d.gltf.builder as builder
use core.math.parse.3d.gltf.source as source
use core.os (file_exists)
use core.str as str

fn _error(str message) dict { {"ok":false,"error":message} }

fn _boxed_index(int index) any { index }

fn new_model(str name="Scene") dict {
   "Create a mutable document with one empty scene and an embedded BIN payload."
   {"doc":{"asset":{"version":"2.0","generator":"Nytrix glTF composition"},
         "scene":0,"scenes":[{"name":name,"nodes":[]}],"buffers":[{"byteLength":0}]},
      "bin":bytes(0),"ok":true}
}

fn _copy_range(any raw,int start,int count) bytes {
   def bytes out=bytes(count)
   if count>0 {
      def ptr src=raw
      def ptr dst=out
      memcpy(dst,src+start,count)
   }
   out
}

fn _slice_text(any raw,int start,int count) str {
   if count<=0 { return "" }
   def out=malloc(count+1)
   if !out { return "" }
   init_str(out,count)
   def ptr src=raw
   memcpy(out,src+start,count)
   store8(out,0,count)
   out
}

fn _validate(dict doc,any binary) str {
   if !is_bytes(binary) && !is_str(binary) { return "Invalid BIN payload" }
   if doc.get("asset",{}).get("version","")!="2.0" { return "Expected glTF 2.0" }
   def ext_error=refs.check_extensions(doc)
   if ext_error.len>0 { return ext_error }
   for table in refs.tables() {
      if table=="lights" || table=="variants" { continue }
      if !is_list(doc.get(table,[])) { return "Invalid "+table+" table" }
   }
   def buffers=doc.get("buffers",[])
   if !is_list(buffers) || buffers.len>1 { return "Expected one embedded buffer" }
   if buffers.len==0 {
      if len(binary)>0 || doc.get("bufferViews",[]).len>0 { return "Missing embedded buffer" }
   } else {
      def buffer=buffers[0]
      if refs.present(buffer,"uri") { return "External or URI buffers are unsupported" }
      if buffer.get("byteLength",-1)!=len(binary) { return "BIN length does not match buffer" }
   }
   for image in doc.get("images",[]) {
      def uri=image.get("uri","")
      if refs.present(image,"uri") && (!is_str(uri) || !str.startswith(uri,"data:")) {
         return "External image URI is unsupported"
      }
   }
   for view in doc.get("bufferViews",[]) {
      def offset=view.get("byteOffset",0)
      def count=view.get("byteLength",0)
      if view.get("buffer",-1)!=0 || !is_int(offset) || !is_int(count) || offset<0 || count<=0 || offset>len(binary) || count>len(binary)-offset {
         return "Invalid embedded bufferView range"
      }
   }
   ""
}

fn decode_model(any raw) dict {
   "Read an embedded GLB. Unknown chunks and extension references are refused."
   if !is_str(raw) && !is_bytes(raw) { return _error("Expected GLB bytes") }
   if len(raw)<20 || u32le(raw,0)!=0x46546c67 || u32le(raw,4)!=2 || u32le(raw,8)!=len(raw) {
      return _error("Invalid GLB 2.0 header")
   }
   def int json_size=u32le(raw,12)
   if u32le(raw,16)!=0x4e4f534a || json_size<=0 || json_size%4!=0 || json_size>len(raw)-20 {
      return _error("Invalid GLB JSON chunk")
   }
   def doc=json.json_decode(_slice_text(raw,20,json_size))
   if !is_dict(doc) { return _error("Invalid glTF JSON") }
   def int tail=20+json_size
   mut binary=bytes(0)
   if tail<len(raw) {
      if len(raw)-tail<8 || u32le(raw,tail+4)!=0x004e4942 { return _error("Unsupported GLB chunk") }
      def int size=u32le(raw,tail)
      if size%4!=0 || size!=len(raw)-tail-8 { return _error("Invalid GLB BIN chunk") }
      def buffers=doc.get("buffers",[])
      if buffers.len!=1 { return _error("Expected one embedded buffer") }
      def n=buffers[0].get("byteLength",-1)
      if !is_int(n) || n<0 || n>size || size-n>3 { return _error("Invalid declared BIN length") }
      binary=_copy_range(raw,tail+8,int(n))
   }
   def err=_validate(doc,binary)
   if err.len>0 { return _error(err) }
   {"doc":doc,"bin":binary,"ok":true}
}

fn open_model(str path) dict {
   "Open a self-contained GLB through the shared file/memory source seam."
   def input=source.read(path)
   if is_err(input) { return _error("Unable to read GLB: "+path) }
   decode_model(unwrap(input))
}

fn _merge_table(dict dest,dict src,str key) {
   mut list values=dest.get(key,[])
   for v in src.get(key,[]) { values=values.append(v) }
   if values.len>0 { _=dict_set(dest,key,values) }
}

fn _merge_extensions(dict dest,dict src) str {
   for key in ["extensionsUsed","extensionsRequired"] {
      mut list names=dest.get(key,[])
      for name in src.get(key,[]) {
         if !names.contains(name) { names=names.append(name) }
      }
      if names.len>0 { _=dict_set(dest,key,names) }
   }
   def dict from_ext=src.get("extensions",{})
   mut dict into_ext=dest.get("extensions",{})
   for ext in dict_keys(from_ext) {
      mut key=""
      if ext=="KHR_lights_punctual" { key="lights" }
      if ext=="KHR_materials_variants" { key="variants" }
      if key=="" { return "Unsupported root extension: "+ext }
      def from=from_ext.get(ext)
      if !is_dict(from) { return "Invalid root extension" }
      def into=into_ext.get(ext,{})
      _merge_table(into,from,key)
      _=dict_set(into_ext,ext,into)
   }
   if into_ext.len>0 { _=dict_set(dest,"extensions",into_ext) }
   ""
}

fn _wrapper(dict doc,list roots,dict options) list {
   if roots.len==0 { return roots }
   if !refs.present(options,"matrix") && !refs.present(options,"translation") && !refs.present(options,"scale") && !refs.present(options,"rotation") { return roots }
   def dict node={"name":options.get("name","Imported model"),"children":roots}
   for key in ["matrix","translation","scale","rotation"] {
      if refs.present(options,key) { _=dict_set(node,key,refs.copy_doc(dict_get(options,key,0))) }
   }
   def int index=builder.push(doc,"nodes",node)
   mut list placed=[]
   placed=placed.append(_boxed_index(index))
   placed
}

fn _set_buffer(dict doc,int size) {
   if size>0 { _=dict_set(doc,"buffers",[{"byteLength":size}]) }
   else { _=dict_set(doc,"buffers",[]) }
}

fn _trim_table(dict doc,str table) str {
   def lengths=refs.sizes(doc)
   def collect=refs.context(lengths,{}, {},table)
   def err=refs.rewrite(doc,collect)
   if err!="" { return err }
   def seen=collect["seen"]
   def list old=doc.get(table,[])
   mut list kept=[]
   def map={}
   for i in range(old.len) {
      if refs.present(seen,to_str(i)) {
         _=dict_set(map,to_str(i),_boxed_index(kept.len))
         kept=kept.append(old.get(i))
      }
   }
   if kept.len==0 { _=dict_remove(doc,table) }
   else { _=dict_set(doc,table,kept) }
   def mappings={}
   _=dict_set(mappings,table,map)
   refs.rewrite(doc,refs.context(lengths,{},mappings))
}

fn _exclude_cameras(dict doc) str {
   ;; A camera can share a node with a mesh, a joint or a parent transform.
   ;; Only disconnect camera-only leaves. A skin or animation may still
   ;; reference their transforms, in which case the remapper retains them.
   def nodes=doc.get("nodes",[])
   def leaves={}
   for i in range(nodes.len) {
      def node=nodes[i]
      if !refs.present(node,"camera") { continue }
      _=dict_remove(node,"camera")
      if !refs.present(node,"mesh") && !refs.present(node,"skin") && node.get("children",[]).len==0 && node.get("extensions",{}).len==0 {
         _=dict_set(leaves,to_str(i),true)
      }
   }
   for table in ["nodes","scenes"] {
      def key=table=="nodes" ? "children" : "nodes"
      for item in doc.get(table,[]) {
         if !refs.present(item,key) { continue }
         mut list kept=[]
         for child in item.get(key,[]) {
            if !leaves.contains(to_str(child)) { kept=kept.append(_boxed_index(int(child))) }
         }
         if kept.len==0 { _=dict_remove(item,key) }
         else { _=dict_set(item,key,kept) }
      }
   }
   def issue=_trim_table(doc,"nodes")
   if issue!="" { return issue }
   _trim_table(doc,"cameras")
}

fn append_batch(dict dest,list imports) dict {
   "Atomically place a list of {model,options} imports with one document copy
   and one aligned BIN allocation. The destination stays unchanged on failure."
   if !is_dict(dest.get("doc")) { return _error("Missing destination document") }
   def old=dest.get("bin",bytes(0))
   def error=_validate(dest["doc"],old)
   if error!="" { return _error(error) }
   mut int total=len(old)
   for entry in imports {
      if !is_dict(entry) || !is_dict(entry.get("model")) || !is_dict(entry.get("options",{})) { return _error("Invalid import") }
      def src=entry["model"]
      if !is_dict(src.get("doc")) { return _error("Missing editable source") }
      def bin=src.get("bin",bytes(0))
      def problem=_validate(src["doc"],bin)
      if problem!="" { return _error(problem) }
      total=((total+3)&(-4))+len(bin)
      if total>0xffffffff { return _error("GLB buffer exceeds 32-bit limit") }
   }
   def dict output=refs.copy_doc(dest["doc"])
   def bytes binary=bytes(total)
   def ptr dst=binary
   mut int offset=len(old)
   if offset>0 {
      def ptr origin=old
      memcpy(dst,origin,offset)
   }
   mut list results=[]
   for entry in imports {
      def src=entry["model"]
      def bin=src.get("bin",bytes(0))
      def int aligned=(offset+3)&(-4)
      def item=_place(output,src["doc"],entry.get("options",{}),aligned)
      if !item.get("ok",false) { return item }
      if aligned>offset { memset(dst+offset,0,aligned-offset) }
      if len(bin)>0 {
         def ptr origin=bin
         memcpy(dst+aligned,origin,len(bin))
      }
      offset=aligned+len(bin)
      results=results.append(item)
   }
   _set_buffer(output,total)
   _=dict_set(dest,"doc",output)
   _=dict_set(dest,"bin",binary)
   _=dict_set(dest,"ok",true)
   {"ok":true,"results":results}
}

fn append_model(dict dest,dict src,dict options={}) dict {
   "Attach a source scene to options.scene or append scenes separately.
   Select source_scene, exclude_cameras, prefix and optional matrix or TRS.
   Returns the roots, scenes and table offsets of the placed model."
   def result=append_batch(dest,[{"model":src,"options":options}])
   if !result.get("ok",false) { return result }
   result["results"][0]
}

fn _place(dict output,dict source_doc,dict options,int byte_offset) dict {
   mut int source_index=int(options.get("source_scene",-1))
   if source_index<0 { source_index=int(source_doc.get("scene",0)) }
   def int target_index=int(options.get("scene",-1))
   def source_scenes=source_doc.get("scenes",[])
   def old_scenes=output.get("scenes",[])
   if source_index<0 || source_index>=source_scenes.len || target_index < -1 || target_index>=old_scenes.len { return _error("Invalid source or destination scene") }
   def bool separate=target_index<0
   def bool all_scenes=separate && !refs.present(options,"source_scene")
   def bool transformed=refs.present(options,"matrix") || refs.present(options,"translation") || refs.present(options,"scale") || refs.present(options,"rotation")
   if transformed && all_scenes && source_scenes.len>1 { return _error("Choose source_scene for placement of a multi-scene model") }
   if refs.present(options,"matrix") && (refs.present(options,"translation") || refs.present(options,"scale") || refs.present(options,"rotation")) { return _error("Matrix and TRS placement cannot be combined") }
   for field in ["matrix","translation","scale","rotation"] {
      if refs.present(options,field) {
         def n=field=="matrix" ? 16 : field=="rotation" ? 4 : 3
         def value=dict_get(options,field,0)
         if !is_list(value) || len(value)!=n { return _error("Invalid placement "+field) }
      }
   }
   def dict imported=refs.copy_doc(source_doc)
   if options.get("exclude_cameras",false) && imported.get("cameras",[]).len>0 {
      def issue=_exclude_cameras(imported)
      if issue!="" { return _error(issue) }
   }
   def offsets=refs.sizes(output)
   def lengths=refs.sizes(imported)
   ;; A pointer to a scene can only be preserved if that scene has an
   ;; actual output index. Attaching roots merges the selected scene into
   ;; the target; references to omitted source scenes must fail explicitly.
   def mappings={}
   if !all_scenes {
      def scenes_map={}
      _=dict_set(scenes_map,to_str(source_index),_boxed_index(separate ? int(offsets.get("scenes")) : target_index))
      _=dict_set(mappings,"scenes",scenes_map)
   }
   def ctx=refs.context(lengths,offsets,mappings)
   def rewrite_error=refs.rewrite(imported,ctx)
   if rewrite_error.len>0 { return _error(rewrite_error) }
   for view in imported.get("bufferViews",[]) {
      _=dict_set(view,"byteOffset",view.get("byteOffset",0)+byte_offset)
   }
   def prefix=to_str(options.get("prefix",""))
   if prefix.len>0 {
      mut index=0
      for node in imported.get("nodes",[]) {
         _=dict_set(node,"name",prefix+to_str(node.get("name",index)))
         index+=1
      }
      for clip in imported.get("animations",[]) { _=dict_set(clip,"name",prefix+to_str(clip.get("name","Animation"))) }
   }
   for table in refs.tables() {
      if table=="scenes" || table=="lights" || table=="variants" { continue }
      _merge_table(output,imported,table)
   }
   def ext_error=_merge_extensions(output,imported)
   if ext_error.len>0 { return _error(ext_error) }
   mut list imported_scenes=[]
   mut list chosen_roots=[]
   mut index=0
   for scene in imported.get("scenes",[]) {
      if all_scenes || index==source_index {
         mut list roots=[]
         for root in scene.get("nodes",[]) {
            roots=roots.append(root)
         }
         roots=_wrapper(output,roots,options)
         if index==source_index { chosen_roots=roots }
         if separate {
            _=dict_set(scene,"nodes",roots)
            if refs.present(options,"name") { _=dict_set(scene,"name",options.get("name")) }
            if refs.present(options,"studyFile") || refs.present(options,"expected") {
               def extra=scene.get("extras",{})
               if !is_dict(extra) { return _error("Scene extras must be an object") }
               for field in ["studyFile","expected"] {
                  if refs.present(options,field) { _=dict_set(extra,field,dict_get(options,field,0)) }
               }
               _=dict_set(scene,"extras",extra)
            }
            imported_scenes=imported_scenes.append(_boxed_index(builder.push(output,"scenes",scene)))
         } else {
            def dict target=output.get("scenes",[]).get(target_index)
            mut list new_roots=target.get("nodes",[])
            for root_i in range(roots.len) {
               def int id=int(roots.get(root_i))
               new_roots=new_roots.append(_boxed_index(id))
            }
            _=dict_set(target,"nodes",new_roots)
            imported_scenes=imported_scenes.append(_boxed_index(target_index))
         }
      }
      index+=1
   }
   {"ok":true,"roots":chosen_roots,"scenes":imported_scenes,"offsets":offsets}
}

fn compact_model(dict model) bool {
   "Discard unreferenced geometry/material/image resources and pack the live BIN."
   if !is_dict(model.get("doc")) { return false }
   def binary=model.get("bin",bytes(0))
   if _validate(model["doc"],binary).len>0 { return false }
   def dict doc=refs.copy_doc(model["doc"])
   for table in ["cameras","meshes","materials","textures","images","samplers","accessors","bufferViews"] {
      if _trim_table(doc,table)!="" { return false }
   }
   mut int size=0
   def views=doc.get("bufferViews",[])
   for view in views { size=((size+3)&(-4))+int(view["byteLength"]) }
   def bytes packed=bytes(size)
   def ptr dst=packed
   def ptr src=binary
   if size>0 { memset(dst,0,size) }
   mut int off=0
   for view in views {
      off=(off+3)&(-4)
      def int n=int(view["byteLength"])
      memcpy(dst+off,src+int(view.get("byteOffset",0)),n)
      _=dict_set(view,"byteOffset",off)
      off+=n
   }
   _set_buffer(doc,size)
   _=dict_set(model,"doc",doc)
   _=dict_set(model,"bin",packed)
   true
}

fn _export_context(dict model) dict {
   if !is_dict(model.get("doc")) { return {} }
   def binary=model.get("bin",bytes(0))
   def error=_validate(model["doc"],binary)
   if error.len>0 { return {} }
   def dict doc=refs.copy_doc(model["doc"])
   if refs.rewrite(doc,refs.context(refs.sizes(doc))).len>0 { return {} }
   for table in refs.tables() {
      if table=="lights" || table=="variants" { continue }
      if doc.get(table,[]).len==0 { _=dict_remove(doc,table) }
   }
   for scene in doc.get("scenes",[]) {
      if scene.get("nodes",[]).len==0 { _=dict_remove(scene,"nodes") }
   }
   for key in ["extensionsUsed","extensionsRequired"] {
      if doc.get(key,[]).len==0 { _=dict_remove(doc,key) }
   }
   ;; builder expects a buffer object even for a JSON-only scene.
   if len(binary)==0 { _=dict_set(doc,"buffers",[{"byteLength":0}]) }
   {"doc":doc,"size":len(binary),"chunks":len(binary)>0 ? [[0,binary]] : []}
}

fn encode_model(dict model) bytes {
   def ctx=_export_context(model)
   if ctx.len==0 { return bytes(0) }
   builder.encode(ctx)
}

fn write_model(dict model,str path) bool {
   "Write a new standalone GLB. Existing authored assets are never replaced."
   if file_exists(path) || !str.endswith(str.lower(path),".glb") { return false }
   def ctx=_export_context(model)
   if ctx.len==0 { return false }
   builder.write_glb(ctx,path)
}

fn _expand_bounds(dict result,list p) {
   if !result.get("ok",false) {
      _=dict_set(result,"ok",true)
      _=dict_set(result,"min",[p[0],p[1],p[2]])
      _=dict_set(result,"max",[p[0],p[1],p[2]])
      return
   }
   def list low=result.get("min",[])
   def list high=result.get("max",[])
   for axis in range(3) {
      low[axis]=min(float(low[axis]),float(p[axis]))
      high[axis]=max(float(high[axis]),float(p[axis]))
   }
}

fn _mixed_axes(list m) bool {
   ;; For axis permutations and rescaling, accessor extrema are already exact.
   for i in range(3) {
      mut int terms=0
      for j in range(3) { if float(m[i+j*4])!=0.0 { terms+=1 } }
      if terms>1 { return true }
   }
   false
}

fn _vertex_bounds(dict doc,any binary,dict accessor,list m,dict result) bool {
   if accessor.get("componentType")!=5126 || accessor.get("type")!="VEC3" || accessor.contains("sparse") { return false }
   def int idx=int(accessor.get("bufferView",-1))
   def list views=doc.get("bufferViews",[])
   if idx<0 || idx>=views.len || !is_bytes(binary) { return false }
   def dict view=views[idx]
   def int base=int(view.get("byteOffset",0))
   def int size=int(view.get("byteLength",0))
   def int offset=int(accessor.get("byteOffset",0))
   def int stride=int(view.get("byteStride",12))
   def int count=int(accessor.get("count",0))
   if view.get("buffer",-1)!=0 || base<0 || base>binary.len || size<12 || size>binary.len-base ||
   offset<0 || offset>size-12 || stride<12 || stride>252 || (base+offset)%4!=0 || stride%4!=0 ||
   count<1 || count-1>(size-offset-12)/stride {
      result["error"]="Invalid float position range"
      return true
   }
   def ptr data=binary
   def f64 a=float(m[0]),b=float(m[4]),c=float(m[8])
   def f64 d=float(m[1]),e=float(m[5]),f=float(m[9])
   def f64 g=float(m[2]),h=float(m[6]),k=float(m[10])
   mut f64 lx=1e300,ly=1e300,lz=1e300,hx= -1e300,hy= -1e300,hz= -1e300
   for i in range(count) {
      def int address=base+offset+i*stride
      def f64 x=load32_f32(data,address)
      def f64 y=load32_f32(data,address+4)
      def f64 z=load32_f32(data,address+8)
      def f64 u=a*x+b*y+c*z,v=d*x+e*y+f*z,w=g*x+h*y+k*z
      lx=min(lx,u)
      ly=min(ly,v)
      lz=min(lz,w)
      hx=max(hx,u)
      hy=max(hy,v)
      hz=max(hz,w)
   }
   _expand_bounds(result,[lx+float(m[12]),ly+float(m[13]),lz+float(m[14])])
   _expand_bounds(result,[hx+float(m[12]),hy+float(m[13]),hz+float(m[14])])
   true
}

fn _node_bounds(dict doc,any binary,int index,list parent,dict result,dict active) {
   def nodes=doc.get("nodes",[])
   def str key=to_str(index)
   if index<0 || index>=nodes.len || refs.present(active,key) {
      _=dict_set(result,"error","Invalid or cyclic scene node")
      return
   }
   _=dict_set(active,key,true)
   def node=nodes[index]
   def matrix=gm.mat4_mul(parent,gm.node_local_matrix(node))
   if refs.present(node,"mesh") {
      def mesh_index=node["mesh"]
      def meshes=doc.get("meshes",[])
      def accessors=doc.get("accessors",[])
      if mesh_index<0 || mesh_index>=meshes.len {
         _=dict_set(result,"error","Invalid scene mesh")
      } else {
         for prim in meshes[mesh_index].get("primitives",[]) {
            def pos=prim.get("attributes",{}).get("POSITION",-1)
            if pos<0 || pos>=accessors.len {
               _=dict_set(result,"error","Invalid POSITION accessor")
               continue
            }
            def accessor=accessors[pos]
            if is_bytes(binary) && _mixed_axes(matrix) && _vertex_bounds(doc,binary,accessor,matrix,result) { continue }
            def low=accessor.get("min",[])
            def high=accessor.get("max",[])
            if low.len!=3 || high.len!=3 {
               _=dict_set(result,"error","POSITION accessor lacks bounds")
               continue
            }
            for corner in range(8) {
               def x=(corner&1)!=0 ? high[0] : low[0]
               def y=(corner&2)!=0 ? high[1] : low[1]
               def z=(corner&4)!=0 ? high[2] : low[2]
               _expand_bounds(result,gm.mat4_apply_pos(matrix,x,y,z))
            }
         }
      }
   }
   for child in node.get("children",[]) { _node_bounds(doc,binary,int(child),matrix,result,active) }
   _=dict_remove(active,key)
}

fn bounds(dict model,int scene=-1,bool precise=false) dict {
   "World bounds of static geometry. Precise mode scans transformed dense float
   positions for rotated meshes, falling back to accessor boxes for other encodings.
   Hierarchical node transforms are applied ; animation, morph/skin deformation and
   per-instance GPU transforms are excluded."
   if !is_dict(model.get("doc")) { return _error("Missing model") }
   def doc=model["doc"]
   def int selected=scene<0 ? int(doc.get("scene",0)) : scene
   def scenes=doc.get("scenes",[])
   if selected<0 || selected>=scenes.len { return _error("Invalid bounds scene") }
   def result={"ok":false,"error":""}
   def binary=precise ? model.get("bin") : nil
   for root in scenes[selected].get("nodes",[]) {
      _node_bounds(doc,binary,int(root),gm.mat4_identity(),result,{})
   }
   if result["error"]!="" { return _error(result["error"]) }
   if !result["ok"] { return _error("Scene has no bounded mesh geometry") }
   def low=result["min"]
   def high=result["max"]
   mut list center=[]
   mut list size=[]
   for i in range(3) {
      center=center.append((float(low[i])+float(high[i]))*0.5)
      size=size.append(float(high[i])-float(low[i]))
   }
   _=dict_set(result,"center",center)
   _=dict_set(result,"size",size)
   result
}

fn _cross(list a,list b) list {
   [float(a[1])*float(b[2])-float(a[2])*float(b[1]),
      float(a[2])*float(b[0])-float(a[0])*float(b[2]),
      float(a[0])*float(b[1])-float(a[1])*float(b[0])]
}

fn _length(list a) f64 {
   sqrt(float(a[0])*float(a[0])+float(a[1])*float(a[1])+float(a[2])*float(a[2]))
}

fn _unit(list a,f64 n) list { [float(a[0])/n,float(a[1])/n,float(a[2])/n] }

fn _basis(list direction) list {
   def f64 n=_length(direction)
   if n<0.000001 { return [] }
   def back=_unit(direction,n)
   def y_axis=float(back[1])
   def right0=_cross(y_axis>0.999 || y_axis< -0.999 ? [0.0,0.0,1.0] : [0.0,1.0,0.0],back)
   def right=_unit(right0,_length(right0))
   [right,_cross(back,right),back]
}

fn _dot(list a,list b) f64 {
   float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2])
}

fn add_camera(dict model,int scene,str name,list eye,list target,f64 fov=43.0,f64 aspect=1.5) bool {
   "Append an editable perspective bookmark looking down local -Z."
   if !is_dict(model.get("doc")) || eye.len!=3 || target.len!=3 || fov<=0.0 || fov>=179.0 || aspect<=0.0 { return false }
   def doc=model["doc"]
   def scenes=doc.get("scenes",[])
   if scene<0 || scene>=scenes.len { return false }
   def delta=[float(eye[0])-float(target[0]),float(eye[1])-float(target[1]),float(eye[2])-float(target[2])]
   def f64 distance=_length(delta)
   if distance<0.000001 { return false }
   def axes=_basis(delta)
   def list right=axes.get(0)
   def list up=axes.get(1)
   def list back=axes.get(2)
   def matrix=[right[0],right[1],right[2],0.0,up[0],up[1],up[2],0.0,
      back[0],back[1],back[2],0.0,eye[0],eye[1],eye[2],1.0]
   def int lens=builder.push(doc,"cameras",{"name":name,"type":"perspective","perspective":{
            "aspectRatio":aspect,"yfov":fov*0.017453292519943295,"znear":max(0.001,distance/500.0),"zfar":max(1.0,distance*30.0)}})
   def int node=builder.push(doc,"nodes",{"name":name,"camera":lens,"matrix":matrix,"extras":{"target":target,"focusDistance":distance}})
   def chosen=scenes[scene]
   _=dict_set(chosen,"nodes",chosen.get("nodes",[]).append(_boxed_index(node)))
   true
}

fn frame_camera(dict model,int scene,str name,list direction,f64 fov=43.0,f64 aspect=1.5,f64 padding=1.32) bool {
   "Fit a perspective bookmark to conservative static scene bounds along an eye-facing direction."
   if direction.len!=3 || fov<=0.0 || fov>=179.0 || aspect<=0.0 || padding<1.0 { return false }
   def fit=bounds(model,scene)
   if !fit.get("ok",false) { return false }
   def axes=_basis(direction)
   if axes.len!=3 { return false }
   def list right=axes.get(0)
   def list up=axes.get(1)
   def list back=axes.get(2)
   def list center=fit.get("center",[])
   def list low=fit.get("min",[])
   def list high=fit.get("max",[])
   def f64 tangent=tan(fov*0.008726646259971648)
   mut f64 distance=0.001
   for corner in range(8) {
      def delta=[
         float((corner&1)!=0 ? high[0] : low[0])-float(center[0]),
         float((corner&2)!=0 ? high[1] : low[1])-float(center[1]),
         float((corner&4)!=0 ? high[2] : low[2])-float(center[2])]
      def f64 span=max(abs(_dot(delta,right))/aspect,abs(_dot(delta,up)))
      distance=max(distance,_dot(delta,back)+padding*span/tangent)
   }
   def eye=[float(center[0])+float(back[0])*distance,float(center[1])+float(back[1])*distance,float(center[2])+float(back[2])*distance]
   def int selected=scene<0 ? int(model.get("doc").get("scene",0)) : scene
   add_camera(model,selected,name,eye,center,fov,aspect)
}
