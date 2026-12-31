;; Deterministic native GLB diagnostic assets. Preserve the deliberate scene
;; topology of Prism's stress laboratory while sharing binary geometry.
module core.os.render.viewer.base.diagnostics.gltf.stress(build,ensure,case_names,make_case)
use core
use core.math (sin)
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.data.json as json
use core.math.parse.img.png as png
use core.os (file_exists,file_read,file_write,file_remove,file_rename,pid)
use core.os.fs as fs
use core.os.path as path

fn _cases() list {
   [
      ["Instanced-field-32768","Instanced field · 32,768","Compare with Repeated nodes at the same camera. The two fields match. Record draw calls and frame time.",1,["KHR_materials_unlit","EXT_mesh_gpu_instancing"]],
      ["Repeated-nodes-32768","Repeated nodes · 32,768","Same geometry, transforms, and material as Instanced field, using 32,768 ordinary nodes. Compare import time and traversal overhead.",32768,["KHR_materials_unlit"]],
      ["Index-limit-u32","Index boundary · 32-bit","The gold band is continuous across the top. Missing upper triangles identify truncation at index 65,535.",1,["KHR_materials_unlit"]],
      ["Index-limit-u16","Index boundary · 16-bit control","The same surface and colors use two 16-bit strips. Compare against the 32-bit surface.",1,["KHR_materials_unlit"]],
      ["Hierarchy-depth-384","Hierarchy depth · 384","Both triangles line up at X = 3. The upper one accumulates 384 local translations.",386,[]],
      ["Joint-palette-160","Joint palette · 160","Play the two-second clip. The final 32 tiles move. A frozen bottom portion can indicate a joint palette or weight decoding limit.",162,[]],
      ["Alpha-overdraw-144","Alpha overdraw · 144","Compare the central pixels against the solid reference over black in linear color. Measure fill cost at the same resolution.",145,["KHR_materials_unlit"]],
      ["Sparse-morphs-48","Sparse morphs · 48","All 48 sparse targets contribute at the midpoint. Scrub 0, 1, and 2 seconds and compare the outline.",1,[]],
      ["Texture-upload-4096","Texture upload · 4K RGBA","Inspect all grid lines and the smooth stripe progression. Compare load time, mip allocation, and downsample behavior.",1,["KHR_materials_unlit"]]
   ]
}

fn case_names() list {
   mut list names=[]
   for row in _cases() { names=names.append(row[0]+".glb") }
   names
}

fn _scene(dict doc) dict { doc["scenes"][0] }

fn _material(dict doc) dict { doc["materials"][0] }

fn _mesh(dict doc) dict { doc["meshes"][0] }

fn _primitive(dict doc) dict { _mesh(doc)["primitives"][0] }

fn _base() dict {
   def dict ctx=gb.document("Prism diagnostic laboratory / Nytrix")
   def dict doc=gb.json_doc(ctx)
   gb.push(doc,"materials",{"doubleSided":true,"pbrMetallicRoughness":{"baseColorFactor":[0.76,0.49,0.25,1.0],"metallicFactor":0}})
   gb.push(doc,"meshes",{"primitives":[{"attributes":{"POSITION":0},"material":0}]})
   gb.push(doc,"nodes",{"mesh":0})
   def dict scene=_scene(doc)
   scene["nodes"]=[0]
   ctx
}

fn _triangle(dict ctx,list points=[-1.0,-1.0,0.0,1.0,-1.0,0.0,0.0,1.0,0.0],list low=[-1,-1,0],list high=[1,1,0]) int {
   gb.add_accessor(ctx,gb.pack_f32(points),5126,"VEC3",3,{"min":low,"max":high},{"target":34962})
}

fn _unlit(dict doc) int {
   def dict m=_material(doc)
   m["extensions"]={"KHR_materials_unlit":{}}
   gb.extension(doc,"KHR_materials_unlit")
}

fn _instancing(dict ctx,bool batched) int {
   def dict doc=gb.json_doc(ctx)
   _triangle(ctx,[-0.4,0.0,-0.4,0.4,0.0,-0.4,0.0,0.91,0.36],[-0.4,0.0,-0.4],[0.4,0.91,0.36])
   _unlit(doc)
   if batched {
      def bytes translations=bytes(32768*12)
      def ptr dst=translations
      for y in range(128) {
         for x in range(256) {
            def int off=(y*256+x)*12
            store32_f32(dst,float(x)*1.3,off)
            store32(dst,0,off+4)
            store32_f32(dst,float(y)*1.3,off+8)
         }
      }
      def int a=gb.add_accessor(ctx,translations,5126,"VEC3",32768)
      gb.extension(doc,"EXT_mesh_gpu_instancing",true)
      def dict node=doc["nodes"][0]
      node["extensions"]={"EXT_mesh_gpu_instancing":{"attributes":{"TRANSLATION":a}}}
   } else {
      mut list nodes=list(32768)
      mut list roots=list(32768)
      for y in range(128) {
         for x in range(256) {
            nodes=nodes.append({"mesh":0,"translation":[float(x)*1.3,0,float(y)*1.3]})
            roots=roots.append(y*256+x)
         }
      }
      doc["nodes"]=nodes
      def dict scene=_scene(doc)
      scene["nodes"]=roots
   }
   0
}

fn _grid_strip(dict ctx,int start,int end,bool wide) dict {
   def int count=(end-start)*257
   def int index_count=(end-start-1)*256*6
   def int width=wide ? 4 : 2
   def bytes positions=bytes(count*12)
   def bytes colors=bytes(count*4)
   def bytes indices=bytes(index_count*width)
   def ptr p=positions
   def ptr c=colors
   def ptr ix=indices
   mut f64 low_z=0.0
   mut f64 high_z=0.0
   for y in range(start,end) {
      def f64 fy=float(y-128)/16.0
      def f64 sy=sin(float(y)*0.08)
      for x in range(257) {
         def int i=(y-start)*257+x
         def f64 z=0.3*sin(float(x)*0.06)*sy
         store32_f32(p,float(x-128)/16.0,i*12)
         store32_f32(p,fy,i*12+4)
         store32_f32(p,z,i*12+8)
         if z<low_z { low_z=z }
         if z>high_z { high_z=z }
         mut int rgba=0xff70632e
         if y>248 { rgba=0xff46a3ec }
         elif (x/16+y/16)%2!=0 { rgba=0xffb8b582 }
         store32(c,rgba,i*4)
      }
   }
   mut int pos=0
   for y in range(end-start-1) {
      for x in range(256) {
         def int j=y*257+x
         if wide {
            store32(ix,j,pos) store32(ix,j+1,pos+4) store32(ix,j+258,pos+8)
            store32(ix,j,pos+12) store32(ix,j+258,pos+16) store32(ix,j+257,pos+20)
         } else {
            store16(ix,j,pos) store16(ix,j+1,pos+2) store16(ix,j+258,pos+4)
            store16(ix,j,pos+6) store16(ix,j+258,pos+8) store16(ix,j+257,pos+10)
         }
         pos+=6*width
      }
   }
   def int a=gb.add_accessor(ctx,positions,5126,"VEC3",count,{"min":[-8,float(start-128)/16.0,low_z],"max":[8,float(end-129)/16.0,high_z]},{"target":34962})
   def int color=gb.add_accessor(ctx,colors,5121,"VEC4",count,{"normalized":true},{"target":34962})
   def int idx=gb.add_accessor(ctx,indices,wide ? 5125 : 5123,"SCALAR",index_count,{},{"target":34963})
   {"attributes":{"POSITION":a,"COLOR_0":color},"indices":idx,"material":0}
}

fn _grid(dict ctx,bool wide) int {
   def dict doc=gb.json_doc(ctx)
   _unlit(doc)
   def dict pbr=_material(doc)["pbrMetallicRoughness"]
   pbr["baseColorFactor"]=[1,1,1,1]
   def dict mesh=_mesh(doc)
   if wide { mesh["primitives"]=[_grid_strip(ctx,0,257,true)] }
   else { mesh["primitives"]=[_grid_strip(ctx,0,129,false),_grid_strip(ctx,128,257,false)] }
   0
}

fn _hierarchy(dict ctx) int {
   _triangle(ctx)
   def dict doc=gb.json_doc(ctx)
   mut list nodes=list(386)
   for i in range(384) {
      nodes=nodes.append({"children":[i+1],"translation":[1.0/128.0,0,0]})
   }
   nodes=nodes.append({"mesh":0}).append({"mesh":0,"translation":[3,-2.3,0]})
   doc["nodes"]=nodes
   def dict scene=_scene(doc)
   scene["nodes"]=[0,385]
   0
}

fn _joint_name(int i) str {
   if i<10 { return "Joint 00"+to_str(i) }
   if i<100 { return "Joint 0"+to_str(i) }
   "Joint "+to_str(i)
}

fn _skin(dict ctx) int {
   def dict doc=gb.json_doc(ctx)
   def bytes points=bytes(480*12)
   def bytes ids=bytes(480*4)
   def bytes weights=bytes(480*4)
   def ptr p=points
   def ptr j=ids
   def ptr w=weights
   for i in range(160) {
      def f64 x=float(i%20)*1.24
      def f64 y=float(i/20)*1.24
      def int off=i*36
      store32_f32(p,x-0.4,off) store32_f32(p,y-0.32,off+4) store32(p,0,off+8)
      store32_f32(p,x+0.4,off+12) store32_f32(p,y-0.32,off+16) store32(p,0,off+20)
      store32_f32(p,x,off+24) store32_f32(p,y+0.55,off+28) store32(p,0,off+32)
      for k in range(3) { store32(j,i,i*12+k*4) store32(w,255,i*12+k*4) }
   }
   def int pa=gb.add_accessor(ctx,points,5126,"VEC3",480,{"min":[-0.4,-0.32,0],"max":[19.0*1.24+0.4,7.0*1.24+0.55,0]},{"target":34962})
   def int ja=gb.add_accessor(ctx,ids,5121,"VEC4",480,{},{"target":34962})
   def int wa=gb.add_accessor(ctx,weights,5121,"VEC4",480,{"normalized":true},{"target":34962})
   def dict primitive=_primitive(doc)
   primitive["attributes"]={"POSITION":pa,"JOINTS_0":ja,"WEIGHTS_0":wa}
   mut list joints=list(160)
   for i in range(160) { joints=joints.append(i+2) }
   mut list nodes=[{"mesh":0,"skin":0},{"children":joints}]
   for i in range(160) { nodes=nodes.append({"name":_joint_name(i+1)}) }
   doc["nodes"]=nodes
   def dict scene=_scene(doc)
   scene["nodes"]=[0,1]
   def bytes matrices=bytes(160*64)
   def bytes identity=gb.pack_f32([1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1])
   def ptr matrix_ptr=matrices
   def ptr identity_ptr=identity
   for i in range(160) { memcpy(matrix_ptr+i*64,identity_ptr,64) }
   def int ma=gb.add_accessor(ctx,matrices,5126,"MAT4",160)
   doc["skins"]=[{"skeleton":1,"joints":joints,"inverseBindMatrices":ma}]
   def int t=gb.add_accessor(ctx,gb.pack_f32([0,1,2]),5126,"SCALAR",3,{"min":[0],"max":[2]})
   def int dz=gb.add_accessor(ctx,gb.pack_f32([0,0,0,0,0.60,0,0,0,0]),5126,"VEC3",3)
   mut list channels=[]
   for i in range(128,160) { channels=channels.append({"sampler":0,"target":{"node":i+2,"path":"translation"}}) }
   doc["animations"]=[{"name":"High joint indices","samplers":[{"input":t,"output":dz}],"channels":channels}]
   0
}

fn _alpha(dict ctx) int {
   _triangle(ctx)
   def dict doc=gb.json_doc(ctx)
   _unlit(doc)
   def dict material=_material(doc)
   material["alphaMode"]="BLEND"
   material["pbrMetallicRoughness"]={"baseColorFactor":[0.12,0.66,0.72,0.035]}
   mut list nodes=list(145)
   mut list roots=list(145)
   mut f64 remainder=1.0
   for i in range(144) {
      nodes=nodes.append({"mesh":0,"translation":[0.01*float(i%12),0.01*float(i/12),float(i)*0.011]})
      roots=roots.append(143-i)
      remainder*=0.965
   }
   def f64 strength=1.0-remainder
   gb.push(doc,"materials",{"extensions":{"KHR_materials_unlit":{}},"doubleSided":true,
         "pbrMetallicRoughness":{"baseColorFactor":[strength*0.12,strength*0.66,strength*0.72,1.0]}})
   gb.push(doc,"meshes",{"primitives":[{"attributes":{"POSITION":0},"material":1}]})
   nodes=nodes.append({"mesh":1,"translation":[2.25,0,0]})
   roots=roots.append(144)
   doc["nodes"]=nodes
   def dict scene=_scene(doc)
   scene["nodes"]=roots
   0
}

fn _morphs(dict ctx) int {
   _triangle(ctx)
   def dict doc=gb.json_doc(ctx)
   mut list targets=[]
   mut list zero=[]
   mut list middle=[]
   for i in range(48) {
      def int ix=gb.append_buffer(ctx,gb.pack_uint([i%3],1))
      mut list values=[0.0,0.0,0.0]
      mut list low=[0.0,0.0,0.0]
      mut list high=[0.0,0.0,0.0]
      def int axis=(i/3)%2
      def f64 value=(i%2==0 ? 1.0 : -1.0)*(0.06+float(i)*0.003)
      values[axis]=value
      if value<0.0 { low[axis]=value } else { high[axis]=value }
      def int vi=gb.append_buffer(ctx,gb.pack_f32(values))
      def int a=gb.push(doc,"accessors",{"componentType":5126,"count":3,"type":"VEC3",
            "min":low,"max":high,"sparse":{"count":1,"indices":{"bufferView":ix,"componentType":5121},"values":{"bufferView":vi}}})
      targets=targets.append({"POSITION":a})
      zero=zero.append(0.0)
      middle=middle.append(0.22)
   }
   def dict mesh=_mesh(doc)
   def dict primitive=_primitive(doc)
   primitive["targets"]=targets
   mesh["weights"]=zero
   mut list all_weights=list(144)
   for k in range(3) {
      for i in range(48) { all_weights=all_weights.append(k==1 ? middle[i] : zero[i]) }
   }
   def int t=gb.add_accessor(ctx,gb.pack_f32([0,1,2]),5126,"SCALAR",3,{"min":[0],"max":[2]})
   def int w=gb.add_accessor(ctx,gb.pack_f32(all_weights),5126,"SCALAR",144)
   doc["animations"]=[{"name":"48 simultaneous sparse targets","samplers":[{"input":t,"output":w}],
         "channels":[{"sampler":0,"target":{"node":0,"path":"weights"}}]}]
   0
}

fn _texture_pixels() bytes {
   ;; A complete 4096 x 4096 RGBA image with identical drawing order to the
   ;; reference. Only 33 distinct scanlines need to be constructed.
   def int stride=4096*4
   def bytes pixels=bytes(stride*4096)
   def ptr p=pixels
   def bytes normal=bytes(stride)
   def bytes marked=bytes(stride)
   def ptr n=normal
   def ptr m=marked
   for x in range(4096) {
      def int i=x/128
      mut int rgba=0xff36301a
      if x%128<=62 { rgba=0xffb00000|((174-i*2)<<8)|(40+i*6) }
      store32(n,rgba,x*4)
   }
   for i in range(32) {
      memcpy(m,n,stride)
      for x in range(4096) {
         if x/128<=i || x%128>62 { store32(m,0xff9ad8ff,x*4) }
      }
      def int start=i*128
      memcpy(p+start*stride,m,stride)
      memcpy(p+(start+1)*stride,m,stride)
      for y in range(start+2,start+128) { memcpy(p+y*stride,n,stride) }
   }
   pixels
}

fn _texture(dict ctx) bool {
   _triangle(ctx)
   def dict doc=gb.json_doc(ctx)
   def bytes pixels=_texture_pixels()
   def any image=png.encode({"width":4096,"height":4096,"channels":4,"data":pixels,"filter":2})
   if !image || len(image)==0 { return false }
   _unlit(doc)
   def int view=gb.append_buffer(ctx,image)
   if view<0 { return false }
   doc["images"]=[{"mimeType":"image/png","bufferView":view}]
   doc["textures"]=[{"source":0}]
   def dict material=_material(doc)
   material["pbrMetallicRoughness"]={"baseColorTexture":{"index":0}}
   def int uv=gb.add_accessor(ctx,gb.pack_f32([0,1,1,1,0.5,0]),5126,"VEC2",3,{},{"target":34962})
   def dict attrs=_primitive(doc)["attributes"]
   attrs["TEXCOORD_0"]=uv
   true
}

fn make_case(int index) dict {
   "Build one of the nine authored scenes in memory. An invalid index or failed image encode returns an empty dictionary."
   def list cases=_cases()
   if index<0 || index>=cases.len { return {} }
   def dict ctx=_base()
   if index==0 { _instancing(ctx,true) }
   elif index==1 { _instancing(ctx,false) }
   elif index==2 { _grid(ctx,true) }
   elif index==3 { _grid(ctx,false) }
   elif index==4 { _hierarchy(ctx) }
   elif index==5 { _skin(ctx) }
   elif index==6 { _alpha(ctx) }
   elif index==7 { _morphs(ctx) }
   elif !_texture(ctx) { return {} }
   def list row=cases[index]
   def dict doc=gb.json_doc(ctx)
   def dict scene=_scene(doc)
   scene["name"]=row[1]
   def dict asset=doc["asset"]
   asset["extras"]={"expected":row[2]}
   ctx
}

fn _mkdir(str dir) bool {
   if dir=="" { return false }
   if fs.is_dir(dir) { return true }
   def str parent=path.dirname(dir)
   if parent==dir || !_mkdir(parent) { return false }
   _=fs.make_dir(dir)
   fs.is_dir(dir)
}

fn _manifest(str file,list rows) bool {
   if file_exists(file) { return fs.is_file(file) }
   def str temp=file+".tmp-"+to_str(pid())
   if file_exists(temp) { return false }
   if !is_ok(file_write(temp,json.json_encode(rows)+"\n")) { _=file_remove(temp) return false }
   if file_exists(file) { _=file_remove(temp) return fs.is_file(file) }
   if !is_ok(file_rename(temp,file)) { _=file_remove(temp) return false }
   true
}

fn ensure(str dir) bool {
   "Generate only missing stress assets and manifest; retain existing files."
   if !_mkdir(dir) { return false }
   def str manifest=path.join(dir,"manifest.json")
   if file_exists(manifest) && !fs.is_file(manifest) { return false }
   def bool need_manifest=!file_exists(manifest)
   mut list records=[]
   def list cases=_cases()
   for i in range(cases.len) {
      def list row=cases[i]
      def str filename=row[0]+".glb"
      def str file=path.join(dir,filename)
      if !file_exists(file) {
         def dict ctx=make_case(i)
         if ctx.len==0 || !gb.write_glb(ctx,file) { return false }
      }
      if !fs.is_file(file) { return false }
      if need_manifest {
         def result=file_read(file)
         if !is_ok(result) { return false }
         def str contents=unwrap(result)
         records=records.append({"name":row[1],"file":filename,"expected":row[2],"bytes":contents.len,"nodes":row[3],"extensions":row[4]})
      }
   }
   !need_manifest || _manifest(manifest,records)
}

fn build(str dir) bool { ensure(dir) }
