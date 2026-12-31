;; Offline GLB to Ny surface compiler. No external tools or runtime files.
;; NY_MESH_INPUT=...glb NY_MESH_OUTPUT=...ny NY_MESH_MODULE=project.prop
;; Optional NY_MESH_MIRROR=x for identity-bind symmetric rigs or static meshes.
module core.math.parse.3d.gltf.meshport(source)
use core
use core.encoding (base64_encode,hex_encode)
use core.str (join)
use core.math.parse.data.json (json_encode,json_decode)
use core.math.parse.data.zlib (compress_zlib)

fn _json(any obj) str { "json_decode("+json_encode(json_encode(obj))+")" }

fn _table(ptr data,int size) str {
   def bytes b=bytes(size)
   def ptr to=b
   memcpy(to,data,size)
   def str compressed=compress_zlib(b)
   def ptr packed=compressed
   "s.table("+to_str(size)+",\""+base64_encode(packed,compressed.len)+"\")"
}

fn _read(dict src,int id,int count,int component,str shape,int width) bytes {
   def doc=src["doc"]
   assert(id>=0 && id<doc["accessors"].len,"missing accessor")
   def acc=doc["accessors"][id]
   assert(acc["count"]==count && count>0 && acc["type"]==shape && acc["componentType"]==component,"unexpected attribute format")
   assert(!acc.contains("sparse") && !acc.get("normalized",false),"expand sparse or normalized accessors first")
   def int view=int(acc["bufferView"])
   assert(view>=0 && view<doc["bufferViews"].len,"bad view")
   def v=doc["bufferViews"][view]
   def int step=int(v.get("byteStride",width)),start=int(acc.get("byteOffset",0))
   def int base=int(v.get("byteOffset",0)),size=int(v["byteLength"])
   assert(v.get("buffer",-1)==0 && base>=0 && base<=src["bin"].len && size>0 && size<=src["bin"].len-base,"view outside embedded buffer")
   assert(width>0 && start>=0 && start<size && step<=252 && count<=268435456/width,"invalid accessor span")
   def int available=size-start
   assert(start>=0 && step>=width && available>=width && count-1<=(available-width)/step,"out of range accessor")
   def ptr raw=src["bin"]
   def ptr at=raw+base+start
   def bytes b=bytes(width*count)
   def ptr dst=b
   if step==width { memcpy(dst,at,count*width) }
   else { for i in range(count) { memcpy(dst+width*i,at+step*i,width) } }
   b
}

fn _pool(bytes data,int count,int width) str {
   def ptr p=data
   def bytes points=bytes(count*width),keys=bytes(count*2)
   def ptr dst=points,ids=keys
   def dict seen=dict(count)
   mut int n=0
   for i in range(count) {
      def str key=hex_encode(p+i*width,width)
      mut int index=int(seen.get(key,-1))
      if index<0 {
         index=n n+=1 seen[key]=index
         memcpy(dst+index*width,p+i*width,width)
      }
      store16(ids,index,2*i)
   }
   "["+_table(dst,n*width)+",\n      "+_table(ids,count*2)+"]"
}

fn _faces(dict src,int id,int n,int count) str {
   def int kind=int(src["doc"]["accessors"][id]["componentType"])
   assert((kind==5123 || kind==5125 || kind==5121) && n%3==0,"expected unsigned triangle indices")
   def int width=kind==5123 ? 2 : (kind==5121 ? 1 : 4)
   def bytes data=_read(src,id,n,kind,"SCALAR",width)
   def ptr p=data
   def bytes out=bytes(2*n)
   def ptr dst=out
   mut int next=0
   def list last=[-1,-1,-1],now=[0,0,0]
   for i in range(n) {
      def int a=width==2 ? load16(p,i*2) : (width==1 ? load8(p,i) : load32(p,i*4))
      assert(a>=0 && a<count,"triangle outside patch")
      mut int op=4+a
      if a==next { op=3 next+=1 }
      elif a==int(last[0]) { op=0 }
      elif a==int(last[1]) { op=1 }
      elif a==int(last[2]) { op=2 }
      now[i%3]=a
      if i%3==2 { last[0]=now[0] last[1]=now[1] last[2]=now[2] }
      store16(dst,op,i*2)
   }
   _table(dst,2*n)
}

fn _skin(dict src,dict attr,int count) str {
   assert(attr.contains("JOINTS_0")==attr.contains("WEIGHTS_0"),"incomplete skin channels")
   if !attr.contains("JOINTS_0") { return "[]" }
   if src["doc"]["accessors"][attr["JOINTS_0"]]["componentType"]!=5121 { return "[]" }
   def bytes joints=_read(src,int(attr["JOINTS_0"]),count,5121,"VEC4",4)
   def bytes weights=_read(src,int(attr["WEIGHTS_0"]),count,5126,"VEC4",16)
   def ptr j=joints,w=weights
   mut int joint= -1,start=0
   mut list runs=[]
   for i in range(count) {
      def int slot=load32(j,i*4)
      if slot>=256 || load32_f32(w,i*16)!=1.0 || load32(w,i*16+4)!=0 || load32(w,i*16+8)!=0 || load32(w,i*16+12)!=0 { return "[]" }
      if slot!=joint {
         if i>0 { runs=runs.append([joint,i-start]) }
         joint=slot start=i
      }
   }
   json_encode(runs.append([joint,count-start]))
}

fn _patch(dict src,dict prim,int axis) str {
   assert(prim.get("mode",4)==4 && !prim.contains("targets") && !prim.contains("extensions"),"requires indexed triangles without morphs")
   def dict attr=prim["attributes"]
   assert(attr.contains("POSITION") && attr.contains("NORMAL") && prim.contains("indices"),"position, normal and index streams required")
   def acc=src["doc"]["accessors"]
   for key in attr.keys() { assert(int(attr.get(key,-1))>=0 && int(attr.get(key,-1))<acc.len,"bad attribute id") }
   def int id=int(attr["POSITION"]),ix=int(prim["indices"])
   assert(ix>=0 && ix<acc.len && acc[id].contains("min") && acc[id].contains("max"),"invalid indices or missing bounds")
   def int n=int(acc[id]["count"]),corners=int(acc[ix]["count"])
   assert(n>0 && n<=65532,"split large primitives into patches before porting")
   def str pos=_pool(_read(src,id,n,5126,"VEC3",12),n,12)
   def str normal=_pool(_read(src,int(attr["NORMAL"]),n,5126,"VEC3",12),n,12)
   def str uv=attr.contains("TEXCOORD_0") ? _pool(_read(src,int(attr["TEXCOORD_0"]),n,5126,"VEC2",8),n,8) : "[]"
   def int mat=int(prim.get("material",-1))
   assert(mat>= -1 && mat<src["doc"].get("materials",[]).len,"bad material")
   def str runs=_skin(src,attr,n)
   def str label=mat>=0 ? to_str(src["doc"]["materials"][mat].get("name","")) : ""
   mut str result="   ;; "+json_encode(label)+"\n   parts=parts.append(s.patch(ctx,"+to_str(mat)+","+to_str(n)+","+to_str(corners)+","+
   json_encode([acc[id]["min"],acc[id]["max"]])+",\n      "+pos+",\n      "+normal+",\n      "+uv+",\n      "+runs+",\n      "+_faces(src,ix,corners,n)+","+to_str(axis)+"))\n"
   ;; Preserve weighted rigs, tangents, secondary UV sets and vertex paint.
   for key in ["JOINTS_0","WEIGHTS_0","TANGENT","COLOR_0","TEXCOORD_1"] {
      if !attr.contains(key) || (runs!="[]" && (key=="JOINTS_0" || key=="WEIGHTS_0")) { continue }
      def int stream=int(attr.get(key,-1))
      def int kind=int(acc[stream]["componentType"])
      def str shape=acc[stream]["type"]
      def int width=key=="JOINTS_0" ? (kind==5121 ? 4 : 8) : (shape=="VEC2" ? 8 : (shape=="VEC3" ? 12 : 16))
      assert(key=="JOINTS_0" ? (kind==5121 || kind==5123) : kind==5126,"invalid vertex component")
      assert(key=="TEXCOORD_1" ? shape=="VEC2" : (shape=="VEC4" || (key=="COLOR_0" && shape=="VEC3")),"invalid vertex shape")
      def bytes raw=_read(src,stream,n,kind,shape,width)
      def ptr data=raw
      result+="   s.attribute(ctx,parts[parts.len-1],"+json_encode(key)+","+to_str(kind)+","+json_encode(shape)+","+_table(data,raw.len)+","+to_str(axis)+")\n"
   }
   for key in attr.keys() {
      assert(["POSITION","NORMAL","TEXCOORD_0","JOINTS_0","WEIGHTS_0","TANGENT","COLOR_0","TEXCOORD_1"].contains(key),"unsupported attribute "+to_str(key))
   }
   result
}

fn source(dict src,str name,int axis= -1) str {
   "Compile an embedded model into a Ny module with a create() entry point."
   assert(axis>= -1 && axis<=2 && name.len>0,"invalid axis or name")
   for i in range(name.len) {
      def int c=load8(name,i)
      if i==0 || load8(name,i-1)==46 { assert(c!=46 && (c<48 || c>57),"invalid module segment") }
      assert(c!=46 || i+1<name.len,"empty module segment")
      assert((c>=97 && c<=122) || c==46 || c==95 || (c>=48 && c<=57),"invalid module name")
   }
   def dict doc=json_decode(json_encode(src["doc"]))
   assert(doc.get("images",[]).len==0 && doc.get("textures",[]).len==0,"expected untextured finishes")
   if axis>=0 {
      for n in doc["nodes"] {
         for key in ["matrix","translation","rotation","scale"] { assert(!n.contains(key),"bake node transforms before mirroring") }
      }
      assert(doc.get("animations",[]).len==0,"mirror keyed transforms separately")
   }
   mut list code=[";; Generated by core/comp/tools/mesh/meshport.ny. Indexed surface controls in scene metres.\nmodule "+name+"(create)\nuse core\nuse core.math.parse.3d.gltf.builder as gb\nuse core.math.parse.3d.gltf.surface as s\nuse core.math.parse.data.json (json_decode)\n\nfn create() dict {\n   def ctx=gb.document()\n   def doc=ctx[\"doc\"]\n   mut list parts=[]\n"]
   for key in ["asset","extensionsUsed","extensionsRequired","extensions","scene","scenes","nodes","materials","extras"] {
      if doc.contains(key) { code=code.append("   doc["+json_encode(key)+"]="+_json(doc[key])+"\n") }
   }
   mut int next=0
   for mesh in doc["meshes"] {
      code=code.append("   parts=[]\n")
      for prim in mesh["primitives"] {
         code=code.append(_patch(src,prim,axis))
         next+=prim["attributes"].len+1
      }
      code=code.append("   _=gb.push(doc,\"meshes\",{\"name\":"+json_encode(mesh.get("name","Mesh"))+",\"primitives\":parts})\n")
   }
   def dict used={}
   mut list order=[]
   for skin in doc.get("skins",[]) {
      if !skin.contains("inverseBindMatrices") { continue }
      def int id=int(skin["inverseBindMatrices"])
      if !used.contains(id) { used[id]=next next+=1 order=order.append(id) }
      skin["inverseBindMatrices"]=used[id]
   }
   for clip in doc.get("animations",[]) {
      for track in clip["samplers"] {
         for key in ["input","output"] {
            def dict sampler=track
            def int id=int(sampler.get(key,-1))
            if !used.contains(id) { used[id]=next next+=1 order=order.append(id) }
            sampler[key]=used[id]
         }
      }
   }
   for id in order {
      assert(int(id)>=0 && int(id)<doc["accessors"].len,"bad animation or bind accessor")
      def a=doc["accessors"][id]
      def int count=int(a["count"])
      def str shape=a["type"]
      def int width=4*int({"SCALAR":1,"VEC2":2,"VEC3":3,"VEC4":4,"MAT4":16}.get(shape,0))
      assert(width>0,"bad channel shape")
      def bytes raw=_read(src,id,count,5126,shape,width)
      def ptr data=raw
      if axis>=0 && shape=="MAT4" {
         for i in range(16*count) { assert(load32_f32(data,i*4)==(i%16%5==0 ? 1.0 : 0.0),"mirror requires identity bind matrices") }
      }
      def dict extra={}
      for key in ["min","max","name"] { if a.contains(key) { extra[key]=a.get(key,[]) } }
      code=code.append("   _=s.channel(ctx,"+json_encode(shape)+","+to_str(count)+","+_table(data,raw.len)+","+json_encode(extra)+")\n")
   }
   for key in ["skins","animations"] {
      if doc.contains(key) { code=code.append("   doc["+json_encode(key)+"]="+_json(doc[key])+"\n") }
   }
   join(code,"")+"   ctx\n}\n"
}
